import Foundation
import os
import SonoKeepCore

/// Computed ReplayGain parameters for a specific track under active settings.
public struct ReplayGainComputation: Sendable, Equatable {
    public let appliedGainDb: Double
    public let linearGain: Float
    public let sourceModeUsed: ReplayGainMode
    public let peakValue: Double?
    public let wasClippingPrevented: Bool
    public let usedNonReplayGainPreamp: Bool
    public let isActive: Bool

    public static let unity = ReplayGainComputation(
        appliedGainDb: 0.0,
        linearGain: 1.0,
        sourceModeUsed: .off,
        peakValue: nil,
        wasClippingPrevented: false,
        usedNonReplayGainPreamp: false,
        isActive: false
    )

    public init(
        appliedGainDb: Double,
        linearGain: Float,
        sourceModeUsed: ReplayGainMode,
        peakValue: Double?,
        wasClippingPrevented: Bool,
        usedNonReplayGainPreamp: Bool,
        isActive: Bool
    ) {
        self.appliedGainDb = appliedGainDb
        self.linearGain = linearGain
        self.sourceModeUsed = sourceModeUsed
        self.peakValue = peakValue
        self.wasClippingPrevented = wasClippingPrevented
        self.usedNonReplayGainPreamp = usedNonReplayGainPreamp
        self.isActive = isActive
    }
}

/// Real-time ReplayGain processor with peak-ceiling clipping prevention and a stereo-linked
/// soft-knee brickwall limiter so audio output never exceeds `[-1.0, 1.0]`.
public final class ReplayGainProcessor: @unchecked Sendable {
    private var lock = os_unfair_lock_s()
    private var stagedTargetGain: Float = 1.0
    private var stagedLimiterEnabled: Bool = true
    private var stagedBypassed: Bool = true
    private var stagedSampleRate: Double = 44100.0
    private var stagedVersion: UInt64 = 0

    // Audio-thread-exclusive state
    private var audioVersion: UInt64 = 0
    private var currentGain: Float = 1.0
    private var targetGain: Float = 1.0
    private var limiterEnabled: Bool = true
    private var isBypassed: Bool = true
    private var limiterGainReduction: Float = 1.0
    private var limiterHoldRemaining: Int = 0
    private var limiterHoldFrames: Int = 1323
    private var releaseCoeff: Float = 0.9995
    /// Frames at the start of the next block that still belong to the song before the boundary and keep its gain.
    private var framesBeforeNewGain = 0
    /// Set after a crossfade, where the incoming song was already mixed in at its own level (see `crossfadeScale`).
    private var stepsToNewGain = false

    /// Soft-knee onset threshold (-0.5 dBFS ≈ 0.944) and hard ceiling (1.0).
    private static let kneeThreshold: Float = 0.94406088
    private static let ceiling: Float = 0.9999

    public init(sampleRate: Double = 44100.0) {
        self.stagedSampleRate = max(8000.0, sampleRate)
        setLimiterTiming(sampleRate: self.stagedSampleRate)
    }

    /// 80 ms release after a 30 ms hold. The hold outlasts half a cycle at 20 Hz, so on a loud bass note the gain stays
    /// put between peaks instead of rising and falling with the waveform, which would be heard as distortion.
    private func setLimiterTiming(sampleRate: Double) {
        releaseCoeff = Float(exp(-1.0 / max(1.0, 0.080 * sampleRate)))
        limiterHoldFrames = Int((0.030 * sampleRate).rounded())
    }

    /// Next limiter gain for one frame: instant attack, hold, then smooth release.
    @inline(__always)
    private func advanceLimiter(peak: Float, gain: Float, hold: inout Int) -> Float {
        let desired = Self.softKneeTargetGain(forPeak: peak)
        // Peaks within 0.1 dB of the current reduction belong to the same loud passage and renew the hold.
        if desired <= gain * 1.0116, desired < 1 {
            hold = limiterHoldFrames
            return min(gain, desired)
        }
        if hold > 0 {
            hold -= 1
            return gain
        }
        return releaseCoeff * gain + (1.0 - releaseCoeff) * desired
    }

    /// Computes effective ReplayGain linear multiplier, dB value, and peak-based clipping clamp.
    public static func compute(
        track: Track,
        settings: ReplayGainSettings,
        isSequentialAlbumPlayback: Bool
    ) -> ReplayGainComputation {
        guard settings.mode != .off else {
            return .unity
        }

        let preferredMode: ReplayGainMode
        switch settings.mode {
        case .off:
            return .unity
        case .track:
            preferredMode = .track
        case .album:
            preferredMode = .album
        case .auto:
            preferredMode = isSequentialAlbumPlayback ? .album : .track
        }

        let selectedGainDb: Double?
        let selectedPeak: Double?
        let actualMode: ReplayGainMode

        if preferredMode == .album {
            if let albumGain = track.replayGainAlbumDb {
                selectedGainDb = albumGain
                selectedPeak = track.replayGainAlbumPeak ?? track.replayGainTrackPeak
                actualMode = .album
            } else if let trackGain = track.replayGainTrackDb {
                selectedGainDb = trackGain
                selectedPeak = track.replayGainTrackPeak ?? track.replayGainAlbumPeak
                actualMode = .track
            } else {
                selectedGainDb = nil
                selectedPeak = track.replayGainAlbumPeak ?? track.replayGainTrackPeak
                actualMode = .album
            }
        } else {
            if let trackGain = track.replayGainTrackDb {
                selectedGainDb = trackGain
                selectedPeak = track.replayGainTrackPeak ?? track.replayGainAlbumPeak
                actualMode = .track
            } else if let albumGain = track.replayGainAlbumDb {
                selectedGainDb = albumGain
                selectedPeak = track.replayGainAlbumPeak ?? track.replayGainTrackPeak
                actualMode = .album
            } else {
                selectedGainDb = nil
                selectedPeak = track.replayGainTrackPeak ?? track.replayGainAlbumPeak
                actualMode = .track
            }
        }

        let usedNonRG: Bool
        var effectiveDb: Double
        if let tagGain = selectedGainDb {
            effectiveDb = tagGain + settings.preampDb
            usedNonRG = false
        } else {
            effectiveDb = settings.nonReplayGainPreampDb
            usedNonRG = true
        }

        var linear = pow(10.0, effectiveDb / 20.0)
        var clippingPrevented = false

        if settings.preventClipping, let peak = selectedPeak, peak > 0.0 {
            let maxSafeLinear = 1.0 / peak
            if linear > maxSafeLinear {
                linear = maxSafeLinear
                effectiveDb = 20.0 * log10(max(linear, 1e-12))
                clippingPrevented = true
            }
        }

        let clampedLinear = Float(max(0.0, linear))
        // Unity 0 dB with preventClipping alone must NOT defeat bit-perfect mode or squash peaks.
        let isActive = abs(effectiveDb) > 1e-4

        return ReplayGainComputation(
            appliedGainDb: effectiveDb,
            linearGain: clampedLinear,
            sourceModeUsed: actualMode,
            peakValue: selectedPeak,
            wasClippingPrevented: clippingPrevented,
            usedNonReplayGainPreamp: usedNonRG,
            isActive: isActive
        )
    }

    /// Both songs of a crossfade are mixed before the one gain stage, which still has the outgoing song's gain. Scaling
    /// the incoming song by this keeps each at its own level for the whole overlap.
    public static func crossfadeScale(
        from current: Track,
        to next: Track,
        settings: ReplayGainSettings,
        isSequentialAlbumPlayback: Bool
    ) -> Float {
        func gain(_ track: Track) -> Float {
            let result = compute(track: track, settings: settings, isSequentialAlbumPlayback: isSequentialAlbumPlayback)
            return result.isActive ? result.linearGain : 1.0
        }
        let outgoing = gain(current)
        guard outgoing > 1e-6 else { return 1.0 }
        let ratio = gain(next) / outgoing
        return ratio.isFinite ? max(0.05, min(20.0, ratio)) : 1.0
    }

    /// Configures real-time processing parameters.
    public func configure(
        computation: ReplayGainComputation,
        preventClipping: Bool,
        sampleRate: Double,
        immediate: Bool = false
    ) {
        let bypassGain = !computation.isActive
        let target: Float = computation.isActive ? computation.linearGain : 1.0
        os_unfair_lock_lock(&lock)
        stagedTargetGain = target
        stagedLimiterEnabled = preventClipping
        stagedBypassed = bypassGain
        stagedSampleRate = max(8000.0, sampleRate)
        stagedVersion &+= 1
        os_unfair_lock_unlock(&lock)

        if immediate {
            currentGain = target
            targetGain = target
            limiterEnabled = preventClipping
            isBypassed = bypassGain
            setLimiterTiming(sampleRate: stagedSampleRate)
            limiterGainReduction = 1.0
            limiterHoldRemaining = 0
            audioVersion = stagedVersion
        }
    }

    public func setBypassed(_ bypassed: Bool) {
        os_unfair_lock_lock(&lock)
        stagedBypassed = bypassed
        if bypassed {
            stagedTargetGain = 1.0
            stagedLimiterEnabled = false
        }
        stagedVersion &+= 1
        os_unfair_lock_unlock(&lock)
    }

    public func resetImmediate() {
        limiterGainReduction = 1.0
        limiterHoldRemaining = 0
        os_unfair_lock_lock(&lock)
        currentGain = stagedTargetGain
        targetGain = stagedTargetGain
        limiterEnabled = stagedLimiterEnabled
        isBypassed = stagedBypassed
        audioVersion = stagedVersion
        os_unfair_lock_unlock(&lock)
    }

    /// Wait-free audio-thread-only ReplayGain update invoked at gapless/crossfade segment boundaries.
    /// Must ONLY be called on the real-time render thread; never acquires any lock or allocates memory.
    /// - Parameters:
    ///   - framesBefore: frames of the next block that come before the boundary and keep the old gain.
    ///   - afterCrossfade: the new gain applies from the first frame on, without the usual short ramp.
    public func applyOnAudioThread(
        linearGain: Float,
        bypassed: Bool,
        preventClipping: Bool,
        sampleRate: Double,
        framesBefore: Int = 0,
        afterCrossfade: Bool = false
    ) {
        framesBeforeNewGain = max(0, framesBefore)
        stepsToNewGain = afterCrossfade
        let clampedRate = max(8000.0, sampleRate)
        self.isBypassed = bypassed
        self.targetGain = bypassed ? 1.0 : max(0.0, linearGain)
        self.limiterEnabled = preventClipping
        setLimiterTiming(sampleRate: clampedRate)
    }

    @inline(__always)
    private func syncNonBlocking() {
        guard os_unfair_lock_trylock(&lock) else { return }
        defer { os_unfair_lock_unlock(&lock) }
        if stagedVersion != audioVersion {
            targetGain = stagedTargetGain
            limiterEnabled = stagedLimiterEnabled
            isBypassed = stagedBypassed
            setLimiterTiming(sampleRate: stagedSampleRate)
            audioVersion = stagedVersion
        }
    }

    /// Soft-knee compression curve mapping input peak `x > kneeThreshold` smoothly toward `ceiling`.
    @inline(__always)
    private static func softKneeTargetGain(forPeak peak: Float) -> Float {
        guard peak > kneeThreshold else { return 1.0 }
        let headroom = ceiling - kneeThreshold
        let excess = peak - kneeThreshold
        // Smooth asymptotic tanh knee: approaches ceiling without ever crossing it
        let compressed = kneeThreshold + headroom * tanh(excess / headroom)
        let hardClamped = min(compressed, ceiling)
        return hardClamped / peak
    }

    /// Applies only the ReplayGain linear multiplier (pre-EQ/Crossfeed) in-place on the real-time audio thread.
    /// Pair with `processLimiterStereo(..., dspActive:)` AFTER EQ and Crossfeed so the soft-knee limiter
    /// runs last in the DSP chain and never squashes unity-gain peaks.
    public func processGainStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        syncNonBlocking()
        let start = min(framesBeforeNewGain, frameCount)
        framesBeforeNewGain = 0
        if start > 0, abs(currentGain - 1.0) > 1e-6 {
            for i in 0..<start {
                left[i] *= currentGain
                right[i] *= currentGain
            }
        }
        guard start < frameCount else { return }
        let target: Float = isBypassed ? 1.0 : targetGain
        if stepsToNewGain {
            currentGain = target
            stepsToNewGain = false
        }
        if isBypassed && abs(currentGain - 1.0) <= 1e-6 {
            return
        }

        let rampFrames = min(frameCount - start, 128)
        let step = abs(currentGain - target) > 1e-6 ? (target - currentGain) / Float(rampFrames) : 0.0
        var g = currentGain

        for i in start..<frameCount {
            if i - start < rampFrames && step != 0.0 {
                g += step
            } else {
                g = target
            }
            left[i] *= g
            right[i] *= g
        }

        currentGain = g
    }

    /// Runs the stereo-linked soft-knee brickwall limiter LAST in the DSP chain (after EQ and Crossfeed).
    /// Only engages when `preventClipping` is enabled AND (net ReplayGain gain > 0 dB OR `dspActive` is true).
    public func processLimiterStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dspActive: Bool = false
    ) {
        guard frameCount > 0 else { return }
        syncNonBlocking()

        let hasPositiveNetGain = (!isBypassed && targetGain > 1.0001) || (currentGain > 1.0001)
        guard limiterEnabled && (hasPositiveNetGain || dspActive) else {
            limiterGainReduction = 1.0
            limiterHoldRemaining = 0
            return
        }

        var lim = limiterGainReduction
        var hold = limiterHoldRemaining

        for i in 0..<frameCount {
            var sL = left[i]
            var sR = right[i]
            lim = advanceLimiter(peak: max(abs(sL), abs(sR)), gain: lim, hold: &hold)
            sL *= lim
            sR *= lim
            // Final absolute brickwall guard
            if sL > Self.ceiling { sL = Self.ceiling } else if sL < -Self.ceiling { sL = -Self.ceiling }
            if sR > Self.ceiling { sR = Self.ceiling } else if sR < -Self.ceiling { sR = -Self.ceiling }

            left[i] = sL
            right[i] = sR
        }

        limiterGainReduction = lim
        limiterHoldRemaining = hold
    }

    /// Processes stereo de-interleaved audio in-place on the real-time audio thread
    /// (ReplayGain gain followed by soft-knee limiter when net gain > 0 dB).
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        processGainStereo(left: left, right: right, frameCount: frameCount)
        processLimiterStereo(left: left, right: right, frameCount: frameCount, dspActive: false)
    }

    /// Processes interleaved PCM audio in-place on the real-time audio thread.
    public func processInterleaved(
        _ buffer: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int = 2
    ) {
        guard frameCount > 0, channels >= 1 else { return }
        syncNonBlocking()
        if isBypassed && abs(currentGain - 1.0) <= 1e-6 {
            limiterGainReduction = 1.0
            return
        }

        let target: Float = isBypassed ? 1.0 : targetGain
        let rampFrames = min(frameCount, 128)
        let step = abs(currentGain - target) > 1e-6 ? (target - currentGain) / Float(rampFrames) : 0.0
        var g = currentGain
        var lim = limiterGainReduction
        var hold = limiterHoldRemaining
        let useLimiter = limiterEnabled && ((!isBypassed && targetGain > 1.0001) || currentGain > 1.0001)

        for i in 0..<frameCount {
            if i < rampFrames && step != 0.0 {
                g += step
            } else {
                g = target
            }

            let base = i * channels
            var peak: Float = 0.0
            for c in 0..<channels {
                let v = buffer[base + c] * g
                buffer[base + c] = v
                let mag = abs(v)
                if mag > peak { peak = mag }
            }

            if useLimiter {
                lim = advanceLimiter(peak: peak, gain: lim, hold: &hold)
                for c in 0..<channels {
                    var v = buffer[base + c] * lim
                    if v > Self.ceiling { v = Self.ceiling } else if v < -Self.ceiling { v = -Self.ceiling }
                    buffer[base + c] = v
                }
            }
        }

        currentGain = g
        limiterGainReduction = useLimiter ? lim : 1.0
        limiterHoldRemaining = useLimiter ? hold : 0
    }
}

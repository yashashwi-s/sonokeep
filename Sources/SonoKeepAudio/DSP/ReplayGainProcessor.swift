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
/// soft-knee limiter that keeps the output below full scale, between the samples too (see `TruePeakLookahead`).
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
    // A new gain is reached over several blocks if they are short: 10 ms for a setting, 128 frames where two songs meet.
    private var rampStart: Float = 1.0
    private var rampTarget: Float = 1.0
    private var rampFrames = 128
    private var rampFramesLeft = 0
    private var nextRampFrames = 128
    /// Set after a crossfade, where the incoming song was already mixed in at its own level (see `crossfadeScale`).
    private var stepsToNewGain = false

    /// The limiter starts at -0.5 dB and ends at -0.3 dB. The room above that is for what a reading at four times the
    /// sample rate still misses, and for the gain moving while it is applied.
    private static let kneeThreshold: Float = 0.94406088
    private static let ceiling: Float = 0.9660509

    private let lookahead = TruePeakLookahead()
    /// Asks the audio thread to forget the delayed audio of an earlier stream.
    private let lookaheadReset = CompatAtomicUInt64(0)

    /// Audio-thread only: the limiter still holds back a few samples, so the next block has to go through it.
    @inline(__always)
    var isDelayingAudio: Bool { lookahead.isRunning }

    /// Audio-thread only: the level is not the original one yet, or will not be from the next block on. Skipping this stage
    /// then would be a jump.
    @inline(__always)
    var isAudioThreadEngaged: Bool {
        isDelayingAudio || abs(currentGain - 1.0) > 1e-6 || (!isBypassed && abs(targetGain - 1.0) > 1e-6)
    }

    /// Audio-thread only: how many frames the limiter puts the sound behind.
    @inline(__always)
    var limiterDelayFrames: Int { lookahead.blend > 0 ? TruePeakLookahead.delay : 0 }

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
    /// - Parameter channels: of the file being played, for surround that is mixed to stereo.
    public static func compute(
        track: Track,
        settings: ReplayGainSettings,
        isSequentialAlbumPlayback: Bool,
        channels: Int = 2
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

        // Broken tags count as missing: no real song needs 60 dB, and a peak in the tens is a sample value of another scale
        // that would turn the music down to nothing.
        func gain(_ value: Double?) -> Double? { value.flatMap { abs($0) <= 60 ? $0 : nil } }
        func peak(_ value: Double?) -> Double? { value.flatMap { $0 > 0 && $0 <= 16 ? $0 : nil } }
        let trackPeak = peak(track.replayGainTrackPeak), albumPeak = peak(track.replayGainAlbumPeak)

        let selectedGainDb: Double?
        let selectedPeak: Double?
        let actualMode: ReplayGainMode

        if preferredMode == .album {
            if let albumGain = gain(track.replayGainAlbumDb) {
                selectedGainDb = albumGain
                selectedPeak = albumPeak ?? trackPeak
                actualMode = .album
            } else if let trackGain = gain(track.replayGainTrackDb) {
                selectedGainDb = trackGain
                selectedPeak = trackPeak ?? albumPeak
                actualMode = .track
            } else {
                selectedGainDb = nil
                selectedPeak = albumPeak ?? trackPeak
                actualMode = .album
            }
        } else {
            if let trackGain = gain(track.replayGainTrackDb) {
                selectedGainDb = trackGain
                selectedPeak = trackPeak ?? albumPeak
                actualMode = .track
            } else if let albumGain = gain(track.replayGainAlbumDb) {
                selectedGainDb = albumGain
                selectedPeak = albumPeak ?? trackPeak
                actualMode = .album
            } else {
                selectedGainDb = nil
                selectedPeak = trackPeak ?? albumPeak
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

        let quieterDb = SurroundMixLevel.quieterDb(channels: channels)
        if !usedNonRG, quieterDb > 0 {
            // The limiter catches the few places where all channels are loud together. Without it, only as far as nothing clips.
            effectiveDb = settings.preventClipping ? effectiveDb + quieterDb : max(effectiveDb, min(effectiveDb + quieterDb, 0))
            linear = pow(10.0, effectiveDb / 20.0)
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
        isSequentialAlbumPlayback: Bool,
        nextPlaysInAlbum: Bool? = nil,
        channels: (from: Int, to: Int) = (2, 2)
    ) -> Float {
        func gain(_ track: Track, _ channels: Int, _ playsInAlbum: Bool) -> Float {
            let result = compute(track: track, settings: settings, isSequentialAlbumPlayback: playsInAlbum, channels: channels)
            return result.isActive ? result.linearGain : 1.0
        }
        let outgoing = gain(current, channels.from, isSequentialAlbumPlayback)
        guard outgoing > 1e-6 else { return 1.0 }
        let ratio = gain(next, channels.to, nextPlaysInAlbum ?? isSequentialAlbumPlayback) / outgoing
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
            lookaheadReset.store(1, ordering: .releasing)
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

    /// After a jump: the audio thread drops the last millisecond of the place before, which the limiter still holds back.
    func forgetHeldAudio() { lookaheadReset.store(1, ordering: .releasing) }

    public func resetImmediate() {
        limiterGainReduction = 1.0
        limiterHoldRemaining = 0
        lookaheadReset.store(1, ordering: .releasing)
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
    ///   - rampFrames: length of that ramp.
    public func applyOnAudioThread(
        linearGain: Float,
        bypassed: Bool,
        preventClipping: Bool,
        sampleRate: Double,
        framesBefore: Int = 0,
        afterCrossfade: Bool = false,
        rampFrames: Int = 128
    ) {
        framesBeforeNewGain = max(0, framesBefore)
        stepsToNewGain = afterCrossfade
        let clampedRate = max(8000.0, sampleRate)
        self.isBypassed = bypassed
        self.targetGain = bypassed ? 1.0 : max(0.0, linearGain)
        self.limiterEnabled = preventClipping
        nextRampFrames = max(1, rampFrames)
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
            nextRampFrames = Int((0.010 * stagedSampleRate).rounded())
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

        if abs(currentGain - target) <= 1e-6 {
            currentGain = target
            rampFramesLeft = 0
        } else if rampFramesLeft == 0 || rampTarget != target {
            rampStart = currentGain
            rampTarget = target
            rampFrames = nextRampFrames
            rampFramesLeft = nextRampFrames
        }

        for i in start..<frameCount {
            if rampFramesLeft > 0 {
                rampFramesLeft -= 1
                let share = roundedFade(1 - Float(rampFramesLeft) / Float(rampFrames))
                currentGain = rampFramesLeft == 0 ? target : rampStart + (target - rampStart) * share
            }
            left[i] *= currentGain
            right[i] *= currentGain
        }
    }

    /// Runs the stereo-linked soft-knee limiter LAST in the DSP chain (after EQ and Crossfeed).
    /// Only engages when `preventClipping` is enabled AND (net ReplayGain gain > 0 dB OR `dspActive` is true).
    ///
    /// The gain comes from the true peak, which lies between the samples and is only known a few samples later. The sound
    /// is therefore held back by `TruePeakLookahead.delay` frames (about 1 ms), which also lets the gain go down before a
    /// peak instead of jumping. Going into and out of the delay is a short blend, so nothing clicks or is skipped.
    public func processLimiterStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dspActive: Bool = false
    ) {
        guard frameCount > 0 else { return }
        syncNonBlocking()
        if lookaheadReset.load(ordering: .acquiring) != 0 {
            lookaheadReset.store(0, ordering: .releasing)
            lookahead.stop()
        }

        let hasPositiveNetGain = (!isBypassed && targetGain > 1.0001) || (currentGain > 1.0001)
        let wanted = limiterEnabled && (hasPositiveNetGain || dspActive)
        if !wanted {
            limiterGainReduction = 1.0
            limiterHoldRemaining = 0
            guard lookahead.blend > 0 else {
                lookahead.stop()
                return
            }
        }

        var offset = 0
        while offset < frameCount {
            let count = min(TruePeakLookahead.blockSize, frameCount - offset)
            limitBlock(left: left + offset, right: right + offset, count: count, wanted: wanted)
            offset += count
        }
        if !wanted, lookahead.blend == 0 { lookahead.stop() }
    }

    private func limitBlock(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        count: Int,
        wanted: Bool
    ) {
        let ahead = lookahead
        ahead.load(left: left, right: right, count: count)
        var envelope = ahead.envelope
        var hold = ahead.hold

        for i in 0..<count {
            envelope = advanceLimiter(peak: ahead.peaks[i], gain: envelope, hold: &hold)
            let gain = ahead.smoothedGain(envelope)
            // The gain never exceeds what the loudest sample allows; the clamp is for rounding only.
            let lateLeft = max(-Self.ceiling, min(Self.ceiling, ahead.left[i] * gain))
            let lateRight = max(-Self.ceiling, min(Self.ceiling, ahead.right[i] * gain))
            if wanted, ahead.blend == TruePeakLookahead.blendFrames {
                left[i] = lateLeft
                right[i] = lateRight
                continue
            }

            // Going in or out of the delay: the undelayed sound, limited by its samples, fades to or from the delayed one.
            var directLeft = left[i]
            var directRight = right[i]
            if wanted {
                limiterGainReduction = advanceLimiter(
                    peak: max(abs(directLeft), abs(directRight)),
                    gain: limiterGainReduction,
                    hold: &limiterHoldRemaining
                )
                directLeft = max(-Self.ceiling, min(Self.ceiling, directLeft * limiterGainReduction))
                directRight = max(-Self.ceiling, min(Self.ceiling, directRight * limiterGainReduction))
            }
            ahead.advanceBlend(towardDelay: wanted)
            let share = roundedFade(Float(ahead.blend) / Float(TruePeakLookahead.blendFrames))
            left[i] = directLeft + (lateLeft - directLeft) * share
            right[i] = directRight + (lateRight - directRight) * share
        }

        ahead.envelope = envelope
        ahead.hold = hold
        ahead.finish(count: count)
        if ahead.blend == TruePeakLookahead.blendFrames {
            limiterGainReduction = 1.0
            limiterHoldRemaining = 0
        }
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

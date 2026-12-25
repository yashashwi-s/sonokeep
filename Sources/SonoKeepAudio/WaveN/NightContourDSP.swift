import Foundation
import os
import SonoKeepCore

/// Real-time-safe ISO 226:2023 dynamic equal-loudness compensation DSP ("Night Contour").
///
/// Uses two cascaded Direct Form II Transposed double-precision stereo biquad shelf stages:
/// - a low shelf that adds `settings.computedBassBoostDb` at 80 Hz
/// - a high shelf that adds `settings.computedTrebleBoostDb` at 10 kHz
///
/// Audio-thread guarantees:
/// - Zero heap allocations, zero blocking locks (`os_unfair_lock_trylock`), zero Swift ARC/ObjC.
/// - Immediate zero-CPU bit-identical bypass via atomic flag whenever `!settings.isEnabled`,
///   `isProtectedBypassed`, or `max(abs(bass), abs(treble)) <= 0.05` dB.
/// - Smooth convex coefficient interpolation inside the Jury stability triangle on parameter changes.
public final class NightContourDSP: @unchecked Sendable {
    public static let bypassThresholdDb: Double = 0.05

    private var lock = os_unfair_lock_s()
    private var settings: NightContourSettings = NightContourSettings()
    private var sampleRate: Double
    private var isProtectedBypassed: Bool = false

    // Staged coefficients refreshed only on control-thread updates
    private var stagedLowShelf: BiquadCoefficients = .identity
    private var stagedHighShelf: BiquadCoefficients = .identity
    private var stagedVersion: UInt64 = 0
    private var pendingReset: Bool = false

    // Wait-free atomic short-circuit for zero-CPU bit-identical passthrough
    private let activeFlag = CompatAtomicBool(false)
    /// Set while the audio thread still moves back to the untouched signal after switching off.
    private let leavingFlag = CompatAtomicBool(false)

    // Audio-thread-exclusive filter state
    private var audioVersion: UInt64 = 0
    private var lowShelfFilter = StereoBiquadFilter(coefficients: .identity)
    private var highShelfFilter = StereoBiquadFilter(coefficients: .identity)
    private var wasBypassedOnAudioThread: Bool = true

    public init(sampleRate: Double = 48_000.0) {
        self.sampleRate = max(8_000.0, sampleRate.isFinite ? sampleRate : 48_000.0)
    }

    /// Wait-free indicator of whether Night Contour is actively filtering on the audio thread.
    public var isAudioThreadActive: Bool {
        activeFlag.load(ordering: .acquiring)
    }

    /// True while `processStereo` still changes the signal, including the short move after switching off.
    var isAudioThreadEngaged: Bool {
        activeFlag.load(ordering: .acquiring) || leavingFlag.load(ordering: .acquiring)
    }

    public var currentSettings: NightContourSettings {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return settings
    }

    public var currentSampleRate: Double {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return sampleRate
    }

    public func configure(_ newSettings: NightContourSettings) {
        os_unfair_lock_lock(&lock)
        self.settings = newSettings
        recomputeLocked()
        os_unfair_lock_unlock(&lock)
    }

    public func setSampleRate(_ rate: Double) {
        let clamped = max(8_000.0, rate.isFinite ? rate : 48_000.0)
        os_unfair_lock_lock(&lock)
        if abs(sampleRate - clamped) > 0.5 {
            sampleRate = clamped
            recomputeLocked()
        }
        os_unfair_lock_unlock(&lock)
    }

    public func setProtectedOutputBypass(_ bypassed: Bool) {
        os_unfair_lock_lock(&lock)
        if isProtectedBypassed != bypassed {
            isProtectedBypassed = bypassed
            recomputeLocked()
        }
        os_unfair_lock_unlock(&lock)
    }

    /// Requests filter state clearing on the next audio-thread pass (e.g. after seek).
    public func reset() {
        os_unfair_lock_lock(&lock)
        pendingReset = true
        os_unfair_lock_unlock(&lock)
    }

    /// Immediately synchronizes staged coefficients and clears delay state (intended for quiescent reset / tests).
    public func resetImmediate() {
        os_unfair_lock_lock(&lock)
        let low = stagedLowShelf
        let high = stagedHighShelf
        let version = stagedVersion
        let active = activeFlag.load(ordering: .acquiring)
        pendingReset = false
        os_unfair_lock_unlock(&lock)

        lowShelfFilter.coefficients = low
        highShelfFilter.coefficients = high
        lowShelfFilter.reset()
        highShelfFilter.reset()
        audioVersion = version
        wasBypassedOnAudioThread = !active
        leavingFlag.store(false, ordering: .releasing)
    }

    /// Evaluates the combined analytic magnitude response (in dB) at `frequencyHz` for curves and tests.
    public func magnitudeResponseDb(atFrequencyHz frequencyHz: Double) -> Double {
        os_unfair_lock_lock(&lock)
        let active = activeFlag.load(ordering: .acquiring)
        let low = stagedLowShelf
        let high = stagedHighShelf
        let sr = sampleRate
        os_unfair_lock_unlock(&lock)

        guard active else { return 0.0 }
        return low.magnitudeResponseDb(atFrequencyHz: frequencyHz, sampleRate: sr)
            + high.magnitudeResponseDb(atFrequencyHz: frequencyHz, sampleRate: sr)
    }

    private func recomputeLocked() {
        let bass = settings.computedBassBoostDb.isFinite ? settings.computedBassBoostDb : 0.0
        let treble = settings.computedTrebleBoostDb.isFinite ? settings.computedTrebleBoostDb : 0.0
        let shouldActivate = !isProtectedBypassed
            && settings.isEnabled
            && max(abs(bass), abs(treble)) > Self.bypassThresholdDb

        if shouldActivate {
            stagedLowShelf = abs(bass) > Self.bypassThresholdDb
                ? BiquadCoefficients.design(
                    type: .lowShelf,
                    frequencyHz: NightContourSettings.lowShelfFrequencyHz,
                    sampleRate: sampleRate,
                    gainDb: bass * NightContourSettings.lowShelfGainPerBoost,
                    q: NightContourSettings.lowShelfQ
                )
                : .identity
            stagedHighShelf = abs(treble) > Self.bypassThresholdDb
                ? BiquadCoefficients.design(
                    type: .highShelf,
                    frequencyHz: NightContourSettings.highShelfFrequencyHz,
                    sampleRate: sampleRate,
                    gainDb: treble * NightContourSettings.highShelfGainPerBoost,
                    q: NightContourSettings.highShelfQ
                )
                : .identity
        } else {
            stagedLowShelf = .identity
            stagedHighShelf = .identity
        }

        stagedVersion &+= 1
        if isProtectedBypassed {
            leavingFlag.store(false, ordering: .releasing) // untouched from the very next buffer
        } else if !shouldActivate, activeFlag.load(ordering: .acquiring) {
            leavingFlag.store(true, ordering: .releasing)
        }
        activeFlag.store(shouldActivate, ordering: .releasing)
    }

    /// Processes stereo PCM buffers in-place on the real-time audio render thread with zero allocations.
    /// Short-circuits immediately with zero arithmetic when bypassed or at reference listening SPL.
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        guard isAudioThreadEngaged else {
            wasBypassedOnAudioThread = true
            return
        }

        if os_unfair_lock_trylock(&lock) {
            if pendingReset {
                lowShelfFilter.reset()
                highShelfFilter.reset()
                pendingReset = false
            }

            if stagedVersion != audioVersion {
                let targetLow = stagedLowShelf
                let targetHigh = stagedHighShelf
                let sr = sampleRate
                audioVersion = stagedVersion
                os_unfair_lock_unlock(&lock)

                let rampFrames = max(2, Int((0.030 * sr).rounded()))
                if wasBypassedOnAudioThread {
                    lowShelfFilter.reset()
                    highShelfFilter.reset()
                    // Flat, but already with the poles of the target: moving the poles too is heard as a low bump.
                    lowShelfFilter.coefficients = targetLow.flattened
                    highShelfFilter.coefficients = targetHigh.flattened
                    lowShelfFilter.setTargetCoefficients(targetLow, rampFrames: rampFrames)
                    highShelfFilter.setTargetCoefficients(targetHigh, rampFrames: rampFrames)
                    wasBypassedOnAudioThread = false
                } else {
                    lowShelfFilter.setTargetCoefficients(targetLow, rampFrames: rampFrames)
                    highShelfFilter.setTargetCoefficients(targetHigh, rampFrames: rampFrames)
                }
            } else {
                os_unfair_lock_unlock(&lock)
                wasBypassedOnAudioThread = false
            }
        }

        lowShelfFilter.processStereo(left: left, right: right, frameCount: frameCount)
        highShelfFilter.processStereo(left: left, right: right, frameCount: frameCount)
        if !activeFlag.load(ordering: .acquiring), !lowShelfFilter.isSmoothing, !highShelfFilter.isSmoothing,
           lowShelfFilter.activeCoefficients.isIdentity, highShelfFilter.activeCoefficients.isIdentity {
            leavingFlag.store(false, ordering: .releasing)
        }
    }
}

import Foundation
import os
import SonoKeepCore

/// Authentic Bauer Stereophonic-to-Binaural (`BS2B`) headphone crossfeed DSP.
///
/// Implements the BS2B acoustic model:
/// - Low-passed contralateral crossfeed at `cutoffHz` attenuated by `feedLevelDb`
/// - Complementary ipsilateral high-shelf equalization with a frequency-dependent delayed mono sum
/// - Realistic ~250 µs interaural time delay (ITD) on the crossfed signal
///
/// Matches `.default` (700 Hz / 4.5 dB), `.cmoy` (700 Hz / 6.0 dB), `.jmeier` (650 Hz / 9.5 dB), and `.off`.
public final class CrossfeedDSP: @unchecked Sendable {
    private static let maxDelaySamples = 256 // Handles up to ~1 MHz sample rate at 250 us
    private static let itdSeconds = 0.00025  // 250 us acoustic head-width delay
    private static let dryScratchCapacity = 4096
    private static let bypassCrossfadeSeconds = 0.015

    private struct Coefficients {
        var isEnabled: Bool = false
        var sampleRate: Double = 44100.0
        var pole: Double = 0.0        // Low-pass feedback pole p = exp(-2*pi*fc/fs)
        var oneMinusPole: Double = 1.0
        var norm: Double = 1.0        // 1 / (1 + gCross)
        var gCross: Double = 0.0      // 10^(-feedDb / 20)
        var delaySamples: Int = 0
    }

    private var lock = os_unfair_lock_s()
    private var _preset: CrossfeedPreset = .off
    private var _sampleRate: Double = 44100.0
    private var staged = Coefficients()
    private var stagedVersion: UInt64 = 0
    private var pendingReset: Bool = false

    // Audio-thread-exclusive filter & delay state (pre-allocated once, zero RT allocations)
    private var audioVersion: UInt64 = 0
    private var active = Coefficients()
    private var lpL: Double = 0.0
    private var lpR: Double = 0.0
    private var delayLineL: [Double]
    private var delayLineR: [Double]
    private var delayWriteIndex: Int = 0
    private var bypassMix: Float = 0.0
    private var targetBypassMix: Float = 0.0
    private var dryScratchL: [Float]
    private var dryScratchR: [Float]

    public init(preset: CrossfeedPreset = .off, sampleRate: Double = 44100.0) {
        self._preset = preset
        self._sampleRate = max(8000.0, sampleRate)
        self.delayLineL = Array(repeating: 0.0, count: Self.maxDelaySamples)
        self.delayLineR = Array(repeating: 0.0, count: Self.maxDelaySamples)
        self.dryScratchL = Array(repeating: 0.0, count: Self.dryScratchCapacity)
        self.dryScratchR = Array(repeating: 0.0, count: Self.dryScratchCapacity)
        recomputeLocked()
        // Sync immediately for offline/unit-test consumers before first render
        self.active = self.staged
        self.audioVersion = self.stagedVersion
        self.bypassMix = self.active.isEnabled ? 1.0 : 0.0
        self.targetBypassMix = self.bypassMix
    }

    public var preset: CrossfeedPreset {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _preset
        }
        set {
            os_unfair_lock_lock(&lock)
            if _preset != newValue {
                _preset = newValue
                recomputeLocked()
            }
            os_unfair_lock_unlock(&lock)
        }
    }

    public var sampleRate: Double {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _sampleRate
        }
        set {
            let clamped = max(8000.0, newValue)
            os_unfair_lock_lock(&lock)
            if abs(_sampleRate - clamped) > 0.5 {
                _sampleRate = clamped
                recomputeLocked()
            }
            os_unfair_lock_unlock(&lock)
        }
    }

    public var isActive: Bool {
        preset != .off
    }

    /// Lock-free audio-thread state check for post-DSP limiter gating (only call from the real-time render thread).
    internal var isAudioThreadActive: Bool {
        active.isEnabled || bypassMix > 1e-6
    }

    public func configure(preset: CrossfeedPreset, sampleRate: Double) {
        os_unfair_lock_lock(&lock)
        _preset = preset
        _sampleRate = max(8000.0, sampleRate)
        recomputeLocked()
        os_unfair_lock_unlock(&lock)
    }

    public func reset() {
        os_unfair_lock_lock(&lock)
        pendingReset = true
        os_unfair_lock_unlock(&lock)
    }

    public func resetImmediate() {
        clearDelayLines()
        os_unfair_lock_lock(&lock)
        active = staged
        audioVersion = stagedVersion
        bypassMix = active.isEnabled ? 1.0 : 0.0
        targetBypassMix = bypassMix
        pendingReset = false
        os_unfair_lock_unlock(&lock)
    }

    private func clearDelayLines() {
        lpL = 0.0
        lpR = 0.0
        delayWriteIndex = 0
        for i in 0..<Self.maxDelaySamples {
            delayLineL[i] = 0.0
            delayLineR[i] = 0.0
        }
    }

    private func recomputeLocked() {
        var c = Coefficients()
        c.sampleRate = _sampleRate
        if _preset == .off {
            c.isEnabled = false
        } else {
            let fc = _preset.cutoffHz
            let feedDb = _preset.feedLevelDb
            let p = exp(-2.0 * Double.pi * fc / _sampleRate)
            let gCross = pow(10.0, -feedDb / 20.0)
            let norm = 1.0 / (1.0 + gCross)
            let delay = min(Self.maxDelaySamples - 1, max(1, Int((Self.itdSeconds * _sampleRate).rounded())))

            c.isEnabled = true
            c.pole = p
            c.oneMinusPole = 1.0 - p
            c.gCross = gCross
            c.norm = norm
            c.delaySamples = delay
        }
        staged = c
        stagedVersion &+= 1
    }

    @inline(__always)
    private func syncNonBlocking() {
        guard os_unfair_lock_trylock(&lock) else { return }
        defer { os_unfair_lock_unlock(&lock) }

        if pendingReset {
            clearDelayLines()
            pendingReset = false
        }

        if stagedVersion != audioVersion {
            let wasEnabled = active.isEnabled
            let nowEnabled = staged.isEnabled
            audioVersion = stagedVersion

            if !nowEnabled && wasEnabled {
                // Keep filter/delay coefficients intact while dry/wet crossfades smoothly to 0.0 over 15 ms
                active.isEnabled = false
                active.sampleRate = staged.sampleRate
                targetBypassMix = 0.0
            } else if nowEnabled {
                if !wasEnabled && bypassMix <= 1e-6 {
                    clearDelayLines()
                }
                active = staged
                targetBypassMix = 1.0
            } else {
                active.sampleRate = staged.sampleRate
                targetBypassMix = 0.0
            }
        }
    }

    @inline(__always)
    private func processWetStereoInPlace(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        let p = active.pole
        let oneMinusP = active.oneMinusPole
        let gCross = active.gCross
        let norm = active.norm
        let delay = active.delaySamples
        let mask = Self.maxDelaySamples - 1

        var stateL = lpL
        var stateR = lpR
        var writeIdx = delayWriteIndex

        for i in 0..<frameCount {
            let xL = Double(left[i])
            let xR = Double(right[i])

            // 1st-order low-pass of each channel for crossfeed & complementary high-shelf
            stateL = oneMinusP * xL + p * stateL
            stateR = oneMinusP * xR + p * stateR

            // Direct ipsilateral path with complementary high-shelf boost:
            // H_dir(z) = norm * (1 + gCross * (1 - LP(z)))
            let dirL = norm * (xL + gCross * (xL - stateL))
            let dirR = norm * (xR + gCross * (xR - stateR))

            // Contralateral crossfeed path with low-pass + interaural delay:
            // H_cross(z) = norm * gCross * LP(z) * z^(-D)
            let crossL = norm * gCross * stateL
            let crossR = norm * gCross * stateR

            delayLineL[writeIdx] = crossL
            delayLineR[writeIdx] = crossR
            let readIdx = (writeIdx - delay) & mask
            let delayedCrossFromL = delayLineL[readIdx]
            let delayedCrossFromR = delayLineR[readIdx]
            writeIdx = (writeIdx + 1) & mask

            left[i] = Float(dirL + delayedCrossFromR)
            right[i] = Float(dirR + delayedCrossFromL)
        }

        lpL = abs(stateL) < 1e-24 ? 0.0 : stateL
        lpR = abs(stateR) < 1e-24 ? 0.0 : stateR
        delayWriteIndex = writeIdx
    }

    /// Processes de-interleaved stereo audio in-place on the real-time audio thread.
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        syncNonBlocking()

        if !active.isEnabled && bypassMix <= 1e-6 && targetBypassMix <= 1e-6 {
            return
        }

        if active.isEnabled && bypassMix >= 1.0 - 1e-6 && targetBypassMix >= 1.0 - 1e-6 {
            bypassMix = 1.0
            processWetStereoInPlace(left: left, right: right, frameCount: frameCount)
            return
        }

        // Click-free 15 ms dry/wet bypass crossfade using pre-allocated scratch buffers
        let fadeStep = Float(1.0 / max(1.0, Self.bypassCrossfadeSeconds * active.sampleRate))
        var offset = 0
        var remaining = frameCount

        while remaining > 0 {
            let chunk = min(remaining, Self.dryScratchCapacity)
            let lPtr = left.advanced(by: offset)
            let rPtr = right.advanced(by: offset)

            dryScratchL.withUnsafeMutableBufferPointer { dL in
                dryScratchR.withUnsafeMutableBufferPointer { dR in
                    dL.baseAddress!.update(from: lPtr, count: chunk)
                    dR.baseAddress!.update(from: rPtr, count: chunk)

                    processWetStereoInPlace(left: lPtr, right: rPtr, frameCount: chunk)

                    var mix = bypassMix
                    let target = targetBypassMix
                    for i in 0..<chunk {
                        if mix < target {
                            mix = min(target, mix + fadeStep)
                        } else if mix > target {
                            mix = max(target, mix - fadeStep)
                        }
                        let dryGain = 1.0 - mix
                        lPtr[i] = dL[i] * dryGain + lPtr[i] * mix
                        rPtr[i] = dR[i] * dryGain + rPtr[i] * mix
                    }
                    bypassMix = mix
                }
            }

            offset += chunk
            remaining -= chunk
        }

        if !active.isEnabled && bypassMix <= 1e-6 {
            bypassMix = 0.0
            clearDelayLines()
        }
    }

    @inline(__always)
    private func processWetInterleavedInPlace(
        _ buffer: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int
    ) {
        let p = active.pole
        let oneMinusP = active.oneMinusPole
        let gCross = active.gCross
        let norm = active.norm
        let delay = active.delaySamples
        let mask = Self.maxDelaySamples - 1

        var stateL = lpL
        var stateR = lpR
        var writeIdx = delayWriteIndex

        for i in 0..<frameCount {
            let base = i * channels
            let xL = Double(buffer[base])
            let xR = Double(buffer[base + 1])

            stateL = oneMinusP * xL + p * stateL
            stateR = oneMinusP * xR + p * stateR

            let dirL = norm * (xL + gCross * (xL - stateL))
            let dirR = norm * (xR + gCross * (xR - stateR))

            delayLineL[writeIdx] = norm * gCross * stateL
            delayLineR[writeIdx] = norm * gCross * stateR
            let readIdx = (writeIdx - delay) & mask
            let delayedCrossFromL = delayLineL[readIdx]
            let delayedCrossFromR = delayLineR[readIdx]
            writeIdx = (writeIdx + 1) & mask

            buffer[base] = Float(dirL + delayedCrossFromR)
            buffer[base + 1] = Float(dirR + delayedCrossFromL)
        }

        lpL = abs(stateL) < 1e-24 ? 0.0 : stateL
        lpR = abs(stateR) < 1e-24 ? 0.0 : stateR
        delayWriteIndex = writeIdx
    }

    /// Processes interleaved stereo audio in-place on the real-time audio thread.
    public func processInterleaved(
        _ buffer: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int = 2
    ) {
        guard frameCount > 0, channels >= 2 else { return }
        syncNonBlocking()

        if !active.isEnabled && bypassMix <= 1e-6 && targetBypassMix <= 1e-6 {
            return
        }

        if active.isEnabled && bypassMix >= 1.0 - 1e-6 && targetBypassMix >= 1.0 - 1e-6 {
            bypassMix = 1.0
            processWetInterleavedInPlace(buffer, frameCount: frameCount, channels: channels)
            return
        }

        let fadeStep = Float(1.0 / max(1.0, Self.bypassCrossfadeSeconds * active.sampleRate))
        var offset = 0
        var remaining = frameCount

        while remaining > 0 {
            let chunk = min(remaining, Self.dryScratchCapacity)
            let ptr = buffer.advanced(by: offset * channels)

            dryScratchL.withUnsafeMutableBufferPointer { dL in
                dryScratchR.withUnsafeMutableBufferPointer { dR in
                    for i in 0..<chunk {
                        let base = i * channels
                        dL[i] = ptr[base]
                        dR[i] = ptr[base + 1]
                    }

                    processWetInterleavedInPlace(ptr, frameCount: chunk, channels: channels)

                    var mix = bypassMix
                    let target = targetBypassMix
                    for i in 0..<chunk {
                        if mix < target {
                            mix = min(target, mix + fadeStep)
                        } else if mix > target {
                            mix = max(target, mix - fadeStep)
                        }
                        let dryGain = 1.0 - mix
                        let base = i * channels
                        ptr[base] = dL[i] * dryGain + ptr[base] * mix
                        ptr[base + 1] = dR[i] * dryGain + ptr[base + 1] * mix
                    }
                    bypassMix = mix
                }
            }

            offset += chunk
            remaining -= chunk
        }

        if !active.isEnabled && bypassMix <= 1e-6 {
            bypassMix = 0.0
            clearDelayLines()
        }
    }
}

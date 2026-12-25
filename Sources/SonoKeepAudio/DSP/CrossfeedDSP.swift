import Foundation
import os
import SonoKeepCore

/// bs2b headphone crossfeed. The filter itself is defined once in `BS2BFilter`.
///
/// Presets: `.default` (700 Hz / 4.5 dB), `.cmoy` (700 Hz / 6.0 dB), `.jmeier` (650 Hz / 9.5 dB), and `.off`.
public final class CrossfeedDSP: @unchecked Sendable {
    private static let dryScratchCapacity = 4096
    private static let bypassCrossfadeSeconds = 0.015

    private struct Coefficients {
        var isEnabled: Bool = false
        var isProtected: Bool = false
        var sampleRate: Double = 44100.0
        var filter = BS2BFilter(cutoffHz: 700, feedLevelDb: 4.5, sampleRate: 44_100)
    }

    /// One channel's filter memory.
    private struct ChannelState {
        var cross: Double = 0.0
        var direct: Double = 0.0
        var previousInput: Double = 0.0

        @inline(__always)
        mutating func advance(_ x: Double, _ f: BS2BFilter) {
            cross = f.crossInput * x + f.crossPole * cross
            direct = f.directInput * x + f.directPrevious * previousInput + f.directPole * direct
            previousInput = x
        }

        mutating func settle() {
            cross = settledFilterState(cross)
            direct = settledFilterState(direct)
            previousInput = settledFilterState(previousInput)
        }
    }

    private var lock = os_unfair_lock_s()
    private var _preset: CrossfeedPreset = .off
    private var _isProtectedBypassed: Bool = false
    private var _sampleRate: Double = 44100.0
    private var staged = Coefficients()
    private var stagedVersion: UInt64 = 0
    private var pendingReset: Bool = false

    // Audio-thread-exclusive filter & delay state (pre-allocated once, zero RT allocations)
    private var audioVersion: UInt64 = 0
    private var active = Coefficients()
    private var stateL = ChannelState()
    private var stateR = ChannelState()
    // The strength before a change plays on while the new one fades in; switching at once is heard as a tick.
    private var leavingFilter = BS2BFilter(cutoffHz: 700, feedLevelDb: 4.5, sampleRate: 44_100)
    private var leavingL = ChannelState()
    private var leavingR = ChannelState()
    /// Share of the new strength; 1 when no change is under way.
    private var changeMix: Float = 1.0
    private var bypassMix: Float = 0.0
    private var targetBypassMix: Float = 0.0
    private var dryScratchL: [Float]
    private var dryScratchR: [Float]

    public init(preset: CrossfeedPreset = .off, sampleRate: Double = 44100.0) {
        self._preset = preset
        self._sampleRate = max(8000.0, sampleRate)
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

    public func setProtectedOutputBypass(_ bypassed: Bool) {
        os_unfair_lock_lock(&lock)
        if _isProtectedBypassed != bypassed {
            _isProtectedBypassed = bypassed
            recomputeLocked()
        }
        os_unfair_lock_unlock(&lock)
    }

    public var isActive: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return !_isProtectedBypassed && _preset != .off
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
        clearFilterState()
        os_unfair_lock_lock(&lock)
        active = staged
        audioVersion = stagedVersion
        bypassMix = active.isEnabled ? 1.0 : 0.0
        targetBypassMix = bypassMix
        pendingReset = false
        os_unfair_lock_unlock(&lock)
    }

    private func clearFilterState() {
        stateL = ChannelState()
        stateR = ChannelState()
        changeMix = 1.0
    }

    private func recomputeLocked() {
        var c = Coefficients()
        c.sampleRate = _sampleRate
        c.isProtected = _isProtectedBypassed
        if _isProtectedBypassed || _preset == .off {
            c.isEnabled = false
        } else {
            c.isEnabled = true
            c.filter = BS2BFilter(cutoffHz: _preset.cutoffHz, feedLevelDb: _preset.feedLevelDb, sampleRate: _sampleRate)
        }
        staged = c
        stagedVersion &+= 1
    }

    @inline(__always)
    private func syncNonBlocking() {
        guard os_unfair_lock_trylock(&lock) else { return }
        defer { os_unfair_lock_unlock(&lock) }

        if pendingReset {
            clearFilterState()
            pendingReset = false
        }

        if stagedVersion != audioVersion, staged.isProtected {
            // Protected output must be untouched from the very next buffer, so nothing fades out into it.
            active = staged
            audioVersion = stagedVersion
            bypassMix = 0.0
            targetBypassMix = 0.0
            clearFilterState()
            return
        }

        // A change that arrives while the last one still fades in waits for its end, at most 15 ms.
        if stagedVersion != audioVersion, changeMix >= 1.0 {
            let wasEnabled = active.isEnabled
            let nowEnabled = staged.isEnabled
            audioVersion = stagedVersion

            if !nowEnabled && wasEnabled {
                // Keep the filter coefficients intact while dry/wet crossfades smoothly to 0.0 over 15 ms
                active.isEnabled = false
                active.sampleRate = staged.sampleRate
                targetBypassMix = 0.0
            } else if nowEnabled {
                if !wasEnabled && bypassMix <= 1e-6 {
                    clearFilterState()
                } else if active.filter != staged.filter {
                    leavingFilter = active.filter
                    leavingL = stateL
                    leavingR = stateR
                    changeMix = 0.0
                }
                active = staged
                targetBypassMix = 1.0
            } else {
                active.sampleRate = staged.sampleRate
                targetBypassMix = 0.0
            }
        }
    }

    /// `stride` is 1 for separate channel buffers and the channel count for interleaved audio.
    @inline(__always)
    private func processWetInPlace(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        stride: Int,
        frameCount: Int
    ) {
        let f = active.filter
        var l = stateL
        var r = stateR
        var index = 0
        var remaining = frameCount
        if changeMix < 1.0 {
            let step = Float(1.0 / max(1.0, Self.bypassCrossfadeSeconds * active.sampleRate))
            let old = leavingFilter
            while remaining > 0, changeMix < 1.0 {
                changeMix = min(1.0, changeMix + step)
                let share = roundedFade(changeMix)
                let x = Double(left[index])
                let y = Double(right[index])
                l.advance(x, f)
                r.advance(y, f)
                leavingL.advance(x, old)
                leavingR.advance(y, old)
                let oldLeft = Float(old.gain * (leavingL.direct + leavingR.cross))
                let oldRight = Float(old.gain * (leavingR.direct + leavingL.cross))
                left[index] = oldLeft + (Float(f.gain * (l.direct + r.cross)) - oldLeft) * share
                right[index] = oldRight + (Float(f.gain * (r.direct + l.cross)) - oldRight) * share
                index += stride
                remaining -= 1
            }
        }
        for _ in 0..<remaining {
            l.advance(Double(left[index]), f)
            r.advance(Double(right[index]), f)
            left[index] = Float(f.gain * (l.direct + r.cross))
            right[index] = Float(f.gain * (r.direct + l.cross))
            index += stride
        }
        l.settle()
        r.settle()
        stateL = l
        stateR = r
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
            processWetInPlace(left: left, right: right, stride: 1, frameCount: frameCount)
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

                    processWetInPlace(left: lPtr, right: rPtr, stride: 1, frameCount: chunk)

                    var mix = bypassMix
                    let target = targetBypassMix
                    for i in 0..<chunk {
                        if mix < target {
                            mix = min(target, mix + fadeStep)
                        } else if mix > target {
                            mix = max(target, mix - fadeStep)
                        }
                        let share = roundedFade(mix)
                        let dryGain = 1.0 - share
                        lPtr[i] = dL[i] * dryGain + lPtr[i] * share
                        rPtr[i] = dR[i] * dryGain + rPtr[i] * share
                    }
                    bypassMix = mix
                }
            }

            offset += chunk
            remaining -= chunk
        }

        if !active.isEnabled && bypassMix <= 1e-6 {
            bypassMix = 0.0
            clearFilterState()
        }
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
            processWetInPlace(left: buffer, right: buffer.advanced(by: 1), stride: channels, frameCount: frameCount)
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

                    processWetInPlace(left: ptr, right: ptr.advanced(by: 1), stride: channels, frameCount: chunk)

                    var mix = bypassMix
                    let target = targetBypassMix
                    for i in 0..<chunk {
                        if mix < target {
                            mix = min(target, mix + fadeStep)
                        } else if mix > target {
                            mix = max(target, mix - fadeStep)
                        }
                        let share = roundedFade(mix)
                        let dryGain = 1.0 - share
                        let base = i * channels
                        ptr[base] = dL[i] * dryGain + ptr[base] * share
                        ptr[base + 1] = dR[i] * dryGain + ptr[base + 1] * share
                    }
                    bypassMix = mix
                }
            }

            offset += chunk
            remaining -= chunk
        }

        if !active.isEnabled && bypassMix <= 1e-6 {
            bypassMix = 0.0
            clearFilterState()
        }
    }
}

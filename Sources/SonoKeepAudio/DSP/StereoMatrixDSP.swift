import Foundation
import os
import SonoKeepCore

/// Real-time-safe Stereo Channel Matrix, Phase Polarity, Mid/Side Width & Headroom Management DSP.
///
/// Audio-thread guarantees:
/// - Zero allocations, non-blocking `os_unfair_lock_trylock`, immediate bypass short-circuit via atomic flag.
/// - Automatically bypassed on DoP / encoded passthrough streams.
public final class StereoMatrixDSP: @unchecked Sendable {
    /// Every setting together is two sums: each output side takes a share of the left and a share of the right input.
    private struct Shares: Equatable {
        var leftFromLeft: Float = 1
        var leftFromRight: Float = 0
        var rightFromLeft: Float = 0
        var rightFromRight: Float = 1

        static let untouched = Shares()

        init() {}

        init(_ settings: StereoMatrixSettings) {
            guard settings.isEffectivelyActive else { return }
            let headroom = powf(10.0, Float(settings.headroomDb) / 20.0)
            // The favoured side keeps its level, the other one follows a cosine down to silence.
            let balance = Float(settings.balance)
            let left = headroom * (balance > 0 ? cosf(balance * Float.pi * 0.5) : 1) * (settings.invertPolarityLeft ? -1 : 1)
            let right = headroom * (balance < 0 ? cosf(-balance * Float.pi * 0.5) : 1) * (settings.invertPolarityRight ? -1 : 1)
            // Mono is the mean of both sides, so it can never be louder than the louder one and never clips.
            let width = settings.monoDownmix ? 0 : Float(settings.stereoWidth)
            let own = 0.5 * (1 + width)
            let other = 0.5 * (1 - width)
            leftFromLeft = left * (settings.swapChannels ? other : own)
            leftFromRight = left * (settings.swapChannels ? own : other)
            rightFromLeft = right * (settings.swapChannels ? own : other)
            rightFromRight = right * (settings.swapChannels ? other : own)
        }

        func moved(toward target: Shares, by share: Float) -> Shares {
            var result = self
            result.leftFromLeft += (target.leftFromLeft - leftFromLeft) * share
            result.leftFromRight += (target.leftFromRight - leftFromRight) * share
            result.rightFromLeft += (target.rightFromLeft - rightFromLeft) * share
            result.rightFromRight += (target.rightFromRight - rightFromRight) * share
            return result
        }
    }

    /// Length of the move to new settings: 23 ms at 44.1 kHz, 5 ms at 192 kHz.
    private static let moveFrames = 1024

    private var lock = os_unfair_lock()
    private var settings: StereoMatrixSettings = StereoMatrixSettings()
    private var isProtectedBypassed: Bool = false
    private var staged = Shares.untouched

    private let activeFlag = CompatAtomicBool(false)
    /// Set while the audio thread still moves back to the untouched signal after switching off.
    private let leavingFlag = CompatAtomicBool(false)

    // Audio-thread-exclusive state
    private var start = Shares.untouched
    private var current = Shares.untouched
    private var target = Shares.untouched
    private var moveFramesLeft = 0
    private var hasPlayed = false

    public init() {}

    public var isAudioThreadActive: Bool {
        activeFlag.load(ordering: .acquiring)
    }

    /// True while `processStereo` still changes the signal, including the short move after switching off.
    var isAudioThreadEngaged: Bool {
        activeFlag.load(ordering: .acquiring) || leavingFlag.load(ordering: .acquiring)
    }

    public var currentSettings: StereoMatrixSettings {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return settings
    }

    public func setProtectedOutputBypass(_ bypassed: Bool) {
        os_unfair_lock_lock(&lock)
        isProtectedBypassed = bypassed
        activeFlag.store(!bypassed && settings.isEffectivelyActive, ordering: .releasing)
        // Protected output must be untouched from the very next buffer.
        if bypassed { leavingFlag.store(false, ordering: .releasing) }
        os_unfair_lock_unlock(&lock)
    }

    public func configure(_ newSettings: StereoMatrixSettings) {
        let clamped = StereoMatrixSettings(
            isEnabled: newSettings.isEnabled,
            balance: newSettings.balance,
            monoDownmix: newSettings.monoDownmix,
            swapChannels: newSettings.swapChannels,
            invertPolarityLeft: newSettings.invertPolarityLeft,
            invertPolarityRight: newSettings.invertPolarityRight,
            stereoWidth: newSettings.stereoWidth,
            headroomDb: newSettings.headroomDb
        )
        os_unfair_lock_lock(&lock)
        settings = clamped
        staged = Shares(clamped)
        let isActive = !isProtectedBypassed && clamped.isEffectivelyActive
        if !isActive, !isProtectedBypassed, activeFlag.load(ordering: .acquiring) {
            leavingFlag.store(true, ordering: .releasing)
        }
        activeFlag.store(isActive, ordering: .releasing)
        os_unfair_lock_unlock(&lock)
    }

    /// Processes stereo PCM buffers in-place on the audio render thread with zero allocations.
    /// New settings are reached over a short move, so neither a moving balance control nor a switch is heard as a tick.
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        guard isAudioThreadEngaged else {
            start = .untouched
            current = .untouched
            target = .untouched
            moveFramesLeft = 0
            hasPlayed = true
            return
        }
        // With the lock taken this block keeps the settings it has; the next one asks again.
        if os_unfair_lock_trylock(&lock) {
            let wanted = staged
            os_unfair_lock_unlock(&lock)
            if wanted != target {
                target = wanted
                start = current
                moveFramesLeft = Self.moveFrames
                if !hasPlayed {
                    current = wanted
                    moveFramesLeft = 0
                }
            }
        }
        hasPlayed = true

        let moving = min(frameCount, moveFramesLeft)
        for i in 0..<moving {
            moveFramesLeft -= 1
            current = moveFramesLeft == 0
                ? target
                : start.moved(toward: target, by: roundedFade(1 - Float(moveFramesLeft) / Float(Self.moveFrames)))
            Self.mix(current, &left[i], &right[i])
        }
        guard moving < frameCount else { return }
        if current == .untouched {
            if !activeFlag.load(ordering: .acquiring) { leavingFlag.store(false, ordering: .releasing) }
            return
        }
        let shares = current
        for i in moving..<frameCount { Self.mix(shares, &left[i], &right[i]) }
    }

    @inline(__always)
    private static func mix(_ shares: Shares, _ left: inout Float, _ right: inout Float) {
        let l = left
        let r = right
        left = l * shares.leftFromLeft + r * shares.leftFromRight
        right = l * shares.rightFromLeft + r * shares.rightFromRight
    }
}

/// Exports SonoKeep parametric/graphic EQ configurations to standard EqualizerAPO `ParametricEQ.txt` format
/// so audiophiles can share curves across macOS, Windows, Peace EQ, and AutoEQ tools.
public extension EQSettings {
    /// The ten sliders and the parametric bands as one list of filters, for formats that only know filters.
    var allBandsAsFilters: [EQBand] {
        let sliders = zip(EQPreset.graphicFrequenciesHz, graphicGainsDb).compactMap { frequency, gain in
            abs(gain) < 0.05 ? nil : EQBand(
                frequencyHz: frequency, gainDb: gain, q: EqualizerDSP.graphicBandQ, filterType: .peaking)
        }
        return sliders + parametricBands
    }
}

public enum EqualizerAPOExporter {
    public static func exportText(
        name: String,
        preampDb: Double,
        graphicGainsDb: [Double] = [],
        parametricBands: [EQBand] = []
    ) -> String {
        var lines: [String] = []
        // This header keeps the name when the file is imported again.
        lines.append("# Profile: \(name.components(separatedBy: .newlines).joined(separator: " "))")
        lines.append(String(format: "Preamp: %.2f dB", preampDb))

        var filterIndex = 1
        let graphicFreqs: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        for (i, gain) in graphicGainsDb.prefix(graphicFreqs.count).enumerated() where abs(gain) >= 0.05 {
            lines.append(
                String(
                    format: "Filter %d: ON PK Fc %.1f Hz Gain %.2f dB Q 1.41",
                    filterIndex,
                    graphicFreqs[i],
                    gain
                )
            )
            filterIndex += 1
        }

        for band in parametricBands {
            let state = band.isEnabled ? "ON" : "OFF"
            let code: String
            switch band.filterType {
            case .peaking: code = "PK"
            case .lowShelf: code = "LSC"
            case .highShelf: code = "HSC"
            case .lowPass: code = "LP"
            case .highPass: code = "HP"
            case .notch: code = "NO"
            case .bandPass: code = "BP"
            case .allPass: code = "AP"
            }
            switch band.filterType {
            case .lowPass, .highPass, .notch, .bandPass, .allPass:
                lines.append(
                    String(
                        format: "Filter %d: %@ %@ Fc %.1f Hz Q %.2f",
                        filterIndex, state, code, band.frequencyHz, band.q
                    )
                )
            case .peaking, .lowShelf, .highShelf:
                lines.append(
                    String(
                        format: "Filter %d: %@ %@ Fc %.1f Hz Gain %.2f dB Q %.2f",
                        filterIndex, state, code, band.frequencyHz, band.gainDb, band.q
                    )
                )
            }
            filterIndex += 1
        }

        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Real-Time Headroom Clipping Counter & Latching Clip LED

/// Snapshot of post-DSP headroom clipping telemetry produced wait-free by `ClippingDetector`.
public struct ClippingMetrics: Sendable, Hashable {
    public let clippedSampleCount: UInt64
    public let peakLinear: Float
    public let suggestedAttenuationDb: Double
    public let isClipped: Bool

    public static let zero = ClippingMetrics(
        clippedSampleCount: 0,
        peakLinear: 0.0,
        suggestedAttenuationDb: 0.0,
        isClipped: false
    )

    public init(
        clippedSampleCount: UInt64 = 0,
        peakLinear: Float = 0.0,
        suggestedAttenuationDb: Double = 0.0,
        isClipped: Bool = false
    ) {
        self.clippedSampleCount = clippedSampleCount
        self.peakLinear = peakLinear.isFinite ? max(0.0, peakLinear) : 0.0
        self.suggestedAttenuationDb = suggestedAttenuationDb.isFinite ? suggestedAttenuationDb : 0.0
        self.isClipped = isClipped
    }
}

/// Wait-free, zero-allocation real-time post-DSP headroom clipping detector and latching peak tracker.
///
/// Audio-thread guarantees:
/// - ZERO locks, ZERO heap allocations, ZERO Swift ARC/ObjC calls in `observeStereo(...)`.
/// - Counts individual stereo samples with `abs(sample) > 1.0`, tracks peak linear overshoot,
///   and recommends headroom attenuation `-(20 * log10(peakLinear) + 0.5)` dB when `peakLinear > 1.0`.
public final class ClippingDetector: @unchecked Sendable {
    private let clippedSampleCountAtom = CompatAtomicUInt64(0)
    private let peakLinearBitsAtom = CompatAtomicUInt64(UInt64(Float(0.0).bitPattern))
    private let resetPending = CompatAtomicBool(false)

    // Audio-thread-exclusive latching accumulators
    private var audioClippedCount: UInt64 = 0
    private var audioPeakLinear: Float = 0.0

    public init() {}

    /// Observes post-DSP stereo samples on the real-time audio render thread with zero allocations.
    public func observeStereo(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }

        let didReset = resetPending.exchange(false, ordering: .acquiringAndReleasing)
        if didReset {
            audioClippedCount = 0
            audioPeakLinear = 0.0
        }

        var blockClips: UInt64 = 0
        var blockPeak: Float = 0.0
        for i in 0..<frameCount {
            let l = left[i]
            let r = right[i]
            let absL: Float = l.isFinite ? abs(l) : 16.0
            let absR: Float = r.isFinite ? abs(r) : 16.0
            if absL > 1.0 { blockClips &+= 1 }
            if absR > 1.0 { blockClips &+= 1 }
            if absL > blockPeak { blockPeak = absL }
            if absR > blockPeak { blockPeak = absR }
        }

        // Re-check resetPending in case reset() raced while scanning this block
        if resetPending.exchange(false, ordering: .acquiringAndReleasing) {
            audioClippedCount = 0
            audioPeakLinear = 0.0
            clippedSampleCountAtom.store(0, ordering: .releasing)
            peakLinearBitsAtom.store(UInt64(Float(0.0).bitPattern), ordering: .releasing)
            return
        }

        var changed = didReset
        if blockClips > 0 {
            audioClippedCount &+= blockClips
            changed = true
        }
        if blockPeak > audioPeakLinear {
            audioPeakLinear = blockPeak
            changed = true
        }
        if changed {
            clippedSampleCountAtom.store(audioClippedCount, ordering: .releasing)
            peakLinearBitsAtom.store(UInt64(audioPeakLinear.bitPattern), ordering: .releasing)
        }
    }

    /// Returns a wait-free snapshot of the latched clipping counter and recommended headroom trim.
    public func snapshot() -> ClippingMetrics {
        if resetPending.load(ordering: .acquiring) {
            return .zero
        }
        let count = clippedSampleCountAtom.load(ordering: .acquiring)
        let peakBits = UInt32(truncatingIfNeeded: peakLinearBitsAtom.load(ordering: .acquiring))
        let rawPeak = Float(bitPattern: peakBits)
        let peak: Float = rawPeak.isFinite ? max(0.0, rawPeak) : 0.0
        let suggestedDb: Double = peak > 1.0
            ? min(0.0, -(20.0 * log10(Double(peak)) + 0.5))
            : 0.0
        let clipped = count > 0 || peak > 1.0
        return ClippingMetrics(
            clippedSampleCount: count,
            peakLinear: peak,
            suggestedAttenuationDb: suggestedDb,
            isClipped: clipped
        )
    }

    /// Clears the latched clipping counter and peak overshoot from any thread without blocking.
    public func reset() {
        resetPending.store(true, ordering: .releasing)
        clippedSampleCountAtom.store(0, ordering: .releasing)
        peakLinearBitsAtom.store(UInt64(Float(0.0).bitPattern), ordering: .releasing)
    }
}

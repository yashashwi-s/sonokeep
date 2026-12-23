import Foundation
import os
import SonoKeepCore

/// Real-time-safe Stereo Channel Matrix, Phase Polarity, Mid/Side Width & Headroom Management DSP.
///
/// Audio-thread guarantees:
/// - Zero allocations, non-blocking `os_unfair_lock_trylock`, immediate bypass short-circuit via atomic flag.
/// - Automatically bypassed on DoP / encoded passthrough streams.
public final class StereoMatrixDSP: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var settings: StereoMatrixSettings = StereoMatrixSettings()
    private var isProtectedBypassed: Bool = false

    // Precomputed linear coefficients refreshed only on config updates
    private var headroomGain: Float = 1.0
    private var leftBalanceGain: Float = 1.0
    private var rightBalanceGain: Float = 1.0
    private var polarityLeft: Float = 1.0
    private var polarityRight: Float = 1.0
    private var stereoWidth: Float = 1.0
    private var monoDownmix: Bool = false
    private var swapChannels: Bool = false

    private let activeFlag = CompatAtomicBool(false)

    public init() {}

    public var isAudioThreadActive: Bool {
        activeFlag.load(ordering: .acquiring)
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

        let hGain = powf(10.0, Float(clamped.headroomDb) / 20.0)
        // Constant-power stereo balance law (-1 = full left, 0 = unity/unity, +1 = full right)
        let bal = Float(clamped.balance)
        let lGain: Float = bal > 0 ? cosf(bal * Float.pi * 0.5) : 1.0
        let rGain: Float = bal < 0 ? cosf((-bal) * Float.pi * 0.5) : 1.0

        os_unfair_lock_lock(&lock)
        self.settings = clamped
        self.headroomGain = hGain
        self.leftBalanceGain = lGain
        self.rightBalanceGain = rGain
        self.polarityLeft = clamped.invertPolarityLeft ? -1.0 : 1.0
        self.polarityRight = clamped.invertPolarityRight ? -1.0 : 1.0
        self.stereoWidth = Float(clamped.stereoWidth)
        self.monoDownmix = clamped.monoDownmix
        self.swapChannels = clamped.swapChannels
        activeFlag.store(!isProtectedBypassed && clamped.isEffectivelyActive, ordering: .releasing)
        os_unfair_lock_unlock(&lock)
    }

    /// Processes stereo PCM buffers in-place on the audio render thread with zero allocations.
    public func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        guard activeFlag.load(ordering: .acquiring) else { return }
        guard os_unfair_lock_trylock(&lock) else { return }

        let hGain = headroomGain
        let lBal = leftBalanceGain
        let rBal = rightBalanceGain
        let polL = polarityLeft
        let polR = polarityRight
        let width = stereoWidth
        let mono = monoDownmix
        let swap = swapChannels
        os_unfair_lock_unlock(&lock)

        let invSqrt2: Float = 0.70710678

        for i in 0..<frameCount {
            var l = left[i] * hGain
            var r = right[i] * hGain

            if swap {
                let tmp = l
                l = r
                r = tmp
            }

            if mono {
                let m = (l + r) * invSqrt2
                l = m
                r = m
            } else if abs(width - 1.0) > 1e-4 {
                let mid = 0.5 * (l + r)
                let side = 0.5 * (l - r) * width
                l = mid + side
                r = mid - side
            }

            left[i] = l * lBal * polL
            right[i] = r * rBal * polR
        }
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

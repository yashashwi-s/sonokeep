import Foundation

// MARK: - K2 Mastering EQ Deck Shared Geometry & Response Snapshot Contract

/// Immutable frequency-response snapshot computed from staged `EqualizerDSP` biquad coefficients.
public struct EQResponseSnapshot: Sendable, Equatable {
    public let frequenciesHz: [Double]
    public let magnitudeDb: [Double]
    public let phaseDegrees: [Double]
    public let headphoneCorrectionDb: [Double]?
    public let sampleRate: Double
    public let revision: UInt64

    public init(
        frequenciesHz: [Double],
        magnitudeDb: [Double],
        phaseDegrees: [Double],
        headphoneCorrectionDb: [Double]? = nil,
        sampleRate: Double,
        revision: UInt64 = 0
    ) {
        self.frequenciesHz = frequenciesHz
        self.magnitudeDb = magnitudeDb
        self.phaseDegrees = phaseDegrees
        self.headphoneCorrectionDb = headphoneCorrectionDb
        self.sampleRate = sampleRate
        self.revision = revision
    }

    public static func flat(sampleRate: Double = 48_000.0, sampleCount: Int = 256, revision: UInt64 = 0) -> EQResponseSnapshot {
        let freqs = EQPlotGeometry.logarithmicFrequencies(count: sampleCount, sampleRate: sampleRate)
        return EQResponseSnapshot(
            frequenciesHz: freqs,
            magnitudeDb: Array(repeating: 0.0, count: freqs.count),
            phaseDegrees: Array(repeating: 0.0, count: freqs.count),
            headphoneCorrectionDb: nil,
            sampleRate: sampleRate,
            revision: revision
        )
    }
}

/// Calibrated logarithmic frequency tick for the Mastering EQ Deck.
public struct EQFrequencyTick: Sendable, Hashable {
    public let frequencyHz: Double
    public let label: String
    public let normalizedX: Double

    public init(frequencyHz: Double, label: String, normalizedX: Double) {
        self.frequencyHz = frequencyHz
        self.label = label
        self.normalizedX = normalizedX
    }
}

/// Pure, platform-agnostic coordinate mapping, editing bounds, hit-testing, and phase-unwrapping
/// geometry for the K2 Mastering EQ Deck (Mac, iPhone, iPad).
public enum EQPlotGeometry: Sendable {
    public static let minFrequencyHz: Double = 20.0
    public static let maxDisplayFrequencyHz: Double = 20_000.0
    public static let minGainDb: Double = -18.0
    public static let maxGainDb: Double = 18.0
    public static let minQ: Double = 0.1
    public static let maxQ: Double = 16.0
    public static let macSampleCount: Int = 512
    public static let phoneSampleCount: Int = 256

    public static let standardTickFrequencies: [(Double, String)] = [
        (20, "20"),
        (50, "50"),
        (100, "100"),
        (200, "200"),
        (500, "500"),
        (1_000, "1k"),
        (2_000, "2k"),
        (5_000, "5k"),
        (10_000, "10k"),
        (20_000, "20k")
    ]

    public static let standardGainTicksDb: [Double] = [18, 12, 6, 0, -6, -12, -18]
    public static let compactGainTicksDb: [Double] = [18, 9, 0, -9, -18]

    /// Upper editable filter frequency bounded by Nyquist (`min(20_000, sampleRate * 0.495)`).
    public static func maxEditableFrequencyHz(sampleRate: Double) -> Double {
        let validRate = (sampleRate.isFinite && sampleRate >= 8_000.0) ? sampleRate : 48_000.0
        return min(maxDisplayFrequencyHz, max(1_000.0, validRate * 0.495))
    }

    public static func clampFrequency(_ hz: Double, sampleRate: Double) -> Double {
        let upper = maxEditableFrequencyHz(sampleRate: sampleRate)
        guard hz.isFinite else { return 1_000.0 }
        return min(upper, max(minFrequencyHz, hz))
    }

    public static func clampGainDb(_ gainDb: Double) -> Double {
        guard gainDb.isFinite else { return 0.0 }
        return min(maxGainDb, max(minGainDb, gainDb))
    }

    public static func clampQ(_ q: Double) -> Double {
        guard q.isFinite else { return 1.0 }
        return min(maxQ, max(minQ, q))
    }

    /// Generates `count` logarithmically spaced evaluation frequencies from `20 Hz` to `maxEditableFrequencyHz`.
    public static func logarithmicFrequencies(count: Int, sampleRate: Double) -> [Double] {
        let n = max(2, count)
        let upper = maxEditableFrequencyHz(sampleRate: sampleRate)
        let logMin = log10(minFrequencyHz)
        let logMax = log10(upper)
        var freqs: [Double] = []
        freqs.reserveCapacity(n)
        for i in 0..<n {
            let t = Double(i) / Double(n - 1)
            freqs.append(pow(10.0, logMin + (logMax - logMin) * t))
        }
        return freqs
    }

    /// Maps frequency in Hz to normalized horizontal coordinate in `0...1` across `20 Hz ... 20 kHz`.
    public static func normalizedX(forFrequencyHz hz: Double) -> Double {
        let clamped = min(maxDisplayFrequencyHz, max(minFrequencyHz, hz.isFinite ? hz : minFrequencyHz))
        let logMin = log10(minFrequencyHz)
        let logMax = log10(maxDisplayFrequencyHz)
        return (log10(clamped) - logMin) / (logMax - logMin)
    }

    /// Inverse of `normalizedX(forFrequencyHz:)`, clamped to editable Nyquist bounds.
    public static func frequencyHz(forNormalizedX x: Double, sampleRate: Double) -> Double {
        let clampedX = min(1.0, max(0.0, x.isFinite ? x : 0.0))
        let logMin = log10(minFrequencyHz)
        let logMax = log10(maxDisplayFrequencyHz)
        let raw = pow(10.0, logMin + (logMax - logMin) * clampedX)
        return clampFrequency(raw, sampleRate: sampleRate)
    }

    /// Maps gain in dB (`-18 ... +18`) to normalized vertical coordinate (`0` = top `+18 dB`, `1` = bottom `-18 dB`).
    public static func normalizedY(forGainDb gainDb: Double) -> Double {
        let clamped = clampGainDb(gainDb)
        return (maxGainDb - clamped) / (maxGainDb - minGainDb)
    }

    /// Inverse of `normalizedY(forGainDb:)`.
    public static func gainDb(forNormalizedY y: Double) -> Double {
        let clampedY = min(1.0, max(0.0, y.isFinite ? y : 0.5))
        return clampGainDb(maxGainDb - clampedY * (maxGainDb - minGainDb))
    }

    /// Maps wrapped phase in degrees (`-180 ... +180`) to normalized vertical coordinate (`0` = `+180°`, `1` = `-180°`).
    public static func normalizedY(forPhaseDegrees degrees: Double) -> Double {
        let clamped = min(180.0, max(-180.0, degrees.isFinite ? degrees : 0.0))
        return (180.0 - clamped) / 360.0
    }

    /// Wraps an arbitrary phase angle in degrees into `[-180, +180]`.
    public static func wrapPhaseDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0.0 }
        var wrapped = degrees.truncatingRemainder(dividingBy: 360.0)
        if wrapped > 180.0 { wrapped -= 360.0 }
        if wrapped < -180.0 { wrapped += 360.0 }
        return wrapped
    }

    /// Splits a wrapped phase curve into continuous polyline index ranges, breaking at `±180°` discontinuities.
    public static func continuousPhaseSegments(phaseDegrees: [Double]) -> [Range<Int>] {
        guard !phaseDegrees.isEmpty else { return [] }
        var segments: [Range<Int>] = []
        var start = 0
        for i in 1..<phaseDegrees.count {
            if abs(phaseDegrees[i] - phaseDegrees[i - 1]) > 180.0 {
                if i > start {
                    segments.append(start..<i)
                }
                start = i
            }
        }
        if start < phaseDegrees.count {
            segments.append(start..<phaseDegrees.count)
        }
        return segments
    }

    /// Returns frequency ticks filtered so adjacent labels never collide at narrow widths.
    public static func visibleFrequencyTicks(plotWidth: Double, minLabelSpacing: Double = 34.0) -> [EQFrequencyTick] {
        guard plotWidth > 1 else { return [] }
        var visible: [EQFrequencyTick] = []
        var lastX: Double = -Double.infinity
        for (hz, label) in standardTickFrequencies {
            let nx = normalizedX(forFrequencyHz: hz)
            let x = nx * plotWidth
            if visible.isEmpty || (x - lastX) >= minLabelSpacing {
                visible.append(EQFrequencyTick(frequencyHz: hz, label: label, normalizedX: nx))
                lastX = x
            }
        }
        return visible
    }

    /// Adjusts filter Q smoothly via scroll-wheel delta or pinch scale within `0.1 ... 16.0`.
    public static func adjustedQ(currentQ: Double, scrollDelta: Double = 0.0, pinchScale: Double = 1.0) -> Double {
        let base = clampQ(currentQ)
        let scrollFactor = scrollDelta.isFinite ? pow(1.08, scrollDelta) : 1.0
        let scaleFactor = (pinchScale.isFinite && pinchScale > 0) ? (1.0 / pinchScale) : 1.0
        return clampQ(base * scrollFactor * scaleFactor)
    }

    /// Returns whether a filter type exposes vertical gain adjustment (`false` for high-pass / low-pass).
    public static func supportsGainAdjustment(_ type: EQFilterType) -> Bool {
        switch type {
        case .peaking, .lowShelf, .highShelf:
            return true
        case .highPass, .lowPass:
            return false
        }
    }

    /// Hit-tests bands near `(pointX, pointY)` inside `plotWidth × plotHeight`.
    /// When multiple nodes overlap within `hitRadius`, repeated clicks cycle through candidates deterministically.
    public static func hitTestBand(
        pointX: Double,
        pointY: Double,
        plotWidth: Double,
        plotHeight: Double,
        bands: [EQBand],
        selectedBandID: UUID?,
        hitRadius: Double = 18.0
    ) -> UUID? {
        guard plotWidth > 1, plotHeight > 1, !bands.isEmpty else { return nil }
        var hits: [(id: UUID, dist: Double, index: Int)] = []
        for (idx, band) in bands.enumerated() {
            let bx = normalizedX(forFrequencyHz: band.frequencyHz) * plotWidth
            let effectiveGain = supportsGainAdjustment(band.filterType) ? band.gainDb : 0.0
            let by = normalizedY(forGainDb: effectiveGain) * plotHeight
            let dist = hypot(pointX - bx, pointY - by)
            if dist <= hitRadius {
                hits.append((band.id, dist, idx))
            }
        }
        guard !hits.isEmpty else { return nil }
        // Strict total order: deterministic 1.5 pt distance buckets broken by stable band index.
        hits.sort { a, b in
            let bucketA = Int((a.dist / 1.5).rounded(.down))
            let bucketB = Int((b.dist / 1.5).rounded(.down))
            if bucketA != bucketB { return bucketA < bucketB }
            return a.index < b.index
        }
        if hits.count > 1,
           let selectedBandID,
           let currentIdx = hits.firstIndex(where: { $0.id == selectedBandID }) {
            return hits[(currentIdx + 1) % hits.count].id
        }
        return hits[0].id
    }
}

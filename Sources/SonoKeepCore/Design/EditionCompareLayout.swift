import Foundation

// MARK: - Wave L1 "Master Diff" Shared Geometry (Mac, iPhone, iPad)

/// Semantic inks for the Master Diff panels, resolved from `WaveKReferencePalette` only.
public struct EditionCompareInks: Sendable, Hashable {
    /// Edition A strokes (primary ink).
    public let editionA: StudioSRGB
    /// Edition B strokes (oxblood).
    public let editionB: StudioSRGB
    /// Bands where B cuts relative to A (terracotta).
    public let cut: StudioSRGB
    /// Bands where B boosts relative to A (celadon).
    public let boost: StudioSRGB
    /// ±0.5 dB below-audibility band and hairlines (steel).
    public let toleranceBand: StudioSRGB
    /// Axis labels and secondary text.
    public let secondary: StudioSRGB
    public let paper: StudioSRGB

    public init(palette: WaveKReferencePalette) {
        self.editionA = palette.primaryInk
        self.editionB = palette.oxblood
        self.cut = palette.terracottaLow
        self.boost = palette.celadonHigh
        self.toleranceBand = palette.steelReference
        self.secondary = palette.secondaryInk
        self.paper = palette.instrumentPaper
    }

    public static let light = EditionCompareInks(palette: .light)
    public static let dark = EditionCompareInks(palette: .dark)

    public static func resolved(isDark: Bool) -> EditionCompareInks {
        isDark ? .dark : .light
    }

    public func ink(for role: EditionDeltaInkRole) -> StudioSRGB {
        switch role {
        case .cut: return cut
        case .boost: return boost
        case .withinTolerance: return toleranceBand
        }
    }
}

/// Ink role of one 1/3-octave delta sample.
public enum EditionDeltaInkRole: String, Sendable, Hashable, Codable {
    case cut
    case boost
    case withinTolerance
}

/// Plain 2D point so the geometry stays free of CoreGraphics.
public struct EditionComparePoint: Sendable, Hashable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// One mapped sample on the 1/3-octave delta curve.
public struct EditionDeltaCurvePoint: Sendable, Hashable {
    public let bandIndex: Int
    public let frequencyHz: Double
    public let deltaDB: Double
    public let x: Double
    public let y: Double
    public let role: EditionDeltaInkRole
}

/// Measurement shown on a printed dynamics ruler.
public enum EditionDynamicsMetric: String, Sendable, Hashable, CaseIterable, Codable {
    case dynamicRange
    case peakToLoudness
    case loudnessRange
    case truePeak

    public var label: String {
        switch self {
        case .dynamicRange: return String(localized: "DR")
        case .peakToLoudness: return String(localized: "PLR")
        case .loudnessRange: return String(localized: "LRA")
        case .truePeak: return String(localized: "TP")
        }
    }

    public var unit: String {
        switch self {
        case .dynamicRange: return ""
        case .peakToLoudness: return "dB"
        case .loudnessRange: return "LU"
        case .truePeak: return "dBTP"
        }
    }

    /// Printed scale span.
    public var range: ClosedRange<Double> {
        switch self {
        case .dynamicRange: return 0...20
        case .peakToLoudness: return 0...24
        case .loudnessRange: return 0...20
        case .truePeak: return -12...3
        }
    }

    public var majorStep: Double {
        switch self {
        case .dynamicRange, .loudnessRange: return 5
        case .peakToLoudness: return 6
        case .truePeak: return 3
        }
    }

    public var minorStep: Double { 1 }

    public func value(in fingerprint: MasterFingerprint) -> Double {
        switch self {
        case .dynamicRange: return fingerprint.dynamicRangeDR
        case .peakToLoudness: return fingerprint.peakToLoudnessRatioDB
        case .loudnessRange: return fingerprint.loudnessRangeLU
        case .truePeak: return fingerprint.truePeakDBTP
        }
    }
}

/// One Braun-style ruler tick.
public struct EditionRulerTick: Sendable, Hashable {
    public let value: Double
    public let x: Double
    public let isMajor: Bool
    public let label: String?
}

/// One amplitude-histogram bar in plot coordinates (origin top-left).
public struct EditionHistogramBar: Sendable, Hashable {
    public let binIndex: Int
    public let x: Double
    public let width: Double
    public let height: Double
    /// `true` for the top 0.5 dB below full scale (ceiling evidence).
    public let isCeiling: Bool
}

/// A | B rocker positions.
public enum EditionRockerPosition: String, Sendable, Hashable, Codable, CaseIterable {
    case a
    case b

    public var toggled: EditionRockerPosition { self == .a ? .b : .a }
    public var label: String { self == .a ? "A" : "B" }
}

/// Two-position Braun-style rocker metrics with a critically damped throw.
public struct EditionRockerMetrics: Sendable, Hashable {
    public let width: Double
    public let height: Double
    public let cornerRadius: Double
    public let thumbInset: Double
    public let minimumHitTarget: Double
    public let springResponse: Double
    public let springDampingFraction: Double

    public init(width: Double, height: Double, cornerRadius: Double, thumbInset: Double, minimumHitTarget: Double = 44, springResponse: Double = 0.35, springDampingFraction: Double = 1.0) {
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.thumbInset = thumbInset
        self.minimumHitTarget = minimumHitTarget
        self.springResponse = springResponse
        self.springDampingFraction = springDampingFraction
    }

    public static let mac = EditionRockerMetrics(width: 96, height: 32, cornerRadius: 4, thumbInset: 2, minimumHitTarget: 28)
    public static let phone = EditionRockerMetrics(width: 168, height: 52, cornerRadius: 6, thumbInset: 3)
    public static let pad = EditionRockerMetrics(width: 144, height: 44, cornerRadius: 5, thumbInset: 3)

    public var thumbWidth: Double { max(0, width / 2 - thumbInset * 2) }
    public var thumbHeight: Double { max(0, height - thumbInset * 2) }
    /// Horizontal throw between the two detents.
    public var throwTravel: Double { width / 2 }

    /// Leading x of the thumb for `position`.
    public func thumbOriginX(for position: EditionRockerPosition) -> Double {
        position == .a ? thumbInset : width / 2 + thumbInset
    }

    /// Position closest to a horizontal touch inside the rocker.
    public func position(forTouchX x: Double) -> EditionRockerPosition {
        x < width / 2 ? .a : .b
    }
}

/// Pure layout functions for the Master Diff sheet. Reuses `EQPlotGeometry` for the log axis.
public enum EditionCompareLayout {
    /// Shaded "below audibility" half-width.
    public static let toleranceBandDB: Double = EditionDiff.audibilityToleranceDB
    /// Default vertical half-range of the delta plot.
    public static let defaultDeltaRangeDB: Double = 12.0
    /// Loudness timeline vertical range.
    public static let timelineLUFSRange: ClosedRange<Double> = -40...0

    // MARK: 1/3-octave delta plot

    public static func normalizedX(forBandIndex index: Int) -> Double {
        let i = max(0, min(ThirdOctaveBands.count - 1, index))
        return EQPlotGeometry.normalizedX(forFrequencyHz: ThirdOctaveBands.centerFrequenciesHz[i])
    }

    /// `0` = top (`+range`), `1` = bottom (`−range`).
    public static func normalizedY(forDeltaDB delta: Double, rangeDB: Double = defaultDeltaRangeDB) -> Double {
        let range = max(0.5, rangeDB.isFinite ? rangeDB : defaultDeltaRangeDB)
        let clamped = min(range, max(-range, delta.isFinite ? delta : 0))
        return (range - clamped) / (2 * range)
    }

    public static func inkRole(forDeltaDB delta: Double) -> EditionDeltaInkRole {
        if delta > toleranceBandDB { return .boost }
        if delta < -toleranceBandDB { return .cut }
        return .withinTolerance
    }

    /// Maps the 31 normalized deltas into plot coordinates.
    public static func deltaCurve(deltasDB: [Double], plotWidth: Double, plotHeight: Double, rangeDB: Double = defaultDeltaRangeDB) -> [EditionDeltaCurvePoint] {
        guard plotWidth > 0, plotHeight > 0 else { return [] }
        return deltasDB.prefix(ThirdOctaveBands.count).enumerated().map { index, delta in
            EditionDeltaCurvePoint(
                bandIndex: index,
                frequencyHz: ThirdOctaveBands.centerFrequenciesHz[index],
                deltaDB: delta,
                x: normalizedX(forBandIndex: index) * plotWidth,
                y: normalizedY(forDeltaDB: delta, rangeDB: rangeDB) * plotHeight,
                role: inkRole(forDeltaDB: delta)
            )
        }
    }

    /// Top and bottom y of the ±0.5 dB tolerance band.
    public static func toleranceBand(plotHeight: Double, rangeDB: Double = defaultDeltaRangeDB) -> (minY: Double, maxY: Double) {
        (normalizedY(forDeltaDB: toleranceBandDB, rangeDB: rangeDB) * plotHeight,
         normalizedY(forDeltaDB: -toleranceBandDB, rangeDB: rangeDB) * plotHeight)
    }

    public static func zeroLineY(plotHeight: Double, rangeDB: Double = defaultDeltaRangeDB) -> Double {
        normalizedY(forDeltaDB: 0, rangeDB: rangeDB) * plotHeight
    }

    /// Collision-free frequency ticks shared with the EQ deck.
    public static func frequencyTicks(plotWidth: Double, minLabelSpacing: Double = 34) -> [EQFrequencyTick] {
        EQPlotGeometry.visibleFrequencyTicks(plotWidth: plotWidth, minLabelSpacing: minLabelSpacing)
    }

    /// Smallest symmetric range (multiple of 3 dB, at least 3 dB) holding every delta.
    public static func fittedDeltaRangeDB(for deltasDB: [Double]) -> Double {
        let peak = deltasDB.filter(\.isFinite).map(abs).max() ?? 0
        return max(3.0, (peak / 3.0).rounded(.up) * 3.0)
    }

    // MARK: Dynamics rulers

    /// x position of `value` on a ruler `width` wide (clamped to the printed scale).
    public static func rulerX(value: Double, metric: EditionDynamicsMetric, width: Double) -> Double {
        let range = metric.range
        let clamped = min(range.upperBound, max(range.lowerBound, value.isFinite ? value : range.lowerBound))
        return (clamped - range.lowerBound) / (range.upperBound - range.lowerBound) * width
    }

    /// Minor and major ticks for `metric`; major ticks carry labels.
    public static func rulerTicks(for metric: EditionDynamicsMetric, width: Double) -> [EditionRulerTick] {
        guard width > 0 else { return [] }
        let range = metric.range
        let count = Int(((range.upperBound - range.lowerBound) / metric.minorStep).rounded())
        return (0...count).map { step in
            let value = range.lowerBound + Double(step) * metric.minorStep
            let ratio = (value - range.lowerBound) / metric.majorStep
            let isMajor = abs(ratio - ratio.rounded()) < 1e-9
            return EditionRulerTick(
                value: value,
                x: rulerX(value: value, metric: metric, width: width),
                isMajor: isMajor,
                label: isMajor ? String(Int(clamped: value.rounded())) : nil
            )
        }
    }

    // MARK: Amplitude histogram

    /// Histogram bars normalized to the tallest bin. `logarithmic` compresses tall spikes (log10(1 + n)).
    public static func histogramBars(bins: [Float], plotWidth: Double, plotHeight: Double, logarithmic: Bool = false) -> [EditionHistogramBar] {
        guard !bins.isEmpty, plotWidth > 0, plotHeight > 0 else { return [] }
        let values = bins.map { v -> Double in
            let d = v.isFinite ? max(0, Double(v)) : 0
            return logarithmic ? log10(1 + d) : d
        }
        let peak = values.max() ?? 0
        let barWidth = plotWidth / Double(bins.count)
        let ceilingBins = Int((0.5 / MasterFingerprint.histogramBinWidthDB).rounded())
        return values.enumerated().map { index, value in
            EditionHistogramBar(
                binIndex: index,
                x: Double(index) * barWidth,
                width: barWidth,
                height: peak > 0 ? value / peak * plotHeight : 0,
                isCeiling: index >= bins.count - ceilingBins
            )
        }
    }

    // MARK: Loudness timeline

    /// Short-term LUFS polyline. B samples are placed on A's time axis through `alignment`.
    public static func timelinePoints(
        lufs: [Float],
        sampleRateHz: Double = MasterFingerprint.shortTermTimelineRateHz,
        timeSpanSeconds: Double,
        plotWidth: Double,
        plotHeight: Double,
        alignmentForB alignment: EditionAlignmentResult? = nil
    ) -> [EditionComparePoint] {
        guard !lufs.isEmpty, timeSpanSeconds > 0, plotWidth > 0, plotHeight > 0, sampleRateHz > 0 else { return [] }
        let range = timelineLUFSRange
        var points: [EditionComparePoint] = []
        points.reserveCapacity(lufs.count)
        for (index, value) in lufs.enumerated() {
            let t = Double(index) / sampleRateHz
            let timeOnA = alignment.map { $0.mappedPositionInA(fromB: t) } ?? t
            guard timeOnA >= 0, timeOnA <= timeSpanSeconds else { continue }
            let clamped = min(range.upperBound, max(range.lowerBound, Double(value)))
            points.append(EditionComparePoint(
                x: timeOnA / timeSpanSeconds * plotWidth,
                y: (range.upperBound - clamped) / (range.upperBound - range.lowerBound) * plotHeight
            ))
        }
        return points
    }

    // MARK: Readouts

    /// `"Aligned +0.412 s · drift 0 ppm"` or `"Alignment uncertain"`.
    public static func alignmentReadout(_ alignment: EditionAlignmentResult?) -> String {
        guard let alignment, alignment.isReliable else { return String(localized: "Alignment uncertain") }
        let offset = EditionVerdictFormat.signed(alignment.offsetSeconds, decimals: 3)
        let drift = Int(alignment.speedDriftPPM.rounded())
        let driftText = drift > 0 ? "+\(drift)" : (drift < 0 ? "−\(abs(drift))" : "0")
        return String(localized: "Aligned \(offset) s · drift \(driftText) ppm")
    }

    /// One combined plain-language accessibility label for the gauges.
    public static func accessibilitySummary(diff: EditionDiff, editionA: MasterFingerprint, editionB: MasterFingerprint) -> String {
        let dI = diff.deltaIntegratedLU
        let loud: String
        if abs(dI) < 0.05 {
            loud = String(localized: "Edition B matches edition A in loudness")
        } else {
            let amount = shownNumber("%.1f", abs(dI))
            loud = dI > 0 ? String(localized: "Edition B is \(amount) LU louder") : String(localized: "Edition B is \(amount) LU quieter")
        }
        let drA = Int(editionA.dynamicRangeDR.rounded())
        let drB = Int(editionB.dynamicRangeDR.rounded())
        return String(localized: "\(loud), dynamic range \(drB) versus \(drA)")
    }
}

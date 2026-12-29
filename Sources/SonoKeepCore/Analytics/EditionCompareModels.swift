import Foundation

// MARK: - Wave L1 Edition Compare Models (Master Fingerprint, Alignment, Diff, Verdicts)

/// The 31 ISO 266 preferred 1/3-octave band centres from 20 Hz to 20 kHz.
public enum ThirdOctaveBands {
    public static let count: Int = 31

    /// Nominal (printed) centre frequencies in Hz.
    public static let centerFrequenciesHz: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160,
        200, 250, 315, 400, 500, 630, 800, 1_000, 1_250, 1_600,
        2_000, 2_500, 3_150, 4_000, 5_000, 6_300, 8_000, 10_000, 12_500, 16_000,
        20_000
    ]

    /// Axis labels matching `centerFrequenciesHz`.
    public static let labels: [String] = [
        "20", "25", "31.5", "40", "50", "63", "80", "100", "125", "160",
        "200", "250", "315", "400", "500", "630", "800", "1k", "1.25k", "1.6k",
        "2k", "2.5k", "3.15k", "4k", "5k", "6.3k", "8k", "10k", "12.5k", "16k",
        "20k"
    ]

    /// Index of the 1 kHz reference band.
    public static let referenceIndex: Int = 17

    /// Exact base-2 centre `1000 · 2^((i − 17) / 3)` used for band edges and tilt fitting.
    public static func exactCenterHz(index: Int) -> Double {
        1_000.0 * pow(2.0, Double(index - referenceIndex) / 3.0)
    }

    /// Octave position relative to 1 kHz (`log2(f / 1000)`), exact for every band.
    public static func octavesFromReference(index: Int) -> Double {
        Double(index - referenceIndex) / 3.0
    }

    /// Lower and upper band edges (`centre · 2^(∓1/6)`).
    public static func bandEdgesHz(index: Int) -> (lower: Double, upper: Double) {
        let centre = exactCenterHz(index: index)
        let half = pow(2.0, 1.0 / 6.0)
        return (centre / half, centre * half)
    }

    /// Band containing `hz`, or `nil` outside the 20 Hz – 20 kHz span.
    public static func bandIndex(containing hz: Double) -> Int? {
        guard hz.isFinite, hz > 0 else { return nil }
        let raw = Double(referenceIndex) + 3.0 * log2(hz / 1_000.0)
        let idx = Int(raw.rounded())
        guard (0..<count).contains(idx) else { return nil }
        return idx
    }

    /// Indices whose nominal centre lies in `lowerHz...upperHz`.
    public static func indices(from lowerHz: Double, through upperHz: Double) -> [Int] {
        (0..<count).filter { centerFrequenciesHz[$0] >= lowerHz - 1e-9 && centerFrequenciesHz[$0] <= upperHz + 1e-9 }
    }
}

/// One offline loudness and spectral fingerprint of a file ("one loudness truth").
/// Produced by the streaming `MasterFingerprintAnalyzer` in SonoKeepAudio; pure data here.
public struct MasterFingerprint: Codable, Sendable, Equatable {
    /// 2: true peak from a longer filter, and loudness from every channel of a surround file.
    public static let currentSchemaVersion: Int = 2

    public static let histogramFloorDBFS: Double = -24.0
    public static let histogramCeilingDBFS: Double = 0.0
    public static let histogramBinWidthDB: Double = 0.1
    public static let histogramBinCount: Int = 240
    public static let shortTermTimelineRateHz: Double = 1.0
    public static let alignmentEnvelopeRateHz: Double = 100.0
    /// Floor used to replace non-finite loudness values (digital silence).
    public static let silenceFloorLUFS: Double = -70.0
    /// Floor used to replace non-finite peak and spectrum values.
    public static let levelFloorDB: Double = -120.0

    public var schemaVersion: Int
    public var integratedLUFS: Double
    public var loudnessRangeLU: Double
    public var truePeakDBTP: Double
    public var samplePeakDBFS: Double
    public var dynamicRangeDR: Double
    public var crestFactorDB: Double
    public var peakToLoudnessRatioDB: Double
    /// Runs of 3+ consecutive samples at or above −0.01 dBFS.
    public var clippedRunCount: Int
    public var dcOffset: Double
    public var stereoCorrelation: Double
    public var sideMidRatioDB: Double
    /// 240 sample-count bins, 0.1 dB wide, from −24.0 to 0.0 dBFS.
    public var amplitudeHistogramBins: [Float]
    /// Long-term average spectrum of the mid channel folded to 31 ISO 1/3-octave bands (dB).
    public var ltasThirdOctaveDB: [Double]
    /// Short-term (3 s) LUFS sampled at 1 Hz.
    public var shortTermLUFSTimeline: [Float]
    /// RMS-onset envelope at 100 Hz for edition alignment.
    public var alignmentEnvelope100Hz: [Float]
    public var durationSeconds: Double
    public var sampleRate: Double
    public var channels: Int

    public init(
        schemaVersion: Int = MasterFingerprint.currentSchemaVersion,
        integratedLUFS: Double,
        loudnessRangeLU: Double,
        truePeakDBTP: Double,
        samplePeakDBFS: Double,
        dynamicRangeDR: Double,
        crestFactorDB: Double,
        peakToLoudnessRatioDB: Double? = nil,
        clippedRunCount: Int = 0,
        dcOffset: Double = 0,
        stereoCorrelation: Double = 1,
        sideMidRatioDB: Double = MasterFingerprint.levelFloorDB,
        amplitudeHistogramBins: [Float] = [],
        ltasThirdOctaveDB: [Double] = [],
        shortTermLUFSTimeline: [Float] = [],
        alignmentEnvelope100Hz: [Float] = [],
        durationSeconds: Double,
        sampleRate: Double,
        channels: Int
    ) {
        func finite(_ v: Double, _ floor: Double) -> Double { v.isFinite ? v : floor }
        let floor = Self.levelFloorDB
        let integrated = finite(integratedLUFS, Self.silenceFloorLUFS)
        let truePeak = finite(truePeakDBTP, floor)
        self.schemaVersion = schemaVersion
        self.integratedLUFS = integrated
        self.loudnessRangeLU = max(0, finite(loudnessRangeLU, 0))
        self.truePeakDBTP = truePeak
        self.samplePeakDBFS = finite(samplePeakDBFS, floor)
        self.dynamicRangeDR = max(0, finite(dynamicRangeDR, 0))
        self.crestFactorDB = max(0, finite(crestFactorDB, 0))
        self.peakToLoudnessRatioDB = finite(peakToLoudnessRatioDB ?? (truePeak - integrated), 0)
        self.clippedRunCount = max(0, clippedRunCount)
        self.dcOffset = finite(dcOffset, 0)
        self.stereoCorrelation = min(1, max(-1, finite(stereoCorrelation, 1)))
        self.sideMidRatioDB = finite(sideMidRatioDB, floor)
        self.amplitudeHistogramBins = Self.normalizedLength(
            amplitudeHistogramBins.map { $0.isFinite ? max(0, $0) : 0 },
            count: Self.histogramBinCount,
            pad: 0
        )
        self.ltasThirdOctaveDB = Self.normalizedLength(
            ltasThirdOctaveDB.map { finite($0, floor) },
            count: ThirdOctaveBands.count,
            pad: floor
        )
        self.shortTermLUFSTimeline = shortTermLUFSTimeline.map { $0.isFinite ? $0 : Float(Self.silenceFloorLUFS) }
        self.alignmentEnvelope100Hz = alignmentEnvelope100Hz.map { $0.isFinite ? $0 : 0 }
        self.durationSeconds = max(0, finite(durationSeconds, 0))
        self.sampleRate = max(0, finite(sampleRate, 0))
        self.channels = max(0, channels)
    }

    private static func normalizedLength<T>(_ values: [T], count: Int, pad: T) -> [T] {
        if values.count == count { return values }
        if values.count > count { return Array(values.prefix(count)) }
        return values + Array(repeating: pad, count: count - values.count)
    }

    /// Histogram bin for an absolute sample level in dBFS (`nil` below −24 dBFS).
    public static func histogramBinIndex(forDBFS level: Double) -> Int? {
        guard level.isFinite, level >= histogramFloorDBFS else { return nil }
        let raw = Int(((level - histogramFloorDBFS) / histogramBinWidthDB + 1e-9).rounded(.down))
        return min(histogramBinCount - 1, max(0, raw))
    }

    /// Lower edge of histogram bin `index` in dBFS.
    public static func histogramBinLowerEdgeDBFS(index: Int) -> Double {
        histogramFloorDBFS + Double(index) * histogramBinWidthDB
    }

    /// Share of histogram mass inside the top `topDB` below full scale (brickwall evidence).
    public func ceilingConcentration(topDB: Double = 0.5) -> Double {
        let total = amplitudeHistogramBins.reduce(0.0) { $0 + Double($1) }
        guard total > 0 else { return 0 }
        let binCount = max(1, min(Self.histogramBinCount, Int((topDB / Self.histogramBinWidthDB).rounded())))
        let top = amplitudeHistogramBins.suffix(binCount).reduce(0.0) { $0 + Double($1) }
        return top / total
    }
}

/// Envelope cross-correlation result mapping edition A time onto edition B time.
public struct EditionAlignmentResult: Codable, Sendable, Equatable, Hashable {
    /// Minimum peak-to-sidelobe ratio for a reliable alignment.
    public static let reliabilityThreshold: Double = 3.0

    public var offsetSeconds: Double
    /// Speed drift of B relative to A in parts per million (`+3000` = B runs 0.3% long).
    public var speedDriftPPM: Double
    /// Peak-to-sidelobe ratio of the correlation.
    public var confidence: Double
    public var isReliable: Bool

    public init(offsetSeconds: Double, speedDriftPPM: Double = 0, confidence: Double) {
        self.init(
            offsetSeconds: offsetSeconds,
            speedDriftPPM: speedDriftPPM,
            confidence: confidence,
            isReliable: confidence.isFinite && confidence >= Self.reliabilityThreshold
        )
    }

    public init(offsetSeconds: Double, speedDriftPPM: Double, confidence: Double, isReliable: Bool) {
        self.offsetSeconds = offsetSeconds.isFinite ? offsetSeconds : 0
        self.speedDriftPPM = speedDriftPPM.isFinite ? speedDriftPPM : 0
        self.confidence = confidence.isFinite ? max(0, confidence) : 0
        self.isReliable = isReliable
    }

    public static let identity = EditionAlignmentResult(offsetSeconds: 0, speedDriftPPM: 0, confidence: .greatestFiniteMagnitude)

    /// `t_B = t_A + offset + drift · t_A`.
    public func mappedPositionInB(fromA positionA: Double) -> Double {
        positionA + offsetSeconds + speedDriftPPM * 1e-6 * positionA
    }

    /// Inverse mapping `t_A = (t_B − offset) / (1 + drift)`.
    public func mappedPositionInA(fromB positionB: Double) -> Double {
        let scale = 1.0 + speedDriftPPM * 1e-6
        guard scale > 0 else { return positionB - offsetSeconds }
        return (positionB - offsetSeconds) / scale
    }

    /// Speed difference in percent (`3000 ppm` = `0.3`).
    public var speedDriftPercent: Double { speedDriftPPM / 10_000.0 }
}

/// Category of a deterministic verdict line.
public enum EditionVerdictKind: String, Codable, Sendable, Hashable, CaseIterable {
    case sameMasterDifferentEncoding
    case remaster
    case clipped
    case speedOrSubBassShift
    case alignmentUncertain
}

/// One printed verdict line generated from thresholds (never free text).
public struct EditionVerdict: Codable, Sendable, Hashable {
    public let kind: EditionVerdictKind
    public let text: String

    public init(kind: EditionVerdictKind, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Deterministic difference between two editions (`B − A`).
public struct EditionDiff: Codable, Sendable, Equatable {
    // Thresholds (all deterministic and test-covered).
    /// Spectral differences inside ±0.5 dB are below audibility.
    public static let audibilityToleranceDB: Double = 0.5
    public static let sameMasterLoudnessToleranceLU: Double = 0.3
    public static let sameMasterTruePeakToleranceDB: Double = 1.0
    public static let sameMasterDRTolerance: Double = 1.0
    public static let sameMasterLRAToleranceLU: Double = 0.5
    public static let remasterLoudnessThresholdLU: Double = 1.0
    public static let remasterDRThreshold: Double = 2.0
    public static let remasterSpectralThresholdDB: Double = 1.5
    public static let clippedRunReportThreshold: Int = 10
    public static let speedDriftThresholdPPM: Double = 1_000
    public static let subBassShiftThresholdDB: Double = 3.0
    /// Bands checked for "same master" (31.5 Hz – 16 kHz; lossy encoders cut above 16 kHz).
    public static let sameMasterBandIndices: ClosedRange<Int> = 2...29
    /// Bands at or below 40 Hz.
    public static let subBassBandIndices: ClosedRange<Int> = 0...3
    /// Bands used for the least-squares tilt fit (100 Hz – 10 kHz).
    public static let tiltBandIndices: ClosedRange<Int> = 7...27
    /// Bands searched for a remaster EQ region (50 Hz – 16 kHz; sub-bass has its own verdict).
    public static let remasterRegionBandIndices: ClosedRange<Int> = 4...29

    public var deltaIntegratedLU: Double
    public var deltaTruePeakDB: Double
    public var deltaDynamicRangeDR: Double
    public var deltaPLR: Double
    public var deltaLRA: Double
    /// Loudness-normalized 1/3-octave delta per band: `B − A − ΔI`.
    public var normalizedThirdOctaveDeltaDB: [Double]
    /// Least-squares slope of the normalized delta from 100 Hz to 10 kHz, in dB per octave.
    public var spectralTiltDBPerOctave: Double
    public var alignment: EditionAlignmentResult?
    public var verdicts: [EditionVerdict]
    /// By how much more B is turned down than A when surround is mixed to stereo; nil when neither is surround.
    public var surroundMixDeltaDB: Double?

    public init(
        deltaIntegratedLU: Double,
        deltaTruePeakDB: Double,
        deltaDynamicRangeDR: Double,
        deltaPLR: Double,
        deltaLRA: Double,
        normalizedThirdOctaveDeltaDB: [Double],
        spectralTiltDBPerOctave: Double,
        alignment: EditionAlignmentResult?,
        verdicts: [EditionVerdict]
    ) {
        self.deltaIntegratedLU = deltaIntegratedLU
        self.deltaTruePeakDB = deltaTruePeakDB
        self.deltaDynamicRangeDR = deltaDynamicRangeDR
        self.deltaPLR = deltaPLR
        self.deltaLRA = deltaLRA
        self.normalizedThirdOctaveDeltaDB = normalizedThirdOctaveDeltaDB
        self.spectralTiltDBPerOctave = spectralTiltDBPerOctave
        self.alignment = alignment
        self.verdicts = verdicts
    }

    /// Gain to apply to B for a loudness-matched A/B (`I_A − I_B`, as heard in stereo), never taken from tags.
    public var loudnessMatchGainDbForB: Double { (surroundMixDeltaDB ?? 0) - deltaIntegratedLU }

    /// Largest absolute normalized band delta in the "same master" range.
    public var maxAbsAudibleDeltaDB: Double {
        Self.sameMasterBandIndices
            .filter { $0 < normalizedThirdOctaveDeltaDB.count }
            .map { abs(normalizedThirdOctaveDeltaDB[$0]) }
            .max() ?? 0
    }

    /// Computes the full diff deterministically.
    public static func compute(
        editionA a: MasterFingerprint,
        editionB b: MasterFingerprint,
        alignment: EditionAlignmentResult? = nil
    ) -> EditionDiff {
        let dI = b.integratedLUFS - a.integratedLUFS
        let dTP = b.truePeakDBTP - a.truePeakDBTP
        let dDR = b.dynamicRangeDR - a.dynamicRangeDR
        let dPLR = b.peakToLoudnessRatioDB - a.peakToLoudnessRatioDB
        let dLRA = b.loudnessRangeLU - a.loudnessRangeLU

        var bands: [Double] = []
        bands.reserveCapacity(ThirdOctaveBands.count)
        for i in 0..<ThirdOctaveBands.count {
            let va = i < a.ltasThirdOctaveDB.count ? a.ltasThirdOctaveDB[i] : MasterFingerprint.levelFloorDB
            let vb = i < b.ltasThirdOctaveDB.count ? b.ltasThirdOctaveDB[i] : MasterFingerprint.levelFloorDB
            bands.append(vb - va - dI)
        }
        let tilt = spectralTilt(normalizedDeltaDB: bands)

        var diff = EditionDiff(
            deltaIntegratedLU: dI,
            deltaTruePeakDB: dTP,
            deltaDynamicRangeDR: dDR,
            deltaPLR: dPLR,
            deltaLRA: dLRA,
            normalizedThirdOctaveDeltaDB: bands,
            spectralTiltDBPerOctave: tilt,
            alignment: alignment,
            verdicts: []
        )
        if a.channels > 2 || b.channels > 2 {
            diff.surroundMixDeltaDB = SurroundMixLevel.quieterDb(channels: b.channels) - SurroundMixLevel.quieterDb(channels: a.channels)
        }
        diff.verdicts = verdicts(for: diff, editionA: a, editionB: b)
        return diff
    }

    /// Least-squares slope (dB/octave) of `normalizedDeltaDB` over `tiltBandIndices`.
    public static func spectralTilt(normalizedDeltaDB: [Double]) -> Double {
        let indices = tiltBandIndices.filter { $0 < normalizedDeltaDB.count && normalizedDeltaDB[$0].isFinite }
        guard indices.count >= 2 else { return 0 }
        let xs = indices.map { ThirdOctaveBands.octavesFromReference(index: $0) }
        let ys = indices.map { normalizedDeltaDB[$0] }
        let n = Double(xs.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        var num = 0.0
        var den = 0.0
        for k in 0..<xs.count {
            num += (xs[k] - meanX) * (ys[k] - meanY)
            den += (xs[k] - meanX) * (xs[k] - meanX)
        }
        guard den > 0 else { return 0 }
        return num / den
    }

    // MARK: Verdicts

    private static func verdicts(for diff: EditionDiff, editionA a: MasterFingerprint, editionB b: MasterFingerprint) -> [EditionVerdict] {
        var lines: [EditionVerdict] = []
        let bands = diff.normalizedThirdOctaveDeltaDB

        // Two silent files measure the same, which says nothing about their master.
        if a.integratedLUFS <= MasterFingerprint.silenceFloorLUFS, b.integratedLUFS <= MasterFingerprint.silenceFloorLUFS {
            return [EditionVerdict(kind: .alignmentUncertain, text: String(localized: "Both files are silent, so there is nothing to compare"))]
        }

        let sameMaster = abs(diff.deltaIntegratedLU) < sameMasterLoudnessToleranceLU
            && abs(diff.deltaTruePeakDB) <= sameMasterTruePeakToleranceDB
            && abs(diff.deltaDynamicRangeDR) < sameMasterDRTolerance
            && abs(diff.deltaLRA) < sameMasterLRAToleranceLU
            && diff.maxAbsAudibleDeltaDB <= audibilityToleranceDB

        if sameMaster {
            lines.append(EditionVerdict(kind: .sameMasterDifferentEncoding, text: String(localized: "No clear difference measured, probably the same master")))
        } else {
            var parts: [String] = []
            if abs(diff.deltaIntegratedLU) >= remasterLoudnessThresholdLU {
                let amount = shownNumber("%.1f", abs(diff.deltaIntegratedLU))
                parts.append(diff.deltaIntegratedLU > 0 ? String(localized: "\(amount) LU louder") : String(localized: "\(amount) LU quieter"))
            }
            if abs(diff.deltaDynamicRangeDR) >= remasterDRThreshold {
                parts.append("DR \(Int(a.dynamicRangeDR.rounded())) → \(Int(b.dynamicRangeDR.rounded()))")
            }
            if let region = dominantRegion(bands: bands) {
                parts.append(String(localized: "\(EditionVerdictFormat.signed(region.meanDB)) dB at \(EditionVerdictFormat.frequencyRange(lowerIndex: region.lower, upperIndex: region.upper))"))
            }
            if !parts.isEmpty {
                lines.append(EditionVerdict(kind: .remaster, text: String(localized: "Measured difference: ") + parts.joined(separator: ", ")))
            }
        }

        if b.clippedRunCount >= clippedRunReportThreshold {
            lines.append(EditionVerdict(kind: .clipped, text: String(localized: "Clipped: \(EditionVerdictFormat.grouped(b.clippedRunCount)) runs")))
        }
        if a.clippedRunCount >= clippedRunReportThreshold {
            lines.append(EditionVerdict(kind: .clipped, text: String(localized: "Edition A clipped: \(EditionVerdictFormat.grouped(a.clippedRunCount)) runs")))
        }

        var shiftParts: [String] = []
        let subBass = subBassBandIndices.filter { $0 < bands.count }.map { bands[$0] }
        if !subBass.isEmpty {
            let mean = subBass.reduce(0, +) / Double(subBass.count)
            if abs(mean) >= subBassShiftThresholdDB {
                shiftParts.append(String(localized: "\(EditionVerdictFormat.signed(mean)) dB below 40 Hz"))
            }
        }
        if let alignment = diff.alignment, alignment.isReliable, abs(alignment.speedDriftPPM) >= speedDriftThresholdPPM {
            shiftParts.append(String(localized: "\(EditionVerdictFormat.signed(alignment.speedDriftPercent))% speed"))
        }
        if !shiftParts.isEmpty {
            lines.append(EditionVerdict(kind: .speedOrSubBassShift, text: String(localized: "Speed or deep bass difference: ") + shiftParts.joined(separator: ", ")))
        }

        if let alignment = diff.alignment, !alignment.isReliable {
            lines.append(EditionVerdict(kind: .alignmentUncertain, text: String(localized: "The two could not be lined up, they may be different recordings")))
        }
        return lines
    }

    /// Contiguous same-sign region around the largest audible band delta (40 Hz – 16 kHz).
    static func dominantRegion(bands: [Double]) -> (lower: Int, upper: Int, meanDB: Double)? {
        let candidates = remasterRegionBandIndices.filter { $0 < bands.count && bands[$0].isFinite }
        guard let peak = candidates.max(by: { abs(bands[$0]) < abs(bands[$1]) || (abs(bands[$0]) == abs(bands[$1]) && $0 > $1) }),
              abs(bands[peak]) >= remasterSpectralThresholdDB else {
            return nil
        }
        let sign = bands[peak] > 0 ? 1.0 : -1.0
        let floor = max(audibilityToleranceDB, abs(bands[peak]) * 0.5)
        func belongs(_ i: Int) -> Bool {
            remasterRegionBandIndices.contains(i) && i < bands.count && bands[i] * sign >= floor
        }
        var lower = peak
        var upper = peak
        while belongs(lower - 1) { lower -= 1 }
        while belongs(upper + 1) { upper += 1 }
        let values = (lower...upper).map { bands[$0] }
        return (lower, upper, values.reduce(0, +) / Double(values.count))
    }
}

/// Deterministic, locale-independent number formatting for verdict lines.
public enum EditionVerdictFormat {
    /// `+4.1`, `−2.0` (U+2212 minus), one decimal.
    public static func signed(_ value: Double, decimals: Int = 1) -> String {
        let factor = pow(10.0, Double(decimals))
        let rounded = (abs(value) * factor).rounded() / factor
        let body = String(format: "%.\(decimals)f", rounded)
        if rounded == 0 { return body }
        return (value >= 0 ? "+" : "−") + body
    }

    /// `1,284` with a comma group separator.
    public static func grouped(_ value: Int) -> String {
        let digits = String(abs(value))
        var out = ""
        for (offset, ch) in digits.enumerated() {
            if offset > 0 && (digits.count - offset) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return value < 0 ? "−" + out : out
    }

    /// `"2–5 kHz"`, `"100–200 Hz"`, `"500 Hz–2 kHz"`, or `"4 kHz"` from nominal band centres.
    public static func frequencyRange(lowerIndex: Int, upperIndex: Int) -> String {
        let lo = ThirdOctaveBands.centerFrequenciesHz[max(0, min(ThirdOctaveBands.count - 1, lowerIndex))]
        let hi = ThirdOctaveBands.centerFrequenciesHz[max(0, min(ThirdOctaveBands.count - 1, upperIndex))]
        if lowerIndex == upperIndex {
            return hz(lo)
        }
        if lo >= 1_000 && hi >= 1_000 {
            return "\(number(lo / 1_000))–\(number(hi / 1_000)) kHz"
        }
        if lo < 1_000 && hi < 1_000 {
            return "\(number(lo))–\(number(hi)) Hz"
        }
        return "\(hz(lo))–\(hz(hi))"
    }

    private static func hz(_ value: Double) -> String {
        value >= 1_000 ? "\(number(value / 1_000)) kHz" : "\(number(value)) Hz"
    }

    private static func number(_ value: Double) -> String {
        if abs(value - value.rounded()) < 1e-9 {
            return String(Int(clamped: value.rounded()))
        }
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

// MARK: - Album Edition Pairing

/// How two tracks from different editions of an album were paired.
public enum AlbumEditionPairingMethod: String, Codable, Sendable, Hashable, CaseIterable {
    case recordingID
    case discTrackPosition
    case normalizedTitle
}

/// One matched track pair between album editions A and B.
public struct AlbumEditionPairRow: Codable, Sendable, Hashable, Identifiable {
    public let trackA: UUID
    public let trackB: UUID
    public let method: AlbumEditionPairingMethod
    public let discNumber: Int?
    public let trackNumber: Int?
    public let title: String

    public var id: String { "\(trackA.uuidString)|\(trackB.uuidString)" }

    public init(trackA: UUID, trackB: UUID, method: AlbumEditionPairingMethod, discNumber: Int?, trackNumber: Int?, title: String) {
        self.trackA = trackA
        self.trackB = trackB
        self.method = method
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.title = title
    }
}

/// Album-level pairing: matched rows plus bonus tracks that exist on only one edition.
/// Unpaired tracks are listed, never forced into a pair.
public struct AlbumEditionPairing: Codable, Sendable, Hashable {
    public let rows: [AlbumEditionPairRow]
    public let unpairedFromA: [UUID]
    public let unpairedFromB: [UUID]

    public init(rows: [AlbumEditionPairRow], unpairedFromA: [UUID], unpairedFromB: [UUID]) {
        self.rows = rows
        self.unpairedFromA = unpairedFromA
        self.unpairedFromB = unpairedFromB
    }

    public var isComplete: Bool { unpairedFromA.isEmpty && unpairedFromB.isEmpty }

    public func partner(ofTrackA id: UUID) -> UUID? {
        rows.first { $0.trackA == id }?.trackB
    }

    public func partner(ofTrackB id: UUID) -> UUID? {
        rows.first { $0.trackB == id }?.trackA
    }
}

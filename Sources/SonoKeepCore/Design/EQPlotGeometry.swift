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

    /// The curve at the measured point nearest to `hz`. The points end below 20 kHz when the sample rate is low, so a
    /// place on the 20 Hz to 20 kHz axis is not an index.
    public func magnitudeDb(nearestToFrequencyHz hz: Double) -> Double? {
        let above = frequenciesHz.firstIndex { $0 >= hz } ?? frequenciesHz.count
        let nearest = [above - 1, above].filter(frequenciesHz.indices.contains)
            .min { abs(frequenciesHz[$0] - hz) < abs(frequenciesHz[$1] - hz) }
        return nearest.flatMap { magnitudeDb.indices.contains($0) ? magnitudeDb[$0] : nil }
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

    /// Returns whether a filter type exposes vertical gain adjustment (`false` for high-pass / low-pass / notch / band-pass / all-pass).
    public static func supportsGainAdjustment(_ type: EQFilterType) -> Bool {
        switch type {
        case .peaking, .lowShelf, .highShelf:
            return true
        case .highPass, .lowPass, .notch, .bandPass, .allPass:
            return false
        }
    }

    /// Evaluates the exact Robert Bristow-Johnson Audio EQ Cookbook magnitude response (in dB)
    /// for a single `EQBand` at `frequencyHz` and `sampleRate`. Disabled bands return `0.0 dB`.
    public static func magnitudeDB(
        for band: EQBand,
        at frequencyHz: Double,
        sampleRate: Double = 48_000.0
    ) -> Double {
        guard band.isEnabled else { return 0.0 }
        return magnitudeDB(
            filterType: band.filterType,
            frequencyHz: band.frequencyHz,
            gainDb: band.gainDb,
            q: band.q,
            at: frequencyHz,
            sampleRate: sampleRate
        )
    }

    /// Evaluates the exact Audio EQ Cookbook biquad magnitude response (in dB) at `evalFrequencyHz`.
    /// - `.notch`: 0 dB passband with a deep rejection null at `frequencyHz`.
    /// - `.bandPass`: constant 0 dB peak gain at `frequencyHz` with ±6 dB/octave skirt roll-off.
    /// - `.allPass`: flat 0.0 dB magnitude across all frequencies (phase rotation only).
    public static func magnitudeDB(
        filterType: EQFilterType,
        frequencyHz: Double,
        gainDb: Double = 0.0,
        q: Double = 0.7071067811865476,
        at evalFrequencyHz: Double,
        sampleRate: Double = 48_000.0
    ) -> Double {
        guard sampleRate.isFinite, sampleRate > 0,
              evalFrequencyHz.isFinite, evalFrequencyHz >= 0,
              frequencyHz.isFinite else {
            return 0.0
        }

        if filterType == .allPass {
            return 0.0
        }

        let safeFreq = min(max(frequencyHz, 1.0), sampleRate * 0.495)
        let safeQ = max(q.isFinite ? q : 0.7071067811865476, 0.05)
        let safeGain = gainDb.isFinite ? gainDb : 0.0
        let w0 = 2.0 * Double.pi * safeFreq / sampleRate
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let alpha = sinW0 / (2.0 * safeQ)

        let b0: Double
        let b1: Double
        let b2: Double
        let a0: Double
        let a1: Double
        let a2: Double

        switch filterType {
        case .peaking:
            if abs(safeGain) < 1e-6 { return 0.0 }
            let A = pow(10.0, safeGain / 40.0)
            b0 = 1.0 + alpha * A
            b1 = -2.0 * cosW0
            b2 = 1.0 - alpha * A
            a0 = 1.0 + alpha / A
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha / A

        case .lowShelf:
            if abs(safeGain) < 1e-6 { return 0.0 }
            let A = pow(10.0, safeGain / 40.0)
            let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha
            let aPlus1 = A + 1.0
            let aMinus1 = A - 1.0
            b0 = A * (aPlus1 - aMinus1 * cosW0 + twoSqrtAAlpha)
            b1 = 2.0 * A * (aMinus1 - aPlus1 * cosW0)
            b2 = A * (aPlus1 - aMinus1 * cosW0 - twoSqrtAAlpha)
            a0 = aPlus1 + aMinus1 * cosW0 + twoSqrtAAlpha
            a1 = -2.0 * (aMinus1 + aPlus1 * cosW0)
            a2 = aPlus1 + aMinus1 * cosW0 - twoSqrtAAlpha

        case .highShelf:
            if abs(safeGain) < 1e-6 { return 0.0 }
            let A = pow(10.0, safeGain / 40.0)
            let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha
            let aPlus1 = A + 1.0
            let aMinus1 = A - 1.0
            b0 = A * (aPlus1 + aMinus1 * cosW0 + twoSqrtAAlpha)
            b1 = -2.0 * A * (aMinus1 + aPlus1 * cosW0)
            b2 = A * (aPlus1 + aMinus1 * cosW0 - twoSqrtAAlpha)
            a0 = aPlus1 - aMinus1 * cosW0 + twoSqrtAAlpha
            a1 = 2.0 * (aMinus1 - aPlus1 * cosW0)
            a2 = aPlus1 - aMinus1 * cosW0 - twoSqrtAAlpha

        case .lowPass:
            b0 = (1.0 - cosW0) * 0.5
            b1 = 1.0 - cosW0
            b2 = (1.0 - cosW0) * 0.5
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha

        case .highPass:
            b0 = (1.0 + cosW0) * 0.5
            b1 = -(1.0 + cosW0)
            b2 = (1.0 + cosW0) * 0.5
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha

        case .notch:
            b0 = 1.0
            b1 = -2.0 * cosW0
            b2 = 1.0
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha

        case .bandPass:
            // Constant 0 dB peak gain band-pass (Audio EQ Cookbook)
            b0 = alpha
            b1 = 0.0
            b2 = -alpha
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha

        case .allPass:
            b0 = 1.0 - alpha
            b1 = -2.0 * cosW0
            b2 = 1.0 + alpha
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha
        }

        guard abs(a0) > 1e-18 else { return 0.0 }
        let invA0 = 1.0 / a0
        let nb0 = b0 * invA0
        let nb1 = b1 * invA0
        let nb2 = b2 * invA0
        let na1 = a1 * invA0
        let na2 = a2 * invA0

        let w = 2.0 * Double.pi * evalFrequencyHz / sampleRate
        let cosW = cos(w)
        let sinW = sin(w)
        let cos2W = cos(2.0 * w)
        let sin2W = sin(2.0 * w)

        let numRe = nb0 + nb1 * cosW + nb2 * cos2W
        let numIm = -nb1 * sinW - nb2 * sin2W
        let denRe = 1.0 + na1 * cosW + na2 * cos2W
        let denIm = -na1 * sinW - na2 * sin2W

        let numMagSq = numRe * numRe + numIm * numIm
        let denMagSq = denRe * denRe + denIm * denIm
        guard denMagSq > 1e-30 else { return 0.0 }

        let mag = sqrt(numMagSq / denMagSq)
        return 20.0 * log10(max(mag, 1e-12))
    }

    /// Evaluates the cascaded magnitude response (in dB) of `bands` plus `preampDb` at `frequencyHz`.
    public static func combinedMagnitudeDB(
        bands: [EQBand],
        preampDb: Double = 0.0,
        at frequencyHz: Double,
        sampleRate: Double = 48_000.0
    ) -> Double {
        var total = preampDb.isFinite ? preampDb : 0.0
        for band in bands where band.isEnabled {
            total += magnitudeDB(for: band, at: frequencyHz, sampleRate: sampleRate)
        }
        return total
    }

    /// Gains for `bands` whose summed response passes through `targetsDb` at `frequencies`, one for each band.
    /// Neighbouring bands overlap, so giving every band the wanted gain adds up to about twice the wanted curve.
    public static func gainsMatchingCurve(
        bands: [EQBand],
        targetsDb: [Double],
        at frequencies: [Double],
        sampleRate: Double = 48_000.0
    ) -> [Double] {
        guard bands.count == targetsDb.count, bands.count == frequencies.count, !bands.isEmpty else { return targetsDb }
        // How much each band moves each point when it is raised by 1 dB; close to proportional for larger gains.
        let reach = frequencies.map { hz in
            bands.map { band in
                var band = band
                band.gainDb = 1.0
                return magnitudeDB(for: band, at: hz, sampleRate: sampleRate)
            }
        }
        let overlap = reach.map { max(1.0, $0.reduce(0, +)) }
        var fitted = bands
        for i in fitted.indices {
            fitted[i].gainDb = 0.0
            fitted[i].isEnabled = true
        }
        for _ in 0..<3 {
            var missing = targetsDb
            for i in missing.indices {
                missing[i] -= combinedMagnitudeDB(bands: fitted, at: frequencies[i], sampleRate: sampleRate)
            }
            var change = [Double](repeating: 0.0, count: bands.count)
            for _ in 0..<20 {
                let reached = reach.map { row in zip(row, change).reduce(0.0) { $0 + $1.0 * $1.1 } }
                for i in change.indices { change[i] += (missing[i] - reached[i]) / overlap[i] }
            }
            for i in fitted.indices { fitted[i].gainDb = max(-24.0, min(24.0, fitted[i].gainDb + change[i])) }
        }
        return fitted.map(\.gainDb)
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

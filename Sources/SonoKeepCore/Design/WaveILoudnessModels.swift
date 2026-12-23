import Foundation

// MARK: - Wave I: Broadcast Loudness Telemetry, Machined Jog Disc Geometry & Crossfeed Bode Curve

/// One broadcast loudness telemetry point for rolling sparkline / history meters (100% free).
public struct LoudnessTelemetrySample: Sendable, Hashable, Codable {
    public static let silenceLUFS: Float = -70.0
    public static let silencePeakDBTP: Float = -96.0

    public var momentaryLUFS: Float
    public var shortTermLUFS: Float
    public var truePeakDBTP: Float

    public static let silent = LoudnessTelemetrySample(
        momentaryLUFS: silenceLUFS,
        shortTermLUFS: silenceLUFS,
        truePeakDBTP: silencePeakDBTP
    )

    public init(
        momentaryLUFS: Float = LoudnessTelemetrySample.silenceLUFS,
        shortTermLUFS: Float = LoudnessTelemetrySample.silenceLUFS,
        truePeakDBTP: Float = LoudnessTelemetrySample.silencePeakDBTP
    ) {
        self.momentaryLUFS = momentaryLUFS
        self.shortTermLUFS = shortTermLUFS
        self.truePeakDBTP = truePeakDBTP
    }

    /// Returns a copy with any non-finite values replaced by calibrated silence floors.
    public func sanitized() -> LoudnessTelemetrySample {
        LoudnessTelemetrySample(
            momentaryLUFS: momentaryLUFS.isFinite ? momentaryLUFS : Self.silenceLUFS,
            shortTermLUFS: shortTermLUFS.isFinite ? shortTermLUFS : Self.silenceLUFS,
            truePeakDBTP: truePeakDBTP.isFinite ? truePeakDBTP : Self.silencePeakDBTP
        )
    }
}

/// Fixed-capacity ring buffer of `LoudnessTelemetrySample` values, oldest first (100% free).
public struct LoudnessHistoryBuffer: Sendable, Hashable {
    public static let defaultMaxFrames = 64

    public let maxFrames: Int
    public private(set) var count: Int = 0
    private var head: Int = 0
    private var storage: [LoudnessTelemetrySample]

    public init(maxFrames: Int = LoudnessHistoryBuffer.defaultMaxFrames) {
        let capacity = max(1, maxFrames)
        self.maxFrames = capacity
        self.storage = Array(repeating: .silent, count: capacity)
    }

    public var isEmpty: Bool { count == 0 }
    public var isFull: Bool { count == maxFrames }

    /// Appends one sample, sanitizing non-finite LUFS to `-70` and non-finite peak to `-96`.
    public mutating func append(_ sample: LoudnessTelemetrySample) {
        storage[head] = sample.sanitized()
        head = (head + 1) % maxFrames
        count = min(maxFrames, count + 1)
    }

    /// Sample `index` in chronological order (`0` is oldest retained).
    public func sample(at index: Int) -> LoudnessTelemetrySample {
        precondition(index >= 0 && index < count, "LoudnessHistoryBuffer index out of range")
        let slot = (head - count + index + maxFrames) % maxFrames
        return storage[slot]
    }

    /// Retained samples, oldest first, newest last.
    public var orderedSamples: [LoudnessTelemetrySample] {
        (0..<count).map(sample(at:))
    }

    /// Most recently appended sample, or `nil` when empty.
    public var latest: LoudnessTelemetrySample? {
        count == 0 ? nil : sample(at: count - 1)
    }

    public mutating func reset() {
        for i in storage.indices {
            storage[i] = .silent
        }
        head = 0
        count = 0
    }
}

/// Reference loudness normalization targets for broadcast / mastering comparison (100% free).
public enum LoudnessTargetReference: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case replayGain18
    case streaming14
    case ebuR128
    case appleSoundCheck16

    public var id: String { rawValue }

    public var targetLUFS: Float {
        switch self {
        case .replayGain18: return -18.0
        case .streaming14: return -14.0
        case .ebuR128: return -23.0
        case .appleSoundCheck16: return -16.0
        }
    }

    public var displayName: String {
        switch self {
        case .replayGain18: return String(localized: "ReplayGain (-18 LUFS)")
        case .streaming14: return String(localized: "Streaming (-14 LUFS)")
        case .ebuR128: return String(localized: "EBU R128 (-23 LUFS)")
        case .appleSoundCheck16: return String(localized: "Sound Check (-16 LUFS)")
        }
    }
}

/// Pure deterministic geometry and tactile scrub math for a TP-7-inspired machined aluminum platter.
public struct JogDiscGeometry: Sendable, Hashable {
    public static let defaultRPM: Double = 33.333333333333336
    public static let defaultSecondsPerRevolution: Double = 6.0

    public let elapsedSeconds: Double
    public let durationSeconds: Double
    public let rpm: Double
    /// Continuous clockwise angular displacement in radians (`elapsedSeconds * rpm / 60 * 2π`).
    public let discAngleRadians: Double
    /// Normalized playback progress in `0...1` (`0` when duration is unknown or zero).
    public let progressFraction: Double
    /// Normalized finger-dimple angle in `0..<2π`.
    public let dimpleAngleRadians: Double
    /// Fixed-width elapsed time readout formatted as `MM:SS.d`.
    public let counterText: String

    public init(
        elapsedSeconds: Double,
        durationSeconds: Double,
        rpm: Double = JogDiscGeometry.defaultRPM
    ) {
        let elapsed = elapsedSeconds.isFinite ? max(0.0, elapsedSeconds) : 0.0
        let duration = durationSeconds.isFinite && durationSeconds > 0.0 ? durationSeconds : 0.0
        let effectiveRPM = rpm.isFinite && rpm >= 0.0 ? rpm : Self.defaultRPM

        let twoPi = 2.0 * Double.pi
        let continuousAngle = (elapsed * effectiveRPM / 60.0) * twoPi
        let wrapped = continuousAngle.truncatingRemainder(dividingBy: twoPi)
        let normalizedDimple = wrapped < 0.0 ? wrapped + twoPi : wrapped

        self.elapsedSeconds = elapsed
        self.durationSeconds = duration
        self.rpm = effectiveRPM
        self.discAngleRadians = continuousAngle
        self.progressFraction = duration > 0.0 ? min(1.0, max(0.0, elapsed / duration)) : 0.0
        self.dimpleAngleRadians = normalizedDimple
        self.counterText = Self.formatCounter(elapsed)
    }

    /// Computes a clamped scrub target in seconds from an angular drag delta in radians.
    /// Clockwise (`angularDeltaRadians > 0`) scrubs forward; counter-clockwise scrubs backward.
    public static func seekTarget(
        currentSeconds: Double,
        durationSeconds: Double,
        angularDeltaRadians: Double,
        secondsPerRevolution: Double = JogDiscGeometry.defaultSecondsPerRevolution
    ) -> Double {
        let maxDuration = durationSeconds.isFinite && durationSeconds > 0.0 ? durationSeconds : 0.0
        let current = currentSeconds.isFinite ? currentSeconds : 0.0
        let deltaAngle = angularDeltaRadians.isFinite ? angularDeltaRadians : 0.0
        let secPerRev = secondsPerRevolution.isFinite && secondsPerRevolution > 0.0
            ? secondsPerRevolution
            : Self.defaultSecondsPerRevolution
        let deltaSeconds = (deltaAngle / (2.0 * Double.pi)) * secPerRev
        return min(maxDuration, max(0.0, current + deltaSeconds))
    }

    /// Returns `true` when the drag segment from `(fromX, fromY)` to `(toX, toY)` (centered at the spindle origin)
    /// passes within `deadzoneRadius` of `(0, 0)`, so fast gestures crossing the spindle re-anchor cleanly without a ~180° scrub jump.
    public static func segmentCrossesDeadzone(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        deadzoneRadius: Double
    ) -> Bool {
        let r = max(0.0, deadzoneRadius)
        let rSq = r * r
        let vx = toX - fromX
        let vy = toY - fromY
        let lenSq = vx * vx + vy * vy
        if lenSq <= 1e-12 {
            return (fromX * fromX + fromY * fromY) < rSq
        }
        let t = min(1.0, max(0.0, -(fromX * vx + fromY * vy) / lenSq))
        let cx = fromX + t * vx
        let cy = fromY + t * vy
        return (cx * cx + cy * cy) < rSq
    }

    /// Formats elapsed seconds as `MM:SS.d` (flooring fractional tenths cleanly).
    public static func formatCounter(_ seconds: Double) -> String {
        let clamped = seconds.isFinite ? max(0.0, seconds) : 0.0
        let totalTenths = Int64((clamped * 10.0).rounded(.down))
        let tenths = totalTenths % 10
        let totalSeconds = totalTenths / 10
        let secs = totalSeconds % 60
        let mins = totalSeconds / 60
        return String(format: "%02lld:%02lld.%lld", mins, secs, tenths)
    }
}

/// One frequency-response sample on the analytical Crossfeed DSP Bode plot.
public struct CrossfeedFrequencyPoint: Sendable, Hashable {
    public let frequencyHz: Double
    public let ipsilateralDB: Double
    public let contralateralDB: Double
    public let ildDB: Double

    public init(
        frequencyHz: Double,
        ipsilateralDB: Double,
        contralateralDB: Double,
        ildDB: Double
    ) {
        self.frequencyHz = frequencyHz
        self.ipsilateralDB = ipsilateralDB
        self.contralateralDB = contralateralDB
        self.ildDB = ildDB
    }
}

/// Filter coefficients of the bs2b crossfeed (Boris Mikhaylov's Bauer stereophonic-to-binaural design).
///
/// Each ear receives its own channel through a gentle high boost plus the other channel through a one-pole low-pass.
/// The low-pass supplies the interaural delay by itself (about 0.26 ms in the bass), so no separate delay line is
/// needed and centred sound keeps an even tone instead of being thinned out around 1 kHz by comb filtering.
/// The audio path, the on-screen curves and the crossfeed bench all read from this one definition.
public struct BS2BFilter: Sendable, Equatable {
    public let sampleRate: Double
    /// Cross path: `y = crossInput * x + crossPole * y[-1]`
    public let crossInput: Double
    public let crossPole: Double
    /// Direct path: `y = directInput * x + directPrevious * x[-1] + directPole * y[-1]`
    public let directInput: Double
    public let directPrevious: Double
    public let directPole: Double
    /// Common gain that keeps centred bass at exactly 0 dB.
    public let gain: Double

    public init(cutoffHz: Double, feedLevelDb: Double, sampleRate: Double) {
        let fs = (sampleRate.isFinite && sampleRate >= 8_000) ? sampleRate : 48_000
        let level = abs(feedLevelDb)
        let crossLevelDb = level * -5.0 / 6.0 - 3.0
        let crossGain = pow(10.0, crossLevelDb / 20.0)
        let boost = 1.0 - pow(10.0, (level / 6.0 - 3.0) / 20.0)
        let boostHz = cutoffHz * pow(2.0, (crossLevelDb - 20.0 * log10(boost)) / 12.0)

        let low = exp(-2.0 * Double.pi * cutoffHz / fs)
        let high = exp(-2.0 * Double.pi * boostHz / fs)
        self.sampleRate = fs
        crossInput = crossGain * (1.0 - low)
        crossPole = low
        directInput = 1.0 - boost * (1.0 - high)
        directPrevious = -high
        directPole = high
        gain = 1.0 / (1.0 - boost + crossGain)
    }

    public init?(preset: CrossfeedPreset, sampleRate: Double) {
        guard preset != .off else { return nil }
        self.init(cutoffHz: preset.cutoffHz, feedLevelDb: preset.feedLevelDb, sampleRate: sampleRate)
    }

    /// Complex response of both paths at one frequency.
    public func response(
        frequencyHz: Double
    ) -> (directReal: Double, directImaginary: Double, crossReal: Double, crossImaginary: Double) {
        let w = 2.0 * Double.pi * frequencyHz / sampleRate
        let c = cos(w), s = sin(w)
        // 1 / (1 - pole * e^{-jw})
        func inverse(_ pole: Double) -> (Double, Double) {
            let re = 1.0 - pole * c, im = pole * s
            let m = max(1e-24, re * re + im * im)
            return (re / m, -im / m)
        }
        let low = inverse(crossPole)
        let high = inverse(directPole)
        let numRe = directInput + directPrevious * c, numIm = -directPrevious * s
        return (
            gain * (numRe * high.0 - numIm * high.1),
            gain * (numRe * high.1 + numIm * high.0),
            gain * crossInput * low.0,
            gain * crossInput * low.1
        )
    }

    /// How much later the crossed sound arrives than the direct sound at low frequencies.
    public var interauralDelaySeconds: Double {
        let crossDelay = crossPole / (1.0 - crossPole)
        let directDelay = directPrevious / (directInput + directPrevious) + directPole / (1.0 - directPole)
        return (crossDelay - directDelay) / sampleRate
    }
}

/// Exact digital magnitude and interaural level difference of `BS2BFilter`, for plotting.
public enum CrossfeedFrequencyCurve: Sendable {
    public static let minFrequencyHz: Double = 20.0
    public static let maxFrequencyHz: Double = 20_000.0
    public static let defaultSampleRate: Double = 48_000.0
    private static let disabledContralateralDB: Double = -120.0

    /// Computes exact log-spaced digital magnitude responses (`20 Hz ... 20 kHz`) matching `CrossfeedDSP`.
    public static func compute(
        cutoffHz: Double,
        feedLevelDb: Double,
        pointCount: Int = 64,
        sampleRate: Double = defaultSampleRate
    ) -> [CrossfeedFrequencyPoint] {
        let count = max(2, pointCount)
        let logMin = log10(minFrequencyHz)
        let logMax = log10(maxFrequencyHz)
        let fs = (sampleRate.isFinite && sampleRate >= 8_000.0) ? sampleRate : defaultSampleRate
        let enabled = cutoffHz.isFinite && cutoffHz > 0.0 && feedLevelDb.isFinite

        let filter = BS2BFilter(cutoffHz: enabled ? cutoffHz : 700, feedLevelDb: enabled ? feedLevelDb : 0, sampleRate: fs)

        var points: [CrossfeedFrequencyPoint] = []
        points.reserveCapacity(count)

        for i in 0..<count {
            let fraction = Double(i) / Double(count - 1)
            let freq = pow(10.0, logMin + (logMax - logMin) * fraction)

            guard enabled else {
                points.append(CrossfeedFrequencyPoint(
                    frequencyHz: freq,
                    ipsilateralDB: 0.0,
                    contralateralDB: disabledContralateralDB,
                    ildDB: -disabledContralateralDB
                ))
                continue
            }

            let h = filter.response(frequencyHz: freq)
            let ipsiDB = 20.0 * log10(max(1e-6, hypot(h.directReal, h.directImaginary)))
            let contraDB = 20.0 * log10(max(1e-6, hypot(h.crossReal, h.crossImaginary)))

            points.append(CrossfeedFrequencyPoint(
                frequencyHz: freq,
                ipsilateralDB: ipsiDB,
                contralateralDB: contraDB,
                ildDB: ipsiDB - contraDB
            ))
        }

        return points
    }

    /// Convenience overload computing the exact digital Bode response directly from a `CrossfeedPreset`.
    public static func compute(
        preset: CrossfeedPreset,
        pointCount: Int = 64,
        sampleRate: Double = defaultSampleRate
    ) -> [CrossfeedFrequencyPoint] {
        guard preset != .off else {
            return compute(cutoffHz: 0, feedLevelDb: 0, pointCount: pointCount, sampleRate: sampleRate)
        }
        return compute(cutoffHz: preset.cutoffHz, feedLevelDb: preset.feedLevelDb, pointCount: pointCount, sampleRate: sampleRate)
    }
}

/// Calibrated logarithmic frequency axis tick for the 48-band waterfall spectrogram matching
/// `AudioTelemetryTap.ensureBinRanges(sampleRate:halfN:)` (`28 Hz ... min(20 kHz, sampleRate / 2)`).
public struct SpectrogramFrequencyTick: Sendable, Hashable {
    public let frequencyHz: Double
    public let label: String
    public let compactLabel: String
    /// Normalized vertical position in `0.0...1.0` (`0.0` = bottom 28 Hz, `1.0` = top Nyquist/20 kHz).
    public let fraction: Double

    public init(frequencyHz: Double, label: String, compactLabel: String, fraction: Double) {
        self.frequencyHz = frequencyHz
        self.label = label
        self.compactLabel = compactLabel
        self.fraction = fraction
    }
}

public enum SpectrogramFrequencyAxis: Sendable {
    public static let minFrequencyHz: Double = 28.0
    public static let maxCeilingHz: Double = 20_000.0

    /// Exact upper frequency bound used by `AudioTelemetryTap` for the given sample rate.
    public static func maxFrequencyHz(for sampleRate: Double) -> Double {
        let validRate = (sampleRate.isFinite && sampleRate >= 8_000.0) ? sampleRate : 48_000.0
        let nyquist = min(maxCeilingHz, validRate * 0.5)
        return max(minFrequencyHz * 2.0, nyquist)
    }

    public static func normalizedFraction(for frequencyHz: Double, sampleRate: Double) -> Double {
        let maxHz = maxFrequencyHz(for: sampleRate)
        let clamped = min(maxHz, max(minFrequencyHz, frequencyHz))
        return log(clamped / minFrequencyHz) / log(maxHz / minFrequencyHz)
    }

    /// Returns calibrated ticks ordered from top (`1.0`) to bottom (`0.0`), filtering interior labels
    /// that would crowd the Nyquist ceiling at low sample rates (e.g., 8–22.05 kHz).
    public static func ticks(sampleRate: Double, compact: Bool = false) -> [SpectrogramFrequencyTick] {
        let maxHz = maxFrequencyHz(for: sampleRate)
        let topLong = formatHz(maxHz, compact: false)
        let topShort = formatHz(maxHz, compact: true)

        var result: [SpectrogramFrequencyTick] = [
            SpectrogramFrequencyTick(frequencyHz: maxHz, label: topLong, compactLabel: topShort, fraction: 1.0)
        ]

        let candidates: [(Double, String, String)] = compact
            ? [(1_000.0, "1 kHz", "1k")]
            : [
                (5_000.0, "5 kHz", "5k"),
                (1_000.0, "1 kHz", "1k"),
                (100.0, "100 Hz", "100")
            ]

        for (hz, longLabel, shortLabel) in candidates where hz > minFrequencyHz && hz < maxHz {
            let frac = normalizedFraction(for: hz, sampleRate: sampleRate)
            if frac >= 0.12 && frac <= 0.88 {
                result.append(SpectrogramFrequencyTick(
                    frequencyHz: hz,
                    label: longLabel,
                    compactLabel: shortLabel,
                    fraction: frac
                ))
            }
        }

        result.append(SpectrogramFrequencyTick(
            frequencyHz: minFrequencyHz,
            label: "28 Hz",
            compactLabel: "28 Hz",
            fraction: 0.0
        ))
        return result
    }

    private static func formatHz(_ hz: Double, compact: Bool) -> String {
        if hz >= 1_000.0 {
            let khz = hz / 1_000.0
            let rounded = khz.rounded()
            if abs(khz - rounded) < 0.06 {
                return compact ? "\(Int(rounded))k" : "\(Int(rounded)) kHz"
            }
            return compact ? String(format: "%.1fk", khz) : String(format: "%.1f kHz", khz)
        }
        return "\(Int(clamped: hz.rounded())) Hz"
    }
}

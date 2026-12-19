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
        case .replayGain18: return "ReplayGain (-18 LUFS)"
        case .streaming14: return "Streaming (-14 LUFS)"
        case .ebuR128: return "EBU R128 (-23 LUFS)"
        case .appleSoundCheck16: return "Sound Check (-16 LUFS)"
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

/// Analytical Bode magnitude & ILD response for headphone crossfeed acoustic head-shadowing (100% free).
public enum CrossfeedFrequencyCurve: Sendable {
    public static let minFrequencyHz: Double = 20.0
    public static let maxFrequencyHz: Double = 20_000.0
    private static let ipsilateralShelfDB: Double = 1.5
    private static let disabledContralateralDB: Double = -120.0

    /// Computes log-spaced magnitude responses (`20 Hz ... 20 kHz`) for ipsilateral and contralateral paths.
    public static func compute(
        cutoffHz: Double,
        feedLevelDb: Double,
        pointCount: Int = 64
    ) -> [CrossfeedFrequencyPoint] {
        let count = max(2, pointCount)
        let logMin = log10(minFrequencyHz)
        let logMax = log10(maxFrequencyHz)
        let enabled = cutoffHz.isFinite && cutoffHz > 0.0 && feedLevelDb.isFinite

        let feedGain = enabled ? pow(10.0, -abs(feedLevelDb) / 20.0) : 0.0
        let shelfLinear = pow(10.0, ipsilateralShelfDB / 20.0)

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

            let ratio = freq / cutoffHz
            let ratioSq = ratio * ratio
            let denom = sqrt(1.0 + ratioSq)

            // Contralateral first-order acoustic head-shadow low-pass
            let hCross = max(1e-6, feedGain / denom)
            let contraDB = 20.0 * log10(hCross)

            // Ipsilateral +1.5 dB high-shelf head-shadow compensation, normalized so HF peak == 0 dB
            let hIpsi = sqrt(1.0 + (shelfLinear * ratio) * (shelfLinear * ratio)) / (shelfLinear * denom)
            let ipsiDB = 20.0 * log10(max(1e-6, hIpsi))

            points.append(CrossfeedFrequencyPoint(
                frequencyHz: freq,
                ipsilateralDB: ipsiDB,
                contralateralDB: contraDB,
                ildDB: ipsiDB - contraDB
            ))
        }

        return points
    }

    /// Convenience overload computing the Bode response directly from a `CrossfeedPreset`.
    public static func compute(
        preset: CrossfeedPreset,
        pointCount: Int = 64
    ) -> [CrossfeedFrequencyPoint] {
        compute(cutoffHz: preset.cutoffHz, feedLevelDb: preset.feedLevelDb, pointCount: pointCount)
    }
}

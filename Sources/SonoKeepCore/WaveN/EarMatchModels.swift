import Foundation

// MARK: - EarMatch Ear-Canal Resonance & Balance Probe Models

/// Built-in acoustic test probe modes for locating ear-canal resonances, channel imbalance, and sub-bass roll-off.
public enum EarMatchMode: String, Codable, CaseIterable, Sendable, Hashable {
    case sweptSine
    case narrowbandNoise
    case phantomCenterBalance
    case bassRollOff
}

/// Safe acoustic probe generator configuration.
///
/// Safety invariant: `levelDBFS` is unconditionally clamped to `[-60.0, -24.0] dBFS`
/// across initialization, direct mutation, and JSON decoding so diagnostic tones can never
/// play at unsafe full-scale levels.
public struct EarMatchProbeConfig: Codable, Sendable, Hashable {
    public static let maxSafeLevelDBFS: Double = -24.0
    public static let minLevelDBFS: Double = -60.0

    public var mode: EarMatchMode
    public var frequencyHz: Double {
        didSet { frequencyHz = Self.clamp(frequencyHz, min: 20.0, max: 20_000.0, fallback: 1_000.0) }
    }
    public var levelDBFS: Double {
        didSet { levelDBFS = Self.clamp(levelDBFS, min: Self.minLevelDBFS, max: Self.maxSafeLevelDBFS, fallback: -36.0) }
    }
    public var balance: Double {
        didSet { balance = Self.clamp(balance, min: -1.0, max: 1.0, fallback: 0.0) }
    }
    public var bandwidthOctaves: Double {
        didSet { bandwidthOctaves = Self.clamp(bandwidthOctaves, min: 1.0 / 12.0, max: 2.0, fallback: 1.0 / 3.0) }
    }
    public var durationSeconds: Double {
        didSet { durationSeconds = Self.clamp(durationSeconds, min: 0.25, max: 12.0, fallback: 3.0) }
    }

    public init(
        mode: EarMatchMode = .sweptSine,
        frequencyHz: Double = 1_000.0,
        levelDBFS: Double = -36.0,
        balance: Double = 0.0,
        bandwidthOctaves: Double = 1.0 / 3.0,
        durationSeconds: Double = 3.0
    ) {
        self.mode = mode
        self.frequencyHz = Self.clamp(frequencyHz, min: 20.0, max: 20_000.0, fallback: 1_000.0)
        self.levelDBFS = Self.clamp(levelDBFS, min: Self.minLevelDBFS, max: Self.maxSafeLevelDBFS, fallback: -36.0)
        self.balance = Self.clamp(balance, min: -1.0, max: 1.0, fallback: 0.0)
        self.bandwidthOctaves = Self.clamp(bandwidthOctaves, min: 1.0 / 12.0, max: 2.0, fallback: 1.0 / 3.0)
        self.durationSeconds = Self.clamp(durationSeconds, min: 0.25, max: 12.0, fallback: 3.0)
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case frequencyHz
        case levelDBFS
        case balance
        case bandwidthOctaves
        case durationSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mode: try c.decodeIfPresent(EarMatchMode.self, forKey: .mode) ?? .sweptSine,
            frequencyHz: try c.decodeIfPresent(Double.self, forKey: .frequencyHz) ?? 1_000.0,
            levelDBFS: try c.decodeIfPresent(Double.self, forKey: .levelDBFS) ?? -36.0,
            balance: try c.decodeIfPresent(Double.self, forKey: .balance) ?? 0.0,
            bandwidthOctaves: try c.decodeIfPresent(Double.self, forKey: .bandwidthOctaves) ?? (1.0 / 3.0),
            durationSeconds: try c.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? 3.0
        )
    }

    private static func clamp(_ value: Double, min lo: Double, max hi: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(hi, Swift.max(lo, value))
    }
}

/// A pinned ear-canal resonance peak or dip found during an EarMatch sweep, ready to convert into an `EQBand`.
public struct EarMatchNotchPin: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var frequencyHz: Double {
        didSet { frequencyHz = Self.clamp(frequencyHz, min: 20.0, max: 20_000.0, fallback: 6_500.0) }
    }
    public var gainDb: Double {
        didSet { gainDb = Self.clamp(gainDb, min: -12.0, max: 6.0, fallback: -3.0) }
    }
    public var q: Double {
        didSet { q = Self.clamp(q, min: 0.5, max: 18.0, fallback: 5.0) }
    }
    public var note: String

    public init(
        id: UUID = UUID(),
        frequencyHz: Double,
        gainDb: Double = -3.0,
        q: Double = 5.0,
        note: String = ""
    ) {
        self.id = id
        self.frequencyHz = Self.clamp(frequencyHz, min: 20.0, max: 20_000.0, fallback: 6_500.0)
        self.gainDb = Self.clamp(gainDb, min: -12.0, max: 6.0, fallback: -3.0)
        self.q = Self.clamp(q, min: 0.5, max: 18.0, fallback: 5.0)
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case frequencyHz
        case gainDb
        case q
        case note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            frequencyHz: try c.decodeIfPresent(Double.self, forKey: .frequencyHz) ?? 6_500.0,
            gainDb: try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? -3.0,
            q: try c.decodeIfPresent(Double.self, forKey: .q) ?? 5.0,
            note: try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        )
    }

    /// Converts this EarMatch resonance pin into a surgical parametric peaking `EQBand`.
    public func asEQBand() -> EQBand {
        EQBand(
            id: id,
            frequencyHz: frequencyHz,
            gainDb: gainDb,
            q: q,
            filterType: .peaking,
            isEnabled: true
        )
    }

    private static func clamp(_ value: Double, min lo: Double, max hi: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return Swift.min(hi, Swift.max(lo, value))
    }
}

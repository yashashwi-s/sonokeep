import Foundation

// MARK: - Wave L2 Harmonic Key (Camelot / Open Key / Standard Notation)

/// Harmonic relationship between two keys on the Camelot wheel, measured from `self` to `other`.
public enum HarmonicCompatibility: String, Codable, Sendable, Hashable, CaseIterable {
    /// Same key (for example `8A → 8A`).
    case exact
    /// Relative major/minor (same Camelot number, `A ↔ B`).
    case relative
    /// One step around the wheel in the same mode (`±1`, a perfect fifth up or down).
    case adjacentFifth
    /// Two steps clockwise in the same mode (`+2`, the classic "energy lift").
    case energyLift
    /// Anything else.
    case clash

    /// Normalized compatibility score in `0...1`. Higher is smoother.
    public var score: Double {
        switch self {
        case .exact: return 1.0
        case .relative: return 0.75
        case .adjacentFifth: return 0.7
        case .energyLift: return 0.4
        case .clash: return 0.0
        }
    }

    /// `true` for the three classic "harmonic mixing" moves (same, relative, ±1).
    public var isHarmonicMatch: Bool {
        switch self {
        case .exact, .relative, .adjacentFifth: return true
        case .energyLift, .clash: return false
        }
    }

    public var displayName: String {
        switch self {
        case .exact: return String(localized: "Same key")
        case .relative: return String(localized: "Relative")
        case .adjacentFifth: return String(localized: "Adjacent fifth")
        case .energyLift: return String(localized: "Energy lift")
        case .clash: return String(localized: "Clash")
        }
    }
}

/// Public musical key model shared by Auto-DJ, the Wave L flow planner, the Camelot dial, and
/// the `track_harmonic_analysis` side table. Formats and parses standard (`"A minor"`), short
/// (`"Am"`), Camelot (`"8A"`), and Open Key (`"1m"`) notation.
public struct HarmonicKey: Codable, Sendable, Hashable, Identifiable, CustomStringConvertible {
    /// Camelot wheel number `1...12`.
    public let camelotNumber: Int
    /// `true` = major (Camelot `B`, Open Key `d`), `false` = minor (Camelot `A`, Open Key `m`).
    public let isMajor: Bool

    /// Creates a key from its Camelot position. Out-of-range numbers wrap around the 12-step wheel.
    public init(camelotNumber: Int, isMajor: Bool) {
        self.camelotNumber = Self.wrapWheel(camelotNumber)
        self.isMajor = isMajor
    }

    public var id: String { camelotCode }
    public var description: String { camelotCode }

    // MARK: Pitch class

    /// Tonic pitch class (`0 = C ... 11 = B`).
    public var pitchClass: Int {
        let steps = camelotNumber - 8
        let base = isMajor ? 0 : 9
        return Self.mod12(base + 7 * steps)
    }

    /// Builds a key from its tonic pitch class (`0 = C ... 11 = B`) and mode.
    public static func from(pitchClass: Int, isMajor: Bool) -> HarmonicKey {
        let pc = mod12(pitchClass)
        let reference = isMajor ? 0 : 9
        // 7 is its own inverse modulo 12, so `steps = 7 · (pc − reference) mod 12`.
        let steps = mod12(7 * (pc - reference))
        return HarmonicKey(camelotNumber: 8 + steps, isMajor: isMajor)
    }

    /// Dense index for analyzers and storage: `0...11` major (by pitch class), `12...23` minor.
    public var keyIndex: Int {
        isMajor ? pitchClass : 12 + pitchClass
    }

    /// Inverse of `keyIndex`. Returns `nil` outside `0...23`.
    public init?(keyIndex: Int) {
        guard (0...23).contains(keyIndex) else { return nil }
        self = Self.from(pitchClass: keyIndex % 12, isMajor: keyIndex < 12)
    }

    /// The 24 keys in Camelot order (`1A, 1B, 2A, 2B, ... 12B`).
    public static let allKeys: [HarmonicKey] = (1...12).flatMap { number in
        [HarmonicKey(camelotNumber: number, isMajor: false), HarmonicKey(camelotNumber: number, isMajor: true)]
    }

    // MARK: Formatting

    /// Camelot code, for example `"8A"`.
    public var camelotCode: String {
        "\(camelotNumber)\(isMajor ? "B" : "A")"
    }

    /// Open Key code, for example `"1m"` (A minor) or `"1d"` (C major).
    public var openKeyCode: String {
        "\(openKeyNumber)\(isMajor ? "d" : "m")"
    }

    /// Open Key wheel number `1...12` (`8B`/`8A` → `1`).
    public var openKeyNumber: Int {
        Self.mod12(camelotNumber - 8) + 1
    }

    private static let majorTonicNames = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
    private static let minorTonicNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "G#", "A", "Bb", "B"]

    /// Tonic spelled the way DJ software and tag editors usually spell it for this mode.
    public var tonicName: String {
        isMajor ? Self.majorTonicNames[pitchClass] : Self.minorTonicNames[pitchClass]
    }

    /// Standard name, for example `"A minor"` or `"Db major"`.
    public var standardName: String {
        "\(tonicName) \(isMajor ? "major" : "minor")"
    }

    /// Short name, for example `"Am"` or `"Db"`.
    public var shortName: String {
        isMajor ? tonicName : "\(tonicName)m"
    }

    // MARK: Wheel relationships

    /// Relative major/minor (same Camelot number, other mode).
    public var relative: HarmonicKey {
        HarmonicKey(camelotNumber: camelotNumber, isMajor: !isMajor)
    }

    /// Moves `steps` positions clockwise around the wheel in the same mode.
    public func movedAroundWheel(by steps: Int) -> HarmonicKey {
        HarmonicKey(camelotNumber: camelotNumber + steps, isMajor: isMajor)
    }

    /// Harmonic relationship of a transition from `self` to `other`.
    /// `.energyLift` is directional: it only applies for `+2` clockwise in the same mode.
    public func compatibility(with other: HarmonicKey) -> HarmonicCompatibility {
        if self == other { return .exact }
        if camelotNumber == other.camelotNumber { return .relative }
        guard isMajor == other.isMajor else { return .clash }
        let clockwise = Self.mod12(other.camelotNumber - camelotNumber)
        if clockwise == 1 || clockwise == 11 { return .adjacentFifth }
        if clockwise == 2 { return .energyLift }
        return .clash
    }

    /// Convenience for `compatibility(with:).score`.
    public func compatibilityScore(with other: HarmonicKey) -> Double {
        compatibility(with: other).score
    }

    /// Keys reachable without a clash: same, relative, `±1`, and the `+2` energy lift.
    public var compatibleNeighbors: Set<HarmonicKey> {
        [
            self,
            relative,
            movedAroundWheel(by: 1),
            movedAroundWheel(by: -1),
            movedAroundWheel(by: 2)
        ]
    }

    /// Signed wheel distance from `self` to `other` in the same mode (`-5...6`), or `nil` across modes.
    public func signedWheelSteps(to other: HarmonicKey) -> Int? {
        guard isMajor == other.isMajor else { return nil }
        let clockwise = Self.mod12(other.camelotNumber - camelotNumber)
        return clockwise > 6 ? clockwise - 12 : clockwise
    }

    // MARK: Parsing

    /// Parses Camelot (`"8A"`, `"12B"`), Open Key (`"1m"`, `"12d"`), and standard notation
    /// (`"A minor"`, `"Am"`, `"A min"`, `"F#m"`, `"Gb"`, `"B♭ major"`, `"Ebm"`). Returns `nil` when
    /// the string is empty or not a key.
    ///
    /// Standard notation follows the historic Auto-DJ rules: the string is case-folded, so `"Am"`
    /// and `"AM"` both mean A minor, and a bare letter (`"a"`) means the major key.
    public static func parse(_ raw: String) -> HarmonicKey? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: "♯", with: "#")
            .replacingOccurrences(of: "♭", with: "b")
        s = s.uppercased()
        for junk in [" ", "-", "_", "\t"] {
            s = s.replacingOccurrences(of: junk, with: "")
        }
        guard !s.isEmpty else { return nil }

        // Camelot (1A...12B) and Open Key (1M...12D) both start with digits.
        if let last = s.last, let number = Int(s.dropLast()), (1...12).contains(number) {
            switch last {
            case "A": return HarmonicKey(camelotNumber: number, isMajor: false)
            case "B": return HarmonicKey(camelotNumber: number, isMajor: true)
            case "M": return HarmonicKey(camelotNumber: number + 7, isMajor: false)
            case "D": return HarmonicKey(camelotNumber: number + 7, isMajor: true)
            default: return nil
            }
        }

        s = s.replacingOccurrences(of: "MAJOR", with: "")
            .replacingOccurrences(of: "MAJ", with: "")
            .replacingOccurrences(of: "MINOR", with: "M")
            .replacingOccurrences(of: "MIN", with: "M")

        var chars = Array(s)
        guard let letter = chars.first, let natural = naturalPitchClass(letter) else { return nil }
        chars.removeFirst()

        var pitch = natural
        if let accidental = chars.first {
            if accidental == "#" {
                pitch += 1
                chars.removeFirst()
            } else if accidental == "B" {
                pitch -= 1
                chars.removeFirst()
            }
        }

        var isMajor = true
        if chars.first == "M" {
            isMajor = false
            chars.removeFirst()
        }
        guard chars.isEmpty else { return nil }
        return from(pitchClass: pitch, isMajor: isMajor)
    }

    private static func naturalPitchClass(_ letter: Character) -> Int? {
        switch letter {
        case "C": return 0
        case "D": return 2
        case "E": return 4
        case "F": return 5
        case "G": return 7
        case "A": return 9
        case "B": return 11
        default: return nil
        }
    }

    private static func mod12(_ value: Int) -> Int {
        ((value % 12) + 12) % 12
    }

    private static func wrapWheel(_ number: Int) -> Int {
        mod12(number - 1) + 1
    }
}

// MARK: - Persisted On-Device Harmonic Analysis (track_harmonic_analysis)

/// One row of the `track_harmonic_analysis` side table: detected key, confidence, tuning, and tempo.
/// Tags are never written automatically from this record.
public struct TrackHarmonicAnalysis: Codable, Sendable, Equatable, Hashable, Identifiable {
    public static let currentAnalyzerVersion: Int = 1

    public var trackID: UUID
    public var fileSize: Int64
    /// File modification time (seconds since 1970) used to invalidate stale analysis.
    public var modificationTime: Double
    public var key: HarmonicKey?
    /// Best-minus-runner-up profile correlation, `0...1`.
    public var confidence: Double
    /// Runner-up key (exposes relative major/minor ambiguity).
    public var secondKey: HarmonicKey?
    /// Tuning offset from A = 440 Hz in cents.
    public var tuningCents: Double
    public var bpm: Double?
    public var bpmConfidence: Double
    public var analyzerVersion: Int
    public var analyzedAt: Date

    public var id: UUID { trackID }

    public init(
        trackID: UUID,
        fileSize: Int64 = 0,
        modificationTime: Double = 0,
        key: HarmonicKey?,
        confidence: Double,
        secondKey: HarmonicKey? = nil,
        tuningCents: Double = 0,
        bpm: Double? = nil,
        bpmConfidence: Double = 0,
        analyzerVersion: Int = TrackHarmonicAnalysis.currentAnalyzerVersion,
        analyzedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.fileSize = fileSize
        self.modificationTime = modificationTime
        self.key = key
        self.confidence = confidence.isFinite ? min(1, max(0, confidence)) : 0
        self.secondKey = secondKey
        self.tuningCents = tuningCents.isFinite ? tuningCents : 0
        self.bpm = bpm.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.bpmConfidence = bpmConfidence.isFinite ? min(1, max(0, bpmConfidence)) : 0
        self.analyzerVersion = analyzerVersion
        self.analyzedAt = analyzedAt
    }

    /// Reference pitch implied by `tuningCents`, for example `438.0` Hz.
    public var referencePitchHz: Double {
        440.0 * pow(2.0, tuningCents / 1200.0)
    }

    /// `true` when this analysis still describes the file on disk with the current analyzer.
    public func isFresh(fileSize: Int64, modificationTime: Double, analyzerVersion: Int = TrackHarmonicAnalysis.currentAnalyzerVersion) -> Bool {
        self.fileSize == fileSize
            && abs(self.modificationTime - modificationTime) < 1.0
            && self.analyzerVersion >= analyzerVersion
    }
}

/// Key and tempo chosen between a measurement and the file's own tags.
public struct EffectiveHarmonics: Sendable, Equatable {
    /// A measurement below this is close to a guess, so it never replaces a tag the user already has.
    public static let minimumConfidence = 0.35

    public private(set) var key: HarmonicKey?
    public private(set) var keyConfidence: Double
    public private(set) var isKeyFromTag: Bool
    public private(set) var bpm: Double?
    public private(set) var bpmConfidence: Double

    public var isKeyReliable: Bool { keyConfidence >= Self.minimumConfidence }
    public var isBPMReliable: Bool { bpmConfidence >= Self.minimumConfidence }

    public init(track: Track, analysis: TrackHarmonicAnalysis?) {
        let taggedKey = track.musicalKey.flatMap(HarmonicKey.parse)
        let taggedBPM = track.bpm.map(Double.init)
        key = taggedKey
        keyConfidence = taggedKey != nil ? 1.0 : 0.0
        isKeyFromTag = taggedKey != nil
        bpm = taggedBPM
        bpmConfidence = taggedBPM != nil ? 1.0 : 0.0
        guard let analysis else { return }
        if let measured = analysis.key, taggedKey == nil || analysis.confidence >= Self.minimumConfidence {
            key = measured
            keyConfidence = analysis.confidence
            isKeyFromTag = false
        }
        if let measured = analysis.bpm, taggedBPM == nil || analysis.bpmConfidence >= Self.minimumConfidence {
            bpm = taggedBPM.flatMap { Self.isSameTempo($0, inAnotherOctave: measured) ? $0 : nil } ?? measured
            bpmConfidence = analysis.bpmConfidence
        }
    }

    /// The measurement cannot tell 85 from 170 beats per minute, so a tag that says exactly half or double is right.
    private static func isSameTempo(_ tagged: Double, inAnotherOctave measured: Double) -> Bool {
        guard tagged > 0, measured > 0 else { return false }
        let octaves = abs(log2(tagged / measured))
        return abs(octaves - 1) < 0.06
    }
}

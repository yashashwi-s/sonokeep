import CryptoKit
import Foundation
import SonoKeepCore

/// Which source slot the listener is auditioning or guessing in a double-blind ABX session.
public enum ABXSource: String, Codable, Sendable, Hashable, CaseIterable {
    case a = "A"
    case b = "B"
}

/// Audition slot (`A`, `B`, hidden `X`, or complementary hidden `Y` where `Y != X`).
public enum ABXAuditionSlot: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case a = "A"
    case b = "B"
    case x = "X"
    case y = "Y"
    public var id: String { rawValue }
}

/// Immutable record of one double-blind trial.
public struct ABXTrialRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { index }
    public let index: Int
    /// Ground-truth identity of X (`A` or `B`), kept hidden from the listener until the session completes.
    public let hiddenX: ABXSource
    public var guess: ABXSource?
    public var timestamp: Date?

    public var isCorrect: Bool? {
        guard let guess else { return nil }
        return guess == hiddenX
    }

    public init(index: Int, hiddenX: ABXSource, guess: ABXSource? = nil, timestamp: Date? = nil) {
        self.index = index
        self.hiddenX = hiddenX
        self.guess = guess
        self.timestamp = timestamp
    }
}

/// Statistical summary for a completed or in-progress ABX session.
public struct ABXStatistics: Sendable, Equatable {
    public let completedTrials: Int
    public let totalTrials: Int
    public let correctGuesses: Int
    /// Exact one-tailed binomial cumulative probability `P(K >= correctGuesses | n = completedTrials, p = 0.5)`.
    public let pValue: Double
    public let accuracyPercent: Double

    public var verdict: String {
        guard completedTrials > 0 else { return String(localized: "No trials completed") }
        if pValue < 0.01 {
            return String(localized: "Highly significant difference detected (p < 0.01)")
        } else if pValue < 0.05 {
            return String(localized: "Statistically significant difference detected (p < 0.05)")
        } else {
            return String(localized: "No statistically significant difference (p ≥ 0.05)")
        }
    }

    public init(completedTrials: Int, totalTrials: Int, correctGuesses: Int, pValue: Double) {
        self.completedTrials = completedTrials
        self.totalTrials = totalTrials
        self.correctGuesses = correctGuesses
        self.pValue = pValue
        self.accuracyPercent = completedTrials > 0 ? (Double(correctGuesses) / Double(completedTrials)) * 100.0 : 0.0
    }
}

/// Configuration for a double-blind ABX session.
public struct ABXSessionConfig: Sendable, Equatable {
    public var trackA: Track
    public var trackB: Track
    public var trialCount: Int
    public var loudnessMatchEnabled: Bool
    public var loopStartSeconds: Double
    public var loopEndSeconds: Double?
    /// Measured loudness-matching gain trim for Track B in dB (`I_A - I_B`), taking precedence over ReplayGain tags.
    public var loudnessMatchOverrideDb: Double?
    /// Time offset mapping position in A onto position in B (`t_B = t_A + offset + drift * t_A`).
    public var alignmentOffsetSeconds: Double
    /// Linear speed drift of B relative to A in parts per million (`+3000` = B runs 0.3% long).
    public var alignmentDriftPPM: Double

    /// True when either an explicit measured override or ReplayGain tags on both tracks are available.
    public var hasMeasuredLoudnessMatch: Bool {
        if let overrideDb = loudnessMatchOverrideDb, overrideDb.isFinite {
            return true
        }
        return trackA.replayGainTrackDb != nil && trackB.replayGainTrackDb != nil
    }

    /// Honest warning emitted when loudness matching is enabled without a measured fingerprint override
    /// or ReplayGain tags on both tracks (preventing silent 0 dB loudness-bias).
    public var missingLoudnessMatchWarning: String? {
        guard loudnessMatchEnabled, !hasMeasuredLoudnessMatch else { return nil }
        return String(localized: "Loudness match unavailable: neither a measured master fingerprint nor ReplayGain tags exist for both tracks. Level differences may bias blind results.")
    }

    /// Maps a playback position in Track A (seconds) onto the aligned position in Track B (`t_B = t_A + offset + drift · t_A`).
    public func alignedPositionForB(fromPositionA positionA: Double) -> Double {
        guard positionA.isFinite else { return 0.0 }
        let mapped = positionA + alignmentOffsetSeconds + (alignmentDriftPPM * 1e-6) * positionA
        return max(0.0, mapped.isFinite ? mapped : 0.0)
    }

    /// First and last position in A where both A and B have audio, with two seconds left to listen to.
    public var sharedRangeInA: (first: Double, last: Double) {
        let scale = max(0.5, 1.0 + alignmentDriftPPM * 1e-6)
        let endA = trackA.effectiveDurationSeconds
        let endB = trackB.effectiveDurationSeconds
        let last = min(
            endA > 0 ? endA : .infinity,
            endB > 0 ? (endB - alignmentOffsetSeconds) / scale : .infinity
        ) - 2.0
        return (max(0.0, -alignmentOffsetSeconds / scale), last)
    }

    /// Where A starts so that A and B both have audio there. A, B, X and Y all use this point,
    /// so a late or misaligned start can't give X away.
    public func sharedStartInA(requested: Double) -> Double {
        let (first, last) = sharedRangeInA
        guard requested > 0.25, requested < last else { return first }
        return max(first, requested)
    }

    public init(
        trackA: Track,
        trackB: Track,
        trialCount: Int = 16,
        loudnessMatchEnabled: Bool = true,
        loopStartSeconds: Double = 0,
        loopEndSeconds: Double? = nil,
        loudnessMatchOverrideDb: Double? = nil,
        alignmentOffsetSeconds: Double = 0.0,
        alignmentDriftPPM: Double = 0.0
    ) {
        self.trackA = trackA
        self.trackB = trackB
        self.trialCount = max(4, min(50, trialCount))
        self.loudnessMatchEnabled = loudnessMatchEnabled
        self.loopStartSeconds = max(0, loopStartSeconds)
        self.loopEndSeconds = loopEndSeconds
        self.loudnessMatchOverrideDb = loudnessMatchOverrideDb.flatMap { $0.isFinite ? $0 : nil }
        self.alignmentOffsetSeconds = alignmentOffsetSeconds.isFinite ? alignmentOffsetSeconds : 0.0
        self.alignmentDriftPPM = alignmentDriftPPM.isFinite ? alignmentDriftPPM : 0.0
    }
}

/// foobar2000-grade Double-Blind ABX Comparator state machine and statistical engine.
///
/// Key scientific guarantees:
/// - Cryptographically fair per-trial coin flip (`SystemRandomNumberGenerator`).
/// - Strict blind lock: `revealedTrials` returns `nil` until every trial is answered (or explicitly ended).
/// - Automatic ReplayGain/LUFS loudness-matching gain delta so level differences do not bias perception.
/// - Exact one-tailed binomial p-value computed in log-space (`lgamma`) with zero overflow.
/// - Verifiable report export including SHA-256 checksums of both compared audio files.
public final class ABXComparatorEngine: @unchecked Sendable {
    public enum Phase: String, Sendable, Equatable {
        case idle
        case running
        case completed
    }

    public private(set) var phase: Phase = .idle
    public private(set) var config: ABXSessionConfig? = nil
    public private(set) var currentTrialIndex: Int = 0
    public private(set) var activeSlot: ABXAuditionSlot = .a
    public private(set) var startedAt: Date? = nil
    public private(set) var completedAt: Date? = nil

    private var trials: [ABXTrialRecord] = []

    public init() {}

    /// Starts a fresh randomized double-blind ABX session.
    public func startSession(config: ABXSessionConfig) {
        var rng = SystemRandomNumberGenerator()
        startSession(config: config, using: &rng)
    }

    /// Starts a deterministic session with a custom RNG (for unit tests).
    public func startSession<R: RandomNumberGenerator>(config: ABXSessionConfig, using rng: inout R) {
        self.config = config
        self.trials = (0..<config.trialCount).map { idx in
            let hidden: ABXSource = Bool.random(using: &rng) ? .a : .b
            return ABXTrialRecord(index: idx, hiddenX: hidden)
        }
        self.currentTrialIndex = 0
        self.activeSlot = .a
        self.startedAt = Date()
        self.completedAt = nil
        self.phase = .running
    }

    public func reset() {
        phase = .idle
        config = nil
        trials = []
        currentTrialIndex = 0
        activeSlot = .a
        startedAt = nil
        completedAt = nil
    }

    /// Resolves which physical track (`trackA` or `trackB`) should play when auditioning slot `A`, `B`, `X`, or `Y`.
    public func trackForAuditionSlot(_ slot: ABXAuditionSlot) -> Track? {
        guard let config else { return nil }
        activeSlot = slot
        switch slot {
        case .a:
            return config.trackA
        case .b:
            return config.trackB
        case .x:
            guard currentTrialIndex < trials.count else { return config.trackA }
            return trials[currentTrialIndex].hiddenX == .a ? config.trackA : config.trackB
        case .y:
            guard currentTrialIndex < trials.count else { return config.trackB }
            return trials[currentTrialIndex].hiddenX == .a ? config.trackB : config.trackA
        }
    }

    /// Resolves the aligned start position in seconds for `slot` given a reference timestamp in Track A.
    /// Applies Track B's offset and speed drift whenever `slot` maps to Track B (including hidden X/Y).
    public func alignedStartPosition(for slot: ABXAuditionSlot, fromPositionA positionA: Double) -> Double {
        let basePos = positionA.isFinite ? max(0.0, positionA) : 0.0
        guard let config else { return basePos }
        let mapsToB: Bool
        switch slot {
        case .a:
            mapsToB = false
        case .b:
            mapsToB = true
        case .x:
            guard currentTrialIndex < trials.count else { mapsToB = false; break }
            mapsToB = (trials[currentTrialIndex].hiddenX == .b)
        case .y:
            guard currentTrialIndex < trials.count else { mapsToB = true; break }
            mapsToB = (trials[currentTrialIndex].hiddenX == .a)
        }
        return mapsToB ? config.alignedPositionForB(fromPositionA: basePos) : basePos
    }

    /// Gain trim in dB to apply to Track B so it matches Track A's loudness within ±0.05 dB.
    /// Prefers measured `config.loudnessMatchOverrideDb` over ReplayGain tags; returns `0.0` when
    /// disabled or when neither override nor both ReplayGain tags exist.
    /// Positive means B should be boosted; negative means B should be attenuated.
    public var loudnessMatchGainDbForB: Double {
        guard let config, config.loudnessMatchEnabled else { return 0.0 }
        if let overrideDb = config.loudnessMatchOverrideDb, overrideDb.isFinite {
            return overrideDb
        }
        guard let rgA = config.trackA.replayGainTrackDb,
              let rgB = config.trackB.replayGainTrackDb else {
            return 0.0
        }
        // If Track A needs -4 dB to hit target and Track B needs -7 dB, Track B is 3 dB louder than A -> trim B by -3 dB.
        return rgB + SurroundMixLevel.quieterDb(channels: config.trackB.channels)
            - rgA - SurroundMixLevel.quieterDb(channels: config.trackA.channels)
    }

    /// The gains actually applied while auditioning. Neither is ever above 0 dB.
    public var levelMatch: LevelMatch { LevelMatch(gainForB: loudnessMatchGainDbForB) }

    /// Records the listener's blind guess (`X == A` or `X == B`) for the active trial and advances.
    @discardableResult
    public func submitGuess(_ guess: ABXSource) -> Bool {
        guard phase == .running, currentTrialIndex < trials.count else { return false }
        trials[currentTrialIndex].guess = guess
        trials[currentTrialIndex].timestamp = Date()
        currentTrialIndex += 1
        if currentTrialIndex >= trials.count {
            phase = .completed
            completedAt = Date()
        }
        return true
    }

    /// Ends the session early while keeping only answered trials in the final statistical report.
    public func finishEarly() {
        guard phase == .running else { return }
        trials = trials.filter { $0.guess != nil }
        phase = .completed
        completedAt = Date()
    }

    public var totalTrials: Int {
        trials.count
    }

    public var answeredTrialCount: Int {
        trials.filter { $0.guess != nil }.count
    }

    /// Strictly nil while the session is still running so the UI cannot accidentally leak hidden trial identities!
    public var revealedTrials: [ABXTrialRecord]? {
        guard phase == .completed else { return nil }
        return trials
    }

    /// Final statistics (returns nil while running to preserve true double-blind integrity).
    public var revealedStatistics: ABXStatistics? {
        guard phase == .completed else { return nil }
        let answered = trials.filter { $0.guess != nil }
        let correct = answered.filter { $0.isCorrect == true }.count
        let p = Self.oneTailedBinomialPValue(correct: correct, trials: answered.count)
        return ABXStatistics(
            completedTrials: answered.count,
            totalTrials: trials.count,
            correctGuesses: correct,
            pValue: p
        )
    }

    /// Exact one-tailed binomial cumulative probability `P(K >= correct | n = trials, p = 0.5)`.
    /// Computed in log-space so large trial counts never overflow floating point.
    public static func oneTailedBinomialPValue(correct: Int, trials n: Int) -> Double {
        guard n > 0 else { return 1.0 }
        let kMin = max(0, min(n, correct))
        if kMin == 0 { return 1.0 }
        // Precompute log(i!) for i = 0...n
        var logFact = [Double](repeating: 0.0, count: n + 1)
        if n >= 2 {
            for i in 2...n {
                logFact[i] = logFact[i - 1] + log(Double(i))
            }
        }
        let logHalfN = Double(n) * log(0.5)
        var sum = 0.0
        for k in kMin...n {
            let logComb = logFact[n] - logFact[k] - logFact[n - k]
            sum += exp(logComb + logHalfN)
        }
        return min(1.0, max(0.0, sum))
    }

    /// Generates a foobar2000-style verifiable ABX session report with SHA-256 file fingerprints.
    public func generateVerificationReport() -> String? {
        guard phase == .completed,
              let config,
              let stats = revealedStatistics else {
            return nil
        }

        let shaA = Self.fileSHA256Hex(path: config.trackA.filePath) ?? "unavailable"
        let shaB = Self.fileSHA256Hex(path: config.trackB.filePath) ?? "unavailable"
        let iso = ISO8601DateFormatter()

        var lines: [String] = []
        lines.append("SonoKeep Double-Blind ABX Comparator Report")
        lines.append("==========================================")
        lines.append("Started:   \(startedAt.map { iso.string(from: $0) } ?? "-")")
        lines.append("Completed: \(completedAt.map { iso.string(from: $0) } ?? "-")")
        lines.append("")
        // MP3 and AAC store no bit depth, so their bitrate is listed instead.
        func formatLine(_ track: Track) -> String {
            let detail = track.storedBitDepth.map { " / \($0)-bit" } ?? (track.bitrateKbps > 0 ? " / \(track.bitrateKbps) kbps" : "")
            return "\(track.format.displayName) · \(track.sampleRate) Hz\(detail)"
        }
        lines.append("File A: \(config.trackA.displayTitle) (\(formatLine(config.trackA)))")
        lines.append("  Path:   \(config.trackA.filePath)")
        lines.append("  SHA256: \(shaA)")
        lines.append("File B: \(config.trackB.displayTitle) (\(formatLine(config.trackB)))")
        lines.append("  Path:   \(config.trackB.filePath)")
        lines.append("  SHA256: \(shaB)")
        lines.append("")
        let loudnessSource: String
        if !config.loudnessMatchEnabled {
            loudnessSource = "OFF"
        } else if config.loudnessMatchOverrideDb != nil {
            loudnessSource = "ON, measured (\(levelMatch.label))"
        } else if config.hasMeasuredLoudnessMatch {
            loudnessSource = "ON, from ReplayGain tags (\(levelMatch.label))"
        } else {
            loudnessSource = "ON, but not applied (no measurement and no ReplayGain tags)"
        }
        lines.append("Loudness Matching: \(loudnessSource)")
        if abs(config.alignmentOffsetSeconds) > 1e-6 || abs(config.alignmentDriftPPM) > 1e-3 {
            lines.append(String(format: "Time Alignment:    offset %+.3f s, drift %+.0f ppm", config.alignmentOffsetSeconds, config.alignmentDriftPPM))
        }
        lines.append("")
        lines.append("Trial Log:")
        for t in trials {
            let g = t.guess?.rawValue ?? "-"
            let mark = (t.isCorrect == true) ? "CORRECT" : "WRONG"
            lines.append(String(format: "  Trial %02d: X=%@  Guess=%@  [%@]", t.index + 1, t.hiddenX.rawValue, g, mark))
        }
        lines.append("")
        lines.append(String(format: "Score: %d / %d (%.1f%%)", stats.correctGuesses, stats.completedTrials, stats.accuracyPercent))
        lines.append(String(format: "Probability of guessing (one-tailed binomial p): %.6f", stats.pValue))
        lines.append("Verdict: \(stats.verdict)")
        return lines.joined(separator: "\n") + "\n"
    }

    public static func fileSHA256Hex(path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // A read error must not produce the checksum of half a file.
            guard let chunk = try? handle.readChunk(upToCount: 262_144) else { return nil }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

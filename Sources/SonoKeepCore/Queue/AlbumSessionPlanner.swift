import Foundation

// MARK: - Wave L3 Album Sessions ("Sides" and "Heard in Full")

/// Physical medium template used to split an album into contiguous sides.
public enum AlbumSideMedium: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    /// 12-inch LP at 33⅓ rpm: at most 22:00 per side.
    case vinylLP12
    /// Compact cassette sized through `CassetteDesignation.forProgram(seconds:)`.
    case cassette
    /// Compact Disc: one side per disc.
    case cd

    public var id: String { rawValue }

    public static let vinylMaxSideSeconds: Double = 22 * 60

    public var displayName: String {
        switch self {
        case .vinylLP12: return String(localized: "12″ LP")
        case .cassette: return String(localized: "Cassette")
        case .cd: return String(localized: "CD")
        }
    }
}

/// One contiguous side (or disc) of an album session.
public struct AlbumSide: Codable, Sendable, Hashable, Identifiable {
    public let index: Int
    /// `"Side A"`, `"Side B"`, … or `"Disc 1"`, `"Disc 2"`, ….
    public let label: String
    public let trackIDs: [UUID]
    public let totalDurationSeconds: Double

    public var id: Int { index }

    public init(index: Int, label: String, trackIDs: [UUID], totalDurationSeconds: Double) {
        self.index = index
        self.label = label
        self.trackIDs = trackIDs
        self.totalDurationSeconds = totalDurationSeconds
    }

    /// `"Side A"` style label for a zero-based side index (`A…Z`, then `AA`, `AB`, …).
    public static func sideLabel(index: Int) -> String {
        String(localized: "Side \(letters(for: index))")
    }

    static func letters(for index: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var n = max(0, index)
        var out = ""
        repeat {
            out = String(alphabet[n % 26]) + out
            n = n / 26 - 1
        } while n >= 0
        return out
    }
}

/// One entry in album play order.
public struct AlbumSessionEntry: Codable, Sendable, Hashable {
    public let trackID: UUID
    public let durationSeconds: Double
    public let discNumber: Int?

    public init(trackID: UUID, durationSeconds: Double, discNumber: Int? = nil) {
        self.trackID = trackID
        self.durationSeconds = durationSeconds.isFinite ? max(0, durationSeconds) : 0
        self.discNumber = discNumber
    }
}

/// Optimal contiguous side partition for an album.
public struct AlbumSessionPlan: Codable, Sendable, Hashable {
    public let medium: AlbumSideMedium
    public let sides: [AlbumSide]
    /// Tape length chosen for `.cassette`, otherwise `nil`.
    public let cassetteDesignation: CassetteDesignation?
    /// Capacity per side used by the partition (`nil` for CD).
    public let sideCapacitySeconds: Double?
    public let entries: [AlbumSessionEntry]

    public init(medium: AlbumSideMedium, sides: [AlbumSide], cassetteDesignation: CassetteDesignation?, sideCapacitySeconds: Double?, entries: [AlbumSessionEntry]) {
        self.medium = medium
        self.sides = sides
        self.cassetteDesignation = cassetteDesignation
        self.sideCapacitySeconds = sideCapacitySeconds
        self.entries = entries
    }

    public var orderedTrackIDs: [UUID] { entries.map(\.trackID) }
    public var totalDurationSeconds: Double { entries.reduce(0) { $0 + $1.durationSeconds } }
    public var longestSideSeconds: Double { sides.map(\.totalDurationSeconds).max() ?? 0 }

    /// `true` when some side exceeds the medium capacity (a single track longer than a side).
    public var exceedsCapacity: Bool {
        guard let cap = sideCapacitySeconds else { return false }
        return longestSideSeconds > cap + 1e-6
    }

    public func side(containingTrackID trackID: UUID) -> AlbumSide? {
        sides.first { $0.trackIDs.contains(trackID) }
    }

    /// Seconds left on the current side from `elapsedInTrack` seconds into `trackID`.
    public func remainingSecondsOnSide(forTrackID trackID: UUID, elapsedInTrack: Double) -> Double? {
        guard let side = side(containingTrackID: trackID),
              let position = side.trackIDs.firstIndex(of: trackID) else { return nil }
        let durations = Dictionary(entries.map { ($0.trackID, $0.durationSeconds) }, uniquingKeysWith: { first, _ in first })
        let current = durations[trackID] ?? 0
        let elapsed = min(current, max(0, elapsedInTrack.isFinite ? elapsedInTrack : 0))
        let after = side.trackIDs[(position + 1)...].reduce(0.0) { $0 + (durations[$1] ?? 0) }
        return (current - elapsed) + after
    }

    /// Glance line, for example `"Side A · 3 of 6"`.
    public func glanceLabel(forTrackID trackID: UUID) -> String? {
        guard let side = side(containingTrackID: trackID),
              let position = side.trackIDs.firstIndex(of: trackID) else { return nil }
        return String(localized: "\(side.label) · \(position + 1) of \(side.trackIDs.count)")
    }
}

/// Deterministic, pure side planner (linear-partition DP minimizing the longest side).
public enum AlbumSessionPlanner {
    /// Plans sides for `tracks`, sorted into disc / CUE track / track order first.
    public static func plan(tracks: [Track], medium: AlbumSideMedium) -> AlbumSessionPlan {
        let ordered = EditionMatcher.playOrder(tracks)
        let entries = ordered.map {
            AlbumSessionEntry(trackID: $0.id, durationSeconds: $0.effectiveDurationSeconds, discNumber: $0.discNumber)
        }
        return plan(entries: entries, medium: medium)
    }

    /// Plans sides for `entries`, which must already be in play order.
    public static func plan(entries: [AlbumSessionEntry], medium: AlbumSideMedium) -> AlbumSessionPlan {
        guard !entries.isEmpty else {
            return AlbumSessionPlan(medium: medium, sides: [], cassetteDesignation: medium == .cassette ? .c90 : nil, sideCapacitySeconds: nil, entries: [])
        }
        let durations = entries.map(\.durationSeconds)
        let total = durations.reduce(0, +)

        switch medium {
        case .cd:
            var groups: [(disc: Int, items: [AlbumSessionEntry])] = []
            for entry in entries {
                let disc = entry.discNumber ?? 1
                if let last = groups.last, last.disc == disc {
                    groups[groups.count - 1].items.append(entry)
                } else {
                    groups.append((disc, [entry]))
                }
            }
            let sides = groups.enumerated().map { index, group in
                AlbumSide(
                    index: index,
                    label: String(localized: "Disc \(group.disc)"),
                    trackIDs: group.items.map(\.trackID),
                    totalDurationSeconds: group.items.reduce(0) { $0 + $1.durationSeconds }
                )
            }
            return AlbumSessionPlan(medium: .cd, sides: sides, cassetteDesignation: nil, sideCapacitySeconds: nil, entries: entries)

        case .vinylLP12:
            let capacity = AlbumSideMedium.vinylMaxSideSeconds
            let bounds = partitionFitting(durations: durations, capacity: capacity, minimumSides: 2)
            return AlbumSessionPlan(medium: .vinylLP12, sides: makeSides(entries: entries, bounds: bounds), cassetteDesignation: nil, sideCapacitySeconds: capacity, entries: entries)

        case .cassette:
            // Start from the shortest tape that holds the programme; move up when the contiguous
            // two-side split does not fit. Beyond C-120, use as many C-120 sides as needed.
            var designation = CassetteDesignation.forProgram(seconds: total)
            let ladder: [CassetteDesignation] = [.c60, .c90, .c120]
            var startIndex = ladder.firstIndex(of: designation) ?? 1
            while startIndex < ladder.count {
                designation = ladder[startIndex]
                let capacity = Double(designation.minutesPerSide * 60)
                let bounds = linearPartition(durations: durations, parts: min(2, durations.count))
                if maxPartSum(durations: durations, bounds: bounds) <= capacity + 1e-9 {
                    return AlbumSessionPlan(medium: .cassette, sides: makeSides(entries: entries, bounds: bounds), cassetteDesignation: designation, sideCapacitySeconds: capacity, entries: entries)
                }
                startIndex += 1
            }
            designation = .c120
            let capacity = Double(designation.minutesPerSide * 60)
            let bounds = partitionFitting(durations: durations, capacity: capacity, minimumSides: 2)
            return AlbumSessionPlan(medium: .cassette, sides: makeSides(entries: entries, bounds: bounds), cassetteDesignation: designation, sideCapacitySeconds: capacity, entries: entries)
        }
    }

    /// Fewest sides (at least `minimumSides`, at most one per track) whose optimal split fits `capacity`.
    /// When no split fits (a single track longer than a side), every track gets its own side.
    static func partitionFitting(durations: [Double], capacity: Double, minimumSides: Int) -> [Range<Int>] {
        let n = durations.count
        guard n > 0 else { return [] }
        let safeCapacity = (capacity.isFinite && capacity > 1) ? capacity : 1.0
        let total = durations.reduce(0.0) { $0 + ($1.isFinite ? max(0, $1) : 0) }
        let ratio = (total / safeCapacity).rounded(.up)
        let lowerBound: Int
        if !ratio.isFinite || ratio >= Double(n) {
            lowerBound = n
        } else if ratio <= 1 {
            lowerBound = 1
        } else {
            lowerBound = Int(ratio)
        }
        var k = min(n, max(minimumSides, lowerBound))
        while k <= n {
            let bounds = linearPartition(durations: durations, parts: k)
            if maxPartSum(durations: durations, bounds: bounds) <= safeCapacity + 1e-9 {
                return bounds
            }
            k += 1
        }
        return linearPartition(durations: durations, parts: n)
    }

    /// Optimal contiguous split of `durations` into exactly `parts` non-empty ranges minimizing the
    /// largest range sum. Ties keep earlier sides as long as possible (deterministic).
    public static func linearPartition(durations: [Double], parts requested: Int) -> [Range<Int>] {
        let n = durations.count
        guard n > 0 else { return [] }
        let k = max(1, min(requested, n))
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + durations[i] }

        // cost[j][i]: minimal largest-part sum splitting the first i items into j parts.
        var cost = [[Double]](repeating: [Double](repeating: .infinity, count: n + 1), count: k + 1)
        var split = [[Int]](repeating: [Int](repeating: 0, count: n + 1), count: k + 1)
        cost[0][0] = 0
        for j in 1...k {
            for i in j...n {
                var best = Double.infinity
                var bestP = j - 1
                // The last part covers items p..<i.
                for p in stride(from: i - 1, through: j - 1, by: -1) {
                    let candidate = max(cost[j - 1][p], prefix[i] - prefix[p])
                    if candidate < best - 1e-9 {
                        best = candidate
                        bestP = p
                    }
                }
                cost[j][i] = best
                split[j][i] = bestP
            }
        }

        var bounds: [Range<Int>] = []
        var end = n
        var j = k
        while j > 0 {
            let start = split[j][end]
            bounds.insert(start..<end, at: 0)
            end = start
            j -= 1
        }
        return bounds
    }

    static func maxPartSum(durations: [Double], bounds: [Range<Int>]) -> Double {
        bounds.map { range in range.reduce(0.0) { $0 + durations[$1] } }.max() ?? 0
    }

    private static func makeSides(entries: [AlbumSessionEntry], bounds: [Range<Int>]) -> [AlbumSide] {
        bounds.enumerated().map { index, range in
            let slice = Array(entries[range])
            return AlbumSide(
                index: index,
                label: AlbumSide.sideLabel(index: index),
                trackIDs: slice.map(\.trackID),
                totalDurationSeconds: slice.reduce(0) { $0 + $1.durationSeconds }
            )
        }
    }
}

// MARK: - Session Ledger Record

/// Playback options locked off during a session and restored on exit.
public struct AlbumSessionPlaybackState: Codable, Sendable, Hashable {
    public var shuffleEnabled: Bool
    public var crossfadeEnabled: Bool
    public var skipSilenceEnabled: Bool
    /// Repeat mode raw value as used by the host app (for example `"off"`, `"all"`, `"one"`).
    public var repeatMode: String

    public init(shuffleEnabled: Bool, crossfadeEnabled: Bool, skipSilenceEnabled: Bool, repeatMode: String) {
        self.shuffleEnabled = shuffleEnabled
        self.crossfadeEnabled = crossfadeEnabled
        self.skipSilenceEnabled = skipSilenceEnabled
        self.repeatMode = repeatMode
    }

    /// The locked session state: shuffle, crossfade, skip-silence, and repeat all off.
    public static let sessionLocked = AlbumSessionPlaybackState(shuffleEnabled: false, crossfadeEnabled: false, skipSilenceEnabled: false, repeatMode: "off")
}

/// One row of the `album_sessions` ledger ("listening receipt").
public struct AlbumSessionRecord: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var albumKey: String
    public var albumTitle: String
    public var albumArtist: String
    public var medium: AlbumSideMedium
    public var startedAt: Date
    public var endedAt: Date
    public var tracksHeard: Int
    public var tracksTotal: Int
    public var skipped: Int
    public var sideBreaks: Int
    public var heardInFull: Bool
    /// Programme length of the tracks heard (seconds).
    public var listenedSeconds: Double
    public var longestPauseSeconds: Double
    /// For example `"FLAC 24/96 → Hugo 2 · bit-perfect throughout"`.
    public var signalPathSummary: String?

    public init(
        id: UUID = UUID(),
        albumKey: String,
        albumTitle: String = "",
        albumArtist: String = "",
        medium: AlbumSideMedium = .vinylLP12,
        startedAt: Date,
        endedAt: Date,
        tracksHeard: Int,
        tracksTotal: Int,
        skipped: Int = 0,
        sideBreaks: Int = 0,
        heardInFull: Bool,
        listenedSeconds: Double = 0,
        longestPauseSeconds: Double = 0,
        signalPathSummary: String? = nil
    ) {
        self.id = id
        self.albumKey = albumKey
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.medium = medium
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.tracksHeard = tracksHeard
        self.tracksTotal = tracksTotal
        self.skipped = skipped
        self.sideBreaks = sideBreaks
        self.heardInFull = heardInFull
        self.listenedSeconds = listenedSeconds
        self.longestPauseSeconds = longestPauseSeconds
        self.signalPathSummary = signalPathSummary
    }
}

extension AlbumSessionRecord {
    /// Added only when every moment of the session was bit-perfect.
    public static let bitPerfectSuffix = "· bit-perfect throughout"

    /// The saved text is always English; this is how it is shown.
    public static func shownSummary(_ summary: String?) -> String? {
        summary?.replacingOccurrences(of: bitPerfectSuffix, with: String(localized: "· bit-perfect throughout"))
    }

    /// Version 1.0 wrote "· bit-perfect" for every session in Exclusive Mode, MP3s included. It proves nothing.
    static func withoutUnprovenClaim(_ summary: String?) -> String? {
        guard let summary, summary.hasSuffix("· bit-perfect") else { return summary }
        let rest = summary.dropLast("· bit-perfect".count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }
}

// MARK: - Session State Machine

/// Pure "Heard in Full" state machine. Feed it player events; it never touches playback itself.
///
/// An album is **Heard in Full** when every track accumulated at least 90% of its duration through
/// contiguous forward playback in album order (seeking straight to 90%+ does not count), nothing
/// was skipped, and no single pause lasted 6 hours or more.
public struct AlbumSessionTracker: Sendable, Equatable {
    public static let heardFraction: Double = 0.9
    public static let maximumPauseSeconds: TimeInterval = 6 * 3600
    /// Largest single forward position delta treated as continuous playback rather than a seek.
    public static let maximumContinuousStepSeconds: Double = 6.0

    private struct TrackPlaybackProgress: Sendable, Equatable {
        var accumulatedHeardSeconds: Double = 0
        var lastSamplePosition: Double? = nil
        var lastSampleTimestamp: Date? = nil
    }

    public let sessionID: UUID
    public let albumKey: String
    public let albumTitle: String
    public let albumArtist: String
    public let plan: AlbumSessionPlan
    public let startedAt: Date
    /// Options to restore when the session ends.
    public let restoredPlaybackState: AlbumSessionPlaybackState
    public var signalPathSummary: String?

    public private(set) var heard: [Bool]
    public private(set) var expectedIndex: Int = 0
    public private(set) var currentIndex: Int?
    public private(set) var skippedCount: Int = 0
    public private(set) var outOfOrder: Bool = false
    public private(set) var sideBreaks: Int = 0
    public private(set) var longestPauseSeconds: TimeInterval = 0
    public private(set) var pausedAt: Date?
    public private(set) var endedAt: Date?

    private let trackIndex: [UUID: Int]
    private var trackProgress: [TrackPlaybackProgress]
    private var currentSkipRecorded = false

    public init(
        sessionID: UUID = UUID(),
        albumKey: String,
        albumTitle: String = "",
        albumArtist: String = "",
        plan: AlbumSessionPlan,
        startedAt: Date,
        previousPlaybackState: AlbumSessionPlaybackState,
        signalPathSummary: String? = nil
    ) {
        self.sessionID = sessionID
        self.albumKey = albumKey
        self.albumTitle = albumTitle
        self.albumArtist = albumArtist
        self.plan = plan
        self.startedAt = startedAt
        self.restoredPlaybackState = previousPlaybackState
        self.signalPathSummary = signalPathSummary
        self.heard = Array(repeating: false, count: plan.entries.count)
        self.trackProgress = Array(repeating: TrackPlaybackProgress(), count: plan.entries.count)
        var index: [UUID: Int] = [:]
        for (i, entry) in plan.entries.enumerated() where index[entry.trackID] == nil {
            index[entry.trackID] = i
        }
        self.trackIndex = index
    }

    /// Playback state to apply while the session runs.
    public var sessionPlaybackState: AlbumSessionPlaybackState { .sessionLocked }

    public var isActive: Bool { endedAt == nil }
    public var tracksHeard: Int { heard.filter { $0 }.count }
    public var tracksTotal: Int { heard.count }

    /// `true` when the album currently satisfies every "Heard in Full" rule.
    public var isHeardInFull: Bool {
        !heard.isEmpty && heard.allSatisfy { $0 } && skippedCount == 0 && !outOfOrder
            && longestPauseSeconds < Self.maximumPauseSeconds
    }

    /// A track began playing.
    public mutating func trackStarted(_ trackID: UUID, at date: Date) {
        guard isActive else { return }
        resumeIfPaused(at: date)
        guard let index = trackIndex[trackID] else {
            outOfOrder = true
            return
        }
        if let current = currentIndex, current != index {
            if !heard[current] && !currentSkipRecorded {
                // Leaving a track before 90% counts as a skip.
                skippedCount += 1
            }
            if let fromSide = plan.side(containingTrackID: plan.entries[current].trackID)?.index,
               let toSide = plan.side(containingTrackID: trackID)?.index,
               toSide == fromSide + 1 {
                sideBreaks += 1
            }
        }
        if currentIndex != index && index != expectedIndex {
            outOfOrder = true
        }
        if currentIndex != index {
            currentSkipRecorded = false
        }
        currentIndex = index
    }

    /// Genuine forward playback seconds accumulated for `trackID` so far.
    public func accumulatedHeardSeconds(for trackID: UUID) -> Double {
        guard let index = trackIndex[trackID] else { return 0 }
        return trackProgress[index].accumulatedHeardSeconds
    }

    /// Playback progress for `trackID` as a fraction `0...1` of its duration.
    public mutating func progress(_ trackID: UUID, fraction: Double, at date: Date) {
        guard isActive, let index = trackIndex[trackID], fraction.isFinite else { return }
        let clamped = max(0, min(1, fraction))
        let entryDuration = plan.entries[index].durationSeconds
        if entryDuration > 0 {
            progress(trackID, positionSeconds: clamped * entryDuration, durationSeconds: entryDuration, at: date)
            return
        }
        resumeIfPaused(at: date)
        if currentIndex == nil {
            currentIndex = index
            if index != expectedIndex { outOfOrder = true }
        }
        guard clamped >= 1.0, !heard[index] else { return }
        if index == expectedIndex {
            heard[index] = true
            expectedIndex += 1
        } else {
            outOfOrder = true
        }
    }

    /// Progress expressed in seconds. Accumulates only genuine forward playback ticks;
    /// large forward jumps (seeks) advance the cursor without adding heard credit.
    public mutating func progress(_ trackID: UUID, positionSeconds: Double, durationSeconds: Double, at date: Date) {
        guard isActive, let index = trackIndex[trackID] else { return }
        guard positionSeconds.isFinite, durationSeconds.isFinite else { return }
        let effectiveDuration = durationSeconds > 0 ? durationSeconds : plan.entries[index].durationSeconds
        guard effectiveDuration > 0 else { return }

        resumeIfPaused(at: date)
        if currentIndex == nil {
            currentIndex = index
            if index != expectedIndex { outOfOrder = true }
        }

        let pos = max(0, min(effectiveDuration, positionSeconds))
        var state = trackProgress[index]
        if let lastPos = state.lastSamplePosition {
            let deltaPos = pos - lastPos
            if deltaPos > 0 && deltaPos <= Self.maximumContinuousStepSeconds {
                var credit = deltaPos
                if let lastTime = state.lastSampleTimestamp {
                    let wallElapsed = date.timeIntervalSince(lastTime)
                    if wallElapsed > 0.001 {
                        credit = min(credit, wallElapsed + 2.0)
                    } else if wallElapsed < -0.001 {
                        credit = 0
                    }
                }
                state.accumulatedHeardSeconds = min(effectiveDuration, state.accumulatedHeardSeconds + credit)
            }
        } else if pos <= Self.maximumContinuousStepSeconds {
            state.accumulatedHeardSeconds = min(effectiveDuration, state.accumulatedHeardSeconds + pos)
        }
        state.lastSamplePosition = pos
        state.lastSampleTimestamp = date
        trackProgress[index] = state

        guard !heard[index],
              state.accumulatedHeardSeconds + 1e-6 >= effectiveDuration * Self.heardFraction else {
            return
        }
        if index == expectedIndex {
            heard[index] = true
            expectedIndex += 1
        } else {
            outOfOrder = true
        }
    }

    /// The listener explicitly skipped (next button, seek past the end, queue jump).
    public mutating func skipped(_ trackID: UUID, at date: Date) {
        guard isActive else { return }
        resumeIfPaused(at: date)
        if let index = trackIndex[trackID], heard[index] { return }
        if let index = trackIndex[trackID], index == currentIndex {
            if currentSkipRecorded { return }
            currentSkipRecorded = true
        }
        skippedCount += 1
    }

    public mutating func paused(at date: Date) {
        guard isActive, pausedAt == nil else { return }
        pausedAt = date
    }

    public mutating func resumed(at date: Date) {
        resumeIfPaused(at: date)
    }

    /// Ends the session and returns the ledger record. Session options should then be restored
    /// from `restoredPlaybackState`.
    @discardableResult
    public mutating func finish(at date: Date) -> AlbumSessionRecord {
        if isActive {
            // A pause still open at the end only counts when the album was not finished before it.
            if let pausedAt, !heard.allSatisfy({ $0 }) {
                longestPauseSeconds = max(longestPauseSeconds, date.timeIntervalSince(pausedAt))
            }
            pausedAt = nil
            endedAt = date
        }
        return record
    }

    /// Current ledger snapshot.
    public var record: AlbumSessionRecord {
        let listened = zip(plan.entries, heard).reduce(0.0) { $0 + ($1.1 ? $1.0.durationSeconds : 0) }
        return AlbumSessionRecord(
            id: sessionID,
            albumKey: albumKey,
            albumTitle: albumTitle,
            albumArtist: albumArtist,
            medium: plan.medium,
            startedAt: startedAt,
            endedAt: endedAt ?? startedAt,
            tracksHeard: tracksHeard,
            tracksTotal: tracksTotal,
            skipped: skippedCount,
            sideBreaks: sideBreaks,
            heardInFull: isHeardInFull,
            listenedSeconds: listened,
            longestPauseSeconds: longestPauseSeconds,
            signalPathSummary: signalPathSummary
        )
    }

    private mutating func resumeIfPaused(at date: Date) {
        guard let pausedAt else { return }
        longestPauseSeconds = max(longestPauseSeconds, max(0, date.timeIntervalSince(pausedAt)))
        self.pausedAt = nil
        if let current = currentIndex,
           trackProgress.indices.contains(current),
           trackProgress[current].lastSampleTimestamp != nil {
            trackProgress[current].lastSampleTimestamp = date
        }
    }
}

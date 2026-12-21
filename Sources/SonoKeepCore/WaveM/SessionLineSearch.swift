import Foundation

// MARK: - Wave M Scene III ("Session Lines") Evidence-Backed Credit Graph Search

/// Typed entity kind so same-name entities of different kinds are never equated.
public enum CreditEntityKind: String, Codable, Sendable, CaseIterable, Hashable, Comparable {
    case contributor
    case orchestra
    case label
    case catalogSeries

    public static func < (lhs: CreditEntityKind, rhs: CreditEntityKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Typed canonical credit identity preserving raw display spelling and diacritics while normalizing
/// keys via Unicode NFC, collapsed whitespace, and stable locale-independent case folding.
public struct CreditID: Codable, Sendable, Equatable, Hashable, Comparable {
    public let kind: CreditEntityKind
    public let normalizedKey: String
    public let displayName: String

    public init(kind: CreditEntityKind, displayName: String, normalizedKey: String? = nil) {
        let cleanedDisplay = Self.cleanDisplay(displayName)
        self.kind = kind
        self.displayName = cleanedDisplay
        self.normalizedKey = normalizedKey.map(Self.normalizeKey) ?? Self.normalizeKey(cleanedDisplay)
    }

    public static func == (lhs: CreditID, rhs: CreditID) -> Bool {
        lhs.kind == rhs.kind && lhs.normalizedKey == rhs.normalizedKey
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(normalizedKey)
    }

    public static func < (lhs: CreditID, rhs: CreditID) -> Bool {
        if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
        return lhs.normalizedKey < rhs.normalizedKey
    }

    /// Trims and collapses whitespace while preserving diacritics and original casing.
    public static func cleanDisplay(_ raw: String) -> String {
        raw.precomposedStringWithCanonicalMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Canonical Unicode NFC + collapsed whitespace + stable POSIX/locale-independent case fold.
    public static func normalizeKey(_ raw: String) -> String {
        cleanDisplay(raw).lowercased()
    }

    private static let placeholderHubKeys: Set<String> = [
        "various artists",
        "various",
        "va",
        "v.a.",
        "v/a",
        "unknown artist",
        "unknown",
        "[unknown]",
        "anonymous",
        "traditional",
        "soundtrack"
    ]

    /// Returns `true` for generic placeholder hubs that must never act as intermediate transfer bridges.
    public static func isPlaceholderHub(_ normalizedKey: String) -> Bool {
        normalizedKey.isEmpty || placeholderHubKeys.contains(normalizedKey)
    }

    public var isPlaceholderHub: Bool {
        Self.isPlaceholderHub(normalizedKey)
    }
}

/// Normalized role on an incidence edge (`entity <-> track <-> edition`).
public enum CreditRole: String, Codable, Sendable, CaseIterable, Hashable {
    case artist
    case albumArtist
    case composer
    case conductor
    case performer
    case orchestra
    case producer
    case engineer
    case soloist
    case featuredArtist
    case label
    case catalogSeries
    case other

    /// Album artist alone is release context and cannot synthesize a solid same-track collaboration.
    public var isReleaseContextOnly: Bool {
        self == .albumArtist
    }

    /// Publication roles form dashed opt-in lines rather than performer collaborations.
    public var isPublication: Bool {
        self == .label || self == .catalogSeries
    }

    /// Maps explicit custom-field tag keys (e.g. `PRODUCER`, `RECORDINGENGINEER`, `SOLOIST`)
    /// onto canonical `CreditRole` values without promoting arbitrary performers or unrelated tags.
    public static func role(forCustomFieldKey rawKey: String) -> CreditRole? {
        let folded = rawKey
            .precomposedStringWithCanonicalMapping
            .uppercased()
            .filter { $0.isLetter || $0.isNumber }
        switch folded {
        case "PRODUCER", "COPRODUCER", "EXECUTIVEPRODUCER":
            return .producer
        case "ENGINEER", "RECORDINGENGINEER", "MIXINGENGINEER", "MASTERINGENGINEER", "SOUNDENGINEER", "AUDIOENGINEER":
            return .engineer
        case "SOLOIST":
            return .soloist
        case "FEATUREDARTIST", "FEATURING":
            return .featuredArtist
        case "PERFORMER", "PERSONNEL", "MUSICIAN", "INSTRUMENTALIST":
            return .performer
        case "COMPOSER", "SONGWRITER":
            return .composer
        case "CONDUCTOR":
            return .conductor
        case "ORCHESTRA", "ENSEMBLE":
            return .orchestra
        default:
            return nil
        }
    }

    /// Extracts an alphabetic catalog-series prefix that precedes a serial number
    /// (e.g., `"BN 81595"` -> `"BN"`, `"ECM-1064"` -> `"ECM"`). Returns `nil` when absent or numeric-only.
    public static func catalogSeriesPrefix(from catalogNumber: String?) -> String? {
        guard let raw = catalogNumber else { return nil }
        let trimmed = CreditID.cleanDisplay(raw)
        guard !trimmed.isEmpty else { return nil }

        var prefixScalars: [UnicodeScalar] = []
        var sawSeparatorOrDigit = false
        var sawDigitAfterPrefix = false

        for scalar in trimmed.unicodeScalars {
            if !sawSeparatorOrDigit && CharacterSet.letters.contains(scalar) {
                prefixScalars.append(scalar)
            } else if CharacterSet.decimalDigits.contains(scalar) {
                sawSeparatorOrDigit = true
                sawDigitAfterPrefix = true
                break
            } else if scalar == " " || scalar == "-" || scalar == "_" || scalar == "." {
                if !prefixScalars.isEmpty {
                    sawSeparatorOrDigit = true
                } else {
                    return nil
                }
            } else {
                return nil
            }
        }

        guard !prefixScalars.isEmpty, sawDigitAfterPrefix else { return nil }
        return String(String.UnicodeScalarView(prefixScalars)).uppercased()
    }
}

/// One indexed incidence connecting a typed entity, role, literal tag proof, track, and optional confirmed edition.
public struct CreditOccurrence: Codable, Sendable, Equatable, Hashable {
    public let entity: CreditID
    public let role: CreditRole
    public let trackID: UUID
    public let sourceKey: String
    public let rawValue: String
    /// Confirmed edition identity (`mb:...`, `discogs:...`, `phys:...`, `labelcat:...`), or `nil` when unconfirmed.
    public let releaseKey: String?
    public let releaseYear: Int?
    public let albumTitle: String
    public let trackTitle: String
    public let discNumber: Int?
    public let trackNumber: Int?
    public let isPlayable: Bool
    public let isCompilation: Bool
    /// Optional single-artist external ID populated ONLY when a track has a single unambiguous artist tag.
    public let externalArtistID: String?

    public var isConfirmedEdition: Bool {
        guard let releaseKey else { return false }
        return !releaseKey.isEmpty
    }

    /// Stable occurrence key immune to `credit_occurrence` index rebuilds, used for local per-occurrence splits/merges.
    public var occurrenceKey: String {
        "\(entity.kind.rawValue)|\(entity.normalizedKey)|\(trackID.uuidString)|\(role.rawValue)|\(sourceKey)|\(rawValue)"
    }

    public init(
        entity: CreditID,
        role: CreditRole,
        trackID: UUID,
        sourceKey: String,
        rawValue: String,
        releaseKey: String? = nil,
        releaseYear: Int? = nil,
        albumTitle: String = "",
        trackTitle: String = "",
        discNumber: Int? = nil,
        trackNumber: Int? = nil,
        isPlayable: Bool = true,
        isCompilation: Bool = false,
        externalArtistID: String? = nil
    ) {
        self.entity = entity
        self.role = role
        self.trackID = trackID
        self.sourceKey = sourceKey
        self.rawValue = rawValue
        self.releaseKey = (releaseKey?.isEmpty == true) ? nil : releaseKey
        self.releaseYear = releaseYear.flatMap { $0 > 0 ? $0 : nil }
        self.albumTitle = albumTitle
        self.trackTitle = trackTitle
        self.discNumber = discNumber
        self.trackNumber = trackNumber
        self.isPlayable = isPlayable
        self.isCompilation = isCompilation
        self.externalArtistID = (externalArtistID?.isEmpty == true) ? nil : externalArtistID
    }
}

/// Keyset pagination cursor for `LibraryDatabase.creditOccurrences(entity:after:limit:)`.
public struct CreditCursor: Codable, Sendable, Equatable, Hashable {
    public let lastTrackID: String
    public let lastRole: String
    public let lastSourceKey: String
    public let lastRawValue: String

    public init(lastTrackID: String, lastRole: String, lastSourceKey: String, lastRawValue: String) {
        self.lastTrackID = lastTrackID
        self.lastRole = lastRole
        self.lastSourceKey = lastSourceKey
        self.lastRawValue = lastRawValue
    }

    public init(after occurrence: CreditOccurrence) {
        self.lastTrackID = occurrence.trackID.uuidString
        self.lastRole = occurrence.role.rawValue
        self.lastSourceKey = occurrence.sourceKey
        self.lastRawValue = occurrence.rawValue
    }
}

/// Bitmask governing which relation types `SessionLineSearch` may traverse.
public struct ThreadRelationMask: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Solid double-ring transfer: both contributors credited on the exact same `trackID`.
    public static let sameTrack = ThreadRelationMask(rawValue: 1 << 0)
    /// Split-stop transfer: two identified witnesses on different tracks of one confirmed, non-compilation edition.
    public static let sameEdition = ThreadRelationMask(rawValue: 1 << 1)
    /// Dashed publication line: shared record label or label-scoped catalog prefix.
    public static let publication = ThreadRelationMask(rawValue: 1 << 2)

    public static let strict: ThreadRelationMask = [.sameTrack]
    public static let standard: ThreadRelationMask = [.sameTrack, .sameEdition]
    public static let all: ThreadRelationMask = [.sameTrack, .sameEdition, .publication]
}

/// Bounded Session Lines query supporting single-name discography and two-name witness path search.
public struct ThreadQuery: Codable, Sendable, Equatable, Hashable {
    public static let defaultMaxTransfers: Int = 4
    public static let defaultExpansionBudget: Int = 8_192

    public let start: CreditID
    public let target: CreditID?
    public let allowedRelations: ThreadRelationMask
    public let yearRange: ClosedRange<Int>?
    public let genres: Set<String>
    public let musicalKeys: Set<String>
    public let pinnedTrackIDs: [UUID]
    public let excludedTrackIDs: Set<UUID>
    /// Local user disambiguations (`CreditOccurrence.occurrenceKey`) separated without modifying audio tags.
    public let disambiguatedSplits: Set<String>
    public let maxTransfers: Int
    public let expansionBudget: Int

    public init(
        start: CreditID,
        target: CreditID? = nil,
        allowedRelations: ThreadRelationMask = .strict,
        yearRange: ClosedRange<Int>? = nil,
        genres: Set<String> = [],
        musicalKeys: Set<String> = [],
        pinnedTrackIDs: [UUID] = [],
        excludedTrackIDs: Set<UUID> = [],
        disambiguatedSplits: Set<String> = [],
        maxTransfers: Int = ThreadQuery.defaultMaxTransfers,
        expansionBudget: Int = ThreadQuery.defaultExpansionBudget
    ) {
        self.start = start
        self.target = target
        self.allowedRelations = allowedRelations
        self.yearRange = yearRange
        self.genres = genres
        self.musicalKeys = musicalKeys
        self.pinnedTrackIDs = pinnedTrackIDs
        self.excludedTrackIDs = excludedTrackIDs
        self.disambiguatedSplits = disambiguatedSplits
        self.maxTransfers = max(1, min(12, maxTransfers))
        self.expansionBudget = max(1, expansionBudget)
    }
}

/// Evidence class of a single transfer step along a Session Line.
public enum ThreadTransferKind: String, Codable, Sendable, CaseIterable, Hashable {
    /// Both ends credited on the exact same track (penalty `0.0`).
    case sameTrack
    /// Two witnesses on different tracks of one confirmed non-compilation edition (penalty `1.5`).
    case sameEditionSplit
    /// Dashed publication link via shared label or label-scoped catalog series (penalty `3.0`).
    case publication

    public var contextPenalty: Double {
        switch self {
        case .sameTrack: return 0.0
        case .sameEditionSplit: return 1.5
        case .publication: return 3.0
        }
    }

    public var isContextLink: Bool {
        self != .sameTrack
    }
}

/// One evidence-backed transfer between two credit entities with literal local tag proofs.
public struct ThreadTransfer: Codable, Sendable, Equatable, Hashable {
    public let fromEntity: CreditID
    public let toEntity: CreditID
    public let kind: ThreadTransferKind
    /// Witness tracks in traversal order (1 for `.sameTrack`; 2 `[entry, exit]` for split/publication).
    public let witnessTrackIDs: [UUID]
    public let fromOccurrence: CreditOccurrence
    public let toOccurrence: CreditOccurrence
    /// Shared publication entity when `kind == .publication`.
    public let viaPublication: CreditID?
    public let releaseKey: String?
    public let releaseYear: Int?
    public let cost: Double
    /// Equivalent alternate witness tracks ranked for fallback if a witness becomes unavailable.
    public let alternateWitnessTrackIDs: [UUID]

    public init(
        fromEntity: CreditID,
        toEntity: CreditID,
        kind: ThreadTransferKind,
        witnessTrackIDs: [UUID],
        fromOccurrence: CreditOccurrence,
        toOccurrence: CreditOccurrence,
        viaPublication: CreditID? = nil,
        releaseKey: String? = nil,
        releaseYear: Int? = nil,
        cost: Double,
        alternateWitnessTrackIDs: [UUID] = []
    ) {
        self.fromEntity = fromEntity
        self.toEntity = toEntity
        self.kind = kind
        self.witnessTrackIDs = witnessTrackIDs
        self.fromOccurrence = fromOccurrence
        self.toOccurrence = toOccurrence
        self.viaPublication = viaPublication
        self.releaseKey = releaseKey
        self.releaseYear = releaseYear
        self.cost = cost
        self.alternateWitnessTrackIDs = alternateWitnessTrackIDs
    }
}

/// Honest incremental search / partial-index status reported alongside every `ThreadResult`.
public struct ThreadContinuationState: Codable, Sendable, Equatable, Hashable {
    public let isPausedAtBudget: Bool
    public let expandedIncidences: Int
    public let indexedTrackCount: Int
    public let totalTrackCount: Int
    public let frontierCount: Int

    public var isPartiallyIndexed: Bool {
        indexedTrackCount < totalTrackCount
    }

    public var statusSummary: String {
        if isPausedAtBudget {
            return "Search paused · continue"
        }
        if isPartiallyIndexed {
            return "Indexed \(indexedTrackCount) of \(totalTrackCount) tracks"
        }
        return "Complete"
    }

    public init(
        isPausedAtBudget: Bool,
        expandedIncidences: Int,
        indexedTrackCount: Int,
        totalTrackCount: Int,
        frontierCount: Int
    ) {
        self.isPausedAtBudget = isPausedAtBudget
        self.expandedIncidences = expandedIncidences
        self.indexedTrackCount = indexedTrackCount
        self.totalTrackCount = totalTrackCount
        self.frontierCount = frontierCount
    }
}

/// Recurring non-hub collaborator surfaced for single-name Session Line exploration.
public struct RecurringContributor: Codable, Sendable, Equatable, Hashable {
    public let entity: CreditID
    public let sharedTrackCount: Int
    public let distinctReleaseCount: Int
    public let sampleTrackIDs: [UUID]

    public init(
        entity: CreditID,
        sharedTrackCount: Int,
        distinctReleaseCount: Int,
        sampleTrackIDs: [UUID]
    ) {
        self.entity = entity
        self.sharedTrackCount = sharedTrackCount
        self.distinctReleaseCount = distinctReleaseCount
        self.sampleTrackIDs = sampleTrackIDs
    }
}

/// Result of `SessionLineSearch.trace(_:)`.
public struct ThreadResult: Codable, Sendable, Equatable, Hashable {
    public let query: ThreadQuery
    public let transfers: [ThreadTransfer]
    /// Ordered witness queue for Follow Thread with consecutive duplicate track IDs collapsed.
    public let orderedWitnessTrackIDs: [UUID]
    public let discographyOccurrences: [CreditOccurrence]
    public let recurringContributors: [RecurringContributor]
    public let isConnected: Bool
    public let continuation: ThreadContinuationState

    public init(
        query: ThreadQuery,
        transfers: [ThreadTransfer],
        orderedWitnessTrackIDs: [UUID],
        discographyOccurrences: [CreditOccurrence] = [],
        recurringContributors: [RecurringContributor] = [],
        isConnected: Bool,
        continuation: ThreadContinuationState
    ) {
        self.query = query
        self.transfers = transfers
        self.orderedWitnessTrackIDs = orderedWitnessTrackIDs
        self.discographyOccurrences = discographyOccurrences
        self.recurringContributors = recurringContributors
        self.isConnected = isConnected
        self.continuation = continuation
    }
}

/// Bounded nonnegative-cost incidence-list searcher over `LibraryDatabase`'s `credit_occurrence` index.
public actor SessionLineSearch {
    private let database: LibraryDatabase
    private static let hubDegreeWeight: Double = 0.18
    private static let pageBatchSize: Int = 512

    public init(database: LibraryDatabase) {
        self.database = database
    }

    public func trace(_ query: ThreadQuery) async throws -> ThreadResult {
        let coverage = try await database.creditIndexCoverage()
        let pinnedSet = Set(query.pinnedTrackIDs)
        let normalizedGenres = Set(query.genres.map(CreditID.normalizeKey).filter { !$0.isEmpty })
        let normalizedKeys = Set(query.musicalKeys.compactMap(HarmonicKey.parse).map(\.camelotCode))
        let hasTrackFilters = !normalizedGenres.isEmpty || !normalizedKeys.isEmpty

        var releaseCountCache: [CreditID: Int] = [:]
        var filterCache: [UUID: CreditTrackFilterMetadata] = [:]

        func distinctReleases(for entity: CreditID) async throws -> Int {
            if let cached = releaseCountCache[entity] { return cached }
            let count = try await database.distinctReleaseCount(for: entity)
            releaseCountCache[entity] = count
            return count
        }

        func passesFilters(_ occ: CreditOccurrence) async throws -> Bool {
            if query.excludedTrackIDs.contains(occ.trackID) { return false }
            if query.disambiguatedSplits.contains(occ.occurrenceKey) { return false }
            if let yearRange = query.yearRange {
                guard let yr = occ.releaseYear, yearRange.contains(yr) else { return false }
            }
            if hasTrackFilters {
                let meta: CreditTrackFilterMetadata
                if let cached = filterCache[occ.trackID] {
                    meta = cached
                } else {
                    let fetched = try await database.creditTrackFilterMetadata(forTrackIDs: [occ.trackID])
                    meta = fetched[occ.trackID] ?? CreditTrackFilterMetadata(genres: [], camelotKey: nil)
                    filterCache[occ.trackID] = meta
                }
                if !normalizedGenres.isEmpty && meta.genres.isDisjoint(with: normalizedGenres) {
                    return false
                }
                if !normalizedKeys.isEmpty {
                    guard let k = meta.camelotKey, normalizedKeys.contains(k) else { return false }
                }
            }
            return true
        }

        func fetchAllFilteredOccurrences(for entity: CreditID, maxCount: Int) async throws -> [CreditOccurrence] {
            var collected: [CreditOccurrence] = []
            var cursor: CreditCursor? = nil
            while collected.count < maxCount {
                let page = try await database.creditOccurrences(
                    entity: entity,
                    after: cursor,
                    limit: min(Self.pageBatchSize, maxCount - collected.count)
                )
                if page.isEmpty { break }
                for occ in page {
                    if try await passesFilters(occ) {
                        collected.append(occ)
                    }
                }
                if page.count < Self.pageBatchSize { break }
                cursor = CreditCursor(after: page[page.count - 1])
            }
            return collected
        }

        // Single-name exploration mode: discography + up to 3 recurring non-hub contributors.
        guard let target = query.target else {
            let startOccurrences = try await fetchAllFilteredOccurrences(
                for: query.start,
                maxCount: query.expansionBudget
            )
            let sortedDiscography = startOccurrences.sorted { lhs, rhs in
                let y1 = lhs.releaseYear ?? Int.max
                let y2 = rhs.releaseYear ?? Int.max
                if y1 != y2 { return y1 < y2 }
                if lhs.albumTitle != rhs.albumTitle { return lhs.albumTitle < rhs.albumTitle }
                let d1 = lhs.discNumber ?? Int.max
                let d2 = rhs.discNumber ?? Int.max
                if d1 != d2 { return d1 < d2 }
                let t1 = lhs.trackNumber ?? Int.max
                let t2 = rhs.trackNumber ?? Int.max
                if t1 != t2 { return t1 < t2 }
                return compareUUIDBytes(lhs.trackID, rhs.trackID) < 0
            }

            let trackIDs = Array(Set(sortedDiscography.filter { !$0.role.isReleaseContextOnly && !$0.role.isPublication }.map(\.trackID)))
            let coOccurrences = try await database.creditOccurrences(forTrackIDs: trackIDs)

            struct CollabAcc {
                var entity: CreditID
                var trackIDs: Set<UUID> = []
                var releaseKeys: Set<String> = []
            }
            var collabMap: [CreditID: CollabAcc] = [:]
            for co in coOccurrences {
                guard co.entity != query.start,
                      !co.entity.isPlaceholderHub,
                      !co.role.isReleaseContextOnly,
                      !co.role.isPublication,
                      !query.disambiguatedSplits.contains(co.occurrenceKey) else { continue }
                var acc = collabMap[co.entity] ?? CollabAcc(entity: co.entity)
                acc.trackIDs.insert(co.trackID)
                acc.releaseKeys.insert(co.releaseKey ?? co.albumTitle)
                collabMap[co.entity] = acc
            }

            let recurring = collabMap.values
                .sorted { lhs, rhs in
                    if lhs.trackIDs.count != rhs.trackIDs.count { return lhs.trackIDs.count > rhs.trackIDs.count }
                    if lhs.releaseKeys.count != rhs.releaseKeys.count { return lhs.releaseKeys.count > rhs.releaseKeys.count }
                    return lhs.entity < rhs.entity
                }
                .prefix(3)
                .map { acc in
                    RecurringContributor(
                        entity: acc.entity,
                        sharedTrackCount: acc.trackIDs.count,
                        distinctReleaseCount: acc.releaseKeys.count,
                        sampleTrackIDs: acc.trackIDs.sorted { compareUUIDBytes($0, $1) < 0 }
                    )
                }

            var witnessQueue: [UUID] = []
            for occ in sortedDiscography {
                if witnessQueue.last != occ.trackID {
                    witnessQueue.append(occ.trackID)
                }
            }

            return ThreadResult(
                query: query,
                transfers: [],
                orderedWitnessTrackIDs: witnessQueue,
                discographyOccurrences: sortedDiscography,
                recurringContributors: recurring,
                isConnected: !sortedDiscography.isEmpty,
                continuation: ThreadContinuationState(
                    isPausedAtBudget: false,
                    expandedIncidences: startOccurrences.count + coOccurrences.count,
                    indexedTrackCount: coverage.indexedTracks,
                    totalTrackCount: coverage.totalTracks,
                    frontierCount: 0
                )
            )
        }

        // Trivial start == target.
        if query.start == target {
            let startOccurrences = try await fetchAllFilteredOccurrences(for: query.start, maxCount: 256)
            var witnesses: [UUID] = []
            for occ in startOccurrences {
                if witnesses.last != occ.trackID { witnesses.append(occ.trackID) }
            }
            return ThreadResult(
                query: query,
                transfers: [],
                orderedWitnessTrackIDs: witnesses,
                discographyOccurrences: startOccurrences,
                recurringContributors: [],
                isConnected: !startOccurrences.isEmpty,
                continuation: ThreadContinuationState(
                    isPausedAtBudget: false,
                    expandedIncidences: startOccurrences.count,
                    indexedTrackCount: coverage.indexedTracks,
                    totalTrackCount: coverage.totalTracks,
                    frontierCount: 0
                )
            )
        }

        // Bounded Dijkstra search over incidence lists.
        struct SearchState {
            let entity: CreditID
            let incomingExternalArtistID: String?
            let transfersUsed: Int
            let cost: Double
            let contextLinks: Int
            let earliestYear: Int
            let transfers: [ThreadTransfer]
            let witnessKey: [UUID]
        }

        func statePrecedes(_ lhs: SearchState, _ rhs: SearchState) -> Bool {
            let cL = Int64((lhs.cost * 1_000_000_000.0).rounded(.toNearestOrEven))
            let cR = Int64((rhs.cost * 1_000_000_000.0).rounded(.toNearestOrEven))
            if cL != cR { return cL < cR }
            if lhs.contextLinks != rhs.contextLinks { return lhs.contextLinks < rhs.contextLinks }
            if lhs.earliestYear != rhs.earliestYear { return lhs.earliestYear < rhs.earliestYear }
            if lhs.entity != rhs.entity { return lhs.entity < rhs.entity }
            let count = min(lhs.witnessKey.count, rhs.witnessKey.count)
            for i in 0..<count {
                let cmp = compareUUIDBytes(lhs.witnessKey[i], rhs.witnessKey[i])
                if cmp != 0 { return cmp < 0 }
            }
            return lhs.witnessKey.count < rhs.witnessKey.count
        }

        func witnessRankPrecedes(_ lhs: CreditOccurrence, _ rhs: CreditOccurrence) -> Bool {
            let pinL = pinnedSet.contains(lhs.trackID)
            let pinR = pinnedSet.contains(rhs.trackID)
            if pinL != pinR { return pinL }
            if lhs.isPlayable != rhs.isPlayable { return lhs.isPlayable }
            let dL = lhs.discNumber ?? Int.max
            let dR = rhs.discNumber ?? Int.max
            if dL != dR { return dL < dR }
            let tL = lhs.trackNumber ?? Int.max
            let tR = rhs.trackNumber ?? Int.max
            if tL != tR { return tL < tR }
            return compareUUIDBytes(lhs.trackID, rhs.trackID) < 0
        }

        var frontier: [SearchState] = [
            SearchState(
                entity: query.start,
                incomingExternalArtistID: nil,
                transfersUsed: 0,
                cost: 0.0,
                contextLinks: 0,
                earliestYear: Int.max,
                transfers: [],
                witnessKey: []
            )
        ]

        struct VisitKey: Hashable {
            let entity: CreditID
            let externalID: String?
        }

        var bestSettledCost: [VisitKey: Double] = [:]
        var expandedIncidences = 0
        var pausedAtBudget = false

        while !frontier.isEmpty {
            // Pop best state deterministically.
            var bestIdx = 0
            for i in 1..<frontier.count {
                if statePrecedes(frontier[i], frontier[bestIdx]) {
                    bestIdx = i
                }
            }
            let current = frontier.remove(at: bestIdx)

            if current.entity == target {
                let witnesses = collapseConsecutiveWitnesses(from: current.transfers)
                return ThreadResult(
                    query: query,
                    transfers: current.transfers,
                    orderedWitnessTrackIDs: witnesses,
                    isConnected: true,
                    continuation: ThreadContinuationState(
                        isPausedAtBudget: false,
                        expandedIncidences: expandedIncidences,
                        indexedTrackCount: coverage.indexedTracks,
                        totalTrackCount: coverage.totalTracks,
                        frontierCount: frontier.count
                    )
                )
            }

            let vKey = VisitKey(entity: current.entity, externalID: current.incomingExternalArtistID)
            if bestSettledCost[vKey] != nil {
                continue
            }
            bestSettledCost[vKey] = current.cost

            guard current.transfersUsed < query.maxTransfers else {
                continue
            }

            // Never expand placeholder hubs (e.g., Various Artists) as intermediate transfer nodes.
            if current.transfersUsed > 0 && current.entity.isPlaceholderHub {
                continue
            }

            let remainingBudget = query.expansionBudget - expandedIncidences
            if remainingBudget <= 0 {
                pausedAtBudget = true
                frontier.append(current)
                break
            }

            let rawCurrentOccs = try await fetchAllFilteredOccurrences(
                for: current.entity,
                maxCount: remainingBudget
            )
            // Enforce single-artist external-ID homonym separation when known on both sides.
            let currentOccs = rawCurrentOccs.filter { occ in
                if let incomingExt = current.incomingExternalArtistID,
                   let outgoingExt = occ.externalArtistID,
                   incomingExt != outgoingExt {
                    return false
                }
                return true
            }

            expandedIncidences += rawCurrentOccs.count
            if expandedIncidences >= query.expansionBudget && rawCurrentOccs.count == remainingBudget {
                pausedAtBudget = true
                frontier.append(current)
                break
            }

            struct CandidateEdge {
                let toEntity: CreditID
                let kind: ThreadTransferKind
                let fromOcc: CreditOccurrence
                let toOcc: CreditOccurrence
                let viaPublication: CreditID?
                let witnessTrackIDs: [UUID]
                let releaseKey: String?
                let releaseYear: Int?
            }

            var candidatesByDest: [CreditID: [CandidateEdge]] = [:]

            // 1. Same-track solid double-ring transfers.
            if query.allowedRelations.contains(.sameTrack) {
                let trackCapableOccs = currentOccs.filter { occ in
                    if current.entity.kind == .label || current.entity.kind == .catalogSeries {
                        return false
                    }
                    return !occ.role.isReleaseContextOnly && !occ.role.isPublication
                }
                var occByTrack: [UUID: CreditOccurrence] = [:]
                for occ in trackCapableOccs {
                    if let existing = occByTrack[occ.trackID] {
                        if witnessRankPrecedes(occ, existing) { occByTrack[occ.trackID] = occ }
                    } else {
                        occByTrack[occ.trackID] = occ
                    }
                }

                let trackIDs = Array(occByTrack.keys).sorted { compareUUIDBytes($0, $1) < 0 }
                if !trackIDs.isEmpty {
                    let coOccs = try await database.creditOccurrences(forTrackIDs: trackIDs)
                    expandedIncidences += coOccs.count
                    if expandedIncidences > query.expansionBudget {
                        pausedAtBudget = true
                        frontier.append(current)
                        break
                    }
                    for other in coOccs {
                        guard other.entity != current.entity,
                              !other.entity.isPlaceholderHub,
                              !other.role.isReleaseContextOnly,
                              !other.role.isPublication,
                              let fromOcc = occByTrack[other.trackID],
                              try await passesFilters(other) else { continue }
                        candidatesByDest[other.entity, default: []].append(
                            CandidateEdge(
                                toEntity: other.entity,
                                kind: .sameTrack,
                                fromOcc: fromOcc,
                                toOcc: other,
                                viaPublication: nil,
                                witnessTrackIDs: [other.trackID],
                                releaseKey: fromOcc.releaseKey ?? other.releaseKey,
                                releaseYear: fromOcc.releaseYear ?? other.releaseYear
                            )
                        )
                    }
                }
            }

            // 2. Same-edition split-stop transfers (opt-in, confirmed edition only, NEVER compilations!).
            if query.allowedRelations.contains(.sameEdition) {
                var occByConfirmedRelease: [String: CreditOccurrence] = [:]
                for occ in currentOccs {
                    guard occ.isConfirmedEdition,
                          let relKey = occ.releaseKey,
                          !occ.isCompilation,
                          !occ.role.isPublication else { continue }
                    if let existing = occByConfirmedRelease[relKey] {
                        if witnessRankPrecedes(occ, existing) { occByConfirmedRelease[relKey] = occ }
                    } else {
                        occByConfirmedRelease[relKey] = occ
                    }
                }

                for relKey in occByConfirmedRelease.keys.sorted() {
                    guard let fromOcc = occByConfirmedRelease[relKey] else { continue }
                    let budgetLeft = query.expansionBudget - expandedIncidences
                    if budgetLeft <= 0 {
                        pausedAtBudget = true
                        break
                    }
                    let peers = try await database.creditOccurrences(
                        inReleaseKey: relKey,
                        excludingTrackID: fromOcc.trackID,
                        limit: min(512, budgetLeft)
                    )
                    expandedIncidences += peers.count
                    for other in peers {
                        guard other.entity != current.entity,
                              !other.entity.isPlaceholderHub,
                              !other.isCompilation,
                              !other.role.isReleaseContextOnly,
                              !other.role.isPublication,
                              try await passesFilters(other) else { continue }
                        candidatesByDest[other.entity, default: []].append(
                            CandidateEdge(
                                toEntity: other.entity,
                                kind: .sameEditionSplit,
                                fromOcc: fromOcc,
                                toOcc: other,
                                viaPublication: nil,
                                witnessTrackIDs: [fromOcc.trackID, other.trackID],
                                releaseKey: relKey,
                                releaseYear: fromOcc.releaseYear ?? other.releaseYear
                            )
                        )
                    }
                }
                if pausedAtBudget {
                    frontier.append(current)
                    break
                }
            }

            // 3. Publication lines (opt-in dashed lines via shared label or label-scoped catalog series).
            if query.allowedRelations.contains(.publication) {
                let sourceTracks = Array(Set(currentOccs.map(\.trackID))).sorted { compareUUIDBytes($0, $1) < 0 }
                if !sourceTracks.isEmpty {
                    var occByTrack: [UUID: CreditOccurrence] = [:]
                    for occ in currentOccs {
                        if let existing = occByTrack[occ.trackID] {
                            if witnessRankPrecedes(occ, existing) { occByTrack[occ.trackID] = occ }
                        } else {
                            occByTrack[occ.trackID] = occ
                        }
                    }

                    let trackOccs = try await database.creditOccurrences(forTrackIDs: sourceTracks)
                    expandedIncidences += trackOccs.count
                    if expandedIncidences > query.expansionBudget {
                        pausedAtBudget = true
                        frontier.append(current)
                        break
                    }

                    var publicationToEntry: [CreditID: CreditOccurrence] = [:]
                    if current.entity.kind == .label || current.entity.kind == .catalogSeries {
                        for other in trackOccs {
                            guard other.entity != current.entity,
                                  !other.entity.isPlaceholderHub,
                                  !other.role.isPublication,
                                  !other.role.isReleaseContextOnly,
                                  let fromOcc = occByTrack[other.trackID],
                                  try await passesFilters(other) else { continue }
                            candidatesByDest[other.entity, default: []].append(
                                CandidateEdge(
                                    toEntity: other.entity,
                                    kind: .publication,
                                    fromOcc: fromOcc,
                                    toOcc: other,
                                    viaPublication: current.entity,
                                    witnessTrackIDs: [other.trackID],
                                    releaseKey: other.releaseKey ?? fromOcc.releaseKey,
                                    releaseYear: other.releaseYear ?? fromOcc.releaseYear
                                )
                            )
                        }
                    } else {
                        for occ in trackOccs where occ.role.isPublication {
                            guard let fromOcc = occByTrack[occ.trackID] else { continue }
                            // Allow direct target match if user is tracing to a label or catalog series.
                            candidatesByDest[occ.entity, default: []].append(
                                CandidateEdge(
                                    toEntity: occ.entity,
                                    kind: .publication,
                                    fromOcc: fromOcc,
                                    toOcc: occ,
                                    viaPublication: occ.entity,
                                    witnessTrackIDs: [fromOcc.trackID],
                                    releaseKey: fromOcc.releaseKey,
                                    releaseYear: fromOcc.releaseYear
                                )
                            )
                            if let existing = publicationToEntry[occ.entity] {
                                if witnessRankPrecedes(fromOcc, existing) { publicationToEntry[occ.entity] = fromOcc }
                            } else {
                                publicationToEntry[occ.entity] = fromOcc
                            }
                        }
                    }

                    for pubEntity in publicationToEntry.keys.sorted() {
                        guard let entryOcc = publicationToEntry[pubEntity] else { continue }
                        let budgetLeft = query.expansionBudget - expandedIncidences
                        if budgetLeft <= 0 {
                            pausedAtBudget = true
                            break
                        }
                        let pubPeers = try await fetchAllFilteredOccurrences(
                            for: pubEntity,
                            maxCount: min(256, budgetLeft)
                        )
                        expandedIncidences += pubPeers.count
                        let peerTrackIDs = Array(Set(pubPeers.map(\.trackID))).sorted { compareUUIDBytes($0, $1) < 0 }
                        guard !peerTrackIDs.isEmpty else { continue }
                        let peerTrackOccs = try await database.creditOccurrences(forTrackIDs: peerTrackIDs)
                        expandedIncidences += peerTrackOccs.count
                        if expandedIncidences > query.expansionBudget {
                            pausedAtBudget = true
                            break
                        }
                        for other in peerTrackOccs {
                            guard other.entity != current.entity,
                                  !other.entity.isPlaceholderHub,
                                  !other.role.isPublication,
                                  !other.role.isReleaseContextOnly,
                                  try await passesFilters(other) else { continue }
                            let witnesses = entryOcc.trackID == other.trackID
                                ? [entryOcc.trackID]
                                : [entryOcc.trackID, other.trackID]
                            candidatesByDest[other.entity, default: []].append(
                                CandidateEdge(
                                    toEntity: other.entity,
                                    kind: .publication,
                                    fromOcc: entryOcc,
                                    toOcc: other,
                                    viaPublication: pubEntity,
                                    witnessTrackIDs: witnesses,
                                    releaseKey: other.releaseKey ?? entryOcc.releaseKey,
                                    releaseYear: entryOcc.releaseYear ?? other.releaseYear
                                )
                            )
                        }
                    }
                    if pausedAtBudget {
                        frontier.append(current)
                        break
                    }
                }
            }

            // Emit best ranked transfer edge per destination entity.
            for destEntity in candidatesByDest.keys.sorted() {
                guard let edges = candidatesByDest[destEntity], !edges.isEmpty else { continue }

                // Prefer lowest-penalty relation kind first, then witness ranking.
                let sortedEdges = edges.sorted { lhs, rhs in
                    if lhs.kind.contextPenalty != rhs.kind.contextPenalty {
                        return lhs.kind.contextPenalty < rhs.kind.contextPenalty
                    }
                    if witnessRankPrecedes(lhs.toOcc, rhs.toOcc) != witnessRankPrecedes(rhs.toOcc, lhs.toOcc) {
                        return witnessRankPrecedes(lhs.toOcc, rhs.toOcc)
                    }
                    return witnessRankPrecedes(lhs.fromOcc, rhs.fromOcc)
                }

                let bestEdge = sortedEdges[0]
                let alternates = sortedEdges.dropFirst()
                    .filter { $0.kind == bestEdge.kind }
                    .flatMap(\.witnessTrackIDs)
                    .filter { !bestEdge.witnessTrackIDs.contains($0) }

                let destReleases = try await distinctReleases(for: destEntity)
                let edgeCost = 1.0 + Self.hubDegreeWeight * log(1.0 + Double(destReleases)) + bestEdge.kind.contextPenalty

                var seenAlt = Set<UUID>()
                let dedupedAlternates = alternates.filter { seenAlt.insert($0).inserted }

                let transfer = ThreadTransfer(
                    fromEntity: current.entity,
                    toEntity: destEntity,
                    kind: bestEdge.kind,
                    witnessTrackIDs: bestEdge.witnessTrackIDs,
                    fromOccurrence: bestEdge.fromOcc,
                    toOccurrence: bestEdge.toOcc,
                    viaPublication: bestEdge.viaPublication,
                    releaseKey: bestEdge.releaseKey,
                    releaseYear: bestEdge.releaseYear,
                    cost: edgeCost,
                    alternateWitnessTrackIDs: dedupedAlternates
                )

                let nextCost = current.cost + edgeCost
                let nextVisitKey = VisitKey(entity: destEntity, externalID: bestEdge.toOcc.externalArtistID)
                if bestSettledCost[nextVisitKey] != nil {
                    continue
                }

                var nextTransfers = current.transfers
                nextTransfers.append(transfer)
                var nextWitnessKey = current.witnessKey
                nextWitnessKey.append(contentsOf: bestEdge.witnessTrackIDs)

                let nextEarliestYear: Int
                if let yr = bestEdge.releaseYear {
                    nextEarliestYear = min(current.earliestYear, yr)
                } else {
                    nextEarliestYear = current.earliestYear
                }

                frontier.append(
                    SearchState(
                        entity: destEntity,
                        incomingExternalArtistID: bestEdge.toOcc.externalArtistID,
                        transfersUsed: current.transfersUsed + 1,
                        cost: nextCost,
                        contextLinks: current.contextLinks + (bestEdge.kind.isContextLink ? 1 : 0),
                        earliestYear: nextEarliestYear,
                        transfers: nextTransfers,
                        witnessKey: nextWitnessKey
                    )
                )
            }
        }

        return ThreadResult(
            query: query,
            transfers: [],
            orderedWitnessTrackIDs: [],
            isConnected: false,
            continuation: ThreadContinuationState(
                isPausedAtBudget: pausedAtBudget,
                expandedIncidences: expandedIncidences,
                indexedTrackCount: coverage.indexedTracks,
                totalTrackCount: coverage.totalTracks,
                frontierCount: frontier.count
            )
        )
    }

    private func collapseConsecutiveWitnesses(from transfers: [ThreadTransfer]) -> [UUID] {
        var out: [UUID] = []
        for transfer in transfers {
            for trackID in transfer.witnessTrackIDs {
                if out.last != trackID {
                    out.append(trackID)
                }
            }
        }
        return out
    }
}

/// Compact metadata used only when a `ThreadQuery` specifies optional genre or key filters.
public struct CreditTrackFilterMetadata: Sendable, Equatable {
    public let genres: Set<String>
    public let camelotKey: String?

    public init(genres: Set<String>, camelotKey: String?) {
        self.genres = genres
        self.camelotKey = camelotKey
    }
}

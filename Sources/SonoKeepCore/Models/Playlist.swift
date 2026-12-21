import Foundation

public struct PlaylistFolder: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var parentFolderID: UUID?
    public var sortOrder: Int

    public init(
        id: UUID = UUID(),
        name: String,
        parentFolderID: UUID? = nil,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.parentFolderID = parentFolderID
        self.sortOrder = sortOrder
    }
}

public struct ManualPlaylist: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var folderID: UUID?
    public var trackIDs: [UUID]
    public var dateCreated: Date
    public var dateModified: Date
    public var description: String

    public init(
        id: UUID = UUID(),
        name: String,
        folderID: UUID? = nil,
        trackIDs: [UUID] = [],
        dateCreated: Date = Date(),
        dateModified: Date = Date(),
        description: String = ""
    ) {
        self.id = id
        self.name = name
        self.folderID = folderID
        self.trackIDs = trackIDs
        self.dateCreated = dateCreated
        self.dateModified = dateModified
        self.description = description
    }
}

public enum RuleMatchMode: String, Codable, CaseIterable, Sendable, Hashable {
    case all // AND
    case any // OR
    case none // NOT (none of the child rules match)
}

public enum SmartRuleField: String, Codable, CaseIterable, Sendable, Hashable {
    case title
    case artist
    case album
    case albumArtist
    case genre
    case composer
    case work
    case movement
    case conductor
    case performer
    case comment
    case grouping
    case recordLabel
    case mood
    case style
    case year
    case originalYear
    case trackNumber
    case discNumber
    case bpm
    case rating
    case playCount
    case skipCount
    case isLoved
    case isSkippedInAutomation
    case lastPlayed
    case dateAdded
    case dateModified
    case duration
    case format
    case bitrate
    case sampleRate
    case bitDepth
    case isLossless
    case isHiRes
    case isOffline
    case isCorrupt
    case isCompilation
    case hasArtwork
    case artworkWidth
    case hasLyrics
    case hasReplayGain
    case dynamicRange
    case integrity
    case filePath
    case sourceID
    case sourceName
    case virtualTag
    case customField
    case playlist
    case anyText

    /// Fields that cannot be evaluated purely via SQL column predicates and must run through `SmartPlaylistEvaluator`.
    public var requiresInMemoryEvaluation: Bool {
        switch self {
        case .playlist, .virtualTag, .customField:
            return true
        default:
            return false
        }
    }
}

public enum SmartRuleOperator: String, Codable, CaseIterable, Sendable, Hashable {
    case equals
    case notEquals
    case contains
    case notContains
    case startsWith
    case endsWith
    case regexMatches
    case regexNotMatches
    case greaterThan
    case greaterThanOrEqual
    case lessThan
    case lessThanOrEqual
    case between
    case inLastDays
    case notInLastDays
    case isEmpty
    case isNotEmpty
    case isTrue
    case isFalse
}

public struct SmartRulePredicate: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var field: SmartRuleField
    /// Used when `field == .virtualTag` or `field == .customField`.
    public var fieldKey: String?
    public var op: SmartRuleOperator
    public var value: String
    public var secondaryValue: String?

    public init(
        id: UUID = UUID(),
        field: SmartRuleField,
        fieldKey: String? = nil,
        op: SmartRuleOperator,
        value: String = "",
        secondaryValue: String? = nil
    ) {
        self.id = id
        self.field = field
        self.fieldKey = fieldKey
        self.op = op
        self.value = value
        self.secondaryValue = secondaryValue
    }
}

public indirect enum SmartRuleNode: Codable, Sendable, Hashable, Identifiable {
    case predicate(SmartRulePredicate)
    case group(SmartRuleGroup)

    public var id: UUID {
        switch self {
        case .predicate(let p): return p.id
        case .group(let g): return g.id
        }
    }
}

public struct SmartRuleGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var matchMode: RuleMatchMode
    public var children: [SmartRuleNode]

    public init(
        id: UUID = UUID(),
        matchMode: RuleMatchMode = .all,
        children: [SmartRuleNode] = []
    ) {
        self.id = id
        self.matchMode = matchMode
        self.children = children
    }
}

public enum SmartLimitUnit: String, Codable, CaseIterable, Sendable, Hashable {
    case tracks
    case albums
    case minutes
    case megabytes
    case gigabytes
}

public enum SmartSortField: String, Codable, CaseIterable, Sendable, Hashable {
    case title
    case artist
    case album
    case albumArtist
    case year
    case rating
    case playCount
    case skipCount
    case dateAdded
    case lastPlayed
    case duration
    case bitrate
    case sampleRate
    case random
}

public struct SmartPlaylistLimit: Codable, Sendable, Hashable {
    public var amount: Int
    public var unit: SmartLimitUnit

    public init(amount: Int, unit: SmartLimitUnit) {
        self.amount = amount
        self.unit = unit
    }
}

public struct SmartPlaylist: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var folderID: UUID?
    public var rootGroup: SmartRuleGroup
    public var sortBy: SmartSortField
    public var sortAscending: Bool
    public var limit: SmartPlaylistLimit?
    public var wholeAlbumsMode: Bool
    public var excludeOffline: Bool
    public var dateCreated: Date
    public var dateModified: Date

    public init(
        id: UUID = UUID(),
        name: String,
        folderID: UUID? = nil,
        rootGroup: SmartRuleGroup = SmartRuleGroup(),
        sortBy: SmartSortField = .dateAdded,
        sortAscending: Bool = false,
        limit: SmartPlaylistLimit? = nil,
        wholeAlbumsMode: Bool = false,
        excludeOffline: Bool = false,
        dateCreated: Date = Date(),
        dateModified: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.folderID = folderID
        self.rootGroup = rootGroup
        self.sortBy = sortBy
        self.sortAscending = sortAscending
        self.limit = limit
        self.wholeAlbumsMode = wholeAlbumsMode
        self.excludeOffline = excludeOffline
        self.dateCreated = dateCreated
        self.dateModified = dateModified
    }
}

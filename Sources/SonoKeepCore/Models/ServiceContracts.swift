import Foundation

public enum SonoKeepError: Error, LocalizedError, Sendable {
    case readOnlyPolicyViolation(String)
    case fileNotFound(String)
    case unsupportedFormat(String)
    case corruptFile(String)
    case tagParseFailure(String)
    case tagWriteFailure(String)
    case databaseError(String)
    case audioEngineError(String)
    case networkError(String)
    case invalidQuery(String)
    case invalidExpression(String)
    case operationCancelled

    public var errorDescription: String? {
        switch self {
        case .readOnlyPolicyViolation(let reason): return String(localized: "Read-only mode is on. \(reason)")
        case .fileNotFound(let msg): return String(localized: "File not found: \(msg)")
        case .unsupportedFormat(let msg): return String(localized: "Unsupported format: \(msg)")
        case .corruptFile(let msg): return String(localized: "Corrupt or truncated file: \(msg)")
        case .tagParseFailure(let msg): return String(localized: "Failed to parse tags: \(msg)")
        case .tagWriteFailure(let msg): return String(localized: "Failed to write tags: \(msg)")
        case .databaseError(let msg): return String(localized: "Database error: \(msg)")
        case .audioEngineError(let msg): return String(localized: "Audio engine error: \(msg)")
        case .networkError(let msg): return String(localized: "Network error: \(msg)")
        case .invalidQuery(let msg): return String(localized: "Invalid search query: \(msg)")
        case .invalidExpression(let msg): return String(localized: "Invalid expression: \(msg)")
        case .operationCancelled: return String(localized: "Operation cancelled")
        }
    }
}

public struct LibraryStats: Codable, Sendable, Hashable {
    public var totalTracks: Int
    public var totalAlbums: Int
    public var totalArtists: Int
    public var totalGenres: Int
    public var totalDurationSeconds: Double
    public var totalBytes: Int64
    public var hiResTrackCount: Int
    public var losslessTrackCount: Int
    public var offlineTrackCount: Int
    public var corruptTrackCount: Int

    public init(
        totalTracks: Int = 0,
        totalAlbums: Int = 0,
        totalArtists: Int = 0,
        totalGenres: Int = 0,
        totalDurationSeconds: Double = 0,
        totalBytes: Int64 = 0,
        hiResTrackCount: Int = 0,
        losslessTrackCount: Int = 0,
        offlineTrackCount: Int = 0,
        corruptTrackCount: Int = 0
    ) {
        self.totalTracks = totalTracks
        self.totalAlbums = totalAlbums
        self.totalArtists = totalArtists
        self.totalGenres = totalGenres
        self.totalDurationSeconds = totalDurationSeconds
        self.totalBytes = totalBytes
        self.hiResTrackCount = hiResTrackCount
        self.losslessTrackCount = losslessTrackCount
        self.offlineTrackCount = offlineTrackCount
        self.corruptTrackCount = corruptTrackCount
    }
}

public struct AlbumSummary: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(albumArtist.lowercased())|\(album.lowercased())" }
    public var album: String
    public var albumArtist: String
    public var year: Int?
    public var trackCount: Int
    public var totalDurationSeconds: Double
    public var artworkHash: String?
    public var isHiRes: Bool
    public var isLossless: Bool
    public var isCompilation: Bool
    public var discCount: Int
    public var genres: [String]
    public var trackIDs: [UUID]

    public init(
        album: String,
        albumArtist: String,
        year: Int? = nil,
        trackCount: Int = 0,
        totalDurationSeconds: Double = 0,
        artworkHash: String? = nil,
        isHiRes: Bool = false,
        isLossless: Bool = false,
        isCompilation: Bool = false,
        discCount: Int = 1,
        genres: [String] = [],
        trackIDs: [UUID] = []
    ) {
        self.album = album
        self.albumArtist = albumArtist
        self.year = year
        self.trackCount = trackCount
        self.totalDurationSeconds = totalDurationSeconds
        self.artworkHash = artworkHash
        self.isHiRes = isHiRes
        self.isLossless = isLossless
        self.isCompilation = isCompilation
        self.discCount = discCount
        self.genres = genres
        self.trackIDs = trackIDs
    }
}

public struct ClassicalWorkSummary: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(composer.lowercased())|\(work.lowercased())|\(conductor.lowercased())|\(album.lowercased())" }
    public var composer: String
    public var work: String
    public var conductor: String
    public var orchestra: String
    public var album: String
    public var movementCount: Int
    public var totalDurationSeconds: Double
    public var trackIDs: [UUID]

    public init(
        composer: String,
        work: String,
        conductor: String = "",
        orchestra: String = "",
        album: String = "",
        movementCount: Int = 0,
        totalDurationSeconds: Double = 0,
        trackIDs: [UUID] = []
    ) {
        self.composer = composer
        self.work = work
        self.conductor = conductor
        self.orchestra = orchestra
        self.album = album
        self.movementCount = movementCount
        self.totalDurationSeconds = totalDurationSeconds
        self.trackIDs = trackIDs
    }
}

public struct PlayHistoryEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var trackID: UUID
    public var trackTitle: String
    public var artistDisplay: String
    public var album: String
    public var playedAt: Date
    public var durationPlayedSeconds: Double
    public var completed: Bool

    public init(
        id: UUID = UUID(),
        trackID: UUID,
        trackTitle: String,
        artistDisplay: String,
        album: String,
        playedAt: Date = Date(),
        durationPlayedSeconds: Double = 0,
        completed: Bool = true
    ) {
        self.id = id
        self.trackID = trackID
        self.trackTitle = trackTitle
        self.artistDisplay = artistDisplay
        self.album = album
        self.playedAt = playedAt
        self.durationPlayedSeconds = durationPlayedSeconds
        self.completed = completed
    }
}

public struct FolderTreeNode: Codable, Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var trackCount: Int
    public var isOffline: Bool
    public var children: [FolderTreeNode]

    public init(
        name: String,
        path: String,
        trackCount: Int = 0,
        isOffline: Bool = false,
        children: [FolderTreeNode] = []
    ) {
        self.name = name
        self.path = path
        self.trackCount = trackCount
        self.isOffline = isOffline
        self.children = children
    }
}

public enum AutoDJSeed: Codable, Sendable, Hashable {
    case track(UUID)
    case artist(String)
    case album(album: String, albumArtist: String)
    case neverPlayed
    case forgottenFavorites
    case hiResDiscovery
}

public struct TrackSortSpec: Codable, Sendable, Hashable {
    public var field: String
    public var ascending: Bool

    public init(field: String = "album", ascending: Bool = true) {
        self.field = field
        self.ascending = ascending
    }
}

/// Private local play event stored in `play_events` for Year in Review & Collection Insights.
public struct PlayEventRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: Int64
    public var trackID: UUID
    public var playedAt: Date
    public var durationSeconds: Double
    public var completed: Bool

    public init(
        id: Int64 = 0,
        trackID: UUID,
        playedAt: Date = Date(),
        durationSeconds: Double,
        completed: Bool = true
    ) {
        self.id = id
        self.trackID = trackID
        self.playedAt = playedAt
        self.durationSeconds = durationSeconds
        self.completed = completed
    }
}

/// On-device acoustic feature embedding stored in `sonic_features` for Sonic Radio.
public struct SonicFeaturesRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public var trackID: UUID
    public var vector: Data
    public var bpm: Double?
    public var energy: Double?
    public var brightness: Double?
    public var analyzedAt: Date

    public init(
        trackID: UUID,
        vector: Data,
        bpm: Double? = nil,
        energy: Double? = nil,
        brightness: Double? = nil,
        analyzedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.vector = vector
        self.bpm = bpm
        self.energy = energy
        self.brightness = brightness
        self.analyzedAt = analyzedAt
    }
}

/// Staged incoming file stored in `inbox_items` for the New Music Inbox workflow.
public struct InboxItemRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var filePath: String
    public var folderPath: String
    public var detectedAt: Date
    public var status: String
    public var suggestedJSON: String?

    public init(
        id: UUID = UUID(),
        filePath: String,
        folderPath: String,
        detectedAt: Date = Date(),
        status: String = "pending",
        suggestedJSON: String? = nil
    ) {
        self.id = id
        self.filePath = filePath
        self.folderPath = folderPath
        self.detectedAt = detectedAt
        self.status = status
        self.suggestedJSON = suggestedJSON
    }
}

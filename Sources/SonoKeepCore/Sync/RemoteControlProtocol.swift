import Foundation

// MARK: - Wave 7B: Shared SonoKeep Remote Control Wire Protocol (macOS Server <-> iPhone/iPad Client)

public enum RemoteControlConstants {
    public static let bonjourServiceType = "_sonokeep-remote._tcp"
    public static let defaultPort: UInt16 = 45_340
    public static let tokenHeaderName = "X-SonoKeep-Remote-Token"
}

/// Compact representation of an upcoming track in the Mac's Up Next queue.
public struct RemoteQueueItem: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let title: String
    public let artist: String
    public let album: String
    public let durationSeconds: Double
    public let formatBadge: String

    public init(id: UUID, title: String, artist: String, album: String, durationSeconds: Double, formatBadge: String) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.formatBadge = formatBadge
    }
}

/// Live Now Playing & playback state broadcast by the Mac to paired iPhone/iPad Remote clients.
public struct RemoteNowPlayingSnapshot: Codable, Sendable, Equatable {
    public var hostName: String
    public var trackID: UUID?
    public var title: String
    public var artist: String
    public var album: String
    public var formatBadge: String
    public var signalPathBadge: String
    public var isPlaying: Bool
    public var elapsedSeconds: Double
    public var durationSeconds: Double
    public var volume: Float
    public var isMuted: Bool
    public var shuffleEnabled: Bool
    public var repeatMode: String
    public var queue: [RemoteQueueItem]
    public var updatedAt: Date
    public var year: Int?
    public var signalPathSummary: String?
    public var shortTermLUFS: Double?
    public var phaseCorrelation: Double?
    public var dynamicRangeDR: Double?
    public var lyricsSyncedLRC: String?
    public var lyricsPlain: String?
    public var upNextTitle: String?
    public var upNextArtist: String?
    public var artworkHash: String?

    public init(
        hostName: String = "",
        trackID: UUID? = nil,
        title: String = "Not Playing",
        artist: String = "",
        album: String = "",
        formatBadge: String = "",
        signalPathBadge: String = "",
        isPlaying: Bool = false,
        elapsedSeconds: Double = 0,
        durationSeconds: Double = 0,
        volume: Float = 1.0,
        isMuted: Bool = false,
        shuffleEnabled: Bool = false,
        repeatMode: String = "off",
        queue: [RemoteQueueItem] = [],
        updatedAt: Date = Date(),
        year: Int? = nil,
        signalPathSummary: String? = nil,
        shortTermLUFS: Double? = nil,
        phaseCorrelation: Double? = nil,
        dynamicRangeDR: Double? = nil,
        lyricsSyncedLRC: String? = nil,
        lyricsPlain: String? = nil,
        upNextTitle: String? = nil,
        upNextArtist: String? = nil,
        artworkHash: String? = nil
    ) {
        self.hostName = hostName
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.formatBadge = formatBadge
        self.signalPathBadge = signalPathBadge
        self.isPlaying = isPlaying
        self.elapsedSeconds = elapsedSeconds
        self.durationSeconds = durationSeconds
        self.volume = volume
        self.isMuted = isMuted
        self.shuffleEnabled = shuffleEnabled
        self.repeatMode = repeatMode
        self.queue = queue
        self.updatedAt = updatedAt
        self.year = year
        self.signalPathSummary = signalPathSummary
        self.shortTermLUFS = shortTermLUFS
        self.phaseCorrelation = phaseCorrelation
        self.dynamicRangeDR = dynamicRangeDR
        self.lyricsSyncedLRC = lyricsSyncedLRC
        self.lyricsPlain = lyricsPlain
        self.upNextTitle = upNextTitle
        self.upNextArtist = upNextArtist
        self.artworkHash = artworkHash
    }
}

/// Remote playback control command sent from iPhone/iPad to Mac.
public struct RemoteControlCommandPayload: Codable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable {
        case togglePlayPause
        case play
        case pause
        case next
        case previous
        case seek
        case setVolume
        case toggleMute
        case toggleShuffle
        case cycleRepeat
        case playTrack
        case enqueueNext
    }

    public var action: Action
    public var seconds: Double?
    public var volume: Float?
    public var trackID: UUID?

    public init(action: Action, seconds: Double? = nil, volume: Float? = nil, trackID: UUID? = nil) {
        self.action = action
        self.seconds = seconds
        self.volume = volume
        self.trackID = trackID
    }
}

/// Search response payload returned by `GET /api/v1/search?q=...`.
public struct RemoteSearchResponse: Codable, Sendable, Equatable {
    public var query: String
    public var results: [RemoteQueueItem]

    public init(query: String, results: [RemoteQueueItem]) {
        self.query = query
        self.results = results
    }
}

/// Constant-time token verification to prevent timing side-channels on LAN bearer tokens.
public enum RemoteTokenVerifier {
    public static func matches(_ candidate: String?, expected: String) -> Bool {
        guard let candidate, !expected.isEmpty else { return false }
        let a = Array(candidate.utf8)
        let b = Array(expected.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}

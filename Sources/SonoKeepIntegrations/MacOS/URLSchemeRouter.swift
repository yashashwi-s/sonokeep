#if os(macOS)
import Foundation
import SonoKeepCore

/// Playback control verbs accepted by `sonokeep://controls/<action>`.
public enum PlaybackControlAction: String, Codable, CaseIterable, Sendable, Hashable {
    case playPause = "playpause"
    case play = "play"
    case pause = "pause"
    case next = "next"
    case previous = "prev"
    case stop = "stop"

    public static func parse(_ raw: String) -> PlaybackControlAction? {
        switch raw.lowercased() {
        case "playpause", "play-pause", "toggle":
            return .playPause
        case "play":
            return .play
        case "pause":
            return .pause
        case "next":
            return .next
        case "prev", "previous":
            return .previous
        case "stop":
            return .stop
        default:
            return nil
        }
    }
}

/// Typed commands parsed from `sonokeep://` URLs.
public enum SonoKeepURLCommand: Sendable, Equatable, Hashable {
    case playTrack(UUID)
    case search(query: String)
    case openPlaylist(UUID)
    case openAlbum(artist: String?, album: String)
    case playbackControl(PlaybackControlAction)
    case rateTrack(trackID: UUID, rating: Int)
}

/// Typed parsing errors for malformed `sonokeep://` URLs.
public enum URLSchemeParseError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedScheme(String?)
    case unknownRoute(String)
    case missingParameter(String)
    case invalidParameter(name: String, value: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedScheme(let scheme):
            return String(localized: "Unsupported URL scheme: \(scheme ?? "<none>") (expected sonokeep://)")
        case .unknownRoute(let route):
            return String(localized: "Unknown SonoKeep URL route: \(route)")
        case .missingParameter(let name):
            return String(localized: "Missing required URL parameter: \(name)")
        case .invalidParameter(let name, let value):
            return String(localized: "Invalid value for URL parameter '\(name)': \(value)")
        }
    }
}

/// Parses, constructs, and dispatches `sonokeep://` deep-link URLs.
public struct URLSchemeRouter: Sendable {
    public static let scheme = "sonokeep"
    public static let supportedSchemes: Set<String> = [scheme]

    public init() {}

    /// Parses a `sonokeep://` URL into a typed `SonoKeepURLCommand`.
    public func parse(_ url: URL) throws -> SonoKeepURLCommand {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw URLSchemeParseError.unknownRoute(url.absoluteString)
        }
        guard let scheme = components.scheme?.lowercased(), Self.supportedSchemes.contains(scheme) else {
            throw URLSchemeParseError.unsupportedScheme(components.scheme)
        }

        let host = (components.host ?? "").lowercased()
        let pathSegments = components.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }

        let queryMap: [String: String] = (components.queryItems ?? []).reduce(into: [:]) { acc, item in
            if let value = item.value {
                acc[item.name.lowercased()] = value
            }
        }

        switch host {
        case "play":
            guard let rawTrack = queryMap["track"] ?? pathSegments.first, !rawTrack.isEmpty else {
                throw URLSchemeParseError.missingParameter("track")
            }
            guard let uuid = UUID(uuidString: rawTrack) else {
                throw URLSchemeParseError.invalidParameter(name: "track", value: rawTrack)
            }
            return .playTrack(uuid)

        case "search":
            guard let rawQuery = queryMap["q"] ?? queryMap["query"] else {
                throw URLSchemeParseError.missingParameter("q")
            }
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw URLSchemeParseError.invalidParameter(name: "q", value: rawQuery)
            }
            return .search(query: trimmed)

        case "playlist":
            guard let rawID = pathSegments.first ?? queryMap["id"], !rawID.isEmpty else {
                throw URLSchemeParseError.missingParameter("playlist")
            }
            guard let uuid = UUID(uuidString: rawID) else {
                throw URLSchemeParseError.invalidParameter(name: "playlist", value: rawID)
            }
            return .openPlaylist(uuid)

        case "album":
            guard let rawAlbum = queryMap["album"] else {
                throw URLSchemeParseError.missingParameter("album")
            }
            let album = rawAlbum.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !album.isEmpty else {
                throw URLSchemeParseError.invalidParameter(name: "album", value: rawAlbum)
            }
            let artist = queryMap["artist"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
            return .openAlbum(artist: artist, album: album)

        case "controls":
            guard let rawAction = pathSegments.first ?? queryMap["action"], !rawAction.isEmpty else {
                throw URLSchemeParseError.missingParameter("action")
            }
            guard let action = PlaybackControlAction.parse(rawAction) else {
                throw URLSchemeParseError.invalidParameter(name: "action", value: rawAction)
            }
            return .playbackControl(action)

        case "rate":
            guard let rawTrack = queryMap["track"], !rawTrack.isEmpty else {
                throw URLSchemeParseError.missingParameter("track")
            }
            guard let uuid = UUID(uuidString: rawTrack) else {
                throw URLSchemeParseError.invalidParameter(name: "track", value: rawTrack)
            }
            guard let rawRating = queryMap["rating"], !rawRating.isEmpty else {
                throw URLSchemeParseError.missingParameter("rating")
            }
            guard let rating = Int(rawRating), (0...100).contains(rating) else {
                throw URLSchemeParseError.invalidParameter(name: "rating", value: rawRating)
            }
            return .rateTrack(trackID: uuid, rating: rating)

        default:
            throw URLSchemeParseError.unknownRoute(host.isEmpty ? url.absoluteString : host)
        }
    }

    /// Builds a canonical `sonokeep://` URL for the given command.
    public func buildURL(for command: SonoKeepURLCommand) -> URL {
        var components = URLComponents()
        components.scheme = Self.scheme

        switch command {
        case .playTrack(let uuid):
            components.host = "play"
            components.queryItems = [URLQueryItem(name: "track", value: uuid.uuidString)]

        case .search(let query):
            components.host = "search"
            components.queryItems = [URLQueryItem(name: "q", value: query)]

        case .openPlaylist(let uuid):
            components.host = "playlist"
            components.path = "/\(uuid.uuidString)"

        case .openAlbum(let artist, let album):
            components.host = "album"
            var items: [URLQueryItem] = []
            if let artist, !artist.isEmpty {
                items.append(URLQueryItem(name: "artist", value: artist))
            }
            items.append(URLQueryItem(name: "album", value: album))
            components.queryItems = items

        case .playbackControl(let action):
            components.host = "controls"
            components.path = "/\(action.rawValue)"

        case .rateTrack(let trackID, let rating):
            components.host = "rate"
            components.queryItems = [
                URLQueryItem(name: "track", value: trackID.uuidString),
                URLQueryItem(name: "rating", value: String(max(0, min(100, rating))))
            ]
        }

        return components.url!
    }

    /// Parses and dispatches a `sonokeep://` URL to `AppCommandBridge`.
    @MainActor
    @discardableResult
    public func route(_ url: URL, bridge: AppCommandBridge? = nil) async throws -> SonoKeepURLCommand {
        let targetBridge = bridge ?? AppCommandBridge.shared
        let command = try parse(url)
        switch command {
        case .playTrack(let uuid):
            _ = try await targetBridge.playTrack(id: uuid)
        case .search(let query):
            _ = try await targetBridge.search(query: query)
        case .openPlaylist(let uuid):
            _ = try await targetBridge.openPlaylist(id: uuid)
        case .openAlbum(let artist, let album):
            try await targetBridge.openAlbum(artist: artist, album: album)
        case .playbackControl(let action):
            switch action {
            case .playPause: try await targetBridge.playPause()
            case .play: try await targetBridge.play()
            case .pause: try await targetBridge.pause()
            case .next: try await targetBridge.nextTrack()
            case .previous: try await targetBridge.previousTrack()
            case .stop: try await targetBridge.stop()
            }
        case .rateTrack(let trackID, let rating):
            _ = try await targetBridge.rateTrack(id: trackID, rating: rating)
        }
        return command
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
#endif

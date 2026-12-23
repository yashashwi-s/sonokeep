import Foundation
import SonoKeepCore

/// Opt-in OpenSubsonic 1.16.1 REST client compatible with Navidrome, Jellyfin, Gonic, Airsonic-ng,
/// and SonoKeep's own local OpenSubsonic LAN server. Never initiates network traffic unless called explicitly.
public final class OpenSubsonicClient: @unchecked Sendable {
    public let baseURL: URL
    public let username: String
    private let password: String
    private let session: URLSession

    public init(
        baseURL: URL,
        username: String,
        password: String,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.session = session
    }

    public convenience init(
        serverURLString: String,
        username: String,
        password: String,
        session: URLSession = .shared
    ) throws {
        let trimmed = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            throw OpenSubsonicError.invalidURL(serverURLString)
        }
        self.init(baseURL: url, username: username, password: password, session: session)
    }

    // MARK: - Core OpenSubsonic Endpoints

    public func ping() async throws -> OpenSubsonicPingResponse {
        let root = try await requestJSON(endpoint: "ping")
        return OpenSubsonicPingResponse(
            status: root["status"] as? String ?? "ok",
            version: root["version"] as? String ?? OpenSubsonicAuth.apiVersion,
            serverType: root["type"] as? String,
            serverVersion: root["serverVersion"] as? String,
            isOpenSubsonic: (root["openSubsonic"] as? Bool) ?? false
        )
    }

    public func getArtists() async throws -> [OpenSubsonicArtist] {
        let root = try await requestJSON(endpoint: "getArtists")
        guard let artistsContainer = root["artists"] as? [String: Any],
              let indexes = artistsContainer["index"] as? [[String: Any]] else {
            return []
        }
        var results: [OpenSubsonicArtist] = []
        for idx in indexes {
            guard let items = idx["artist"] as? [[String: Any]] else { continue }
            for item in items {
                if let artist = parseArtist(item) {
                    results.append(artist)
                }
            }
        }
        return results
    }

    public func getAlbumList(
        type: String = "newest",
        size: Int = 50,
        offset: Int = 0
    ) async throws -> [OpenSubsonicAlbum] {
        let root = try await requestJSON(
            endpoint: "getAlbumList2",
            extraQuery: [
                URLQueryItem(name: "type", value: type),
                URLQueryItem(name: "size", value: "\(max(1, min(500, size)))"),
                URLQueryItem(name: "offset", value: "\(max(0, offset))")
            ]
        )
        guard let container = root["albumList2"] as? [String: Any],
              let rawAlbums = container["album"] as? [[String: Any]] else {
            return []
        }
        return rawAlbums.compactMap(parseAlbum)
    }

    public func getAlbum(id: String) async throws -> (album: OpenSubsonicAlbum, songs: [OpenSubsonicSong]) {
        let root = try await requestJSON(
            endpoint: "getAlbum",
            extraQuery: [URLQueryItem(name: "id", value: id)]
        )
        guard let rawAlbum = root["album"] as? [String: Any],
              let album = parseAlbum(rawAlbum) else {
            throw OpenSubsonicError.decodingFailed(String(localized: "Missing album payload for id \(id)"))
        }
        let rawSongs = rawAlbum["song"] as? [[String: Any]] ?? []
        return (album, rawSongs.compactMap(parseSong))
    }

    public func getPlaylists() async throws -> [OpenSubsonicPlaylist] {
        let root = try await requestJSON(endpoint: "getPlaylists")
        guard let container = root["playlists"] as? [String: Any],
              let raw = container["playlist"] as? [[String: Any]] else {
            return []
        }
        return raw.compactMap(parsePlaylist)
    }

    public func getPlaylist(id: String) async throws -> (playlist: OpenSubsonicPlaylist, songs: [OpenSubsonicSong]) {
        let root = try await requestJSON(
            endpoint: "getPlaylist",
            extraQuery: [URLQueryItem(name: "id", value: id)]
        )
        guard let raw = root["playlist"] as? [String: Any],
              let playlist = parsePlaylist(raw) else {
            throw OpenSubsonicError.decodingFailed(String(localized: "Missing playlist payload for id \(id)"))
        }
        let entries = raw["entry"] as? [[String: Any]] ?? []
        return (playlist, entries.compactMap(parseSong))
    }

    public func search(
        query: String,
        artistCount: Int = 20,
        albumCount: Int = 20,
        songCount: Int = 50
    ) async throws -> OpenSubsonicSearchResult {
        let root = try await requestJSON(
            endpoint: "search3",
            extraQuery: [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "artistCount", value: "\(artistCount)"),
                URLQueryItem(name: "albumCount", value: "\(albumCount)"),
                URLQueryItem(name: "songCount", value: "\(songCount)")
            ]
        )
        let box = root["searchResult3"] as? [String: Any] ?? [:]
        let artists = (box["artist"] as? [[String: Any]] ?? []).compactMap(parseArtist)
        let albums = (box["album"] as? [[String: Any]] ?? []).compactMap(parseAlbum)
        let songs = (box["song"] as? [[String: Any]] ?? []).compactMap(parseSong)
        return OpenSubsonicSearchResult(artists: artists, albums: albums, songs: songs)
    }

    public func star(songID: String) async throws {
        _ = try await requestJSON(endpoint: "star", extraQuery: [URLQueryItem(name: "id", value: songID)])
    }

    public func unstar(songID: String) async throws {
        _ = try await requestJSON(endpoint: "unstar", extraQuery: [URLQueryItem(name: "id", value: songID)])
    }

    public func scrobble(songID: String, submission: Bool = true) async throws {
        _ = try await requestJSON(
            endpoint: "scrobble",
            extraQuery: [
                URLQueryItem(name: "id", value: songID),
                URLQueryItem(name: "submission", value: submission ? "true" : "false")
            ]
        )
    }

    // MARK: - Media URLs & Offline Cache

    public func streamURL(
        forSongID songID: String,
        maxBitRateKbps: Int? = nil,
        format: String? = "raw"
    ) -> URL? {
        var extra = [URLQueryItem(name: "id", value: songID)]
        if let maxBitRateKbps, maxBitRateKbps > 0 {
            extra.append(URLQueryItem(name: "maxBitRate", value: "\(maxBitRateKbps)"))
        }
        if let format, !format.isEmpty {
            extra.append(URLQueryItem(name: "format", value: format))
        }
        return makeEndpointURL(endpoint: "stream", extraQuery: extra)
    }

    public func coverArtURL(forID coverArtID: String, size: Int? = 600) -> URL? {
        var extra = [URLQueryItem(name: "id", value: coverArtID)]
        if let size, size > 0 {
            extra.append(URLQueryItem(name: "size", value: "\(size)"))
        }
        return makeEndpointURL(endpoint: "getCoverArt", extraQuery: extra)
    }

    /// Streams the original/lossless file from the OpenSubsonic server and atomically commits it into `cacheDirectory`.
    public func downloadForOfflinePlayback(song: OpenSubsonicSong, toDirectory cacheDirectory: URL) async throws -> URL {
        guard let url = streamURL(forSongID: song.id, maxBitRateKbps: nil, format: "raw") else {
            throw OpenSubsonicError.invalidURL(baseURL.absoluteString)
        }
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let ext = (song.suffix?.isEmpty == false) ? song.suffix! : "flac"
        let safeID = song.id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let targetURL = cacheDirectory.appendingPathComponent("\(safeID).\(ext)")
        let partURL = cacheDirectory.appendingPathComponent("\(safeID).\(ext).skpart")

        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw OpenSubsonicError.httpStatus(http.statusCode)
        }
        try data.write(to: partURL, options: .atomic)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try FileManager.default.removeItem(at: targetURL)
        }
        try FileManager.default.moveItem(at: partURL, to: targetURL)
        return targetURL
    }

    // MARK: - Internal Transport & Parsing

    private func makeEndpointURL(endpoint: String, extraQuery: [URLQueryItem] = []) -> URL? {
        var base = baseURL
        if !base.path.hasSuffix("/rest") && !base.path.hasSuffix("/rest/") {
            base = base.appendingPathComponent("rest")
        }
        let endpointURL = base.appendingPathComponent(endpoint)
        guard var components = URLComponents(url: endpointURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var items = OpenSubsonicAuth.makeQueryItems(username: username, password: password)
        items.append(contentsOf: extraQuery)
        components.queryItems = items
        return components.url
    }

    private func requestJSON(endpoint: String, extraQuery: [URLQueryItem] = []) async throws -> [String: Any] {
        guard let url = makeEndpointURL(endpoint: endpoint, extraQuery: extraQuery) else {
            throw OpenSubsonicError.invalidURL(baseURL.absoluteString)
        }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw OpenSubsonicError.httpStatus(http.statusCode)
        }
        guard let top = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let envelope = top["subsonic-response"] as? [String: Any] else {
            throw OpenSubsonicError.decodingFailed(String(localized: "Missing subsonic-response root object"))
        }
        if let status = envelope["status"] as? String, status != "ok" {
            let err = envelope["error"] as? [String: Any]
            let code = err?["code"] as? Int ?? 0
            let msg = err?["message"] as? String ?? String(localized: "Unknown server error")
            throw OpenSubsonicError.serverError(code: code, message: msg)
        }
        return envelope
    }

    private func parseArtist(_ dict: [String: Any]) -> OpenSubsonicArtist? {
        guard let id = dict["id"] as? String, let name = dict["name"] as? String else { return nil }
        return OpenSubsonicArtist(
            id: id,
            name: name,
            albumCount: dict["albumCount"] as? Int ?? 0,
            coverArt: dict["coverArt"] as? String
        )
    }

    private func parseAlbum(_ dict: [String: Any]) -> OpenSubsonicAlbum? {
        guard let id = dict["id"] as? String else { return nil }
        let name = (dict["name"] as? String) ?? (dict["title"] as? String) ?? "Untitled Album"
        return OpenSubsonicAlbum(
            id: id,
            name: name,
            artist: dict["artist"] as? String ?? "",
            artistId: dict["artistId"] as? String,
            year: dict["year"] as? Int,
            genre: dict["genre"] as? String,
            songCount: dict["songCount"] as? Int ?? 0,
            duration: dict["duration"] as? Int ?? 0,
            coverArt: dict["coverArt"] as? String
        )
    }

    private func parseSong(_ dict: [String: Any]) -> OpenSubsonicSong? {
        guard let id = dict["id"] as? String, let title = dict["title"] as? String else { return nil }
        let sizeValue: Int64?
        if let i64 = dict["size"] as? Int64 { sizeValue = i64 }
        else if let i = dict["size"] as? Int { sizeValue = Int64(i) }
        else { sizeValue = nil }
        return OpenSubsonicSong(
            id: id,
            title: title,
            album: dict["album"] as? String ?? "",
            artist: dict["artist"] as? String ?? "",
            track: dict["track"] as? Int,
            discNumber: dict["discNumber"] as? Int,
            year: dict["year"] as? Int,
            genre: dict["genre"] as? String,
            duration: dict["duration"] as? Int ?? 0,
            bitRate: dict["bitRate"] as? Int,
            bitDepth: dict["bitDepth"] as? Int,
            samplingRate: dict["samplingRate"] as? Int,
            suffix: dict["suffix"] as? String,
            contentType: dict["contentType"] as? String,
            size: sizeValue,
            coverArt: dict["coverArt"] as? String,
            albumId: dict["albumId"] as? String,
            artistId: dict["artistId"] as? String,
            userRating: dict["userRating"] as? Int,
            starred: dict["starred"] as? String,
            playCount: dict["playCount"] as? Int
        )
    }

    private func parsePlaylist(_ dict: [String: Any]) -> OpenSubsonicPlaylist? {
        guard let id = dict["id"] as? String, let name = dict["name"] as? String else { return nil }
        return OpenSubsonicPlaylist(
            id: id,
            name: name,
            songCount: dict["songCount"] as? Int ?? 0,
            duration: dict["duration"] as? Int ?? 0,
            comment: dict["comment"] as? String
        )
    }
}

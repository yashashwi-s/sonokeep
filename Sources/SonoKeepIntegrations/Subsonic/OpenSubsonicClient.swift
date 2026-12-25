import Foundation
import SonoKeepCore

/// Opt-in OpenSubsonic 1.16.1 REST client compatible with Navidrome, Jellyfin, Gonic, Airsonic-ng,
/// and SonoKeep's own local OpenSubsonic LAN server. Never initiates network traffic unless called explicitly.
public final class OpenSubsonicClient: @unchecked Sendable {
    public let baseURL: URL
    public let username: String
    private let password: String
    private let session: URLSession
    private let ownsSession: Bool

    public init(
        baseURL: URL,
        username: String,
        password: String,
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            self.session = Self.makeDefaultSession()
            self.ownsSession = true
        }
    }

    public convenience init(
        serverURLString: String,
        username: String,
        password: String,
        session: URLSession? = nil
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

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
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

    /// Returns a clean ASCII alphanumeric file extension, defaulting to `"flac"`.
    public static func sanitizedFileExtension(_ suffix: String?) -> String {
        guard let suffix else { return "flac" }
        let filtered = String(suffix.unicodeScalars.filter { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        })
        return filtered.isEmpty ? "flac" : filtered.lowercased()
    }

    static func cacheDestinationURLs(
        forSongID songID: String,
        suffix: String?,
        inDirectory cacheDirectory: URL
    ) throws -> (targetURL: URL, partURL: URL) {
        let ext = sanitizedFileExtension(suffix)
        let filteredID = songID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let safeID = filteredID.isEmpty ? "track" : filteredID
        let targetURL = cacheDirectory.appendingPathComponent("\(safeID).\(ext)", isDirectory: false)
        let partURL = cacheDirectory.appendingPathComponent("\(safeID).\(ext).skpart", isDirectory: false)
        guard isDestinationContained(targetURL, inside: cacheDirectory),
              isDestinationContained(partURL, inside: cacheDirectory) else {
            throw OpenSubsonicError.invalidURL(targetURL.path)
        }
        return (targetURL, partURL)
    }

    private static func resolvedRealURL(
        for url: URL,
        fileManager fm: FileManager = .default,
        maxSymlinkHops: Int = 16
    ) -> URL? {
        var current = url.standardizedFileURL
        for _ in 0...maxSymlinkHops {
            var existing = current
            var trailing: [String] = []
            while !fm.fileExists(atPath: existing.path)
                && (try? fm.destinationOfSymbolicLink(atPath: existing.path)) == nil {
                let parent = existing.deletingLastPathComponent()
                if parent.path == existing.path { break }
                trailing.append(existing.lastPathComponent)
                existing = parent
            }
            if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: existing.path) {
                let expanded: URL
                if linkTarget.hasPrefix("/") {
                    expanded = URL(fileURLWithPath: linkTarget)
                } else {
                    expanded = existing.deletingLastPathComponent().appendingPathComponent(linkTarget)
                }
                var next = expanded.standardizedFileURL
                for segment in trailing.reversed() {
                    next = next.appendingPathComponent(segment)
                }
                current = next.standardizedFileURL
                continue
            }
            var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
            for segment in trailing.reversed() {
                resolved = resolved.appendingPathComponent(segment)
            }
            return resolved.standardizedFileURL
        }
        return nil
    }

    static func isDestinationContained(_ candidateURL: URL, inside rootDirectory: URL) -> Bool {
        let fm = FileManager.default
        guard let resolvedRoot = resolvedRealURL(for: rootDirectory, fileManager: fm),
              let resolvedParent = resolvedRealURL(for: candidateURL.deletingLastPathComponent(), fileManager: fm) else {
            return false
        }
        let rootPath = resolvedRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        guard resolvedParent.path == rootPath || resolvedParent.path.hasPrefix(rootPrefix) else {
            return false
        }

        // Reject symbolic links at the destination path itself, including broken links.
        if (try? fm.destinationOfSymbolicLink(atPath: candidateURL.path)) != nil {
            return false
        }

        guard let resolvedCandidate = resolvedRealURL(for: candidateURL, fileManager: fm) else {
            return false
        }
        return resolvedCandidate.path.hasPrefix(rootPrefix)
    }

    static func shouldFollowRedirect(from originalURL: URL, to targetURL: URL) -> Bool {
        guard let originalScheme = originalURL.scheme?.lowercased(),
              (originalScheme == "http" || originalScheme == "https"),
              let targetScheme = targetURL.scheme?.lowercased(),
              let originalHost = originalURL.host?.lowercased(),
              let targetHost = targetURL.host?.lowercased(),
              !originalHost.isEmpty else {
            return false
        }
        guard originalHost == targetHost else { return false }
        if originalScheme == "https" {
            return targetScheme == "https"
        }
        return targetScheme == "http" || targetScheme == "https"
    }

    private static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: OpenSubsonicClientRedirectDelegate(), delegateQueue: nil)
    }

    /// Streams the original/lossless file from the OpenSubsonic server and atomically commits it into `cacheDirectory`.
    public func downloadForOfflinePlayback(song: OpenSubsonicSong, toDirectory cacheDirectory: URL) async throws -> URL {
        guard let url = streamURL(forSongID: song.id, maxBitRateKbps: nil, format: "raw") else {
            throw OpenSubsonicError.invalidURL(baseURL.absoluteString)
        }
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let (targetURL, partURL) = try Self.cacheDestinationURLs(
            forSongID: song.id,
            suffix: song.suffix,
            inDirectory: cacheDirectory
        )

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
        return HTTPUtilities.url(
            base.appendingPathComponent(endpoint),
            query: OpenSubsonicAuth.makeQueryItems(username: username, password: password) + extraQuery
        )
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

private final class OpenSubsonicClientRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let originalURL = task.originalRequest?.url,
              let targetURL = request.url,
              OpenSubsonicClient.shouldFollowRedirect(from: originalURL, to: targetURL) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

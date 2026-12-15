#if os(macOS)
import CryptoKit
import Foundation
import Network
import SonoKeepCore

/// Opt-in local LAN OpenSubsonic 1.16.1 HTTP server exposing SonoKeep's Mac library to 140+ third-party
/// clients (Symfonium on Android, Tempo, Feishin, Amperfy, Sonos, etc.) with zero cloud relays.
/// Strictly disabled by default; requires explicit username + password salted MD5 authentication on every endpoint.
public final class MacOpenSubsonicServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 4533

    private let database: LibraryDatabase
    private let artworkCacheDirectory: URL?
    private let queue = DispatchQueue(label: "audio.sonokeep.opensubsonic.server", qos: .userInitiated)
    private let lock = NSLock()

    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var configuredUsername: String = ""
    private var configuredPassword: String = ""
    private var boundPort: UInt16 = 0

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listener != nil
    }

    public var listeningPort: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return boundPort
    }

    public init(database: LibraryDatabase, artworkCacheDirectory: URL? = nil) {
        self.database = database
        self.artworkCacheDirectory = artworkCacheDirectory
    }

    deinit {
        stop()
    }

    /// Starts the LAN OpenSubsonic listener on `port` (pass `0` for an ephemeral port in tests).
    @discardableResult
    public func start(port: UInt16 = defaultPort, username: String, password: String) async throws -> UInt16 {
        stop()
        guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !password.isEmpty else {
            throw OpenSubsonicError.serverError(code: 40, message: "Username and password are required to start OpenSubsonic server.")
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwListener: NWListener
        if port == 0 {
            nwListener = try NWListener(using: params)
        } else if let nwPort = NWEndpoint.Port(rawValue: port) {
            nwListener = try NWListener(using: params, on: nwPort)
        } else {
            nwListener = try NWListener(using: params)
        }

        lock.withLock {
            configuredUsername = username
            configuredPassword = password
            listener = nwListener
        }

        final class ResumeGate: @unchecked Sendable {
            private let lock = NSLock()
            private var resumed = false
            func claim() -> Bool {
                lock.withLock {
                    guard !resumed else { return false }
                    resumed = true
                    return true
                }
            }
        }
        let resumeGate = ResumeGate()

        return try await withCheckedThrowingContinuation { continuation in
            nwListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let actualPort = nwListener.port?.rawValue ?? port
                    self?.lock.withLock {
                        self?.boundPort = actualPort
                    }
                    if resumeGate.claim() {
                        continuation.resume(returning: actualPort)
                    }
                case .failed(let error):
                    if resumeGate.claim() {
                        continuation.resume(throwing: error)
                    }
                    self?.stop()
                default:
                    break
                }
            }

            nwListener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }

            nwListener.start(queue: queue)
        }
    }

    public func stop() {
        lock.lock()
        let currentListener = listener
        let conns = Array(activeConnections.values)
        listener = nil
        boundPort = 0
        activeConnections.removeAll()
        lock.unlock()

        currentListener?.cancel()
        for conn in conns {
            conn.cancel()
        }
    }

    // MARK: - HTTP Connection Handling

    private func handleNewConnection(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        lock.lock()
        activeConnections[key] = connection
        lock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.removeConnection(key)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequestHeaders(connection: connection, buffer: Data())
    }

    private func removeConnection(_ key: ObjectIdentifier) {
        lock.lock()
        activeConnections.removeValue(forKey: key)
        lock.unlock()
    }

    private func receiveRequestHeaders(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }
            var nextBuffer = buffer
            if let content {
                nextBuffer.append(content)
            }
            if nextBuffer.count > 65_536 {
                self.sendHTTPResponse(connection: connection, status: "413 Payload Too Large", contentType: "application/json", body: Data())
                return
            }
            let delimiter = Data("\r\n\r\n".utf8)
            if let range = nextBuffer.range(of: delimiter) {
                let headerData = nextBuffer.subdata(in: nextBuffer.startIndex..<range.lowerBound)
                self.processHTTPRequest(headerData: headerData, connection: connection)
            } else if isComplete {
                connection.cancel()
            } else {
                self.receiveRequestHeaders(connection: connection, buffer: nextBuffer)
            }
        }
    }

    private func processHTTPRequest(headerData: Data, connection: NWConnection) {
        guard let raw = String(data: headerData, encoding: .utf8) else {
            sendHTTPResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data())
            return
        }
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendHTTPResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data())
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendHTTPResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data())
            return
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[name] = value
            }
        }

        guard let components = URLComponents(string: "http://localhost" + rawTarget) else {
            sendHTTPResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data())
            return
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }

        // Normalize `/rest/<endpoint>` or `/rest/<endpoint>.view`
        let path = components.path
        var endpoint = path
        if endpoint.hasPrefix("/rest/") {
            endpoint = String(endpoint.dropFirst("/rest/".count))
        }
        if endpoint.hasSuffix(".view") {
            endpoint = String(endpoint.dropLast(".view".count))
        }

        lock.lock()
        let user = configuredUsername
        let pass = configuredPassword
        lock.unlock()

        guard OpenSubsonicAuth.verifyRequest(query: query, expectedUsername: user, expectedPassword: pass) else {
            sendSubsonicError(connection: connection, code: 40, message: "Wrong username or password")
            return
        }

        Task { [weak self] in
            guard let self else { return }
            await self.dispatch(endpoint: endpoint, method: method, query: query, headers: headers, connection: connection)
        }
    }

    // MARK: - OpenSubsonic Endpoint Router

    private func dispatch(
        endpoint: String,
        method: String,
        query: [String: String],
        headers: [String: String],
        connection: NWConnection
    ) async {
        switch endpoint {
        case "ping":
            sendSubsonicOK(connection: connection, payload: [:])

        case "getLicense":
            sendSubsonicOK(connection: connection, payload: [
                "license": ["valid": true, "email": "local@sonokeep.invalid"]
            ])

        case "getOpenSubsonicExtensions":
            sendSubsonicOK(connection: connection, payload: [
                "openSubsonicExtensions": [
                    ["name": "formPost", "versions": [1]],
                    ["name": "songLyrics", "versions": [1]]
                ]
            ])

        case "getArtists":
            let tracks = (try? await database.fetchAllTracks()) ?? []
            var byArtist: [String: (albums: Set<String>, coverArt: String?)] = [:]
            for t in tracks {
                let name = Self.canonicalArtistName(t)
                var entry = byArtist[name] ?? (Set<String>(), t.artworkHash)
                entry.albums.insert(Self.albumID(for: t))
                if entry.coverArt == nil { entry.coverArt = t.artworkHash }
                byArtist[name] = entry
            }
            var buckets: [String: [[String: Any]]] = [:]
            for (name, info) in byArtist.sorted(by: { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }) {
                let letter = name.first.map { $0.isLetter ? String($0).uppercased() : "#" } ?? "#"
                var dict: [String: Any] = [
                    "id": Self.artistID(forName: name),
                    "name": name,
                    "albumCount": info.albums.count
                ]
                if let art = info.coverArt { dict["coverArt"] = art }
                buckets[letter, default: []].append(dict)
            }
            let indexes: [[String: Any]] = buckets.keys.sorted().map { letter in
                ["name": letter, "artist": buckets[letter] ?? []]
            }
            sendSubsonicOK(connection: connection, payload: ["artists": ["index": indexes]])

        case "getAlbumList2":
            let tracks = (try? await database.fetchAllTracks()) ?? []
            let size = max(1, min(500, Int(query["size"] ?? "") ?? 50))
            let offset = max(0, Int(query["offset"] ?? "") ?? 0)
            let grouped = Self.groupAlbums(tracks: tracks)
            let listType = (query["type"] ?? "newest").lowercased()
            let sorted: [AlbumBucket]
            switch listType {
            case "alphabeticalbyname":
                sorted = grouped.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            case "alphabeticalbyartist":
                sorted = grouped.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
            case "frequent":
                sorted = grouped.sorted { $0.totalPlays > $1.totalPlays }
            case "starred":
                sorted = grouped.filter { $0.hasStarred }
            default:
                sorted = grouped.sorted { $0.latestAdded > $1.latestAdded }
            }
            let page = Array(sorted.dropFirst(offset).prefix(size))
            sendSubsonicOK(connection: connection, payload: ["albumList2": ["album": page.map(Self.albumDict)]])

        case "getAlbum":
            guard let requestedID = query["id"], !requestedID.isEmpty else {
                sendSubsonicError(connection: connection, code: 10, message: "Missing required parameter: id")
                return
            }
            let tracks = (try? await database.fetchAllTracks()) ?? []
            let grouped = Self.groupAlbums(tracks: tracks)
            guard let bucket = grouped.first(where: { $0.id == requestedID }) else {
                sendSubsonicError(connection: connection, code: 70, message: "Album not found")
                return
            }
            var dict = Self.albumDict(bucket)
            dict["song"] = bucket.tracks.map(Self.songDict)
            sendSubsonicOK(connection: connection, payload: ["album": dict])

        case "getSong":
            guard let idStr = query["id"], let uuid = UUID(uuidString: idStr),
                  let track = try? await database.fetchTrack(id: uuid) else {
                sendSubsonicError(connection: connection, code: 70, message: "Song not found")
                return
            }
            sendSubsonicOK(connection: connection, payload: ["song": Self.songDict(track)])

        case "getPlaylists":
            let playlists = (try? await database.fetchManualPlaylists()) ?? []
            let tracks = (try? await database.fetchAllTracks()) ?? []
            let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
            let items: [[String: Any]] = playlists.map { pl in
                let plTracks = pl.trackIDs.compactMap { tracksByID[$0] }
                let dur = Int(plTracks.reduce(0.0) { $0 + $1.durationSeconds }.rounded())
                return [
                    "id": pl.id.uuidString,
                    "name": pl.name,
                    "songCount": plTracks.count,
                    "duration": dur,
                    "comment": pl.description,
                    "public": true
                ]
            }
            sendSubsonicOK(connection: connection, payload: ["playlists": ["playlist": items]])

        case "getPlaylist":
            guard let idStr = query["id"], let uuid = UUID(uuidString: idStr),
                  let pl = try? await database.fetchManualPlaylist(id: uuid) else {
                sendSubsonicError(connection: connection, code: 70, message: "Playlist not found")
                return
            }
            let tracks = (try? await database.fetchAllTracks()) ?? []
            let tracksByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
            let plTracks = pl.trackIDs.compactMap { tracksByID[$0] }
            let dur = Int(plTracks.reduce(0.0) { $0 + $1.durationSeconds }.rounded())
            sendSubsonicOK(connection: connection, payload: [
                "playlist": [
                    "id": pl.id.uuidString,
                    "name": pl.name,
                    "songCount": plTracks.count,
                    "duration": dur,
                    "comment": pl.description,
                    "entry": plTracks.map(Self.songDict)
                ]
            ])

        case "search3":
            let needle = (query["query"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let artistLimit = max(0, Int(query["artistCount"] ?? "") ?? 20)
            let albumLimit = max(0, Int(query["albumCount"] ?? "") ?? 20)
            let songLimit = max(0, Int(query["songCount"] ?? "") ?? 50)
            let tracks = (try? await database.fetchAllTracks()) ?? []

            let matchedSongs = needle.isEmpty ? Array(tracks.prefix(songLimit)) : tracks.filter {
                $0.title.lowercased().contains(needle)
                    || $0.artistDisplay.lowercased().contains(needle)
                    || $0.album.lowercased().contains(needle)
            }
            let albums = Self.groupAlbums(tracks: tracks).filter {
                needle.isEmpty || $0.name.lowercased().contains(needle) || $0.artist.lowercased().contains(needle)
            }
            var artistSeen: Set<String> = []
            var matchedArtists: [[String: Any]] = []
            for t in tracks {
                let name = Self.canonicalArtistName(t)
                if (needle.isEmpty || name.lowercased().contains(needle)), artistSeen.insert(name).inserted {
                    matchedArtists.append(["id": Self.artistID(forName: name), "name": name, "albumCount": 1])
                    if matchedArtists.count >= artistLimit { break }
                }
            }
            sendSubsonicOK(connection: connection, payload: [
                "searchResult3": [
                    "artist": matchedArtists,
                    "album": Array(albums.prefix(albumLimit)).map(Self.albumDict),
                    "song": Array(matchedSongs.prefix(songLimit)).map(Self.songDict)
                ]
            ])

        case "star", "unstar":
            let isLoved = (endpoint == "star")
            if let idStr = query["id"], let uuid = UUID(uuidString: idStr) {
                try? await database.setLoved(trackID: uuid, isLoved: isLoved)
            }
            sendSubsonicOK(connection: connection, payload: [:])

        case "scrobble":
            let isSubmission = (query["submission"] ?? "true").lowercased() != "false"
            if isSubmission, let idStr = query["id"], let uuid = UUID(uuidString: idStr) {
                try? await database.recordPlay(trackID: uuid, completed: true, durationPlayed: 0, playedAt: Date())
            }
            sendSubsonicOK(connection: connection, payload: [:])

        case "getCoverArt":
            guard let artID = query["id"], !artID.isEmpty,
                  let dir = artworkCacheDirectory else {
                sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            // Reject any path traversal character strictly
            let safe = artID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            guard safe == artID else {
                sendHTTPResponse(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }
            for ext in ["jpg", "jpeg", "png", "webp"] {
                let candidate = dir.appendingPathComponent("\(safe).\(ext)")
                if let data = try? Data(contentsOf: candidate) {
                    let mime = ext == "png" ? "image/png" : (ext == "webp" ? "image/webp" : "image/jpeg")
                    sendHTTPResponse(connection: connection, status: "200 OK", contentType: mime, body: data)
                    return
                }
            }
            sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())

        case "stream", "download":
            guard let idStr = query["id"], let uuid = UUID(uuidString: idStr),
                  let track = try? await database.fetchTrack(id: uuid),
                  !track.filePath.isEmpty else {
                sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let fileURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
            guard let fileData = try? Data(contentsOf: fileURL) else {
                sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let mime = Self.mimeType(for: track.format)
            let total = fileData.count
            if let rangeHeader = headers["range"],
               let byteRange = Self.parseByteRange(rangeHeader, totalLength: total) {
                let slice = method == "HEAD" ? Data() : fileData.subdata(in: byteRange.lowerBound..<(byteRange.upperBound + 1))
                let extraHeaders = [
                    "Accept-Ranges": "bytes",
                    "Content-Range": "bytes \(byteRange.lowerBound)-\(byteRange.upperBound)/\(total)"
                ]
                sendHTTPResponse(
                    connection: connection,
                    status: "206 Partial Content",
                    contentType: mime,
                    body: slice,
                    contentLengthOverride: byteRange.count,
                    extraHeaders: extraHeaders
                )
            } else {
                let body = method == "HEAD" ? Data() : fileData
                sendHTTPResponse(
                    connection: connection,
                    status: "200 OK",
                    contentType: mime,
                    body: body,
                    contentLengthOverride: total,
                    extraHeaders: ["Accept-Ranges": "bytes"]
                )
            }

        default:
            sendSubsonicError(connection: connection, code: 0, message: "Unsupported endpoint: \(endpoint)")
        }
    }

    // MARK: - JSON & HTTP Response Builders

    private func sendSubsonicOK(connection: NWConnection, payload: [String: Any]) {
        var envelope: [String: Any] = [
            "status": "ok",
            "version": OpenSubsonicAuth.apiVersion,
            "type": "SonoKeep",
            "serverVersion": SonoKeepIntegrationsModule.version,
            "openSubsonic": true
        ]
        for (k, v) in payload {
            envelope[k] = v
        }
        let body = (try? JSONSerialization.data(withJSONObject: ["subsonic-response": envelope])) ?? Data("{}".utf8)
        sendHTTPResponse(connection: connection, status: "200 OK", contentType: "application/json; charset=utf-8", body: body)
    }

    private func sendSubsonicError(connection: NWConnection, code: Int, message: String) {
        let envelope: [String: Any] = [
            "status": "failed",
            "version": OpenSubsonicAuth.apiVersion,
            "type": "SonoKeep",
            "serverVersion": SonoKeepIntegrationsModule.version,
            "openSubsonic": true,
            "error": ["code": code, "message": message]
        ]
        let body = (try? JSONSerialization.data(withJSONObject: ["subsonic-response": envelope])) ?? Data("{}".utf8)
        sendHTTPResponse(connection: connection, status: "200 OK", contentType: "application/json; charset=utf-8", body: body)
    }

    private func sendHTTPResponse(
        connection: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        contentLengthOverride: Int? = nil,
        extraHeaders: [String: String] = [:]
    ) {
        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLengthOverride ?? body.count)",
            "Connection: close"
        ]
        for (k, v) in extraHeaders {
            headerLines.append("\(k): \(v)")
        }
        var packet = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Helpers

    private struct AlbumBucket {
        let id: String
        let name: String
        let artist: String
        let artistID: String
        let year: Int?
        let genre: String?
        let coverArt: String?
        let tracks: [Track]
        let totalPlays: Int
        let hasStarred: Bool
        let latestAdded: Date
    }

    private static func canonicalArtistName(_ t: Track) -> String {
        let aa = t.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !aa.isEmpty { return aa }
        let a = t.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? "Unknown Artist" : a
    }

    private static func artistID(forName name: String) -> String {
        "ar-" + OpenSubsonicAuth.md5Hex(name.lowercased()).prefix(16)
    }

    private static func albumID(for t: Track) -> String {
        let key = "\(canonicalArtistName(t).lowercased())::\(t.album.lowercased())"
        return "al-" + OpenSubsonicAuth.md5Hex(key).prefix(16)
    }

    private static func groupAlbums(tracks: [Track]) -> [AlbumBucket] {
        var map: [String: [Track]] = [:]
        for t in tracks {
            map[albumID(for: t), default: []].append(t)
        }
        return map.compactMap { id, list in
            guard let first = list.first else { return nil }
            let sortedTracks = list.sorted { lhs, rhs in
                let ld = lhs.discNumber ?? 1
                let rd = rhs.discNumber ?? 1
                if ld != rd { return ld < rd }
                let lt = lhs.trackNumber ?? Int.max
                let rt = rhs.trackNumber ?? Int.max
                if lt != rt { return lt < rt }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            let artist = canonicalArtistName(first)
            return AlbumBucket(
                id: id,
                name: first.album.isEmpty ? "Unknown Album" : first.album,
                artist: artist,
                artistID: artistID(forName: artist),
                year: first.year,
                genre: first.genres.first,
                coverArt: sortedTracks.compactMap(\.artworkHash).first,
                tracks: sortedTracks,
                totalPlays: sortedTracks.reduce(0) { $0 + $1.playCount },
                hasStarred: sortedTracks.contains(where: \.isLoved),
                latestAdded: sortedTracks.map(\.dateAdded).max() ?? .distantPast
            )
        }
    }

    private static func albumDict(_ b: AlbumBucket) -> [String: Any] {
        let duration = Int(b.tracks.reduce(0.0) { $0 + $1.durationSeconds }.rounded())
        var d: [String: Any] = [
            "id": b.id,
            "name": b.name,
            "title": b.name,
            "artist": b.artist,
            "artistId": b.artistID,
            "songCount": b.tracks.count,
            "duration": duration
        ]
        if let year = b.year { d["year"] = year }
        if let genre = b.genre { d["genre"] = genre }
        if let art = b.coverArt { d["coverArt"] = art }
        return d
    }

    private static func songDict(_ t: Track) -> [String: Any] {
        let artist = canonicalArtistName(t)
        let ext = URL(fileURLWithPath: t.filePath).pathExtension.lowercased()
        var d: [String: Any] = [
            "id": t.id.uuidString,
            "title": t.displayTitle,
            "album": t.album.isEmpty ? "Unknown Album" : t.album,
            "artist": t.artistDisplay.isEmpty ? artist : t.artistDisplay,
            "albumId": albumID(for: t),
            "artistId": artistID(forName: artist),
            "duration": Int(t.durationSeconds.rounded()),
            "bitRate": t.bitrateKbps,
            "bitDepth": t.bitDepth,
            "samplingRate": t.sampleRate,
            "suffix": ext.isEmpty ? t.format.rawValue : ext,
            "contentType": mimeType(for: t.format),
            "size": t.fileSize,
            "playCount": t.playCount,
            "isDir": false,
            "type": "music"
        ]
        if let tn = t.trackNumber { d["track"] = tn }
        if let dn = t.discNumber { d["discNumber"] = dn }
        if let y = t.year { d["year"] = y }
        if let g = t.genres.first { d["genre"] = g }
        if let art = t.artworkHash { d["coverArt"] = art }
        if t.rating > 0 { d["userRating"] = max(1, min(5, Int((Double(t.rating) / 20.0).rounded()))) }
        if t.isLoved { d["starred"] = ISO8601DateFormatter().string(from: Date()) }
        return d
    }

    private static func mimeType(for format: AudioFormat) -> String {
        switch format {
        case .flac: return "audio/flac"
        case .mp3: return "audio/mpeg"
        case .alac, .aac: return "audio/mp4"
        case .wav: return "audio/wav"
        case .aiff: return "audio/aiff"
        case .ogg: return "audio/ogg"
        case .opus: return "audio/opus"
        case .wavpack: return "audio/x-wavpack"
        case .ape: return "audio/x-ape"
        case .dsf, .dff: return "audio/x-dsf"
        default: return "application/octet-stream"
        }
    }

    private static func parseByteRange(_ header: String, totalLength: Int) -> ClosedRange<Int>? {
        guard totalLength > 0, header.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(header.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let startStr = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let endStr = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if startStr.isEmpty, let suffixLen = Int(endStr), suffixLen > 0 {
            let start = max(0, totalLength - suffixLen)
            return start...(totalLength - 1)
        }
        guard let start = Int(startStr), start >= 0, start < totalLength else { return nil }
        let end = endStr.isEmpty ? (totalLength - 1) : min(totalLength - 1, Int(endStr) ?? (totalLength - 1))
        guard end >= start else { return nil }
        return start...end
    }
}
#endif

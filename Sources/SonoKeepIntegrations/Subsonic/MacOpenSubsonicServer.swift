#if os(macOS)
import CryptoKit
import Foundation
import Network
import SonoKeepCore
import SonoKeepMetadata

/// Cuts single songs out of album files with a CUE sheet, because other apps can only play whole files. The copies are
/// lossless, live in the temporary folder and are made once per song.
private actor CueSongCutter {
    private var songs: [(key: String, file: Task<URL, Error>)] = []
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("SonoKeep-CueSongs-\(UUID().uuidString)", isDirectory: true)
    private static let keptSongs = 24

    func file(for track: Track) async throws -> URL {
        let modified = (try? FileManager.default.attributesOfItem(atPath: track.filePath)[.modificationDate] as? Date) ?? .distantPast
        let key = "\(track.id) \(track.cueStartSeconds ?? 0) \(track.cueEndSeconds ?? 0) \(modified.timeIntervalSince1970)"
        if let known = songs.first(where: { $0.key == key }) { return try await known.file.value }
        let target = folder.appendingPathComponent("\(UUID().uuidString).m4a")
        let task = Task.detached(priority: .userInitiated) {
            let preset = ConversionPreset(id: "opensubsonic-cue-song", name: "ALAC", targetFormat: .alac)
            _ = try await FormatConverter.convert(track: track, outputURL: target, preset: preset)
            return target
        }
        songs.append((key, task))
        if songs.count > Self.keptSongs {
            let oldest = songs.removeFirst().file
            // Whoever is still loading it keeps the open file.
            Task { if let url = try? await oldest.value { try? FileManager.default.removeItem(at: url) } }
        }
        do {
            return try await task.value
        } catch {
            songs.removeAll { $0.key == key }
            throw error
        }
    }

    func removeAll() async {
        let leaving = songs
        songs.removeAll()
        for song in leaving { _ = try? await song.file.value }
        if songs.isEmpty { try? FileManager.default.removeItem(at: folder) }
    }
}

/// Opt-in local LAN OpenSubsonic 1.16.1 HTTP server exposing SonoKeep's Mac library to third-party
/// clients (Symfonium on Android, Tempo, Feishin, Amperfy, etc.) with zero cloud relays.
/// Strictly disabled by default; requires explicit username + password authentication (salted MD5 `t`+`s` token or legacy `p`/`enc:` password) on every endpoint.
public final class MacOpenSubsonicServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 4533

    private var openDatabase: LibraryDatabase
    private var database: LibraryDatabase { lock.withLock { openDatabase } }
    private let queue = DispatchQueue(label: "audio.sonokeep.opensubsonic.server", qos: .userInitiated)
    private let lock = NSLock()

    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var configuredUsername: String = ""
    private var configuredPassword: String = ""
    private var throttle = LoginThrottle()
    private let cueSongs = CueSongCutter()
    private var boundPort: UInt16 = 0
    private var cachedTracks: (tracks: [Track], readAt: Date)?

    private static let maxConnections = 128
    private static let requestTimeoutSeconds = 30.0
    /// Apps ask for hundreds of albums in a row, so the library is not read again for each one.
    private static let trackCacheSeconds = 10.0

    private var _onTracksChanged: (@Sendable ([UUID]) -> Void)?
    private var _onUnexpectedStop: (@Sendable (Error) -> Void)?

    /// Called with the changed songs after an app on the network loves, rates or plays them.
    public var onTracksChanged: (@Sendable ([UUID]) -> Void)? {
        get { lock.withLock { _onTracksChanged } }
        set { lock.withLock { _onTracksChanged = newValue } }
    }
    /// Called when macOS ends a running server, for example because the network went away.
    public var onUnexpectedStop: (@Sendable (Error) -> Void)? {
        get { lock.withLock { _onUnexpectedStop } }
        set { lock.withLock { _onUnexpectedStop = newValue } }
    }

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

    public init(database: LibraryDatabase) {
        self.openDatabase = database
    }

    /// Another library was opened on the Mac: the apps on the network see that one from now on.
    public func use(_ database: LibraryDatabase, insteadOf closed: LibraryDatabase) {
        lock.withLock {
            guard openDatabase === closed else { return }
            openDatabase = database
            cachedTracks = nil
        }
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
            throw OpenSubsonicError.serverError(code: 40, message: String(localized: "Username and password are required to start OpenSubsonic server."))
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
                    self?.stop()
                    if resumeGate.claim() {
                        continuation.resume(throwing: error)
                    } else {
                        let callback = self?.onUnexpectedStop
                        callback?(error)
                    }
                case .cancelled:
                    if resumeGate.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }

            nwListener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }

            lock.withLock {
                configuredUsername = username
                configuredPassword = password
                listener = nwListener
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
        cachedTracks = nil
        lock.unlock()
        if currentListener != nil { Task { [cueSongs] in await cueSongs.removeAll() } }

        currentListener?.cancel()
        for conn in conns {
            conn.cancel()
        }
    }

    // MARK: - HTTP Connection Handling

    private func handleNewConnection(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        let accepted = lock.withLock {
            guard listener != nil, activeConnections.count < Self.maxConnections else { return false }
            activeConnections[key] = connection
            return true
        }
        guard accepted else {
            connection.cancel()
            return
        }

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.removeConnection(key)
            default:
                break
            }
        }
        // Only the request has a time limit: a song can take as long as the player likes.
        let timeout = DispatchWorkItem { [weak connection] in connection?.cancel() }
        queue.asyncAfter(deadline: .now() + Self.requestTimeoutSeconds, execute: timeout)
        connection.start(queue: queue)
        receiveRequestHeaders(connection: connection, buffer: Data(), timeout: timeout)
    }

    private func removeConnection(_ key: ObjectIdentifier) {
        lock.lock()
        activeConnections.removeValue(forKey: key)
        lock.unlock()
    }

    private func receiveRequestHeaders(connection: NWConnection, buffer: Data, timeout: DispatchWorkItem) {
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
                timeout.cancel()
                let headerData = nextBuffer.subdata(in: nextBuffer.startIndex..<range.lowerBound)
                self.processHTTPRequest(headerData: headerData, connection: connection)
            } else if isComplete {
                connection.cancel()
            } else {
                self.receiveRequestHeaders(connection: connection, buffer: nextBuffer, timeout: timeout)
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

        guard var components = URLComponents(string: "http://localhost" + rawTarget) else {
            sendHTTPResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data())
            return
        }
        var query: [String: String] = [:]
        var repeated: [String: [String]] = [:]
        // Many apps write a space as "+"
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        for item in components.queryItems ?? [] {
            query[item.name] = item.value ?? ""
            repeated[item.name, default: []].append(item.value ?? "")
        }
        let format = ResponseFormat(rawValue: query["f"] ?? "") ?? .xml

        // Normalize `/rest/<endpoint>` or `/rest/<endpoint>.view`
        let path = components.path
        var endpoint = path
        if endpoint.hasPrefix("/rest/") {
            endpoint = String(endpoint.dropFirst("/rest/".count))
        }
        if endpoint.hasSuffix(".view") {
            endpoint = String(endpoint.dropLast(".view".count))
        }

        let client = LoginThrottle.client(for: connection.endpoint)
        let (user, pass, isLocked) = lock.withLock { (configuredUsername, configuredPassword, throttle.isLocked(client)) }
        guard !isLocked else {
            sendSubsonicError(connection: connection, format: format, code: 0, message: "Too many wrong passwords. Wait a few minutes and try again.")
            return
        }
        let isRightPassword = OpenSubsonicAuth.verifyRequest(query: query, expectedUsername: user, expectedPassword: pass)
        lock.withLock { isRightPassword ? throttle.recordSuccess(client) : throttle.recordFailure(client) }
        guard isRightPassword else {
            sendSubsonicError(connection: connection, format: format, code: 40, message: "Wrong username or password")
            return
        }

        Task { [weak self, query, repeated] in
            guard let self else { return }
            await self.dispatch(
                endpoint: endpoint, method: method, query: query, repeated: repeated, format: format,
                headers: headers, connection: connection
            )
        }
    }

    private func libraryTracks() async -> [Track] {
        let cached = lock.withLock { cachedTracks }
        if let cached, Date().timeIntervalSince(cached.readAt) < Self.trackCacheSeconds { return cached.tracks }
        let database = database
        let tracks = (try? await database.fetchAllTracks()) ?? []
        lock.withLock { if openDatabase === database { cachedTracks = (tracks, Date()) } }
        return tracks
    }

    private func reportChange(of ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let callback = lock.withLock { () -> (@Sendable ([UUID]) -> Void)? in
            cachedTracks = nil
            return _onTracksChanged
        }
        callback?(ids)
    }

    // MARK: - OpenSubsonic Endpoint Router

    private func dispatch(
        endpoint: String,
        method: String,
        query: [String: String],
        repeated: [String: [String]],
        format: ResponseFormat,
        headers: [String: String],
        connection: NWConnection
    ) async {
        switch endpoint {
        case "ping":
            sendSubsonicOK(connection: connection, format: format, payload: [:])

        case "getLicense":
            sendSubsonicOK(connection: connection, format: format, payload: [
                "license": ["valid": true, "email": "local@sonokeep.invalid"]
            ])

        case "getOpenSubsonicExtensions":
            sendSubsonicOK(connection: connection, format: format, payload: [
                "openSubsonicExtensions": [[String: Any]]()
            ])

        case "getArtists":
            let tracks = await libraryTracks()
            sendSubsonicOK(connection: connection, format: format, payload: [
                "artists": ["ignoredArticles": "", "index": Self.artistIndexes(tracks: tracks)]
            ])

        case "getIndexes":
            let tracks = await libraryTracks()
            sendSubsonicOK(connection: connection, format: format, payload: [
                "indexes": [
                    "lastModified": Int(Date().timeIntervalSince1970 * 1000),
                    "ignoredArticles": "",
                    "index": Self.artistIndexes(tracks: tracks)
                ]
            ])

        case "getMusicFolders":
            sendSubsonicOK(connection: connection, format: format, payload: [
                "musicFolders": ["musicFolder": [["id": 1, "name": "Music"]]]
            ])

        case "getArtist":
            guard let requestedID = query["id"], !requestedID.isEmpty else {
                sendSubsonicError(connection: connection, format: format, code: 10, message: "Missing required parameter: id")
                return
            }
            let tracks = await libraryTracks()
            let albums = Self.albums(byArtistID: requestedID, tracks: tracks)
            guard let first = albums.first else {
                sendSubsonicError(connection: connection, format: format, code: 70, message: "Artist not found")
                return
            }
            var dict: [String: Any] = [
                "id": requestedID,
                "name": first.artist,
                "albumCount": albums.count,
                "album": albums.map(Self.albumDict)
            ]
            if let art = albums.compactMap(\.coverArt).first { dict["coverArt"] = art }
            sendSubsonicOK(connection: connection, format: format, payload: ["artist": dict])

        case "getMusicDirectory":
            // Folder view for clients that start from getIndexes: an artist holds albums, an album holds songs.
            guard let requestedID = query["id"], !requestedID.isEmpty else {
                sendSubsonicError(connection: connection, format: format, code: 10, message: "Missing required parameter: id")
                return
            }
            let tracks = await libraryTracks()
            let artistAlbums = Self.albums(byArtistID: requestedID, tracks: tracks)
            let name: String
            let children: [[String: Any]]
            if let first = artistAlbums.first {
                name = first.artist
                children = artistAlbums.map { bucket in
                    Self.albumDict(bucket).merging(["parent": requestedID, "isDir": true]) { $1 }
                }
            } else if let album = Self.groupAlbums(tracks: tracks).first(where: { $0.id == requestedID }) {
                name = album.name
                children = album.tracks.map { track in
                    Self.songDict(track).merging(["parent": requestedID]) { $1 }
                }
            } else {
                sendSubsonicError(connection: connection, format: format, code: 70, message: "Folder not found")
                return
            }
            sendSubsonicOK(connection: connection, format: format, payload: [
                "directory": ["id": requestedID, "name": name, "child": children]
            ])

        case "getRandomSongs":
            let tracks = await libraryTracks()
            let size = max(1, min(500, Int(query["size"] ?? "") ?? 10))
            let genre = query["genre"] ?? ""
            let from = Int(query["fromYear"] ?? "") ?? Int.min
            let to = Int(query["toYear"] ?? "") ?? Int.max
            let fitting = tracks.filter { track in
                (genre.isEmpty || track.genres.contains { $0.localizedCaseInsensitiveCompare(genre) == .orderedSame })
                    && (track.year ?? 0) >= from && (track.year ?? 0) <= to
            }
            let songs = fitting.shuffled().prefix(size).map(Self.songDict)
            sendSubsonicOK(connection: connection, format: format, payload: ["randomSongs": ["song": songs]])

        case "getStarred2":
            let tracks = await libraryTracks()
            let songs = tracks.filter(\.isLoved).map(Self.songDict)
            sendSubsonicOK(connection: connection, format: format, payload: ["starred2": ["song": songs]])

        case "getUser":
            sendSubsonicOK(connection: connection, format: format, payload: [
                "user": [
                    "username": query["username"] ?? query["u"] ?? "",
                    "scrobblingEnabled": true,
                    "streamRole": true,
                    "downloadRole": true,
                    "adminRole": false,
                    "settingsRole": false,
                    "uploadRole": false,
                    "playlistRole": false,
                    "coverArtRole": false,
                    "commentRole": false,
                    "podcastRole": false,
                    "jukeboxRole": false,
                    "shareRole": false
                ]
            ])

        case "getAlbumList2":
            let tracks = await libraryTracks()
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
            case "random":
                sorted = grouped.shuffled()
            case "recent":
                sorted = grouped.filter { $0.lastPlayed != nil }
                    .sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
            case "highest":
                sorted = grouped.filter { $0.averageRating > 0 }.sorted { $0.averageRating > $1.averageRating }
            case "bygenre":
                let genre = query["genre"] ?? ""
                sorted = grouped.filter { album in
                    album.tracks.contains { $0.genres.contains { $0.localizedCaseInsensitiveCompare(genre) == .orderedSame } }
                }
            case "byyear":
                let from = Int(query["fromYear"] ?? "") ?? 0
                let to = Int(query["toYear"] ?? "") ?? Int.max
                let years = min(from, to)...max(from, to)
                sorted = grouped.filter { $0.year.map(years.contains) == true }
                    .sorted { from <= to ? ($0.year ?? 0) < ($1.year ?? 0) : ($0.year ?? 0) > ($1.year ?? 0) }
            default:
                sorted = grouped.sorted { $0.latestAdded > $1.latestAdded }
            }
            let page = Array(sorted.dropFirst(offset).prefix(size))
            sendSubsonicOK(connection: connection, format: format, payload: ["albumList2": ["album": page.map(Self.albumDict)]])

        case "getGenres":
            var genres: [String: (songs: Int, albums: Set<String>)] = [:]
            for track in await libraryTracks() {
                for genre in Set(track.genres) where !genre.isEmpty {
                    genres[genre, default: (0, [])].songs += 1
                    genres[genre, default: (0, [])].albums.insert(Self.albumID(for: track))
                }
            }
            let items: [[String: Any]] = genres.sorted { $0.key < $1.key }.map { name, count in
                ["value": name, "songCount": count.songs, "albumCount": count.albums.count]
            }
            sendSubsonicOK(connection: connection, format: format, payload: ["genres": ["genre": items]])

        case "getAlbum":
            guard let requestedID = query["id"], !requestedID.isEmpty else {
                sendSubsonicError(connection: connection, format: format, code: 10, message: "Missing required parameter: id")
                return
            }
            let tracks = await libraryTracks()
            let grouped = Self.groupAlbums(tracks: tracks)
            guard let bucket = grouped.first(where: { $0.id == requestedID }) else {
                sendSubsonicError(connection: connection, format: format, code: 70, message: "Album not found")
                return
            }
            var dict = Self.albumDict(bucket)
            dict["song"] = bucket.tracks.map(Self.songDict)
            sendSubsonicOK(connection: connection, format: format, payload: ["album": dict])

        case "getSong":
            guard let idStr = query["id"], let uuid = UUID(uuidString: idStr),
                  let track = try? await database.fetchTrack(id: uuid) else {
                sendSubsonicError(connection: connection, format: format, code: 70, message: "Song not found")
                return
            }
            sendSubsonicOK(connection: connection, format: format, payload: ["song": Self.songDict(track)])

        case "getPlaylists":
            let playlists = (try? await database.fetchManualPlaylists()) ?? []
            let tracks = await libraryTracks()
            let tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let items: [[String: Any]] = playlists.map { pl in
                let plTracks = pl.trackIDs.compactMap { tracksByID[$0] }
                let dur = Int(clamped: plTracks.reduce(0.0) { $0 + $1.durationSeconds }.rounded())
                return [
                    "id": pl.id.uuidString,
                    "name": pl.name,
                    "songCount": plTracks.count,
                    "duration": dur,
                    "comment": pl.description,
                    "public": true
                ]
            }
            sendSubsonicOK(connection: connection, format: format, payload: ["playlists": ["playlist": items]])

        case "getPlaylist":
            guard let idStr = query["id"], let uuid = UUID(uuidString: idStr),
                  let pl = try? await database.fetchManualPlaylist(id: uuid) else {
                sendSubsonicError(connection: connection, format: format, code: 70, message: "Playlist not found")
                return
            }
            let tracks = await libraryTracks()
            let tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let plTracks = pl.trackIDs.compactMap { tracksByID[$0] }
            let dur = Int(clamped: plTracks.reduce(0.0) { $0 + $1.durationSeconds }.rounded())
            sendSubsonicOK(connection: connection, format: format, payload: [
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
            // Some apps write an empty search as two quotation marks, and put a star behind the last word.
            let needle = (query["query"] ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"*").union(.whitespacesAndNewlines)).lowercased()
            let artistLimit = max(0, Int(query["artistCount"] ?? "") ?? 20)
            let albumLimit = max(0, Int(query["albumCount"] ?? "") ?? 20)
            let songLimit = max(0, Int(query["songCount"] ?? "") ?? 50)
            let tracks = await libraryTracks()

            // Apps copy a whole library by asking for page after page of an empty search.
            let artistOffset = max(0, Int(query["artistOffset"] ?? "") ?? 0)
            let albumOffset = max(0, Int(query["albumOffset"] ?? "") ?? 0)
            let songOffset = max(0, Int(query["songOffset"] ?? "") ?? 0)
            let matchedSongs = needle.isEmpty ? tracks : tracks.filter {
                $0.title.lowercased().contains(needle)
                    || $0.artistDisplay.lowercased().contains(needle)
                    || $0.album.lowercased().contains(needle)
            }
            let everyAlbum = Self.groupAlbums(tracks: tracks).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            let albums = everyAlbum.filter {
                needle.isEmpty || $0.name.lowercased().contains(needle) || $0.artist.lowercased().contains(needle)
            }
            let albumsByArtist = Dictionary(grouping: everyAlbum, by: \.artistID).values.compactMap { list in
                list.first.map { (id: $0.artistID, name: $0.artist, albumCount: list.count) }
            }
            let artists = albumsByArtist
                .filter { needle.isEmpty || $0.name.lowercased().contains(needle) }
                .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            let matchedArtists: [[String: Any]] = artists.dropFirst(artistOffset).prefix(artistLimit).map {
                ["id": $0.id, "name": $0.name, "albumCount": $0.albumCount]
            }
            sendSubsonicOK(connection: connection, format: format, payload: [
                "searchResult3": [
                    "artist": matchedArtists,
                    "album": albums.dropFirst(albumOffset).prefix(albumLimit).map(Self.albumDict),
                    "song": matchedSongs.dropFirst(songOffset).prefix(songLimit).map(Self.songDict)
                ]
            ])

        case "star", "unstar":
            var ids = (repeated["id"] ?? []).compactMap(UUID.init(uuidString:))
            let groups = Set((repeated["id"] ?? []) + (repeated["albumId"] ?? []) + (repeated["artistId"] ?? []))
            // SonoKeep loves songs, so an album or an artist stands for all of its songs.
            if groups.contains(where: { $0.hasPrefix("al-") || $0.hasPrefix("ar-") }) {
                ids += await libraryTracks().filter {
                    groups.contains(Self.albumID(for: $0)) || groups.contains(Self.artistID(forName: Self.canonicalArtistName($0)))
                }.map(\.id)
            }
            guard !ids.isEmpty else {
                sendSubsonicError(connection: connection, format: format, code: 70, message: "Song not found")
                return
            }
            do {
                try await database.setTracksLoved(trackIDs: ids, isLoved: endpoint == "star")
            } catch {
                sendSubsonicError(connection: connection, format: format, code: 0, message: error.localizedDescription)
                return
            }
            reportChange(of: ids)
            sendSubsonicOK(connection: connection, format: format, payload: [:])

        case "setRating":
            guard let id = query["id"].flatMap(UUID.init(uuidString:)), let stars = query["rating"].flatMap(Int.init),
                  (0...5).contains(stars) else {
                sendSubsonicError(connection: connection, format: format, code: 10, message: "A song id and a rating from 0 to 5 are required")
                return
            }
            do {
                try await database.setTracksRating(trackIDs: [id], rating: stars * 20)
            } catch {
                sendSubsonicError(connection: connection, format: format, code: 0, message: error.localizedDescription)
                return
            }
            reportChange(of: [id])
            sendSubsonicOK(connection: connection, format: format, payload: [:])

        case "scrobble":
            let isSubmission = (query["submission"] ?? "true").lowercased() != "false"
            if isSubmission {
                let ids = (repeated["id"] ?? []).map(UUID.init(uuidString:))
                // Songs played while the phone was away arrive later with the time they were played.
                let times = (repeated["time"] ?? []).map { Double($0).flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0 / 1000) : nil } }
                for (index, id) in ids.enumerated() {
                    guard let id else { continue }
                    let playedAt = times.indices.contains(index) ? times[index] : nil
                    // An app that got no answer sends its plays again, with the same times.
                    try? await database.recordPlay(
                        trackID: id, completed: true, durationPlayed: 0, playedAt: min(playedAt ?? Date(), Date()),
                        onlyOnce: playedAt != nil
                    )
                }
                reportChange(of: ids.compactMap { $0 })
            }
            sendSubsonicOK(connection: connection, format: format, payload: [:])

        case "getCoverArt":
            guard let artID = query["id"], !artID.isEmpty,
                  let artwork = try? await database.fetchArtwork(hash: artID) else {
                sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let mime = Self.normalizedCoverArtMIMEType(artwork.mimeType)
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: mime,
                body: artwork.data,
                extraHeaders: Self.coverArtResponseHeaders
            )

        case "stream", "download":
            guard let idStr = query["id"], let uuid = UUID(uuidString: idStr),
                  let track = try? await database.fetchTrack(id: uuid),
                  !track.filePath.isEmpty else {
                sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            var fileURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
            if Self.isPartOfAFile(track) {
                // Without the cut every song of the album would start the album from its beginning.
                guard let song = try? await cueSongs.file(for: track) else {
                    sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())
                    return
                }
                fileURL = song
            }
            guard let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0,
                  let file = try? FileHandle(forReadingFrom: fileURL) else {
                sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let byteRange: ClosedRange<Int>?
            switch Self.parseByteRange(headers["range"] ?? "", totalLength: size) {
            case .whole: byteRange = nil
            case .part(let part): byteRange = part
            case .behindTheEnd:
                // The app has the song already. Sending it once more would load all of it again.
                try? file.close()
                sendHTTPResponse(
                    connection: connection, status: "416 Range Not Satisfiable", contentType: "text/plain", body: Data(),
                    extraHeaders: ["Content-Range": "bytes */\(size)"]
                )
                return
            }
            var extraHeaders = ["Accept-Ranges": "bytes"]
            if let byteRange {
                extraHeaders["Content-Range"] = "bytes \(byteRange.lowerBound)-\(byteRange.upperBound)/\(size)"
            }
            sendFile(
                file,
                bytes: byteRange ?? 0...(size - 1),
                headerOnly: method == "HEAD",
                connection: connection,
                status: byteRange == nil ? "200 OK" : "206 Partial Content",
                contentType: Self.isPartOfAFile(track) ? "audio/mp4" : Self.mimeType(for: track.format),
                extraHeaders: extraHeaders
            )

        default:
            sendSubsonicError(connection: connection, format: format, code: 0, message: "Unsupported endpoint: \(endpoint)")
        }
    }

    // MARK: - JSON & HTTP Response Builders

    /// Subsonic answers in XML unless the app asks for JSON.
    private enum ResponseFormat: String {
        case xml, json
    }

    private func sendSubsonicOK(connection: NWConnection, format: ResponseFormat, payload: [String: Any]) {
        sendSubsonicResponse(connection: connection, format: format, status: "ok", payload: payload)
    }

    private func sendSubsonicError(connection: NWConnection, format: ResponseFormat, code: Int, message: String) {
        sendSubsonicResponse(
            connection: connection, format: format, status: "failed", payload: ["error": ["code": code, "message": message]]
        )
    }

    private func sendSubsonicResponse(connection: NWConnection, format: ResponseFormat, status: String, payload: [String: Any]) {
        let envelope: [String: Any] = [
            "status": status,
            "version": OpenSubsonicAuth.apiVersion,
            "type": "SonoKeep",
            "serverVersion": SonoKeepIntegrationsModule.version,
            "openSubsonic": true
        ].merging(payload) { $1 }
        let body: Data
        switch format {
        case .json:
            body = (try? JSONSerialization.data(withJSONObject: ["subsonic-response": envelope])) ?? Data("{}".utf8)
        case .xml:
            let root = envelope.merging(["xmlns": "http://subsonic.org/restapi"]) { $1 }
            body = Data((#"<?xml version="1.0" encoding="UTF-8"?>"# + "\n" + Self.xmlElement("subsonic-response", root)).utf8)
        }
        sendHTTPResponse(connection: connection, status: "200 OK", contentType: "application/\(format.rawValue); charset=utf-8", body: body)
    }

    /// The XML form of the same answer: plain values become attributes, lists and objects become child elements.
    static func xmlElement(_ name: String, _ value: Any) -> String {
        guard let fields = value as? [String: Any] else {
            return "<\(name)>\(xmlEscaped("\(value)"))</\(name)>"
        }
        var attributes = ""
        var children = ""
        for (key, field) in fields.sorted(by: { $0.key < $1.key }) {
            if let list = field as? [Any] {
                children += list.map { xmlElement(key, $0) }.joined()
            } else if field is [String: Any] {
                children += xmlElement(key, field)
            } else if key == "value" {
                children += xmlEscaped("\(field)")
            } else {
                attributes += " \(key)=\"\(xmlEscaped("\(field)"))\""
            }
        }
        return children.isEmpty ? "<\(name)\(attributes)/>" : "<\(name)\(attributes)>\(children)</\(name)>"
    }

    private static func xmlEscaped(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "\t", "\n", "\r": escaped += "&#\(scalar.value);"
            // Other control characters are not allowed in XML at all, and tags can contain them.
            case _ where scalar.value < 0x20 || scalar.value == 0xFFFE || scalar.value == 0xFFFF: continue
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    private func sendHTTPResponse(
        connection: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        contentLengthOverride: Int? = nil,
        extraHeaders: [String: String] = [:]
    ) {
        var packet = Self.httpHeader(
            status: status, contentType: contentType, contentLength: contentLengthOverride ?? body.count, extraHeaders: extraHeaders
        )
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static let allowedCoverArtMIMETypes: Set<String> = [
        "image/jpeg",
        "image/png",
        "image/gif",
        "image/webp",
        "image/bmp",
        "image/tiff",
        "image/heic",
        "image/avif"
    ]

    static let coverArtResponseHeaders: [String: String] = [
        "X-Content-Type-Options": "nosniff",
        "Content-Security-Policy": "default-src 'none'"
    ]

    static func normalizedCoverArtMIMEType(_ raw: String) -> String {
        guard !raw.contains(where: { $0.isNewline || $0 == "\0" }) else {
            return "application/octet-stream"
        }
        let mediaType = raw.split(separator: ";", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        return allowedCoverArtMIMETypes.contains(mediaType) ? mediaType : "application/octet-stream"
    }

    private static func httpHeader(
        status: String, contentType: String, contentLength: Int, extraHeaders: [String: String]
    ) -> Data {
        var lines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLength)",
            "Connection: close"
        ]
        for (name, value) in extraHeaders { lines.append("\(name): \(value)") }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    /// Sends part of a song a piece at a time, waiting for each piece to leave before reading the next. Players ask for
    /// many small ranges, and loading the whole file for each one used a file's worth of memory per request.
    private func sendFile(
        _ file: FileHandle,
        bytes: ClosedRange<Int>,
        headerOnly: Bool,
        connection: NWConnection,
        status: String,
        contentType: String,
        extraHeaders: [String: String]
    ) {
        let header = Self.httpHeader(
            status: status, contentType: contentType, contentLength: bytes.count, extraHeaders: extraHeaders
        )
        @Sendable func finish() {
            try? file.close()
            connection.cancel()
        }
        @Sendable func sendNext(from offset: Int) {
            let remaining = bytes.upperBound - offset + 1
            guard remaining > 0, let piece = try? file.readChunk(upToCount: min(262_144, remaining)), !piece.isEmpty else {
                finish()
                return
            }
            connection.send(content: piece, completion: .contentProcessed { error in
                if error == nil { sendNext(from: offset + piece.count) } else { finish() }
            })
        }
        guard (try? file.seek(toOffset: UInt64(bytes.lowerBound))) != nil else {
            finish()
            return
        }
        connection.send(content: header, completion: .contentProcessed { error in
            if error == nil, !headerOnly { sendNext(from: bytes.lowerBound) } else { finish() }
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
        let lastPlayed: Date?
        let averageRating: Double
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
                latestAdded: sortedTracks.map(\.dateAdded).max() ?? .distantPast,
                lastPlayed: sortedTracks.compactMap(\.lastPlayed).max(),
                averageRating: Double(sortedTracks.reduce(0) { $0 + $1.rating }) / Double(sortedTracks.count)
            )
        }
    }

    private static func artistIndexes(tracks: [Track]) -> [[String: Any]] {
        // One artist for each ID, also when some songs write the name with other capitals.
        var byArtist: [String: (name: String, albums: Set<String>, coverArt: String?)] = [:]
        for t in tracks {
            let name = Self.canonicalArtistName(t)
            let key = name.lowercased()
            var entry = byArtist[key] ?? (name, Set<String>(), t.artworkHash)
            entry.albums.insert(Self.albumID(for: t))
            if entry.coverArt == nil { entry.coverArt = t.artworkHash }
            byArtist[key] = entry
        }
        var buckets: [String: [[String: Any]]] = [:]
        for info in byArtist.values.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
            let name = info.name
            let letter = name.first.map { $0.isLetter ? String($0).uppercased() : "#" } ?? "#"
            var dict: [String: Any] = [
                "id": Self.artistID(forName: name),
                "name": name,
                "albumCount": info.albums.count
            ]
            if let art = info.coverArt { dict["coverArt"] = art }
            buckets[letter, default: []].append(dict)
        }
        return buckets.keys.sorted().map { letter in
            ["name": letter, "artist": buckets[letter] ?? []]
        }
    }

    private static func albums(byArtistID id: String, tracks: [Track]) -> [AlbumBucket] {
        groupAlbums(tracks: tracks)
            .filter { $0.artistID == id }
            .sorted { ($0.year ?? 0, $0.name) < ($1.year ?? 0, $1.name) }
    }

    private static func albumDict(_ b: AlbumBucket) -> [String: Any] {
        let duration = Int(clamped: b.tracks.reduce(0.0) { $0 + $1.durationSeconds }.rounded())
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

    private static func isPartOfAFile(_ t: Track) -> Bool {
        (t.cueSheetPath != nil || t.cueTrackNumber != nil) && (t.cueStartSeconds != nil || t.cueEndSeconds != nil)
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
            "duration": Int(clamped: t.durationSeconds.rounded()),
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
        if isPartOfAFile(t) {
            d["suffix"] = "m4a"
            d["contentType"] = "audio/mp4"
            d["size"] = nil
        }
        if let tn = t.trackNumber { d["track"] = tn }
        if let dn = t.discNumber { d["discNumber"] = dn }
        if let y = t.year { d["year"] = y }
        if let g = t.genres.first { d["genre"] = g }
        if let art = t.artworkHash { d["coverArt"] = art }
        if t.rating > 0 { d["userRating"] = max(1, min(5, Int(clamped: (Double(t.rating) / 20.0).rounded()))) }
        if t.isLoved { d["starred"] = (t.lovedUpdatedAt ?? t.dateAdded).formatted(.iso8601) }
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

    private enum RequestedBytes {
        case whole, behindTheEnd, part(ClosedRange<Int>)
    }

    private static func parseByteRange(_ header: String, totalLength: Int) -> RequestedBytes {
        guard totalLength > 0, header.lowercased().hasPrefix("bytes=") else { return .whole }
        let spec = String(header.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .whole }
        let startStr = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let endStr = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if startStr.isEmpty, let suffixLen = Int(endStr), suffixLen >= 0 {
            return suffixLen == 0 ? .behindTheEnd : .part(max(0, totalLength - suffixLen)...(totalLength - 1))
        }
        guard let start = Int(startStr), start >= 0 else { return .whole }
        let end = endStr.isEmpty ? Int.max : (Int(endStr) ?? Int.max)
        guard end >= start else { return .whole }
        return start < totalLength ? .part(start...min(totalLength - 1, end)) : .behindTheEnd
    }
}
#endif

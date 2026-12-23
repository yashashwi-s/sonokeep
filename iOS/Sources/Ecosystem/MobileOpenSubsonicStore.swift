import CryptoKit
import Foundation
import Network
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

/// Streaming / caching quality profile selectable independently for Wi-Fi vs Cellular connections.
public enum OpenSubsonicTranscodeProfile: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case originalLossless
    case opus192
    case aac192
    case mp3128

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .originalLossless: return String(localized: "Original Lossless")
        case .opus192: return String(localized: "Opus 192 kbps")
        case .aac192: return String(localized: "AAC 192 kbps")
        case .mp3128: return String(localized: "MP3 128 kbps")
        }
    }

    public var maxBitRateKbps: Int? {
        switch self {
        case .originalLossless: return nil
        case .opus192: return 192
        case .aac192: return 192
        case .mp3128: return 128
        }
    }

    public var subsonicFormat: String {
        switch self {
        case .originalLossless: return "raw"
        case .opus192: return "opus"
        case .aac192: return "aac"
        case .mp3128: return "mp3"
        }
    }

    public var fileExtensionOverride: String? {
        switch self {
        case .originalLossless: return nil
        case .opus192: return "opus"
        case .aac192: return "m4a"
        case .mp3128: return "mp3"
        }
    }
}

/// Active transport network class used to resolve Wi-Fi vs Cellular transcode profiles.
public enum OpenSubsonicNetworkClass: String, Codable, Sendable, Hashable {
    case wifi
    case cellular
    case offline
}

/// Persisted local JSON catalog snapshot enabling complete offline browsing of cached OpenSubsonic albums.
public struct MobileOpenSubsonicOfflineCatalogSnapshot: Codable, Sendable, Hashable {
    public var serverProfileID: UUID
    public var savedAt: Date
    public var albums: [OpenSubsonicAlbum]
    public var artists: [OpenSubsonicArtist]
    public var playlists: [OpenSubsonicPlaylist]
    public var songsByAlbumID: [String: [OpenSubsonicSong]]
    public var songsByPlaylistID: [String: [OpenSubsonicSong]]
    public var pinnedSongIDs: [String]
    public var pinnedAlbumIDs: [String]

    public init(
        serverProfileID: UUID,
        savedAt: Date = Date(),
        albums: [OpenSubsonicAlbum] = [],
        artists: [OpenSubsonicArtist] = [],
        playlists: [OpenSubsonicPlaylist] = [],
        songsByAlbumID: [String: [OpenSubsonicSong]] = [:],
        songsByPlaylistID: [String: [OpenSubsonicSong]] = [:],
        pinnedSongIDs: [String] = [],
        pinnedAlbumIDs: [String] = []
    ) {
        self.serverProfileID = serverProfileID
        self.savedAt = savedAt
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        self.songsByAlbumID = songsByAlbumID
        self.songsByPlaylistID = songsByPlaylistID
        self.pinnedSongIDs = pinnedSongIDs
        self.pinnedAlbumIDs = pinnedAlbumIDs
    }
}

/// Saved user-configured OpenSubsonic / Navidrome / Jellyfin / Gonic / SonoKeep LAN server profile.
/// Passwords are stored exclusively in iOS Keychain (never in UserDefaults).
public struct MobileOpenSubsonicServerProfile: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var serverURL: String
    public var username: String
    public var maxOfflineCacheMB: Int
    public var wifiTranscodeProfile: OpenSubsonicTranscodeProfile
    public var cellularTranscodeProfile: OpenSubsonicTranscodeProfile
    public var lastConnectedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        serverURL: String,
        username: String,
        maxOfflineCacheMB: Int = 2048,
        wifiTranscodeProfile: OpenSubsonicTranscodeProfile = .originalLossless,
        cellularTranscodeProfile: OpenSubsonicTranscodeProfile = .opus192,
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.serverURL = serverURL
        self.username = username
        self.maxOfflineCacheMB = max(128, min(32_768, maxOfflineCacheMB))
        self.wifiTranscodeProfile = wifiTranscodeProfile
        self.cellularTranscodeProfile = cellularTranscodeProfile
        self.lastConnectedAt = lastConnectedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, serverURL, username, maxOfflineCacheMB
        case wifiTranscodeProfile, cellularTranscodeProfile, lastConnectedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.serverURL = try c.decode(String.self, forKey: .serverURL)
        self.username = try c.decode(String.self, forKey: .username)
        let mb = try c.decodeIfPresent(Int.self, forKey: .maxOfflineCacheMB) ?? 2048
        self.maxOfflineCacheMB = max(128, min(32_768, mb))
        self.wifiTranscodeProfile = try c.decodeIfPresent(OpenSubsonicTranscodeProfile.self, forKey: .wifiTranscodeProfile) ?? .originalLossless
        self.cellularTranscodeProfile = try c.decodeIfPresent(OpenSubsonicTranscodeProfile.self, forKey: .cellularTranscodeProfile) ?? .opus192
        self.lastConnectedAt = try c.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
    }

    public var keychainPasswordKey: String {
        "opensubsonic.password.\(id.uuidString)"
    }
}

/// Opt-in mobile OpenSubsonic / Navidrome / Jellyfin / Gonic client with:
/// - Split **Permanent Pinned Cache** (never evicted by LRU) vs **Rolling LRU Cache**
/// - Independent **Wi-Fi vs Cellular Transcode Profiles**
/// - Local JSON offline catalog snapshot so cached albums remain browsable completely offline
/// Strictly zero network traffic at launch or idle — connects ONLY when the user explicitly adds/connects a server.
@MainActor
public final class MobileOpenSubsonicStore: ObservableObject {
    private enum DefaultsKey {
        static let profiles = "audio.sonokeep.mobile.opensubsonic.profiles.v1"
        static let activeProfileID = "audio.sonokeep.mobile.opensubsonic.activeProfileID.v1"
    }

    private static let pinnedFolderName = "Pinned"
    private static let rollingFolderName = "Rolling"
    private static let snapshotFilename = "catalog-snapshot.json"
    private static let manifestFilename = "cache-manifest.json"

    @Published public private(set) var profiles: [MobileOpenSubsonicServerProfile] = []
    @Published public private(set) var activeProfileID: UUID? = nil

    @Published public private(set) var isConnecting: Bool = false
    @Published public private(set) var isLoadingCatalog: Bool = false
    @Published public private(set) var serverStatusMessage: String? = nil
    @Published public private(set) var lastError: String? = nil

    @Published public private(set) var albums: [OpenSubsonicAlbum] = []
    @Published public private(set) var artists: [OpenSubsonicArtist] = []
    @Published public private(set) var playlists: [OpenSubsonicPlaylist] = []
    @Published public private(set) var searchResult: OpenSubsonicSearchResult? = nil
    @Published public private(set) var downloadingSongIDs: Set<String> = []
    @Published public private(set) var cachedSongPathsByID: [String: String] = [:]
    @Published public private(set) var pinnedSongIDs: Set<String> = []
    @Published public private(set) var pinnedAlbumIDs: Set<String> = []
    @Published public private(set) var offlineCacheBytes: Int64 = 0
    @Published public private(set) var pinnedCacheBytes: Int64 = 0
    @Published public private(set) var rollingCacheBytes: Int64 = 0
    @Published public private(set) var isUsingOfflineCatalogSnapshot: Bool = false
    @Published public private(set) var offlineCatalogUpdatedAt: Date? = nil

    private var cachedSongsByAlbumID: [String: [OpenSubsonicSong]] = [:]
    private var cachedSongsByPlaylistID: [String: [OpenSubsonicSong]] = [:]
    private var stemToSongIDManifest: [String: String] = [:]

    private let userDefaults: UserDefaults
    private let cacheDirectory: URL
    private let urlSession: URLSession
    private let ownsURLSession: Bool
    private let redirectGuard = OpenSubsonicRedirectGuardDelegate()
    private let networkClassProvider: (@Sendable () -> OpenSubsonicNetworkClass)?
    private var pathMonitor: NWPathMonitor?
    private var observedNetworkClass: OpenSubsonicNetworkClass = .wifi
    private var prefetchTask: Task<Void, Never>?
    private var prefetchGeneration: UInt64 = 0
    /// Its queue decides which downloaded songs may not be evicted yet.
    private weak var queueOwner: MobilePlaybackController?

    public var activeProfile: MobileOpenSubsonicServerProfile? {
        guard let activeProfileID else { return profiles.first }
        return profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    public init(
        userDefaults: UserDefaults = .standard,
        cacheDirectory: URL? = nil,
        urlSession: URLSession? = nil,
        networkClassProvider: (@Sendable () -> OpenSubsonicNetworkClass)? = nil
    ) {
        self.userDefaults = userDefaults
        if let urlSession {
            self.urlSession = urlSession
            self.ownsURLSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            self.urlSession = URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
            self.ownsURLSession = true
        }
        self.networkClassProvider = networkClassProvider
        self.cacheDirectory = cacheDirectory
            ?? MobileAppGroup.containerURL.appendingPathComponent("OpenSubsonicCache", isDirectory: true)
        loadPersistedProfiles()
        loadOfflineCatalogSnapshot()
        scanOfflineCacheInventory()
    }

    deinit {
        prefetchTask?.cancel()
        pathMonitor?.cancel()
        if ownsURLSession {
            urlSession.invalidateAndCancel()
        }
    }

    // MARK: - Directory Layout (Pinned vs Rolling LRU)

    public func profileCacheDirectory(for profileID: UUID) -> URL {
        cacheDirectory.appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    public var activeServerCacheDirectory: URL {
        guard let id = activeProfile?.id else { return cacheDirectory }
        return profileCacheDirectory(for: id)
    }

    public var pinnedCacheDirectory: URL {
        activeServerCacheDirectory.appendingPathComponent(Self.pinnedFolderName, isDirectory: true)
    }

    public var rollingCacheDirectory: URL {
        activeServerCacheDirectory.appendingPathComponent(Self.rollingFolderName, isDirectory: true)
    }

    public var offlineCatalogSnapshotURL: URL {
        activeServerCacheDirectory.appendingPathComponent(Self.snapshotFilename)
    }

    private var cacheManifestURL: URL {
        activeServerCacheDirectory.appendingPathComponent(Self.manifestFilename)
    }

    public nonisolated static func isLocalNetworkHost(_ host: String?) -> Bool {
        guard let rawHost = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        if rawHost == "localhost" || rawHost == "::1" || rawHost.hasSuffix(".local") {
            return true
        }
        let octets = rawHost.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 && octets.allSatisfy({ (0...255).contains($0) }) {
            if octets[0] == 127 || octets[0] == 10 { return true }
            if octets[0] == 192 && octets[1] == 168 { return true }
            if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
            if octets[0] == 169 && octets[1] == 254 { return true }
        }
        return false
    }

    // MARK: - Profile CRUD & Transcode Profile Settings (Zero Network)

    public func addOrUpdateProfile(
        existingID: UUID? = nil,
        name: String,
        serverURL: String,
        username: String,
        password: String,
        maxOfflineCacheMB: Int = 2048,
        wifiTranscodeProfile: OpenSubsonicTranscodeProfile? = nil,
        cellularTranscodeProfile: OpenSubsonicTranscodeProfile? = nil
    ) throws -> MobileOpenSubsonicServerProfile {
        let trimmedURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, let parsed = URL(string: trimmedURL),
              let scheme = parsed.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              parsed.host != nil else {
            throw OpenSubsonicError.invalidURL(serverURL)
        }
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (parsed.host ?? String(localized: "Music Server"))
            : name.trimmingCharacters(in: .whitespacesAndNewlines)

        let profile: MobileOpenSubsonicServerProfile
        if let existingID, let idx = profiles.firstIndex(where: { $0.id == existingID }) {
            var updated = profiles[idx]
            updated.name = resolvedName
            updated.serverURL = trimmedURL
            updated.username = trimmedUser
            updated.maxOfflineCacheMB = max(128, min(32_768, maxOfflineCacheMB))
            if let wifiTranscodeProfile { updated.wifiTranscodeProfile = wifiTranscodeProfile }
            if let cellularTranscodeProfile { updated.cellularTranscodeProfile = cellularTranscodeProfile }
            profiles[idx] = updated
            profile = updated
        } else {
            let created = MobileOpenSubsonicServerProfile(
                name: resolvedName,
                serverURL: trimmedURL,
                username: trimmedUser,
                maxOfflineCacheMB: maxOfflineCacheMB,
                wifiTranscodeProfile: wifiTranscodeProfile ?? .originalLossless,
                cellularTranscodeProfile: cellularTranscodeProfile ?? .opus192
            )
            profiles.append(created)
            profile = created
        }

        if !password.isEmpty {
            do {
                try KeychainCredentialStore.save(key: profile.keychainPasswordKey, value: password)
            } catch {
                lastError = String(localized: "Could not save server password to Keychain: \(error.localizedDescription)")
                throw error
            }
        }
        activeProfileID = profile.id
        persistProfiles()
        loadOfflineCatalogSnapshot()
        scanOfflineCacheInventory()
        return profile
    }

    public func updateTranscodeProfiles(
        wifi: OpenSubsonicTranscodeProfile,
        cellular: OpenSubsonicTranscodeProfile,
        for profileID: UUID? = nil
    ) {
        guard let targetID = profileID ?? activeProfile?.id,
              let idx = profiles.firstIndex(where: { $0.id == targetID }) else { return }
        profiles[idx].wifiTranscodeProfile = wifi
        profiles[idx].cellularTranscodeProfile = cellular
        persistProfiles()
    }

    public func currentNetworkClass() -> OpenSubsonicNetworkClass {
        if let provider = networkClassProvider {
            return provider()
        }
        ensurePassivePathMonitorStarted()
        return observedNetworkClass
    }

    /// Resolves the active transcode profile for the specified (or current) network class.
    public func effectiveTranscodeProfile(
        for network: OpenSubsonicNetworkClass? = nil,
        profile: MobileOpenSubsonicServerProfile? = nil
    ) -> OpenSubsonicTranscodeProfile {
        let resolvedProfile = profile ?? activeProfile
        let resolvedNetwork = network ?? currentNetworkClass()
        switch resolvedNetwork {
        case .wifi:
            return resolvedProfile?.wifiTranscodeProfile ?? .originalLossless
        case .cellular:
            return resolvedProfile?.cellularTranscodeProfile ?? .opus192
        case .offline:
            return resolvedProfile?.wifiTranscodeProfile ?? .originalLossless
        }
    }

    /// Constructs the OpenSubsonic `stream` URL applying the appropriate Wi-Fi or Cellular transcode profile.
    public func streamURL(
        for song: OpenSubsonicSong,
        network: OpenSubsonicNetworkClass? = nil,
        profile: MobileOpenSubsonicServerProfile? = nil
    ) throws -> URL {
        let client = try makeClient(for: profile)
        let transcode = effectiveTranscodeProfile(for: network, profile: profile)
        guard let url = client.streamURL(
            forSongID: song.id,
            maxBitRateKbps: transcode.maxBitRateKbps,
            format: transcode.subsonicFormat
        ) else {
            throw OpenSubsonicError.invalidURL(client.baseURL.absoluteString)
        }
        return url
    }

    public func deleteProfile(_ id: UUID) {
        cancelPrefetch()
        if let profile = profiles.first(where: { $0.id == id }) {
            KeychainCredentialStore.delete(key: profile.keychainPasswordKey)
        }
        try? FileManager.default.removeItem(at: profileCacheDirectory(for: id))
        profiles.removeAll { $0.id == id }
        if activeProfileID == id {
            activeProfileID = profiles.first?.id
            albums = []
            artists = []
            playlists = []
            searchResult = nil
            serverStatusMessage = nil
            cachedSongsByAlbumID = [:]
            cachedSongsByPlaylistID = [:]
            stemToSongIDManifest = [:]
            pinnedSongIDs = []
            pinnedAlbumIDs = []
            isUsingOfflineCatalogSnapshot = false
            offlineCatalogUpdatedAt = nil
        }
        persistProfiles()
        loadOfflineCatalogSnapshot()
        scanOfflineCacheInventory()
    }

    public func selectProfile(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        cancelPrefetch()
        activeProfileID = id
        albums = []
        artists = []
        playlists = []
        searchResult = nil
        serverStatusMessage = nil
        lastError = nil
        cachedSongsByAlbumID = [:]
        cachedSongsByPlaylistID = [:]
        stemToSongIDManifest = [:]
        pinnedSongIDs = []
        pinnedAlbumIDs = []
        isUsingOfflineCatalogSnapshot = false
        offlineCatalogUpdatedAt = nil
        persistProfiles()
        loadOfflineCatalogSnapshot()
        scanOfflineCacheInventory()
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: - Explicit Opt-In Network Operations & Offline Catalog Fallback

    public func makeClient(for profile: MobileOpenSubsonicServerProfile? = nil) throws -> OpenSubsonicClient {
        guard let target = profile ?? activeProfile else {
            throw OpenSubsonicError.noServer
        }
        let password = KeychainCredentialStore.load(key: target.keychainPasswordKey) ?? ""
        return try OpenSubsonicClient(
            serverURLString: target.serverURL,
            username: target.username,
            password: password,
            session: urlSession
        )
    }

    @discardableResult
    public func testConnection(for profile: MobileOpenSubsonicServerProfile? = nil) async -> Bool {
        isConnecting = true
        lastError = nil
        defer { isConnecting = false }
        do {
            let client = try makeClient(for: profile)
            let pong = try await client.ping()
            let serverLabel = pong.serverType?.isEmpty == false ? pong.serverType! : "OpenSubsonic"
            serverStatusMessage = String(localized: "Connected · \(serverLabel) (API \(pong.version))")
            if let targetID = (profile ?? activeProfile)?.id,
               let idx = profiles.firstIndex(where: { $0.id == targetID }) {
                profiles[idx].lastConnectedAt = Date()
                persistProfiles()
            }
            return true
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't reach this music server."))
            serverStatusMessage = nil
            return false
        }
    }

    public func loadCatalog(albumListType: String = "newest") async {
        guard activeProfile != nil else { return }
        isLoadingCatalog = true
        lastError = nil
        defer { isLoadingCatalog = false }
        do {
            let client = try makeClient()
            async let albumsTask = Self.allAlbums(ofType: albumListType, from: client)
            async let artistsTask = client.getArtists()
            async let playlistsTask = client.getPlaylists()
            let (fetchedAlbums, fetchedArtists, fetchedPlaylists) = try await (albumsTask, artistsTask, playlistsTask)
            self.albums = fetchedAlbums
            self.artists = fetchedArtists
            self.playlists = fetchedPlaylists
            self.isUsingOfflineCatalogSnapshot = false
            saveOfflineCatalogSnapshot()
        } catch {
            loadOfflineCatalogSnapshot()
            if !albums.isEmpty {
                isUsingOfflineCatalogSnapshot = true
                serverStatusMessage = String(localized: "Offline snapshot · showing cached catalog")
            } else {
                lastError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't load catalog from server."))
            }
        }
    }

    /// Servers hand out at most 500 albums per request. Random has no pages: every request is a new draw.
    private static func allAlbums(ofType type: String, from client: OpenSubsonicClient) async throws -> [OpenSubsonicAlbum] {
        guard type != "random" else { return try await client.getAlbumList(type: type, size: 60) }
        let pageSize = 500
        var all: [OpenSubsonicAlbum] = []
        var seen = Set<String>()
        for page in 0..<40 {
            let albums = try await client.getAlbumList(type: type, size: pageSize, offset: page * pageSize)
            all.append(contentsOf: albums.filter { seen.insert($0.id).inserted })
            if albums.count < pageSize { break }
        }
        return all
    }

    public func fetchAlbumDetail(albumID: String) async throws -> (album: OpenSubsonicAlbum, songs: [OpenSubsonicSong]) {
        do {
            let client = try makeClient()
            let detail = try await client.getAlbum(id: albumID)
            cachedSongsByAlbumID[albumID] = detail.songs
            if !albums.contains(where: { $0.id == detail.album.id }) {
                albums.append(detail.album)
            }
            saveOfflineCatalogSnapshot()
            return detail
        } catch {
            if let offlineSongs = cachedSongsByAlbumID[albumID],
               let offlineAlbum = albums.first(where: { $0.id == albumID }) {
                isUsingOfflineCatalogSnapshot = true
                return (offlineAlbum, offlineSongs)
            }
            throw error
        }
    }

    public func fetchPlaylistDetail(playlistID: String) async throws -> (playlist: OpenSubsonicPlaylist, songs: [OpenSubsonicSong]) {
        do {
            let client = try makeClient()
            let detail = try await client.getPlaylist(id: playlistID)
            cachedSongsByPlaylistID[playlistID] = detail.songs
            saveOfflineCatalogSnapshot()
            return detail
        } catch {
            if let offlineSongs = cachedSongsByPlaylistID[playlistID],
               let offlinePlaylist = playlists.first(where: { $0.id == playlistID }) {
                isUsingOfflineCatalogSnapshot = true
                return (offlinePlaylist, offlineSongs)
            }
            throw error
        }
    }

    public func searchServer(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResult = nil
            return
        }
        isLoadingCatalog = true
        lastError = nil
        defer { isLoadingCatalog = false }
        do {
            let client = try makeClient()
            searchResult = try await client.search(query: trimmed, artistCount: 50, albumCount: 200, songCount: 500)
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Search failed on server."))
        }
    }

    public func coverArtURL(forID coverArtID: String?, size: Int = 360) -> URL? {
        guard let coverArtID, !coverArtID.isEmpty, let client = try? makeClient() else { return nil }
        return client.coverArtURL(forID: coverArtID, size: size)
    }

    // MARK: - Offline Catalog Snapshot Persistence (Zero Network)

    public func saveOfflineCatalogSnapshot() {
        guard let profileID = activeProfile?.id else { return }
        let now = Date()
        let snapshot = MobileOpenSubsonicOfflineCatalogSnapshot(
            serverProfileID: profileID,
            savedAt: now,
            albums: albums,
            artists: artists,
            playlists: playlists,
            songsByAlbumID: cachedSongsByAlbumID,
            songsByPlaylistID: cachedSongsByPlaylistID,
            pinnedSongIDs: Array(pinnedSongIDs).sorted(),
            pinnedAlbumIDs: Array(pinnedAlbumIDs).sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: activeServerCacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: offlineCatalogSnapshotURL, options: .atomic)
        offlineCatalogUpdatedAt = now
    }

    public func loadOfflineCatalogSnapshot() {
        guard let profileID = activeProfile?.id else { return }
        let url = offlineCatalogSnapshotURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(MobileOpenSubsonicOfflineCatalogSnapshot.self, from: data),
              snapshot.serverProfileID == profileID else {
            return
        }
        self.albums = snapshot.albums
        self.artists = snapshot.artists
        self.playlists = snapshot.playlists
        self.cachedSongsByAlbumID = snapshot.songsByAlbumID
        self.cachedSongsByPlaylistID = snapshot.songsByPlaylistID
        self.pinnedSongIDs = Set(snapshot.pinnedSongIDs)
        self.pinnedAlbumIDs = Set(snapshot.pinnedAlbumIDs)
        self.offlineCatalogUpdatedAt = snapshot.savedAt
        if !snapshot.albums.isEmpty {
            self.isUsingOfflineCatalogSnapshot = true
        }
    }

    /// Replaces the in-memory catalog and immediately persists the offline JSON snapshot (used for offline testing & sync).
    public func seedOfflineCatalogSnapshot(
        albums: [OpenSubsonicAlbum],
        artists: [OpenSubsonicArtist] = [],
        playlists: [OpenSubsonicPlaylist] = [],
        songsByAlbumID: [String: [OpenSubsonicSong]] = [:]
    ) {
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        for (albumID, songs) in songsByAlbumID {
            self.cachedSongsByAlbumID[albumID] = songs
        }
        saveOfflineCatalogSnapshot()
    }

    public func cachedSongs(forAlbumID albumID: String) -> [OpenSubsonicSong] {
        cachedSongsByAlbumID[albumID] ?? []
    }

    // MARK: - Split Permanent Pinned vs Rolling LRU Offline Cache

    public func cachedFileURL(forSongID songID: String) -> URL? {
        guard let path = cachedSongPathsByID[songID], FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    public func isSongCachedOffline(_ songID: String) -> Bool {
        cachedFileURL(forSongID: songID) != nil
    }

    public func isSongPinned(_ songID: String) -> Bool {
        pinnedSongIDs.contains(songID)
    }

    public func isAlbumPinned(_ albumID: String) -> Bool {
        pinnedAlbumIDs.contains(albumID)
    }

    /// Downloads an OpenSubsonic song into either the Permanent Pinned Cache (`pinned: true`)
    /// or the Rolling LRU Cache (`pinned: false`), applying the active Wi-Fi or Cellular transcode profile.
    @discardableResult
    public func downloadSongForOffline(
        _ song: OpenSubsonicSong,
        pinned: Bool = false,
        network: OpenSubsonicNetworkClass? = nil
    ) async throws -> Track {
        let shouldPin = pinned || pinnedSongIDs.contains(song.id)
        if let existing = cachedFileURL(forSongID: song.id) {
            if shouldPin {
                let promoted = promoteFileToPinnedIfNeeded(existingURL: existing, songID: song.id)
                pinnedSongIDs.insert(song.id)
                saveOfflineCatalogSnapshot()
                scanOfflineCacheInventory()
                return makeTrack(from: song, localURL: promoted)
            }
            // Touch modification date on rolling cache hit for accurate LRU eviction order
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: existing.path)
            return makeTrack(from: song, localURL: existing)
        }

        downloadingSongIDs.insert(song.id)
        defer { downloadingSongIDs.remove(song.id) }

        let transcode = effectiveTranscodeProfile(for: network)
        let targetDir = shouldPin ? pinnedCacheDirectory : rollingCacheDirectory
        let url = try streamURL(for: song, network: network)
        let savedURL = try await downloadAudioStream(
            from: url,
            song: song,
            transcode: transcode,
            toDirectory: targetDir
        )

        if shouldPin {
            pinnedSongIDs.insert(song.id)
            saveOfflineCatalogSnapshot()
        } else {
            enforceOfflineCacheBudget(keeping: savedURL)
        }
        scanOfflineCacheInventory()
        return makeTrack(from: song, localURL: savedURL)
    }

    /// Explicitly pins a song into the Permanent Pinned Cache so LRU budget eviction will never remove it.
    @discardableResult
    public func pinSong(_ song: OpenSubsonicSong) async throws -> Track {
        try await downloadSongForOffline(song, pinned: true)
    }

    /// Marks an album and all of its songs as permanently pinned offline.
    public func pinAlbum(_ album: OpenSubsonicAlbum, songs: [OpenSubsonicSong]) async throws {
        pinnedAlbumIDs.insert(album.id)
        cachedSongsByAlbumID[album.id] = songs
        if !albums.contains(where: { $0.id == album.id }) {
            albums.append(album)
        }
        for song in songs {
            _ = try await downloadSongForOffline(song, pinned: true)
        }
        saveOfflineCatalogSnapshot()
    }

    /// Removes a song from the Permanent Pinned Cache (optionally deleting its file or demoting to Rolling LRU).
    public func unpinSong(_ songID: String, removeFile: Bool = false) {
        pinnedSongIDs.remove(songID)
        let fm = FileManager.default
        if let existing = cachedFileURL(forSongID: songID),
           existing.path.hasPrefix(pinnedCacheDirectory.path) {
            if removeFile {
                try? fm.removeItem(at: existing)
            } else {
                try? fm.createDirectory(at: rollingCacheDirectory, withIntermediateDirectories: true)
                let dest = rollingCacheDirectory.appendingPathComponent(existing.lastPathComponent)
                try? fm.removeItem(at: dest)
                try? fm.moveItem(at: existing, to: dest)
            }
        }
        saveOfflineCatalogSnapshot()
        enforceOfflineCacheBudget()
        scanOfflineCacheInventory()
    }

    public func unpinAlbum(_ albumID: String, removeFiles: Bool = false) {
        pinnedAlbumIDs.remove(albumID)
        let songs = cachedSongsByAlbumID[albumID] ?? []
        for song in songs {
            unpinSong(song.id, removeFile: removeFiles)
        }
        saveOfflineCatalogSnapshot()
    }

    /// Downloads/resolves an album or song list and starts playback seamlessly via `MobilePlaybackController`.
    public func playSongs(
        _ songs: [OpenSubsonicSong],
        startingAt index: Int = 0,
        via playback: MobilePlaybackController
    ) async {
        guard songs.indices.contains(index) else { return }
        cancelPrefetch()
        queueOwner = playback
        let generation = prefetchGeneration
        let targetProfileID = activeProfile?.id
        lastError = nil
        do {
            let firstTrack = try await downloadSongForOffline(songs[index])
            guard prefetchGeneration == generation, activeProfile?.id == targetProfileID else { return }
            await playback.play(tracks: [firstTrack], startingAt: 0)

            // Prefetch remaining songs sequentially in background so multi-track albums stay gapless & low-CPU.
            let remaining = Array(songs.dropFirst(index + 1))
            let firstTrackID = firstTrack.id
            if !remaining.isEmpty {
                prefetchTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Other music started by the user takes the first song out of the queue.
                    @MainActor func stillWanted() -> Bool {
                        !Task.isCancelled && self.prefetchGeneration == generation && self.activeProfile?.id == targetProfileID
                            && playback.queue.contains { $0.id == firstTrackID }
                    }
                    for song in remaining {
                        // Twelve songs ahead of the one playing are enough, so a long playlist isn't downloaded at once.
                        while stillWanted(), playback.queue.count - playback.currentQueueIndex > 12 {
                            try? await Task.sleep(for: .seconds(5))
                        }
                        guard stillWanted() else { break }
                        if let track = try? await self.downloadSongForOffline(song) {
                            guard stillWanted() else { break }
                            playback.enqueueLast([track])
                        }
                    }
                    if self.prefetchGeneration == generation {
                        self.prefetchTask = nil
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if prefetchGeneration == generation {
                lastError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Couldn't stream song from server."))
            }
        }
    }

    private func cancelPrefetch() {
        prefetchGeneration &+= 1
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    /// Clears rolling LRU cache for the active profile while preserving permanent pinned songs unless `includePinned` is true.
    public func clearOfflineCache(includePinned: Bool = true) {
        cancelPrefetch()
        let fm = FileManager.default
        if includePinned {
            if let profileID = activeProfile?.id {
                try? fm.removeItem(at: profileCacheDirectory(for: profileID))
            } else {
                try? fm.removeItem(at: activeServerCacheDirectory)
            }
            cachedSongPathsByID.removeAll()
            stemToSongIDManifest.removeAll()
            pinnedSongIDs.removeAll()
            pinnedAlbumIDs.removeAll()
            offlineCacheBytes = 0
            pinnedCacheBytes = 0
            rollingCacheBytes = 0
            isUsingOfflineCatalogSnapshot = false
            offlineCatalogUpdatedAt = nil
        } else {
            try? fm.removeItem(at: rollingCacheDirectory)
            scanOfflineCacheInventory()
        }
    }

    /// Scans both Permanent Pinned (`Pinned/`) and Rolling LRU (`Rolling/` + legacy flat) directories.
    public func scanOfflineCacheInventory() {
        loadCacheManifest()
        let fm = FileManager.default
        var map: [String: String] = [:]
        var rollingTotal: Int64 = 0
        var pinnedTotal: Int64 = 0
        var discoveredPinnedIDs = pinnedSongIDs
        var liveStems = Set<String>()

        // 1. Scan rolling directory and legacy root audio files
        let rollingDirs = [activeServerCacheDirectory, rollingCacheDirectory]
        for dir in rollingDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in items {
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard vals?.isRegularFile == true else { continue }
                let lowerName = url.lastPathComponent.lowercased()
                if lowerName == Self.snapshotFilename
                    || lowerName == Self.manifestFilename
                    || lowerName.hasSuffix(".skpart") { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                let songID = stemToSongIDManifest[stem] ?? stem
                liveStems.insert(stem)
                map[songID] = url.path
                rollingTotal += Int64(vals?.fileSize ?? 0)
            }
        }

        // 2. Scan permanent pinned directory (overrides rolling entry if both exist)
        if let pinnedItems = try? fm.contentsOfDirectory(
            at: pinnedCacheDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in pinnedItems {
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard vals?.isRegularFile == true else { continue }
                let lowerName = url.lastPathComponent.lowercased()
                if lowerName == Self.manifestFilename || lowerName.hasSuffix(".skpart") { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                let songID = stemToSongIDManifest[stem] ?? stem
                liveStems.insert(stem)
                map[songID] = url.path
                discoveredPinnedIDs.insert(songID)
                pinnedTotal += Int64(vals?.fileSize ?? 0)
            }
        }

        let prunedManifest = stemToSongIDManifest.filter { liveStems.contains($0.key) }
        if prunedManifest.count != stemToSongIDManifest.count {
            stemToSongIDManifest = prunedManifest
            saveCacheManifest()
        }

        pinnedSongIDs = discoveredPinnedIDs
        cachedSongPathsByID = map
        pinnedCacheBytes = pinnedTotal
        rollingCacheBytes = rollingTotal
        offlineCacheBytes = pinnedTotal + rollingTotal
    }

    /// Enforces `maxOfflineCacheMB` ONLY against Rolling LRU cache files.
    /// Permanent Pinned files under `Pinned/` (and `catalog-snapshot.json`) are strictly protected from LRU eviction.
    /// Songs still to come in the play queue stay too, and so does `savedURL`, which is about to join it.
    public func enforceOfflineCacheBudget(maxBytesOverride: Int64? = nil, keeping savedURL: URL? = nil) {
        loadCacheManifest()
        func stem(ofPath path: String) -> String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
        var neededStems = Set((queueOwner.map { $0.queue.dropFirst(max(0, $0.currentQueueIndex)) } ?? []).map { stem(ofPath: $0.filePath) })
        if let savedURL { neededStems.insert(stem(ofPath: savedURL.path)) }
        let budgetMB = activeProfile?.maxOfflineCacheMB ?? 2048
        let maxBytes = maxBytesOverride ?? (Int64(budgetMB) * 1_048_576)
        let fm = FileManager.default

        var rollingEntries: [(url: URL, stem: String, size: Int64, date: Date)] = []
        var rollingTotal: Int64 = 0

        let rollingDirs = [rollingCacheDirectory, activeServerCacheDirectory]
        for dir in rollingDirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in items {
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard vals?.isRegularFile == true else { continue }
                let lowerName = url.lastPathComponent.lowercased()
                if lowerName == Self.snapshotFilename
                    || lowerName == Self.manifestFilename
                    || lowerName.hasSuffix(".skpart") { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                let songID = stemToSongIDManifest[stem] ?? stem
                // Extra guard: never evict any song marked pinned even if still at legacy path
                if pinnedSongIDs.contains(songID) || neededStems.contains(stem) { continue }
                let size = Int64(vals?.fileSize ?? 0)
                let date = vals?.contentModificationDate ?? .distantPast
                rollingEntries.append((url, stem, size, date))
                rollingTotal += size
            }
        }

        guard rollingTotal > maxBytes else { return }
        rollingEntries.sort { $0.date < $1.date }
        for entry in rollingEntries where rollingTotal > maxBytes {
            try? fm.removeItem(at: entry.url)
            stemToSongIDManifest.removeValue(forKey: entry.stem)
            rollingTotal -= entry.size
        }
        saveCacheManifest()
        scanOfflineCacheInventory()
    }

    // MARK: - Helpers

    private static func cacheStem(forSongID songID: String) -> String {
        let digest = SHA256.hash(data: Data(songID.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func loadCacheManifest() {
        let url = cacheManifestURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        for (stem, songID) in decoded where stemToSongIDManifest[stem] == nil {
            stemToSongIDManifest[stem] = songID
        }
    }

    private func saveCacheManifest() {
        guard activeProfile != nil else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: activeServerCacheDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(stemToSongIDManifest) {
            try? data.write(to: cacheManifestURL, options: .atomic)
        }
    }

    private func downloadAudioStream(
        from url: URL,
        song: OpenSubsonicSong,
        transcode: OpenSubsonicTranscodeProfile,
        toDirectory directory: URL
    ) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = transcode.fileExtensionOverride ?? ((song.suffix?.isEmpty == false) ? song.suffix! : "flac")
        let stem = Self.cacheStem(forSongID: song.id)
        let targetURL = directory.appendingPathComponent("\(stem).\(ext)")
        let partURL = directory.appendingPathComponent("\(stem).\(ext).skpart")

        let (tempURL, response) = try await urlSession.download(from: url, delegate: redirectGuard)
        defer { try? fm.removeItem(at: tempURL) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw OpenSubsonicError.httpStatus(http.statusCode)
        }
        // A Subsonic server reports a failed `stream` with HTTP 200 and a JSON or XML error instead of audio.
        if let mime = response.mimeType?.lowercased(), mime.contains("json") || mime.contains("xml") || mime.hasPrefix("text/") {
            let body = (try? Data(contentsOf: tempURL)) ?? Data()
            let envelope = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["subsonic-response"] as? [String: Any]
            let failure = envelope?["error"] as? [String: Any]
            throw OpenSubsonicError.serverError(
                code: failure?["code"] as? Int ?? 0,
                message: failure?["message"] as? String ?? String(localized: "The server didn’t send this song.")
            )
        }
        if fm.fileExists(atPath: partURL.path) {
            try? fm.removeItem(at: partURL)
        }
        try fm.moveItem(at: tempURL, to: partURL)
        if fm.fileExists(atPath: targetURL.path) {
            try fm.removeItem(at: targetURL)
        }
        try fm.moveItem(at: partURL, to: targetURL)
        stemToSongIDManifest[stem] = song.id
        saveCacheManifest()
        return targetURL
    }

    private func promoteFileToPinnedIfNeeded(existingURL: URL, songID: String) -> URL {
        if existingURL.path.hasPrefix(pinnedCacheDirectory.path) {
            return existingURL
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: pinnedCacheDirectory, withIntermediateDirectories: true)
        let dest = pinnedCacheDirectory.appendingPathComponent(existingURL.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        if (try? fm.moveItem(at: existingURL, to: dest)) != nil {
            cachedSongPathsByID[songID] = dest.path
            return dest
        }
        return existingURL
    }

    private nonisolated static func networkClass(for path: NWPath) -> OpenSubsonicNetworkClass {
        if path.status != .satisfied {
            return .offline
        } else if path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet) {
            return .cellular
        } else {
            return .wifi
        }
    }

    private func ensurePassivePathMonitorStarted() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        let initialPath = monitor.currentPath
        if initialPath.status == .satisfied || !initialPath.availableInterfaces.isEmpty {
            observedNetworkClass = Self.networkClass(for: initialPath)
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let next = Self.networkClass(for: path)
            Task { @MainActor [weak self] in
                self?.observedNetworkClass = next
            }
        }
        monitor.start(queue: DispatchQueue(label: "audio.sonokeep.mobile.opensubsonic.path", qos: .utility))
        let startedPath = monitor.currentPath
        if startedPath.status == .satisfied || !startedPath.availableInterfaces.isEmpty {
            observedNetworkClass = Self.networkClass(for: startedPath)
        }
        pathMonitor = monitor
    }

    public func makeTrack(from song: OpenSubsonicSong, localURL: URL) -> Track {
        let ext = localURL.pathExtension.isEmpty ? (song.suffix ?? "flac") : localURL.pathExtension
        let format = AudioFormat.from(fileExtension: ext)
        let sr = song.samplingRate ?? 44_100
        let bits = song.bitDepth ?? (format.isLossless ? 16 : 0)
        return Track(
            id: Self.deterministicTrackUUID(forSongID: song.id, serverID: activeProfile?.id),
            sourceID: activeProfile?.id ?? UUID(),
            filePath: localURL.path,
            fileSize: song.size ?? 0,
            format: format,
            codecName: format.displayName,
            sampleRate: sr,
            bitDepth: bits,
            channels: 2,
            bitrateKbps: song.bitRate ?? 0,
            durationSeconds: Double(song.duration),
            isLossless: format.isLossless,
            isHiRes: format.isLossless && (sr > 48_000 || bits > 16),
            title: song.title,
            artists: song.artist.isEmpty ? [] : [song.artist],
            album: song.album,
            albumArtists: song.artist.isEmpty ? [] : [song.artist],
            genres: (song.genre?.isEmpty == false) ? [song.genre!] : [],
            trackNumber: song.track,
            discNumber: song.discNumber,
            year: song.year,
            rating: (song.userRating ?? 0) * 20,
            playCount: song.playCount ?? 0,
            isLoved: song.starred != nil
        )
    }

    private static func deterministicTrackUUID(forSongID songID: String, serverID: UUID?) -> UUID {
        let seed = "\(serverID?.uuidString ?? "subsonic"):\(songID)"
        var bytes = [UInt8](repeating: 0, count: 16)
        var hash: UInt64 = 14695981039346656037
        for b in seed.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        var hash2: UInt64 = 0x9E3779B97F4A7C15 ^ hash
        for b in seed.utf8.reversed() {
            hash2 ^= UInt64(b)
            hash2 &*= 1099511628211
        }
        withUnsafeBytes(of: hash.bigEndian) { src in
            for i in 0..<8 { bytes[i] = src[i] }
        }
        withUnsafeBytes(of: hash2.bigEndian) { src in
            for i in 0..<8 { bytes[8 + i] = src[i] }
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private func loadPersistedProfiles() {
        if let data = userDefaults.data(forKey: DefaultsKey.profiles),
           let decoded = try? JSONDecoder().decode([MobileOpenSubsonicServerProfile].self, from: data) {
            profiles = decoded
        }
        if let raw = userDefaults.string(forKey: DefaultsKey.activeProfileID),
           let id = UUID(uuidString: raw),
           profiles.contains(where: { $0.id == id }) {
            activeProfileID = id
        } else {
            activeProfileID = profiles.first?.id
        }
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            userDefaults.set(data, forKey: DefaultsKey.profiles)
        }
        userDefaults.set(activeProfileID?.uuidString, forKey: DefaultsKey.activeProfileID)
    }
}

/// Prevents cross-host credential leakage and HTTPS->HTTP downgrades during redirects.
private final class OpenSubsonicRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let originalURL = task.originalRequest?.url,
              let targetURL = request.url else {
            completionHandler(nil)
            return
        }
        let originalScheme = originalURL.scheme?.lowercased()
        let targetScheme = targetURL.scheme?.lowercased()
        let sameHost = originalURL.host?.lowercased() == targetURL.host?.lowercased()
        let schemeAllowed = (originalScheme == "https")
            ? (targetScheme == "https")
            : (targetScheme == "http" || targetScheme == "https")
        completionHandler((sameHost && schemeAllowed) ? request : nil)
    }
}

private struct MobileOpenSubsonicStoreKey: EnvironmentKey {
    static let defaultValue: MobileOpenSubsonicStore? = nil
}

private struct MobilePlaybackControllerEnvKey: EnvironmentKey {
    static let defaultValue: MobilePlaybackController? = nil
}

public extension EnvironmentValues {
    var mobileOpenSubsonicStore: MobileOpenSubsonicStore? {
        get { self[MobileOpenSubsonicStoreKey.self] }
        set { self[MobileOpenSubsonicStoreKey.self] = newValue }
    }

    var mobilePlaybackController: MobilePlaybackController? {
        get { self[MobilePlaybackControllerEnvKey.self] }
        set { self[MobilePlaybackControllerEnvKey.self] = newValue }
    }
}

import Combine
import CryptoKit
import Foundation
import Network
import SwiftUI
import UIKit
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

/// A song from a music server as the saved queue keeps it: which server and which song, never how to sign in there.
/// The address it is fetched from is made anew from the account when it is needed.
public struct MobileSavedServerSong: Codable, Sendable, Equatable {
    public let serverID: UUID
    /// The name of its file on this device. The folder can be another one after a restart.
    public let fileName: String
    public let song: OpenSubsonicSong
}

/// "Download All" for one album or playlist. It goes on when its page is closed.
public struct MobileServerListDownload: Equatable, Sendable {
    public let songIDs: [String]
    public internal(set) var done: Int
    public let total: Int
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
    internal nonisolated static let downloadStorageReserveBytes: Int64 = 64 * 1024 * 1024 // 64 MiB
    private static let maxErrorBodyInspectionBytes = 65_536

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
    /// True once something was asked of the selected server. Covers are only fetched from then on.
    @Published public private(set) var isServerInUse: Bool = false
    /// Albums received so far while a catalog is loading.
    @Published public private(set) var loadedAlbumCount = 0
    @Published public private(set) var listDownload: MobileServerListDownload?
    /// Why the last "Download All" ended early or left songs out, and the songs it was about.
    @Published public private(set) var listDownloadFailure: (songIDs: [String], message: String)?
    /// Songs whose own download button was tapped. Each of them can be stopped.
    @Published public private(set) var stoppableSongIDs: Set<String> = []

    private var cachedSongsByAlbumID: [String: [OpenSubsonicSong]] = [:]
    private var cachedSongsByPlaylistID: [String: [OpenSubsonicSong]] = [:]
    private var stemToSongIDManifest: [String: String] = [:]
    /// What the servers said about the songs made here. The queue is saved with it, and a file that is gone is fetched again.
    private var songsByTrackID: [UUID: OpenSubsonicSong] = [:]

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
    /// The songs of the album from the server that is playing, as far as they are in the queue, and the last one of them.
    private var arrivedIDs: Set<UUID> = []
    private var lastArrivedID: UUID?
    /// The songs of that album that are not in the queue yet.
    private var songsToCome: [OpenSubsonicSong] = []
    /// How long the next song of an album waits after the connection was lost. It doubles up to a minute.
    var prefetchRetryPause: Duration = .seconds(5)
    /// How long it waits before it looks again whether the queue needs another song.
    var prefetchCheckPause: Duration = .seconds(5)
    /// How long a song that is here in a smaller quality waits for a sign of the server.
    var serverPatience: Duration = .seconds(3)
    /// Its queue decides which downloaded songs may not be evicted yet.
    /// The player whose queue holds songs from here. It has to hear when one of their files moves.
    weak var queueOwner: MobilePlaybackController?
    /// Connecting, loading the catalog or searching. It goes on when its page is closed, so Stop has to find it again.
    private var catalogRequest: Task<Void, Never>?
    private var snapshotSaveTask: Task<Void, Never>?
    private var snapshotWrites: Task<Void, Never>?
    private var listDownloadTask: Task<Void, Never>?
    private var songDownloadTasks: [String: Task<Void, Never>] = [:]
    private var activeDownloadCounts: [String: Int] = [:]
    internal var availableBytesProviderForTesting: (@Sendable (URL) -> Int64?)?
    /// Goes up each time the app is left, so a broken connection can be told from a server that does not answer.
    private var timesLeft = 0
    private var leavingObserver: AnyCancellable?
    private var isSavedCatalogLoaded = false
    /// The folders were listed once, so that a new song only has to be added to the list.
    private var hasInventory = false
    private var missingCoverKeys: Set<String> = []

    public var activeProfile: MobileOpenSubsonicServerProfile? {
        guard let activeProfileID else { return profiles.first }
        return profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    public init(
        userDefaults: UserDefaults = .standard,
        cacheDirectory: URL? = nil,
        urlSession: URLSession? = nil,
        networkClassProvider: (@Sendable () -> OpenSubsonicNetworkClass)? = nil,
        loadsSavedCatalog: Bool = true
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
            // A long song in the original quality takes more than a few minutes on a slow connection.
            config.timeoutIntervalForResource = 3_600
            self.urlSession = URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
            self.ownsURLSession = true
        }
        self.networkClassProvider = networkClassProvider
        self.cacheDirectory = cacheDirectory
            ?? MobileAppGroup.containerURL.appendingPathComponent("OpenSubsonicCache", isDirectory: true)
        leavingObserver = NotificationCenter.default
            .publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.timesLeft += 1 }
        loadPersistedProfiles()
        if loadsSavedCatalog { loadSavedCatalogIfNeeded() }
    }

    /// Reads the saved catalog and the list of downloads. The app leaves this until the server screen opens,
    /// because the catalog of a big server takes a while to read.
    public func loadSavedCatalogIfNeeded() {
        guard !isSavedCatalogLoaded else { return }
        isSavedCatalogLoaded = true
        loadOfflineCatalogSnapshot()
        scanOfflineCacheInventory()
    }

    /// The same for the server screen: a big catalog is read away from the main thread.
    func loadSavedCatalog() async {
        // iOS tells the kind of connection a moment after it was asked. Asked only with the first song, that one came in the
        // Wi-Fi quality over mobile data.
        _ = currentNetworkClass()
        guard !isSavedCatalogLoaded else { return }
        isSavedCatalogLoaded = true
        guard let profileID = activeProfile?.id else { return }
        let url = offlineCatalogSnapshotURL
        let snapshot = await Task.detached(priority: .userInitiated) {
            Self.readSnapshot(at: url, profileID: profileID)
        }.value
        guard activeProfile?.id == profileID else { return }
        if let snapshot, albums.isEmpty { apply(snapshot) }
        scanOfflineCacheInventory()
    }

    deinit {
        listDownloadTask?.cancel()
        for task in songDownloadTasks.values { task.cancel() }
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
        // Names without a dot, such as "nas", only exist on the own network.
        if rawHost == "::1" || rawHost.hasSuffix(".local") || (!rawHost.contains(".") && !rawHost.contains(":")) {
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

        let previousID = activeProfile?.id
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
                // Trying again must not leave the same server in the list twice.
                if existingID == nil { profiles.removeAll { $0.id == profile.id } }
                lastError = String(localized: "Could not save server password to Keychain: \(error.plainText)")
                throw error
            }
        }
        if let previousID, previousID != profile.id {
            activeProfileID = previousID
            leaveActiveServer()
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
        if id == activeProfile?.id {
            stopAllDownloads()
            snapshotSaveTask?.cancel()
            snapshotSaveTask = nil
            snapshotWrites?.cancel()
            isServerInUse = false
        }
        if let profile = profiles.first(where: { $0.id == id }) {
            KeychainCredentialStore.delete(key: profile.keychainPasswordKey)
        }
        try? FileManager.default.removeItem(at: profileCacheDirectory(for: id))
        profiles.removeAll { $0.id == id }
        if activeProfileID == id {
            activeProfileID = profiles.first?.id
            lastError = nil
            listDownloadFailure = nil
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
        if id != activeProfile?.id { stopAllDownloads() }
        // Saving a new name or more space for a server does not end the album that plays from it.
        let rest = id == activeProfile?.id ? songsToCome : []
        leaveActiveServer(stoppingDownloads: false)
        activeProfileID = id
        if let queueOwner { fetchAhead(rest, via: queueOwner) }
        persistProfiles()
        scanOfflineCacheInventory()
        isSavedCatalogLoaded = false
        Task { await loadSavedCatalog() }
    }

    /// Ends what still runs for the server in use and forgets its catalog in memory, before another one takes its place.
    /// A download that went on would ask the next server for songs of this one.
    private func leaveActiveServer(stoppingDownloads: Bool = true) {
        cancelPrefetch()
        if stoppingDownloads { stopAllDownloads() }
        if snapshotSaveTask != nil { saveSnapshotInBackground() }
        isServerInUse = false
        albums = []
        artists = []
        playlists = []
        searchResult = nil
        serverStatusMessage = nil
        lastError = nil
        listDownloadFailure = nil
        cachedSongsByAlbumID = [:]
        cachedSongsByPlaylistID = [:]
        stemToSongIDManifest = [:]
        pinnedSongIDs = []
        pinnedAlbumIDs = []
        isUsingOfflineCatalogSnapshot = false
        offlineCatalogUpdatedAt = nil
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

    func startCatalogRequest(_ work: @escaping @MainActor () async -> Void) {
        catalogRequest = Task { await work() }
    }

    func stopCatalogRequest() {
        catalogRequest?.cancel()
    }

    @discardableResult
    public func testConnection(for profile: MobileOpenSubsonicServerProfile? = nil) async -> Bool {
        let selectedID = activeProfile?.id
        isConnecting = true
        lastError = nil
        defer { isConnecting = false }
        do {
            let client = try makeClient(for: profile)
            let pong = try await client.ping()
            // Another window may have selected another server meanwhile. The answer is not about that one.
            guard activeProfile?.id == selectedID else { return false }
            if (profile ?? activeProfile)?.id == activeProfile?.id { isServerInUse = true }
            let serverLabel = pong.serverType?.isEmpty == false ? pong.serverType! : "OpenSubsonic"
            serverStatusMessage = String(localized: "Connected · \(serverLabel) (API \(pong.version))")
            if let targetID = (profile ?? activeProfile)?.id,
               let idx = profiles.firstIndex(where: { $0.id == targetID }) {
                profiles[idx].lastConnectedAt = Date()
                persistProfiles()
            }
            return true
        } catch {
            guard activeProfile?.id == selectedID, !Task.isCancelled else { return false }
            lastError = Self.plainMessage(error, fallback: String(localized: "Couldn't reach this music server."))
            serverStatusMessage = nil
            return false
        }
    }

    public func loadCatalog(albumListType: String = "newest") async {
        guard let profileID = activeProfile?.id else { return }
        isLoadingCatalog = true
        loadedAlbumCount = 0
        lastError = nil
        defer {
            isLoadingCatalog = false
            loadedAlbumCount = 0
        }
        do {
            let client = try makeClient()
            async let albumsTask = Self.allAlbums(ofType: albumListType, from: client) { [weak self] count in
                await self?.noteLoadedAlbums(count)
            }
            async let artistsTask = client.getArtists()
            async let playlistsTask = client.getPlaylists()
            let (fetchedAlbums, fetchedArtists, fetchedPlaylists) = try await (albumsTask, artistsTask, playlistsTask)
            // Another server may have been selected meanwhile. Its catalog must not be mixed with this one.
            guard activeProfile?.id == profileID else { return }
            missingCoverKeys = []
            self.albums = fetchedAlbums
            self.artists = fetchedArtists
            self.playlists = fetchedPlaylists
            self.isUsingOfflineCatalogSnapshot = false
            saveSnapshotInBackground()
        } catch {
            guard activeProfile?.id == profileID, !Task.isCancelled else { return }
            if albums.isEmpty { loadOfflineCatalogSnapshot() }
            if !albums.isEmpty, error is URLError {
                isUsingOfflineCatalogSnapshot = true
                serverStatusMessage = String(localized: "Offline · showing the saved catalog")
            } else {
                lastError = Self.plainMessage(error, fallback: String(localized: "Couldn't load catalog from server."))
            }
        }
    }

    private func noteLoadedAlbums(_ count: Int) {
        if isLoadingCatalog { loadedAlbumCount = count }
    }

    /// iOS says "offline" when Local Network was refused, just as it does without Wi-Fi.
    nonisolated static var localNetworkMessage: String {
        String(localized: "Nothing on your network can be reached. Check that Wi-Fi is on and that Local Network is turned on for SonoKeep in the Settings app.")
    }

    /// What went wrong with a music server and what to do about it.
    nonisolated static func plainMessage(_ error: any Error, fallback: String) -> String {
        let wrongSignIn = String(localized: "The server didn’t accept the user name or password. Check them under Edit.")
        let notAMusicServer = String(localized: "There is no music server at this address. Check the address and the port.")
        switch error {
        case OpenSubsonicError.serverError(let code, let message):
            if [40, 41, 42, 43, 44].contains(code) { return wrongSignIn }
            return message.isEmpty ? fallback : message
        case OpenSubsonicError.httpStatus(let status):
            switch status {
            case 401, 403: return wrongSignIn
            case 500...: return String(localized: "The service has a problem right now. Try again later.")
            default: return notAMusicServer
            }
        case OpenSubsonicError.decodingFailed:
            return notAMusicServer
        case let error as CocoaError where error.code == .propertyListReadCorrupt:
            // Something else, such as a web page, answered instead of the music server.
            return notAMusicServer
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet where isLocalNetworkHost(error.failingURL?.host):
                return localNetworkMessage
            case .timedOut:
                return String(localized: "The server took too long to answer. Try again.")
            case .appTransportSecurityRequiresSecureConnection:
                return String(localized: "iOS allows unencrypted addresses only on your own network. Use an address that begins with https.")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet, .networkConnectionLost:
                return String(localized: "This server can’t be reached. Check the address, that the server is on, and your network.")
            default:
                break
            }
        default:
            break
        }
        return UserFacingErrorFormatter.format(error, fallback: fallback)
    }

    /// Servers hand out at most 500 albums per request. Random has no pages: every request is a new draw.
    nonisolated private static func allAlbums(
        ofType type: String, from client: OpenSubsonicClient, onPage: @escaping @Sendable (Int) async -> Void
    ) async throws -> [OpenSubsonicAlbum] {
        guard type != "random" else { return try await client.getAlbumList(type: type, size: 60) }
        let pageSize = 500
        var all: [OpenSubsonicAlbum] = []
        var seen = Set<String>()
        for page in 0..<40 {
            let albums = try await client.getAlbumList(type: type, size: pageSize, offset: page * pageSize)
            all.append(contentsOf: albums.filter { seen.insert($0.id).inserted })
            await onPage(all.count)
            if albums.count < pageSize { break }
        }
        return all
    }

    public func fetchAlbumDetail(albumID: String) async throws -> (album: OpenSubsonicAlbum, songs: [OpenSubsonicSong]) {
        let profileID = activeProfile?.id
        do {
            let client = try makeClient()
            isServerInUse = true
            let detail = try await client.getAlbum(id: albumID)
            guard activeProfile?.id == profileID else { return detail }
            cachedSongsByAlbumID[albumID] = detail.songs
            scheduleSnapshotSave()
            return detail
        } catch {
            // After Stop, or when another server was selected meanwhile, nothing is wrong with this one.
            guard activeProfile?.id == profileID, !Task.isCancelled else { throw error }
            if let offlineSongs = cachedSongsByAlbumID[albumID],
               let offlineAlbum = albums.first(where: { $0.id == albumID }) {
                isUsingOfflineCatalogSnapshot = true
                return (offlineAlbum, offlineSongs)
            }
            throw error
        }
    }

    public func fetchPlaylistDetail(playlistID: String) async throws -> (playlist: OpenSubsonicPlaylist, songs: [OpenSubsonicSong]) {
        let profileID = activeProfile?.id
        do {
            let client = try makeClient()
            isServerInUse = true
            let detail = try await client.getPlaylist(id: playlistID)
            guard activeProfile?.id == profileID else { return detail }
            cachedSongsByPlaylistID[playlistID] = detail.songs
            scheduleSnapshotSave()
            return detail
        } catch {
            guard activeProfile?.id == profileID, !Task.isCancelled else { throw error }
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
        let profileID = activeProfile?.id
        isLoadingCatalog = true
        lastError = nil
        defer { isLoadingCatalog = false }
        do {
            let client = try makeClient()
            isServerInUse = true
            let found = try await client.search(query: trimmed, artistCount: 50, albumCount: 200, songCount: 500)
            guard activeProfile?.id == profileID else { return }
            searchResult = found
        } catch {
            guard activeProfile?.id == profileID, !Task.isCancelled else { return }
            lastError = Self.plainMessage(error, fallback: String(localized: "Search failed on server."))
        }
    }

    public func coverArtURL(forID coverArtID: String?, size: Int = 360) -> URL? {
        guard let coverArtID, !coverArtID.isEmpty, let client = try? makeClient() else { return nil }
        return client.coverArtURL(forID: coverArtID, size: size)
    }

    /// The name a server's cover is kept under in the app's artwork store, so songs from the server show it everywhere.
    func coverKey(forID coverArtID: String?, serverID: UUID? = nil) -> String? {
        guard let coverArtID, !coverArtID.isEmpty, let profileID = serverID ?? activeProfile?.id else { return nil }
        return "server_" + Self.cacheStem(forSongID: profileID.uuidString + "|" + coverArtID)
    }

    /// Asks the server for a cover once and keeps it, also for listening offline. Returns the key it is stored under.
    @discardableResult
    func fetchCover(forID coverArtID: String?) async -> String? {
        guard let key = coverKey(forID: coverArtID) else { return nil }
        let artwork = MobileArtworkCache.shared
        if FileManager.default.fileExists(atPath: artwork.originalDiskURL(forHash: key).path) { return key }
        guard isServerInUse, !missingCoverKeys.contains(key), let url = coverArtURL(forID: coverArtID, size: 600) else { return nil }
        guard let (data, response) = try? await urlSession.data(from: url, delegate: redirectGuard) else { return nil }
        guard (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? true,
              await Task.detached(priority: .utility, operation: { artwork.storeArtworkData(data, hash: key) != nil }).value else {
            missingCoverKeys.insert(key)
            return nil
        }
        return key
    }

    // MARK: - Offline Catalog Snapshot Persistence (Zero Network)

    /// Opening one album after another writes the catalog once, a moment later.
    private func scheduleSnapshotSave() {
        guard snapshotSaveTask == nil else { return }
        snapshotSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.saveSnapshotInBackground()
        }
    }

    /// The catalog of a big server takes a while to write, so this happens away from the main thread, in order.
    private func saveSnapshotInBackground() {
        snapshotSaveTask?.cancel()
        snapshotSaveTask = nil
        guard let profileID = activeProfile?.id else { return }
        let snapshot = currentSnapshot(for: profileID)
        let url = offlineCatalogSnapshotURL
        let previous = snapshotWrites
        snapshotWrites = Task.detached(priority: .utility) {
            await previous?.value
            guard !Task.isCancelled else { return }
            Self.writeSnapshot(snapshot, to: url)
        }
        offlineCatalogUpdatedAt = snapshot.savedAt
    }

    public func saveOfflineCatalogSnapshot() {
        snapshotSaveTask?.cancel()
        snapshotSaveTask = nil
        snapshotWrites?.cancel()
        guard let profileID = activeProfile?.id else { return }
        let snapshot = currentSnapshot(for: profileID)
        guard Self.writeSnapshot(snapshot, to: offlineCatalogSnapshotURL) else { return }
        offlineCatalogUpdatedAt = snapshot.savedAt
    }

    private func currentSnapshot(for profileID: UUID) -> MobileOpenSubsonicOfflineCatalogSnapshot {
        MobileOpenSubsonicOfflineCatalogSnapshot(
            serverProfileID: profileID,
            savedAt: Date(),
            albums: albums,
            artists: artists,
            playlists: playlists,
            songsByAlbumID: cachedSongsByAlbumID,
            songsByPlaylistID: cachedSongsByPlaylistID,
            pinnedSongIDs: Array(pinnedSongIDs).sorted(),
            pinnedAlbumIDs: Array(pinnedAlbumIDs).sorted()
        )
    }

    @discardableResult
    nonisolated private static func writeSnapshot(_ snapshot: MobileOpenSubsonicOfflineCatalogSnapshot, to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        return true
    }

    nonisolated private static func readSnapshot(at url: URL, profileID: UUID) -> MobileOpenSubsonicOfflineCatalogSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decodeStored(MobileOpenSubsonicOfflineCatalogSnapshot.self, from: data),
              snapshot.serverProfileID == profileID else { return nil }
        return snapshot
    }

    public func loadOfflineCatalogSnapshot() {
        guard let profileID = activeProfile?.id,
              let snapshot = Self.readSnapshot(at: offlineCatalogSnapshotURL, profileID: profileID) else { return }
        apply(snapshot)
    }

    private func apply(_ snapshot: MobileOpenSubsonicOfflineCatalogSnapshot) {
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
        let transcode = effectiveTranscodeProfile(for: network)
        var existing = cachedFileURL(forSongID: song.id)
        // A smaller copy made on the go gives way to the original once the original is wanted and the server is in reach.
        var wantsOriginal = transcode == .originalLossless && (network ?? currentNetworkClass()) != .offline
            && existing.map { isReducedCopy($0, of: song) } == true
        if wantsOriginal, !pinned {
            let profileID = activeProfile?.id
            wantsOriginal = await serverAnswers(within: serverPatience)
            guard activeProfile?.id == profileID else { throw CancellationError() }
            existing = cachedFileURL(forSongID: song.id)
        }
        if let existing, !wantsOriginal {
            if shouldPin {
                let promoted = promoteFileToPinnedIfNeeded(existingURL: existing, songID: song.id)
                pinnedSongIDs.insert(song.id)
                scheduleSnapshotSave()
                scanOfflineCacheInventory()
                return makeTrack(from: song, localURL: promoted)
            }
            // Touch modification date on rolling cache hit for accurate LRU eviction order
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: existing.path)
            return makeTrack(from: song, localURL: existing)
        }

        activeDownloadCounts[song.id, default: 0] += 1
        downloadingSongIDs.insert(song.id)
        defer {
            let remaining = (activeDownloadCounts[song.id] ?? 1) - 1
            if remaining <= 0 {
                activeDownloadCounts.removeValue(forKey: song.id)
                downloadingSongIDs.remove(song.id)
            } else {
                activeDownloadCounts[song.id] = remaining
            }
        }

        isServerInUse = true
        Task { await fetchCover(forID: song.coverArt) }
        let targetDir = shouldPin ? pinnedCacheDirectory : rollingCacheDirectory
        let savedURL: URL
        do {
            savedURL = try await downloadAudioStream(
                from: try streamURL(for: song, network: network),
                song: song,
                transcode: transcode,
                toDirectory: targetDir
            )
        } catch {
            // The smaller copy still plays when the original can't be fetched, also when it is a download.
            guard let existing, !pinned, FileManager.default.fileExists(atPath: existing.path) else { throw error }
            return makeTrack(from: song, localURL: existing)
        }
        if let existing, existing != savedURL, queueOwner?.queue.contains(where: { $0.filePath == existing.path }) != true {
            try? FileManager.default.removeItem(at: existing)
        }

        if shouldPin {
            pinnedSongIDs.insert(song.id)
            scheduleSnapshotSave()
        }
        if hasInventory, cachedSongPathsByID[song.id] == nil {
            addToInventory(savedURL, songID: song.id, pinned: shouldPin)
            // Counts at least what the budget counts, so below it there is nothing to remove.
            if !shouldPin, rollingCacheBytes > rollingBudgetBytes { enforceOfflineCacheBudget(keeping: savedURL) }
        } else {
            if !shouldPin { enforceOfflineCacheBudget(keeping: savedURL) }
            scanOfflineCacheInventory()
        }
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
        // One song that fails doesn't keep the others from being saved.
        var failure: Error?
        for song in songs {
            do {
                _ = try await downloadSongForOffline(song, pinned: true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = failure ?? error
                if Self.isOutOfSpaceError(error) { break }
            }
        }
        if failure != nil { pinnedAlbumIDs.remove(album.id) }
        saveOfflineCatalogSnapshot()
        if let failure { throw failure }
    }

    /// Downloads the songs of one album or playlist one after the other. A song that fails doesn't stop the rest.
    func downloadList(
        _ list: [OpenSubsonicSong], missing: [OpenSubsonicSong], onSaved: @escaping @MainActor (OpenSubsonicSong) -> Void
    ) {
        guard listDownload == nil, !missing.isEmpty, let profileID = activeProfile?.id else { return }
        listDownloadFailure = nil
        listDownload = MobileServerListDownload(
            songIDs: list.map(\.id), done: max(0, list.count - missing.count), total: list.count
        )
        listDownloadTask = Task { [weak self] in
            var firstError: (any Error)?
            for song in missing {
                guard let self, !Task.isCancelled, self.activeProfile?.id == profileID else { break }
                do {
                    try await self.downloadGoingOn(song)
                    onSaved(song)
                    if !Task.isCancelled { self.listDownload?.done += 1 }
                } catch {
                    if Task.isCancelled || error is CancellationError { break }
                    firstError = firstError ?? error
                    // Without a connection or free storage the next song would fail as well.
                    if error is URLError || Self.isOutOfSpaceError(error) { break }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.listDownload = nil
            self.listDownloadTask = nil
            if let firstError {
                self.listDownloadFailure = (list.map(\.id), Self.plainMessage(
                    firstError, fallback: String(localized: "Couldn’t download this song.")
                ))
            }
        }
    }

    /// Songs that already arrived stay.
    func stopListDownload() {
        listDownloadTask?.cancel()
        listDownloadTask = nil
        listDownload = nil
    }

    /// Downloads one song. It goes on when its page is closed, and `stopSongDownload` ends it.
    /// `onEnd` gets no error when the song arrived, and is not called after a stop.
    func downloadSong(_ song: OpenSubsonicSong, onEnd: @escaping @MainActor ((any Error)?) -> Void) {
        guard songDownloadTasks[song.id] == nil, activeProfile != nil else { return }
        stoppableSongIDs.insert(song.id)
        songDownloadTasks[song.id] = Task { [weak self] in
            var problem: (any Error)?
            do {
                try await self?.downloadGoingOn(song)
            } catch {
                problem = error
            }
            // After a stop, the same song may already be on its way again.
            guard let self, !Task.isCancelled else { return }
            self.songDownloadTasks[song.id] = nil
            self.stoppableSongIDs.remove(song.id)
            if !(problem is CancellationError) { onEnd(problem) }
        }
    }

    func stopSongDownload(_ songID: String) {
        songDownloadTasks.removeValue(forKey: songID)?.cancel()
        stoppableSongIDs.remove(songID)
    }

    private func stopAllDownloads() {
        stopListDownload()
        for songID in Array(songDownloadTasks.keys) { stopSongDownload(songID) }
    }

    /// iOS suspends the app a while after it is left, and that breaks the connection. Asks for the time to finish the
    /// song, and starts it again when the app is back if that was not enough.
    private func downloadGoingOn(_ song: OpenSubsonicSong) async throws {
        while true {
            let timesLeftBefore = timesLeft
            let time = MobileBackgroundTime("Server download")
            defer { time.end() }
            do {
                _ = try await downloadSongForOffline(song, pinned: true)
                return
            } catch let error as URLError {
                try Task.checkCancellation()
                guard timesLeft != timesLeftBefore || MobileBackgroundWork.isInBackground() else { throw error }
                time.end()
                await MobileBackgroundWork.waitUntilForeground()
                try Task.checkCancellation()
            }
        }
    }

    /// The Wi-Fi of a plane or a hotel is there, but nothing answers in it. Without this, every song that is on the device
    /// already waited half a minute for the original before it played.
    private func serverAnswers(within limit: Duration) async -> Bool {
        guard let client = try? makeClient() else { return false }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    _ = try await client.ping()
                    return true
                } catch {
                    return !(error is URLError)
                }
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return false
            }
            let answers = await group.next() ?? false
            group.cancelAll()
            return answers
        }
    }

    /// True for a copy the server converted to a smaller format.
    private func isReducedCopy(_ file: URL, of song: OpenSubsonicSong) -> Bool {
        if let suffix = song.suffix, !suffix.isEmpty, file.pathExtension.lowercased() != suffix.lowercased() { return true }
        guard let original = song.size, original > 0,
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
        return Double(size) < Double(original) * 0.9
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
                if (try? fm.moveItem(at: existing, to: dest)) != nil {
                    queueOwner?.songFileDidMove(from: existing.path, to: dest.path)
                }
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
        let before = songsToCome
        cancelPrefetch()
        songsToCome = before
        queueOwner = playback
        let generation = prefetchGeneration
        let targetProfileID = activeProfile?.id
        let request = playback.beginMusicRequest()
        lastError = nil
        // Whoever taps Play and locks the phone hears the music too, although the song is still on its way.
        let time = MobileBackgroundTime("First song")
        defer { time.end() }
        do {
            let firstTrack = try await downloadSongForOffline(songs[index])
            guard prefetchGeneration == generation, activeProfile?.id == targetProfileID else { return }
            // The song took a while, and the listener started other music meanwhile.
            guard playback.isNewest(request) else {
                // A song of the album that plays, for example. Then the rest of that album still comes.
                fetchAhead(before, via: playback)
                return
            }
            await playback.play(tracks: [firstTrack], startingAt: 0)
            guard prefetchGeneration == generation else { return }
            arrivedIDs = [firstTrack.id]
            lastArrivedID = firstTrack.id
            fetchAhead(Array(songs.dropFirst(index + 1)), via: playback)
        } catch is CancellationError {
            return
        } catch {
            if prefetchGeneration == generation {
                lastError = Self.plainMessage(error, fallback: String(localized: "Couldn't stream song from server."))
                // The album that plays goes on, with the songs that had not arrived when this one was tapped.
                fetchAhead(before, via: playback)
            }
        }
    }

    /// Fetches the remaining songs one after the other in the background, so albums stay gapless and quiet for the processor.
    private func fetchAhead(_ remaining: [OpenSubsonicSong], via playback: MobilePlaybackController) {
        songsToCome = remaining
        guard !remaining.isEmpty else { return }
        let generation = prefetchGeneration
        let targetProfileID = activeProfile?.id
        prefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Other music started by the user takes these songs out of the queue.
            @MainActor func stillWanted() -> Bool {
                !Task.isCancelled && self.prefetchGeneration == generation && self.activeProfile?.id == targetProfileID
                    && playback.queue.contains { self.arrivedIDs.contains($0.id) }
            }
            // "Clear Upcoming" means the songs that are still to come as well. Undo brings them back.
            @MainActor func isCleared() -> Bool {
                self.lastArrivedID.map { playback.clearedIDs.contains($0) } == true
                    && !playback.queue.contains { $0.id == self.lastArrivedID }
            }
            for (offset, song) in remaining.enumerated() {
                // Twelve songs ahead of the one playing are enough, so a long playlist isn't downloaded at once.
                while stillWanted(), playback.queue.count - playback.currentQueueIndex > 12 || isCleared() {
                    try? await Task.sleep(for: self.prefetchCheckPause)
                }
                guard stillWanted() else { break }
                let later = Array(remaining.dropFirst(offset + 1))
                // On a slow connection the song before can end first, and iOS would put the silent app to sleep.
                let time = MobileBackgroundTime("Next song")
                defer { time.end() }
                do {
                    guard let track = try await self.nextSong(song, followedBy: later, while: stillWanted) else {
                        if stillWanted() { self.songsToCome = later }
                        continue
                    }
                    time.end()
                    while stillWanted(), isCleared() { try? await Task.sleep(for: self.prefetchCheckPause) }
                    guard stillWanted() else { break }
                    let (before, last) = (self.arrivedIDs, self.lastArrivedID)
                    self.arrivedIDs.insert(track.id)
                    self.lastArrivedID = track.id
                    self.songsToCome = later
                    await playback.enqueueArrived(track, after: before, last: last)
                } catch {
                    break
                }
            }
            if self.prefetchGeneration == generation {
                self.prefetchTask = nil
                self.songsToCome = []
            }
        }
    }

    /// Plays songs that are on this device already. An album that still arrives song by song ends here: starting with the
    /// same song, it would add the rest of its songs to these.
    func playDownloads(_ tracks: [Track], startingAt index: Int, via playback: MobilePlaybackController) async {
        cancelPrefetch()
        queueOwner = playback
        await playback.play(tracks: tracks, startingAt: index)
    }

    // MARK: - The Queue After a Restart

    /// What the saved queue needs to make its songs from a server again, or nil when it has none.
    func savedSongs(in queue: [Track]) -> [MobileSavedServerSong]? {
        guard !songsByTrackID.isEmpty else { return nil }
        var saved: [MobileSavedServerSong] = []
        var seen = Set<UUID>()
        for place in queue.indices {
            let id = queue[place].id
            guard let song = songsByTrackID[id], let serverID = queue[place].sourceID, seen.insert(id).inserted else { continue }
            let fileName = URL(fileURLWithPath: queue[place].filePath).lastPathComponent
            saved.append(MobileSavedServerSong(serverID: serverID, fileName: fileName, song: song))
        }
        return saved.isEmpty ? nil : saved
    }

    /// Makes the songs of a saved queue again without asking a server. Those of a server that was removed are left out.
    func songsAgain(_ saved: [MobileSavedServerSong], for player: MobilePlaybackController) async -> [UUID: Track] {
        var tracks: [UUID: Track] = [:]
        for (number, entry) in saved.enumerated() {
            // Hundreds of downloads can be in the queue, and each is looked up on the disk.
            if number % 50 == 49 { await Task.yield() }
            guard profiles.contains(where: { $0.id == entry.serverID }) else { continue }
            let file = savedFile(named: entry.fileName, serverID: entry.serverID)
            let track = makeTrack(from: entry.song, localURL: file, serverID: entry.serverID)
            tracks[track.id] = track
        }
        if !tracks.isEmpty { queueOwner = player }
        return tracks
    }

    private func savedFile(named name: String, serverID: UUID) -> URL {
        let folder = profileCacheDirectory(for: serverID)
        let rolling = folder.appendingPathComponent(Self.rollingFolderName, isDirectory: true).appendingPathComponent(name)
        let pinned = folder.appendingPathComponent(Self.pinnedFolderName, isDirectory: true).appendingPathComponent(name)
        let places: [URL] = [pinned, rolling, folder.appendingPathComponent(name)]
        return places.first { FileManager.default.fileExists(atPath: $0.path) } ?? rolling
    }

    /// Whether a song of the queue came from a server that is still set up here.
    func canFetchAgain(_ track: Track) -> Bool {
        songsByTrackID[track.id] != nil && profiles.contains { $0.id == track.sourceID }
    }

    /// Fetches a song of the queue whose file is gone. Returns nil when its server was removed meanwhile.
    func fetchAgain(_ track: Track) async throws -> Track? {
        // Nothing of the saved catalog may be read yet, and a pinned song would then save an empty one over it.
        await loadSavedCatalog()
        guard let song = songsByTrackID[track.id],
              let server = profiles.first(where: { $0.id == track.sourceID }) else { return nil }
        if server.id == activeProfile?.id { return try await downloadSongForOffline(song) }
        let folder = profileCacheDirectory(for: server.id)
        let file = try await downloadAudioStream(
            from: try streamURL(for: song, profile: server),
            song: song,
            transcode: effectiveTranscodeProfile(profile: server),
            toDirectory: folder.appendingPathComponent(Self.rollingFolderName, isDirectory: true),
            otherServerID: server.id
        )
        return makeTrack(from: song, localURL: file, serverID: server.id)
    }

    /// The next song of the album that is playing. When the connection is gone for a while, for example in a tunnel,
    /// the song is asked for again instead of being left out. Throws once that took half an hour.
    /// Returns nil for a song the server can't send, and when a later song is on this device already.
    private func nextSong(
        _ song: OpenSubsonicSong, followedBy later: [OpenSubsonicSong], while isWanted: @MainActor () -> Bool
    ) async throws -> Track? {
        let end = Date().addingTimeInterval(30 * 60)
        var pause = prefetchRetryPause
        var refusals = 0
        while isWanted() {
            do {
                return try await downloadSongForOffline(song)
            } catch OpenSubsonicError.httpStatus(let status) where Self.isPassingTrouble(status) && refusals < 5 {
                refusals += 1
                try await Task.sleep(for: pause)
                pause = min(pause * 2, .seconds(60))
            } catch let error as URLError where Self.isLostConnection(error) {
                if later.contains(where: { isSongCachedOffline($0.id) }) { return nil }
                repeat {
                    guard Date() < end else { throw error }
                    try await Task.sleep(for: pause)
                    pause = min(pause * 2, .seconds(60))
                } while isWanted() && currentNetworkClass() == .offline
            } catch where Self.isOutOfSpaceError(error) {
                // Every later song would be fetched completely, only to be thrown away as well.
                throw error
            } catch {
                return nil
            }
        }
        return nil
    }

    /// The login page of a Wi-Fi network answers with a redirect, a busy server with 429, and one that starts again with 502 to 504.
    nonisolated private static func isPassingTrouble(_ status: Int) -> Bool {
        [302, 303, 307, 429, 502, 503, 504, 511].contains(status)
    }

    nonisolated private static func isLostConnection(_ error: URLError) -> Bool {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
             // The login page of a Wi-Fi network answers in place of the server.
             .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return true
        default:
            return false
        }
    }

    private func cancelPrefetch() {
        prefetchGeneration &+= 1
        prefetchTask?.cancel()
        prefetchTask = nil
        songsToCome = []
    }

    /// Clears rolling LRU cache for the active profile while preserving permanent pinned songs unless `includePinned` is true.
    public func clearOfflineCache(includePinned: Bool = true) {
        cancelPrefetch()
        let fm = FileManager.default
        if includePinned {
            stopAllDownloads()
            snapshotWrites?.cancel()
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

    private var rollingBudgetBytes: Int64 { Int64(activeProfile?.maxOfflineCacheMB ?? 2048) * 1_048_576 }

    /// Adds one new file without listing the folders, which takes a while with thousands of songs.
    private func addToInventory(_ file: URL, songID: String, pinned: Bool) {
        let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        cachedSongPathsByID[songID] = file.path
        if pinned { pinnedCacheBytes += size } else { rollingCacheBytes += size }
        offlineCacheBytes = pinnedCacheBytes + rollingCacheBytes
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
        let now = Date()
        let rollingDirs = [activeServerCacheDirectory, rollingCacheDirectory]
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
                if lowerName.hasSuffix(".skpart") {
                    if downloadingSongIDs.isEmpty
                        || (vals?.contentModificationDate.map { now.timeIntervalSince($0) > 3_600 } ?? false) {
                        try? fm.removeItem(at: url)
                    }
                    continue
                }
                if lowerName == Self.snapshotFilename
                    || lowerName == Self.manifestFilename { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                let songID = stemToSongIDManifest[stem] ?? stem
                liveStems.insert(stem)
                // While the original replaces a smaller copy, both can exist for a moment.
                if let other = map[songID].flatMap({ try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.fileSizeKey]).fileSize }),
                   other > vals?.fileSize ?? 0 {
                    rollingTotal += Int64(vals?.fileSize ?? 0)
                    continue
                }
                map[songID] = url.path
                rollingTotal += Int64(vals?.fileSize ?? 0)
            }
        }

        // 2. Scan permanent pinned directory (overrides rolling entry if both exist)
        if let pinnedItems = try? fm.contentsOfDirectory(
            at: pinnedCacheDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in pinnedItems {
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard vals?.isRegularFile == true else { continue }
                let lowerName = url.lastPathComponent.lowercased()
                if lowerName.hasSuffix(".skpart") {
                    if downloadingSongIDs.isEmpty
                        || (vals?.contentModificationDate.map { now.timeIntervalSince($0) > 3_600 } ?? false) {
                        try? fm.removeItem(at: url)
                    }
                    continue
                }
                if lowerName == Self.manifestFilename { continue }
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
        hasInventory = true
    }

    /// Enforces `maxOfflineCacheMB` ONLY against Rolling LRU cache files.
    /// Permanent Pinned files under `Pinned/` (and `catalog-snapshot.json`) are strictly protected from LRU eviction.
    /// Songs still to come in the play queue stay too, and so does `savedURL`, which is about to join it.
    public func enforceOfflineCacheBudget(maxBytesOverride: Int64? = nil, keeping savedURL: URL? = nil) {
        loadCacheManifest()
        func stem(ofPath path: String) -> String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }
        var neededStems = Set((queueOwner.map { $0.queue.dropFirst(max(0, $0.currentQueueIndex)) } ?? []).map { stem(ofPath: $0.filePath) })
        if let savedURL { neededStems.insert(stem(ofPath: savedURL.path)) }
        let maxBytes = maxBytesOverride ?? rollingBudgetBytes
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
              let decoded = try? JSONDecoder().decodeStored([String: String].self, from: data) else {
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

    internal nonisolated static func sanitizedCacheExtension(_ raw: String?) -> String {
        guard let raw else { return "flac" }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("..") else {
            return "flac"
        }
        let stripped = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
        let filtered = stripped.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.lowercased()
        guard !filtered.isEmpty, filtered.count <= 10 else { return "flac" }
        return filtered
    }

    internal nonisolated static func resolveAvailableVolumeBytes(important: Int64?, regular: Int64?) -> Int64? {
        if let important, important > 0 { return important }
        if let regular, regular >= 0 { return regular }
        if let important, important == 0 { return 0 }
        return nil
    }

    private nonisolated static func availableVolumeBytes(for directory: URL) -> Int64? {
        let values = try? directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        return resolveAvailableVolumeBytes(
            important: values?.volumeAvailableCapacityForImportantUsage,
            regular: values?.volumeAvailableCapacity.map(Int64.init)
        )
    }

    internal nonisolated static func areOnSameVolume(_ lhs: URL, _ rhs: URL) -> Bool {
        let lhsVol = (try? lhs.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
        let rhsVol = (try? rhs.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
        guard let lhsVol, let rhsVol else { return false }
        return lhsVol.isEqual(rhsVol)
    }

    internal nonisolated static func hasEnoughFreeSpaceForMove(
        freeBytes: Int64?,
        fileSize: Int64,
        sameVolume: Bool
    ) -> Bool {
        guard let freeBytes else { return true }
        let reserve = Self.downloadStorageReserveBytes
        guard freeBytes >= reserve else { return false }
        if sameVolume {
            return true
        }
        return fileSize <= freeBytes - reserve
    }

    private nonisolated static func isOutOfSpaceError(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteOutOfSpace {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .ENOSPC {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(POSIXErrorCode.ENOSPC.rawValue) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isOutOfSpaceError(underlying)
        }
        return false
    }

    private func downloadAudioStream(
        from url: URL,
        song: OpenSubsonicSong,
        transcode: OpenSubsonicTranscodeProfile,
        toDirectory directory: URL,
        otherServerID: UUID? = nil
    ) async throws -> URL {
        let fm = FileManager.default
        let profileID = activeProfile?.id
        let ext = Self.sanitizedCacheExtension(transcode.fileExtensionOverride ?? song.suffix)
        let stem = Self.cacheStem(forSongID: song.id)
        let targetURL = directory.appendingPathComponent("\(stem).\(ext)", isDirectory: false)
        let partURL = directory.appendingPathComponent("\(stem).\(UUID().uuidString).skpart", isDirectory: false)

        let (tempURL, response) = try await urlSession.download(from: url, delegate: redirectGuard)
        defer { try? fm.removeItem(at: tempURL) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw OpenSubsonicError.httpStatus(http.statusCode)
        }
        // A Subsonic server reports a failed `stream` with HTTP 200 and a JSON or XML error instead of audio.
        if let mime = response.mimeType?.lowercased(), mime.contains("json") || mime.contains("xml") || mime.hasPrefix("text/") {
            let body: Data = {
                guard let handle = try? FileHandle(forReadingFrom: tempURL) else { return Data() }
                defer { try? handle.close() }
                return (try? handle.read(upToCount: Self.maxErrorBodyInspectionBytes)) ?? Data()
            }()
            let envelope = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["subsonic-response"] as? [String: Any]
            let failure = envelope?["error"] as? [String: Any]
            throw OpenSubsonicError.serverError(
                code: failure?["code"] as? Int ?? 0,
                message: failure?["message"] as? String ?? String(localized: "The server didn’t send this song.")
            )
        }
        let downloadedSize = (try? tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            ?? ((try? fm.attributesOfItem(atPath: tempURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
        guard downloadedSize > 0 else {
            throw OpenSubsonicError.serverError(
                code: 0,
                message: String(localized: "The server didn’t send this song.")
            )
        }
        if response.expectedContentLength > 0 && downloadedSize < response.expectedContentLength {
            throw OpenSubsonicError.serverError(
                code: 0,
                message: String(localized: "The server didn’t send this song.")
            )
        }
        // The server may have been removed or changed meanwhile. Its folder must not come back.
        try Task.checkCancellation()
        if let otherServerID {
            guard profiles.contains(where: { $0.id == otherServerID }) else { throw CancellationError() }
        } else {
            guard activeProfile?.id == profileID else { throw CancellationError() }
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.keepOutOfBackups(directory)
        let freeBytes = availableBytesProviderForTesting?(directory) ?? Self.availableVolumeBytes(for: directory)
        let sameVolume = Self.areOnSameVolume(tempURL, directory)
        if !Self.hasEnoughFreeSpaceForMove(freeBytes: freeBytes, fileSize: downloadedSize, sameVolume: sameVolume) {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        defer { try? fm.removeItem(at: partURL) }
        try fm.moveItem(at: tempURL, to: partURL)
        if fm.fileExists(atPath: targetURL.path) {
            _ = try fm.replaceItemAt(targetURL, withItemAt: partURL)
        } else {
            try fm.moveItem(at: partURL, to: targetURL)
        }
        // The list belongs to the selected server.
        if otherServerID == nil {
            stemToSongIDManifest[stem] = song.id
            saveCacheManifest()
        }
        return targetURL
    }

    /// Music from a server can be fetched again, so it needs no room in somebody's iCloud backup.
    private nonisolated static func keepOutOfBackups(_ directory: URL) {
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    private func promoteFileToPinnedIfNeeded(existingURL: URL, songID: String) -> URL {
        if existingURL.path.hasPrefix(pinnedCacheDirectory.path) {
            return existingURL
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: pinnedCacheDirectory, withIntermediateDirectories: true)
        Self.keepOutOfBackups(pinnedCacheDirectory)
        let dest = pinnedCacheDirectory.appendingPathComponent(existingURL.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            try? fm.removeItem(at: dest)
        }
        if (try? fm.moveItem(at: existingURL, to: dest)) != nil {
            cachedSongPathsByID[songID] = dest.path
            queueOwner?.songFileDidMove(from: existingURL.path, to: dest.path)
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

    /// The songs of an album stand together and in their order. The list has the last download first, so an album stood in it,
    /// and played from it, from its last song to its first.
    nonisolated static func inAlbumOrder(_ newestFirst: [OpenSubsonicSong]) -> [OpenSubsonicSong] {
        var albums: [String] = []
        var seen = Set<String>()
        var songs: [String: [OpenSubsonicSong]] = [:]
        for song in newestFirst.reversed() {
            songs[song.albumId ?? "\(song.artist)|\(song.album)", default: []].append(song)
        }
        for song in newestFirst {
            let key = song.albumId ?? "\(song.artist)|\(song.album)"
            if seen.insert(key).inserted { albums.append(key) }
        }
        return albums.flatMap { key in
            (songs[key] ?? []).enumerated().sorted { a, b in
                (a.element.discNumber ?? 1, a.element.track ?? .max, a.offset) < (b.element.discNumber ?? 1, b.element.track ?? .max, b.offset)
            }.map(\.element)
        }
    }

    /// A server can send any number as a length, and adding two of the largest as whole numbers stops the app.
    nonisolated static func totalSeconds(of songs: [OpenSubsonicSong]) -> Double {
        songs.reduce(0.0) { $0 + Double($1.duration) }
    }

    public func makeTrack(from song: OpenSubsonicSong, localURL: URL, serverID: UUID? = nil) -> Track {
        let serverID = serverID ?? activeProfile?.id
        let ext = localURL.pathExtension.isEmpty ? (song.suffix ?? "flac") : localURL.pathExtension
        let format = AudioFormat.from(fileExtension: ext)
        // A copy the server made smaller no longer has the numbers of the original.
        let isReduced = isReducedCopy(localURL, of: song)
        let fileSize = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? song.size ?? 0
        let sr = isReduced ? (format == .opus ? 48_000 : min(song.samplingRate ?? 44_100, 48_000)) : song.samplingRate ?? 44_100
        let bits = isReduced ? 0 : song.bitDepth ?? (format.isLossless ? 16 : 0)
        let bitrate = isReduced && song.duration > 0
            ? Int(clamped: (Double(fileSize) * 8 / Double(song.duration) / 1_000).rounded())
            : song.bitRate ?? 0
        var track = Track(
            id: Self.deterministicTrackUUID(forSongID: song.id, serverID: serverID),
            sourceID: serverID ?? UUID(),
            filePath: localURL.path,
            fileSize: fileSize,
            format: format,
            codecName: format.displayName,
            sampleRate: sr,
            bitDepth: bits,
            channels: 2,
            bitrateKbps: bitrate,
            durationSeconds: Double(song.duration),
            isLossless: format.isLossless,
            isHiRes: format.isLossless && (sr > 48_000 || bits > 16),
            artworkHash: coverKey(forID: song.coverArt, serverID: serverID).flatMap {
                FileManager.default.fileExists(atPath: MobileArtworkCache.shared.originalDiskURL(forHash: $0).path) ? $0 : nil
            },
            title: song.title,
            artists: song.artist.isEmpty ? [] : [song.artist],
            album: song.album,
            albumArtists: song.artist.isEmpty ? [] : [song.artist],
            genres: (song.genre?.isEmpty == false) ? [song.genre!] : [],
            trackNumber: song.track,
            discNumber: song.discNumber,
            year: song.year,
            rating: min(5, max(0, song.userRating ?? 0)) * 20,
            playCount: song.playCount ?? 0,
            isLoved: song.starred != nil
        )
        track.removeImpossibleNumbers()
        songsByTrackID[track.id] = song
        return track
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

    /// For a start before the first unlock of the device, when nothing saved could be read.
    func readSavedAgain() { loadPersistedProfiles() }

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

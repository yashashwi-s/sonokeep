import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

/// Saved user-configured OpenSubsonic / Navidrome / Jellyfin / Gonic / SonoKeep LAN server profile.
/// Passwords are stored exclusively in iOS Keychain (never in UserDefaults).
public struct MobileOpenSubsonicServerProfile: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var serverURL: String
    public var username: String
    public var maxOfflineCacheMB: Int
    public var lastConnectedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        serverURL: String,
        username: String,
        maxOfflineCacheMB: Int = 2048,
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.serverURL = serverURL
        self.username = username
        self.maxOfflineCacheMB = max(128, min(32_768, maxOfflineCacheMB))
        self.lastConnectedAt = lastConnectedAt
    }

    public var keychainPasswordKey: String {
        "opensubsonic.password.\(id.uuidString)"
    }
}

/// Opt-in mobile OpenSubsonic / Navidrome / Jellyfin / Gonic client & smart LRU offline cache (100% Free).
/// Strictly zero network traffic at launch or idle — connects ONLY when the user explicitly adds/connects a server.
@MainActor
public final class MobileOpenSubsonicStore: ObservableObject {
    private enum DefaultsKey {
        static let profiles = "audio.sonokeep.mobile.opensubsonic.profiles.v1"
        static let activeProfileID = "audio.sonokeep.mobile.opensubsonic.activeProfileID.v1"
    }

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
    @Published public private(set) var offlineCacheBytes: Int64 = 0

    private let userDefaults: UserDefaults
    private let cacheDirectory: URL
    private let urlSession: URLSession

    public var activeProfile: MobileOpenSubsonicServerProfile? {
        guard let activeProfileID else { return profiles.first }
        return profiles.first(where: { $0.id == activeProfileID }) ?? profiles.first
    }

    public init(
        userDefaults: UserDefaults = .standard,
        cacheDirectory: URL? = nil,
        urlSession: URLSession = .shared
    ) {
        self.userDefaults = userDefaults
        self.urlSession = urlSession
        self.cacheDirectory = cacheDirectory
            ?? MobileAppGroup.containerURL.appendingPathComponent("OpenSubsonicCache", isDirectory: true)
        loadPersistedProfiles()
        scanOfflineCacheInventory()
    }

    // MARK: - Profile CRUD (Zero Network)

    public func addOrUpdateProfile(
        existingID: UUID? = nil,
        name: String,
        serverURL: String,
        username: String,
        password: String,
        maxOfflineCacheMB: Int = 2048
    ) throws -> MobileOpenSubsonicServerProfile {
        let trimmedURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, let parsed = URL(string: trimmedURL),
              let scheme = parsed.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              parsed.host != nil else {
            throw OpenSubsonicError.invalidURL(serverURL)
        }
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (parsed.host ?? "Music Server")
            : name.trimmingCharacters(in: .whitespacesAndNewlines)

        let profile: MobileOpenSubsonicServerProfile
        if let existingID, let idx = profiles.firstIndex(where: { $0.id == existingID }) {
            var updated = profiles[idx]
            updated.name = resolvedName
            updated.serverURL = trimmedURL
            updated.username = trimmedUser
            updated.maxOfflineCacheMB = max(128, min(32_768, maxOfflineCacheMB))
            profiles[idx] = updated
            profile = updated
        } else {
            let created = MobileOpenSubsonicServerProfile(
                name: resolvedName,
                serverURL: trimmedURL,
                username: trimmedUser,
                maxOfflineCacheMB: maxOfflineCacheMB
            )
            profiles.append(created)
            profile = created
        }

        if !password.isEmpty {
            do {
                try KeychainCredentialStore.save(key: profile.keychainPasswordKey, value: password)
            } catch {
                lastError = "Could not save server password to Keychain: \(error.localizedDescription)"
                throw error
            }
        }
        activeProfileID = profile.id
        persistProfiles()
        return profile
    }

    public func deleteProfile(_ id: UUID) {
        if let profile = profiles.first(where: { $0.id == id }) {
            KeychainCredentialStore.delete(key: profile.keychainPasswordKey)
        }
        profiles.removeAll { $0.id == id }
        if activeProfileID == id {
            activeProfileID = profiles.first?.id
            albums = []
            artists = []
            playlists = []
            searchResult = nil
            serverStatusMessage = nil
        }
        persistProfiles()
    }

    public func selectProfile(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        albums = []
        artists = []
        playlists = []
        searchResult = nil
        serverStatusMessage = nil
        lastError = nil
        persistProfiles()
        scanOfflineCacheInventory()
    }

    public func clearError() {
        lastError = nil
    }

    // MARK: - Explicit Opt-In Network Operations

    public func makeClient(for profile: MobileOpenSubsonicServerProfile? = nil) throws -> OpenSubsonicClient {
        guard let target = profile ?? activeProfile else {
            throw OpenSubsonicError.invalidURL("No server selected.")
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
            serverStatusMessage = "Connected · \(serverLabel) (API \(pong.version))"
            if let targetID = (profile ?? activeProfile)?.id,
               let idx = profiles.firstIndex(where: { $0.id == targetID }) {
                profiles[idx].lastConnectedAt = Date()
                persistProfiles()
            }
            return true
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: "Couldn't reach this music server.")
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
            async let albumsTask = client.getAlbumList(type: albumListType, size: 60)
            async let artistsTask = client.getArtists()
            async let playlistsTask = client.getPlaylists()
            let (fetchedAlbums, fetchedArtists, fetchedPlaylists) = try await (albumsTask, artistsTask, playlistsTask)
            self.albums = fetchedAlbums
            self.artists = fetchedArtists
            self.playlists = fetchedPlaylists
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: "Couldn't load catalog from server.")
        }
    }

    public func fetchAlbumDetail(albumID: String) async throws -> (album: OpenSubsonicAlbum, songs: [OpenSubsonicSong]) {
        let client = try makeClient()
        return try await client.getAlbum(id: albumID)
    }

    public func fetchPlaylistDetail(playlistID: String) async throws -> (playlist: OpenSubsonicPlaylist, songs: [OpenSubsonicSong]) {
        let client = try makeClient()
        return try await client.getPlaylist(id: playlistID)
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
            searchResult = try await client.search(query: trimmed)
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: "Search failed on server.")
        }
    }

    public func coverArtURL(forID coverArtID: String?, size: Int = 360) -> URL? {
        guard let coverArtID, !coverArtID.isEmpty, let client = try? makeClient() else { return nil }
        return client.coverArtURL(forID: coverArtID, size: size)
    }

    // MARK: - Smart Offline Cache & Playback Integration

    private var activeServerCacheDirectory: URL {
        guard let id = activeProfile?.id else { return cacheDirectory }
        return cacheDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func cachedFileURL(forSongID songID: String) -> URL? {
        guard let path = cachedSongPathsByID[songID], FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }

    public func isSongCachedOffline(_ songID: String) -> Bool {
        cachedFileURL(forSongID: songID) != nil
    }

    /// Downloads an OpenSubsonic song into the app's per-server offline cache (pruning LRU files past the user's budget)
    /// and returns a playable local `Track`.
    @discardableResult
    public func downloadSongForOffline(_ song: OpenSubsonicSong) async throws -> Track {
        if let existing = cachedFileURL(forSongID: song.id) {
            return makeTrack(from: song, localURL: existing)
        }
        downloadingSongIDs.insert(song.id)
        defer { downloadingSongIDs.remove(song.id) }

        let client = try makeClient()
        let savedURL = try await client.downloadForOfflinePlayback(song: song, toDirectory: activeServerCacheDirectory)
        cachedSongPathsByID[song.id] = savedURL.path
        enforceOfflineCacheBudget()
        scanOfflineCacheInventory()
        return makeTrack(from: song, localURL: savedURL)
    }

    /// Downloads/resolves an album or song list and starts playback seamlessly via `MobilePlaybackController`.
    public func playSongs(
        _ songs: [OpenSubsonicSong],
        startingAt index: Int = 0,
        via playback: MobilePlaybackController
    ) async {
        guard songs.indices.contains(index) else { return }
        lastError = nil
        do {
            let firstTrack = try await downloadSongForOffline(songs[index])
            await playback.play(tracks: [firstTrack], startingAt: 0)

            // Prefetch remaining songs sequentially in background so multi-track albums stay gapless & low-CPU.
            let remaining = Array(songs.dropFirst(index + 1).prefix(12))
            if !remaining.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for song in remaining {
                        if let track = try? await self.downloadSongForOffline(song) {
                            playback.enqueueLast([track])
                        }
                    }
                }
            }
        } catch {
            lastError = UserFacingErrorFormatter.format(error, fallback: "Couldn't stream song from server.")
        }
    }

    public func clearOfflineCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
        cachedSongPathsByID.removeAll()
        offlineCacheBytes = 0
    }

    // MARK: - Helpers

    public func makeTrack(from song: OpenSubsonicSong, localURL: URL) -> Track {
        let ext = song.suffix ?? localURL.pathExtension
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

    private func scanOfflineCacheInventory() {
        let fm = FileManager.default
        let targetDir = activeServerCacheDirectory
        guard let items = try? fm.contentsOfDirectory(
            at: targetDir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            cachedSongPathsByID = [:]
            offlineCacheBytes = 0
            return
        }
        var map: [String: String] = [:]
        var total: Int64 = 0
        for url in items where !url.pathExtension.lowercased().hasSuffix("skpart") {
            let songID = url.deletingPathExtension().lastPathComponent
            map[songID] = url.path
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        cachedSongPathsByID = map
        offlineCacheBytes = total
    }

    private func enforceOfflineCacheBudget() {
        let budgetMB = activeProfile?.maxOfflineCacheMB ?? 2048
        let maxBytes = Int64(budgetMB) * 1_048_576
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard vals?.isRegularFile == true else { continue }
            let size = Int64(vals?.fileSize ?? 0)
            let date = vals?.contentModificationDate ?? .distantPast
            entries.append((url, size, date))
            total += size
        }
        guard total > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries where total > maxBytes {
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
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

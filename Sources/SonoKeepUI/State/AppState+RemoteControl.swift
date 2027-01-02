import Darwin
import Foundation
import Network
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepMetadata

/// Opt-in Local LAN Remote Control Server Coordinator for macOS ("SonoKeep Remote").
/// Strictly off by default so SonoKeep opens zero sockets unless explicitly enabled by the user.
@MainActor
public final class MacRemoteControlCoordinator: ObservableObject {
    public static let shared = MacRemoteControlCoordinator()

    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var activePort: UInt16 = 0
    @Published public private(set) var activeToken: String = ""
    /// Independent read-only token strictly scoped to `/display*` routes (never accepted on `/api/*`).
    @Published public private(set) var activeDisplayToken: String = ""
    @Published public private(set) var lastStatusMessage: String?
    /// Why the server did not start or stopped by itself.
    @Published public private(set) var lastError: String?

    private let userDefaults: UserDefaults
    private let credentialStore: AppState.CredentialStoreBridge
    private var server: MacRemoteControlServer?
    private var pendingServer: MacRemoteControlServer?
    private var serverGeneration: UInt64 = 0
    private var displayTelemetryToken: UUID?
    private weak var displayTelemetryAppState: AppState?
    private var displayTelemetryIdleTask: Task<Void, Never>?

    internal var currentServerGeneration: UInt64 { serverGeneration }
    internal var onAfterServerStartAwaitForTesting: (@MainActor () async -> Void)?

    public convenience init(userDefaults: UserDefaults = .standard) {
        self.init(userDefaults: userDefaults, credentialStore: .keychain)
    }

    internal init(userDefaults: UserDefaults, credentialStore: AppState.CredentialStoreBridge) {
        self.userDefaults = userDefaults
        self.credentialStore = credentialStore
    }

    /// Loads the saved tokens, or creates them, the first time they are needed. Not done in `init`, so that opening
    /// Settings alone never touches the Keychain.
    internal func loadTokensIfNeeded() {
        guard activeToken.isEmpty else { return }
        let savedControl = savedToken(forKey: Self.tokenDefaultsKey)
        let savedDisplay = savedToken(forKey: Self.displayTokenDefaultsKey)

        let control: String
        if let savedControl, savedDisplay == nil {
            // One-time upgrade rotation: pre-split installations shared the control token inside
            // Living-Room Display launch URLs, so rotate BOTH credentials to revoke `/api/*` access
            // from any previously distributed display URL or QR code.
            control = Self.generateDistinctToken(excluding: savedControl)
        } else {
            control = savedControl ?? Self.generateToken()
        }
        let display = savedDisplay.flatMap { $0 == control ? nil : $0 } ?? Self.generateDistinctToken(excluding: control)

        activeToken = control
        activeDisplayToken = display
        let hasPlaintextCopy = userDefaults.object(forKey: Self.tokenDefaultsKey) != nil
            || userDefaults.object(forKey: Self.displayTokenDefaultsKey) != nil
        if control != savedControl || display != savedDisplay || hasPlaintextCopy {
            saveTokens()
        }
    }

    /// The Keychain copy, or the one earlier versions kept in preferences.
    private func savedToken(forKey key: String) -> String? {
        for candidate in [credentialStore.load(key), userDefaults.string(forKey: key)] {
            if let candidate, !candidate.isEmpty { return candidate }
        }
        return nil
    }

    /// Saves both tokens in the Keychain, then removes the copies earlier versions kept in preferences.
    private func saveTokens() {
        for (key, token) in [(Self.tokenDefaultsKey, activeToken), (Self.displayTokenDefaultsKey, activeDisplayToken)] {
            do {
                try credentialStore.save(key, token)
                userDefaults.removeObject(forKey: key)
            } catch {
                // Never write the token to preferences instead: it still works until SonoKeep quits.
            }
        }
    }

    internal static let tokenDefaultsKey = "audio.sonokeep.remoteControlToken.v1"
    internal static let displayTokenDefaultsKey = "audio.sonokeep.livingRoomDisplayToken.v1"

    /// Authenticated launch URL (including read-only display token) for opening or scanning into the Living-Room Web Display.
    public var livingRoomDisplayURL: String? {
        guard isRunning, activePort > 0, !activeDisplayToken.isEmpty else { return nil }
        let host = Self.localIPv4Address() ?? "127.0.0.1"
        let encodedToken = activeDisplayToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? activeDisplayToken
        return "http://\(host):\(activePort)/display?token=\(encodedToken)"
    }

    /// Clean display URL without the query token for UI labels.
    public var livingRoomDisplayDisplayURL: String? {
        guard isRunning, activePort > 0 else { return nil }
        let host = Self.localIPv4Address() ?? "127.0.0.1"
        return "http://\(host):\(activePort)/display"
    }

    public static func generateToken() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var rng = SystemRandomNumberGenerator()
        let raw = (0..<12).map { _ in chars[Int.random(in: 0..<chars.count, using: &rng)] }
        return "\(String(raw[0..<4]))-\(String(raw[4..<8]))-\(String(raw[8..<12]))"
    }

    public static func generateDistinctToken(excluding excluded: String) -> String {
        var candidate = generateToken()
        while candidate == excluded {
            candidate = generateToken()
        }
        return candidate
    }

    public func regenerateToken() {
        let fresh = Self.generateToken()
        let freshDisplay = Self.generateDistinctToken(excluding: fresh)
        activeToken = fresh
        activeDisplayToken = freshDisplay
        saveTokens()
    }

    /// Registers a lightweight telemetry observer while authenticated Living-Room Display clients are polling,
    /// guarded by `serverGeneration` so stale callbacks arriving after `stop()` or restart can never reactivate telemetry.
    internal func noteDisplayActivity(
        for appState: AppState,
        generation: UInt64,
        idleTimeoutNanoseconds: UInt64 = 15_000_000_000
    ) {
        guard isRunning, generation == serverGeneration else { return }
        if displayTelemetryAppState !== appState {
            releaseDisplayTelemetrySubscription()
        }
        if displayTelemetryToken == nil {
            displayTelemetryToken = appState.playbackEngine.telemetryTap.distributor.addObserver { _ in }
            displayTelemetryAppState = appState
        }
        displayTelemetryIdleTask?.cancel()
        displayTelemetryIdleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: idleTimeoutNanoseconds)
            guard !Task.isCancelled, let self, self.serverGeneration == generation else { return }
            self.releaseDisplayTelemetrySubscription()
        }
    }

    internal func releaseDisplayTelemetrySubscription() {
        displayTelemetryIdleTask?.cancel()
        displayTelemetryIdleTask = nil
        if let token = displayTelemetryToken, let appState = displayTelemetryAppState {
            appState.playbackEngine.telemetryTap.distributor.removeObserver(token)
        }
        displayTelemetryToken = nil
        displayTelemetryAppState = nil
    }

    private final class WeakAppStateBox: @unchecked Sendable {
        weak var value: AppState?
        init(_ value: AppState) { self.value = value }
    }

    public func start(appState: AppState, port: UInt16 = RemoteControlConstants.defaultPort) async throws -> UInt16 {
        stop()
        serverGeneration &+= 1
        let activeGeneration = serverGeneration
        loadTokensIfNeeded()
        let token = activeToken
        let displayToken = activeDisplayToken
        let appStateBox = WeakAppStateBox(appState)

        let handlers = MacRemoteControlHandlers(
            fetchStatus: {
                await MainActor.run {
                    guard let appState = appStateBox.value else { return RemoteNowPlayingSnapshot() }
                    return Self.snapshot(from: appState)
                }
            },
            searchLibrary: { query in
                guard let library = await MainActor.run(body: { () -> (tracks: [Track], database: LibraryDatabase)? in
                    guard let appState = appStateBox.value else { return nil }
                    return (appState.allTracks, appState.database)
                }) else { return [] }
                return await Self.searchResults(for: query, in: library.tracks, database: library.database)
            },
            executeCommand: { command in
                await MainActor.run {
                    guard let appState = appStateBox.value else { return RemoteNowPlayingSnapshot() }
                    switch command.action {
                    case .togglePlayPause:
                        appState.answerPress(.toggle)
                    case .play:
                        appState.answerPress(.play)
                    case .pause:
                        appState.answerPress(.pause)
                    case .next:
                        Task { await appState.nextTrack() }
                    case .previous:
                        Task { await appState.previousTrack() }
                    case .seek:
                        if let secs = command.seconds { appState.seek(to: secs) }
                    case .setVolume:
                        if let v = command.volume { appState.setVolume(max(0, min(1, v))) }
                    case .toggleMute:
                        appState.toggleMute()
                    case .toggleShuffle:
                        appState.shuffleMode = (appState.shuffleMode == .off) ? .tracks : .off
                    case .cycleRepeat:
                        switch appState.repeatMode {
                        case .off: appState.repeatMode = .all
                        case .all: appState.repeatMode = .one
                        case .one: appState.repeatMode = .off
                        }
                    case .playTrack:
                        if let id = command.trackID {
                            Task {
                                guard let track = await appState.resolveFullTracks(ids: [id]).first else { return }
                                await appState.playTrack(track)
                            }
                        }
                    case .enqueueNext:
                        if let id = command.trackID {
                            Task { appState.playNext(await appState.resolveFullTracks(ids: [id])) }
                        }
                    }
                    return Self.snapshot(from: appState)
                }
            },
            fetchCurrentArtwork: {
                let target: (hash: String, filePath: String, database: LibraryDatabase, cache: ArtworkImageCache)? = await MainActor.run {
                    guard let appState = appStateBox.value,
                          !appState.isRadioPlayingInMenuBar,
                          let track = appState.currentTrack,
                          let hash = Self.nonEmptyOrNil(track.artworkHash) else { return nil }
                    return (hash, track.filePath, appState.database, appState.artworkCache)
                }
                guard let target else { return nil }

                if let cached = await MainActor.run(body: { target.cache.cachedRawData(hash: target.hash) }), !cached.isEmpty {
                    let mime = Self.sniffArtworkMimeType(data: cached)
                    return (data: cached, mimeType: mime, etag: target.hash)
                }

                if let art = try? await target.database.fetchArtwork(hash: target.hash), !art.data.isEmpty {
                    await MainActor.run { target.cache.store(hash: target.hash, data: art.data) }
                    let mime = Self.nonEmptyOrNil(art.mimeType) ?? Self.sniffArtworkMimeType(data: art.data)
                    return (data: art.data, mimeType: mime, etag: target.hash)
                }

                let filePath = target.filePath
                let extracted = await Task.detached(priority: .utility) {
                    await FileReading.run { try? MetadataIO.extractArtworks(from: URL(fileURLWithPath: filePath)).first }
                }.value
                if let embedded = extracted, !embedded.data.isEmpty {
                    await MainActor.run { target.cache.store(hash: target.hash, data: embedded.data) }
                    let mime = Self.nonEmptyOrNil(embedded.mimeType) ?? Self.sniffArtworkMimeType(data: embedded.data)
                    return (data: embedded.data, mimeType: mime, etag: target.hash)
                }
                return nil
            },
            onDisplayActivity: { [weak self] in
                await { @MainActor [weak self] in
                    guard let self, let appState = appStateBox.value else { return }
                    self.noteDisplayActivity(for: appState, generation: activeGeneration)
                }()
            }
        )

        let srv = MacRemoteControlServer(handlers: handlers)
        srv.onUnexpectedStop = { [weak self, weak srv] error in
            Task { @MainActor in
                guard let self, let srv, self.server === srv else { return }
                self.stop()
                self.lastError = Self.explanation(of: error, port: port)
            }
        }
        self.pendingServer = srv
        self.lastError = nil
        let bound: UInt16
        do {
            bound = try await srv.start(configuration: .init(port: port, sharedToken: token, displayToken: displayToken))
        } catch {
            if self.pendingServer === srv {
                self.pendingServer = nil
                self.lastError = Self.explanation(of: error, port: port)
            }
            throw error
        }
        if let hook = onAfterServerStartAwaitForTesting {
            await hook()
        }
        guard !Task.isCancelled, self.serverGeneration == activeGeneration, self.pendingServer === srv else {
            srv.stop()
            if self.pendingServer === srv {
                self.pendingServer = nil
            }
            throw CancellationError()
        }
        self.pendingServer = nil
        self.server = srv
        self.isRunning = true
        self.activePort = bound
        self.lastStatusMessage = String(localized: "Ready for iPhone/iPad Remote on port \(String(bound))")
        return bound
    }

    public func stop() {
        serverGeneration &+= 1
        releaseDisplayTelemetrySubscription()
        pendingServer?.stop()
        pendingServer = nil
        server?.stop()
        server = nil
        isRunning = false
        activePort = 0
        lastStatusMessage = nil
    }

    private static func explanation(of error: Error, port: UInt16) -> String {
        if case NWError.posix(.EADDRINUSE) = error {
            return String(localized: "Port \(String(port)) is already used by another app. Choose another port and turn Remote Control on again.")
        }
        return String(localized: "Remote Control stopped: \(error.plainText)")
    }

    /// `tracks` is empty while the rows of a large library stay in the database.
    nonisolated static func searchResults(for query: String, in tracks: [Track], database: LibraryDatabase) async -> [RemoteQueueItem] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches: [Track]
        if tracks.isEmpty {
            matches = (try? await database.searchTracks(query: words, limit: 40)) ?? []
        } else if words.isEmpty {
            matches = Array(tracks.prefix(40))
        } else {
            matches = Array(tracks.lazy.filter { track in
                [track.title, track.artistDisplay, track.album].contains { $0.localizedCaseInsensitiveContains(words) }
            }.prefix(40))
        }
        return matches.map(toQueueItem)
    }

    static func snapshot(from appState: AppState) -> RemoteNowPlayingSnapshot {
        // The radio is heard instead of the song that was paused for it. That song was shown as paused, and its Play button
        // ended the radio.
        let isRadio = appState.isRadioPlayingInMenuBar
        let radio = appState.internetRadioPlayer
        let track = isRadio ? nil : appState.currentTrack
        let queueItems = appState.queueTrackIDs.prefix(25).compactMap { appState.queuedTrack(for: $0).map(toQueueItem) }
        let upNextTrack = isRadio ? nil : appState.upcomingQueueItems(limit: 1).first?.track

        let signalPathSummary: String? = {
            guard let track else { return nil }
            let src = appState.signalPath.sourceSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            let out = appState.signalPath.outputSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !src.isEmpty && !out.isEmpty {
                return "\(src) → \(out)"
            }
            if !src.isEmpty { return src }
            return nonEmptyOrNil(track.formatBadge)
        }()

        let lyrics = appState.lyricsOfShownSongIfLoaded()
        let telemetry = appState.playbackEngine.telemetryTap.distributor.latestSnapshot
        let hasLiveTelemetry = (track != nil && appState.playbackStatus != .stopped && telemetry.isAvailable && !appState.isBlindTestRunning)
        let shortTermLUFS: Double? = (hasLiveTelemetry && telemetry.shortTermLUFS > -69.5)
            ? Double(telemetry.shortTermLUFS)
            : nil
        let phaseCorrelation: Double? = hasLiveTelemetry
            ? max(-1.0, min(1.0, Double(telemetry.phaseCorrelation)))
            : nil

        return RemoteNowPlayingSnapshot(
            hostName: Host.current().localizedName ?? "SonoKeep Mac",
            trackID: track?.id,
            title: track?.displayTitle ?? (isRadio ? radio.shownTitle : nil) ?? String(localized: "Not Playing"),
            artist: track?.artistDisplay ?? (isRadio ? radio.shownArtist : ""),
            album: track?.album ?? "",
            formatBadge: track?.formatBadge ?? "",
            signalPathBadge: appState.signalPath.badge.rawValue,
            isPlaying: isRadio || appState.playbackStatus == .playing,
            elapsedSeconds: isRadio ? 0 : appState.playbackProgress.currentTimeSeconds,
            durationSeconds: isRadio ? 0 : appState.playbackProgress.durationSeconds,
            volume: appState.shownVolume,
            isMuted: appState.isMuted,
            shuffleEnabled: appState.shuffleMode != .off,
            repeatMode: appState.repeatMode.rawValue,
            queue: queueItems,
            updatedAt: Date(),
            year: track?.year,
            signalPathSummary: signalPathSummary,
            shortTermLUFS: shortTermLUFS,
            phaseCorrelation: phaseCorrelation,
            dynamicRangeDR: track?.dynamicRangeDR.map(Double.init),
            lyricsSyncedLRC: nonEmptyOrNil(lyrics?.syncedLRC ?? track?.lyricsSyncedLRC).map {
                LyricsManager.addingOffset(appState.lyricsSyncOffsetSeconds, to: $0)
            },
            lyricsPlain: nonEmptyOrNil(lyrics?.plainText ?? track?.lyricsPlain),
            upNextTitle: upNextTrack?.displayTitle,
            upNextArtist: nonEmptyOrNil(upNextTrack?.artistDisplay),
            artworkHash: nonEmptyOrNil(track?.artworkHash)
        )
    }

    nonisolated private static func nonEmptyOrNil(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    nonisolated private static func sniffArtworkMimeType(data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return "image/png"
        }
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return "image/jpeg"
        }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return "image/webp"
        }
        if bytes.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
            return "image/gif"
        }
        return "image/jpeg"
    }

    static func localIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var preferredEn0: String?
        var preferredEnOther: String?
        var fallback: String?

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback, let addr = current.pointee.ifa_addr else { continue }
            guard addr.pointee.sa_family == UInt8(AF_INET) else { continue }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(cString: hostname)
            if ip.hasPrefix("169.254.") || ip == "127.0.0.1" { continue }

            let name = String(cString: current.pointee.ifa_name)
            if name == "en0" {
                preferredEn0 = ip
                break
            } else if name.hasPrefix("en"), preferredEnOther == nil {
                preferredEnOther = ip
            } else if fallback == nil {
                fallback = ip
            }
        }
        return preferredEn0 ?? preferredEnOther ?? fallback
    }

    nonisolated private static func toQueueItem(_ t: Track) -> RemoteQueueItem {
        RemoteQueueItem(
            id: t.id,
            title: t.displayTitle,
            artist: t.artistDisplay,
            album: t.album,
            durationSeconds: t.durationSeconds,
            formatBadge: t.formatBadge
        )
    }
}

extension InternetRadioPlayer {
    /// What a remote control shows: the song that is announced, or the station.
    var shownTitle: String? { liveTitle.isEmpty ? activeStation?.name : liveTitle }
    var shownArtist: String { liveArtist.isEmpty ? String(localized: "Live Radio") : liveArtist }
}

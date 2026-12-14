import Foundation
import SonoKeepCore
import SonoKeepIntegrations

/// Opt-in Local LAN Remote Control Server Coordinator for macOS ("SonoKeep Remote").
/// Strictly off by default so SonoKeep opens zero sockets unless explicitly enabled by the user.
@MainActor
public final class MacRemoteControlCoordinator: ObservableObject {
    public static let shared = MacRemoteControlCoordinator()

    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var activePort: UInt16 = 0
    @Published public private(set) var activeToken: String = ""
    @Published public private(set) var lastStatusMessage: String?

    private var server: MacRemoteControlServer?

    public init() {
        if let saved = UserDefaults.standard.string(forKey: Self.tokenDefaultsKey), !saved.isEmpty {
            self.activeToken = saved
        } else {
            self.activeToken = Self.generateToken()
            UserDefaults.standard.set(self.activeToken, forKey: Self.tokenDefaultsKey)
        }
    }

    private static let tokenDefaultsKey = "audio.sonokeep.remoteControlToken.v1"

    public static func generateToken() -> String {
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var rng = SystemRandomNumberGenerator()
        let raw = (0..<12).map { _ in chars[Int.random(in: 0..<chars.count, using: &rng)] }
        return "\(String(raw[0..<4]))-\(String(raw[4..<8]))-\(String(raw[8..<12]))"
    }

    public func regenerateToken() {
        let fresh = Self.generateToken()
        activeToken = fresh
        UserDefaults.standard.set(fresh, forKey: Self.tokenDefaultsKey)
    }

    private final class WeakAppStateBox: @unchecked Sendable {
        weak var value: AppState?
        init(_ value: AppState) { self.value = value }
    }

    public func start(appState: AppState, port: UInt16 = RemoteControlConstants.defaultPort) async throws -> UInt16 {
        stop()
        let token = activeToken.isEmpty ? Self.generateToken() : activeToken
        activeToken = token
        let appStateBox = WeakAppStateBox(appState)

        let handlers = MacRemoteControlHandlers(
            fetchStatus: {
                await MainActor.run {
                    guard let appState = appStateBox.value else { return RemoteNowPlayingSnapshot() }
                    return Self.snapshot(from: appState)
                }
            },
            searchLibrary: { query in
                await MainActor.run {
                    guard let appState = appStateBox.value else { return [] }
                    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let matches: [Track]
                    if q.isEmpty {
                        matches = Array(appState.allTracks.prefix(40))
                    } else {
                        matches = appState.allTracks.filter { t in
                            t.title.lowercased().contains(q)
                                || t.artistDisplay.lowercased().contains(q)
                                || t.album.lowercased().contains(q)
                        }
                    }
                    return matches.prefix(40).map(Self.toQueueItem)
                }
            },
            executeCommand: { command in
                await MainActor.run {
                    guard let appState = appStateBox.value else { return RemoteNowPlayingSnapshot() }
                    switch command.action {
                    case .togglePlayPause:
                        appState.togglePlayPause()
                    case .play:
                        if appState.playbackStatus != .playing { appState.togglePlayPause() }
                    case .pause:
                        if appState.playbackStatus == .playing { appState.togglePlayPause() }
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
                        if let tid = command.trackID, let track = appState.allTracks.first(where: { $0.id == tid }) {
                            Task { await appState.playTrack(track) }
                        }
                    case .enqueueNext:
                        if let tid = command.trackID, let track = appState.allTracks.first(where: { $0.id == tid }) {
                            appState.playNext([track])
                        }
                    }
                    return Self.snapshot(from: appState)
                }
            }
        )

        let srv = MacRemoteControlServer(handlers: handlers)
        let bound = try await srv.start(configuration: .init(port: port, sharedToken: token))
        self.server = srv
        self.isRunning = true
        self.activePort = bound
        self.lastStatusMessage = "Ready for iPhone/iPad Remote on port \(bound)"
        return bound
    }

    public func stop() {
        server?.stop()
        server = nil
        isRunning = false
        activePort = 0
        lastStatusMessage = nil
    }

    private static func snapshot(from appState: AppState) -> RemoteNowPlayingSnapshot {
        let track = appState.currentTrack
        let queueItems = appState.queueTrackIDs.prefix(25).compactMap { id in
            appState.allTracks.first(where: { $0.id == id }).map(toQueueItem)
        }
        return RemoteNowPlayingSnapshot(
            hostName: Host.current().localizedName ?? "SonoKeep Mac",
            trackID: track?.id,
            title: track?.displayTitle ?? "Not Playing",
            artist: track?.artistDisplay ?? "",
            album: track?.album ?? "",
            formatBadge: track?.formatBadge ?? "",
            signalPathBadge: appState.signalPath.badge.rawValue,
            isPlaying: appState.playbackStatus == .playing,
            elapsedSeconds: appState.playbackProgress.currentTimeSeconds,
            durationSeconds: appState.playbackProgress.durationSeconds,
            volume: appState.volume,
            isMuted: appState.isMuted,
            shuffleEnabled: appState.shuffleMode != .off,
            repeatMode: appState.repeatMode.rawValue,
            queue: queueItems,
            updatedAt: Date()
        )
    }

    private static func toQueueItem(_ t: Track) -> RemoteQueueItem {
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

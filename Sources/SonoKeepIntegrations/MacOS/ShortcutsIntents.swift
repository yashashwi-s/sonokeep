#if os(macOS)
import AppIntents
import Foundation
import SonoKeepCore

// MARK: - Live App Command Bridge

/// Snapshot of the currently playing or paused track exposed to Shortcuts, AppleScript, and external integrations.
public struct NowPlayingSnapshot: Codable, Sendable, Equatable, Hashable {
    public let trackID: UUID?
    public let title: String
    public let artist: String
    public let album: String
    public let durationSeconds: Double
    public let elapsedSeconds: Double
    public let rating: Int
    public let isLoved: Bool
    public let status: PlaybackStatus

    public init(
        trackID: UUID? = nil,
        title: String = "",
        artist: String = "",
        album: String = "",
        durationSeconds: Double = 0,
        elapsedSeconds: Double = 0,
        rating: Int = 0,
        isLoved: Bool = false,
        status: PlaybackStatus = .stopped
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.elapsedSeconds = elapsedSeconds
        self.rating = rating
        self.isLoved = isLoved
        self.status = status
    }

    public var formattedSummary: String {
        guard status != .stopped, !title.isEmpty else {
            return String(localized: "Nothing is playing in SonoKeep right now.")
        }
        let isPaused = status == .paused
        if !artist.isEmpty && !album.isEmpty {
            return isPaused
                ? String(localized: "Paused on \(title) by \(artist) from \(album).")
                : String(localized: "Now playing \(title) by \(artist) from \(album).")
        } else if !artist.isEmpty {
            return isPaused
                ? String(localized: "Paused on \(title) by \(artist).")
                : String(localized: "Now playing \(title) by \(artist).")
        }
        return isPaused ? String(localized: "Paused on \(title).") : String(localized: "Now playing \(title).")
    }
}

/// Lightweight search hit summary returned across Shortcuts, AppleScript, and URL routing.
public struct SearchResultSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: UUID
    public let title: String
    public let artist: String
    public let album: String

    public init(id: UUID, title: String, artist: String, album: String) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
    }

    public var displayLine: String {
        if !artist.isEmpty && !album.isEmpty {
            return "\(title) - \(artist) (\(album))"
        } else if !artist.isEmpty {
            return "\(title) - \(artist)"
        }
        return title
    }
}

/// Delegate implemented by `SonoKeepApp` at launch so Shortcuts, AppleScript, Global Hotkeys,
/// and the `sonokeep://` URL router control the live playback engine and library seamlessly.
@MainActor
public protocol SonoKeepAppCommandDelegate: AnyObject {
    func handlePlayPause() async
    func handlePlay() async
    func handlePause() async
    func handleStop() async
    func handleNextTrack() async
    func handlePreviousTrack() async
    func handlePlayTrack(id: UUID) async -> Bool
    func handleOpenPlaylist(id: UUID) async -> Bool
    func handlePlayPlaylist(named name: String) async -> Bool
    func handleOpenAlbum(artist: String?, album: String) async
    func handleSearch(query: String) async -> [SearchResultSummary]
    func handleRateTrack(id: UUID?, rating: Int) async -> Bool
    func handleToggleLoveCurrentTrack() async -> Bool
    func handleSetTrackLoved(id: UUID?, isLoved: Bool) async -> Bool
    func handleSeek(toSeconds seconds: Double) async
    func handleToggleMiniPlayer() async
    func handleOpenCommandPalette() async
    func handleStartRadio() async
    func handleOpenInbox() async
    func handleShowYearInReview() async
    func currentNowPlayingSnapshot() async -> NowPlayingSnapshot
}

public extension SonoKeepAppCommandDelegate {
    func handleStartRadio() async {}
    func handleOpenInbox() async {}
    func handleShowYearInReview() async {}
    func handleSetTrackLoved(id: UUID?, isLoved: Bool) async -> Bool {
        let snap = await currentNowPlayingSnapshot()
        if let targetID = id, targetID != snap.trackID {
            return false
        }
        if snap.isLoved != isLoved {
            return await handleToggleLoveCurrentTrack()
        }
        return snap.trackID != nil
    }

    func handleSeek(toSeconds seconds: Double) async {}
}

/// Errors surfaced when invoking app commands via Shortcuts or automation.
public enum AppCommandBridgeError: Error, LocalizedError, Sendable {
    case appDelegateUnavailable
    case playlistNotFound(String)
    case noCurrentTrack
    case invalidRating(Int)

    public var errorDescription: String? {
        switch self {
        case .appDelegateUnavailable:
            return String(localized: "SonoKeep is still starting. Try again in a moment.")
        case .playlistNotFound(let name):
            return String(localized: "There is no playlist named “\(name)”.")
        case .noCurrentTrack:
            return String(localized: "Nothing is playing in SonoKeep right now.")
        case .invalidRating:
            return String(localized: "Choose a rating from 0 to 5 stars.")
        }
    }
}

/// Central `@MainActor` singleton command router connecting AppIntents, AppleScript,
/// Carbon global hotkeys, and `sonokeep://` URL scheme commands to the live application.
@MainActor
public final class AppCommandBridge {
    public static let shared = AppCommandBridge()

    public weak var delegate: (any SonoKeepAppCommandDelegate)?

    /// How long a command waits for the library to open. macOS starts SonoKeep in the background for a
    /// shortcut or a script and hands the command over right away.
    public var startupPatience: Duration = .seconds(10)

    public init(delegate: (any SonoKeepAppCommandDelegate)? = nil) {
        self.delegate = delegate
    }

    private func requireDelegate() async throws -> any SonoKeepAppCommandDelegate {
        let clock = ContinuousClock()
        let deadline = clock.now + startupPatience
        while true {
            if let delegate { return delegate }
            guard clock.now < deadline else { throw AppCommandBridgeError.appDelegateUnavailable }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    public func playPause() async throws {
        try await requireDelegate().handlePlayPause()
    }

    public func play() async throws {
        try await requireDelegate().handlePlay()
    }

    public func pause() async throws {
        try await requireDelegate().handlePause()
    }

    public func stop() async throws {
        try await requireDelegate().handleStop()
    }

    public func nextTrack() async throws {
        try await requireDelegate().handleNextTrack()
    }

    public func previousTrack() async throws {
        try await requireDelegate().handlePreviousTrack()
    }

    @discardableResult
    public func playTrack(id: UUID) async throws -> Bool {
        try await requireDelegate().handlePlayTrack(id: id)
    }

    @discardableResult
    public func openPlaylist(id: UUID) async throws -> Bool {
        try await requireDelegate().handleOpenPlaylist(id: id)
    }

    public func playPlaylist(named name: String) async throws {
        let found = try await requireDelegate().handlePlayPlaylist(named: name)
        if !found {
            throw AppCommandBridgeError.playlistNotFound(name)
        }
    }

    public func openAlbum(artist: String?, album: String) async throws {
        try await requireDelegate().handleOpenAlbum(artist: artist, album: album)
    }

    public func search(query: String) async throws -> [SearchResultSummary] {
        try await requireDelegate().handleSearch(query: query)
    }

    @discardableResult
    public func rateTrack(id: UUID? = nil, rating: Int) async throws -> Bool {
        guard (0...100).contains(rating) else {
            throw AppCommandBridgeError.invalidRating(rating)
        }
        let ok = try await requireDelegate().handleRateTrack(id: id, rating: rating)
        if !ok && id == nil {
            throw AppCommandBridgeError.noCurrentTrack
        }
        return ok
    }

    @discardableResult
    public func toggleLoveCurrentTrack() async throws -> Bool {
        try await requireDelegate().handleToggleLoveCurrentTrack()
    }

    @discardableResult
    public func setTrackLoved(id: UUID? = nil, isLoved: Bool) async throws -> Bool {
        let ok = try await requireDelegate().handleSetTrackLoved(id: id, isLoved: isLoved)
        if !ok && id == nil {
            throw AppCommandBridgeError.noCurrentTrack
        }
        return ok
    }

    public func seek(toSeconds seconds: Double) async throws {
        try await requireDelegate().handleSeek(toSeconds: max(0.0, seconds))
    }

    public func toggleMiniPlayer() async throws {
        try await requireDelegate().handleToggleMiniPlayer()
    }

    public func openCommandPalette() async throws {
        try await requireDelegate().handleOpenCommandPalette()
    }

    public func startRadio() async throws {
        try await requireDelegate().handleStartRadio()
    }

    public func openInbox() async throws {
        try await requireDelegate().handleOpenInbox()
    }

    public func showYearInReview() async throws {
        try await requireDelegate().handleShowYearInReview()
    }

    public func nowPlayingSnapshot() async throws -> NowPlayingSnapshot {
        try await requireDelegate().currentNowPlayingSnapshot()
    }
}

// MARK: - Native macOS AppIntents (Shortcuts)

public struct PlayPauseSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Play or Pause SonoKeep"
    public static var description = IntentDescription("Toggles playback between playing and paused in SonoKeep.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await AppCommandBridge.shared.playPause()
        let snapshot = try await AppCommandBridge.shared.nowPlayingSnapshot()
        return .result(dialog: IntentDialog(stringLiteral: snapshot.formattedSummary))
    }
}

public struct NextTrackSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Next Track in SonoKeep"
    public static var description = IntentDescription("Skips to the next track in the playback queue.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await AppCommandBridge.shared.nextTrack()
        let snapshot = try await AppCommandBridge.shared.nowPlayingSnapshot()
        return .result(dialog: IntentDialog(stringLiteral: snapshot.formattedSummary))
    }
}

public struct PreviousTrackSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Previous Track in SonoKeep"
    public static var description = IntentDescription("Returns to the previous track or restarts the current track.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await AppCommandBridge.shared.previousTrack()
        let snapshot = try await AppCommandBridge.shared.nowPlayingSnapshot()
        return .result(dialog: IntentDialog(stringLiteral: snapshot.formattedSummary))
    }
}

public struct GetNowPlayingSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Get Now Playing in SonoKeep"
    public static var description = IntentDescription("Returns the title, artist, album, and state of the currently playing track.")
    public static var openAppWhenRun: Bool = false

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let snapshot = try await AppCommandBridge.shared.nowPlayingSnapshot()
        let summary = snapshot.formattedSummary
        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }
}

public struct SearchLibrarySonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Search SonoKeep Library"
    public static var description = IntentDescription("Searches the local SonoKeep library and returns matching tracks.")
    public static var openAppWhenRun: Bool = false

    @Parameter(title: "Query")
    public var query: String

    public init() {}

    public init(query: String) {
        self.query = query
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let results = try await AppCommandBridge.shared.search(query: query)
        let lines = results.map(\.displayLine)
        let dialogText: String
        if lines.isEmpty {
            dialogText = String(localized: "No tracks match “\(query)”.")
        } else if lines.count == 1 {
            dialogText = String(localized: "One track matches “\(query)”.")
        } else {
            dialogText = String(localized: "\(lines.count) tracks match “\(query)”.")
        }
        return .result(value: lines, dialog: IntentDialog(stringLiteral: dialogText))
    }
}

public struct PlayPlaylistSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Play Playlist in SonoKeep"
    public static var description = IntentDescription("Starts playing a manual or smart playlist by name.")
    public static var openAppWhenRun: Bool = false

    @Parameter(title: "Playlist Name")
    public var playlistName: String

    public init() {}

    public init(playlistName: String) {
        self.playlistName = playlistName
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await AppCommandBridge.shared.playPlaylist(named: playlistName)
        return .result(dialog: IntentDialog(stringLiteral: String(localized: "Playing the playlist “\(playlistName)”.")))
    }
}

public struct RateCurrentTrackSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Rate Current Track in SonoKeep"
    public static var description = IntentDescription("Sets a 0 to 5 star rating on the currently playing track.")
    public static var openAppWhenRun: Bool = false

    @Parameter(title: "Stars", default: 5, inclusiveRange: (0, 5))
    public var stars: Int

    public init() {}

    public init(stars: Int) {
        self.stars = stars
    }

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        guard (0...5).contains(stars) else {
            throw AppCommandBridgeError.invalidRating(stars)
        }
        let rating100 = stars * 20
        try await AppCommandBridge.shared.rateTrack(id: nil, rating: rating100)
        let answer: String
        switch stars {
        case 0: answer = String(localized: "Removed the rating.")
        case 1: answer = String(localized: "Rated with one star.")
        default: answer = String(localized: "Rated with \(stars) stars.")
        }
        return .result(dialog: IntentDialog(stringLiteral: answer))
    }
}

public struct StartRadioSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Start Radio in SonoKeep"
    public static var description = IntentDescription("Opens SonoKeep Radio seeded from the current or selected track.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await AppCommandBridge.shared.startRadio()
        return .result(dialog: IntentDialog(stringLiteral: String(localized: "Started Radio.")))
    }
}

public struct OpenInboxSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Open SonoKeep Inbox"
    public static var description = IntentDescription("Opens the New Music Inbox for reviewing and filing incoming albums.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await AppCommandBridge.shared.openInbox()
        return .result(dialog: IntentDialog(stringLiteral: String(localized: "Opened the Inbox.")))
    }
}

public struct ShowYearInReviewSonoKeepIntent: AppIntent {
    public static var title: LocalizedStringResource = "Show Year in Review in SonoKeep"
    public static var description = IntentDescription("Opens your local Year in Review report in SonoKeep Insights.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await AppCommandBridge.shared.showYearInReview()
        return .result(dialog: IntentDialog(stringLiteral: String(localized: "Opened Year in Review.")))
    }
}

/// Lightweight JSON snapshot written to the shared app data directory for WidgetKit readiness.
public struct SharedNowPlayingSnapshot: Codable, Sendable, Equatable {
    public let trackID: UUID?
    public let title: String
    public let artist: String
    public let album: String
    public let formatSummary: String
    public let isPlaying: Bool
    public let elapsedSeconds: Double
    public let durationSeconds: Double
    public let artworkHash: String?
    public let updatedAt: Date

    public init(
        trackID: UUID?,
        title: String,
        artist: String,
        album: String,
        formatSummary: String,
        isPlaying: Bool,
        elapsedSeconds: Double,
        durationSeconds: Double,
        artworkHash: String?,
        updatedAt: Date = Date()
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.formatSummary = formatSummary
        self.isPlaying = isPlaying
        self.elapsedSeconds = elapsedSeconds
        self.durationSeconds = durationSeconds
        self.artworkHash = artworkHash
        self.updatedAt = updatedAt
    }

    public static func write(_ snapshot: SharedNowPlayingSnapshot, to directory: URL) {
        let targetURL = directory.appendingPathComponent("shared_now_playing.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: targetURL, options: .atomic)
    }
}

/// Registers built-in Shortcuts phrases for Siri and the macOS Shortcuts app.
public struct SonoKeepShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayPauseSonoKeepIntent(),
            phrases: [
                "Play or pause \(.applicationName)",
                "Pause \(.applicationName)",
                "Resume \(.applicationName)"
            ],
            shortTitle: "Play or Pause",
            systemImageName: "playpause.fill"
        )
        AppShortcut(
            intent: NextTrackSonoKeepIntent(),
            phrases: [
                "Skip to the next track in \(.applicationName)",
                "Next song in \(.applicationName)"
            ],
            shortTitle: "Next Track",
            systemImageName: "forward.fill"
        )
        AppShortcut(
            intent: PreviousTrackSonoKeepIntent(),
            phrases: [
                "Play the previous track in \(.applicationName)",
                "Previous song in \(.applicationName)"
            ],
            shortTitle: "Previous Track",
            systemImageName: "backward.fill"
        )
        AppShortcut(
            intent: GetNowPlayingSonoKeepIntent(),
            phrases: [
                "What's playing in \(.applicationName)",
                "What song is playing in \(.applicationName)"
            ],
            shortTitle: "Now Playing",
            systemImageName: "music.note"
        )
        AppShortcut(
            intent: SearchLibrarySonoKeepIntent(),
            phrases: [
                "Search \(.applicationName)",
                "Search my library in \(.applicationName)"
            ],
            shortTitle: "Search Library",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: PlayPlaylistSonoKeepIntent(),
            phrases: [
                "Play a playlist in \(.applicationName)"
            ],
            shortTitle: "Play Playlist",
            systemImageName: "music.note.list"
        )
        AppShortcut(
            intent: RateCurrentTrackSonoKeepIntent(),
            phrases: [
                "Rate this track in \(.applicationName)",
                "Rate the current song in \(.applicationName)"
            ],
            shortTitle: "Rate Track",
            systemImageName: "star.fill"
        )
        AppShortcut(
            intent: StartRadioSonoKeepIntent(),
            phrases: [
                "Start Radio in \(.applicationName)",
                "Play radio in \(.applicationName)"
            ],
            shortTitle: "Start Radio",
            systemImageName: "dot.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: OpenInboxSonoKeepIntent(),
            phrases: [
                "Open Inbox in \(.applicationName)",
                "Show new music inbox in \(.applicationName)"
            ],
            shortTitle: "Open Inbox",
            systemImageName: "tray"
        )
        AppShortcut(
            intent: ShowYearInReviewSonoKeepIntent(),
            phrases: [
                "Show Year in Review in \(.applicationName)",
                "Open listening report in \(.applicationName)"
            ],
            shortTitle: "Year in Review",
            systemImageName: "chart.bar"
        )
    }
}
#endif

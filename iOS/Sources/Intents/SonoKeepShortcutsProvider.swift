import AppIntents
import Foundation

/// Siri only understands "Play Kind of Blue in SonoKeep" when it was told the names. It is told again when the library
/// has changed and then been quiet for a while, so a long import or sync counts once.
@MainActor
final class SiriNames {
    static let shared = SiriNames()

    private var pending: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    func keepUpToDate() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .sonoKeepMobileLibraryDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tellSiri(after: 30) }
        }
        tellSiri(after: 15)
    }

    private func tellSiri(after seconds: Double) {
        pending?.cancel()
        pending = Task(priority: .utility) {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            SonoKeepAppShortcuts.updateAppShortcutParameters()
        }
    }
}

/// Registers Siri and Shortcuts voice phrases for SonoKeep playback actions.
public struct SonoKeepAppShortcuts: AppShortcutsProvider {
    public static var shortcutTileColor: ShortcutTileColor { .grayBlue }

    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayAlbumIntent(),
            phrases: [
                "Play \(\.$album) in \(.applicationName)",
                "Play album \(\.$album) in \(.applicationName)"
            ],
            shortTitle: "Play Album",
            systemImageName: "square.stack"
        )

        AppShortcut(
            intent: PlayPlaylistIntent(),
            phrases: [
                "Play \(\.$playlist) in \(.applicationName)",
                "Play playlist \(\.$playlist) in \(.applicationName)"
            ],
            shortTitle: "Play Playlist",
            systemImageName: "music.note.list"
        )

        AppShortcut(
            intent: PlayArtistIntent(),
            phrases: [
                "Play \(\.$artist) in \(.applicationName)",
                "Play artist \(\.$artist) in \(.applicationName)"
            ],
            shortTitle: "Play Artist",
            systemImageName: "music.mic"
        )

        AppShortcut(
            intent: TogglePlaybackIntent(),
            phrases: [
                "Pause \(.applicationName)",
                "Play or pause \(.applicationName)",
                "Resume \(.applicationName)"
            ],
            shortTitle: "Play or Pause",
            systemImageName: "playpause.fill"
        )

        AppShortcut(
            intent: SwitchSavedQueueIntent(),
            phrases: [
                "Switch queue in \(.applicationName)",
                "Switch to \(\.$savedQueue) in \(.applicationName)"
            ],
            shortTitle: "Switch Queue",
            systemImageName: "list.bullet.rectangle"
        )

        AppShortcut(
            intent: BookmarkCurrentTrackIntent(),
            phrases: [
                "Bookmark song in \(.applicationName)",
                "Drop a bookmark in \(.applicationName)"
            ],
            shortTitle: "Drop Bookmark",
            systemImageName: "bookmark.fill"
        )

        AppShortcut(
            intent: ToggleLoveCurrentTrackIntent(),
            phrases: [
                "Love this song in \(.applicationName)",
                "Favorite current song in \(.applicationName)"
            ],
            shortTitle: "Love Song",
            systemImageName: "heart.fill"
        )

        AppShortcut(
            intent: StartSleepTimerIntent(),
            phrases: [
                "Start sleep timer in \(.applicationName)",
                "Set sleep timer in \(.applicationName)"
            ],
            shortTitle: "Sleep Timer",
            systemImageName: "moon.zzz.fill"
        )

        AppShortcut(
            intent: ToggleEQBypassIntent(),
            phrases: [
                "Toggle EQ in \(.applicationName)",
                "Bypass equalizer in \(.applicationName)"
            ],
            shortTitle: "Toggle EQ",
            systemImageName: "slider.horizontal.3"
        )

        AppShortcut(
            intent: GetCurrentTrackInfoIntent(),
            phrases: [
                "What's playing in \(.applicationName)",
                "Current song info in \(.applicationName)"
            ],
            shortTitle: "Current Song Info",
            systemImageName: "info.circle"
        )
    }
}

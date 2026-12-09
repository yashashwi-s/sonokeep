import AppIntents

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
            systemImageName: "list.bullet.rectangle.stack"
        )
    }
}

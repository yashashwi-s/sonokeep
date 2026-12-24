import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Control Center State & Provider

@available(iOS 18.0, *)
struct SonoKeepPlaybackControlState: Sendable {
    let isPlaying: Bool
    let isLoved: Bool
    let isEQBypassed: Bool
    let title: String
    let hasActiveTrack: Bool
}

@available(iOS 18.0, *)
struct SonoKeepPlaybackControlProvider: ControlValueProvider {
    var previewValue: SonoKeepPlaybackControlState {
        SonoKeepPlaybackControlState(
            isPlaying: false,
            isLoved: false,
            isEQBypassed: false,
            title: "SonoKeep",
            hasActiveTrack: false
        )
    }

    func currentValue() async throws -> SonoKeepPlaybackControlState {
        let snapshot = WidgetNowPlayingSnapshot.load()
        let eqBypassed = UserDefaults(suiteName: MobileAppGroup.identifier)?
            .bool(forKey: WidgetCommandDispatcher.eqBypassDefaultsKey) ?? false
        return SonoKeepPlaybackControlState(
            isPlaying: snapshot.isPlaying,
            isLoved: snapshot.isLoved,
            isEQBypassed: eqBypassed,
            title: snapshot.hasActiveTrack && !snapshot.isPrivacyRedacted ? snapshot.displayTitle : "SonoKeep",
            hasActiveTrack: snapshot.hasActiveTrack
        )
    }
}

// MARK: - Control Center Controls

@available(iOS 18.0, *)
struct SonoKeepPlaybackControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.playback"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: Self.kind,
            provider: SonoKeepPlaybackControlProvider()
        ) { state in
            ControlWidgetToggle(
                "Play or Pause",
                isOn: state.isPlaying,
                action: SetSonoKeepPlaybackControlIntent()
            ) { isPlaying in
                Label(
                    state.hasActiveTrack ? state.title : "SonoKeep",
                    systemImage: isPlaying ? "pause.fill" : "play.fill"
                )
            }
        }
        .displayName("Play or Pause")
        .description("Play or pause music in SonoKeep.")
    }
}

@available(iOS 18.0, *)
struct SonoKeepOpenControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.open"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenSonoKeepControlIntent()) {
                Label("SonoKeep", systemImage: "music.note")
            }
        }
        .displayName("SonoKeep")
        .description("Open SonoKeep.")
    }
}

@available(iOS 18.0, *)
struct SonoKeepNextTrackControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.next"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: NextTrackWidgetIntent()) {
                Label("Next Song", systemImage: "forward.fill")
            }
        }
        .displayName("Next Song")
        .description("Skip to the next song in SonoKeep.")
    }
}

@available(iOS 18.0, *)
struct SonoKeepPreviousTrackControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.previous"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: PreviousTrackWidgetIntent()) {
                Label("Previous Song", systemImage: "backward.fill")
            }
        }
        .displayName("Previous Song")
        .description("Go back to the previous song in SonoKeep.")
    }
}

@available(iOS 18.0, *)
struct SonoKeepResumeQueueControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.resumeQueue"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ResumeSavedQueueWidgetIntent()) {
                Label("Resume Queue", systemImage: "play.square.stack")
            }
        }
        .displayName("Resume Queue")
        .description("Resume a saved SonoKeep queue.")
    }
}

@available(iOS 18.0, *)
struct SonoKeepLoveTrackControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.love"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: SonoKeepPlaybackControlProvider()) { state in
            ControlWidgetButton(action: LoveCurrentTrackWidgetIntent()) {
                Label(state.isLoved ? "Remove from Loved" : "Love Song", systemImage: state.isLoved ? "heart.fill" : "heart")
            }
        }
        .displayName("Love Song")
        .description("Add or remove the current song from Loved.")
    }
}

@available(iOS 18.0, *)
struct SonoKeepBookmarkControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.bookmark"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: BookmarkCurrentTrackWidgetIntent()) {
                Label("Drop Bookmark", systemImage: "bookmark.fill")
            }
        }
        .displayName("Drop Bookmark")
        .description("Bookmark the current playback position in SonoKeep.")
    }
}

@available(iOS 18.0, *)
struct SonoKeepEQBypassControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.eqBypass"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: SonoKeepPlaybackControlProvider()) { state in
            ControlWidgetToggle(
                "EQ Bypass",
                isOn: state.isEQBypassed,
                action: SetEQBypassControlIntent()
            ) { isBypassed in
                Label(
                    isBypassed ? "EQ Bypassed" : "EQ Active",
                    systemImage: isBypassed ? "slider.horizontal.below.rectangle" : "slider.horizontal.3"
                )
            }
        }
        .displayName("Toggle EQ Bypass")
        .description("Bypass or re-enable SonoKeep's equalizer from Control Center.")
    }
}

@available(iOS 18.0, *)
struct SonoKeepConfiguredTargetState: Sendable {
    let title: String
    let systemImage: String
    let targetKind: String?
    let targetIdentifier: String?
}

@available(iOS 18.0, *)
struct SonoKeepConfiguredTargetProvider: AppIntentControlValueProvider {
    func previewValue(configuration: ConfigurePlaybackTargetControlIntent) -> SonoKeepConfiguredTargetState {
        if let target = configuration.target {
            return SonoKeepConfiguredTargetState(
                title: target.title,
                systemImage: target.systemImage,
                targetKind: target.targetKind,
                targetIdentifier: target.targetIdentifier
            )
        }
        return SonoKeepConfiguredTargetState(
            title: String(localized: "Play Playlist or Queue"),
            systemImage: "music.note.list",
            targetKind: nil,
            targetIdentifier: nil
        )
    }

    func currentValue(configuration: ConfigurePlaybackTargetControlIntent) async throws -> SonoKeepConfiguredTargetState {
        previewValue(configuration: configuration)
    }
}

@available(iOS 18.0, *)
struct SonoKeepConfiguredTargetControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.playTarget"

    var body: some ControlWidgetConfiguration {
        AppIntentControlConfiguration(
            kind: Self.kind,
            provider: SonoKeepConfiguredTargetProvider()
        ) { state in
            ControlWidgetButton(
                action: PlayConfiguredTargetWidgetIntent(
                    targetKind: state.targetKind,
                    targetIdentifier: state.targetIdentifier
                )
            ) {
                Label(state.title, systemImage: state.systemImage)
            }
        }
        .displayName("Play Playlist or Queue")
        .description("Launch a chosen SonoKeep playlist or saved queue from Control Center.")
        .promptsForUserConfiguration()
    }
}

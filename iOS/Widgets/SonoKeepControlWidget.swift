import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Control Center State & Provider

@available(iOS 18.0, *)
struct SonoKeepPlaybackControlState: Sendable {
    let isPlaying: Bool
    let isLoved: Bool
    let title: String
    let hasActiveTrack: Bool
}

@available(iOS 18.0, *)
struct SonoKeepPlaybackControlProvider: ControlValueProvider {
    var previewValue: SonoKeepPlaybackControlState {
        SonoKeepPlaybackControlState(
            isPlaying: false,
            isLoved: false,
            title: "SonoKeep",
            hasActiveTrack: false
        )
    }

    func currentValue() async throws -> SonoKeepPlaybackControlState {
        let snapshot = WidgetNowPlayingSnapshot.load()
        return SonoKeepPlaybackControlState(
            isPlaying: snapshot.isPlaying,
            isLoved: snapshot.isLoved,
            title: snapshot.hasActiveTrack && !snapshot.hideTrackTitleOnLockScreen ? snapshot.title : "SonoKeep",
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

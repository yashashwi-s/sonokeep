import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Control Center State & Provider

@available(iOS 18.0, *)
struct SonoKeepPlaybackControlState: Sendable {
    let isPlaying: Bool
    let title: String
    let hasActiveTrack: Bool
}

@available(iOS 18.0, *)
struct SonoKeepPlaybackControlProvider: ControlValueProvider {
    var previewValue: SonoKeepPlaybackControlState {
        SonoKeepPlaybackControlState(
            isPlaying: false,
            title: "SonoKeep",
            hasActiveTrack: false
        )
    }

    func currentValue() async throws -> SonoKeepPlaybackControlState {
        let snapshot = WidgetNowPlayingSnapshot.load()
        return SonoKeepPlaybackControlState(
            isPlaying: snapshot.isPlaying,
            title: snapshot.hasActiveTrack ? snapshot.title : "SonoKeep",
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

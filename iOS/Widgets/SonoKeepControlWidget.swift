import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Control Center State & Provider

struct SonoKeepPlaybackControlState: Sendable {
    let isPlaying: Bool
    let title: String
    let hasActiveTrack: Bool
}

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

// MARK: - Control Center Intents

struct SetSonoKeepPlaybackControlIntent: SetValueIntent, AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play / Pause"
    static var description = IntentDescription("Plays or pauses music in SonoKeep.")
    static var supportedModes: IntentModes = .background
    static var isDiscoverable: Bool = false

    @Parameter(title: "Playing")
    var value: Bool

    init() {
        self.value = false
    }

    init(value: Bool) {
        self.value = value
    }

    func perform() async throws -> some IntentResult {
        WidgetCommandDispatcher.send(
            value ? .play : .pause,
            optimisticIsPlaying: value
        )
        return .result()
    }
}

struct OpenSonoKeepControlIntent: AppIntent {
    static var title: LocalizedStringResource = "SonoKeep"
    static var description = IntentDescription("Opens SonoKeep.")
    static var supportedModes: IntentModes = .foreground
    static var isDiscoverable: Bool = false

    init() {}

    func perform() async throws -> some IntentResult {
        WidgetCommandDispatcher.send(.openApp)
        return .result()
    }
}

// MARK: - Control Center Controls

struct SonoKeepPlaybackControlWidget: ControlWidget {
    static let kind = "audio.sonokeep.control.playback"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: Self.kind,
            provider: SonoKeepPlaybackControlProvider()
        ) { state in
            ControlWidgetToggle(
                "Play / Pause",
                isOn: state.isPlaying,
                action: SetSonoKeepPlaybackControlIntent()
            ) { isPlaying in
                Label(
                    state.hasActiveTrack ? state.title : "SonoKeep",
                    systemImage: isPlaying ? "pause.fill" : "play.fill"
                )
            }
        }
        .displayName("Play / Pause")
        .description("Play or pause music in SonoKeep.")
    }
}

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

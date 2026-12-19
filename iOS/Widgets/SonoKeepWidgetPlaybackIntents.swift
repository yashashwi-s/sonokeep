import AppIntents
import Foundation
import WidgetKit

// MARK: - Shared Interactive Widget & Control Center Playback Intents
//
// Compiled into BOTH `SonoKeepMobile` and `SonoKeepWidgets` so iOS can execute
// `AudioPlaybackIntent` directly inside the main app process (waking audio even when
// suspended or terminated) while widget views reference the exact same intent types.

public struct TogglePlaybackWidgetIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Play or Pause SonoKeep"
    public static var description = IntentDescription("Toggles playback in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif
    public static var isDiscoverable: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        let current = WidgetNowPlayingSnapshot.load()
        WidgetCommandDispatcher.send(
            .togglePlayPause,
            optimisticIsPlaying: current.hasActiveTrack ? !current.isPlaying : nil
        )
        #else
        await MainActor.run {
            _ = MobileAppContainer.shared
        }
        await MobileIntentRouter.shared.togglePlayPause()
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
        #endif
        return .result()
    }
}

public struct NextTrackWidgetIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Next Song in SonoKeep"
    public static var description = IntentDescription("Skips to the next song in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif
    public static var isDiscoverable: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        WidgetCommandDispatcher.send(.nextTrack)
        #else
        await MainActor.run {
            _ = MobileAppContainer.shared
        }
        await MobileIntentRouter.shared.nextTrack()
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
        #endif
        return .result()
    }
}

public struct PreviousTrackWidgetIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Previous Song in SonoKeep"
    public static var description = IntentDescription("Returns to the previous song in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif
    public static var isDiscoverable: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        WidgetCommandDispatcher.send(.previousTrack)
        #else
        await MainActor.run {
            _ = MobileAppContainer.shared
        }
        await MobileIntentRouter.shared.previousTrack()
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
        #endif
        return .result()
    }
}

@available(iOS 18.0, *)
public struct SetSonoKeepPlaybackControlIntent: SetValueIntent, AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Play or Pause"
    public static var description = IntentDescription("Plays or pauses music in SonoKeep.")
    public static var isDiscoverable: Bool = false

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    @Parameter(title: "Playing")
    public var value: Bool

    public init() {
        self.value = false
    }

    public init(value: Bool) {
        self.value = value
    }

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        let current = WidgetNowPlayingSnapshot.load()
        WidgetCommandDispatcher.send(
            value ? .play : .pause,
            optimisticIsPlaying: current.hasActiveTrack ? value : false
        )
        #else
        await MainActor.run {
            _ = MobileAppContainer.shared
        }
        await MobileIntentRouter.shared.setPlaying(value)
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
        #endif
        return .result()
    }
}

@available(iOS 18.0, *)
public struct OpenSonoKeepControlIntent: AppIntent {
    public static var title: LocalizedStringResource = "SonoKeep"
    public static var description = IntentDescription("Opens SonoKeep.")
    public static var openAppWhenRun: Bool = true
    public static var isDiscoverable: Bool = false

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .foreground }
    #endif

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        WidgetCommandDispatcher.send(.openApp)
        #else
        await MainActor.run {
            _ = MobileAppContainer.shared
            MobileIntentRouter.shared.openDestination(.nowPlaying)
        }
        #endif
        return .result()
    }
}

public struct LoveCurrentTrackWidgetIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Love Current Song in SonoKeep"
    public static var description = IntentDescription("Loves or unloves the currently playing song in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif
    public static var isDiscoverable: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        let current = WidgetNowPlayingSnapshot.load()
        WidgetCommandDispatcher.send(
            .loveCurrentTrack,
            optimisticIsLoved: current.hasActiveTrack ? !current.isLoved : nil
        )
        #else
        await MainActor.run {
            _ = MobileAppContainer.shared
        }
        _ = await MobileIntentRouter.shared.toggleLoveCurrentTrack()
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
        #endif
        return .result()
    }
}

public struct ResumeSavedQueueWidgetIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Resume Queue in SonoKeep"
    public static var description = IntentDescription("Resumes playback of your active or most recent queue in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif
    public static var isDiscoverable: Bool = false

    // App Intents transports UUIDs as their stable string representation on iOS 17.
    @Parameter(title: "Saved Queue ID") public var queueIdentifier: String?
    public var targetSavedQueueID: UUID? { queueIdentifier.flatMap(UUID.init(uuidString:)) }

    public init() {}

    public init(targetSavedQueueID: UUID?) {
        self.queueIdentifier = targetSavedQueueID?.uuidString
    }

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        WidgetCommandDispatcher.send(.resumeSavedQueue, targetSavedQueueID: targetSavedQueueID)
        #else
        await MainActor.run {
            _ = MobileAppContainer.shared
        }
        _ = await MobileIntentRouter.shared.resumeLastOrFirstSavedQueue(targetSavedQueueID: targetSavedQueueID)
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
        #endif
        return .result()
    }
}

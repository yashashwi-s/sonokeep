#if canImport(ActivityKit)
import ActivityKit
#endif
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
            MobileAppContainer.shared.openLibraryIfNeeded()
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
            MobileAppContainer.shared.openLibraryIfNeeded()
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
            MobileAppContainer.shared.openLibraryIfNeeded()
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
            MobileAppContainer.shared.openLibraryIfNeeded()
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
            MobileAppContainer.shared.openLibraryIfNeeded()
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
            MobileAppContainer.shared.openLibraryIfNeeded()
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
            MobileAppContainer.shared.openLibraryIfNeeded()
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

// MARK: - Wave N Control Center Intents (Drop Bookmark, EQ Bypass, Configurable Playlist / Queue)

public struct BookmarkCurrentTrackWidgetIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Drop Bookmark in SonoKeep"
    public static var description = IntentDescription("Drops a timestamped bookmark on the currently playing song in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif
    public static var isDiscoverable: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        WidgetCommandDispatcher.send(.bookmarkCurrentTrack)
        #else
        await MainActor.run {
            MobileAppContainer.shared.openLibraryIfNeeded()
        }
        _ = await MobileIntentRouter.shared.bookmarkCurrentTrack()
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
        #endif
        return .result()
    }
}

@available(iOS 18.0, *)
public struct SetEQBypassControlIntent: SetValueIntent, AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Toggle EQ Bypass"
    public static var description = IntentDescription("Bypasses or re-enables SonoKeep's active equalizer.")
    public static var isDiscoverable: Bool = false

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif

    @Parameter(title: "Bypassed")
    public var value: Bool

    public init() {
        self.value = false
    }

    public init(value: Bool) {
        self.value = value
    }

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        WidgetCommandDispatcher.send(
            .toggleEQBypass,
            targetIdentifier: value ? "true" : "false",
            optimisticEQBypassed: value
        )
        #else
        await MainActor.run {
            MobileAppContainer.shared.openLibraryIfNeeded()
            _ = MobileIntentRouter.shared.setEQBypass(value)
        }
        UserDefaults(suiteName: MobileAppGroup.identifier)?.set(
            value,
            forKey: "audio.sonokeep.mobile.eqBypassed.v1"
        )
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
        #endif
        return .result()
    }
}

private struct SharedControlTargetEntry: Codable, Sendable {
    let id: String
    let kind: String
    let title: String
    let subtitle: String
}

public struct ControlPlaybackTargetEntity: AppEntity, Sendable, Hashable {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Playlist or Saved Queue")
    }

    public static var defaultQuery = ControlPlaybackTargetQuery()

    public let id: String
    public let targetKind: String
    public let targetIdentifier: String
    public let title: String
    public let subtitle: String

    public init(targetKind: String, targetIdentifier: String, title: String, subtitle: String) {
        self.id = "\(targetKind):\(targetIdentifier)"
        self.targetKind = targetKind
        self.targetIdentifier = targetIdentifier
        self.title = title
        self.subtitle = subtitle
    }

    public var systemImage: String {
        switch targetKind {
        case "savedQueue": return "list.bullet.rectangle"
        case "smartPlaylist": return "gearshape.2"
        default: return "music.note.list"
        }
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(subtitle)",
            image: .init(systemName: systemImage)
        )
    }
}

public struct ControlPlaybackTargetQuery: EntityQuery, Sendable {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [ControlPlaybackTargetEntity] {
        guard !identifiers.isEmpty else { return [] }
        let all = Self.loadSharedTargets()
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0] }
    }

    public func suggestedEntities() async throws -> [ControlPlaybackTargetEntity] {
        Self.loadSharedTargets()
    }

    private static func loadSharedTargets() -> [ControlPlaybackTargetEntity] {
        let baseURL = MobileAppGroup.containerURL
        let fileNames = ["control-queues.json", "control-playlists.json"]
        var entities: [ControlPlaybackTargetEntity] = []
        for fileName in fileNames {
            let url = baseURL.appendingPathComponent(fileName, isDirectory: false)
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([SharedControlTargetEntry].self, from: data) else {
                continue
            }
            for entry in decoded {
                entities.append(ControlPlaybackTargetEntity(
                    targetKind: entry.kind,
                    targetIdentifier: entry.id,
                    title: entry.title,
                    subtitle: entry.subtitle
                ))
            }
        }
        return entities
    }
}

@available(iOS 18.0, *)
public struct ConfigurePlaybackTargetControlIntent: ControlConfigurationIntent {
    public static var title: LocalizedStringResource = "Select Playlist or Queue"
    public static var description = IntentDescription("Choose a playlist or saved queue to play from Control Center.")

    @Parameter(title: "Playlist or Queue")
    public var target: ControlPlaybackTargetEntity?

    public init() {}

    public init(target: ControlPlaybackTargetEntity?) {
        self.target = target
    }
}

public struct PlayConfiguredTargetWidgetIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Play Playlist or Queue in SonoKeep"
    public static var description = IntentDescription("Plays a configured playlist or saved queue in SonoKeep.")
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .background }
    #endif
    public static var isDiscoverable: Bool = false

    @Parameter(title: "Target Kind")
    public var targetKind: String?

    @Parameter(title: "Target Identifier")
    public var targetIdentifier: String?

    public init() {}

    public init(targetKind: String?, targetIdentifier: String?) {
        self.targetKind = targetKind
        self.targetIdentifier = targetIdentifier
    }

    public func perform() async throws -> some IntentResult {
        #if SONOKEEP_WIDGET_EXTENSION
        if let kind = targetKind, let identifier = targetIdentifier {
            WidgetCommandDispatcher.send(
                .playConfiguredTarget,
                targetKind: kind,
                targetIdentifier: identifier
            )
        } else {
            WidgetCommandDispatcher.send(.resumeSavedQueue)
        }
        #else
        await MainActor.run {
            MobileAppContainer.shared.openLibraryIfNeeded()
        }
        if let kind = targetKind,
           let identifier = targetIdentifier,
           let uuid = UUID(uuidString: identifier) {
            _ = await MobileIntentRouter.shared.playConfiguredTarget(kind: kind, id: uuid)
        } else {
            _ = await MobileIntentRouter.shared.resumeLastOrFirstSavedQueue()
        }
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadAllControls()
        }
        #endif
        return .result()
    }
}

// MARK: - Live Activity that nobody updates any more

#if canImport(ActivityKit) && !os(macOS)
@available(iOS 16.2, *)
extension SonoKeepPlaybackAttributes.ContentState {
    /// While music plays, each song renews the card. It gets stale a minute after the song's end only when the app is
    /// gone, for example because iOS ended it. Then nothing plays, and the button has to say Play.
    func shown(isStale: Bool) -> Self {
        guard isStale, isPlaying else { return self }
        var stopped = self
        stopped.isPlaying = false
        return stopped
    }
}
#endif

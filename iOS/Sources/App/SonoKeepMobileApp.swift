import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepSync

/// Application delegate ensuring `MobileAppContainer.shared` initializes synchronously during
/// `application(_:didFinishLaunchingWithOptions:)` so all 3 `BGTaskScheduler` launch handlers
/// (`sync.continued`, `sync.overnight`, `loudness`) register before launch completes (P0-11).
@MainActor
final class SonoKeepMobileAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            // Register all 3 BGTaskScheduler launch handlers unconditionally before launch finishes,
            // even if both durable and in-memory database initialization fail; providers rebind on recovery.
            MobileSyncBackgroundTasks.registerSystemTasksAtLaunch()
            MobileLoudnessBackgroundScanner.registerBackgroundTask { nil }
            _ = MobileAppContainer.shared
        }
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        MobileLiveActivityCoordinator.endAllBeforeTermination()
    }
}

/// Per-window modal presentation state so multiple iPadOS windows never collide on shared
/// sheet or file-importer bindings (`IPD-B2`).
@MainActor
final class MobileScenePresentationState: ObservableObject {
    /// The sample albums are an extra. A first start always opens on "Add your music".
    @Published var showingListeningRoom = false
    @Published var activeSheet: MobileAppContainer.ActiveUtilitySheet?
    @Published var compactNestedSheet: MobileAppContainer.ActiveUtilitySheet?
    @Published var isCompactSheetPresented = false
    init() { FilmControl.shared.scene = self }
    @Published var isPickingFilesForImport = false
    @Published var isPickingFilesInsideCompactSheet = false

    func presentUtilitySheet(_ sheet: MobileAppContainer.ActiveUtilitySheet) {
        if isCompactSheetPresented {
            compactNestedSheet = sheet
        } else {
            activeSheet = sheet
        }
    }

    func presentMacSync(isPaired: Bool) {
        presentUtilitySheet(isPaired ? .macSync : .macPairing)
    }

    func presentFilePickerForImport() {
        if isCompactSheetPresented {
            isPickingFilesInsideCompactSheet = true
        } else {
            isPickingFilesForImport = true
        }
    }

    func handleCompactSheetVisibilityChanged(_ presented: Bool) {
        isCompactSheetPresented = presented
        if !presented {
            compactNestedSheet = nil
            isPickingFilesInsideCompactSheet = false
        }
    }
}

/// Shared `@MainActor` composition root holding the single SQLite database and all feature
/// controllers across every iPhone, iPad, multi-window, CarPlay, and App Intent scene.
@MainActor
final class MobileAppContainer: ObservableObject {
    static let shared = MobileAppContainer()

    private static let widgetAccentDefaultsKey = WidgetNowPlayingSnapshot.widgetAccentDefaultsKey
    private static let studioPreferencesDefaultsKey = "mobile.studio.preferences.v1"

    private(set) var database: LibraryDatabase?
    private(set) var libraryStore: MobileLibraryStore?
    private(set) var playbackController: MobilePlaybackController
    private(set) var importManager: MobileImportManager?
    private(set) var syncManager: MobileSyncManager?
    let linkedFoldersStore: LinkedFoldersStore
    let openSubsonicStore: MobileOpenSubsonicStore
    let radioStore: MobileRadioStore
    let supporterManager: SupporterStoreManager
    let sharedDefaults: UserDefaults

    /// Non-nil when opening the durable SQLite library failed on launch (C5).
    /// Mutations and imports remain blocked until durable storage is recovered.
    @Published private(set) var databaseOpenError: String?
    @Published private(set) var containerGeneration: Int = 0
    private var lastLinkedFolderRescanAt: Date = .distantPast
    private var hasCompletedInitialStartup = false

    enum ActiveUtilitySheet: String, Identifiable {
        case macPairing
        case macSync
        case wifiTransfer
        case eq
        case sleepTimer
        case supporter
        case syncScope
        case importHub

        var id: String { rawValue }
    }

    private init() {
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        let db: LibraryDatabase?
        var openFailureMessage: String?
        if isRunningUnitTests {
            db = try? LibraryDatabase.inMemory()
        } else {
            do {
                db = try LibraryDatabase(url: MobileAppGroup.databaseURL)
            } catch {
                openFailureMessage = UserFacingErrorFormatter.format(
                    error,
                    fallback: "SonoKeep couldn't open your library database on this device."
                )
                db = try? LibraryDatabase.inMemory()
            }
        }
        if db == nil && openFailureMessage == nil {
            openFailureMessage = String(localized: "SonoKeep couldn't open your library database on this device.")
        }

        let defaults = isRunningUnitTests
            ? UserDefaults(suiteName: "audio.sonokeep.tests.host") ?? .standard
            : (UserDefaults(suiteName: MobileAppGroup.identifier) ?? .standard)
        let foldersStore = isRunningUnitTests
            ? LinkedFoldersStore(
                storageURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("sonokeep-tests-linked-folders.json")
            )
            : LinkedFoldersStore.shared
        let scopedAccessResolver: @Sendable (String) -> (() -> Void)? = { path in
            foldersStore.beginSecurityScopedAccess(forFilePath: path)
        }
        MobileArtworkCache.shared.securityScopedAccessResolver = scopedAccessResolver
        MobileLoudnessBackgroundScanner.sharedAccessResolver = scopedAccessResolver
        if !isRunningUnitTests {
            Task.detached(priority: .userInitiated) { foldersStore.keepFoldersOpen() }
        }

        self.sharedDefaults = defaults
        self.linkedFoldersStore = foldersStore
        self.database = db
        self.databaseOpenError = openFailureMessage
        self.openSubsonicStore = MobileOpenSubsonicStore(userDefaults: defaults, loadsSavedCatalog: false)
        self.radioStore = MobileRadioStore(userDefaults: defaults)
        self.supporterManager = SupporterStoreManager(userDefaults: defaults)

        let playback = MobilePlaybackController(
            database: db,
            userDefaults: defaults,
            enableSystemIntegration: !isRunningUnitTests && db != nil
        )
        playback.engine.securityScopedAccessResolver = scopedAccessResolver
        self.playbackController = playback
        radioStore.attach(playback: playback)

        if let db {
            let library = MobileLibraryStore(
                database: db,
                artworkCache: .shared,
                userDefaults: defaults
            )
            let importer = MobileImportManager(
                database: db,
                linkedFoldersStore: foldersStore
            )
            let sync = MobileSyncManager(
                database: db,
                observeAppLifecycle: !isRunningUnitTests,
                albumNotesStore: library.albumNotesStore
            )
            self.libraryStore = library
            self.importManager = importer
            self.syncManager = sync

            library.attachPlaybackController(playback)
            library.onTracksDeleted = { [weak playback, weak sync] deletedIDs in
                playback?.removeTracks(withIDs: deletedIDs)
                sync?.noteTracksRemovedOnDevice(deletedIDs)
            }
        } else {
            self.libraryStore = nil
            self.importManager = nil
            self.syncManager = nil
        }

        syncWidgetAccentDefaults(reloadTimelines: false)

        if !isRunningUnitTests, openFailureMessage == nil, let db, let library = self.libraryStore,
           let importer = self.importManager, let sync = self.syncManager {
            MobileIntentRouter.shared.attach(
                playbackController: playback,
                database: db
            )

            Task { [weak self] in
                guard let self else { return }
                await playback.restoreLastSessionIfNeeded()
                await importer.ingestShareExtensionInbox()
                await library.reload()
                await playback.refreshSavedQueues()
                // C4: Do NOT fetch StoreKit products on startup; keep launch strictly zero-network.
                self.syncWidgetAccentDefaults(reloadTimelines: true)
                self.hasCompletedInitialStartup = true
                if !sync.pairedPeers.isEmpty && sync.autoSyncEnabled {
                    sync.startDiscovery()
                }
                if playback.loudnessLevellingEnabled {
                    playback.startBackgroundLoudnessScan()
                }
            }
        }
    }

    /// Re-opens the durable SQLite database and rebuilds all dependent services cleanly (C5 recovery flow).
    func retryDurableDatabaseAccess() {
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        do {
            let durableDB = try LibraryDatabase(url: MobileAppGroup.databaseURL)
            let foldersStore = self.linkedFoldersStore
            let scopedAccessResolver: @Sendable (String) -> (() -> Void)? = { path in
                foldersStore.beginSecurityScopedAccess(forFilePath: path)
            }
            MobileArtworkCache.shared.securityScopedAccessResolver = scopedAccessResolver
            MobileLoudnessBackgroundScanner.sharedAccessResolver = scopedAccessResolver

            let library = MobileLibraryStore(
                database: durableDB,
                artworkCache: .shared,
                userDefaults: sharedDefaults
            )
            let playback = MobilePlaybackController(
                database: durableDB,
                userDefaults: sharedDefaults,
                enableSystemIntegration: !isRunningUnitTests
            )
            playback.engine.securityScopedAccessResolver = scopedAccessResolver
            let importer = MobileImportManager(
                database: durableDB,
                linkedFoldersStore: foldersStore
            )
            let sync = MobileSyncManager(
                database: durableDB,
                observeAppLifecycle: !isRunningUnitTests,
                albumNotesStore: library.albumNotesStore
            )

            library.attachPlaybackController(playback)
            library.onTracksDeleted = { [weak playback, weak sync] deletedIDs in
                playback?.removeTracks(withIDs: deletedIDs)
                sync?.noteTracksRemovedOnDevice(deletedIDs)
            }

            self.database = durableDB
            self.libraryStore = library
            self.playbackController = playback
            self.importManager = importer
            self.syncManager = sync
            self.databaseOpenError = nil
            self.containerGeneration &+= 1

            if !isRunningUnitTests {
                MobileIntentRouter.shared.attach(
                    playbackController: playback,
                    database: durableDB
                )
                Task { [weak self] in
                    guard let self else { return }
                    await playback.restoreLastSessionIfNeeded()
                    await importer.ingestShareExtensionInbox()
                    await library.reload()
                    await playback.refreshSavedQueues()
                    self.syncWidgetAccentDefaults(reloadTimelines: true)
                    self.hasCompletedInitialStartup = true
                    if !sync.pairedPeers.isEmpty && sync.autoSyncEnabled {
                        sync.startDiscovery()
                    }
                    if playback.loudnessLevellingEnabled {
                        playback.startBackgroundLoudnessScan()
                    }
                }
            }
        } catch {
            databaseOpenError = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "SonoKeep still couldn't open your library database. Check available device storage and try again.")
            )
        }
    }

    func handleForegroundActive() {
        guard databaseOpenError == nil else { return }
        guard hasCompletedInitialStartup else { return }
        guard let importer = importManager, let sync = syncManager else { return }
        Task { [weak self] in
            guard let self else { return }
            await importer.ingestShareExtensionInbox()
            // Throttle linked-folder disk walks to at most once every 5 minutes on foreground resume (E-P0-2).
            let now = Date()
            if !importer.linkedFolders.isEmpty,
               now.timeIntervalSince(self.lastLinkedFolderRescanAt) >= 300 {
                self.lastLinkedFolderRescanAt = now
                await importer.rescanLinkedFolders()
            }
        }
        if !sync.pairedPeers.isEmpty && sync.autoSyncEnabled {
            sync.startDiscovery()
        }
    }

    func syncWidgetAccentDefaults(reloadTimelines: Bool = true) {
        let activeRaw: String
        if let studioData = UserDefaults.standard.data(forKey: Self.studioPreferencesDefaultsKey),
           let studioSettings = try? JSONDecoder().decode(MobileStudioSettings.self, from: studioData) {
            activeRaw = studioSettings.resolvedWidgetAccentRawValue(owned: supporterManager.isSupporter)
        } else if let libraryStore,
                  let supporterAccent = libraryStore.cosmetics.activeSupporterAccent(entitlement: supporterManager.entitlement) {
            activeRaw = "supporter:\(supporterAccent.rawValue)"
        } else if let libraryStore {
            activeRaw = libraryStore.cosmetics.freeAccent.rawValue
        } else {
            activeRaw = SKAccentColor.system.rawValue
        }
        if sharedDefaults.string(forKey: Self.widgetAccentDefaultsKey) != activeRaw {
            sharedDefaults.set(activeRaw, forKey: Self.widgetAccentDefaultsKey)
            let updatedAt = Date()
            WidgetNowPlayingSnapshot.updatePreservingQueueIdentity { snapshot in
                snapshot.accentRawValue = activeRaw
                snapshot.updatedAt = updatedAt
            }
        }
        if reloadTimelines && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func handleEmptyStateAction(
        _ action: MobileEmptyStateAction,
        presentation: MobileScenePresentationState
    ) {
        switch action {
        case .fromMac:
            presentation.presentMacSync(isPaired: !(syncManager?.pairedPeers.isEmpty ?? true))
        case .fromFiles:
            presentation.presentFilePickerForImport()
        case .trySampleMusic:
            presentation.showingListeningRoom = true
        }
    }

    func handleIncomingURL(_ url: URL) {
        guard databaseOpenError == nil else { return }
        if url.scheme?.lowercased() == "sonokeep" {
            _ = MobileIntentRouter.shared.handleURL(url)
            return
        }
        guard url.isFileURL else { return }
        let ext = url.pathExtension.lowercased()
        if ext == StudioThemeDocument.kindIdentifier || ext == StudioLayoutDocument.kindIdentifier {
            NotificationCenter.default.post(
                name: .sonoKeepMobileImportStudioDocument,
                object: StudioDocumentImportRequest(url: url)
            )
            return
        }
        guard let importer = importManager, let library = libraryStore else { return }
        Task {
            await importer.importFileURLs([url], linkFolderIfPossible: false)
            await library.reload()
        }
    }

    func makeNowPlayingActions(
        presentation: MobileScenePresentationState? = nil,
        openNowPlayingWindow: (() -> Void)? = nil,
        showLibraryWindow: (() -> Void)? = nil,
        onOpenEQ: (() -> Void)? = nil,
        onOpenSleepTimer: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) -> IPadNowPlayingActions {
        IPadNowPlayingActions(
            onTogglePlayPause: { [weak self] in
                self?.playbackController.togglePlayPause()
            },
            onNextTrack: { [weak self] in
                Task { await self?.playbackController.nextTrack() }
            },
            onPreviousTrack: { [weak self] in
                Task { await self?.playbackController.previousTrack() }
            },
            onToggleShuffle: { [weak self] in
                self?.playbackController.toggleShuffle()
            },
            onCycleRepeatMode: { [weak self] in
                self?.playbackController.cycleRepeatMode()
            },
            onSeek: { [weak self] seconds in
                self?.playbackController.seek(to: seconds)
            },
            onSeekRelative: { [weak self] delta in
                guard let self else { return }
                let duration = max(self.playbackController.duration, 0)
                let target = min(duration, max(0, self.playbackController.currentTime + delta))
                self.playbackController.seek(to: target)
            },
            onToggleLove: { [weak self] track in
                guard let self else { return }
                if track.id == self.playbackController.currentTrack?.id {
                    Task { await self.playbackController.toggleLoveCurrentTrack() }
                } else if let libraryStore = self.libraryStore {
                    Task { await libraryStore.toggleLoved(for: track) }
                }
            },
            onOpenEQ: onOpenEQ ?? { [weak presentation] in
                presentation?.presentUtilitySheet(.eq)
            },
            onOpenSleepTimer: onOpenSleepTimer ?? { [weak presentation] in
                presentation?.presentUtilitySheet(.sleepTimer)
            },
            onSelectQueueIndex: { [weak self] idx in
                Task { await self?.playbackController.playQueueIndex(idx) }
            },
            onMoveQueueItems: { [weak self] source, destination in
                self?.playbackController.moveQueueItem(from: source, to: destination)
            },
            onRemoveQueueItems: { [weak self] offsets in
                self?.playbackController.removeQueueItem(at: offsets)
            },
            onClearQueue: { [weak self] in
                self?.playbackController.clearQueue()
            },
            onSaveCurrentQueue: { [weak self] name in
                Task { await self?.playbackController.saveCurrentQueue(named: name) }
            },
            onSwitchSavedQueue: { [weak self] id in
                Task { await self?.playbackController.switchToSavedQueue(id) }
            },
            onDeleteSavedQueue: { [weak self] id in
                Task { await self?.playbackController.deleteSavedQueue(id) }
            },
            onRenameSavedQueue: { [weak self] id, name in
                Task { await self?.playbackController.renameSavedQueue(id, to: name) }
            },
            onDismissError: { [weak self] in
                guard let playback = self?.playbackController else { return }
                if playback.queueError != nil { playback.clearQueueError() }
                else { playback.clearPlaybackError() }
            },
            onOpenInNewWindow: openNowPlayingWindow,
            onShowLibraryWindow: showLibraryWindow,
            onDismiss: onDismiss,
            onDismissMiniPlayer: { [weak self] in
                self?.playbackController.dismissMiniPlayer()
            }
        )
    }
}

@main
struct SonoKeepMobileApp: App {
    @UIApplicationDelegateAdaptor(SonoKeepMobileAppDelegate.self) private var appDelegate
    @StateObject private var container = MobileAppContainer.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup("SonoKeep", id: MobileWindowID.main) {
            SonoKeepMainSceneContainer(container: container)
                .id(container.containerGeneration)
                .onOpenURL { url in
                    container.handleIncomingURL(url)
                }
        }
        .commands {
            MobileKeyboardCommands()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                container.handleForegroundActive()
                FilmControl.shared.start(container)
            case .inactive, .background:
                guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                container.playbackController.checkpointSession()
            default:
                break
            }
        }

        WindowGroup("Now Playing", id: MobileWindowID.nowPlaying) {
            SonoKeepNowPlayingSceneContainer(container: container)
                .id(container.containerGeneration)
        }
    }
}

/// Mounts either the non-destructive recovery screen or the live main workspace wrapped inside
/// `StudioSceneModifier`, so `.id(container.containerGeneration)` sits OUTSIDE `StudioSceneModifier` (P0-15).
private struct SonoKeepMainSceneContainer: View {
    @ObservedObject var container: MobileAppContainer

    var body: some View {
        if let dbError = container.databaseOpenError {
            MobileDatabaseRecoveryView(
                errorMessage: dbError,
                databaseURL: MobileAppGroup.databaseURL,
                onRetry: { container.retryDurableDatabaseAccess() }
            )
            .mobileTheme(
                cosmetics: container.libraryStore?.cosmetics ?? CosmeticPreferences(),
                entitlement: container.supporterManager.entitlement
            )
        } else if let libraryStore = container.libraryStore,
                  let importManager = container.importManager,
                  let syncManager = container.syncManager {
            SonoKeepMainSceneRoot(
                container: container,
                libraryStore: libraryStore,
                playback: container.playbackController,
                importManager: importManager,
                syncManager: syncManager
            )
            .modifier(
                StudioSceneModifier(
                    library: libraryStore,
                    store: container.supporterManager,
                    playback: container.playbackController,
                    handlesStudioDocumentImports: true
                )
            )
        } else {
            MobileDatabaseRecoveryView(
                errorMessage: String(localized: "SonoKeep couldn't open your library database on this device."),
                databaseURL: MobileAppGroup.databaseURL,
                onRetry: { container.retryDurableDatabaseAccess() }
            )
            .mobileTheme(
                cosmetics: CosmeticPreferences(),
                entitlement: container.supporterManager.entitlement
            )
        }
    }
}

/// Mounts either the recovery screen or the dedicated Now Playing window inside `StudioSceneModifier` (P0-15).
private struct SonoKeepNowPlayingSceneContainer: View {
    @ObservedObject var container: MobileAppContainer

    var body: some View {
        if let dbError = container.databaseOpenError {
            MobileDatabaseRecoveryView(
                errorMessage: dbError,
                databaseURL: MobileAppGroup.databaseURL,
                onRetry: { container.retryDurableDatabaseAccess() }
            )
            .mobileTheme(
                cosmetics: container.libraryStore?.cosmetics ?? CosmeticPreferences(),
                entitlement: container.supporterManager.entitlement
            )
        } else if let libraryStore = container.libraryStore,
                  let importManager = container.importManager,
                  let syncManager = container.syncManager {
            SonoKeepNowPlayingSceneRoot(
                container: container,
                libraryStore: libraryStore,
                playback: container.playbackController,
                importManager: importManager,
                syncManager: syncManager
            )
            .modifier(
                StudioSceneModifier(
                    library: libraryStore,
                    store: container.supporterManager,
                    playback: container.playbackController,
                    handlesStudioDocumentImports: true
                )
            )
        } else {
            MobileDatabaseRecoveryView(
                errorMessage: String(localized: "SonoKeep couldn't open your library database on this device."),
                databaseURL: MobileAppGroup.databaseURL,
                onRetry: { container.retryDurableDatabaseAccess() }
            )
            .mobileTheme(
                cosmetics: CosmeticPreferences(),
                entitlement: container.supporterManager.entitlement
            )
        }
    }
}

/// Isolates high-frequency `MobilePlaybackController` `@Published` updates (such as 10+ Hz background
/// loudness scan counts) away from the root shell so only meaningful `IPadNowPlayingState` diffs trigger updates.
@MainActor
private final class MainShellNowPlayingBridge: ObservableObject {
    @Published private(set) var state: IPadNowPlayingState
    private var cancellable: AnyCancellable?

    init(playback: MobilePlaybackController) {
        self.state = IPadNowPlayingState(from: playback)
        self.cancellable = playback.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self, weak playback] _ in
                guard let self, let playback else { return }
                let next = IPadNowPlayingState(from: playback)
                if next != self.state {
                    self.state = next
                }
            }
    }
}

private struct SavedQueueResumeFeedback: ViewModifier {
    @ObservedObject private var router = MobileIntentRouter.shared

    func body(content: Content) -> some View {
        content.alert("Couldn’t Resume Queue", isPresented: Binding(
            get: { router.queueResumeError != nil },
            set: { if !$0 { router.queueResumeError = nil } }
        )) {
            Button("OK", role: .cancel) { router.queueResumeError = nil }
        } message: {
            Text(router.queueResumeError ?? "")
        }
    }
}

private struct SonoKeepMainSceneRoot: View {
    let container: MobileAppContainer
    let playback: MobilePlaybackController
    let importManager: MobileImportManager
    let syncManager: MobileSyncManager

    @StateObject private var music: MobileMusicWorkspace
    @StateObject private var nowPlayingBridge: MainShellNowPlayingBridge
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var supporter: SupporterStoreManager

    @StateObject private var presentation = MobileScenePresentationState()
    @StateObject private var dropChange = LibraryChange()

    @Environment(\.openWindow) private var openWindow
    @State private var sidebarSyncPhase: MobileSyncPhase
    @State private var isSearching = false
    @State private var fileImporterErrorMessage: String?

    init(
        container: MobileAppContainer,
        libraryStore: MobileLibraryStore,
        playback: MobilePlaybackController,
        importManager: MobileImportManager,
        syncManager: MobileSyncManager
    ) {
        self.container = container
        self.playback = playback
        self.importManager = importManager
        self.syncManager = syncManager
        self._music = StateObject(wrappedValue: MobileMusicWorkspace(
            store: libraryStore, player: playback, importer: importManager))
        self._nowPlayingBridge = StateObject(wrappedValue: MainShellNowPlayingBridge(playback: playback))
        self._libraryStore = ObservedObject(wrappedValue: libraryStore)
        self._supporter = ObservedObject(wrappedValue: container.supporterManager)
        self._sidebarSyncPhase = State(initialValue: syncManager.phase)
    }

    private var nowPlayingActions: IPadNowPlayingActions {
        container.makeNowPlayingActions(
            presentation: presentation,
            openNowPlayingWindow: {
                openWindow(id: MobileWindowID.nowPlaying)
            }
        )
    }

    var body: some View {
        mainShellContent.modifier(SavedQueueResumeFeedback())
            .musicHost()
            .environment(\.musicWorkspace, music)
    }

    private var mainShellContent: some View {
        MobileAdaptiveShellView(
            isLoadingInitialLibrary: !libraryStore.hasCompletedInitialLoad,
            isLibraryEmpty: libraryStore.hasCompletedInitialLoad && libraryStore.isEmpty,
            cosmetics: libraryStore.cosmetics,
            entitlement: supporter.entitlement,
            sidebarPlaylists: libraryStore.manualPlaylists,
            sidebarSmartPlaylists: libraryStore.smartPlaylists,
            syncPhase: sidebarSyncPhase,
            nowPlayingState: nowPlayingBridge.state,
            nowPlayingActions: nowPlayingActions,
            playbackClock: playback.clock,
            onDropAudioURLs: { urls in
                guard container.databaseOpenError == nil else {
                    MobileAudioDropHelper.cleanupStagedDropURLs(urls)
                    return
                }
                Task {
                    defer { MobileAudioDropHelper.cleanupStagedDropURLs(urls) }
                    await importManager.importFileURLs(urls, linkFolderIfPossible: false)
                    await libraryStore.reload()
                }
            },
            onDropTracksToPlaylist: { trackIDs, playlistID in
                dropChange.perform(String(localized: "Could not add the dropped songs")) {
                    try await libraryStore.addTracks(trackIDs, toManualPlaylist: playlistID)
                }
            },
            onImportFromFiles: {
                presentation.presentFilePickerForImport()
            },
            onSyncWithMacNow: {
                Task { await syncManager.syncNow() }
            },
            onFocusSearch: { isSearching = true },
            onCompactSheetVisibilityChanged: { isPresented in
                presentation.handleCompactSheetVisibilityChanged(isPresented)
            },
            home: {
                MobileHomeView(
                    store: libraryStore,
                    onOpenEmptyStateAction: { action in
                        container.handleEmptyStateAction(action, presentation: presentation)
                    }
                )
            },
            compactLibrary: {
                MobileLibraryView(
                    store: libraryStore,
                    onOpenEmptyStateAction: { action in
                        container.handleEmptyStateAction(action, presentation: presentation)
                    }
                )
            },
            libraryCategory: { category in
                MobileLibraryCategoryDestinationView(category: category, store: libraryStore)
            },
            playlistDetail: { playlistID in
                ManualPlaylistDetailView(
                    playlistID: playlistID,
                    store: libraryStore,
                    showsNowPlayingToolbarItem: false
                )
            },
            smartPlaylistDetail: { playlistID in
                SmartPlaylistDetailView(playlistID: playlistID, store: libraryStore)
            },
            deepLinkDestination: { destination in
                MobileDeepLinkDestinationView(destination: destination, store: libraryStore)
            },
            search: {
                MobileSearchView(store: libraryStore, isPresented: $isSearching)
            },
            compactNowPlaying: { panel in
                CompactNowPlayingSheetHost(
                    libraryStore: libraryStore,
                    playback: playback,
                    supporter: supporter,
                    panel: panel
                )
            },
            iPadNowPlaying: { panelBinding in
                IPadNowPlayingSheetHost(
                    container: container,
                    libraryStore: libraryStore,
                    playback: playback,
                    selectedPanel: panelBinding,
                    openNowPlayingWindow: { openWindow(id: MobileWindowID.nowPlaying) }
                )
            },
            miniArtwork: { track in
                MobileArtworkImage(
                    artworkHash: track?.artworkHash,
                    trackFilePath: track?.filePath,
                    size: 44,
                    cornerRadius: MobileDesignTokens.artworkCompactRadius,
                    showsBorder: false
                )
            },
            emptyState: {
                EmptyLibrarySceneHost(
                    container: container,
                    libraryStore: libraryStore,
                    importManager: importManager,
                    presentation: presentation,
                    music: music,
                    fileImporterErrorMessage: fileImporterErrorMessage
                )
            },
            importHub: {
                CompactNestedSheetHost(container: container, presentation: presentation) {
                    ImportHubView(
                        importManager: importManager,
                        showSampleMusicOption: !libraryStore.hasSampleMusicImported,
                        onOpenMacSync: {
                            presentation.presentMacSync(isPaired: !syncManager.pairedPeers.isEmpty)
                        }
                    )
                }
            },
            syncStatus: {
                CompactNestedSheetHost(container: container, presentation: presentation) {
                    MacSyncDetailView(syncManager: syncManager)
                }
            },
            settings: {
                CompactNestedSheetHost(container: container, presentation: presentation) {
                    MobileSettingsSceneHost(
                        libraryStore: libraryStore,
                        playback: playback,
                        importManager: importManager,
                        syncManager: syncManager,
                        supporter: supporter,
                        presentation: presentation
                    )
                }
            }
        )
        .libraryChangeFeedback(dropChange)
        .onReceive(syncManager.$phase.removeDuplicates()) { phase in
            sidebarSyncPhase = phase
        }
        .onChange(of: libraryStore.cosmetics) { _, _ in
            container.syncWidgetAccentDefaults(reloadTimelines: true)
        }
        .onChange(of: supporter.entitlement) { _, _ in
            container.syncWidgetAccentDefaults(reloadTimelines: true)
        }
        .fileImporter(
            isPresented: $presentation.isPickingFilesForImport,
            allowedContentTypes: ImportHubView.importableAudioContentTypes + [.folder],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls) where !urls.isEmpty:
                Task {
                    await importManager.importFileURLs(urls, linkFolderIfPossible: true)
                    await libraryStore.reload()
                }
            case .success:
                break
            case .failure(let error):
                fileImporterErrorMessage = UserFacingErrorFormatter.format(
                    error,
                    fallback: String(localized: "Couldn't open the selected files. Try again.")
                )
            }
        }
        .alert(
            "Import Failed",
            isPresented: Binding(
                get: { fileImporterErrorMessage != nil },
                set: { if !$0 { fileImporterErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { fileImporterErrorMessage = nil }
        } message: {
            Text(fileImporterErrorMessage ?? "")
        }
        .sheet(item: $presentation.activeSheet) { sheet in
            UtilitySheetDestinationView(container: container, sheet: sheet)
                .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
                .environment(\.nowPlayingLibrary, libraryStore)
                .environment(\.mobileOpenSubsonicStore, container.openSubsonicStore)
                .environment(\.mobileRadioStore, container.radioStore)
                .environment(\.mobilePlaybackController, playback)
                .environment(\.mobileSyncManager, syncManager)
        }
        .environment(\.mobileOpenSubsonicStore, container.openSubsonicStore)
        .environment(\.mobileRadioStore, container.radioStore)
        .environment(\.mobilePlaybackController, playback)
        .environment(\.mobileSyncManager, syncManager)
    }
}

/// Observes `importManager` only while the empty-library view is mounted, avoiding root-scene churn during imports.
private struct EmptyLibrarySceneHost: View {
    let container: MobileAppContainer
    @ObservedObject var libraryStore: MobileLibraryStore
    @ObservedObject var importManager: MobileImportManager
    @ObservedObject var presentation: MobileScenePresentationState
    let music: MobileMusicWorkspace
    let fileImporterErrorMessage: String?

    var body: some View {
        if presentation.showingListeningRoom && libraryStore.lastErrorMessage == nil
            && fileImporterErrorMessage == nil && importManager.lastRefusalMessage == nil {
            MobileListeningFlightView(room: music.flight, done: {
                presentation.showingListeningRoom = false
                Task { await libraryStore.reload() }
            })
            // The room has its own title and Done button.
            .toolbar(.hidden, for: .navigationBar)
        } else {
            EmptyLibraryView(
                isImporting: importManager.isImporting,
                progressText: importManager.importProgressText,
                statusMessage: importManager.lastImportSummary,
                refusalMessage: importManager.lastRefusalMessage,
                errorMessage: fileImporterErrorMessage ?? libraryStore.lastErrorMessage,
                onFromMac: { container.handleEmptyStateAction(.fromMac, presentation: presentation) },
                onFromFiles: { container.handleEmptyStateAction(.fromFiles, presentation: presentation) },
                onTrySampleMusic: { container.handleEmptyStateAction(.trySampleMusic, presentation: presentation) }
            )
        }
    }
}

/// Observes `playback`, `importManager`, and `syncManager` locally only while Settings is mounted.
private struct MobileSettingsSceneHost: View {
    @ObservedObject var libraryStore: MobileLibraryStore
    @ObservedObject var playback: MobilePlaybackController
    @ObservedObject var importManager: MobileImportManager
    @ObservedObject var syncManager: MobileSyncManager
    @ObservedObject var supporter: SupporterStoreManager
    @ObservedObject var presentation: MobileScenePresentationState

    @State private var storageUsage: MobileStorageUsage?

    private var cosmeticsBinding: Binding<CosmeticPreferences> {
        Binding(
            get: { libraryStore.cosmetics },
            set: { libraryStore.updateCosmetics($0) }
        )
    }

    private var sleepTimerStaticStatusText: String {
        if let songs = playback.sleepTimerRemainingSongs, songs > 0 {
            return songs == 1 ? String(localized: "After 1 song") : String(localized: "After \(songs) songs")
        }
        switch playback.sleepTimerMode {
        case .endOfSong: return String(localized: "End of this song")
        case .endOfAlbum: return String(localized: "End of this album")
        case .endOfQueue: return String(localized: "End of queue")
        case .timed: return String(localized: "Timer active")
        case .off: return playback.sleepTimerEndOfSong ? String(localized: "End of this song") : String(localized: "Off")
        }
    }

    var body: some View {
        MobileSettingsView(
            cosmetics: cosmeticsBinding,
            loudnessLevellingEnabled: $playback.loudnessLevellingEnabled,
            crossfadeEnabled: $playback.crossfadeEnabled,
            crossfadeDurationSeconds: $playback.crossfadeDurationSeconds,
            syncScope: $syncManager.scope,
            matchUSBDACSampleRate: $playback.matchUSBDACSampleRate,
            sweetFadesEnabled: $playback.transitionSettings.sweetFadesEnabled,
            gesturePreferences: $playback.gesturePreferences,
            state: MobileSettingsState(
                entitlement: supporter.entitlement,
                loudnessScanStatus: MobileLoudnessScanStatus(
                    isScanning: playback.isScanningLoudness,
                    scannedCount: playback.loudnessScannedCount,
                    totalNeedingScan: playback.loudnessTotalNeedingScan
                ),
                activeRouteKind: playback.telemetry.outputRouteKind,
                activeRouteName: playback.telemetry.outputRouteName,
                perRouteEQ: playback.perRouteEQ,
                sleepTimerStatusText: sleepTimerStaticStatusText,
                sleepTimerEndOfSong: playback.sleepTimerEndOfSong,
                isImporting: importManager.isImporting,
                importProgressText: importManager.importProgressText,
                lastImportSummary: importManager.lastImportSummary,
                lastRefusalMessage: importManager.lastRefusalMessage,
                isWiFiTransferRunning: importManager.isWiFiTransferRunning,
                wifiTransferURL: importManager.wifiTransferURL,
                syncPhase: syncManager.phase,
                pairedPeers: syncManager.pairedPeers,
                lastSyncDate: syncManager.lastSyncDate,
                hasSampleMusicImported: libraryStore.hasSampleMusicImported,
                storageUsage: storageUsage
            ),
            actions: MobileSettingsActions(
                onOpenSupporter: { presentation.presentUtilitySheet(.supporter) },
                onSelectAppIcon: { icon in
                    var updated = libraryStore.cosmetics
                    let succeeded = await supporter.applyAppIcon(icon, updating: &updated)
                    if succeeded {
                        libraryStore.updateCosmetics(updated)
                        return nil
                    }
                    return supporter.errorMessage ?? String(localized: "Could not change the app icon on this device.")
                },
                onStartLoudnessScan: { playback.startBackgroundLoudnessScan() },
                onStopLoudnessScan: {
                    Task { await playback.stopBackgroundLoudnessScan() }
                },
                onOpenPerRouteEQ: { presentation.presentUtilitySheet(.eq) },
                onOpenSleepTimer: { presentation.presentUtilitySheet(.sleepTimer) },
                onOpenAddMusic: { presentation.presentUtilitySheet(.importHub) },
                onImportFromFiles: { presentation.presentFilePickerForImport() },
                onRescanLinkedFolders: {
                    Task {
                        await importManager.rescanLinkedFolders()
                        await libraryStore.reload()
                    }
                },
                onOpenWiFiTransfer: { presentation.presentUtilitySheet(.wifiTransfer) },
                onImportFromAppleMusic: {
                    Task {
                        _ = await importManager.importFromAppleMusicLibrary()
                        await libraryStore.reload()
                    }
                },
                onImportSampleMusic: {
                    Task {
                        await importManager.importSampleMusic()
                        await libraryStore.reload()
                    }
                },
                onOpenMacSync: {
                    presentation.presentMacSync(isPaired: !syncManager.pairedPeers.isEmpty)
                },
                onSyncNow: { Task { await syncManager.syncNow() } },
                onOpenSyncScope: { presentation.presentUtilitySheet(.syncScope) },
                onSyncScopeDidChange: { newScope in
                    Task { await syncManager.updateScope(newScope) }
                },
                onClearArtworkCache: {
                    MobileArtworkCache.shared.clearMemoryCache()
                    try await Task.detached(priority: .utility) {
                        try MobileStorageUsage.clearArtworkCacheDirectory()
                    }.value
                    let refreshed = await Task.detached(priority: .utility) {
                        MobileStorageUsage.measure()
                    }.value
                    storageUsage = refreshed
                }
            ),
            syncManager: syncManager,
            playbackClock: playback.clock,
            albumNotesStore: libraryStore.albumNotesStore
        )
        .task {
            // Measure storage usage lazily only when Settings opens instead of walking disk on every reload (E-P0-2).
            storageUsage = await Task.detached(priority: .utility) {
                MobileStorageUsage.measure()
            }.value
        }
    }
}

/// Non-destructive recovery view shown when durable SQLite storage fails to open on launch (C5).
/// Prevents silently substituting an in-memory database where user imports or edits would vanish on quit.
private struct MobileDatabaseRecoveryView: View {
    let errorMessage: String
    let databaseURL: URL
    let onRetry: () -> Void

    @Environment(\.mobileThemePalette) private var palette
    @State private var freeSpaceText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .font(.system(size: 48, weight: .medium))
                        .foregroundStyle(palette.criticalColor)
                        .padding(.top, 36)
                        .accessibilityHidden(true)

                    VStack(spacing: 8) {
                        Text("Library Storage Unavailable")
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)

                        Text("SonoKeep couldn't open your library database, so imports and edits are paused to protect your existing music.")
                            .font(.subheadline)
                            .foregroundStyle(palette.secondaryInk)
                            .multilineTextAlignment(.center)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Details", systemImage: "info.circle")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)

                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(palette.secondaryInk)

                        if let freeSpaceText {
                            Divider()
                            HStack {
                                Text("Available Device Storage")
                                    .font(.footnote)
                                    .foregroundStyle(palette.secondaryInk)
                                Spacer()
                                Text(freeSpaceText)
                                    .font(.footnote.monospacedDigit().weight(.medium))
                                    .foregroundStyle(palette.primaryInk)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(spacing: 12) {
                        Button(action: onRetry) {
                            Label("Try Opening Library Again", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .mobileProminentButtonTint()
                        .controlSize(.large)

                        Text("If storage is full, free up space in iOS Settings and tap Try Again. Your existing library file at \(databaseURL.lastPathComponent) has not been modified.")
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryInk)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
            }
            .background(palette.canvasBackground)
            .navigationTitle("SonoKeep")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            let values = try? databaseURL.deletingLastPathComponent().resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            )
            if let bytes = values?.volumeAvailableCapacityForImportantUsage {
                freeSpaceText = fileSizeText(bytes)
            }
        }
    }
}

private struct MobileDeepLinkDestinationView: View {
    let destination: MobileDeepLinkDestination
    @ObservedObject var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        switch destination {
        case .loved:
            lovedList
        case .recentlyAdded:
            recentlyAddedList
        default:
            AlbumsGridView(store: store)
        }
    }

    private var lovedList: some View {
        let lovedTracks = store.tracks.filter(\.isLoved)
        return List {
            if lovedTracks.isEmpty {
                ContentUnavailableView(
                    "No Loved Songs",
                    systemImage: "heart",
                    description: Text("Love songs while listening to find them quickly here.")
                )
                .listRowBackground(Color.clear)
            } else {
                Section {
                    HStack(spacing: 12) {
                        Button {
                            store.play(tracks: lovedTracks, startingAt: 0)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .mobileButtonLabel()
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .mobileProminentButtonTint()

                        Button {
                            store.play(tracks: lovedTracks.shuffled(), startingAt: 0)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .mobileButtonLabel()
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .listRowSeparator(.hidden)
                }

                Section {
                    ForEach(Array(lovedTracks.enumerated()), id: \.element.id) { index, track in
                        Button {
                            store.play(tracks: lovedTracks, startingAt: index)
                        } label: {
                            HStack(spacing: 12) {
                                MobileArtworkImage(
                                    artworkHash: track.artworkHash,
                                    trackFilePath: track.filePath,
                                    size: 44,
                                    cornerRadius: 6,
                                    cache: store.artworkCache
                                )
                                .frame(width: 44, height: 44)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.displayTitle)
                                        .font(.body)
                                        .foregroundStyle(palette.primaryInk)
                                        .lineLimit(1)
                                    Text(track.artistDisplay)
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(palette.canvasBackground)
                        .mobilePointerHover(.highlight)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.canvasBackground)
        .navigationTitle("Loved")
        .iPadNowPlayingToolbarItem()
    }

    private var recentlyAddedList: some View {
        let recent = store.recentlyAddedAlbums(limit: 40)
        return MobileList {
            if recent.isEmpty {
                ContentUnavailableView {
                    MobileEmptyTitle("No Recently Added Albums", systemImage: "clock")
                } description: {
                    Text("Newly synced or imported albums will appear here.")
                }
                .listRowBackground(Color.clear)
            } else {
                ForEach(recent) { album in
                    NavigationLink {
                        AlbumDetailView(albumID: album.id, store: store)
                    } label: {
                        HStack(spacing: 12) {
                            MobileArtworkImage(
                                artworkHash: album.artworkHash,
                                trackFilePath: album.tracks.first?.filePath,
                                size: 48,
                                cornerRadius: 6,
                                cache: store.artworkCache
                            )
                            .frame(width: 48, height: 48)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title)
                                    .font(.body)
                                    .foregroundStyle(palette.primaryInk)
                                    .lineLimit(1)
                                Text(album.albumArtist)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .mobilePointerHover(.highlight)
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .navigationTitle("Recently Added")
        .iPadNowPlayingToolbarItem()
    }
}

private struct UtilitySheetDestinationView: View {
    @ObservedObject var container: MobileAppContainer
    @Environment(\.dismiss) private var dismiss
    let sheet: MobileAppContainer.ActiveUtilitySheet

    var body: some View {
        switch sheet {
        case .macPairing:
            if let syncManager = container.syncManager {
                MacSyncPairingSheet(syncManager: syncManager)
                    .mobilePresentationSizingForm()
            }
        case .macSync:
            if let syncManager = container.syncManager {
                NavigationStack {
                    MacSyncDetailView(syncManager: syncManager)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
                .mobilePresentationSizingPage()
            }
        case .wifiTransfer:
            if let importManager = container.importManager {
                NavigationStack {
                    WiFiBrowserTransferView(importManager: importManager, showsDoneButton: true)
                }
                .mobilePresentationSizingForm()
            }
        case .eq:
            PerRouteEQSheet(controller: container.playbackController)
                .mobilePresentationSizingPage()
        case .sleepTimer:
            SleepTimerSheet(controller: container.playbackController)
                .mobilePresentationSizingForm()
                .presentationDetents([.medium, .large])
        case .supporter:
            if let libraryStore = container.libraryStore {
                NavigationStack {
                    SupporterView(
                        libraryStore: libraryStore,
                        supporterManager: container.supporterManager,
                        showsDoneButton: true
                    )
                }
                .mobilePresentationSizingPage()
            }
        case .syncScope:
            if let syncManager = container.syncManager {
                NavigationStack {
                    MobileSyncScopeEditorView(
                        syncManager: syncManager,
                        isPresentedAsSheet: true
                    )
                }
                .mobilePresentationSizingPage()
            }
        case .importHub:
            if let importManager = container.importManager,
               let libraryStore = container.libraryStore,
               let syncManager = container.syncManager {
                ImportHubModalHost(
                    container: container,
                    importManager: importManager,
                    libraryStore: libraryStore,
                    syncManager: syncManager
                )
                .mobilePresentationSizingPage()
            }
        }
    }
}

/// Hosts `ImportHubView` inside its own sheet with a dedicated local Mac Sync sheet binding so
/// tapping "Sync from Your Mac" never mutates a parent sheet binding in place (`IPH-M2`).
private struct ImportHubModalHost: View {
    @ObservedObject var container: MobileAppContainer
    let importManager: MobileImportManager
    @ObservedObject var libraryStore: MobileLibraryStore
    @ObservedObject var syncManager: MobileSyncManager
    @State private var macSyncSheet: MobileAppContainer.ActiveUtilitySheet?

    var body: some View {
        NavigationStack {
            ImportHubView(
                importManager: importManager,
                showSampleMusicOption: !libraryStore.hasSampleMusicImported,
                showsDoneButton: true,
                onOpenMacSync: {
                    macSyncSheet = syncManager.pairedPeers.isEmpty ? .macPairing : .macSync
                }
            )
        }
        .sheet(item: $macSyncSheet) { nested in
            UtilitySheetDestinationView(container: container, sheet: nested)
                .mobileSheetTheme()
        }
    }
}

/// Hosts nested utility sheets and file pickers ONLY when mounted inside a compact sheet
/// (Settings / Add Music / Mac Sync on iPhone or narrow Split View), preventing duplicate
/// presentation hosts on iPad regular-width columns (`IPD-B2`).
private struct CompactNestedSheetHost<Content: View>: View {
    @ObservedObject var container: MobileAppContainer
    @ObservedObject var presentation: MobileScenePresentationState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.mobileShellLayoutTier) private var shellLayoutTier
    @State private var nestedFileImporterErrorMessage: String?
    let content: () -> Content

    init(
        container: MobileAppContainer,
        presentation: MobileScenePresentationState,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.container = container
        self.presentation = presentation
        self.content = content
    }

    private var usesCompactNestedHost: Bool {
        // Match MobileAdaptiveShellView's exact layoutTier decision so iPad 1/3 & 1/2 Split View
        // (`layoutTier == .split`, `horizontalSizeClass == .compact`) never mounts duplicate sheets.
        if let shellLayoutTier {
            return shellLayoutTier == .compact
        }
        return horizontalSizeClass != .regular
    }

    @ViewBuilder
    var body: some View {
        if !usesCompactNestedHost {
            content()
        } else {
            content()
                .sheet(item: $presentation.compactNestedSheet) { sheet in
                    UtilitySheetDestinationView(container: container, sheet: sheet)
                        .mobileTheme(
                            cosmetics: container.libraryStore?.cosmetics ?? CosmeticPreferences(),
                            entitlement: container.supporterManager.entitlement
                        )
                        .environment(\.nowPlayingLibrary, container.libraryStore)
                        .environment(\.mobileOpenSubsonicStore, container.openSubsonicStore)
                        .environment(\.mobileRadioStore, container.radioStore)
                        .environment(\.mobilePlaybackController, container.playbackController)
                        .environment(\.mobileSyncManager, container.syncManager)
                }
                .fileImporter(
                    isPresented: $presentation.isPickingFilesInsideCompactSheet,
                    allowedContentTypes: ImportHubView.importableAudioContentTypes + [.folder],
                    allowsMultipleSelection: true
                ) { result in
                    switch result {
                    case .success(let urls) where !urls.isEmpty:
                        guard let importManager = container.importManager,
                              let libraryStore = container.libraryStore else { return }
                        Task {
                            await importManager.importFileURLs(urls, linkFolderIfPossible: true)
                            await libraryStore.reload()
                        }
                    case .success:
                        break
                    case .failure(let error):
                        nestedFileImporterErrorMessage = UserFacingErrorFormatter.format(
                            error,
                            fallback: String(localized: "Couldn't open the selected files. Try again.")
                        )
                    }
                }
                .alert(
                    "Import Failed",
                    isPresented: Binding(
                        get: { nestedFileImporterErrorMessage != nil },
                        set: { if !$0 { nestedFileImporterErrorMessage = nil } }
                    )
                ) {
                    Button("OK", role: .cancel) { nestedFileImporterErrorMessage = nil }
                } message: {
                    Text(nestedFileImporterErrorMessage ?? "")
                }
        }
    }
}

private struct CompactNowPlayingSheetHost: View {
    @ObservedObject var libraryStore: MobileLibraryStore
    @ObservedObject var playback: MobilePlaybackController
    @ObservedObject var supporter: SupporterStoreManager
    @Binding var panel: IPadNowPlayingPanel?

    var body: some View {
        NowPlayingView(
            controller: playback,
            style: supporter.entitlement.isSupporter ? libraryStore.cosmetics.nowPlayingStyle : .standard,
            panel: $panel
        )
        .environment(\.nowPlayingLibrary, libraryStore)
    }
}

private struct IPadNowPlayingSheetHost: View {
    enum LocalSheet: String, Identifiable {
        case eq
        case sleepTimer
        var id: String { rawValue }
    }

    @ObservedObject var container: MobileAppContainer
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var supporter: SupporterStoreManager
    @Binding var selectedPanel: IPadNowPlayingPanel
    let openNowPlayingWindow: () -> Void

    @State private var localSheet: LocalSheet?
    @Environment(\.dismiss) private var dismiss

    init(
        container: MobileAppContainer,
        libraryStore: MobileLibraryStore,
        playback: MobilePlaybackController,
        selectedPanel: Binding<IPadNowPlayingPanel>,
        openNowPlayingWindow: @escaping () -> Void
    ) {
        self.container = container
        self._libraryStore = ObservedObject(wrappedValue: libraryStore)
        self._playback = ObservedObject(wrappedValue: playback)
        self._supporter = ObservedObject(wrappedValue: container.supporterManager)
        self._selectedPanel = selectedPanel
        self.openNowPlayingWindow = openNowPlayingWindow
    }

    var body: some View {
        let state = IPadNowPlayingState(from: playback)
        let actions = container.makeNowPlayingActions(
            openNowPlayingWindow: {
                openNowPlayingWindow()
                dismiss()
            },
            onOpenEQ: { localSheet = .eq },
            onOpenSleepTimer: { localSheet = .sleepTimer },
            onDismiss: { dismiss() }
        )

        IPadNowPlayingSplitView(
            state: state,
            actions: actions,
            selectedPanel: $selectedPanel,
            showWindowControls: true,
            clock: playback.clock,
            artwork: { track in
                MobileArtworkImage(
                    artworkHash: track?.artworkHash,
                    trackFilePath: track?.filePath,
                    size: 440,
                    cornerRadius: 0,
                    showsBorder: false,
                    isRawFrameContent: true
                )
            }
        )
        .environment(\.nowPlayingLibrary, libraryStore)
        .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
        .sheet(item: $localSheet) { sheet in
            switch sheet {
            case .eq:
                PerRouteEQSheet(controller: playback)
                    .mobilePresentationSizingPage()
                    .mobileSheetTheme()
            case .sleepTimer:
                SleepTimerSheet(controller: playback)
                    .mobilePresentationSizingForm()
                    .presentationDetents([.medium, .large])
                    .mobileSheetTheme()
            }
        }
    }
}

private struct SonoKeepNowPlayingSceneRoot: View {
    enum LocalSheet: String, Identifiable {
        case eq
        case sleepTimer
        var id: String { rawValue }
    }

    let container: MobileAppContainer
    let syncManager: MobileSyncManager
    @StateObject private var music: MobileMusicWorkspace
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var supporter: SupporterStoreManager

    @State private var localSheet: LocalSheet?
    @Environment(\.openWindow) private var openWindow

    init(
        container: MobileAppContainer,
        libraryStore: MobileLibraryStore,
        playback: MobilePlaybackController,
        importManager: MobileImportManager,
        syncManager: MobileSyncManager
    ) {
        self.container = container
        self.syncManager = syncManager
        self._music = StateObject(wrappedValue: MobileMusicWorkspace(
            store: libraryStore, player: playback, importer: importManager))
        self._libraryStore = ObservedObject(wrappedValue: libraryStore)
        self._playback = ObservedObject(wrappedValue: playback)
        self._supporter = ObservedObject(wrappedValue: container.supporterManager)
    }

    var body: some View {
        IPadNowPlayingWindowView(
            state: IPadNowPlayingState(from: playback),
            actions: container.makeNowPlayingActions(
                showLibraryWindow: { openWindow(id: MobileWindowID.main) },
                onOpenEQ: { localSheet = .eq },
                onOpenSleepTimer: { localSheet = .sleepTimer }
            ),
            cosmetics: libraryStore.cosmetics,
            entitlement: supporter.entitlement,
            clock: playback.clock,
            artwork: { track in
                MobileArtworkImage(
                    artworkHash: track?.artworkHash,
                    trackFilePath: track?.filePath,
                    size: 440,
                    cornerRadius: 0,
                    showsBorder: false,
                    isRawFrameContent: true
                )
            }
        )
        .musicHost()
        .environment(\.nowPlayingLibrary, libraryStore)
        .environment(\.mobilePlaybackController, playback)
        .environment(\.mobileSyncManager, syncManager)
        .environment(\.musicWorkspace, music)
        .sheet(item: $localSheet) { sheet in
            switch sheet {
            case .eq:
                PerRouteEQSheet(controller: playback)
                    .mobilePresentationSizingPage()
                    .mobileSheetTheme()
            case .sleepTimer:
                SleepTimerSheet(controller: playback)
                    .mobilePresentationSizingForm()
                    .presentationDetents([.medium, .large])
                    .mobileSheetTheme()
            }
        }
    }
}

// MARK: - Store pictures only (temporary branch, never merged)
import SonoKeepSync
import Network

@MainActor final class FilmControl: ObservableObject {
    static let shared = FilmControl()
    static let on = true
    @Published var serial = 0
    var sheet: String?; var panel: String?; var now: Bool?; var go: String?; var album: String?
    private var last: Data?; private var timer: Timer?
    private var hold: (@MainActor () -> Void)?
    weak var scene: MobileScenePresentationState?
    weak var container: MobileAppContainer?
    static var root: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    func start(_ c: MobileAppContainer) {
        guard timer == nil else { return }
        container = c
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in Task { @MainActor in FilmControl.shared.poll() } }
    }
    private func reply(_ s: String) { try? s.data(using: .utf8)?.write(to: Self.root.appendingPathComponent("film.out")) }
    private func poll() {
        hold?()
        guard let d = try? Data(contentsOf: Self.root.appendingPathComponent("film.json")), d != last else { return }
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        last = d
        Task { await apply(o) }
    }
    private func merge(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] {
        a.merging(b) { x, y in
            if let y = y as? [String: Any], y["!"] != nil { return y.filter { $0.key != "!" } }
            if let x = x as? [String: Any], let y = y as? [String: Any] { return self.merge(x, y) }
            return y
        }
    }
    private func apply(_ o: [String: Any]) async {
        guard let c = container, let lib = c.libraryStore else { reply("no library"); return }
        let p = c.playbackController
        var note = "done"
        if let paths = o["import"] as? [String] { await c.importManager?.importFileURLs(paths.map { URL(fileURLWithPath: $0) }, linkFolderIfPossible: false) }
        if let s = o["settings"] as? [String: Any] {
            do {
                let base = try JSONSerialization.jsonObject(with: JSONEncoder().encode(MobileStudioSettings())) as? [String: Any] ?? [:]
                let v = try JSONDecoder().decode(MobileStudioSettings.self, from: JSONSerialization.data(withJSONObject: merge(base, s)))
                UserDefaults.standard.set(try JSONEncoder().encode(v), forKey: "mobile.studio.preferences.v1")
            } catch { note = "settings: \(error)" }
        }
        let all: [Track] = lib.tracks
        if let title = o["song"] as? String {
            if let t = all.first(where: { $0.title == title }) {
                let list = all.filter { $0.album == t.album }.sorted { ($0.trackNumber ?? 0) < ($1.trackNumber ?? 0) }
                let at = o["seek"] as? Double ?? 84
                let lrc = o["lrc"] as? String
                let out = ["de": "Kopfhörer", "es": "Auriculares", "fr": "Écouteurs", "ja": "ヘッドフォン", "ko": "헤드폰", "zh": "耳机"][String((Locale.preferredLanguages.first ?? "en").prefix(2))] ?? "Headphones"
                p.queue = list; p.currentQueueIndex = list.firstIndex { $0.id == t.id } ?? 0; p.currentTrack = t
                hold = { [weak p] in
                    guard let p else { return }
                    if p.currentTrack?.id != t.id { p.currentTrack = t }
                    if p.lastPlaybackError != nil { p.lastPlaybackError = nil }
                    if let lrc, p.parsedSyncedLyrics.isEmpty { p.currentLyrics = LyricsData(plainText: nil, syncedLRC: lrc, language: "eng", source: "embedded"); p.parsedSyncedLyrics = LyricsManager.parseLRC(lrc).lines }
                    if !p.isPlaying { p.isPlaying = true }
                    if abs(p.clock.currentTime - at) > 0.01 { p.clock.currentTime = at }
                    if abs(p.clock.duration - t.durationSeconds) > 0.01 { p.clock.duration = t.durationSeconds }
                    if p.telemetry.sampleRateHz != 96_000 || p.telemetry.codecName != "FLAC" || p.telemetry.outputRouteKind != .wiredHeadphones {
                        var m = p.telemetry
                        m.codecName = "FLAC"; m.bitDepth = 24; m.sampleRateHz = 96_000; m.channels = 2
                        m.outputRouteName = out; m.outputRouteKind = .wiredHeadphones
                        m.outputSampleRateHz = 96_000; m.audioSessionSampleRateHz = 96_000; m.isLosslessSource = true
                        p.telemetry = m
                    }
                }
                hold?(); p.loadArtworkAndLyricsAsync(for: t)
            } else { note = "no song \(title)" }
        }
        if let g = o["eq"] as? [Double] {
            let curve = EQSettings(isEnabled: o["eqOn"] as? Bool ?? true, presetID: "custom", preampDb: o["preamp"] as? Double ?? -4, graphicGainsDb: g)
            p.perRouteEQ = PerRouteEQStore(settingsByRoute: [.wiredHeadphones: curve], settingsByDeviceName: [p.telemetry.outputRouteName: curve])
        }
        if let title = o["syncing"] as? String, let s = c.syncManager {
            let mac = "5B0C2E1A-MAC"
            s.pairedPeers = [SyncPeerRecord(peerID: mac, displayName: "Studio Mac", deviceModel: "MacBook Air", scope: SyncScopeConfiguration(syncEntireLibrary: true), pairedAt: Date().addingTimeInterval(-900_000), lastSyncAt: Date().addingTimeInterval(-86_000))]
            s.discoveredMacs = [SyncDiscoveredMac(peerID: mac, displayName: "Studio Mac", endpoint: .hostPort(host: "192.168.1.20", port: 52100), txtRecords: [:])]
            s.scope = SyncScopeConfiguration(syncEntireLibrary: true)
            s.phase = .syncing(completed: 214, total: 318, bytesPerSecond: 48.6 * 1_048_576, currentTrackTitle: title)
        }
        if o["link"] != nil {
            let k = StudioLinkSessionController.shared, t = p.currentTrack
            let outs = [StudioLinkOutputDevice(uid: "dac", name: "USB DAC", isActive: true), StudioLinkOutputDevice(uid: "mac", name: "MacBook Air Speakers")]
            k.connectionState = .connected(peerID: "5B0C2E1A-MAC", peerName: "Studio Mac"); k.selectedPeerID = "5B0C2E1A-MAC"; k.filmLive = true
            k.availableOutputDevices = outs; k.currentOutputUID = "dac"
            k.metersState.payload = StudioLinkMeterPayload(leftRMSdBFS: -15.2, rightRMSdBFS: -16.1, leftPeakdBFS: -4.8, rightPeakdBFS: -5.6, momentaryLUFS: -14.6, shortTermLUFS: -15.1, integratedLUFS: -15.8, correlation: 0.72, clippedSampleCount: 0, sampleRateHz: 96_000, bitDepth: 24, outputDeviceName: "USB DAC", isBitPerfect: true, trackTitle: t?.title ?? "", artistName: t?.artistDisplay ?? "", albumName: t?.album ?? "", currentTimeSeconds: 84, durationSeconds: t?.durationSeconds ?? 240, isPlaying: true, availableOutputs: outs, currentOutputUID: "dac", volumeLinear: 1)
        }
        if let names = o["transfers"] as? [String], let m = c.importManager {
            m.wifiTransferURL = "http://192.168.1.24:8080"; m.wifiTransferPIN = "408216"; m.isWiFiTransferRunning = true; m.isLocalWiFiAvailable = true; m.wifiTransferErrorMessage = nil
            m.wifiTransfers = names.enumerated().compactMap { i, n in
                all.first { $0.title == n }.map { WiFiTransferRecord(filename: "\($0.title).flac", displayTitle: $0.title, byteCount: Int64(41_000_000 + (i * 7_300_000) % 31_000_000), status: .imported) }
            }
        }
        sheet = o["sheet"] as? String; panel = o["panel"] as? String; now = o["now"] as? Bool; go = o["go"] as? String; album = o["album"] as? String
        if sheet == "supporter" { scene?.presentUtilitySheet(.supporter) } else if scene?.activeSheet == .supporter { scene?.activeSheet = nil }
        if o["rotate"] != nil {
            for s in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) { s.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { e in print("rotate", e) } }
        }
        if let scheme = o["scheme"] as? String { for w in windows { w.overrideUserInterfaceStyle = scheme == "dark" ? .dark : .light } }
        UIView.setAnimationsEnabled(false)
        serial += 1
        try? await Task.sleep(for: .seconds(0.4))
        UIView.setAnimationsEnabled(true)
        if let y = o["scroll"] as? Double, let s = mainScroll { s.setContentOffset(CGPoint(x: s.contentOffset.x, y: y - s.adjustedContentInset.top), animated: false) }
        if let w = o["wait"] as? Double { try? await Task.sleep(for: .seconds(w)) }
        reply("\(note) | \(o["id"] ?? "") | \(all.count) songs | \(p.currentTrack?.title ?? "-") | \(windows.first.map { "\($0.bounds.size)" } ?? "")")
    }
    private var windows: [UIWindow] { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { !$0.isHidden && $0.bounds.height > 300 } }
    private func scrolls(_ v: UIView) -> [UIScrollView] { (v as? UIScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
    private var mainScroll: UIScrollView? {
        guard let w = windows.last else { return nil }
        return scrolls(w).filter { $0.window != nil && $0.bounds.height > 200 && $0.contentSize.height > $0.bounds.height }.last
    }
    var destination: IPadSidebarDestination? {
        guard let go else { return nil }
        let p = go.split(separator: ":", maxSplits: 1).map(String.init)
        switch p[0] {
        case "home", "homeEdit": return .home
        case "library": return MobileLibraryCategory(rawValue: p.count > 1 ? p[1] : "").map { .library($0) }
        case "studioLink": return .studioLink
        case "macSync": return .macSync
        case "import": return .importMusic
        case "settings": return .settings
        default: return nil
        }
    }
}

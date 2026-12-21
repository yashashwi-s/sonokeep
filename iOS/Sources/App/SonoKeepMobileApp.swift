import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepSync

/// Per-window modal presentation state so multiple iPadOS windows never collide on shared
/// sheet or file-importer bindings (`IPD-B2`).
@MainActor
final class MobileScenePresentationState: ObservableObject {
    @Published var showingListeningRoom = true
    @Published var activeSheet: MobileAppContainer.ActiveUtilitySheet?
    @Published var compactNestedSheet: MobileAppContainer.ActiveUtilitySheet?
    @Published var isCompactSheetPresented = false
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

    private static let widgetAccentDefaultsKey = "audio.sonokeep.mobile.activeAccentRawValue.v1"

    private(set) var database: LibraryDatabase
    private(set) var libraryStore: MobileLibraryStore
    private(set) var playbackController: MobilePlaybackController
    private(set) var importManager: MobileImportManager
    private(set) var syncManager: MobileSyncManager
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
        let db: LibraryDatabase
        var openFailureMessage: String?
        if isRunningUnitTests {
            db = (try? LibraryDatabase.inMemory()) ?? {
                fatalError("Unable to initialize test LibraryDatabase")
            }()
        } else {
            do {
                db = try LibraryDatabase(url: MobileAppGroup.databaseURL)
            } catch {
                openFailureMessage = UserFacingErrorFormatter.format(
                    error,
                    fallback: "SonoKeep couldn't open your library database on this device."
                )
                db = (try? LibraryDatabase.inMemory()) ?? {
                    fatalError("Unable to initialize SonoKeep recovery fallback database")
                }()
            }
        }

        let defaults = isRunningUnitTests
            ? UserDefaults(suiteName: "audio.sonokeep.tests.host") ?? .standard
            : (UserDefaults(suiteName: MobileAppGroup.identifier) ?? .standard)
        self.sharedDefaults = defaults
        self.database = db
        self.databaseOpenError = openFailureMessage
        self.libraryStore = MobileLibraryStore(
            database: db,
            artworkCache: .shared,
            userDefaults: defaults
        )
        self.playbackController = MobilePlaybackController(
            database: db,
            userDefaults: defaults,
            enableSystemIntegration: !isRunningUnitTests
        )
        self.importManager = MobileImportManager(database: db)
        self.syncManager = MobileSyncManager(
            database: db,
            observeAppLifecycle: !isRunningUnitTests,
            albumNotesStore: self.libraryStore.albumNotesStore
        )
        self.openSubsonicStore = MobileOpenSubsonicStore(userDefaults: defaults)
        self.radioStore = MobileRadioStore(userDefaults: defaults)
        self.supporterManager = SupporterStoreManager(userDefaults: defaults)

        libraryStore.attachPlaybackController(playbackController)
        libraryStore.onTracksDeleted = { [weak playbackController] deletedIDs in
            playbackController?.removeTracks(withIDs: deletedIDs)
        }
        syncWidgetAccentDefaults(reloadTimelines: false)

        if !isRunningUnitTests && openFailureMessage == nil {
            MobileIntentRouter.shared.attach(
                playbackController: playbackController,
                database: db
            )

            Task { [weak self] in
                guard let self else { return }
                await self.playbackController.restoreLastSessionIfNeeded()
                await self.importManager.ingestShareExtensionInbox()
                await self.libraryStore.reload()
                await self.playbackController.refreshSavedQueues()
                // C4: Do NOT fetch StoreKit products on startup; keep launch strictly zero-network.
                self.syncWidgetAccentDefaults(reloadTimelines: true)
                self.hasCompletedInitialStartup = true
                if !self.syncManager.pairedPeers.isEmpty && self.syncManager.autoSyncEnabled {
                    self.syncManager.startDiscovery()
                }
                if self.playbackController.loudnessLevellingEnabled {
                    self.playbackController.startBackgroundLoudnessScan()
                }
            }
        }
    }

    /// Re-opens the durable SQLite database and rebuilds all dependent services cleanly (C5 recovery flow).
    func retryDurableDatabaseAccess() {
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        do {
            let durableDB = try LibraryDatabase(url: MobileAppGroup.databaseURL)
            self.database = durableDB
            self.libraryStore = MobileLibraryStore(
                database: durableDB,
                artworkCache: .shared,
                userDefaults: sharedDefaults
            )
            self.playbackController = MobilePlaybackController(
                database: durableDB,
                userDefaults: sharedDefaults,
                enableSystemIntegration: !isRunningUnitTests
            )
            self.importManager = MobileImportManager(database: durableDB)
            self.syncManager = MobileSyncManager(
                database: durableDB,
                observeAppLifecycle: !isRunningUnitTests,
                albumNotesStore: self.libraryStore.albumNotesStore
            )
            self.libraryStore.attachPlaybackController(self.playbackController)
            self.libraryStore.onTracksDeleted = { [weak playback = self.playbackController] deletedIDs in
                playback?.removeTracks(withIDs: deletedIDs)
            }
            self.databaseOpenError = nil
            self.containerGeneration &+= 1
            if !isRunningUnitTests {
                MobileIntentRouter.shared.attach(
                    playbackController: self.playbackController,
                    database: durableDB
                )
                Task { [weak self] in
                    guard let self else { return }
                    await self.playbackController.restoreLastSessionIfNeeded()
                    await self.importManager.ingestShareExtensionInbox()
                    await self.libraryStore.reload()
                    await self.playbackController.refreshSavedQueues()
                    self.syncWidgetAccentDefaults(reloadTimelines: true)
                    self.hasCompletedInitialStartup = true
                    if !self.syncManager.pairedPeers.isEmpty && self.syncManager.autoSyncEnabled {
                        self.syncManager.startDiscovery()
                    }
                    if self.playbackController.loudnessLevellingEnabled {
                        self.playbackController.startBackgroundLoudnessScan()
                    }
                }
            }
        } catch {
            databaseOpenError = UserFacingErrorFormatter.format(
                error,
                fallback: "SonoKeep still couldn't open your library database. Check available device storage and try again."
            )
        }
    }

    func handleForegroundActive() {
        guard databaseOpenError == nil else { return }
        guard hasCompletedInitialStartup else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.importManager.ingestShareExtensionInbox()
            // Throttle linked-folder disk walks to at most once every 5 minutes on foreground resume (E-P0-2).
            let now = Date()
            if !self.importManager.linkedFolders.isEmpty,
               now.timeIntervalSince(self.lastLinkedFolderRescanAt) >= 300 {
                self.lastLinkedFolderRescanAt = now
                await self.importManager.rescanLinkedFolders()
            }
        }
        if !syncManager.pairedPeers.isEmpty && syncManager.autoSyncEnabled {
            syncManager.startDiscovery()
        }
    }

    func syncWidgetAccentDefaults(reloadTimelines: Bool = true) {
        let activeRaw: String
        if let supporterAccent = libraryStore.cosmetics.activeSupporterAccent(entitlement: supporterManager.entitlement) {
            activeRaw = "supporter:\(supporterAccent.rawValue)"
        } else {
            activeRaw = libraryStore.cosmetics.freeAccent.rawValue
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
            presentation.presentMacSync(isPaired: !syncManager.pairedPeers.isEmpty)
        case .fromFiles:
            presentation.presentFilePickerForImport()
        case .trySampleMusic:
            presentation.showingListeningRoom = true
        }
    }

    func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "sonokeep" {
            _ = MobileIntentRouter.shared.handleURL(url)
            return
        }
        guard url.isFileURL else { return }
        Task {
            await importManager.importFileURLs([url], linkFolderIfPossible: false)
            await libraryStore.reload()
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
                } else {
                    Task { await self.libraryStore.toggleLoved(for: track) }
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
    @StateObject private var container = MobileAppContainer.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup("SonoKeep", id: MobileWindowID.main) {
            SonoKeepMainSceneRoot(container: container)
                .id(container.containerGeneration)
                .modifier(StudioSceneModifier(library: container.libraryStore, store: container.supporterManager, playback: container.playbackController))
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
            case .inactive, .background:
                guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                container.playbackController.checkpointSession()
                if newPhase == .background { container.syncManager.handleAppDidEnterBackground() }
            default:
                break
            }
        }

        WindowGroup("Now Playing", id: MobileWindowID.nowPlaying) {
            SonoKeepNowPlayingSceneRoot(container: container)
                .modifier(StudioSceneModifier(library: container.libraryStore, store: container.supporterManager, playback: container.playbackController))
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
    @ObservedObject var container: MobileAppContainer
    @StateObject private var music: MobileMusicWorkspace
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var importManager: MobileImportManager
    @ObservedObject private var syncManager: MobileSyncManager
    @ObservedObject private var supporter: SupporterStoreManager

    @StateObject private var presentation = MobileScenePresentationState()
    @StateObject private var dropChange = LibraryChange()

    @Environment(\.openWindow) private var openWindow
    @State private var isSearching = false
    @State private var storageUsage: MobileStorageUsage?
    @State private var fileImporterErrorMessage: String?

    init(container: MobileAppContainer) {
        self.container = container
        self._music = StateObject(wrappedValue: MobileMusicWorkspace(
            store: container.libraryStore, player: container.playbackController, importer: container.importManager))
        self._libraryStore = ObservedObject(wrappedValue: container.libraryStore)
        self._playback = ObservedObject(wrappedValue: container.playbackController)
        self._importManager = ObservedObject(wrappedValue: container.importManager)
        self._syncManager = ObservedObject(wrappedValue: container.syncManager)
        self._supporter = ObservedObject(wrappedValue: container.supporterManager)
    }

    private var nowPlayingState: IPadNowPlayingState {
        IPadNowPlayingState(from: playback)
    }

    private var nowPlayingActions: IPadNowPlayingActions {
        container.makeNowPlayingActions(
            presentation: presentation,
            openNowPlayingWindow: {
                openWindow(id: MobileWindowID.nowPlaying)
            }
        )
    }

    private var cosmeticsBinding: Binding<CosmeticPreferences> {
        Binding(
            get: { libraryStore.cosmetics },
            set: { libraryStore.updateCosmetics($0) }
        )
    }

    private var sleepTimerStaticStatusText: String {
        switch playback.sleepTimerMode {
        case .endOfSong: return "End of this song"
        case .endOfAlbum: return "End of this album"
        case .endOfQueue: return "End of queue"
        case .timed: return "Timer active"
        case .off: return playback.sleepTimerEndOfSong ? "End of this song" : "Off"
        }
    }

    var body: some View {
        if let dbError = container.databaseOpenError {
            MobileDatabaseRecoveryView(
                errorMessage: dbError,
                databaseURL: MobileAppGroup.databaseURL,
                onRetry: { container.retryDurableDatabaseAccess() }
            )
            .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
        } else {
            mainShellContent.modifier(SavedQueueResumeFeedback())
                .musicHost()
                .environment(\.musicWorkspace, music)
        }
    }

    private var mainShellContent: some View {
        MobileAdaptiveShellView(
            isLoadingInitialLibrary: !libraryStore.hasCompletedInitialLoad,
            isLibraryEmpty: libraryStore.hasCompletedInitialLoad && libraryStore.isEmpty,
            cosmetics: libraryStore.cosmetics,
            entitlement: supporter.entitlement,
            sidebarPlaylists: libraryStore.manualPlaylists,
            sidebarSmartPlaylists: libraryStore.smartPlaylists,
            syncPhase: syncManager.phase,
            nowPlayingState: nowPlayingState,
            nowPlayingActions: nowPlayingActions,
            playbackClock: playback.clock,
            onDropAudioURLs: { urls in
                Task {
                    await importManager.importFileURLs(urls, linkFolderIfPossible: false)
                    await libraryStore.reload()
                }
            },
            onDropTracksToPlaylist: { trackIDs, playlistID in
                dropChange.perform("Could not add the dropped songs") {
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
                if presentation.showingListeningRoom && libraryStore.lastErrorMessage == nil
                    && fileImporterErrorMessage == nil && importManager.lastRefusalMessage == nil {
                    MobileListeningFlightView(room: music.flight, done: {
                        presentation.showingListeningRoom = false
                        Task { await libraryStore.reload() }
                    }, add: { presentation.presentUtilitySheet(.importHub) },
                       files: { presentation.presentFilePickerForImport() },
                       mac: { container.handleEmptyStateAction(.fromMac, presentation: presentation) })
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
                                return supporter.errorMessage ?? "Could not change the app icon on this device."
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
        )
        .libraryChangeFeedback(dropChange)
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
                    fallback: "Couldn't open the selected files. Try again."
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
                freeSpaceText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .mobileProminentButtonTint()

                        Button {
                            store.play(tracks: lovedTracks.shuffled(), startingAt: 0)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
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
                        .mobilePointerHover(.highlight)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Loved")
        .iPadNowPlayingToolbarItem()
    }

    private var recentlyAddedList: some View {
        let recent = store.recentlyAddedAlbums(limit: 40)
        return List {
            if recent.isEmpty {
                ContentUnavailableView(
                    "No Recently Added Albums",
                    systemImage: "clock",
                    description: Text("Newly synced or imported albums will appear here.")
                )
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
            MacSyncPairingSheet(syncManager: container.syncManager)
                .mobilePresentationSizingForm()
        case .macSync:
            NavigationStack {
                MacSyncDetailView(syncManager: container.syncManager)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { dismiss() }
                        }
                    }
            }
            .mobilePresentationSizingPage()
        case .wifiTransfer:
            NavigationStack {
                WiFiBrowserTransferView(importManager: container.importManager, showsDoneButton: true)
            }
            .mobilePresentationSizingForm()
        case .eq:
            PerRouteEQSheet(controller: container.playbackController)
                .mobilePresentationSizingPage()
        case .sleepTimer:
            SleepTimerSheet(controller: container.playbackController)
                .mobilePresentationSizingForm()
                .presentationDetents([.medium, .large])
        case .supporter:
            NavigationStack {
                SupporterView(
                    libraryStore: container.libraryStore,
                    supporterManager: container.supporterManager,
                    showsDoneButton: true
                )
            }
            .mobilePresentationSizingPage()
        case .syncScope:
            NavigationStack {
                MobileSyncScopeEditorView(
                    syncManager: container.syncManager,
                    isPresentedAsSheet: true
                )
            }
            .mobilePresentationSizingPage()
        case .importHub:
            ImportHubModalHost(container: container)
                .mobilePresentationSizingPage()
        }
    }
}

/// Hosts `ImportHubView` inside its own sheet with a dedicated local Mac Sync sheet binding so
/// tapping "Sync from Your Mac" never mutates a parent sheet binding in place (`IPH-M2`).
private struct ImportHubModalHost: View {
    @ObservedObject var container: MobileAppContainer
    @State private var macSyncSheet: MobileAppContainer.ActiveUtilitySheet?

    var body: some View {
        NavigationStack {
            ImportHubView(
                importManager: container.importManager,
                showSampleMusicOption: !container.libraryStore.hasSampleMusicImported,
                showsDoneButton: true,
                onOpenMacSync: {
                    macSyncSheet = container.syncManager.pairedPeers.isEmpty ? .macPairing : .macSync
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
                            cosmetics: container.libraryStore.cosmetics,
                            entitlement: container.supporterManager.entitlement
                        )
                        .environment(\.mobileSyncManager, container.syncManager)
                }
                .fileImporter(
                    isPresented: $presentation.isPickingFilesInsideCompactSheet,
                    allowedContentTypes: ImportHubView.importableAudioContentTypes + [.folder],
                    allowsMultipleSelection: true
                ) { result in
                    if case .success(let urls) = result, !urls.isEmpty {
                        Task {
                            await container.importManager.importFileURLs(urls, linkFolderIfPossible: true)
                            await container.libraryStore.reload()
                        }
                    }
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
        selectedPanel: Binding<IPadNowPlayingPanel>,
        openNowPlayingWindow: @escaping () -> Void
    ) {
        self.container = container
        self._libraryStore = ObservedObject(wrappedValue: container.libraryStore)
        self._playback = ObservedObject(wrappedValue: container.playbackController)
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

    @ObservedObject var container: MobileAppContainer
    @StateObject private var music: MobileMusicWorkspace
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var supporter: SupporterStoreManager

    @State private var localSheet: LocalSheet?
    @Environment(\.openWindow) private var openWindow

    init(container: MobileAppContainer) {
        self.container = container
        self._music = StateObject(wrappedValue: MobileMusicWorkspace(
            store: container.libraryStore, player: container.playbackController, importer: container.importManager))
        self._libraryStore = ObservedObject(wrappedValue: container.libraryStore)
        self._playback = ObservedObject(wrappedValue: container.playbackController)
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
        .environment(\.mobileSyncManager, container.syncManager)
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

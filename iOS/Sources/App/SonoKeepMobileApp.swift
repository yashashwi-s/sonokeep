import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepSync

/// Shared `@MainActor` composition root holding the single SQLite database and all feature
/// controllers across every iPhone, iPad, multi-window, CarPlay, and App Intent scene.
@MainActor
final class MobileAppContainer: ObservableObject {
    static let shared = MobileAppContainer()

    let database: LibraryDatabase
    let libraryStore: MobileLibraryStore
    let playbackController: MobilePlaybackController
    let importManager: MobileImportManager
    let syncManager: MobileSyncManager
    let supporterManager: SupporterStoreManager

    @Published var activeSheet: ActiveUtilitySheet?
    @Published var compactNestedSheet: ActiveUtilitySheet?
    @Published var isCompactSheetPresented = false
    @Published var isPickingFilesForImport = false
    @Published var isPickingFilesInsideCompactSheet = false

    func presentUtilitySheet(_ sheet: ActiveUtilitySheet) {
        if isCompactSheetPresented {
            compactNestedSheet = sheet
        } else {
            activeSheet = sheet
        }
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
            activeSheet = nil
            isPickingFilesInsideCompactSheet = false
        }
    }

    enum ActiveUtilitySheet: String, Identifiable {
        case macPairing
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
        if isRunningUnitTests {
            db = (try? LibraryDatabase.inMemory()) ?? {
                fatalError("Unable to initialize test LibraryDatabase")
            }()
        } else if let diskDB = try? LibraryDatabase(url: MobileAppGroup.databaseURL) {
            db = diskDB
        } else {
            db = (try? LibraryDatabase.inMemory()) ?? {
                fatalError("Unable to initialize SonoKeep mobile LibraryDatabase")
            }()
        }

        let defaults = isRunningUnitTests
            ? UserDefaults(suiteName: "audio.sonokeep.tests.host") ?? .standard
            : (UserDefaults(suiteName: MobileAppGroup.identifier) ?? .standard)
        self.database = db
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
            observeAppLifecycle: !isRunningUnitTests
        )
        self.supporterManager = SupporterStoreManager(userDefaults: defaults)

        libraryStore.attachPlaybackController(playbackController)
        if !isRunningUnitTests {
            MobileIntentRouter.shared.attach(
                playbackController: playbackController,
                database: db
            )

            Task { [weak self] in
                guard let self else { return }
                await self.importManager.ingestShareExtensionInbox()
                await self.libraryStore.reload()
                await self.playbackController.refreshSavedQueues()
                await self.supporterManager.loadProduct()
                if !self.syncManager.pairedPeers.isEmpty {
                    self.syncManager.startDiscovery()
                }
                if self.playbackController.loudnessLevellingEnabled {
                    self.playbackController.startBackgroundLoudnessScan()
                }
            }
        }
    }

    func handleEmptyStateAction(_ action: MobileEmptyStateAction) {
        switch action {
        case .fromMac:
            presentUtilitySheet(.macPairing)
        case .fromFiles:
            presentFilePickerForImport()
        case .trySampleMusic:
            Task {
                await importManager.importSampleMusic()
                await libraryStore.reload()
            }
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
                Task { await self?.libraryStore.toggleLoved(for: track) }
            },
            onOpenEQ: onOpenEQ ?? { [weak self] in
                self?.presentUtilitySheet(.eq)
            },
            onOpenSleepTimer: onOpenSleepTimer ?? { [weak self] in
                self?.presentUtilitySheet(.sleepTimer)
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
            onSaveCurrentQueue: { [weak self] name in
                Task { await self?.playbackController.saveCurrentQueue(named: name) }
            },
            onSwitchSavedQueue: { [weak self] id in
                Task { await self?.playbackController.switchToSavedQueue(id) }
            },
            onDeleteSavedQueue: { [weak self] id in
                Task { await self?.playbackController.deleteSavedQueue(id) }
            },
            onOpenInNewWindow: openNowPlayingWindow,
            onShowLibraryWindow: showLibraryWindow,
            onDismiss: onDismiss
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
                .onOpenURL { url in
                    container.handleIncomingURL(url)
                }
        }
        .commands {
            MobileKeyboardCommands()
        }

        WindowGroup("Now Playing", id: MobileWindowID.nowPlaying) {
            SonoKeepNowPlayingSceneRoot(container: container)
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                Task {
                    await container.importManager.ingestShareExtensionInbox()
                    await container.importManager.rescanLinkedFolders()
                    await container.libraryStore.reload()
                }
                if !container.syncManager.pairedPeers.isEmpty {
                    container.syncManager.startDiscovery()
                }
            case .background:
                guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                container.syncManager.handleAppDidEnterBackground()
            default:
                break
            }
        }
    }
}

private struct SonoKeepMainSceneRoot: View {
    @ObservedObject var container: MobileAppContainer
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var importManager: MobileImportManager
    @ObservedObject private var syncManager: MobileSyncManager
    @ObservedObject private var supporter: SupporterStoreManager

    @Environment(\.openWindow) private var openWindow

    init(container: MobileAppContainer) {
        self.container = container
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
        container.makeNowPlayingActions(openNowPlayingWindow: {
            openWindow(id: MobileWindowID.nowPlaying)
        })
    }

    private var cosmeticsBinding: Binding<CosmeticPreferences> {
        Binding(
            get: { libraryStore.cosmetics },
            set: { libraryStore.updateCosmetics($0) }
        )
    }

    private var sleepTimerStatusText: String {
        if playback.sleepTimerEndOfSong {
            return "End of this song"
        }
        if let rem = playback.sleepTimerRemainingSeconds, rem > 0 {
            return MobileDesignTokens.formatDuration(rem)
        }
        return "Off"
    }

    var body: some View {
        MobileAdaptiveShellView(
            isLibraryEmpty: libraryStore.hasCompletedInitialLoad && libraryStore.isEmpty && !libraryStore.isLoading,
            cosmetics: libraryStore.cosmetics,
            entitlement: supporter.entitlement,
            sidebarPlaylists: libraryStore.manualPlaylists,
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
                Task {
                    try? await libraryStore.addTracks(trackIDs, toManualPlaylist: playlistID)
                }
            },
            onImportFromFiles: {
                container.presentFilePickerForImport()
            },
            onSyncWithMacNow: {
                Task { await syncManager.syncNow() }
            },
            onCompactSheetVisibilityChanged: { isPresented in
                container.handleCompactSheetVisibilityChanged(isPresented)
            },
            home: {
                MobileHomeView(
                    store: libraryStore,
                    onOpenEmptyStateAction: { action in
                        container.handleEmptyStateAction(action)
                    }
                )
            },
            compactLibrary: {
                MobileLibraryView(
                    store: libraryStore,
                    onOpenEmptyStateAction: { action in
                        container.handleEmptyStateAction(action)
                    }
                )
            },
            libraryCategory: { category in
                MobileLibraryCategoryDestinationView(category: category, store: libraryStore)
            },
            playlistDetail: { playlistID in
                ManualPlaylistDetailView(playlistID: playlistID, store: libraryStore)
            },
            search: {
                MobileSearchView(store: libraryStore)
            },
            compactNowPlaying: { _ in
                CompactNowPlayingSheetHost(
                    libraryStore: libraryStore,
                    playback: playback,
                    supporter: supporter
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
                    size: 40,
                    cornerRadius: MobileDesignTokens.artworkCompactRadius
                )
            },
            emptyState: {
                EmptyLibraryView(
                    isImporting: importManager.isImporting,
                    progressText: importManager.importProgressText,
                    statusMessage: importManager.lastImportSummary,
                    refusalMessage: importManager.lastRefusalMessage,
                    onFromMac: { container.handleEmptyStateAction(.fromMac) },
                    onFromFiles: { container.handleEmptyStateAction(.fromFiles) },
                    onTrySampleMusic: { container.handleEmptyStateAction(.trySampleMusic) }
                )
            },
            importHub: {
                CompactNestedSheetHost(container: container) {
                    ImportHubView(
                        importManager: importManager,
                        showSampleMusicOption: !libraryStore.hasSampleMusicImported,
                        onOpenMacSync: { container.presentUtilitySheet(.macPairing) }
                    )
                }
            },
            syncStatus: {
                CompactNestedSheetHost(container: container) {
                    MacSyncDetailView(syncManager: syncManager)
                }
            },
            settings: {
                CompactNestedSheetHost(container: container) {
                    MobileSettingsView(
                        cosmetics: cosmeticsBinding,
                        loudnessLevellingEnabled: $playback.loudnessLevellingEnabled,
                        crossfadeEnabled: $playback.crossfadeEnabled,
                        crossfadeDurationSeconds: $playback.crossfadeDurationSeconds,
                        syncScope: $syncManager.scope,
                        state: MobileSettingsState(
                            entitlement: supporter.entitlement,
                            loudnessScanStatus: MobileLoudnessScanStatus(
                                isScanning: playback.isScanningLoudness
                            ),
                            activeRouteKind: playback.telemetry.outputRouteKind,
                            activeRouteName: playback.telemetry.outputRouteName,
                            perRouteEQ: playback.perRouteEQ,
                            sleepTimerStatusText: sleepTimerStatusText,
                            isImporting: importManager.isImporting,
                            importProgressText: importManager.importProgressText,
                            lastImportSummary: importManager.lastImportSummary,
                            lastRefusalMessage: importManager.lastRefusalMessage,
                            isWiFiTransferRunning: importManager.isWiFiTransferRunning,
                            wifiTransferURL: importManager.wifiTransferURL,
                            syncPhase: syncManager.phase,
                            pairedPeers: syncManager.pairedPeers,
                            lastSyncDate: syncManager.lastSyncDate,
                            hasSampleMusicImported: libraryStore.hasSampleMusicImported
                        ),
                        actions: MobileSettingsActions(
                            onOpenSupporter: { container.presentUtilitySheet(.supporter) },
                            onSelectAppIcon: { icon in
                                Task {
                                    var updated = libraryStore.cosmetics
                                    if await supporter.applyAppIcon(icon, updating: &updated) {
                                        libraryStore.updateCosmetics(updated)
                                    }
                                }
                            },
                            onStartLoudnessScan: { playback.startBackgroundLoudnessScan() },
                            onStopLoudnessScan: {},
                            onOpenPerRouteEQ: { container.presentUtilitySheet(.eq) },
                            onOpenSleepTimer: { container.presentUtilitySheet(.sleepTimer) },
                            onOpenAddMusic: { container.presentUtilitySheet(.importHub) },
                            onImportFromFiles: { container.presentFilePickerForImport() },
                            onRescanLinkedFolders: {
                                Task {
                                    await importManager.rescanLinkedFolders()
                                    await libraryStore.reload()
                                }
                            },
                            onOpenWiFiTransfer: { container.presentUtilitySheet(.wifiTransfer) },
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
                            onOpenMacSync: { container.presentUtilitySheet(.macPairing) },
                            onSyncNow: { Task { await syncManager.syncNow() } },
                            onOpenSyncScope: { container.presentUtilitySheet(.syncScope) },
                            onSyncScopeDidChange: { newScope in
                                Task { await syncManager.updateScope(newScope) }
                            },
                            onClearArtworkCache: {
                                MobileArtworkCache.shared.clearMemoryCache()
                                MobileArtworkCache.shared.clearDiskCache()
                            }
                        )
                    )
                }
            }
        )
        .fileImporter(
            isPresented: $container.isPickingFilesForImport,
            allowedContentTypes: ImportHubView.importableAudioContentTypes + [.folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                Task {
                    await importManager.importFileURLs(urls, linkFolderIfPossible: true)
                    await libraryStore.reload()
                }
            }
        }
        .sheet(item: $container.activeSheet) { sheet in
            UtilitySheetDestinationView(container: container, sheet: sheet)
                .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
        }
    }
}

private struct UtilitySheetDestinationView: View {
    @ObservedObject var container: MobileAppContainer
    let sheet: MobileAppContainer.ActiveUtilitySheet

    var body: some View {
        switch sheet {
        case .macPairing:
            MacSyncPairingSheet(syncManager: container.syncManager)
                .presentationDetents([.medium, .large])
                .mobilePresentationSizingForm()
        case .wifiTransfer:
            NavigationStack {
                WiFiBrowserTransferView(importManager: container.importManager, showsDoneButton: true)
            }
        case .eq:
            PerRouteEQSheet(controller: container.playbackController)
                .mobilePresentationSizingPage()
        case .sleepTimer:
            SleepTimerSheet(controller: container.playbackController)
                .presentationDetents([.medium, .large])
        case .supporter:
            NavigationStack {
                SupporterView(
                    libraryStore: container.libraryStore,
                    supporterManager: container.supporterManager,
                    showsDoneButton: true
                )
            }
        case .syncScope:
            NavigationStack {
                MobileSyncScopeEditorView(syncManager: container.syncManager)
            }
        case .importHub:
            NavigationStack {
                ImportHubView(
                    importManager: container.importManager,
                    showSampleMusicOption: !container.libraryStore.hasSampleMusicImported,
                    showsDoneButton: true,
                    onOpenMacSync: { container.presentUtilitySheet(.macPairing) }
                )
            }
        }
    }
}

/// Hosts nested utility sheets and file pickers INSIDE compact sheets (Settings / Add Music / Mac Sync)
/// so iOS presents them cleanly on top of the active sheet instead of silently dropping root sheets.
private struct CompactNestedSheetHost<Content: View>: View {
    @ObservedObject var container: MobileAppContainer
    let content: () -> Content

    init(container: MobileAppContainer, @ViewBuilder content: @escaping () -> Content) {
        self.container = container
        self.content = content
    }

    var body: some View {
        content()
            .sheet(item: $container.compactNestedSheet) { sheet in
                UtilitySheetDestinationView(container: container, sheet: sheet)
                    .mobileTheme(
                        cosmetics: container.libraryStore.cosmetics,
                        entitlement: container.supporterManager.entitlement
                    )
            }
            .fileImporter(
                isPresented: $container.isPickingFilesInsideCompactSheet,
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

private struct CompactNowPlayingSheetHost: View {
    @ObservedObject var libraryStore: MobileLibraryStore
    @ObservedObject var playback: MobilePlaybackController
    @ObservedObject var supporter: SupporterStoreManager
    @State private var editingTrack: Track?

    var body: some View {
        NowPlayingView(
            controller: playback,
            style: supporter.entitlement.isSupporter
                ? libraryStore.cosmetics.nowPlayingStyle
                : .standard,
            onEditTags: { track in
                editingTrack = track
            }
        )
        .sheet(item: $editingTrack) { track in
            MobileTagEditorSheet(tracks: [track], store: libraryStore)
                .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
        }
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
            openNowPlayingWindow: openNowPlayingWindow,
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
                    size: 360,
                    cornerRadius: MobileDesignTokens.artworkHeroRadius
                )
            },
            upNext: {
                IPadDefaultUpNextPanel(state: state, actions: actions)
            },
            savedQueues: {
                IPadDefaultSavedQueuesPanel(state: state, actions: actions)
            },
            lyrics: { _, currentTime, onSeek in
                LyricsView(
                    lyrics: playback.currentLyrics,
                    syncedLines: playback.parsedSyncedLyrics,
                    currentTime: currentTime,
                    onSeek: onSeek
                )
            },
            airPlayControl: {
                ZStack {
                    IPadDefaultAirPlayButton(routeName: playback.telemetry.outputRouteName)
                    AirPlayRoutePickerRepresentable(tintColor: .clear, activeTintColor: .clear)
                        .opacity(0.02)
                }
                .fixedSize()
            }
        )
        .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
        .sheet(item: $localSheet) { sheet in
            switch sheet {
            case .eq:
                PerRouteEQSheet(controller: playback)
                    .mobilePresentationSizingPage()
                    .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
            case .sleepTimer:
                SleepTimerSheet(controller: playback)
                    .presentationDetents([.medium, .large])
                    .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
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
    @ObservedObject private var libraryStore: MobileLibraryStore
    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var supporter: SupporterStoreManager

    @State private var localSheet: LocalSheet?
    @Environment(\.openWindow) private var openWindow

    init(container: MobileAppContainer) {
        self.container = container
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
                    size: 360,
                    cornerRadius: MobileDesignTokens.artworkHeroRadius
                )
            }
        )
        .sheet(item: $localSheet) { sheet in
            switch sheet {
            case .eq:
                PerRouteEQSheet(controller: playback)
                    .mobilePresentationSizingPage()
                    .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
            case .sleepTimer:
                SleepTimerSheet(controller: playback)
                    .presentationDetents([.medium, .large])
                    .mobileTheme(cosmetics: libraryStore.cosmetics, entitlement: supporter.entitlement)
            }
        }
    }
}

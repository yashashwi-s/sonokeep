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
        WidgetNowPlayingSnapshot.saveStoppedBeforeTermination()
        MobileLiveActivityCoordinator.endAllBeforeTermination()
    }
}

/// Per-window modal presentation state so multiple iPadOS windows never collide on shared
/// sheet or file-importer bindings (`IPD-B2`).
@MainActor
final class MobileScenePresentationState: ObservableObject {
    /// The sample albums are an extra. A first start always opens on "Add your music".
    @Published var showingListeningRoom = false

    /// The sample songs are heard on the page of the empty library. When a sync or a shared file brings the first
    /// songs meanwhile, that page stays until Done. It went away in the middle of a song, and was still open much
    /// later, when all songs had been deleted.
    func showsEmptyLibraryPage(isLoaded: Bool, isEmpty: Bool) -> Bool {
        isLoaded && (isEmpty || showingListeningRoom)
    }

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
                    fallback: String(localized: "SonoKeep couldn't open your library database on this device.")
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
        MobileBackgroundTime.library = db
        self.databaseOpenError = openFailureMessage
        self.openSubsonicStore = MobileOpenSubsonicStore(userDefaults: defaults, loadsSavedCatalog: false)
        self.radioStore = MobileRadioStore(userDefaults: defaults)
        self.supporterManager = SupporterStoreManager(userDefaults: defaults)

        let placeDefaults = isRunningUnitTests
            ? defaults
            : (UserDefaults(suiteName: "audio.sonokeep.mobile.place") ?? defaults)
        let sessionStorageURL: URL? = isRunningUnitTests
            ? nil
            : MobileAppGroup.containerURL.appendingPathComponent("implicit-session.json", isDirectory: false)
        let playback = MobilePlaybackController(
            database: db,
            userDefaults: defaults,
            enableSystemIntegration: !isRunningUnitTests && db != nil,
            placeDefaults: placeDefaults,
            sessionStorageURL: sessionStorageURL
        )
        playback.engine.securityScopedAccessResolver = scopedAccessResolver
        self.playbackController = playback
        radioStore.attach(playback: playback)
        // While the library does not open, Play on the headphones would bring back only the songs of the server, and save that
        // over the whole queue. Trying again attaches it.
        if openFailureMessage == nil { playback.musicServer = openSubsonicStore }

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
            importer.acceptsSharedFiles = openFailureMessage == nil
            let sync = MobileSyncManager(
                database: db,
                observeAppLifecycle: !isRunningUnitTests,
                albumNotesStore: library.albumNotesStore
            )
            self.libraryStore = library
            self.importManager = importer
            self.syncManager = sync

            library.attachPlaybackController(playback)
            importer.isSyncing = { [weak sync] in sync?.isActivelySyncing ?? false }
            sync.playerTakesFile = { [weak playback] song in playback?.takeNewFile(of: song) ?? true }
            sync.songsOfPlayer = { [weak playback] in playback?.songsInUse ?? [] }
            library.beforeTracksDeleted = { [weak sync] ids in await sync?.settlePlaylists(beforeRemoving: ids) }
            library.onTracksDeleted = { [weak playback, weak sync, weak library, weak importer] deletedIDs in
                if let library, library.tracks.allSatisfy({ deletedIDs.contains($0.id) }) {
                    importer?.forgetLastResult()
                    Task { await importer?.giveBackRoomOfEmptyLibrary() }
                }
                playback?.removeTracks(withIDs: deletedIDs)
                sync?.noteTracksRemovedOnDevice(deletedIDs)
            }
        } else {
            self.libraryStore = nil
            self.importManager = nil
            self.syncManager = nil
        }

        // While the settings can't be read either, this would write the standard accent over the chosen one.
        if openFailureMessage == nil { syncWidgetAccentDefaults(reloadTimelines: false) }

        if !isRunningUnitTests, openFailureMessage == nil, let db, let library = self.libraryStore,
           let importer = self.importManager, let sync = self.syncManager {
            MobileIntentRouter.shared.attach(
                playbackController: playback,
                database: db
            )

            startUsingLibrary(library, playback: playback, importer: importer, sync: sync)
        }
    }

    /// The library comes first. Shared files and linked folders can take minutes and must not keep it from showing.
    private func startUsingLibrary(
        _ library: MobileLibraryStore, playback: MobilePlaybackController,
        importer: MobileImportManager, sync: MobileSyncManager
    ) {
        Task { [weak self] in
            // A long queue takes as long to read as the library and would hold it up. The library knows its songs.
            let isLibraryFirst = playback.hasLongSessionToRestore
            if isLibraryFirst { await library.reload() }
            await playback.restoreLastSessionIfNeeded()
            if !isLibraryFirst { await library.reload() }
            await playback.refreshSavedQueues()
            guard let self else { return }
            // C4: Do NOT fetch StoreKit products on startup; keep launch strictly zero-network.
            self.syncWidgetAccentDefaults(reloadTimelines: true)
            if !sync.pairedPeers.isEmpty && sync.autoSyncEnabled && !MobileBackgroundWork.isInBackground() {
                sync.startDiscovery()
            }
            self.hasCompletedInitialStartup = true
            await self.addWaitingMusic(importer)
            await importer.addCopiesLeftBehind()
            await importer.clearHandedOverFiles()
            if playback.loudnessLevellingEnabled {
                playback.startBackgroundLoudnessScan()
            }
        }
    }

    /// Songs shared from other apps, and new files in linked folders.
    private func addWaitingMusic(_ importer: MobileImportManager) async {
        await importer.ingestShareExtensionInbox()
        // Throttle linked-folder disk walks to at most once every 5 minutes on foreground resume (E-P0-2).
        // A widget or a background task can start the app without showing it.
        let now = Date()
        guard !importer.linkedFolders.isEmpty, !MobileBackgroundWork.isInBackground(),
              now.timeIntervalSince(lastLinkedFolderRescanAt) >= 300 else { return }
        lastLinkedFolderRescanAt = now
        await importer.rescanLinkedFolders()
    }

    /// Re-opens the durable SQLite database and rebuilds all dependent services cleanly (C5 recovery flow).
    func retryDurableDatabaseAccess() {
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        do {
            let durableDB = try LibraryDatabase(url: MobileAppGroup.databaseURL)
            // iOS can start the app before the first unlock after a restart. What these read then was empty, and the
            // next change would have been saved over the user's own stations and servers.
            radioStore.readSavedAgain()
            openSubsonicStore.readSavedAgain()
            supporterManager.readSavedAgain()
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
            let placeDefaults = isRunningUnitTests
                ? sharedDefaults
                : (UserDefaults(suiteName: "audio.sonokeep.mobile.place") ?? sharedDefaults)
            let sessionStorageURL: URL? = isRunningUnitTests
                ? nil
                : MobileAppGroup.containerURL.appendingPathComponent("implicit-session.json", isDirectory: false)
            let playback = MobilePlaybackController(
                database: durableDB,
                userDefaults: sharedDefaults,
                enableSystemIntegration: !isRunningUnitTests,
                placeDefaults: placeDefaults,
                sessionStorageURL: sessionStorageURL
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

            radioStore.attach(playback: playback)
            playback.musicServer = openSubsonicStore
            library.attachPlaybackController(playback)
            importer.isSyncing = { [weak sync] in sync?.isActivelySyncing ?? false }
            sync.playerTakesFile = { [weak playback] song in playback?.takeNewFile(of: song) ?? true }
            sync.songsOfPlayer = { [weak playback] in playback?.songsInUse ?? [] }
            library.beforeTracksDeleted = { [weak sync] ids in await sync?.settlePlaylists(beforeRemoving: ids) }
            library.onTracksDeleted = { [weak playback, weak sync, weak library, weak importer] deletedIDs in
                if let library, library.tracks.allSatisfy({ deletedIDs.contains($0.id) }) {
                    importer?.forgetLastResult()
                    Task { await importer?.giveBackRoomOfEmptyLibrary() }
                }
                playback?.removeTracks(withIDs: deletedIDs)
                sync?.noteTracksRemovedOnDevice(deletedIDs)
            }

            self.database = durableDB
            MobileBackgroundTime.library = durableDB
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
                startUsingLibrary(library, playback: playback, importer: importer, sync: sync)
            }
        } catch {
            databaseOpenError = UserFacingErrorFormatter.format(
                error,
                fallback: String(localized: "SonoKeep still couldn't open your library database. Check available device storage and try again.")
            )
        }
    }

    /// After a restart the library can't be read until the device was unlocked once, and iOS can start the app before
    /// that. Whatever needs the library then, for example a file, a link or a button in a widget, tries again first.
    func openLibraryIfNeeded() {
        if databaseOpenError != nil { retryDurableDatabaseAccess() }
    }

    func handleForegroundActive() {
        guard databaseOpenError == nil else {
            openLibraryIfNeeded()
            return
        }
        guard hasCompletedInitialStartup else { return }
        guard let importer = importManager, let sync = syncManager else { return }
        Task { [weak self] in await self?.addWaitingMusic(importer) }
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
        openLibraryIfNeeded() // a link arrives before the window is active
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
        let playback = playbackController
        let request = playback.beginMusicRequest()
        Task {
            await playback.restoreLastSessionIfNeeded()
            let song = await importer.addOpenedFile(url)
            await library.reload()
            guard let song else {
                MobileIntentRouter.shared.openedFileError = importer.lastRefusalMessage ?? importer.lastImportSummary
                return
            }
            // Another import, a scan or a download from iCloud can come first and take minutes. Whoever started other
            // music meanwhile goes on hearing that. The song is in the library.
            guard playback.isNewest(request) else { return }
            // Tapping a file in Files means that somebody wants to hear it. The queue before can be brought back.
            await playback.play(tracks: [song], startingAt: 0)
            MobileIntentRouter.shared.openDestination(.nowPlaying)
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
                guard let player = self?.playbackController else { return }
                // These also work while the length of a song is not known. The start of the song was the answer to both.
                if delta < 0 { player.skipBackward(seconds: -delta) } else { player.skipForward(seconds: delta) }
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
                .modifier(LibraryWindowLinks { url in container.handleIncomingURL(url) })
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
            default:
                break
            }
        }

        WindowGroup("Now Playing", id: MobileWindowID.nowPlaying) {
            SonoKeepNowPlayingSceneContainer(container: container)
                .id(container.containerGeneration)
                .modifier(PlayerWindowLinks { url in container.handleIncomingURL(url) })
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
        self.state = Self.state(of: playback)
        self.cancellable = playback.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self, weak playback] _ in
                guard let self, let playback else { return }
                let next = Self.state(of: playback)
                if next != self.state {
                    self.state = next
                }
            }
    }

    private static func state(of playback: MobilePlaybackController) -> IPadNowPlayingState {
        IPadNowPlayingState(from: playback).withoutQueue(revision: playback.queueRevision)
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
    @State private var repeatedDrop: RepeatedSongs?

    @Environment(\.openWindow) private var openWindow
    @State private var sidebarSyncPhase: MobileSyncPhase
    @State private var isSearching = false
    @State private var fileImporterErrorMessage: String?
    @State private var importResult: MobileImportReport?
    @State private var place = WindowPlace()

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
        mainShellContent
            .modifier(WindowMessages(place: place))
            .background { windowReader }
            .asksAboutRepeatedSongs($repeatedDrop, add: addDropped)
            .musicHost()
            .environment(\.musicWorkspace, music)
    }

    private var windowReader: some View {
        WindowSessionReader { session in place.session = session }
            .accessibilityHidden(true)
    }

    private func drop(_ trackIDs: [UUID], on playlistID: UUID) {
        if let found = RepeatedSongs(trackIDs, in: playlistID, store: libraryStore) {
            repeatedDrop = found
        } else {
            addDropped(trackIDs, to: playlistID, leavingOutExisting: false)
        }
    }

    private func addDropped(_ trackIDs: [UUID], to playlistID: UUID, leavingOutExisting: Bool) {
        dropChange.perform(String(localized: "Could not add the dropped songs")) {
            try await libraryStore.addTracks(
                trackIDs, toManualPlaylist: playlistID, at: .bottom, leavingOutExisting: leavingOutExisting
            )
        }
    }

    /// "Add your music" says itself what happened. Every other page would keep quiet about files that were left out.
    @MainActor
    private func explainImport() async {
        guard !libraryStore.isEmpty, let report = importManager.lastImportReport, report.needsExplanation else { return }
        // The file picker is still closing, or another page was opened during a long import. An alert on top of it would
        // not show, and as it counts as shown, no later one would either.
        repeat {
            try? await Task.sleep(for: .milliseconds(500))
            // Only this window counts: a sheet or the player in another one must not hold the message back.
            if place.isClosed { return }
        } while place.isCovered
        importResult = report
    }

    private var mainShellContent: some View {
        MobileAdaptiveShellView(
            isLoadingInitialLibrary: !libraryStore.hasCompletedInitialLoad,
            isLibraryEmpty: presentation.showsEmptyLibraryPage(
                isLoaded: libraryStore.hasCompletedInitialLoad, isEmpty: libraryStore.isEmpty
            ),
            cosmetics: libraryStore.cosmetics,
            entitlement: supporter.entitlement,
            sidebarPlaylists: libraryStore.manualPlaylists,
            sidebarSmartPlaylists: libraryStore.smartPlaylists,
            syncPhase: sidebarSyncPhase,
            nowPlayingState: nowPlayingBridge.state,
            nowPlayingActions: nowPlayingActions,
            playbackClock: playback.clock,
            isSheetAbove: presentation.activeSheet != nil,
            onDropAudioURLs: { urls in
                guard container.databaseOpenError == nil else {
                    MobileAudioDropHelper.cleanupStagedDropURLs(urls)
                    return
                }
                Task {
                    defer { MobileAudioDropHelper.cleanupStagedDropURLs(urls) }
                    await importManager.importFileURLs(urls, linkFolderIfPossible: false)
                    await libraryStore.reload()
                    await explainImport()
                }
            },
            onDropTracksToPlaylist: { trackIDs, playlistID in
                drop(trackIDs, on: playlistID)
            },
            onImportFromFiles: {
                presentation.presentFilePickerForImport()
            },
            onSyncWithMacNow: {
                Task {
                    if syncManager.pairedPeers.isEmpty { try? await syncManager.reloadPairedPeers() }
                    if syncManager.pairedPeers.isEmpty {
                        presentation.presentMacSync(isPaired: false)
                    } else {
                        await syncManager.syncNow()
                    }
                }
            },
            onFocusSearch: {
                if isSearching {
                    Task { @MainActor in await place.typeInSearchField() }
                } else {
                    isSearching = true
                }
            },
            onCompactSheetVisibilityChanged: { isPresented in
                presentation.handleCompactSheetVisibilityChanged(isPresented)
            },
            home: {
                MobileHomeView(
                    store: libraryStore,
                    importer: importManager,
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
                    trackFilePath: track?.artworkFallbackFilePath,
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
                CompactNestedSheetHost(container: container, presentation: presentation, picksFiles: false) {
                    ImportHubView(
                        importManager: importManager,
                        showSampleMusicOption: !libraryStore.hasSampleMusicImported,
                        asksForFiles: $presentation.isPickingFilesInsideCompactSheet,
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
                    await explainImport()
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
        .modifier(ImportResultAlert(result: $importResult))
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
        .environment(\.windowImporter, importManager)
    }
}

private struct ImportResultAlert: ViewModifier {
    @Binding var result: MobileImportReport?

    private var title: LocalizedStringKey {
        (result?.importedCount ?? 0) == 0 ? "Nothing Was Added" : "Some Files Were Not Added"
    }

    private var message: String {
        [result?.summaryText, result?.firstRefusalMessage].compactMap { $0 }.joined(separator: " ")
    }

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("OK", role: .cancel) { result = nil }
        } message: {
            Text(message)
        }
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
        content
            // Something went wrong while the room was open. Only a new message closes it: an old one that is still on
            // the page must not keep the room from opening.
            .onChange(of: importManager.lastRefusalMessage) { _, message in leaveRoom(toShow: message) }
            .onChange(of: libraryStore.lastErrorMessage) { _, message in leaveRoom(toShow: message) }
            .onChange(of: fileImporterErrorMessage) { _, message in leaveRoom(toShow: message) }
    }

    private func leaveRoom(toShow message: String?) {
        guard message != nil, presentation.showingListeningRoom else { return }
        presentation.showingListeningRoom = false
    }

    @ViewBuilder
    private var content: some View {
        if presentation.showingListeningRoom {
            MobileListeningFlightView(room: music.flight, done: {
                Task {
                    // Read the new songs first, or "Add your music" shows once more after they were added.
                    if music.flight.phase == .kept { await libraryStore.reload() }
                    presentation.showingListeningRoom = false
                }
            })
            // The room has its own title and Done button.
            .toolbar(.hidden, for: .navigationBar)
        } else {
            EmptyLibraryView(
                isImporting: importManager.isImporting,
                progressText: importManager.importProgressText,
                progressFraction: importManager.importFraction,
                statusMessage: importManager.lastImportSummary,
                refusalMessage: importManager.lastRefusalMessage,
                errorMessage: fileImporterErrorMessage ?? libraryStore.lastErrorMessage,
                onFromMac: { container.handleEmptyStateAction(.fromMac, presentation: presentation) },
                onFromFiles: { container.handleEmptyStateAction(.fromFiles, presentation: presentation) },
                onTrySampleMusic: { container.handleEmptyStateAction(.trySampleMusic, presentation: presentation) },
                onStopImport: importManager.canStopImport ? { importManager.stopImport() } : nil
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
    @State private var rescanNote: String?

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
                storageUsage: storageUsage,
                hasLinkedFolders: !importManager.linkedFolders.isEmpty,
                canStopImport: importManager.canStopImport,
                rescanNote: rescanNote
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
                        rescanNote = nil
                        let before = importManager.latestReceipt?.timestamp
                        await importManager.rescanLinkedFoldersNow()
                        await libraryStore.reload()
                        rescanNote = MobileSettingsState.rescanNote(
                            saidSomething: importManager.latestReceipt?.timestamp != before,
                            unreachableFolders: importManager.linkedFolders.filter { !$0.isCurrentlyAvailable }.map(\.displayName)
                        )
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
                    // Widget and Lock Screen show the cover of this song from a file that is gone now.
                    if let playing = playback.currentTrack { playback.syncUpdatedTrack(playing) }
                    let refreshed = await Task.detached(priority: .utility) {
                        MobileStorageUsage.measure()
                    }.value
                    storageUsage = refreshed
                },
                onStopImport: { importManager.stopImport() }
            ),
            syncManager: syncManager,
            playbackClock: playback.clock,
            albumNotesStore: libraryStore.albumNotesStore
        )
        .onChange(of: importManager.isImporting) { _, isImporting in
            // The note is about the last rescan, and must not hide what a later import has to say.
            if isImporting { rescanNote = nil }
        }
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
    @State private var copies: [URL] = []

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

                    if !copies.isEmpty {
                        VStack(spacing: 12) {
                            ShareLink(items: copies) {
                                Label("Share a Copy of the Library File", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)

                            Text("Save a copy before you delete SonoKeep. Deleting the app also removes this library with its ratings and playlists, and the songs stored in the app. The copy contains no music.")
                                .font(.caption)
                                .foregroundStyle(palette.tertiaryInk)
                                .multilineTextAlignment(.center)
                        }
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
            let library = databaseURL
            copies = await Task.detached(priority: .userInitiated) {
                LibraryFileCopy.make(of: library, in: LibraryFileCopy.folder)
            }.value
        }
    }
}

private struct MobileDeepLinkDestinationView: View {
    let destination: MobileDeepLinkDestination
    @ObservedObject var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?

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
        let lovedTracks = store.allLovedTracks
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
                    MobilePlayShuffleBar(
                        onPlay: { store.play(tracks: lovedTracks, startingAt: 0) },
                        onShuffle: { store.play(tracks: lovedTracks.shuffled(), startingAt: 0) }
                    )
                    .listRowBackground(palette.canvasBackground)
                    .listRowSeparator(.hidden)
                }

                Section {
                    ForEach(NumberedRows(lovedTracks)) { row in
                        MobileRichTrackRow(
                            track: row.item,
                            isPlayingThis: store.nowPlayingTrackID == row.item.id,
                            isPlaybackPlaying: store.isPlaybackPlaying,
                            store: store,
                            onPlay: { store.play(tracks: lovedTracks, startingAt: row.index) },
                            onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                            onEditTags: { tracksToEditTags = $0 },
                            onRequestRemoval: { removal = $0 }
                        )
                        .listRowBackground(palette.canvasBackground)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.canvasBackground)
        .navigationTitle("Loved")
        .iPadNowPlayingToolbarItem()
        .sheet(isPresented: Binding(
            get: { tracksToEditTags != nil },
            set: { if !$0 { tracksToEditTags = nil } }
        )) {
            if let chosen = tracksToEditTags {
                MobileTagEditorSheet(tracks: chosen, store: store)
                    .mobileSheetTheme()
            }
        }
        .sheet(isPresented: Binding(
            get: { trackIDsToAddToPlaylist != nil },
            set: { if !$0 { trackIDsToAddToPlaylist = nil } }
        )) {
            if let ids = trackIDsToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store)
                    .mobileSheetTheme()
            }
        }
        .opensSongPages(store: store)
        .confirmSongRemoval($removal, store: store)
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
                    // By value: the album stays open when an import moves its row off this list.
                    NavigationLink(value: IPadPageRoute.album(album.id)) {
                        HStack(spacing: 12) {
                            MobileArtworkImage(
                                artworkHash: album.artworkHash,
                                trackFilePath: album.artworkFallbackFilePath,
                                size: 48,
                                cornerRadius: 6,
                                cache: store.artworkCache
                            )
                            .frame(width: 48, height: 48)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title.shownName)
                                    .font(.body)
                                    .foregroundStyle(palette.primaryInk)
                                    .lineLimit(1)
                                Text(album.albumArtist.shownName)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .mobilePointerHover(.highlight)
                    .songGroupMenu(store: store) { album.tracks }
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .navigationTitle("Recently Added")
        .opensSongPages(store: store)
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
    /// False for a page with a file picker of its own. SwiftUI supports only one on the same view: with a second one
    /// around it, the buttons of "Add Music" can stay without an answer.
    let picksFiles: Bool
    let content: () -> Content

    init(
        container: MobileAppContainer,
        presentation: MobileScenePresentationState,
        picksFiles: Bool = true,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.container = container
        self.presentation = presentation
        self.picksFiles = picksFiles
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
        } else if picksFiles {
            withNestedSheet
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
        } else {
            withNestedSheet
        }
    }

    private var withNestedSheet: some View {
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
                    // A wider iPad window would close this sheet, and with it an upload or a code half typed.
                    .modifier(HoldsWindowLayout(isActive: UIDevice.current.userInterfaceIdiom == .pad))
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
        let state = IPadNowPlayingState(from: playback).withoutQueue(revision: playback.queueRevision)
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
                    trackFilePath: track?.artworkFallbackFilePath,
                    size: 440,
                    cornerRadius: 0,
                    showsBorder: false,
                    isRawFrameContent: true
                )
            }
        )
        .environment(\.nowPlayingLibrary, libraryStore)
        .environment(\.mobilePlaybackController, playback)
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
    @State private var place = WindowPlace()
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
            state: IPadNowPlayingState(from: playback).withoutQueue(revision: playback.queueRevision),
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
                    trackFilePath: track?.artworkFallbackFilePath,
                    size: 440,
                    cornerRadius: 0,
                    showsBorder: false,
                    isRawFrameContent: true
                )
            }
        )
        .modifier(WindowMessages(place: place))
        .background {
            WindowSessionReader { session in place.session = session }
                .accessibilityHidden(true)
        }
        .musicHost()
        .modifier(MobileTagUndoOffer())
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

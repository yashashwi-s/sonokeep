#if os(macOS)
import AppKit
#endif
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class NeonLongSessionMemoryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        #if os(macOS)
        _ = NSApplication.shared
        #endif
    }

    private func makePrimaryState() async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepNeonMem-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(
            appDataDirectory: folder,
            inMemory: true,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
        return state
    }

    // MARK: - Commit 1: Secondary window Inspector retain cycles & ToolbarName cleanup

    func testSecondaryAppStatesWithInspectorHandlersDeallocateAfterReleaseWindowViewClosures() async throws {
        let primary = try await makePrimaryState()
        var weakStates: [() -> AppState?] = []
        var weakCoordinators: [() -> InspectorTagsDraftCoordinator?] = []

        for _ in 0..<20 {
            autoreleasepool {
                let secondary = primary.makeSecondaryBrowserState()
                let coordinator = secondary.inspectorTagsDraftCoordinator

                // Simulate strong view closures that previously trapped secondary AppState in cycles.
                secondary.inspectorUnsavedTransitionHandler = { continuation in
                    _ = secondary.inspectorTab
                    continuation()
                }
                secondary.pendingInspectorGuardedAction = {
                    _ = secondary.showInspector
                }
                coordinator.applyHandler = { _ in
                    _ = secondary.inspectorTab
                    return .committed(true)
                }
                coordinator.discardHandler = {
                    _ = secondary.inspectorTab
                }
                coordinator.buildCommitPayload = {
                    _ = secondary.tracksByID.count
                    return nil
                }
                coordinator.currentDraft = {
                    _ = secondary.tracksByID.count
                    return nil
                }
                secondary.activeCoverPreviewOnApplied = {
                    _ = secondary.libraryDataRevision
                }
                secondary.toastActionHandler = {
                    _ = secondary.toast
                }

                weakStates.append { [weak secondary] in secondary }
                weakCoordinators.append { [weak coordinator] in coordinator }

                secondary.releaseWindowViewClosures()
            }
        }

        // What a window still reads when it closes may hold its state for a moment. A state kept in a circle stays for ever.
        await eventually { weakStates.allSatisfy { $0() == nil } && weakCoordinators.allSatisfy { $0() == nil } }
        let leakedStates = weakStates.filter { $0() != nil }.count
        let leakedCoordinators = weakCoordinators.filter { $0() != nil }.count
        XCTAssertEqual(leakedStates, 0, "Expected 0/20 leaked secondary AppState instances")
        XCTAssertEqual(leakedCoordinators, 0, "Expected 0/20 leaked InspectorTagsDraftCoordinator instances")
        XCTAssertTrue(primary.secondaryWindowStates.allObjects.isEmpty)
    }

    func testSecondaryToolbarNamesRemoveDefaultsKeysOnDeinitPreservingMain() throws {
        let suite = "SonoKeepNeonToolbarMem-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefix = "NSToolbar Configuration "
        let mainKey = prefix + ToolbarName.main
        defaults.set(["TB Display Mode": 2], forKey: mainKey)

        var createdSecondary = 0
        while createdSecondary < 50 {
            autoreleasepool {
                let name = ToolbarName(defaults: defaults)
                if name.value != ToolbarName.main {
                    createdSecondary += 1
                    XCTAssertNotNil(defaults.dictionary(forKey: prefix + name.value))
                }
            }
        }

        let remainingSecondaryKeys = defaults.dictionaryRepresentation().keys.filter {
            $0.hasPrefix("NSToolbar Configuration") && !$0.hasSuffix(ToolbarName.main)
        }
        XCTAssertEqual(remainingSecondaryKeys.count, 0, "Secondary toolbar defaults keys should be removed on deinit")
        XCTAssertEqual(defaults.dictionary(forKey: mainKey)?["TB Display Mode"] as? Int, 2, "ToolbarName.main key must remain intact")
    }

    // MARK: - Commit 2: UndoManager retain cycle, dead marks/callbacks & queue snapshot history

    func testLastFMRegisterPlayCountUndoDoesNotRetainUndoManager() async throws {
        let state = try await makePrimaryState()
        var weakManagers: [() -> UndoManager?] = []

        for _ in 0..<20 {
            autoreleasepool {
                let um = UndoManager()
                um.groupsByEvent = false
                um.beginUndoGrouping()
                state.registerPlayCountUndo(
                    [PlayCountChange(trackID: UUID(), addedPlays: 3, gaveHeart: true)],
                    isApplied: true,
                    on: um
                )
                um.endUndoGrouping()
                weakManagers.append { [weak um] in um }
            }
        }

        await eventually { weakManagers.allSatisfy { $0() == nil } }
        let leaked = weakManagers.filter { $0() != nil }.count
        XCTAssertEqual(leaked, 0, "Expected 0/20 leaked UndoManager instances after LastFM play-count undo registration")
    }

    func testEphemeralUndoManagersPruneDeadUndoMarksAndCallbacks() async throws {
        let state = try await makePrimaryState()
        let primaryUM = UndoManager()
        primaryUM.groupsByEvent = false

        for i in 0..<20 {
            autoreleasepool {
                let ephemeralUM = UndoManager()
                ephemeralUM.groupsByEvent = false
                let tx = TagEditTransaction(operationName: "Edit \(i)")
                ephemeralUM.beginUndoGrouping()
                state.registerTagCommitUndo(
                    transaction: tx,
                    redoTracks: [],
                    operationName: tx.operationName,
                    artworkEdits: [:],
                    on: ephemeralUM
                )
                ephemeralUM.endUndoGrouping()
                state.pendingAfterRestoreCallbacks[tx.id] = {}
            }
        }

        // Only managers that are really gone are tidied away.
        await eventually { state.registeredUndoManagers.allObjects.isEmpty }
        state.trackRegisteredUndoManager(primaryUM)
        XCTAssertTrue(state.undoMarkByTransaction.isEmpty, "Dead ephemeral UndoManager marks must be pruned")
        XCTAssertTrue(state.pendingAfterRestoreCallbacks.isEmpty, "Dead ephemeral UndoManager restore callbacks must be pruned")
    }

    func testRecordQueueReplacementUndoStripsHistory() async throws {
        let state = try await makePrimaryState()
        let trackA = UUID()
        let trackB = UUID()
        let history = (0..<50).map { i in
            PlayHistoryEntry(
                trackID: UUID(),
                trackTitle: "Song \(i)",
                artistDisplay: "Artist",
                album: "Album",
                playedAt: Date(),
                durationPlayedSeconds: 180,
                completed: true
            )
        }
        let previous = PlayQueueSnapshot(
            queue: [trackA, trackB],
            originalOrder: [trackA, trackB],
            currentIndex: 0,
            history: history
        )

        state.recordQueueReplacementUndoIfNeeded(previous: previous, previousTime: 42, wasPlaying: true)
        let saved = try XCTUnwrap(state.lastReplacedQueueSnapshot)
        XCTAssertEqual(saved.queueSnapshot.queue, [trackA, trackB])
        XCTAssertTrue(saved.queueSnapshot.history.isEmpty, "Queue replacement undo snapshot must strip history")
    }

    // MARK: - Commit 3: placesInRecordings bounded growth on normal track completion

    func testFinishing1000NormalTracksLeavesPlacesInRecordingsEmpty() async throws {
        let state = try await makePrimaryState()
        let seedTracks = (0..<2).map { i in
            Track(
                filePath: "/tmp/neon-normal-\(i).flac",
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 180,
                isLossless: true,
                title: "Seed \(i)",
                artists: ["Artist"],
                album: "Album"
            )
        }
        try await state.database.upsertTracks(seedTracks)
        await state.reloadTracksFromDatabase()
        XCTAssertFalse(state.isVirtualizedLibraryMode)

        for i in 0..<1_000 {
            let track = Track(
                filePath: "/tmp/neon-song-\(i).flac",
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 180,
                isLossless: true,
                title: "Song \(i)",
                artists: ["Artist"],
                album: "Album"
            )
            await state.handleTrackDidFinish(track)
        }
        XCTAssertEqual(state.placesInRecordings.count, 0, "Normal track completions must not grow placesInRecordings in normal mode")

        state.virtualizationThreshold = 1
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)

        for i in 0..<1_000 {
            let track = Track(
                filePath: "/tmp/neon-virt-song-\(i).flac",
                format: .flac,
                sampleRate: 44_100,
                bitDepth: 16,
                channels: 2,
                durationSeconds: 180,
                isLossless: true,
                title: "Virt Song \(i)",
                artists: ["Artist"],
                album: "Album"
            )
            await state.handleTrackDidFinish(track)
        }
        XCTAssertEqual(state.placesInRecordings.count, 0, "Normal track completions must not grow placesInRecordings in virtualized mode")
    }

    func testFinishedLongRecordingWithSavedResumePositionStillClearsPlaceInRecordingInVirtualizedMode() async throws {
        let state = try await makePrimaryState()
        var longRecording = Track(
            filePath: "/tmp/neon-long-recording.flac",
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 3_600,
            isLossless: true,
            title: "Long Recording",
            artists: ["Artist"],
            album: "Concert"
        )
        longRecording.resumePositionSeconds = 420.0
        let secondTrack = Track(
            filePath: "/tmp/neon-other.flac",
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 200,
            isLossless: true,
            title: "Other",
            artists: ["Artist"],
            album: "Concert"
        )
        try await state.database.upsertTracks([longRecording, secondTrack])
        state.virtualizationThreshold = 1
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)

        await state.handleTrackDidFinish(longRecording)
        XCTAssertNil(
            state.placeInRecording(of: TrackRowSummary(track: longRecording)),
            "Finishing a recording with a saved resumePositionSeconds must still record a nil tombstone in virtualized mode"
        )

        // Verify tombstone eviction caps placesInRecordings while keeping active non-nil resume positions.
        let activeID = UUID()
        state.updateInMemoryResumePosition(trackID: activeID, seconds: 600.0)
        for _ in 0..<2_500 {
            state.updateInMemoryResumePosition(trackID: UUID(), seconds: nil)
        }
        XCTAssertLessThanOrEqual(state.placesInRecordings.count, 2_048)
        XCTAssertEqual(state.placesInRecordings[activeID] ?? nil, 600.0)
    }

    // MARK: - Commit 4: Local NSEvent monitor deinit cleanup & TheaterWindow.Host idempotent restore

    #if os(macOS)
    func testAlbumDoubleClickKeeperDeinitRemovesMonitorsOver50Cycles() throws {
        var activeMonitors = 0
        var removedCount = 0
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: 20, y: 20),
            modifierFlags: [],
            timestamp: 1,
            windowNumber: 1,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))

        for _ in 0..<50 {
            autoreleasepool {
                let keeper = AlbumDoubleClickKeeper(
                    addMonitor: { _, _ in
                        activeMonitors += 1
                        return NSObject()
                    },
                    removeMonitor: { _ in
                        activeMonitors -= 1
                        removedCount += 1
                    }
                )
                keeper.keep(after: click) {}
                XCTAssertTrue(keeper.isWaiting)
            }
        }

        XCTAssertEqual(activeMonitors, 0, "Every local monitor registered by AlbumDoubleClickKeeper must be removed in deinit")
        XCTAssertEqual(removedCount, 50)
    }

    func testTheaterWindowHostDoubleRestoreIsIdempotentAndDeinitRemovesMonitorWithoutTouchingWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = false

        var removedCount = 0
        let hostView = TheaterWindow.Host()
        hostView.host = window
        hostView.entered = false
        hostView.title = .visible
        hostView.transparent = false
        hostView.monitor = NSObject()
        hostView.removeMonitorForTesting = { _ in removedCount += 1 }

        hostView.restore()
        hostView.restore()

        XCTAssertEqual(removedCount, 1, "Double restore() must only remove the monitor once")
        XCTAssertNil(hostView.monitor)
        XCTAssertNil(hostView.host)
        XCTAssertFalse(hostView.entered)

        var deinitRemovedCount = 0
        autoreleasepool {
            let unRestored = TheaterWindow.Host()
            unRestored.host = window
            unRestored.title = .hidden
            unRestored.transparent = true
            unRestored.entered = true
            unRestored.monitor = NSObject()
            unRestored.removeMonitorForTesting = { _ in deinitRemovedCount += 1 }
        }

        XCTAssertEqual(deinitRemovedCount, 1, "Host.deinit must remove leftover monitor")
        XCTAssertEqual(window.titleVisibility, .visible, "Host.deinit must not mutate window chrome or fullscreen")
        XCTAssertFalse(window.titlebarAppearsTransparent)
    }
    #endif

    // MARK: - Commit 5: ArtworkImageCache version cap & AppState/TrackTableView task cancellation

    func testArtworkImageCacheInvalidateBoundsEdgeInkVersionDictionary() {
        let cache = ArtworkImageCache()
        let initialGlobalVersion = cache.globalEdgeInkVersionForTesting

        for i in 0..<2_500 {
            cache.invalidate(hash: "neon-artwork-hash-\(i)")
        }

        XCTAssertLessThan(
            cache.edgeInkVersionByHashCountForTesting,
            1_024,
            "edgeInkVersionByHash must stay bounded below 1,024 entries"
        )
        XCTAssertGreaterThan(
            cache.globalEdgeInkVersionForTesting,
            initialGlobalVersion,
            "globalEdgeInkVersion must bump when edgeInkVersionByHash resets"
        )
    }

    func testAppStateDeinitCancelsRemainingComputeAndHydrationTasks() async throws {
        let primary = try await makePrimaryState()
        var tasks: [Task<Void, Never>] = []

        func makeSleepingTask() -> Task<Void, Never> {
            let task: Task<Void, Never> = Task {
                _ = try? await Task.sleep(for: .seconds(60))
            }
            tasks.append(task)
            return task
        }

        autoreleasepool {
            let secondary = primary.makeSecondaryBrowserState()
            secondary.selectionResolutionTask = makeSleepingTask()
            secondary.pendingSelectionResolutionTask = makeSleepingTask()
            secondary.statusBarStatsTask = makeSleepingTask()
            secondary.largeLibraryHydrationTask = makeSleepingTask()
            secondary.queueHydrationTask = makeSleepingTask()
            secondary.inFlightQueueHydrationBatchByID[UUID()] = (token: 1, task: makeSleepingTask())
            secondary.artworkSeedTask = makeSleepingTask()
            secondary.integrityScanTask = makeSleepingTask()
            secondary.sonicAnalysisTask = makeSleepingTask()
            secondary.editionCompareTask = makeSleepingTask()
            secondary.masteringAtlasMeasureTask = makeSleepingTask()
            secondary.harmonicAnalysisTask = makeSleepingTask()
            secondary.harmonicFlowPlanTask = makeSleepingTask()
            secondary.releaseWindowViewClosures()
        }

        XCTAssertEqual(tasks.count, 13)
        await eventually { tasks.allSatisfy(\.isCancelled) }
        XCTAssertEqual(
            tasks.filter { !$0.isCancelled }.count,
            0,
            "AppState.deinit must cancel all pending read/compute/hydration/scan tasks"
        )
    }

    #if os(macOS)
    func testTrackTableCoordinatorTeardownCancelsPendingTasks() async throws {
        let state = try await makePrimaryState()

        func makeSleepingTask() -> Task<Void, Never> {
            Task { _ = try? await Task.sleep(for: .seconds(60)) }
        }

        // 1. Verify dismantleNSView cancels what only the list itself needs.
        let dismantleTasks: [Task<Void, Never>]
        do {
            let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
            let prefetch = makeSleepingTask()
            let selSync = makeSleepingTask()
            let reveal = makeSleepingTask()
            let play = makeSleepingTask()
            coordinator.virtualizedPrefetchTasks[0] = prefetch
            coordinator.virtualizedSelectionSyncTask = selSync
            coordinator.virtualizedRevealTask = reveal
            coordinator.pendingPlayTask = play
            dismantleTasks = [prefetch, selSync, reveal]

            AppKitTrackTableRepresentable.dismantleNSView(NSScrollView(), coordinator: coordinator)
            XCTAssertFalse(play.isCancelled, "A song that was started must still play when the list goes away")
        }
        XCTAssertEqual(
            dismantleTasks.filter { !$0.isCancelled }.count,
            0,
            "dismantleNSView must cancel all pending Coordinator tasks"
        )

        // 2. Verify Coordinator.deinit cancels pending tasks even if dismantleNSView was not called.
        var deinitTasks: [Task<Void, Never>] = []
        autoreleasepool {
            let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
            let prefetch = makeSleepingTask()
            let selSync = makeSleepingTask()
            let reveal = makeSleepingTask()
            let play = makeSleepingTask()
            coordinator.virtualizedPrefetchTasks[1] = prefetch
            coordinator.virtualizedSelectionSyncTask = selSync
            coordinator.virtualizedRevealTask = reveal
            coordinator.pendingPlayTask = play
            deinitTasks = [prefetch, selSync, reveal, play]
        }
        await eventually { deinitTasks.allSatisfy(\.isCancelled) }
        XCTAssertEqual(
            deinitTasks.filter { !$0.isCancelled }.count,
            0,
            "Coordinator.deinit must cancel all pending tasks"
        )
    }
    #endif
}

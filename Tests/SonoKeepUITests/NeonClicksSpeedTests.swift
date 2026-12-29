import Combine
import SonoKeepTestSupport
import XCTest
#if os(macOS)
import AppKit
#endif
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class NeonClicksSpeedTests: XCTestCase {
    #if os(macOS)
    override func setUp() async throws {
        try await super.setUp()
        _ = NSApplication.shared
    }
    #endif

    func testCompareUUIDBytesMatchesUUIDStringOrdering() {
        var ids = (0..<2_000).map { _ in UUID() }
        ids.append(UUID(uuidString: "00000000-0000-0000-0000-000000000000")!)
        ids.append(UUID(uuidString: "7FFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!)
        ids.append(UUID(uuidString: "80000000-0000-0000-0000-000000000000")!)
        ids.append(UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!)
        ids.append(UUID(uuidString: "00000000-0000-0000-8000-000000000000")!)
        ids.append(UUID(uuidString: "00000000-0000-0000-7FFF-FFFFFFFFFFFF")!)

        let byBytes = ids.sorted(by: AppState.compareUUIDBytes)
        let byString = ids.sorted { $0.uuidString < $1.uuidString }
        XCTAssertEqual(byBytes, byString)
    }

    func testSelectedTracksFallbackFiltersBeforeSortingAndClearsCacheOnEmpty() {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        var cachedTracks: [Track] = []
        for i in 0..<250 {
            let track = Track(filePath: "/music/\(i).flac", format: .flac, title: "Song \(i)")
            cachedTracks.append(track)
            if i < 100 {
                state.tracksByID[track.id] = track
            } else if i < 175 {
                state.queueTracksByID[track.id] = track
            } else {
                state.resolvedTrackCache[track.id] = track
            }
        }
        // Verify dictionary precedence: tracksByID overrides queueTracksByID/resolvedTrackCache
        var preferred = cachedTracks[150]
        preferred.title = "Preferred"
        state.tracksByID[preferred.id] = preferred

        var selectedIDs = Set(cachedTracks.map(\.id))
        for _ in 0..<10_000 { selectedIDs.insert(UUID()) }
        state.selectedTrackIDs = selectedIDs

        let result = state.selectedTracks
        let expectedIDs = cachedTracks.map(\.id).sorted { $0.uuidString < $1.uuidString }
        XCTAssertEqual(result.map(\.id), expectedIDs)
        XCTAssertEqual(result.first(where: { $0.id == preferred.id })?.title, "Preferred")
        XCTAssertNotNil(state.cachedSelectedTracksKey)
        XCTAssertEqual(state.cachedSelectedTracksKey?.selectionRevision, state.selectionRevision)

        // Clearing selection drops cached selected tracks immediately
        state.selectedTrackIDs = []
        XCTAssertNil(state.cachedSelectedTracksKey)
        XCTAssertTrue(state.cachedSelectedTracksValue.isEmpty)
        XCTAssertTrue(state.selectedTracks.isEmpty)

        // forgetSelectionAndFilters also clears caches cleanly
        state.selectedTrackIDs = Set(cachedTracks.prefix(5).map(\.id))
        _ = state.selectedTracks
        XCTAssertFalse(state.cachedSelectedTracksValue.isEmpty)
        state.forgetSelectionAndFilters()
        XCTAssertNil(state.cachedSelectedTracksKey)
        XCTAssertTrue(state.cachedSelectedTracksValue.isEmpty)
    }

    func testMenuBarModelCachesSelectionDerivedPropertiesAcrossUnrelatedUpdates() async {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let model = state.menuBarModel
        var song = Track(filePath: "/music/test.flac", format: .flac, title: "Test")
        state.tracksByID[song.id] = song
        state.selectedTrackIDs = [song.id]
        for _ in 0..<3 {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        XCTAssertTrue(model.contents.hasSelection)
        let baselineRecomputes = model.selectionDerivedRecomputeCountForTesting

        for step in 0..<20 {
            state.volume = Float(step) / 20.0
            state.showPlaybackSpeedPopover.toggle()
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        XCTAssertEqual(
            model.selectionDerivedRecomputeCountForTesting,
            baselineRecomputes,
            "Unrelated state publishes must reuse cached selection-derived MenuBarModel values"
        )

        // Updating currentTrack.isLoved invalidates selection-derived cache
        state.selectedTrackIDs = []
        song.isLoved = true
        state.currentTrack = song
        for _ in 0..<3 {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
        XCTAssertGreaterThan(model.selectionDerivedRecomputeCountForTesting, baselineRecomputes)
        XCTAssertEqual(model.contents.loveTrackTitle, String(localized: "Unlove Track"))
    }

    func testQueueMutationRevisionAndBoundedQueueCachePruning() {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let songs = (0..<2_600).map { Track(filePath: "/music/q\($0).flac", format: .flac, title: "Q\($0)") }
        let ids = songs.map(\.id)
        for song in songs {
            state.tracksByID[song.id] = song
        }
        let rev0 = state.queueMutationRevision
        state.queueTrackIDs = ids
        XCTAssertEqual(state.queueMutationRevision, rev0 &+ 1)

        // Seed queueTracksByID above the 2,000 cap, including currentTrack
        state.currentTrack = songs[2_599]
        state.queueTracksByID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        let tidiesBefore = state.queueTidyCount
        _ = state.startQueueHydrationBatch(around: 1_200)
        XCTAssertLessThanOrEqual(state.queueTracksByID.count, 2_000)
        XCTAssertNotNil(state.queueTracksByID[songs[2_599].id], "currentTrack must survive queue cache pruning")
        XCTAssertEqual(state.queueTidyCount, tidiesBefore, "Pruning over 2,000 must not increment queueTidyCount")
    }

    func testUndoManagerRatingAndLovedRegistrationHasNoRetainCycle() async {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let trackID = UUID()
        weak var weakRatingUndo: UndoManager?
        weak var weakLovedUndo: UndoManager?
        var deadKey: ObjectIdentifier!

        autoreleasepool {
            let ratingUndo = UndoManager()
            ratingUndo.groupsByEvent = false
            ratingUndo.beginUndoGrouping()
            state.registerRatingUndo(previous: [(trackID, 0)], next: [(trackID, 80)], on: ratingUndo)
            ratingUndo.endUndoGrouping()
            weakRatingUndo = ratingUndo
            deadKey = ObjectIdentifier(ratingUndo)
            state.undoTransactionStackByManager[deadKey] = [UUID()]

            let lovedUndo = UndoManager()
            lovedUndo.groupsByEvent = false
            lovedUndo.beginUndoGrouping()
            state.registerLovedUndo(previous: [(trackID, false)], next: [(trackID, true)], on: lovedUndo)
            lovedUndo.endUndoGrouping()
            weakLovedUndo = lovedUndo
        }

        let isRatingGone = await eventually { weakRatingUndo == nil }
        XCTAssertTrue(isRatingGone, "registerRatingUndo must not retain UndoManager in a cycle")
        let isLovedGone = await eventually { weakLovedUndo == nil }
        XCTAssertTrue(isLovedGone, "registerLovedUndo must not retain UndoManager in a cycle")

        // Registering a new UndoManager prunes dead ObjectIdentifier keys
        let freshUndo = UndoManager()
        state.trackRegisteredUndoManager(freshUndo)
        XCTAssertNil(state.undoTransactionStackByManager[deadKey])
    }

    func testSyncActiveTabBatchesIntoSinglePublishAndSkipsNoOp() {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        var publishes = 0
        let sub = state.$tabs.dropFirst().sink { _ in publishes += 1 }
        defer { sub.cancel() }

        state.isSwitchingTabs = true
        state.searchQuery = "bach"
        state.destination = .artists
        state.isSwitchingTabs = false

        publishes = 0
        state.syncActiveTab()
        XCTAssertEqual(publishes, 1, "syncActiveTab must publish at most once for multi-field updates")

        state.syncActiveTab()
        XCTAssertEqual(publishes, 1, "syncActiveTab must not publish when tab is unchanged")
    }

    #if os(macOS)
    func testTrackTableViewSkipsRedundantSelectionSyncAndExtractsIDsWithoutTrackCopy() {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let songs = (0..<50).map { Track(filePath: "/music/t\($0).flac", format: .flac, title: "Track \($0)") }
        state.selectedTrackIDs = [songs[1].id, songs[4].id]

        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        table.allowsMultipleSelection = true
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.tableView = table

        func apply(for targetState: AppState = state, rev: Int? = nil) {
            coordinator.applyUpdate(
                tracks: songs,
                displayedTracksRevision: 1,
                isUsingAppStateDisplayedTracks: true,
                isVirtualizedMode: false,
                virtualizedRowCount: 0,
                virtualizedQueryRevision: 0,
                virtualizedQuery: "",
                virtualizedSourceID: nil,
                virtualizedSortSpec: targetState.sortSpec,
                columns: TableColumnConfig.defaults,
                sortSpec: targetState.sortSpec,
                groupByField: nil,
                destination: .allTracks,
                selectedTrackIDs: targetState.selectedTrackIDs,
                selectionRevision: rev ?? targetState.selectionRevision,
                currentTrackID: nil,
                playbackStatus: .stopped,
                virtualTags: [],
                textSize: .standard,
                palette: SKTokens.palette(for: .studio),
                pendingRevealTrackID: nil,
                onRevealCompleted: nil
            )
        }

        apply()
        let syncsAfterInitial = coordinator.selectionSyncCountForTesting
        XCTAssertEqual(syncsAfterInitial, 1)
        XCTAssertEqual(coordinator.selectedTrackIDsInTable(), [songs[1].id, songs[4].id])

        // Re-applying with identical selectionRevision skips syncSelection
        apply()
        apply()
        XCTAssertEqual(coordinator.selectionSyncCountForTesting, syncsAfterInitial)

        // Changing selectionRevision triggers syncSelection
        state.selectedTrackIDs = [songs[10].id]
        apply()
        XCTAssertEqual(coordinator.selectionSyncCountForTesting, syncsAfterInitial + 1)
        XCTAssertEqual(coordinator.selectedTrackIDsInTable(), [songs[10].id])

        // Swapping appState identity forces re-sync even if selectionRevision matches
        let otherState = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        otherState.selectedTrackIDs = [songs[20].id]
        coordinator.appState = otherState
        coordinator.invalidateSelectionSyncTracking()
        apply(for: otherState)
        XCTAssertEqual(coordinator.selectionSyncCountForTesting, syncsAfterInitial + 2)
        XCTAssertEqual(coordinator.selectedTrackIDsInTable(), [songs[20].id])
    }

    func testStarRatingCellViewSkipsRenderOnReuseAndDetach() {
        let palette = SKTokens.palette(for: .studio)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        let cell = StarRatingCellView(frame: NSRect(x: 0, y: 0, width: 90, height: 24))
        host.addSubview(cell)

        cell.configure(rating: 0, isSkippedInAutomation: false, isOffline: false, palette: palette)
        let rendersAfterFirst = cell.appearanceRenderCountForTesting
        XCTAssertGreaterThanOrEqual(rendersAfterFirst, 1)

        // Reusing for another unrated row hits the O(1) appearance signature cache
        cell.prepareForReuse()
        cell.configure(rating: 0, isSkippedInAutomation: false, isOffline: false, palette: palette)
        XCTAssertEqual(cell.appearanceRenderCountForTesting, rendersAfterFirst)

        // Detaching from superview returns immediately without rendering
        cell.removeFromSuperview()
        XCTAssertEqual(cell.appearanceRenderCountForTesting, rendersAfterFirst)

        // Re-attaching and changing rating renders once
        host.addSubview(cell)
        cell.configure(rating: 80, isSkippedInAutomation: false, isOffline: false, palette: palette)
        XCTAssertEqual(cell.appearanceRenderCountForTesting, rendersAfterFirst + 1)
    }

    func testVirtualizedRatingSkipsDoubleReloadAndSecondaryWindowsEvaluateOwnSort() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        state.virtualizationThreshold = 10
        await state.ensureBootstrapped()

        let songs = (0..<24).map { i in
            var t = Track(filePath: "/music/v\(i).flac", format: .flac, title: String(format: "Song %02d", i))
            t.album = "Album \(i / 6)"
            t.durationSeconds = 180
            t.fileSize = 10_000_000
            return t
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.supportsVirtualizedTableForCurrentDestination)

        state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        let secondaryByRating = state.makeSecondaryBrowserState()
        secondaryByRating.sortSpec = TrackSortSpec(field: "rating", ascending: false)
        let secondaryByAlbum = state.makeSecondaryBrowserState()
        secondaryByAlbum.sortSpec = TrackSortSpec(field: "album", ascending: true)

        // Wait for all 3 windows' initial filterTasks to settle before snapshotting revisions
        await state.filterTask?.value
        await secondaryByRating.filterTask?.value
        await secondaryByAlbum.filterTask?.value
        let settled = await eventually {
            state.virtualizedRowCount == 24
                && secondaryByRating.virtualizedRowCount == 24
                && secondaryByAlbum.virtualizedRowCount == 24
        }
        XCTAssertTrue(settled)
        await state.filterTask?.value
        await secondaryByRating.filterTask?.value
        await secondaryByAlbum.filterTask?.value

        // Prefetch page 0 so in-place mark update is observable
        _ = try await state.virtualizedTrackStore.fetchPage(offset: 0, limit: 24, sort: state.virtualizedActiveSortSpec)

        let primaryQueryRevBefore = state.virtualizedQueryRevision
        let primaryMarksRevBefore = state.virtualizedMarksRevision
        let ratingSecQueryRevBefore = secondaryByRating.virtualizedQueryRevision
        let albumSecQueryRevBefore = secondaryByAlbum.virtualizedQueryRevision
        let albumSecMarksRevBefore = secondaryByAlbum.virtualizedMarksRevision

        await state.setTrackRating(trackID: songs[0].id, rating: 80)

        XCTAssertEqual(state.virtualizedQueryRevision, primaryQueryRevBefore, "Rating in title-sorted virtualized list must not bump virtualizedQueryRevision")
        XCTAssertEqual(state.virtualizedMarksRevision, primaryMarksRevBefore + 1, "Rating must bump virtualizedMarksRevision once (on saved: false, skipped on saved: true)")
        XCTAssertEqual(state.virtualizedTrackStore.cachedRow(at: 0, sort: state.virtualizedActiveSortSpec)?.rating, 80)

        XCTAssertEqual(secondaryByAlbum.virtualizedQueryRevision, albumSecQueryRevBefore, "Album-sorted secondary window takes marks fast path")
        XCTAssertEqual(secondaryByAlbum.virtualizedMarksRevision, albumSecMarksRevBefore + 1)
        let ratingSecRequeried = await eventually {
            secondaryByRating.virtualizedQueryRevision > ratingSecQueryRevBefore
        }
        XCTAssertTrue(ratingSecRequeried, "Rating-sorted secondary window must re-query its own sort")
        XCTAssertGreaterThan(secondaryByRating.virtualizedQueryRevision, ratingSecQueryRevBefore, "Rating-sorted secondary window must re-query its own sort")

        // Verify TrackTableView reloads visible rows only when virtualizedMarksRevision bumps
        let table = SonoKeepNSTableView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let scroll = NSScrollView(frame: table.frame)
        scroll.documentView = table
        let coordinator = AppKitTrackTableRepresentable.Coordinator(appState: state)
        table.dataSource = coordinator
        table.delegate = coordinator
        coordinator.tableView = table

        func applyVirtualized(marksRev: Int) {
            coordinator.applyUpdate(
                tracks: [],
                displayedTracksRevision: state.displayedTracksRevision,
                isUsingAppStateDisplayedTracks: true,
                isVirtualizedMode: true,
                virtualizedRowCount: state.virtualizedRowCount,
                virtualizedQueryRevision: state.virtualizedQueryRevision,
                virtualizedMarksRevision: marksRev,
                virtualizedQuery: state.searchQuery,
                virtualizedSourceID: state.virtualizedActiveSourceID,
                virtualizedSortSpec: state.virtualizedActiveSortSpec,
                columns: TableColumnConfig.defaults,
                sortSpec: state.sortSpec,
                groupByField: nil,
                destination: .allTracks,
                selectedTrackIDs: state.selectedTrackIDs,
                selectionRevision: state.selectionRevision,
                currentTrackID: nil,
                playbackStatus: .stopped,
                virtualTags: [],
                textSize: .standard,
                palette: SKTokens.palette(for: .studio),
                pendingRevealTrackID: nil,
                onRevealCompleted: nil
            )
        }

        applyVirtualized(marksRev: state.virtualizedMarksRevision)
        XCTAssertEqual(coordinator.virtualizedVisibleMarksReloadCountForTesting, 0)
        applyVirtualized(marksRev: state.virtualizedMarksRevision + 1)
        XCTAssertEqual(coordinator.virtualizedVisibleMarksReloadCountForTesting, 1)
    }

    func testRefreshStatusBarStatsComputesSmallResidentSelectionSynchronouslyInRAM() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        state.virtualizationThreshold = 10
        await state.ensureBootstrapped()

        let songs = (0..<20).map { i -> Track in
            var t = Track(filePath: "/music/s\(i).flac", format: .flac, title: "S\(i)")
            t.durationSeconds = 100.0 + Double(i)
            t.fileSize = Int64(1_000_000 + i * 500)
            return t
        }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)

        // Populate full-Track caches across all three dictionaries
        state.tracksByID[songs[0].id] = songs[0]
        state.queueTracksByID[songs[1].id] = songs[1]
        state.resolvedTrackCache[songs[2].id] = songs[2]
        let picked = [songs[0], songs[1], songs[2]]
        state.selectedTrackIDs = Set(picked.map(\.id))

        state.refreshStatusBarStats()

        XCTAssertEqual(state.statusBarStats.scope, .selection)
        XCTAssertEqual(state.statusBarStats.count, 3)
        XCTAssertEqual(state.statusBarStats.durationSeconds, picked.reduce(0.0) { $0 + $1.effectiveDurationSeconds }, accuracy: 0.0001)
        XCTAssertEqual(state.statusBarStats.totalBytes, picked.reduce(Int64(0)) { $0 + $1.fileSize })
    }
    #endif
}

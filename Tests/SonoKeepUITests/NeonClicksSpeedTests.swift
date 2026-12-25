import Combine
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class NeonClicksSpeedTests: XCTestCase {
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

    func testUndoManagerRatingAndLovedRegistrationHasNoRetainCycleAndCapsLevelsOfUndo() {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let trackID = UUID()
        weak var weakRatingUndo: UndoManager?
        weak var weakLovedUndo: UndoManager?
        var deadKey: ObjectIdentifier!

        autoreleasepool {
            let ratingUndo = UndoManager()
            XCTAssertEqual(ratingUndo.levelsOfUndo, 0)
            state.registerRatingUndo(previous: [(trackID, 0)], next: [(trackID, 80)], on: ratingUndo)
            XCTAssertEqual(ratingUndo.levelsOfUndo, 30)
            weakRatingUndo = ratingUndo
            deadKey = ObjectIdentifier(ratingUndo)
            state.undoTransactionStackByManager[deadKey] = [UUID()]

            let lovedUndo = UndoManager()
            state.registerLovedUndo(previous: [(trackID, false)], next: [(trackID, true)], on: lovedUndo)
            XCTAssertEqual(lovedUndo.levelsOfUndo, 30)
            weakLovedUndo = lovedUndo
        }

        XCTAssertNil(weakRatingUndo, "registerRatingUndo must not retain UndoManager in a cycle")
        XCTAssertNil(weakLovedUndo, "registerLovedUndo must not retain UndoManager in a cycle")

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
}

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
}

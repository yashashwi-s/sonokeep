import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// "Next song" and a rating in a large library do no work for songs they have nothing to do with.
@MainActor
final class NextSongWorkTests: XCTestCase {
    private func makeState(songs count: Int, in destination: SidebarDestination, threshold: Int = 3) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepNext-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        state.virtualizationThreshold = threshold
        await state.ensureBootstrapped()
        state.destination = destination
        try await state.database.upsertTracks(MacRobot.songs(count))
        await state.reloadTracksFromDatabase()
        await state.ensureAllTracksHydratedIfNeeded()
        let isRead = await eventually { state.allTracks.count == count && !state.isHydratingLargeLibrary && state.displayedTracks.count == count }
        XCTAssertTrue(isRead, "\(state.allTracks.count) and \(state.displayedTracks.count) of \(count) songs")
        return state
    }

    // MARK: - Next song

    func testTheNextSongLeavesTheQueueAlone() async throws {
        let state = try await makeState(songs: 60, in: .genres)
        let ids = state.allTracks.map(\.id)
        state.queueManager.replaceQueue(ids, startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        XCTAssertEqual(state.queueTracksByID.count, 60)
        var queues = 0
        let watching = state.$queueTrackIDs.dropFirst().sink { _ in queues += 1 }
        defer { watching.cancel() }
        let tidied = state.queueTidyCount

        for place in 1...3 {
            _ = state.queueManager.nextTrack(manual: true)
            state.syncQueueSnapshot()
            XCTAssertEqual(state.queueCurrentIndex, place)
        }
        XCTAssertEqual(queues, 0, "the same queue was announced again")
        XCTAssertEqual(state.queueTidyCount, tidied, "the whole queue was gone through for the next song")

        // Another queue is announced, and songs that left it are let go of.
        state.queueManager.remove(at: 10)
        state.syncQueueSnapshot()
        XCTAssertEqual(queues, 1)
        XCTAssertEqual(state.queueTrackIDs.count, 59)
        XCTAssertNil(state.queueTracksByID[ids[10]])
        XCTAssertEqual(state.queueTracksByID.count, 59)
        XCTAssertEqual(state.queueTidyCount, tidied + 1)
    }

    func testASongWithoutNotesAnnouncesNothingAboutThem() async throws {
        let state = try await makeState(songs: 10, in: .genres)
        state.currentTrack = state.allTracks[0]
        try await Task.sleep(for: .milliseconds(300))
        var announced: [String] = []
        let watching = [
            state.$currentTrackBookmarks.dropFirst().sink { _ in announced.append("bookmarks") },
            state.$currentTrackPracticeLoops.dropFirst().sink { _ in announced.append("loops") },
            state.$trackMarginalia.dropFirst().sink { _ in announced.append("notes") },
        ]
        defer { watching.forEach { $0.cancel() } }
        state.currentTrack = state.allTracks[1]
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(announced, [], "every window was drawn again for nothing")
    }

    func testMarksOfACueSheetInAVeryLargeLibrary() throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        var songs = MacRobot.songs(50_000)
        for (part, place) in [0, 25_000, 49_999].enumerated() {
            songs[place].filePath = "/Records/one.flac"
            songs[place].cueStartSeconds = Double(part) * 100
        }
        songs[7].cueStartSeconds = 50
        state.allTracks = songs
        var whole = Track(filePath: "/Records/one.flac", title: "Whole")
        whole.durationSeconds = 400
        state.currentTrack = whole
        let clock = ContinuousClock()
        var marks: [Double] = [], copied = 0
        let fastest = (0..<5).map { _ in clock.measure { marks = state.waveformCueMarkers() } }.min()
        let copying = (0..<5).map { _ in
            clock.measure { for song in songs where song.filePath == whole.filePath { copied += 1 } }
        }.min()
        XCTAssertEqual(marks, [0.25, 0.5])
        XCTAssertEqual(copied, 15)
        XCTAssertLessThan(try XCTUnwrap(fastest), try XCTUnwrap(copying) / 2, "all songs were copied to find the marks of one file")
    }

    // MARK: - Ratings

    func testARatingDoesNotSortTheLibraryAgain() async throws {
        let state = try await makeState(songs: 2_600, in: .genres)
        state.sortSpec = TrackSortSpec(field: "title", ascending: false)
        let isSorted = await eventually { state.displayedTracks.first?.title == "Track 02599" }
        XCTAssertTrue(isSorted)
        let before = state.displayedTracks.map(\.id), song = before[700], other = before[701]
        let sorts = state.longListSorts

        await state.setTrackRating(trackID: song, rating: 80)
        // Another one before the list shows the first.
        await state.setTrackLoved(trackID: other, isLoved: true)
        let isShown = await eventually { state.displayedTracks[700].rating == 80 && state.displayedTracks[701].isLoved }
        XCTAssertTrue(isShown)
        XCTAssertEqual(state.displayedTracks.map(\.id), before)
        XCTAssertEqual(state.longListSorts, sorts, "a rating moves nothing in a list sorted by title")

        // It does in a list sorted by rating.
        state.sortSpec = TrackSortSpec(field: "rating", ascending: false)
        let isFirst = await eventually { state.displayedTracks.first?.id == song }
        XCTAssertTrue(isFirst)
        await state.setTrackRating(trackID: other, rating: 100)
        let isAbove = await eventually { state.displayedTracks.prefix(2).map(\.id) == [other, song] }
        XCTAssertTrue(isAbove)

        // And an edit of the title is sorted as before.
        state.sortSpec = TrackSortSpec(field: "title", ascending: true)
        let isBack = await eventually { state.displayedTracks.first?.title == "Track 00000" }
        XCTAssertTrue(isBack)
        var edited = try XCTUnwrap(state.tracksByID[song])
        edited.title = "A"
        state.applyUpsertedTracks([edited])
        let hasMoved = await eventually { state.displayedTracks.first?.id == song }
        XCTAssertTrue(hasMoved)
    }

    /// The list in memory has the rating before it is saved, so saving it changes nothing on the screen.
    func testARatingIsListedOnce() async throws {
        let state = try await makeState(songs: 60, in: .genres)
        let revision = state.displayedTracksRevision
        await state.setTrackRating(trackID: state.allTracks[3].id, rating: 60)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(state.displayedTracksRevision, revision + 1)
        XCTAssertEqual(state.displayedTracks.filter { $0.rating == 60 }.count, 1)
    }

    func testAPinnedCacheIsNotGoneThroughForEveryRating() async throws {
        let state = try await makeState(songs: 60, in: .genres)
        let kept = MacRobot.songs(2_700)
        state.selectedTrackIDs = Set(kept.map(\.id))
        state.cacheResolvedTracks(kept)
        for song in kept.prefix(5) { state.cacheResolvedTrack(song) }
        XCTAssertLessThanOrEqual(state.resolvedCacheEvictions, 1)
        XCTAssertGreaterThanOrEqual(state.resolvedTrackCache.count, 2_700)

        // Songs nobody holds any more still go.
        state.selectedTrackIDs = []
        for start in 0..<3 { state.cacheResolvedTracks(MacRobot.songs(1_000 + start)) }
        XCTAssertLessThan(state.resolvedTrackCache.count, 5_000)
    }
}

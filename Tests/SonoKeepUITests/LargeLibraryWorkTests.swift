import AppKit
import Combine
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Counts what an action in a large library copies or reads, instead of measuring time.
@MainActor
final class LargeLibraryWorkTests: XCTestCase {
    /// A large library whose songs are all in memory, as after opening Artists or Genres.
    private func makeState(songs count: Int = 60) async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepWork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        state.virtualizationThreshold = 3
        await state.ensureBootstrapped()
        state.destination = .genres
        try await state.database.upsertTracks(MacRobot.songs(count))
        await state.reloadTracksFromDatabase()
        await state.ensureAllTracksHydratedIfNeeded()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertEqual(state.allTracks.count, count)
        return state
    }

    /// Where the dictionary lives in memory. A copy lives somewhere else.
    private func place(of songs: [UUID: Track]) -> UInt { unsafeBitCast(songs, to: UInt.self) }

    // MARK: - Ratings and loved marks

    func testOneRatingWritesTheSongListOnceAndCopiesNothingElse() async throws {
        let state = try await makeState()
        let song = state.allTracks[30]
        // Whoever still holds the lists from opening the library has let go of them after this one.
        await state.setTrackRating(trackID: state.allTracks[1].id, rating: 0)
        var lists = 0
        let watching = state.$allTracks.dropFirst().sink { _ in lists += 1 }
        defer { watching.cancel() }
        XCTAssertFalse(state.hasClassicalTracks)
        let before = place(of: state.tracksByID)
        state.applyUpsertedTracks([song])
        XCTAssertEqual(place(of: state.tracksByID), before, "all songs were copied to change one")
        XCTAssertFalse(state.hasClassicalTracks)
        lists = 0

        await state.setTrackRating(trackID: song.id, rating: 80)
        XCTAssertEqual(lists, 1, "once when it is clicked, not again when it is saved")
        await state.setTrackLoved(trackID: song.id, isLoved: true)
        XCTAssertEqual(lists, 2)
        XCTAssertEqual(place(of: state.tracksByID), before, "all songs were copied to change one")
        XCTAssertEqual(state.cachedClassicalCheckRevision, state.libraryDataRevision, "a rating says nothing about composers")

        for changed in [state.allTracks[30], try XCTUnwrap(state.tracksByID[song.id])] {
            XCTAssertEqual(changed.rating, 80)
            XCTAssertTrue(changed.isLoved)
        }
        XCTAssertEqual(state.allTracks.filter { $0.rating == 0 }.count, 59)
        let saved = try await state.database.fetchTracks(ids: [song.id]).first
        XCTAssertEqual(saved?.rating, 80)
        XCTAssertEqual(saved?.isLoved, true)

        // An edit of the tags is still looked at.
        var classical = state.allTracks[31]
        classical.composers = ["Clara Schumann"]
        state.applyUpsertedTracks([classical])
        XCTAssertTrue(state.hasClassicalTracks)
    }

    func testARatingShowsInListsPlaylistsAndOtherWindows() async throws {
        let state = try await makeState()
        let other = state.makeSecondaryBrowserState()
        let first = state.allTracks[40], second = state.allTracks[20]
        let rule = SmartRulePredicate(field: .rating, op: .greaterThan, value: "50")
        let smart = SmartPlaylist(name: "Good", rootGroup: SmartRuleGroup(children: [.predicate(rule)]))
        try await state.database.upsertSmartPlaylist(smart)
        state.smartPlaylists = [smart]
        other.destination = .smartPlaylist(smart.id)
        state.sortSpec = TrackSortSpec(field: "rating", ascending: false)

        await state.setTrackRating(trackID: first.id, rating: 80)
        XCTAssertEqual(other.tracksByID[first.id]?.rating, 80)
        let before = place(of: other.tracksByID)
        await state.setTrackRating(trackID: second.id, rating: 100)
        XCTAssertEqual(place(of: other.tracksByID), before, "the other window copied all songs")
        XCTAssertEqual(other.tracksByID, state.tracksByID)
        XCTAssertEqual(other.allTracks.first { $0.id == second.id }?.rating, 100)

        let isSorted = await eventually { state.displayedTracks.prefix(2).map(\.id) == [second.id, first.id] }
        XCTAssertTrue(isSorted, "the list sorted by rating")
        let isListed = await eventually { Set(other.displayedTracks.map(\.id)) == [first.id, second.id] }
        XCTAssertTrue(isListed, "the smart playlist in the other window")

        await state.setTrackRating(trackID: second.id, rating: 20)
        let isGone = await eventually { other.displayedTracks.map(\.id) == [first.id] }
        XCTAssertTrue(isGone)
    }

    func testTracksByIDStillAnnouncesEveryChange() async throws {
        let state = try await makeState()
        let other = state.makeSecondaryBrowserState()
        var announced = 0
        let watching = state.objectWillChange.sink { announced += 1 }
        defer { watching.cancel() }
        var song = state.allTracks[0]
        song.title = "New"
        state.tracksByID[song.id] = song
        XCTAssertGreaterThan(announced, 0)
        XCTAssertEqual(other.tracksByID[song.id]?.title, "New")
        announced = 0
        state.tracksByID = [song.id: song]
        XCTAssertGreaterThan(announced, 0)
        XCTAssertEqual(other.tracksByID.count, 1)
    }

    /// The selection loses what the list no longer shows, and nothing else.
    func testSongsThatLeaveTheListLeaveTheSelection() async throws {
        let state = try await makeState()
        state.destination = .recentlyAdded
        let songs = state.allTracks
        state.selectedTrackIDs = Set(songs.prefix(3).map(\.id))
        state.pruneHiddenSelectionIfTableDestination(visibleTracks: songs)
        XCTAssertEqual(state.selectedTrackIDs.count, 3)
        state.pruneHiddenSelectionIfTableDestination(visibleTracks: Array(songs.dropFirst(2)))
        XCTAssertEqual(state.selectedTrackIDs, [songs[2].id])
        state.pruneHiddenSelectionIfTableDestination(visibleTracks: [])
        XCTAssertTrue(state.selectedTrackIDs.isEmpty)
    }
}

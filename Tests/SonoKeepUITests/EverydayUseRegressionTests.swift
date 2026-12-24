import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepUI

/// Bugs found by the audit of 23 December 2026 in the Mac app's everyday actions.
@MainActor
final class EverydayUseRegressionTests: XCTestCase {

    private func makeState(songs: Int) async throws -> (AppState, [Track]) {
        let state = AppState(inMemory: true)
        await state.ensureBootstrapped()
        let tracks = (1...songs).map { Track(filePath: "/Music/everyday/\($0).flac", title: "Song \($0)") }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        return (state, tracks)
    }

    func testRemovedSongsLeaveThePlayQueue() async throws {
        let (state, songs) = try await makeState(songs: 5)
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 0)
        state.syncQueueSnapshot()
        await state.removeTracksFromLibrary([songs[1].id, songs[2].id, songs[3].id])
        XCTAssertEqual(state.queueManager.queue, [songs[0].id, songs[4].id])
        XCTAssertEqual(state.queueTrackIDs, [songs[0].id, songs[4].id])
        XCTAssertEqual(state.queueManager.currentIndex, 0)
    }

    func testQueueUndoKeepsTheSongPlayingNowAndTheRepeatMode() async throws {
        let (state, songs) = try await makeState(songs: 6)
        let firstFive = Array(songs.prefix(5).map(\.id))
        state.queueManager.replaceQueue(firstFive, startAt: 0)
        state.syncQueueSnapshot()
        state.currentTrack = songs[0]
        state.appendToQueue([songs[5]])
        XCTAssertEqual(state.queueManager.queue.count, 6)
        _ = state.queueManager.jumpTo(index: 3)
        state.syncQueueSnapshot()
        state.currentTrack = songs[3]
        state.repeatMode = .all
        let undone = await state.undoQueueMutation()
        XCTAssertTrue(undone)
        XCTAssertEqual(state.queueManager.queue, firstFive)
        XCTAssertEqual(state.queueManager.currentIndex, 3, "Undo must not move the play position")
        XCTAssertEqual(state.queueManager.repeatMode, .all)
    }

    /// Play used to put the whole list, or the selected song, in place of the songs just added.
    func testPlayStartsTheSongsAddedToAnEmptyQueue() async throws {
        for withPlayNext in [false, true] {
            let (state, songs) = try await makeState(songs: 6)
            state.selectedTrackIDs = [songs[4].id]
            if withPlayNext {
                state.playNext([songs[4]])
            } else {
                state.appendToQueue([songs[4]])
                state.selectedTrackIDs = [songs[2].id]
                state.appendToQueue([songs[2]])
            }
            let added = state.queueManager.queue
            XCTAssertNil(state.queueManager.currentTrackID)
            state.togglePlayPause()
            for _ in 0..<100 where state.queueManager.currentTrackID == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertNotNil(state.queueManager.currentTrackID, "Play has to start the queue")
            XCTAssertEqual(state.queueManager.queue, added)
        }
    }

    func testAnotherSongSelectedAfterwardsIsStillPlayed() async throws {
        let (state, songs) = try await makeState(songs: 6)
        state.selectedTrackIDs = [songs[4].id]
        state.appendToQueue([songs[4]])
        XCTAssertFalse(state.selectionChangedSinceStop)
        state.selectedTrackIDs = [songs[1].id]
        XCTAssertTrue(state.selectionChangedSinceStop)
    }

    func testMixedFieldAddedThenRemovedLeavesEverySongsArtistsAlone() {
        var a = Track(filePath: "/tmp/a.flac"); a.artists = ["Alice"]
        var b = Track(filePath: "/tmp/b.flac"); b.artists = ["Bob"]
        var draft = InspectorTagsDraftSnapshot.empty(for: [a, b])
        draft.artists = []
        draft.mixedFields = ["artists"]
        draft.dirtyFields = ["artists"] // "Carol" typed, then removed again
        draft.addedMultiValues = ["artists": []]
        draft.removedMultiValues = ["artists": []]
        let payload = draft.buildCommitPayload(tracksByID: [a.id: a, b.id: b])
        XCTAssertEqual(payload?.tracks.map(\.artists) ?? [["Alice"], ["Bob"]], [["Alice"], ["Bob"]])
    }

    func testTrackNumberWithTotalAndFullDateAreUnderstood() throws {
        let track = Track(filePath: "/tmp/a.flac")
        var draft = InspectorTagsDraftSnapshot.empty(for: [track])
        draft.trackNumber = "3/12"
        draft.year = "1959-08-17"
        draft.dirtyFields = ["trackNumber", "year"]
        let saved = try XCTUnwrap(draft.buildCommitPayload(tracksByID: [track.id: track])?.tracks.first)
        XCTAssertEqual(saved.trackNumber, 3)
        XCTAssertEqual(saved.trackTotal, 12)
        XCTAssertEqual(saved.year, 1959)
    }

    func testOnlyWholeLibraryPagesShareTheirList() {
        XCTAssertTrue(SidebarDestination.allTracks.listsWholeLibrary)
        XCTAssertTrue(SidebarDestination.albums.listsWholeLibrary)
        XCTAssertFalse(SidebarDestination.inbox.listsWholeLibrary)
        XCTAssertFalse(SidebarDestination.recentlyAdded.listsWholeLibrary)
        XCTAssertFalse(SidebarDestination.manualPlaylist(UUID()).listsWholeLibrary)
    }

    func testPlayAfterStopIsForTheQueueUnlessOtherSongsWereSelected() async throws {
        let (state, songs) = try await makeState(songs: 3)
        XCTAssertFalse(state.continueStoppedQueue(), "Nothing was playing")
        state.queueManager.replaceQueue(songs.map(\.id), startAt: 1)
        XCTAssertFalse(state.selectionChangedSinceStop)
        state.selectedTrackIDs = [songs[2].id]
        XCTAssertTrue(state.selectionChangedSinceStop)
    }

    func testPlaylistFileWithoutKnownSongsMakesNoEmptyPlaylist() async throws {
        let (state, songs) = try await makeState(songs: 2)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m3u8")
        defer { try? FileManager.default.removeItem(at: file) }
        try "#EXTM3U\n/Elsewhere/unknown.mp3\n".write(to: file, atomically: true, encoding: .utf8)
        let before = state.manualPlaylists.count
        await state.importPlaylistFile(file)
        XCTAssertEqual(state.manualPlaylists.count, before)
        try "#EXTM3U\n/Elsewhere/everyday/2.flac\n".write(to: file, atomically: true, encoding: .utf8)
        await state.importPlaylistFile(file)
        XCTAssertEqual(state.manualPlaylists.last?.trackIDs, [songs[1].id])
    }
}

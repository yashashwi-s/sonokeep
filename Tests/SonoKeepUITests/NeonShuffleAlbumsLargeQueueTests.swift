import AppKit
import Foundation
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Target: SonoKeepUITests. For numbers 79 and 65, on `claude/neon-speed-wip-memory`:
/// with more than 10,000 songs only the first 10,000 keep their album in RAM, so Shuffle Albums
/// must load any missing album metadata for the active queue from SQLite (both directly and after Undo).
@MainActor
final class NeonShuffleAlbumsLargeQueueTests: XCTestCase {
    private let sort = TrackSortSpec(field: "album", ascending: true)
    private var albumByID: [UUID: String] = [:]

    /// 12,000 songs, ten to an album. The last three albums are by another artist, so that a search finds only them.
    private func makeSongs() -> [Track] {
        (0..<12_000).map { (index: Int) -> Track in
            let artist = index >= 11_970 ? "Zebra" : "Artist"
            let album = String(format: "Album %04d", index / 10)
            return Track(
                filePath: "/music/\(index).flac", format: .flac, title: "Song \(index)",
                artists: [artist], album: album, albumArtists: [artist], trackNumber: index % 10 + 1
            )
        }
    }

    private func makeState(with songs: [Track]) async throws -> AppState {
        _ = NSApplication.shared
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        state.sortSpec = sort
        albumByID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0.album) })
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        // A page such as Insights or the column browser reads the whole library.
        await state.ensureAllTracksHydratedIfNeeded()
        XCTAssertEqual(state.allTracks.count, songs.count)
        // A scan ends, and the songs are not held in memory any more.
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.tracksByID.isEmpty)
        return state
    }

    /// How many times the album changes from one song to the next, the first one included.
    private func albumRuns(_ queue: [UUID]) -> Int {
        var runs = 0
        var last: String?
        for id in queue {
            let album = albumByID[id]
            if album != last { runs += 1 }
            last = album
        }
        return runs
    }

    func testShuffleAlbumsKeepsAlbumsTogetherAfterAScanInALargeLibrary() async throws {
        let songs = makeSongs()
        let state = try await makeState(with: songs)
        state.shuffleMode = .albums
        await state.playTrackFromVirtualizedTable(id: songs[0].id, sort: sort, query: "", sourceID: nil)

        await eventually(within: 5) { albumRuns(state.queueManager.queue) == 1_200 }
        XCTAssertEqual(state.queueManager.queue.count, songs.count)
        XCTAssertEqual(albumRuns(state.queueManager.queue), 1_200, "Every album has to be played as a whole")
    }

    func testShuffleAlbumsKeepsAlbumsTogetherInAShortSearchResult() async throws {
        let songs = makeSongs()
        let state = try await makeState(with: songs)
        state.shuffleMode = .albums
        await state.playTrackFromVirtualizedTable(id: songs[11_970].id, sort: sort, query: "Zebra", sourceID: nil)

        await eventually(within: 5) { albumRuns(state.queueManager.queue) == 3 }
        XCTAssertEqual(state.queueManager.queue.count, 30)
        XCTAssertEqual(albumRuns(state.queueManager.queue), 3)
    }

    /// The other order: the song plays already, then Shuffle Albums is switched on.
    func testSwitchingShuffleAlbumsOnLaterKeepsAlbumsTogether() async throws {
        let songs = makeSongs()
        let state = try await makeState(with: songs)
        await state.playTrackFromVirtualizedTable(id: songs[11_970].id, sort: sort, query: "Zebra", sourceID: nil)
        state.shuffleMode = .albums

        await eventually(within: 5) { albumRuns(state.queueManager.queue) == 3 }
        XCTAssertEqual(state.queueManager.queue.count, 30)
        XCTAssertEqual(albumRuns(state.queueManager.queue), 3)
    }

    /// Fault #65: replacing a queue after `_albumMeta` reached its 10,000 cap prunes the previous queue's
    /// metadata; Undo followed by switching Shuffle Albums on must still keep every album intact.
    func testUndoThenSwitchingShuffleAlbumsOnKeepsAlbumsTogether() async throws {
        let songs = makeSongs()
        let state = try await makeState(with: songs)
        await state.playTrackFromVirtualizedTable(id: songs[11_970].id, sort: sort, query: "Zebra", sourceID: nil)
        XCTAssertEqual(state.queueManager.queue.count, 30)

        // Playing another song replaces the queue (saving the 30-song queue for Undo) and prunes >10k metadata.
        await state.playTracks([songs[0]])
        XCTAssertEqual(state.queueManager.queue, [songs[0].id])

        // Undo brings back the 30-song queue; turning on Shuffle Albums must load missing metadata and keep 3 albums intact.
        let undone = await state.undoLastQueueReplacement()
        XCTAssertTrue(undone)
        XCTAssertEqual(state.queueManager.queue.count, 30)

        state.shuffleMode = .albums
        await eventually(within: 5) { albumRuns(state.queueManager.queue) == 3 }
        XCTAssertEqual(state.queueManager.queue.count, 30)
        XCTAssertEqual(albumRuns(state.queueManager.queue), 3)
    }

    /// Fault #65 + #79 combined: Undo restores a 12,000-song queue after replacing with 1 song pruned `_albumMeta`;
    /// turning on Shuffle Albums must fetch missing rows from SQLite and keep all 1,200 albums contiguous.
    func testUndoOfLargeQueueThenSwitchingShuffleAlbumsOnKeepsAlbumsTogether() async throws {
        let songs = makeSongs()
        let state = try await makeState(with: songs)
        await state.playTrackFromVirtualizedTable(id: songs[0].id, sort: sort, query: "", sourceID: nil)
        XCTAssertEqual(state.queueManager.queue.count, songs.count)

        await state.playTracks([songs[11_999]])
        XCTAssertEqual(state.queueManager.queue, [songs[11_999].id])

        let undone = await state.undoLastQueueReplacement()
        XCTAssertTrue(undone)
        XCTAssertEqual(state.queueManager.queue.count, songs.count)

        state.shuffleMode = .albums
        await eventually(within: 5) { albumRuns(state.queueManager.queue) == 1_200 }
        XCTAssertEqual(state.queueManager.queue.count, songs.count)
        XCTAssertEqual(albumRuns(state.queueManager.queue), 1_200)
    }
}

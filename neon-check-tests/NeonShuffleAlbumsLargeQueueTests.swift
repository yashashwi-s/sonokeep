import Foundation
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Target: SonoKeepUITests. For number 79, on `claude/neon-speed-wip-memory`: with more than 10,000 songs only the first 10,000
/// keep their album, so Shuffle Albums takes the albums of all others apart.
/// Asked through `AppState`, because `PlayQueueManager` has no database: a repair that reads the missing albums from there
/// cannot be seen in a test of the queue alone.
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
}

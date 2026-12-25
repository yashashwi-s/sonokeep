import XCTest
@testable import SonoKeepCore

/// `claude/neon-speed-wip-memory`: with more than 10,000 songs only the first 10,000 keep their album, so
/// Shuffle Albums takes the albums of all others apart.
final class NeonShuffleAlbumsLargeQueueTests: XCTestCase {
    /// 12,000 songs, ten to an album.
    private func library() -> [Track] {
        (0..<12_000).map { index in
            Track(
                filePath: "/music/\(index).flac", format: .flac, title: "Song \(index)",
                artists: ["Artist"], album: "Album \(index / 10)", albumArtists: ["Artist"], trackNumber: index % 10 + 1
            )
        }
    }

    /// How many times the album changes from one song to the next.
    private func albumRuns(_ queue: [UUID], in songs: [Track]) -> Int {
        let albums = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0.album) })
        var runs = 0
        var last: String?
        for id in queue where albums[id] != last {
            runs += 1
            last = albums[id]
        }
        return runs
    }

    func testShuffleAlbumsKeepsAlbumsTogetherAfterAScanInALargeLibrary() {
        let songs = library()
        let manager = PlayQueueManager()
        // A page such as Home or the column browser reads the whole library.
        for start in stride(from: 0, to: songs.count, by: 2_000) {
            manager.updateTrackMetadata(Array(songs[start..<min(start + 2_000, songs.count)]))
        }
        // A scan empties `AppState.tracksByID`. Then a song is double-clicked: only this one is handed over with its tags.
        manager.setShuffleMode(.albums)
        manager.replaceQueue(songs.map(\.id), startAt: 0, tracksByID: [songs[0].id: songs[0]], seed: 7)

        XCTAssertEqual(manager.queue.count, songs.count)
        XCTAssertEqual(albumRuns(manager.queue, in: songs), 1_200, "Every album has to be played as a whole")
    }

    func testShuffleAlbumsKeepsAlbumsTogetherInAShortSearchResult() {
        let songs = library()
        let manager = PlayQueueManager()
        for start in stride(from: 0, to: songs.count, by: 2_000) {
            manager.updateTrackMetadata(Array(songs[start..<min(start + 2_000, songs.count)]))
        }
        // The last three albums, found by a search.
        let found = Array(songs.suffix(30))
        manager.setShuffleMode(.albums)
        manager.replaceQueue(found.map(\.id), startAt: 0, tracksByID: [found[0].id: found[0]], seed: 7)

        XCTAssertEqual(albumRuns(manager.queue, in: songs), 3)
    }
}

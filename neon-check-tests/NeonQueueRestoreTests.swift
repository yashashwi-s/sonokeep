import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For fault 18, 7ab7dcda on `claude/neon-speed-wip-memory`.
final class NeonQueueRestoreTests: XCTestCase {
    /// In a large library the songs are not in memory, so Shuffle gets no song data and needs what the queue knew.
    func testShuffleAlbumsKeepsAlbumsTogetherAfterAnUndo() {
        assertAlbumsStayTogether { queue, other in queue.replaceQueue([other.id], tracksByID: [other.id: other]) }
    }

    func testShuffleAlbumsKeepsAlbumsTogetherAfterAClearedQueueCameBack() {
        assertAlbumsStayTogether { queue, _ in queue.clear() }
    }

    private func assertAlbumsStayTogether(line: UInt = #line, after change: (PlayQueueManager, Track) -> Void) {
        let songs = (1...4).flatMap { number in
            (0..<6).map { album in
                Track(
                    filePath: "/music/\(album)/\(number).flac", title: "\(album)-\(number)", artists: ["Artist"],
                    album: "Album \(album)", albumArtists: ["Artist"], trackNumber: number
                )
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        let queue = PlayQueueManager()
        queue.replaceQueue(songs.map(\.id), tracksByID: byID)
        let before = queue.snapshot()
        change(queue, Track(filePath: "/music/other.flac", title: "Other", artists: ["B"], album: "Other"))
        queue.restore(from: before)

        queue.setShuffleMode(.albums, seed: 7)
        XCTAssertEqual(queue.queue.count, songs.count, line: line)
        let albums = queue.queue.compactMap { byID[$0]?.album }
        let changes = zip(albums, albums.dropFirst()).filter { $0 != $1 }.count
        XCTAssertEqual(changes, 5, "Six albums, each played as a whole: \(albums)", line: line)
    }
}

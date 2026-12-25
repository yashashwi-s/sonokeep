import XCTest
@testable import SonoKeepCore

/// Target: SonoKeepCoreTests. For number 65. For `neon-speed-wip-memory`, f29e7d52. The app remembers the albums of 10,000 songs at most. Opening a page such as Albums
/// fills that up with songs of the library. The next song played then threw away the albums of the queue it replaced.
final class NeonQueueUndoFullStoreTests: XCTestCase {
    func testUndoOfAShortQueueStillShufflesByAlbumWhenTheStoreIsFull() throws {
        var queued: [Track] = []
        for album in 1...5 {
            for number in 1...4 {
                queued.append(Track(
                    filePath: "/music/\(album)/\(number).flac", title: "Song \(album)-\(number)", artists: ["Artist \(album)"],
                    album: "Album \(album)", albumArtists: ["Artist \(album)"], trackNumber: number
                ))
            }
        }
        let library = (0..<PlayQueueManager.maxRetainedAlbumMetaCount + 500).map { index in
            Track(filePath: "/library/\(index).flac", title: "Other \(index)", artists: ["Other"], album: "Other \(index / 10)")
        }
        let single = Track(filePath: "/music/single.flac", title: "Single", artists: ["Someone"], album: "Single")
        let byID = Dictionary(uniqueKeysWithValues: queued.map { ($0.id, $0) })

        let manager = PlayQueueManager()
        manager.replaceQueue(queued.map(\.id), tracksByID: byID)
        manager.updateTrackMetadata(library)
        let before = manager.snapshot()
        manager.replaceQueue([single.id], tracksByID: [single.id: single])
        manager.restore(from: before)
        // In a library above 10,000 songs nothing is held in memory after a scan, so no songs are handed in here.
        manager.setShuffleMode(.albums, tracksByID: [:], seed: 42)

        let albums = try manager.queue.map { try XCTUnwrap(byID[$0]).album }
        XCTAssertEqual(albums.count, 20)
        let changes = zip(albums, albums.dropFirst()).filter { $0 != $1 }.count
        XCTAssertEqual(changes, 4, "Five albums, each played from its first song to its last: \(albums)")
    }
}

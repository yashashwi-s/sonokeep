import XCTest
@testable import SonoKeepCore

/// The queue that comes back after a restart.
final class KeptQueueTests: XCTestCase {
    private let songs = (0..<6).map { _ in UUID() }

    func testEverythingComesBack() throws {
        let kept = KeptQueue(queue: songs.reversed(), originalOrder: songs, currentIndex: 2, seconds: 61.5)
        let read = try XCTUnwrap(KeptQueue(data: try kept.encoded()))
        XCTAssertEqual(read, kept)
        XCTAssertEqual(read.queue, songs.reversed())
        XCTAssertEqual(read.originalOrder, songs)
        XCTAssertEqual(read.currentTrackID, songs[3])
        XCTAssertEqual(read.seconds, 61.5)
    }

    func testWithoutShuffleTheOrderIsNotWrittenTwice() throws {
        let kept = KeptQueue(queue: songs, originalOrder: songs, currentIndex: nil, seconds: 5)
        XCTAssertEqual(kept.originalOrder, [])
        XCTAssertEqual(kept.seconds, 0, "a place without a song")
        XCTAssertEqual(KeptQueue(data: try kept.encoded()), kept)
    }

    func testPlacesThatCannotBe() {
        XCTAssertNil(KeptQueue(queue: songs, currentIndex: 6, seconds: 1).currentIndex)
        XCTAssertNil(KeptQueue(queue: songs, currentIndex: -1, seconds: 1).currentIndex)
        XCTAssertNil(KeptQueue(queue: [], currentIndex: 0, seconds: 1).currentIndex)
        XCTAssertEqual(KeptQueue(queue: songs, currentIndex: 0, seconds: -1).seconds, 0)
        XCTAssertEqual(KeptQueue(queue: songs, currentIndex: 0, seconds: .nan).seconds, 0)
    }

    func testDeletedSongsAreLeftOut() {
        let kept = KeptQueue(queue: songs, originalOrder: songs.reversed(), currentIndex: 3, seconds: 40)
        let gone: Set<UUID> = [songs[0], songs[5]]
        let left = kept.keeping { !gone.contains($0) }
        XCTAssertEqual(left.queue, Array(songs[1...4]))
        XCTAssertEqual(left.originalOrder, Array(songs[1...4].reversed()))
        XCTAssertEqual(left.currentTrackID, songs[3])
        XCTAssertEqual(left.seconds, 40)
        XCTAssertEqual(kept.keeping { _ in true }, kept)
    }

    func testWhenTheSongOnThePlayerIsGoneTheNextOneBegins() {
        let kept = KeptQueue(queue: songs, currentIndex: 3, seconds: 40)
        let next = kept.keeping { $0 != songs[3] && $0 != songs[4] }
        XCTAssertEqual(next.currentTrackID, songs[5])
        XCTAssertEqual(next.seconds, 0)
        let last = KeptQueue(queue: songs, currentIndex: 5, seconds: 40).keeping { $0 != songs[5] }
        XCTAssertEqual(last.currentTrackID, songs[4])
        XCTAssertEqual(last.seconds, 0)
        XCTAssertEqual(kept.keeping { _ in false }, KeptQueue(queue: [], currentIndex: nil, seconds: 0))
    }

    func testASongThatIsInTheQueueTwice() {
        let twice = [songs[0], songs[1], songs[0], songs[2]]
        let kept = KeptQueue(queue: twice, currentIndex: 2, seconds: 7).keeping { $0 != songs[1] }
        XCTAssertEqual(kept.queue, [songs[0], songs[0], songs[2]])
        XCTAssertEqual(kept.currentIndex, 1)
        XCTAssertEqual(kept.seconds, 7)
    }

    /// Shuffle off would otherwise take a song out of the queue.
    func testAnOrderWithoutASongOfTheQueueIsNotUsed() {
        let kept = KeptQueue(queue: songs, originalOrder: Array(songs.dropFirst().reversed()), currentIndex: 0, seconds: 1)
        XCTAssertEqual(kept.keeping { _ in true }.originalOrder, [])
    }

    func testDamagedAndNewerFilesAreIgnored() throws {
        let data = try KeptQueue(queue: songs, originalOrder: songs.reversed(), currentIndex: 2, seconds: 3).encoded()
        XCTAssertNil(KeptQueue(data: Data()))
        XCTAssertNil(KeptQueue(data: Data("queue".utf8)))
        for length in stride(from: 0, to: data.count, by: 7) { XCTAssertNil(KeptQueue(data: data.prefix(length))) }
        var generator = SeededRandomGenerator(seed: 7)
        for _ in 0..<3_000 {
            var damaged = data
            for _ in 0..<Int.random(in: 1...4, using: &generator) {
                damaged[Int.random(in: 0..<damaged.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            guard let read = KeptQueue(data: damaged) else { continue }
            XCTAssertTrue(read.currentIndex.map { read.queue.indices.contains($0) } ?? true)
            XCTAssertGreaterThanOrEqual(read.seconds, 0)
            _ = read.keeping { self.songs.contains($0) }
        }
        let newer: [String: Any] = [
            "version": 2, "queue": Data(), "originalOrder": Data(), "currentIndex": 0, "seconds": 1.0
        ]
        XCTAssertNil(KeptQueue(data: try PropertyListSerialization.data(fromPropertyList: newer, format: .binary, options: 0)))
        let uneven: [String: Any] = ["version": 1, "queue": Data(count: 17), "originalOrder": Data(), "seconds": 1.0]
        XCTAssertNil(KeptQueue(data: try PropertyListSerialization.data(fromPropertyList: uneven, format: .binary, options: 0)))
    }

    func testEveryLibraryHasItsOwnFile() {
        let first = KeptQueue.fileName(forLibraryAt: "/Users/me/Music/A")
        XCTAssertEqual(first, KeptQueue.fileName(forLibraryAt: "/Users/me/Music/A"))
        XCTAssertNotEqual(first, KeptQueue.fileName(forLibraryAt: "/Users/me/Music/B"))
        XCTAssertFalse(first.contains("/"))
    }

    func testAVeryLongShuffledQueue() throws {
        let many = (0..<200_000).map { _ in UUID() }
        let kept = KeptQueue(queue: many.reversed(), originalOrder: many, currentIndex: 150_000, seconds: 9)
        let clock = ContinuousClock()
        var data = Data()
        var read: KeptQueue?
        let writing = try clock.measure { data = try kept.encoded() }
        let reading = clock.measure { read = KeptQueue(data: data) }
        XCTAssertEqual(read, kept)
        XCTAssertLessThan(data.count, 6_500_000)
        print("200,000 songs: \(data.count) bytes, written in \(writing), read in \(reading)")
    }
}

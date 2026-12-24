import Combine
@testable import SonoKeepAudio
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// A phone with 4 GB ends the app at about 2 GB, and a simulator never does. These tests count what is kept in memory
/// for a large library instead.
@MainActor
final class MobileMemoryTests: XCTestCase {
    private nonisolated static func songs(_ count: Int, named name: String = "Song") -> [Track] {
        (0..<count).map { index in
            Track(
                filePath: "/Music/\(name)/\(index / 12)/\(index).flac",
                format: .flac,
                durationSeconds: 200,
                title: "\(name) \(index)",
                artists: ["Artist \(index / 120)"],
                album: "\(name) album \(index / 12)",
                genres: ["Genre \(index % 3)"],
                trackNumber: index % 12 + 1
            )
        }
    }

    private func makePlayer() throws -> MobilePlaybackController {
        let suite = "memory-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true),
            engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: FileManager.default.temporaryDirectory,
            userDefaults: defaults, enableSystemIntegration: false
        )
    }

    // MARK: - The queue

    /// Every tap on another song of the same long list kept one more copy of the whole list for Undo.
    func testTappingThroughOneLongListKeepsNoSongsForUndo() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let list = Self.songs(3_000)
        for index in [5, 700, 2_999, 40] {
            await player.play(tracks: list, startingAt: index)
            XCTAssertEqual(player.currentQueueIndex, index)
        }
        XCTAssertEqual(player.songsKeptForUndo, 0, "All songs are still in the queue")
        for index in [2_999, 700, 5] {
            player.undoLastQueueMutation()
            XCTAssertEqual(player.queue.map(\.id), list.map(\.id))
            XCTAssertEqual(player.currentQueueIndex, index)
        }
        player.redoLastQueueMutation()
        XCTAssertEqual(player.currentQueueIndex, 700)
    }

    /// An album out of the list: the list has to come back whole, and in its order.
    func testAListComesBackAfterASongOutOfIt() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let list = Self.songs(600)
        await player.play(tracks: list, startingAt: 3)
        await player.play(tracks: Array(list[100..<112]), startingAt: 0)
        await player.play(tracks: Array(list.prefix(500)), startingAt: 0)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), list[100..<112].map(\.id))
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), list.map(\.id))
        XCTAssertEqual(player.currentQueueIndex, 3)
        player.redoLastQueueMutation()
        player.redoLastQueueMutation()
        XCTAssertEqual(player.queue.map(\.id), list.prefix(500).map(\.id))
    }

    func testUndoNeverKeepsManyLargeQueues() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        let lists = ["One", "Two", "Three", "Four"].map { Self.songs(20_000, named: $0) }
        for list in lists { await player.play(tracks: list, startingAt: 0) }
        XCTAssertLessThanOrEqual(player.songsKeptForUndo, MobilePlaybackController.mostSongsKeptForUndo)
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.first?.title, "Three 0")
        player.undoLastQueueMutation()
        XCTAssertEqual(player.queue.first?.title, "Two 0")
        XCTAssertFalse(player.canUndoQueueMutation)
    }

    /// Every change of the queue still draws the pages that show it, also when only one song in it changes.
    func testAHeartInTheQueueReachesThePagesAndEveryCopyOfTheSong() async throws {
        let player = try makePlayer()
        defer { player.stopPlayback() }
        var list = Self.songs(2_000)
        list.append(list[7])
        await player.play(tracks: list, startingAt: 7)
        await player.toggleLoveCurrentTrack()
        XCTAssertEqual(player.queue.indices.filter { player.queue[$0].isLoved }, [7, 2_000])

        var redraws = 0
        let watcher = player.objectWillChange.sink { redraws += 1 }
        defer { watcher.cancel() }
        var changed = list[9]
        changed.rating = 80
        player.syncUpdatedTracks([changed])
        XCTAssertGreaterThan(redraws, 0)
        XCTAssertEqual(player.queue[9].rating, 80)
        XCTAssertEqual(player.queue.map(\.id), list.map(\.id))
        redraws = 0
        player.enqueueLast([list[3]])
        XCTAssertGreaterThan(redraws, 0)
        XCTAssertEqual(player.queue.count, 2_002)
    }
}

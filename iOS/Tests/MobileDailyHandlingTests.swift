import SonoKeepAudio
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// What people do with their music every day.
@MainActor
final class MobileDailyHandlingTests: XCTestCase {
    func testPlayNextInTheQueuePutsTheSongBehindThePlayingOne() async throws {
        let songs = (1...5).map {
            Track(filePath: "/Music/Low Tide/\($0).flac", format: .flac, title: "Song \($0)", artists: ["Tess Arden"], album: "Low Tide")
        }
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks(songs)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "daily-\(UUID().uuidString)"))
        let player = MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            userDefaults: defaults, enableSystemIntegration: false
        )
        defer { player.stopPlayback() }
        await player.play(tracks: songs, startingAt: 2)
        player.pausePlayback()
        XCTAssertEqual(player.queue.count, 5)
        let playing = player.currentQueueIndex
        let playingID = player.queue[playing].id
        XCTAssertFalse(QueuePlayNext.isOffered(for: playing, current: playing))
        XCTAssertFalse(QueuePlayNext.isOffered(for: playing + 1, current: playing), "It is the next one already")

        // One song from the end and one that was played before.
        for index in [4, 0] {
            let chosen = player.queue[index].id
            let current = player.currentQueueIndex
            XCTAssertTrue(QueuePlayNext.isOffered(for: index, current: current))
            player.moveQueueItem(from: IndexSet(integer: index), to: QueuePlayNext.destination(current: current))
            XCTAssertEqual(player.queue[player.currentQueueIndex].id, playingID, "The music goes on")
            XCTAssertEqual(player.queue[player.currentQueueIndex + 1].id, chosen)
            XCTAssertEqual(player.queue.count, 5)
        }
    }
}

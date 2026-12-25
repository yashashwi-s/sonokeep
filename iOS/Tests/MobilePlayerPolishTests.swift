import SonoKeepAudio
import SonoKeepCore
import SwiftUI
import XCTest
@testable import SonoKeep

/// What the player shows about itself, and how its pages open.
@MainActor
final class MobilePlayerPolishTests: XCTestCase {
    private func makePlayer() throws -> MobilePlaybackController {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "player-polish-\(UUID().uuidString)"))
        return MobilePlaybackController(
            database: try LibraryDatabase(inMemory: true), engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: FileManager.default.temporaryDirectory, userDefaults: defaults, legacyDefaults: nil,
            enableSystemIntegration: false
        )
    }

    /// The button stayed grey while the Tone Console changed the music.
    func testTheSoundButtonKnowsTheToneConsole() throws {
        let player = try makePlayer()
        XCTAssertFalse(player.changesSound)
        player.toneConsoleSettings = ToneConsoleSettings(isEnabled: true)
        XCTAssertFalse(player.changesSound, "Switched on, but every slider stands in the middle")
        player.toneConsoleSettings = ToneConsoleSettings(isEnabled: true, warmth: 1)
        XCTAssertTrue(player.changesSound)
        player.isEQBypassedForCompare = true
        XCTAssertFalse(player.changesSound, "Compare A/B leaves the Tone Console out too")

        player.stereoMatrixSettings.isEnabled = true
        let state = IPadNowPlayingState(from: player)
        XCTAssertFalse(state.isEQEnabled, "The iPad only says EQ On for the equalizer")
        XCTAssertEqual(state.changesSound, player.changesSound)
    }

    /// 647, 728 and 860 points are what the player gets on an iPhone SE, an iPhone 13 mini and an iPhone 16 Pro Max.
    func testTheQueueOpensWhereItsSongsHaveRoom() {
        XCTAssertEqual(QueueAndSavedQueuesSheet.openingHeight(page: 548, largeText: false), .large)
        XCTAssertEqual(QueueAndSavedQueuesSheet.openingHeight(page: 647, largeText: false), .large)
        XCTAssertEqual(QueueAndSavedQueuesSheet.openingHeight(page: 728, largeText: false), .medium)
        XCTAssertEqual(QueueAndSavedQueuesSheet.openingHeight(page: 860, largeText: false), .medium)
        XCTAssertEqual(QueueAndSavedQueuesSheet.openingHeight(page: 860, largeText: true), .large)
    }
}

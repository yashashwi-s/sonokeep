import XCTest
@testable import SonoKeep

/// Two windows side by side, and the player card on the Lock Screen.
final class MobileTouchAndWindowsTests: XCTestCase {
    /// iOS ended the app in the middle of a song. The card went on showing Pause, and a tap on it started the music.
    func testALiveActivityNobodyUpdatesShowsPlay() {
        let state = SonoKeepPlaybackAttributes.ContentState(
            trackTitle: "Song", artistName: "Artist", albumName: "", formatBadge: "",
            isPlaying: true, progress: 0.4, elapsedSeconds: 40, durationSeconds: 100,
            trackStartDate: Date().addingTimeInterval(-200), trackEndDate: Date().addingTimeInterval(-100),
            accentRawValue: "system"
        )
        let running = state.shown(isStale: false)
        XCTAssertTrue(running.isPlaying)
        XCTAssertNotNil(running.liveTimerInterval)

        let left = state.shown(isStale: true)
        XCTAssertFalse(left.isPlaying)
        XCTAssertNil(left.liveTimerInterval, "The bar must not run on")
        XCTAssertEqual(left.trackTitle, "Song")
        XCTAssertEqual(left.progress, 0.4, accuracy: 0.001)
    }

    /// Shift-Command-J in the library window made the player window beside it leave the lyrics for Up Next.
    func testJumpToPlayingTrackStaysInItsWindow() {
        let library = UUID(), player = UUID()
        let note = Notification(name: .sonoKeepMobileJumpToPlayingTrack, object: library)
        XCTAssertTrue(note.isMeant(forWindow: library))
        XCTAssertFalse(note.isMeant(forWindow: player))
        XCTAssertFalse(note.isMeant(forWindow: nil))
    }
}

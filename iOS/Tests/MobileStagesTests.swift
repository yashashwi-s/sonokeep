import Foundation
import SonoKeepCore
import XCTest
@testable import SonoKeep

/// The full-screen player pages: iPad player, looks with machines, Living-Room Display and the second screen.
final class MobileStagesTests: XCTestCase {
    // MARK: - Timeline

    /// The song ended while the finger held the timeline: letting go must not jump in the next song.
    @MainActor
    func testADragOnTheTimelineOnlyCountsForTheSongItBeganIn() {
        let first = UUID()
        let second = UUID()
        XCTAssertEqual(StudioTimeline.seekTarget(position: 171, startedOn: first, nowPlaying: first), 171)
        XCTAssertNil(StudioTimeline.seekTarget(position: 171, startedOn: first, nowPlaying: second))
        XCTAssertNil(StudioTimeline.seekTarget(position: 171, startedOn: first, nowPlaying: nil))
        XCTAssertEqual(StudioTimeline.seekTarget(position: 12, startedOn: nil, nowPlaying: nil), 12)
    }

    // MARK: - Queue on iPad

    /// The same song may stand in the queue twice: each row keeps its own name, also after a move.
    @MainActor
    func testEveryRowOfTheQueueHasItsOwnName() {
        func song(_ title: String) -> Track {
            Track(filePath: "/tmp/\(title).flac", format: .flac, sampleRate: 44_100, bitDepth: 16, channels: 2,
                  durationSeconds: 60, isLossless: true, title: title, artists: ["Artist"], album: "Album")
        }
        let one = song("One")
        let two = song("Two")
        let rows = IPadDefaultUpNextPanel.rows(for: [one, two, one])
        XCTAssertEqual(rows.map(\.index), [0, 1, 2])
        XCTAssertEqual(rows.map(\.id.track), [one.id, two.id, one.id])
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
        let moved = IPadDefaultUpNextPanel.rows(for: [two, one, one])
        XCTAssertEqual(Set(moved.map(\.id)), Set(rows.map(\.id)))
        XCTAssertTrue(IPadDefaultUpNextPanel.rows(for: []).isEmpty)
    }

    // MARK: - Second screen

    @MainActor
    func testTheScreenStaysAwakeOnlyWhileMusicIsShown() {
        func awake(wanted: Bool = true, playing: Bool = true, active: Bool = true, other: Bool = false, there: Bool = false) -> Bool {
            MobileLivingRoomDisplayView.keepsAwake(wanted: wanted, playing: playing, sceneIsActive: active,
                                                   onOtherScreen: other, otherScreenIsThere: there)
        }
        XCTAssertTrue(awake())
        XCTAssertFalse(awake(wanted: false))
        XCTAssertFalse(awake(playing: false))
        XCTAssertFalse(awake(active: false))
        XCTAssertTrue(awake(active: false, other: true, there: true))
        XCTAssertFalse(awake(other: true, there: false), "An unplugged screen keeps nothing awake")
        XCTAssertFalse(awake(playing: false, other: true, there: true))
    }

    /// The cable is pulled while music plays: the device may lock again, but only when no other screen is left.
    @MainActor
    func testAnUnpluggedScreenLetsTheDeviceSleepAgain() {
        let screens = MobileExternalDisplayCoordinator()
        let awake = SharedIdleTimerCoordinator.shared
        let before = awake.isKeepingAwake
        let size = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        screens.didConnect(sceneID: "a", bounds: size, scale: 1)
        screens.didConnect(sceneID: "b", bounds: size, scale: 1)
        awake.acquire(token: screens.awakeToken)

        screens.didDisconnect(sceneID: "a")
        XCTAssertTrue(screens.isExternalDisplayConnected)
        XCTAssertTrue(awake.isKeepingAwake)

        screens.didDisconnect(sceneID: "b")
        XCTAssertFalse(screens.isExternalDisplayConnected)
        XCTAssertEqual(awake.isKeepingAwake, before)
    }

    /// While the radio played, the second screen showed the song that was paused for it, with its cover and lyrics.
    @MainActor
    func testTheSecondScreenNamesTheStationThatIsHeard() {
        func words(_ title: String, _ artist: String) -> [String] {
            let words = ExternalDisplayStation.words(title: title, artist: artist, station: "Night Radio")
            return [words.title, words.below]
        }
        XCTAssertEqual(words("Night Radio", ""), ["Night Radio", ""], "The station has announced nothing yet")
        XCTAssertEqual(words("", ""), ["Night Radio", ""])
        XCTAssertEqual(words("Blue", ""), ["Blue", "Night Radio"])
        XCTAssertEqual(words("Blue", "Miles"), ["Blue", "Miles"])
    }
}

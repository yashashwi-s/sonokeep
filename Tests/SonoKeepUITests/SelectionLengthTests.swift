import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepUI

/// The window's title says how long the selected songs are together.
@MainActor
final class SelectionLengthTests: XCTestCase {
    private func songs(_ count: Int) -> [Track] {
        MacRobot.songs(count).map { song in
            var song = song
            song.durationSeconds = 60
            song.fileSize = 1_000
            return song
        }
    }

    func testTheLengthOfTheSelectedSongs() async throws {
        let robot = try await MacRobot(tracks: songs(20)) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        let before = state.selectionRevision
        state.selectedTrackIDs = Set(state.allTracks.prefix(3).map(\.id))
        XCTAssertNotEqual(state.selectionRevision, before)
        let three = await state.selectedTotals()
        XCTAssertEqual(three, AppState.ShownTotals(count: 3, seconds: 180, bytes: 3_000))

        state.selectedTrackIDs.insert(UUID())
        let withUnknown = await state.selectedTotals()
        XCTAssertNil(withUnknown, "A length that leaves songs out must not be shown")
    }

    func testCountingManySongsKeepsTheMainThreadFree() async throws {
        let robot = try await MacRobot(tracks: songs(9_000)) { $0.destination = .allTracks }
        defer { robot.close() }
        let state = robot.state
        state.selectedTrackIDs = Set(state.allTracks.map(\.id))
        // The list and the panels draw the new selection first.
        await robot.settle(1)
        let clock = ContinuousClock()
        // Up to the first wait everything runs on the main thread.
        let start = clock.now
        let counting = Task { await state.selectedTotals() }
        await Task.yield()
        let untilItWaits = clock.now - start
        let totals = await counting.value
        XCTAssertEqual(totals?.count, 9_000)
        XCTAssertEqual(totals?.seconds ?? 0, 540_000, accuracy: 0.5)
        XCTAssertLessThan(untilItWaits, .milliseconds(100))
    }

    func testTheWordsForASelection() {
        XCTAssertEqual(MainWindowView.compactDuration(30), String(localized: "<1 min"))
        XCTAssertNil(MainWindowView.compactDuration(0))
        let text = MainWindowView.selectionText(count: 3, length: "12 min", page: "24 tracks")
        XCTAssertTrue(text.contains("(12 min)"), text)
        XCTAssertTrue(text.hasSuffix("24 tracks"), text)
        XCTAssertFalse(MainWindowView.selectionText(count: 3, length: nil, page: "24 tracks").contains("("))
    }
}

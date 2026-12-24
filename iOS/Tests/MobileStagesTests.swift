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
        XCTAssertEqual(rows.map(\.track.id), [one.id, two.id, one.id])
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
        let moved = IPadDefaultUpNextPanel.rows(for: [two, one, one])
        XCTAssertEqual(Set(moved.map(\.id)), Set(rows.map(\.id)))
        XCTAssertTrue(IPadDefaultUpNextPanel.rows(for: []).isEmpty)
    }
}

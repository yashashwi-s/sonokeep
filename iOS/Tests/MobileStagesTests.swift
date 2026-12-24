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
}

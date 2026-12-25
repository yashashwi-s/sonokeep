import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Target: SonoKeepMetadataTests. For number 90, on `claude/neon-safety-wip-lyrics`.
/// Many word-by-word lyrics close a line with one more time, the end of its last word. It ran on Linux and is red at 25a03146.
final class LyricsShiftKeepsEndOfLastWordTests: XCTestCase {
    func testShiftingForthAndBackGivesTheSameLyrics() {
        let line = "[00:10.00]<00:10.00>Hello <00:10.50>world <00:11.00>"
        let there = LyricsManager.shiftLRC(line, offsetSeconds: 1)
        XCTAssertEqual(there, "[00:11.00]<00:11.00>Hello <00:11.50>world <00:12.00>")
        XCTAssertEqual(LyricsManager.shiftLRC(there, offsetSeconds: -1), line)
    }
}

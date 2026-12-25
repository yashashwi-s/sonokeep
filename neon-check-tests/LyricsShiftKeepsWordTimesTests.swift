import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Target: SonoKeepMetadataTests.
/// The Shift buttons of the lyrics editor move word-by-word lyrics; they must not turn them into plain lines.
final class LyricsShiftKeepsWordTimesTests: XCTestCase {
    func testShiftingMovesTheWordsWithTheLine() {
        let source = "[00:10.00]<00:10.00>Hello <00:10.50>world\n[00:12.00]Next"
        let shifted = LyricsManager.shiftLRC(source, offsetSeconds: 0.5)
        let lines = LyricsManager.parseLRC(shifted).lines

        XCTAssertEqual(lines.map(\.text), ["Hello world", "Next"])
        XCTAssertEqual(lines.first?.timestampSeconds ?? -1, 10.5, accuracy: 0.011)
        let words = lines.first?.words ?? []
        XCTAssertEqual(words.map(\.text), ["Hello ", "world"], shifted)
        guard words.count == 2 else { return }
        XCTAssertEqual(words[0].timestampSeconds, 10.5, accuracy: 0.011)
        XCTAssertEqual(words[1].timestampSeconds, 11.0, accuracy: 0.011)
    }
}

import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Target: SonoKeepMetadataTests.
/// Opening lyrics in the Sync Studio and saving them unchanged must not move any word.
final class LyricsStudioWordTimesTests: XCTestCase {
    func testSavingLyricsWithAnOffsetKeepsTheTimesOfTheWords() {
        let source = "[offset:500]\n[00:10.00]<00:10.00>Hello <00:10.50>world\n[00:12.00]Next"
        let before = LyricsManager.parseLRC(source).lines
        let saved = LRCBuilderEngine.renderLRC(lines: LRCBuilderEngine.parseLines(from: source))
        let after = LyricsManager.parseLRC(saved).lines

        XCTAssertFalse(saved.contains("[offset"), saved)
        XCTAssertEqual(before.map(\.text), after.map(\.text))
        XCTAssertEqual(before.map(\.words.count), after.map(\.words.count))
        for (old, new) in zip(before, after) {
            XCTAssertEqual(old.timestampSeconds, new.timestampSeconds, accuracy: 0.011)
            for (oldWord, newWord) in zip(old.words, new.words) {
                XCTAssertEqual(oldWord.timestampSeconds, newWord.timestampSeconds, accuracy: 0.011, oldWord.text)
            }
        }
    }
}

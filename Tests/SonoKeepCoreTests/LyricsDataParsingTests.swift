import Foundation
import XCTest
@testable import SonoKeepCore

final class LyricsDataParsingTests: XCTestCase {

    func testParsedSyncedLinesSupportsThreeDigitMinutesColonSubsecondsOffsetAndStableTieBreaking() {
        let lrc = """
        [ti:Long Concert]
        [offset:500]
        [00:01:25]First colon line
        [00:01.25]Second equal-timestamp line
        [00:00.20]Clamped near zero
        [105:30.500]Encore past 100 minutes
        """

        let lines = LyricsData(syncedLRC: lrc).parsedSyncedLines
        XCTAssertEqual(lines.count, 4)

        // [00:00.20] shifted by -0.5s clamps to 0.0
        XCTAssertEqual(lines[0].text, "Clamped near zero")
        XCTAssertEqual(lines[0].timestampSeconds, 0.0, accuracy: 0.001)

        // Equal timestamps [00:01:25] and [00:01.25] preserve input order and apply -0.5s offset -> 0.75s
        XCTAssertEqual(lines[1].text, "First colon line")
        XCTAssertEqual(lines[1].timestampSeconds, 0.75, accuracy: 0.001)
        XCTAssertEqual(lines[2].text, "Second equal-timestamp line")
        XCTAssertEqual(lines[2].timestampSeconds, 0.75, accuracy: 0.001)

        // 3-digit minutes: 105*60 + 30.5 - 0.5 = 6330.0s
        XCTAssertEqual(lines[3].text, "Encore past 100 minutes")
        XCTAssertEqual(lines[3].timestampSeconds, 6330.0, accuracy: 0.001)
    }

    func testParsedSyncedLinesAppliesOffsetEvenWhenTagAppearsAfterLyrics() {
        let lrc = """
        [00:10.00]Ten seconds in
        [offset:-250]
        """

        let lines = LyricsData(syncedLRC: lrc).parsedSyncedLines
        XCTAssertEqual(lines.count, 1)
        // Negative offset delays lyrics: -(-250)/1000 = +0.25s
        XCTAssertEqual(lines[0].timestampSeconds, 10.25, accuracy: 0.001)
    }

    func testParsedSyncedLinesIgnoresNonFiniteOffsets() {
        for badOffset in ["nan", "NaN", "inf", "-inf", "+infinity"] {
            let lrc = """
            [offset:\(badOffset)]
            [00:12.50]Steady line
            """
            let lines = LyricsData(syncedLRC: lrc).parsedSyncedLines
            XCTAssertEqual(lines.count, 1, "offset=\(badOffset)")
            XCTAssertTrue(lines[0].timestampSeconds.isFinite, "offset=\(badOffset)")
            XCTAssertEqual(lines[0].timestampSeconds, 12.50, accuracy: 0.001, "offset=\(badOffset)")
        }
    }

    /// A song with times for every word was found with "<00:10.00>Hello <00:10.50>world" under its name.
    func testAFoundLineShowsNoWordTimes() {
        let lyrics = "[00:10.00]<00:10.00>Hello <00:10.50>won<00:10.80>derful world <00:11.00>\n[00:12.00]I <3 you"
        XCTAssertEqual(FuzzySearchMatcher.lyricSnippet(from: lyrics, queryTokens: ["wonderful"]), "Hello wonderful world")
        XCTAssertEqual(FuzzySearchMatcher.lyricSnippet(from: lyrics, queryTokens: ["you"]), "I <3 you")
    }
}

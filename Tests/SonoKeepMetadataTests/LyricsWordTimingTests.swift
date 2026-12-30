import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Regression tests for Enhanced LRC inline word-timestamp preservation across
/// LRCBuilderEngine (parse/offset, shiftAll, nudgeLine, stamp) and LyricsManager (formatLRC, shiftLRC).
final class LyricsWordTimingTests: XCTestCase {

    // MARK: - LRCBuilderEngine Enhanced Word Timestamps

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

    func testShiftAllShiftsInlineWordTimestampsAndClampsAtZero() {
        let source = "[00:01.00]<00:01.00>Hello <00:01.50>world\n[00:03.00]<00:03.00>Again <00:03.25>now"
        var lines = LRCBuilderEngine.parseLines(from: source)

        // Positive shift
        LRCBuilderEngine.shiftAll(lines: &lines, by: 2.5)
        let afterPos = LyricsManager.parseLRC(LRCBuilderEngine.renderLRC(lines: lines)).lines
        XCTAssertEqual(afterPos.count, 2)
        XCTAssertEqual(afterPos[0].timestampSeconds, 3.5, accuracy: 0.011)
        XCTAssertEqual(afterPos[0].words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(afterPos[0].words[0].timestampSeconds, 3.5, accuracy: 0.011)
        XCTAssertEqual(afterPos[0].words[1].timestampSeconds, 4.0, accuracy: 0.011)
        XCTAssertEqual(afterPos[1].timestampSeconds, 5.5, accuracy: 0.011)
        XCTAssertEqual(afterPos[1].words[0].timestampSeconds, 5.5, accuracy: 0.011)
        XCTAssertEqual(afterPos[1].words[1].timestampSeconds, 5.75, accuracy: 0.011)

        // Negative shift clamps both line and inline word timestamps at 0
        LRCBuilderEngine.shiftAll(lines: &lines, by: -10.0)
        let afterNeg = LyricsManager.parseLRC(LRCBuilderEngine.renderLRC(lines: lines)).lines
        XCTAssertEqual(afterNeg[0].timestampSeconds, 0.0, accuracy: 0.011)
        XCTAssertEqual(afterNeg[0].words[0].timestampSeconds, 0.0, accuracy: 0.011)
        XCTAssertEqual(afterNeg[0].words[1].timestampSeconds, 0.0, accuracy: 0.011)
    }

    func testNudgeLineShiftsInlineWordTimestampsOnlyForTargetLine() {
        let source = "[00:10.00]<00:10.00>Hello <00:10.50>world\n[00:12.00]<00:12.00>Stay <00:12.40>put"
        var lines = LRCBuilderEngine.parseLines(from: source)

        LRCBuilderEngine.nudgeLine(lines: &lines, index: 0, by: -0.3)
        let parsed = LyricsManager.parseLRC(LRCBuilderEngine.renderLRC(lines: lines)).lines
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].timestampSeconds, 9.7, accuracy: 0.011)
        XCTAssertEqual(parsed[0].words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(parsed[0].words[0].timestampSeconds, 9.7, accuracy: 0.011)
        XCTAssertEqual(parsed[0].words[1].timestampSeconds, 10.2, accuracy: 0.011)

        // Second line must remain untouched
        XCTAssertEqual(parsed[1].timestampSeconds, 12.0, accuracy: 0.011)
        XCTAssertEqual(parsed[1].words[0].timestampSeconds, 12.0, accuracy: 0.011)
        XCTAssertEqual(parsed[1].words[1].timestampSeconds, 12.4, accuracy: 0.011)
    }

    func testStampShiftsInlineWordTimestampsWhenAlreadyStampedAndWhenUnstamped() {
        // 1. Re-stamping an already-stamped line shifts inline words by (newTime - oldTime)
        var lines = LRCBuilderEngine.parseLines(from: "[00:10.00]<00:10.00>Hello <00:10.50>world")
        LRCBuilderEngine.stamp(lines: &lines, index: 0, atSeconds: 15.25)
        let restamped = LyricsManager.parseLRC(LRCBuilderEngine.renderLRC(lines: lines)).lines
        XCTAssertEqual(restamped.count, 1)
        XCTAssertEqual(restamped[0].timestampSeconds, 15.25, accuracy: 0.011)
        XCTAssertEqual(restamped[0].words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(restamped[0].words[0].timestampSeconds, 15.25, accuracy: 0.011)
        XCTAssertEqual(restamped[0].words[1].timestampSeconds, 15.75, accuracy: 0.011)

        // 2. Stamping a line whose timestampSeconds was cleared (nil) aligns inline words from earliest word time
        lines[0].timestampSeconds = nil
        LRCBuilderEngine.stamp(lines: &lines, index: 0, atSeconds: 20.0)
        let aligned = LyricsManager.parseLRC(LRCBuilderEngine.renderLRC(lines: lines)).lines
        XCTAssertEqual(aligned.count, 1)
        XCTAssertEqual(aligned[0].timestampSeconds, 20.0, accuracy: 0.011)
        XCTAssertEqual(aligned[0].words.map(\.text), ["Hello ", "world"])
        XCTAssertEqual(aligned[0].words[0].timestampSeconds, 20.0, accuracy: 0.011)
        XCTAssertEqual(aligned[0].words[1].timestampSeconds, 20.5, accuracy: 0.011)
    }

    // MARK: - LyricsManager Enhanced Word Timestamps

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

    func testFormatLRCAndShiftLRCClampWordTimestampsAtZero() {
        let source = "[00:01.00]<00:01.00>Early <00:01.80>bird\n[00:04.00]Plain line"
        let shifted = LyricsManager.shiftLRC(source, offsetSeconds: -1.5)
        let parsed = LyricsManager.parseLRC(shifted).lines

        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].timestampSeconds, 0.0, accuracy: 0.011)
        XCTAssertEqual(parsed[0].words.count, 2)
        XCTAssertEqual(parsed[0].words[0].timestampSeconds, 0.0, accuracy: 0.011)
        XCTAssertEqual(parsed[0].words[1].timestampSeconds, 0.3, accuracy: 0.011)
        XCTAssertEqual(parsed[1].timestampSeconds, 2.5, accuracy: 0.011)
        XCTAssertTrue(parsed[1].words.isEmpty)
    }

    func testShiftingForthAndBackGivesTheSameLyrics() {
        let line = "[00:10.00]<00:10.00>Hello <00:10.50>world <00:11.00>"
        let there = LyricsManager.shiftLRC(line, offsetSeconds: 1)
        XCTAssertEqual(there, "[00:11.00]<00:11.00>Hello <00:11.50>world <00:12.00>")
        XCTAssertEqual(LyricsManager.shiftLRC(there, offsetSeconds: -1), line)
    }

    /// "Shift +0.1s" and "→ Plain" in the inspector threw every line without a time away.
    func testLinesWithoutATimeStayWhenLyricsAreShiftedOrMadePlain() {
        let half = "[ti:Song]\n[00:10.00]One\nTwo\n[00:20.00]Three\n[00:15.00]Between\n[Chorus]\n"
        XCTAssertEqual(
            LyricsManager.shiftLRC(half, offsetSeconds: 0.5),
            "[ti:Song]\n[00:10.50]One\nTwo\n[00:15.50]Between\n[Chorus]\n[00:20.50]Three"
        )
        XCTAssertEqual(LyricsManager.stripTimestamps(from: half), "One\nTwo\nBetween\n[Chorus]\nThree")
        XCTAssertEqual(LyricsManager.parseLRC(half).lines.map(\.text), ["One", "Between", "Three"])

        // The Sync Studio took these for sung lines and kept them in the plain lyrics.
        XCTAssertEqual(LRCBuilderEngine.parseLines(from: "[au:Writer]\n[la:en]\n[tool:App]\n[00:01.00]One").map(\.text), ["One"])

        let plain = "First\nSecond\n\n[Chorus: both]\nThird"
        XCTAssertEqual(LyricsManager.shiftLRC(plain, offsetSeconds: -0.5), plain)
        XCTAssertEqual(LyricsManager.stripTimestamps(from: plain), plain)
    }

    /// An `.lrc` file that is only text showed "No Lyrics".
    func testAnLRCFileWithoutTimesShowsItsWords() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("UntimedLRC-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let song = folder.appendingPathComponent("song.wav")
        try "[ar:Someone]\r\nFirst line\r\n\r\nSecond line\r\n".write(
            to: folder.appendingPathComponent("song.lrc"), atomically: true, encoding: .utf8
        )
        let shown = LyricsManager.loadLyrics(for: song)
        XCTAssertEqual(shown.plainText, "First line\n\nSecond line")
        XCTAssertNil(shown.syncedLRC)

        // Words with times, and words beside plain ones, stay where they are.
        let timed = LyricsData(syncedLRC: "[00:01.00]One")
        XCTAssertEqual(LyricsManager.untimedAsPlain(timed), timed)
        let both = LyricsData(plainText: "Plain", syncedLRC: "No time")
        XCTAssertEqual(LyricsManager.untimedAsPlain(both), both)
    }

    /// Lyrics moved with "+100 ms" on the Mac stayed where they were on the living room display.
    func testAnOffsetGoesAlongWithTheLyrics() {
        let lrc = "[offset:200]\n[00:10.00]One <00:10.50>two"
        XCTAssertEqual(LyricsManager.addingOffset(0, to: lrc), lrc)
        let moved = LyricsManager.parseLRC(LyricsManager.addingOffset(0.3, to: lrc)).lines
        XCTAssertEqual(moved.count, 1)
        XCTAssertEqual(moved[0].timestampSeconds, 9.5, accuracy: 0.001)
        XCTAssertEqual(moved[0].words.last?.timestampSeconds ?? 0, 10, accuracy: 0.001)
        let later = LyricsManager.parseLRC(LyricsManager.addingOffset(-0.1, to: "[00:10.00]One")).lines
        XCTAssertEqual(later.first?.timestampSeconds ?? 0, 10.1, accuracy: 0.001)
    }

    /// The booklet page and "→ Plain" showed these lines of many downloaded files as words of the song.
    func testUnknownHeadersOfAFileAreNoWords() {
        let lrc = "[id:$00000000]\n[hash:4c9a]\n[total:270000]\n[artist:Someone]\n[00:10.00]One\n[Chorus: both]\n[00:20.00]Two"
        XCTAssertEqual(LyricsManager.stripTimestamps(from: lrc), "One\n[Chorus: both]\nTwo")
        XCTAssertEqual(LyricsManager.parseLRC(lrc).lines.map(\.text), ["One", "Two"])
    }

    /// "Shift +0.1s" kept only the last of them, in small letters at the very top.
    func testAMarkInTheSongStaysWhereItIsWhenLyricsAreShifted() {
        let lrc = "[total:270000]\n[00:10.00]One\n[Chorus: Both]\n[00:20.00]Two\n[00:30.00]Three\n[Chorus: Anna]\n[00:40.00]Two"
        XCTAssertEqual(
            LyricsManager.shiftLRC(lrc, offsetSeconds: 1),
            "[total:270000]\n[00:11.00]One\n[Chorus: Both]\n[00:21.00]Two\n[00:31.00]Three\n[Chorus: Anna]\n[00:41.00]Two"
        )
        XCTAssertEqual(LyricsManager.shiftLRC("[00:10.00]One\n[offset:500]", offsetSeconds: 1), "[00:10.50]One")
    }

    /// Lines that were not stamped, such as a translation below each line, were gone from the file after the first save.
    func testLinesWithoutATimeStayInTheFile() {
        let source = "Intro\n[00:10.00]Hola\nHello\n[00:20.00]Adiós\nGoodbye"
        var lines = LRCBuilderEngine.parseLines(from: source)
        LRCBuilderEngine.nudgeLine(lines: &lines, index: 1, by: 1)
        let saved = LRCBuilderEngine.renderLRC(lines: lines)
        XCTAssertEqual(saved, "[re:SonoKeep LRC Studio]\nIntro\n[00:11.00]Hola\nHello\n[00:20.00]Adiós\nGoodbye\n")
        XCTAssertEqual(LRCBuilderEngine.parseLines(from: saved).map(\.text), ["Intro", "Hola", "Hello", "Adiós", "Goodbye"])
        XCTAssertEqual(LyricsManager.parseLRC(saved).lines.map(\.text), ["Hola", "Adiós"], "What is shown in time stays the same")

        // A line that is stamped before the one above it goes to its place and takes its translation along.
        LRCBuilderEngine.stamp(lines: &lines, index: 3, atSeconds: 5)
        XCTAssertEqual(LRCBuilderEngine.parseLines(from: LRCBuilderEngine.renderLRC(lines: lines)).map(\.text), ["Intro", "Adiós", "Goodbye", "Hola", "Hello"])
    }
}

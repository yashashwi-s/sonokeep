import Foundation
import XCTest
@testable import SonoKeepCore

final class CSVSafetyTests: XCTestCase {

    // MARK: - StreamingPlaylistMatcher CRLF & CR CSV Parsing

    func testParseCSVRecordsSplitsCRLFAndCRRowsProperly() {
        let crlfCSV = "Track Name,Artist Name(s),Album Name\r\nSo What,Miles Davis,Kind of Blue\r\n\"Blue in Green\r\n(Take 1)\",\"Miles Davis, Bill Evans\",Kind of Blue\r\n"
        let rows = StreamingPlaylistMatcher.parseCSVRecords(crlfCSV)

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0], ["Track Name", "Artist Name(s)", "Album Name"])
        XCTAssertEqual(rows[1], ["So What", "Miles Davis", "Kind of Blue"])
        XCTAssertEqual(rows[2], ["Blue in Green\n(Take 1)", "Miles Davis, Bill Evans", "Kind of Blue"])

        let entries = StreamingPlaylistMatcher.parse(contents: crlfCSV, fileExtension: "csv")
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].title, "So What")
        XCTAssertEqual(entries[0].artist, "Miles Davis")
        XCTAssertEqual(entries[1].title, "Blue in Green\n(Take 1)")

        let crOnlyCSV = "Track Name,Artist Name(s)\rNardis,Bill Evans\rWaltz for Debby,Bill Evans\r"
        let crRows = StreamingPlaylistMatcher.parseCSVRecords(crOnlyCSV)
        XCTAssertEqual(crRows.count, 3)
        XCTAssertEqual(crRows[1], ["Nardis", "Bill Evans"])
        XCTAssertEqual(crRows[2], ["Waltz for Debby", "Bill Evans"])
    }

    // MARK: - LibraryDatabase CSV Export Escaping

    func testLibraryDatabaseCSVEscapeHandlesCRFormulasAndSignedNumbers() {
        // Pure finite signed numbers stay unprefixed so numeric columns (e.g. ReplayGain dB) remain numeric
        XCTAssertEqual(LibraryDatabase.csvEscape("-6.50"), "-6.50")
        XCTAssertEqual(LibraryDatabase.csvEscape("+3.25"), "+3.25")
        XCTAssertEqual(LibraryDatabase.csvEscape("-0.00"), "-0.00")
        XCTAssertEqual(LibraryDatabase.csvEscape("14"), "14")

        // Leading spreadsheet formula characters are prefixed with tab and quoted
        XCTAssertEqual(LibraryDatabase.csvEscape("=SUM(A1:A2)"), "\"\t=SUM(A1:A2)\"")
        XCTAssertEqual(LibraryDatabase.csvEscape("+cmd|test"), "\"\t+cmd|test\"")
        XCTAssertEqual(LibraryDatabase.csvEscape("-2+3"), "\"\t-2+3\"")
        XCTAssertEqual(LibraryDatabase.csvEscape("@AVERAGE(A1:A2)"), "\"\t@AVERAGE(A1:A2)\"")
        XCTAssertEqual(LibraryDatabase.csvEscape("-"), "\"\t-\"")
        XCTAssertEqual(LibraryDatabase.csvEscape("-inf"), "\"\t-inf\"")

        // Embedded CR, LF, comma, and quotes are properly quoted
        XCTAssertEqual(LibraryDatabase.csvEscape("Line1\rLine2"), "\"Line1\rLine2\"")
        XCTAssertEqual(LibraryDatabase.csvEscape("So What, \"Live\""), "\"So What, \"\"Live\"\"\"")
        XCTAssertEqual(LibraryDatabase.csvEscape("Normal Title"), "Normal Title")
    }
}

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
}

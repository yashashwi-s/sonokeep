import SQLite3
import XCTest
@testable import SonoKeepCore

/// In version 1.0 a library with names like "Groß" and "Große" refused changes as if its file were damaged.
final class NameOrderTests: XCTestCase {
    private static let words = [
        "Groß", "Große", "Grosser", "Größe", "Gross", "Straße", "Strasse", "Straßen", "Fuß", "Fuss", "Fußball", "Weiß", "Weiss", "a", "b",
        "in", "und", "1", "2", "10", "Ænima", "Aenima", "Œuvre", "Oeuvre", "２", "ẞ", "é", "e",
    ]
    private var random = SeededNumbers(state: 7)

    private struct SeededNumbers: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    private func name() -> String {
        (0..<Int.random(in: 1...3, using: &random)).map { _ in Self.words.randomElement(using: &random)! }.joined(separator: " ")
    }

    func testTheOrderOfNamesHasNoContradiction() {
        for _ in 0..<20_000 {
            let a = name(), b = name(), c = name()
            let ab = NameOrder.compare(a, b), bc = NameOrder.compare(b, c), ac = NameOrder.compare(a, c)
            XCTAssertEqual(NameOrder.compare(b, a).rawValue, -ab.rawValue, "\(a), \(b)")
            if ab == bc { XCTAssertEqual(ac, ab, "\(a), \(b), \(c)") }
            if ab == .orderedSame { XCTAssertEqual(a, b) }
        }
    }

    func testNamesStandWhereAReaderLooksForThem() {
        let names = ["Grab", "Gross", "Groß", "Große", "Grosser", "Grotte", "Vol. 2", "Vol. 10"]
        XCTAssertEqual(names.shuffled().sorted { NameOrder.compare($0, $1) == .orderedAscending }, names)
        XCTAssertNil(NameOrder.writtenOut("Björk – Café ガ 愛"))
        XCTAssertEqual(NameOrder.writtenOut("Straße ＡＢ１２ ẞ"), "Strasse ＡＢ12 SS")
        // Danish has "Æ" after "Z", English beside "AE". The list follows the language of the reader.
        let isAfterZ = "æ".localizedStandardCompare("z") == .orderedDescending
        XCTAssertEqual(NameOrder.compare("Ærø", "Zebra"), isAfterZ ? .orderedDescending : .orderedAscending)
    }

    func testAnIndexOfNamesNeverRefusesAChange() throws {
        var opened: OpaquePointer?
        XCTAssertEqual(sqlite3_open(":memory:", &opened), SQLITE_OK)
        let handle = try XCTUnwrap(opened)
        defer { sqlite3_close(handle) }
        try LibraryDatabase.registerMacLocalizedCollation(on: handle)
        sqlite3_exec(handle, "CREATE TABLE t(id INTEGER PRIMARY KEY, n TEXT); CREATE INDEX i ON t(n COLLATE MAC_LOCALIZED);", nil, nil, nil)
        for step in 0..<12_000 {
            let sql = step < 4_000 ? "INSERT INTO t(n) VALUES('\(name())');"
                : step % 2 == 0 ? "UPDATE t SET n = '\(name())' WHERE id = \(Int.random(in: 1...4_000, using: &random));"
                : "DELETE FROM t WHERE id = \(Int.random(in: 1...4_000, using: &random));"
            XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK, sql)
        }
        var check: OpaquePointer?
        sqlite3_prepare_v2(handle, "PRAGMA integrity_check;", -1, &check, nil)
        XCTAssertEqual(sqlite3_step(check), SQLITE_ROW)
        XCTAssertEqual(String(cString: sqlite3_column_text(check, 0)), "ok")
        sqlite3_finalize(check)
    }
}

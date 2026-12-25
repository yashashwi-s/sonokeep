import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

/// The order of names depends on the language of the Mac: Swedish has Å, Ä and Ö behind Z. The indexes of a library follow the order
/// of the day they were written, so a library that meets another language, region or system version has them out of order.
final class OtherLanguageLibraryTests: XCTestCase {
    private static let names = ["Abba", "Ärzte", "Århus", "Zappa", "Österreich", "Odessa", "Zebra", "Änglar", "Oslo", "Åland", "Yes", "Ölands", "Anna", "Zorn"]

    /// Sorts the indexes of the file as a Mac in Swedish does.
    private func sortAsInSwedish(_ url: URL) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        sqlite3_create_collation_v2(handle, "MAC_LOCALIZED", SQLITE_UTF8, nil, { _, countA, a, countB, b in
            func text(_ bytes: UnsafeRawPointer?, _ count: Int32) -> String {
                String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(count)), as: UTF8.self)
            }
            let options: String.CompareOptions = [.caseInsensitive, .numeric, .widthInsensitive, .forcedOrdering]
            return Int32(text(a, countA).compare(text(b, countB), options: options, range: nil, locale: Locale(identifier: "sv_SE")).rawValue)
        }, nil)
        XCTAssertEqual(sqlite3_exec(handle, "REINDEX MAC_LOCALIZED;", nil, nil, nil), SQLITE_OK)
    }

    func testALibraryFromAMacInAnotherLanguageTakesEveryChange() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("language-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("library.sqlite")
        var db = try LibraryDatabase(url: url)
        let songs = (0..<140).map { n -> Track in
            let name = Self.names[n % Self.names.count]
            var track = Track(filePath: "/Music/\(n).flac", format: .flac, title: "\(name) \(n / 14)", artists: [name], album: "\(name) live")
            track.customFields = ["MOOD": [name]]
            track.genres = [name]
            return track
        }
        try await db.upsertTracks(songs)
        await db.close()
        try sortAsInSwedish(url)

        for start in 1...2 {
            db = try LibraryDatabase(url: url)
            var edited = try await db.fetchTracks(ids: songs.map(\.id), includeBlobs: true)
            XCTAssertEqual(edited.count, songs.count)
            for index in edited.indices { edited[index].title += " (\(start))" }
            try await db.upsertTracks(edited)
            let isWhole = try await db.checkIntegrity(full: true)
            XCTAssertTrue(isWhole, "start \(start)")
            await db.close()
        }
        db = try LibraryDatabase(url: url)
        try await db.deleteTracks(ids: songs.map(\.id))
        let left = try await db.fetchTrackCount()
        XCTAssertEqual(left, 0)
        await db.close()
    }
}

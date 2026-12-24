import Foundation
import SonoKeepTestSupport
import SQLite3
import XCTest
@testable import SonoKeepCore

/// The app can be killed at any moment of an upgrade. SQLite then loses what was not committed yet, so its log, cut off
/// after each commit in turn, gives every state a kill can leave behind.
final class KilledUpgradeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepKilled-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testANewLibraryIsCompleteHoweverItsFirstStartEnded() async throws {
        let url = folder.appendingPathComponent("new.sqlite")
        try await checkEveryKill(of: url) { try LibraryDatabase(url: url) }
    }

    func testAnUpgradeKilledAtAnyMomentLosesNothing() async throws {
        let url = folder.appendingPathComponent("old.sqlite")
        try makeOldLibrary(at: url)
        try await checkEveryKill(of: url) { try LibraryDatabase(url: url) }
        let upgraded = try LibraryDatabase(url: url)
        let songs = try await upgraded.fetchAllTracks()
        XCTAssertEqual(songs.count, 40)
        XCTAssertEqual(songs.reduce(0) { $0 + $1.playCount }, (0..<40).reduce(0, +))
        XCTAssertEqual(songs.reduce(0) { $0 + $1.rating }, (0..<40).reduce(0) { $0 + $1 % 6 * 20 })
        await upgraded.close()
    }

    // MARK: -

    private func checkEveryKill(of url: URL, _ open: () throws -> LibraryDatabase) async throws {
        let database = try open()
        let whole = folder.appendingPathComponent("whole.sqlite")
        try copy(url, to: whole, log: nil)
        // Opening a copy moves its log into it, so the copies are made from bytes that nobody opens.
        let start = folder.appendingPathComponent("start.sqlite")
        try FileManager.default.copyItem(at: url, to: start)
        let log = try Data(contentsOf: URL(fileURLWithPath: url.path + "-wal"))
        await database.close()
        let expected = try contents(of: whole)
        XCTAssertGreaterThan(expected.count, 20)

        let ends = commitEnds(in: log)
        XCTAssertGreaterThan(ends.count, 2)
        for (number, end) in ([0] + ends).enumerated() {
            let killed = folder.appendingPathComponent("killed-\(number).sqlite")
            try copy(start, to: killed, log: log.prefix(end))
            let again = try LibraryDatabase(url: killed)
            await again.close()
            let found = try contents(of: killed)
            for table in Set(expected.keys).union(found.keys).sorted() where expected[table] != found[table] {
                XCTFail("killed after commit \(number) of \(ends.count): \(table) has \(found[table]?.count ?? -1) rows instead of \(expected[table]?.count ?? -1)")
            }
        }
    }

    /// The database file with its log, or with another one.
    private func copy(_ source: URL, to target: URL, log: Data?) throws {
        try FileManager.default.copyItem(at: source, to: target)
        let bytes = try log ?? Data(contentsOf: URL(fileURLWithPath: source.path + "-wal"))
        try bytes.write(to: URL(fileURLWithPath: target.path + "-wal"))
    }

    /// Where the log ends after each commit: a frame that names the size of the database closes one.
    private func commitEnds(in log: Data) -> [Int] {
        func number(_ at: Int) -> Int { log[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        guard log.count > 32 else { return [] }
        let frame = 24 + number(8)
        return stride(from: 32, through: log.count - frame, by: frame).filter { number($0 + 4) != 0 }.map { $0 + frame }
    }

    /// Every row of every table as text, without the times at which something was upgraded.
    private func contents(of url: URL) throws -> [String: [String]] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let handle else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_close_v2(handle) }
        func rows(_ sql: String) -> [String] {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return ["\(sql): \(String(cString: sqlite3_errmsg(handle)))"] }
            defer { sqlite3_finalize(statement) }
            var rows: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                rows.append((0..<sqlite3_column_count(statement)).map { column in
                    let name = String(cString: sqlite3_column_name(statement, column))
                    guard name != "applied_at", let text = sqlite3_column_text(statement, column) else { return "" }
                    // The order of the keys in a stored JSON text is not fixed.
                    return name.hasSuffix("json") ? String(String(cString: text).sorted()) : String(cString: text)
                }.joined(separator: "|"))
            }
            return rows.sorted()
        }
        var contents: [String: [String]] = [:]
        // The search index keeps its words in tables of its own, whose layout depends on the order of the work.
        for table in rows("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE '%fts%' AND name NOT LIKE 'sqlite_%'") {
            contents[table] = rows("SELECT * FROM \"\(table)\"")
        }
        contents["search"] = rows("SELECT rowid FROM tracks_fts WHERE tracks_fts MATCH 'song'")
        contents["search in lyrics"] = rows("SELECT rowid FROM tracks_lyrics_fts WHERE tracks_lyrics_fts MATCH 'words'")
        contents["indexes and triggers"] = rows("SELECT name FROM sqlite_master WHERE type IN ('index', 'trigger')")
        contents["check"] = rows("PRAGMA quick_check")
        // A start that was cut short may have noted an earlier version too.
        contents["schema_version"] = rows("SELECT MAX(version) FROM schema_version")
        return contents
    }

    /// A library as the version people have made it: forty songs with ratings, plays and lyrics, and a playlist.
    private func makeOldLibrary(at url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close_v2(handle) }
        func id(_ number: Int) -> String { "00000000-0000-4000-8000-" + String(format: "%012d", number) }
        var sql = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
        INSERT INTO schema_version VALUES (4, 1700000000);
        \(OldDatabases.v4TracksTableDDL)
        \(OldDatabases.v4TagHistoryTablesDDL)
        CREATE TABLE manual_playlists (id TEXT PRIMARY KEY, name TEXT NOT NULL, folder_id TEXT, date_created REAL NOT NULL,
            date_modified REAL NOT NULL, description TEXT NOT NULL DEFAULT '');
        CREATE TABLE manual_playlist_tracks (playlist_id TEXT NOT NULL, position INTEGER NOT NULL, track_id TEXT NOT NULL,
            PRIMARY KEY (playlist_id, position));
        CREATE TABLE saved_layouts (id TEXT PRIMARY KEY, name TEXT NOT NULL, layout_json TEXT NOT NULL, is_built_in INTEGER NOT NULL DEFAULT 0);
        INSERT INTO manual_playlists VALUES ('\(id(900))', 'Mine', NULL, 1700000000, 1700000000, '');

        """
        for n in 0..<40 {
            let artist = n % 5 == 0 ? "Someone feat. Another" : "Someone"
            sql += """
            INSERT INTO tracks (id, file_path, date_added, date_modified, format, tag_types_json, codec_name, sample_rate, title, artists_json,
                album, album_artists_json, genres_json, composers_json, conductors_json, performers_json, moods_json, styles_json,
                custom_fields_json, rating, play_count, last_played, artist_display, album_artist_display, genre_display, composer_display,
                effective_sort_title, effective_sort_album, effective_sort_artist, effective_sort_album_artist, effective_sort_composer, lyrics_plain)
            VALUES ('\(id(n))', '/Music/\(n).flac', 1700000000, 1700000000, 'flac', '[]', 'FLAC', \(n % 4 == 0 ? 96_000 : 44_100), 'Song \(n)',
                '["\(artist)"]', 'Album \(n / 10)', '[]', '[]', '[]', '[]', '[]', '[]', '[]', '{}', \(n % 6 * 20), \(n), 1700000000,
                '\(artist)', '\(artist)', '', '', 'Song \(n)', 'Album \(n / 10)', '\(artist)', '\(artist)', '', \(n % 3 == 0 ? "'words of it'" : "NULL"));
            INSERT INTO manual_playlist_tracks VALUES ('\(id(900))', \(39 - n), '\(id(n))');

            """
        }
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: String(cString: sqlite3_errmsg(handle)), code: 1)
        }
    }
}

import SQLite3
import XCTest
@testable import SonoKeepCore

/// Every index costs time with each song that is saved or removed, and a missing one lets a click sort the whole library.
/// These tests read SQLite's own plan, so they say the same on every machine.
final class LeanIndexTests: XCTestCase {
    private var folder: URL!
    private var url: URL!
    private let dropped = [
        "idx_tracks_hires_lossless", "idx_tracks_source_totals", "idx_tracks_file_hash", "idx_tracks_genre_display",
        "idx_change_log_seq", "idx_play_events_track_id",
    ]
    private let added = ["idx_tracks_bitrate", "idx_tracks_track_number", "idx_tracks_source_added"]

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LeanIndex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("library.sqlite")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testTheFirstPageOfAnIndexedOrderSortsNoWholeLibrary() async throws {
        let db = try LibraryDatabase(url: url)
        try await db.upsertTracks(songs())
        await db.close()
        for field in ["title", "artist", "album", "albumArtist", "genre", "composer", "work", "year", "duration", "format", "bitrate",
                      "trackNumber", "rating", "playCount", "dateAdded", "lastPlayed", "dynamicRange", "filePath"] {
            for ascending in [true, false] {
                let order = LibraryDatabase.rowOrder(for: TrackSortSpec(field: field, ascending: ascending))
                let plan = try texts("EXPLAIN QUERY PLAN " + LibraryDatabase.pageSQL(for: TrackSortSpec(field: field, ascending: ascending)), column: 3)
                XCTAssertTrue(plan.contains { $0.contains("INDEX idx_tracks_") }, "\(field) \(ascending): \(plan)")
                XCTAssertFalse(plan.contains { $0.contains("B-TREE FOR ORDER BY") }, "\(field) \(ascending): \(plan)")
                if order.source == .index { XCTAssertFalse(plan.contains { $0.contains("B-TREE") }, "\(field) \(ascending): \(plan)") }
            }
        }
    }

    /// A click far down in the scroll bar read and sorted all songs above the page: a quarter of a second with 200,000 songs.
    func testAPageFarDownSortsOnlyTheAlbumsItShows() async throws {
        let db = try LibraryDatabase(url: url)
        try await db.upsertTracks(songs())
        await db.close()
        for (field, ascending) in [("album", true), ("albumArtist", true), ("album", false), ("albumArtist", false)] {
            let sql = try XCTUnwrap(LibraryDatabase.farPageSQL(for: TrackSortSpec(field: field, ascending: ascending)))
            for statement in [sql.rowAtLine, sql.itsGroup] {
                let plan = try texts("EXPLAIN QUERY PLAN " + statement, column: 3)
                XCTAssertTrue(plan.contains { $0.contains("COVERING INDEX idx_tracks_sort_album") }, "\(field) \(ascending): \(plan)")
                XCTAssertFalse(plan.contains { $0.contains("B-TREE") }, "\(field) \(ascending): \(plan)")
            }
            let plan = try texts("EXPLAIN QUERY PLAN " + sql.page, column: 3)
            XCTAssertTrue(plan.contains { $0.contains("SEARCH t USING") }, "\(field) \(ascending): \(plan)")
            XCTAssertFalse(plan.contains { $0.contains("B-TREE FOR ORDER BY") }, "\(field) \(ascending): \(plan)")
        }
    }

    func testPagesFarDownAreTheSameAsTheWholeList() async throws {
        let db = try LibraryDatabase(url: url)
        let names = ["", "Groß", "Gross", "Große", "Café", "Cafe\u{301}", "ärzte", "Ärzte", "Live", "live"]
        try await db.upsertTracks((0..<5_600).map { index in
            Track(
                filePath: "/M/\(index).flac", title: "\(index)", artists: [names.randomElement()!],
                album: index % 7 == 0 ? names.randomElement()! : "Album \(Int.random(in: 0...400))", albumArtists: [names.randomElement()!],
                trackNumber: [nil, 0, 1, 2].randomElement()!, discNumber: [nil, 1, 2].randomElement()!
            )
        })
        let store = VirtualizedTrackStore(database: db, pageSize: 100)
        for field in ["album", "albumArtist", "title", "bitrate"] {
            for ascending in [true, false] {
                let sort = TrackSortSpec(field: field, ascending: ascending)
                let whole = try await db.fetchOrderedTrackIDs(sort: sort)
                for offset in [0, 4_990, 5_000, 5_001, 5_003] + (0..<12).map({ _ in Int.random(in: 5_000..<5_600) }) + [5_599, 5_700] {
                    store.invalidate()
                    let page = try await store.fetchPage(offset: offset, limit: 80, sort: sort)
                    XCTAssertEqual(page.map(\.id), Array(whole.dropFirst(offset).prefix(80)), "\(field) \(ascending) \(offset)")
                }
            }
        }
        await db.close()
    }

    func testAMusicFolderIsReadInTheOrderItsSongsWereAdded() async throws {
        let db = try LibraryDatabase(url: url)
        try await db.upsertTracks(songs())
        await db.close()
        let songs = try texts("EXPLAIN QUERY PLAN SELECT id, title FROM tracks WHERE source_id = 'a';", column: 3)
        XCTAssertTrue(songs.contains { $0.contains("idx_tracks_source_added") }, "\(songs)")
        let totals = try texts("EXPLAIN QUERY PLAN SELECT COUNT(*), SUM(duration_seconds), SUM(file_size) FROM tracks WHERE source_id = 'a';", column: 3)
        XCTAssertTrue(totals.contains { $0.contains("COVERING INDEX idx_tracks_source_added") }, "\(totals)")
    }

    func testBitrateAndTrackKeepTheirOrder() async throws {
        let db = try LibraryDatabase(url: url)
        let songs = songs()
        try await db.upsertTracks(songs)
        for field in ["bitrate", "trackNumber"] {
            for ascending in [true, false] {
                // Songs with the same value stay in the order they were added, in both directions.
                let expected = songs.enumerated().sorted { a, b in
                    let (x, y) = field == "bitrate"
                        ? ([a.element.bitrateKbps], [b.element.bitrateKbps])
                        : ([a.element.discNumber ?? 1, a.element.trackNumber ?? 999_999], [b.element.discNumber ?? 1, b.element.trackNumber ?? 999_999])
                    if x == y { return a.offset < b.offset }
                    return ascending ? x.lexicographicallyPrecedes(y) : y.lexicographicallyPrecedes(x)
                }.map(\.element.id)
                let store = VirtualizedTrackStore(database: db)
                let sort = TrackSortSpec(field: field, ascending: ascending)
                let first = try await store.fetchPage(offset: 0, limit: 100, sort: sort).map(\.id)
                let second = try await store.fetchPage(offset: 100, limit: 100, sort: sort).map(\.id)
                XCTAssertEqual(first + second, Array(expected.prefix(200)), "\(field) \(ascending)")
                let whole = try await db.fetchOrderedTrackIDs(sort: sort)
                XCTAssertEqual(whole, expected, "\(field) \(ascending)")
            }
        }
        await db.close()
    }

    func testAConvertedLibraryGetsTheSameIndexes() async throws {
        let made = try LibraryDatabase(url: url)
        try await made.upsertTracks(songs())
        await made.close()
        let indexes = "SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name;"
        let new = Set(try texts(indexes, column: 0))
        XCTAssertTrue(new.isSuperset(of: added))
        XCTAssertTrue(new.isDisjoint(with: dropped))

        try run("""
        DROP INDEX idx_tracks_bitrate; DROP INDEX idx_tracks_track_number; DROP INDEX idx_tracks_source_added;
        CREATE INDEX idx_tracks_hires_lossless ON tracks(is_hires, is_lossless);
        CREATE INDEX idx_tracks_source_totals ON tracks(source_id, duration_seconds, file_size);
        CREATE INDEX idx_tracks_file_hash ON tracks(file_hash);
        CREATE INDEX idx_tracks_genre_display ON tracks(genre_display);
        CREATE INDEX idx_change_log_seq ON change_log(seq);
        CREATE INDEX idx_play_events_track_id ON play_events(track_id);
        """)
        let opened = try LibraryDatabase(url: url)
        let count = try await opened.fetchTrackCount()
        await opened.close()
        XCTAssertEqual(count, songs().count)
        XCTAssertEqual(Set(try texts(indexes, column: 0)), new)
    }

    func testLyricsAreFoundAsTheLastScanReadThem() async throws {
        let db = try LibraryDatabase(url: url)
        var song = Track(filePath: "/Music/a.flac", format: .flac, lyricsPlain: "lanterns over water", title: "A", artists: ["B"], album: "C")
        _ = try await db.upsertScannedTracks([song])
        func found(_ word: String) throws -> [String] {
            try texts("SELECT track_id FROM tracks_lyrics_fts WHERE tracks_lyrics_fts MATCH '\(word)';", column: 0)
        }
        XCTAssertEqual(try found("lanterns"), [song.id.uuidString])
        song.title = "Another"
        _ = try await db.upsertScannedTracks([song])
        XCTAssertEqual(try found("lanterns"), [song.id.uuidString])
        song.lyricsPlain = "thunder at noon"
        _ = try await db.upsertScannedTracks([song])
        XCTAssertEqual(try found("lanterns"), [])
        XCTAssertEqual(try found("thunder"), [song.id.uuidString])
        song.lyricsPlain = nil
        song.hasLyricsFlag = false
        _ = try await db.upsertScannedTracks([song])
        XCTAssertEqual(try found("thunder"), [])
        await db.close()
    }

    /// Version 1.0 opens a library of this one, but knows nothing of the index of the lyrics. A song it removes leaves its
    /// lyrics there, and the next new song gets the number of that one.
    func testASongRemovedByVersion1LeavesNoLyricsToTheNextOne() async throws {
        for lyrics in [nil, "thunder at noon"] {
            let db = try LibraryDatabase(url: url)
            let old = Track(filePath: "/Music/old.flac", format: .flac, lyricsPlain: "lanterns over water", title: "Old")
            try await db.upsertTracks([old])
            await db.close()
            try run("""
            DELETE FROM tracks_fts WHERE rowid = (SELECT rowid FROM tracks WHERE id = '\(old.id.uuidString)');
            DELETE FROM tracks WHERE id = '\(old.id.uuidString)';
            """)
            let again = try LibraryDatabase(url: url)
            let new = Track(filePath: "/Music/new.flac", format: .flac, lyricsPlain: lyrics, title: "New")
            _ = try await again.upsertScannedTracks([new])
            await again.close()
            let found = try texts("""
            SELECT t.title || ': ' || f.lyrics_text FROM tracks_lyrics_fts f JOIN tracks t ON t.rowid = f.rowid;
            """, column: 0)
            XCTAssertEqual(found, lyrics.map { ["New: \($0)"] } ?? [])
            try run("DELETE FROM tracks; DELETE FROM tracks_fts; DELETE FROM tracks_lyrics_fts;")
        }
    }

    func testArtistsAndOwnFieldsFollowEveryScan() async throws {
        let db = try LibraryDatabase(url: url)
        var song = Track(filePath: "/Music/a.flac", format: .flac, title: "A", artists: ["One", "Two"], album: "C", genres: ["Jazz"])
        func stored() throws -> [String] {
            try texts("SELECT field || '=' || value FROM track_multi_values UNION ALL SELECT key || ':' || value FROM track_custom_fields ORDER BY 1;", column: 0)
        }
        _ = try await db.upsertScannedTracks([song])
        XCTAssertEqual(try stored(), ["artist=One", "artist=Two", "genre=Jazz"])
        song.title = "Another"
        _ = try await db.upsertScannedTracks([song, song])
        XCTAssertEqual(try stored(), ["artist=One", "artist=Two", "genre=Jazz"])
        song.artists = ["two"]
        song.customFields = ["SHELF": ["3"]]
        _ = try await db.upsertScannedTracks([song])
        XCTAssertEqual(try stored(), ["SHELF:3", "artist=two", "genre=Jazz"])
        song.customFields = [:]
        song.moods = ["Calm"]
        _ = try await db.upsertScannedTracks([song])
        XCTAssertEqual(try stored(), ["artist=two", "genre=Jazz", "mood=Calm"])
        await db.close()
    }

    func testTheScanListNamesTheSameUnusualTextAsBefore() async throws {
        let source = LibrarySource(name: "Music", rootPath: "/Music")
        let texts = ["Plain", "Größe", "Öl", "ÃƒÂ¼ber", "Ã¼ber", "a é b è", "夜に駆ける", "éé", "é", "x\u{80}\u{FF}y", "x\u{100}\u{FF}", "Кино", "a\nÃ¤b", ""]
        var songs: [Track] = []
        for (index, text) in texts.enumerated() {
            var title = Track(filePath: "/Music/t\(index)", format: .mp3, title: text, artists: ["Someone"], album: "Album")
            var artist = Track(filePath: "/Music/r\(index)", format: .mp3, title: "Title", artists: ["Someone", text], album: "Album")
            var album = Track(filePath: "/Music/l\(index)", format: .mp3, title: "Title", artists: ["Someone"], album: text)
            title.sourceID = source.id; artist.sourceID = source.id; album.sourceID = source.id
            songs += [title, artist, album]
        }
        let db = try LibraryDatabase(url: url)
        try await db.upsertSource(source)
        try await db.upsertTracks(songs)
        let manifest = try await db.fetchScanManifest(sourceID: source.id)
        await db.close()
        let latin = "[' || char(128) || '-' || char(255) || ']"
        let before = Set(try self.texts("SELECT file_path FROM tracks WHERE (title || ' ' || artists_json || ' ' || album) GLOB '*\(latin)\(latin)*';", column: 0))
        XCTAssertGreaterThan(before.count, 10)
        XCTAssertEqual(manifest.count, songs.count)
        for song in songs {
            let text = manifest[song.filePath]?.first?.unusualText ?? []
            XCTAssertEqual(!text.isEmpty, before.contains(song.filePath), song.filePath)
            if !text.isEmpty { XCTAssertEqual(text, "\(song.title)\n\(song.album)".components(separatedBy: "\n") + song.artists) }
        }
    }

    /// Plain paths skip the way through `URL`, which looks at the disk for each. It must give the same.
    func testPlainPathsAreSpelledAsTheSystemSpellsThem() {
        var random = SystemRandomNumberGenerator()
        let parts = ["Music", "a b", "R.E.M.", "50%", "%41", "x;y", "#1", "~me", "What?", "tmp", "private", "var", "Volumes", "..", ".", ".x", "", "é", "e\u{301}", "[1]", "a:b"]
        for _ in 0..<5_000 {
            let path = "/" + (0..<Int.random(in: 1...5, using: &random)).map { _ in parts.randomElement(using: &random)! }.joined(separator: "/")
            var expected = URL(fileURLWithPath: path).standardizedFileURL.path.precomposedStringWithCanonicalMapping
            for folder in ["/var", "/tmp", "/etc"] where expected.hasPrefix("/private\(folder)/") { expected.removeFirst("/private".count) }
            XCTAssertEqual(CanonicalPath.spelling(path), expected, path)
        }
    }

    // MARK: - Helpers

    private let made = (0..<600).map { index in
        Track(
            id: UUID(), filePath: "/Music/\(index * 7 % 600).flac", format: index % 3 == 0 ? .mp3 : .flac,
            bitrateKbps: [320, 900, 128, 1_411][index * 5 % 4], title: "Song \(index * 11 % 600)", artists: ["Artist \(index % 13)"],
            album: "Album \(index / 12)", trackNumber: index % 9 == 0 ? nil : index * 5 % 12 + 1, discNumber: index % 5 == 0 ? nil : index % 3 + 1
        )
    }
    private func songs() -> [Track] { made }

    private func open() throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw CocoaError(.fileReadUnknown) }
        try LibraryDatabase.registerMacLocalizedCollation(on: handle)
        return handle
    }

    private func run(_ sql: String) throws {
        let handle = try open()
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
    }

    private func texts(_ sql: String, column: Int32) throws -> [String] {
        let handle = try open()
        defer { sqlite3_close(handle) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            XCTFail(String(cString: sqlite3_errmsg(handle)))
            return []
        }
        defer { sqlite3_finalize(stmt) }
        var found: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW { found.append(sqlite3_column_text(stmt, column).map { String(cString: $0) } ?? "") }
        return found
    }

    /// After 500 songs or more the search index is tidied. The disk was full by then: the save was called failed, and the
    /// files of a move went back although the library had their new places.
    func testSavedSongsAreNotCalledFailedWhenTheIndexCannotBeTidied() async throws {
        let database = try LibraryDatabase.inMemory()
        try await database.refuseToTidyTheIndexForTesting()
        let songs = (0..<500).map { Track(filePath: "/Music/\($0).flac", format: .flac, title: "Song \($0)") }
        try await database.upsertTracks(songs)
        let saved = try await database.fetchTrackCount()
        XCTAssertEqual(saved, 500)
    }

    /// "Optimize" had done its work, and the app said that it failed because the statistics found no room on the disk.
    func testANewSearchIndexIsNotCalledFailedWithoutStatistics() async throws {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertTracks([Track(filePath: "/Music/1.flac", format: .flac, title: "Song")])
        try await database.refuseStatisticsForTesting()
        try await database.rebuildFTSIndex()
        let found = try await database.searchTracks(query: "song").count
        XCTAssertEqual(found, 1)
    }
}

private extension LibraryDatabase {
    func refuseStatisticsForTesting() throws {
        sqlite3_set_authorizer(try requireHandle(), { _, action, _, _, _, _ in action == SQLITE_ANALYZE ? SQLITE_DENY : SQLITE_OK }, nil)
    }

    /// Writing to the search index fails outside a transaction.
    func refuseToTidyTheIndexForTesting() throws {
        let handle = try requireHandle()
        sqlite3_set_authorizer(handle, { place, action, table, _, _, _ in
            guard action == SQLITE_INSERT, let place, let table, String(cString: table) == "tracks_fts" else { return SQLITE_OK }
            return sqlite3_get_autocommit(OpaquePointer(place)) == 0 ? SQLITE_OK : SQLITE_DENY
        }, UnsafeMutableRawPointer(handle))
    }
}

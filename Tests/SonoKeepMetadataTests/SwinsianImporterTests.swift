import XCTest
import SQLite3
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class SwinsianImporterTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSwinsianImporterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            // Ensure any chmod 0444 test DB files can be cleaned up cleanly.
            if let entries = try? FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) {
                for entry in entries {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: entry.path)
                }
            }
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
    }

    private func createSQLiteDatabase(named name: String, sql: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil), SQLITE_OK)
        let handle = try XCTUnwrap(db)
        defer { sqlite3_close(handle) }

        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "sqlite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            XCTFail("Failed to seed synthetic Swinsian DB: \(message)")
        }
        return url
    }

    func testImportRatingsScalePlaySkipLovedMetadataAndTimestamps() throws {
        let sourceID = UUID()
        let dbURL = try createSQLiteDatabase(named: "Library.sqlite", sql: """
            CREATE TABLE track (
                track_id INTEGER PRIMARY KEY,
                path TEXT NOT NULL,
                title TEXT,
                artist TEXT,
                album TEXT,
                albumartist TEXT,
                genre TEXT,
                composer TEXT,
                grouping TEXT,
                comment TEXT,
                year INTEGER,
                tracknumber INTEGER,
                discnumber INTEGER,
                length REAL,
                bitrate INTEGER,
                samplerate INTEGER,
                bitdepth INTEGER,
                filesize INTEGER,
                bpm INTEGER,
                rating INTEGER,
                playcount INTEGER,
                skipcount INTEGER,
                favorite INTEGER,
                dateadded REAL,
                lastplayed REAL
            );
            INSERT INTO track VALUES (1, '/Music/00.flac', 'Zero Stars', 'Artist A', 'Album 1', 'Artist A', 'Jazz', 'Comp A', 'Grp', 'Note', 1999, 1, 1, 210.5, 1100, 96000, 24, 42000000, 120, 0, 0, 0, 0, 700000000, NULL);
            INSERT INTO track VALUES (2, '/Music/01.flac', 'One Star', 'Artist A', 'Album 1', 'Artist A', 'Jazz', NULL, NULL, NULL, 2001, 2, 1, 180.0, 900, 44100, 16, 20000000, 0, 1, 3, 1, 0, 1700000000, 1700003600);
            INSERT INTO track VALUES (3, '/Music/02.mp3', 'Two Stars', 'Artist B', 'Album 2', NULL, 'Rock', NULL, NULL, NULL, 2002, 3, 1, 195.0, 320, 44100, 16, 7000000, 98, 2, 5, 2, 0, 700000100, 700000500);
            INSERT INTO track VALUES (4, '/Music/03.m4a', 'Three Stars', 'Artist C', 'Album 3', NULL, 'Pop', NULL, NULL, NULL, 2003, 4, 1, 200.0, 256, 44100, 16, 6000000, 110, 3, 12, 0, 1, 700000200, NULL);
            INSERT INTO track VALUES (5, '/Music/04.wav', 'Four Stars', 'Artist D', 'Album 4', NULL, 'Classical', NULL, NULL, NULL, 2004, 5, 2, 300.0, 1411, 44100, 16, 50000000, 80, 4, 25, 4, 1, 700000300, NULL);
            INSERT INTO track VALUES (6, '/Music/05.flac', 'Five Stars', 'Artist E', 'Album 5', 'Artist E', 'Ambient', NULL, NULL, NULL, 2020, 6, 1, 240.0, 1000, 48000, 24, 30000000, 72, 5, 42, 7, 1, 700000400, 1710000000);
            INSERT INTO track VALUES (7, '/Music/06.flac', 'Negative Clamped', 'Artist F', 'Album 6', NULL, NULL, NULL, NULL, NULL, 0, 0, 0, 100.0, 800, 44100, 16, 10000000, NULL, -2, -5, -3, 0, 700000500, NULL);
            """)

        let result = try SwinsianImporter.importLibrary(from: dbURL, sourceID: sourceID)
        XCTAssertEqual(result.tracks.count, 7)

        // Verify 0...5 star rating scale converts cleanly to 0...100
        XCTAssertEqual(result.tracks[0].rating, 0)
        XCTAssertEqual(result.tracks[1].rating, 20)
        XCTAssertEqual(result.tracks[2].rating, 40)
        XCTAssertEqual(result.tracks[3].rating, 60)
        XCTAssertEqual(result.tracks[4].rating, 80)
        XCTAssertEqual(result.tracks[5].rating, 100)
        XCTAssertEqual(result.tracks[6].rating, 0)

        // Verify play/skip/loved and clamping of negative counts
        XCTAssertEqual(result.tracks[5].playCount, 42)
        XCTAssertEqual(result.tracks[5].skipCount, 7)
        XCTAssertTrue(result.tracks[5].isLoved)
        XCTAssertEqual(result.tracks[0].isLoved, false)
        XCTAssertEqual(result.tracks[6].playCount, 0)
        XCTAssertEqual(result.tracks[6].skipCount, 0)

        // Verify metadata and hi-res detection
        XCTAssertEqual(result.tracks[0].sourceID, sourceID)
        XCTAssertEqual(result.tracks[0].title, "Zero Stars")
        XCTAssertEqual(result.tracks[0].artists, ["Artist A"])
        XCTAssertEqual(result.tracks[0].composers, ["Comp A"])
        XCTAssertEqual(result.tracks[0].grouping, "Grp")
        XCTAssertEqual(result.tracks[0].comment, "Note")
        XCTAssertEqual(result.tracks[0].year, 1999)
        XCTAssertEqual(result.tracks[0].bpm, 120)
        XCTAssertTrue(result.tracks[0].isLossless)
        XCTAssertTrue(result.tracks[0].isHiRes)

        // Verify CoreData reference-date vs Unix-epoch timestamp decoding
        XCTAssertEqual(result.tracks[0].dateAdded.timeIntervalSinceReferenceDate, 700_000_000, accuracy: 0.001)
        XCTAssertEqual(result.tracks[1].dateAdded.timeIntervalSince1970, 1_700_000_000, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(result.tracks[1].lastPlayed).timeIntervalSince1970, 1_700_003_600, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(result.tracks[2].lastPlayed).timeIntervalSinceReferenceDate, 700_000_500, accuracy: 0.001)
    }

    func testImportPathRemappingAndPlaylistsPreservesOrderAndFiltersSmartAndFolders() throws {
        let dbURL = try createSQLiteDatabase(named: "Playlists.sqlite", sql: """
            CREATE TABLE track (
                track_id INTEGER PRIMARY KEY,
                path TEXT NOT NULL,
                title TEXT,
                artist TEXT,
                album TEXT
            );
            CREATE TABLE playlist (
                playlist_id INTEGER PRIMARY KEY,
                name TEXT,
                folder INTEGER DEFAULT 0,
                smart INTEGER DEFAULT 0
            );
            CREATE TABLE playlisttrack (
                playlist_id INTEGER NOT NULL,
                track_id INTEGER NOT NULL,
                tindex INTEGER NOT NULL
            );
            INSERT INTO track VALUES (10, '/Volumes/OldNAS/Jazz/01-Blue.flac', 'Blue', 'Miles', 'Kind');
            INSERT INTO track VALUES (20, '/Volumes/OldNAS/Jazz/02-Green.flac', 'Green', 'Miles', 'Kind');
            INSERT INTO track VALUES (30, '/Volumes/Other/03-Solo.mp3', 'Solo', 'Bill', 'Alone');

            INSERT INTO playlist VALUES (1, 'Late Night', 0, 0);
            INSERT INTO playlist VALUES (2, 'Jazz Folder', 1, 0);
            INSERT INTO playlist VALUES (3, 'Top Rated Smart', 0, 1);
            INSERT INTO playlist VALUES (4, '   ', 0, 0);
            INSERT INTO playlist VALUES (5, 'Empty List', 0, 0);

            -- Intentionally insert out of tindex order plus a dangling track_id (999)
            INSERT INTO playlisttrack VALUES (1, 20, 2);
            INSERT INTO playlisttrack VALUES (1, 999, 1);
            INSERT INTO playlisttrack VALUES (1, 10, 0);
            INSERT INTO playlisttrack VALUES (1, 30, 3);
            """)

        let result = try SwinsianImporter.importLibrary(
            from: dbURL,
            pathRemappings: [(from: "/Volumes/OldNAS", to: "/Volumes/NewSSD")]
        )

        XCTAssertEqual(result.tracks.count, 3)
        XCTAssertEqual(result.tracks[0].filePath, "/Volumes/NewSSD/Jazz/01-Blue.flac")
        XCTAssertEqual(result.tracks[1].filePath, "/Volumes/NewSSD/Jazz/02-Green.flac")
        XCTAssertEqual(result.tracks[2].filePath, "/Volumes/Other/03-Solo.mp3")

        // Only regular non-empty-named manual playlists should be imported (folders & smart playlists skipped)
        XCTAssertEqual(result.manualPlaylists.map(\.name), ["Late Night", "Empty List"])
        let lateNight = try XCTUnwrap(result.manualPlaylists.first { $0.name == "Late Night" })
        XCTAssertEqual(
            lateNight.trackIDs,
            [result.tracks[0].id, result.tracks[1].id, result.tracks[2].id],
            "Playlist tracks must be ordered by tindex with dangling track IDs omitted"
        )
        let emptyList = try XCTUnwrap(result.manualPlaylists.first { $0.name == "Empty List" })
        XCTAssertTrue(emptyList.trackIDs.isEmpty)
    }

    func testImportCorruptOrInvalidDatabaseFailsCleanly() throws {
        // 1. Missing file
        let missingURL = tempDir.appendingPathComponent("NonExistent.sqlite")
        XCTAssertThrowsError(try SwinsianImporter.importLibrary(from: missingURL))

        // 2. Corrupt non-SQLite bytes
        let corruptURL = tempDir.appendingPathComponent("Corrupt.sqlite")
        try Data("not a valid sqlite database at all!".utf8).write(to: corruptURL)
        XCTAssertThrowsError(try SwinsianImporter.importLibrary(from: corruptURL))

        // 3. Valid SQLite DB missing track table
        let noTrackTableURL = try createSQLiteDatabase(
            named: "NoTracks.sqlite",
            sql: "CREATE TABLE unrelated (id INTEGER PRIMARY KEY, label TEXT);"
        )
        XCTAssertThrowsError(try SwinsianImporter.importLibrary(from: noTrackTableURL))

        // 4. Valid SQLite DB with track table missing path column
        let noPathColURL = try createSQLiteDatabase(
            named: "NoPathCol.sqlite",
            sql: "CREATE TABLE track (track_id INTEGER PRIMARY KEY, title TEXT);"
        )
        XCTAssertThrowsError(try SwinsianImporter.importLibrary(from: noPathColURL))
    }

    func testImportNeverModifiesSourceSQLiteBytesOrModificationTime() throws {
        let dbURL = try createSQLiteDatabase(named: "ReadOnlySource.sqlite", sql: """
            CREATE TABLE track (
                track_id INTEGER PRIMARY KEY,
                path TEXT NOT NULL,
                title TEXT,
                rating INTEGER,
                playcount INTEGER
            );
            INSERT INTO track VALUES (1, '/Music/Preserve.flac', 'Preserve Me', 5, 11);
            """)

        let fixedDate = Date(timeIntervalSince1970: 1_650_000_000)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: dbURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dbURL.path)

        let bytesBefore = try Data(contentsOf: dbURL)
        let mtimeBefore = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: dbURL.path)[.modificationDate] as? Date
        )

        let result = try SwinsianImporter.importLibrary(from: dbURL)
        XCTAssertEqual(result.tracks.count, 1)
        XCTAssertEqual(result.tracks[0].title, "Preserve Me")
        XCTAssertEqual(result.tracks[0].rating, 100)
        XCTAssertEqual(result.tracks[0].playCount, 11)

        let bytesAfter = try Data(contentsOf: dbURL)
        let mtimeAfter = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: dbURL.path)[.modificationDate] as? Date
        )
        XCTAssertEqual(bytesAfter, bytesBefore, "Source Swinsian SQLite bytes must never be altered")
        XCTAssertEqual(mtimeAfter, mtimeBefore, "Source Swinsian SQLite modification time must never change")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbURL.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbURL.path + "-shm"))
    }
}

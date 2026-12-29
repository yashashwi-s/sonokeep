import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore

/// Songs taken out of the library have to come back as if they had never been away.
final class TrackRemovalUndoTests: XCTestCase {

    private func song(_ n: Int) -> Track {
        var track = Track(filePath: "/Music/removal/\(n).flac", format: .flac, title: "Song \(n)", artists: ["Zoë \(n % 2)", "Guest"], album: "Album \(n % 3)", trackNumber: n)
        track.genres = ["Folk", "Été"]
        track.rating = 20 * (n % 6)
        track.playCount = n * 7
        track.isLoved = n % 2 == 0
        track.lyricsPlain = "words of number \(n)"
        track.customFields = ["MOOD KEY": ["calm \(n)", "bright"]]
        track.fileSize = Int64(1_000 * n)
        track.durationSeconds = 100.5 + Double(n)
        track.waveformPeaks = [0.1, 0.5, Float(n) / 100]
        return track
    }

    private func library(songs: Int, at url: URL? = nil) async throws -> (LibraryDatabase, [Track]) {
        let db = try url.map { try LibraryDatabase(url: $0) } ?? LibraryDatabase(inMemory: true)
        let tracks = (1...songs).map(song)
        try await db.upsertTracks(tracks)
        return (db, tracks)
    }

    func testRestoredSongsAreExactlyTheRowsThatLeft() async throws {
        let (db, tracks) = try await library(songs: 9)
        let ids = tracks.map(\.id)
        let source = LibrarySource(name: "Folder", rootPath: "/Music/removal")
        try await db.upsertSource(source)
        var fromFolder = tracks[4]
        fromFolder.sourceID = source.id
        try await db.upsertTracks([fromFolder])
        let mix = ManualPlaylist(name: "Mix", trackIDs: [ids[4], ids[0], ids[4], ids[8], ids[2]])
        let other = ManualPlaylist(name: "Other", trackIDs: [ids[0], ids[1]])
        try await db.upsertManualPlaylist(mix)
        try await db.upsertManualPlaylist(other)
        try await db.recordPlay(trackID: ids[4], playedAt: Date(timeIntervalSince1970: 1_700_000_000))

        let before = try await db.everythingAboutSongs()
        for round in 1...3 {
            let removed = try await db.removeTracksKeepingRecord(ids: [ids[4], ids[8], ids[3]])
            let record = try XCTUnwrap(removed)
            XCTAssertEqual(Set(record.trackIDs), [ids[4], ids[8], ids[3]])
            let gone = try await db.fetchTrack(id: ids[4])
            XCTAssertNil(gone)
            let count = try await db.fetchLibraryStats().totalTracks
            XCTAssertEqual(count, 6)
            let without = try await db.fetchManualPlaylist(id: mix.id)
            XCTAssertEqual(without?.trackIDs, [ids[0], ids[2]])

            let rescanned = try await db.restoreRemovedTracks(record)
            XCTAssertTrue(rescanned.isEmpty)
            let after = try await db.everythingAboutSongs()
            XCTAssertEqual(after.count, before.count)
            for (a, b) in zip(after, before) { XCTAssertEqual(a, b, "round \(round)") }
        }
        let found = try await db.searchTracks(query: "number 5", limit: 10).map(\.id)
        XCTAssertFalse(found.contains(ids[8]))
        let left = try await db.scratchTables()
        XCTAssertEqual(left, [], "Nothing may be left behind once a removal is undone")
    }

    /// The app looks through the folders again between the removal and the undo.
    func testSongsScannedInAgainDoNotBecomeDuplicates() async throws {
        let (db, tracks) = try await library(songs: 4)
        let ids = tracks.map(\.id)
        let mix = ManualPlaylist(name: "Mix", trackIDs: ids)
        try await db.upsertManualPlaylist(mix)
        let removed = try await db.removeTracksKeepingRecord(ids: [ids[1], ids[2]])
        let record = try XCTUnwrap(removed)

        let again = Track(filePath: tracks[1].filePath, format: .flac, title: "Song 2", artists: ["Zoë 0"])
        try await db.upsertTracks([again])
        var changed = try await db.fetchManualPlaylist(id: mix.id)
        changed?.trackIDs.append(again.id)
        try await db.upsertManualPlaylist(try XCTUnwrap(changed))

        let rescanned = try await db.restoreRemovedTracks(record)
        XCTAssertEqual(rescanned, [again.id: ids[1]])
        let all = try await db.fetchAllTracks()
        XCTAssertEqual(Set(all.map(\.id)), Set(ids))
        XCTAssertEqual(all.first { $0.id == ids[1] }?.rating, tracks[1].rating)
        let playlist = try await db.fetchManualPlaylist(id: mix.id)
        XCTAssertEqual(playlist?.trackIDs, ids + [ids[1]])
        let total = try await db.fetchLibraryStats().totalTracks
        XCTAssertEqual(total, 4)
    }

    /// A file rescanned with different letter case or NFC/NFD normalization between removal and undo must still deduplicate.
    func testRescannedTwinWithDifferentCaseOrUnicodeSpellingDoesNotBecomeDuplicate() async throws {
        let db = try LibraryDatabase.inMemory()
        let nfdTrack = Track(filePath: "/Volumes/Cafe\u{0301}/U\u{00FC}ber/01 Song.flac", format: .flac, title: "Café", rating: 80)
        let caseTrack = Track(filePath: "/Volumes/Music/Album/02 Track.flac", format: .flac, title: "Case", rating: 100)
        let preExistingOther = Track(filePath: "/Volumes/Music/Album/02 TRACK.flac", format: .flac, title: "PreExisting")
        let hangulTrack = Track(
            filePath: "/Volumes/" + "음".precomposedStringWithCanonicalMapping + "악".decomposedStringWithCanonicalMapping + "/03.flac",
            format: .flac, title: "Hangul", rating: 60
        )
        try await db.upsertTracks([nfdTrack, caseTrack, preExistingOther, hangulTrack])

        let removed = try await db.removeTracksKeepingRecord(ids: [nfdTrack.id, caseTrack.id, hangulTrack.id])
        let record = try XCTUnwrap(removed)

        // Rescan brings back NFC spelling for nfdTrack, different case for caseTrack, and all-NFD for hangulTrack.
        let rescannedNFD = Track(filePath: "/Volumes/Caf\u{00E9}/U\u{00FC}ber/01 Song.flac", format: .flac, title: "Café")
        let rescannedCase = Track(filePath: "/Volumes/Music/Album/02 track.FLAC", format: .flac, title: "Case")
        let rescannedHangul = Track(
            filePath: "/Volumes/" + "음악".decomposedStringWithCanonicalMapping + "/03.flac",
            format: .flac, title: "Hangul"
        )
        try await db.upsertTracks([rescannedNFD, rescannedCase, rescannedHangul])

        let rescanned = try await db.restoreRemovedTracks(record)
        XCTAssertEqual(rescanned, [
            rescannedNFD.id: nfdTrack.id,
            rescannedCase.id: caseTrack.id,
            rescannedHangul.id: hangulTrack.id
        ])
        let all = try await db.fetchAllTracks()
        // Pre-existing row stays untouched; all 3 rescanned twins are replaced by original restored rows.
        XCTAssertEqual(Set(all.map(\.id)), [nfdTrack.id, caseTrack.id, preExistingOther.id, hangulTrack.id])
        XCTAssertEqual(all.first { $0.id == nfdTrack.id }?.rating, 80)
        XCTAssertEqual(all.first { $0.id == caseTrack.id }?.rating, 100)
        XCTAssertEqual(all.first { $0.id == hangulTrack.id }?.rating, 60)
        // Restored tracks adopt the current on-disk spelling from the rescanned twin so case-sensitive volumes and FTS stay in sync.
        XCTAssertTrue(
            all.first { $0.id == nfdTrack.id }?.filePath.utf8.elementsEqual(rescannedNFD.filePath.utf8) == true,
            "Expected restored track to adopt rescanned NFC path bytes"
        )
        XCTAssertTrue(
            all.first { $0.id == caseTrack.id }?.filePath.utf8.elementsEqual(rescannedCase.filePath.utf8) == true,
            "Expected restored track to adopt rescanned case path bytes"
        )
        XCTAssertTrue(
            all.first { $0.id == hangulTrack.id }?.filePath.utf8.elementsEqual(rescannedHangul.filePath.utf8) == true,
            "Expected restored track to adopt rescanned Hangul NFD path bytes"
        )
    }

    /// Directory rename changing only NFC/NFD or compatibility spelling (or `/private` prefix) must also update removed tracks waiting for undo.
    func testDirectoryRenameUpdatesRemovedTracksAcrossUnicodeSpellingsAndPrivatePrefix() async throws {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Music", rootPath: "/var/music/Caf\u{00E9}")
        try await db.upsertSource(source)

        let nfdTrack = Track(
            sourceID: source.id,
            filePath: "/var/music/Caf\u{00E9}/Cafe\u{0301}/01.flac",
            relativePath: "Cafe\u{0301}/01.flac",
            format: .flac,
            title: "NFD"
        )
        let compatTrack = Track(
            sourceID: source.id,
            filePath: "/var/music/Caf\u{00E9}/\u{FA19}/02.flac",
            relativePath: "\u{FA19}/02.flac",
            format: .flac,
            title: "Compat"
        )
        try await db.upsertTracks([nfdTrack, compatTrack])

        let removed = try await db.removeTracksKeepingRecord(ids: [nfdTrack.id, compatTrack.id])
        let record = try XCTUnwrap(removed)

        // Rename NFD -> NFC via /private/var prefix, and compat U+FA19 -> canonical U+795E.
        try await db.updateTrackPathsForDirectoryRename(
            sourceID: source.id,
            oldPrefix: "/private/var/music/Caf\u{00E9}/Cafe\u{0301}",
            newPrefix: "/private/var/music/Caf\u{00E9}/Caf\u{00E9}"
        )
        try await db.updateTrackPathsForDirectoryRename(
            sourceID: source.id,
            oldPrefix: "/var/music/Caf\u{00E9}/\u{FA19}",
            newPrefix: "/var/music/Caf\u{00E9}/\u{795E}"
        )

        try await db.restoreRemovedTracks(record)

        let restoredNFD = try await db.fetchTrack(id: nfdTrack.id)
        let restoredCompat = try await db.fetchTrack(id: compatTrack.id)
        XCTAssertTrue(
            restoredNFD?.filePath.utf8.elementsEqual("/private/var/music/Caf\u{00E9}/Caf\u{00E9}/01.flac".utf8) == true,
            "Expected NFC UTF-8 bytes after rename, got \(String(describing: restoredNFD?.filePath))"
        )
        XCTAssertTrue(
            restoredNFD?.relativePath?.utf8.elementsEqual("Caf\u{00E9}/01.flac".utf8) == true,
            "Expected NFC relativePath UTF-8 bytes after /private rename, got \(String(describing: restoredNFD?.relativePath))"
        )
        XCTAssertTrue(
            restoredCompat?.filePath.utf8.elementsEqual("/var/music/Caf\u{00E9}/\u{795E}/02.flac".utf8) == true,
            "Expected canonical U+795E UTF-8 bytes after rename, got \(String(describing: restoredCompat?.filePath))"
        )
        XCTAssertTrue(
            restoredCompat?.relativePath?.utf8.elementsEqual("\u{795E}/02.flac".utf8) == true,
            "Expected canonical U+795E relativePath UTF-8 bytes after rename, got \(String(describing: restoredCompat?.relativePath))"
        )
    }

    /// SQLite gives the number of the last row that was deleted to the next new one.
    func testNewSongsInTheOldPlaceStayWhereTheyAre() async throws {
        let (db, tracks) = try await library(songs: 5)
        let removed = try await db.removeTracksKeepingRecord(ids: [tracks[1].id, tracks[4].id])
        let record = try XCTUnwrap(removed)
        let new = song(6)
        try await db.upsertTracks([new])
        try await db.restoreRemovedTracks(record)
        let all = try await db.fetchAllTracks()
        XCTAssertEqual(Set(all.map(\.id)), Set(tracks.map(\.id) + [new.id]))
        for track in tracks + [new] {
            let words = "words of number \(track.trackNumber ?? 0)"
            let match = try await db.searchRowsMatchTheirSongs(id: track.id, lyrics: words)
            XCTAssertTrue(match, track.title)
        }
    }

    func testPlaylistsKeepWhatWasChangedMeanwhile() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), x = UUID()
        func back(_ before: [UUID], _ current: [UUID]) -> [UUID] {
            LibraryDatabase.puttingBack([b, d], from: before, into: current)
        }
        XCTAssertEqual(back([a, b, c, d], [a, c]), [a, b, c, d])
        XCTAssertEqual(back([b, a, b, c], [a, c]), [b, a, b, c])
        XCTAssertEqual(back([a, b, c, d], [a, x, c]), [a, b, x, c, d], "Added since")
        XCTAssertEqual(back([a, b, c, d], [c, a]), [c, d, a, b], "Moved since")
        XCTAssertEqual(back([a, b, c, d], [a]), [a, b, d], "Taken out since")
        XCTAssertEqual(back([b, d], []), [b, d])
    }

    func testDiscardedAndEmptyRemovalsLeaveNothingBehind() async throws {
        let (db, tracks) = try await library(songs: 3)
        let nothing = try await db.removeTracksKeepingRecord(ids: [UUID()])
        XCTAssertNil(nothing)
        let removed = try await db.removeTracksKeepingRecord(ids: [tracks[0].id])
        try await db.discardRemovedTracks(try XCTUnwrap(removed))
        let left = try await db.scratchTables()
        XCTAssertEqual(left, [])
        let total = try await db.fetchLibraryStats().totalTracks
        XCTAssertEqual(total, 2)
    }

    func testClosingTheLibraryDeletesTheScratchFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("removal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func scratchFiles() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
                .filter { $0.hasPrefix("sonokeep-removed-\(getpid())-") })
        }
        let earlier = try scratchFiles()
        let url = folder.appendingPathComponent("library.sqlite")
        let (db, tracks) = try await library(songs: 4, at: url)
        let removed = try await db.removeTracksKeepingRecord(ids: [tracks[0].id])
        XCTAssertNotNil(removed)
        XCTAssertEqual(try scratchFiles().subtracting(earlier).count, 1)
        await db.close()
        XCTAssertEqual(try scratchFiles().subtracting(earlier), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}

private extension LibraryDatabase {
    /// Every value the library keeps about its songs, row by row and in order.
    func everythingAboutSongs() throws -> [String] {
        try [
            "SELECT rowid, * FROM tracks ORDER BY rowid;",
            "SELECT rowid, * FROM tracks_fts ORDER BY rowid;",
            "SELECT rowid, * FROM tracks_lyrics_fts ORDER BY rowid;",
            "SELECT track_id, field, value FROM track_multi_values ORDER BY track_id, field, rowid;",
            "SELECT track_id, key, value FROM track_custom_fields ORDER BY track_id, key, rowid;",
            "SELECT playlist_id, position, track_id FROM manual_playlist_tracks ORDER BY playlist_id, position;",
            "SELECT * FROM library_stats_totals;",
            "SELECT * FROM library_stats_distinct ORDER BY kind, key;",
            "SELECT * FROM play_history ORDER BY rowid;",
            "SELECT * FROM play_events ORDER BY rowid;",
        ].flatMap(rows)
    }

    func scratchTables() throws -> [String] {
        try rows("SELECT name FROM removed.sqlite_master;")
    }

    /// The search entries of a song sit under the song's own row number.
    func searchRowsMatchTheirSongs(id: UUID, lyrics: String) throws -> Bool {
        try rows("""
        SELECT 1 FROM tracks t
        JOIN tracks_fts f ON f.rowid = t.rowid
        JOIN tracks_lyrics_fts l ON l.rowid = t.rowid
        WHERE t.id = '\(id.uuidString)' AND f.track_id = t.id AND l.track_id = t.id AND l.lyrics_text LIKE '%\(lyrics)%';
        """).count == 1
    }

    private func rows(_ sql: String) throws -> [String] {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var rows: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(stmt)).map { column in
                let type = sqlite3_column_type(stmt, column)
                if type == SQLITE_BLOB, let bytes = sqlite3_column_blob(stmt, column) {
                    return "blob " + Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, column))).base64EncodedString()
                }
                return "\(type) \(Self.columnString(stmt, column))"
            }.joined(separator: " | "))
        }
        return rows
    }
}

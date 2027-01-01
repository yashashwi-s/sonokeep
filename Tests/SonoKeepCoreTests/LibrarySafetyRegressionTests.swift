import SQLite3
import XCTest
@testable import SonoKeepCore

/// Moves, replacements and backups must keep a track's identity and history.
final class LibrarySafetyRegressionTests: XCTestCase {

    // MARK: - Database

    /// The app was opened again while the one before was still quitting: "database is locked" came at once.
    func testOpeningWaitsForAnotherConnectionThatIsJustClosing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepWait-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("library.sqlite")
        try await LibraryDatabase(url: url).close()

        struct Other: @unchecked Sendable { var handle: OpaquePointer? }
        var other = Other()
        XCTAssertEqual(sqlite3_open_v2(url.path, &other.handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil), SQLITE_OK)
        // The whole file is locked, as it is for a moment when the last connection closes.
        XCTAssertEqual(sqlite3_exec(other.handle, "PRAGMA locking_mode = EXCLUSIVE; BEGIN EXCLUSIVE; COMMIT;", nil, nil, nil), SQLITE_OK)
        let closing = other, closed = expectation(description: "closed")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            sqlite3_close_v2(closing.handle)
            closed.fulfill()
        }
        let opened = Result { try LibraryDatabase(url: url) }
        await fulfillment(of: [closed], timeout: 10)
        try await opened.get().close()
    }

    /// Moving or deleting a file must not change how its path is matched.
    func testPathMatchingDoesNotDependOnTheFileExisting() {
        XCTAssertEqual(CanonicalPath.spelling("/private/var/gone-\(UUID().uuidString)/a.cue").prefix(9), "/var/gone")
        XCTAssertEqual(CanonicalPath.spelling("/Music/Beyonce\u{301}.flac"), "/Music/Beyonc\u{e9}.flac")
        XCTAssertEqual(CanonicalPath.key("/Music/A.FLAC"), CanonicalPath.key("/Music/a.flac"))
        XCTAssertNotEqual(CanonicalPath.spelling("/Music/A.FLAC"), CanonicalPath.spelling("/Music/a.flac"))
    }

    func testRelocatingASourceMovesItsTrackPathsAndKeepsTheRows() async throws {
        let db = try LibraryDatabase.inMemory()
        var source = LibrarySource(name: "Music", rootPath: "/Volumes/Drive/Old Name")
        try await db.upsertSource(source)
        let track = Track(sourceID: source.id, filePath: "/Volumes/Drive/Old Name/Album/01.flac", title: "One", rating: 80, playCount: 12)
        let neighbour = Track(filePath: "/Volumes/Drive/Old Name 2/01.flac", title: "Elsewhere")
        try await db.upsertTracks([track, neighbour])

        source.rootPath = "/Volumes/Drive/New Name"
        let updated = try await db.relocateSource(source, from: "/Volumes/Drive/Old Name")

        XCTAssertEqual(updated, 1)
        let moved = try await db.fetchTrack(id: track.id)
        XCTAssertEqual(moved?.filePath, "/Volumes/Drive/New Name/Album/01.flac")
        XCTAssertEqual(moved?.rating, 80)
        XCTAssertEqual(moved?.playCount, 12)
        let storedSource = try await db.fetchSource(id: source.id)
        XCTAssertEqual(storedSource?.rootPath, "/Volumes/Drive/New Name")
        let untouched = try await db.fetchTrack(id: neighbour.id)
        XCTAssertEqual(untouched?.filePath, neighbour.filePath)
    }

    /// One song the library refused kept the other 499 of its part out and ended the scan, at every scan again.
    func testASongThatCannotBeSavedKeepsNoOtherSongOut() async throws {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Music", rootPath: "/music")
        try await db.upsertSource(source)
        try await db.execute("""
        CREATE TRIGGER refuse BEFORE INSERT ON tracks WHEN NEW.title = 'Refused' BEGIN SELECT RAISE(ABORT, 'no such song'); END;
        """)
        let songs = (0..<500).map { number in
            Track(sourceID: source.id, filePath: "/music/\(number).flac", title: [7, 499].contains(number) ? "Refused" : "Song \(number)", artists: ["Band"])
        }
        let saved = try await db.upsertScannedTracks(songs, leavingOutRefused: true)
        XCTAssertEqual(saved.count, 498)
        let stats = try await db.fetchLibraryStats(), found = try await db.searchTracks(query: "Song")
        XCTAssertEqual(stats.totalTracks, 498)
        XCTAssertEqual(stats.totalArtists, 1)
        XCTAssertEqual(found.count, 498)
        // The last part of a scan can be one song.
        let alone = try await db.upsertScannedTracks([songs[7]], leavingOutRefused: true)
        XCTAssertEqual(alone, [])
        // Everybody else has to hear of it.
        do {
            _ = try await db.upsertScannedTracks([songs[7]])
            XCTFail("nobody heard that the song was not saved")
        } catch {}

        // What concerns all songs still ends the scan: a folder that was removed, a full drive.
        let gone = Track(sourceID: UUID(), filePath: "/gone/1.flac", title: "Song")
        do {
            _ = try await db.upsertScannedTracks([gone], leavingOutRefused: true)
            XCTFail("a removed folder went on being scanned")
        } catch {}
        try await db.execute("""
        CREATE TRIGGER full BEFORE INSERT ON tracks WHEN NEW.title = 'Big' BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END;
        """)
        do {
            _ = try await db.upsertScannedTracks([Track(sourceID: source.id, filePath: "/music/big.flac", title: "Big")], leavingOutRefused: true)
            XCTFail("a full drive went unnoticed")
        } catch {}
        let after = try await db.fetchTrackCount()
        XCTAssertEqual(after, 498)
    }

    /// A scan reads many files and saves them together. The song may be played, rated or edited in between.
    func testAScanKeepsWhatHappenedToASongWhileItsFileWasRead() async throws {
        let db = try LibraryDatabase.inMemory()
        var song = Track(filePath: "/music/song.flac", title: "Old title")
        song.playCount = 4
        song.lyricsPlain = "Words"
        let edited = Track(filePath: "/music/edited.flac", title: "Old title")
        try await db.upsertTracks([song, edited])
        let fetched = try await db.fetchTrack(id: song.id), fetchedEdited = try await db.fetchTrack(id: edited.id)
        var scanned = try XCTUnwrap(fetched), scannedEdited = try XCTUnwrap(fetchedEdited)
        scanned.title = "New title from the file"
        scannedEdited.title = "New title from the file"

        try await db.recordPlay(trackID: song.id)
        try await db.setRating(trackID: song.id, rating: 80)
        try await db.setLoved(trackID: song.id, isLoved: true)
        var byHand = try XCTUnwrap(fetchedEdited)
        byHand.title = "Typed by hand"
        byHand.userEditedFields = ["title"]
        try await db.upsertTracks([byHand])
        let saved = try await db.upsertScannedTracks([scanned, scannedEdited])
        XCTAssertEqual(saved.map(\.title), ["New title from the file", "Typed by hand"], "the lists on screen show what is stored")
        XCTAssertEqual(saved.map(\.rating), [80, 0])
        XCTAssertEqual(saved.map(\.isLoved), [true, false])

        let after = try await db.fetchTrack(id: song.id)
        XCTAssertEqual(after?.title, "New title from the file")
        XCTAssertEqual(after?.playCount, 5)
        XCTAssertNotNil(after?.lastPlayed)
        XCTAssertEqual(after?.rating, 80)
        XCTAssertEqual(after?.isLoved, true)
        XCTAssertEqual(after?.lyricsPlain, "Words")
        let afterEdit = try await db.fetchTrack(id: edited.id)
        XCTAssertEqual(afterEdit?.title, "Typed by hand")
        XCTAssertEqual(afterEdit?.userEditedFields, ["title"])
    }

    /// The phone only asks for what the change log names.
    func testThePhoneHearsOfADriveThatComesBackAndOfARemovedFolder() async throws {
        let db = try LibraryDatabase.inMemory()
        let drive = LibrarySource(name: "Drive", rootPath: "/Volumes/Drive"), other = LibrarySource(name: "Other", rootPath: "/music")
        try await db.upsertSource(drive)
        try await db.upsertSource(other)
        let songs = (1...3).map { Track(sourceID: drive.id, filePath: "/Volumes/Drive/\($0).flac", title: "Song \($0)") }
        let stays = Track(sourceID: other.id, filePath: "/music/1.flac", title: "Stays")
        try await db.upsertTracks(songs + [stays])
        let mixed = ManualPlaylist(name: "Mix", trackIDs: [songs[0].id, stays.id]), untouched = ManualPlaylist(name: "Other", trackIDs: [stays.id])
        try await db.upsertManualPlaylist(mixed)
        try await db.upsertManualPlaylist(untouched)

        try await db.markSourceOffline(sourceID: drive.id, isOffline: true)
        var known = try await db.latestChangeLogSeq()
        for _ in 0..<3 { // Plugged in three times.
            try await db.markSourceOffline(sourceID: drive.id, isOffline: false)
            try await db.markSourceOffline(sourceID: drive.id, isOffline: false)
            let news = try await db.fetchChangeLog(afterSeq: known)
            XCTAssertEqual(news.map(\.entityID).sorted(), songs.map(\.id.uuidString).sorted())
            XCTAssertEqual(Set(news.map(\.op)), [.upsert])
            known = try await db.latestChangeLogSeq()
            try await db.markSourceOffline(sourceID: drive.id, isOffline: true)
        }
        let all = try await db.fetchChangeLog(afterSeq: 0)
        XCTAssertEqual(all.filter { $0.entityType == .track }.count, 4, "one entry for each song, however often the drive comes and goes")

        try await db.deleteSource(id: drive.id, deleteTracks: true)
        let news = try await db.fetchChangeLog(afterSeq: known)
        XCTAssertEqual(news.filter { $0.entityType == .track && $0.op == .delete }.map(\.entityID).sorted(), songs.map(\.id.uuidString).sorted())
        XCTAssertEqual(news.filter { $0.entityType == .manualPlaylist }.map(\.entityID), [mixed.id.uuidString])
        let left = try await db.fetchManualPlaylist(id: mixed.id)
        XCTAssertEqual(left?.trackIDs, [stays.id])
    }

    /// The user takes an edit back, or writes tags into the file, after the scan has read it.
    func testAScanKeepsAnUndoneEditAndTagsWrittenAfterReading() async throws {
        let db = try LibraryDatabase.inMemory()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeep-\(UUID().uuidString).flac")
        try Data("new content".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)

        var undone = Track(filePath: "/music/undone.flac", title: "Typed by hand", artists: ["Typed too"])
        undone.userEditedFields = ["title", "artist", "artists"]
        var written = Track(filePath: url.path, title: "Old title")
        written.dateModified = stamp.addingTimeInterval(-500)
        try await db.upsertTracks([undone, written])
        let scannedUndone = try await db.fetchTrack(id: undone.id), scannedWritten = try await db.fetchTrack(id: written.id)

        undone.title = "From the file"
        undone.userEditedFields = ["artist", "artists"]
        written.title = "Written into the file"
        written.fileSize = 11
        written.dateModified = stamp
        try await db.upsertTracks([undone, written])
        var saved = try await db.upsertScannedTracks([XCTUnwrap(scannedUndone), XCTUnwrap(scannedWritten)])
        XCTAssertEqual(saved.map(\.title), ["From the file", "Written into the file"])
        XCTAssertEqual(saved[0].artists, ["Typed too"])
        XCTAssertEqual(saved[0].userEditedFields, ["artist", "artists"])
        XCTAssertEqual(saved[1].dateModified, stamp)

        // An older copy of the file replaces it: the scan is right.
        try FileManager.default.setAttributes([.modificationDate: stamp.addingTimeInterval(-900)], ofItemAtPath: url.path)
        var older = saved[1]
        older.title = "In the older copy"
        older.dateModified = stamp.addingTimeInterval(-900)
        saved = try await db.upsertScannedTracks([older])
        XCTAssertEqual(saved[0].title, "In the older copy")
    }

    func testReplacingARowKeepsItsPlaylistPlaceAndHistory() async throws {
        let db = try LibraryDatabase.inMemory()
        let wholeFile = Track(filePath: "/music/Album/image.flac", title: "Whole Album")
        let first = Track(
            filePath: "/music/Album/image.flac",
            cueSheetPath: "/music/Album/image.cue",
            cueTrackNumber: 1,
            cueStartSeconds: 0,
            cueEndSeconds: 60,
            title: "First"
        )
        let other = Track(filePath: "/music/other.flac", title: "Other")
        try await db.upsertTracks([wholeFile, first, other])
        try await db.recordPlay(trackID: wholeFile.id)
        let playlist = ManualPlaylist(name: "Mix", trackIDs: [wholeFile.id, other.id])
        try await db.upsertManualPlaylist(playlist)

        try await db.replaceTracks([wholeFile.id: first.id])

        let stored = try await db.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(stored?.trackIDs, [first.id, other.id])
        let history = try await db.fetchPlayHistory(limit: 10)
        XCTAssertEqual(history.map(\.trackID), [first.id])
        let removed = try await db.fetchTrack(id: wholeFile.id)
        XCTAssertNil(removed)
        let kept = try await db.fetchTrack(id: first.id)
        XCTAssertNotNil(kept)
    }

    func testLookupFindsARowStoredWithOtherLetterCaseOrAccentForm() async throws {
        let db = try LibraryDatabase.inMemory()
        let stored = Track(filePath: "/music/Album/Cafe\u{301}.flac", title: "Café")
        let elsewhere = Track(filePath: "/music/Album/Live/Caf\u{E9}.flac", title: "Live")
        try await db.upsertTracks([stored, elsewhere])

        let found = try await db.fetchTracks(canonicalFilePath: "/music/Album/CAF\u{C9}.flac")
        XCTAssertEqual(found.map(\.id), [stored.id])
        let missing = try await db.fetchTracks(canonicalFilePath: "/music/Album/Tea.flac")
        XCTAssertTrue(missing.isEmpty)
    }

    func testCanonicalFilePathLookupFindsMixedUnicodeFolderSpellings() async throws {
        let db = try LibraryDatabase.inMemory()
        // Mixed NFD + NFC parent directories (e.g. external HFS+ volume root + NFC subfolder)
        let mixedLatin = Track(filePath: "/Volumes/Cafe\u{0301}/U\u{00FC}ber/01.flac", title: "Latin")
        let mixedHangul = Track(
            filePath: "/Volumes/" + "음".precomposedStringWithCanonicalMapping + "악".decomposedStringWithCanonicalMapping + "/가나다/02.flac",
            title: "Hangul"
        )
        let mixedKana = Track(filePath: "/Volumes/音楽/か\u{3099}っこう/ドラえもん/03.flac", title: "Kana")
        try await db.upsertTracks([mixedLatin, mixedHangul, mixedKana])

        let foundLatin = try await db.fetchTracks(canonicalFilePath: "/Volumes/Caf\u{00E9}/U\u{00FC}ber/01.flac")
        XCTAssertEqual(foundLatin.map(\.id), [mixedLatin.id])

        let foundHangul = try await db.fetchTracks(
            canonicalFilePath: "/Volumes/" + "음악".decomposedStringWithCanonicalMapping + "/" + "가나다".decomposedStringWithCanonicalMapping + "/02.flac"
        )
        XCTAssertEqual(foundHangul.map(\.id), [mixedHangul.id])

        let foundKana = try await db.fetchTracks(canonicalFilePath: "/Volumes/音楽/がっこう/ト\u{3099}ラえもん/03.flac")
        XCTAssertEqual(foundKana.map(\.id), [mixedKana.id])
    }

    func testDirectoryRenamePreservesExactChildFilenameBytesOnMixedUnicodeAncestors() async throws {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Mixed", rootPath: "/Volumes/Ext_音楽_がっこう")
        try await db.upsertSource(source)

        // Ancestor mixes NFC ("がっこう") and NFD ("A\u{030A}ngstro\u{0308}m"); unchanged child filename has NFD + compat U+FA19 bytes!
        let nfdChild = "10 A\u{030A}ngstro\u{0308}m.flac"
        let compatChild = "11 \u{FA19} Song.flac"
        let t1 = Track(
            sourceID: source.id,
            filePath: "/Volumes/Ext_音楽_がっこう/A\u{030A}ngstro\u{0308}m/Old/\(nfdChild)",
            title: "NFD Child"
        )
        let t2 = Track(
            sourceID: source.id,
            filePath: "/Volumes/Ext_音楽_がっこう/A\u{030A}ngstro\u{0308}m/Old/\(compatChild)",
            title: "Compat Child"
        )
        try await db.upsertTracks([t1, t2])
        let bm = TrackBookmark(trackID: t1.id, trackPath: t1.filePath, positionSeconds: 12.0, name: "Intro")
        try await db.upsertBookmark(bm)

        let moved = try await db.updateTrackPathsForDirectoryRename(
            sourceID: source.id,
            oldPrefix: "/Volumes/Ext_音楽_か\u{3099}っこう/Ångström/Old",
            newPrefix: "/Volumes/Ext_音楽_がっこう/A\u{030A}ngstro\u{0308}m/New"
        )
        XCTAssertEqual(moved, 2)

        let after1 = try await db.fetchTrack(id: t1.id)
        let after2 = try await db.fetchTrack(id: t2.id)
        let expected1 = "/Volumes/Ext_音楽_がっこう/A\u{030A}ngstro\u{0308}m/New/\(nfdChild)"
        let expected2 = "/Volumes/Ext_音楽_がっこう/A\u{030A}ngstro\u{0308}m/New/\(compatChild)"
        XCTAssertTrue(
            after1?.filePath.utf8.elementsEqual(expected1.utf8) == true,
            "Unchanged NFD child filename bytes must be preserved, got \(Array((after1?.filePath ?? "").utf8))"
        )
        XCTAssertTrue(
            after2?.filePath.utf8.elementsEqual(expected2.utf8) == true,
            "Unchanged compatibility U+FA19 child filename bytes must be preserved, got \(String(describing: after2?.filePath))"
        )
        let bms = try await db.fetchAllBookmarks()
        XCTAssertTrue(
            bms.first?.trackPath.utf8.elementsEqual(expected1.utf8) == true,
            "Bookmark path must preserve exact child filename bytes"
        )
    }

    func testUpsertTracksMovesBookmarksAndLoopsOnNFCtoNFDSpellingChange() async throws {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Music", rootPath: "/Volumes/LocalMusic")
        try await db.upsertSource(source)

        let nfcPath = "/Volumes/LocalMusic/Album/12 \u{00C9}t\u{00E9}.wav"
        let nfdPath = "/Volumes/LocalMusic/Album/12 E\u{0301}te\u{0301}.wav"
        let movedPath = "/Volumes/LocalMusic/Organized/12 \u{00C9}t\u{00E9}.wav"

        var track = Track(
            sourceID: source.id,
            filePath: nfcPath,
            title: "Été"
        )
        try await db.upsertTrack(track)

        let bm = TrackBookmark(trackID: track.id, trackPath: nfcPath, positionSeconds: 15.0, name: "Chorus")
        let loop = TrackPracticeLoop(trackID: track.id, trackPath: nfcPath, name: "Solo", startSeconds: 10.0, endSeconds: 20.0)
        try await db.upsertBookmark(bm)
        try await db.upsertPracticeLoop(loop)

        // Rescan adopts NFD bytes for the same file path.
        track.filePath = nfdPath
        try await db.upsertTrack(track)

        let bmAfterNFD = try await db.fetchAllBookmarks().first { $0.id == bm.id }
        let loopAfterNFD = try await db.fetchPracticeLoops(forTrackID: track.id).first { $0.id == loop.id }
        XCTAssertTrue(
            bmAfterNFD?.trackPath.utf8.elementsEqual(nfdPath.utf8) == true,
            "Bookmark path UTF-8 bytes must follow NFC->NFD spelling update"
        )
        XCTAssertTrue(
            loopAfterNFD?.trackPath.utf8.elementsEqual(nfdPath.utf8) == true,
            "Practice loop path UTF-8 bytes must follow NFC->NFD spelling update"
        )

        // Subsequent file move must still match and move the bookmark & practice loop.
        track.filePath = movedPath
        try await db.upsertTrack(track)

        let bmAfterMove = try await db.fetchAllBookmarks().first { $0.id == bm.id }
        let loopAfterMove = try await db.fetchPracticeLoops(forTrackID: track.id).first { $0.id == loop.id }
        XCTAssertEqual(bmAfterMove?.trackPath, movedPath)
        XCTAssertEqual(loopAfterMove?.trackPath, movedPath)
    }

    func testDirectoryRenameRewritesCompatPlusDecomposableMixedPath() async throws {
        let db = try LibraryDatabase.inMemory()
        let source = LibrarySource(name: "Music", rootPath: "/Volumes/LocalMusic")
        try await db.upsertSource(source)

        // Stored path combines compatibility U+2126 (Ω) with NFD Japanese voiced kana (か + U+3099).
        let track = Track(
            sourceID: source.id,
            filePath: "/Volumes/LocalMusic/Ohm \u{2126}/Rock/か\u{3099}っこう/17.flac",
            title: "CompatMixed"
        )
        try await db.upsertTrack(track)

        // Rename passes compatibility U+2126 (Ω) with NFC がっこう.
        let moved = try await db.updateTrackPathsForDirectoryRename(
            sourceID: source.id,
            oldPrefix: "/Volumes/LocalMusic/Ohm \u{2126}/Rock/がっこう",
            newPrefix: "/Volumes/LocalMusic/Ohm \u{2126}/Rock/Renamed"
        )
        XCTAssertEqual(moved, 1)

        let stored = try await db.fetchTrack(id: track.id)
        XCTAssertEqual(stored?.filePath, "/Volumes/LocalMusic/Ohm \u{2126}/Rock/Renamed/17.flac")
    }

    func testDirectoryRenameRelocateAndOfflineMatchUnicodeFormsAndPrivatePrefix() async throws {
        let db = try LibraryDatabase.inMemory()
        let cafeNFD = "/Volumes/Drive/Cafe\u{0301}"
        let cafeNFC = "/Volumes/Drive/Caf\u{00E9}"
        let source = LibrarySource(name: "Cafe", rootPath: cafeNFC)
        try await db.upsertSource(source)

        let nfdTrack = Track(
            sourceID: source.id,
            filePath: "\(cafeNFD)/Album/01.flac",
            cueSheetPath: "\(cafeNFD)/Album/disc.cue",
            title: "NFD"
        )
        let nfcTrack = Track(
            sourceID: source.id,
            filePath: "\(cafeNFC)/Album/02.flac",
            title: "NFC"
        )
        let neighbour = Track(
            sourceID: source.id,
            filePath: "\(cafeNFC) 2/01.flac",
            title: "Neighbour"
        )
        try await db.upsertTracks([nfdTrack, nfcTrack, neighbour])

        // 1. relocateSource with NFC oldRoot must move BOTH NFD and NFC tracks (and cue_sheet_path), leaving neighbour untouched.
        var relocated = source
        relocated.rootPath = "/Volumes/Drive/Coffee"
        let movedCount = try await db.relocateSource(relocated, from: cafeNFC)
        XCTAssertEqual(movedCount, 2)
        let movedNFD = try await db.fetchTrack(id: nfdTrack.id)
        XCTAssertEqual(movedNFD?.filePath, "/Volumes/Drive/Coffee/Album/01.flac")
        XCTAssertEqual(movedNFD?.cueSheetPath, "/Volumes/Drive/Coffee/Album/disc.cue")
        XCTAssertEqual(movedNFD?.relativePath, "Album/01.flac")
        let movedNFC = try await db.fetchTrack(id: nfcTrack.id)
        XCTAssertEqual(movedNFC?.filePath, "/Volumes/Drive/Coffee/Album/02.flac")
        let untouched = try await db.fetchTrack(id: neighbour.id)
        XCTAssertEqual(untouched?.filePath, neighbour.filePath)

        // 2. Mixed NFD+NFC nested path must still match an all-NFC rename prefix.
        let mixedSource = LibrarySource(name: "Mixed", rootPath: "/Volumes/Drive")
        try await db.upsertSource(mixedSource)
        let mixedTrack = Track(
            sourceID: mixedSource.id,
            filePath: "/Volumes/Drive/Bjo\u{0308}rk/Caf\u{00E9}/03.flac",
            title: "Mixed"
        )
        try await db.upsertTrack(mixedTrack)
        let mixedMoved = try await db.updateTrackPathsForDirectoryRename(
            sourceID: mixedSource.id,
            oldPrefix: "/Volumes/Drive/Bj\u{00F6}rk/Caf\u{00E9}",
            newPrefix: "/Volumes/Drive/Bj\u{00F6}rk/Coffee"
        )
        XCTAssertEqual(mixedMoved, 1)
        let afterMixed = try await db.fetchTrack(id: mixedTrack.id)
        XCTAssertEqual(afterMixed?.filePath, "/Volumes/Drive/Bj\u{00F6}rk/Coffee/03.flac")

        // 3. FSEvents `/private/var/...` prefix on a vanished folder must match `/var/...` rows in rename, offline, and canonical lookup.
        let varSource = LibrarySource(name: "Var", rootPath: "/var/folders/sk")
        try await db.upsertSource(varSource)
        let varTrack = Track(
            sourceID: varSource.id,
            filePath: "/var/folders/sk/Old/04.flac",
            title: "Var"
        )
        try await db.upsertTrack(varTrack)
        let varMoved = try await db.updateTrackPathsForDirectoryRename(
            sourceID: varSource.id,
            oldPrefix: "/private/var/folders/sk/Old",
            newPrefix: "/var/folders/sk/New"
        )
        XCTAssertEqual(varMoved, 1)
        let afterVar = try await db.fetchTrack(id: varTrack.id)
        XCTAssertEqual(afterVar?.filePath, "/var/folders/sk/New/04.flac")

        let canonicalFound = try await db.fetchTracks(canonicalFilePath: "/private/var/folders/sk/New/04.flac")
        XCTAssertEqual(canonicalFound.map(\.id), [varTrack.id])

        // 4. markDirectoryOffline must match NFD vs NFC and `/private/var` vs `/var` and update offline stats.
        let nfdOfflineTarget = Track(
            sourceID: mixedSource.id,
            filePath: "/Volumes/Drive/Caf\u{00E9}Offline/05.flac",
            title: "OfflineNFC"
        )
        try await db.upsertTrack(nfdOfflineTarget)
        let markedUnicode = try await db.markDirectoryOffline(
            sourceID: mixedSource.id,
            dirPrefix: "/Volumes/Drive/Cafe\u{0301}Offline"
        )
        XCTAssertEqual(markedUnicode, 1)
        let markedVar = try await db.markDirectoryOffline(
            sourceID: varSource.id,
            dirPrefix: "/private/var/folders/sk/New"
        )
        XCTAssertEqual(markedVar, 1)
        let offlineTrack1 = try await db.fetchTrack(id: nfdOfflineTarget.id)
        let offlineTrack2 = try await db.fetchTrack(id: varTrack.id)
        XCTAssertEqual(offlineTrack1?.isOffline, true)
        XCTAssertEqual(offlineTrack2?.isOffline, true)
        let stats = try await db.fetchLibraryStats()
        XCTAssertEqual(stats.offlineTrackCount, 2)

        // 5. Korean Hangul (LVT/NFD) and Japanese dakuten multi-decomposable paths must match narrowed index ranges.
        let hangulNFDTrack = Track(
            sourceID: mixedSource.id,
            filePath: "/Volumes/Drive/\u{1112}\u{1161}\u{11AB}\u{1100}\u{116E}\u{11A8}\u{110B}\u{1165}/\u{C568}\u{BC94}/06.flac",
            title: "HangulNFD"
        )
        let jpDakutenTrack = Track(
            sourceID: mixedSource.id,
            filePath: "/Volumes/Drive/アーティスト/カ\u{3099}シ\u{3099}ェット/07.flac",
            title: "JapaneseDakuten"
        )
        try await db.upsertTracks([hangulNFDTrack, jpDakutenTrack])
        let hangulMoved = try await db.updateTrackPathsForDirectoryRename(
            sourceID: mixedSource.id,
            oldPrefix: "/Volumes/Drive/한국어/앨범",
            newPrefix: "/Volumes/Drive/한국어/신보"
        )
        XCTAssertEqual(hangulMoved, 1)
        let afterHangul = try await db.fetchTrack(id: hangulNFDTrack.id)
        XCTAssertEqual(afterHangul?.filePath, "/Volumes/Drive/한국어/신보/06.flac")

        let jpOffline = try await db.markDirectoryOffline(
            sourceID: mixedSource.id,
            dirPrefix: "/Volumes/Drive/アーティスト/ガジェット"
        )
        XCTAssertEqual(jpOffline, 1)
        let afterJP = try await db.fetchTrack(id: jpDakutenTrack.id)
        XCTAssertEqual(afterJP?.isOffline, true)
    }

    func testCompatibilityLettersAndDecomposableSourceRootRenameRelocateAndMarkOffline() async throws {
        let compatNames = ["\u{FA19}\u{8056}", "\u{F9DC}", "\u{2126}", "\u{212B}ngstrom", "\u{FA19}\u{F9DC}"]

        for name in compatNames {
            // 1. Directory rename
            let db1 = try LibraryDatabase.inMemory()
            let s1 = LibrarySource(name: "Music", rootPath: "/Volumes/Music")
            try await db1.upsertSource(s1)
            let song1 = Track(sourceID: s1.id, filePath: "/Volumes/Music/\(name)/01.flac", title: "Song")
            try await db1.upsertTracks([song1])
            let moved1 = try await db1.updateTrackPathsForDirectoryRename(
                sourceID: s1.id, oldPrefix: "/Volumes/Music/\(name)", newPrefix: "/Volumes/Music/Renamed"
            )
            XCTAssertEqual(moved1, 1, "rename \(name)")
            let stored1 = try await db1.fetchTrack(id: song1.id)
            XCTAssertEqual(stored1?.filePath, "/Volumes/Music/Renamed/01.flac", "rename \(name)")

            // 2. Relocate source
            let db2 = try LibraryDatabase.inMemory()
            var s2 = LibrarySource(name: "Music", rootPath: "/Volumes/\(name)")
            try await db2.upsertSource(s2)
            let song2 = Track(sourceID: s2.id, filePath: "/Volumes/\(name)/Album/01.flac", title: "Song")
            try await db2.upsertTracks([song2])
            let old = s2.rootPath
            s2.rootPath = "/Volumes/New"
            let moved2 = try await db2.relocateSource(s2, from: old)
            XCTAssertEqual(moved2, 1, "relocate \(name)")
            let stored2 = try await db2.fetchTrack(id: song2.id)
            XCTAssertEqual(stored2?.filePath, "/Volumes/New/Album/01.flac", "relocate \(name)")

            // 3. Mark directory offline
            let db3 = try LibraryDatabase.inMemory()
            let s3 = LibrarySource(name: "Music", rootPath: "/Volumes/Music")
            try await db3.upsertSource(s3)
            try await db3.upsertTracks([
                Track(sourceID: s3.id, filePath: "/Volumes/Music/\(name)/01.flac", title: "Song")
            ])
            let marked = try await db3.markDirectoryOffline(sourceID: s3.id, dirPrefix: "/Volumes/Music/\(name)")
            XCTAssertEqual(marked, 1, "offline \(name)")
        }

        // 4. Renaming compatibility spelling to canonical spelling must compare raw UTF-8 bytes, not Swift `==`.
        do {
            let db = try LibraryDatabase.inMemory()
            let s = LibrarySource(name: "Music", rootPath: "/Volumes/Music")
            try await db.upsertSource(s)
            let song = Track(sourceID: s.id, filePath: "/Volumes/Music/\u{FA19}/01.flac", title: "Song")
            try await db.upsertTracks([song])
            let moved = try await db.updateTrackPathsForDirectoryRename(
                sourceID: s.id, oldPrefix: "/Volumes/Music/\u{FA19}", newPrefix: "/Volumes/Music/\u{795E}"
            )
            XCTAssertEqual(moved, 1)
            let stored = try await db.fetchTrack(id: song.id)
            XCTAssertTrue(stored?.filePath.utf8.elementsEqual("/Volumes/Music/\u{795E}/01.flac".utf8) == true)
        }

        // 5. Decomposable Korean sourceRoot (`/Volumes/음악`): anchored B-tree lookup handles NFC, mixed NFC+NFD root,
        //    compatibility-letter subfolders, and decomposable subfolders while leaving sibling folders untouched.
        do {
            let db = try LibraryDatabase.inMemory()
            let source = LibrarySource(name: "Korean", rootPath: "/Volumes/음악")
            try await db.upsertSource(source)
            let mixedRoot = "/Volumes/\u{C74C}\u{110B}\u{1161}\u{11A8}" // NFC 음 + NFD 악
            let asciiSub = Track(sourceID: source.id, filePath: "/Volumes/음악/Artist_01/Album_01/01.flac", title: "NFC")
            let mixedRootSub = Track(sourceID: source.id, filePath: "\(mixedRoot)/Artist_01/Album_01/02.flac", title: "MixedRoot")
            let sibling = Track(sourceID: source.id, filePath: "/Volumes/음악/Artist_02/Album_01/01.flac", title: "Sibling")
            let compatSub = Track(sourceID: source.id, filePath: "/Volumes/음악/\u{FA19}\u{8056}/01.flac", title: "CompatSub")
            let koreanSub = Track(sourceID: source.id, filePath: "/Volumes/음악/\u{1112}\u{1161}\u{11AB}\u{1100}\u{116E}\u{11A8}\u{110B}\u{1165}/앨범/01.flac", title: "KoreanSub")
            try await db.upsertTracks([asciiSub, mixedRootSub, sibling, compatSub, koreanSub])

            let movedAscii = try await db.updateTrackPathsForDirectoryRename(
                sourceID: source.id,
                oldPrefix: "/Volumes/음악/Artist_01/Album_01",
                newPrefix: "/Volumes/음악/Artist_01/Album_01_Renamed"
            )
            XCTAssertEqual(movedAscii, 2)
            let afterAscii = try await db.fetchTrack(id: asciiSub.id)
            let afterMixed = try await db.fetchTrack(id: mixedRootSub.id)
            let afterSibling = try await db.fetchTrack(id: sibling.id)
            XCTAssertEqual(afterAscii?.filePath, "/Volumes/음악/Artist_01/Album_01_Renamed/01.flac")
            XCTAssertEqual(afterMixed?.filePath, "/Volumes/음악/Artist_01/Album_01_Renamed/02.flac")
            XCTAssertEqual(afterSibling?.filePath, sibling.filePath)

            let movedCompat = try await db.updateTrackPathsForDirectoryRename(
                sourceID: source.id,
                oldPrefix: "/Volumes/음악/\u{FA19}\u{8056}",
                newPrefix: "/Volumes/음악/RenamedCompat"
            )
            XCTAssertEqual(movedCompat, 1)
            let afterCompat = try await db.fetchTrack(id: compatSub.id)
            XCTAssertEqual(afterCompat?.filePath, "/Volumes/음악/RenamedCompat/01.flac")

            let markedKorean = try await db.markDirectoryOffline(
                sourceID: source.id,
                dirPrefix: "/Volumes/음악/한국어/앨범"
            )
            XCTAssertEqual(markedKorean, 1)
            let afterKorean = try await db.fetchTrack(id: koreanSub.id)
            XCTAssertEqual(afterKorean?.isOffline, true)
        }

        // 6. CUE album tracks sharing one audio filePath must all stay intact across folder rename.
        do {
            let db = try LibraryDatabase.inMemory()
            let source = LibrarySource(name: "Music", rootPath: "/Volumes/Music")
            try await db.upsertSource(source)
            let tracks = (1...3).map { number in
                Track(
                    sourceID: source.id, filePath: "/Volumes/Music/Old/Album.flac",
                    cueSheetPath: "/Volumes/Music/Old/Album.cue", cueTrackNumber: number,
                    cueStartSeconds: Double(number - 1) * 60, title: "Part \(number)"
                )
            }
            try await db.upsertTracks(tracks)
            let moved = try await db.updateTrackPathsForDirectoryRename(
                sourceID: source.id, oldPrefix: "/Volumes/Music/Old", newPrefix: "/Volumes/Music/New"
            )
            XCTAssertEqual(moved, 3)
            let stored = try await db.fetchTracks(filePath: "/Volumes/Music/New/Album.flac")
            XCTAssertEqual(stored.map(\.id), tracks.map(\.id))
            XCTAssertEqual(stored.compactMap(\.cueTrackNumber), [1, 2, 3])
        }
    }

    func testTwoPhonesUnwritableFileTagEditPreservesNewerTitle() async throws {
        let database = try LibraryDatabase.inMemory()
        let nine = Date(timeIntervalSince1970: 1_780_000_000)
        let ten = nine.addingTimeInterval(3600)
        let eleven = nine.addingTimeInterval(7200)

        // At 9:00 the title was corrected on the Mac and written into the file.
        let original = Track(filePath: "/music/song.flac", format: .flac, title: "Wrong Title")
        try await database.upsertTracks([original])
        var corrected = original
        corrected.title = "Mac Title"
        corrected.tagsUpdatedAt = nine
        try await database.upsertTracks([corrected])
        try await database.saveTagTransaction(
            TagEditTransaction(
                operationName: "Title",
                createdAt: nine,
                snapshots: [TagSnapshot(
                    transactionID: UUID(), trackID: original.id, filePath: original.filePath,
                    createdAt: nine, operationName: "Title", previousTrack: original
                )],
                writePolicyAtCommit: .canWriteTags,
                modifiedFilesOnDisk: true
            ),
            updatedTracksByID: [original.id: corrected]
        )

        // Since then the file cannot be written, so the server keeps edits in the library via applyPushedTagEdits.
        let iphoneEdit = SyncTrackTagEdit(
            trackID: original.id, userEditedFields: [TrackMetadataField.title.rawValue],
            updatedAt: eleven, originDeviceID: "iphone", title: "Newest Title"
        )
        try await database.applyPushedTagEdits(
            [iphoneEdit], peerID: "iphone", localOriginDeviceID: "mac", writePolicy: .canWriteTags
        )
        var stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Newest Title")

        // The iPad's change is an hour older (10:00), but syncs later.
        let ipadEdit = SyncTrackTagEdit(
            trackID: original.id, userEditedFields: [TrackMetadataField.title.rawValue],
            updatedAt: ten, originDeviceID: "ipad", title: "Older Title"
        )
        try await database.applyPushedTagEdits(
            [ipadEdit], peerID: "ipad", localOriginDeviceID: "mac", writePolicy: .canWriteTags
        )
        stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Newest Title", "The older title replaced the newer one")

        // Also verify a disjoint older field (comment at 10:00) still applies without stomping title at 11:00,
        // and records comment's timestamp as 10:00 (not 11:00) so a 10:30 comment edit wins.
        let ipadComment = SyncTrackTagEdit(
            trackID: original.id, userEditedFields: [TrackMetadataField.comment.rawValue],
            updatedAt: ten, originDeviceID: "ipad", comment: "iPad Comment"
        )
        try await database.applyPushedTagEdits(
            [ipadComment], peerID: "ipad", localOriginDeviceID: "mac", writePolicy: .canWriteTags
        )
        stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Newest Title")
        XCTAssertEqual(stored?.comment, "iPad Comment")

        let tenThirty = ten.addingTimeInterval(1800)
        let thirdDeviceComment = SyncTrackTagEdit(
            trackID: original.id, userEditedFields: [TrackMetadataField.comment.rawValue],
            updatedAt: tenThirty, originDeviceID: "iphone2", comment: "Newer Comment"
        )
        try await database.applyPushedTagEdits(
            [thirdDeviceComment], peerID: "iphone2", localOriginDeviceID: "mac", writePolicy: .canWriteTags
        )
        stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Newest Title")
        XCTAssertEqual(stored?.comment, "Newer Comment")
    }

    func testApplyPushedTagEditsRecordsOneLocalizedTransactionPerSync() async throws {
        let database = try LibraryDatabase.inMemory()
        let t1 = Date(timeIntervalSince1970: 1_750_000_000)
        let t2 = t1.addingTimeInterval(60)
        let t3 = t1.addingTimeInterval(120)

        let first = Track(filePath: "/music/a.flac", format: .flac, title: "Alpha")
        let second = Track(filePath: "/music/b.flac", format: .flac, title: "Beta")
        let third = Track(filePath: "/music/c.flac", format: .flac, title: "Gamma")
        try await database.upsertTracks([first, second, third])

        let edits = [
            SyncTrackTagEdit(
                trackID: first.id, userEditedFields: [TrackMetadataField.title.rawValue],
                updatedAt: t1, originDeviceID: "iphone", title: "Alpha Edited"
            ),
            SyncTrackTagEdit(
                trackID: second.id, userEditedFields: [TrackMetadataField.title.rawValue],
                updatedAt: t2, originDeviceID: "iphone", title: "Beta Edited"
            ),
            SyncTrackTagEdit(
                trackID: third.id, userEditedFields: [TrackMetadataField.comment.rawValue],
                updatedAt: t3, originDeviceID: "iphone", comment: "Synced Note"
            ),
        ]

        try await database.applyPushedTagEdits(
            edits, peerID: "iphone", localOriginDeviceID: "mac", writePolicy: .neverModifyFiles
        )

        let summaries = try await database.fetchTagTransactionSummaries(limit: 20)
        XCTAssertEqual(summaries.count, 1, "One sync push must create one tag edit history row, not one per song")
        let summary = try XCTUnwrap(summaries.first)
        let expectedName = String(localized: "iPhone Sync Tag Edit")
        XCTAssertEqual(summary.operationName, expectedName)
        XCTAssertEqual(summary.createdAt.timeIntervalSince1970, t3.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertFalse(summary.modifiedFilesOnDisk)

        let fetchedTx = try await database.fetchTagTransaction(id: summary.id)
        let fullTx = try XCTUnwrap(fetchedTx)
        XCTAssertEqual(fullTx.snapshots.count, 3)
        XCTAssertEqual(Set(fullTx.snapshots.map(\.trackID)), Set([first.id, second.id, third.id]))
        XCTAssertTrue(fullTx.snapshots.allSatisfy { $0.operationName == expectedName })

        // Per-track timestamps must still be recorded accurately for LWW conflict checks.
        let firstTimes = try await database.fetchTagEditTimes(trackID: first.id)
        let secondTimes = try await database.fetchTagEditTimes(trackID: second.id)
        let thirdTimes = try await database.fetchTagEditTimes(trackID: third.id)
        XCTAssertEqual(firstTimes[TrackMetadataField.title.rawValue]?.timeIntervalSince1970 ?? 0, t1.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(secondTimes[TrackMetadataField.title.rawValue]?.timeIntervalSince1970 ?? 0, t2.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(thirdTimes[TrackMetadataField.comment.rawValue]?.timeIntervalSince1970 ?? 0, t3.timeIntervalSince1970, accuracy: 0.001)
    }

    func testAScanKeepsResumePositionAutomationSkipSyncBaselineAndAnalysisWrittenMeanwhile() async throws {
        let db = try LibraryDatabase.inMemory()
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        var song = Track(
            filePath: "/music/mix.flac",
            fileSize: 42_000,
            dateModified: stamp,
            title: "Long Mix",
            playCount: 4,
            playCountSyncedBaseline: 2
        )
        song.resumePositionSeconds = nil
        let finished = Track(
            filePath: "/music/finished.flac",
            fileSize: 12_000,
            dateModified: stamp,
            title: "Finished Mix",
            resumePositionSeconds: 900.0
        )
        try await db.upsertTracks([song, finished])

        // Scan reads stale snapshots before concurrent user, sync, and analysis updates.
        let fetchedSong = try await db.fetchTrack(id: song.id)
        let fetchedFinished = try await db.fetchTrack(id: finished.id)
        var scannedSong = try XCTUnwrap(fetchedSong)
        var scannedFinished = try XCTUnwrap(fetchedFinished)
        scannedSong.title = "Long Mix (Tag)"
        scannedFinished.title = "Finished Mix (Tag)"

        // Concurrent updates while scan is in flight:
        try await db.updateResumePosition(trackID: song.id, seconds: 2400.0)
        try await db.updateResumePosition(trackID: finished.id, seconds: nil)
        try await db.updateTrackSkipInAutomation(trackIDs: [song.id], isSkipped: true)
        try await db.updateDynamicRange([song.id: (dynamicRangeDR: 11, peakToLoudnessRatio: 14.5)])
        try await db.updateSpectralAnalysis(trackID: song.id, verdict: "lossless", effectiveCutoffHz: 22050.0)
        try await db.updateAlbumType(trackID: song.id, albumType: "live")
        var withIdentifiers = song
        withIdentifiers.fileHash = "sha256-abc"
        withIdentifiers.audioFingerprint = "fp-123"
        try await db.updateContentIdentifiers(of: [withIdentifiers])
        try await db.updatePlayCountSyncedBaseline(trackID: song.id, baseline: 4)

        let saved = try await db.upsertScannedTracks([scannedSong, scannedFinished])
        let savedSong = try XCTUnwrap(saved.first { $0.id == song.id })
        let savedFinished = try XCTUnwrap(saved.first { $0.id == finished.id })

        XCTAssertEqual(savedSong.resumePositionSeconds, 2400.0)
        XCTAssertNil(savedFinished.resumePositionSeconds)
        XCTAssertEqual(savedSong.isSkippedInAutomation, true)
        XCTAssertEqual(savedSong.playCountSyncedBaseline, 4)
        XCTAssertEqual(savedSong.dynamicRangeDR, 11)
        XCTAssertEqual(savedSong.peakToLoudnessRatio, 14.5)
        XCTAssertEqual(savedSong.spectralVerdict, "lossless")
        XCTAssertEqual(savedSong.effectiveCutoffHz, 22050.0)
        XCTAssertEqual(savedSong.albumType, "live")
        XCTAssertEqual(savedSong.fileHash, "sha256-abc")
        XCTAssertEqual(savedSong.audioFingerprint, "fp-123")

        let fetchedAfter = try await db.fetchTrack(id: song.id)
        let storedSong = try XCTUnwrap(fetchedAfter)
        XCTAssertEqual(storedSong.resumePositionSeconds, 2400.0)
        XCTAssertEqual(storedSong.isSkippedInAutomation, true)
        XCTAssertEqual(storedSong.playCountSyncedBaseline, 4)
        XCTAssertEqual(storedSong.dynamicRangeDR, 11)
        XCTAssertEqual(storedSong.spectralVerdict, "lossless")
        XCTAssertEqual(storedSong.albumType, "live")
        XCTAssertEqual(storedSong.fileHash, "sha256-abc")
        XCTAssertEqual(storedSong.audioFingerprint, "fp-123")

        // When the file bytes actually changed on disk, stale fileHash/audioFingerprint must NOT be carried over.
        var replaced = scannedSong
        replaced.fileSize = 99_999
        replaced.dateModified = stamp.addingTimeInterval(60)
        replaced.fileHash = nil
        replaced.audioFingerprint = nil
        let afterReplace = try await db.upsertScannedTracks([replaced])
        XCTAssertNil(afterReplace[0].fileHash)
        XCTAssertNil(afterReplace[0].audioFingerprint)
        XCTAssertEqual(afterReplace[0].resumePositionSeconds, 2400.0)
    }

    func testSavingHashesKeepsEditsMadeDuringTheScan() async throws {
        let db = try LibraryDatabase.inMemory()
        var scanned = Track(filePath: "/music/01.flac", title: "Before")
        try await db.upsertTrack(scanned)

        // The scan holds the old row while the user edits and rates the track.
        var edited = scanned
        edited.title = "After"
        edited.rating = 100
        edited.playCount = 3
        try await db.upsertTrack(edited)
        scanned.fileHash = "abc"
        scanned.audioFingerprint = "fingerprint"
        try await db.updateContentIdentifiers(of: [scanned])

        let row = try await db.fetchTrack(id: scanned.id)
        XCTAssertEqual(row?.title, "After")
        XCTAssertEqual(row?.rating, 100)
        XCTAssertEqual(row?.playCount, 3)
        XCTAssertEqual(row?.fileHash, "abc")
        XCTAssertEqual(row?.audioFingerprint, "fingerprint")
    }

    func testBackupReplacesAnExistingFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepBackup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backupURL = folder.appendingPathComponent("backup.sqlite")

        let db = try LibraryDatabase.inMemory()
        try await db.upsertTrack(Track(filePath: "/music/01.flac", title: "One"))
        try await db.createBackup(to: backupURL)
        try await db.upsertTrack(Track(filePath: "/music/02.flac", title: "Two"))
        try await db.createBackup(to: backupURL)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["backup.sqlite"])
        let backup = try LibraryDatabase(url: backupURL)
        let titles = try await backup.fetchAllTracks().map(\.title)
        XCTAssertEqual(Set(titles), ["One", "Two"])
        await backup.close()
    }

    // MARK: - Smart playlists

    func testADateRuleMatchesTheLocalDay() throws {
        let previousZone = NSTimeZone.default
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        defer { NSTimeZone.default = previousZone }

        let dayBefore = track("Day Before", added: try localDate(2026, 11, 30, hour: 20))
        let morning = track("Morning", added: try localDate(2026, 12, 1, hour: 0, minute: 30))
        let evening = track("Evening", added: try localDate(2026, 12, 1, hour: 23))
        let tracks = [dayBefore, morning, evening]

        XCTAssertEqual(titles(matching: .dateAdded, .equals, "2026-12-01", in: tracks), ["Morning", "Evening"])
        XCTAssertEqual(titles(matching: .dateAdded, .lessThan, "2026-12-01", in: tracks), ["Day Before"])
    }

    func testAYearInADateRuleIsAYear() throws {
        let tracks = [
            track("Older", added: try localDate(2023, 12, 31, hour: 12)),
            track("Newer", added: try localDate(2024, 1, 1, hour: 12))
        ]
        XCTAssertEqual(titles(matching: .dateAdded, .greaterThanOrEqual, "2024", in: tracks), ["Newer"])
    }

    func testLastDaysCountCalendarDaysAcrossAClockChange() throws {
        let previousZone = NSTimeZone.default
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        defer { NSTimeZone.default = previousZone }

        // Clocks went forward on 8 March 2026, so these seven days are an hour short.
        let now = try localDate(2026, 3, 10, hour: 12)
        let tracks = [
            track("Just Outside", added: try localDate(2026, 3, 3, hour: 11, minute: 30)),
            track("Just Inside", added: try localDate(2026, 3, 3, hour: 12, minute: 30))
        ]
        XCTAssertEqual(titles(matching: .dateAdded, .inLastDays, "7", in: tracks, now: now), ["Just Inside"])
    }

    func testIsNotIncludesTracksWithoutAValue() {
        let tracks = [
            Track(filePath: "/m/1.flac", title: "1999", year: 1999),
            Track(filePath: "/m/2.flac", title: "2001", year: 2001),
            Track(filePath: "/m/3.flac", title: "No Year")
        ]
        XCTAssertEqual(titles(matching: .year, .notEquals, "1999", in: tracks), ["2001", "No Year"])
        XCTAssertEqual(titles(matching: .lastPlayed, .notEquals, "2026-12-01", in: tracks), ["1999", "2001", "No Year"])
    }

    func testWholeAlbumLimitSkipsAnAlbumThatIsTooBig() {
        func album(_ name: String, year: Int, count: Int) -> [Track] {
            (1...count).map { number in
                Track(
                    filePath: "/m/\(name)/\(number).flac",
                    fileSize: 1_048_576,
                    durationSeconds: 60,
                    title: "\(name) \(number)",
                    artists: ["Artist"],
                    album: name,
                    albumArtists: ["Artist"],
                    trackNumber: number,
                    year: year
                )
            }
        }
        let tracks = album("Big", year: 1970, count: 12) + album("Small", year: 1980, count: 4)
        for unit in [SmartLimitUnit.tracks, .minutes, .megabytes] {
            let playlist = SmartPlaylist(
                name: "Whole Albums",
                sortBy: .year,
                sortAscending: true,
                limit: SmartPlaylistLimit(amount: 10, unit: unit),
                wholeAlbumsMode: true
            )
            let result = SmartPlaylistEvaluator().evaluate(playlist, tracks: tracks)
            XCTAssertEqual(Set(result.map(\.album)), ["Small"], "\(unit)")
            XCTAssertEqual(result.count, 4, "\(unit)")
        }
    }

    // MARK: - Helpers

    private func localDate(_ year: Int, _ month: Int, _ day: Int, hour: Int, minute: Int = 0) throws -> Date {
        try XCTUnwrap(Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func track(_ title: String, added: Date) -> Track {
        Track(filePath: "/m/\(title).flac", dateAdded: added, title: title)
    }

    /// Titles of the matching tracks, in the order of `tracks`.
    private func titles(
        matching field: SmartRuleField,
        _ op: SmartRuleOperator,
        _ value: String,
        in tracks: [Track],
        now: Date = Date()
    ) -> [String] {
        let rule = SmartRulePredicate(field: field, op: op, value: value)
        let playlist = SmartPlaylist(name: "Rule", rootGroup: SmartRuleGroup(matchMode: .all, children: [.predicate(rule)]))
        let matched = Set(SmartPlaylistEvaluator().evaluate(playlist, tracks: tracks, referenceDate: now).map(\.id))
        return tracks.filter { matched.contains($0.id) }.map(\.title)
    }
}

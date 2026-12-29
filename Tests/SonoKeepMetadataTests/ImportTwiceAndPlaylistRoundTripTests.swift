import SQLite3
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Imported twice, a library changes nothing, what is left out is named, and exported playlists come back with the same songs.
final class ImportTwiceAndPlaylistRoundTripTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "ImportTwice") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func incoming(rating: Int) -> ITunesImportResult {
        ITunesImportResult(tracks: [Track(filePath: "/Music/a.mp3", title: "A", rating: rating, playCount: 3)])
    }

    func testARatingTheFirstImportKeptIsKeptByTheSecondToo() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        var song = Track(filePath: "/Music/a.mp3", dateModified: start.addingTimeInterval(-9_000), title: "A", rating: 100, playCount: 1)
        song.ratingUpdatedAt = start
        let first = AppleMusicIncrementalImporter.applyIncrementalImport(importedLibrary: incoming(rating: 60), existingTracks: [song])
        XCTAssertEqual(first.mergedTracks[0].rating, 100)

        let again = AppleMusicIncrementalOptions(lastImportTimestamp: first.diff.computedAt)
        let second = AppleMusicIncrementalImporter.applyIncrementalImport(importedLibrary: incoming(rating: 60), existingTracks: first.mergedTracks, options: again)
        XCTAssertEqual(second.mergedTracks[0].rating, 100, "Rated in SonoKeep, and the same file was imported again")
        XCTAssertEqual(second.updatedTracks, [])
        XCTAssertEqual(second.diff.skippedLocalConflicts.map(\.conflictingFields), [["rating"]], "It says so")

        // The user can still ask for the other player's ratings.
        let theirs = AppleMusicIncrementalOptions(conflictPolicy: .preferIncoming, lastImportTimestamp: first.diff.computedAt)
        XCTAssertEqual(AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: incoming(rating: 60), existingTracks: first.mergedTracks, options: theirs).mergedTracks[0].rating, 60)
    }

    func testARatingThatCameWithTheLastImportFollowsTheNext() {
        var song = Track(filePath: "/Music/a.mp3", dateModified: Date(timeIntervalSince1970: 1), title: "A")
        song.ratingUpdatedAt = Date(timeIntervalSince1970: 1_000)
        let first = AppleMusicIncrementalImporter.applyIncrementalImport(importedLibrary: incoming(rating: 60), existingTracks: [song])
        XCTAssertEqual(first.mergedTracks[0].rating, 60)
        let again = AppleMusicIncrementalOptions(lastImportTimestamp: first.diff.computedAt)
        let second = AppleMusicIncrementalImporter.applyIncrementalImport(importedLibrary: incoming(rating: 80), existingTracks: first.mergedTracks, options: again)
        XCTAssertEqual(second.mergedTracks[0].rating, 80)
    }

    func testPlaylistsThatLoseSongsAreNamedBefore() {
        let songs = ["a", "b"].map { Track(filePath: "/Music/\($0).mp3", title: $0) }
        let mine = ManualPlaylist(name: "Mix", trackIDs: songs.map(\.id))
        let theirs = Track(filePath: "/Music/a.mp3", title: "a")
        let library = ITunesImportResult(tracks: [theirs], manualPlaylists: [ManualPlaylist(name: "Mix", trackIDs: [theirs.id])])
        func result(_ policy: IncrementalConflictPolicy) -> IncrementalImportApplyResult {
            AppleMusicIncrementalImporter.applyIncrementalImport(
                importedLibrary: library, existingTracks: songs, existingManualPlaylists: [mine], options: AppleMusicIncrementalOptions(conflictPolicy: policy)
            )
        }
        XCTAssertEqual(result(.preserveLocal).mergedManualPlaylists[0].trackIDs, mine.trackIDs)
        XCTAssertEqual(result(.preserveLocal).diff.warnings, [])
        XCTAssertEqual(result(.preferIncoming).mergedManualPlaylists[0].trackIDs, [songs[0].id])
        XCTAssertEqual(result(.preferIncoming).diff.warnings.count, 1)
    }

    func testSongsWithoutAFileAreNamed() throws {
        let library: [String: Any] = ["Tracks": [
            "1": ["Track ID": 1, "Name": "Mine", "Location": "file:///Music/Mine.mp3"],
            "2": ["Track ID": 2, "Name": "In the cloud", "Kind": "AAC audio file"],
            "3": ["Track ID": 3, "Name": "Rented", "Apple Music": true]
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: library, format: .xml, options: 0)
        let result = try ITunesLibraryImporter.importLibrary(data: data)
        XCTAssertEqual(result.tracks.map(\.title), ["Mine"])
        XCTAssertEqual(result.warnings.count, 2, "\(result.warnings)")
    }

    func testMusicBeeHalfStarsStayHalf() throws {
        for (written, rating) in [("0.5", 10), ("2.5", 50), ("3.5", 70), ("5", 100), ("80", 80), ("0", 0)] {
            let xml = "<Library><Track><Title>A</Title><FilePath>/Music/a.mp3</FilePath><Rating>\(written)</Rating></Track></Library>"
            XCTAssertEqual(try MusicBeeImporter.importLibrary(data: Data(xml.utf8)).tracks.map(\.rating), [rating], written)
        }
    }

    func testAnOldPlaylistInWindowsLettersIsRead() throws {
        // With an even and an odd number of bytes: every second one was once taken for Chinese.
        for name in ["Café", "Cafés"] {
            let text = "#EXTM3U\r\n#EXTINF:10,Beyoncé - Déjà Vu\r\nC:\\Music\\\(name).mp3\r\n"
            let data = Data(text.unicodeScalars.map { UInt8($0.value) })
            let list = try MusicBeeImporter.importPlaylistData(
                data, format: .m3u, defaultName: "Old", baseDirectory: folder, pathRemappings: [("C:\\Music", "/Music")], existingTracksByPath: ["/Music/\(name).mp3": UUID()]
            )
            XCTAssertEqual(list.unmatchedPaths, [])
            XCTAssertEqual(list.playlist.trackIDs.count, 1)
        }
    }

    func testSwinsianListsThatCannotBeReadAreNamed() throws {
        let url = folder.appendingPathComponent("Library.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
        CREATE TABLE track (track_id INTEGER PRIMARY KEY, path TEXT, title TEXT);
        INSERT INTO track VALUES (1, '/Music/a.mp3', 'A');
        CREATE TABLE playlist (playlist_id INTEGER PRIMARY KEY, name TEXT, folder INTEGER, smart INTEGER);
        INSERT INTO playlist VALUES (1, 'Mine', 0, 0), (2, 'Best', 0, 1), (3, 'All of them', 1, 0);
        CREATE TABLE playlisttrack (playlist_id INTEGER, track_id INTEGER, tindex INTEGER);
        INSERT INTO playlisttrack VALUES (1, 1, 0);
        """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let result = try SwinsianImporter.importLibrary(from: url)
        XCTAssertEqual(result.manualPlaylists.map(\.name), ["Mine"])
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertTrue(result.warnings.first?.contains("2") == true)
    }

    // MARK: - Songs out of the one file of an album

    private func album(_ titles: [String], artist: String = "Band") -> [Track] {
        titles.enumerated().map { index, title in
            Track(filePath: folder.appendingPathComponent("Album.flac").path, format: .flac, durationSeconds: 3_000,
                  cueSheetPath: folder.appendingPathComponent("Album.cue").path, cueTrackNumber: index + 1,
                  cueStartSeconds: Double(index * index * 40), cueEndSeconds: Double((index + 1) * (index + 1) * 40), title: title, artists: [artist])
        }
    }

    func testSongsOfACueAlbumComeBackFromEveryFormat() throws {
        for artist in ["Band", "Simon - Garfunkel", ""] {
            let songs = album(["Intro", "One", "Untitled", "Two - Live", "Untitled", "Outro"], artist: artist)
            let mixed = [songs[4], songs[0], songs[2], songs[3], songs[5]]
            for format in PlaylistFileFormat.allCases {
                let file = folder.appendingPathComponent("list.\(format.fileExtension)")
                try PlaylistFileIO.exportPlaylist(name: "List", tracks: mixed, to: file, format: format)
                let entries = try PlaylistFileIO.importPlaylist(from: file).entries
                let found = PlaylistFileIO.matchTracks(entries, in: songs).compactMap { id in songs.first { $0.id == id }?.cueTrackNumber }
                let expected = mixed.compactMap(\.cueTrackNumber)
                if format == .cue { // A CUE sheet does not say how long a song is, so the first "Untitled" stands for both.
                    XCTAssertEqual(Array(found.suffix(2)), Array(expected.suffix(2)))
                    XCTAssertEqual(found.count, expected.count)
                } else {
                    XCTAssertEqual(found, expected, "\(format) \(artist)")
                }
            }
        }
    }

    func testACueSheetSaysWhereTheSongsBegin() throws {
        let songs = album(["One", "Two", "Three"])
        let single = Track(filePath: folder.appendingPathComponent("Single.mp3").path, format: .mp3, durationSeconds: 100, title: "Single")
        let file = folder.appendingPathComponent("list.cue")
        try PlaylistFileIO.exportPlaylist(name: "List", tracks: songs + [single, songs[2], songs[0]], to: file, format: .cue)
        let sheet = try CueSheetEngine.parse(url: file)
        XCTAssertEqual(sheet.tracks.map(\.title), ["One", "Two", "Three", "Single", "Three", "One"])
        XCTAssertEqual(sheet.tracks.map(\.index01Seconds), [0, 40, 160, 0, 160, 0])
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "FILE \"").count - 1, 4, "One line for the first three songs")
        XCTAssertTrue(text.contains("INDEX 01 02:40:00"))
    }

    /// What the iPhone and iPad share. Songs in different folders often have the same file name.
    func testASharedListFindsItsSongsAgain() throws {
        func song(_ place: String, _ title: String, relative: Bool = true) -> Track {
            Track(filePath: "/var/mobile/Music/" + place, relativePath: relative ? place : nil, format: .mp3, durationSeconds: 60, title: title, artists: ["Band"])
        }
        let songs = [song("#1 Hits.mp3", "One"), song("A/01.mp3", "Two\nlines"), song("B/01.mp3", "Intro"), song("C/01.mp3", "Intro"), song(" space.mp3", "Space", relative: false)]
            + album(["Intro", "Second", "Third"])
        let file = folder.appendingPathComponent("Shared.m3u8")
        try Data(PlaylistFileIO.portableM3U8(name: "My\nlist", tracks: songs).utf8).write(to: file)
        let list = try PlaylistFileIO.importPlaylist(from: file)
        XCTAssertEqual(list.name, "My list")
        XCTAssertEqual(PlaylistFileIO.matchTracks(list.entries, in: songs.reversed()), songs.map(\.id))
        XCTAssertEqual(PlaylistFileIO.matches(for: list.entries + [PlaylistEntry(filePath: "/x/none.mp3")], in: songs).last ?? UUID(), nil)
    }

    func testALongPlaylistKeepsAllItsSongs() throws {
        let songs = (1...130).map { Track(filePath: folder.appendingPathComponent("\($0).mp3").path, format: .mp3, durationSeconds: 60, title: "Song \($0)", artists: ["Band"]) }
        for format in PlaylistFileFormat.allCases {
            let file = folder.appendingPathComponent("long.\(format.fileExtension)")
            try PlaylistFileIO.exportPlaylist(name: "Long", tracks: songs, to: file, format: format)
            let entries = try PlaylistFileIO.importPlaylist(from: file).entries
            XCTAssertEqual(PlaylistFileIO.matchTracks(entries, in: songs), songs.map(\.id), "\(format)")
        }
    }
}

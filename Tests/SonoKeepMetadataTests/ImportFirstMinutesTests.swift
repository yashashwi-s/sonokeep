import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// What a new user brings along from another player: paths of other computers, lists with rules, hearts taken away here.
final class ImportFirstMinutesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "ImportFirstMinutes") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func readLibrary(_ tracks: [[String: Any]], playlists: [[String: Any]] = [], mapping: [(from: String, to: String)] = []) throws -> ITunesImportResult {
        let entries = Dictionary(uniqueKeysWithValues: tracks.enumerated().map { index, track in
            ("\(index + 1)", track.merging(["Track ID": index + 1]) { first, _ in first })
        })
        let data = try PropertyListSerialization.data(fromPropertyList: ["Tracks": entries, "Playlists": playlists], format: .xml, options: 0)
        return try ITunesLibraryImporter.importLibrary(data: data, pathRemappings: mapping)
    }

    // MARK: - Paths

    func testABackslashInAMacFileNameStays() throws {
        let mac = try readLibrary([["Name": "A", "Location": "file:///Volumes/Music/AC%5CDC/T.N.T.mp3"]], mapping: [("/Volumes/Music", "/Volumes/SSD")])
        XCTAssertEqual(mac.tracks.map(\.filePath), ["/Volumes/SSD/AC\\DC/T.N.T.mp3"])
        // The folder change of the page comes after reading, so a finished path passes here a second time.
        XCTAssertEqual(ImporterPathRemapper.remap("/Volumes/Music/AC\\DC/a.mp3", rules: []).path, "/Volumes/Music/AC\\DC/a.mp3")
        // From Windows it is still the sign between folders.
        for written in ["C:\\Music\\A\\b.mp3", "file:///C:%5CMusic%5CA%5Cb.mp3", "/C:\\Music\\A\\b.mp3", "file://C:\\Music\\A\\b.mp3"] {
            XCTAssertEqual(ImporterPathRemapper.remap(written, rules: [PathRemappingRule(from: "C:\\Music", to: "/Music")]).path, "/Music/A/b.mp3", written)
        }
    }

    func testAnXSPFListWithRelativePlacesFindsItsSongs() throws {
        let song = Track(filePath: folder.appendingPathComponent("Björk/100% Pure Love #1.mp3").path, title: "Love")
        let list = folder.appendingPathComponent("Mix.xspf")
        try PlaylistFileIO.exportPlaylist(name: "Mix", tracks: [song], to: list, format: .xspf, useRelativePaths: true)
        let imported = try Foobar2000Importer.importPlaylist(from: list, library: [song])
        XCTAssertEqual(imported.tracks.map(\.filePath), [], "The song is in the library already")
        XCTAssertEqual(imported.manualPlaylists.map(\.trackIDs), [[song.id]])
    }

    func testSongsOfAWindowsPCWithoutAFolderHereAreLeftOutAndNamed() throws {
        let library = try readLibrary([
            ["Name": "A", "Location": "file://localhost/C:/Users/Eva/Music/A.mp3"],
            ["Name": "B", "Location": "file://localhost//server/Music/B.mp3"],
            ["Name": "C", "Location": "file:///Users/eva/Music/C.mp3"]
        ], playlists: [
            ["Name": "Mixed", "Playlist Items": [["Track ID": 1], ["Track ID": 3]]],
            ["Name": "Only PC", "Playlist Items": [["Track ID": 1], ["Track ID": 2]]],
            ["Name": "Empty"]
        ])
        let result = AppleMusicIncrementalImporter.applyIncrementalImport(importedLibrary: library, existingTracks: [])
        XCTAssertEqual(result.addedTracks.map(\.title), ["C"], "No Mac can play C:/Users/Eva/Music/A.mp3")
        XCTAssertEqual(result.diff.newPlaylists.map(\.name), ["Mixed", "Empty"])
        XCTAssertEqual(result.diff.newPlaylists.first?.trackIDs, result.addedTracks.map(\.id))
        XCTAssertEqual(result.diff.warnings.count, 2, "Songs and playlists are named: \(result.diff.warnings)")
    }

    /// "Prefer incoming" with the library of a PC, and no folder set for it. The list here became empty.
    func testAListOfAPCDoesNotEmptyTheOneHere() {
        let here = Track(filePath: "/Users/eva/Music/A.mp3", title: "A"), pc = Track(filePath: "C:/Users/Eva/Music/A.mp3", title: "A")
        let result = AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: ITunesImportResult(tracks: [pc], manualPlaylists: [ManualPlaylist(name: "Mix", trackIDs: [pc.id])]),
            existingTracks: [here], existingManualPlaylists: [ManualPlaylist(name: "Mix", trackIDs: [here.id])],
            options: AppleMusicIncrementalOptions(conflictPolicy: .preferIncoming)
        )
        XCTAssertEqual(result.mergedManualPlaylists.map(\.trackIDs), [[here.id]])
        XCTAssertEqual(result.diff.warnings.count, 1, "The songs left out are named: \(result.diff.warnings)")
    }

    func testADigitalBookletIsNoSong() throws {
        let library = try readLibrary([
            ["Name": "Song", "Kind": "Purchased AAC audio file", "Location": "file:///Music/Song.m4a"],
            ["Name": "Digital Booklet - Album", "Kind": "PDF document", "Location": "file:///Music/Digital%20Booklet%20-%20Album.pdf"]
        ])
        XCTAssertEqual(library.tracks.map(\.title), ["Song"])
        XCTAssertEqual(library.warnings, [])
    }

    func testAnotherSongWithTheSameFileNameDoesNotTakeThePlaceInAPlaylist() {
        let mine = Track(filePath: "/Music/Bach/Suites/01 Track.mp3", durationSeconds: 140, title: "Prelude", artists: ["Bach"])
        func found(_ path: String, title: String?, seconds: Double?) -> Bool {
            let entry = PlaylistEntry(filePath: path, title: title, artist: "Someone", durationSeconds: seconds)
            return PlaylistFileIO.matches(for: [entry], in: [mine]) == [mine.id]
        }
        XCTAssertFalse(found("/PC/Metallica/Load/01 Track.mp3", title: "Ain't My Bitch", seconds: 304))
        // One sign that it is the same song is enough, and so is a list that says nothing about it.
        XCTAssertTrue(found("/PC/Metallica/Load/01 Track.mp3", title: "Prelude", seconds: 304))
        XCTAssertTrue(found("/PC/Metallica/Load/01 Track.mp3", title: "01 Track", seconds: 304))
        XCTAssertTrue(found("/PC/Metallica/Load/01 Track.mp3", title: "Another name", seconds: 141))
        XCTAssertTrue(found("/PC/Bach/Suites/01 Track.mp3", title: "Another name", seconds: 304))
        XCTAssertTrue(found("/PC/Metallica/Load/01 Track.mp3", title: nil, seconds: 304))
        XCTAssertTrue(found("/PC/Metallica/Load/01 Track.mp3", title: "Another name", seconds: nil))
        XCTAssertTrue(found("/Music/Bach/Suites/01 Track.mp3", title: "Another name", seconds: 304), "The path itself always counts")
    }

    // MARK: - A second import

    func testAHeartAndStarsTakenAwayHereDoNotComeBack() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        var song = Track(filePath: "/Music/a.mp3", dateModified: start.addingTimeInterval(-9_000), title: "A")
        song.lovedUpdatedAt = start
        song.ratingUpdatedAt = start
        let theirs = ITunesImportResult(tracks: [Track(filePath: "/Music/a.mp3", title: "A", rating: 80, isLoved: true)])
        // MusicBee, foobar2000 and Swinsian have no time of the last import. Apple Music has one, here after the change.
        for lastImport in [nil, start.addingTimeInterval(500)] {
            let options = AppleMusicIncrementalOptions(lastImportTimestamp: lastImport)
            let result = AppleMusicIncrementalImporter.applyIncrementalImport(importedLibrary: theirs, existingTracks: [song], options: options)
            XCTAssertFalse(result.mergedTracks[0].isLoved, "\(lastImport as Any)")
            XCTAssertEqual(result.mergedTracks[0].rating, 0, "\(lastImport as Any)")
        }
        // Who asks for the other player's values gets them, and a song nobody touched here does too.
        let wanted = AppleMusicIncrementalImporter.applyIncrementalImport(
            importedLibrary: theirs, existingTracks: [song], options: AppleMusicIncrementalOptions(conflictPolicy: .preferIncoming)
        )
        XCTAssertEqual([wanted.mergedTracks[0].rating, wanted.mergedTracks[0].isLoved ? 1 : 0], [80, 1])
        song.lovedUpdatedAt = nil
        song.ratingUpdatedAt = nil
        let first = AppleMusicIncrementalImporter.applyIncrementalImport(importedLibrary: theirs, existingTracks: [song])
        XCTAssertEqual([first.mergedTracks[0].rating, first.mergedTracks[0].isLoved ? 1 : 0], [80, 1])
    }

    // MARK: - Smart playlists

    private func criteria(field: UInt32, logic: [UInt8], from: UInt64, to: UInt64) -> Data {
        var data = Data("SLst".utf8)
        for number in [0x0001_0001, 1, 0] as [UInt32] { data.append(TestAudioFixtures.uint32BE(number)) }
        data.append(Data(repeating: 0, count: 120))
        data.append(TestAudioFixtures.uint32BE(field))
        data.append(Data(logic))
        data.append(Data(repeating: 0, count: 44))
        data.append(TestAudioFixtures.uint32BE(68))
        var values = Data(repeating: 0, count: 68)
        values.replaceSubrange(0..<8, with: TestAudioFixtures.uint64BE(from))
        values.replaceSubrange(24..<32, with: TestAudioFixtures.uint64BE(to))
        return data + values
    }

    private func songs(of playlist: SmartPlaylist, years: [Int]) -> [Int] {
        let tracks = years.map { Track(filePath: "/Music/\($0).mp3", title: "\($0)", year: $0) }
        return SmartPlaylistEvaluator().evaluate(playlist, tracks: tracks).compactMap(\.year).sorted()
    }

    func testNotInTheRangeIsNotTurnedIntoInTheRange() {
        let years = [1979, 1985, 1991]
        let within = ITunesLibraryImporter.decodeSmartPlaylist(name: "80s", criteriaData: criteria(field: 0x07, logic: [0, 0, 1, 0], from: 1980, to: 1989), infoData: nil)
        XCTAssertEqual(songs(of: within.playlist, years: years), [1985])
        let outside = ITunesLibraryImporter.decodeSmartPlaylist(name: "Not 80s", criteriaData: criteria(field: 0x07, logic: [2, 0, 1, 0], from: 1980, to: 1989), infoData: nil)
        XCTAssertEqual(songs(of: outside.playlist, years: years), [1979, 1991])
        XCTAssertEqual(outside.warnings, [])
    }

    func testRulesThatAreSwitchedOffDoNotCount() throws {
        // "Limit to 25 items" with "Match the following rule" switched off: iTunes keeps the rule in the file.
        var info = try XCTUnwrap(Data(base64Encoded: "AQEAAwAAAAIAAAAZAAAAAAAAAAcAAAAA"))
        info[1] = 0
        info[2] = 1
        let list = ITunesLibraryImporter.decodeSmartPlaylist(name: "25", criteriaData: criteria(field: 0x07, logic: [0, 0, 0, 1], from: 1999, to: 0), infoData: info)
        XCTAssertTrue(list.playlist.rootGroup.children.isEmpty)
        XCTAssertEqual(list.playlist.limit, SmartPlaylistLimit(amount: 25, unit: .tracks))
    }

    // MARK: - Files that are no library

    func testADamagedOrWrongFileIsNamedAsWhatItIs() throws {
        let whole = try PropertyListSerialization.data(fromPropertyList: ["Tracks": ["1": ["Track ID": 1, "Name": "A"]]], format: .xml, options: 0)
        let half = whole.prefix(whole.count / 2)
        let other = try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Something else"], format: .xml, options: 0)
        for (name, data) in [("half written", Data(half)), ("another file", other)] {
            XCTAssertThrowsError(try ITunesLibraryImporter.importLibrary(data: data), name) { error in
                let text = UserFacingErrorFormatter.format(error, fallback: "FALLBACK")
                XCTAssertEqual(text, String(localized: "Could not read Library.xml."), name)
            }
        }
    }

    func testMusicBeeSongsWithoutAFileAreNamed() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["Tracks": [
            "1": ["Track ID": 1, "Name": "A", "Location": "file://localhost/C:/Music/A.mp3"],
            "2": ["Track ID": 2, "Name": "Station", "Location": "http://radio.example/stream"],
            "3": ["Track ID": 3, "Name": "Gone"]
        ]], format: .xml, options: 0)
        let library = try MusicBeeImporter.importLibrary(data: data, pathRemappings: [("C:\\Music", "/Music")])
        XCTAssertEqual(library.tracks.map(\.filePath), ["/Music/A.mp3"])
        XCTAssertEqual(library.warnings.count, 1)
    }
}

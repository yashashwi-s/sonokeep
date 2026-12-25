import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Regression tests for XSPF, M3U/M3U8, and PLS edge cases and hostile inputs.
final class PlaylistHostileInputRegressionTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaylistHostileTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func writePlaylist(_ content: String, ext: String) throws -> URL {
        let url = dir.appendingPathComponent("sample.\(ext)")
        try Data(content.utf8).write(to: url)
        return url
    }

    func testXSPFPreservesCDATAFieldsAndTitle() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <title><![CDATA[Rock & Roll <Live>]]></title>
          <trackList>
            <track>
              <location><![CDATA[file:///Music/AC&DC/01.flac]]></location>
              <title><![CDATA[Back in Black]]></title>
              <creator><![CDATA[AC/DC]]></creator>
              <album><![CDATA[Back & Forth]]></album>
              <duration>255000</duration>
            </track>
          </trackList>
        </playlist>
        """
        let imported = try PlaylistFileIO.importPlaylist(from: try writePlaylist(xml, ext: "xspf"))
        XCTAssertEqual(imported.name, "Rock & Roll <Live>")
        XCTAssertEqual(imported.entries.count, 1)
        XCTAssertEqual(imported.entries[0].filePath, "/Music/AC&DC/01.flac")
        XCTAssertEqual(imported.entries[0].title, "Back in Black")
        XCTAssertEqual(imported.entries[0].artist, "AC/DC")
        XCTAssertEqual(imported.entries[0].album, "Back & Forth")
        XCTAssertEqual(imported.entries[0].durationSeconds, 255.0)
    }

    func testXSPFIgnoresExtensionElementsAndKeepsPrimaryLocation() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <extension application="http://example.com/ext">
            <title>Extension Playlist Title</title>
          </extension>
          <title>Actual Playlist</title>
          <trackList>
            <track>
              <location>file:///Music/Primary.flac</location>
              <location>http://stream.example.com/fallback.mp3</location>
              <title>Real Song</title>
              <creator>Real Artist</creator>
              <album>Real Album</album>
              <duration>180000</duration>
              <extension application="http://www.videolan.org/vlc/playlist/0">
                <title>Shadow Title</title>
                <location>file:///Wrong/Override.flac</location>
                <duration>999000</duration>
              </extension>
            </track>
          </trackList>
        </playlist>
        """
        let imported = try PlaylistFileIO.importPlaylist(from: try writePlaylist(xml, ext: "xspf"))
        XCTAssertEqual(imported.name, "Actual Playlist")
        XCTAssertEqual(imported.entries.count, 1)
        XCTAssertEqual(imported.entries[0].filePath, "/Music/Primary.flac")
        XCTAssertEqual(imported.entries[0].title, "Real Song")
        XCTAssertEqual(imported.entries[0].artist, "Real Artist")
        XCTAssertEqual(imported.entries[0].album, "Real Album")
        XCTAssertEqual(imported.entries[0].durationSeconds, 180.0)
    }

    func testPlaylistParsersRejectNonFiniteDurations() throws {
        let xspf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <trackList>
            <track><location>file:///Music/a.flac</location><duration>inf</duration></track>
            <track><location>file:///Music/b.flac</location><duration>1e999</duration></track>
            <track><location>file:///Music/c.flac</location><duration>nan</duration></track>
          </trackList>
        </playlist>
        """
        let m3u8 = "#EXTM3U\n#EXTINF:inf,Artist - Song\n/Music/a.flac\n#EXTINF:1e999,Song B\n/Music/b.flac\n"
        let pls = "[playlist]\nFile1=/Music/a.flac\nLength1=inf\nFile2=/Music/b.flac\nLength2=1e999\nNumberOfEntries=2\nVersion=2\n"

        for (ext, content) in [("xspf", xspf), ("m3u8", m3u8), ("pls", pls)] {
            let imported = try PlaylistFileIO.importPlaylist(from: try writePlaylist(content, ext: ext))
            XCTAssertFalse(imported.entries.isEmpty, ext)
            for entry in imported.entries {
                XCTAssertNil(entry.durationSeconds, "Non-finite duration leaked in \(ext)")
            }
            XCTAssertNoThrow(try JSONEncoder().encode(imported), "Imported \(ext) must remain JSON-encodable")
        }
    }

    func testPLSSkipsEmptyFileEntriesAndStripsBOM() throws {
        let pls = "\u{FEFF}File1=/Music/01.flac\nTitle1=Miles - So What\nFile2=\nFile3=   \n"
        let imported = try PlaylistFileIO.importPlaylist(from: try writePlaylist(pls, ext: "pls"))
        XCTAssertEqual(imported.entries.count, 1)
        XCTAssertEqual(imported.entries[0].filePath, "/Music/01.flac")
        XCTAssertEqual(imported.entries[0].artist, "Miles")
        XCTAssertEqual(imported.entries[0].title, "So What")
    }

    func testFileURLsWithUnencodedHashAndQuestionMarkAreNotTruncated() {
        XCTAssertEqual(
            PlaylistFileIO.resolvePath("file:///Music/Track #1.flac", relativeTo: dir),
            "/Music/Track #1.flac"
        )
        XCTAssertEqual(
            PlaylistFileIO.resolvePath("file:///Music/What?.flac", relativeTo: dir),
            "/Music/What?.flac"
        )
        XCTAssertEqual(
            PlaylistFileIO.resolvePath("file://localhost/Music/Track%20%231.flac", relativeTo: dir),
            "/Music/Track #1.flac"
        )
        XCTAssertEqual(
            PlaylistFileIO.resolvePath("file:///Music/Bad%ZZ.flac", relativeTo: dir),
            "/Music/Bad%ZZ.flac"
        )
    }

    func testXSPFRoundTripPreservesSpecialCharacters() throws {
        let names = ["Track #1.flac", "What?.flac", "50% off.flac", "AC&DC.flac", "café.flac"]
        var tracks: [Track] = []
        for name in names {
            let fileURL = dir.appendingPathComponent(name)
            try Data().write(to: fileURL)
            tracks.append(Track(filePath: fileURL.standardizedFileURL.path, format: .flac, durationSeconds: 123, title: name))
        }
        for useRelative in [true, false] {
            let playlistURL = dir.appendingPathComponent("roundtrip-\(useRelative).xspf")
            try PlaylistFileIO.exportPlaylist(
                name: "Test < & >",
                tracks: tracks,
                to: playlistURL,
                format: .xspf,
                useRelativePaths: useRelative
            )
            let imported = try PlaylistFileIO.importPlaylist(from: playlistURL)
            XCTAssertEqual(imported.name, "Test < & >")
            XCTAssertEqual(imported.entries.map(\.filePath), tracks.map(\.filePath))
        }
    }

    func testMusicBeeXSPFRemappingPreservesCDATAAndIgnoresExtensions() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <extension application="http://example.com"><title>Shadow</title></extension>
          <title><![CDATA[Jazz & Blues]]></title>
          <trackList>
            <track>
              <location><![CDATA[D:\\Music\\Kind of Blue\\01.flac]]></location>
              <location>http://fallback.example/01.mp3</location>
              <title><![CDATA[So What]]></title>
              <duration>inf</duration>
              <extension application="http://example.com"><title>Wrong</title></extension>
            </track>
          </trackList>
        </playlist>
        """
        let result = try MusicBeeImporter.importPlaylistData(
            Data(xml.utf8),
            format: .xspf,
            defaultName: "Fallback",
            baseDirectory: dir,
            pathRemappings: [(from: "D:\\Music", to: "/Volumes/Audio")]
        )
        XCTAssertEqual(result.imported.name, "Jazz & Blues")
        XCTAssertEqual(result.imported.entries.count, 1)
        XCTAssertEqual(result.imported.entries[0].filePath, "/Volumes/Audio/Kind of Blue/01.flac")
        XCTAssertEqual(result.imported.entries[0].title, "So What")
        XCTAssertNil(result.imported.entries[0].durationSeconds)
    }

    func testXSPFPrefersFirstLocalLocationOverPrecedingRemoteStream() throws {
        func makeXSPF(_ locations: [String]) -> String {
            let locs = locations.map { "<location>\($0)</location>" }.joined()
            return """
            <?xml version="1.0" encoding="UTF-8"?>
            <playlist version="1" xmlns="http://xspf.org/ns/0/">
              <title>Two places</title>
              <trackList><track>\(locs)<title>So What</title></track></trackList>
            </playlist>
            """
        }

        // file:// after https://
        let fileAfterHTTP = try PlaylistFileIO.importPlaylist(
            from: try writePlaylist(makeXSPF(["https://example.com/stream/1.mp3", "file:///Music/Miles/So%20What.flac", "file:///Music/Miles/Second.flac"]), ext: "xspf")
        )
        XCTAssertEqual(fileAfterHTTP.entries.map(\.filePath), ["/Music/Miles/So What.flac"])

        // relative local path after http://
        let relAfterHTTP = try PlaylistFileIO.importPlaylist(
            from: try writePlaylist(makeXSPF(["http://example.com/stream/1.mp3", "Miles/Nardis.flac"]), ext: "xspf")
        )
        XCTAssertEqual(relAfterHTTP.entries.count, 1)
        XCTAssertTrue(relAfterHTTP.entries[0].filePath.hasSuffix("/\(dir.lastPathComponent)/Miles/Nardis.flac"))

        // MusicBeeImporter also prefers local file after https://
        let songID = UUID()
        let mbResult = try MusicBeeImporter.importPlaylistData(
            Data(makeXSPF(["https://example.com/stream/1.mp3", "file:///Music/Miles/So%20What.flac"]).utf8),
            format: .xspf,
            defaultName: "list",
            baseDirectory: dir,
            existingTracksByPath: ["/Music/Miles/So What.flac": songID]
        )
        XCTAssertEqual(mbResult.playlist.trackIDs, [songID])
        XCTAssertEqual(mbResult.imported.entries.map(\.filePath), ["/Music/Miles/So What.flac"])

        // When first is already local or all are remote, keep the first location
        let twoLocals = try PlaylistFileIO.importPlaylist(
            from: try writePlaylist(makeXSPF(["file:///Music/a.flac", "file:///Music/b.flac"]), ext: "xspf")
        )
        XCTAssertEqual(twoLocals.entries.map(\.filePath), ["/Music/a.flac"])

        let twoRemotes = try PlaylistFileIO.importPlaylist(
            from: try writePlaylist(makeXSPF(["https://example.com/a.mp3", "https://example.com/b.mp3"]), ext: "xspf")
        )
        XCTAssertEqual(twoRemotes.entries.map { ($0.filePath as NSString).lastPathComponent }, ["a.mp3"])
    }
}

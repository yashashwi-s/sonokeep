import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Target: SonoKeepMetadataTests. For number 62, on `claude/neon-library-wip-tags`.
/// An XSPF playlist may name several places for one song. The one on the disk is the song the user owns.
final class XSPFSongWithTwoPlacesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sk_xspf_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func playlist(_ places: [String]) -> Data {
        let locations = places.map { "<location>\($0)</location>" }.joined()
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <title>Two places</title>
          <trackList><track>\(locations)<title>So What</title></track></trackList>
        </playlist>
        """.utf8)
    }

    private func paths(_ places: [String]) throws -> [String] {
        let file = folder.appendingPathComponent("list.xspf")
        try playlist(places).write(to: file)
        return try PlaylistFileIO.importPlaylist(from: file).entries.map(\.filePath)
    }

    /// Red now.
    func testTheFileIsTakenWhenAnInternetAddressStandsBeforeIt() throws {
        XCTAssertEqual(
            try paths(["https://example.com/stream/1.mp3", "file:///Music/Miles/So%20What.flac"]),
            ["/Music/Miles/So What.flac"]
        )
        // Most players write places relative to the playlist.
        let relative = try paths(["http://example.com/stream/1.mp3", "Miles/Nardis.flac"])
        XCTAssertEqual(relative.count, 1)
        XCTAssertTrue(relative.first?.hasSuffix("/\(folder.lastPathComponent)/Miles/Nardis.flac") == true, "\(relative)")
    }

    /// Red now: the song is missing in the imported playlist.
    func testTheMusicBeeImportFindsTheSongToo() throws {
        let song = UUID()
        let result = try MusicBeeImporter.importPlaylistData(
            playlist(["https://example.com/stream/1.mp3", "file:///Music/Miles/So%20What.flac"]),
            format: .xspf,
            defaultName: "list",
            baseDirectory: folder,
            existingTracksByPath: ["/Music/Miles/So What.flac": song]
        )
        XCTAssertEqual(result.playlist.trackIDs, [song])
        XCTAssertEqual(result.imported.entries.map(\.filePath), ["/Music/Miles/So What.flac"])
    }

    /// A guard, green before and after the repair.
    func testOtherwiseTheFirstPlaceIsTaken() throws {
        XCTAssertEqual(try paths(["file:///Music/a.flac", "file:///Music/b.flac"]), ["/Music/a.flac"])
        XCTAssertEqual(try paths(["file:///Music/a.flac", "https://example.com/b.mp3"]), ["/Music/a.flac"])
        let addresses = try paths(["https://example.com/a.mp3", "https://example.com/b.mp3"])
        XCTAssertEqual(addresses.map { ($0 as NSString).lastPathComponent }, ["a.mp3"])
    }
}

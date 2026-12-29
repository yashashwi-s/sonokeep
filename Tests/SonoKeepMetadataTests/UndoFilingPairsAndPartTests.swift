import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Undo Filing when something is in the way in the Inbox: songs and lyrics stay together, and a half undone album is reported.
final class UndoFilingPairsAndPartTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SKPairs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func album(_ name: String, songs: Int, lyrics: Bool) throws -> InboxAlbumGroup {
        let dir = folder.appendingPathComponent("Inbox/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let items = try (1...songs).map { n -> InboxTrackItem in
            let file = dir.appendingPathComponent("song\(n).flac")
            try Data("first \(n)".utf8).write(to: file)
            if lyrics { try Data("first lyrics".utf8).write(to: dir.appendingPathComponent("song\(n).lrc")) }
            let track = Track(filePath: file.path, format: .flac, durationSeconds: 1, title: "song\(n)", artists: ["A"], album: name)
            return InboxTrackItem(track: track, sourceURL: file, proposedDestinationURL: file)
        }
        return InboxAlbumGroup(artist: "A", album: name, sourceDirectory: dir, tracks: items)
    }

    private func file(_ g: InboxAlbumGroup, _ s: NewMusicInboxService) throws -> [InboxFilingTransaction] {
        try s.fileIntoLibrary(groups: [g], libraryRoot: folder.appendingPathComponent("Music"), organizePattern: "%album%/%title%",
                              includeSidecars: true, removeEmptySourceDirs: true, fat32Safe: true, policy: .canWriteTags, library: nil, onProgress: nil)
    }

    /// The song arrives again, without lyrics. Undo: the first song becomes "song1 (2)", and its lyrics must follow it.
    func testLyricsKeepTheNameOfTheirSong() throws {
        let service = NewMusicInboxService()
        let g = try album("Album", songs: 1, lyrics: true)
        let tx = try file(g, service)
        XCTAssertFalse(tx[0].filedTracks.isEmpty)
        let inbox = g.sourceDirectory
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data("second".utf8).write(to: inbox.appendingPathComponent("song1.flac"))
        let undone = try service.undoLastFiling()
        XCTAssertEqual(undone.first?.restoredUnderOtherNames, true)
        let names = try FileManager.default.contentsOfDirectory(atPath: inbox.path).sorted()
        XCTAssertTrue(names.contains("song1 (2).flac"), "\(names)")
        XCTAssertTrue(names.contains("song1 (2).lrc"), "The lyrics now belong to the other file: \(names)")
        XCTAssertFalse(names.contains("song1.lrc"), "\(names)")
    }

    /// One of three songs cannot go back. The caller has to learn which songs did, or the library keeps them without files.
    func testSongsOfAHalfUndoneAlbumAreReported() throws {
        let service = NewMusicInboxService()
        var g = try album("Album", songs: 3, lyrics: false)
        let cd2 = g.sourceDirectory.appendingPathComponent("CD2", isDirectory: true)
        try FileManager.default.createDirectory(at: cd2, withIntermediateDirectories: true)
        let moved = cd2.appendingPathComponent("song3.flac")
        try FileManager.default.moveItem(at: g.tracks[2].sourceURL, to: moved)
        var track = g.tracks[2].track
        track.filePath = moved.path
        g.tracks[2] = InboxTrackItem(track: track, sourceURL: moved, proposedDestinationURL: moved)
        _ = try file(g, service)
        try? FileManager.default.removeItem(at: cd2)
        try FileManager.default.createDirectory(at: g.sourceDirectory, withIntermediateDirectories: true)
        try Data("in the way".utf8).write(to: cd2)
        do {
            _ = try service.undoLastFiling()
            XCTFail("one song cannot go back")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: g.tracks[0].sourceURL.path), "song1 is back in the Inbox")
            let told = (error as? NewMusicInboxService.PartialUndoError)?.undoneTransactions.flatMap(\.filedTracks).count ?? 0
            XCTAssertEqual(told, 2, "Two songs are back, but nobody is told: the library keeps them at a place without a file")
            XCTAssertEqual((error as? NewMusicInboxService.PartialUndoError)?.undoneTransactions.map(\.isUndone), [false])
        }
        // The rest can still go back once nothing is in the way, and then the filing is gone from the list.
        XCTAssertEqual(service.undoStackCount, 1)
        try FileManager.default.removeItem(at: cd2)
        let rest = try service.undoLastFiling()
        XCTAssertEqual(rest.map(\.isUndone), [true])
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertEqual(service.undoStackCount, 0)
    }

    /// A whole album in one file is found by its CUE sheet through its name. Filing must not rename it.
    func testAnAlbumInOneFileKeepsTheNameItsSheetLooksFor() throws {
        let inbox = folder.appendingPathComponent("Inbox/Rip", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let song = inbox.appendingPathComponent("Artist - Album.wav")
        try TestAudioFixtures.writeSineWAV(to: song, durationSeconds: 1)
        var tags = try MetadataIO.readTrack(at: song).track
        tags.title = "The Whole Album"
        tags.artists = ["Artist"]
        try MetadataIO.serializeUpdatedFile(originalData: Data(contentsOf: song), fileExtension: "wav", track: tags, artworks: []).write(to: song)
        try Data("""
        PERFORMER "Artist"
        TITLE "Album"
        FILE "Artist - Album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Two"
            INDEX 01 00:00:30
        """.utf8).write(to: inbox.appendingPathComponent("Artist - Album.cue"))

        let service = NewMusicInboxService()
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        let found = try service.scan(watchFolders: [inbox.deletingLastPathComponent()], libraryRoot: music)
        XCTAssertEqual(found.albumGroups.first?.tracks.first?.proposedDestinationURL.lastPathComponent, "Artist - Album.wav")
        let filed = try service.fileIntoLibrary(groups: found.albumGroups, libraryRoot: music)

        let place = try XCTUnwrap(filed.first?.trackMoves.first?.destinationPath)
        let sheetURL = URL(fileURLWithPath: place).deletingPathExtension().appendingPathExtension("cue")
        let sheet = try CueSheetEngine.parse(url: sheetURL)
        XCTAssertEqual(CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: sheetURL).map(\.path), [place])
    }
}

import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// What happens to files between the parts of this module: names that are too long, links, songs without a title.
final class FilesAndNamesTests: XCTestCase {
    private var folder: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = try TestAudioFixtures.makeTempDirectory(prefix: "FilesAndNames")
    }

    override func tearDownWithError() throws {
        if let folder { try? fm.removeItem(at: folder) }
        folder = nil
    }

    private func names(in url: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: url.path).sorted() }

    // MARK: - Names

    /// A name of 240 bytes is allowed, but not together with what was added to it for the step in between.
    func testOnlyTheCapitalsOfALongNameChange() throws {
        let old = folder.appendingPathComponent(String(repeating: "曲", count: 70) + " live at home.flac")
        let new = folder.appendingPathComponent(String(repeating: "曲", count: 70) + " Live at Home.flac")
        try Data("music".utf8).write(to: old)

        let moved = try FileOrganizer.executeMoves([FileMoveRecord(trackID: UUID(), sourcePath: old.path, destinationPath: new.path)])
        XCTAssertEqual(try names(in: folder), [new.lastPathComponent])
        _ = try FileOrganizer.undoMoves(moved)
        XCTAssertEqual(try names(in: folder), [old.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: old), Data("music".utf8))
    }

    /// "Beatles" becomes "beatles". On most drives that is one folder, and it kept its old name.
    func testOnlyTheCapitalsOfAFolderChange() throws {
        let albums = ["Help", "Revolver"]
        func moves() throws -> [FileMoveRecord] {
            try albums.map { album in
                let old = folder.appendingPathComponent("Beatles/\(album)/One.mp3")
                try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(album.utf8).write(to: old)
                return FileMoveRecord(
                    trackID: UUID(), sourcePath: old.path,
                    destinationPath: folder.appendingPathComponent("beatles/\(album.uppercased())/One.mp3").path
                )
            }
        }
        let planned = try moves()
        try XCTSkipUnless(
            fm.fileExists(atPath: folder.appendingPathComponent("BEATLES").path),
            "On this drive they are two folders"
        )
        let cover = folder.appendingPathComponent("Beatles/Help/cover.jpg")
        try Data("cover".utf8).write(to: cover)

        // One album stays as it is, so the folder of the artist does too.
        let one = try FileOrganizer.executeMoves([planned[0]])
        XCTAssertEqual(try names(in: folder), ["Beatles"])
        XCTAssertEqual(try names(in: folder.appendingPathComponent("Beatles")), ["HELP", "Revolver"])
        _ = try FileOrganizer.undoMoves(one)
        XCTAssertEqual(try names(in: folder.appendingPathComponent("Beatles")), ["Help", "Revolver"])

        let moved = try FileOrganizer.executeMoves(planned)
        XCTAssertEqual(moved, planned)
        XCTAssertEqual(try names(in: folder), ["beatles"])
        XCTAssertEqual(try names(in: folder.appendingPathComponent("beatles")), ["HELP", "REVOLVER"])
        XCTAssertEqual(try names(in: folder.appendingPathComponent("beatles/HELP")), ["One.mp3", "cover.jpg"])
        for (album, move) in zip(albums, planned) {
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: move.destinationPath)), Data(album.utf8))
        }

        // Undo, also a second time as after a crash in the middle.
        for _ in 0..<2 {
            _ = try FileOrganizer.undoMoves(moved)
            XCTAssertEqual(try names(in: folder), ["Beatles"])
            XCTAssertEqual(try names(in: folder.appendingPathComponent("Beatles")), ["Help", "Revolver"])
            XCTAssertEqual(try Data(contentsOf: cover), Data("cover".utf8))
        }
    }

    /// On a drive that keeps "Beatles" and "beatles" apart, an undo that found none of its songs gave the folder of other songs
    /// the other name, and the library did not find those any more.
    func testAnUndoWithoutItsSongsLeavesTheFolderOfOthersAlone() throws {
        let other = folder.appendingPathComponent("beatles/Help/Other.mp3")
        try fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("other".utf8).write(to: other)
        let gone = FileMoveRecord(
            trackID: UUID(), sourcePath: folder.appendingPathComponent("Beatles/Help/One.mp3").path,
            destinationPath: folder.appendingPathComponent("beatles/Help/One.mp3").path
        )
        XCTAssertThrowsError(try FileOrganizer.undoMoves([gone]))
        XCTAssertEqual(try names(in: folder), ["beatles"])
        XCTAssertEqual(try Data(contentsOf: other), Data("other".utf8))
    }

    /// Two albums, each one file with its sheet, lay in one folder and went into two. The sheets stayed behind, and without
    /// them an album is one long song for every other player.
    func testSheetsGoWithTheirAlbums() throws {
        var moves: [FileMoveRecord] = []
        for name in ["First", "Second"] {
            try Data(name.utf8).write(to: folder.appendingPathComponent("\(name).flac"))
            try "TITLE \"\(name)\"\nFILE \"\(name).flac\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"One\"\n    INDEX 01 00:00:00\n"
                .write(to: folder.appendingPathComponent("\(name).cue"), atomically: true, encoding: .utf8)
            moves.append(FileMoveRecord(
                trackID: UUID(), sourcePath: folder.appendingPathComponent("\(name).flac").path,
                destinationPath: folder.appendingPathComponent("Artist/\(name)/\(name).flac").path
            ))
        }
        // This sheet lists a song that stays, so it stays too.
        try Data().write(to: folder.appendingPathComponent("Third.flac"))
        try "FILE \"First.flac\" WAVE\n  TRACK 01 AUDIO\n    INDEX 01 00:00:00\nFILE \"Third.flac\" WAVE\n  TRACK 02 AUDIO\n    INDEX 01 00:00:00\n"
            .write(to: folder.appendingPathComponent("Both.cue"), atomically: true, encoding: .utf8)
        let sheets = Set(["First.cue", "Second.cue", "Both.cue"].map { folder.appendingPathComponent($0).path })

        let moved = try FileOrganizer.executeMoves(FileOrganizer.withSheets(moves, sheets: sheets))
        XCTAssertEqual(moved.count, 4)
        XCTAssertEqual(try names(in: folder), ["Artist", "Both.cue", "Third.flac"])
        for name in ["First", "Second"] {
            XCTAssertEqual(try names(in: folder.appendingPathComponent("Artist/\(name)")), ["\(name).cue", "\(name).flac"])
        }
        _ = try FileOrganizer.undoMoves(moved)
        XCTAssertTrue(try names(in: folder).contains("First.cue"))
        XCTAssertTrue(try names(in: folder).contains("Second.cue"))
    }

    /// When the app ends in the middle of such a step, the song gets a name back that still opens in a player.
    func testLongNameOfAStepIsFoundAgain() throws {
        for name in [String(repeating: "曲", count: 80) + ".flac", "Short.mp3"] {
            let step = SafeTagWriter.renameStepURL(for: folder.appendingPathComponent(name), marker: "mb-case")
            XCTAssertLessThanOrEqual(step.lastPathComponent.utf8.count, 255)
            XCTAssertFalse(SafeTagWriter.isAtomicTempFileName(step.lastPathComponent))
            try Data("music".utf8).write(to: step)
        }
        SafeTagWriter.sweepLeftoverTempFiles(in: [folder])
        let found = try names(in: folder)
        XCTAssertEqual(found.count, 2)
        XCTAssertTrue(found.contains("Short.mp3"))
        XCTAssertTrue(found.contains { $0.hasPrefix("曲曲") && $0.hasSuffix(".flac") }, "\(found)")
    }

    /// The file name is all that says what an untagged song is.
    func testSongWithoutTitleKeepsItsFileName() throws {
        let songs = ["07 Grandma sings.mp3", "Who was it?.mp3"].map {
            Track(filePath: folder.appendingPathComponent("New/" + $0).path, title: $0.hasPrefix("07") ? "" : "  ", trackNumber: $0.hasPrefix("07") ? 7 : nil)
        }
        let pattern = "%albumartist%/%year% - %album%/%disc%-%track:02d% %title%"
        func plan(_ songs: [Track]) -> [String] {
            FileOrganizer.previewOrganizePlan(tracks: songs, rootDirectory: folder, pattern: pattern).map(\.destinationPath)
        }
        let first = plan(songs)
        XCTAssertEqual(first.map { ($0 as NSString).lastPathComponent }, ["07 Grandma sings.mp3", "Who was it_.mp3"])
        // A folder that is kept in order is looked at again and again. The name must not grow.
        let again = zip(songs, first).map { song, path -> Track in
            var moved = song
            moved.filePath = path
            return moved
        }
        XCTAssertEqual(plan(again), first)
        // With a title nothing changes.
        let titled = Track(filePath: folder.appendingPathComponent("x.mp3").path, title: "Song", trackNumber: 7, discNumber: 1)
        XCTAssertTrue(plan([titled])[0].hasSuffix("/1-07 Song.mp3"))
    }

    /// A pattern for classical music can name a song by its movement. The missing title is no reason to leave that out.
    func testAMovementWithoutATitleIsNoSongWithoutAName() throws {
        var song = Track(filePath: folder.appendingPathComponent("New/cd1x.flac").path, title: "", trackNumber: 1)
        song.work = "Symphony No. 5"
        song.movement = "Allegro"
        func name(_ pattern: String) throws -> String {
            let plan = FileOrganizer.previewOrganizePlan(tracks: [song], rootDirectory: folder, pattern: pattern)
            return (try XCTUnwrap(plan.first).destinationPath as NSString).lastPathComponent
        }
        XCTAssertEqual(try name("%track:02d% [%work% - %movement%][%title%]"), "01 Symphony No. 5 - Allegro.flac")
        XCTAssertEqual(try name("%track:02d% %title%"), "cd1x.flac")
        song.movement = " "
        XCTAssertEqual(try name("%track:02d% [%work% - %movement%][%title%]"), "cd1x.flac")
    }

    /// Two songs without a title and with the same file name are put into one folder. The next time each stays where it is,
    /// in whatever order they come.
    func testTwoSongsWithoutATitleAndWithOneNameStayApart() throws {
        var songs = try (1...3).map { number in
            let file = folder.appendingPathComponent("New \(number)/Track 01.mp3")
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("\(number)".utf8).write(to: file)
            return Track(filePath: file.path, title: "")
        }
        func plan() -> [OrganizePlanItem] {
            FileOrganizer.previewOrganizePlan(tracks: songs, rootDirectory: folder, pattern: "%artist%/%track:02d% %title%")
        }
        let first = plan()
        let moved = try FileOrganizer.executeMoves(first.map(\.moveRecord))
        for (index, item) in first.enumerated() { songs[index].filePath = item.destinationPath }
        XCTAssertEqual(Set(songs.map { ($0.filePath as NSString).lastPathComponent }), ["Track 01.mp3", "Track 01 (2).mp3", "Track 01 (3).mp3"])
        songs.reverse()
        XCTAssertFalse(plan().contains(where: \.willChange))
        _ = try FileOrganizer.undoMoves(moved)
        for number in 1...3 {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("New \(number)/Track 01.mp3")), Data("\(number)".utf8))
        }
    }

    // MARK: - To another drive

    private final class NoteTaker: FileManager, @unchecked Sendable {
        var namesOfCopies: [String] = []
        override func copyItem(at source: URL, to target: URL) throws {
            namesOfCopies.append(target.lastPathComponent)
            try super.copyItem(at: source, to: target)
        }
    }

    /// The app can end while a song is copied. The half copy must not pass for a song, and has to go at the next start.
    func testHalfACopyIsNoSongAndIsSweptAway() throws {
        let source = folder.appendingPathComponent("Song.flac"), target = folder.appendingPathComponent("Other/Song.flac")
        try Data("music".utf8).write(to: source)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let taker = NoteTaker()
        try FileOrganizer.moveItemSafely(from: source, to: target, fileManager: taker, acrossDrives: true)
        XCTAssertEqual(try names(in: target.deletingLastPathComponent()), ["Song.flac"])
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        let name = try XCTUnwrap(taker.namesOfCopies.first)
        XCTAssertTrue(SafeTagWriter.isAtomicTempFileName(name), name)
        XCTAssertFalse(AudioFormat.directDistributionSupportedExtensions.contains((name as NSString).pathExtension), name)
    }

    #if canImport(Darwin)
    /// The copy of a locked song is locked too. It stayed on the other drive, invisible and as large as the song.
    func testLockedSongLeavesNoCopyOnTheOtherDrive() throws {
        let source = folder.appendingPathComponent("Song.flac"), other = folder.appendingPathComponent("Other")
        try Data("music".utf8).write(to: source)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try fm.setAttributes([.immutable: true], ofItemAtPath: source.path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: source.path) }
        XCTAssertThrowsError(try FileOrganizer.moveItemSafely(
            from: source, to: other.appendingPathComponent("Song.flac"), fileManager: fm, acrossDrives: true
        ))
        XCTAssertEqual(try names(in: other), [])
        XCTAssertEqual(try Data(contentsOf: source), Data("music".utf8))
    }
    #endif

    // MARK: - Links

    private func flac(padding: Int, comments: [String] = []) -> Data {
        var info = Data(count: 34)
        info.replaceSubrange(10..<18, with: [0x0A, 0xC4, 0x42, 0xF0, 0x00, 0x00, 0xAC, 0x44])
        var tags = TestAudioFixtures.uint32LE(0) + TestAudioFixtures.uint32LE(UInt32(comments.count))
        for comment in comments { tags += TestAudioFixtures.uint32LE(UInt32(comment.utf8.count)) + Data(comment.utf8) }
        func block(_ type: UInt32, _ content: Data) -> Data { TestAudioFixtures.uint32BE(type << 24 | UInt32(content.count)) + content }
        return Data("fLaC".utf8) + block(0, info) + block(4, tags) + block(0x81, Data(count: padding)) + Data([0xFF, 0xF8]) + Data(repeating: 7, count: 4000)
    }

    /// The library can hold the path of a link, for example from the library of another program.
    func testEditThroughALinkChangesTheSongAndCanBeUndone() throws {
        for (name, padding) in [("InPlace.flac", 4096), ("Rewritten.flac", 0), ("Sine.wav", 0)] {
            for mode in [TagBackupMode.tagRegionOnly, .fullFile] {
                let home = folder.appendingPathComponent("\(name)-\(mode.rawValue)")
                try fm.createDirectory(at: home.appendingPathComponent("Real"), withIntermediateDirectories: true)
                let song = home.appendingPathComponent("Real/" + name), link = home.appendingPathComponent(name)
                if name.hasSuffix("wav") {
                    try TestAudioFixtures.writeSineWAV(to: song, durationSeconds: 0.2)
                } else {
                    try flac(padding: padding).write(to: song)
                }
                try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "Real/" + name)
                let before = try Data(contentsOf: song)

                let writer = SafeTagWriter(snapshotDirectory: home.appendingPathComponent("Backups"), backupMode: mode)
                var track = try MetadataIO.readTrack(at: link).track
                track.title = "New title"
                let edit = try writer.writeTracks([track], policy: .canWriteTags, operationName: "Edit")
                XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link.path), "Real/" + name, "\(name) \(mode)")
                XCTAssertEqual(try MetadataIO.readTrack(at: song).track.title, "New title", "\(name) \(mode)")
                let restored = try writer.restoreTransaction(edit, policy: .canWriteTags)
                XCTAssertEqual(try Data(contentsOf: song), before, "\(name) \(mode)")
                XCTAssertEqual(restored.map(\.filePath), [link.path])
                XCTAssertEqual(try names(in: home), ["Backups", "Real", name].sorted())
            }
        }
    }

    // MARK: - Values

    /// "/12" is what programs write that know how many songs there are but not which one this is.
    func testTotalWithoutNumberIsNoNumber() {
        XCTAssertNil(TagParseHelpers.parsePair("/12").0)
        XCTAssertEqual(TagParseHelpers.parsePair("/12").1, 12)
        XCTAssertEqual(TagParseHelpers.parsePair("3/12").0, 3)
        XCTAssertEqual(TagParseHelpers.parsePair("3/").0, 3)
        XCTAssertNil(TagParseHelpers.parsePair("3/").1)
        XCTAssertEqual(TagParseHelpers.parsePair("3").0, 3)
        XCTAssertTrue(TagParseHelpers.isUnreadableNumber("A1"))
        XCTAssertTrue(TagParseHelpers.isUnreadableNumber("/"))
    }

    /// Other programs write a list "ARTISTS" beside the artist into a FLAC. A copy as M4A took its artist from there, so an
    /// artist that was corrected in the library came back wrong.
    func testCopyAsM4AKeepsTheArtistOfTheSong() throws {
        let song = folder.appendingPathComponent("Song.flac"), copy = folder.appendingPathComponent("Song.m4a")
        try flac(padding: 0, comments: ["ARTIST=Corrected", "ARTISTS=Wrong", "ARTISTS=Also wrong", "LANGUAGE=eng"]).write(to: song)
        func box(_ type: String, _ content: Data) -> Data { MP4TagCodec.buildBox(type: type, payload: content) }
        var header = Data(count: 100)
        header.replaceSubrange(12..<20, with: [0, 0, 3, 0xE8, 0, 0, 0x13, 0x88])
        let empty = box("ftyp", Data("M4A \u{0}\u{0}\u{0}\u{0}M4A isom".utf8)) + box("moov", box("mvhd", header)) + box("mdat", Data(count: 64))
        try empty.write(to: copy)
        var track = try MetadataIO.readTrack(at: song).track
        track.filePath = copy.path
        let written = try MetadataIO.serializeUpdatedFile(originalData: empty, fileExtension: "m4a", track: track, artworks: [])
        try written.write(to: copy)
        let found = try MetadataIO.readTrack(at: copy).track
        XCTAssertEqual(found.artists, ["Corrected"])
        XCTAssertEqual(found.customFields["LANGUAGE"], ["eng"])
    }

    // MARK: - Songs that count as one

    /// Both sides of a record can begin with number 1. With one identity for both, only one of them came into the library.
    func testSongsWithTheSameNumberInTwoFilesOfACueSheetAreTwoSongs() throws {
        for side in ["A", "B"] {
            try TestAudioFixtures.writeSineWAV(to: folder.appendingPathComponent("Side \(side).wav"), durationSeconds: 2)
        }
        let text = ["A", "B"].map { side in
            "FILE \"Side \(side).wav\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"\(side)1\"\n    INDEX 01 00:00:00\n"
                + "  TRACK 02 AUDIO\n    TITLE \"\(side)2\"\n    INDEX 01 00:01:00\n"
        }.joined()
        let sheet = folder.appendingPathComponent("Record.cue")
        try text.write(to: sheet, atomically: true, encoding: .utf8)
        let songs = try CueSheetEngine.expandToVirtualTracks(CueSheetEngine.parse(url: sheet), audioURL: folder)
        XCTAssertEqual(songs.map(\.title), ["A1", "A2", "B1", "B2"])
        XCTAssertEqual(Set(songs.map(\.id)).count, 4)
        // The songs that libraries already have keep their identity.
        XCTAssertEqual(songs.suffix(2).map(\.id), [1, 2].map { CueSheetEngine.deterministicTrackID(cueSheetPath: sheet.path, cueTrackNumber: $0) })
        XCTAssertEqual(songs.map(\.id), try CueSheetEngine.expandToVirtualTracks(CueSheetEngine.parse(url: sheet), audioURL: folder).map(\.id))
    }

    /// A song of unknown length was taken for a copy of the short and the long version, and those then for copies of each other.
    func testSongOfUnknownLengthDoesNotTieTwoVersionsTogether() {
        let songs = [0.0, 180, 181, 720].map { Track(filePath: "/x/\($0).mp3", durationSeconds: $0, title: "Song", artists: ["Band"]) }
        let groups = DuplicateFinder.findDuplicates(tracks: songs, method: .tags)
        XCTAssertEqual(groups.map { Set($0.trackIDs) }, [Set(songs.prefix(3).map(\.id))])
    }
}

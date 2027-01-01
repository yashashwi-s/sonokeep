import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class UndoOnReplacedSongTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws { tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "UndoOnReplacedSong") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tempDir) }

    /// The song was ripped again under the same name. Undo of an edit from before put the old header in front of the new
    /// sound, and the song could not be played any more.
    func testUndoNeverTouchesASongThatWasReplacedSince() throws {
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("replaced_snaps", isDirectory: true))
        for ending in ["wav", "dsf", "flac"] {
            let song = tempDir.appendingPathComponent("song.\(ending)")
            let other = tempDir.appendingPathComponent("other.\(ending)")
            switch ending {
            case "wav":
                try TestAudioFixtures.writeSineWAV(to: song, durationSeconds: 0.3)
                try TestAudioFixtures.writeSineWAV(to: other, frequenciesHz: [880], sampleRate: 48000, channels: 1, durationSeconds: 0.7)
            case "dsf":
                try TestAudioFixtures.writeSyntheticDSF(to: song)
                var bytes = try Data(contentsOf: song)
                bytes[bytes.startIndex + 200] ^= 0xFF
                try bytes.write(to: other)
            default:
                for (url, checksum) in [(song, UInt8(1)), (other, UInt8(2))] {
                    // STREAMINFO: 44.1 kHz, stereo, 16 bit, and the checksum of the music at its end.
                    let info = Data([16, 0, 16, 0]) + Data(count: 6) + Data([0x0A, 0xC4, 0x42, 0xF0, 0, 0, 0x10, 0]) + Data(repeating: checksum, count: 16)
                    let music = Data([0xFF, 0xF8, 0x69, 0x18]) + Data(repeating: checksum, count: 500)
                    try (Data("fLaC".utf8) + Data([0x80, 0, 0, 34]) + info + music).write(to: url)
                }
            }
            let before = try Data(contentsOf: song)
            var edited = try MetadataIO.readTrack(at: song).track
            edited.title = "New Title"
            let transaction = try writer.writeTracks([edited], policy: .canWriteTags, operationName: "Edit Title")
            let after = try Data(contentsOf: song)

            let replacement = try Data(contentsOf: other)
            try replacement.write(to: song)
            let result = try writer.restoreTransactionCollectingErrors(transaction, policy: .canWriteTags)
            XCTAssertEqual(result.errors.count, 1, ending)
            XCTAssertTrue(result.isFinal, "Trying again cannot help: \(ending)")
            XCTAssertEqual(try Data(contentsOf: song), replacement, "\(ending) is not the song of the edit")

            // The song of the edit gets everything back.
            try after.write(to: song)
            XCTAssertEqual(try writer.restoreTransactionCollectingErrors(transaction, policy: .canWriteTags).errors, [], ending)
            XCTAssertEqual(try Data(contentsOf: song), before, ending)

            // A deleted song is no reason to try again, a drive that is away is one.
            try FileManager.default.removeItem(at: song)
            XCTAssertTrue(try writer.restoreTransactionCollectingErrors(transaction, policy: .canWriteTags).isFinal)
            var away = transaction
            away.snapshots[0].filePath = "/Volumes/Not Connected/song.\(ending)"
            XCTAssertFalse(try writer.restoreTransactionCollectingErrors(away, policy: .canWriteTags).isFinal)
            var movedAway = transaction
            movedAway.fileMoves = [FileMoveRecord(trackID: edited.id, sourcePath: song.path, destinationPath: "/Volumes/Not Connected/song.\(ending)")]
            XCTAssertFalse(try writer.restoreTransactionCollectingErrors(movedAway, policy: .canWriteTags).isFinal)
        }
    }

    func testMoveUndoRefusesWhenDestinationDriveIsAwayAndNewFileOccupiesOriginalPath() throws {
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("moved_away_snaps", isDirectory: true))
        let originalURL = tempDir.appendingPathComponent("01 Track.wav")
        let awayDestination = "/Volumes/Not Connected/01 Track.wav"

        // A brand-new unrelated file now occupies the original path while the moved song's external drive is away.
        try TestAudioFixtures.writeSineWAV(to: originalURL, durationSeconds: 0.25)
        let colliderBytes = try Data(contentsOf: originalURL)

        let originalTrack = Track(
            filePath: originalURL.path,
            format: .wav,
            title: "Original Moved Song",
            artists: ["Original Artist"],
            album: "Original Album"
        )
        let txID = UUID()
        let snapshot = TagSnapshot(
            transactionID: txID,
            trackID: originalTrack.id,
            filePath: originalURL.path,
            operationName: "Rename / Move Files",
            previousTrack: originalTrack,
            rawTagBackupPath: nil
        )
        let moveTx = TagEditTransaction(
            id: txID,
            operationName: "Rename / Move Files (1)",
            snapshots: [snapshot],
            fileMoves: [FileMoveRecord(trackID: originalTrack.id, sourcePath: originalURL.path, destinationPath: awayDestination)],
            writePolicyAtCommit: .canWriteTags,
            modifiedFilesOnDisk: true
        )

        let result = try writer.restoreTransactionCollectingErrors(moveTx, policy: .canWriteTags)
        XCTAssertFalse(result.isFinal, "Undo must remain retryable while destination drive is disconnected")
        XCTAssertFalse(result.errors.isEmpty, "Undo must report an error when destination drive is disconnected")
        XCTAssertTrue(result.errors.allSatisfy { $0.contains(awayDestination) }, "It names the place that is missing, not the file that is there")
        XCTAssertTrue(result.restoredTracks.isEmpty, "Track must not be reported restored while its file is still on the missing drive")
        XCTAssertEqual(try Data(contentsOf: originalURL), colliderBytes, "Unrelated file at original path must remain untouched")
    }

    /// The song is there, only its old place cannot be made. One message says so, and none calls the song missing.
    func testAMoveThatCannotGoBackDoesNotCallTheSongMissing() throws {
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("no_way_back_snaps", isDirectory: true))
        let current = tempDir.appendingPathComponent("here.wav")
        try TestAudioFixtures.writeSineWAV(to: current, durationSeconds: 0.25)
        let blocker = tempDir.appendingPathComponent("blocker")
        try Data([1]).write(to: blocker)
        let original = blocker.appendingPathComponent("song.wav")
        let track = Track(filePath: original.path, format: .wav, title: "Song", artists: ["Artist"], album: "Album")
        let txID = UUID()
        let moveTx = TagEditTransaction(
            id: txID,
            operationName: "Rename / Move Files (1)",
            snapshots: [TagSnapshot(
                transactionID: txID, trackID: track.id, filePath: original.path,
                operationName: "Rename / Move Files", previousTrack: track, rawTagBackupPath: nil
            )],
            fileMoves: [FileMoveRecord(trackID: track.id, sourcePath: original.path, destinationPath: current.path)],
            writePolicyAtCommit: .canWriteTags,
            modifiedFilesOnDisk: true
        )

        let result = try writer.restoreTransactionCollectingErrors(moveTx, policy: .canWriteTags)
        XCTAssertFalse(result.isFinal)
        XCTAssertEqual(result.errors.count, 1, "\(result.errors)")
        XCTAssertTrue(result.restoredTracks.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: current.path))
    }

    /// A music folder in order by pattern: the first song makes room for the second one, which gets its old name. Undo put the
    /// files back and then pointed both songs at the same one.
    func testUndoOfSongsThatTookEachOthersNames() throws {
        let music = tempDir.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        var songs: [Track] = [], sounds: [Data] = [], moves: [FileMoveRecord] = []
        for number in 1...3 {
            let file = music.appendingPathComponent("0\(number + 1) Interlude.wav")
            try TestAudioFixtures.writeSineWAV(to: file, durationSeconds: 0.1 * Double(number))
            sounds.append(try Data(contentsOf: file))
            songs.append(Track(filePath: file.path, format: .wav, title: "Interlude", trackNumber: number))
        }
        // One song after the other, as the scan does it.
        for song in songs {
            moves += try FileOrganizer.executeMoves(
                FileOrganizer.previewOrganize(tracks: [song], rootDirectory: music, pattern: "%track:02d% %title%"), preserveAlbumSidecars: false
            )
        }
        XCTAssertEqual(moves.map { URL(fileURLWithPath: $0.destinationPath).lastPathComponent }, ["01 Interlude.wav", "02 Interlude.wav", "03 Interlude.wav"])

        let id = UUID()
        let transaction = TagEditTransaction(
            id: id, operationName: "Organize by Pattern",
            snapshots: songs.map {
                TagSnapshot(transactionID: id, trackID: $0.id, filePath: $0.filePath, operationName: "Organize by Pattern", previousTrack: $0)
            },
            fileMoves: moves, writePolicyAtCommit: .canWriteTags, modifiedFilesOnDisk: true
        )
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("chain_snaps", isDirectory: true))
        let result = try writer.restoreTransactionCollectingErrors(transaction, policy: .canWriteTags)
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(result.restoredTracks.map(\.id), songs.map(\.id))
        XCTAssertEqual(result.restoredTracks.map(\.filePath), songs.map(\.filePath))
        XCTAssertEqual(try songs.map { try Data(contentsOf: URL(fileURLWithPath: $0.filePath)) }, sounds)
    }

    /// The first try could not bring one song back, or the app ended before the library was saved. The next try took the songs
    /// that were back already for those that had their places before, and moved them on.
    func testUndoTriedAgainLeavesSongsThatAreBackAlready() throws {
        let fm = FileManager.default
        let snapshots = tempDir.appendingPathComponent("again_snaps", isDirectory: true)
        let inbox = tempDir.appendingPathComponent("Inbox", isDirectory: true), music = tempDir.appendingPathComponent("Music", isDirectory: true)
        for folder in [inbox, music] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let places = [(inbox, "1", "1"), (music, "3", "2"), (music, "4", "3"), (music, "5", "4")].map {
            (old: $0.0.appendingPathComponent($0.1 + ".wav"), new: music.appendingPathComponent($0.2 + ".wav"))
        }
        var songs: [Track] = [], sounds: [Data] = []
        for (number, place) in places.enumerated() {
            try TestAudioFixtures.writeSineWAV(to: place.old, durationSeconds: 0.1 * Double(number + 1))
            sounds.append(try Data(contentsOf: place.old))
            songs.append(Track(filePath: place.old.path, format: .wav, title: "\(number)"))
            try fm.moveItem(at: place.old, to: place.new)
        }
        let id = UUID()
        let transaction = TagEditTransaction(
            id: id, operationName: "Organize by Pattern",
            snapshots: songs.map { TagSnapshot(transactionID: id, trackID: $0.id, filePath: $0.filePath, operationName: "Move", previousTrack: $0) },
            fileMoves: zip(songs, places).map { FileMoveRecord(trackID: $0.id, sourcePath: $1.old.path, destinationPath: $1.new.path) },
            writePolicyAtCommit: .canWriteTags, modifiedFilesOnDisk: true
        )
        /// As after a new start of the app.
        func undo() throws -> RestoreTransactionResult {
            try SafeTagWriter(snapshotDirectory: snapshots).restoreTransactionCollectingErrors(transaction, policy: .canWriteTags)
        }

        // A file stands where the folder of the first song was, and a new song has the old name of the last one.
        try fm.removeItem(at: inbox)
        try Data("in the way".utf8).write(to: inbox)
        try sounds[0].write(to: places[3].old)
        let last = music.appendingPathComponent("5 (restored).wav").path
        let first = try undo()
        XCTAssertFalse(first.isFinal)
        XCTAssertEqual(first.restoredTracks.map(\.filePath), [places[1].old.path, places[2].old.path, last])

        try fm.removeItem(at: inbox)
        // The third time is for an app that ended before the library was saved.
        for _ in 2...3 {
            let again = try undo()
            XCTAssertEqual(again.errors, [])
            XCTAssertEqual(again.restoredTracks.map(\.id), songs.map(\.id))
            XCTAssertEqual(again.restoredTracks.map(\.filePath), places.prefix(3).map(\.old.path) + [last])
            XCTAssertEqual(try again.restoredTracks.map { try Data(contentsOf: URL(fileURLWithPath: $0.filePath)) }, sounds)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: music.path).sorted(), ["3.wav", "4.wav", "5 (restored).wav", "5.wav"])
        }

        // A song that was deleted since does not get the file of the next one.
        try fm.removeItem(at: places[1].old)
        XCTAssertEqual(try undo().restoredTracks.map(\.id), [songs[0].id, songs[2].id, songs[3].id])

        SafeTagWriter(snapshotDirectory: snapshots).markTransactionRestored(id)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: snapshots.path), [], "Nothing is left once the library is saved")
    }

    #if canImport(Darwin)
    /// Locked in the Finder: the edit is refused, and no hidden copy of the song stays behind.
    func testAnEditOfALockedSongLeavesNothingBehind() throws {
        let song = tempDir.appendingPathComponent("locked.flac")
        let info = Data([16, 0, 16, 0]) + Data(count: 6) + Data([0x0A, 0xC4, 0x42, 0xF0, 0, 0, 0x10, 0]) + Data(count: 16)
        let blocks = Data([0, 0, 0, 34]) + info + Data([0x81, 0, 16, 0]) + Data(count: 4096)
        try (Data("fLaC".utf8) + blocks + Data([0xFF, 0xF8, 0x69, 0x18]) + Data(count: 500)).write(to: song)
        let before = try Data(contentsOf: song)
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps", isDirectory: true))
        var track = try MetadataIO.readTrack(at: song).track
        track.title = "New Title"

        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: song.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: song.path) }
        XCTAssertThrowsError(try writer.writeTracks([track], policy: .canWriteTags, operationName: "Edit Title"))
        XCTAssertEqual(try Data(contentsOf: song), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: tempDir.path).sorted(), ["locked.flac", "snaps"])
    }
    #endif
}

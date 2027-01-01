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

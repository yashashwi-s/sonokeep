import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Some songs cannot be put together again from their old header, so a copy of the whole file is kept. Bringing that copy
/// back must not take back what came after the edit, and neither must an undo whose backup is no longer there.
final class UndoOfOldAndWholeBackupsTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws { tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "WholeBackups") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tempDir) }

    private func picture(_ text: String) -> EmbeddedArtwork {
        EmbeddedArtwork(kind: .frontCover, mimeType: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(text.utf8))
    }

    private static func box(_ type: String, _ payload: Data) -> Data {
        TestAudioFixtures.uint32BE(UInt32(payload.count + 8)) + Data(type.utf8) + payload
    }

    /// An M4A whose sound stands in two boxes, with room for the tags.
    private func writeM4A(_ sound: [UInt8], to url: URL) throws {
        let box = Self.box
        let head = box("ftyp", Data("M4A ".utf8) + Data(count: 4) + Data("M4A isom".utf8)) + box("moov", box("mvhd", Data(count: 100)))
        let music = sound.reduce(into: Data()) { $0 += box("mdat", Data(repeating: $1, count: 300)) }
        try (head + box("free", Data(count: 4_000)) + music).write(to: url)
    }

    /// The bytes of the boxes with the sound, found without the code of the app.
    private func sound(of url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        var place = 0, found = Data()
        while place + 8 <= data.count {
            let size = data[place..<(place + 4)].reduce(0) { $0 << 8 | Int($1) }
            guard size >= 8 else { break }
            if data[(place + 4)..<(place + 8)].elementsEqual("mdat".utf8) { found += data[(place + 8)..<(place + size)] }
            place += size
        }
        return found
    }

    private func edit(
        _ url: URL, with writer: SafeTagWriter, artworks: [EmbeddedArtwork]? = nil, _ change: (inout Track) -> Void
    ) throws -> (TagEditTransaction, after: Track) {
        let before = try MetadataIO.readTrack(at: url).track
        var after = before
        change(&after)
        let transaction = try writer.writeTracks(
            [after], baseTracksByID: [before.id: before], artworksByTrackID: artworks.map { [before.id: $0] } ?? [:],
            policy: .canWriteTags, operationName: "Edit"
        )
        var edited = try MetadataIO.readTrack(at: url).track
        edited.id = before.id
        return (transaction, edited)
    }

    func testUndoFromAWholeCopyLeavesNewSoundAndLaterEditsAlone() throws {
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps", isDirectory: true))
        let url = tempDir.appendingPathComponent("two parts.m4a")
        try writeM4A([1, 2], to: url)
        let start = try Data(contentsOf: url)
        let (first, _) = try edit(url, with: writer, artworks: [picture("new")]) { $0.title = "Title 1" }
        XCTAssertEqual(first.snapshots.compactMap(\.rawTagBackupPath).map { ($0 as NSString).pathExtension }, ["m4a"], "a whole copy")

        // Nothing came after it: every byte comes back.
        let after = try Data(contentsOf: url)
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(first, policy: .canWriteTags).errors, [])
        XCTAssertEqual(try Data(contentsOf: url), start)

        // A later edit of something else stays.
        try after.write(to: url)
        let (second, _) = try edit(url, with: writer) { $0.album = "Album 2" }
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(first, policy: .canWriteTags).errors, [])
        var (now, pictures) = try MetadataIO.readTrack(at: url)
        XCTAssertNotEqual(now.title, "Title 1")
        XCTAssertEqual(now.album, "Album 2")
        XCTAssertEqual(pictures.count, 0)
        XCTAssertEqual(try sound(of: url), Data(repeating: 1, count: 300) + Data(repeating: 2, count: 300))
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(second, policy: .canWriteTags).errors, [])
        XCTAssertNotEqual(try MetadataIO.readTrack(at: url).track.album, "Album 2")

        // The song was replaced, or its loudness changed for good: the new sound stays, only the tags go back.
        try writeM4A([7, 8, 9], to: url)
        _ = try edit(url, with: SafeTagWriter(backupMode: .none)) { $0.title = "Title 1"; $0.artists = ["New Artist"] }
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(first, policy: .canWriteTags).errors, [])
        now = try MetadataIO.readTrack(at: url).track
        XCTAssertNotEqual(now.title, "Title 1")
        XCTAssertEqual(now.artists, ["New Artist"])
        XCTAssertEqual(try sound(of: url), Data([7, 8, 9].flatMap { [UInt8](repeating: $0, count: 300) }))
    }

    /// Backups of version 1.0 say nothing about the edit. They come back only over the sound they belong to.
    func testAWholeCopyOfVersionOneNeverReplacesOtherSound() throws {
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps", isDirectory: true))
        let url = tempDir.appendingPathComponent("old.m4a")
        try writeM4A([1, 2], to: url)
        let start = try Data(contentsOf: url)
        let (first, _) = try edit(url, with: writer) { $0.title = "Title 1" }
        let backup = try XCTUnwrap(first.snapshots.first?.rawTagBackupPath.map { URL(fileURLWithPath: $0) })
        for file in try FileManager.default.contentsOfDirectory(at: backup.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        where file.pathExtension == "sktagnote" { try FileManager.default.removeItem(at: file) }
        let after = try Data(contentsOf: url)

        try writeM4A([5, 6], to: url)
        let replacement = try Data(contentsOf: url)
        let result = try writer.restoreTransactionCollectingErrors(first, policy: .canWriteTags)
        XCTAssertEqual(result.errors.count, 1)
        XCTAssertTrue(result.isFinal)
        XCTAssertEqual(try Data(contentsOf: url), replacement)

        try after.write(to: url)
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(first, policy: .canWriteTags).errors, [])
        XCTAssertEqual(try Data(contentsOf: url), start)
    }

    /// Only the backups of the last 50 edits are kept, but the list shows 100.
    func testUndoWithoutItsBackupKeepsLaterEditsAndSaysThatTheCoverStays() throws {
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps", isDirectory: true))
        let url = tempDir.appendingPathComponent("song.wav")
        try TestAudioFixtures.writeSineWAV(to: url, durationSeconds: 0.3)
        _ = try edit(url, with: writer, artworks: [picture("old")]) { $0.title = "Title 0"; $0.album = "Album 0" }
        let (first, edited) = try edit(url, with: writer, artworks: [picture("new")]) { $0.title = "Title 1" }
        _ = try edit(url, with: writer) { $0.album = "Album 1"; $0.genres = ["Jazz"] }
        XCTAssertGreaterThan(writer.pruneSnapshots(keepingRecentTransactions: 0), 0)

        let id = try XCTUnwrap(first.snapshots.first?.trackID)
        let result = try writer.restoreTransactionCollectingErrors(first, policy: .canWriteTags, editedTracks: [id: edited])
        XCTAssertEqual(result.errors.count, 1, "the cover could not come back")
        XCTAssertTrue(result.isFinal)
        let (now, pictures) = try MetadataIO.readTrack(at: url)
        XCTAssertEqual(now.title, "Title 0")
        XCTAssertEqual(now.album, "Album 1")
        XCTAssertEqual(now.genres, ["Jazz"])
        XCTAssertEqual(pictures.map(\.data), [picture("new").data])
    }

    /// The raw tag page edits single frames, some of which no field of a song holds.
    func testUndoOfARawEditKeepsLaterEdits() throws {
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps", isDirectory: true))
        let url = tempDir.appendingPathComponent("song.flac")
        let info = Data([16, 0, 16, 0]) + Data(count: 6) + Data([0x0A, 0xC4, 0x42, 0xF0, 0, 0, 0x10, 0]) + Data(count: 16)
        let music = Data([0xFF, 0xF8, 0x69, 0x18]) + Data(repeating: 3, count: 500)
        try (Data("fLaC".utf8) + Data([0x80, 0, 0, 34]) + info + music).write(to: url)
        _ = try edit(url, with: writer) { $0.title = "Title 0"; $0.album = "Album 0"; $0.customFields["ODD FIELD"] = ["old"] }
        let start = try Data(contentsOf: url)
        let raw = try RawTagInspectorCodec.applySafeChanges(
            to: MetadataIO.readTrack(at: url).track, changes: [
                RawTagStagedChange(kind: .modify, frameIdentifier: "ODD FIELD", beforeValue: "old", afterValue: "raw")
            ], safeTagWriter: writer, policy: .canWriteTags
        )
        XCTAssertEqual(try MetadataIO.readTrack(at: url).track.customFields["ODD FIELD"], ["raw"])
        let after = try Data(contentsOf: url)
        _ = try edit(url, with: writer) { $0.album = "Album 1" }
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(raw.transaction, policy: .canWriteTags).errors, [])
        let now = try MetadataIO.readTrack(at: url).track
        XCTAssertEqual(now.customFields["ODD FIELD"], ["old"])
        XCTAssertEqual(now.album, "Album 1")
        XCTAssertEqual(try Data(contentsOf: url).suffix(music.count), music)

        try after.write(to: url)
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(raw.transaction, policy: .canWriteTags).errors, [])
        XCTAssertEqual(try Data(contentsOf: url), start)
    }
}

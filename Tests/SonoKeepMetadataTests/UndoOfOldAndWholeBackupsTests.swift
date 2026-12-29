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
        let (now, pictures) = try MetadataIO.readTrack(at: url)
        XCTAssertNotEqual(now.title, "Title 1")
        XCTAssertEqual(now.album, "Album 2")
        XCTAssertEqual(pictures.count, 0)
        XCTAssertEqual(try sound(of: url), Data(repeating: 1, count: 300) + Data(repeating: 2, count: 300))
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(second, policy: .canWriteTags).errors, [])
        XCTAssertNotEqual(try MetadataIO.readTrack(at: url).track.album, "Album 2")

        // The song was replaced, or its loudness changed for good: it is left as it is.
        try writeM4A([7, 8, 9], to: url)
        let replacement = try Data(contentsOf: url)
        XCTAssertEqual(try writer.restoreTransactionCollectingErrors(first, policy: .canWriteTags).errors.count, 1)
        XCTAssertEqual(try Data(contentsOf: url), replacement)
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

    /// Edits here and in another program, and their undos in any order, also after a restart. Each undo takes back what its
    /// edit wrote and nobody changed since, nothing else. The bytes of the sound never change.
    /// `SONOKEEP_UNDO_ROUNDS` runs more rounds.
    func testUndosInAnyOrder() throws {
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_UNDO_ROUNDS"].flatMap(Int.init) ?? 60
        let kinds = ["wav", "dsf", "ape", "flac", "mp3", "m4a"]
        let folder = tempDir.appendingPathComponent("snaps", isDirectory: true)
        for round in 0..<rounds {
            var random = RandomTagTests.Random(round + 900)
            let kind = kinds[round % kinds.count], url = tempDir.appendingPathComponent("\(round).\(kind)")
            var sounds: [Data] = []
            switch kind {
            case "wav": try TestAudioFixtures.writeSineWAV(to: url, durationSeconds: 0.05)
            case "dsf": try TestAudioFixtures.writeSyntheticDSF(to: url)
            case "ape": try TestAudioFixtures.writeSyntheticAPE(to: url)
            case "flac":
                let info = Data([16, 0, 16, 0]) + Data(count: 6) + Data([0x0A, 0xC4, 0x42, 0xF0, 0, 0, 0x10, 0]) + Data(count: 16)
                sounds = [Data([0xFF, 0xF8, 0x69, 0x18]) + Data(repeating: 9, count: 500)]
                try (Data("fLaC".utf8) + Data([0x80, 0, 0, 34]) + info + sounds[0]).write(to: url)
            case "mp3":
                sounds = [Data((0..<4).map { _ in Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413) }.joined())]
                try sounds[0].write(to: url)
            default:
                try writeM4A(random.chance(50) ? [1, 2] : [3], to: url)
            }
            if kind == "wav" {
                let bytes = try Data(contentsOf: url)
                sounds = [bytes.suffix(from: try XCTUnwrap(bytes.range(of: Data("data".utf8))).upperBound + 4)]
            }
            struct State: Equatable { var title = "", album = "", comment = "", genre = "", picture = "" }
            func state() throws -> State {
                let (track, pictures) = try MetadataIO.readTrack(at: url)
                return State(
                    title: track.title, album: track.album, comment: track.comment ?? "", genre: track.genres.first ?? "",
                    picture: pictures.first.map { String(decoding: $0.data.dropFirst(8), as: UTF8.self) } ?? ""
                )
            }
            var steps: [(transaction: TagEditTransaction, before: State, after: State)] = []
            var story: [String] = []
            for _ in 0..<(4 + random.below(9)) {
                let now = try state()
                // A restart in between: everything comes from the disk again.
                let writer = SafeTagWriter(snapshotDirectory: folder)
                if !steps.isEmpty, random.chance(40) {
                    let step = steps.remove(at: random.below(steps.count))
                    story.append("undo of \(step.after)")
                    let kept = try XCTUnwrap(writer.loadPersistedTransaction(id: step.transaction.id))
                    XCTAssertEqual(try writer.restoreTransactionCollectingErrors(kept, policy: .canWriteTags).errors, [])
                    var expected = now
                    for field in [\State.title, \.album, \.comment, \.genre, \.picture]
                    where step.before[keyPath: field] != step.after[keyPath: field] && now[keyPath: field] == step.after[keyPath: field] {
                        expected[keyPath: field] = step.before[keyPath: field]
                    }
                    XCTAssertEqual(try state(), expected, "round \(round), \(kind): \(story)")
                } else {
                    let cover = random.chance(30) ? [picture("p\(random.below(3))")] : random.chance(10) ? [] : nil
                    let value = "v\(random.below(4))", field = random.below(4), isElsewhere = random.chance(30)
                    func change(_ track: inout Track) {
                        switch field {
                        case 0: track.title = value
                        case 1: track.album = value
                        case 2: track.comment = value
                        default: track.genres = [value]
                        }
                    }
                    if isElsewhere {
                        _ = try edit(url, with: SafeTagWriter(snapshotDirectory: folder, backupMode: .none), artworks: cover, change)
                    } else {
                        let transaction = try edit(url, with: writer, artworks: cover, change).0
                        steps.append((transaction, now, try state()))
                    }
                    story.append("\(isElsewhere ? "elsewhere" : "edit") \(try state())")
                }
                let bytes = try Data(contentsOf: url)
                for sound in sounds { XCTAssertNotNil(bytes.range(of: sound), "round \(round), \(kind): \(story)") }
            }
            try FileManager.default.removeItem(at: folder)
            if testRun?.failureCount ?? 0 > 5 { return }
        }
    }
}

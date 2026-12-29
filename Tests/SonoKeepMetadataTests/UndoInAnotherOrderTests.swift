import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// The list of snapshots lets any edit be undone, not only the last one. Later edits of the same song have to stay.
final class UndoInAnotherOrderTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws { tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "UndoOrder") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tempDir) }

    private func picture(_ text: String) -> EmbeddedArtwork {
        EmbeddedArtwork(kind: .frontCover, mimeType: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(text.utf8))
    }

    /// One song of each kind of container.
    private func songs() throws -> [URL] {
        let wav = tempDir.appendingPathComponent("a.wav"), dsf = tempDir.appendingPathComponent("b.dsf")
        let ape = tempDir.appendingPathComponent("c.ape"), flac = tempDir.appendingPathComponent("d.flac"), mp3 = tempDir.appendingPathComponent("e.mp3")
        try TestAudioFixtures.writeSineWAV(to: wav, durationSeconds: 0.3)
        try TestAudioFixtures.writeSyntheticDSF(to: dsf)
        try TestAudioFixtures.writeSyntheticAPE(to: ape)
        let info = Data([16, 0, 16, 0]) + Data(count: 6) + Data([0x0A, 0xC4, 0x42, 0xF0, 0, 0, 0x10, 0]) + Data(count: 16)
        try (Data("fLaC".utf8) + Data([0x80, 0, 0, 34]) + info + Data([0xFF, 0xF8, 0x69, 0x18]) + Data(count: 500)).write(to: flac)
        try Data((0..<4).map { _ in Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413) }.joined()).write(to: mp3)
        return [wav, dsf, ape, flac, mp3]
    }

    func testAnOlderEditIsUndoneAndTheNewerOneStays() throws {
        let writer = SafeTagWriter(snapshotDirectory: tempDir.appendingPathComponent("snaps", isDirectory: true))
        for url in try songs() {
            let name = url.lastPathComponent
            func edit(artworks: [EmbeddedArtwork]? = nil, _ change: (inout Track) -> Void) throws -> TagEditTransaction {
                let before = try MetadataIO.readTrack(at: url).track
                var after = before
                change(&after)
                return try writer.writeTracks(
                    [after], baseTracksByID: [before.id: before], artworksByTrackID: artworks.map { [before.id: $0] } ?? [:],
                    policy: .canWriteTags, operationName: "Edit"
                )
            }
            _ = try edit(artworks: [picture("old")]) { $0.title = "Title 0"; $0.album = "Album 0"; $0.comment = "Kept" }
            let start = try Data(contentsOf: url)
            let first = try edit(artworks: [picture("new")]) { $0.title = "Title 1" }
            let second = try edit { $0.album = "Album 1" }

            XCTAssertEqual(try writer.restoreTransactionCollectingErrors(first, policy: .canWriteTags).errors, [], name)
            var (now, pictures) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(now.title, "Title 0", name)
            XCTAssertEqual(now.album, "Album 1", "the later edit stays: \(name)")
            XCTAssertEqual(now.comment, "Kept", name)
            XCTAssertEqual(pictures.map(\.data), [picture("old").data], name)

            XCTAssertEqual(try writer.restoreTransactionCollectingErrors(second, policy: .canWriteTags).errors, [], name)
            (now, pictures) = try MetadataIO.readTrack(at: url)
            XCTAssertEqual(now.title, "Title 0", "the first edit does not come back: \(name)")
            XCTAssertEqual(now.album, "Album 0", name)
            XCTAssertEqual(pictures.map(\.data), [picture("old").data], name)

            // In the usual order every byte comes back, also when that was tried twice.
            try start.write(to: url)
            let third = try edit { $0.title = "Title 3" }
            let fourth = try edit(artworks: []) { $0.album = "Album 4" }
            for edit in [fourth, third, third] {
                XCTAssertEqual(try writer.restoreTransactionCollectingErrors(edit, policy: .canWriteTags).errors, [], name)
            }
            XCTAssertEqual(try Data(contentsOf: url), start, name)
        }
    }
}

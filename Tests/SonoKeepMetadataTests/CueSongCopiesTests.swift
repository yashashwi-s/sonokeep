import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// A mixtape of three songs from one CUE album held the album three times, and each file began with its first song.
final class CueSongCopiesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "CueSongs") }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testAMixtapeHoldsTheSongsAndNotTheAlbumForEachOfThem() async throws {
        let album = folder.appendingPathComponent("Album.wav"), other = folder.appendingPathComponent("Other.wav")
        try TestAudioFixtures.writeSineWAV(to: album, durationSeconds: 3)
        try TestAudioFixtures.writeSineWAV(to: other, durationSeconds: 1)
        func part(_ number: Int, from start: Double, to end: Double?) -> Track {
            Track(
                filePath: album.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 3, isLossless: true,
                cueSheetPath: folder.appendingPathComponent("Album.cue").path, cueTrackNumber: number,
                cueStartSeconds: start, cueEndSeconds: end, title: "Part \(number)", artists: ["Band"], album: "Album"
            )
        }
        let whole = Track(filePath: other.path, format: .wav, sampleRate: 44_100, bitDepth: 16, durationSeconds: 1, title: "Whole", artists: ["Band"])
        let cut = folder.appendingPathComponent("Cut", isDirectory: true)
        let songs = try await CueSongCopies.ownFiles(for: [part(1, from: 0, to: 1), whole, part(2, from: 1, to: nil)], in: cut)

        let request = DigitalMixtapeRequest(title: "Tape", tracks: songs)
        let tape = try DigitalMixtapeExporter.export(request, into: folder.appendingPathComponent("Out"))
        XCTAssertEqual(tape.copiedTracks.map(\.exportedFilename), ["01 - Band - Part 1.m4a", "02 - Band - Whole.wav", "03 - Band - Part 2.m4a"])
        for (copy, seconds) in zip(tape.copiedTracks, [1.0, 1.0, 2.0]) {
            let read = try MetadataIO.readTrack(at: copy.destinationURL).track
            XCTAssertEqual(read.durationSeconds, seconds, accuracy: 0.05, copy.exportedFilename)
        }
        XCTAssertEqual(songs[1], whole, "A song with a file of its own is copied as it is")
    }

    func testStoppingEndsTheCutting() async throws {
        let song = Track(filePath: "/none.flac", cueTrackNumber: 2, cueStartSeconds: 5, title: "Two")
        do {
            _ = try await CueSongCopies.ownFiles(for: [song], in: folder) { _ in throw CancellationError() }
            XCTFail("It went on")
        } catch is CancellationError {}
        let kept = try await CueSongCopies.ownFiles(for: [song], in: folder)
        XCTAssertEqual(kept, [song], "A song that can't be cut out stays as it is")
    }
}

import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Target: SonoKeepMetadataTests.
final class CueAndSilenceLeftoverTests: XCTestCase {
    /// A sheet kept in a folder of its own, with the album one folder above it. This worked at 9434ca84.
    func testASheetInASubfolderFindsTheAlbumAboveIt() throws {
        let album = try TestAudioFixtures.makeTempDirectory(prefix: "CueAbove")
        defer { try? FileManager.default.removeItem(at: album) }
        let sheets = album.appendingPathComponent("Cue", isDirectory: true)
        try FileManager.default.createDirectory(at: sheets, withIntermediateDirectories: true)
        try TestAudioFixtures.writeSineWAV(to: album.appendingPathComponent("Album.wav"), durationSeconds: 2.0)
        let sheetURL = sheets.appendingPathComponent("album.cue")
        let sheet = try CueSheetEngine.parse(text: """
        TITLE "Album"
        FILE "../Album.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Two"
            INDEX 01 00:01:00
        """, sheetPath: sheetURL.path)

        let files = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: sheetURL)
        XCTAssertEqual(files.map(\.lastPathComponent), ["Album.wav"])
        let audio = try XCTUnwrap(files.first)
        XCTAssertEqual(try CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audio).map(\.title), ["One", "Two"])
    }

    /// 4 minutes 33 seconds of silence, 24 bit, 96 kHz: 157,248,044 bytes, which zlib makes 152,852 (1029 to 1).
    func testALongSilentTrackIsNoArchiveBomb() {
        XCTAssertGreaterThanOrEqual(PureSwiftZipExtractor.maxSafeUncompressedBytes(forCompressedSize: 152_852), 157_248_044)
    }
}

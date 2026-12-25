import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// AAC without an MP4 around it was refused with "Invalid MP4", so a scan left such songs out.
final class RawAACTests: XCTestCase {
    /// Frames of 100 bytes, 44.1 kHz, two channels.
    private func sound(frames: Int) -> Data {
        var data = Data()
        for index in 0..<frames {
            data.append(contentsOf: [0xFF, 0xF1, 0x50, 0x80, UInt8(100 >> 3), UInt8(100 & 7) << 5 | 0x1F, 0xFC])
            data.append(Data(repeating: UInt8(index % 200), count: 93))
        }
        return data
    }

    private func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepRawAAC-\(UUID().uuidString).aac")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testRawAACIsReadWithAndWithoutTags() throws {
        var id3 = Data("ID3".utf8) + [3, 0, 0, 0, 0, 0, 16]
        id3 += Data("TIT2".utf8) + [0, 0, 0, 6, 0, 0, 0] + Data("Radio".utf8)
        for (data, title) in [(sound(frames: 5_000), ""), (id3 + sound(frames: 5_000), "Radio"), (sound(frames: 2_000) + Data(count: 50) + sound(frames: 3_000), "")] {
            let url = try write(data)
            let track = try MetadataIO.readTrack(at: url).track
            XCTAssertEqual(track.format, .aac)
            XCTAssertEqual(track.title, title)
            XCTAssertFalse(track.isCorrupt)
            XCTAssertEqual(track.sampleRate, 44_100)
            XCTAssertEqual(track.channels, 2)
            XCTAssertEqual(track.durationSeconds, 5_000 * 1_024 / 44_100, accuracy: 0.001)
            XCTAssertEqual(track.bitrateKbps, 34)
        }
    }

    func testOtherFilesNamedAACAreStillRefusedAndNothingIsWritten() throws {
        XCTAssertThrowsError(try MetadataIO.readTrack(at: try write(Data(repeating: 0x41, count: 5_000))))
        let data = sound(frames: 100)
        let url = try write(data)
        XCTAssertThrowsError(try MetadataIO.serializeUpdatedFile(
            originalData: data, fileExtension: "aac", track: Track(filePath: url.path, format: .aac), artworks: []
        )) { error in
            // Every other error would stop the tag edit of all chosen songs.
            guard case SonoKeepError.unsupportedFormat = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
}

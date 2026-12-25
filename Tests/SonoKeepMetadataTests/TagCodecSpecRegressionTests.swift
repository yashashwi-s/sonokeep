import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Regression tests covering spec-compliance and adversarial damaged-file edge cases
/// discovered by multi-format tag fuzzing.
final class TagCodecSpecRegressionTests: XCTestCase {

    // MARK: - Helpers

    private func joined(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }
    private func u32BE(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
    private func u32LE(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }
    private func u16LE(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    private func syncsafe32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 21) & 0x7F), UInt8((v >> 14) & 0x7F), UInt8((v >> 7) & 0x7F), UInt8(v & 0x7F)]
    }
    private func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }
    private func mp4Box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        joined(u32BE(UInt32(8 + payload.count)), Array(type.data(using: .isoLatin1)!), payload)
    }

    // MARK: - MP4 Deep Container Nesting Guard

    func testMP4DeeplyNestedContainerBoxesRejectWithoutStackOverflow() throws {
        var inner: [UInt8] = mp4Box("stco", joined([0, 0, 0, 0], u32BE(0)))
        for _ in 0..<2_000 {
            inner = mp4Box("trak", inner)
        }
        let ftyp = mp4Box("ftyp", joined(ascii("M4A "), u32BE(0), ascii("M4A ")))
        let mdat = mp4Box("mdat", [1, 2, 3, 4])
        let bomb = Data(joined(ftyp, mp4Box("moov", inner), mdat))

        XCTAssertThrowsError(try MP4TagCodec.validateContainerForRewrite(data: bomb))
        XCTAssertThrowsError(try MP4TagCodec.validateChunkOffsets(in: bomb))

        var track = Track(filePath: "/tmp/nested-bomb.m4a", format: .aac, title: "Updated")
        track.artists = ["Tester"]
        XCTAssertThrowsError(try MP4TagCodec.writeMP4(originalData: bomb, track: track, artworks: []))
    }
}

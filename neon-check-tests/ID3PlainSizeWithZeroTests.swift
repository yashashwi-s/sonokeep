import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Target: SonoKeepMetadataTests. For numbers 41 and 71.
/// ID3v2.4 frame sizes written as plain numbers, of which every byte is below 128. Both readings are possible then, and a zero
/// inside the frame must not pass for the end of the tag.
final class ID3PlainSizeWithZeroTests: XCTestCase {
    private func plain(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) } }
    private func syncsafe(_ value: Int) -> [UInt8] { [21, 14, 7, 0].map { UInt8((value >> $0) & 0x7F) } }

    private func frame(_ id: String, _ payload: [UInt8]) -> [UInt8] {
        var bytes = Array(id.utf8)
        bytes += plain(payload.count)
        bytes += [0, 0]
        bytes += payload
        return bytes
    }

    func testAZeroInsideALongFrameIsNotTheEndOfTheTag() throws {
        // Lyrics in UTF-16BE: 1 + 3 + 2 + 125 * 2 = 256 bytes. Read as syncsafe the size is 128, and byte 128 is a zero.
        var lyrics: [UInt8] = [2, 0x65, 0x6E, 0x67, 0, 0]
        for _ in 0..<125 { lyrics += [0, 0x61] }
        XCTAssertEqual(lyrics.count, 256)
        var body = frame("USLT", lyrics)
        body += frame("TIT2", Array("\u{3}Kept Title".utf8))
        body += frame("TPE1", Array("\u{3}Kept Artist".utf8))
        body += frame("PRIV", Array("com.example.keep\0data".utf8))
        var bytes: [UInt8] = [0x49, 0x44, 0x33, 4, 0, 0]
        bytes += syncsafe(body.count)
        bytes += body
        for _ in 0..<5 {
            bytes += [0xFF, 0xFB, 0x90, 0x00]
            bytes += [UInt8](repeating: 0xAA, count: 413)
        }
        let original = Data(bytes)
        let url = URL(fileURLWithPath: "/tmp/id3v24-plain-size.mp3")

        let (track, _) = try ID3TagCodec.readMP3(data: original, url: url)
        XCTAssertEqual(track.title, "Kept Title")
        XCTAssertEqual(track.artists, ["Kept Artist"])

        // Editing one field must not throw the frames away that were not read.
        var edited = track
        edited.album = "New Album"
        let rewritten = try ID3TagCodec.writeMP3(originalData: original, track: edited, artworks: [])
        XCTAssertTrue(ID3TagCodec.inspectMP3RawFrames(data: rewritten).contains { $0.frameID == "PRIV" }, "The frame was deleted from the file")
        let (again, _) = try ID3TagCodec.readMP3(data: rewritten, url: url)
        XCTAssertEqual(again.title, "Kept Title")
        XCTAssertEqual(again.artists, ["Kept Artist"])
    }
}

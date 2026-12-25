import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Target: SonoKeepMetadataTests. For number 71.
/// ID3v2.4 frame sizes written as plain numbers, of which every byte is below 128. The long frame is the last one here and
/// zeros follow it, as most programs write a tag. It must neither be cut off when it is read nor when another field is edited.
final class ID3PlainSizeLastFrameWithPaddingTests: XCTestCase {
    private func plain(_ value: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) } }
    private func syncsafe(_ value: Int) -> [UInt8] { [21, 14, 7, 0].map { UInt8((value >> $0) & 0x7F) } }

    private func frame(_ id: String, _ payload: [UInt8], size: [UInt8]) -> [UInt8] {
        var bytes = Array(id.utf8)
        bytes += size
        bytes += [0, 0]
        bytes += payload
        return bytes
    }

    private func song(_ frames: [UInt8], padding: Int) -> Data {
        let body = frames + [UInt8](repeating: 0, count: padding)
        var bytes: [UInt8] = [0x49, 0x44, 0x33, 4, 0, 0]
        bytes += syncsafe(body.count)
        bytes += body
        for _ in 0..<5 {
            bytes += [0xFF, 0xFB, 0x90, 0x00]
            bytes += [UInt8](repeating: 0xAA, count: 413)
        }
        return Data(bytes)
    }

    private func check(_ original: Data, lyrics: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = URL(fileURLWithPath: "/tmp/id3v24-plain-size-padding.mp3")
        let (track, _) = try ID3TagCodec.readMP3(data: original, url: url)
        XCTAssertEqual(track.title, "Kept Title", file: file, line: line)
        XCTAssertEqual(track.lyricsPlain, lyrics, "Lyrics are cut off when read", file: file, line: line)

        var edited = track
        edited.album = "New Album"
        let rewritten = try ID3TagCodec.writeMP3(originalData: original, track: edited, artworks: [])
        let (again, _) = try ID3TagCodec.readMP3(data: rewritten, url: url)
        XCTAssertEqual(again.album, "New Album", file: file, line: line)
        XCTAssertEqual(again.lyricsPlain, lyrics, "Editing the album cut the lyrics in the file", file: file, line: line)
    }

    /// 1 + 3 + 2 + 125 * 2 = 256 bytes, 0x00000100. Read as syncsafe the size is 128, and the byte there is a zero.
    private var utf16Lyrics: [UInt8] {
        var payload: [UInt8] = [2, 0x65, 0x6E, 0x67, 0, 0]
        for _ in 0..<125 { payload += [0, 0x61] }
        return payload
    }

    func testALongLastFrameBeforePaddingIsNotCutOff() throws {
        XCTAssertEqual(utf16Lyrics.count, 256)
        let title = Array("\u{3}Kept Title".utf8)
        let frames = frame("TIT2", title, size: plain(title.count)) + frame("USLT", utf16Lyrics, size: plain(256))
        try check(song(frames, padding: 512), lyrics: String(repeating: "a", count: 125))
    }

    /// Lyrics in capitals: the four letters at the smaller size look like the name of a frame.
    func testCapitalLettersInLyricsAreNotTheNextFrame() throws {
        // 1 + 3 + 1 + 251 = 256 bytes.
        var payload: [UInt8] = [0, 0x65, 0x6E, 0x67, 0]
        payload += [UInt8](repeating: 0x41, count: 251)
        XCTAssertEqual(payload.count, 256)
        let title = Array("\u{3}Kept Title".utf8)
        let frames = frame("USLT", payload, size: plain(256)) + frame("TIT2", title, size: plain(title.count))
        try check(song(frames, padding: 512), lyrics: String(repeating: "A", count: 251))
    }

    /// A guard, green already: the same tag as the standard asks for has to stay as it is.
    func testACorrectSizeBeforePaddingStaysAsItIs() throws {
        let title = Array("\u{3}Kept Title".utf8)
        let frames = frame("TIT2", title, size: syncsafe(title.count)) + frame("USLT", utf16Lyrics, size: syncsafe(256))
        try check(song(frames, padding: 512), lyrics: String(repeating: "a", count: 125))
    }
}

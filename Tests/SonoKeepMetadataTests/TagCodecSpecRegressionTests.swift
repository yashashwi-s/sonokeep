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

    // MARK: - ID3v2.4 Non-Syncsafe Frame Sizes

    func testID3v24NonSyncsafeHighBitFrameSizePreservesSubsequentFrames() throws {
        // 128-byte ISO-8859-1 COMM frame whose raw size 0x00000080 has bit 7 set (syncsafe-masked value == 0,
        // and payload byte 0 is 0x00 for ISO-8859-1 encoding).
        let commPayload = joined([0x00], ascii("eng"), [0x00], [UInt8](repeating: 0x41, count: 123))
        XCTAssertEqual(commPayload.count, 128)
        let commFrame = joined(ascii("COMM"), u32BE(128), [0, 0], commPayload)

        // Also include a valid synchsafe >= 128-byte frame (200 bytes) to confirm standard v2.4 stays intact.
        let longTxxxPayload = joined([0x03], ascii("LONG"), [0x00], [UInt8](repeating: 0x42, count: 194))
        XCTAssertEqual(longTxxxPayload.count, 200)
        let longTxxxFrame = joined(ascii("TXXX"), syncsafe32(200), [0, 0], longTxxxPayload)

        let tit2Payload = joined([0x03], ascii("Preserved Title"))
        let tit2Frame = joined(ascii("TIT2"), syncsafe32(UInt32(tit2Payload.count)), [0, 0], tit2Payload)
        let tpe1Payload = joined([0x03], ascii("Preserved Artist"))
        let tpe1Frame = joined(ascii("TPE1"), syncsafe32(UInt32(tpe1Payload.count)), [0, 0], tpe1Payload)
        let privPayload = joined(ascii("com.example.keep"), [0x00, 0xDE, 0xAD, 0xBE, 0xEF])
        let privFrame = joined(ascii("PRIV"), syncsafe32(UInt32(privPayload.count)), [0, 0], privPayload)

        let body = joined(commFrame, longTxxxFrame, tit2Frame, tpe1Frame, privFrame)
        let tag = joined(ascii("ID3"), [4, 0, 0], syncsafe32(UInt32(body.count)), body)
        let mpegFrame = joined([0xFF, 0xFB, 0x90, 0x00], [UInt8](repeating: 0xAA, count: 413))
        var mp3Bytes = tag
        for _ in 0..<5 { mp3Bytes += mpegFrame }
        let mp3Data = Data(mp3Bytes)
        let url = URL(fileURLWithPath: "/tmp/id3v24-nonsync.mp3")

        // 1. Read path must see all frames following the non-syncsafe frame
        let (track, _) = try ID3TagCodec.readMP3(data: mp3Data, url: url)
        XCTAssertEqual(track.title, "Preserved Title")
        XCTAssertEqual(track.artists, ["Preserved Artist"])
        XCTAssertEqual(track.comment, String(repeating: "A", count: 123))
        XCTAssertEqual(track.customFields["LONG"], [String(repeating: "B", count: 194)])

        // 2. Raw frame inspector must see all 5 frames
        let rawFrames = ID3TagCodec.inspectID3v2RawFrames(data: Data(tag))
        XCTAssertEqual(rawFrames.count, 5)
        XCTAssertTrue(rawFrames.contains { $0.frameID == "PRIV" })

        // 3. Write path must preserve unknown PRIV frame and all metadata without dropping anything
        var edited = track
        edited.album = "Added Album"
        let rewritten = try ID3TagCodec.writeMP3(originalData: mp3Data, track: edited, artworks: [])
        let (reRead, _) = try ID3TagCodec.readMP3(data: rewritten, url: url)
        XCTAssertEqual(reRead.title, "Preserved Title")
        XCTAssertEqual(reRead.artists, ["Preserved Artist"])
        XCTAssertEqual(reRead.album, "Added Album")
        XCTAssertEqual(reRead.customFields["LONG"], [String(repeating: "B", count: 194)])
        let rewrittenRaw = ID3TagCodec.inspectMP3RawFrames(data: rewritten)
        XCTAssertTrue(rewrittenRaw.contains { $0.frameID == "PRIV" })
    }

    private func makeID3v24MP3(body: [UInt8], padding: Int = 0) -> Data {
        let paddedBody = body + [UInt8](repeating: 0, count: padding)
        var bytes = joined(ascii("ID3"), [4, 0, 0], syncsafe32(UInt32(paddedBody.count)), paddedBody)
        let mpegFrame = joined([0xFF, 0xFB, 0x90, 0x00], [UInt8](repeating: 0xAA, count: 413))
        for _ in 0..<5 { bytes += mpegFrame }
        return Data(bytes)
    }

    private func makeUTF16BELyrics256() -> [UInt8] {
        // 1 (UTF-16BE) + 3 ("eng") + 2 (empty desc) + 125 * 2 = 256 bytes (plain 0x00000100, syncsafe reads 128 where byte is 0x00)
        var payload: [UInt8] = [0x02, 0x65, 0x6E, 0x67, 0x00, 0x00]
        for _ in 0..<125 { payload += [0x00, 0x61] }
        return payload
    }

    func testID3v24PlainSizeWithInternalZeroPreservesSubsequentFrames() throws {
        let lyrics = makeUTF16BELyrics256()
        XCTAssertEqual(lyrics.count, 256)
        let usltFrame = joined(ascii("USLT"), u32BE(UInt32(lyrics.count)), [0, 0], lyrics)
        let tit2Payload = joined([0x03], ascii("Kept Title"))
        let tit2Frame = joined(ascii("TIT2"), u32BE(UInt32(tit2Payload.count)), [0, 0], tit2Payload)
        let tpe1Payload = joined([0x03], ascii("Kept Artist"))
        let tpe1Frame = joined(ascii("TPE1"), u32BE(UInt32(tpe1Payload.count)), [0, 0], tpe1Payload)
        let privPayload = joined(ascii("com.example.keep"), [0x00], ascii("data"))
        let privFrame = joined(ascii("PRIV"), u32BE(UInt32(privPayload.count)), [0, 0], privPayload)

        let mp3 = makeID3v24MP3(body: joined(usltFrame, tit2Frame, tpe1Frame, privFrame))
        let url = URL(fileURLWithPath: "/tmp/id3v24-plain-zero.mp3")

        let (track, _) = try ID3TagCodec.readMP3(data: mp3, url: url)
        XCTAssertEqual(track.title, "Kept Title")
        XCTAssertEqual(track.artists, ["Kept Artist"])
        XCTAssertEqual(track.lyricsPlain, String(repeating: "a", count: 125))

        var edited = track
        edited.album = "New Album"
        let rewritten = try ID3TagCodec.writeMP3(originalData: mp3, track: edited, artworks: [])
        XCTAssertTrue(ID3TagCodec.inspectMP3RawFrames(data: rewritten).contains { $0.frameID == "PRIV" })
        let (again, _) = try ID3TagCodec.readMP3(data: rewritten, url: url)
        XCTAssertEqual(again.title, "Kept Title")
        XCTAssertEqual(again.artists, ["Kept Artist"])
        XCTAssertEqual(again.album, "New Album")
        XCTAssertEqual(again.lyricsPlain, String(repeating: "a", count: 125))
    }

    func testID3v24PlainSizeLastFrameBeforePaddingPreservesFullLyrics() throws {
        let lyrics = makeUTF16BELyrics256()
        let tit2Payload = joined([0x03], ascii("Kept Title"))
        let tit2Frame = joined(ascii("TIT2"), u32BE(UInt32(tit2Payload.count)), [0, 0], tit2Payload)
        let usltFrame = joined(ascii("USLT"), u32BE(UInt32(lyrics.count)), [0, 0], lyrics)

        let mp3 = makeID3v24MP3(body: joined(tit2Frame, usltFrame), padding: 512)
        let url = URL(fileURLWithPath: "/tmp/id3v24-plain-padding.mp3")

        let (track, _) = try ID3TagCodec.readMP3(data: mp3, url: url)
        XCTAssertEqual(track.title, "Kept Title")
        XCTAssertEqual(track.lyricsPlain, String(repeating: "a", count: 125))

        var edited = track
        edited.album = "New Album"
        let rewritten = try ID3TagCodec.writeMP3(originalData: mp3, track: edited, artworks: [])
        let (again, _) = try ID3TagCodec.readMP3(data: rewritten, url: url)
        XCTAssertEqual(again.album, "New Album")
        XCTAssertEqual(again.lyricsPlain, String(repeating: "a", count: 125))
    }

    func testID3v24PlainSizeAllCapsLyricsNotMistakenForNextFrameID() throws {
        // 1 + 3 + 1 + 251 = 256 bytes, all 'A' so offset 128 starts with "AAAA"
        let lyrics = joined([0x00], ascii("eng"), [0x00], [UInt8](repeating: 0x41, count: 251))
        XCTAssertEqual(lyrics.count, 256)
        let usltFrame = joined(ascii("USLT"), u32BE(UInt32(lyrics.count)), [0, 0], lyrics)
        let tit2Payload = joined([0x03], ascii("Kept Title"))
        let tit2Frame = joined(ascii("TIT2"), u32BE(UInt32(tit2Payload.count)), [0, 0], tit2Payload)

        let mp3 = makeID3v24MP3(body: joined(usltFrame, tit2Frame), padding: 512)
        let url = URL(fileURLWithPath: "/tmp/id3v24-plain-caps.mp3")

        let (track, _) = try ID3TagCodec.readMP3(data: mp3, url: url)
        XCTAssertEqual(track.title, "Kept Title")
        XCTAssertEqual(track.lyricsPlain, String(repeating: "A", count: 251))

        var edited = track
        edited.album = "New Album"
        let rewritten = try ID3TagCodec.writeMP3(originalData: mp3, track: edited, artworks: [])
        let (again, _) = try ID3TagCodec.readMP3(data: rewritten, url: url)
        XCTAssertEqual(again.album, "New Album")
        XCTAssertEqual(again.lyricsPlain, String(repeating: "A", count: 251))
    }

    func testID3v24ValidSyncsafeBeforeCleanAndDirtyPaddingStaysIntact() throws {
        let lyrics = makeUTF16BELyrics256()
        let tit2Payload = joined([0x03], ascii("Kept Title"))
        let tit2Frame = joined(ascii("TIT2"), syncsafe32(UInt32(tit2Payload.count)), [0, 0], tit2Payload)
        let usltFrame = joined(ascii("USLT"), syncsafe32(UInt32(lyrics.count)), [0, 0], lyrics)

        // Clean zero padding
        let cleanMP3 = makeID3v24MP3(body: joined(tit2Frame, usltFrame), padding: 512)
        let url = URL(fileURLWithPath: "/tmp/id3v24-sync-padding.mp3")
        let (cleanTrack, _) = try ID3TagCodec.readMP3(data: cleanMP3, url: url)
        XCTAssertEqual(cleanTrack.title, "Kept Title")
        XCTAssertEqual(cleanTrack.lyricsPlain, String(repeating: "a", count: 125))

        // Dirty padding (zero byte followed by trailing non-zero corrupt bytes, longer than rawSz=512)
        let dirtyTail = [UInt8(0x00), 0xFF, 0xFE] + [UInt8](repeating: 0xCC, count: 400)
        let dirtyMP3 = makeID3v24MP3(body: joined(tit2Frame, usltFrame, dirtyTail), padding: 0)
        let (dirtyTrack, _) = try ID3TagCodec.readMP3(data: dirtyMP3, url: url)
        XCTAssertEqual(dirtyTrack.title, "Kept Title")
        XCTAssertEqual(dirtyTrack.lyricsPlain, String(repeating: "a", count: 125))
    }

    /// An ID3v1 tag is found by the letters "TAG" 128 bytes before the end. In an APEv2 tag they can stand there by chance, as
    /// a part of "VINTAGE". Then the whole tag was overlooked, the song was called after its last bytes, and the next edit lost the rest.
    func testTheLettersTAGInAnAPEv2TagAreNoID3v1Tag() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vintage-\(UUID().uuidString).ape")
        defer { try? FileManager.default.removeItem(at: url) }
        try TestAudioFixtures.writeSyntheticAPE(to: url)
        let sound = Data(try Data(contentsOf: url).prefix(400))
        let mp3 = Data((0..<20).flatMap { _ in [0xFF, 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 413) })
        var hits = 0
        for length in 0..<140 {
            var track = Track(filePath: url.path, format: .ape, title: "VINTAGE", artists: ["VINTAGE"], album: "VINTAGE")
            track.comment = String(repeating: "x", count: length)
            track.copyright = "VINTAGE"
            let song = APEv2Codec.writeAPEv2(originalData: sound, track: track, artworks: [])
            guard song[(song.count - 128)..<(song.count - 125)].elementsEqual("TAG".utf8) else { continue }
            hits += 1
            for (name, before, data) in [("ape", sound, song), ("mp3", mp3, mp3 + song.dropFirst(sound.count))] {
                let file = URL(fileURLWithPath: "/tmp/a.\(name)")
                var read = try MetadataIO.readTrack(data: data, at: file).track
                XCTAssertEqual([read.title, read.album], ["VINTAGE", "VINTAGE"], name)
                XCTAssertEqual(read.tagTypes, [.apev2], name)
                read.title = "Another"
                let again = try MetadataIO.serializeUpdatedFile(originalData: data, fileExtension: name, track: read, artworks: [])
                let after = try MetadataIO.readTrack(data: again, at: file).track
                XCTAssertEqual([after.title, after.album], ["Another", "VINTAGE"], name)
                XCTAssertNotNil(again.range(of: before), name)
                XCTAssertEqual(APEv2Codec.soundEnd(in: data), before.count, name)
            }
        }
        XCTAssertGreaterThan(hits, 0)
    }
}

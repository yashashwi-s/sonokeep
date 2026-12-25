import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class CodecBoundsSafetyTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestAudioFixtures.makeTempDirectory(prefix: "CodecBoundsSafety")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func patchOggStream(
        _ raw: Data,
        serial: UInt32,
        lastPageGranule: UInt64? = nil
    ) throws -> Data {
        let pages = try OggOpusCodec.parsePages(from: raw)
        var out = Data()
        for (index, var page) in pages.enumerated() {
            page.serialNumber = serial
            if let lastPageGranule, index == pages.count - 1 {
                page.granulePosition = lastPageGranule
            }
            out.append(page.serializeWithValidCRC())
        }
        return out
    }

    func testChainedVorbisWithMaxGranuleDoesNotOverflowFrameCount() throws {
        let baseVorbis = try XCTUnwrap(
            Data(base64Encoded: SongFileBytesTests.vorbisSecond, options: .ignoreUnknownCharacters)
        )
        let part0 = try patchOggStream(baseVorbis, serial: 101, lastPageGranule: UInt64(Int64.max))
        let part1 = try patchOggStream(baseVorbis, serial: 102)
        let part2 = try patchOggStream(baseVorbis, serial: 103)

        // 2-part chain exercises sk_vorbis_open_file total_frames summation guard.
        let twoPartURL = tempDir.appendingPathComponent("chained_two_max.ogg")
        var twoPartData = Data()
        twoPartData.append(part0)
        twoPartData.append(part1)
        try twoPartData.write(to: twoPartURL)

        let reader2 = try NativeSandboxAudioReader(url: twoPartURL)
        defer { reader2.close() }
        XCTAssertEqual(reader2.format.totalFrames, Int64.max)

        // 3-part chain exercises both sk_vorbis_find_parts next_first_frame guard and open_file summation guard.
        let threePartURL = tempDir.appendingPathComponent("chained_three_max.ogg")
        var threePartData = Data()
        threePartData.append(part0)
        threePartData.append(part1)
        threePartData.append(part2)
        try threePartData.write(to: threePartURL)

        let reader3 = try NativeSandboxAudioReader(url: threePartURL)
        defer { reader3.close() }
        XCTAssertEqual(reader3.format.totalFrames, Int64.max)

        let channels = max(1, reader3.format.channels)
        var pcm = [Float](repeating: 0, count: 256 * channels)
        let readCount = try pcm.withUnsafeMutableBufferPointer { buf in
            try reader3.readFrames(into: buf.baseAddress!, maxFrames: 256)
        }
        XCTAssertGreaterThan(readCount, 0)
        try reader3.seek(toFrame: 0)
    }

    func testBinaryReaderGuardsSkipAndReadBytesAgainstAdditionOverflow() throws {
        var reader = BinaryReader(data: Data([0x10, 0x20, 0x30, 0x40]))
        try reader.skip(2)
        XCTAssertEqual(reader.offset, 2)

        // offset + Int.max would trap with Int arithmetic overflow if unchecked.
        XCTAssertThrowsError(try reader.skip(Int.max))
        XCTAssertThrowsError(try reader.skip(Int.max - 1))
        XCTAssertThrowsError(try reader.readBytes(Int.max))
        XCTAssertThrowsError(try reader.readBytes(Int.max - 1))
        XCTAssertThrowsError(try reader.skip(-1))
        XCTAssertThrowsError(try reader.readBytes(-1))
        XCTAssertEqual(reader.offset, 2)

        let remaining = try reader.readBytes(2)
        XCTAssertEqual(remaining, Data([0x30, 0x40]))
        XCTAssertTrue(reader.isAtEnd)
        XCTAssertThrowsError(try reader.skip(Int.max))
        XCTAssertThrowsError(try reader.readBytes(Int.max))
    }

    func testChainedOpusWithMaxGranuleDoesNotOverflowFrameSum() throws {
        let baseOpus = try XCTUnwrap(
            Data(base64Encoded: Self.minimalOpusFixture, options: .ignoreUnknownCharacters)
        )
        let part0 = try patchOggStream(baseOpus, serial: 201, lastPageGranule: UInt64(Int64.max))
        let part1 = try patchOggStream(baseOpus, serial: 202)
        let part2 = try patchOggStream(baseOpus, serial: 203)

        var chained = Data()
        chained.append(part0)
        chained.append(part1)
        chained.append(part2)
        let url = tempDir.appendingPathComponent("chained_max.opus")
        try chained.write(to: url)

        let decoder = try NativeOpusDecoder(url: url)
        defer { decoder.close() }
        let (parts, totalFrames) = decoder.findParts()
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(totalFrames, Int64.max)
    }

    /// Valid single-channel Ogg Opus fixture (3 seconds at 48 kHz) used for chained granule tests.
    private static let minimalOpusFixture = """
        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
        """
}

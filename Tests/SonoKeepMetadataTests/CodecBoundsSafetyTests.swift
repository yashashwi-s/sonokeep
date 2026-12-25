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
}

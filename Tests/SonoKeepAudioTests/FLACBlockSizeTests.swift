import XCTest
import SonoKeepCore
@testable import SonoKeepMetadata
@testable import SonoKeepAudio

/// FLAC files whose header names block sizes that Apple's reader cannot take. It refuses some of them, breaks others up
/// and jumps to the wrong place in the rest.
final class FLACBlockSizeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("flac-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Blocks of one size; the header also counts the short last block, as some encoders write it.
    func testShortLastBlockInTheHeaderStillPlaysAndJumpsExactly() throws {
        let blocks = [Int](repeating: 4096, count: 40) + [68]
        let url = try write("last", blocks: blocks, changing: false)
        let sizes = try XCTUnwrap(FLACBlockSizes.read(at: url))
        XCTAssertEqual(sizes.correction?.smallest, 4096)
        XCTAssertEqual(sizes.correction?.largest, 4096)
        let before = try Data(contentsOf: url)
        try checkEverySample(url, frames: blocks.reduce(0, +))
        XCTAssertEqual(try Data(contentsOf: url), before, "The file itself must never change")
    }

    /// ffmpeg 9.1 names the short last block as the size of every block.
    func testHeaderThatNamesOnlyTheLastBlockStillPlaysAndJumpsExactly() throws {
        for size in [4096, 4608, 1152, 192, 200, 5000] {
            let blocks = [Int](repeating: size, count: 40) + [68]
            let url = try write("wrong-\(size)", blocks: blocks, changing: false, declared: (68, 68))
            XCTAssertEqual(FLACBlockSizes.read(at: url)?.correction?.largest, UInt16(size))
            try checkEverySample(url, frames: blocks.reduce(0, +))
            let result = AudioIntegrityVerifier.verify(track: Track(filePath: url.path, format: .flac, title: "Song"))
            XCTAssertEqual(result.status, .verified, result.detail)
        }
    }

    func testASongOfOneShortBlockIsLeftAlone() throws {
        let url = try write("one", blocks: [700], changing: false)
        XCTAssertNil(FLACBlockSizes.read(at: url))
        try checkEverySample(url, frames: 700)
    }

    func testBlocksThatChangeSizeJumpExactly() throws {
        let choices = [1024, 2048, 2304, 4096, 4608]
        let blocks = (0..<50).map { choices[($0 * 7 + $0 / 3) % 5] }
        let url = try write("changing", blocks: blocks, changing: true)
        let sizes = try XCTUnwrap(FLACBlockSizes.read(at: url))
        XCTAssertNil(sizes.correction)
        try checkEverySample(url, frames: blocks.reduce(0, +))
    }

    func testVerySmallBlocksBetweenLargeOnesPlay() throws {
        let blocks = [4096, 4096, 16, 4096, 68, 2048, 4096, 4096, 191, 4096, 4096, 4096, 4096, 4096, 4096, 4096, 4096, 4096, 300]
        let url = try write("tiny", blocks: blocks, changing: true)
        XCTAssertEqual(FLACBlockSizes.read(at: url)?.correction?.smallest, 192)
        try checkEverySample(url, frames: blocks.reduce(0, +))
    }

    func testASongInsideAnAlbumFileStartsAtItsOwnFirstSample() throws {
        for changing in [false, true] {
            let blocks = changing ? (0..<40).map { $0.isMultiple(of: 3) ? 1024 : 4096 } : [Int](repeating: 4096, count: 40) + [68]
            let url = try write("cue-\(changing)", blocks: blocks, changing: changing)
            let decoder = try ExtAudioFileDecoder(url: url, startSeconds: 1, endSeconds: 2)
            defer { decoder.close() }
            XCTAssertEqual(decoder.format.totalFrames, 44_100)
            XCTAssertEqual(try read(decoder, frames: 512), expected(from: 44_100, count: 512), "changing: \(changing)")
        }
    }

    /// The start and the end of a song decide how it fades into the next one.
    func testTransitionsReadTheseSongs() throws {
        let blocks = [Int](repeating: 4096, count: 200) + [68]
        let usual = try TransitionIntelligence.analyzeEnvelope(at: write("fade", blocks: blocks, changing: false, declared: (4096, 4096)))
        XCTAssertGreaterThan(usual.measuredRMSDb, -20)
        for (name, changing, declared) in [("fade-last", false, (68, 4096)), ("fade-wrong", false, (68, 68)), ("fade-changing", true, (68, 4096))] {
            let odd = try TransitionIntelligence.analyzeEnvelope(at: write(name, blocks: blocks, changing: changing, declared: declared))
            XCTAssertEqual(odd, usual, name)
        }
    }

    func testFileCheckAcceptsTheseSongs() throws {
        for changing in [false, true] {
            let blocks = [Int](repeating: 4096, count: 30) + [68]
            let url = try write("check-\(changing)", blocks: blocks, changing: changing)
            let track = Track(filePath: url.path, format: .flac, title: "Song")
            let result = AudioIntegrityVerifier.verify(track: track)
            XCTAssertEqual(result.status, .verified, result.detail)
            XCTAssertEqual(result.decodedFrames, Int64(blocks.reduce(0, +)))
        }
    }

    func testUsualHeadersAreLeftAlone() throws {
        let usual = try write("usual", blocks: [4096, 4096, 700], changing: false, declared: (4096, 4096))
        XCTAssertNil(FLACBlockSizes.read(at: usual))
        try checkEverySample(usual, frames: 8892)

        // A tag in front of the FLAC data moves the header.
        let odd = try write("odd", blocks: [4096, 4096, 700], changing: false)
        let tagged = folder.appendingPathComponent("tagged.flac")
        try (Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 1, 0]) + Data(count: 128) + Data(contentsOf: odd)).write(to: tagged)
        XCTAssertEqual(FLACBlockSizes.read(at: tagged)?.offset, 10 + 128 + 8)
        XCTAssertNil(FLACBlockSizes.read(at: folder.appendingPathComponent("missing.flac")))
        let cut = folder.appendingPathComponent("cut.flac")
        try Data(contentsOf: odd).prefix(20).write(to: cut)
        XCTAssertNil(FLACBlockSizes.read(at: cut))
    }

    // MARK: - Helpers

    private func checkEverySample(_ url: URL, frames: Int, line: UInt = #line) throws {
        let decoder = try ExtAudioFileDecoder(url: url)
        defer { decoder.close() }
        XCTAssertEqual(decoder.format.totalFrames, Int64(frames), line: line)
        XCTAssertEqual(try read(decoder, frames: frames + 1000), expected(from: 0, count: frames), line: line)
        for target in [frames / 2, 1, 70_001 % frames, max(0, frames - 300), 5000 % frames, 0] {
            try decoder.seek(toFrame: Int64(target))
            XCTAssertEqual(decoder.currentFrame, Int64(target), line: line)
            let count = min(700, frames - target)
            XCTAssertEqual(try read(decoder, frames: count), expected(from: target, count: count), "after a jump to \(target)", line: line)
        }
    }

    private func read(_ decoder: ExtAudioFileDecoder, frames: Int) throws -> [Int16] {
        var result: [Int16] = []
        var buffer = [Float](repeating: 0, count: 2 * 1111)
        while result.count < 2 * frames {
            let got = try buffer.withUnsafeMutableBufferPointer { try decoder.readFrames(into: $0.baseAddress!, maxFrames: min(1111, frames - result.count / 2)) }
            if got == 0 { break }
            result += buffer[0..<2 * got].map { Int16(($0 * 32_768).rounded()) }
        }
        return result
    }

    private func sample(_ frame: Int, _ channel: Int) -> Int16 {
        // Never repeats within the file, so that a wrong place cannot look right.
        Int16(truncatingIfNeeded: (frame &* 40_503 &+ channel &* 9_973) >> 2) / 2
    }

    private func expected(from start: Int, count: Int) -> [Int16] {
        (start..<start + count).flatMap { [sample($0, 0), sample($0, 1)] }
    }

    /// Writes a plain FLAC file, 44.1 kHz, 16 bits, stereo, without compression.
    private func write(_ name: String, blocks: [Int], changing: Bool, declared: (Int, Int)? = nil) throws -> URL {
        let total = blocks.reduce(0, +)
        let (smallest, largest) = declared ?? (blocks.min()!, blocks.max()!)
        var data = Data("fLaC".utf8) + Data([0x80, 0, 0, 34])
        data += [UInt8(smallest >> 8), UInt8(smallest & 0xFF), UInt8(largest >> 8), UInt8(largest & 0xFF)] + [UInt8](repeating: 0, count: 6)
        let packed = UInt64(44_100) << 44 | UInt64(1) << 41 | UInt64(15) << 36 | UInt64(total)
        data += (0..<8).map { UInt8(truncatingIfNeeded: packed >> (56 - 8 * $0)) } + [UInt8](repeating: 0, count: 16)
        var start = 0
        for (number, size) in blocks.enumerated() {
            // Common sizes have a code of their own, the others stand behind the block's number.
            let code = [192: 1, 576: 2, 1152: 3, 2304: 4, 4608: 5, 256: 8, 512: 9, 1024: 10, 2048: 11, 4096: 12][size] ?? (size <= 256 ? 6 : 7)
            var frame: [UInt8] = [0xFF, changing ? 0xF9 : 0xF8, UInt8(code << 4 | 9), 0x18] + coded(changing ? start : number)
            if code == 7 { frame.append(UInt8((size - 1) >> 8)) }
            if code == 6 || code == 7 { frame.append(UInt8((size - 1) & 0xFF)) }
            frame.append(UInt8(checksum(frame, polynomial: 0x07, bits: 8)))
            for channel in 0..<2 {
                frame.append(0x02)
                for index in start..<start + size {
                    let value = UInt16(bitPattern: sample(index, channel))
                    frame.append(UInt8(value >> 8))
                    frame.append(UInt8(value & 0xFF))
                }
            }
            let sum = checksum(frame, polynomial: 0x8005, bits: 16)
            data += frame + [UInt8(sum >> 8), UInt8(sum & 0xFF)]
            start += size
        }
        let url = folder.appendingPathComponent("\(name).flac")
        try data.write(to: url)
        return url
    }

    /// The number of a block, written the way UTF-8 writes a character.
    private func coded(_ number: Int) -> [UInt8] {
        if number < 0x80 { return [UInt8(number)] }
        var rest = number, tail: [UInt8] = [], room = 0x3F
        while rest > room { tail.insert(UInt8(0x80 | rest & 0x3F), at: 0); rest >>= 6; room >>= 1 }
        return [UInt8(truncatingIfNeeded: ~(room << 1 | 1)) | UInt8(rest)] + tail
    }

    private func checksum(_ bytes: [UInt8], polynomial: Int, bits: Int) -> Int {
        var sum = 0
        for byte in bytes {
            sum ^= Int(byte) << (bits - 8)
            for _ in 0..<8 { sum = (sum & 1 << (bits - 1) != 0 ? sum << 1 ^ polynomial : sum << 1) & (1 << bits - 1) }
        }
        return sum
    }
}

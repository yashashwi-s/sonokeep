import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// One wrong bit in a WavPack or Monkey's Audio file ended the song there with an error, and what came after it was never heard.
final class DamagedLosslessTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws { folder = try TestAudioFixtures.makeTempDirectory(prefix: "DamagedLossless") }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private struct Song {
        let name: String
        let data: Data
        /// One byte of sound in each block of the file, and how many frames each block has.
        let places: [Int]
        let framesPerBlock: Int
    }

    private func songs() throws -> [Song] {
        let pack = try XCTUnwrap(Data(base64Encoded: LosslessCodecAccuracyTests.loud16, options: .ignoreUnknownCharacters))
        var places: [Int] = [], start = 0
        while start < pack.count {
            let size = 8 + Int(pack[start + 4]) + Int(pack[start + 5]) << 8
            places.append(start + size * 3 / 4)
            start += size
        }
        let monkey = try XCTUnwrap(Data(base64Encoded: Self.monkeys, options: .ignoreUnknownCharacters))
        return [
            Song(name: "a.wv", data: pack, places: places, framesPerBlock: 1_000),
            Song(name: "a.ape", data: monkey, places: [400, 1_100, 1_800], framesPerBlock: 1_500)
        ]
    }

    private func open(_ song: Song, damaged blocks: [Int]) throws -> NativeSandboxAudioReader {
        var data = song.data
        for block in blocks { data[song.places[block]] ^= 0x10 }
        let url = folder.appendingPathComponent(song.name)
        try data.write(to: url)
        return try NativeSandboxAudioReader(url: url)
    }

    private func play(_ reader: NativeSandboxAudioReader, from frame: Int = 0) throws -> [Float] {
        if frame > 0 { try reader.seek(toFrame: Int64(frame)) }
        let channels = reader.format.channels
        var sound: [Float] = [], part = [Float](repeating: 0, count: 700 * channels)
        while true {
            let frames = try part.withUnsafeMutableBufferPointer { try reader.readFrames(into: $0.baseAddress!, maxFrames: 700) }
            if frames == 0 { return sound }
            sound += part.prefix(frames * channels)
        }
    }

    func testTheSongGoesOnBehindADamagedPlace() throws {
        for song in try songs() {
            let whole = try open(song, damaged: [])
            let channels = whole.format.channels, sound = try play(whole)
            XCTAssertEqual(whole.damagedPlaces, 0)
            XCTAssertEqual(sound.count, 3 * song.framesPerBlock * channels, song.name)
            let loudest = sound.map(abs).max() ?? 0
            for block in 0..<3 {
                let label = "\(song.name) block \(block)"
                let reader = try open(song, damaged: [block])
                let damaged = try play(reader)
                XCTAssertGreaterThan(reader.damagedPlaces, 0, label)
                XCTAssertEqual(damaged.count, sound.count, label)
                let size = song.framesPerBlock * channels, bad = (block * size)..<((block + 1) * size)
                XCTAssertEqual(Array(damaged[..<bad.lowerBound]), Array(sound[..<bad.lowerBound]), label)
                XCTAssertEqual(Array(damaged[bad.upperBound...]), Array(sound[bad.upperBound...]), label)
                XCTAssertLessThanOrEqual(damaged[bad].map(abs).max() ?? 0, loudest, label)
                if song.name == "a.wv" { XCTAssertEqual(Array(damaged[bad]), [Float](repeating: 0, count: size), label) }
                // A jump over the damaged place and one into it.
                for frame in [2_500, block * song.framesPerBlock + 900] {
                    let part = try play(try open(song, damaged: [block]), from: frame)
                    XCTAssertEqual(part.count, sound.count - frame * channels, "\(label) from \(frame)")
                    let clean = max(frame * channels, bad.upperBound)
                    XCTAssertEqual(Array(part.suffix(sound.count - clean)), Array(sound[clean...]), "\(label) from \(frame)")
                }
            }
        }
    }

    /// The song is heard, but it is still called damaged, and no copy of it is made that passes for the whole song.
    func testADamagedSongIsReportedAndNotConverted() throws {
        for song in try songs() {
            for block in 0..<3 {
                let reader = try open(song, damaged: [block])
                let track = try MetadataIO.readTrack(at: reader.url).track
                XCTAssertEqual(AudioIntegrityVerifier.verify(track: track).status, .corrupt, "\(song.name) block \(block)")
                XCTAssertThrowsError(try FormatConverter.convertWithCoreAudio(
                    sourceURL: reader.url, outputURL: folder.appendingPathComponent("copy.wav"),
                    preset: ConversionPreset(id: "test.wav", name: "WAV", targetFormat: .wav)
                ), "\(song.name) block \(block)")
            }
        }
    }

    /// A song of nothing but damage is an error and not a silent song.
    func testAFileThatIsDamagedEverywhereIsAnError() throws {
        for song in try songs() {
            XCTAssertThrowsError(try play(open(song, damaged: [0, 1, 2])), song.name)
        }
    }

    /// 4,500 frames of a tone in three blocks.
    private static let monkeys = """
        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
        """
}

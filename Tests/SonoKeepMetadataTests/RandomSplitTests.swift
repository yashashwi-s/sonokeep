import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Converting and splitting: every sample once, and a file that was cut off never passes for the whole song.
/// More rounds with `SONOKEEP_SPLIT_ROUNDS`.
final class RandomSplitTests: XCTestCase {

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private var folder: URL!

    override func setUpWithError() throws {
        folder = try TestAudioFixtures.makeTempDirectory(prefix: "RandomSplitTests")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// 16-bit noise of changing loudness in one channel. `Data` holds the samples as they stand in the file.
    private func writeNoise(_ frames: Int, rate: Int, to url: URL, dice: inout Dice) throws -> Data {
        var samples = Data(capacity: frames * 2)
        var level: Int16 = 0
        for frame in 0..<frames {
            if frame % (rate / 4) == 0 { level = Int16.random(in: 50...9000, using: &dice) }
            let value = Int16.random(in: -level...level, using: &dice)
            samples.append(UInt8(truncatingIfNeeded: value))
            samples.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        func bytes(_ value: Int, _ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        var file = Data("RIFF".utf8) + bytes(36 + samples.count, 4) + Data("WAVEfmt ".utf8) + bytes(16, 4)
        file += bytes(1, 2) + bytes(1, 2) + bytes(rate, 4) + bytes(rate * 2, 4) + bytes(2, 2) + bytes(16, 2)
        file += Data("data".utf8) + bytes(samples.count, 4) + samples
        try file.write(to: url)
        return samples
    }

    private func samples(of url: URL) throws -> Data {
        let file = try Data(contentsOf: url)
        let mark = try XCTUnwrap(file.range(of: Data("data".utf8)))
        let size = (0..<4).reduce(0) { $0 | Int(file[mark.upperBound + $1]) << (8 * $1) }
        return file.subdata(in: (mark.upperBound + 4)..<(mark.upperBound + 4 + size))
    }

    /// At 32 kHz the marks of a CUE sheet, 75 a second, fall between two samples.
    func testTheSongsOfASplitAlbumAddUpToTheAlbum() async throws {
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_SPLIT_ROUNDS"].flatMap(Int.init) ?? 3
        let preset = ConversionPreset(id: "test.wav", name: "WAV", targetFormat: .wav)
        for round in 0..<rounds {
            var dice = Dice(state: UInt64(round) + 1)
            let rate = round % 2 == 0 ? 32_000 : [44_100, 48_000, 96_000].randomElement(using: &dice)!
            let frames = Int.random(in: rate...(rate * 2), using: &dice)
            let album = folder.appendingPathComponent("album\(round).wav")
            let whole = try writeNoise(frames, rate: rate, to: album, dice: &dice)

            var marks: Set<Int> = [0]
            while marks.count < 5 { marks.insert(Int.random(in: 1..<(frames * 75 / rate), using: &dice)) }
            var text = "FILE \"\(album.lastPathComponent)\" WAVE\n"
            for (index, mark) in marks.sorted().enumerated() {
                text += "  TRACK \(index + 1) AUDIO\n    TITLE \"Song\"\n    INDEX 01 \(CueSheetEngine.formatCueTimestamp(Double(mark) / 75))\n"
            }
            let songs = try await CueSheetEngine.splitCueSheet(
                CueSheetEngine.parse(text: text), audioURL: album,
                outputDirectory: folder.appendingPathComponent("songs\(round)"), preset: preset
            )
            XCTAssertEqual(songs.count, marks.count)
            // Measured inside the album, a song has the same loudness as on its own.
            let inside = try CueSheetEngine.expandToVirtualTracks(CueSheetEngine.parse(text: text), audioURL: album)
            let gains = try await ReplayGainScanner.scanAlbum(tracks: inside).trackResults
            let ranges = try await DynamicRangeScanner.scanAlbum(tracks: inside).trackResults
            for (song, url) in zip(inside, songs) {
                let alone = try await ReplayGainScanner.scanTrack(at: url)
                XCTAssertEqual(gains[song.id], alone, "round \(round), song \(song.trackNumber ?? 0)")
                let aloneRange = try await DynamicRangeScanner.scanTrack(at: url)
                XCTAssertEqual(ranges[song.id], aloneRange, "round \(round), song \(song.trackNumber ?? 0)")
            }
            let joined = try songs.reduce(into: Data()) { $0 += try samples(of: $1) }
            XCTAssertTrue(joined == whole, "round \(round) at \(rate) Hz: \(joined.count / 2) of \(whole.count / 2) samples, marks \(marks.sorted())")
        }
    }

    func testAFileThatWasCutOffIsNotConverted() async throws {
        #if MAC_APP_STORE
        throw XCTSkip("Needs ffmpeg")
        #else
        var dice = Dice(state: 1)
        let wav = folder.appendingPathComponent("whole.wav")
        _ = try writeNoise(44_100 * 6, rate: 44_100, to: wav, dice: &dice)
        for (kind, codec) in [("flac", "flac"), ("wv", "wavpack"), ("aiff", "pcm_s16be"), ("mp3", "libmp3lame"), ("m4a", "alac"), ("wav", "pcm_s16le")] {
            let song = folder.appendingPathComponent("song.\(kind)")
            try TestAudioFixtures.encodeWithFFmpeg(inputWAV: wav, outputURL: song, extraArgs: ["-c:a", codec] + (kind == "m4a" ? ["-movflags", "+faststart"] : []))
            // Apple's own decoder and encoder make the second kind of copy.
            let preset = ["wav", "m4a"].contains(kind)
                ? ConversionPreset(id: "test.alac", name: "ALAC", targetFormat: .alac) : ConversionPreset(id: "test.flac", name: "FLAC", targetFormat: .flac)
            let good = folder.appendingPathComponent("good-\(kind).\(preset.targetFormat.defaultFileExtension)")
            _ = try await FormatConverter.convert(track: MetadataIO.readTrack(at: song).track, outputURL: good, preset: preset)

            let whole = try Data(contentsOf: song)
            let half = whole.prefix(whole.count / 2)
            try half.write(to: song)
            let output = folder.appendingPathComponent("copy-\(kind).\(preset.targetFormat.defaultFileExtension)")
            do {
                _ = try await FormatConverter.convert(track: MetadataIO.readTrack(at: song).track, outputURL: output, preset: preset)
                XCTFail("Half of a \(kind) file was converted as if it were whole")
            } catch {
                XCTAssertTrue("\(error)".contains("cut off") || error.localizedDescription.contains("cut off"), "\(error)")
            }
            XCTAssertEqual(try Data(contentsOf: song), half, "The original must stay as it is")
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            XCTAssertFalse(files.contains { $0.hasPrefix("copy") || $0.hasPrefix(".mb-conv") }, "\(files)")
        }
        #endif
    }

    /// The songs behind the end of the file were left out, and the split looked complete.
    func testASplitSaysThatSongsAreMissing() async throws {
        var dice = Dice(state: 3)
        let album = folder.appendingPathComponent("album.wav")
        _ = try writeNoise(32_000 * 4, rate: 32_000, to: album, dice: &dice)
        let whole = try Data(contentsOf: album)
        func text(_ last: String) -> String {
            "FILE \"album.wav\" WAVE\n" + ["00:00:00", "00:01:00", last].enumerated().map {
                "  TRACK \($0 + 1) AUDIO\n    TITLE \"Song\"\n    INDEX 01 \($1)\n"
            }.joined()
        }
        // Whole, but the sheet names a song after its end. Then cut in the middle of the last song.
        for (round, (last, bytes, written)) in [("00:04:00", whole.count, 2), ("00:02:00", whole.count * 3 / 4, 3), ("00:02:00", whole.count, 3)].enumerated() {
            try whole.prefix(bytes).write(to: album)
            let output = folder.appendingPathComponent("songs\(round)")
            do {
                let songs = try await CueSheetEngine.splitCueSheet(
                    CueSheetEngine.parse(text: text(last)), audioURL: album, outputDirectory: output,
                    preset: ConversionPreset(id: "test.wav", name: "WAV", targetFormat: .wav)
                )
                XCTAssertEqual(round, 2, "\(songs.count) songs and no word about the missing part")
            } catch {
                XCTAssertNotEqual(round, 2, "\(error)")
                XCTAssertTrue("\(error)".contains("album.wav is cut off"), "\(error)")
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).count, written, "round \(round)")
        }
    }

    /// Apple's reader shortens a cut WAV to what is left of it.
    func testHalfAWAVDoesNotPassTheCheck() throws {
        var dice = Dice(state: 4)
        let song = folder.appendingPathComponent("song.wav")
        _ = try writeNoise(44_100 * 5, rate: 44_100, to: song, dice: &dice)
        XCTAssertEqual(AudioIntegrityVerifier.verify(track: try MetadataIO.readTrack(at: song).track).status, .verified)
        XCTAssertNil(FormatConverter.declaredSeconds(of: song))
        var data = try Data(contentsOf: song)
        try data.prefix(data.count / 2).write(to: song)
        XCTAssertEqual(try XCTUnwrap(FormatConverter.declaredSeconds(of: song)), 5, accuracy: 0.001)
        XCTAssertEqual(AudioIntegrityVerifier.verify(track: try MetadataIO.readTrack(at: song).track).status, .warning)
        // A program that writes into a pipe does not know the length and names the largest one.
        let mark = try XCTUnwrap(data.range(of: Data("data".utf8))).upperBound
        for size: [UInt8] in [[0xFF, 0xFF, 0xFF, 0xFF], [0, 0xF0, 0xFF, 0x7F]] {
            data.replaceSubrange(mark..<(mark + 4), with: size)
            try data.write(to: song)
            XCTAssertNil(FormatConverter.declaredSeconds(of: song))
        }
    }

    /// The check of a library called every DSD file healthy that had its first 92 bytes.
    func testHalfADSDFileDoesNotPassTheCheck() throws {
        for kind in ["dsf", "dff"] {
            let song = folder.appendingPathComponent("song.\(kind)")
            if kind == "dsf" {
                try TestAudioFixtures.writeSyntheticDSF(to: song)
            } else {
                try TestAudioFixtures.writeSyntheticDFF(to: song, title: "Title", artist: "Artist")
            }
            let track = try MetadataIO.readTrack(at: song).track
            XCTAssertEqual(AudioIntegrityVerifier.verify(track: track).status, .verified)
            let whole = try Data(contentsOf: song)
            try whole.prefix(whole.count / 2).write(to: song)
            XCTAssertEqual(AudioIntegrityVerifier.verify(track: track).status, .warning, kind)
        }
    }
}

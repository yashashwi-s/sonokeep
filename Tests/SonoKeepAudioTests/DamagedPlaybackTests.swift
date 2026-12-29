import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
import SonoKeepMetadata

/// Puts pieces of a file together. Long `+` chains take older compilers too long.
private func joined(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

/// Playing, seeking in and analysing a damaged song must fail politely. A crash here would take the music, the
/// queue and any unsaved edit with it.
///
/// `SONOKEEP_DAMAGE_ROUNDS` runs more rounds, and `SONOKEEP_DAMAGE_START` starts from another round.
final class DamagedPlaybackTests: XCTestCase {

    private struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ limit: Int) -> Int { limit <= 0 ? 0 : Int(next() % UInt64(limit)) }
    }

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepDamagedPlayback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        tempDir = nil
    }

    // MARK: - Good files

    private static func little(_ value: UInt64, _ bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) }
    }
    private static func big(_ value: UInt64, _ bytes: Int) -> [UInt8] { little(value, bytes).reversed() }

    private static func wav(channels: Int = 2, sampleRate: Int = 44_100, frames: Int = 15_000) -> Data {
        var pcm: [UInt8] = []
        pcm.reserveCapacity(frames * channels * 2)
        for frame in 0..<frames {
            let value = Int16(12_000 * sin(2 * Double.pi * 440 * Double(frame) / Double(sampleRate)))
            for _ in 0..<channels { pcm += little(UInt64(UInt16(bitPattern: value)), 2) }
        }
        let format = joined(
            little(1, 2), little(UInt64(channels), 2), little(UInt64(sampleRate), 4),
            little(UInt64(sampleRate * channels * 2), 4), little(UInt64(channels * 2), 2), little(16, 2)
        )
        let body = joined(
            Array("WAVEfmt ".utf8), little(16, 4), format, Array("data".utf8), little(UInt64(pcm.count), 4), pcm
        )
        return Data(joined(Array("RIFF".utf8), little(UInt64(body.count), 4), body))
    }

    private static func dsf(blocks: Int = 6) -> Data {
        let audio = [UInt8](repeating: 0x69, count: blocks * 4_096 * 2)
        let format = joined(
            Array("fmt ".utf8), little(52, 8), little(1, 4), little(0, 4), little(2, 4), little(2, 4),
            little(2_822_400, 4), little(1, 4), little(UInt64(blocks * 4_096 * 8), 8), little(4_096, 4), little(0, 4)
        )
        let data = joined(Array("data".utf8), little(UInt64(audio.count + 12), 8), audio)
        let total = UInt64(28 + format.count + data.count)
        return Data(joined(Array("DSD ".utf8), little(28, 8), little(total, 8), little(0, 8), format, data))
    }

    private static func dff(bytesPerChannel: Int = 24_000) -> Data {
        func chunk(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            joined(Array(id.utf8), big(UInt64(payload.count), 8), payload)
        }
        let properties = joined(
            Array("SND ".utf8), chunk("FS  ", big(2_822_400, 4)),
            chunk("CHNL", joined(big(2, 2), Array("SLFTSRGT".utf8))), chunk("CMPR", joined(Array("DSD ".utf8), [0, 0]))
        )
        let body = joined(
            Array("DSD ".utf8), chunk("FVER", big(0x0105_0000, 4)), chunk("PROP", properties),
            chunk("DSD ", [UInt8](repeating: 0x69, count: bytesPerChannel * 2))
        )
        return Data(joined(Array("FRM8".utf8), big(UInt64(body.count), 8), body))
    }

    private func goodFiles() throws -> [(name: String, data: Data)] {
        var files = [("good.wav", Self.wav()), ("good.dsf", Self.dsf()), ("good.dff", Self.dff())]
        let source = tempDir.appendingPathComponent("good.wav")
        try files[0].1.write(to: source)
        guard let ffmpeg = ExternalToolLocator.ffmpegURL else { return files }
        for (name, codec) in [
            ("good.flac", "flac"), ("good.mp3", "libmp3lame"), ("good.m4a", "aac"), ("alac.m4a", "alac"),
            ("good.aiff", "pcm_s16be"), ("good.ogg", "vorbis"), ("good.opus", "libopus"), ("good.wv", "wavpack")
        ] {
            let url = tempDir.appendingPathComponent(name)
            let process = Process()
            process.executableURL = ffmpeg
            process.arguments = ["-nostdin", "-v", "error", "-y", "-i", source.path, "-c:a", codec, "-strict", "-2", url.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0, let data = try? Data(contentsOf: url) { files.append((name, data)) }
        }
        return files
    }

    // MARK: - Damage

    private static let extremes: [[UInt8]] = [
        [0xFF, 0xFF, 0xFF, 0xFF], [0x7F, 0xFF, 0xFF, 0xFF], [0xFF, 0xFF, 0xFF, 0x7F], [0x80, 0, 0, 0],
        [0, 0, 0, 0x80], [0, 0, 0, 0], [0, 0, 0, 1], [1, 0, 0, 0], [0xFF, 0xFF], [0, 0],
        [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F],
        [0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    ]

    private static func damage(_ data: Data, random: inout Random) -> Data {
        var bytes = [UInt8](data)
        for _ in 0...random.below(3) {
            guard bytes.count > 16 else { break }
            let span = [64, 192, 4_096, bytes.count][random.below(4)]
            let position = random.below(min(span, bytes.count - 9))
            switch random.below(6) {
            case 0: bytes[position] = UInt8(truncatingIfNeeded: random.next())
            case 1: bytes[position] ^= UInt8(1 << random.below(8))
            case 2, 3:
                for (offset, byte) in extremes[random.below(extremes.count)].enumerated() { bytes[position + offset] = byte }
            case 4: bytes.removeSubrange(position..<min(bytes.count, position + 1 + random.below(64)))
            default: bytes.removeSubrange((position + 1)...)
            }
        }
        return Data(bytes)
    }

    private func play(_ decoder: any PCMStreamDecoder, label: String) {
        let format = decoder.format
        XCTAssertTrue(format.sampleRate.isFinite && format.sampleRate > 0 && format.totalFrames >= 0, label)
        XCTAssertTrue((1...32).contains(format.channels), "\(label): \(format.channels) channels")
        guard (1...32).contains(format.channels) else { return }
        var samples = [Float](repeating: 0, count: 2_048 * format.channels)
        func read(_ times: Int) {
            for _ in 0..<times {
                let frames = samples.withUnsafeMutableBufferPointer {
                    (try? decoder.readFrames(into: $0.baseAddress!, maxFrames: 2_048)) ?? 0
                }
                XCTAssertLessThanOrEqual(frames, 2_048, label)
                guard frames > 0 else { return }
                let audible = samples.prefix(frames * format.channels).allSatisfy(\.isFinite)
                XCTAssertTrue(audible, "\(label): samples that are not numbers would reach the speakers")
            }
        }
        read(10)
        for target in [Int64(5_000), .max, 0] {
            try? decoder.seek(toFrame: target)
            read(2)
        }
        try? decoder.seek(toSeconds: 1e300)
        try? decoder.seek(toSeconds: .nan)
        read(1)

        // The same path the player uses to bring a song to the speaker's rate.
        try? decoder.seek(toFrame: 0)
        let resampler = StreamingStereoResampler(inputRate: format.sampleRate, outputRate: 48_000)
        var left = [Float](repeating: 0, count: 1_024), right = left
        for _ in 0..<4 {
            _ = left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    try? resampler.readStereoFrames(from: decoder, left: l.baseAddress!, right: r.baseAddress!, maxOutputFrames: 1_024)
                }
            }
        }
        decoder.close()
    }

    /// Each of these samples made the limiter turn the music down for a third of a second.
    func testInfiniteSamplesInAWavPackFileAreSilent() throws {
        // 64 frames of a tone, where samples 20 and 40 are infinite and sample 50 is not a number.
        let song = """
            d3Zwa3QBAAAQBAAAQAAAAAAAAABAAAAAhxjkENVe8N5oAndhdgAhFlJJRkYkAQAAV0FWRWZtdCAQAAAAAwABAEAfAAAAfQAABAAgAGRhdGEAAQAAQgNXV0dW
            SABDAwsMBgsDAAQCH+uJ6gUDkxpqG9gbCAIsAH5/ZQIAAAAAKgCKYAAAluuBKGVbkJOdfqAMjFMLGH8++u6XZsUGV7S541zNSLTfIyIR4upQ4q9rVOVK27+6
            cjpizSul3XTCXhccTi1PF35W8RshDv+SybY4+EJ1T6oNvvYTj/s7vXER2NkpN1TYuAf4ia3OZQ7bi8AR8McUMY/a31ZYMvJBs4DfNFLWyNGQdg/ozBOMisl4
            2JV0Uw3UIR8CFFX7RGt80s+wh/2v9y5IAJa6UaEWbuHPLhq69RA9g1BfNFkXbFAr3p8GMjX/jBcAALjLDi8McB63FBIDnMctldQAzyrxJzHAedxSSg0wAzyr
            xK/UAQCAwOmAKEsM8P8vAoe2PQQ=
            """
        let url = tempDir.appendingPathComponent("infinite.wv")
        try XCTUnwrap(Data(base64Encoded: song, options: .ignoreUnknownCharacters)).write(to: url)
        let decoder = try AudioDecoderFactory.open(url: url)
        defer { decoder.close() }
        var samples = [Float](repeating: 1, count: 64)
        XCTAssertEqual(try samples.withUnsafeMutableBufferPointer { try decoder.readFrames(into: $0.baseAddress!, maxFrames: 64) }, 64)
        XCTAssertEqual([samples[20], samples[40], samples[50]], [0, 0, 0])
        for index in 0..<64 where ![20, 40, 50].contains(index) {
            XCTAssertEqual(samples[index], 0.3 * sin(2 * .pi * Float(index) / 16), accuracy: 0.000_01)
        }
    }

    func testPlayingDamagedFilesNeverCrashes() async throws {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_DAMAGE_ROUNDS"].flatMap(Int.init) ?? 16
        let start = environment["SONOKEEP_DAMAGE_START"].flatMap(Int.init) ?? 0
        var opened: [String: Int] = [:]
        for (index, good) in try goodFiles().enumerated() {
            for round in start..<(start + rounds) {
                var random = Random(state: UInt64(index) << 32 | UInt64(round) | 1 << 60)
                let url = tempDir.appendingPathComponent("damaged-\(good.name)")
                // Round 0 stays undamaged, so a test that opens nothing cannot pass.
                try (round == 0 ? good.data : Self.damage(good.data, random: &random)).write(to: url)
                let label = "\(good.name) round \(round)"
                if environment["SONOKEEP_DAMAGE_LOG"] != nil { FileHandle.standardError.write(Data("damage: \(label)\n".utf8)) }

                let isCoreAudio = !["ogg", "opus", "wv", "dsf", "dff"].contains(url.pathExtension)
                autoreleasepool {
                    if round % 8 == 0 || !isCoreAudio {
                        if let decoder = try? AudioDecoderFactory.open(url: url) {
                            opened[good.name, default: 0] += 1
                            play(decoder, label: label)
                        }
                    } else if let decoder = try? ExtAudioFileDecoder(url: url), (1...32).contains(decoder.format.channels) {
                        // Straight to Apple's decoder: the ffmpeg fallback would start a program for each bad file.
                        opened[good.name, default: 0] += 1
                        play(decoder, label: label)
                    }
                    if !isCoreAudio, url.pathExtension.hasPrefix("d"),
                       let decoder = try? AudioDecoderFactory.open(url: url, preferDoP: true) {
                        play(decoder, label: "\(label) DoP")
                    }
                }
                if round % 8 == 1 {
                    let track = (try? MetadataIO.readTrack(at: url).track) ?? Track(filePath: url.path)
                    _ = try? await SonicAnalysisEngine().analyze(track: track)
                    _ = try? await SpectralIntegrityAnalyzer().analyze(track: track)
                    _ = try? await MasterFingerprintAnalyzer().analyze(track: track)
                    _ = try? await HarmonicKeyAnalyzer().analyze(track: track)
                    _ = try? await WaveformAnalyzer().analyze(url: url, includeSpectral: true)
                    _ = try? await DynamicRangeScanner.scanTrack(at: url)
                    _ = try? await ReplayGainScanner.scanTrack(at: url)
                }
            }
        }
        if start == 0 {
            for (name, count) in opened { XCTAssertGreaterThan(count, 0, name) }
            XCTAssertGreaterThanOrEqual(opened.count, ExternalToolLocator.ffmpegURL == nil ? 3 : 11, "\(opened)")
        }
        print("Damaged playback: files that still opened \(opened)")
    }

    /// Headers that claim more channels or a higher rate than any recording has. The player sizes its memory from both.
    func testImpossibleFormatsAreRefused() throws {
        func write(_ name: String, _ data: Data) throws -> URL {
            let url = tempDir.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }
        for (name, data) in [
            ("rate.wav", Self.wav(sampleRate: 4_000_000_000 / 2, frames: 4_000)),
            ("slow.wav", Self.wav(sampleRate: 3, frames: 4_000)),
            ("channels.wav", Self.wav(channels: 2_000, frames: 40))
        ] {
            let url = try write(name, data)
            // ffmpeg, where there is one, may still offer its own guess. That has to be a format that can be played.
            if let decoder = try? AudioDecoderFactory.open(url: url) {
                XCTAssertTrue((1_000...6_200_000).contains(decoder.format.sampleRate), "\(name): \(decoder.format.sampleRate) Hz")
                play(decoder, label: name)
            }
        }

        // Sizes close to the largest number there is used to overflow while reading the header.
        for file in [Self.dsf(), Self.dff()] {
            for position in stride(from: 4, to: 140, by: 4) {
                var bytes = [UInt8](file)
                for offset in 0..<8 { bytes[position + offset] = 0xFF }
                let url = try write(file.starts(with: Data("DSD ".utf8)) ? "sizes.dsf" : "sizes.dff", Data(bytes))
                if let decoder = try? AudioDecoderFactory.open(url: url) { play(decoder, label: "sizes at \(position)") }
            }
        }

        // Cue sheets can hold any time.
        let song = try write("song.wav", Self.wav())
        for (from, to) in [(1e300, 2e300), (0, .infinity), (.nan, .nan), (-5, -1), (0.1, 1e300)] as [(Double, Double)] {
            if let decoder = try? AudioDecoderFactory.open(url: song, startSeconds: from, endSeconds: to) {
                play(decoder, label: "cue \(from)–\(to)")
            }
        }
    }

    /// A file can carry more channels than the converter can write. It used to run past the end of its buffer.
    func testFilesWithTwelveChannelsPlayAndAreNotConvertedInPart() async throws {
        guard let ffmpeg = ExternalToolLocator.ffmpegURL else { throw XCTSkip("Needs ffmpeg") }
        let source = tempDir.appendingPathComponent("twelve.wav")
        try Self.wav(channels: 12, frames: 20_000).write(to: source)
        let wavPack = tempDir.appendingPathComponent("twelve.wv")
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = ["-nostdin", "-v", "error", "-y", "-i", source.path, "-c:a", "wavpack", wavPack.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        for url in [source, wavPack] where FileManager.default.fileExists(atPath: url.path) {
            let decoder = try AudioDecoderFactory.open(url: url)
            XCTAssertEqual(decoder.format.channels, 12, url.lastPathComponent)
            play(decoder, label: url.lastPathComponent)
            _ = try? await AudioFingerprinter.fingerprint(for: url)
            _ = try? await ReplayGainScanner.scanTrack(at: url)
            _ = try? await DynamicRangeScanner.scanTrack(at: url)
            let output = tempDir.appendingPathComponent("\(url.pathExtension)-converted.m4a")
            XCTAssertThrowsError(try FormatConverter.convertWithCoreAudio(
                sourceURL: url, outputURL: output, preset: ConversionPreset(id: "alac", name: "ALAC", targetFormat: .alac)
            ), "Converting 12 channels must say no instead of dropping four")
        }
    }
}

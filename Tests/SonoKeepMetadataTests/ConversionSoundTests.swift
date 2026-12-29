import AudioToolbox
import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// What the converter and the permanent gain do to the sound, measured on finished files.
final class ConversionSoundTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = try TestAudioFixtures.makeTempDirectory(prefix: "ConversionSound")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Dither

    /// A tone of a third of the smallest 16-bit step. Plain rounding would remove it, dither keeps it under even noise.
    func testQuietToneSurvivesRoundingTo16Bits() throws {
        let source = try write("quiet.wav", [tone(997, 1e-5, rate: 44_100, frames: 88_200)], rate: 44_100, bits: 24)
        let song = try XCTUnwrap(CoreAudioSongFile.open(source).song)
        defer { song.close() }
        var format = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        XCTAssertEqual(ExtAudioFileSetProperty(song.ext, kExtAudioFileProperty_ClientDataFormat, size, &format), noErr)
        ConversionQuality.useBest(for: song.ext, dither: true)

        var samples: [Float] = []
        var block = [Int16](repeating: 0, count: 8_192)
        while true {
            var frames: UInt32 = 8_192
            let status = block.withUnsafeMutableBytes { raw -> OSStatus in
                var list = AudioBufferList(
                    mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 16_384, mData: raw.baseAddress)
                )
                return ExtAudioFileRead(song.ext, &frames, &list)
            }
            XCTAssertEqual(status, noErr)
            guard status == noErr, frames > 0 else { break }
            samples += block[0..<Int(frames)].map { Float($0) / 32_768 }
        }
        XCTAssertEqual(samples.count, 88_200)
        let result = measure(samples, hz: 997, rate: 44_100)
        let harmonics = [3.0, 5, 7].map { measure(samples, hz: 997 * $0, rate: 44_100).level }
        let text = "tone and noise \(result), harmonics \(harmonics)"
        XCTAssertEqual(result.level, -100, accuracy: 0.5, text)
        // Rounding and triangular dither together: half a step, -96.3 dBFS.
        XCTAssertEqual(result.rest, -96.3, accuracy: 0.8, text)
        XCTAssertLessThan(try XCTUnwrap(harmonics.max()), -125, text)
    }

    func testNewSampleRateAt16BitsIsDithered() async throws {
        let loud = try write("loud.wav", [tone(997, 0.5, rate: 44_100, frames: 44_100)], rate: 44_100, bits: 16)
        let silent = try write("silent.wav", [[Float](repeating: 0, count: 44_100)], rate: 44_100, bits: 16)
        for format in formats([.wav, .alac]) {
            let tone = try read(try await convert(loud, to: format, rate: 48_000))
            let result = measure(tone.channels[0], hz: 997, rate: tone.rate)
            // Without the tone itself, which would leak into the measurement of its harmonic.
            let harmonic = measure(tone.channels[0], hz: 2_991, rate: tone.rate, without: 997).level
            let text = "\(format): \(result), third harmonic \(harmonic)"
            XCTAssertEqual(tone.rate, 48_000)
            XCTAssertEqual(tone.channels[0].count, 48_000, text)
            XCTAssertEqual(result.level, -6.02, accuracy: 0.05, text)
            // The source's own rounding and the new one with dither.
            XCTAssertEqual(result.rest, -95.1, accuracy: 1, text)
            XCTAssertLessThan(harmonic, -110, text)

            let silence = try read(try await convert(silent, to: format, rate: 48_000))
            let noise = measure(silence.channels[0], hz: 0, rate: 48_000).rest
            XCTAssertLessThan(noise, -95.5, "\(format): noise in silence")
        }
    }

    // MARK: - Copies

    func testCopiesHoldTheSameSamples() async throws {
        var random = Noise(state: 11)
        // 5.1 with a different noise on each channel also shows a wrong order. The short ones end inside the first packet.
        for (channels, frames) in [(2, 5_000), (6, 4_500), (2, 1), (1, 3), (2, 500)] {
            for bits in [16, 24] {
                // Surround as loud as real music. Noise near full scale in 5.1 with 24 bits comes back empty from Apple Lossless.
                let loudness: Float = channels > 2 ? 0.2 : 1
                let noise = (0..<channels).map { _ in (0..<frames).map { _ in random.next() * loudness } }
                let source = try write("copy-\(channels)-\(frames)-\(bits).wav", noise, rate: 48_000, bits: bits)
                let original = try read(source)
                XCTAssertEqual(original.channels.count, channels)
                // FLAC has no blocks this short.
                for format in formats([.wav, .aiff, .alac]) where format != .flac || frames >= 16 {
                    let copy = try await convert(source, to: format)
                    let result = try read(copy)
                    let name = "\(format), \(channels) channels, \(frames) frames, \(bits) bits"
                    XCTAssertEqual(result.rate, 48_000, name)
                    XCTAssertEqual(result.channels.map(\.count), original.channels.map(\.count), name)
                    XCTAssertTrue(result.channels == original.channels, "\(name): samples changed")
                    XCTAssertEqual(try MetadataIO.readTrack(at: copy).track.bitDepth, bits, name)
                }
            }
        }
    }

    /// Either the music comes back, or the conversion says that it failed. It never leaves an empty file behind.
    func testAConversionNeverSucceedsWithAnEmptyFile() async throws {
        var random = Noise(state: 5)
        let noise = (0..<6).map { _ in (0..<4_500).map { _ in random.next() } }
        let source = try write("loud-surround.wav", noise, rate: 48_000, bits: 24)
        do {
            let copy = try await convert(source, to: .alac)
            XCTAssertEqual(try read(copy).channels.map(\.count), [Int](repeating: 4_500, count: 6))
        } catch {
            let entries = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: []
            )
            let strayOutputs = entries.filter { $0.lastPathComponent != source.lastPathComponent }
            XCTAssertTrue(
                strayOutputs.isEmpty,
                "Failed conversion must not leave empty or partial output file(s) behind: \(strayOutputs.map(\.lastPathComponent))"
            )
        }
    }

    // MARK: - Sample rate

    func testHiResTo44IsCleanAndComplete() async throws {
        let frames = 48_000
        let bass = tone(1_000, 0.5, rate: 96_000, frames: frames), tooHigh = tone(24_500, 0.5, rate: 96_000, frames: frames)
        let source = try write("hires.wav", [bass, tooHigh], rate: 96_000, bits: 24)
        // One short pulse near each end.
        func pulses(_ rate: Double, _ count: Int) -> [Float] {
            (0..<count).map { frame -> Float in
                let time = Double(frame) / rate
                let a = (time - 0.0004) / 60e-6, b = (time - 0.4996) / 60e-6
                return Float(0.5 * (exp(-a * a / 2) + exp(-b * b / 2)))
            }
        }
        let ends = try write("ends.wav", [pulses(96_000, frames)], rate: 96_000, bits: 24)
        for format in formats([.wav, .alac]) {
            let out = try read(try await convert(source, to: format, rate: 44_100))
            let low = measure(out.channels[0], hz: 1_000, rate: 44_100), folded = measure(out.channels[1], hz: 0, rate: 44_100)
            let text = "\(format): 1 kHz \(low), what is left of 24.5 kHz \(folded.rest)"
            XCTAssertEqual(out.channels[0].count, 22_050, text)
            XCTAssertEqual(low.level, -6.02, accuracy: 0.05, text)
            XCTAssertLessThan(low.rest, -115, text)
            XCTAssertLessThan(folded.rest, -100, text)

            let pulse = try read(try await convert(ends, to: format, rate: 44_100)).channels[0]
            let wanted = pulses(44_100, 22_050)
            XCTAssertEqual(pulse.count, wanted.count, "\(format)")
            for (part, range) in [("start", 0..<11_025), ("end", 11_025..<22_050)] where pulse.count == wanted.count {
                let found = centre(pulse[range]), should = centre(wanted[range])
                let level = 10 * log10(max(found.energy, 1e-30) / should.energy), delay = found.at - should.at
                XCTAssertEqual(level, 0, accuracy: 0.05, "\(format), \(part): level \(level) dB, delay \(delay) samples")
                XCTAssertEqual(delay, 0, accuracy: 0.5, "\(format), \(part): level \(level) dB, delay \(delay) samples")
            }
        }
    }

    // MARK: - Above full scale

    /// A floating-point file may hold peaks above full scale. They were cut off.
    func testFloatingPointPeaksAreNotCutOff() async throws {
        let source = try write("float.wav", [tone(997, 2, rate: 44_100, frames: 22_050)], rate: 44_100, bits: 32)
        let original = try read(source)
        XCTAssertTrue(FormatConverter.isFloatingPoint(source))

        let wav = try await convert(source, to: .wav)
        XCTAssertTrue(FormatConverter.isFloatingPoint(wav))
        XCTAssertTrue(try read(wav).channels == original.channels, "WAV can hold the samples as they are")
        let kept = try await FormatConverter.convert(
            track: try MetadataIO.readTrack(at: source).track, outputURL: folder.appendingPathComponent("kept.wav"), preset: preset(.wav, rate: nil)
        )
        XCTAssertNil(kept.turnedDownDb)

        for format in formats([.aiff, .alac]) {
            for rate in [nil, 48_000] {
                var track = try MetadataIO.readTrack(at: source).track
                track.replayGainTrackDb = -12
                let file = folder.appendingPathComponent("fits-\(rate ?? 0).\(format.defaultFileExtension)")
                let result = try await FormatConverter.convert(track: track, outputURL: file, preset: preset(format, rate: rate))
                let out = try read(file)
                let tone = measure(out.channels[0], hz: 997, rate: out.rate)
                XCTAssertEqual(tone.level, rate == nil ? 0 : -0.1, accuracy: 0.05, "\(format): \(tone)")
                XCTAssertLessThan(tone.rest, -110, "\(format): \(tone)")
                // ReplayGain has to know that the song is now 6 dB quieter.
                XCTAssertEqual(try XCTUnwrap(result.outputTrack.replayGainTrackDb), -6, accuracy: 0.2, "\(format)")
                // And the listener is told.
                XCTAssertEqual(try XCTUnwrap(result.turnedDownDb), 6, accuracy: 0.2, "\(format)")
            }
        }
    }

    // MARK: - Permanent gain

    func testPermanentGainKeepsTheFormatAndStopsAtFullScale() async throws {
        try requireFFmpeg()
        for bits in [16, 24] {
            for (name, amplitude) in [("loud", 0.9), ("quiet", 0.05)] {
                let samples = [tone(997, amplitude, rate: 48_000, frames: 24_000), tone(1_500, amplitude / 2, rate: 48_000, frames: 24_000)]
                let wav = try write("\(name)-\(bits).wav", samples, rate: 48_000, bits: bits)
                let flac = folder.appendingPathComponent("\(name)-\(bits).flac")
                try TestAudioFixtures.encodeWithFFmpeg(inputWAV: wav, outputURL: flac, extraArgs: ["-c:a", "flac"])
                for source in [wav, flac] {
                    let before = try Data(contentsOf: source)
                    let output = folder.appendingPathComponent("louder-\(name)-\(bits).\(source.pathExtension)")
                    try await ReplayGainScanner.applyPermanentGainAdjustment(url: source, gainDb: 6, outputURL: output, createBackup: false)
                    XCTAssertEqual(try Data(contentsOf: source), before, "The original must stay as it is")

                    let out = try read(output)
                    let left = measure(out.channels[0], hz: 997, rate: 48_000), right = measure(out.channels[1], hz: 1_500, rate: 48_000)
                    let text = "\(output.lastPathComponent): left \(left), right \(right)"
                    let wanted = name == "loud" ? -0.1 : 20 * log10(amplitude) + 6
                    XCTAssertEqual(left.level, wanted, accuracy: 0.06, text)
                    XCTAssertEqual(right.level, wanted - 6.02, accuracy: 0.06, text)
                    XCTAssertLessThan(left.rest, bits == 16 ? -92 : -130, text)
                    XCTAssertEqual(out.rate, 48_000)
                    XCTAssertEqual(out.channels.map(\.count), [24_000, 24_000], text)
                    XCTAssertEqual(try MetadataIO.readTrack(at: output).track.bitDepth, bits, text)
                }
            }
        }

        // Turning down a floating-point file must neither cut its peaks nor change its kind.
        let float = try write("gain-float.wav", [tone(997, 2, rate: 48_000, frames: 24_000)], rate: 48_000, bits: 32)
        try await ReplayGainScanner.applyPermanentGainAdjustment(url: float, gainDb: -3, outputURL: float, createBackup: false)
        let result = measure(try read(float).channels[0], hz: 997, rate: 48_000)
        XCTAssertTrue(FormatConverter.isFloatingPoint(float))
        XCTAssertEqual(result.level, 3.02, accuracy: 0.02, "\(result)")
        XCTAssertLessThan(result.rest, -120, "\(result)")
    }

    func testPermanentGainKeepsTheKindOfWavPackSamples() {
        func arguments(_ bits: Int, float: Bool = false) -> String {
            ReplayGainScanner.permanentGainArguments(
                gainDb: -3, format: .wavpack, bitDepth: bits, bitrateKbps: 0, isFloatingPoint: float
            ).joined(separator: " ")
        }
        XCTAssertTrue(arguments(16).contains("osf=s16p:dither_method=triangular"))
        XCTAssertTrue(arguments(24).contains("osf=s32p -bits_per_raw_sample 24 -c:a wavpack"))
        XCTAssertTrue(arguments(32, float: true).contains("osf=fltp -c:a wavpack"))
    }

    func testFailedPermanentGainLeavesTheSongAlone() async throws {
        try requireFFmpeg()
        let full = try write("full.wav", [tone(997, 1, rate: 48_000, frames: 24_000)], rate: 48_000, bits: 16)
        let dsd = folder.appendingPathComponent("one-bit.dsf")
        try TestAudioFixtures.writeSyntheticDSF(to: dsd)
        // No room for more, and a format ffmpeg can read but not write.
        for (song, gain) in [(full, 3.0), (dsd, -3.0)] {
            let before = try Data(contentsOf: song)
            do {
                try await ReplayGainScanner.applyPermanentGainAdjustment(url: song, gainDb: gain, outputURL: song, createBackup: false)
                XCTFail("\(song.lastPathComponent) can't be changed")
            } catch {}
            XCTAssertEqual(try Data(contentsOf: song), before, song.lastPathComponent)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, ["full.wav", "one-bit.dsf"], "Nothing may be left behind")
    }

    // MARK: - Helpers

    /// FLAC is written by ffmpeg, so it is only tested where that is installed.
    private func formats(_ native: [AudioFormat]) -> [AudioFormat] {
        native + (ExternalToolLocator.ffmpegURL == nil ? [] : [.flac])
    }

    private func requireFFmpeg() throws {
        try XCTSkipIf(ExternalToolLocator.ffmpegURL == nil, "ffmpeg is not installed")
    }

    private func preset(_ format: AudioFormat, rate: Int? = nil) -> ConversionPreset {
        ConversionPreset(id: "t", name: "t", targetFormat: format, targetSampleRate: rate)
    }

    private func convert(_ source: URL, to format: AudioFormat, rate: Int? = nil) async throws -> URL {
        let name = source.deletingPathExtension().lastPathComponent
        let output = folder.appendingPathComponent("\(name)-\(rate ?? 0)-new.\(format.defaultFileExtension)")
        let track = try MetadataIO.readTrack(at: source).track
        _ = try await FormatConverter.convert(track: track, outputURL: output, preset: preset(format, rate: rate))
        return output
    }

    private func tone(_ hz: Double, _ amplitude: Double, rate: Double, frames: Int) -> [Float] {
        let step = 2 * Double.pi * hz / rate
        return (0..<frames).map { Float(amplitude * sin(step * Double($0))) }
    }

    private func centre(_ samples: ArraySlice<Float>) -> (energy: Double, at: Double) {
        var energy = 0.0, moment = 0.0
        for (frame, sample) in zip(samples.indices, samples) {
            let power = Double(sample) * Double(sample)
            energy += power
            moment += power * Double(frame)
        }
        return (energy, moment / max(energy, 1e-30))
    }

    /// Peak level of the tone and RMS level of everything else, in dBFS, without the first and last tenth.
    private func measure(
        _ samples: [Float], hz: Double, rate: Double, without other: Double? = nil
    ) -> (level: Double, rest: Double) {
        var middle = samples.dropFirst(samples.count / 10).dropLast(samples.count / 10).map { Double($0) }
        guard !middle.isEmpty else { return (-300, 300) }
        if let other {
            let (a, b) = fit(middle, step: 2 * Double.pi * other / rate)
            for frame in middle.indices {
                let angle = 2 * Double.pi * other / rate * Double(frame)
                middle[frame] -= a * sin(angle) + b * cos(angle)
            }
        }
        let step = 2 * Double.pi * hz / rate
        let (a, b) = fit(middle, step: step)
        var rest = 0.0
        for (frame, x) in middle.enumerated() {
            let left = x - a * sin(step * Double(frame)) - b * cos(step * Double(frame))
            rest += left * left
        }
        return (10 * log10(max(a * a + b * b, 1e-30)), 10 * log10(max(rest / Double(middle.count), 1e-30)))
    }

    /// The sine and cosine of one frequency that come closest to the samples.
    private func fit(_ middle: [Double], step: Double) -> (sine: Double, cosine: Double) {
        var ss = 0.0, cc = 0.0, sc = 0.0, xs = 0.0, xc = 0.0
        for (frame, x) in middle.enumerated() {
            let s = sin(step * Double(frame)), c = cos(step * Double(frame))
            ss += s * s
            cc += c * c
            sc += s * c
            xs += x * s
            xc += x * c
        }
        let determinant = ss * cc - sc * sc
        let a = determinant > 1 ? (xs * cc - xc * sc) / determinant : 0
        let b = determinant > 1 ? (xc * ss - xs * sc) / determinant : 0
        return (a, b)
    }

    private func read(_ url: URL) throws -> (channels: [[Float]], rate: Double) {
        var result: [[Float]] = []
        var sampleRate = 0.0
        try ReplayGainScanner.streamInterleavedPCM(from: url) { samples, frames, channels, rate in
            if result.isEmpty { result = [[Float]](repeating: [], count: channels) }
            sampleRate = rate
            for channel in 0..<channels {
                result[channel] += (0..<frames).map { samples[$0 * channels + channel] }
            }
        }
        XCTAssertFalse(result.isEmpty, "\(url.lastPathComponent) is empty")
        return (result.isEmpty ? [[]] : result, sampleRate)
    }

    /// Whole numbers of 16 or 24 bits, or 32-bit floating point.
    private func write(_ name: String, _ channels: [[Float]], rate: Int, bits: Int) throws -> URL {
        func little(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        let count = channels.count, frames = channels[0].count, bytes = bits / 8
        var audio: [UInt8] = []
        audio.reserveCapacity(frames * count * bytes)
        let scale = Double(1 << (bits - 1))
        for frame in 0..<frames {
            for channel in channels {
                let sample = channel[frame]
                let value = bits == 32
                    ? Int(sample.bitPattern) : Int(max(-scale, min(scale - 1, (Double(sample) * scale).rounded())))
                audio += little(value, bytes)
            }
        }
        var file = Array("RIFF".utf8) + little(36 + audio.count, 4) + Array("WAVEfmt ".utf8)
        file += little(16, 4) + little(bits == 32 ? 3 : 1, 2) + little(count, 2) + little(rate, 4)
        file += little(rate * count * bytes, 4) + little(count * bytes, 2) + little(bits, 2)
        file += Array("data".utf8) + little(audio.count, 4) + audio
        if audio.count % 2 == 1 { file.append(0) }
        let url = folder.appendingPathComponent(name)
        try Data(file).write(to: url)
        return url
    }

    /// Repeatable noise.
    private struct Noise {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) - 0.5) * 1.8
        }
    }
}

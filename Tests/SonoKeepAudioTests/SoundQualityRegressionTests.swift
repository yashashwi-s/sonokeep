import AudioToolbox
import CoreAudio
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepMetadata

/// Things a listener would hear, checked against known answers.
final class SoundQualityRegressionTests: XCTestCase {

    // MARK: - Crossfeed

    /// Each side's own sound plus the bleed from the other side must stay even, or voices in the middle sound hollow.
    func testCrossfeedKeepsCentredSoundEven() {
        for preset in [CrossfeedPreset.default, .cmoy, .jmeier] {
            var previous = 0.1
            for hz in stride(from: 50.0, through: 16_000.0, by: 50.0) {
                let r = CrossfeedDifference.response(preset: preset, sampleRate: 48_000, frequencyHz: hz)
                let centre = 20 * log10(hypot(r.directReal + r.crossReal, r.directImaginary + r.crossImaginary))
                XCTAssertLessThan(centre, 0.1, "\(preset) at \(hz) Hz")
                XCTAssertGreaterThan(centre, -2.0, "\(preset) at \(hz) Hz")
                XCTAssertLessThan(centre, previous + 0.02, "\(preset) has a dip below \(hz) Hz")
                previous = centre
            }
        }
    }

    // MARK: - Impulse responses

    /// Blending the filtered and the original sound must not turn into a comb filter.
    func testConvolutionHalfMixStaysInStep() throws {
        let engine = ConvolutionEngine(sampleRate: 48_000)
        var impulse = [Float](repeating: 0, count: 900)
        impulse[0] = 1
        _ = try engine.loadRawImpulse(left: impulse, right: impulse, sampleRate: 48_000)
        engine.updateSettings(ConvolutionSettings(
            isEnabled: true, impulseFilePath: "memory://delta", impulseDisplayName: "Delta",
            wetDryMix: 0.5, gainDb: 0, autoNormalizeGain: false
        ))
        engine.reset()
        let input = noise(frames: 8_192, amplitude: 0.4)
        var left = input, right = input
        for start in stride(from: 0, to: input.count, by: 256) {
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    engine.processStereo(left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: 256)
                }
            }
        }
        let delay = ConvolutionEngine.blockSize
        for i in delay..<input.count {
            XCTAssertEqual(left[i], input[i - delay], accuracy: 2e-4)
        }
    }

    // MARK: - Limiter

    /// Three decibels over full scale, held back without audible distortion.
    func testLimiterStaysCleanInTheBass() {
        for hz in [50.0, 997.0] {
            let rate = 48_000.0
            let processor = ReplayGainProcessor(sampleRate: rate)
            processor.configure(computation: .unity, preventClipping: true, sampleRate: rate, immediate: true)
            let frames = 96_000
            var left = (0..<frames).map { Float(1.4125 * sin(2 * .pi * hz * Double($0) / rate)) }
            var right = left
            for start in stride(from: 0, to: frames, by: 512) {
                let count = min(512, frames - start)
                left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        processor.processLimiterStereo(
                            left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: count, dspActive: true
                        )
                    }
                }
            }
            let settled = left[48_000...].map(Double.init)
            XCTAssertLessThanOrEqual(settled.map(abs).max() ?? 9, 1.0001)
            XCTAssertLessThan(distortionDB(settled, hz: hz, rate: rate), -60, "\(hz) Hz")
        }
    }

    // MARK: - Volume and mute

    func testVolumeAndMuteWorkOnEveryPCMOutput() {
        let state = renderState(rate: 48_000)
        let track = Track(filePath: "/a.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2, isLossless: true)
        state.setBitPerfectAllowed(true)
        state.setVolume(0.25, muted: false)
        state.resetForNewStream(track: track, startSeconds: 0, sampleRate: 48_000, isDoP: false, fadeInMs: 0)
        let ones = [Float](repeating: 0.8, count: 1_024)
        _ = ones.withUnsafeBufferPointer { state.ringBuffer.write(left: $0.baseAddress!, right: $0.baseAddress!, frameCount: 1_024) }
        XCTAssertEqual(render(state, frames: 256).last ?? 9, 0.2, accuracy: 1e-3)
        state.setVolume(0.25, muted: true)
        // The level glides down over about 80 ms so that muting never clicks.
        for _ in 0..<12 {
            _ = ones.withUnsafeBufferPointer { state.ringBuffer.write(left: $0.baseAddress!, right: $0.baseAddress!, frameCount: 512) }
            _ = render(state, frames: 512)
        }
        XCTAssertEqual(render(state, frames: 128).last ?? 9, 0, accuracy: 1e-6)
    }

    // MARK: - Equalizer presets

    func testBuiltInPresetsNeverPushAboveFullScale() {
        for preset in EQPreset.builtIns {
            let snapshot = EQResponseSnapshotBuilder.evaluate(
                settings: EQSettings(isEnabled: true, preampDb: preset.preampDb, graphicGainsDb: preset.graphicGainsDb, parametricBands: preset.parametricBands),
                sampleRate: 44_100
            )
            XCTAssertLessThan(snapshot.magnitudeDb.max() ?? 9, 0.05, preset.name)
        }
    }

    // MARK: - Loudness

    func testSurroundLoudnessUsesTheStandardWeights() {
        func lufs(channel: Int) -> Double {
            let frames = 48_000 * 3
            var pcm = [Float](repeating: 0, count: frames * 6)
            for i in 0..<frames { pcm[i * 6 + channel] = Float(0.1 * sin(2 * .pi * 997 * Double(i) / 48_000)) }
            let fingerprint = MasterFingerprintAnalyzer.analyzePCM(interleaved: pcm, sampleRate: 48_000, channels: 6)
            let scanned = DynamicRangeScanner.analyzePCM(samples: pcm, sampleRate: 48_000, channels: 6)
            XCTAssertEqual(fingerprint.integratedLUFS, scanned.integratedLUFS, accuracy: 0.05, "channel \(channel)")
            return fingerprint.integratedLUFS
        }
        let front = lufs(channel: 0)
        XCTAssertEqual(front, -23.0, accuracy: 0.1)
        XCTAssertEqual(lufs(channel: 2), front, accuracy: 0.05, "centre")
        XCTAssertEqual(lufs(channel: 4), front + 1.5, accuracy: 0.05, "surround")
        XCTAssertEqual(lufs(channel: 3), -70, accuracy: 0.01, "LFE does not count")
    }

    func testChunkSizeDoesNotChangeTheReplayGainResult() {
        let samples = noise(frames: 48_000 * 2, amplitude: 0.5)
        let whole = ReplayGainScanner.analyzePCM(samples: [samples, samples], sampleRate: 48_000)
        var accumulator = ReplayGainScanner.LoudnessAccumulator(sampleRate: 48_000, channels: 2)
        let interleaved = samples.flatMap { [$0, $0] }
        interleaved.withUnsafeBufferPointer { buffer in
            for start in stride(from: 0, to: samples.count, by: 777) {
                accumulator.consumeInterleaved(buffer.baseAddress! + start * 2, frameCount: min(777, samples.count - start))
            }
        }
        let chunked = accumulator.finish().trackResult
        XCTAssertEqual(chunked.integratedLUFS, whole.integratedLUFS, accuracy: 1e-9)
        XCTAssertEqual(chunked.truePeak, whole.truePeak, accuracy: 1e-9)
    }

    /// Peaks between the samples: a sine at a quarter of the sample rate, sampled away from its crest.
    func testTruePeakFindsPeaksBetweenSamples() {
        let tone = (0..<9_600).map { index -> Float in
            let phase: Double = .pi / 2 * Double(index) + .pi / 4
            return Float(sin(phase))
        }
        let truePeak = ReplayGainScanner.analyzePCM(samples: [tone], sampleRate: 48_000).truePeak
        XCTAssertEqual(20 * log10(truePeak), 0, accuracy: 0.1)
    }

    // MARK: - A/B matching

    func testLevelMatchOnlyEverTurnsDown() {
        XCTAssertEqual(LevelMatch(gainForB: 3).trimADb, -3)
        XCTAssertEqual(LevelMatch(gainForB: 3).trimBDb, 0)
        XCTAssertEqual(LevelMatch(gainForB: -2).trimADb, 0)
        XCTAssertEqual(LevelMatch(gainForB: -2).trimBDb, -2)
    }

    // MARK: - Is it really hi-res?

    func testUpsampledFileIsFlaggedButASoftRecordingIsNot() {
        let rate = 96_000.0
        // White noise that stops at 22 kHz, as after converting a CD to 96 kHz.
        let upsampled = lowPassed(noise(frames: 200_000, amplitude: 0.3), cutoff: 22_000, rate: rate, taps: 511)
        // A quiet recording whose treble fades away gently.
        var soft = noise(frames: 200_000, amplitude: 0.3)
        for _ in 0..<4 {
            var y: Float = 0
            for i in soft.indices { y += 0.6 * (soft[i] - y); soft[i] = y }
        }
        let analyzer = SpectralIntegrityAnalyzer()
        func verdict(_ mono: [Float]) -> SpectralVerdict {
            analyzer.analyzePCM(interleavedSamples: mono, channels: 1, sampleRate: rate, renderSpectrogram: false).verdict
        }
        XCTAssertEqual(verdict(upsampled), .fakeHiRes)
        XCTAssertFalse(verdict(soft).isSuspect)
    }

    // MARK: - Helpers

    private func noise(frames: Int, amplitude: Float) -> [Float] {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        return (0..<frames).map { _ in
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return amplitude * (Float(seed >> 40) / Float(1 << 23) - 1)
        }
    }

    private func lowPassed(_ x: [Float], cutoff: Double, rate: Double, taps: Int) -> [Float] {
        let middle = taps / 2
        let h = (0..<taps).map { n -> Double in
            let t = Double(n - middle)
            let sinc = t == 0 ? 2 * cutoff / rate : sin(2 * .pi * cutoff / rate * t) / (.pi * t)
            let w = Double(n) / Double(taps - 1)
            return sinc * (0.42 - 0.5 * cos(2 * .pi * w) + 0.08 * cos(4 * .pi * w))
        }.map(Float.init)
        return (0..<(x.count - taps)).map { i in
            var sum: Float = 0
            for k in 0..<taps { sum += h[k] * x[i + k] }
            return sum
        }
    }

    /// Everything that is not the test tone, relative to it.
    // MARK: - Surround

    /// AAC and Apple Lossless store the centre channel first. It must not end up in the left speaker.
    func testSurroundChannelsKeepTheirPlace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("surround-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // One tone per channel, in the app's order.
        for tones in [[300.0, 500, 700], [300, 500, 700, 900, 1_100], [300, 500, 700, 60, 900, 1_100]] {
            let source = folder.appendingPathComponent("source-\(tones.count).wav")
            try wavFile(tones: tones, frames: 48_000).write(to: source)
            XCTAssertEqual(try dominantTones(in: source, candidates: tones), tones)

            for format in [AudioFormat.alac, .aac] {
                let output = folder.appendingPathComponent("\(format.rawValue)-\(tones.count).m4a")
                try FormatConverter.convertWithCoreAudio(
                    sourceURL: source,
                    outputURL: output,
                    preset: ConversionPreset(id: "t", name: "t", targetFormat: format, bitrateKbps: 320)
                )
                XCTAssertEqual(try dominantTones(in: output, candidates: tones), tones, "\(format) with \(tones.count) channels")

                var channels = 0
                var centre = 0.0
                try ReplayGainScanner.streamInterleavedPCM(from: output) { samples, frames, count, rate in
                    channels = count
                    for frame in 0..<frames {
                        let phase: Double = 2 * .pi * 700 * Double(frame) / rate
                        centre += Double(samples[frame * count + 2]) * sin(phase)
                    }
                }
                XCTAssertEqual(channels, tones.count)
                XCTAssertGreaterThan(abs(centre), 1, "Loudness scans read the centre from the wrong channel")
            }
        }
    }

    func testSurroundOrderOfUnusualLayouts() {
        let l = kAudioChannelLabel_Left, r = kAudioChannelLabel_Right, c = kAudioChannelLabel_Center
        let lfe = kAudioChannelLabel_LFEScreen
        let ls = kAudioChannelLabel_LeftSurround, rs = kAudioChannelLabel_RightSurround
        let lc = kAudioChannelLabel_LeftCenter, rc = kAudioChannelLabel_RightCenter
        // 7.1 AAC labels its main pair "left/right of centre".
        XCTAssertEqual(SurroundChannelOrder.toStandard(labels: [c, lc, rc, l, r, ls, rs, lfe]), [1, 2, 0, 7, 3, 4, 5, 6])
        XCTAssertNil(SurroundChannelOrder.toStandard(labels: [l, r, c, lfe, ls, rs]), "Already in order")
        XCTAssertNil(SurroundChannelOrder.toStandard(labels: [c, l, r, kAudioChannelLabel_CenterSurround]), "No known order")
        XCTAssertNil(SurroundChannelOrder.toStandard(labels: [l, l, c, lfe, ls, rs]), "Broken layout")
    }

    private func wavFile(tones: [Double], frames: Int) -> Data {
        let channels = tones.count
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let dataSize = UInt32(frames * channels * 2)
        let header: [Data] = [
            Data("RIFF".utf8), bytes(36 + dataSize), Data("WAVEfmt ".utf8), bytes(UInt32(16)),
            bytes(UInt16(1)), bytes(UInt16(channels)), bytes(UInt32(48_000)), bytes(UInt32(48_000 * channels * 2)),
            bytes(UInt16(channels * 2)), bytes(UInt16(16)), Data("data".utf8), bytes(dataSize),
        ]
        var wav = Data(header.joined())
        for frame in 0..<frames {
            for hz in tones { wav += bytes(Int16(6_000 * sin(2 * .pi * hz * Double(frame) / 48_000))) }
        }
        return wav
    }

    private func dominantTones(in url: URL, candidates: [Double]) throws -> [Double] {
        let decoder = try AudioDecoderFactory.open(url: url)
        defer { decoder.close() }
        let channels = decoder.format.channels
        var samples = [Float](repeating: 0, count: 24_000 * channels)
        var filled = 0
        while filled < 24_000 {
            let read = try samples.withUnsafeMutableBufferPointer {
                try decoder.readFrames(into: $0.baseAddress! + filled * channels, maxFrames: 24_000 - filled)
            }
            if read == 0 { break }
            filled += read
        }
        return (0..<channels).map { channel in
            candidates.max { a, b in
                func level(_ hz: Double) -> Double {
                    var s = 0.0, c = 0.0
                    for frame in 4_800..<filled {
                        let phase = 2 * .pi * hz * Double(frame) / 48_000
                        s += Double(samples[frame * channels + channel]) * sin(phase)
                        c += Double(samples[frame * channels + channel]) * cos(phase)
                    }
                    return s * s + c * c
                }
                return level(a) < level(b)
            } ?? 0
        }
    }

    // MARK: - Helpers

    private func distortionDB(_ x: [Double], hz: Double, rate: Double) -> Double {
        var s = 0.0, c = 0.0
        for (i, v) in x.enumerated() {
            s += v * sin(2 * .pi * hz * Double(i) / rate)
            c += v * cos(2 * .pi * hz * Double(i) / rate)
        }
        s *= 2 / Double(x.count); c *= 2 / Double(x.count)
        var rest = 0.0
        for (i, v) in x.enumerated() {
            let tone = s * sin(2 * .pi * hz * Double(i) / rate) + c * cos(2 * .pi * hz * Double(i) / rate)
            rest += (v - tone) * (v - tone)
        }
        return 10 * log10(rest / Double(x.count) / ((s * s + c * c) / 2))
    }

    private func renderState(rate: Double) -> AudioRenderState {
        AudioRenderState(
            ringBuffer: StereoPCMRingBuffer(capacityPowerOfTwo: 4_096),
            equalizer: EqualizerDSP(sampleRate: rate),
            crossfeed: CrossfeedDSP(preset: .off, sampleRate: rate),
            replayGainProcessor: ReplayGainProcessor(sampleRate: rate)
        )
    }

    private func render(_ state: AudioRenderState, frames: Int) -> [Float] {
        var left = [Float](repeating: 9, count: frames)
        var right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                let abl = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(abl.unsafeMutablePointer) }
                let bytes = UInt32(frames * MemoryLayout<Float>.size)
                abl[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: l.baseAddress!)
                abl[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: r.baseAddress!)
                state.render(into: abl.unsafeMutablePointer, frameCount: frames)
            }
        }
        return left
    }
}

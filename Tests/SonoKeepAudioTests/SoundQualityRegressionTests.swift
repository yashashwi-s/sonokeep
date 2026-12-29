import Accelerate
import AudioToolbox
import AVFoundation
import CoreAudio
import SonoKeepTestSupport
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

    /// The fast convolution against the plain sum it stands for, for filters of any length in blocks of any size.
    func testConvolutionEqualsTheDirectSum() throws {
        for round in 0..<8 {
            var dice = SeededRandom(UInt64(700 + round))
            func filter(_ length: Int) -> [Float] {
                let raw = (0..<length).map { _ in Float(dice.below(2_001) - 1_000) }
                let sum = max(1, raw.reduce(0) { $0 + abs($1) })
                return raw.map { $0 / sum * 4 }
            }
            let length = dice.pick([1, 511, 512, 513, 1 + dice.below(5_000)])
            let filters = [filter(length), filter(length)]
            let engine = ConvolutionEngine(sampleRate: 48_000)
            engine.updateSettings(ConvolutionSettings(autoNormalizeGain: false))
            _ = try engine.loadRawImpulse(left: filters[0], right: filters[1], sampleRate: 48_000)
            engine.updateSettings(ConvolutionSettings(
                isEnabled: true, impulseFilePath: "memory://noise", impulseDisplayName: "Noise",
                wetDryMix: 1, gainDb: 0, autoNormalizeGain: false
            ))
            engine.reset()
            let input = (0..<2).map { _ in (0..<16_384).map { _ in Float(dice.below(2_001) - 1_000) / 2_000 } }
            var left = input[0], right = input[1]
            var start = 0
            while start < input[0].count {
                let count = min(input[0].count - start, 1 + dice.below(1_500))
                left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in
                        engine.processStereo(left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: count)
                    }
                }
                start += count
            }
            let output = [left, right]
            let delay = ConvolutionEngine.blockSize
            for channel in 0..<2 {
                // Every 97th frame, after the start and the length of the filter.
                for frame in stride(from: delay + length + 4_096, to: 16_384, by: 97) {
                    var sum = 0.0
                    for tap in 0..<length { sum += Double(filters[channel][tap]) * Double(input[channel][frame - delay - tap]) }
                    XCTAssertEqual(Double(output[channel][frame]), sum, accuracy: 1e-5, "round \(round), \(length) taps, frame \(frame)")
                }
            }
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

    /// The converter plays the wave through the samples, not the samples. Reading at four times the rate finds its crests.
    func testLimiterKeepsTheWaveBetweenTheSamplesBelowFullScale() {
        let rate = 44_100.0
        let frames = 44_100
        // Every sample of this tone is at full scale or below, and the wave still rises 3 dB above it.
        let hidden = tone(hz: rate / 4, amplitude: 2.0.squareRoot(), phase: Double.pi / 4, rate: rate, frames: frames)
        XCTAssertLessThanOrEqual(hidden.map(abs).max() ?? 9, 1.0001)
        XCTAssertEqual(truePeak(hidden), 3.01, accuracy: 0.05)
        XCTAssertGreaterThan(standardTruePeak(hidden, rate: rate), 2.9)

        let hiss = lowPassed(noise(frames: frames, amplitude: 1), cutoff: 18_000, rate: rate, taps: 255)
        let hits = hiss.indices.map { i -> Float in
            let hit = Double(i % 5_513)
            let decay = Float(exp(-hit / 400))
            let thud = Float(sin(2 * Double.pi * 60 * hit / rate))
            return decay * (hiss[i] + thud)
        }
        let drums = lowPassed(hits, cutoff: 20_000, rate: rate, taps: 255)
        let clipped = hiss.map { sample -> Float in max(-1, min(1, sample * 4)) * 1.41 }
        var signals: [(name: String, samples: [Float])] = []
        signals.append(("hidden crest", hidden))
        signals.append(("hidden crest, samples at -2.5 dB", hidden.map { $0 * 0.75 }))
        signals.append(("tone near the top", tone(hz: 0.45 * rate, amplitude: 1.41, phase: 0.3, rate: rate, frames: frames)))
        signals.append(("hiss", hiss.map { $0 * 2 }))
        signals.append(("drums +12 dB", drums.map { $0 * 4 }))
        signals.append(("clipped master +3 dB", clipped))
        for (name, input) in signals {
            XCTAssertGreaterThan(truePeak(input), 0.4, "\(name) has to be too loud, or this proves nothing")
            // The first moment after switching on is still limited by the samples alone, so that nothing has to jump.
            let output = Array(limited(input, rate: rate)[256...])
            let reading = truePeak(output)
            print("Limiter, \(name): in \(truePeak(input)) dBTP, out \(reading) dBTP, BS.1770 \(standardTruePeak(output, rate: rate)) dBTP")
            XCTAssertLessThan(reading, 0, name)
            XCTAssertLessThan(standardTruePeak(output, rate: rate), 0, name)
            XCTAssertGreaterThan(reading, -1, "\(name) is turned down further than needed")
            let otherBlocks = Array(limited(input, rate: rate, blocks: [441, 1, 1_024, 37])[256...])
            let difference = zip(output, otherBlocks).map { abs($0 - $1) }.max() ?? 9
            XCTAssertLessThan(difference, 1e-4, "\(name) depends on the buffer size")
        }
    }

    /// Below full scale the limiter only holds the sound back for a moment and changes no sample.
    func testLimiterLeavesMusicBelowFullScaleAsItIs() {
        let input = noise(frames: 12_000, amplitude: 0.35)
        let output = limited(input, rate: 48_000)
        let start = TruePeakLookahead.delay + TruePeakLookahead.blendFrames
        XCTAssertEqual(Array(output[start...]), Array(input[(start - TruePeakLookahead.delay)..<(input.count - TruePeakLookahead.delay)]))
    }

    /// Turning an effect on or off in the middle of a song neither clicks nor skips.
    func testLimiterComesAndGoesWithoutAClick() {
        let rate = 48_000.0
        let input = tone(hz: 200, amplitude: 0.8, rate: rate, frames: 24_000)
        let output = limited(input, rate: rate) { frame in (4_800..<14_400).contains(frame) }
        XCTAssertEqual(Array(output[..<4_608]), Array(input[..<4_608]))
        XCTAssertEqual(Array(output[15_360...]), Array(input[15_360...]), "Back to the untouched samples")
        XCTAssertLessThan(largestStep(output), largestStep(input) * 1.5)
        XCTAssertNotEqual(output[10_000], input[10_000])
    }

    /// Bit-perfect playback skips the effects, but only after the limiter has given back what it was holding.
    func testBitPerfectPlaybackWaitsForTheLimiter() {
        let rate = 48_000.0
        let state = renderState(rate: rate)
        let track = Track(filePath: "/a.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2, isLossless: true)
        state.setBitPerfectAllowed(true)
        state.setVolume(1, muted: false)
        state.replayGainProcessor.configure(computation: .unity, preventClipping: true, sampleRate: rate, immediate: true)
        state.resetForNewStream(track: track, startSeconds: 0, sampleRate: rate, isDoP: false, fadeInMs: 0)
        let input = tone(hz: 200, amplitude: 0.5, rate: rate, frames: 20_480)
        var output: [Float] = []
        for start in stride(from: 0, to: input.count, by: 512) {
            state.setAudioUnitsActive(start < 8_192)
            input.withUnsafeBufferPointer {
                _ = state.ringBuffer.write(left: $0.baseAddress! + start, right: $0.baseAddress! + start, frameCount: 512)
            }
            state.setBitPerfectAllowed(start >= 8_192)
            output += render(state, frames: 512)
        }
        XCTAssertLessThan(largestStep(output), largestStep(input) * 1.5)
        XCTAssertEqual(Array(output[16_384...]), Array(input[16_384...]))
    }

    /// A sleeping disk delivers the first samples late. The music still has to fade in, not begin at full level.
    func testMusicThatArrivesLateStillFadesIn() {
        let rate = 48_000.0
        let state = renderState(rate: rate)
        let track = Track(filePath: "/a.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2, isLossless: true)
        state.setVolume(1, muted: false)
        state.replayGainProcessor.configure(computation: .unity, preventClipping: false, sampleRate: rate, immediate: true)
        state.resetForNewStream(track: track, startSeconds: 0, sampleRate: rate, isDoP: false, fadeInMs: 15)
        var output = render(state, frames: 4_096)
        XCTAssertTrue(output.allSatisfy { $0 == 0 })
        let input = [Float](repeating: 0.8, count: 2_048)
        input.withUnsafeBufferPointer {
            _ = state.ringBuffer.write(left: $0.baseAddress!, right: $0.baseAddress!, frameCount: input.count)
        }
        output += render(state, frames: input.count)
        XCTAssertLessThan(largestStep(output), 0.01)
        XCTAssertEqual(output.last ?? 0, 0.8, accuracy: 0.0001)
    }

    // MARK: - Stop

    /// Stop counts at once. What still reaches the speakers glides to silence instead of breaking off in mid-wave.
    @MainActor
    func testStopFadesWithoutKeepingAnyoneWaiting() async throws {
        let (engine, output) = try playingEngine()
        let playing = try listen(to: output, frames: 1_000)
        XCTAssertGreaterThan(playing.map(abs).max() ?? 0, 0.1)
        engine.stop()
        XCTAssertEqual(engine.status, .stopped)
        XCTAssertTrue(output.isRunning)
        let ending = try listen(to: output, frames: 1_000)
        XCTAssertLessThan(largestStep(playing + ending), largestStep(playing) * 1.05)
        XCTAssertGreaterThan(ending.prefix(100).map(abs).max() ?? 0, 0.1, "It breaks off")
        XCTAssertEqual(ending.suffix(500).map(abs).max() ?? 9, 0)

        let isClosed = await eventually { !output.isRunning }
        XCTAssertTrue(isClosed, "The output has to close after the fade")
    }

    /// Exclusive and DoP playback get no fade: their samples reach the device as they are or not at all.
    @MainActor
    func testStopDoesNotTouchExclusiveOrDoPSamples() throws {
        let (exclusive, exclusiveOutput) = try playingEngine()
        exclusive.setExclusiveModeForTesting(true)
        exclusive.stop()
        XCTAssertFalse(exclusiveOutput.isRunning)

        let (dop, dopOutput) = try playingEngine()
        dop.setDoPActiveForTesting(true)
        dop.stop()
        XCTAssertFalse(dopOutput.isRunning)
    }

    /// Whoever hears only noise from a DAC that cannot play DSD pauses, turns DoP off and presses play. The output that was
    /// open for DoP must not go on then.
    @MainActor
    func testTurningDoPOffWhilePausedClosesItsOutput() throws {
        let (engine, output) = try playingEngine()
        let dac = AudioDeviceInfo(
            deviceID: 42, uid: "dac", name: "DAC", manufacturer: "Test", transportType: .usb, nominalSampleRate: 176_400,
            supportedSampleRates: [176_400], outputChannels: 2, supportsHogMode: true, isDefault: false
        )
        engine.configureProtectedOutputForTesting(device: dac, bitPerfectEnabled: true, isExclusiveModeActive: true, isDoPActive: true)
        engine.setStatusForTesting(.paused)
        var settings = PerDeviceAudioSettings(
            deviceUID: "dac", bitPerfectEnabled: true, exclusiveModeEnabled: true, dsdOverPCM: true, maxSampleRateHz: 192_000
        )
        engine.updateDeviceSettings(settings)
        XCTAssertTrue(output.isRunning, "Another setting leaves the output open")
        settings.dsdOverPCM = false
        engine.updateDeviceSettings(settings)
        XCTAssertFalse(output.isRunning)
        XCTAssertEqual(engine.status, .paused)
    }

    /// A second Stop lets the few milliseconds of fade-out end, closing in the middle of a wave would click. Quitting closes
    /// the output for good, also right after Stop.
    @MainActor
    func testQuittingClosesTheFadingOutput() throws {
        let (engine, output) = try playingEngine()
        engine.stop()
        XCTAssertTrue(output.isRunning)
        engine.stop()
        XCTAssertTrue(output.isRunning)
        engine.shutDownForTermination()
        XCTAssertFalse(output.isRunning)

        let (quitting, lastOutput) = try playingEngine()
        quitting.shutDownForTermination()
        XCTAssertFalse(lastOutput.isRunning)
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

    /// An engine in the middle of a tone, whose output is read by the test instead of a device.
    @MainActor
    private func playingEngine() throws -> (AudioPlaybackEngine, AVAudioEngine) {
        let engine = AudioPlaybackEngine()
        let track = Track(filePath: "/a.flac", format: .flac, sampleRate: 48_000, bitDepth: 24, channels: 2, durationSeconds: 60, isLossless: true)
        engine.configureLiveRenderStateForTesting(
            track: track, startSeconds: 0, sampleRate: 48_000, mediaSpeedRate: 1,
            renderedOutputFrames: 0, outputLatencySeconds: 0, stalePublishedTimeSeconds: 0
        )
        engine.renderState.setVolume(1, muted: false)
        let music = tone(hz: 300, amplitude: 0.5, rate: 48_000, frames: 8_192)
        _ = music.withUnsafeBufferPointer {
            engine.renderState.ringBuffer.write(left: $0.baseAddress!, right: $0.baseAddress!, frameCount: music.count)
        }

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let output = AVAudioEngine()
        try output.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1_024)
        let state = engine.renderState
        let node = AVAudioSourceNode(format: format) { _, _, frames, list -> OSStatus in
            state.render(into: list, frameCount: Int(frames))
            return noErr
        }
        output.attach(node)
        output.connect(node, to: output.mainMixerNode, format: format)
        try output.start()
        engine.setOutputForTesting(engine: output, node: node)
        return (engine, output)
    }

    private func listen(to output: AVAudioEngine, frames: AVAudioFrameCount) throws -> [Float] {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: output.manualRenderingFormat, frameCapacity: frames))
        XCTAssertEqual(try output.renderOffline(frames, to: buffer), .success)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    /// `input` on both sides through the limiter, in blocks of the given sizes.
    private func limited(
        _ input: [Float], rate: Double, blocks: [Int] = [512], active: (Int) -> Bool = { _ in true }
    ) -> [Float] {
        let processor = ReplayGainProcessor(sampleRate: rate)
        processor.configure(computation: .unity, preventClipping: true, sampleRate: rate, immediate: true)
        var left = input, right = input
        var start = 0, turn = 0
        while start < input.count {
            let count = min(blocks[turn % blocks.count], input.count - start)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    processor.processLimiterStereo(
                        left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: count, dspActive: active(start)
                    )
                }
            }
            start += count
            turn += 1
        }
        XCTAssertEqual(left, right)
        return left
    }

    private func tone(hz: Double, amplitude: Double, phase: Double = 0, rate: Double, frames: Int) -> [Float] {
        let step = 2 * Double.pi * hz / rate
        return (0..<frames).map { Float(amplitude * sin(step * Double($0) + phase)) }
    }

    private func largestStep(_ x: [Float]) -> Float {
        zip(x, x.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }

    /// Level of the wave in dBTP, read at eight points per sample with a longer filter than the limiter's own.
    private func truePeak(_ x: [Float]) -> Double {
        let half = 32
        var peak: Float = 0
        for step in 0..<8 {
            let fraction = Double(step) / 8
            let h = (0..<2 * half).map { tap -> Float in
                let t = Double(tap - half + 1) - fraction
                let sinc: Double = t == 0 ? 1 : sin(Double.pi * t) / (Double.pi * t)
                let turn: Double = 2 * Double.pi * (t + Double(half)) / Double(2 * half)
                let window: Double = 0.42 - 0.5 * cos(turn) + 0.08 * cos(2 * turn)
                return Float(sinc * window)
            }
            let count = x.count - h.count + 1
            var y = [Float](repeating: 0, count: count)
            vDSP_conv(x, 1, h, 1, &y, 1, vDSP_Length(count), vDSP_Length(h.count))
            peak = max(peak, vDSP.maximumMagnitude(y))
        }
        return 20 * log10(Double(max(peak, 1e-9)))
    }

    /// The same reading from the app's own meter, which follows ITU-R BS.1770.
    private func standardTruePeak(_ x: [Float], rate: Double) -> Double {
        var meter = BroadcastLoudnessDetector(sampleRate: rate)
        // Faded in: a wave that starts at full level would read higher than it is.
        let settled = x.enumerated().map { $1 * min(1, Float($0) / 512) }
        return Double(meter.process(left: settled, right: settled).truePeakLeftDBTP)
    }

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

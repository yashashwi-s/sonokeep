import Foundation
import SonoKeepCore
import XCTest
@testable import SonoKeepAudio

/// The iPhone's own way from the ring buffer to the speaker: samples in, samples out, nothing heard and no player needed.
final class MobileRenderSoundTests: XCTestCase {
    private static let rate = 48_000.0
    private static let ceiling: Float = 0.99

    private struct Player {
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 131_072, fadeFrames: 480)
        let equalizer = EqualizerDSP(sampleRate: rate)
        let night = NightContourDSP(sampleRate: rate)
        let gain = ReplayGainProcessor(sampleRate: rate)
        let crossfeed = CrossfeedDSP(preset: .off, sampleRate: rate)
        let matrix = StereoMatrixDSP()
        let room = ConvolutionEngine(sampleRate: rate)
        let context: MobileAudioRenderContext

        init() {
            context = MobileAudioRenderContext(
                ringBuffer: ring, equalizerDSP: equalizer, nightContourDSP: night, replayGainProcessor: gain, crossfeedDSP: crossfeed,
                stereoMatrixDSP: matrix, convolutionEngine: room, outputSampleRate: rate
            )
            context.resetForNewStream(generation: 1, originRingFrame: 0, baseSeconds: 0)
            context.isPlayingFlag.store(true, ordering: .releasing)
        }

        func setGain(_ db: Double) {
            gain.configure(computation: MobileRenderSoundTests.replayGain(db), preventClipping: true, sampleRate: rate, immediate: true)
        }

        func setEqualizer(_ settings: EQSettings) {
            equalizer.updateConfiguration(
                enabled: true, sampleRate: rate, preampDb: settings.preampDb, graphicGainsDb: settings.graphicGainsDb,
                parametricBands: settings.parametricBands, headphoneProfile: nil
            )
            equalizer.resetImmediate()
        }

        func write(_ left: [Float], _ right: [Float]) { XCTAssertEqual(ring.write(left: left, right: right, frameCount: left.count), left.count) }

        func play(_ frames: Int, block: Int) -> (left: [Float], right: [Float]) {
            var left = [Float](repeating: 0, count: frames), right = left
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    for start in stride(from: 0, to: frames, by: block) {
                        context.render(left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: min(block, frames - start))
                    }
                }
            }
            return (left, right)
        }

        /// What tapping another song does while this one is heard.
        func jump(to next: [Float], gain db: Double = 0) {
            let origin = ring.flush(consumerIsStopped: false)
            context.resetForNewStream(generation: 2, originRingFrame: origin, baseSeconds: 0)
            context.setNewStreamGain(MobileRenderSoundTests.replayGain(db), preventClipping: true, generation: 2, originRingFrame: origin)
            write(next, next)
        }
    }

    private final class MemoryDecoder: PCMStreamDecoder, @unchecked Sendable {
        let format: DecodedAudioFormat
        private let samples: [Float]
        private(set) var currentFrame: Int64 = 0
        var isAtEnd: Bool { currentFrame >= format.totalFrames }

        init(_ samples: [Float]) {
            self.samples = samples
            format = DecodedAudioFormat(
                sampleRate: rate, channels: 2, bitDepth: 24, totalFrames: Int64(samples.count), codecName: "", decoderName: "Test"
            )
        }

        func readFrames(into buffer: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
            let count = min(maxFrames, samples.count - Int(currentFrame))
            for i in 0..<count {
                buffer[2 * i] = samples[Int(currentFrame) + i]
                buffer[2 * i + 1] = samples[Int(currentFrame) + i]
            }
            currentFrame += Int64(count)
            return count
        }

        func seek(toFrame frame: Int64) throws { currentFrame = frame }
        func close() {}
    }

    private static func replayGain(_ db: Double) -> ReplayGainComputation {
        db == 0 ? .unity : ReplayGainComputation(
            appliedGainDb: db, linearGain: Float(pow(10, db / 20)), sourceModeUsed: .track, peakValue: nil,
            wasClippingPrevented: false, usedNonReplayGainPreamp: false, isActive: true
        )
    }

    private func tone(_ frames: Int, phase: Double = 0) -> [Float] {
        (0..<frames).map { Float(0.25 * sin(2 * .pi * 200 * Double($0) / Self.rate + phase)) }
    }

    private func noise(_ frames: Int, seed: UInt64, amplitude: Float = 1) -> [Float] {
        var state = seed
        return (0..<frames).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int32(truncatingIfNeeded: state >> 32)) / 2_147_483_648 * amplitude
        }
    }

    /// Fourth difference: leaves next to nothing of a low tone and all of a jump or kink.
    private func click(in x: [Float], from first: Int) -> Double {
        var top: Float = 0
        x.withUnsafeBufferPointer { p in
            for i in max(2, first)..<(p.count - 2) { top = max(top, abs(p[i - 2] - 4 * p[i - 1] + 6 * p[i] - 4 * p[i + 1] + p[i + 2])) }
        }
        return 20 * log10(Double(max(top, 1e-9)) / 6)
    }

    /// The next song is still being opened when the old one has faded out. What the equalizer and the room correction still
    /// held was cut off, in the middle of a wave.
    func testEffectsFadeOutWhenTheNextSongIsNotReadyYet() throws {
        for effect in ["equalizer", "room correction"] {
            let player = Player()
            if effect == "equalizer" {
                var settings = EQSettings()
                settings.parametricBands = [EQBand(frequencyHz: 60, gainDb: 9, q: 4)]
                settings.preampDb = -9
                player.setEqualizer(settings)
            } else {
                _ = try player.room.loadRawImpulse(left: [0, 0, 1, 0.2], sampleRate: Self.rate)
                var settings = player.room.currentSettings
                settings.isEnabled = true
                player.room.updateSettings(settings)
            }
            let tone = (0..<48_000).map { Float(0.5 * sin(2 * .pi * 60 * Double($0) / Self.rate)) }
            player.write(tone, tone)
            var heard = player.play(24_200, block: 512).left
            player.ring.requestFlush()
            heard += player.play(48_000, block: 512).left
            let step = zip(heard.dropFirst(12_000), heard.dropFirst(12_001)).map { abs($1 - $0) }.max() ?? 1
            XCTAssertLessThan(step, 0.02, effect)
            XCTAssertLessThan(heard.suffix(4_800).map(abs).max() ?? 1, 0.001, effect)
        }
    }

    func testChangesWhileMusicPlaysNeverClick() {
        let boost = EQSettings(isEnabled: true, preampDb: -3, graphicGainsDb: [Double](repeating: 0, count: 10))
        let cases: [(name: String, before: (Player) -> Void, change: (Player) -> Void)] = [
            ("fine trim", { _ in }, { $0.context.setFineDigitalTrimLinearGain(0.5) }),
            ("level match", { _ in }, { $0.context.setAuditionLinearGain(0.7) }),
            ("sleep fade called off", { $0.context.beginSleepFade(durationSeconds: 0.4) }, { $0.context.cancelSleepFade() }),
            ("next song", { _ in }, { $0.jump(to: self.tone(30_000, phase: 1)) }),
            ("next song, other ReplayGain", { $0.setGain(-8) }, { $0.jump(to: self.tone(30_000, phase: 1), gain: 2) }),
            ("next song, equalizer on", { $0.setEqualizer(boost) }, { $0.jump(to: self.tone(30_000, phase: 1)) }),
        ]
        for block in [32, 512, 4_096] {
            for (name, before, change) in cases {
                let player = Player()
                before(player)
                player.write(tone(60_000), tone(60_000))
                var heard = player.play(12_800 / block * block, block: block).left
                change(player)
                heard += player.play(9_000, block: block).left
                XCTAssertLessThan(click(in: heard, from: 2_000), -85, "\(name), blocks of \(block)")
            }
        }
    }

    func testTheNextSongGetsItsOwnGainAndNoOtherEvent() {
        let player = Player()
        player.setGain(-8)
        player.write(tone(60_000), tone(60_000))
        _ = player.play(8_192, block: 512)
        let next = tone(30_000, phase: 1)
        player.jump(to: next, gain: -2)
        let heard = player.play(8_192, block: 512).left
        let own = Float(pow(10, -2.0 / 20))
        var difference: Float = 0
        for i in 480..<8_192 { difference = max(difference, abs(heard[i] - next[i] * own)) }
        XCTAssertLessThan(difference, 1e-6)
        XCTAssertTrue(player.context.eventQueue.isEmpty)
    }

    func testNothingSwitchedOnChangesNotOneBitAndLeftStaysLeft() {
        let left = noise(40_000, seed: 1), right = noise(40_000, seed: 2)
        for block in [1, 37, 512, 4_096] {
            let player = Player()
            player.write(left, right)
            let heard = player.play(24_000, block: block)
            // After the short fade at the start.
            XCTAssertEqual(Array(heard.left[600...]), Array(left[600..<24_000]), "Blocks of \(block)")
            XCTAssertEqual(Array(heard.right[600...]), Array(right[600..<24_000]), "Blocks of \(block)")
        }
        let player = Player()
        player.setGain(3)
        player.setEqualizer(EQSettings(isEnabled: true, preampDb: 2, graphicGainsDb: [6, 0, -3, 0, 4, 0, 0, 2, 0, 5]))
        player.night.configure(NightContourSettings(isEnabled: true, listeningVolumeLinear: 0.1))
        player.context.setFineDigitalTrimLinearGain(0.7)
        player.write(left, [Float](repeating: 0, count: left.count))
        let heard = player.play(24_000, block: 512)
        XCTAssertGreaterThan(heard.left.map(abs).max() ?? 0, 0.3)
        XCTAssertEqual(heard.right.map(abs).max(), 0)
    }

    /// ReplayGain, level match, equalizer, night contour, room, matrix, crossfeed, limiter, fine trim: every one of them once.
    func testEffectsRunInTheirOrderAndTheLimiterCatchesThemAll() throws {
        let left = noise(24_000, seed: 3, amplitude: 0.9), right = noise(24_000, seed: 4, amplitude: 0.9)
        func setUp(_ player: Player) throws {
            player.setGain(4)
            player.setEqualizer(EQSettings(isEnabled: true, preampDb: 3, graphicGainsDb: [6, 0, -3, 0, 4, 0, 0, 2, 0, 5]))
            player.night.configure(NightContourSettings(isEnabled: true, listeningVolumeLinear: 0.1))
            player.night.resetImmediate()
            try player.room.loadRawImpulse(left: [0, 0.7, 0.2, 0], right: [0.1, 0.5, 0, 0], sampleRate: Self.rate, displayName: "")
            player.room.updateSettings(ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", impulseDisplayName: ""))
            player.matrix.configure(StereoMatrixSettings(isEnabled: true, balance: 0.3, stereoWidth: 1.2))
            player.crossfeed.preset = .cmoy
            player.crossfeed.resetImmediate()
        }
        let player = Player(), byHand = Player()
        try setUp(player)
        try setUp(byHand)
        player.context.setAuditionLinearGain(1.2)
        player.context.setFineDigitalTrimLinearGain(0.5)
        player.write(left, right)
        let heard = player.play(24_000, block: 512)

        var l = left, r = right
        for start in stride(from: 0, to: 24_000, by: 512) {
            let count = min(512, 24_000 - start)
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    let a = lp.baseAddress! + start, b = rp.baseAddress! + start
                    byHand.gain.processGainStereo(left: a, right: b, frameCount: count)
                    for i in 0..<count { a[i] *= 1.2; b[i] *= 1.2 }
                    byHand.equalizer.processStereo(left: a, right: b, frameCount: count)
                    byHand.night.processStereo(left: a, right: b, frameCount: count)
                    byHand.room.processStereo(left: a, right: b, frameCount: count)
                    byHand.matrix.processStereo(left: a, right: b, frameCount: count)
                    byHand.crossfeed.processStereo(left: a, right: b, frameCount: count)
                    byHand.gain.processLimiterStereo(left: a, right: b, frameCount: count, dspActive: true)
                    for i in 0..<count { a[i] *= 0.5; b[i] *= 0.5 }
                }
            }
        }
        // The two gains above glide in at the start, and the limiter needs a moment to forget it.
        let settled = 20_000
        var difference: Float = 0
        for i in settled..<24_000 { difference = max(difference, abs(heard.left[i] - l[i]), abs(heard.right[i] - r[i])) }
        XCTAssertLessThan(difference, 0.002)
        let loudest = max(heard.left[600...].map(abs).max() ?? 9, heard.right[600...].map(abs).max() ?? 9)
        XCTAssertLessThanOrEqual(loudest, Self.ceiling / 2)
    }

    /// The decoder is seconds ahead, so the sleep timer can be set or called off in the middle of the fade it asks for.
    func testTheFadeAtTheEndOfASongNeverJumpsAndIsShown() throws {
        func read(_ stream: MobileGaplessDecoderStream, _ frames: Int) throws -> [Float] {
            var left = [Float](repeating: 0, count: frames), right = left
            let result = try stream.readStereoFrames(left: &left, right: &right, maxFrames: frames)
            return Array(left[..<result.frames])
        }
        func stream() -> MobileGaplessDecoderStream {
            MobileGaplessDecoderStream(track: Track(filePath: "/a.flac", format: .flac), decoder: MemoryDecoder(tone(144_000)), outputSampleRate: Self.rate)
        }
        let late = stream()
        var heard = try read(late, 96_000)
        XCTAssertFalse(late.isFadingOutAtEnd)
        late.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: 2)
        heard += try read(late, 20_000)
        XCTAssertTrue(late.isFadingOutAtEnd)
        heard += try read(late, 40_000)
        XCTAssertEqual(heard.count, 144_000)
        XCTAssertLessThan(click(in: heard, from: 2), -85)
        XCTAssertLessThan(heard.suffix(20).map(abs).max() ?? 1, 0.001)

        let calledOff = stream()
        calledOff.setStopAtEndOfCurrentTrack(true, fadeOutSeconds: 2)
        heard = try read(calledOff, 100_000)
        calledOff.setStopAtEndOfCurrentTrack(false)
        heard += try read(calledOff, 20_000)
        XCTAssertFalse(calledOff.isFadingOutAtEnd)
        XCTAssertLessThan(click(in: heard, from: 2), -85)
        XCTAssertEqual(Array(heard[110_000..<120_000]), Array(tone(120_000)[110_000...]))

        let player = Player()
        player.write(tone(4_000), tone(4_000))
        player.context.noteEndOfSongFade(isRunning: true, blockStart: 1_000, blockFrames: 3_000)
        _ = player.play(512, block: 512)
        XCTAssertFalse(player.context.isSleepFading, "Decoded, but not heard yet")
        _ = player.play(1_024, block: 512)
        XCTAssertTrue(player.context.isSleepFading)
        player.context.resetForNewStream(generation: 2, originRingFrame: player.ring.currentWriteFrame, baseSeconds: 0)
        XCTAssertFalse(player.context.isSleepFading)
    }

    /// Two loud songs together go above full scale. Before and after it nothing raises the level, and nothing is changed.
    func testACrossfadeOfLoudSongsNeverClips() {
        let player = Player()
        player.setGain(0)
        let music = (0..<30_000).map { frame -> Float in
            let tone = 0.95 * sin(2 * .pi * 220 * Double(frame) / Self.rate)
            return Float((10_000..<20_000).contains(frame) ? tone * 1.38 : tone)
        }
        player.write(music, music)
        player.context.noteCrossfade(isRunning: true, blockStart: 10_000, blockFrames: 5_000)
        player.context.noteCrossfade(isRunning: false, blockStart: 15_000, blockFrames: 5_000)
        let out = player.play(30_000, block: 500)
        XCTAssertLessThanOrEqual(out.left.map(abs).max() ?? 2, Self.ceiling)
        XCTAssertEqual(Array(out.left[2_000..<9_500]), Array(music[2_000..<9_500]))
        XCTAssertEqual(Array(out.left[21_000...]), Array(music[21_000...]))
    }
}

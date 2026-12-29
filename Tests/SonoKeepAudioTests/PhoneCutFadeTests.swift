import XCTest
@testable import SonoKeepAudio

/// Stopping, skipping and jumping on iPhone and iPad empty the sound buffer in the middle of a wave. That must not click.
final class PhoneCutFadeTests: XCTestCase {
    private static let sampleRate = 48_000.0
    private static let fade = 480
    /// Near a crest of the 60 Hz tone, where a cut is loudest.
    private static let cut = 9_800

    func testStopFadesOutInsteadOfBreakingOff() {
        let hard = stopped(fadeFrames: 0)
        XCTAssertGreaterThan(biggestStep(hard), 0.8, "Without the fade the wave breaks off, or this test hears nothing")

        let soft = stopped(fadeFrames: Self.fade)
        XCTAssertLessThan(biggestStep(soft), 0.01)
        XCTAssertEqual(soft[(Self.cut + Self.fade)...].map(abs).max(), 0, "Silent after ten milliseconds")
    }

    /// The new song is usually read from disk a moment after the old one has been dropped.
    func testSkipIsSmoothWhetherTheNextSongIsReadyOrNot() {
        let next = tone(97, 24_000, phase: 1.2)
        for late in [0, 100, 700] {
            let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 131_072, fadeFrames: Self.fade)
            write(tone(60, 48_000), to: ring)
            var heard = read(Self.cut, from: ring, block: 512)
            ring.requestFlush()
            heard += read(late, from: ring, block: 512)
            write(next, to: ring)
            heard += read(9_600, from: ring, block: 512)
            XCTAssertLessThan(biggestStep(heard), 0.015, "\(late) frames late")
            XCTAssertLessThanOrEqual(heard.map(abs).max() ?? 9, 0.91, "Two songs at once must not get louder")
        }
    }

    func testSkippingAgainDuringTheFadeIsSmoothToo() {
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 131_072, fadeFrames: Self.fade)
        write(tone(60, 48_000), to: ring)
        var heard = read(Self.cut, from: ring, block: 512)
        for skip in 0..<6 {
            ring.requestFlush()
            write(tone(70 + Double(skip) * 9, 9_000, phase: 1.2), to: ring)
            heard += read(200, from: ring, block: 100)
        }
        heard += read(4_800, from: ring, block: 512)
        XCTAssertLessThan(biggestStep(heard), 0.02)
    }

    /// Opening the next song took so long that only a few frames of the old one are left, or two skips came at once.
    func testAnAlmostEmptyBufferFadesOutToo() {
        for skips in [1, 2] {
            let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 131_072, fadeFrames: Self.fade)
            write(tone(60, Self.cut + 320), to: ring)
            var heard = read(Self.cut, from: ring, block: 512)
            for skip in 0..<skips {
                ring.requestFlush()
                write(tone(97 + Double(skip) * 9, 24_000, phase: 1.2), to: ring)
            }
            heard += read(9_600, from: ring, block: 512)
            XCTAssertLessThan(biggestStep(heard), 0.02, "\(skips) skips")
        }
    }

    /// The next song took longer to open than the buffer lasts, and the old one broke off in the middle of a wave.
    func testMusicFadesOutWhenTheNextSongTakesTooLongToOpen() {
        for (left, late) in [(24_000, 30_000), (300, 2_000), (24_000, 23_800), (24_000, 23_520), (300, 100), (24_000, 9_000)] {
            let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 131_072, fadeFrames: Self.fade)
            write(tone(60, Self.cut + left), to: ring)
            var heard = read(Self.cut, from: ring, block: 512)
            ring.fadeOutAtTheEnd()
            heard += read(late, from: ring, block: 512)
            if late > left { XCTAssertEqual(heard.last, 0) }
            ring.requestFlush()
            write(tone(97, 48_000, phase: 1.2), to: ring)
            heard += read(9_600, from: ring, block: 512)
            XCTAssertLessThan(biggestStep(heard), 0.02, "\(left) frames left, \(late) frames late")
            // What follows is whole again.
            let rest = read(24_000, from: ring, block: 512)
            XCTAssertEqual(rest, Array(tone(97, 48_000, phase: 1.2)[9_600..<33_600]))
        }
    }

    /// The song was over, or its file too slow, and then a place in it is chosen.
    func testMusicFadesInAfterTheBufferHasRunDry() {
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 131_072, fadeFrames: Self.fade)
        write(tone(60, 800), to: ring)
        _ = read(2_000, from: ring, block: 512)
        ring.requestFlush()
        write(tone(97, 24_000, phase: 1.2), to: ring)
        let heard = [0] + read(9_600, from: ring, block: 512)
        XCTAssertLessThan(biggestStep(heard), 0.015)
    }

    /// A full buffer has no room for the new song until the old one is dropped, and then it is written over at once.
    func testNextSongIsUntouchedAfterTheFadeAndItsPositionIsRight() {
        let next = tone(97, 24_000, phase: 1.2)
        var results: [[Float]] = []
        for block in [37, 512, 4_096] {
            let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 32_768, fadeFrames: Self.fade)
            write(tone(60, 32_768), to: ring)
            var heard = read(8_192, from: ring, block: block)
            let origin = ring.requestFlush()
            let early = write(next, to: ring)
            heard += read(1, from: ring, block: 1)
            write(Array(next[early...]), to: ring)
            heard += read(19_999, from: ring, block: block)
            XCTAssertEqual(ring.currentReadFrame, origin + 20_000)
            XCTAssertEqual(Array(heard[(8_192 + Self.fade)...]), Array(next[Self.fade..<20_000]))
            results.append(heard)
        }
        XCTAssertEqual(results[0], results[1])
        XCTAssertEqual(results[0], results[2])
    }

    #if os(iOS)
    /// The same through the code that hands the sound to the speaker.
    func testStopIsSmoothAtTheEngineOutput() {
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 131_072, fadeFrames: Self.fade)
        write(tone(60, 96_000), to: ring)
        let context = MobileAudioRenderContext(
            ringBuffer: ring,
            equalizerDSP: EqualizerDSP(sampleRate: Self.sampleRate),
            replayGainProcessor: ReplayGainProcessor(),
            crossfeedDSP: CrossfeedDSP(sampleRate: Self.sampleRate),
            stereoMatrixDSP: StereoMatrixDSP(),
            convolutionEngine: ConvolutionEngine(),
            outputSampleRate: Self.sampleRate
        )
        context.isPlayingFlag.store(true, ordering: .releasing)
        var heard: [Float] = []
        func render(_ blocks: Int) {
            var left = [Float](repeating: 0, count: 512)
            var right = left
            for _ in 0..<blocks {
                context.render(left: &left, right: &right, frameCount: 512)
                heard += left
            }
        }
        render(18)
        XCTAssertGreaterThan(abs(heard.suffix(800).max() ?? 0), 0.5)
        context.isPlayingFlag.store(false, ordering: .releasing)
        ring.requestFlush()
        render(10)
        XCTAssertLessThan(biggestStep(heard), 0.01)
        XCTAssertEqual(heard.suffix(512).map(abs).max(), 0)
    }
    #endif

    // MARK: - Helpers

    private func stopped(fadeFrames: Int) -> [Float] {
        let ring = MobileGaplessRingBuffer(capacityPowerOfTwo: 131_072, fadeFrames: fadeFrames)
        write(tone(60, 48_000), to: ring)
        let playing = read(Self.cut, from: ring, block: 512)
        ring.requestFlush()
        return playing + read(4_800, from: ring, block: 512)
    }

    private func tone(_ hertz: Double, _ frames: Int, phase: Double = 0) -> [Float] {
        (0..<frames).map { Float(0.9 * sin(2 * .pi * hertz * Double($0) / Self.sampleRate + phase)) }
    }

    private func biggestStep(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }

    @discardableResult
    private func write(_ samples: [Float], to ring: MobileGaplessRingBuffer) -> Int {
        samples.withUnsafeBufferPointer { samples in
            guard let start = samples.baseAddress else { return 0 }
            return ring.write(left: start, right: start, frameCount: samples.count)
        }
    }

    /// Like the audio callback: silence wherever the buffer has nothing.
    private func read(_ frames: Int, from ring: MobileGaplessRingBuffer, block: Int) -> [Float] {
        var heard: [Float] = []
        while heard.count < frames {
            let wanted = min(block, frames - heard.count)
            var left = [Float](repeating: 0, count: wanted)
            var right = left
            var filled = 0
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    while filled < wanted {
                        let got = ring.read(left: l.baseAddress! + filled, right: r.baseAddress! + filled, frameCount: wanted - filled)
                        if got == 0 { break }
                        filled += got
                    }
                }
            }
            XCTAssertEqual(left, right)
            heard += left
        }
        return heard
    }
}

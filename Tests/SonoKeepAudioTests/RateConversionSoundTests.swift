import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

/// What playback does to the sound when a song and the speakers run at different sample rates.
final class RateConversionSoundTests: XCTestCase {
    /// Song rate, output rate, the highest tone both have to keep, and a tone the output rate can't hold.
    private let changes: [(from: Double, to: Double, treble: Double, tooHigh: Double?)] = [
        (44_100, 48_000, 19_000, nil), (96_000, 44_100, 20_000, 24_500),
        (192_000, 48_000, 20_000, 30_000), (44_100, 192_000, 19_000, nil),
    ]

    func testTonesKeepTheirLevelAndNothingIsAdded() throws {
        for change in changes {
            let name = "\(change.from) to \(change.to) Hz"
            let frames = Int(change.from * 0.4)
            let out = try converted(
                left: tone(1_000, rate: change.from, frames: frames), right: tone(change.treble, rate: change.from, frames: frames),
                from: change.from, to: change.to
            )
            let bass = measure(out.left, hz: 1_000, rate: change.to), treble = measure(out.right, hz: change.treble, rate: change.to)
            let result = "\(name): 1 kHz \(bass), \(change.treble) Hz \(treble)"
            XCTAssertEqual(bass.level, -6.02, accuracy: 0.05, result)
            XCTAssertEqual(treble.level, -6.02, accuracy: 0.1, result)
            // Everything but the tone itself: distortion, noise, mirrored tones and the tone of the other side.
            XCTAssertLessThan(bass.rest, -110, result)
            XCTAssertLessThan(treble.rest, -100, result)

            if let hz = change.tooHigh {
                let high = tone(hz, rate: change.from, frames: frames)
                let folded = measure(try converted(left: high, right: high, from: change.from, to: change.to).left, hz: 0, rate: change.to)
                XCTAssertLessThan(folded.rest, -100, "\(name): a tone at \(hz) Hz came back in the audible range, \(folded)")
            }
        }
    }

    /// One short pulse right after the start and one right before the end. Both have to arrive whole and at their time.
    func testNothingIsMissingAtTheStartAndTheEnd() throws {
        for change in changes {
            let frames = Int(change.from / 10)
            let width = 60e-6, first = 6 * width, last = 0.1 - 6 * width
            func pulses(_ rate: Double, _ count: Int) -> [Float] {
                (0..<count).map { frame -> Float in
                    let time = Double(frame) / rate
                    let a = (time - first) / width, b = (time - last) / width
                    return Float(0.5 * (exp(-a * a / 2) + exp(-b * b / 2)))
                }
            }
            let input = pulses(change.from, frames)
            let out = try converted(left: input, right: input, from: change.from, to: change.to)
            let wantedCount = Int(change.to / 10)
            let wanted = pulses(change.to, wantedCount)
            XCTAssertEqual(out.left, out.right)

            func pulse(_ samples: [Float], late: Bool) -> (energy: Double, centre: Double) {
                var energy = 0.0, moment = 0.0
                for (frame, sample) in samples.enumerated() where (frame >= wantedCount / 2) == late {
                    let power = Double(sample) * Double(sample)
                    energy += power
                    moment += power * Double(frame)
                }
                return (energy, moment / max(energy, 1e-30))
            }
            let results = [false, true].map { late -> (level: Double, delay: Double) in
                let found = pulse(out.left, late: late), should = pulse(wanted, late: late)
                return (10 * log10(max(found.energy, 1e-30) / should.energy), found.centre - should.centre)
            }
            let result = "\(change.from) to \(change.to) Hz: \(out.left.count) of \(wantedCount) samples, "
                + "level (dB) and delay (samples) at the start \(results[0]), at the end \(results[1])"
            XCTAssertLessThanOrEqual(abs(out.left.count - wantedCount), 1, result)
            for part in results {
                XCTAssertEqual(part.level, 0, accuracy: 0.05, result)
                XCTAssertEqual(part.delay, 0, accuracy: 0.5, result)
            }
        }
    }

    func testBlockSizesAndGoingBackDoNotChangeTheSound() throws {
        var random = SeededRandom(5)
        let noise = (0..<19_200).map { _ in Float.random(in: -0.5...0.5, using: &random) }
        for (from, to) in [(96_000.0, 44_100.0), (44_100, 192_000)] {
            let decoder = MemoryDecoder(left: noise, right: noise.reversed(), rate: from)
            let resampler = StreamingStereoResampler(inputRate: from, outputRate: to)
            let even = try drain(decoder, through: resampler) { 512 }
            // Back to the start after the end, now in odd portions on both sides.
            try decoder.seek(toFrame: 0)
            decoder.largestRead = 700
            resampler.reset()
            let odd = try drain(decoder, through: resampler) { 1 + random.below(3_000) }
            XCTAssertEqual(even.left.count, odd.left.count)
            func largest(_ one: [Float], _ other: [Float]) -> Float { zip(one, other).map { abs($0 - $1) }.max() ?? 1 }
            let difference = max(largest(even.left, odd.left), largest(even.right, odd.right))
            XCTAssertLessThan(difference, 1e-6, "\(from) to \(to) Hz: largest difference \(difference)")
        }
    }

    /// The simple way kept for rates Apple's converter refuses would add audible distortion. No real rate may need it.
    func testAppleConverterTakesEveryRate() {
        let family = [1.0, 2, 4, 8, 16].flatMap { [44_100 * $0, 48_000 * $0] }
        for from in [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 37_800, 64_000] + family {
            for to in family where from != to {
                let resampler = StreamingStereoResampler(inputRate: from, outputRate: to)
                XCTAssertTrue(resampler.usesMasteringAVAudioConverter, "\(from) to \(to) Hz")
            }
        }
    }

    /// The practice speed control reads between the samples. Taking the nearest prepared position left noise at -64 dB.
    func testPracticeSpeedAddsNoNoise() throws {
        let rate = 44_100.0
        for speed in [0.94, 1.06] {
            for hz in [1_000.0, 5_000, 10_000, 15_000] {
                let input = tone(hz, rate: rate, frames: 16_384)
                let pipeline = try PracticeRatePipeline(drive: PracticeDrive(mode: .tape, rate: speed), sampleRate: rate)
                let result = measure(pipeline.process(left: input, right: input, final: true).left, hz: hz * speed, rate: rate)
                XCTAssertEqual(result.level, -6.02, accuracy: 0.02, "\(hz) Hz at \(speed)x: \(result)")
                XCTAssertLessThan(result.rest, -100, "\(hz) Hz at \(speed)x: \(result)")
            }
        }
    }

    /// A stereo correction file made at 44.1 kHz, right side quieter than the left, with music at other rates.
    func testStereoCorrectionFileKeepsTheLevelOfBothSides() throws {
        var left = [Float](repeating: 0, count: 2_048), right = left
        left[0] = 1.5
        left[441] = 0.5
        right[0] = 0.25
        for normalized in [false, true] {
            for rate in [44_100.0, 48_000, 96_000, 192_000] {
                let engine = ConvolutionEngine(sampleRate: 48_000)
                engine.updateSettings(ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", autoNormalizeGain: !normalized))
                _ = try engine.loadRawImpulse(left: left, right: right, sampleRate: 44_100)
                engine.updateSettings(ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", autoNormalizeGain: normalized))
                engine.updateSampleRate(rate)
                engine.reset()
                // The page shows these two, so they have to follow the settings and the music.
                let info = try XCTUnwrap(engine.currentLoadedInfo)
                let gain = normalized ? 1 / 2.5.squareRoot() : 1
                XCTAssertEqual(Double(info.normalizationGainLinear), gain, accuracy: 1e-5)
                XCTAssertEqual(info.targetSampleRate, rate)

                // At 1 kHz the echo 10 ms later adds up with the direct sound.
                var l = tone(1_000, rate: rate, frames: 16_384), r = l
                for start in stride(from: 0, to: l.count, by: 512) {
                    l.withUnsafeMutableBufferPointer { l in
                        r.withUnsafeMutableBufferPointer { r in
                            engine.processStereo(left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: 512)
                        }
                    }
                }
                let measured = (
                    left: measure(Array(l.suffix(8_192)), hz: 1_000, rate: rate), right: measure(Array(r.suffix(8_192)), hz: 1_000, rate: rate)
                )
                XCTAssertEqual(measured.left.level, 20 * log10(0.5 * 2 * gain), accuracy: 0.02, "\(rate) Hz: \(measured)")
                XCTAssertEqual(measured.right.level, 20 * log10(0.5 * 0.25 * gain), accuracy: 0.02, "\(rate) Hz: \(measured)")
            }
        }
    }

    // MARK: - Helpers

    private func tone(_ hz: Double, rate: Double, frames: Int) -> [Float] {
        let step = 2 * Double.pi * hz / rate
        return (0..<frames).map { Float(0.5 * sin(step * Double($0))) }
    }

    /// Peak level of the tone and RMS level of everything else, in dBFS, without the first and last tenth.
    private func measure(_ samples: [Float], hz: Double, rate: Double) -> (level: Double, rest: Double) {
        let middle = samples.dropFirst(samples.count / 10).dropLast(samples.count / 10).map(Double.init)
        guard !middle.isEmpty else { return (-300, 300) }
        let step = 2 * Double.pi * hz / rate
        var ss = 0.0, cc = 0.0, sc = 0.0, xs = 0.0, xc = 0.0
        for (frame, x) in middle.enumerated() {
            let s = sin(step * Double(frame)), c = cos(step * Double(frame))
            ss += s * s; cc += c * c; sc += s * c; xs += x * s; xc += x * c
        }
        let determinant = ss * cc - sc * sc
        let a = determinant > 1 ? (xs * cc - xc * sc) / determinant : 0
        let b = determinant > 1 ? (xc * ss - xs * sc) / determinant : 0
        var rest = 0.0
        for (frame, x) in middle.enumerated() {
            let left = x - a * sin(step * Double(frame)) - b * cos(step * Double(frame))
            rest += left * left
        }
        return (10 * log10(max(a * a + b * b, 1e-30)), 10 * log10(max(rest / Double(middle.count), 1e-30)))
    }

    private func converted(left: [Float], right: [Float], from: Double, to: Double) throws -> (left: [Float], right: [Float]) {
        try drain(
            MemoryDecoder(left: left, right: right, rate: from), through: StreamingStereoResampler(inputRate: from, outputRate: to)
        ) { 2_048 }
    }

    private func drain(
        _ decoder: MemoryDecoder, through resampler: StreamingStereoResampler, block: () -> Int
    ) throws -> (left: [Float], right: [Float]) {
        var left: [Float] = [], right: [Float] = []
        while true {
            let count = block()
            var l = [Float](repeating: 0, count: count), r = l
            let read = try l.withUnsafeMutableBufferPointer { l in
                try r.withUnsafeMutableBufferPointer { r in
                    try resampler.readStereoFrames(from: decoder, left: l.baseAddress!, right: r.baseAddress!, maxOutputFrames: count)
                }
            }
            if read == 0 { return (left, right) }
            left += l[0..<read]
            right += r[0..<read]
        }
    }

    private final class MemoryDecoder: PCMStreamDecoder, @unchecked Sendable {
        let format: DecodedAudioFormat
        var largestRead = Int.max
        private let left: [Float], right: [Float]
        private var position = 0

        init(left: [Float], right: [Float], rate: Double) {
            self.left = left
            self.right = right
            format = DecodedAudioFormat(
                sampleRate: rate, channels: 2, bitDepth: 32, totalFrames: Int64(left.count), codecName: "PCM", decoderName: "Memory"
            )
        }

        var currentFrame: Int64 { Int64(position) }
        var isAtEnd: Bool { position >= left.count }

        func readFrames(into buffer: UnsafeMutablePointer<Float>, maxFrames: Int) -> Int {
            let count = min(maxFrames, largestRead, left.count - position)
            for frame in 0..<count {
                buffer[frame * 2] = left[position + frame]
                buffer[frame * 2 + 1] = right[position + frame]
            }
            position += count
            return count
        }

        func seek(toFrame frame: Int64) { position = max(0, min(left.count, Int(frame))) }
        func close() {}
    }
}

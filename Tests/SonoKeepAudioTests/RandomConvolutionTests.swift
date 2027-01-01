import Foundation
import SonoKeepCore
import XCTest
@testable import SonoKeepAudio

/// The room correction against a convolution written out as plain sums. More rounds with `SONOKEEP_CONVOLUTION_ROUNDS`.
final class RandomConvolutionTests: XCTestCase {

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func noise(_ count: Int, level: Float = 1) -> [Float] {
            (0..<count).map { _ in Float.random(in: -level...level, using: &self) }
        }
    }

    private var rounds: Int { ProcessInfo.processInfo.environment["SONOKEEP_CONVOLUTION_ROUNDS"].flatMap(Int.init) ?? 8 }

    private func play(_ engine: ConvolutionEngine, _ left: inout [Float], _ right: inout [Float], dice: inout Dice) {
        var start = 0
        while start < left.count {
            let count = min(left.count - start, Int.random(in: 1...(Bool.random(using: &dice) ? 64 : 5000), using: &dice))
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    engine.processStereo(left: l.baseAddress! + start, right: r.baseAddress! + start, frameCount: count)
                }
            }
            start += count
        }
    }

    private func sums(_ signal: [Float], _ impulse: [Float]) -> [Double] {
        signal.withUnsafeBufferPointer { x in
            impulse.withUnsafeBufferPointer { h in
                (0..<x.count).map { n in
                    var sum = 0.0
                    var k = 0
                    let last = min(n, h.count - 1)
                    while k <= last {
                        sum += Double(h[k]) * Double(x[n - k])
                        k += 1
                    }
                    return sum
                }
            }
        }
    }

    func testEveryLengthAndBlockSizeGivesTheSameAsPlainSums() throws {
        for round in 0..<rounds {
            var dice = Dice(state: UInt64(round) + 1)
            let length = [1, 2, 511, 512, 513, 1024, Int.random(in: 1...3000, using: &dice), Int.random(in: 1...3000, using: &dice)].randomElement(using: &dice)!
            let impulseLeft = dice.noise(length, level: 0.2)
            let impulseRight: [Float]? = Bool.random(using: &dice) ? dice.noise(length, level: 0.2) : nil
            let engine = ConvolutionEngine(sampleRate: 96_000)
            let mix = [1.0, 0.3, 0.75].randomElement(using: &dice)!
            let gain = [0.0, -6.0].randomElement(using: &dice)!
            engine.updateSettings(ConvolutionSettings(isEnabled: true, wetDryMix: mix, gainDb: gain, autoNormalizeGain: false))
            try engine.loadRawImpulse(left: impulseLeft, right: impulseRight, sampleRate: 96_000)
            engine.reset()
            let inputLeft = dice.noise(4500), inputRight = dice.noise(4500)
            let wantedLeft = sums(inputLeft, impulseLeft), wantedRight = sums(inputRight, impulseRight ?? impulseLeft)
            for pass in 0..<2 {
                var left = inputLeft, right = inputRight
                play(engine, &left, &right, dice: &dice)
                for (output, input, wanted) in [(left, inputLeft, wantedLeft), (right, inputRight, wantedRight)] {
                    var worst = 0.0
                    for n in output.indices {
                        let late = n - ConvolutionEngine.blockSize
                        let exact = late < 0 ? 0 : mix * pow(10, gain / 20) * wanted[late] + (1 - mix) * Double(input[late])
                        worst = max(worst, abs(Double(output[n]) - exact))
                    }
                    XCTAssertLessThan(worst, 5e-5, "round \(round), pass \(pass), length \(length)")
                }
                engine.reset() // A new song starts without a trace of the one before.
            }
        }
    }

    func testABrokenImpulseFileNeverSilencesOrSpoilsTheMusic() throws {
        for broken in [Float.nan, .infinity, -.infinity, 1e30] {
            for place in [0, 300, 999] {
                var impulse = [Float](repeating: 0, count: 1000)
                impulse[0] = 1
                impulse[place] = broken
                let engine = ConvolutionEngine(sampleRate: 48_000)
                engine.updateSettings(ConvolutionSettings(isEnabled: true, autoNormalizeGain: true))
                var good = [Float](repeating: 0, count: 100)
                good[0] = 1
                try engine.loadRawImpulse(left: good, sampleRate: 48_000)
                XCTAssertThrowsError(try engine.loadRawImpulse(left: good + impulse, right: impulse + good, sampleRate: 48_000))
                engine.reset()
                // The filter from before stays in use.
                let input = (0..<4000).map { Float(sin(Double($0) * 0.05)) * 0.5 }
                var left = input, right = input
                var dice = Dice(state: 1)
                play(engine, &left, &right, dice: &dice)
                let late = ConvolutionEngine.blockSize
                let same = (late..<left.count).allSatisfy { abs(left[$0] - input[$0 - late]) < 1e-5 && abs(right[$0] - input[$0 - late]) < 1e-5 }
                XCTAssertTrue(same, "\(broken) at \(place)")
            }
        }
    }

    /// A linear-phase filter has its peak in the middle. At a high rate that middle lies behind the longest filter allowed.
    func testALongLinearPhaseFilterKeepsTheMusicAtHighRates() throws {
        for (taps, source, target) in [(65_536, 44_100.0, 192_000.0), (131_072, 48_000.0, 96_000.0), (200_001, 96_000.0, 96_000.0), (262_144, 48_000.0, 48_000.0)] {
            var impulse = [Float](repeating: 0, count: taps)
            impulse[taps / 2] = 1
            let engine = ConvolutionEngine(sampleRate: target)
            engine.updateSettings(ConvolutionSettings(isEnabled: true, autoNormalizeGain: false))
            try engine.loadRawImpulse(left: impulse, sampleRate: source)
            engine.reset()
            var left = (0..<80_000).map { Float(sin(Double($0) * 2 * .pi * 1000 / target)) * 0.5 }
            var right = left
            var dice = Dice(state: 1)
            play(engine, &left, &right, dice: &dice)
            XCTAssertEqual(left[70_000...].map(abs).max()!, 0.5, accuracy: 0.01, "\(taps) taps at \(source) Hz, played at \(target) Hz")
        }
    }

    /// The page shows this delay, and the player waits so long before it closes the output after the last song.
    func testTheDelayShownIsTheDelayHeard() throws {
        for (taps, peak) in [(1, 0), (4_096, 7), (4_097, 2_048), (65_536, 32_767)] {
            var impulse = [Float](repeating: 0, count: taps)
            impulse[peak] = 1
            let engine = ConvolutionEngine(sampleRate: 44_100)
            engine.updateSettings(ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", autoNormalizeGain: false))
            try engine.loadRawImpulse(left: impulse, sampleRate: 44_100)
            engine.reset()
            var left = [Float](repeating: 0, count: 40_000), right = left
            left[100] = 1
            right[100] = 1
            var dice = Dice(state: 1)
            play(engine, &left, &right, dice: &dice)
            let heard = try XCTUnwrap(left.firstIndex { $0 > 0.5 }) - 100
            XCTAssertEqual(engine.latencyMilliseconds * 44.1, Double(heard), accuracy: 0.01, "\(taps) taps with the peak at \(peak)")
        }
    }

    /// Mixed with the dry signal, a correction file that arrives a part of a frame early or late takes treble away.
    func testAFileOfAnotherSampleRateStaysInStepWithTheDrySignal() {
        let rates = [44_100.0, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000]
        for source in rates {
            for target in rates where target != source {
                let padding = Double(ConvolutionEngine.resamplePadding(from: source, to: target))
                let lead = Double(ConvolutionEngine.resampleLead(from: source, to: target))
                XCTAssertGreaterThanOrEqual(padding, 64)
                XCTAssertLessThan(lead / target, 0.004, "\(source) to \(target) Hz: more than 4 ms of extra delay")
                XCTAssertEqual(lead, padding * target / source, accuracy: 1e-9, "\(source) to \(target) Hz")
            }
        }
        XCTAssertEqual(ConvolutionEngine.resamplePadding(from: 44_056, to: 48_000), 64)
    }

    /// A correction file may end at full strength. Its ringing after the last sample was cut off when it was converted.
    func testAShortFileOfAnotherSampleRateKeepsItsCurve() throws {
        for impulse in [[Float(0.5)], [0.5] + [Float](repeating: 0, count: 14) + [-0.2]] {
            for (source, target) in [(44_100.0, 48_000.0), (96_000, 44_100), (96_000, 48_000), (48_000, 192_000)] {
                let engine = ConvolutionEngine(sampleRate: target)
                engine.updateSettings(ConvolutionSettings(isEnabled: true, impulseFilePath: "memory://impulse.wav", autoNormalizeGain: false))
                try engine.loadRawImpulse(left: impulse, sampleRate: source)
                engine.reset()
                var left = [Float](repeating: 0, count: 8_000), right = left
                left[0] = 1
                right[0] = 1
                var dice = Dice(state: 1)
                play(engine, &left, &right, dice: &dice)
                for hz in [100.0, 1_000, 10_000, 18_000] {
                    func level(_ samples: [Float], _ rate: Double) -> Double {
                        var (real, imaginary) = (0.0, 0.0)
                        for (frame, sample) in samples.enumerated() where sample != 0 {
                            real += Double(sample) * cos(2 * .pi * hz * Double(frame) / rate)
                            imaginary += Double(sample) * sin(2 * .pi * hz * Double(frame) / rate)
                        }
                        return 10 * log10(real * real + imaginary * imaginary)
                    }
                    XCTAssertEqual(level(left, target), level(impulse, source), accuracy: 0.1,
                                   "level in dB, \(impulse.count) taps, \(source) to \(target) Hz, \(hz) Hz")
                }
            }
        }
    }
}

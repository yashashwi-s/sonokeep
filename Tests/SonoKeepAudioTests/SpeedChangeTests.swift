import Accelerate
import Foundation
import XCTest
@testable import SonoKeepAudio

/// The speed is changed while a low tone plays. Anything above 6 kHz is then a click.
final class SpeedChangeTests: XCTestCase {
    private struct Setting: Equatable {
        var rate: Double
        var keepsPitch: Bool
    }

    /// Plays 200 Hz at -12 dBFS the way the players do, and returns it with the frames of the song used up by it.
    private func play(_ settings: [Setting], sampleRate: Double, block: Int) -> (sound: [Float], counted: Double, fed: Int) {
        let speed = PlaybackSpeedDSP(sampleRate: sampleRate)
        var sound: [Float] = [], left: [Float] = [], right: [Float] = []
        var fed = 0, counted = 0.0
        var current = Setting(rate: 1, keepsPitch: true)
        for setting in settings {
            if setting != current {
                let change = speed.change(
                    rate: setting.rate, preservePitch: setting.keepsPitch, outLeft: &left, outRight: &right
                )
                sound += left
                counted += Double(change.drained) + change.offset
                current = setting
            }
            for _ in 0..<(16_384 / block) {
                let input = (0..<block).map { Float(0.25 * sin(2 * .pi * 200 * Double(fed + $0) / sampleRate)) }
                fed += block
                if speed.isIdentity {
                    speed.remember(input, input, frames: block)
                    sound += input
                    counted += Double(block)
                } else {
                    let count = speed.process(
                        inputLeft: input, inputRight: input, inputFrames: block, outLeft: &left, outRight: &right
                    )
                    XCTAssertEqual(left, right)
                    sound += left
                    counted += Double(count) * setting.rate
                }
            }
        }
        let waiting = speed.bufferedInputFrameCount
        return (sound, counted, fed - waiting)
    }

    private func loudestAboveSixKilohertz(_ sound: [Float], sampleRate: Double) -> Double {
        let half = 128
        let taps = (-half...half).map { n -> Double in
            let x = Double(n), corner = 2 * 6_000 / sampleRate
            let low = n == 0 ? corner : sin(.pi * corner * x) / (.pi * x)
            let window = 0.35875 + 0.48829 * cos(.pi * x / Double(half)) + 0.14128 * cos(2 * .pi * x / Double(half))
                + 0.01168 * cos(3 * .pi * x / Double(half))
            return (n == 0 ? 1 : 0) - low * window
        }
        // The first 20 ms are left out: the tone starts there.
        let input = sound.dropFirst(Int(sampleRate / 50)).map(Double.init)
        let count = input.count - taps.count + 1
        var output = [Double](repeating: 0, count: count)
        vDSP_convD(input, 1, taps, 1, &output, 1, vDSP_Length(count), vDSP_Length(taps.count))
        var loudest = 0.0
        vDSP_maxmgvD(output, 1, &loudest, vDSP_Length(count))
        return 20 * log10(loudest + 1e-12)
    }

    func testChangingTheSpeedNeverClicksAndLosesNothing() {
        let normal = Setting(rate: 1, keepsPitch: false)
        let changes: [[Setting]] = [
            [normal, .init(rate: 1.5, keepsPitch: false)],
            [normal, .init(rate: 0.8, keepsPitch: false)],
            [.init(rate: 1.1, keepsPitch: false), .init(rate: 0.9, keepsPitch: false)],
            [.init(rate: 2, keepsPitch: false), .init(rate: 0.5, keepsPitch: false)],
            [.init(rate: 1.25, keepsPitch: false), normal],
            [.init(rate: 1.25, keepsPitch: false), .init(rate: 1.25, keepsPitch: true)],
            [.init(rate: 1.25, keepsPitch: true), .init(rate: 1.25, keepsPitch: false)],
            [.init(rate: 1.25, keepsPitch: true), .init(rate: 1, keepsPitch: true)],
            [.init(rate: 1.95, keepsPitch: true), .init(rate: 1, keepsPitch: true)]
        ]
        for change in changes {
            for (sampleRate, block) in [(44_100.0, 2_048), (96_000, 512)] {
                let result = play(change, sampleRate: sampleRate, block: block)
                let click = loudestAboveSixKilohertz(result.sound, sampleRate: sampleRate)
                XCTAssertLessThan(click, -95, "\(change) at \(sampleRate) Hz")
                // The time shown follows from this sum.
                let slack = change[1].keepsPitch && change[1].rate != 1 ? 4_000 * sampleRate / 44_100 : 70
                XCTAssertEqual(result.counted, Double(result.fed), accuracy: slack, "\(change) at \(sampleRate) Hz")
            }
        }
    }

    func testBackAtNormalSpeedEverySampleIsUntouched() {
        let speed = PlaybackSpeedDSP(sampleRate: 48_000)
        let music = (0..<30_000).map { Float($0 * 7_919 % 65_536 - 32_768) / 32_768 }
        var sound: [Float] = [], left: [Float] = [], right: [Float] = []
        _ = speed.change(rate: 1.3, preservePitch: false, outLeft: &left, outRight: &right)
        for start in stride(from: 0, to: 10_000, by: 1_000) {
            _ = speed.process(
                inputLeft: Array(music[start..<start + 1_000]), inputRight: Array(music[start..<start + 1_000]),
                inputFrames: 1_000, outLeft: &left, outRight: &right
            )
        }
        _ = speed.change(rate: 1, preservePitch: false, outLeft: &left, outRight: &right)
        XCTAssertFalse(speed.isIdentity, "The glide back is still to come")
        for start in stride(from: 10_000, to: 30_000, by: 1_000) {
            let input = Array(music[start..<start + 1_000])
            if speed.isIdentity {
                sound += input
            } else {
                _ = speed.process(inputLeft: input, inputRight: input, inputFrames: 1_000, outLeft: &left, outRight: &right)
                sound += left
            }
        }
        XCTAssertTrue(speed.isIdentity)
        XCTAssertEqual(Array(sound.suffix(18_000)), Array(music.suffix(18_000)))
    }

    /// Exclusive playback and DSD over PCM: the next sample already must go out as it is.
    func testUntouchedOutputStartsAtOnce() {
        for keepsPitch in [false, true] {
            let speed = PlaybackSpeedDSP(sampleRate: 48_000)
            let input = [Float](repeating: 0.25, count: 8_000)
            var left: [Float] = [], right: [Float] = []
            _ = speed.change(rate: 1.3, preservePitch: keepsPitch, outLeft: &left, outRight: &right)
            _ = speed.process(inputLeft: input, inputRight: input, inputFrames: 8_000, outLeft: &left, outRight: &right)
            let change = speed.change(rate: 1, preservePitch: keepsPitch, immediately: true, outLeft: &left, outRight: &right)
            XCTAssertGreaterThan(change.drained, 0)
            XCTAssertTrue(speed.isIdentity)
            XCTAssertEqual(speed.bufferedInputFrameCount, 0)
        }
    }

    func testTheLastFramesOfASongAreHeardAtAnySpeed() {
        for rate in [0.5, 0.9, 1.4, 2] {
            let speed = PlaybackSpeedDSP(sampleRate: 48_000)
            speed.configure(rate: rate, preservePitch: false, sampleRate: 48_000)
            let input = (0..<9_600).map { Float(0.5 * sin(2 * .pi * 1_000 * Double($0) / 48_000)) }
            var left: [Float] = [], right: [Float] = []
            var sound: [Float] = []
            _ = speed.process(inputLeft: input, inputRight: input, inputFrames: input.count, outLeft: &left, outRight: &right)
            sound += left
            _ = speed.flush(outLeft: &left, outRight: &right)
            sound += left
            XCTAssertEqual(Double(sound.count), 9_600 / rate, accuracy: 1)
            // Up to the last milliseconds the tone goes on at the pitch of this speed.
            for frame in 1_000..<(sound.count - 100) {
                XCTAssertEqual(
                    Double(sound[frame]), 0.5 * sin(2 * .pi * 1_000 * rate * Double(frame) / 48_000), accuracy: 0.001
                )
            }
        }
    }
}

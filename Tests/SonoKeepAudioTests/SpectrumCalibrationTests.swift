import XCTest
@testable import SonoKeepAudio

/// What the 48-band spectrum shows for test tones whose level and frequency are known.
final class SpectrumCalibrationTests: XCTestCase {
    private func bands(hz: Double, rate: Double, left: Float = 1, right: Float = 1) -> [Float] {
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        let count = Int(rate / 30)
        var frame = AudioTelemetryFrame.silent
        var phase = 0.0
        for _ in 0..<10 {
            var tone = [Float](repeating: 0, count: count)
            for i in 0..<count {
                tone[i] = Float(sin(phase))
                phase += 2 * .pi * hz / rate
            }
            tap.pushAudioThread(
                left: tone.map { $0 * left }, right: tone.map { $0 * right }, frameCount: count, sampleRate: rate, isDoP: false
            )
            frame = tap.pollFrame(isPlaying: true)
        }
        return frame.spectrum48
    }

    private func decibels(_ level: Float) -> Double { Double(level) * 72 - 72 }

    func testFullScaleToneReadsZeroAtEveryRateAndFrequency() {
        for rate in [44_100.0, 48_000, 96_000, 192_000, 384_000] {
            for hz in [61.3, 440, 1007.7, 3333, 12_345, 19_000] {
                XCTAssertEqual(decibels(bands(hz: hz, rate: rate).max()!), 0, accuracy: 0.1, "\(hz) Hz at \(rate)")
            }
        }
        XCTAssertEqual(decibels(bands(hz: 1000, rate: 48_000, left: 0.01, right: 0.01).max()!), -40, accuracy: 0.1)
    }

    func testToneShowsInItsOwnBandAtEveryRate() {
        for rate in [44_100.0, 96_000, 192_000, 384_000] {
            for hz in [40.0, 100, 1000, 10_000] {
                let levels = bands(hz: hz, rate: rate)
                let loudest = levels.indices.max { levels[$0] < levels[$1] }!
                let own = Int(48 * log(hz / 28) / log(20_000 / 28))
                XCTAssertEqual(loudest, own, "\(hz) Hz at \(rate)")
                // One octave away it is gone, at least 30 dB down.
                let octave = Int((48 * log(2 * hz / 28) / log(20_000 / 28)).rounded())
                if octave < 48 { XCTAssertLessThan(decibels(levels[octave]), -30, "\(hz) Hz at \(rate)") }
            }
        }
    }

    func testOneSidedAndInvertedSoundIsShownInFull() {
        XCTAssertEqual(decibels(bands(hz: 1000, rate: 44_100, right: 0).max()!), 0, accuracy: 0.1)
        XCTAssertEqual(decibels(bands(hz: 1000, rate: 44_100, right: -1).max()!), 0, accuracy: 0.1)
    }

    /// The iPhone's view of the Mac's meters prints this number as the peak.
    func testPeakSentToTheRemoteIsTheSamplePeak() {
        var frame = AudioTelemetryFrame.silent
        XCTAssertEqual(frame.leftLinkPeakDBFS, -96)
        frame.leftPeakHolddBFS = -3.01
        frame.leftHeldSamplePeakDB = 0
        XCTAssertEqual(frame.leftLinkPeakDBFS, 0)
    }
}

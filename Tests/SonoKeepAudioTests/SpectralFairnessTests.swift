import XCTest
@testable import SonoKeepAudio
import SonoKeepCore

/// A file is only called suspicious for something an honest recording does not do.
final class SpectralFairnessTests: XCTestCase {
    /// Steady noise with nothing at all above `wall`: 2048 samples of sines, repeated.
    private func noise(upTo wall: Double, rate: Double) -> [Float] {
        let period = 2048
        let table = (0..<period).map { Float(sin(2 * Double.pi * Double($0) / Double(period))) }
        var block = [Float](repeating: 0, count: period)
        var random = FixedRandom(state: 9)
        for line in 5...Int(wall / rate * Double(period)) {
            let start = Int(random.next() % UInt64(period))
            for i in 0..<period { block[i] += 0.01 * table[(i * line + start) & (period - 1)] }
        }
        return (0..<40).flatMap { _ in block }
    }

    private struct FixedRandom {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
    }

    private func analyze(wall: Double, rate: Double) -> SpectralAnalysisResult {
        SpectralIntegrityAnalyzer().analyzePCM(
            interleavedSamples: noise(upTo: wall, rate: rate), channels: 1, sampleRate: rate, renderSpectrogram: false
        )
    }

    /// The spectrogram names levels in dBFS, so the loudest possible tone is 0 dB and not 4 dB.
    func testTheSpectrogramReadsAFullScaleToneAsZero() {
        let tone = (0..<88_200).map { Float(sin(2 * Double.pi * 1000 * Double($0) / 44_100)) }
        let result = SpectralIntegrityAnalyzer().analyzePCM(
            interleavedSamples: tone, channels: 1, sampleRate: 44_100, renderSpectrogram: false
        )
        XCTAssertEqual(result.cachedFramesDb.flatMap { $0 }.max() ?? -120, 0, accuracy: 0.3)
    }

    /// Restored old records, radio (15 kHz), and early digital masters or 320 kbps files (20 kHz): it could be either.
    func testAWallThatHonestRecordingsHaveIsNoAccusation() {
        for rate in [44_100.0, 48_000] {
            for wall in [8000.0, 10_000, 12_000, 15_000, 19_400, 20_000, 20_500] {
                let result = analyze(wall: wall, rate: rate)
                XCTAssertFalse(result.verdict.isSuspect, "\(wall) Hz at \(rate): \(result.verdict)")
                XCTAssertFalse(result.verdict.isVerifiedLosslessOrHiRes, "\(wall) Hz at \(rate)")
            }
        }
    }

    func testAWallWhereCommonMP3sHaveItIsNeverMoreThanAModerateSign() {
        for wall in [16_200.0, 17_300, 18_700] {
            let result = analyze(wall: wall, rate: 44_100)
            XCTAssertEqual(result.verdict, .fakeLossless, "\(wall) Hz")
            XCTAssertLessThan(result.confidence, 0.85, "\(wall) Hz")
        }
    }

    func testACDTurnedInto48kHzIsFoundWhenItsTrebleEndsJustBelow22kHz() {
        XCTAssertEqual(analyze(wall: 21_200, rate: 48_000).verdict, .upsampled44to48)
        XCTAssertEqual(analyze(wall: 23_900, rate: 48_000).verdict, .verifiedLossless)
    }
}

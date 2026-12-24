import XCTest
@testable import SonoKeepMetadata

/// The DR score against the definition of the TT Dynamic Range Meter, worked out by hand.
final class DynamicRangeDefinitionTests: XCTestCase {
    /// Alternating samples of one level with a single louder sample, so level and peak of a block are known exactly.
    private func block(_ frames: Int, level: Float, peak: Float) -> [Float] {
        var out = (0..<frames).map { $0 % 2 == 0 ? level : -level }
        out[frames / 2] = peak
        return out
    }

    private func expected(peak: Double, levels: [Double]) -> Double {
        20 * log10(peak / (2 * levels.map { $0 * $0 }.reduce(0, +) / Double(levels.count)).squareRoot())
    }

    private func measure(_ mono: [Float], rate: Double) -> Double {
        var meter = DynamicRangeScanner.StreamingAccumulator(sampleRate: rate, channels: 1)
        meter.consumeInterleaved(mono)
        return meter.finalize().dr
    }

    func testBlocksAreThreeSecondsAnd132480FramesAt44100() {
        for (rate, frames) in [(44_100.0, 132_480), (48_000, 144_000)] {
            var song: [Float] = []
            for index in 0..<10 {
                song += block(frames, level: index == 5 ? 0.2 : (index == 9 ? 0.1 : 0.02), peak: index == 2 ? 0.9 : 0.8)
            }
            // The two loudest of ten blocks, and the second highest peak.
            XCTAssertEqual(measure(song, rate: rate), expected(peak: 0.8, levels: [0.2, 0.1]), accuracy: 0.002)
        }
    }

    func testTheRestAfterTheLastFullBlockCounts() {
        let song = block(144_000, level: 0.02, peak: 0.5) + block(60_000, level: 0.2, peak: 0.6)
        XCTAssertEqual(measure(song, rate: 48_000), expected(peak: 0.5, levels: [0.2]), accuracy: 0.002)
    }

    func testAShortSongIsOneBlock() {
        XCTAssertEqual(measure(block(24_000, level: 0.1, peak: 0.8), rate: 48_000), expected(peak: 0.8, levels: [0.1]), accuracy: 0.02)
        XCTAssertEqual(measure([Float](repeating: 0, count: 24_000), rate: 48_000), 0)
    }

    func testAlbumScoreIsTheMeanOfTheWholeTrackScores() {
        XCTAssertEqual(DynamicRangeScanner.albumScore(of: [11, 8, 9]), 9)
        XCTAssertEqual(DynamicRangeScanner.albumScore(of: [12, 9]), 11)
        XCTAssertEqual(DynamicRangeScanner.albumScore(of: []), 0)
    }
}

final class ReplayGainTagTextTests: XCTestCase {
    func testOddGainTexts() {
        XCTAssertEqual(TagParseHelpers.parseReplayGainDb("-6.50 dB"), -6.5)
        XCTAssertEqual(TagParseHelpers.parseReplayGainDb("+3,2dB"), 3.2)
        XCTAssertEqual(TagParseHelpers.parseReplayGainDb("\u{2212}4.1 DB"), -4.1)
        for broken in ["nan", "inf dB", "", "dB", "1e999"] {
            XCTAssertNil(TagParseHelpers.parseReplayGainDb(broken), broken)
        }
    }

    /// 16-bit files stay 16-bit and are rounded with dither, deeper ones keep their depth.
    func testPermanentGainKeepsTheBitDepth() {
        func arguments(_ bits: Int) -> [String] {
            ReplayGainScanner.permanentGainArguments(gainDb: -3, format: .wav, bitDepth: bits, bitrateKbps: 0)
        }
        XCTAssertEqual(arguments(16)[1], "volume=-3.00dB:precision=double,aresample=osf=s16:dither_method=triangular")
        XCTAssertEqual(arguments(16).last, "pcm_s16le")
        XCTAssertEqual(arguments(24), ["-af", "volume=-3.00dB:precision=double", "-c:a", "pcm_s24le"])
        XCTAssertEqual(arguments(32).last, "pcm_s32le")
    }
}

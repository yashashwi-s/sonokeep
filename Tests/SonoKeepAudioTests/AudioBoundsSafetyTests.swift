import XCTest
@testable import SonoKeepAudio

final class AudioBoundsSafetyTests: XCTestCase {
    func testClampedResampledOutputFramesHandlesInt64MaxAndNonFiniteInputs() {
        // High-frame Int64.max with upsampling ratio previously trapped in Int(floor(Double(inputRemaining) * ratio)).
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedResampledOutputFrames(
                inputRemaining: Int64.max,
                ratio: 2.0,
                limit: 4096
            ),
            4096
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedResampledOutputFrames(
                inputRemaining: Int64.max,
                ratio: 1.0,
                limit: Int.max
            ),
            Int.max
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedResampledOutputFrames(
                inputRemaining: Int64.max,
                ratio: .greatestFiniteMagnitude,
                limit: 4096
            ),
            4096
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedResampledOutputFrames(
                inputRemaining: Int64.max,
                ratio: .nan,
                limit: 4096
            ),
            1
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedResampledOutputFrames(
                inputRemaining: 100,
                ratio: 2.0,
                limit: 4096
            ),
            200
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedResampledOutputFrames(
                inputRemaining: 1,
                ratio: 0.25,
                limit: 4096
            ),
            1
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedResampledOutputFrames(
                inputRemaining: 100,
                ratio: 2.0,
                limit: 0
            ),
            0
        )
    }

    func testClampedFramesUntilCrossfadeHandlesExtremeDurationsAndNonFiniteInputs() {
        let extremeRemainingSec = Double(Int64.max) / 44_100.0
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedFramesUntilCrossfade(
                secondsUntilCrossfade: extremeRemainingSec,
                outputSampleRate: 96_000.0,
                limit: 4096
            ),
            4096
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedFramesUntilCrossfade(
                secondsUntilCrossfade: .greatestFiniteMagnitude,
                outputSampleRate: 48_000.0,
                limit: 4096
            ),
            4096
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedFramesUntilCrossfade(
                secondsUntilCrossfade: .infinity,
                outputSampleRate: 48_000.0,
                limit: 4096
            ),
            4096
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedFramesUntilCrossfade(
                secondsUntilCrossfade: .nan,
                outputSampleRate: 48_000.0,
                limit: 4096
            ),
            4096
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedFramesUntilCrossfade(
                secondsUntilCrossfade: 0.01,
                outputSampleRate: 48_000.0,
                limit: 4096
            ),
            480
        )
        XCTAssertEqual(
            AudioFrameBoundsMath.clampedFramesUntilCrossfade(
                secondsUntilCrossfade: 1e-7,
                outputSampleRate: 48_000.0,
                limit: 4096
            ),
            1
        )
    }

    func testStreamingDecimatorHandlesUltraHighSampleRatesWithoutTrap() {
        // 3_000_000 Hz yields factor > max kernel length (255), which previously trapped in buffer.removeFirst.
        var decimator = HarmonicKeyAnalyzer.StreamingDecimator(inputSampleRate: 3_000_000.0)
        XCTAssertGreaterThan(decimator.factor, 255)

        var output: [Float] = []
        // Feed small chunks that cross p=255 and p+factor boundaries one step at a time.
        let smallChunk = [Float](repeating: 0.5, count: 129)
        for _ in 0..<10 {
            decimator.process(smallChunk, into: &output)
        }
        decimator.flush(into: &output)

        XCTAssertFalse(output.isEmpty)
        XCTAssertTrue(output.allSatisfy(\.isFinite))

        // Also verify DSD256 rate (11.2896 MHz) and non-finite rates do not trap.
        var dsdDecimator = HarmonicKeyAnalyzer.StreamingDecimator(inputSampleRate: 11_289_600.0)
        var dsdOut: [Float] = []
        dsdDecimator.process([Float](repeating: 0.25, count: 4096), into: &dsdOut)
        dsdDecimator.flush(into: &dsdOut)
        XCTAssertTrue(dsdOut.allSatisfy(\.isFinite))

        var nanDecimator = HarmonicKeyAnalyzer.StreamingDecimator(inputSampleRate: .nan)
        var nanOut: [Float] = []
        nanDecimator.process([0.1, 0.2, 0.3], into: &nanOut)
        nanDecimator.flush(into: &nanOut)
        XCTAssertEqual(nanOut.count, 3)
    }
}

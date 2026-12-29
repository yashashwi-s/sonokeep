import Foundation
import XCTest
@testable import SonoKeepAudio

final class ResamplerAndWaveformSafetyTests: XCTestCase {
    private final class MockStereoPCMDecoder: PCMStreamDecoder, @unchecked Sendable {
        let format: DecodedAudioFormat
        private let samples: [Float]
        private var frameOffset: Int = 0

        var currentFrame: Int64 { Int64(frameOffset) }
        var isAtEnd: Bool { frameOffset >= Int(format.totalFrames) }

        init(sampleRate: Double, frameCount: Int) {
            self.format = DecodedAudioFormat(
                sampleRate: sampleRate,
                channels: 2,
                bitDepth: 32,
                totalFrames: Int64(frameCount),
                codecName: "MockPCM",
                decoderName: "Mock"
            )
            var buf = [Float](repeating: 0, count: frameCount * 2)
            for i in 0..<frameCount {
                let phase = Float(i) * 0.01
                buf[i * 2] = sin(phase)
                buf[i * 2 + 1] = cos(phase)
            }
            self.samples = buf
        }

        func readFrames(into interleavedBuffer: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int {
            let remaining = Int(format.totalFrames) - frameOffset
            guard remaining > 0, maxFrames > 0 else { return 0 }
            let count = min(remaining, maxFrames)
            samples.withUnsafeBufferPointer { src in
                interleavedBuffer.update(from: src.baseAddress!.advanced(by: frameOffset * 2), count: count * 2)
            }
            frameOffset += count
            return count
        }

        func seek(toFrame frame: Int64) throws {
            frameOffset = max(0, min(Int(format.totalFrames), Int(frame)))
        }

        func close() {}
    }

    func testWaveformBinBoundaryClampsNearInt64Max() {
        let extremeCounts: [Int64] = [
            Int64.max,
            Int64.max - 1,
            Int64.max - 1024,
            Int64.max - 2048,
            1_000_000,
            1
        ]
        for total in extremeCounts {
            for bins in [1, 16, 200, 800] {
                var prev: Int64 = 0
                for idx in 0..<bins {
                    let boundary = WaveformAnalyzer.nextBinBoundaryFrame(
                        binIndex: idx,
                        binCount: bins,
                        totalFrames: total
                    )
                    XCTAssertGreaterThanOrEqual(boundary, prev)
                    XCTAssertLessThanOrEqual(boundary, total)
                    prev = boundary
                }
                XCTAssertEqual(
                    WaveformAnalyzer.nextBinBoundaryFrame(
                        binIndex: bins - 1,
                        binCount: bins,
                        totalFrames: total
                    ),
                    total
                )
            }
        }
        XCTAssertEqual(WaveformAnalyzer.nextBinBoundaryFrame(binIndex: 0, binCount: 100, totalFrames: 0), 0)
        XCTAssertEqual(WaveformAnalyzer.nextBinBoundaryFrame(binIndex: 0, binCount: 0, totalFrames: 100), 0)
    }

    func testCubicResamplerFallbackClampsConsumeAtHighDownsampleRatioEOF() throws {
        // High downsample ratios (step > 3.0) where fracPos + step overshoots srcLeft.count + 2
        // near EOF or mid-stream previously trapped in removeFirst(consume).
        let cases: [(Double, Double, Int)] = [
            (192_000, 44_100, 1028),
            (384_000, 44_100, 1028),
            (384_000, 44_100, 2500),
            (768_000, 44_100, 1030)
        ]

        for (inRate, outRate, frames) in cases {
            let decoder = MockStereoPCMDecoder(sampleRate: inRate, frameCount: frames)
            let resampler = StreamingStereoResampler(inputRate: inRate, outputRate: outRate)
            var left = [Float](repeating: 0, count: 512)
            var right = [Float](repeating: 0, count: 512)

            var totalProduced = 0
            while true {
                let n = try left.withUnsafeMutableBufferPointer { lBuf in
                    try right.withUnsafeMutableBufferPointer { rBuf in
                        try resampler.readStereoFramesCubicFallback(
                            from: decoder,
                            left: lBuf.baseAddress!,
                            right: rBuf.baseAddress!,
                            maxOutputFrames: 512
                        )
                    }
                }
                if n == 0 { break }
                for i in 0..<n {
                    XCTAssertTrue(left[i].isFinite)
                    XCTAssertTrue(right[i].isFinite)
                }
                totalProduced += n
            }

            let expected = Int(Double(frames) / (inRate / outRate))
            XCTAssertGreaterThanOrEqual(totalProduced, max(1, expected - 2))
            XCTAssertLessThanOrEqual(totalProduced, expected + 2)
        }
    }
}

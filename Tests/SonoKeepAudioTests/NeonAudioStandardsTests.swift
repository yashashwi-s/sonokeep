import Foundation
import XCTest
import SonoKeepCore
@testable import SonoKeepAudio

final class NeonAudioStandardsTests: XCTestCase {

    // MARK: - Helpers

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0.0 }
        var sumSq = 0.0
        for s in samples {
            let d = Double(s)
            sumSq += d * d
        }
        return sqrt(sumSq / Double(samples.count))
    }

    // MARK: - 1. PracticeRatePipeline WSOLA EOF Flush at 352.8 kHz & 384 kHz

    func testPracticeRatePipelineFlushesWSOLATailCleanlyAt352k8And384kHz() throws {
        // Before the fix, padding capped at 4 * 4096 = 16,384 frames while PlaybackSpeedDSP.geometryScale == 8
        // needs 30,720 lookahead frames at 352.8 / 384 kHz, leaving 44.6 ms (15,744 frames) at 352.8 kHz
        // and 21.3 ms (8,192 frames) at 384 kHz zero-padded at EOF.
        let drive = PracticeDrive(
            mode: .lock,
            rate: 0.75,
            sourceReference: .assumeA440,
            targetReferenceHz: nil,
            fineTrimCents: 0.0
        )

        for sampleRate in [352_800.0, 384_000.0] {
            let frameCount = Int(sampleRate.rounded()) // 1.0 second
            let twoPiFOverSR = 2.0 * Double.pi * 440.0 / sampleRate
            var inputL = [Float](repeating: 0, count: frameCount)
            var inputR = [Float](repeating: 0, count: frameCount)
            for i in 0..<frameCount {
                let s = Float(sin(twoPiFOverSR * Double(i)))
                inputL[i] = s
                inputR[i] = s
            }

            let pipeline = try PracticeRatePipeline(drive: drive, sampleRate: sampleRate)
            let output = pipeline.process(left: inputL, right: inputR, final: true)

            let expectedFrames = Int((Double(frameCount) / 0.75).rounded())
            XCTAssertEqual(output.left.count, expectedFrames, "Unexpected output frame count at \(sampleRate) Hz")
            XCTAssertEqual(output.right.count, expectedFrames, "Unexpected right frame count at \(sampleRate) Hz")

            // Final 20 ms sits strictly inside the unpatched zero-padded tail at both 352.8 kHz (44.6 ms)
            // and 384 kHz (21.3 ms), and final 10 ms verifies non-zero signal right up to the end.
            let tail20msFrames = Int((0.020 * sampleRate).rounded())
            let tail10msFrames = Int((0.010 * sampleRate).rounded())
            let tail20msRMSLeft = rms(output.left.suffix(tail20msFrames))
            let tail20msRMSRight = rms(output.right.suffix(tail20msFrames))
            let tail10msRMSLeft = rms(output.left.suffix(tail10msFrames))

            XCTAssertGreaterThan(
                tail20msRMSLeft, 0.1,
                "Final 20 ms left RMS at \(sampleRate) Hz truncated to \(tail20msRMSLeft)"
            )
            XCTAssertGreaterThan(
                tail20msRMSRight, 0.1,
                "Final 20 ms right RMS at \(sampleRate) Hz truncated to \(tail20msRMSRight)"
            )
            XCTAssertGreaterThan(
                tail10msRMSLeft, 0.02,
                "Final 10 ms left RMS at \(sampleRate) Hz dropped to \(tail10msRMSLeft) (trailing silence truncation)"
            )
        }
    }
}

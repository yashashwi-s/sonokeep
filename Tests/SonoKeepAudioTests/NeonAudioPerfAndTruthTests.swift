import Foundation
import XCTest
@testable import SonoKeepAudio
import SonoKeepCore

/// Regression, numerical-truth, and performance-invariant tests for NEON Audio Wave 1 optimizations.
final class NeonAudioPerfAndTruthTests: XCTestCase {

    // MARK: - Commit 1: ExactLoudnessGateBuffer & TruePeakFollower

    private static func naiveLoudnessGateReference(energies: [Double]) -> (integratedLUFS: Float, lraLU: Float) {
        let lufsOffset = -0.691
        let absGateLUFS = -70.0
        let absGateLinear = pow(10.0, (absGateLUFS - lufsOffset) / 10.0)

        var stored: [Double] = []
        for e in energies where e > absGateLinear && e.isFinite {
            let lufs = lufsOffset + 10.0 * log10(e)
            if lufs > absGateLUFS {
                stored.append(e)
            }
        }
        stored.sort()
        guard !stored.isEmpty else { return (-70.0, 0.0) }

        let totalSum = stored.reduce(0.0, +)
        let absMean = totalSum / Double(stored.count)

        // Integrated (-10 LU relative gate)
        let relInt = absMean * 0.1
        let gatedInt = stored.filter { $0 >= relInt }
        let integrated: Float
        if gatedInt.isEmpty {
            integrated = -70.0
        } else {
            let meanInt = gatedInt.reduce(0.0, +) / Double(gatedInt.count)
            integrated = max(-70.0, Float(lufsOffset + 10.0 * log10(meanInt)))
        }

        // LRA (-20 LU relative gate)
        let relLRA = absMean * 0.01
        let gatedLRA = stored.filter { $0 >= relLRA }
        let lra: Float
        if gatedLRA.count < 2 {
            lra = 0.0
        } else {
            let rank10 = Int((0.10 * Double(gatedLRA.count - 1)).rounded())
            let rank95 = Int((0.95 * Double(gatedLRA.count - 1)).rounded())
            let p10 = lufsOffset + 10.0 * log10(gatedLRA[rank10])
            let p95 = lufsOffset + 10.0 * log10(gatedLRA[rank95])
            lra = max(0.0, Float(p95 - p10))
        }

        return (integrated, lra)
    }

    func testExactLoudnessGateBufferMatchesFlatSortedReferenceWithHeavyDuplicates() {
        var gate = BroadcastLoudnessDetector.ExactLoudnessGateBuffer()
        var energies: [Double] = []
        energies.reserveCapacity(2_600)

        // Mix pseudo-random levels with heavy duplicate plateaus that force splits across 512-element chunk boundaries.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func nextUnit() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((state >> 11) & 0x1F_FFFF) / Double(0x20_0000)
        }

        let duplicateLevelsLUFS: [Double] = [-38.0, -24.0, -18.0, -14.0, -9.0]
        for i in 0..<2_600 {
            let lufs: Double
            if i % 3 == 0 {
                // Heavy exact duplicates spanning multiple chunks
                lufs = duplicateLevelsLUFS[(i / 3) % duplicateLevelsLUFS.count]
            } else if i % 17 == 0 {
                // Below absolute gate (-70 LUFS), must be ignored
                lufs = -78.0
            } else {
                lufs = -45.0 + nextUnit() * 40.0
            }
            let energy = pow(10.0, (lufs - (-0.691)) / 10.0)
            energies.append(energy)
            gate.record(energy: energy)

            // Spot-check intermediate queries across chunk split transitions (around 512, 1024, 1536, 2048).
            if i == 511 || i == 512 || i == 1_024 || i == 2_048 || i == 2_599 {
                let ref = Self.naiveLoudnessGateReference(energies: energies)
                let gotInt = gate.integratedLUFS()
                let gotLRA = gate.loudnessRangeLU()
                XCTAssertEqual(
                    gotLRA.bitPattern,
                    ref.lraLU.bitPattern,
                    "LRA must be 0-ULP bit-identical to flat sorted reference at step \(i) (got \(gotLRA), ref \(ref.lraLU))"
                )
                XCTAssertLessThanOrEqual(
                    abs(Double(gotInt) - Double(ref.integratedLUFS)),
                    1e-12,
                    "Integrated LUFS must match flat reference within 1e-12 LU at step \(i)"
                )
            }
        }

        // Verify reset clears chunked state cleanly and produces identical results on reuse.
        gate.reset()
        XCTAssertEqual(gate.integratedLUFS(), BroadcastLoudnessDetector.silenceFloorLUFS)
        XCTAssertEqual(gate.loudnessRangeLU(), 0.0)

        let postResetEnergies = Array(energies.prefix(700))
        for e in postResetEnergies { gate.record(energy: e) }
        let refReset = Self.naiveLoudnessGateReference(energies: postResetEnergies)
        XCTAssertEqual(gate.loudnessRangeLU().bitPattern, refReset.lraLU.bitPattern)
        XCTAssertLessThanOrEqual(abs(Double(gate.integratedLUFS()) - Double(refReset.integratedLUFS)), 1e-12)

        // Verify exact-threshold duplicate plateau spanning multiple 512-element chunks:
        // 1,000 copies of x and 100 copies of 100*x put relative threshold (0.1 * mean) right on x.
        var boundaryGate = BroadcastLoudnessDetector.ExactLoudnessGateBuffer()
        let x = 0.01
        let x100 = 1.0
        var boundaryEnergies: [Double] = []
        boundaryEnergies.reserveCapacity(1_100)
        for _ in 0..<1_000 { boundaryEnergies.append(x); boundaryGate.record(energy: x) }
        for _ in 0..<100 { boundaryEnergies.append(x100); boundaryGate.record(energy: x100) }
        let boundaryRef = Self.naiveLoudnessGateReference(energies: boundaryEnergies)
        XCTAssertEqual(boundaryGate.loudnessRangeLU().bitPattern, boundaryRef.lraLU.bitPattern)
        XCTAssertLessThanOrEqual(abs(Double(boundaryGate.integratedLUFS()) - Double(boundaryRef.integratedLUFS)), 1e-12)
    }

    func testExactLoudnessGateBufferSpillsCleanlyAtMaxExactBlocks() {
        var gate = BroadcastLoudnessDetector.ExactLoudnessGateBuffer()
        let eLow = pow(10.0, (-22.0 - (-0.691)) / 10.0)
        let eHigh = pow(10.0, (-12.0 - (-0.691)) / 10.0)
        for i in 0..<BroadcastLoudnessDetector.ExactLoudnessGateBuffer.maxExactBlocks {
            gate.record(energy: (i & 1) == 0 ? eLow : eHigh)
        }
        let preSpillInt = gate.integratedLUFS()
        let preSpillLRA = gate.loudnessRangeLU()

        // Trigger spill at maxExactBlocks + 1 and continue recording into the histogram fallback.
        for i in 0..<500 {
            gate.record(energy: (i & 1) == 0 ? eLow : eHigh)
        }
        XCTAssertLessThan(abs(Double(gate.integratedLUFS()) - Double(preSpillInt)), 0.02)
        XCTAssertLessThan(abs(Double(gate.loudnessRangeLU()) - Double(preSpillLRA)), 0.02)
    }

    func testTruePeakFollowerFinishCatchesEOFIntersamplePeakAndMatchesSteadyTone() {
        // 1. EOF inter-sample peak strictly inside the last 12 samples:
        //    Phase-reversed Nyquist/2 burst of amplitude 1/sqrt(2) (-3.0103 dBFS sample peak)
        //    reconstructs > +0.5 dBTP between the adjacent +a/+a samples once group delay is flushed.
        let sampleAmp = 1.0 / sqrt(2.0) // -3.0103 dBFS
        var signal = [Double](repeating: 0.0, count: 256)
        let eofBurst: [Double] = [
            -sampleAmp, sampleAmp, -sampleAmp, sampleAmp, -sampleAmp, sampleAmp,
             sampleAmp, -sampleAmp, sampleAmp, -sampleAmp, sampleAmp, -sampleAmp
        ]
        signal.append(contentsOf: eofBurst)

        var follower = TruePeakFollower()
        follower.consume(signal)
        let peakBeforeFinish = follower.decibels
        XCTAssertLessThan(peakBeforeFinish, -2.9, "Without finish(), the last 12 samples remain inside the 16-sample group delay")

        follower.finish()
        let peakAfterFinish = follower.decibels
        XCTAssertGreaterThan(peakAfterFinish, 0.5, "finish() must flush group delay and catch EOF inter-sample peak > +0.5 dBTP (got \(peakAfterFinish))")

        // 2. Chunked streaming with mixed block sizes (including < 31 samples) must match single-shot consumption.
        let sr = 48_000.0
        let total = 4_096
        let tone: [Double] = (0..<total).map { i in
            let env = i < 128 ? Double(i) / 128.0 : (i > total - 128 ? Double(total - 1 - i) / 128.0 : 1.0)
            return env * 0.5 * sin(2.0 * Double.pi * 11_025.0 * Double(i) / sr)
        }

        var singleShot = TruePeakFollower()
        singleShot.consume(tone)
        singleShot.finish()

        var chunked = TruePeakFollower()
        let chunkSizes = [7, 13, 31, 32, 64, 512, 19, 1024]
        var offset = 0
        var cIdx = 0
        while offset < tone.count {
            let take = min(chunkSizes[cIdx % chunkSizes.count], tone.count - offset)
            tone.withUnsafeBufferPointer { buf in
                chunked.consume(UnsafeBufferPointer(start: buf.baseAddress! + offset, count: take))
            }
            offset += take
            cIdx += 1
        }
        chunked.finish()

        XCTAssertEqual(chunked.peak, singleShot.peak, accuracy: 1e-12)
        XCTAssertEqual(chunked.decibels, singleShot.decibels, accuracy: 1e-9)

        // 3. Value semantics (CoW safety): mutating a copied follower must not affect the original's scratch or history.
        var original = TruePeakFollower()
        let quiet = (0..<128).map { i in 0.25 * sin(2.0 * Double.pi * 1_000.0 * Double(i) / sr) }
        original.consume(quiet)
        let originalPeakBeforeCopy = original.peak

        var copy = original
        let loud = (0..<128).map { i in 0.9 * sin(2.0 * Double.pi * 11_025.0 * Double(i) / sr) }
        copy.consume(loud)
        copy.finish()

        XCTAssertEqual(original.peak, originalPeakBeforeCopy)
        original.consume([Double](repeating: 0.0, count: 64))
        original.finish()
        XCTAssertLessThan(original.peak, 0.35)
        XCTAssertGreaterThan(copy.peak, 0.85)
    }

    func testBroadcastLoudnessDetectorReusableScratchMatchesSinglePassAcrossChunkSizes() {
        let sr = 48_000.0
        let frames = 48_000 * 4 // 4 seconds -> triggers both Integrated (400 ms) and LRA (3.0 s)
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            let gain: Float = i < frames / 2 ? 0.1 : 0.4
            let s = gain * sinf(Float(2.0 * Double.pi * 1_000.0 * Double(i) / sr))
            left[i] = s
            right[i] = s
        }

        var single = BroadcastLoudnessDetector(sampleRate: sr)
        single.process(left: left, right: right, sampleRate: sr)

        var chunked = BroadcastLoudnessDetector(sampleRate: sr)
        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            interleaved[i * 2] = left[i]
            interleaved[i * 2 + 1] = right[i]
        }
        let sizes = [256, 512, 1_024, 333, 4_096]
        var pos = 0
        var idx = 0
        interleaved.withUnsafeBufferPointer { buf in
            while pos < frames {
                let n = min(sizes[idx % sizes.count], frames - pos)
                chunked.processInterleaved(buf.baseAddress! + pos * 2, frameCount: n, channels: 2, sampleRate: sr)
                pos += n
                idx += 1
            }
        }

        XCTAssertEqual(chunked.integratedLUFS, single.integratedLUFS, accuracy: 1e-5)
        XCTAssertEqual(chunked.loudnessRangeLU, single.loudnessRangeLU, accuracy: 1e-5)
        XCTAssertEqual(chunked.truePeakDBTP, single.truePeakDBTP, accuracy: 1e-5)
    }
}

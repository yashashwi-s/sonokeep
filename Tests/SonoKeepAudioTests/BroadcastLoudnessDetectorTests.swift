import Foundation
import XCTest
import SonoKeepCore
@testable import SonoKeepAudio

final class BroadcastLoudnessDetectorTests: XCTestCase {

    private func stereoSine(
        frequencyHz: Double,
        rmsDBFS: Double,
        sampleRate: Double,
        seconds: Double,
        phase: Double = 0
    ) -> [Float] {
        let count = Int((sampleRate * seconds).rounded())
        let amplitude = sqrt(2.0) * pow(10.0, rmsDBFS / 20.0)
        let step = 2.0 * Double.pi * frequencyHz / sampleRate
        return (0..<count).map { Float(amplitude * sin(step * Double($0) + phase)) }
    }

    func testBS1770Reference48kHzCoefficientsMatchSpec() {
        let coeffs = BroadcastLoudnessDetector.kWeightingCoefficients(sampleRate: 48_000)
        XCTAssertEqual(coeffs.stage1.b0, 1.53512485958697, accuracy: 1e-5)
        XCTAssertEqual(coeffs.stage1.b1, -2.69169618940638, accuracy: 1e-5)
        XCTAssertEqual(coeffs.stage1.b2, 1.19839281085285, accuracy: 1e-5)
        XCTAssertEqual(coeffs.stage1.a1, -1.69065929318241, accuracy: 1e-5)
        XCTAssertEqual(coeffs.stage1.a2, 0.73248077421585, accuracy: 1e-5)

        XCTAssertEqual(coeffs.stage2.b0, 1.0, accuracy: 1e-5)
        XCTAssertEqual(coeffs.stage2.b1, -2.0, accuracy: 1e-5)
        XCTAssertEqual(coeffs.stage2.b2, 1.0, accuracy: 1e-5)
        XCTAssertEqual(coeffs.stage2.a1, -1.99004745483398, accuracy: 1e-5)
        XCTAssertEqual(coeffs.stage2.a2, 0.99007225036621, accuracy: 1e-5)
    }

    func test997HzMinus20dBFSStereoSineAcrossSampleRates() {
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            var detector = BroadcastLoudnessDetector(sampleRate: rate)
            let tone = stereoSine(frequencyHz: 997.0, rmsDBFS: -20.0, sampleRate: rate, seconds: 4.0)
            let snap = detector.process(left: tone, right: tone)
            XCTAssertEqual(snap.momentaryLUFS, -17.0, accuracy: 0.3, "Momentary LUFS mismatch at \(rate) Hz")
            XCTAssertEqual(snap.shortTermLUFS, -17.0, accuracy: 0.3, "Short-Term LUFS mismatch at \(rate) Hz")
            XCTAssertEqual(snap.integratedLUFS, -17.0, accuracy: 0.3, "Integrated LUFS mismatch at \(rate) Hz")
            XCTAssertLessThan(snap.loudnessRangeLU, 0.3, "Constant sine LRA should be ~0 LU at \(rate) Hz")
        }
    }

    func testSilenceReadsFloorAndResetsCleanly() {
        var detector = BroadcastLoudnessDetector(sampleRate: 48_000)
        let silence = [Float](repeating: 0, count: 48_000 * 4)
        let snap = detector.process(left: silence, right: silence)
        XCTAssertEqual(snap.momentaryLUFS, -70.0)
        XCTAssertEqual(snap.shortTermLUFS, -70.0)
        XCTAssertEqual(snap.integratedLUFS, -70.0)
        XCTAssertEqual(snap.loudnessRangeLU, 0.0)
        XCTAssertEqual(snap.truePeakLeftDBTP, -96.0)
        XCTAssertEqual(snap.truePeakRightDBTP, -96.0)
    }

    func testDualStageGatingIgnoresQuietPassageBelowMinus10LU() {
        let rate = 48_000.0
        var detector = BroadcastLoudnessDetector(sampleRate: rate)
        let loud = stereoSine(frequencyHz: 997.0, rmsDBFS: -14.0, sampleRate: rate, seconds: 2.0)   // ~ -11 LUFS
        let quiet = stereoSine(frequencyHz: 997.0, rmsDBFS: -34.0, sampleRate: rate, seconds: 4.0)  // ~ -31 LUFS (-20 LU below loud)
        let combined = loud + quiet
        let snap = detector.process(left: combined, right: combined)

        // Relative gate (-10 LU below ~ -15 LUFS) excludes the -31 LUFS tail, keeping I near -11 LUFS.
        XCTAssertEqual(snap.integratedLUFS, -11.0, accuracy: 0.6)
    }

    func testLRADistinguishesConstantVsDynamicPassages() {
        let rate = 48_000.0
        var constantDetector = BroadcastLoudnessDetector(sampleRate: rate)
        let steady = stereoSine(frequencyHz: 997.0, rmsDBFS: -18.0, sampleRate: rate, seconds: 10.0)
        let steadySnap = constantDetector.process(left: steady, right: steady)
        XCTAssertLessThan(steadySnap.loudnessRangeLU, 0.25)

        var dynamicDetector = BroadcastLoudnessDetector(sampleRate: rate)
        let loud = stereoSine(frequencyHz: 997.0, rmsDBFS: -10.0, sampleRate: rate, seconds: 4.5)
        let quiet = stereoSine(frequencyHz: 997.0, rmsDBFS: -26.0, sampleRate: rate, seconds: 4.5)
        let dynamicSignal = loud + quiet + loud
        let dynamicSnap = dynamicDetector.process(left: dynamicSignal, right: dynamicSignal)
        XCTAssertGreaterThan(dynamicSnap.loudnessRangeLU, 6.0)
    }

    func test4xOversampledTruePeakCatchesInterSampleOvers() {
        let rate = 48_000.0
        var detector = BroadcastLoudnessDetector(sampleRate: rate)

        // 45-degree shifted fs/4 sine scaled so sample peaks are ±1.0 (0 dBFS) and inter-sample peaks reach +3.01 dBTP.
        let count = 256
        let interSampleOver: [Float] = (0..<count).map { n in
            Float(sqrt(2.0) * sin(0.5 * Double.pi * Double(n) + Double.pi / 4.0))
        }
        let quiet = [Float](repeating: 0, count: count)
        let snap = detector.process(left: interSampleOver, right: quiet)

        XCTAssertGreaterThan(snap.truePeakLeftDBTP, 2.5)
        XCTAssertEqual(snap.truePeakLeftDBTP, 3.0103, accuracy: 0.15)
        XCTAssertEqual(snap.truePeakRightDBTP, -96.0)
    }

    func testNonFiniteSamplesDoNotPoisonDetector() {
        var detector = BroadcastLoudnessDetector(sampleRate: 48_000)
        var dirty = [Float](repeating: 0.1, count: 48_000)
        dirty[100] = .nan
        dirty[200] = .infinity
        dirty[300] = -.infinity

        let snap = detector.process(left: dirty, right: dirty)
        XCTAssertTrue(snap.momentaryLUFS.isFinite)
        XCTAssertTrue(snap.shortTermLUFS.isFinite)
        XCTAssertTrue(snap.integratedLUFS.isFinite)
        XCTAssertTrue(snap.loudnessRangeLU.isFinite)
        XCTAssertTrue(snap.truePeakLeftDBTP.isFinite)
        XCTAssertTrue(snap.truePeakRightDBTP.isFinite)
    }

    func testAudioTelemetryTapWiresLoudnessPauseRelaxAndDoPReset() {
        let tap = AudioTelemetryTap()
        tap.registerObserver()
        defer { tap.unregisterObserver() }

        let rate = 48_000.0
        let tone = stereoSine(frequencyHz: 997.0, rmsDBFS: -20.0, sampleRate: rate, seconds: 0.6)
        let chunkSize = 4096
        var offset = 0
        var latest = AudioTelemetryFrame.silent
        while offset < tone.count {
            let len = min(chunkSize, tone.count - offset)
            tone.withUnsafeBufferPointer { buf in
                let ptr = buf.baseAddress!.advanced(by: offset)
                tap.pushAudioThread(left: ptr, right: ptr, frameCount: len, sampleRate: rate, isDoP: false)
            }
            latest = tap.pollFrame(isPlaying: true)
            offset += len
        }

        XCTAssertEqual(latest.momentaryLUFS, -17.0, accuracy: 0.5)
        XCTAssertEqual(latest.integratedLUFS, -17.0, accuracy: 0.5)
        XCTAssertGreaterThan(latest.truePeakLeftDBTP, -20.0)

        // Pausing relaxes momentary/short-term without wiping integrated LUFS
        let integratedBeforePause = latest.integratedLUFS
        var paused = latest
        for _ in 0..<25 {
            paused = tap.pollFrame(isPlaying: false)
        }
        XCTAssertLessThan(paused.momentaryLUFS, latest.momentaryLUFS)
        XCTAssertEqual(paused.integratedLUFS, integratedBeforePause, accuracy: 1e-5)

        // Explicit resetLoudness clears integrated & momentary back to -70
        tap.resetLoudness()
        let afterReset = tap.pollFrame(isPlaying: false)
        XCTAssertEqual(afterReset.momentaryLUFS, -70.0)
        XCTAssertEqual(afterReset.integratedLUFS, -70.0)
        XCTAssertEqual(afterReset.truePeakLeftDBTP, -96.0)

        // DoP mode marks unavailable and resets loudness state
        tap.setDoPMode(true)
        let dopFrame = tap.pollFrame(isPlaying: true)
        XCTAssertFalse(dopFrame.isAvailable)
        XCTAssertEqual(dopFrame.integratedLUFS, -70.0)
    }

    /// Astra M5 regression: 30s at -10 LUFS + 30s at -22.795 LUFS puts gammaR ≈ -22.788 LUFS,
    /// so the -22.795 LUFS passage is strictly below the -10 LU relative gate and must be excluded!
    func testStrictRelativeGateBoundaryExcludesJustBelowThresholdBlocks() {
        let rate = 48_000.0
        var detector = BroadcastLoudnessDetector(sampleRate: rate)

        // Calibrate 997 Hz sine rmsDBFS so stereo K-weighted loudness equals target LUFS (at 997 Hz stereo = rmsDBFS + 3.01)
        let loudTone = stereoSine(frequencyHz: 997.0, rmsDBFS: -13.01, sampleRate: rate, seconds: 10.0)
        let quietTone = stereoSine(frequencyHz: 997.0, rmsDBFS: -25.81, sampleRate: rate, seconds: 10.0)
        _ = detector.process(left: loudTone, right: loudTone, sampleRate: rate)
        let snap = detector.process(left: quietTone, right: quietTone, sampleRate: rate)

        // Strict gating excludes the -22.8 LUFS half -> Integrated stays near -10.0 LUFS (NOT ~-12.8 LUFS!)
        XCTAssertEqual(snap.integratedLUFS, -10.0, accuracy: 0.35)
    }

    /// Astra Round 2 Blocker 3 regression: exact block-level gating separates observations inside the
    /// same 0.01 LU boundary bin for BOTH ITU-R BS.1770-4 Integrated (-10 LU) and EBU Tech 3342 LRA (-20 LU).
    func testExactBlockGatingSeparatesMixedBoundaryBinForIntegratedAndLRA() {
        func linearEnergy(lufs: Double) -> Double {
            pow(10.0, (lufs - BroadcastLoudnessDetector.lufsOffset) / 10.0)
        }

        // 1. Integrated: 4 observations (-10, -10, -22.789, -22.784 LUFS) -> gammaR ≈ -22.78748 LUFS.
        // -22.789 is strictly below gammaR (excluded) while -22.784 is above (included) -> exact I = -11.648 LUFS.
        var integratedGate = BroadcastLoudnessDetector.ExactLoudnessGateBuffer()
        for lufs in [-10.0, -10.0, -22.789, -22.784] {
            integratedGate.record(energy: linearEnergy(lufs: lufs))
        }
        XCTAssertEqual(integratedGate.integratedLUFS(), -11.648, accuracy: 0.005)

        // 2. LRA: 10 blocks at -10.0, 1 at -30.788 (< gammaR_LRA ≈ -30.78458), 1 at -30.781 (>= gammaR_LRA).
        // Both sit inside [-30.79, -30.78) whose bin mean (-30.78450) exceeds gammaR_LRA, so a 0.01 LU histogram
        // would retain both and report ~20.79 LU. Exact gating retains 11 blocks -> rank10 = 1 (-10.0) -> LRA = 0.0 LU.
        var lraGate = BroadcastLoudnessDetector.ExactLoudnessGateBuffer()
        for _ in 0..<10 {
            lraGate.record(energy: linearEnergy(lufs: -10.0))
        }
        lraGate.record(energy: linearEnergy(lufs: -30.788))
        lraGate.record(energy: linearEnergy(lufs: -30.781))
        XCTAssertEqual(lraGate.loudnessRangeLU(), 0.0, accuracy: 0.01)
    }

    /// EBU Tech 3342 rounds to the nearest rank. The lower one counted a single quiet passage in a short song.
    func testLoudnessRangeTakesTheNearestRank() {
        var gate = BroadcastLoudnessDetector.ExactLoudnessGateBuffer()
        for lufs in [-20.0, -14.0, -13.0, -12.0, -11.0, -10.5, -10.2, -10.0] {
            gate.record(energy: pow(10.0, (lufs - BroadcastLoudnessDetector.lufsOffset) / 10.0))
        }
        XCTAssertEqual(gate.loudnessRangeLU(), 4.0, accuracy: 0.01)
    }

    /// Astra H2 regression: CrossfeedFrequencyCurve must match measured CrossfeedDSP sine-wave output within 0.15 dB.
    func testCrossfeedFrequencyCurveMatchesMeasuredCrossfeedDSPOutput() {
        let rate = 48_000.0
        let preset = CrossfeedPreset.default // 700 Hz, 4.5 dB
        let testFreqs: [Double] = [60.0, 700.0, 5_000.0]
        let curve = CrossfeedFrequencyCurve.compute(preset: preset, pointCount: 256, sampleRate: rate)

        for freq in testFreqs {
            let dsp = CrossfeedDSP(preset: preset, sampleRate: rate)
            // Warm up filter settling
            let totalFrames = Int(rate * 0.35)
            var left = [Float](repeating: 0, count: totalFrames)
            var right = [Float](repeating: 0, count: totalFrames)
            for i in 0..<totalFrames {
                left[i] = Float(0.5 * sin(2.0 * Double.pi * freq * Double(i) / rate))
                right[i] = 0.0
            }
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    dsp.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: totalFrames)
                }
            }
            // Measure steady-state tail RMS (last 0.15s)
            let start = Int(rate * 0.20)
            let count = totalFrames - start
            var sumL = 0.0, sumR = 0.0
            for i in start..<totalFrames {
                sumL += Double(left[i]) * Double(left[i])
                sumR += Double(right[i]) * Double(right[i])
            }
            let inputRMS = 0.5 / sqrt(2.0)
            let measuredDirectDB = 20.0 * log10(sqrt(sumL / Double(count)) / inputRMS)
            let measuredCrossDB = 20.0 * log10(sqrt(sumR / Double(count)) / inputRMS)

            let predicted = curve.min(by: { abs($0.frequencyHz - freq) < abs($1.frequencyHz - freq) })!
            XCTAssertEqual(predicted.ipsilateralDB, measuredDirectDB, accuracy: 0.15, "Direct curve mismatch at \(freq) Hz")
            XCTAssertEqual(predicted.contralateralDB, measuredCrossDB, accuracy: 0.20, "Crossfeed curve mismatch at \(freq) Hz")
        }
    }
}

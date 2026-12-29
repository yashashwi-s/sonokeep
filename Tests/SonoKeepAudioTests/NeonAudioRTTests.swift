import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class NeonAudioRTTests: XCTestCase {
    private static let sampleRate: Double = 48_000.0

    /// The sharpest second-order corner in a waveform; a smooth 200 Hz sine stays well below 0.001,
    /// while a click/discontinuity registers at the height of the step.
    private func sharpestCorner(_ samples: [Float], from start: Int = 2) -> Float {
        var sharpest: Float = 0
        guard samples.count > max(2, start) else { return 0 }
        for i in max(2, start)..<samples.count {
            let corner = samples[i] - 2 * samples[i - 1] + samples[i - 2]
            sharpest = max(sharpest, abs(corner))
        }
        return sharpest
    }

    func testResetClearsImpulseHistoryImmediatelyOnNextProcessStereo() throws {
        let engine = ConvolutionEngine(sampleRate: Self.sampleRate)
        var impulse = [Float](repeating: 0, count: 4096)
        impulse[0] = 0.5
        impulse[1024] = 0.4
        impulse[2048] = 0.3
        impulse[3072] = 0.2

        var settings = ConvolutionSettings(
            isEnabled: true,
            impulseFilePath: "memory://reverb.wav",
            wetDryMix: 1.0,
            gainDb: 0.0,
            autoNormalizeGain: false
        )
        engine.updateSettings(settings)
        _ = try engine.loadRawImpulse(left: impulse, sampleRate: Self.sampleRate)
        XCTAssertTrue(engine.isAudioThreadEngaged)

        // Defer reset while engaged; the first processStereo call must apply it immediately with engagement = 1.
        engine.reset()

        // Populate convolution history and tail with a loud unit impulse.
        let block = ConvolutionEngine.blockSize
        var left = [Float](repeating: 0, count: block * 2)
        var right = [Float](repeating: 0, count: block * 2)
        left[0] = 1.0
        right[0] = 1.0
        engine.processStereo(left: &left, right: &right, frameCount: left.count)
        XCTAssertEqual(left[block], 0.5, accuracy: 1e-4, "Initial engaged impulse peak should match IR[0] without fade-in")

        // Request reset while actively engaged (simulates live seek while RT audio thread runs).
        engine.reset()
        XCTAssertTrue(engine.isAudioThreadEngaged)

        // Feed silence; every sample must be 0.0 — zero lingering reverb tail from the pre-reset impulse.
        var silentL = [Float](repeating: 0, count: block * 8)
        var silentR = [Float](repeating: 0, count: block * 8)
        engine.processStereo(left: &silentL, right: &silentR, frameCount: silentL.count)
        let residualPeak = silentL.reduce(0 as Float) { max($0, abs($1)) }
        XCTAssertEqual(residualPeak, 0.0, accuracy: 1e-7, "Deferred reset must clear all convolution history before sample 0")

        // Verify engaged state is preserved after deferred reset (full wet impulse, no fade-in ramp from 0).
        var probeL = [Float](repeating: 0, count: block * 3)
        var probeR = [Float](repeating: 0, count: block * 3)
        probeL[0] = 1.0
        probeR[0] = 1.0
        engine.processStereo(left: &probeL, right: &probeR, frameCount: probeL.count)
        XCTAssertEqual(probeL[block], 0.5, accuracy: 1e-4, "Engaged state must be preserved after deferred reset")
        XCTAssertEqual(probeR[block], 0.5, accuracy: 1e-4)

        // Ensure cached settings update cleanly when disabled.
        settings.isEnabled = false
        engine.updateSettings(settings)
    }

    /// A file chosen while music plays waits for the old one to fade out. A song or place that starts first has nothing to
    /// fade out, so it begins with the new file at once, although the audio thread does the change now.
    func testAFileChosenWhileMusicPlaysIsInUseFromTheFirstSampleAfterAJump() throws {
        let engine = ConvolutionEngine(sampleRate: Self.sampleRate)
        engine.updateSettings(ConvolutionSettings(
            isEnabled: true, impulseFilePath: "memory://first.wav", wetDryMix: 1, gainDb: 0, autoNormalizeGain: false
        ))
        try engine.loadRawImpulse(left: [0.9], sampleRate: Self.sampleRate)
        let block = ConvolutionEngine.blockSize
        var left = [Float](repeating: 0.5, count: block * 4)
        var right = left
        engine.processStereo(left: &left, right: &right, frameCount: left.count)

        try engine.loadRawImpulse(left: [0.25], sampleRate: Self.sampleRate)
        engine.reset() // the player does this at every start and jump
        left = [Float](repeating: 0.5, count: block * 4)
        right = left
        engine.processStereo(left: &left, right: &right, frameCount: left.count)
        XCTAssertTrue(left.prefix(block).allSatisfy { abs($0) < 1e-6 }, "nothing of the old sound is left")
        XCTAssertTrue(left.dropFirst(block).allSatisfy { abs($0 - 0.125) < 1e-5 }, "\(left[block])")
        XCTAssertEqual(left, right)
    }

    func testConcurrentResetDuringProcessStereoNeverDropsBlocksOrEmitsDryBurst() throws {
        let engine = ConvolutionEngine(sampleRate: Self.sampleRate)
        // Use a multi-partition IR (65,536 frames = 128 partitions) so synchronous reset under lock would be slow.
        // Impulse[0] = -0.5 turns constant +0.8 input into -0.4 (or 0.0 right after reset).
        // Any lock contention causing processStereo's trylock to fail leaves untouched dry +0.8 in the output buffer.
        var impulse = [Float](repeating: 0, count: 65_536)
        impulse[0] = -0.5

        let settings = ConvolutionSettings(
            isEnabled: true,
            impulseFilePath: "memory://long-invert.wav",
            wetDryMix: 1.0,
            gainDb: 0.0,
            autoNormalizeGain: false
        )
        engine.updateSettings(settings)
        _ = try engine.loadRawImpulse(left: impulse, sampleRate: Self.sampleRate)
        engine.reset()

        let block = ConvolutionEngine.blockSize
        var primeL = [Float](repeating: 0.8, count: block * 2)
        var primeR = [Float](repeating: 0.8, count: block * 2)
        engine.processStereo(left: &primeL, right: &primeR, frameCount: primeL.count)
        XCTAssertEqual(primeL.last ?? 0, -0.4, accuracy: 1e-4)

        let stopResetter = CompatAtomicBool(false)
        let resetCount = CompatAtomicUInt64(0)
        let resetDone = expectation(description: "concurrent reset thread finishes")

        DispatchQueue.global(qos: .userInitiated).async {
            var count: UInt64 = 0
            while !stopResetter.load(ordering: .acquiring) {
                engine.reset()
                count &+= 1
                resetCount.store(count, ordering: .releasing)
            }
            resetDone.fulfill()
        }

        var maxObservedPositiveSample: Float = -Float.greatestFiniteMagnitude
        var left = [Float](repeating: 0.8, count: 256)
        var right = [Float](repeating: 0.8, count: 256)

        for _ in 0..<200 {
            for i in 0..<left.count {
                left[i] = 0.8
                right[i] = 0.8
            }
            engine.processStereo(left: &left, right: &right, frameCount: left.count)
            for i in 0..<left.count {
                if left[i] > maxObservedPositiveSample { maxObservedPositiveSample = left[i] }
                if right[i] > maxObservedPositiveSample { maxObservedPositiveSample = right[i] }
            }
        }

        stopResetter.store(true, ordering: .releasing)
        wait(for: [resetDone], timeout: 10.0)

        XCTAssertGreaterThan(resetCount.load(ordering: .acquiring), 0, "Reset thread should have issued concurrent resets")
        XCTAssertLessThanOrEqual(
            maxObservedPositiveSample,
            1e-4,
            "Concurrent reset() must never contend with processStereo() or emit a dry +0.8 burst (observed \(maxObservedPositiveSample))"
        )
    }

    func testFadeOutToDisabledAndReenableIsClickFreeAndProducesExactImpulseResponse() throws {
        let engine = ConvolutionEngine(sampleRate: Self.sampleRate)
        let impulse: [Float] = [0.5, 0.25]

        var settings = ConvolutionSettings(
            isEnabled: true,
            impulseFilePath: "memory://two-tap.wav",
            wetDryMix: 1.0,
            gainDb: -6.0,
            autoNormalizeGain: false
        )
        engine.updateSettings(settings)
        _ = try engine.loadRawImpulse(left: impulse, sampleRate: Self.sampleRate)
        engine.reset()

        let chunk = 64
        var output: [Float] = []
        output.reserveCapacity(120 * chunk)

        for blockIndex in 0..<120 {
            if blockIndex == 30 {
                settings.isEnabled = false
                engine.updateSettings(settings)
            } else if blockIndex == 60 {
                XCTAssertFalse(engine.isAudioThreadEngaged, "Convolution should finish fading out cleanly before re-enable")
                settings.isEnabled = true
                engine.updateSettings(settings)
            }

            var left = [Float](repeating: 0, count: chunk)
            for i in 0..<chunk {
                let phase = 200.0 * Double(blockIndex * chunk + i) / Self.sampleRate
                left[i] = Float(0.25 * sin(2.0 * Double.pi * phase))
            }
            var right = left
            engine.processStereo(left: &left, right: &right, frameCount: chunk)
            output.append(contentsOf: left)
        }

        // Skip initial startup transient before block 16; verify fade-out (block 30) and re-enable (block 60) are click-free.
        XCTAssertLessThan(
            sharpestCorner(output, from: 16 * chunk),
            0.005,
            "Disabling (triggering RT resetState) and re-enabling room correction must remain click-free"
        )
        XCTAssertTrue(engine.isAudioThreadEngaged)

        // Verify exact impulse response using precomputed gainDb (-6 dB) and wetDryMix (1.0).
        engine.reset()
        let delay = ConvolutionEngine.blockSize
        let expectedGain = powf(10.0, -6.0 / 20.0)
        var impL = [Float](repeating: 0, count: delay * 2)
        var impR = [Float](repeating: 0, count: delay * 2)
        impL[0] = 1.0
        impR[0] = 1.0
        engine.processStereo(left: &impL, right: &impR, frameCount: impL.count)
        XCTAssertEqual(impL[delay], 0.5 * expectedGain, accuracy: 1e-4)
        XCTAssertEqual(impL[delay + 1], 0.25 * expectedGain, accuracy: 1e-4)
        XCTAssertEqual(impR[delay], 0.5 * expectedGain, accuracy: 1e-4)
        XCTAssertEqual(impR[delay + 1], 0.25 * expectedGain, accuracy: 1e-4)

        // Verify precomputed wetDryMix (0.5) + gainDb (0 dB) updates take effect cleanly.
        settings.wetDryMix = 0.5
        settings.gainDb = 0.0
        engine.updateSettings(settings)
        engine.reset()
        var mixL = [Float](repeating: 0, count: delay * 2)
        var mixR = [Float](repeating: 0, count: delay * 2)
        mixL[0] = 1.0
        mixR[0] = 1.0
        engine.processStereo(left: &mixL, right: &mixR, frameCount: mixL.count)
        // At `delay`, dry signal (delayed by blockSize) is 0.5 * 1.0 and wet signal is 0.5 * 0.5 = 0.25 -> 0.75.
        XCTAssertEqual(mixL[delay], 0.75, accuracy: 1e-4)
        XCTAssertEqual(mixL[delay + 1], 0.125, accuracy: 1e-4)
    }
}

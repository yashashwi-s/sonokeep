import Accelerate
import AVFoundation
import CryptoKit
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class WaveMAudioDSPTests: XCTestCase {

    // MARK: - Helpers

    private func makeSine(frequencyHz: Double, amplitude: Float, sampleRate: Double, frameCount: Int, phaseOffset: Double = 0.0) -> [Float] {
        let step = 2.0 * Double.pi * frequencyHz / sampleRate
        return (0..<frameCount).map { i in
            amplitude * Float(sin(step * Double(i) + phaseOffset))
        }
    }

    /// Independent direct complex DFT oracle for a single bin `k` using periodic Hann windowing.
    private func directDFTMagnitudeDB(samples: [Float], bin k: Int) -> Double {
        let n = samples.count
        var sumW = 0.0
        var re = 0.0
        var im = 0.0
        let twoPiOverN = 2.0 * Double.pi / Double(n)
        for i in 0..<n {
            let w = 0.5 - 0.5 * cos(twoPiOverN * Double(i))
            sumW += w
            let x = Double(samples[i]) * w
            let angle = twoPiOverN * Double(k) * Double(i)
            re += x * cos(angle)
            im -= x * sin(angle)
        }
        let factor = (k == 0 || k == n / 2) ? 1.0 : 2.0
        let amp = factor * hypot(re, im) / sumW
        return 20.0 * log10(max(1e-6, amp))
    }

    /// Measures dominant sinusoidal frequency (Hz) from a steady-state buffer using Hann-windowed FFT
    /// plus quadratic log-magnitude peak interpolation (sub-0.05 Hz accuracy at 48 kHz / 16384 pt).
    private func estimateSteadyToneFrequencyHz(_ samples: [Float], sampleRate: Double) -> Double {
        let n = 16_384
        guard samples.count >= n else { return 0.0 }
        let slice = Array(samples.suffix(n))
        let log2n = vDSP_Length(n.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 0.0 }
        defer { vDSP_destroy_fftsetup(setup) }

        var real = [Float](repeating: 0, count: n)
        var imag = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let w = Float(0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(n)))
            real[i] = slice[i] * w
        }
        real.withUnsafeMutableBufferPointer { rBuf in
            imag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }

        let half = n / 2
        var bestBin = 1
        var bestMag = -Double.infinity
        for k in 2..<(half - 1) {
            let m = hypot(Double(real[k]), Double(imag[k]))
            if m > bestMag {
                bestMag = m
                bestBin = k
            }
        }

        let yL = log(max(1e-12, hypot(Double(real[bestBin - 1]), Double(imag[bestBin - 1]))))
        let y0 = log(max(1e-12, hypot(Double(real[bestBin]), Double(imag[bestBin]))))
        let yR = log(max(1e-12, hypot(Double(real[bestBin + 1]), Double(imag[bestBin + 1]))))
        let denom = yL - 2.0 * y0 + yR
        let delta = abs(denom) > 1e-12 ? max(-0.5, min(0.5, 0.5 * (yL - yR) / denom)) : 0.0
        return (Double(bestBin) + delta) * sampleRate / Double(n)
    }

    private func renderAudioRenderStateBlock(
        _ renderState: AudioRenderState,
        frameCount: Int
    ) -> (left: [Float], right: [Float]) {
        var outL = [Float](repeating: 0, count: frameCount)
        var outR = [Float](repeating: 0, count: frameCount)
        outL.withUnsafeMutableBytes { lBytes in
            outR.withUnsafeMutableBytes { rBytes in
                let abl = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(abl.unsafeMutablePointer) }
                abl[0] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frameCount * MemoryLayout<Float>.size),
                    mData: lBytes.baseAddress
                )
                abl[1] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frameCount * MemoryLayout<Float>.size),
                    mData: rBytes.baseAddress
                )
                renderState.render(into: abl.unsafeMutablePointer, frameCount: frameCount)
            }
        }
        return (outL, outR)
    }

    // MARK: - 1. ProbeSlabs SPSC Wraparound, Consumer Stall Recovery & Zero Stale Data

    func testProbeSlabsWraparoundStallGapCountingRecoveryAndReset() {
        let slabs = ProbeSlabs()
        let fs = 48_000.0
        let chunkFrames = ProbeSlabs.frames // 512

        // 1) Disabled probe writes zero slots
        let silent = [Float](repeating: 0.25, count: chunkFrames)
        silent.withUnsafeBufferPointer { ptr in
            slabs.push(ptr.baseAddress!, ptr.baseAddress!, count: chunkFrames, sampleRate: fs,
                       generation: 1, mediaStart: 0.0, rate: 1.0, reliable: true)
        }
        var drainedWhileDisabled = 0
        slabs.drain { _, _ in drainedWhileDisabled += 1 }
        XCTAssertEqual(drainedWhileDisabled, 0)

        // 2) Enable epoch 1 and push > capacity (320 chunks) with interleaved draining -> wraparound with 0 drops
        slabs.enable(epoch: 1)
        var expectedNextFrame: UInt64 = 0
        var totalDrainedSlots = 0
        for batch in 0..<40 {
            for sub in 0..<8 {
                let slotOrdinal = batch * 8 + sub
                let tag = Float(slotOrdinal) * 0.001
                let l = [Float](repeating: tag, count: chunkFrames)
                let r = [Float](repeating: -tag, count: chunkFrames)
                l.withUnsafeBufferPointer { lPtr in
                    r.withUnsafeBufferPointer { rPtr in
                        slabs.push(lPtr.baseAddress!, rPtr.baseAddress!, count: chunkFrames, sampleRate: fs,
                                   generation: 1, mediaStart: Double(slotOrdinal * chunkFrames) / fs,
                                   rate: 1.0, reliable: true)
                    }
                }
            }
            slabs.drain { header, pcm in
                XCTAssertEqual(header.epoch, 1)
                XCTAssertEqual(header.count, chunkFrames)
                XCTAssertEqual(header.start, expectedNextFrame)
                XCTAssertEqual(header.dropped, 0)
                let expectedTag = Float(totalDrainedSlots) * 0.001
                XCTAssertEqual(pcm[0], expectedTag, accuracy: 1e-6)
                XCTAssertEqual(pcm[ProbeSlabs.frames], -expectedTag, accuracy: 1e-6)
                expectedNextFrame &+= UInt64(header.count)
                totalDrainedSlots += 1
            }
        }
        XCTAssertEqual(totalDrainedSlots, 320)
        XCTAssertEqual(slabs.droppedGapCount, 0)

        // 3) Deliberate consumer stall: push 300 slots without draining (> 256 capacity -> 44 drops)
        let preStallOutputFrame = expectedNextFrame
        for idx in 0..<300 {
            let val = Float(idx + 1)
            let buf = [Float](repeating: val, count: chunkFrames)
            buf.withUnsafeBufferPointer { ptr in
                slabs.push(ptr.baseAddress!, ptr.baseAddress!, count: chunkFrames, sampleRate: fs,
                           generation: 1, mediaStart: Double(idx * chunkFrames) / fs,
                           rate: 1.0, reliable: true)
            }
        }
        XCTAssertEqual(slabs.droppedGapCount, 44)

        // Unread 256 slots must NEVER have been overwritten by the 44 dropped newer chunks
        var stalledDrained = 0
        slabs.drain { header, pcm in
            XCTAssertEqual(header.start, preStallOutputFrame &+ UInt64(stalledDrained * chunkFrames))
            XCTAssertEqual(pcm[0], Float(stalledDrained + 1), accuracy: 1e-6)
            stalledDrained += 1
        }
        XCTAssertEqual(stalledDrained, ProbeSlabs.capacity)

        // Recovery after stall: next push jumps cleanly past the 44 dropped chunks and carries dropped == 44
        let recoveryBuf = [Float](repeating: 0.77, count: chunkFrames)
        recoveryBuf.withUnsafeBufferPointer { ptr in
            slabs.push(ptr.baseAddress!, ptr.baseAddress!, count: chunkFrames, sampleRate: fs,
                       generation: 1, mediaStart: Double(300 * chunkFrames) / fs,
                       rate: 1.0, reliable: true)
        }
        var recoveredHeader: ProbeSlabs.Header?
        slabs.drain { h, pcm in
            recoveredHeader = h
            XCTAssertEqual(pcm[0], 0.77, accuracy: 1e-6)
        }
        XCTAssertEqual(recoveredHeader?.start, preStallOutputFrame &+ UInt64(300 * chunkFrames))
        XCTAssertEqual(recoveredHeader?.dropped, 44)

        // 4) DoP payload is never touched or published
        let dopBuf = [Float](repeating: 0.5, count: chunkFrames)
        dopBuf.withUnsafeBufferPointer { ptr in
            slabs.push(ptr.baseAddress!, ptr.baseAddress!, count: chunkFrames, sampleRate: fs,
                       generation: 1, mediaStart: 0.0, rate: 1.0, reliable: true, isDoP: true)
        }
        var dopCount = 0
        slabs.drain { _, _ in dopCount += 1 }
        XCTAssertEqual(dopCount, 0)

        // 5) Zero stale data after quiescent reset
        recoveryBuf.withUnsafeBufferPointer { ptr in
            slabs.push(ptr.baseAddress!, ptr.baseAddress!, count: chunkFrames, sampleRate: fs,
                       generation: 1, mediaStart: 0.0, rate: 1.0, reliable: true)
        }
        slabs.resetQuiescent()
        XCTAssertEqual(slabs.droppedGapCount, 0)
        XCTAssertFalse(slabs.enabled)
        var staleAfterReset = 0
        slabs.drain { _, _ in staleAfterReset += 1 }
        XCTAssertEqual(staleAfterReset, 0)
    }

    func testProbeSlabsDifferenceDryTapAndLegacyTelemetryIsolation() {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 16_384)
        let eq = EqualizerDSP(sampleRate: 48_000)
        let cf = CrossfeedDSP(preset: .default, sampleRate: 48_000)
        let rg = ReplayGainProcessor(sampleRate: 48_000)
        let renderState = AudioRenderState(ringBuffer: ring, equalizer: eq, crossfeed: cf, replayGainProcessor: rg)
        let track = Track(filePath: "/music/bench.flac", format: .flac, sampleRate: 48_000, durationSeconds: 10.0)

        renderState.resetForNewStream(
            track: track,
            startSeconds: 0.0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0.0,
            startRingFrame: 0,
            generation: 1,
            mediaSpeedRate: 1.0
        )
        renderState.setVolume(1.0, muted: false)

        // Enable probe + Difference dry tap AND legacy telemetry tap concurrently
        renderState.probeSlabs.enable(epoch: 1)
        renderState.probeSlabs.armDifference(true)
        renderState.telemetryTap.registerObserver()
        defer { renderState.telemetryTap.unregisterObserver() }

        let n = 512
        let inL = makeSine(frequencyHz: 1_000.0, amplitude: 0.5, sampleRate: 48_000, frameCount: n)
        let inR = [Float](repeating: 0.0, count: n)
        var lastRendered = (left: [Float](), right: [Float]())
        for _ in 0..<8 {
            inL.withUnsafeBufferPointer { lPtr in
                inR.withUnsafeBufferPointer { rPtr in
                    _ = ring.write(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: n)
                }
            }
            lastRendered = renderAudioRenderStateBlock(renderState, frameCount: n)
        }

        // Verify ProbeSlabs received BOTH post-DSP wet AND pre-crossfeed dry (exact match to inL/inR)
        var capturedSlots = 0
        renderState.probeSlabs.drain { header, pcm in
            capturedSlots += 1
            XCTAssertTrue(header.hasDry)
            XCTAssertTrue(header.reliable)
            XCTAssertEqual(header.count, n)
            if capturedSlots == 8 {
                for i in 0..<n {
                    XCTAssertEqual(pcm[i], lastRendered.left[i], accuracy: 1e-6)
                    XCTAssertEqual(pcm[ProbeSlabs.frames + i], lastRendered.right[i], accuracy: 1e-6)
                    XCTAssertEqual(pcm[ProbeSlabs.frames * 2 + i], inL[i], accuracy: 1e-5)
                    XCTAssertEqual(pcm[ProbeSlabs.frames * 3 + i], inR[i], accuracy: 1e-5)
                }
            }
        }
        XCTAssertEqual(capturedSlots, 8)

        // Verify legacy telemetryTap still holds its own unread signal (never drained by ProbeSlabs!)
        // Note: first poll smooths from silence (-96 dBFS) with attack alpha, so -21.2 dBFS proves
        // the full live signal arrived untouched by ProbeSlabs.
        let telFrame = renderState.telemetryTap.pollFrame(isPlaying: true)
        XCTAssertTrue(telFrame.isAvailable)
        XCTAssertGreaterThan(telFrame.leftPeakHolddBFS, -25.0)
        XCTAssertGreaterThan(telFrame.leftRMSdBFS, -25.0)
    }

    // MARK: - 2. RidgeFFT Normalization & Direct DFT Cross-Check

    func testRidgeFFTOnBinSineDCNyquistAndDirectDFTOracle() {
        let fs = 48_000.0
        let fft = RidgeFFT(sampleRate: fs, longMode: false)
        XCTAssertEqual(fft.size, 4_096)
        XCTAssertEqual(fft.hop, 1_024)
        XCTAssertEqual(fft.binSpacingHz, fs / 4_096.0, accuracy: 1e-9)

        // 1) On-bin -6.0206 dBFS sine (amplitude = 0.5) at k = 128
        let binK = 128
        let freqHz = Double(binK) * fs / Double(fft.size)
        let sine = makeSine(frequencyHz: freqHz, amplitude: 0.5, sampleRate: fs, frameCount: fft.size)
        let bins = fft.magnitudesDB(sine)
        XCTAssertEqual(bins.count, fft.size / 2 + 1)
        XCTAssertEqual(Double(bins[binK]), -6.0206, accuracy: 0.1)

        // 2) DC factor-1 normalization (constant +0.5 -> -6.0206 dBFS, NOT 0 dBFS)
        let dc = [Float](repeating: 0.5, count: fft.size)
        let dcBins = fft.magnitudesDB(dc)
        XCTAssertEqual(Double(dcBins[0]), -6.0206, accuracy: 0.1)

        // 3) Nyquist factor-1 normalization (alternating +0.5/-0.5 -> -6.0206 dBFS, NOT 0 dBFS)
        let nyquist = (0..<fft.size).map { ($0 % 2 == 0) ? Float(0.5) : Float(-0.5) }
        let nyqBins = fft.magnitudesDB(nyquist)
        XCTAssertEqual(Double(nyqBins[fft.size / 2]), -6.0206, accuracy: 0.1)

        // 4) Independent direct DFT cross-check at N = 1024 on composite signal (DC + 2 tones + Nyquist)
        let smallFFT = RidgeFFT(sampleRate: 8_000.0, longMode: false)
        XCTAssertEqual(smallFFT.size, 1_024)
        let n = smallFFT.size
        let composite: [Float] = (0..<n).map { i in
            let t = 2.0 * Double.pi * Double(i) / Double(n)
            let val = 0.15 + 0.35 * sin(7.0 * t + 0.3) + 0.25 * cos(93.0 * t - 0.7) + 0.10 * (i % 2 == 0 ? 1.0 : -1.0)
            return Float(val)
        }
        let fastBins = smallFFT.magnitudesDB(composite)
        for checkBin in [0, 1, 7, 37, 93, 256, n / 2] {
            let oracleDB = directDFTMagnitudeDB(samples: composite, bin: checkBin)
            XCTAssertEqual(Double(fastBins[checkBin]), oracleDB, accuracy: 0.02,
                           "Mismatch against direct DFT at bin \(checkBin)")
        }

        // 5) Parity with BenchGeometry.recommendedFFTSize across all standard rates
        for rate in [32_000.0, 44_100.0, 48_000.0, 88_200.0, 96_000.0, 176_400.0, 192_000.0] {
            for longMode in [false, true] {
                XCTAssertEqual(
                    RidgeFFT.size(sampleRate: rate, longMode: longMode),
                    BenchGeometry.recommendedFFTSize(sampleRate: rate, longMode: longMode)
                )
            }
        }
    }

    // MARK: - 3. ScopeTrigger & TriggerDetector

    func testTriggerDetectorInterpolationFlatPairRejectionAndHoldoff() {
        // Exact interpolated rising crossing at x = 2.5
        let risingRamp: [Float] = [-0.5, -0.25, -0.1, 0.1, 0.25, 0.5]
        let rx = risingRamp.withUnsafeBufferPointer {
            TriggerDetector.crossing($0, level: 0.0, hysteresis: 0.005, rising: true, holdoff: 0)
        }
        XCTAssertNotNil(rx)
        XCTAssertEqual(rx ?? -1, 2.5, accuracy: 1e-6)

        // Flat pair at level must be rejected
        let flat = [Float](repeating: 0.0, count: 64)
        let fx = flat.withUnsafeBufferPointer {
            TriggerDetector.crossing($0, level: 0.0, hysteresis: 0.005, rising: true, holdoff: 0)
        }
        XCTAssertNil(fx)

        // Sub-hysteresis chatter below ±0.005 must never trigger
        let chatter: [Float] = (0..<128).map { ($0 % 2 == 0) ? -0.002 : 0.002 }
        let cx = chatter.withUnsafeBufferPointer {
            TriggerDetector.crossing($0, level: 0.0, hysteresis: 0.005, rising: true, holdoff: 0)
        }
        XCTAssertNil(cx)

        // Holdoff suppresses earlier crossings
        let sine = makeSine(frequencyHz: 1_000.0, amplitude: 0.5, sampleRate: 48_000.0, frameCount: 400)
        let hx = sine.withUnsafeBufferPointer {
            TriggerDetector.crossing($0, level: 0.0, hysteresis: 0.005, rising: true, holdoff: 100)
        }
        XCTAssertNotNil(hx)
        XCTAssertGreaterThanOrEqual(hx ?? 0.0, 100.0)
    }

    func testScopeTriggerRepeatJitterAndThreeConfirmationLock() throws {
        let fs = 48_000.0
        let totalFrames = 24_000
        let sine = makeSine(frequencyHz: 440.0, amplitude: 0.5, sampleRate: fs, frameCount: totalFrames)
        let settings = BenchSettings(
            source: .mid,
            triggerMode: .normal,
            triggerLevel: 0.0,
            triggerRising: true,
            triggerHoldoffSamples: 0,
            msPerDiv: 1.0,
            fsPerDiv: 0.25
        )
        let width = 480
        let windowLen = width + Int(fs * 0.04) // 2400 samples
        var trigger = ScopeTrigger()

        // 4 successive overlapping windows advancing by 1600 samples (~33 ms)
        // Call 0 initializes template (`previous`); calls 1, 2, 3 are confirmations 1, 2, 3 -> LOCK on call 3!
        for step in 0..<5 {
            let origin = step * 1_600
            let slice = Array(sine[origin..<(origin + windowLen)])
            let offset = trigger.start(in: slice, origin: UInt64(origin), width: width, sampleRate: fs, settings: settings)
            XCTAssertNotNil(offset)
            if step < 3 {
                XCTAssertFalse(trigger.locked, "Should not lock before 3 confirmations (step \(step))")
            } else {
                XCTAssertTrue(trigger.locked, "Should lock after 3 confirmations (step \(step))")
                let jitter = try XCTUnwrap(trigger.jitter)
                XCTAssertLessThan(jitter, 0.25, "Repeat jitter must be < 0.25 sample on steady periodic sine")
            }
        }
    }

    // MARK: - 4. CrossfeedDifference, Impulse Delay, Bode Parity & PrivateExcerpt

    func testCrossfeedDifference48kHz12SampleDelayBodeParityAndDryPlusDeltaEqualsWet() throws {
        let fs = 48_000.0

        // 1) Exact 12-sample impulse arrival at 48 kHz
        let resp = CrossfeedDifference.response(preset: .default, sampleRate: fs, frequencyHz: 700.0)
        XCTAssertEqual(resp.delaySamples, 12)
        XCTAssertEqual(resp.delaySeconds, 12.0 / fs, accuracy: 1e-12)
        XCTAssertNotNil(resp.relativePhaseRadians)

        let imp = CrossfeedDifference.impulse(preset: .default, sampleRate: fs, frameCount: 256)
        for i in 0..<12 {
            XCTAssertEqual(imp.crossed[i], 0.0, "Contralateral impulse must be strictly zero before sample 12 (i=\(i))")
        }
        XCTAssertGreaterThan(abs(imp.crossed[12]), 1e-4, "Contralateral impulse must arrive at sample 12")

        // Off preset returns identity/zero and nil phase
        let offResp = CrossfeedDifference.response(preset: .off, sampleRate: fs, frequencyHz: 1_000.0)
        XCTAssertEqual(offResp.directReal, 1.0)
        XCTAssertEqual(offResp.crossMagnitude, 0.0)
        XCTAssertEqual(offResp.delaySamples, 0)
        XCTAssertNil(offResp.relativePhaseRadians)

        // 2) Magnitude parity with CrossfeedFrequencyCurve.compute across all active presets
        for preset in [CrossfeedPreset.default, .cmoy, .jmeier] {
            let curve = CrossfeedFrequencyCurve.compute(preset: preset, pointCount: 32, sampleRate: fs)
            for point in curve {
                let r = CrossfeedDifference.response(preset: preset, sampleRate: fs, frequencyHz: point.frequencyHz)
                XCTAssertEqual(r.directDB, point.ipsilateralDB, accuracy: 1e-6,
                               "Direct magnitude mismatch for \(preset) at \(point.frequencyHz) Hz")
                XCTAssertEqual(r.crossDB, point.contralateralDB, accuracy: 1e-6,
                               "Crossed magnitude mismatch for \(preset) at \(point.frequencyHz) Hz")
            }
        }

        // 3) PrivateExcerpt: Dry + Delta == Wet within 1e-5 FS before common gain, plus silence guard
        let preRoll = 2_400 // 50 ms at 48 kHz
        let excerptLen = 9_600 // 200 ms at 48 kHz
        let total = preRoll + excerptLen
        let left = makeSine(frequencyHz: 440.0, amplitude: 0.85, sampleRate: fs, frameCount: total)
        let right = makeSine(frequencyHz: 660.0, amplitude: 0.70, sampleRate: fs, frameCount: total, phaseOffset: 0.5)
        let excerpt = try PrivateExcerpt(left: left, right: right, sampleRate: fs, preset: .default, preRollFrames: preRoll)

        XCTAssertGreaterThan(excerpt.gain, 0.0)
        XCTAssertLessThanOrEqual(excerpt.gain, 1.0)
        let invGain = 1.0 / excerpt.gain
        let ramp = max(1, Int(fs * 0.005))
        for i in ramp..<(excerptLen - ramp) {
            let dryL = excerpt.dry.left[i] * invGain
            let deltaL = excerpt.delta.left[i] * invGain
            let wetL = excerpt.wet.left[i] * invGain
            XCTAssertEqual(dryL + deltaL, wetL, accuracy: 1e-5)

            let dryR = excerpt.dry.right[i] * invGain
            let deltaR = excerpt.delta.right[i] * invGain
            let wetR = excerpt.wet.right[i] * invGain
            XCTAssertEqual(dryR + deltaR, wetR, accuracy: 1e-5)
        }

        // Silence guard
        let zeros = [Float](repeating: 0.0, count: preRoll + 1_024)
        let silentExcerpt = try PrivateExcerpt(left: zeros, right: zeros, sampleRate: fs, preset: .default, preRollFrames: preRoll)
        XCTAssertEqual(silentExcerpt.gain, 1.0)
        XCTAssertTrue(silentExcerpt.delta.left.allSatisfy { $0 == 0.0 })
    }

    @MainActor
    func testPrivatePCMSourceBypassesNormalDSPChainAndProbeFeedback() throws {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 16_384)
        let eq = EqualizerDSP(sampleRate: 48_000)
        let cf = CrossfeedDSP(preset: .default, sampleRate: 48_000)
        let rg = ReplayGainProcessor(sampleRate: 48_000)
        let renderState = AudioRenderState(ringBuffer: ring, equalizer: eq, crossfeed: cf, replayGainProcessor: rg)
        renderState.setVolume(1.0, muted: false)
        renderState.probeSlabs.enable(epoch: 1)

        // Feed distinct normal ring buffer audio
        let normalBuf = [Float](repeating: 0.9, count: 512)
        normalBuf.withUnsafeBufferPointer { ptr in
            _ = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: 512)
        }

        // Queue a left-only private excerpt directly onto PrivatePCMSource
        let privL = [Float](repeating: 0.25, count: 512)
        let privR = [Float](repeating: 0.0, count: 512)
        try renderState.privatePCMSource.play(StereoExcerpt(left: privL, right: privR))

        let out = renderAudioRenderStateBlock(renderState, frameCount: 512)

        // Crossfeed was NOT applied (right stays exact 0.0!), normal ring was NOT drained, and probe received 0 slots!
        for i in 0..<512 {
            XCTAssertEqual(out.left[i], 0.25, accuracy: 1e-6)
            XCTAssertEqual(out.right[i], 0.0, accuracy: 1e-6)
        }
        XCTAssertEqual(ring.currentReadFrame, 0, "Normal transport ring must not advance during private replay")
        var probeFeedbackCount = 0
        renderState.probeSlabs.drain { _, _ in probeFeedbackCount += 1 }
        XCTAssertEqual(probeFeedbackCount, 0, "Private replay must never feed back into ProbeSlabs")
    }

    // MARK: - 5. PracticeRatePipeline, PracticeMarkers & SignalPathBuilder

    func testPracticeRatePipelineA440To432WithinTwoCentsAndOneCentNotSnappedToUnity() throws {
        let fs = 48_000.0
        let durationFrames = 96_000 // 2.0 seconds
        let sineL = makeSine(frequencyHz: 440.0, amplitude: 0.5, sampleRate: fs, frameCount: durationFrames)
        let sineR = makeSine(frequencyHz: 440.0, amplitude: 0.5, sampleRate: fs, frameCount: durationFrames, phaseOffset: 0.4)

        // 1) A440 -> 432 Hz at 1.0x rate in Lock mode
        let drive432 = PracticeDrive(
            mode: .lock,
            rate: 1.0,
            sourceReference: .assumeA440,
            targetReferenceHz: 432.0,
            fineTrimCents: 0.0
        )
        let pipeline = try PracticeRatePipeline(drive: drive432, sampleRate: fs)
        XCTAssertFalse(pipeline.ratios.isUnity)
        XCTAssertEqual(pipeline.ratios.appliedPitchCents, 1_200.0 * log2(432.0 / 440.0), accuracy: 1e-6)

        var outL: [Float] = []
        var outR: [Float] = []
        let chunk = 4_096
        var offset = 0
        while offset < durationFrames {
            let stop = min(durationFrames, offset + chunk)
            let isFinal = (stop == durationFrames)
            let res = pipeline.process(
                left: Array(sineL[offset..<stop]),
                right: Array(sineR[offset..<stop]),
                final: isFinal
            )
            outL.append(contentsOf: res.left)
            outR.append(contentsOf: res.right)
            offset = stop
        }

        XCTAssertEqual(outL.count, durationFrames)
        let settled = Array(outL.dropFirst(12_000)) // skip 250 ms settle window
        let measuredHz = estimateSteadyToneFrequencyHz(settled, sampleRate: fs)
        let centsError = abs(1_200.0 * log2(measuredHz / 432.0))
        XCTAssertLessThanOrEqual(centsError, 2.0, "A440->432 Hz pitch error (\(centsError)¢, measured \(measuredHz) Hz) exceeded ±2¢")

        // 2) Tape mode cents formula (+12% -> +196.2¢, -12% -> -221.3¢) and rendered pitch shift
        let tapeUp = try RehearsalMath.ratios(for: PracticeDrive(mode: .tape, rate: 1.12))
        XCTAssertEqual(tapeUp.appliedPitchCents, 1_200.0 * log2(1.12), accuracy: 1e-6)
        XCTAssertEqual(tapeUp.appliedPitchCents, 196.2, accuracy: 0.1)

        let tapeDown = try RehearsalMath.ratios(for: PracticeDrive(mode: .tape, rate: 0.88))
        XCTAssertEqual(tapeDown.appliedPitchCents, 1_200.0 * log2(0.88), accuracy: 1e-6)
        XCTAssertEqual(tapeDown.appliedPitchCents, -221.3, accuracy: 0.1)

        let tapePipeline = try PracticeRatePipeline(drive: PracticeDrive(mode: .tape, rate: 1.12), sampleRate: fs)
        let tapeOut = tapePipeline.process(left: sineL, right: sineR, final: true)
        let tapeMeasuredHz = estimateSteadyToneFrequencyHz(Array(tapeOut.left.dropFirst(8_000)), sampleRate: fs)
        let tapeCentsError = abs(1_200.0 * log2(tapeMeasuredHz / (440.0 * 1.12)))
        XCTAssertLessThanOrEqual(tapeCentsError, 2.0, "Tape mode pitch error exceeded ±2¢")

        // 3) 1.0x pure pitch-shift of +1.0 cent MUST NOT snap to unity
        let oneCentDrive = PracticeDrive(
            mode: .lock,
            rate: 1.0,
            sourceReference: .assumeA440,
            targetReferenceHz: 440.0,
            fineTrimCents: 1.0
        )
        let oneCentPipeline = try PracticeRatePipeline(drive: oneCentDrive, sampleRate: fs)
        XCTAssertFalse(oneCentPipeline.ratios.isUnity)
        XCTAssertEqual(oneCentPipeline.ratios.appliedPitchCents, 1.0, accuracy: 1e-6)
        let oneCentOut = oneCentPipeline.process(left: Array(sineL.prefix(8_192)), right: Array(sineR.prefix(8_192)), final: true)
        var maxDiff: Float = 0.0
        for i in 2_048..<6_000 {
            maxDiff = max(maxDiff, abs(oneCentOut.left[i] - sineL[i]))
        }
        XCTAssertGreaterThan(maxDiff, 1e-3, "1.0x +1¢ pitch shift must actually process audio, never snap to unity passthrough")
    }

    func testHundredPassFractionalOutputFrameBudgetWithinOneFrame() throws {
        let fs = 48_000.0
        let loopFrames = 17_760 // 0.37 s fractional pass length
        let rates: [Double] = [0.73, 0.77, 0.83, 0.89, 0.93, 1.07, 1.13, 1.19, 1.27, 1.31]

        var budget = PracticeFrameBudget()
        var totalEmitted = 0
        var exactFractionalTotal = 0.0
        let passL = makeSine(frequencyHz: 330.0, amplitude: 0.4, sampleRate: fs, frameCount: loopFrames)
        let passR = passL

        for pass in 0..<100 {
            let rate = rates[pass % rates.count]
            exactFractionalTotal += Double(loopFrames) / rate
            let drive = PracticeDrive(mode: .tape, rate: rate)
            let pipe = try PracticeRatePipeline(drive: drive, sampleRate: fs, budget: budget, fadeBoundaries: true)
            let out = pipe.process(left: passL, right: passR, final: true)
            totalEmitted += out.left.count
            budget = pipe.frameBudget
        }

        XCTAssertLessThanOrEqual(
            abs(Double(totalEmitted) - exactFractionalTotal),
            1.0,
            "Accumulated output frames across 100 fractional passes must stay within 1 frame of exact budget"
        )
    }

    @MainActor
    func testPracticeMarkersRenderThreadBoundaryConsumptionAndAsyncStreamDelivery() async throws {
        let ring = StereoPCMRingBuffer(capacityPowerOfTwo: 32_768)
        let renderState = AudioRenderState(
            ringBuffer: ring,
            equalizer: EqualizerDSP(sampleRate: 48_000),
            crossfeed: CrossfeedDSP(preset: .off, sampleRate: 48_000),
            replayGainProcessor: ReplayGainProcessor(sampleRate: 48_000)
        )
        let track = Track(filePath: "/music/rehearsal.flac", format: .flac, sampleRate: 48_000, durationSeconds: 30.0)
        let loop = TrackPracticeLoop(trackID: track.id, trackPath: track.filePath, name: "Chorus", startSeconds: 4.0, endSeconds: 6.0)
        let plan = TrainingPlan(startBasisPoints: 7_500, stepBasisPoints: 500, targetBasisPoints: 10_000, repeatsPerStep: 1)

        let controller = PracticeRampController()
        try controller.arm(loop: loop, plan: plan, track: track)
        let libGen = controller.session.generation

        renderState.resetForNewStream(
            track: track,
            startSeconds: 4.0,
            sampleRate: 48_000,
            isDoP: false,
            fadeInMs: 0.0,
            startRingFrame: 0,
            generation: 7,
            mediaSpeedRate: 0.75
        )
        var segmentEvents = 0
        renderState.onSegmentAdvanced = { _ in segmentEvents += 1 }

        // Enqueue pass-0 and pass-1 POD markers before writing 2048 frames
        let m0 = PracticeLoopMarker(
            libraryGeneration: libGen,
            transportGeneration: 7,
            trackID: track.id,
            passIndex: 0,
            emittedFrame: 0,
            sourceMediaSeconds: 4.0,
            effectiveRate: 0.75
        )
        let m1 = PracticeLoopMarker(
            libraryGeneration: libGen,
            transportGeneration: 7,
            trackID: track.id,
            passIndex: 1,
            emittedFrame: 1_024,
            sourceMediaSeconds: 4.0,
            effectiveRate: 0.80
        )
        XCTAssertTrue(renderState.enqueuePracticeLoopMarker(m0))
        XCTAssertTrue(renderState.enqueuePracticeLoopMarker(m1))

        let buf = [Float](repeating: 0.1, count: 2_048)
        buf.withUnsafeBufferPointer { ptr in
            _ = ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: 2_048)
        }

        // Render first 512 frames (strictly inside pass 0 -> 0.75x), then 1024 frames crossing frame 1024 (pass 1 -> 0.80x)
        _ = renderAudioRenderStateBlock(renderState, frameCount: 512)
        XCTAssertEqual(renderState.currentPositionSnapshot().mediaSpeedRate, 0.75, accuracy: 1e-6)
        _ = renderAudioRenderStateBlock(renderState, frameCount: 1_024)
        XCTAssertEqual(renderState.currentPositionSnapshot().mediaSpeedRate, 0.80, accuracy: 1e-6)

        renderState.drainEvents()
        XCTAssertEqual(segmentEvents, 0, "Practice loop wrap must never trigger track segment advancement")

        let stream = controller.boundaries()
        let collectedTask = Task { () -> [PassBoundary] in
            var out: [PassBoundary] = []
            for await b in stream {
                out.append(b)
                if out.count == 2 { break }
            }
            return out
        }

        XCTAssertTrue(controller.drain(renderState.practiceMarkerOutRing, generation: 7, trackID: track.id))
        XCTAssertEqual(controller.passIndex, 1)

        let boundaries = await collectedTask.value
        XCTAssertEqual(boundaries.count, 2)
        XCTAssertEqual(boundaries[0].passIndex, 0)
        XCTAssertEqual(boundaries[0].effectiveRate, 0.75, accuracy: 1e-6)
        XCTAssertEqual(boundaries[1].passIndex, 1)
        XCTAssertEqual(boundaries[1].effectiveRate, 0.80, accuracy: 1e-6)
    }

    func testSignalPathBuilderReportsAlteredPitchAtUnityRateAsNonBitPerfect() {
        let track = Track(
            filePath: "/music/studio.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 48_000,
            bitDepth: 24,
            channels: 2,
            isLossless: true
        )
        let dev = AudioDeviceInfo(deviceID: 1, uid: "dac-1", name: "Reference USB DAC", transportType: .usb, nominalSampleRate: 48_000, supportsHogMode: true)
        let settings = PerDeviceAudioSettings(deviceUID: dev.uid, bitPerfectEnabled: true, exclusiveModeEnabled: true)
        let hw = AudioHALVerifiedHardwareState(
            physicalBitsPerChannel: 24,
            isPhysicalSignedInteger: true,
            isPhysicalFormatVerified: true,
            verifiedNominalSampleRate: 48_000
        )

        // Baseline: exact unity -> bit-perfect
        let unityCtx = SignalPathContext(
            track: track,
            outputDevice: dev,
            deviceSettings: settings,
            outputSampleRate: 48_000,
            volumeLinear: 1.0,
            isExclusiveModeActive: true,
            isDoPActive: false,
            isDirectHALOutput: true,
            verifiedHardwareState: hw,
            verifiedHardwareSampleRate: 48_000,
            playbackRate: 1.0,
            appliedPitchCents: 0.0
        )
        XCTAssertEqual(SignalPathBuilder.build(context: unityCtx).badge, .bitPerfect)

        // 1.0x rate with A440->432 Hz (-31.77¢) -> NEVER bit-perfect, explicitly reports Pitch Tuning node
        var tunedCtx = unityCtx
        tunedCtx.appliedPitchCents = 1_200.0 * log2(432.0 / 440.0)
        tunedCtx.practiceMode = .lock
        let tunedInfo = SignalPathBuilder.build(context: tunedCtx)
        XCTAssertNotEqual(tunedInfo.badge, .bitPerfect)
        XCTAssertEqual(tunedInfo.badge, .enhanced)
        XCTAssertTrue(tunedInfo.nodes.contains { $0.title == "Pitch Tuning" && !$0.isLosslessStep })

        // Even a +1.0¢ trim at 1.0x rate -> NEVER bit-perfect
        var oneCentCtx = unityCtx
        oneCentCtx.appliedPitchCents = 1.0
        XCTAssertEqual(SignalPathBuilder.build(context: oneCentCtx).badge, .enhanced)

        // Protected-output bypass explicitly reports bypassed and preserves bit-perfect
        var bypassedCtx = tunedCtx
        bypassedCtx.practiceSpeedBypassReason = "Playback speed is locked to 1x while Bit-Perfect Exclusive Mode is active."
        let bypassedInfo = SignalPathBuilder.build(context: bypassedCtx)
        XCTAssertEqual(bypassedInfo.badge, .bitPerfect)
        XCTAssertTrue(bypassedInfo.nodes.contains { $0.title == "Speed & Pitch Bypassed" && $0.isLosslessStep })
    }

    @MainActor
    func testProtectedOutputForcesUnityRatePitchAndRefusesRampAndAudition() async throws {
        let engine = AudioPlaybackEngine()
        let track = Track(filePath: "/music/protected.flac", format: .flac, sampleRate: 48_000, durationSeconds: 20.0)
        let dac = AudioDeviceInfo(deviceID: 77, uid: "protected-dac", name: "DAC", transportType: .usb, nominalSampleRate: 48_000, supportsHogMode: true)
        engine.configureLiveRenderStateForTesting(
            track: track,
            startSeconds: 0.0,
            sampleRate: 48_000,
            mediaSpeedRate: 1.0,
            renderedOutputFrames: 0,
            outputLatencySeconds: 0.0,
            stalePublishedTimeSeconds: 0.0
        )
        engine.configureProtectedOutputForTesting(
            device: dac,
            bitPerfectEnabled: true,
            isExclusiveModeActive: true,
            isDoPActive: false
        )

        let drive = PracticeDrive(mode: .lock, rate: 0.85, sourceReference: .assumeA440, targetReferenceHz: 432.0, fineTrimCents: 0.0)
        let effective = try await engine.applyDrive(drive)
        XCTAssertTrue(effective.isUnity)
        XCTAssertEqual(effective.effectiveMediaRate, 1.0)
        XCTAssertEqual(effective.appliedPitchCents, 0.0)

        let loop = TrackPracticeLoop(trackID: track.id, trackPath: track.filePath, name: "A", startSeconds: 1.0, endSeconds: 3.0)
        let plan = TrainingPlan(startBasisPoints: 7_500, stepBasisPoints: 500, targetBasisPoints: 10_000, repeatsPerStep: 1)
        do {
            try await engine.arm(loop: loop, plan: plan)
            XCTFail("Expected training ramp to be refused on protected output")
        } catch let err as BenchError {
            XCTAssertEqual(err, .unavailable)
        }

        do {
            try await engine.preview(track: track, range: 0.0..<2.0)
            XCTFail("Expected private preview to be refused on protected output")
        } catch let err as BenchError {
            XCTAssertEqual(err, .unavailable)
        }
    }

    // MARK: - 6. MapMeasurementWriter & MasterFingerprintCache Hook

    func testMapMeasurementWriterTiltCalibrationMergeAndCacheHook() {
        // Construct exact -3.0 dB/octave LTAS across all 31 ISO 1/3-octave bands
        let ltas: [Double] = (0..<ThirdOctaveBands.count).map { idx in
            -20.0 + (-3.0) * ThirdOctaveBands.octavesFromReference(index: idx)
        }
        let fp = MasterFingerprint(
            integratedLUFS: -14.2,
            loudnessRangeLU: 6.4,
            truePeakDBTP: -1.1,
            samplePeakDBFS: -1.2,
            dynamicRangeDR: 11.4,
            crestFactorDB: 13.0,
            ltasThirdOctaveDB: ltas,
            durationSeconds: 180.0,
            sampleRate: 48_000.0,
            channels: 2
        )
        let tilt = MapMeasurementWriter.spectralTilt(from: fp)
        XCTAssertNotNil(tilt)
        XCTAssertEqual(tilt ?? 0.0, -3.0, accuracy: 1e-6)

        // Fewer than 6 valid bands above floor -> nil
        var sparse = [Double](repeating: MasterFingerprint.levelFloorDB, count: ThirdOctaveBands.count)
        for idx in 10..<15 { sparse[idx] = -18.0 }
        XCTAssertNil(MapMeasurementWriter.computeSpectralTilt(ltasThirdOctaveDB: sparse, sampleRate: 48_000.0))

        // Independent nullable merge on matching revision vs invalidation on changed fileSize
        let track = Track(
            filePath: "/nonexistent/virtual.flac",
            fileSize: 42_000_000,
            dateModified: Date(timeIntervalSince1970: 1_750_000_000),
            format: .flac,
            sampleRate: 48_000
        )
        let fpRec = MapMeasurementWriter.record(from: fp, for: track, inspectDisk: false)
        let sonic = SonicAnalysisResult(
            vector: SonicFeatureVector(rawValues: [Float](repeating: 0.2, count: SonicFeatureVector.dimension)),
            estimatedBPM: 118.0,
            spectralCentroidHz: 1_840.0,
            dynamicCrestDb: 12.0,
            framesAnalyzed: 120
        )
        let merged = MapMeasurementWriter.record(from: sonic, for: track, existing: fpRec, inspectDisk: false)
        XCTAssertEqual(merged.centroidHz, 1_840.0)
        XCTAssertEqual(merged.tiltDBPerOctave ?? 0.0, -3.0, accuracy: 1e-6)
        XCTAssertEqual(merged.measuredDR ?? 0.0, 11.4, accuracy: 1e-6)

        // Modified track invalidates stale fingerprint fields when new sonic analysis lands
        var modifiedTrack = track
        modifiedTrack.fileSize = 42_000_512
        let invalidated = MapMeasurementWriter.record(from: sonic, for: modifiedTrack, existing: merged, inspectDisk: false)
        XCTAssertEqual(invalidated.centroidHz, 1_840.0)
        XCTAssertNil(invalidated.tiltDBPerOctave)
        XCTAssertNil(invalidated.measuredDR)

        // Verify MasterFingerprintCache hook fires on store and load
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WaveMMapCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cache = MasterFingerprintCache(directoryURL: tmpDir)
        let lock = NSLock()
        var extracted: [MapMeasurementRecord] = []
        cache.onMapMeasurementExtracted = { record in
            lock.withLock { extracted.append(record) }
        }
        let key = MasterFingerprintCache.CacheKey(
            trackID: track.id,
            fileSize: track.fileSize,
            fileMtimeMillis: Int64((track.dateModified.timeIntervalSince1970 * 1000.0).rounded()),
            cueStartSeconds: nil,
            cueEndSeconds: nil
        )
        cache.store(fp, for: key)
        let reloaded = cache.load(for: key)
        XCTAssertNotNil(reloaded)
        let count = lock.withLock { extracted.count }
        XCTAssertEqual(count, 2, "Expected MapMeasurementRecord hook on both store and load")
        let last = lock.withLock { extracted.last }
        XCTAssertEqual(last?.tiltDBPerOctave ?? 0.0, -3.0, accuracy: 1e-6)
        XCTAssertEqual(last?.measuredDR ?? 0.0, 11.4, accuracy: 1e-6)
    }

    // MARK: - 7. ListeningFlightPack Deterministic Integrity & Remaster Pair Verification

    func testListeningFlightPackTracksAlbumsDigestsPairDeltaAndAssets() async throws {
        let flight = try await ListeningFlightPack.load()

        XCTAssertEqual(flight.tracks.count, 7)
        XCTAssertEqual(flight.catalogue.count, 7)
        let albums = Set(flight.tracks.map(\.album))
        XCTAssertEqual(albums.count, 3)
        XCTAssertEqual(flight.atlas.points.count, 3)

        // Verify SHA-256 digests for every materialized file on disk
        XCTAssertFalse(flight.digests.isEmpty)
        for (name, expectedHex) in flight.digests {
            let fileURL = flight.directory.appendingPathComponent(name)
            let data = try Data(contentsOf: fileURL)
            let actualHex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(actualHex, expectedHex, "SHA-256 mismatch for Listening Flight asset \(name)")
        }
        for entry in flight.catalogue {
            XCTAssertEqual(entry.sha256, flight.digests[entry.audioPath])
        }

        // Verify matched Morning Light original vs 2026 Loud Remaster pair
        let trackA = try XCTUnwrap(flight.tracks.first { $0.id == flight.pair.a })
        let trackB = try XCTUnwrap(flight.tracks.first { $0.id == flight.pair.b })
        XCTAssertEqual(trackA.title, "Morning Light")
        XCTAssertTrue(trackB.title.contains("Morning Light"))
        XCTAssertTrue(flight.alignment.isReliable)
        XCTAssertLessThan(abs(flight.alignment.offsetSeconds), 0.05)
        XCTAssertGreaterThan(flight.diff.deltaIntegratedLU, 1.5, "Loud remaster should be measurably louder than original")
        XCTAssertLessThan(flight.diff.deltaDynamicRangeDR, -0.5, "Loud remaster should show measurable DR compression")

        // Verify valid spectral envelopes, 512-bin comparison envelopes, fingerprints, and PNG artwork
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
        XCTAssertEqual(flight.artwork.count, 3)
        for (_, png) in flight.artwork {
            XCTAssertGreaterThan(png.count, 100)
            XCTAssertEqual(Array(png.prefix(4)), pngSignature)
        }
        for track in flight.tracks {
            XCTAssertNotNil(flight.fingerprints[track.id])
            let env = try XCTUnwrap(flight.envelopes[track.id])
            XCTAssertFalse(env.peaks.isEmpty)
            XCTAssertNotNil(env.spectralBins)
            let cmp = try XCTUnwrap(flight.comparisonEnvelopes[track.id])
            XCTAssertEqual(cmp.peaks.count, 512)
            XCTAssertNotNil(track.artworkHash.flatMap { flight.artwork[$0] })
        }
    }

    @MainActor
    func testClearAndEditABLoopDisarmsArmedPracticeLoop() async throws {
        let engine = AudioPlaybackEngine()
        let track = Track(
            id: UUID(),
            filePath: "/tmp/synthetic-practice.wav",
            format: .wav,
            durationSeconds: 30.0,
            title: "Practice Study",
            artists: ["Test Ensemble"],
            album: "Etudes"
        )
        engine.setCurrentTrackForTesting(track, durationSeconds: 30.0)
        let loop = TrackPracticeLoop(
            trackID: track.id,
            trackPath: track.filePath,
            name: "Bar 1–8",
            startSeconds: 2.0,
            endSeconds: 10.0
        )

        // 1) clearABLoop disarms an armed practice loop and training plan.
        try await engine.arm(loop: loop, plan: TrainingPlan())
        XCTAssertNotNil(engine.armedPracticeLoop)
        XCTAssertNotNil(engine.armedTrainingPlan)
        engine.clearABLoop()
        XCTAssertNil(engine.armedPracticeLoop)
        XCTAssertNil(engine.armedTrainingPlan)

        // 2) setLoopPointA and setLoopPointB also disarm any armed practice session.
        try await engine.arm(loop: loop, plan: TrainingPlan())
        XCTAssertNotNil(engine.armedPracticeLoop)
        engine.setLoopPointA(4.0)
        XCTAssertNil(engine.armedPracticeLoop)
        XCTAssertNil(engine.armedTrainingPlan)

        try await engine.arm(loop: loop, plan: TrainingPlan())
        XCTAssertNotNil(engine.armedPracticeLoop)
        engine.setLoopPointB(12.0)
        XCTAssertNil(engine.armedPracticeLoop)
        XCTAssertNil(engine.armedTrainingPlan)
    }
}

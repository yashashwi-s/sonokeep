import Accelerate
import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore
@testable import SonoKeepMetadata

final class WaveLMasterFingerprintTests: XCTestCase {

    // MARK: - Deterministic Helpers

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func nextUnitDouble() -> Double {
            Double(next() >> 11) / Double(1 << 53)
        }
    }

    private func makeInterleavedStereoSine(
        frequencyHz: Double,
        peakDBFS: Double,
        sampleRate: Double,
        seconds: Double
    ) -> [Float] {
        let frames = Int((sampleRate * seconds).rounded())
        let amplitude = pow(10.0, peakDBFS / 20.0)
        let step = 2.0 * Double.pi * frequencyHz / sampleRate
        var out = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let s = Float(amplitude * sin(step * Double(i)))
            out[i * 2] = s
            out[i * 2 + 1] = s
        }
        return out
    }

    private func writeStereoWAV(
        interleaved: [Float],
        sampleRate: Double,
        to url: URL
    ) throws {
        let frames = interleaved.count / 2
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)))
        buf.frameLength = AVAudioFrameCount(frames)
        if let ch = buf.floatChannelData {
            for i in 0..<frames {
                ch[0][i] = interleaved[i * 2]
                ch[1][i] = interleaved[i * 2 + 1]
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
        try file.write(from: buf)
    }

    /// Generates one exact `1/f` (pink noise) period of `n` samples (power of two) via inverse FFT
    /// with deterministic random phases, normalized to `targetRMS`.
    private func makeExactPinkNoisePeriod(length n: Int = 65_536, targetRMS: Double = 0.1, seed: UInt64 = 0x5049_4E4B) -> [Float] {
        let half = n / 2
        let log2n = vDSP_Length(round(log2(Double(n))))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return [Float](repeating: 0, count: n)
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var rng = SplitMix64(seed: seed)
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        real[0] = 0
        imag[0] = 0
        for k in 1..<half {
            let mag = 1.0 / sqrt(Double(k))
            let phase = rng.nextUnitDouble() * 2.0 * Double.pi
            real[k] = Float(mag * cos(phase))
            imag[k] = Float(mag * sin(phase))
        }

        var timeDomain = [Float](repeating: 0, count: n)
        real.withUnsafeMutableBufferPointer { rBuf in
            imag.withUnsafeMutableBufferPointer { iBuf in
                timeDomain.withUnsafeMutableBufferPointer { tBuf in
                    var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                    tBuf.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                        vDSP_ztoc(&split, 1, cPtr, 2, vDSP_Length(half))
                    }
                }
            }
        }

        var sumSq = 0.0
        for s in timeDomain { sumSq += Double(s) * Double(s) }
        let rms = sqrt(sumSq / Double(n))
        let gain = rms > 0 ? Float(targetRMS / rms) : 1.0
        for i in 0..<n {
            timeDomain[i] *= gain
        }
        return timeDomain
    }

    private func makeRichNonPeriodicEnvelope(seconds: Double, rateHz: Double = 100.0, seed: UInt64 = 0xA116_0001) -> [Float] {
        let count = Int((seconds * rateHz).rounded())
        var env = [Float](repeating: 0, count: count)
        var rng = SplitMix64(seed: seed)
        var idx = 10
        while idx < count - 20 {
            let amp = Float(0.25 + 0.75 * rng.nextUnitDouble())
            let decayLen = Int(8 + rng.next() % 22)
            for k in 0..<decayLen where idx + k < count {
                let shape = Float(exp(-Double(k) / (Double(decayLen) * 0.35)))
                env[idx + k] = max(env[idx + k], amp * shape)
            }
            // Irregular musical intervals prevent false periodic sidelobes
            let step = Int(17 + rng.next() % 49)
            idx += step
        }
        return env
    }

    private func shiftEnvelope(_ env: [Float], bySamples shift: Int) -> [Float] {
        var out = [Float](repeating: 0, count: env.count)
        for i in 0..<env.count {
            let src = i - shift
            if src >= 0 && src < env.count {
                out[i] = env[src]
            }
        }
        return out
    }

    /// Resamples `env` so `out[i] = env[i / speedFactor]` (e.g. `1.003` -> B runs 0.3% long = +3000 ppm).
    private func resampleEnvelope(_ env: [Float], speedFactor: Double) -> [Float] {
        let outCount = Int((Double(env.count) * speedFactor).rounded())
        var out = [Float](repeating: 0, count: outCount)
        for i in 0..<outCount {
            let srcPos = Double(i) / speedFactor
            let idx0 = Int(floor(srcPos))
            let frac = Float(srcPos - Double(idx0))
            if idx0 >= 0 && idx0 + 1 < env.count {
                out[i] = env[idx0] * (1.0 - frac) + env[idx0 + 1] * frac
            } else if idx0 >= 0 && idx0 < env.count {
                out[i] = env[idx0]
            }
        }
        return out
    }

    // MARK: - 1. EBU Tech 3341 Loudness & MasteringDynamicsAnalyzer Parity

    func testEBUTech3341Minus23dBFSSineLoudnessAndInspectorParity() async throws {
        let sr = 48_000.0
        let pcm = makeInterleavedStereoSine(frequencyHz: 1_000.0, peakDBFS: -23.0, sampleRate: sr, seconds: 5.0)
        let frames = pcm.count / 2
        let monoSlice = (0..<frames).map { pcm[$0 * 2] }

        let fp = MasterFingerprintAnalyzer.analyzePCM(interleaved: pcm, sampleRate: sr, channels: 2)
        let dynamics = MasteringDynamicsAnalyzer.analyzePCM(left: monoSlice, right: monoSlice, sampleRate: sr)
        var refDetector = BroadcastLoudnessDetector(sampleRate: sr)
        let refSnap = refDetector.process(left: monoSlice, right: monoSlice, sampleRate: sr)

        XCTAssertEqual(fp.integratedLUFS, -23.0, accuracy: 0.1)
        XCTAssertEqual(dynamics.integratedLUFS, fp.integratedLUFS, accuracy: 0.1)
        XCTAssertEqual(Double(refSnap.integratedLUFS), fp.integratedLUFS, accuracy: 0.1)
        XCTAssertLessThan(fp.loudnessRangeLU, 0.25)
        XCTAssertEqual(fp.stereoCorrelation, 1.0, accuracy: 1e-4)
        XCTAssertLessThanOrEqual(fp.sideMidRatioDB, -100.0)
        XCTAssertEqual(fp.shortTermLUFSTimeline.count, 5)

        // File-backed parity across MasterFingerprintAnalyzer and MasteringDynamicsAnalyzer
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-wavel-lufs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appendingPathComponent("ebu_3341_1khz_m23.wav")
        try writeStereoWAV(interleaved: pcm, sampleRate: sr, to: wavURL)

        let fileFP = try await MasterFingerprintAnalyzer().analyze(url: wavURL, format: .wav)
        let fileDynamics = try MasteringDynamicsAnalyzer.analyze(url: wavURL)

        XCTAssertEqual(fileFP.integratedLUFS, -23.0, accuracy: 0.1)
        XCTAssertEqual(fileDynamics.integratedLUFS, fileFP.integratedLUFS, accuracy: 0.1)
    }

    // MARK: - 2. BS.1770-4 Relative Gating Two-Level Sequence

    func testBS1770RelativeGatingExcludesQuietPassage() {
        let sr = 48_000.0
        // 3 s at -14 LUFS + 6 s at -34 LUFS (-20 LU below loud -> excluded by -10 LU relative gate!)
        // An ungated mean would read ~ -18.7 LUFS; true gated BS.1770-4 stays near -14.0 LUFS.
        let loud = makeInterleavedStereoSine(frequencyHz: 1_000.0, peakDBFS: -14.0, sampleRate: sr, seconds: 3.0)
        let quiet = makeInterleavedStereoSine(frequencyHz: 1_000.0, peakDBFS: -34.0, sampleRate: sr, seconds: 6.0)
        let combined = loud + quiet

        let fp = MasterFingerprintAnalyzer.analyzePCM(interleaved: combined, sampleRate: sr, channels: 2)
        let frames = combined.count / 2
        let left = (0..<frames).map { combined[$0 * 2] }
        let dynamics = MasteringDynamicsAnalyzer.analyzePCM(left: left, right: left, sampleRate: sr)

        XCTAssertEqual(fp.integratedLUFS, -14.0, accuracy: 0.4)
        XCTAssertEqual(dynamics.integratedLUFS, fp.integratedLUFS, accuracy: 0.1)
        XCTAssertGreaterThan(fp.integratedLUFS, -16.0, "Relative gate must exclude -34 LUFS passage instead of pulling down toward ungated mean")
    }

    // MARK: - 3. Inter-Sample Over True Peak & Clipped Run Counting

    func testInterSampleOverTruePeakAndClippedRunCounting() {
        let sr = 48_000.0
        let frames = 2_048
        var isoPCM = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            // 0 dBFS fs/4 sine shifted by pi/4: discrete samples are ±1.0, reconstructed peak is +3.01 dBTP.
            let s = Float(max(-1.0, min(1.0, sqrt(2.0) * sin(0.5 * Double.pi * Double(i) + Double.pi / 4.0))))
            isoPCM[i * 2] = s
            isoPCM[i * 2 + 1] = s
        }

        let isoFP = MasterFingerprintAnalyzer.analyzePCM(interleaved: isoPCM, sampleRate: sr, channels: 2)
        XCTAssertEqual(isoFP.samplePeakDBFS, 0.0, accuracy: 0.02)
        XCTAssertGreaterThan(isoFP.truePeakDBTP, 0.0, "Inter-sample over at fs/4 + pi/4 must measure > 0 dBTP")
        XCTAssertGreaterThan(isoFP.truePeakDBTP, 2.5)

        // Clipped run counting:
        // - 10 consecutive clipped samples on L -> 1 run (NOT 8!)
        // - 2 consecutive clipped samples on L -> 0 runs (< 3 threshold)
        // - 3 consecutive clipped samples on R -> 1 run
        // - 5 consecutive clipped samples on L crossing a chunk boundary -> 1 run
        // Total = 3 runs.
        let totalClipFrames = MasterFingerprintAnalyzer.streamingChunkFrames + 64
        var clipPCM = [Float](repeating: 0, count: totalClipFrames * 2)
        for i in 10..<20 { clipPCM[i * 2] = 1.0 }               // 10 consecutive on L -> 1 run
        for i in 40..<42 { clipPCM[i * 2] = 1.0 }               // 2 consecutive on L -> 0 runs
        for i in 60..<63 { clipPCM[i * 2 + 1] = 0.999 }         // 3 consecutive on R -> 1 run
        let boundary = MasterFingerprintAnalyzer.streamingChunkFrames
        for i in (boundary - 2)..<(boundary + 3) {
            clipPCM[i * 2] = -0.9995                            // 5 consecutive across chunk boundary -> 1 run
        }

        let clipFP = MasterFingerprintAnalyzer.analyzePCM(interleaved: clipPCM, sampleRate: sr, channels: 2)
        XCTAssertEqual(clipFP.clippedRunCount, 3)
    }

    // MARK: - 4. DynamicRangeScanner.StreamingAccumulator Parity

    func testStreamingDRAccumulatorMatchesExistingDynamicRangeScanner() {
        let sr = 16_000.0
        let channels = 2
        let totalFrames = Int(sr * 9.0) // 3 full 3.0 s blocks
        let blockSamples = Int(sr * 3.0)
        let burstLen = Int(sr * 0.05)
        let bedAmp = pow(10.0, -15.0 / 20.0)
        let blockPeakAmps = [0.98, 0.90, 0.82]

        var pulsed = [Float](repeating: 0, count: totalFrames * channels)
        for n in 0..<totalFrames {
            let blockIdx = min(blockPeakAmps.count - 1, n / blockSamples)
            let posInBlock = n % blockSamples
            let amp = (posInBlock < burstLen) ? blockPeakAmps[blockIdx] : bedAmp
            let s = Float(amp * sin(2.0 * Double.pi * 1_000.0 * Double(n) / sr))
            pulsed[n * 2] = s
            pulsed[n * 2 + 1] = s * 0.95
        }

        let reference = DynamicRangeScanner.analyzePCM(samples: pulsed, sampleRate: sr, channels: channels)
        let referenceMeanDR = reference.channelDRs.reduce(0.0, +) / Double(reference.channelDRs.count)

        // Feed in deliberately irregular chunk sizes crossing 3-second block boundaries
        var acc = DynamicRangeScanner.StreamingAccumulator(sampleRate: sr, channels: channels)
        let chunkSizes = [1_024, 7_777, 3_333, 19_001, 512, 12_345]
        var offset = 0
        var chunkIdx = 0
        pulsed.withUnsafeBufferPointer { fullBuf in
            guard let base = fullBuf.baseAddress else { return }
            while offset < totalFrames {
                let count = min(chunkSizes[chunkIdx % chunkSizes.count], totalFrames - offset)
                let slice = UnsafeBufferPointer(start: base.advanced(by: offset * channels), count: count * channels)
                acc.consumeInterleaved(slice, frameCount: count)
                offset += count
                chunkIdx += 1
            }
        }

        let streamed = acc.finalize()
        XCTAssertEqual(streamed.dr, referenceMeanDR, accuracy: 0.1)
        XCTAssertEqual(Int(streamed.dr.rounded()), reference.drScore)
        XCTAssertEqual(streamed.perChannelDR.count, 2)
        XCTAssertEqual(streamed.perChannelDR[0], reference.channelDRs[0], accuracy: 0.1)
        XCTAssertEqual(streamed.perChannelDR[1], reference.channelDRs[1], accuracy: 0.1)

        // MasterFingerprintAnalyzer DR14 also matches
        let fp = MasterFingerprintAnalyzer.analyzePCM(interleaved: pulsed, sampleRate: sr, channels: channels)
        XCTAssertEqual(fp.dynamicRangeDR, referenceMeanDR, accuracy: 0.1)
    }

    // MARK: - 5. 20-Minute Synthetic Streaming (Constant Memory, No Duration Cap)

    func testTwentyMinuteSyntheticStreamingSucceedsWithNoDurationCap() {
        let sr = 8_000.0
        let channels = 2
        let targetSeconds = 1_200.0
        let totalFrames = Int((sr * targetSeconds).rounded()) // 9,600,000 frames
        let chunkFrames = MasterFingerprintAnalyzer.streamingChunkFrames
        let amp = pow(10.0, -18.0 / 20.0)
        let step = 2.0 * Double.pi * 1_000.0 / sr

        // Single reusable scratch buffer proves constant-memory streaming with zero whole-file allocation
        var scratch = [Float](repeating: 0, count: chunkFrames * channels)
        let fp = MasterFingerprintAnalyzer.analyzeStreaming(sampleRate: sr, channels: channels) { consume in
            var frameCursor = 0
            while frameCursor < totalFrames {
                let count = min(chunkFrames, totalFrames - frameCursor)
                for i in 0..<count {
                    let s = Float(amp * sin(step * Double(frameCursor + i)))
                    scratch[i * 2] = s
                    scratch[i * 2 + 1] = s
                }
                scratch.withUnsafeBufferPointer { buf in
                    let valid = UnsafeBufferPointer(start: buf.baseAddress, count: count * channels)
                    consume(valid, count)
                }
                frameCursor += count
            }
        }

        XCTAssertEqual(fp.durationSeconds, 1_200.0, accuracy: 0.05)
        XCTAssertEqual(fp.shortTermLUFSTimeline.count, 1_200)
        XCTAssertEqual(fp.alignmentEnvelope100Hz.count, 120_000)
        XCTAssertEqual(fp.samplePeakDBFS, -18.0, accuracy: 0.1)
        XCTAssertTrue(fp.integratedLUFS.isFinite)
        XCTAssertGreaterThan(fp.integratedLUFS, -20.0)
        XCTAssertLessThan(fp.integratedLUFS, -16.0)
    }

    // MARK: - 6. Pink Noise LTAS Flatness & +3 dB High Shelf Delta / Spectral Tilt

    func testPinkNoiseLTASFlatAndHighShelfDeltaAndTilt() {
        let sr = 48_000.0
        let period = makeExactPinkNoisePeriod(length: 65_536, targetRMS: 0.1, seed: 0x1234_5678)
        let cycles = 3
        let frames = period.count * cycles
        var pinkStereo = [Float](repeating: 0, count: frames * 2)
        for c in 0..<cycles {
            let base = c * period.count
            for i in 0..<period.count {
                let s = period[i]
                pinkStereo[(base + i) * 2] = s
                pinkStereo[(base + i) * 2 + 1] = s
            }
        }

        let pinkFP = MasterFingerprintAnalyzer.analyzePCM(interleaved: pinkStereo, sampleRate: sr, channels: 2)
        XCTAssertEqual(pinkFP.ltasThirdOctaveDB.count, ThirdOctaveBands.count)

        let meanBandDB = pinkFP.ltasThirdOctaveDB.reduce(0.0, +) / Double(ThirdOctaveBands.count)
        for (idx, level) in pinkFP.ltasThirdOctaveDB.enumerated() {
            XCTAssertEqual(
                level,
                meanBandDB,
                accuracy: 0.8,
                "Pink noise LTAS band \(ThirdOctaveBands.labels[idx]) Hz deviated beyond ±0.8 dB (\(level) vs mean \(meanBandDB))"
            )
        }

        // +3 dB high shelf affecting 4-16 kHz on a music-balanced broadband signal (mid-bass program + pink noise bed)
        // so loudness-normalized delta (B - A - dI) reflects the full +3 dB treble lift >= +2.5 dB across 4-16 kHz.
        let pinkBed = makeExactPinkNoisePeriod(length: 65_536, targetRMS: 0.04, seed: 0xCAFE_BABE)
        var editionA = [Float](repeating: 0, count: frames * 2)
        var editionB = [Float](repeating: 0, count: frames * 2)

        // Butterworth high shelf (+3.0 dB; RBJ midpoint at 2.0 kHz reaches >= +2.8 dB across the full 4-16 kHz band while staying flat below 500 Hz)
        let shelfCoeffs = BiquadCoefficients.design(
            type: .highShelf,
            frequencyHz: 2_000.0,
            sampleRate: sr,
            gainDb: 3.0,
            q: 0.7071067811865476
        )
        var shelfFilter = MonoBiquadFilter(coefficients: shelfCoeffs)
        let w250 = 2.0 * Double.pi * 250.0 / sr
        let w500 = 2.0 * Double.pi * 500.0 / sr

        for i in 0..<frames {
            let bed = pinkBed[i % pinkBed.count]
            let program = Float(0.20 * sin(w250 * Double(i)) + 0.20 * sin(w500 * Double(i)))
            let sampleA = bed + program
            let sampleB = shelfFilter.processSample(sampleA)
            editionA[i * 2] = sampleA
            editionA[i * 2 + 1] = sampleA
            editionB[i * 2] = sampleB
            editionB[i * 2 + 1] = sampleB
        }

        let fpA = MasterFingerprintAnalyzer.analyzePCM(interleaved: editionA, sampleRate: sr, channels: 2)
        let fpB = MasterFingerprintAnalyzer.analyzePCM(interleaved: editionB, sampleRate: sr, channels: 2)
        let diff = EditionDiff.compute(editionA: fpA, editionB: fpB)

        let trebleIndices = ThirdOctaveBands.indices(from: 4_000, through: 16_000)
        XCTAssertFalse(trebleIndices.isEmpty)
        for idx in trebleIndices {
            XCTAssertGreaterThanOrEqual(
                diff.normalizedThirdOctaveDeltaDB[idx],
                2.5,
                "Expected >= +2.5 dB normalized delta at \(ThirdOctaveBands.labels[idx]) Hz, got \(diff.normalizedThirdOctaveDeltaDB[idx])"
            )
        }
        XCTAssertGreaterThan(diff.spectralTiltDBPerOctave, 0.25, "High-shelf boost must yield a positive spectral tilt")
    }

    // MARK: - 7. EditionAligner Offsets, Speed Drift & Uncorrelated Noise

    func testEditionAlignerRecoversKnownOffsetsSpeedDriftAndRejectsNoise() {
        let envA = makeRichNonPeriodicEnvelope(seconds: 45.0, rateHz: 100.0, seed: 0x1111_2222)

        // Known offsets: +0.25 s, -0.35 s, +7.0 s
        for expectedOffset in [0.25, -0.35, 7.0] {
            let shiftSamples = Int((expectedOffset * 100.0).rounded())
            let envB = shiftEnvelope(envA, bySamples: shiftSamples)
            let result = EditionAligner.align(envelopeA: envA, envelopeB: envB)

            XCTAssertTrue(result.isReliable, "Alignment should be reliable for offset \(expectedOffset) s (confidence = \(result.confidence))")
            XCTAssertEqual(result.offsetSeconds, expectedOffset, accuracy: 0.015)
            XCTAssertEqual(result.speedDriftPPM, 0.0, accuracy: 100.0)
        }

        // Known 0.3% speed drift (+3000 ppm: B runs 0.3% longer)
        let longEnvA = makeRichNonPeriodicEnvelope(seconds: 60.0, rateHz: 100.0, seed: 0x3333_4444)
        let driftedB = resampleEnvelope(longEnvA, speedFactor: 1.003)
        let driftResult = EditionAligner.align(envelopeA: longEnvA, envelopeB: driftedB)

        XCTAssertTrue(driftResult.isReliable, "0.3% speed drift alignment must be reliable (confidence = \(driftResult.confidence))")
        XCTAssertEqual(driftResult.speedDriftPPM, 3_000.0, accuracy: 150.0)
        XCTAssertEqual(driftResult.offsetSeconds, 0.0, accuracy: 0.02)

        // End-to-end MasterFingerprint alignment over synthesized audio with +0.25 s delay
        let sr = 16_000.0
        let audioSeconds = 20.0
        let frames = Int(sr * audioSeconds)
        var rng = SplitMix64(seed: 0x5555_6666)
        var audioA = [Float](repeating: 0, count: frames * 2)
        var pos = Int(sr * 0.5)
        while pos < frames - Int(sr * 0.5) {
            let burstFrames = Int(sr * (0.04 + 0.06 * rng.nextUnitDouble()))
            let amp = Float(0.3 + 0.6 * rng.nextUnitDouble())
            let freq = 220.0 + 880.0 * rng.nextUnitDouble()
            for k in 0..<burstFrames where pos + k < frames {
                let env = Float(sin(Double.pi * Double(k) / Double(burstFrames)))
                let s = amp * env * Float(sin(2.0 * Double.pi * freq * Double(k) / sr))
                audioA[(pos + k) * 2] = s
                audioA[(pos + k) * 2 + 1] = s
            }
            pos += Int(sr * (0.20 + 0.55 * rng.nextUnitDouble()))
        }
        let delayFrames = Int(sr * 0.25)
        var audioB = [Float](repeating: 0, count: frames * 2)
        for i in delayFrames..<frames {
            audioB[i * 2] = audioA[(i - delayFrames) * 2]
            audioB[i * 2 + 1] = audioA[(i - delayFrames) * 2 + 1]
        }

        let fpA = MasterFingerprintAnalyzer.analyzePCM(interleaved: audioA, sampleRate: sr, channels: 2)
        let fpB = MasterFingerprintAnalyzer.analyzePCM(interleaved: audioB, sampleRate: sr, channels: 2)
        let fpAlign = EditionAligner.align(fingerprintA: fpA, fingerprintB: fpB)
        XCTAssertTrue(fpAlign.isReliable)
        XCTAssertEqual(fpAlign.offsetSeconds, 0.25, accuracy: 0.015)

        // Uncorrelated random noise must be marked unreliable
        var rngNoiseA = SplitMix64(seed: 0xAAAA_0001)
        var rngNoiseB = SplitMix64(seed: 0xBBBB_0002)
        let noiseA = (0..<3_000).map { _ in Float(rngNoiseA.nextUnitDouble()) }
        let noiseB = (0..<3_000).map { _ in Float(rngNoiseB.nextUnitDouble()) }
        let noiseResult = EditionAligner.align(envelopeA: noiseA, envelopeB: noiseB)
        XCTAssertFalse(noiseResult.isReliable, "Uncorrelated random noise must yield isReliable == false (confidence = \(noiseResult.confidence))")
        XCTAssertLessThan(noiseResult.confidence, EditionAlignmentResult.reliabilityThreshold)
    }

    // MARK: - 8. MasterFingerprintCache Round-Trip & Corruption Resilience

    func testMasterFingerprintCacheRoundTripAndCorruptionResilience() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-wavel-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = MasterFingerprintCache(directoryURL: dir.appendingPathComponent("skmf", isDirectory: true), maxBytes: 1_048_576)

        let sr = 48_000.0
        let pcm = makeInterleavedStereoSine(frequencyHz: 1_000.0, peakDBFS: -18.0, sampleRate: sr, seconds: 2.0)
        let wavURL = dir.appendingPathComponent("cached_master.wav")
        try writeStereoWAV(interleaved: pcm, sampleRate: sr, to: wavURL)

        let track = Track(
            filePath: wavURL.path,
            format: .wav,
            codecName: "WAV PCM",
            sampleRate: 48_000,
            bitDepth: 32,
            channels: 2,
            durationSeconds: 2.0,
            isLossless: true,
            title: "Cached Master"
        )

        let analyzer = MasterFingerprintAnalyzer()
        let computed = try await analyzer.analyze(track: track, cache: cache)

        let key = MasterFingerprintCache.CacheKey.forTrack(track)
        let loaded = try XCTUnwrap(cache.load(for: key))
        XCTAssertEqual(loaded, computed)

        // Second analyze(track:cache:) hits cache directly and matches exactly
        let cachedHit = try await analyzer.analyze(track: track, cache: cache)
        XCTAssertEqual(cachedHit, computed)

        let cacheFile = cache.directoryURL.appendingPathComponent(key.filename)

        // 1. Corrupt magic bytes -> returns nil cleanly
        try Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02]).write(to: cacheFile)
        XCTAssertNil(cache.load(for: key))

        // 2. Truncated file -> returns nil cleanly
        cache.store(computed, for: key)
        let validBytes = try Data(contentsOf: cacheFile)
        try validBytes.prefix(validBytes.count - 12).write(to: cacheFile)
        XCTAssertNil(cache.load(for: key))

        // 3. Single-bit payload corruption -> caught by SHA-256 trailer -> returns nil cleanly
        cache.store(computed, for: key)
        var flipped = try Data(contentsOf: cacheFile)
        flipped[40] ^= 0x01
        try flipped.write(to: cacheFile)
        XCTAssertNil(cache.load(for: key))
    }

    // MARK: - 9. ABXComparatorEngine Override, Alignment & Missing-Match Warning

    func testABXComparatorLoudnessOverrideAlignmentAndMissingWarning() {
        let untaggedA = Track(filePath: "/tmp/editionA.flac", format: .flac, sampleRate: 44_100, bitDepth: 16, isLossless: true, title: "1984 CD")
        let untaggedB = Track(filePath: "/tmp/editionB.flac", format: .flac, sampleRate: 96_000, bitDepth: 24, isLossless: true, title: "2014 Remaster")

        // 1. Missing both ReplayGain tags and override -> warning emitted, gain 0 dB
        let missingConfig = ABXSessionConfig(trackA: untaggedA, trackB: untaggedB, trialCount: 8, loudnessMatchEnabled: true)
        XCTAssertFalse(missingConfig.hasMeasuredLoudnessMatch)
        XCTAssertNotNil(missingConfig.missingLoudnessMatchWarning)

        let engine = ABXComparatorEngine()
        engine.startSession(config: missingConfig)
        XCTAssertEqual(engine.loudnessMatchGainDbForB, 0.0, accuracy: 1e-6)

        // 2. Partial tags (only A tagged) without override -> still warns and refuses arbitrary bias
        let taggedA = Track(filePath: "/tmp/editionA.flac", format: .flac, sampleRate: 44_100, bitDepth: 16, isLossless: true, replayGainTrackDb: -4.0, title: "1984 CD")
        let partialConfig = ABXSessionConfig(trackA: taggedA, trackB: untaggedB, trialCount: 8, loudnessMatchEnabled: true)
        XCTAssertFalse(partialConfig.hasMeasuredLoudnessMatch)
        XCTAssertNotNil(partialConfig.missingLoudnessMatchWarning)
        engine.startSession(config: partialConfig)
        XCTAssertEqual(engine.loudnessMatchGainDbForB, 0.0, accuracy: 1e-6)

        // 3. Loudness match disabled -> no warning
        let disabledConfig = ABXSessionConfig(trackA: untaggedA, trackB: untaggedB, trialCount: 8, loudnessMatchEnabled: false)
        XCTAssertNil(disabledConfig.missingLoudnessMatchWarning)

        // 4. Measured loudnessMatchOverrideDb takes priority over ReplayGain tags + maps aligned B position
        let taggedB = Track(filePath: "/tmp/editionB.flac", format: .flac, sampleRate: 96_000, bitDepth: 24, isLossless: true, replayGainTrackDb: -7.5, title: "2014 Remaster")
        let alignedConfig = ABXSessionConfig(
            trackA: taggedA,
            trackB: taggedB,
            trialCount: 8,
            loudnessMatchEnabled: true,
            loudnessMatchOverrideDb: -4.15,
            alignmentOffsetSeconds: 0.412,
            alignmentDriftPPM: 3_000.0
        )
        XCTAssertTrue(alignedConfig.hasMeasuredLoudnessMatch)
        XCTAssertNil(alignedConfig.missingLoudnessMatchWarning)
        // t_B = 100.0 + 0.412 + (3000e-6 * 100.0) = 100.712
        XCTAssertEqual(alignedConfig.alignedPositionForB(fromPositionA: 100.0), 100.712, accuracy: 1e-6)
        XCTAssertEqual(alignedConfig.alignedPositionForB(fromPositionA: 0.0), 0.412, accuracy: 1e-6)

        let negativeOffsetConfig = ABXSessionConfig(
            trackA: taggedA,
            trackB: taggedB,
            alignmentOffsetSeconds: -2.0
        )
        XCTAssertEqual(negativeOffsetConfig.alignedPositionForB(fromPositionA: 0.5), 0.0, accuracy: 1e-6)

        var rng = SplitMix64(seed: 0xAB12_CD34)
        engine.startSession(config: alignedConfig, using: &rng)
        XCTAssertEqual(engine.loudnessMatchGainDbForB, -4.15, accuracy: 1e-6, "Measured override must take precedence over ReplayGain tags (-3.5 dB)")
        XCTAssertEqual(engine.alignedStartPosition(for: .a, fromPositionA: 50.0), 50.0, accuracy: 1e-6)
        XCTAssertEqual(engine.alignedStartPosition(for: .b, fromPositionA: 50.0), 50.562, accuracy: 1e-6)

        // Hidden X and Y positions must follow their hidden backing track without leaking identity
        let xTrack = engine.trackForAuditionSlot(.x)
        let yTrack = engine.trackForAuditionSlot(.y)
        let xPos = engine.alignedStartPosition(for: .x, fromPositionA: 50.0)
        let yPos = engine.alignedStartPosition(for: .y, fromPositionA: 50.0)
        XCTAssertEqual(xPos, xTrack?.id == taggedB.id ? 50.562 : 50.0, accuracy: 1e-6)
        XCTAssertEqual(yPos, yTrack?.id == taggedB.id ? 50.562 : 50.0, accuracy: 1e-6)
    }
}

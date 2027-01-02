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

    func testPracticeRatePipelineWSOLAEOFStaysInsideRealAudioForChordsAndStreaming() throws {
        // Verifies Fault #91 across 44.1, 48, 352.8, and 384 kHz for both an artificial C-major triad
        // (whose non-zero end sample previously caused normalized cross-correlation to chase artificial
        // zero padding and leave a silent hole or step click) and chunked streaming delivery.
        let drive = PracticeDrive(
            mode: .lock,
            rate: 0.75,
            sourceReference: .assumeA440,
            targetReferenceHz: nil,
            fineTrimCents: 0.0
        )

        for sampleRate in [44_100.0, 48_000.0, 352_800.0, 384_000.0] {
            let frameCount = Int(sampleRate.rounded()) // 1.0 second
            var inputL = [Float](repeating: 0, count: frameCount)
            var inputR = [Float](repeating: 0, count: frameCount)
            let freqs = [261.63, 329.63, 392.0]
            var maxInputStep: Float = 0
            for i in 0..<frameCount {
                let t = Double(i) / sampleRate
                var sample = 0.0
                for f in freqs { sample += 0.3 * sin(2.0 * Double.pi * f * t) }
                let s = Float(sample)
                inputL[i] = s
                inputR[i] = s
                if i > 0 { maxInputStep = max(maxInputStep, abs(s - inputL[i - 1])) }
            }

            let pipeline = try PracticeRatePipeline(drive: drive, sampleRate: sampleRate)
            var outL: [Float] = []
            var outR: [Float] = []
            let chunk = 4_096
            var offset = 0
            while offset < frameCount {
                let stop = min(frameCount, offset + chunk)
                let res = pipeline.process(
                    left: Array(inputL[offset..<stop]),
                    right: Array(inputR[offset..<stop]),
                    final: stop == frameCount
                )
                outL.append(contentsOf: res.left)
                outR.append(contentsOf: res.right)
                offset = stop
            }

            let expectedFrames = Int((Double(frameCount) / 0.75).rounded())
            XCTAssertEqual(outL.count, expectedFrames, "Unexpected streamed output count at \(sampleRate) Hz")
            XCTAssertEqual(outR.count, expectedFrames, "Unexpected streamed right count at \(sampleRate) Hz")

            let tail20msFrames = Int((0.020 * sampleRate).rounded())
            let tail20msRMSLeft = rms(outL.suffix(tail20msFrames))
            let tail20msRMSRight = rms(outR.suffix(tail20msFrames))
            // Chord ideal RMS is sqrt(3 * 0.3^2 / 2) ≈ 0.367; previously collapsed to ~0.012 at 44.1/352.8 kHz.
            XCTAssertGreaterThan(
                tail20msRMSLeft, 0.2,
                "Chord final 20 ms left RMS at \(sampleRate) Hz collapsed to \(tail20msRMSLeft)"
            )
            XCTAssertGreaterThan(
                tail20msRMSRight, 0.2,
                "Chord final 20 ms right RMS at \(sampleRate) Hz collapsed to \(tail20msRMSRight)"
            )

            // Verify no hard step click in the final 100 ms.
            let tail100ms = outL.suffix(Int((0.100 * sampleRate).rounded()))
            var maxTailStep: Float = 0
            var prev = tail100ms.first ?? 0
            for s in tail100ms.dropFirst() {
                maxTailStep = max(maxTailStep, abs(s - prev))
                prev = s
            }
            XCTAssertLessThan(
                maxTailStep, maxInputStep * 2.5,
                "Click detected in final 100 ms at \(sampleRate) Hz: max step \(maxTailStep) vs input \(maxInputStep)"
            )
        }
    }

    // MARK: - 2. HarmonicKeyAnalyzer Single-Pass FFT Cache Verification

    private func synthesizeChordProgression(
        tonicPitchClass: Int,
        isMajor: Bool,
        sampleRate: Double,
        referenceA4Hz: Double = 440.0,
        chordDurationSeconds: Double = 0.75
    ) -> [Float] {
        let chords: [[Int]] = isMajor
            ? [[0, 4, 7], [5, 9, 12], [7, 11, 14], [0, 4, 7]]
            : [[0, 3, 7], [5, 8, 12], [7, 11, 14], [0, 3, 7]]
        let framesPerChord = Int((sampleRate * chordDurationSeconds).rounded())
        var mono = [Float](repeating: 0, count: framesPerChord * chords.count)
        let harmonics: [(Double, Double)] = [(1.0, 1.0), (2.0, 0.45), (3.0, 0.25), (4.0, 0.12)]
        let twoPiOverSR = 2.0 * Double.pi / sampleRate
        let attackFrames = max(1.0, sampleRate * 0.015)
        let releaseFrames = max(1.0, sampleRate * 0.025)

        for (chordIdx, intervals) in chords.enumerated() {
            var voices: [(hz: Double, amp: Double)] = []
            for interval in intervals {
                let midi = 48 + tonicPitchClass + interval
                voices.append((referenceA4Hz * pow(2.0, Double(midi - 69) / 12.0), 1.0))
            }
            let bassMidi = 36 + tonicPitchClass + intervals[0]
            voices.append((referenceA4Hz * pow(2.0, Double(bassMidi - 69) / 12.0), 0.7))

            let baseOffset = chordIdx * framesPerChord
            for n in 0..<framesPerChord {
                let env = min(1.0, Double(n) / attackFrames) * min(1.0, Double(framesPerChord - 1 - n) / releaseFrames)
                var s = 0.0
                for v in voices {
                    for (mult, amp) in harmonics {
                        s += v.amp * amp * sin(twoPiOverSR * v.hz * mult * Double(n))
                    }
                }
                mono[baseOffset + n] = Float(0.14 * env * s)
            }
        }
        return mono
    }

    func testHarmonicKeyAnalyzerExactKeyConfidenceAndTuningAt44k1And96kHz() {
        // C major at 44.1 kHz (concert pitch A4 = 440 Hz)
        let cMajor44k = synthesizeChordProgression(tonicPitchClass: 0, isMajor: true, sampleRate: 44_100.0)
        let res44k = HarmonicKeyAnalyzer.analyze(monoSamples: cMajor44k, sampleRate: 44_100.0)
        XCTAssertEqual(res44k.key, HarmonicKey.from(pitchClass: 0, isMajor: true))
        XCTAssertGreaterThan(res44k.confidence, 0.3)
        XCTAssertEqual(res44k.tuningCents, 0.0, accuracy: 2.0)

        // G major at 96 kHz (exercises anti-aliased decimation + cached Pass-1 FFTs)
        let gMajor96k = synthesizeChordProgression(tonicPitchClass: 7, isMajor: true, sampleRate: 96_000.0)
        let res96k = HarmonicKeyAnalyzer.analyze(monoSamples: gMajor96k, sampleRate: 96_000.0)
        XCTAssertEqual(res96k.key, HarmonicKey.from(pitchClass: 7, isMajor: true))
        XCTAssertGreaterThan(res96k.confidence, 0.3)
        XCTAssertEqual(res96k.tuningCents, 0.0, accuracy: 2.0)

        // Detuned +25 cents A minor at 44.1 kHz (A4 = 440 * 2^(25/1200))
        let detunedA4 = 440.0 * pow(2.0, 25.0 / 1200.0)
        let aMinorDetuned = synthesizeChordProgression(
            tonicPitchClass: 9,
            isMajor: false,
            sampleRate: 44_100.0,
            referenceA4Hz: detunedA4
        )
        let resDetuned = HarmonicKeyAnalyzer.analyze(monoSamples: aMinorDetuned, sampleRate: 44_100.0)
        XCTAssertEqual(resDetuned.key, HarmonicKey.from(pitchClass: 9, isMajor: false))
        XCTAssertGreaterThan(resDetuned.confidence, 0.4)
        XCTAssertEqual(resDetuned.tuningCents, 25.0, accuracy: 3.0)
    }

    func testHarmonicKeyAnalyzerStillComputesChromaWhenTuningRangeIsEmpty() {
        // At sampleRate = 200 Hz, binHz = 200 / 8192 = 0.024414 Hz:
        // tuningLowBin = ceil(110 / binHz) = 4506 > tuningHighBin = 4094 (empty tuning range),
        // while chromaLowBin = floor(55 / binHz) = 2252 <= chromaHighBin = 4095 (55..100 Hz active).
        // Pass 1 must still compute & cache FFTs so Pass 2 produces valid chroma rather than .silent.
        let sr = 200.0
        let count = 8_192
        let c2 = 440.0 * pow(2.0, Double(36 - 69) / 12.0) // ~65.41 Hz
        let e2 = 440.0 * pow(2.0, Double(40 - 69) / 12.0) // ~82.41 Hz
        let g2 = 440.0 * pow(2.0, Double(43 - 69) / 12.0) // ~98.00 Hz
        let twoPiOverSR = 2.0 * Double.pi / sr
        var mono = [Float](repeating: 0, count: count)
        for n in 0..<count {
            let t = twoPiOverSR * Double(n)
            mono[n] = Float(0.25 * (sin(c2 * t) + sin(e2 * t) + sin(g2 * t)))
        }

        let res = HarmonicKeyAnalyzer.analyze(monoSamples: mono, sampleRate: sr)
        XCTAssertEqual(res.tuningCents, 0.0, accuracy: 1e-12)
        XCTAssertNotNil(res.key, "Pass 2 chroma must not be skipped when tuningHighBin < tuningLowBin")
        let triadEnergy = res.chromaProfile[0] + res.chromaProfile[4] + res.chromaProfile[7]
        XCTAssertGreaterThan(triadEnergy, 0.8, "Expected C-E-G chroma energy to dominate, got \(triadEnergy)")
    }

    // MARK: - 3. ITU-R BS.1770-4 / BS.1770-5 6.1 & 7.1 Surround Channel Weights

    func testLoudnessChannelWeightsFollowBS1770For61And71Surround() {
        let sur = LoudnessChannelWeights.surround

        // 5.1 (L, R, C, LFE, Ls, Rs): Ls/Rs at slots 4 & 5 carry +1.5 dB; LFE excluded.
        let weights51 = (0..<6).map { LoudnessChannelWeights.weight(channel: $0, of: 6) }
        XCTAssertEqual(weights51, [1, 1, 1, 0, sur, sur])

        // 6.1 (L, R, C, LFE, Ls, Rs, Cs): rear center Cs (180 deg, slot 6) has unity weight 1.0.
        let weights61 = (0..<7).map { LoudnessChannelWeights.weight(channel: $0, of: 7) }
        XCTAssertEqual(weights61, [1, 1, 1, 0, sur, sur, 1])

        // 7.1 (L, R, C, LFE, Ls, Rs, Lrs, Rrs): rear surrounds Lrs/Rrs (±135..150 deg, slots 6 & 7)
        // have unity weight 1.0 per ITU-R BS.1770-4 / BS.1770-5 Table 3 and Report BS.2217.
        let weights71 = (0..<8).map { LoudnessChannelWeights.weight(channel: $0, of: 8) }
        XCTAssertEqual(weights71, [1, 1, 1, 0, sur, sur, 1, 1])

        // End-to-end BroadcastLoudnessDetector verification at 48 kHz on isolated 7.1 rear surrounds
        // (slots 6 & 7 at -23 dBFS peak 1 kHz sine -> exact -23.0 LUFS, not -21.5 LUFS) and all 7 active channels.
        let sr = 48_000.0
        let frames = 48_000 * 5
        let amp23 = Float(pow(10.0, -23.0 / 20.0))
        let amp28 = Float(pow(10.0, -28.0 / 20.0))
        let omega = 2.0 * Double.pi * 1_000.0 / sr

        var rearOnly = [Float](repeating: 0, count: frames * 8)
        var allSeven = [Float](repeating: 0, count: frames * 8)
        for i in 0..<frames {
            let s = Float(sin(omega * Double(i)))
            let base = i * 8
            rearOnly[base + 6] = amp23 * s
            rearOnly[base + 7] = amp23 * s
            for ch in [0, 1, 2, 4, 5, 6, 7] {
                allSeven[base + ch] = amp28 * s
            }
        }

        var detRear = BroadcastLoudnessDetector(sampleRate: sr)
        rearOnly.withUnsafeBufferPointer { buf in
            detRear.processInterleaved(buf.baseAddress!, frameCount: frames, channels: 8, sampleRate: sr)
        }
        XCTAssertEqual(Double(detRear.integratedLUFS), -23.0, accuracy: 0.05,
                       "7.1 rear surrounds (Lrs/Rrs) must have unity BS.1770 weight (0 dB, not +1.5 dB)")

        var detAll = BroadcastLoudnessDetector(sampleRate: sr)
        allSeven.withUnsafeBufferPointer { buf in
            detAll.processInterleaved(buf.baseAddress!, frameCount: frames, channels: 8, sampleRate: sr)
        }
        // Expected: -28.0 + 10*log10((5*1.0 + 2*1.4125375446227544) / 2.0) = -22.075 LUFS
        let expectedAll = -28.0 + 10.0 * log10((5.0 + 2.0 * sur) / 2.0)
        XCTAssertEqual(Double(detAll.integratedLUFS), expectedAll, accuracy: 0.05,
                       "7.1 all-channel integrated loudness must match ITU-R BS.1770-4 / BS.2217")
    }
}

import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class WaveNAudioDSPTests: XCTestCase {

    // MARK: - Helpers

    private func makeSine(
        frequencyHz: Double,
        sampleRate: Double,
        frameCount: Int,
        amplitude: Float = 0.25
    ) -> [Float] {
        let step = 2.0 * Double.pi * frequencyHz / sampleRate
        return (0..<frameCount).map { i in
            amplitude * Float(sin(step * Double(i)))
        }
    }

    private func rms(of samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return 0.0 }
        let sumSq = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return sqrt(sumSq / Double(samples.count))
    }

    private func writeStereoWAV(
        left: [Float],
        right: [Float],
        sampleRate: Double,
        to url: URL
    ) throws {
        let frames = min(left.count, right.count)
        let fmt = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)))
        buf.frameLength = AVAudioFrameCount(frames)
        if let ch = buf.floatChannelData {
            for i in 0..<frames {
                ch[0][i] = left[i]
                ch[1][i] = right[i]
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
        try file.write(from: buf)
    }

    /// Generates a deterministic non-periodic broadband + transient stereo signal for offset recovery tests.
    private func makeTestSignal(sampleRate: Double, frames: Int) -> (left: [Float], right: [Float]) {
        var state: UInt64 = 0xCAFE_BABE_1234_5678
        var left = [Float](repeating: 0.0, count: frames)
        var right = [Float](repeating: 0.0, count: frames)
        let twoPi = 2.0 * Double.pi
        for i in 0..<frames {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let n1 = Float(Double(state >> 11) / Double(UInt64(1) << 53) * 2.0 - 1.0)
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let n2 = Float(Double(state >> 11) / Double(UInt64(1) << 53) * 2.0 - 1.0)

            let t = Double(i) / sampleRate
            let chirp = Float(sin(twoPi * (180.0 * t + 650.0 * t * t)))
            let env = Float(0.5 - 0.5 * cos(twoPi * Double(i) / Double(max(1, frames - 1))))
            left[i] = (0.35 * chirp + 0.12 * n1) * (0.2 + 0.8 * env)
            right[i] = (0.30 * chirp + 0.12 * n2) * (0.2 + 0.8 * env)
        }
        return (left, right)
    }

    // MARK: - 1. BiquadFilter (.notch, .bandPass, .allPass) & EqualizerAPO Export

    func testBiquadNotchBandPassAndAllPassResponses() {
        let sr = 48_000.0
        let fc = 1_000.0
        let q = 4.0

        // 1) Notch: deep null at fc, unity far below and far above fc
        let notch = BiquadCoefficients.design(type: .notch, frequencyHz: fc, sampleRate: sr, q: q)
        XCTAssertLessThan(notch.magnitudeResponseDb(atFrequencyHz: fc, sampleRate: sr), -80.0)
        XCTAssertEqual(notch.magnitudeResponseDb(atFrequencyHz: 100.0, sampleRate: sr), 0.0, accuracy: 0.15)
        XCTAssertEqual(notch.magnitudeResponseDb(atFrequencyHz: 10_000.0, sampleRate: sr), 0.0, accuracy: 0.15)

        // Verify time-domain stereo notch rejection at 1 kHz vs passthrough at 100 Hz
        let frames = 24_000
        var fcL = makeSine(frequencyHz: fc, sampleRate: sr, frameCount: frames, amplitude: 0.5)
        var awayR = makeSine(frequencyHz: 100.0, sampleRate: sr, frameCount: frames, amplitude: 0.5)
        let inFcRMS = rms(of: fcL[12_000..<frames])
        let inAwayRMS = rms(of: awayR[12_000..<frames])

        var notchFilter = StereoBiquadFilter(coefficients: notch)
        fcL.withUnsafeMutableBufferPointer { lBuf in
            awayR.withUnsafeMutableBufferPointer { rBuf in
                notchFilter.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }
        let notchFcDb = 20.0 * log10(max(1e-9, rms(of: fcL[12_000..<frames]) / inFcRMS))
        let notchAwayDb = 20.0 * log10(max(1e-9, rms(of: awayR[12_000..<frames]) / inAwayRMS))
        XCTAssertLessThan(notchFcDb, -40.0)
        XCTAssertEqual(notchAwayDb, 0.0, accuracy: 0.25)

        // 2) BandPass (constant 0 dB peak): exact 0 dB peak at fc, strong attenuation far from fc
        let bp = BiquadCoefficients.design(type: .bandPass, frequencyHz: fc, sampleRate: sr, q: q)
        XCTAssertEqual(bp.magnitudeResponseDb(atFrequencyHz: fc, sampleRate: sr), 0.0, accuracy: 0.02)
        XCTAssertLessThan(bp.magnitudeResponseDb(atFrequencyHz: 100.0, sampleRate: sr), -25.0)
        XCTAssertLessThan(bp.magnitudeResponseDb(atFrequencyHz: 10_000.0, sampleRate: sr), -25.0)

        var bpFcL = makeSine(frequencyHz: fc, sampleRate: sr, frameCount: frames, amplitude: 0.5)
        var bpAwayR = makeSine(frequencyHz: 10_000.0, sampleRate: sr, frameCount: frames, amplitude: 0.5)
        let bpInFcRMS = rms(of: bpFcL[12_000..<frames])
        let bpInAwayRMS = rms(of: bpAwayR[12_000..<frames])

        var bpFilter = StereoBiquadFilter(coefficients: bp)
        bpFcL.withUnsafeMutableBufferPointer { lBuf in
            bpAwayR.withUnsafeMutableBufferPointer { rBuf in
                bpFilter.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }
        let bpFcDb = 20.0 * log10(max(1e-9, rms(of: bpFcL[12_000..<frames]) / bpInFcRMS))
        let bpAwayDb = 20.0 * log10(max(1e-9, rms(of: bpAwayR[12_000..<frames]) / bpInAwayRMS))
        XCTAssertEqual(bpFcDb, 0.0, accuracy: 0.15)
        XCTAssertLessThan(bpAwayDb, -24.0)

        // 3) AllPass: flat 0.00 dB magnitude across the full audio band while rotating phase at fc
        let ap = BiquadCoefficients.design(type: .allPass, frequencyHz: fc, sampleRate: sr, q: 1.0)
        for testFreq in [30.0, 100.0, 500.0, 1_000.0, 4_000.0, 12_000.0, 20_000.0] {
            XCTAssertEqual(
                ap.magnitudeResponseDb(atFrequencyHz: testFreq, sampleRate: sr),
                0.0,
                accuracy: 1e-6,
                "AllPass must have unity magnitude at \(testFreq) Hz"
            )
        }
        let apAtFc = ap.complexResponse(atFrequencyHz: fc, sampleRate: sr)
        XCTAssertEqual(apAtFc.magnitudeDb, 0.0, accuracy: 1e-6)
        // Phase passes through ±π at center frequency
        XCTAssertEqual(abs(apAtFc.phaseRadians), Double.pi, accuracy: 0.05)

        // 4) EqualizerAPO export emits NO, BP, AP and round-trips through parseAutoEQText
        let bands = [
            EQBand(frequencyHz: 6_500.0, gainDb: 0.0, q: 6.0, filterType: .notch, isEnabled: true),
            EQBand(frequencyHz: 1_000.0, gainDb: 0.0, q: 2.0, filterType: .bandPass, isEnabled: true),
            EQBand(frequencyHz: 400.0, gainDb: 0.0, q: 0.71, filterType: .allPass, isEnabled: true)
        ]
        let exported = EqualizerAPOExporter.exportText(name: "WaveN Filters", preampDb: 0.0, parametricBands: bands)
        XCTAssertTrue(exported.contains("ON NO Fc 6500.0 Hz Q 6.00"))
        XCTAssertTrue(exported.contains("ON BP Fc 1000.0 Hz Q 2.00"))
        XCTAssertTrue(exported.contains("ON AP Fc 400.0 Hz Q 0.71"))

        let reparsed = HeadphoneProfile.parseAutoEQText(exported, name: "WaveN RoundTrip")
        XCTAssertEqual(reparsed?.bands.count, 3)
        XCTAssertEqual(reparsed?.bands[0].filterType, .notch)
        XCTAssertEqual(reparsed?.bands[1].filterType, .bandPass)
        XCTAssertEqual(reparsed?.bands[2].filterType, .allPass)
    }

    // MARK: - 2. NightContourDSP (ISO 226:2023 Dynamic Loudness Compensation)

    func testNightContourDSPBitIdenticalAtReferenceBoostsWhenAttenuatedAndBypassesOnProtectedOutput() {
        let sr = 48_000.0
        let dsp = NightContourDSP(sampleRate: sr)
        let frames = 16_384

        // 1) Enabled at reference SPL (volume = 1.0, LUFS = -14.0 -> 0 dB attenuation) => exact bit-identical passthrough
        let referenceSettings = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 78.0,
            listeningVolumeLinear: 1.0,
            targetTrackLUFS: -14.0
        )
        XCTAssertEqual(referenceSettings.computedBassBoostDb, 0.0, accuracy: 1e-9)
        XCTAssertEqual(referenceSettings.computedTrebleBoostDb, 0.0, accuracy: 1e-9)

        dsp.configure(referenceSettings)
        XCTAssertFalse(dsp.isAudioThreadActive)

        let origL = makeSine(frequencyHz: 40.0, sampleRate: sr, frameCount: frames, amplitude: 0.25)
        let origR = makeSine(frequencyHz: 14_000.0, sampleRate: sr, frameCount: frames, amplitude: 0.25)
        var refL = origL
        var refR = origR
        refL.withUnsafeMutableBufferPointer { lBuf in
            refR.withUnsafeMutableBufferPointer { rBuf in
                dsp.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }
        XCTAssertEqual(refL, origL, "At reference SPL NightContourDSP must be exact bit-identical passthrough")
        XCTAssertEqual(refR, origR, "At reference SPL NightContourDSP must be exact bit-identical passthrough")

        // 2) At -24 dB attenuation below reference SPL => measurable low-shelf bass and high-shelf treble lift
        let minus24Linear = pow(10.0, -24.0 / 20.0)
        let quietSettings = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 78.0,
            listeningVolumeLinear: minus24Linear,
            targetTrackLUFS: -14.0
        )
        XCTAssertGreaterThan(quietSettings.computedBassBoostDb, 2.0)
        XCTAssertGreaterThan(quietSettings.computedTrebleBoostDb, 0.5)

        dsp.configure(quietSettings)
        XCTAssertTrue(dsp.isAudioThreadActive)

        var quietL = origL // 40 Hz bass probe
        var quietR = origR // 14 kHz treble probe
        quietL.withUnsafeMutableBufferPointer { lBuf in
            quietR.withUnsafeMutableBufferPointer { rBuf in
                dsp.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }

        let bassLiftDb = 20.0 * log10(rms(of: quietL[6_000..<frames]) / rms(of: origL[6_000..<frames]))
        let trebleLiftDb = 20.0 * log10(rms(of: quietR[6_000..<frames]) / rms(of: origR[6_000..<frames]))
        XCTAssertGreaterThan(bassLiftDb, 1.5, "Expected measurable bass shelf lift at -24 dB listening level")
        XCTAssertGreaterThan(trebleLiftDb, 0.4, "Expected measurable treble shelf lift at -24 dB listening level")

        // 3) Immediate zero-CPU bit-identical bypass on Protected / DoP output
        dsp.setProtectedOutputBypass(true)
        XCTAssertFalse(dsp.isAudioThreadActive)

        var protectedL = origL
        var protectedR = origR
        protectedL.withUnsafeMutableBufferPointer { lBuf in
            protectedR.withUnsafeMutableBufferPointer { rBuf in
                dsp.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }
        XCTAssertEqual(protectedL, origL, "Protected/DoP bypass must immediately produce bit-identical passthrough")
        XCTAssertEqual(protectedR, origR, "Protected/DoP bypass must immediately produce bit-identical passthrough")
    }

    // MARK: - 3. EarMatchSweepGenerator Safety Ceiling, Energy & Click-Free Endpoints

    func testEarMatchSweepGeneratorSafetyCeilingEnergyAndClickFreeEndpointsAcrossAllModes() {
        let sr = 48_000.0
        let maxAllowedPeak = Float(pow(10.0, -24.0 / 20.0)) + 1e-5

        for mode in EarMatchMode.allCases {
            // Attempt an unsafe 0.0 dBFS request; both config and generator must hard-cap <= -24.0 dBFS
            let config = EarMatchProbeConfig(
                mode: mode,
                frequencyHz: 2_000.0,
                levelDBFS: 0.0,
                balance: 0.0,
                bandwidthOctaves: 1.0 / 3.0,
                durationSeconds: 0.5
            )
            let rendered = EarMatchSweepGenerator.render(config: config, sampleRate: sr)
            XCTAssertEqual(rendered.left.count, rendered.right.count)
            XCTAssertGreaterThan(rendered.left.count, 1_000)

            // Every sample must be finite and <= -24 dBFS
            var maxAbs: Float = 0.0
            for i in 0..<rendered.left.count {
                let l = rendered.left[i]
                let r = rendered.right[i]
                XCTAssertTrue(l.isFinite, "Non-finite left sample in mode \(mode)")
                XCTAssertTrue(r.isFinite, "Non-finite right sample in mode \(mode)")
                maxAbs = max(maxAbs, abs(l), abs(r))
            }
            XCTAssertLessThanOrEqual(
                maxAbs,
                maxAllowedPeak,
                "Mode \(mode) exceeded -24 dBFS safety ceiling (\(maxAbs) > \(maxAllowedPeak))"
            )

            // Must have meaningful non-zero psychoacoustic energy
            let energyL = rms(of: rendered.left[...])
            let energyR = rms(of: rendered.right[...])
            XCTAssertGreaterThan(energyL, 0.005, "Mode \(mode) left channel has insufficient energy")
            XCTAssertGreaterThan(energyR, 0.005, "Mode \(mode) right channel has insufficient energy")

            // Click-free exact zero endpoints
            XCTAssertEqual(rendered.left.first, 0.0, "Mode \(mode) left start must be 0.0")
            XCTAssertEqual(rendered.right.first, 0.0, "Mode \(mode) right start must be 0.0")
            XCTAssertEqual(rendered.left.last, 0.0, "Mode \(mode) left end must be 0.0")
            XCTAssertEqual(rendered.right.last, 0.0, "Mode \(mode) right end must be 0.0")
        }

        // Verify phantomCenterBalance shifts L/R energy cleanly under balance
        let leftBiased = EarMatchSweepGenerator.render(
            config: EarMatchProbeConfig(
                mode: .phantomCenterBalance,
                frequencyHz: 1_000.0,
                levelDBFS: -24.0,
                balance: -0.75,
                durationSeconds: 0.4
            ),
            sampleRate: sr
        )
        XCTAssertGreaterThan(rms(of: leftBiased.left[...]), rms(of: leftBiased.right[...]) * 2.0)
    }

    // MARK: - 4. BinaryPCMComparator (Bit-Exact, Shifted Offset Recovery, 1-Sample Diff)

    func testBinaryPCMComparatorBitExactShiftedOffsetAndSingleSampleDiff() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk-waven-pcm-cmp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000.0
        let frames = 24_000 // 0.5 s
        let signal = makeTestSignal(sampleRate: sr, frames: frames)

        let urlA = dir.appendingPathComponent("master_a.wav")
        let urlCopy = dir.appendingPathComponent("master_copy.wav")
        try writeStereoWAV(left: signal.left, right: signal.right, sampleRate: sr, to: urlA)
        try writeStereoWAV(left: signal.left, right: signal.right, sampleRate: sr, to: urlCopy)

        // 1) Identical WAVs => bit-exact, 0 differing samples, matching SHA-256
        let exact = try await BinaryPCMComparator.compare(urlA: urlA, urlB: urlCopy, alignOffset: true)
        XCTAssertTrue(exact.isBitExact)
        XCTAssertTrue(exact.isWithinTolerance)
        XCTAssertFalse(exact.wasTruncated)
        XCTAssertEqual(exact.comparedFrames, frames)
        XCTAssertEqual(exact.differingSamples, 0)
        XCTAssertEqual(exact.offsetFrames, 0)
        XCTAssertEqual(exact.maxSampleDelta, 0.0, accuracy: 1e-9)
        XCTAssertEqual(exact.pcmSHA256A, exact.pcmSHA256B)
        XCTAssertEqual(exact.pcmSHA256A.count, 64)
        XCTAssertNil(exact.formatMismatchReason)

        // 2) Shifted copy (+257 leading zero frames prepended to B) => recovers exact +257 sample lag,
        //    isWithinTolerance == true, but strict isBitExact == false (non-zero offset & differing lengths)
        let shift = 257
        let shiftedL = [Float](repeating: 0.0, count: shift) + signal.left
        let shiftedR = [Float](repeating: 0.0, count: shift) + signal.right
        let urlShifted = dir.appendingPathComponent("master_shifted.wav")
        try writeStereoWAV(left: shiftedL, right: shiftedR, sampleRate: sr, to: urlShifted)

        let aligned = try await BinaryPCMComparator.compare(urlA: urlA, urlB: urlShifted, alignOffset: true)
        XCTAssertFalse(aligned.isBitExact)
        XCTAssertTrue(aligned.isWithinTolerance)
        XCTAssertFalse(aligned.wasTruncated)
        XCTAssertEqual(aligned.offsetFrames, shift)
        XCTAssertEqual(aligned.comparedFrames, frames)
        XCTAssertEqual(aligned.differingSamples, 0)
        XCTAssertLessThanOrEqual(aligned.maxSampleDelta, BinaryPCMComparator.sampleTolerance)
        XCTAssertNotEqual(aligned.pcmSHA256A, aligned.pcmSHA256B)

        // 3) Single-sample altered WAV => detects exact 1 differing sample and accurate delta
        var alteredL = signal.left
        let injectedDelta: Float = 0.025
        alteredL[frames / 2] += injectedDelta
        let urlAltered = dir.appendingPathComponent("master_1sample_diff.wav")
        try writeStereoWAV(left: alteredL, right: signal.right, sampleRate: sr, to: urlAltered)

        let diff = try await BinaryPCMComparator.compare(urlA: urlA, urlB: urlAltered, alignOffset: true)
        XCTAssertFalse(diff.isBitExact)
        XCTAssertFalse(diff.isWithinTolerance)
        XCTAssertFalse(diff.wasTruncated)
        XCTAssertEqual(diff.offsetFrames, 0)
        XCTAssertEqual(diff.comparedFrames, frames)
        XCTAssertEqual(diff.differingSamples, 1)
        XCTAssertEqual(diff.maxSampleDelta, Double(injectedDelta), accuracy: 1e-5)
        XCTAssertEqual(diff.maxDeltaDB, 20.0 * log10(Double(injectedDelta)), accuracy: 0.05)
        XCTAssertNotEqual(diff.pcmSHA256A, diff.pcmSHA256B)
    }

    func testBinaryPCMComparatorEmptyRejectionTinyDiffStrictBitExactAndEOFSHA256() async throws {
        // 1) Empty streams are ALWAYS rejected (even when both are empty)
        let bothEmpty = BinaryPCMComparator.comparePCM(
            leftA: [], rightA: [], sampleRateA: 48_000, channelsA: 2,
            leftB: [], rightB: [], sampleRateB: 48_000, channelsB: 2,
            alignOffset: true
        )
        XCTAssertFalse(bothEmpty.isBitExact)
        XCTAssertFalse(bothEmpty.isWithinTolerance)
        XCTAssertEqual(bothEmpty.formatMismatchReason, "Empty audio stream")

        let oneEmpty = BinaryPCMComparator.comparePCM(
            leftA: [0.25, -0.25], rightA: [0.25, -0.25], sampleRateA: 48_000, channelsA: 2,
            leftB: [], rightB: [], sampleRateB: 48_000, channelsB: 2,
            alignOffset: true
        )
        XCTAssertFalse(oneEmpty.isBitExact)
        XCTAssertEqual(oneEmpty.formatMismatchReason, "Empty audio stream")

        // 2) Sub-tolerance 1e-7 diff => strict isBitExact == false, differingSamples == 1, isWithinTolerance == true!
        let baseL: [Float] = [0.5, -0.25, 0.125, -0.5]
        let baseR: [Float] = [-0.5, 0.25, -0.125, 0.5]
        var tinyDiffL = baseL
        tinyDiffL[0] = baseL[0] + Float(1e-7) // ULP at 0.5 is ~5.96e-8, so Float32 values strictly differ
        XCTAssertNotEqual(tinyDiffL[0], baseL[0])

        let tinyResult = BinaryPCMComparator.comparePCM(
            leftA: baseL, rightA: baseR, sampleRateA: 48_000, channelsA: 2,
            leftB: tinyDiffL, rightB: baseR, sampleRateB: 48_000, channelsB: 2,
            alignOffset: true
        )
        XCTAssertFalse(tinyResult.isBitExact, "1e-7 sample difference must NOT be reported as bit-exact")
        XCTAssertTrue(tinyResult.isWithinTolerance, "1e-7 difference is <= 1e-6 tolerance")
        XCTAssertEqual(tinyResult.differingSamples, 1)
        XCTAssertGreaterThan(tinyResult.maxSampleDelta, 0.0)
        XCTAssertLessThanOrEqual(tinyResult.maxSampleDelta, BinaryPCMComparator.sampleTolerance)
        XCTAssertNotEqual(tinyResult.pcmSHA256A, tinyResult.pcmSHA256B)

        // 3) Truncated comparison streams full-file SHA-256 to EOF and refuses isBitExact == true
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk-waven-pcm-eof-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sr = 48_000.0
        let totalFrames = 16_000
        let sig = makeTestSignal(sampleRate: sr, frames: totalFrames)
        var tailModifiedL = sig.left
        tailModifiedL[12_000] += 0.25 // Difference AFTER maxFramesToCompare=4_000!

        let urlA = dir.appendingPathComponent("full_a.wav")
        let urlB = dir.appendingPathComponent("full_b.wav")
        try writeStereoWAV(left: sig.left, right: sig.right, sampleRate: sr, to: urlA)
        try writeStereoWAV(left: tailModifiedL, right: sig.right, sampleRate: sr, to: urlB)

        let truncated = try await BinaryPCMComparator.compare(
            urlA: urlA,
            urlB: urlB,
            alignOffset: false,
            maxFramesToCompare: 4_000
        )
        XCTAssertTrue(truncated.wasTruncated)
        XCTAssertFalse(truncated.isBitExact, "Truncated prefix comparison must NEVER claim bit-exact")
        XCTAssertEqual(truncated.comparedFrames, 4_000)
        XCTAssertNotEqual(truncated.pcmSHA256A, truncated.pcmSHA256B, "Full-file SHA-256 must stream past cap all the way to EOF")

        // Two equal files stay equal, however long they are: the hash covers all of both.
        let same = try await BinaryPCMComparator.compare(urlA: urlA, urlB: urlA, alignOffset: false, maxFramesToCompare: 4_000)
        XCTAssertTrue(same.isBitExact)
        XCTAssertFalse(same.wasTruncated)
    }

    // MARK: - 5. ClippingDetector, ClippingMetrics & SignalPathBuilder Integration

    func testClippingDetectorCountsExactSamplesComputesAttenuationAndResetsCleanly() {
        let detector = ClippingDetector()
        XCTAssertEqual(detector.snapshot(), .zero)

        // Clean buffer below full scale -> zero clips, 0.0 dB suggested attenuation
        let cleanL: [Float] = [0.1, -0.5, 0.99, -0.999]
        let cleanR: [Float] = [-0.2, 0.4, -0.8, 0.95]
        cleanL.withUnsafeBufferPointer { lPtr in
            cleanR.withUnsafeBufferPointer { rPtr in
                detector.observeStereo(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: cleanL.count)
            }
        }
        let cleanSnap = detector.snapshot()
        XCTAssertFalse(cleanSnap.isClipped)
        XCTAssertEqual(cleanSnap.clippedSampleCount, 0)
        XCTAssertEqual(cleanSnap.peakLinear, 0.999, accuracy: 1e-6)
        XCTAssertEqual(cleanSnap.suggestedAttenuationDb, 0.0, accuracy: 1e-9)

        // Buffer with exactly 5 samples having abs(sample) > 1.0 (peak = 2.0 -> -(6.0206 + 0.5) ≈ -6.5206 dB)
        let hotL: [Float] = [1.05, -1.25, 0.5, -2.0]   // 3 clipped samples
        let hotR: [Float] = [0.25, 1.5, -1.05, 0.9]    // 2 clipped samples -> total = 5
        hotL.withUnsafeBufferPointer { lPtr in
            hotR.withUnsafeBufferPointer { rPtr in
                detector.observeStereo(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: hotL.count)
            }
        }

        let hotSnap = detector.snapshot()
        XCTAssertTrue(hotSnap.isClipped)
        XCTAssertEqual(hotSnap.clippedSampleCount, 5)
        XCTAssertEqual(hotSnap.peakLinear, 2.0, accuracy: 1e-6)
        let expectedAtten = -(20.0 * log10(2.0) + 0.5)
        XCTAssertEqual(hotSnap.suggestedAttenuationDb, expectedAtten, accuracy: 1e-4)

        // SignalPathBuilder emits Night Contour stage and Headroom Clipping warning annotation
        let track = Track(
            filePath: "/music/master.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 48_000,
            bitDepth: 24,
            channels: 2,
            isLossless: true
        )
        let path = SignalPathBuilder.build(
            context: SignalPathContext(
                track: track,
                outputSampleRate: 48_000,
                nightContourSummary: "ISO 226 · Bass +4.5 dB · Treble +1.5 dB (≈54 dB SPL)",
                fineDigitalTrimDb: -3.5,
                clippingMetrics: hotSnap
            )
        )
        XCTAssertTrue(path.nodes.contains(where: { $0.title == "Night Contour" }))
        let warningNode = path.nodes.first(where: { $0.stage == "Warning" && $0.title == "Headroom Clipping" })
        XCTAssertNotNil(warningNode)
        XCTAssertTrue(warningNode?.detail.contains("5 samples") == true)
        XCTAssertTrue(warningNode?.detail.contains("-6.5 dB") == true)
        XCTAssertTrue(path.nodes.contains(where: { $0.stage == "Volume" && $0.title == "Fine Digital Trim" }))
        XCTAssertEqual(path.badge, .enhanced)

        // Reset clears latched state immediately and subsequent clean pass stays unclipped
        detector.reset()
        XCTAssertEqual(detector.snapshot(), .zero)

        cleanL.withUnsafeBufferPointer { lPtr in
            cleanR.withUnsafeBufferPointer { rPtr in
                detector.observeStereo(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: cleanL.count)
            }
        }
        let postReset = detector.snapshot()
        XCTAssertFalse(postReset.isClipped)
        XCTAssertEqual(postReset.clippedSampleCount, 0)
        XCTAssertEqual(postReset.peakLinear, 0.999, accuracy: 1e-6)
        XCTAssertEqual(postReset.suggestedAttenuationDb, 0.0, accuracy: 1e-9)
    }

    func testOutputIsSilentOnlyWhenEveryControlOfTheDeviceSaysSo() {
        XCTAssertNil(SystemOutputSilence.from(mutes: [], volumes: []), "A DAC without controls is never silenced by macOS")
        XCTAssertNil(SystemOutputSilence.from(mutes: [false], volumes: [1]))
        XCTAssertEqual(SystemOutputSilence.from(mutes: [true], volumes: [1]), .muted)
        XCTAssertNil(SystemOutputSilence.from(mutes: [true, false], volumes: [1, 1]))
        XCTAssertEqual(SystemOutputSilence.from(mutes: [false], volumes: [0]), .turnedDown)
        XCTAssertNil(SystemOutputSilence.from(mutes: [], volumes: [0, 0.4]))
    }

    /// The trim is there to protect ears, so turning Exclusive Mode on must not take it away.
    @MainActor
    func testFineTrimStaysInExclusiveMode() {
        let engine = AudioPlaybackEngine()
        engine.fineDigitalTrimDb = -6.0
        let dac = AudioDeviceInfo(deviceID: 0, uid: "dac", name: "DAC", transportType: .usb, supportsHogMode: true)
        engine.configureProtectedOutputForTesting(
            device: dac, bitPerfectEnabled: true, isExclusiveModeActive: true, isDoPActive: false
        )
        XCTAssertTrue(engine.isProtectedOutputBypassingDSP)
        XCTAssertEqual(engine.renderState.currentFineDigitalTrimLinearGain, Float(pow(10.0, -6.0 / 20.0)), accuracy: 1e-4)
        XCTAssertNotEqual(engine.signalPath.badge, .bitPerfect)
    }

    func testLosslessFileOverBluetoothIsNotCalledLossless() {
        let track = Track(filePath: "/m/a.flac", format: .flac, codecName: "FLAC", sampleRate: 48_000, bitDepth: 24, channels: 2, isLossless: true)
        func badge(_ transport: AudioTransportType) -> SignalQualityBadge {
            let device = AudioDeviceInfo(deviceID: 0, uid: "d", name: "Output", transportType: transport)
            return SignalPathBuilder.build(context: SignalPathContext(track: track, outputDevice: device, outputSampleRate: 48_000)).badge
        }
        XCTAssertEqual(badge(.usb), .lossless)
        XCTAssertEqual(badge(.bluetooth), .lossy)
    }

    @MainActor
    func testAudioPlaybackEngineFineDigitalTrimNightContourAndClippingReset() {
        let engine = AudioPlaybackEngine()
        XCTAssertEqual(engine.fineDigitalTrimDb, 0.0)
        XCTAssertEqual(engine.clippingMetrics, .zero)

        // Fine digital trim clamps to [-24.0, 0.0] and updates wait-free atomic gain
        engine.fineDigitalTrimDb = -6.0
        XCTAssertEqual(engine.fineDigitalTrimDb, -6.0, accuracy: 1e-6)
        XCTAssertEqual(engine.renderState.currentFineDigitalTrimLinearGain, Float(pow(10.0, -6.0 / 20.0)), accuracy: 1e-4)

        engine.fineDigitalTrimDb = 5.0
        XCTAssertEqual(engine.fineDigitalTrimDb, 0.0, accuracy: 1e-6)
        engine.fineDigitalTrimDb = -40.0
        XCTAssertEqual(engine.fineDigitalTrimDb, -24.0, accuracy: 1e-6)

        // Protected DoP output bypasses Night Contour and fine digital trim immediately
        engine.nightContourSettings = NightContourSettings(
            isEnabled: true,
            referenceSPLdB: 78.0,
            listeningVolumeLinear: pow(10.0, -24.0 / 20.0),
            targetTrackLUFS: -14.0
        )
        XCTAssertTrue(engine.nightContourDSP.isAudioThreadActive)

        engine.setDoPActiveForTesting(true)
        XCTAssertFalse(engine.nightContourDSP.isAudioThreadActive)
        XCTAssertEqual(engine.renderState.currentFineDigitalTrimLinearGain, 1.0, accuracy: 1e-6)

        engine.setDoPActiveForTesting(false)
        XCTAssertTrue(engine.nightContourDSP.isAudioThreadActive)

        // Clipping detector integration & resetClippingCounter
        let hot: [Float] = [1.5, -1.5]
        hot.withUnsafeBufferPointer { ptr in
            engine.clippingDetector.observeStereo(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: hot.count)
        }
        engine.refreshClippingMetrics()
        XCTAssertTrue(engine.clippingMetrics.isClipped)
        XCTAssertEqual(engine.clippingMetrics.clippedSampleCount, 4)

        engine.resetClippingCounter()
        XCTAssertEqual(engine.clippingMetrics, .zero)
        XCTAssertFalse(engine.clippingMetrics.isClipped)
    }

    // MARK: - 6. PrivatePCMSource Natural Completion & SignalPathBuilder Clean DoP Protection

    @MainActor
    func testPrivatePCMSourceNaturalCompletionClearsActiveAndNotifiesEngine() throws {
        let source = PrivatePCMSource()
        XCTAssertFalse(source.isActive)
        XCTAssertFalse(source.consumeNaturalCompletion())

        let excerpt = StereoExcerpt(
            left: [Float](repeating: 0.25, count: 512),
            right: [Float](repeating: -0.25, count: 512)
        )
        try source.play(excerpt)
        XCTAssertTrue(source.isActive)
        XCTAssertFalse(source.consumeNaturalCompletion())

        var outL = [Float](repeating: 0.0, count: 256)
        var outR = [Float](repeating: 0.0, count: 256)

        // First half renders cleanly while remaining active
        let firstHalf = outL.withUnsafeMutableBufferPointer { lBuf in
            outR.withUnsafeMutableBufferPointer { rBuf in
                source.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, count: 256, gain: 1.0)
            }
        }
        XCTAssertTrue(firstHalf)
        XCTAssertTrue(source.isActive)
        XCTAssertFalse(source.consumeNaturalCompletion())

        // Second half reaches EOF -> atomically clears isActive and latches natural completion once
        let secondHalf = outL.withUnsafeMutableBufferPointer { lBuf in
            outR.withUnsafeMutableBufferPointer { rBuf in
                source.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, count: 256, gain: 1.0)
            }
        }
        XCTAssertTrue(secondHalf)
        XCTAssertFalse(source.isActive, "isActive must clear immediately at EOF")
        XCTAssertTrue(source.consumeNaturalCompletion(), "consumeNaturalCompletion() must return true once at EOF")
        XCTAssertFalse(source.consumeNaturalCompletion(), "Second consumeNaturalCompletion() call must return false")

        // Engine pollRenderEvents() tears down idle private output and publishes onPrivatePreviewCompleted
        let engine = AudioPlaybackEngine()
        var completedCount = 0
        engine.onPrivatePreviewCompleted = { completedCount += 1 }
        try engine.renderState.privatePCMSource.play(StereoExcerpt(left: [0.1, 0.2], right: [0.1, 0.2]))
        var tailL = [Float](repeating: 0.0, count: 4)
        var tailR = [Float](repeating: 0.0, count: 4)
        _ = tailL.withUnsafeMutableBufferPointer { lBuf in
            tailR.withUnsafeMutableBufferPointer { rBuf in
                engine.renderState.privatePCMSource.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, count: 4, gain: 1.0)
            }
        }
        XCTAssertFalse(engine.renderState.privatePCMSource.isActive)
        engine.pollRenderEvents()
        XCTAssertEqual(completedCount, 1)
    }

    func testSignalPathBuilderCleanDoPAndProtectedPassthroughNeverDowngradedByHistoricalClipping() {
        let usbDAC = AudioDeviceInfo(
            deviceID: 99,
            uid: "rme-adi2-usb",
            name: "RME ADI-2 DAC",
            manufacturer: "RME",
            transportType: .usb,
            nominalSampleRate: 176_400,
            supportedSampleRates: [44_100, 48_000, 88_200, 96_000, 176_400, 192_000],
            outputChannels: 2,
            supportsHogMode: true,
            isDefault: false
        )
        let bitPerfectSettings = PerDeviceAudioSettings(
            deviceUID: usbDAC.uid,
            bitPerfectEnabled: true,
            exclusiveModeEnabled: true,
            autoSampleRateSwitching: true,
            dsdOverPCM: true
        )
        let staleClipping = ClippingMetrics(
            clippedSampleCount: 18,
            peakLinear: 1.5,
            suggestedAttenuationDb: -4.02,
            isClipped: true
        )
        XCTAssertTrue(staleClipping.isClipped)

        // 1) Clean DSD64 DoP stream with historical clipping -> stays .bitPerfect with ZERO clipping warning stage
        let dsdTrack = Track(
            filePath: "/music/sacd.dsf",
            format: .dsf,
            codecName: "DSD64",
            sampleRate: 2_822_400,
            bitDepth: 1,
            channels: 2,
            isLossless: true,
            isHiRes: true
        )
        let dopFormat = DecodedAudioFormat(
            sampleRate: 176_400,
            channels: 2,
            bitDepth: 24,
            totalFrames: 176_400 * 60,
            codecName: "DSD64 (DSF)",
            decoderName: "DSD DoP v1.1 Packer",
            isDoP: true,
            sourceDSDRate: 2_822_400
        )
        let dopPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: dsdTrack,
                decoderFormat: dopFormat,
                outputDevice: usbDAC,
                deviceSettings: bitPerfectSettings,
                outputSampleRate: 176_400,
                isExclusiveModeActive: true,
                isDoPActive: true,
                isDirectHALOutput: true,
                directHALFormat: .int24Packed,
                verifiedHardwareState: .verifiedSignedInteger(bitsPerChannel: 24, sampleRate: 176_400),
                clippingMetrics: staleClipping
            )
        )
        XCTAssertEqual(dopPath.badge, .bitPerfect, "Clean DoP stream must NEVER be downgraded by historical clipping")
        XCTAssertFalse(dopPath.nodes.contains(where: { $0.stage == "Warning" || $0.title == "Headroom Clipping" }))
        XCTAssertFalse(dopPath.outputSummary.contains("Clipping Warning"))

        // 2) Clean Bit-Perfect Exclusive Direct HAL PCM stream with historical clipping -> stays .bitPerfect
        let flacTrack = Track(
            filePath: "/music/hires.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 96_000,
            bitDepth: 24,
            channels: 2,
            isLossless: true,
            isHiRes: true
        )
        let flacFormat = DecodedAudioFormat(
            sampleRate: 96_000,
            channels: 2,
            bitDepth: 24,
            totalFrames: 96_000 * 60,
            codecName: "FLAC",
            decoderName: "Apple CoreAudio (ExtAudioFile)"
        )
        let pcmPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: flacTrack,
                decoderFormat: flacFormat,
                outputDevice: usbDAC,
                deviceSettings: bitPerfectSettings,
                outputSampleRate: 96_000,
                isExclusiveModeActive: true,
                isDoPActive: false,
                isDirectHALOutput: true,
                directHALFormat: .int24Packed,
                verifiedHardwareState: .verifiedSignedInteger(bitsPerChannel: 24, sampleRate: 96_000),
                clippingMetrics: staleClipping
            )
        )
        XCTAssertEqual(pcmPath.badge, .bitPerfect, "Clean protected passthrough must NEVER be downgraded by historical clipping")
        XCTAssertFalse(pcmPath.nodes.contains(where: { $0.stage == "Warning" || $0.title == "Headroom Clipping" }))
    }

    // MARK: - 7. Wave N Release Hardening Regressions (PCM NaN/Multichannel/Silence/Clip, Bench Busy, PrivatePCMSource CAS, Full-Scale -1.0)

    func testBinaryPCMComparatorNaNInfMultichannelLeadingSilenceShiftedClipAndComputeSHA256() async throws {
        // 1) NaN / ±Inf samples are NEVER masked to 0.0 and ALWAYS fail bit-exact & tolerance (even when identical in both streams)
        let nanStream: [Float] = [0.25, Float.nan, -0.25, 0.5]
        let zeroStream: [Float] = [0.25, 0.0, -0.25, 0.5]
        let infStream: [Float] = [0.25, Float.infinity, -0.25, 0.5]

        let nanVsZero = BinaryPCMComparator.comparePCM(
            leftA: nanStream, rightA: nanStream, sampleRateA: 48_000, channelsA: 2,
            leftB: zeroStream, rightB: zeroStream, sampleRateB: 48_000, channelsB: 2,
            alignOffset: false
        )
        XCTAssertFalse(nanVsZero.isBitExact)
        XCTAssertFalse(nanVsZero.isWithinTolerance)
        XCTAssertGreaterThan(nanVsZero.differingSamples, 0)
        XCTAssertEqual(nanVsZero.maxSampleDelta, Double.infinity)
        XCTAssertNotEqual(nanVsZero.pcmSHA256A, nanVsZero.pcmSHA256B, "NaN must hash its actual bit pattern, never 0.0")

        let nanVsNan = BinaryPCMComparator.comparePCM(
            leftA: nanStream, rightA: nanStream, sampleRateA: 48_000, channelsA: 2,
            leftB: nanStream, rightB: nanStream, sampleRateB: 48_000, channelsB: 2,
            alignOffset: false
        )
        XCTAssertFalse(nanVsNan.isBitExact, "Streams containing NaN must never report bit-exact")
        XCTAssertFalse(nanVsNan.isWithinTolerance)

        let infVsZero = BinaryPCMComparator.comparePCM(
            leftA: infStream, rightA: infStream, sampleRateA: 48_000, channelsA: 2,
            leftB: zeroStream, rightB: zeroStream, sampleRateB: 48_000, channelsB: 2,
            alignOffset: false
        )
        XCTAssertFalse(infVsZero.isBitExact)
        XCTAssertFalse(infVsZero.isWithinTolerance)
        XCTAssertEqual(infVsZero.maxSampleDelta, Double.infinity)

        // Mono comparePCM with empty right channels works cleanly and invalid sample rate is rejected
        let monoExact = BinaryPCMComparator.comparePCM(
            leftA: zeroStream, rightA: [], sampleRateA: 48_000, channelsA: 1,
            leftB: zeroStream, rightB: [], sampleRateB: 48_000, channelsB: 1,
            alignOffset: true
        )
        XCTAssertTrue(monoExact.isBitExact)
        XCTAssertEqual(monoExact.comparedFrames, zeroStream.count)

        let badRate = BinaryPCMComparator.comparePCM(
            leftA: zeroStream, rightA: zeroStream, sampleRateA: 0, channelsA: 2,
            leftB: zeroStream, rightB: zeroStream, sampleRateB: 0, channelsB: 2,
            alignOffset: false
        )
        XCTAssertFalse(badRate.isBitExact)
        XCTAssertEqual(badRate.formatMismatchReason, "Invalid sample rate")

        // 2) Leading silence >= 131_072 frames still recovers exact sample lag
        let sr = 48_000.0
        let activeSig = makeTestSignal(sampleRate: sr, frames: 16_000)
        let silenceA = [Float](repeating: 0.0, count: 140_000)
        let silenceB = [Float](repeating: 0.0, count: 140_257)
        let longSilenceRes = BinaryPCMComparator.comparePCM(
            leftA: silenceA + activeSig.left, rightA: silenceA + activeSig.right, sampleRateA: sr, channelsA: 2,
            leftB: silenceB + activeSig.left, rightB: silenceB + activeSig.right, sampleRateB: sr, channelsB: 2,
            alignOffset: true
        )
        XCTAssertEqual(longSilenceRes.offsetFrames, 257, "Alignment must anchor at active onset even past 131,072 silent frames")
        XCTAssertTrue(longSilenceRes.isWithinTolerance)
        XCTAssertEqual(longSilenceRes.differingSamples, 0)
        XCTAssertFalse(longSilenceRes.isBitExact)

        // 3) Shifted 2ms clip of a 0.5s signal MUST be rejected for isWithinTolerance
        let fullSig = makeTestSignal(sampleRate: sr, frames: 24_000)
        let shift96 = [Float](repeating: 0.0, count: 96)
        let clipL = shift96 + Array(fullSig.left.prefix(96))
        let clipR = shift96 + Array(fullSig.right.prefix(96))
        let shiftedClipRes = BinaryPCMComparator.comparePCM(
            leftA: fullSig.left, rightA: fullSig.right, sampleRateA: sr, channelsA: 2,
            leftB: clipL, rightB: clipR, sampleRateB: sr, channelsB: 2,
            alignOffset: true
        )
        XCTAssertFalse(shiftedClipRes.isBitExact)
        XCTAssertFalse(shiftedClipRes.isWithinTolerance, "Shifted 2ms clip must NOT report isWithinTolerance == true")

        // 4) Multichannel (5.1 / 6ch) LFE channel difference detection + computePCMSHA256(url:)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sk-waven-mc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func write6ChWAV(lfeDelta: Float, to url: URL) throws {
            let frames = 4_096
            let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A))
            let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, interleaved: false, channelLayout: layout)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)))
            buf.frameLength = AVAudioFrameCount(frames)
            if let ch = buf.floatChannelData {
                for i in 0..<frames {
                    let v = Float(sin(2.0 * Double.pi * 440.0 * Double(i) / sr)) * 0.25
                    ch[0][i] = v
                    ch[1][i] = v
                    ch[2][i] = v * 0.5
                    ch[3][i] = (i == 1_024) ? (0.1 + lfeDelta) : 0.1 // LFE channel
                    ch[4][i] = v * 0.25
                    ch[5][i] = v * 0.25
                }
            }
            let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
            try file.write(from: buf)
        }

        let mcA = dir.appendingPathComponent("surround_a.wav")
        let mcB = dir.appendingPathComponent("surround_b_lfe_diff.wav")
        try write6ChWAV(lfeDelta: 0.0, to: mcA)
        try write6ChWAV(lfeDelta: 0.35, to: mcB)

        let mcCompare = try await BinaryPCMComparator.compare(urlA: mcA, urlB: mcB, alignOffset: false)
        XCTAssertFalse(mcCompare.isBitExact)
        XCTAssertFalse(mcCompare.isWithinTolerance)
        XCTAssertEqual(mcCompare.channelsA, 6)
        XCTAssertEqual(mcCompare.differingSamples, 1, "Exact 1-sample LFE difference on channel 3 must be detected")
        XCTAssertEqual(mcCompare.maxSampleDelta, 0.35, accuracy: 1e-4)
        XCTAssertNotEqual(mcCompare.pcmSHA256A, mcCompare.pcmSHA256B)

        let computedHashA = try BinaryPCMComparator.computePCMSHA256(url: mcA)
        XCTAssertEqual(computedHashA, mcCompare.pcmSHA256A)
        XCTAssertEqual(computedHashA.count, 64)
    }

    @MainActor
    func testBenchBusyDoesNotDeadlockAndPrivatePCMSourceCASCompletionRace() async throws {
        // 1) BenchError.busy MUST NOT call onPrivateOutputStopped while replay is active
        let replay = PrivatePCMSource()
        let bench = BenchProbeEngine(slabs: ProbeSlabs(), replay: replay)
        bench.outputRate = { 48_000.0 }
        var stoppedCallbacks = 0
        bench.onPrivateOutputStopped = { stoppedCallbacks += 1 }

        let tiny = StereoExcerpt(left: [0.1, 0.2, 0.3, 0.4], right: [0.1, 0.2, 0.3, 0.4])
        // Fill all 4 ring slots so the 5th play throws BenchError.busy
        for _ in 0..<4 {
            try replay.play(tiny)
        }
        XCTAssertTrue(replay.isActive)

        do {
            try await bench.previewEarMatch(EarMatchProbeConfig(durationSeconds: 0.2))
            XCTFail("Expected BenchError.busy when all 4 private replay slots are occupied")
        } catch let err as BenchError {
            XCTAssertEqual(err, .busy)
        }
        XCTAssertEqual(stoppedCallbacks, 0, "BenchError.busy must NOT tear down active private output and cause deadlock")
        XCTAssertTrue(replay.isActive)

        // 2) PrivatePCMSource CAS natural completion never clobbers a newly started excerpt or fires after stop()
        let src = PrivatePCMSource()
        try src.play(tiny)
        var outL = [Float](repeating: 0.0, count: 4)
        var outR = [Float](repeating: 0.0, count: 4)
        let rendered1 = outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                src.render(left: l.baseAddress!, right: r.baseAddress!, count: 4, gain: 1.0)
            }
        }
        XCTAssertTrue(rendered1)
        XCTAssertFalse(src.isActive)

        // Explicit stop() after EOF before poll -> consumeNaturalCompletion() must return false
        src.stop()
        XCTAssertFalse(src.consumeNaturalCompletion())

        // Starting a new excerpt right after EOF before poll -> consumeNaturalCompletion() must NOT clobber new active excerpt
        try src.play(tiny)
        _ = outL.withUnsafeMutableBufferPointer { l in
            outR.withUnsafeMutableBufferPointer { r in
                src.render(left: l.baseAddress!, right: r.baseAddress!, count: 4, gain: 1.0)
            }
        }
        XCTAssertFalse(src.isActive)
        try src.play(tiny)
        XCTAssertTrue(src.isActive)
        XCTAssertFalse(src.consumeNaturalCompletion(), "New active excerpt must not be cancelled by prior EOF")
        XCTAssertTrue(src.isActive)
    }

    func testFullScaleMinusOnePCMNotFlaggedAsClippingAndCleanUnityLosslessNotDowngraded() {
        let detector = ClippingDetector()
        // Valid 16-bit/24-bit full-scale PCM (-32768 / 32768.0 == -1.0) and +1.0 must NOT count as clipping
        let fullScaleL: [Float] = [-1.0, 1.0, -0.9999695, 0.0]
        let fullScaleR: [Float] = [1.0, -1.0, 0.9999695, -0.5]
        fullScaleL.withUnsafeBufferPointer { l in
            fullScaleR.withUnsafeBufferPointer { r in
                detector.observeStereo(left: l.baseAddress!, right: r.baseAddress!, frameCount: fullScaleL.count)
            }
        }
        let snap = detector.snapshot()
        XCTAssertFalse(snap.isClipped, "Exact ±1.0 full-scale PCM is NOT clipping")
        XCTAssertEqual(snap.clippedSampleCount, 0)
        XCTAssertEqual(snap.peakLinear, 1.0, accuracy: 1e-6)
        XCTAssertEqual(snap.suggestedAttenuationDb, 0.0, accuracy: 1e-9)

        // Clean lossless unity passthrough (Built-in CoreAudio, no DSP, no RG, unity volume) stays .lossless
        let flacTrack = Track(
            filePath: "/music/clean.flac",
            format: .flac,
            codecName: "FLAC",
            sampleRate: 44_100,
            bitDepth: 16,
            channels: 2,
            isLossless: true
        )
        let staleClipping = ClippingMetrics(clippedSampleCount: 12, peakLinear: 1.25, suggestedAttenuationDb: -2.4, isClipped: true)
        let cleanUnityPath = SignalPathBuilder.build(
            context: SignalPathContext(
                track: flacTrack,
                outputSampleRate: 44_100,
                volumeLinear: 1.0,
                clippingMetrics: staleClipping
            )
        )
        XCTAssertEqual(cleanUnityPath.badge, .lossless, "Clean unity lossless passthrough must never be downgraded to .enhanced")
        XCTAssertFalse(cleanUnityPath.nodes.contains { $0.stage == "Warning" || $0.title == "Headroom Clipping" })
    }

    /// A curve made with the ten sliders must survive an export and an import.
    func testSliderCurveSurvivesExportAndImport() throws {
        var settings = EQSettings(isEnabled: true, preampDb: -4)
        settings.graphicGainsDb = [5, 3, 0, 0, -2, 0, 0, 1.5, 0, 4]
        settings.parametricBands = [EQBand(frequencyHz: 700, gainDb: -3, q: 2, filterType: .peaking)]
        XCTAssertEqual(settings.allBandsAsFilters.count, 6)

        let text = EqualizerAPOCodec.export(name: "My Curve", preampDb: settings.preampDb, bands: settings.allBandsAsFilters)
        let parsed = EqualizerAPOCodec.parse(text)
        var imported = EQSettings(isEnabled: true, preampDb: parsed.preampDb)
        imported.parametricBands = parsed.bands
        XCTAssertEqual(parsed.name, "My Curve")

        let frequencies = [31.0, 62, 200, 500, 700, 1000, 4000, 9000, 16000]
        let before = EqualizerDSP.frequencyResponseCurve(settings: settings, frequenciesHz: frequencies, sampleRate: 48000)
        let after = EqualizerDSP.frequencyResponseCurve(settings: imported, frequenciesHz: frequencies, sampleRate: 48000)
        for (old, new) in zip(before, after) { XCTAssertEqual(old, new, accuracy: 0.05) }

        let macText = EqualizerAPOExporter.exportText(
            name: "My Curve", preampDb: -4, graphicGainsDb: settings.graphicGainsDb, parametricBands: settings.parametricBands)
        XCTAssertEqual(EqualizerAPOCodec.parse(macText).name, "My Curve")
        XCTAssertEqual(EqualizerAPOCodec.parse(macText).bands.count, 6)
    }
}

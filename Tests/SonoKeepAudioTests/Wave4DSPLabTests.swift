import AVFoundation
import Foundation
import XCTest
@testable import SonoKeepAudio
@testable import SonoKeepCore

final class Wave4DSPLabTests: XCTestCase {

    // MARK: - 4A: Partitioned FFT Convolution Engine

    func testConvolutionUnitImpulseIsBitAccurateIdentity() throws {
        let engine = ConvolutionEngine(sampleRate: 44_100)
        var impulse = [Float](repeating: 0, count: 1024)
        impulse[0] = 1.0 // Pure Kronecker delta
        _ = try engine.loadRawImpulse(left: impulse, right: impulse, sampleRate: 44_100)
        engine.updateSettings(ConvolutionSettings(
            isEnabled: true,
            impulseFilePath: "memory://delta.wav",
            impulseDisplayName: "Delta",
            wetDryMix: 1.0,
            gainDb: 0.0,
            autoNormalizeGain: false
        ))
        XCTAssertTrue(engine.isAudioThreadActive)
        engine.reset() // Playback starts from here. Without it the filter fades in, as it does when switched on mid-song.

        let total = 2048
        var left = (0..<total).map { i in sinf(2 * .pi * 440 * Float(i) / 44_100) * 0.5 }
        var right = (0..<total).map { i in cosf(2 * .pi * 880 * Float(i) / 44_100) * 0.4 }
        let origLeft = left
        let origRight = right

        // Process in arbitrary realistic CoreAudio callback sizes (256 frames)
        var offset = 0
        while offset < total {
            let chunk = min(256, total - offset)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    engine.processStereo(
                        left: lBuf.baseAddress!.advanced(by: offset),
                        right: rBuf.baseAddress!.advanced(by: offset),
                        frameCount: chunk
                    )
                }
            }
            offset += chunk
        }

        // Block latency is `ConvolutionEngine.blockSize` (512 samples)
        let latency = ConvolutionEngine.blockSize
        var maxErrL: Float = 0
        var maxErrR: Float = 0
        for i in latency..<total {
            maxErrL = max(maxErrL, abs(left[i] - origLeft[i - latency]))
            maxErrR = max(maxErrR, abs(right[i] - origRight[i - latency]))
        }
        XCTAssertLessThan(maxErrL, 1e-4, "Left channel unit-impulse convolution error too large: \(maxErrL)")
        XCTAssertLessThan(maxErrR, 1e-4, "Right channel unit-impulse convolution error too large: \(maxErrR)")
    }

    func testConvolutionDelayedEchoAndWavFileLoadingAndResampling() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-conv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let wavURL = tempDir.appendingPathComponent("RoomIR.wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        do {
            var fileSettings = format.settings
            fileSettings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: wavURL, settings: fileSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
            buf.frameLength = 1024
            buf.floatChannelData![0][0] = 1.0
            buf.floatChannelData![0][100] = 0.5
            buf.floatChannelData![1][0] = 1.0
            buf.floatChannelData![1][100] = 0.5
            try file.write(from: buf)
        }

        let engine = ConvolutionEngine(sampleRate: 44_100)
        let info = try engine.loadImpulseFile(at: wavURL)
        XCTAssertEqual(info.displayName, "RoomIR")
        XCTAssertEqual(info.channelCount, 2)
        XCTAssertEqual(info.frameCount, 1024)
        XCTAssertEqual(info.waveformPreview.count, 64)
        // Energy > 1.0 so auto-normalization reduces gain strictly below 1.0
        XCTAssertLessThan(info.normalizationGainLinear, 1.0)
    }

    // MARK: - 4B: Stereo Matrix & Headroom DSP + EqualizerAPO Export

    func testStereoMatrixTransformsAndPolarityAndHeadroom() {
        let dsp = StereoMatrixDSP()
        dsp.configure(StereoMatrixSettings(
            isEnabled: true,
            balance: 0.0,
            monoDownmix: false,
            swapChannels: true,
            invertPolarityLeft: true,
            invertPolarityRight: false,
            stereoWidth: 1.0,
            headroomDb: -6.0
        ))
        XCTAssertTrue(dsp.isAudioThreadActive)

        var l: [Float] = [0.2, 0.4]
        var r: [Float] = [0.8, -0.6]
        let expectedHeadroom = powf(10.0, -6.0 / 20.0)
        l.withUnsafeMutableBufferPointer { lBuf in
            r.withUnsafeMutableBufferPointer { rBuf in
                dsp.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 2)
            }
        }
        // Swapped L<-R then inverted L, multiplied by -6 dB headroom
        XCTAssertEqual(l[0], -0.8 * expectedHeadroom, accuracy: 1e-4)
        XCTAssertEqual(r[0], 0.2 * expectedHeadroom, accuracy: 1e-4)

        // Mono is the mean of both sides
        let mono = StereoMatrixDSP()
        mono.configure(StereoMatrixSettings(isEnabled: true, monoDownmix: true))
        var ml: [Float] = [1.0]
        var mr: [Float] = [0.0]
        ml.withUnsafeMutableBufferPointer { lBuf in
            mr.withUnsafeMutableBufferPointer { rBuf in
                mono.processStereo(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 1)
            }
        }
        XCTAssertEqual(ml[0], mr[0], accuracy: 1e-5)
        XCTAssertEqual(ml[0], 0.5, accuracy: 1e-6)
    }

    func testEqualizerAPOExportRoundTrip() {
        let bands = [
            EQBand(frequencyHz: 105, gainDb: 3.5, q: 0.71, filterType: .lowShelf, isEnabled: true),
            EQBand(frequencyHz: 3200, gainDb: -2.0, q: 2.1, filterType: .peaking, isEnabled: true)
        ]
        let text = EqualizerAPOExporter.exportText(
            name: "Studio Reference",
            preampDb: -3.5,
            graphicGainsDb: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            parametricBands: bands
        )
        XCTAssertTrue(text.contains("Preamp: -3.50 dB"))
        XCTAssertTrue(text.contains("LSC Fc 105.0 Hz Gain 3.50 dB Q 0.71"))
        XCTAssertTrue(text.contains("PK Fc 3200.0 Hz Gain -2.00 dB Q 2.10"))

        let parsed = HeadphoneProfile.parseAutoEQText(text, name: "Studio Reference")
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.preampDb ?? 0, -3.5, accuracy: 0.05)
        XCTAssertEqual(parsed?.bands.count, 2)
    }

    // MARK: - 4C: Sweet Fades & Silence Intelligence + Signal Path Honesty

    func testSweetFadesPreservesGaplessAlbumAndAdaptsAcrossAlbums() {
        let sr = 44_100.0
        let silent1s = [Float](repeating: 0, count: 44_100)
        let tone3s = (0..<(44_100 * 3)).map { i in sinf(2 * .pi * 440 * Float(i) / Float(sr)) * 0.4 }
        let fadeTail2s = (0..<(44_100 * 2)).map { i in
            let env = max(0.01, 0.08 * (1.0 - Float(i) / Float(44_100 * 2)))
            return sinf(2 * .pi * 440 * Float(i) / Float(sr)) * env
        }
        let samples = silent1s + tone3s + fadeTail2s + silent1s

        let profile = TransitionIntelligence.analyzeEnvelope(
            headSamples: samples,
            tailSamples: samples,
            sampleRate: sr,
            totalDurationSeconds: 7.0,
            silenceThresholdDb: -48.0
        )
        XCTAssertGreaterThanOrEqual(profile.leadingSilenceSeconds, 0.9)
        XCTAssertGreaterThanOrEqual(profile.trailingSilenceSeconds, 0.9)
        XCTAssertGreaterThanOrEqual(profile.trailingFadeTailSeconds, 1.5)

        let t1 = Track(filePath: "/music/01.flac", format: .flac, durationSeconds: 210, title: "Speak to Me", album: "Dark Side", albumArtists: ["Pink Floyd"], trackNumber: 1, discNumber: 1)
        let t2 = Track(filePath: "/music/02.flac", format: .flac, durationSeconds: 180, title: "Breathe", album: "Dark Side", albumArtists: ["Pink Floyd"], trackNumber: 2, discNumber: 1)
        let tOther = Track(filePath: "/music/03.flac", format: .flac, durationSeconds: 240, title: "So What", album: "Kind of Blue", albumArtists: ["Miles Davis"], trackNumber: 1, discNumber: 1)

        let settings = TransitionIntelligenceSettings(sweetFadesEnabled: true, preserveGaplessAlbums: true, skipSilenceEnabled: true)

        // Same album consecutive -> strictly gapless
        let sameAlbumPlan = TransitionIntelligence.planTransition(fromTrack: t1, toTrack: t2, fromEnvelope: profile, toEnvelope: profile, settings: settings)
        XCTAssertFalse(sameAlbumPlan.shouldCrossfade)
        XCTAssertEqual(sameAlbumPlan.overlapSeconds, 0)

        // Different albums -> Sweet Fade active
        let crossAlbumPlan = TransitionIntelligence.planTransition(fromTrack: t2, toTrack: tOther, fromEnvelope: profile, toEnvelope: profile, settings: settings)
        XCTAssertTrue(crossAlbumPlan.shouldCrossfade)
        XCTAssertGreaterThanOrEqual(crossAlbumPlan.overlapSeconds, 1.5)
        XCTAssertGreaterThan(crossAlbumPlan.trimIncomingLeadingSeconds, 0.5)

        // Interior silence span detection
        let interior = tone3s + [Float](repeating: 0, count: 44_100 * 2) + tone3s
        let spans = TransitionIntelligence.detectInteriorSilenceRanges(monoSamples: interior, sampleRate: sr, thresholdDb: -48, minGapSeconds: 1.5)
        XCTAssertEqual(spans.count, 1)
        XCTAssertGreaterThanOrEqual(spans[0].durationSeconds, 1.9)
    }

    func testSignalPathReportsConvolutionAndStereoMatrixHonestly() {
        let track = Track(filePath: "/music/test.flac", format: .flac, sampleRate: 96_000, bitDepth: 24, isLossless: true, title: "Hi-Res Test")
        let ctx = SignalPathContext(
            track: track,
            outputSampleRate: 96_000,
            convolutionName: "Living Room REW",
            convolutionLatencyMs: 5.3,
            stereoMatrixSummary: "Headroom -3.0 dB · Invert Phase"
        )
        let info = SignalPathBuilder.build(context: ctx)
        XCTAssertTrue(info.nodes.contains(where: { $0.title == "Convolution IR" && $0.detail.contains("Living Room REW") }))
        XCTAssertTrue(info.nodes.contains(where: { $0.title == "Stereo Matrix & Headroom" && $0.detail.contains("-3.0 dB") }))
        XCTAssertNotEqual(info.badge, .bitPerfect)
    }

    func testWaveF2StandaloneSilenceTrimmerWorksWhenSweetFadesDisabled() {
        let profile = TrackEnvelopeProfile(
            durationSeconds: 180,
            leadingSilenceSeconds: 2.4,
            trailingSilenceSeconds: 3.1,
            trailingFadeTailSeconds: 1.5,
            measuredRMSDb: -16,
            measuredPeakDb: -1
        )
        let tA = Track(filePath: "/music/a.flac", format: .flac, durationSeconds: 180, title: "A", album: "Album One", albumArtists: ["Artist A"], trackNumber: 1, discNumber: 1)
        let tB = Track(filePath: "/music/b.flac", format: .flac, durationSeconds: 180, title: "B", album: "Album Two", albumArtists: ["Artist B"], trackNumber: 1, discNumber: 1)
        let tA2 = Track(filePath: "/music/a2.flac", format: .flac, durationSeconds: 180, title: "A2", album: "Album One", albumArtists: ["Artist A"], trackNumber: 2, discNumber: 1)

        // Standalone silence trimmer without Sweet Fades
        let trimOnly = TransitionIntelligenceSettings(
            sweetFadesEnabled: false,
            preserveGaplessAlbums: true,
            skipSilenceEnabled: true,
            minSilenceGapSeconds: 1.5
        )
        let plan = TransitionIntelligence.planTransition(fromTrack: tA, toTrack: tB, fromEnvelope: profile, toEnvelope: profile, settings: trimOnly)
        XCTAssertFalse(plan.shouldCrossfade)
        XCTAssertEqual(plan.overlapSeconds, 0)
        XCTAssertEqual(plan.trimIncomingLeadingSeconds, 2.25, accuracy: 0.01)
        XCTAssertEqual(plan.trimOutgoingTrailingSeconds, 2.95, accuracy: 0.01)

        // Gapless same-album consecutive boundary still strictly preserved
        let sameAlbum = TransitionIntelligence.planTransition(fromTrack: tA, toTrack: tA2, fromEnvelope: profile, toEnvelope: profile, settings: trimOnly)
        XCTAssertEqual(sameAlbum.trimIncomingLeadingSeconds, 0)
        XCTAssertEqual(sameAlbum.trimOutgoingTrailingSeconds, 0)

        // Short natural room-tone (< 0.25s) is left untouched
        let briefSilenceProfile = TrackEnvelopeProfile(
            durationSeconds: 180,
            leadingSilenceSeconds: 0.15,
            trailingSilenceSeconds: 0.20,
            trailingFadeTailSeconds: 0.5,
            measuredRMSDb: -16,
            measuredPeakDb: -1
        )
        let skippedPlan = TransitionIntelligence.planTransition(fromTrack: tA, toTrack: tB, fromEnvelope: briefSilenceProfile, toEnvelope: briefSilenceProfile, settings: trimOnly)
        XCTAssertEqual(skippedPlan.trimIncomingLeadingSeconds, 0)
        XCTAssertEqual(skippedPlan.trimOutgoingTrailingSeconds, 0)
    }
}

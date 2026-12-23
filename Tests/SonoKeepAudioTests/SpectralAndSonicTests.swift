import XCTest
import CoreGraphics
import ImageIO
import SonoKeepCore
import SonoKeepMetadata
@testable import SonoKeepAudio

final class SpectralAndSonicTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepSpectralTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Synthetic Band-Limited Signal Generator (Additive Multi-Sine)

    /// Synthesizes a deterministic broadband signal spanning `[minHz, maxHz]` by summing
    /// finely spaced random-phase sinusoids, giving exact brickwall frequency control without filter ripple.
    private func synthesizeBandSignal(
        sampleRate: Double,
        durationSeconds: Double,
        minHz: Double,
        maxHz: Double,
        stepHz: Double = 220.0,
        extraTones: [(hz: Double, amp: Float)] = [],
        amplitude: Float = 0.65
    ) -> [Float] {
        let frameCount = Int(sampleRate * durationSeconds)
        var mono = [Float](repeating: 0, count: frameCount)

        var freqs: [(hz: Double, amp: Float, phase: Double)] = []
        var f = minHz
        var seed: UInt64 = 0x1234_5678_9ABC_DEF0
        while f <= maxHz {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let phase = Double(seed >> 33) / Double(1 << 31) * 2.0 * Double.pi
            // Gentle natural pink-like tilt (-3 dB/oct above 2 kHz) so spectrum mimics real music
            let tilt: Float = f > 2000.0 ? Float(pow(2000.0 / f, 0.35)) : 1.0
            freqs.append((f, tilt, phase))
            f += stepHz
        }

        let normScale = freqs.isEmpty ? 1.0 : amplitude / sqrt(Float(freqs.count))
        let twoPiOverSR = 2.0 * Double.pi / sampleRate

        mono.withUnsafeMutableBufferPointer { monoBuf in
            guard let ptr = monoBuf.baseAddress else { return }

            for (hz, amp, phase) in freqs {
                let w = twoPiOverSR * hz
                let c = cos(w)
                let s = sin(w)
                var re = cos(phase)
                var im = sin(phase)
                let gain = Double(amp * normScale)
                for n in 0..<frameCount {
                    ptr[n] += Float(gain * im)
                    let nextRe = re * c - im * s
                    let nextIm = re * s + im * c
                    re = nextRe
                    im = nextIm
                }
            }

            for (hz, amp) in extraTones {
                let w = twoPiOverSR * hz
                let c = cos(w)
                let s = sin(w)
                var re = 1.0
                var im = 0.0
                let gain = Double(amp)
                for n in 0..<frameCount {
                    ptr[n] += Float(gain * im)
                    let nextRe = re * c - im * s
                    let nextIm = re * s + im * c
                    re = nextRe
                    im = nextIm
                }
            }
        }

        // Peak-normalize linearly (NEVER hard-clip, which would introduce broadband harmonic distortion up to Nyquist!)
        var peak: Float = 0
        for s in mono {
            let a = abs(s)
            if a > peak { peak = a }
        }
        let linearScale: Float = peak > 0.90 ? (0.90 / peak) : 1.0

        // Convert to stereo interleaved
        var stereo = [Float](repeating: 0, count: frameCount * 2)
        for n in 0..<frameCount {
            let v = mono[n] * linearScale
            stereo[n * 2] = v
            stereo[n * 2 + 1] = v
        }
        return stereo
    }

    private func writeFloatWAV(url: URL, sampleRate: Int, interleavedStereo: [Float]) throws {
        let frameCount = interleavedStereo.count / 2
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 32
        let blockAlign = channels * (bitsPerSample / 8)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataBytes = UInt32(frameCount * Int(blockAlign))
        let riffSize = 36 + dataBytes

        var data = Data(capacity: Int(44 + dataBytes))
        data.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&data, riffSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&data, 16)
        appendUInt16LE(&data, 3) // IEEE Float
        appendUInt16LE(&data, channels)
        appendUInt32LE(&data, UInt32(sampleRate))
        appendUInt32LE(&data, byteRate)
        appendUInt16LE(&data, blockAlign)
        appendUInt16LE(&data, bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendUInt32LE(&data, dataBytes)
        interleavedStereo.withUnsafeBytes { raw in
            data.append(raw.bindMemory(to: UInt8.self))
        }
        try data.write(to: url)
    }

    private func appendUInt16LE(_ data: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt32LE(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    // MARK: - 1. Spectral Integrity Analyzer Tests

    func testGenuine96kHzWith32kHzToneDetectedAsVerifiedHiRes() {
        let analyzer = SpectralIntegrityAnalyzer()
        let pcm = synthesizeBandSignal(
            sampleRate: 96_000,
            durationSeconds: 1.5,
            minHz: 200,
            maxHz: 20_000,
            stepHz: 450,
            extraTones: [(hz: 32_000, amp: 0.15)]
        )

        let result = analyzer.analyzePCM(
            interleavedSamples: pcm,
            channels: 2,
            sampleRate: 96_000,
            format: .flac,
            bitDepth: 24,
            renderSpectrogram: true
        )

        XCTAssertEqual(result.verdict, .verifiedHiRes)
        XCTAssertGreaterThanOrEqual(result.confidence, 0.80)
        XCTAssertGreaterThanOrEqual(result.effectiveCutoffHz, 31_000)
        XCTAssertEqual(result.nyquistHz, 48_000, accuracy: 1.0)
        XCTAssertFalse(result.summarySentence.isEmpty)
        XCTAssertTrue(result.summarySentence.lowercased().contains("hi-res"))
        XCTAssertNotNil(result.spectrogramImage)
    }

    func test96kHzBandLimitedTo20kHzDetectedAsFakeHiRes() {
        let analyzer = SpectralIntegrityAnalyzer()
        let pcm = synthesizeBandSignal(
            sampleRate: 96_000,
            durationSeconds: 1.5,
            minHz: 200,
            maxHz: 20_000,
            stepHz: 350
        )

        let result = analyzer.analyzePCM(
            interleavedSamples: pcm,
            channels: 2,
            sampleRate: 96_000,
            format: .flac,
            bitDepth: 24,
            renderSpectrogram: false
        )

        XCTAssertEqual(result.verdict, .fakeHiRes)
        XCTAssertTrue(result.verdict.isSuspect)
        XCTAssertGreaterThanOrEqual(result.confidence, 0.80)
        XCTAssertLessThan(result.effectiveCutoffHz, 21_000)
        XCTAssertGreaterThan(result.effectiveCutoffHz, 18_500)
        XCTAssertTrue(result.summarySentence.lowercased().contains("fake hi-res"))
    }

    func test48kHzBandLimitedAt22050HzDetectedAsUpsampled44to48() {
        let analyzer = SpectralIntegrityAnalyzer()
        let pcm = synthesizeBandSignal(
            sampleRate: 48_000,
            durationSeconds: 1.8,
            minHz: 200,
            maxHz: 21_950,
            stepHz: 250
        )

        let result = analyzer.analyzePCM(
            interleavedSamples: pcm,
            channels: 2,
            sampleRate: 48_000,
            format: .flac,
            bitDepth: 24,
            renderSpectrogram: true
        )

        XCTAssertEqual(result.verdict, .upsampled44to48)
        XCTAssertTrue(result.verdict.isSuspect)
        XCTAssertGreaterThanOrEqual(result.confidence, 0.80)
        XCTAssertGreaterThanOrEqual(result.effectiveCutoffHz, 21_500)
        XCTAssertLessThanOrEqual(result.effectiveCutoffHz, 22_350)
        XCTAssertEqual(result.nyquistHz, 24_000, accuracy: 1.0)
        XCTAssertTrue(result.summarySentence.contains("22.05 kHz"))
    }

    func test441kHzBrickwalledAt16kHzDetectedAsFakeLossless() {
        let analyzer = SpectralIntegrityAnalyzer()
        let pcm = synthesizeBandSignal(
            sampleRate: 44_100,
            durationSeconds: 1.8,
            minHz: 200,
            maxHz: 16_000,
            stepHz: 220
        )

        let result = analyzer.analyzePCM(
            interleavedSamples: pcm,
            channels: 2,
            sampleRate: 44_100,
            format: .flac,
            bitDepth: 16,
            renderSpectrogram: true
        )

        XCTAssertEqual(result.verdict, .fakeLossless)
        XCTAssertTrue(result.verdict.isSuspect)
        XCTAssertGreaterThanOrEqual(result.confidence, 0.80)
        XCTAssertGreaterThanOrEqual(result.effectiveCutoffHz, 15_500)
        XCTAssertLessThanOrEqual(result.effectiveCutoffHz, 16_600)
        XCTAssertGreaterThanOrEqual(result.cutoffCliffDropDb, 18.0)
        XCTAssertTrue(result.summarySentence.lowercased().contains("fake lossless"))
    }

    func testGenuine441kHzAnd48kHzFullBandwidthDetectedAsVerifiedLossless() {
        let analyzer = SpectralIntegrityAnalyzer()

        let pcm44 = synthesizeBandSignal(
            sampleRate: 44_100,
            durationSeconds: 1.5,
            minHz: 200,
            maxHz: 21_700,
            stepHz: 250
        )
        let res44 = analyzer.analyzePCM(
            interleavedSamples: pcm44,
            channels: 2,
            sampleRate: 44_100,
            format: .flac,
            bitDepth: 16,
            renderSpectrogram: false
        )
        XCTAssertEqual(res44.verdict, .verifiedLossless)
        XCTAssertFalse(res44.verdict.isSuspect)

        let pcm48 = synthesizeBandSignal(
            sampleRate: 48_000,
            durationSeconds: 1.5,
            minHz: 200,
            maxHz: 23_600,
            stepHz: 250
        )
        let res48 = analyzer.analyzePCM(
            interleavedSamples: pcm48,
            channels: 2,
            sampleRate: 48_000,
            format: .wav,
            bitDepth: 24,
            renderSpectrogram: false
        )
        XCTAssertEqual(res48.verdict, .verifiedLossless)
        XCTAssertGreaterThan(res48.effectiveCutoffHz, 22_500)
    }

    func testInherentlyLossyFormatClassifiedAsLossy() {
        let analyzer = SpectralIntegrityAnalyzer()
        let pcm = synthesizeBandSignal(
            sampleRate: 44_100,
            durationSeconds: 1.2,
            minHz: 200,
            maxHz: 18_000,
            stepHz: 280
        )
        let result = analyzer.analyzePCM(
            interleavedSamples: pcm,
            channels: 2,
            sampleRate: 44_100,
            format: .mp3,
            bitDepth: 16,
            renderSpectrogram: false
        )
        XCTAssertEqual(result.verdict, .lossy)
        XCTAssertFalse(result.verdict.isSuspect)
        XCTAssertGreaterThanOrEqual(result.effectiveCutoffHz, 17_200)
    }

    func testEndToEndFileDecodeAndSpectrogramCGImageRendering() async throws {
        let wavURL = tempDir.appendingPathComponent("hires96k.wav")
        let pcm = synthesizeBandSignal(
            sampleRate: 96_000,
            durationSeconds: 1.2,
            minHz: 300,
            maxHz: 20_000,
            stepHz: 480,
            extraTones: [(hz: 32_000, amp: 0.2)]
        )
        try writeFloatWAV(url: wavURL, sampleRate: 96_000, interleavedStereo: pcm)

        let analyzer = SpectralIntegrityAnalyzer()
        let options = SpectrogramRenderOptions(width: 800, height: 400, fftSize: 4096, palette: .magmaObsidian)
        let result = try await analyzer.analyze(url: wavURL, format: .wav, renderSpectrogram: true, options: options)

        XCTAssertEqual(result.verdict, .verifiedHiRes)
        let image = try XCTUnwrap(result.spectrogramImage)
        XCTAssertEqual(image.width, 800)
        XCTAssertEqual(image.height, 400)

        // Verify PNG export is valid and non-empty
        let pngData = try XCTUnwrap(SpectralIntegrityAnalyzer.pngData(from: image, description: result.summarySentence))
        XCTAssertGreaterThan(pngData.count, 4_000)
        XCTAssertEqual(Array(pngData.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        // Also test Grayscale + Log frequency scale rendering
        let grayOptions = SpectrogramRenderOptions(width: 640, height: 320, palette: .grayscaleInk, frequencyScale: .logarithmic)
        let grayResult = try await analyzer.analyze(url: wavURL, format: .wav, renderSpectrogram: true, options: grayOptions)
        let grayImg = try XCTUnwrap(grayResult.spectrogramImage)
        XCTAssertEqual(grayImg.width, 640)
        XCTAssertEqual(grayImg.height, 320)
    }

    // MARK: - 2. On-Device Sonic Analysis Engine Tests

    func testSonicFeatureVector24DimL2UnitAnd96ByteRoundTrip() {
        let engine = SonicAnalysisEngine()
        let warmBass = synthesizeBandSignal(
            sampleRate: 44_100,
            durationSeconds: 2.0,
            minHz: 60,
            maxHz: 450,
            stepHz: 35
        )
        let warmBassVariant = synthesizeBandSignal(
            sampleRate: 44_100,
            durationSeconds: 2.0,
            minHz: 70,
            maxHz: 500,
            stepHz: 40
        )
        let brightTreble = synthesizeBandSignal(
            sampleRate: 44_100,
            durationSeconds: 2.0,
            minHz: 4_000,
            maxHz: 15_000,
            stepHz: 260
        )

        let resBass1 = engine.analyzePCM(interleavedSamples: warmBass, channels: 2, sampleRate: 44_100)
        let resBass2 = engine.analyzePCM(interleavedSamples: warmBassVariant, channels: 2, sampleRate: 44_100)
        let resTreble = engine.analyzePCM(interleavedSamples: brightTreble, channels: 2, sampleRate: 44_100)

        XCTAssertEqual(resBass1.vector.values.count, 24)
        XCTAssertEqual(resBass1.vector.l2Norm, 1.0, accuracy: 1e-4)
        XCTAssertGreaterThan(resBass1.framesAnalyzed, 30)

        // Compact 96-byte binary serialization round-trip
        let bytes = resBass1.vector.toBytes()
        XCTAssertEqual(bytes.count, 96)
        let decoded = SonicFeatureVector(bytes: bytes)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.cosineSimilarity(to: resBass1.vector) ?? 0, 1.0, accuracy: 1e-5)

        // Acoustic discrimination: warm bass signals should be far closer to each other than to bright treble
        let sameClassSim = resBass1.vector.cosineSimilarity(to: resBass2.vector)
        let crossClassSim = resBass1.vector.cosineSimilarity(to: resTreble.vector)
        XCTAssertGreaterThan(sameClassSim, crossClassSim + 0.15)
        XCTAssertLessThan(resBass1.spectralCentroidHz, resTreble.spectralCentroidHz)
    }

    func testSonicEngineAnalyzesWAVFileAndEstimatesRhythmicTempo() async throws {
        // Synthesize a 4-second 120 BPM percussive pulse train (2 beats/sec)
        let sr = 44_100.0
        let duration = 4.0
        let totalFrames = Int(sr * duration)
        var stereo = [Float](repeating: 0, count: totalFrames * 2)
        let beatPeriod = Int(sr * 0.5) // 120 BPM = 0.5 s/beat

        for n in 0..<totalFrames {
            let posInBeat = n % beatPeriod
            let env = Float(exp(-Double(posInBeat) / (sr * 0.04)))
            let sig = env * Float(sin(2.0 * Double.pi * 220.0 * Double(n) / sr) * 0.6 + sin(2.0 * Double.pi * 880.0 * Double(n) / sr) * 0.3)
            stereo[n * 2] = sig
            stereo[n * 2 + 1] = sig
        }

        let wavURL = tempDir.appendingPathComponent("pulse120bpm.wav")
        try writeFloatWAV(url: wavURL, sampleRate: Int(sr), interleavedStereo: stereo)

        let engine = SonicAnalysisEngine()
        let result = try await engine.analyze(url: wavURL, format: .wav)

        XCTAssertEqual(result.vector.values.count, 24)
        XCTAssertEqual(result.vector.l2Norm, 1.0, accuracy: 1e-4)
        XCTAssertGreaterThanOrEqual(result.estimatedBPM, 105.0)
        XCTAssertLessThanOrEqual(result.estimatedBPM, 135.0)
    }

    // MARK: - 3. Quality-Aware Duplicate Ranker Tests

    func testDuplicateQualityRankerPrefersGenuineLosslessOverFakeLosslessAndFakeHiRes() throws {
        let genuineCD = Track(
            filePath: "/Music/Album/01-genuine-cd.flac",
            fileSize: 32_000_000,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 240,
            isLossless: true,
            isHiRes: false,
            dynamicRangeDR: 11,
            artworkWidth: 1000,
            artworkHeight: 1000,
            hasFrontCover: true,
            title: "Everything In Its Right Place",
            artists: ["Radiohead"],
            album: "Kid A",
            albumArtists: ["Radiohead"],
            genres: ["Electronic"],
            trackNumber: 1,
            year: 2000
        )

        let fakeHiRes = Track(
            filePath: "/Downloads/01-upsampled-96k.flac",
            fileSize: 98_000_000,
            format: .flac,
            sampleRate: 96_000,
            bitDepth: 24,
            durationSeconds: 240,
            isLossless: true,
            isHiRes: true,
            dynamicRangeDR: 11,
            artworkWidth: 1400,
            artworkHeight: 1400,
            hasFrontCover: true,
            title: "Everything In Its Right Place",
            artists: ["Radiohead"],
            album: "Kid A",
            albumArtists: ["Radiohead"],
            genres: ["Electronic"],
            trackNumber: 1,
            year: 2000
        )

        let fakeLossless = Track(
            filePath: "/Downloads/01-transcode-mp3-to-flac.flac",
            fileSize: 35_000_000,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 240,
            isLossless: true,
            isHiRes: false,
            dynamicRangeDR: 11,
            title: "Everything In Its Right Place",
            artists: ["Radiohead"],
            album: "Kid A"
        )

        let mp3Copy = Track(
            filePath: "/Old/01-copy.mp3",
            fileSize: 9_600_000,
            format: .mp3,
            sampleRate: 44_100,
            bitDepth: 16,
            bitrateKbps: 320,
            durationSeconds: 240,
            isLossless: false,
            isHiRes: false,
            dynamicRangeDR: 9,
            title: "Everything In Its Right Place",
            artists: ["Radiohead"],
            album: "Kid A"
        )

        let verdicts: [UUID: SpectralVerdict] = [
            genuineCD.id: .verifiedLossless,
            fakeHiRes.id: .fakeHiRes,
            fakeLossless.id: .fakeLossless,
            mp3Copy.id: .lossy
        ]

        let ranked = try XCTUnwrap(DuplicateQualityRanker.rank(
            tracks: [fakeLossless, mp3Copy, fakeHiRes, genuineCD],
            verdictsByTrackID: verdicts
        ))

        XCTAssertEqual(ranked.recommendedKeepTrackID, genuineCD.id)
        XCTAssertEqual(ranked.rankedCopies.first?.trackID, genuineCD.id)
        XCTAssertTrue(ranked.rankedCopies.first?.isRecommendedKeep == true)

        // Fake lossless transcode must be ranked dead last (even below honest MP3 320)
        XCTAssertEqual(ranked.rankedCopies.last?.trackID, fakeLossless.id)
        XCTAssertFalse(ranked.copy(for: fakeLossless.id)?.warnings.isEmpty ?? true)
        XCTAssertFalse(ranked.copy(for: fakeHiRes.id)?.warnings.isEmpty ?? true)
        XCTAssertFalse(ranked.summaryReason.isEmpty)
    }

    func testDuplicateQualityRankerPicksHigherDR14OverBrickwalledCopy() throws {
        let dynamicMaster = Track(
            filePath: "/Music/1987-Original-CD.flac",
            fileSize: 30_000_000,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 240,
            isLossless: true,
            dynamicRangeDR: 13,
            title: "Classic Song",
            artists: ["Artist"],
            album: "Classic Album",
            year: 1987
        )

        let brickwalledRemaster = Track(
            filePath: "/Music/2015-Loudness-War-Remaster.flac",
            fileSize: 31_000_000,
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 240,
            isLossless: true,
            dynamicRangeDR: 5,
            title: "Classic Song",
            artists: ["Artist"],
            album: "Classic Album",
            year: 2015
        )

        let verdicts: [UUID: SpectralVerdict] = [
            dynamicMaster.id: .verifiedLossless,
            brickwalledRemaster.id: .verifiedLossless
        ]

        let ranked = try XCTUnwrap(DuplicateQualityRanker.rank(
            tracks: [brickwalledRemaster, dynamicMaster],
            verdictsByTrackID: verdicts
        ))

        XCTAssertEqual(ranked.recommendedKeepTrackID, dynamicMaster.id)
        let keptCopy = try XCTUnwrap(ranked.copy(for: dynamicMaster.id))
        let brickCopy = try XCTUnwrap(ranked.copy(for: brickwalledRemaster.id))
        XCTAssertGreaterThan(keptCopy.breakdown.dynamicRangeScore, brickCopy.breakdown.dynamicRangeScore + 10.0)
        XCTAssertTrue(brickCopy.warnings.contains(where: { $0.lowercased().contains("brickwalled") || $0.lowercased().contains("dr 5") }))
    }

    func testDuplicateQualityRankerPenalizesUpsampled44to48() throws {
        let genuine44 = Track(
            filePath: "/Music/cd-rip.flac",
            format: .flac,
            sampleRate: 44_100,
            bitDepth: 16,
            isLossless: true,
            dynamicRangeDR: 10,
            title: "Track",
            artists: ["Artist"],
            album: "Album"
        )
        let upsampled48 = Track(
            filePath: "/Music/upsampled-48k.flac",
            format: .flac,
            sampleRate: 48_000,
            bitDepth: 24,
            isLossless: true,
            dynamicRangeDR: 10,
            title: "Track",
            artists: ["Artist"],
            album: "Album"
        )

        let ranked = try XCTUnwrap(DuplicateQualityRanker.rank(
            tracks: [upsampled48, genuine44],
            verdictsByTrackID: [
                genuine44.id: .verifiedLossless,
                upsampled48.id: .upsampled44to48
            ]
        ))

        XCTAssertEqual(ranked.recommendedKeepTrackID, genuine44.id)
    }

    /// Drums and voices up to 20 kHz, the same music at every sample rate.
    private func music(seed: UInt64, brightness: Double, sampleRate: Double, seconds: Double = 12) -> [Float] {
        var state = seed
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(UInt64(1) << 31)
        }
        let voices = (0..<60).map { _ -> (step: Double, level: Double, phase: Double) in
            let hz = 60 * pow(20_000.0 / 60, random())
            return (2 * .pi * hz / sampleRate, pow(hz / 60, brightness) * (0.5 + random()), random() * 2 * .pi)
        }
        let beat = sampleRate * 60 / (90 + 60 * random())
        let total = voices.reduce(0) { $0 + $1.level }
        return (0..<Int(seconds * sampleRate)).map { n in
            let inBeat = Double(n).truncatingRemainder(dividingBy: beat) / beat
            let envelope = 0.2 + 0.8 * exp(-6 * inBeat)
            let sum = voices.reduce(0.0) { $0 + $1.level * sin($1.step * Double(n) + $1.phase) }
            return Float(sum / total * envelope * 1.5)
        }
    }

    func testAHiResFileSoundsLikeItsCDVersion() {
        let engine = SonicAnalysisEngine()
        func vector(_ seed: UInt64, _ brightness: Double, _ rate: Double) -> SonicFeatureVector {
            engine.analyzePCM(interleavedSamples: music(seed: seed, brightness: brightness, sampleRate: rate), channels: 1, sampleRate: rate).vector
        }
        let cd = vector(1, -0.7, 44_100)
        let other = vector(2, -0.35, 44_100)
        let distanceToOther = 1 - cd.cosineSimilarity(to: other)
        for rate in [48_000.0, 88_200, 96_000, 192_000] {
            let distance = 1 - cd.cosineSimilarity(to: vector(1, -0.7, rate))
            print("CD to \(Int(rate)) Hz: \(distance), to another song: \(distanceToOther)")
            XCTAssertLessThan(distance, distanceToOther * 0.25, "\(rate)")
        }
    }
}

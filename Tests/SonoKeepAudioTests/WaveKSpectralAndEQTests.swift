import Foundation
import XCTest
import SonoKeepCore
@testable import SonoKeepAudio

final class WaveKSpectralAndEQTests: XCTestCase {

    // MARK: - K1 Spectral Waveform Crossover & Cache Tests

    private func interleavedStereoSine(
        frequencyHz: Double,
        sampleRate: Double,
        seconds: Double,
        invertRight: Bool = false,
        amplitude: Float = 0.5
    ) -> [Float] {
        let frames = Int((sampleRate * seconds).rounded())
        var out = [Float](repeating: 0, count: frames * 2)
        let step = 2.0 * Double.pi * frequencyHz / sampleRate
        for i in 0..<frames {
            let s = amplitude * Float(sin(step * Double(i)))
            out[i * 2] = s
            out[i * 2 + 1] = invertRight ? -s : s
        }
        return out
    }

    func testSpectralAccumulatorDominanceAcrossLowMidHighSilenceAndPhaseInvertedStereo() {
        for rate in [44_100.0, 48_000.0, 96_000.0, 192_000.0] {
            // 1. 60 Hz -> Low dominant (> 90%)
            var lowAcc = SpectralWaveformAccumulator(sampleRate: rate, channels: 2, targetBuckets: 16, totalKnownFrames: Int64(rate * 1.0))
            let lowPCM = interleavedStereoSine(frequencyHz: 60, sampleRate: rate, seconds: 1.0)
            lowPCM.withUnsafeBufferPointer { lowAcc.consumeInterleaved($0, frameCount: lowPCM.count / 2) }
            let lowBins = lowAcc.finalize()
            XCTAssertGreaterThan(lowBins[8].normalizedWeights.low, 0.90, "60 Hz must dominate Low band at \(rate) Hz")

            // 2. 1,000 Hz -> Mid dominant (> 90%)
            var midAcc = SpectralWaveformAccumulator(sampleRate: rate, channels: 2, targetBuckets: 16, totalKnownFrames: Int64(rate * 1.0))
            let midPCM = interleavedStereoSine(frequencyHz: 1_000, sampleRate: rate, seconds: 1.0)
            midPCM.withUnsafeBufferPointer { midAcc.consumeInterleaved($0, frameCount: midPCM.count / 2) }
            let midBins = midAcc.finalize()
            XCTAssertGreaterThan(midBins[8].normalizedWeights.mid, 0.90, "1 kHz must dominate Mid band at \(rate) Hz")

            // 3. 8,000 Hz -> High dominant (> 90%)
            var highAcc = SpectralWaveformAccumulator(sampleRate: rate, channels: 2, targetBuckets: 16, totalKnownFrames: Int64(rate * 1.0))
            let highPCM = interleavedStereoSine(frequencyHz: 8_000, sampleRate: rate, seconds: 1.0)
            highPCM.withUnsafeBufferPointer { highAcc.consumeInterleaved($0, frameCount: highPCM.count / 2) }
            let highBins = highAcc.finalize()
            XCTAssertGreaterThan(highBins[8].normalizedWeights.high, 0.90, "8 kHz must dominate High band at \(rate) Hz")
        }

        // 4. Phase-inverted stereo preserves full independent-channel Low dominance (never cancels like mono sum)
        let rate = 48_000.0
        var invAcc = SpectralWaveformAccumulator(sampleRate: rate, channels: 2, targetBuckets: 16, totalKnownFrames: Int64(rate * 1.0))
        let invPCM = interleavedStereoSine(frequencyHz: 60, sampleRate: rate, seconds: 1.0, invertRight: true)
        invPCM.withUnsafeBufferPointer { invAcc.consumeInterleaved($0, frameCount: invPCM.count / 2) }
        let invBins = invAcc.finalize()
        XCTAssertFalse(invBins[8].isSilent)
        XCTAssertGreaterThan(invBins[8].normalizedWeights.low, 0.90, "Inverted stereo must NOT cancel in per-channel LR4 crossover")

        // 5. Silence stays strictly silent
        var silAcc = SpectralWaveformAccumulator(sampleRate: rate, channels: 2, targetBuckets: 16, totalKnownFrames: Int64(rate * 0.5))
        let zeros = [Float](repeating: 0, count: Int(rate))
        zeros.withUnsafeBufferPointer { silAcc.consumeInterleaved($0, frameCount: zeros.count / 2) }
        XCTAssertTrue(silAcc.finalize().allSatisfy(\.isSilent))

        // 6. Unknown-length streaming compaction remains bounded & preserves band dominance
        var streamAcc = SpectralWaveformAccumulator(sampleRate: rate, channels: 2, targetBuckets: 32, totalKnownFrames: nil)
        let longHigh = interleavedStereoSine(frequencyHz: 8_000, sampleRate: rate, seconds: 1.5)
        longHigh.withUnsafeBufferPointer { streamAcc.consumeInterleaved($0, frameCount: longHigh.count / 2) }
        let streamedBins = streamAcc.finalize()
        XCTAssertEqual(streamedBins.count, 32)
        XCTAssertGreaterThan(streamedBins[16].normalizedWeights.high, 0.90)
    }

    func testWaveformAnalyzerSpectralRealWAVCUEWindowAndCacheResilience() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-wavek-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // First half = 60 Hz bass, second half = 8,000 Hz treble (2.0 s total @ 48 kHz)
        let wavURL = dir.appendingPathComponent("split_spectrum.wav")
        try writeSplitFrequencyWAV(to: wavURL, sampleRate: 48_000, lowFreq: 60, highFreq: 8_000, halfSeconds: 1.0)

        let analyzer = WaveformAnalyzer()
        let cache = SpectralWaveformCache(directoryURL: dir.appendingPathComponent("cache", isDirectory: true), maxBytes: 512 * 1024)
        let track = Track(
            filePath: wavURL.path,
            format: .wav,
            codecName: "WAV PCM",
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 2.0,
            isLossless: true,
            title: "Split Spectrum"
        )

        let env = try await analyzer.analyzeSpectral(for: track, cache: cache, bins: 64)
        XCTAssertEqual(env.peaks.count, 64)
        XCTAssertEqual(env.spectralBins?.count, 64)
        XCTAssertEqual(env.spectralVersion, SpectralWaveformLayout.currentSpectralVersion)

        let bins = try XCTUnwrap(env.spectralBins)
        XCTAssertGreaterThan(bins[12].normalizedWeights.low, 0.85, "First half of WAV must be Low-dominant")
        XCTAssertGreaterThan(bins[52].normalizedWeights.high, 0.85, "Second half of WAV must be High-dominant")

        // Cache hit returns exact round-tripped envelope
        let key = SpectralWaveformCache.CacheKey.forTrack(track, bucketCount: 64)
        let cached = try XCTUnwrap(cache.load(for: key))
        XCTAssertEqual(cached.peaks.count, 64)
        XCTAssertEqual(cached.spectralBins?[12].lowPower ?? 0, bins[12].lowPower, accuracy: 1e-6)

        // Corrupt cache file is safely discarded (returns nil instead of crashing)
        let cacheFile = cache.directoryURL.appendingPathComponent(key.filename)
        try Data([0xDE, 0xAD, 0xBE, 0xEF, 0x00]).write(to: cacheFile)
        XCTAssertNil(cache.load(for: key))

        // CUE sub-window covering only the second half (1.0...2.0 s) is strictly High-dominant throughout
        let cueEnv = try await analyzer.analyze(url: wavURL, format: .wav, startSeconds: 1.0, endSeconds: 2.0, bins: 32, includeSpectral: true)
        let cueBins = try XCTUnwrap(cueEnv.spectralBins)
        XCTAssertGreaterThan(cueBins[16].normalizedWeights.high, 0.85)
    }

    // MARK: - K2 EQResponseSnapshot Exact Parity Tests

    func testEQResponseSnapshotMatchesStagedCoefficientsPhaseAnd192Cap() throws {
        let rate = 48_000.0

        // 1. Identity settings -> 0 dB magnitude & 0 deg phase
        let flat = EQResponseSnapshotBuilder.evaluate(settings: EQSettings(), sampleRate: rate, sampleCount: 128)
        XCTAssertEqual(flat.frequenciesHz.count, 128)
        XCTAssertTrue(flat.magnitudeDb.allSatisfy { abs($0) < 1e-9 })
        XCTAssertTrue(flat.phaseDegrees.allSatisfy { abs($0) < 1e-9 })
        XCTAssertNil(flat.headphoneCorrectionDb)

        // 2. All 5 filter types + preamp match EqualizerDSP.frequencyResponseCurve within 0.05 dB
        let bands: [EQBand] = [
            EQBand(frequencyHz: 45, gainDb: 0, q: 0.707, filterType: .highPass, isEnabled: true),
            EQBand(frequencyHz: 120, gainDb: 4.5, q: 0.707, filterType: .lowShelf, isEnabled: true),
            EQBand(frequencyHz: 1_000, gainDb: -3.5, q: 2.2, filterType: .peaking, isEnabled: true),
            EQBand(frequencyHz: 6_000, gainDb: 2.5, q: 0.8, filterType: .highShelf, isEnabled: true),
            EQBand(frequencyHz: 15_000, gainDb: 0, q: 0.707, filterType: .lowPass, isEnabled: true),
            EQBand(frequencyHz: 500, gainDb: 12.0, q: 1.0, filterType: .peaking, isEnabled: false) // disabled must be identity!
        ]
        var settings = EQSettings(isEnabled: true, preampDb: -2.0, parametricBands: bands)
        settings.graphicGainsDb[3] = 2.0 // 250 Hz graphic band

        let snap = EQResponseSnapshotBuilder.evaluate(settings: settings, sampleRate: rate, sampleCount: 128, revision: 7)
        XCTAssertEqual(snap.revision, 7)

        let refCurve = EqualizerDSP.frequencyResponseCurve(
            settings: settings,
            frequenciesHz: snap.frequenciesHz,
            sampleRate: rate,
            includePreamp: true,
            includeHeadphoneProfile: false
        )
        for i in 0..<snap.frequenciesHz.count {
            XCTAssertEqual(snap.magnitudeDb[i], refCurve[i], accuracy: 0.05, "Magnitude mismatch at \(snap.frequenciesHz[i]) Hz")
            XCTAssertGreaterThanOrEqual(snap.phaseDegrees[i], -180.0)
            XCTAssertLessThanOrEqual(snap.phaseDegrees[i], 180.0)
        }

        // 3. Headphone-only correction when user EQ is disabled
        let hp = HeadphoneProfile(
            id: "test-hp",
            name: "Reference Open",
            manufacturer: "SonoKeep",
            preampDb: -1.5,
            bands: [EQBand(frequencyHz: 3_000, gainDb: -4.0, q: 2.0, filterType: .peaking)],
            source: "Test"
        )
        let hpOnly = EQResponseSnapshotBuilder.evaluate(
            settings: EQSettings(isEnabled: false, preampDb: 6.0, parametricBands: bands),
            sampleRate: rate,
            sampleCount: 64,
            headphoneProfile: hp
        )
        let hpCurve: [Double] = try XCTUnwrap(hpOnly.headphoneCorrectionDb)
        for i in 0..<hpOnly.frequenciesHz.count {
            XCTAssertEqual(hpOnly.magnitudeDb[i], hpCurve[i], accuracy: 1e-6, "Headphone-only mode must equal headphone correction curve")
        }

        // 4. 192-slot cap parity: disabled parametric bands occupy slots so bands beyond slot 192 are excluded
        var paddedBands = (0..<(EqualizerDSP.maxActiveBands - EqualizerDSP.graphicBandCount)).map { _ in
            EQBand(frequencyHz: 1_000, gainDb: 6.0, q: 1.0, filterType: .peaking, isEnabled: false)
        }
        paddedBands.append(EQBand(frequencyHz: 1_000, gainDb: 12.0, q: 1.0, filterType: .peaking, isEnabled: true))
        let cappedSettings = EQSettings(isEnabled: true, preampDb: 0, parametricBands: paddedBands)
        let cappedSnap = EQResponseSnapshotBuilder.evaluate(settings: cappedSettings, sampleRate: rate, sampleCount: 32)
        XCTAssertTrue(cappedSnap.magnitudeDb.allSatisfy { abs($0) < 1e-6 }, "Band past 192-slot cap must not alter staged response")
    }

    // MARK: - Helpers

    private func writeSplitFrequencyWAV(
        to url: URL,
        sampleRate: Int,
        lowFreq: Double,
        highFreq: Double,
        halfSeconds: Double
    ) throws {
        let halfFrames = Int(Double(sampleRate) * halfSeconds)
        let totalFrames = halfFrames * 2
        let channels = 2
        let dataSize = totalFrames * channels * 2

        var wav = Data(capacity: 44 + dataSize)
        func u32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }

        wav.append(contentsOf: "RIFF".utf8)
        u32(UInt32(36 + dataSize))
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        u32(16); u16(1); u16(UInt16(channels))
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * channels * 2)); u16(UInt16(channels * 2)); u16(16)
        wav.append(contentsOf: "data".utf8)
        u32(UInt32(dataSize))

        for i in 0..<totalFrames {
            let freq = i < halfFrames ? lowFreq : highFreq
            let s = sin(2.0 * Double.pi * freq * Double(i) / Double(sampleRate)) * 0.5
            var v = Int16((s * 32_767.0).rounded()).littleEndian
            wav.append(Data(bytes: &v, count: 2))
            wav.append(Data(bytes: &v, count: 2))
        }
        try wav.write(to: url, options: .atomic)
    }
}

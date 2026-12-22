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

    // MARK: - Round 2 Regressions (M2, M3, M5, H3)

    func testM2UnknownLengthBoundedAmplitudeMatchesSpectralCompactionBoundaries() {
        let targetBuckets = 64
        let totalFrames = 600_000 // > 9x initial compaction threshold without known totalFrames
        let chunkFrames = 4096
        var ampAccum = WaveformAnalyzer.BoundedAmplitudeAccumulator(targetBuckets: targetBuckets)
        var specAccum = SpectralWaveformAccumulator(sampleRate: 48_000, channels: 2, targetBuckets: targetBuckets, totalKnownFrames: nil)

        var pcm = [Float](repeating: 0, count: chunkFrames * 2)
        var mono = [Float](repeating: 0, count: chunkFrames)
        var emitted = 0
        while emitted < totalFrames {
            let n = min(chunkFrames, totalFrames - emitted)
            let isHighHalf = emitted >= totalFrames / 2
            let freq = isHighHalf ? 7_500.0 : 65.0
            let amp: Float = isHighHalf ? 0.8 : 0.4
            for i in 0..<n {
                let s = amp * Float(sin(2.0 * Double.pi * freq * Double(emitted + i) / 48_000.0))
                pcm[i * 2] = s
                pcm[i * 2 + 1] = s
                mono[i] = abs(s)
            }
            pcm.withUnsafeBufferPointer { specAccum.consumeInterleaved($0, frameCount: n) }
            mono.withUnsafeBufferPointer { ampAccum.consumeMonoMagnitudes($0, frameCount: n) }
            XCTAssertLessThan(ampAccum.buckets.count, targetBuckets * 2, "BoundedAmplitudeAccumulator must stay strictly < 2 * targetBuckets")
            emitted += n
        }

        let (peaks, rms) = ampAccum.finalize()
        let spectral = specAccum.finalize()
        XCTAssertEqual(peaks.count, targetBuckets)
        XCTAssertEqual(rms.count, targetBuckets)
        XCTAssertEqual(spectral.count, targetBuckets)
        // First half (0.4 amplitude, 65 Hz) vs second half (0.8 amplitude, 7.5 kHz) align at identical temporal boundary
        XCTAssertLessThan(peaks[10], peaks[54], "Amplitude step must align cleanly in bounded streaming output")
        XCTAssertGreaterThan(spectral[10].normalizedWeights.low, 0.85)
        XCTAssertGreaterThan(spectral[54].normalizedWeights.high, 0.85)
    }

    func testM3TwentyFourChannelInterleavedStridePreservesFrameAlignment() {
        let sr = 48_000.0
        let channels = 24
        let frames = 24_000 // 0.5 s
        var acc = SpectralWaveformAccumulator(sampleRate: sr, channels: channels, targetBuckets: 16, totalKnownFrames: Int64(frames))
        XCTAssertEqual(acc.channels, 24)
        XCTAssertEqual(acc.analyzedChannels, 16)

        // Pure 60 Hz on channels 0..<16, strong 8 kHz tone on channels 16..<24.
        // If stride were wrongly clamped to 16, 8 kHz samples would leak into analyzed channels!
        var pcm = [Float](repeating: 0, count: frames * channels)
        for f in 0..<frames {
            let low = Float(sin(2.0 * Double.pi * 60.0 * Double(f) / sr)) * 0.6
            let high = Float(sin(2.0 * Double.pi * 8_000.0 * Double(f) / sr)) * 0.9
            let base = f * channels
            for c in 0..<16 { pcm[base + c] = low }
            for c in 16..<channels { pcm[base + c] = high }
        }
        pcm.withUnsafeBufferPointer { acc.consumeInterleaved($0, frameCount: frames) }
        let bins = acc.finalize()
        let midBin = bins[8]
        XCTAssertGreaterThan(midBin.normalizedWeights.low, 0.90, "24-ch stride must keep channels 0..<16 aligned without leaking ch 16..<23")
        XCTAssertLessThan(midBin.normalizedWeights.high, 0.05)

        // Short-buffer guard must never crash or read past buffer.count
        var shortAcc = SpectralWaveformAccumulator(sampleRate: sr, channels: 24, targetBuckets: 8, totalKnownFrames: 100)
        let shortBuf = [Float](repeating: 0.25, count: 48) // only 2 complete frames
        shortBuf.withUnsafeBufferPointer { shortAcc.consumeInterleaved($0, frameCount: 100) }
        XCTAssertEqual(shortAcc.finalize().count, 8)
    }

    func testM5AtomicSnapshotPreservesUnclampedValuesAnalyticPhaseAndHeadphoneTruncation() throws {
        let rate = 48_000.0
        let dsp = EqualizerDSP(sampleRate: rate)
        dsp.isEnabled = true
        dsp.preampDb = 28.0 // intentionally above EQSettings' +/-24 clamp to verify atomic unclamped evaluation
        let band = EQBand(frequencyHz: 1_000, gainDb: 6.0, q: 1.0, filterType: .peaking, isEnabled: true)
        dsp.parametricBands = [band]

        let snap = dsp.makeResponseSnapshot(sampleCount: 128)
        let coeffs = BiquadCoefficients.design(type: .peaking, frequencyHz: 1_000, sampleRate: rate, gainDb: 6.0, q: 1.0)

        // Verify magnitude & exact analytic phase H(e^{jω}) at every plotted bin
        for i in snap.frequenciesHz.indices {
            let f = snap.frequenciesHz[i]
            let w = 2.0 * Double.pi * f / rate
            let cosW = cos(w), sinW = sin(w)
            let cos2W = cos(2.0 * w), sin2W = sin(2.0 * w)
            let numRe = coeffs.b0 + coeffs.b1 * cosW + coeffs.b2 * cos2W
            let numIm = -coeffs.b1 * sinW - coeffs.b2 * sin2W
            let denRe = 1.0 + coeffs.a1 * cosW + coeffs.a2 * cos2W
            let denIm = -coeffs.a1 * sinW - coeffs.a2 * sin2W
            let expectedMagDb = 28.0 + 10.0 * log10(max(1e-24, (numRe * numRe + numIm * numIm) / max(1e-24, denRe * denRe + denIm * denIm)))
            let expectedPhaseDeg = EQPlotGeometry.wrapPhaseDegrees((atan2(numIm, numRe) - atan2(denIm, denRe)) * 180.0 / Double.pi)

            XCTAssertEqual(snap.magnitudeDb[i], expectedMagDb, accuracy: 1e-4, "Unclamped atomic magnitude mismatch at \(f) Hz")
            let phaseDiff = abs(EQPlotGeometry.wrapPhaseDegrees(snap.phaseDegrees[i] - expectedPhaseDeg))
            XCTAssertLessThan(phaseDiff, 1e-3, "Analytic phase mismatch at \(f) Hz")
        }

        // Headphone-slot truncation past 192 total slots (10 graphic + 182 parametric = 192 -> headphone bands truncated, preamp retained)
        let fullParametric = (0..<(EqualizerDSP.maxActiveBands - EqualizerDSP.graphicBandCount)).map { _ in
            EQBand(frequencyHz: 1_000, gainDb: 0.0, q: 1.0, filterType: .peaking, isEnabled: false)
        }
        let hp = HeadphoneProfile(
            id: "trunc-hp",
            name: "Truncated HP",
            manufacturer: "Test",
            preampDb: -3.0,
            bands: [EQBand(frequencyHz: 2_000, gainDb: 9.0, q: 1.0, filterType: .peaking, isEnabled: true)]
        )
        dsp.preampDb = 0.0
        dsp.parametricBands = fullParametric
        dsp.headphoneProfile = hp
        let truncSnap = dsp.makeResponseSnapshot(sampleCount: 32)
        // All headphone biquad bands were past slot 192, so only headphone preampDb (-3.0) applies across all frequencies
        for mag in truncSnap.magnitudeDb {
            XCTAssertEqual(mag, -3.0, accuracy: 1e-5, "Headphone biquads beyond slot 192 must be truncated identically to EqualizerDSP")
        }
    }

    func testH3AnalyzeUnifiedDecodesOnceOnMissAndZeroTimesOnCacheHit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveKUnified-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appendingPathComponent("unified.wav")
        try writeSplitFrequencyWAV(to: wavURL, sampleRate: 48_000, lowFreq: 60, highFreq: 7_500, halfSeconds: 0.4)
        let attrs = try FileManager.default.attributesOfItem(atPath: wavURL.path)
        let track = Track(
            filePath: wavURL.path,
            fileSize: (attrs[.size] as? NSNumber)?.int64Value ?? 0,
            dateModified: (attrs[.modificationDate] as? Date) ?? Date(),
            format: .wav,
            sampleRate: 48_000,
            bitDepth: 16,
            channels: 2,
            durationSeconds: 0.8
        )

        let cache = SpectralWaveformCache(directoryURL: dir.appendingPathComponent("Cache"), maxBytes: 4 * 1024 * 1024)
        let lock = NSLock()
        var opens = 0
        WaveformAnalyzer.onDecoderLifecycleForTesting = { starting, path in
            guard path == wavURL.path, starting else { return }
            lock.withLock { opens += 1 }
        }
        defer { WaveformAnalyzer.onDecoderLifecycleForTesting = nil }

        let first = try await WaveformAnalyzer().analyzeUnified(for: track, cache: cache, bins: 256, legacyPeakBins: 360)
        XCTAssertFalse(first.servedFromCache)
        XCTAssertEqual(first.envelope.peaks.count, 256)
        XCTAssertEqual(first.envelope.spectralBins?.count, 256)
        XCTAssertEqual(first.legacyPeaks.count, 360)
        XCTAssertEqual(lock.withLock { opens }, 1, "Cache miss must open exactly 1 decoder for both spectral and legacy outputs")

        let second = try await WaveformAnalyzer().analyzeUnified(for: track, cache: cache, bins: 256, legacyPeakBins: 360)
        XCTAssertTrue(second.servedFromCache)
        XCTAssertEqual(second.legacyPeaks.count, 360)
        XCTAssertEqual(second.legacyPeaks, first.legacyPeaks, "Cache hit must return exact element-wise identical legacy peaks as cache miss")
        XCTAssertEqual(lock.withLock { opens }, 1, "Cache hit must open 0 additional decoders")
    }

    func testEqualizerDSPFieldGroupRevisionsStayIsolatedAndMonotonic() {
        let eq = EqualizerDSP()
        let v0 = eq.configurationVersion
        let p0 = eq.parametricVersion
        let g0 = eq.preampGraphicVersion

        // Non-EQ field mutations (sampleRate, headphoneProfile, isEnabled) bump global configurationVersion
        // WITHOUT disturbing parametricVersion or preampGraphicVersion.
        eq.sampleRate = 96_000
        XCTAssertGreaterThan(eq.configurationVersion, v0)
        XCTAssertEqual(eq.parametricVersion, p0)
        XCTAssertEqual(eq.preampGraphicVersion, g0)

        let v1 = eq.configurationVersion
        eq.headphoneProfile = HeadphoneProfile.builtIns.first
        XCTAssertGreaterThan(eq.configurationVersion, v1)
        XCTAssertEqual(eq.parametricVersion, p0)
        XCTAssertEqual(eq.preampGraphicVersion, g0)

        let v2 = eq.configurationVersion
        eq.isEnabled.toggle()
        XCTAssertGreaterThan(eq.configurationVersion, v2)
        XCTAssertEqual(eq.parametricVersion, p0)
        XCTAssertEqual(eq.preampGraphicVersion, g0)

        // Parametric writes bump ONLY parametricVersion + configurationVersion
        let band = EQBand(frequencyHz: 1_000, gainDb: 2.0, q: 1.4, filterType: .peaking, isEnabled: true)
        eq.parametricBands = [band]
        let p1 = eq.parametricVersion
        XCTAssertGreaterThan(p1, p0)
        XCTAssertEqual(eq.preampGraphicVersion, g0)

        // Preamp & graphic writes bump ONLY preampGraphicVersion + configurationVersion
        eq.preampDb = -2.5
        let g1 = eq.preampGraphicVersion
        XCTAssertGreaterThan(g1, g0)
        XCTAssertEqual(eq.parametricVersion, p1)

        eq.setGraphicGain(bandIndex: 2, gainDb: 3.0)
        let g2 = eq.preampGraphicVersion
        XCTAssertGreaterThan(g2, g1)
        XCTAssertEqual(eq.parametricVersion, p1)

        // Preset application bumps BOTH field-group revisions even when values match existing fields
        let sameValues = EQPreset(
            id: "same",
            name: "Same",
            preampDb: -2.5,
            graphicGainsDb: eq.graphicGainsDb,
            parametricBands: [band],
            isBuiltIn: false
        )
        eq.apply(preset: sameValues)
        XCTAssertGreaterThan(eq.parametricVersion, p1)
        XCTAssertGreaterThan(eq.preampGraphicVersion, g2)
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

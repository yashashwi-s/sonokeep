import Foundation
import Accelerate
import SonoKeepCore

// MARK: - Sonic Analysis Diagnostics & Result

/// Result of autocorrelation tempo estimation with octave disambiguation and honesty score.
public struct TempoEstimate: Sendable, Equatable, Hashable {
    /// Estimated tempo in beats per minute (`60...180`).
    public let bpm: Double
    /// Normalized periodicity confidence in `0...1`.
    public let confidence: Double

    public init(bpm: Double, confidence: Double) {
        self.bpm = bpm
        self.confidence = confidence
    }
}

public struct SonicAnalysisResult: Codable, Sendable, Hashable {
    /// Compact L2-normalized 24-dimensional unit feature vector (96 bytes as `24 * Float32`).
    public let vector: SonicFeatureVector
    /// Estimated onset tempo in BPM (`60...180`), or 120 as a neutral value when no tempo was found.
    public let estimatedBPM: Double
    /// The estimated tempo, or `nil` when the music has none that could be found.
    public let measuredBPM: Double?
    /// Mean spectral centroid in Hz.
    public let spectralCentroidHz: Double
    /// Estimated dynamic crest factor in dB.
    public let dynamicCrestDb: Double
    /// Number of STFT frames analyzed.
    public let framesAnalyzed: Int

    public init(
        vector: SonicFeatureVector,
        estimatedBPM: Double,
        measuredBPM: Double? = nil,
        spectralCentroidHz: Double,
        dynamicCrestDb: Double,
        framesAnalyzed: Int
    ) {
        self.vector = vector
        self.estimatedBPM = estimatedBPM
        self.measuredBPM = measuredBPM
        self.spectralCentroidHz = spectralCentroidHz
        self.dynamicCrestDb = dynamicCrestDb
        self.framesAnalyzed = framesAnalyzed
    }
}

// MARK: - On-Device Sonic Analysis Engine (Pure Accelerate / vDSP)

/// 100% on-device Apple `Accelerate` (`vDSP`) acoustic feature extractor producing a compact
/// 24-dimensional L2 unit `SonicFeatureVector` (96 bytes) for fast cosine-similarity Sonic Radio.
///
/// Extracted dimensions:
/// - `[0...11]`:  12 MFCCs (26-band triangular Mel filterbank + Type-II DCT)
/// - `[12]`:      Spectral centroid (normalized to Nyquist)
/// - `[13]`:      Spectral rolloff 85% (normalized to Nyquist)
/// - `[14]`:      Spectral flatness
/// - `[15]`:      Zero-crossing rate
/// - `[16]`:      Dynamic crest factor / DR proxy
/// - `[17...20]`: Sub-band energy ratios (bass 20–250 Hz, low-mid 250–1k, high-mid 1k–4k, treble 4k–Nyquist)
/// - `[21]`:      Spectral flux (transient / percussive activity)
/// - `[22]`:      Normalized RMS loudness
/// - `[23]`:      Onset tempo estimate (autocorrelation BPM in 60–180 BPM range)
public final class SonicAnalysisEngine: Sendable {

    public static let defaultFFTSize: Int = 2048
    public static let melBandCount: Int = 26
    public static let mfccCount: Int = 12

    private let onMapMeasurementExtracted: (@Sendable (MapMeasurementRecord) -> Void)?

    public init(onMapMeasurementExtracted: (@Sendable (MapMeasurementRecord) -> Void)? = nil) {
        self.onMapMeasurementExtracted = onMapMeasurementExtracted
    }

    // MARK: - Public API

    /// Extracts a 24-dim L2 unit `SonicFeatureVector` and acoustic metrics for a `Track`.
    public func analyze(track: Track) async throws -> SonicAnalysisResult {
        let url = URL(fileURLWithPath: track.filePath)
        let format = track.format != .unknown ? track.format : AudioFormat.from(fileExtension: url.pathExtension)
        let result = try await analyze(
            url: url,
            format: format,
            startSeconds: track.cueStartSeconds,
            endSeconds: track.cueEndSeconds
        )
        if let sink = onMapMeasurementExtracted {
            sink(Self.mapMeasurement(from: result, for: track))
        }
        return result
    }

    /// Extracts both the 24-dim `SonicAnalysisResult` and a revision-tracked `MapMeasurementRecord`
    /// carrying the measured spectral centroid in Hz (when valid frames were analyzed).
    public func analyzeWithMapMeasurement(
        track: Track
    ) async throws -> (result: SonicAnalysisResult, measurement: MapMeasurementRecord) {
        let result = try await analyze(track: track)
        let measurement = Self.mapMeasurement(from: result, for: track)
        return (result, measurement)
    }

    /// Builds a `MapMeasurementRecord` carrying measured `centroid_hz` from a `SonicAnalysisResult`.
    public static func mapMeasurement(
        from result: SonicAnalysisResult,
        for track: Track,
        inspectDisk: Bool = true
    ) -> MapMeasurementRecord {
        MapMeasurementWriter.record(from: result, for: track, inspectDisk: inspectDisk)
    }

    /// Extracts a 24-dim L2 unit `SonicFeatureVector` from an audio file URL using native decoding.
    public func analyze(
        url: URL,
        format: AudioFormat? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil
    ) async throws -> SonicAnalysisResult {
        try await Task.detached(priority: .utility) {
            try Self.analyzeFileSync(
                url: url,
                format: format,
                startSeconds: startSeconds,
                endSeconds: endSeconds
            )
        }.value
    }

    /// Directly extracts a 24-dim `SonicFeatureVector` from interleaved Float32 PCM samples.
    public func analyzePCM(
        interleavedSamples: [Float],
        channels: Int,
        sampleRate: Double
    ) -> SonicAnalysisResult {
        let ch = max(1, channels)
        let frameCount = interleavedSamples.count / ch
        var mono = [Float](repeating: 0, count: frameCount)
        if ch == 1 {
            mono = Array(interleavedSamples.prefix(frameCount))
        } else {
            let invCh = 1.0 / Float(ch)
            for i in 0..<frameCount {
                let base = i * ch
                var sum: Float = 0
                for c in 0..<ch { sum += interleavedSamples[base + c] }
                mono[i] = sum * invCh
            }
        }
        return Self.extractFeatures(mono: mono, sampleRate: max(8_000.0, sampleRate))
    }

    /// Estimates tempo (`60...180 BPM`) and normalized confidence (`0...1`) from mono Float32 PCM
    /// using half-wave rectified spectral-flux autocorrelation with half/double-time disambiguation.
    /// Returns `nil` for near-silent, too-short, or non-periodic input.
    public static func estimateTempo(monoSamples: [Float], sampleRate: Double) -> TempoEstimate? {
        guard !monoSamples.isEmpty, sampleRate.isFinite, sampleRate > 0 else { return nil }

        // Check input RMS and reject near-silence (< -65 dBFS) before FFT work.
        let samples: [Float]
        var rms: Float = 0
        monoSamples.withUnsafeBufferPointer { ptr in
            vDSP_rmsqv(ptr.baseAddress!, 1, &rms, vDSP_Length(monoSamples.count))
        }
        if !rms.isFinite {
            let sanitized = monoSamples.map { $0.isFinite ? $0 : 0 }
            sanitized.withUnsafeBufferPointer { ptr in
                vDSP_rmsqv(ptr.baseAddress!, 1, &rms, vDSP_Length(sanitized.count))
            }
            samples = sanitized
        } else {
            samples = monoSamples
        }
        guard rms.isFinite, rms >= 5.62341325e-4 else { return nil }

        // Adapt FFT & hop size to sample rate so onset hop resolution stays near ~43–47 Hz.
        let fftSize: Int
        if sampleRate <= 14_000.0 {
            fftSize = 512
        } else if sampleRate <= 26_000.0 {
            fftSize = 1024
        } else if sampleRate <= 60_000.0 {
            fftSize = 2048
        } else if sampleRate <= 120_000.0 {
            fftSize = 4096
        } else {
            fftSize = 8192
        }
        let halfN = fftSize / 2
        let hopSize = fftSize / 2
        guard samples.count >= fftSize else { return nil }

        let log2n = vDSP_Length(round(log2(Double(fftSize))))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        var windowed = [Float](repeating: 0, count: fftSize)
        var realBuf = [Float](repeating: 0, count: halfN)
        var imagBuf = [Float](repeating: 0, count: halfN)
        var magSq = [Float](repeating: 0, count: halfN)
        var mag = [Float](repeating: 0, count: halfN)
        var prevMag = [Float](repeating: 0, count: halfN)

        var onsetFlux: [Float] = []
        onsetFlux.reserveCapacity(samples.count / hopSize)
        var magnitudeSum = 0.0
        var hasPrevMag = false

        var offset = 0
        while offset + fftSize <= samples.count {
            samples.withUnsafeBufferPointer { ptr in
                vDSP_vmul(ptr.baseAddress!.advanced(by: offset), 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
            }

            realBuf.withUnsafeMutableBufferPointer { rPtr in
                imagBuf.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    windowed.withUnsafeBufferPointer { wPtr in
                        wPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                            vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &magSq, 1, vDSP_Length(halfN))
                }
            }
            magSq[0] = realBuf[0] * realBuf[0]

            var countInt = Int32(halfN)
            vvsqrtf(&mag, magSq, &countInt)

            var frameFlux: Float = 0
            if hasPrevMag {
                for k in 1..<halfN {
                    let diff = mag[k] - prevMag[k]
                    if diff > 0 { frameFlux += diff }
                }
                frameFlux /= Float(halfN)
            }
            prevMag = mag
            hasPrevMag = true
            onsetFlux.append(frameFlux)
            magnitudeSum += meanMagnitude(mag)

            offset += hopSize
        }

        return estimateTempo(
            onsetFlux: onsetFlux,
            hopRateHz: sampleRate / Double(hopSize),
            meanMagnitude: magnitudeSum / Double(max(1, onsetFlux.count))
        )
    }

    // MARK: - Multi-Point File Sampling

    private static func analyzeFileSync(
        url: URL,
        format: AudioFormat?,
        startSeconds: Double?,
        endSeconds: Double?
    ) throws -> SonicAnalysisResult {
        let resolvedFormat = format ?? AudioFormat.from(fileExtension: url.pathExtension)
        let decoder = try AudioDecoderFactory.open(
            url: url,
            format: resolvedFormat,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            preferDoP: false,
            decimationFactor: .factor32
        )
        defer { decoder.close() }

        let fmt = decoder.format
        let sampleRate = max(8_000.0, fmt.sampleRate)
        let channels = max(1, fmt.channels)
        let totalFrames = fmt.totalFrames

        // Sample 5 contiguous 3-second segments across the track (contiguous segments preserve onset tempo autocorrelation!)
        let segmentFrames = max(defaultFFTSize * 12, Int(min(sampleRate, 400_000) * 3.0))
        var monoSegments: [[Float]] = []

        if totalFrames > Int64(segmentFrames * 5) {
            let fractions: [Double] = [0.15, 0.35, 0.50, 0.65, 0.80]
            var rawBuf = [Float](repeating: 0, count: segmentFrames * channels)
            for frac in fractions {
                try Task.checkCancellation()
                let targetFrame = max(0, min(totalFrames - Int64(segmentFrames), Int64(Double(totalFrames) * frac)))
                try decoder.seek(toFrame: targetFrame)

                var readTotal = 0
                while readTotal < segmentFrames {
                    let read = try rawBuf.withUnsafeMutableBufferPointer { ptr -> Int in
                        try decoder.readFrames(into: ptr.baseAddress!.advanced(by: readTotal * channels), maxFrames: segmentFrames - readTotal)
                    }
                    guard read > 0 else { break }
                    readTotal += read
                }
                if readTotal >= defaultFFTSize {
                    monoSegments.append(downmixToMono(rawBuf, frameCount: readTotal, channels: channels))
                }
            }
        } else {
            let maxFrames = max(defaultFFTSize * 24, Int(min(sampleRate, 400_000) * 15.0))
            let chunkFrames = 8192
            var chunk = [Float](repeating: 0, count: chunkFrames * channels)
            var fullMono: [Float] = []
            fullMono.reserveCapacity(min(maxFrames, Int(max(0, totalFrames))))

            var totalRead = 0
            while totalRead < maxFrames {
                try Task.checkCancellation()
                let want = min(chunkFrames, maxFrames - totalRead)
                let read = try chunk.withUnsafeMutableBufferPointer { ptr -> Int in
                    try decoder.readFrames(into: ptr.baseAddress!, maxFrames: want)
                }
                guard read > 0 else { break }
                appendDownmix(chunk, frameCount: read, channels: channels, into: &fullMono)
                totalRead += read
            }
            if !fullMono.isEmpty {
                monoSegments.append(fullMono)
            }
        }

        return extractFeatures(segments: monoSegments, sampleRate: sampleRate)
    }

    // MARK: - vDSP 24-Dimensional Acoustic Extraction

    private static func extractFeatures(mono: [Float], sampleRate: Double) -> SonicAnalysisResult {
        extractFeatures(segments: [mono], sampleRate: sampleRate)
    }

    /// High sample rates are brought down to 44.1 or 48 kHz first. The features are measured against the highest
    /// frequency a file can hold, so the 96 kHz version of a song would otherwise look like different music.
    static func rateReduction(for sampleRate: Double) -> Int {
        var factor = 1
        while sampleRate / Double(factor) > 50_000 { factor *= 2 }
        return factor
    }

    private static func reduced(_ samples: [Float], by factor: Int) -> [Float] {
        guard factor > 1 else { return samples }

        // Windowed sinc low-pass that ends at 0.45 of the new rate.
        let half = 24 * factor
        let cutoff = 0.45 / Double(factor)
        var filter = (-half...half).map { n -> Float in
            let x = 2.0 * Double.pi * cutoff * Double(n)
            let sinc = n == 0 ? 1.0 : sin(x) / x
            let phase = Double.pi * Double(n + half) / Double(half)
            let window = 0.42 - 0.5 * cos(phase) + 0.08 * cos(2 * phase)
            return Float(2.0 * cutoff * sinc * window)
        }
        var total: Float = 0
        vDSP_sve(filter, 1, &total, vDSP_Length(filter.count))
        var scale = 1 / total
        vDSP_vsmul(filter, 1, &scale, &filter, 1, vDSP_Length(filter.count))

        let count = (samples.count - filter.count) / factor + 1
        guard samples.count >= filter.count, count > 0 else { return [] }
        var reduced = [Float](repeating: 0, count: count)
        vDSP_desamp(samples, vDSP_Stride(factor), filter, &reduced, vDSP_Length(count), vDSP_Length(filter.count))
        return reduced
    }

    private static func extractFeatures(segments fullRateSegments: [[Float]], sampleRate fullRate: Double) -> SonicAnalysisResult {
        let factor = rateReduction(for: fullRate)
        let segments = fullRateSegments.map { reduced($0, by: factor) }
        let sampleRate = fullRate / Double(factor)
        let fftSize = defaultFFTSize
        let halfN = fftSize / 2
        let hopSize = fftSize / 2
        let nyquist = sampleRate * 0.5
        let binHz = sampleRate / Double(fftSize)

        let log2n = vDSP_Length(round(log2(Double(fftSize))))
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return SonicAnalysisResult(
                vector: SonicFeatureVector(rawValues: []),
                estimatedBPM: 120.0,
                spectralCentroidHz: 0,
                dynamicCrestDb: 0,
                framesAnalyzed: 0
            )
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        let melFilterbank = buildMelFilterbank(
            melBands: melBandCount,
            halfN: halfN,
            sampleRate: sampleRate,
            minHz: 20.0,
            maxHz: min(16_000.0, nyquist)
        )
        let dctMatrix = buildDCTMatrix(melBands: melBandCount, mfccCount: mfccCount)

        // Precompute frequency vector for bins 0..<halfN
        var binFreqs = [Float](repeating: 0, count: halfN)
        for k in 0..<halfN {
            binFreqs[k] = Float(Double(k) * binHz)
        }

        // Sub-band bin boundaries
        let bassStart = max(1, Int(20.0 / binHz))
        let bassEnd = min(halfN, max(bassStart + 1, Int(250.0 / binHz)))
        let lowMidEnd = min(halfN, max(bassEnd + 1, Int(1_000.0 / binHz)))
        let highMidEnd = min(halfN, max(lowMidEnd + 1, Int(4_000.0 / binHz)))

        var windowed = [Float](repeating: 0, count: fftSize)
        var realBuf = [Float](repeating: 0, count: halfN)
        var imagBuf = [Float](repeating: 0, count: halfN)
        var magSq = [Float](repeating: 0, count: halfN)
        var mag = [Float](repeating: 0, count: halfN)
        var prevMag = [Float](repeating: 0, count: halfN)
        var logMel = [Float](repeating: 0, count: melBandCount)

        // Running feature accumulators
        var mfccSums = [Double](repeating: 0, count: mfccCount)
        var centroidSum = 0.0
        var rolloffSum = 0.0
        var flatnessSum = 0.0
        var zcrSum = 0.0
        var crestSum = 0.0
        var bassRatioSum = 0.0
        var lowMidRatioSum = 0.0
        var highMidRatioSum = 0.0
        var trebleRatioSum = 0.0
        var fluxSum = 0.0
        var rmsSum = 0.0
        var totalFrames = 0
        var tempoEstimates: [Double] = []

        for segment in segments where segment.count >= fftSize {
            var segmentOnsetFlux: [Float] = []
            segmentOnsetFlux.reserveCapacity(segment.count / hopSize)
            var magnitudeSum = 0.0
            var hasPrevMag = false

            var offset = 0
            while offset + fftSize <= segment.count {
                // Time-domain RMS, Peak, ZCR via vDSP
                var frameRMS: Float = 0
                var framePeak: Float = 0
                segment.withUnsafeBufferPointer { ptr in
                    let start = ptr.baseAddress!.advanced(by: offset)
                    vDSP_rmsqv(start, 1, &frameRMS, vDSP_Length(fftSize))
                    vDSP_maxmgv(start, 1, &framePeak, vDSP_Length(fftSize))
                    vDSP_vmul(start, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
                }

                // Zero-crossing rate
                var zcCount = 0
                var prevS = segment[offset]
                for i in (offset + 1)..<(offset + fftSize) {
                    let s = segment[i]
                    if (prevS >= 0 && s < 0) || (prevS < 0 && s >= 0) {
                        zcCount += 1
                    }
                    prevS = s
                }
                let zcr = Double(zcCount) / Double(fftSize - 1)

                // Forward real FFT -> power & magnitude spectra
                realBuf.withUnsafeMutableBufferPointer { rPtr in
                    imagBuf.withUnsafeMutableBufferPointer { iPtr in
                        var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                        windowed.withUnsafeBufferPointer { wPtr in
                            wPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { cPtr in
                                vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfN))
                            }
                        }
                        vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&split, 1, &magSq, 1, vDSP_Length(halfN))
                    }
                }
                // Clear packed Nyquist from DC bin
                magSq[0] = realBuf[0] * realBuf[0]

                var countInt = Int32(halfN)
                vvsqrtf(&mag, magSq, &countInt)

                // Spectral Flux (positive half-wave rectified)
                var frameFlux: Float = 0
                if hasPrevMag {
                    for k in 1..<halfN {
                        let diff = mag[k] - prevMag[k]
                        if diff > 0 { frameFlux += diff }
                    }
                    frameFlux /= Float(halfN)
                }
                prevMag = mag
                hasPrevMag = true
                segmentOnsetFlux.append(frameFlux)
                magnitudeSum += meanMagnitude(mag)

                // Skip near-silent frames from timbral averages (still keep them in onset envelope!)
                guard frameRMS > 1e-4 else {
                    offset += hopSize
                    continue
                }

                // 1. 12 MFCCs via Mel filterbank + Type-II DCT (skip c0 -> c1...c12)
                for m in 0..<melBandCount {
                    let band = melFilterbank[m]
                    var energy: Float = 0
                    for (binIdx, weight) in band {
                        energy += magSq[binIdx] * weight
                    }
                    logMel[m] = logf(max(1e-10, energy))
                }
                for c in 0..<mfccCount {
                    var coeff: Float = 0
                    vDSP_dotpr(logMel, 1, dctMatrix[c], 1, &coeff, vDSP_Length(melBandCount))
                    mfccSums[c] += Double(coeff)
                }

                // 2. Spectral Centroid
                var magSum: Float = 0
                var weightedFreqSum: Float = 0
                vDSP_sve(mag, 1, &magSum, vDSP_Length(halfN))
                vDSP_dotpr(mag, 1, binFreqs, 1, &weightedFreqSum, vDSP_Length(halfN))
                let centroidHz = magSum > 1e-8 ? Double(weightedFreqSum / magSum) : 0.0
                centroidSum += centroidHz

                // 3. Spectral Rolloff (85% cumulative power)
                var totalPower: Float = 0
                vDSP_sve(magSq, 1, &totalPower, vDSP_Length(halfN))
                let targetPower = totalPower * 0.85
                var cumPower: Float = 0
                var rolloffBin = 0
                for k in 1..<halfN {
                    cumPower += magSq[k]
                    if cumPower >= targetPower {
                        rolloffBin = k
                        break
                    }
                }
                rolloffSum += Double(rolloffBin) * binHz

                // 4. Spectral Flatness (geometric mean / arithmetic mean of power spectrum)
                var logSum = 0.0
                let activeBins = halfN - 1
                for k in 1..<halfN {
                    logSum += log(Double(max(1e-12, magSq[k])))
                }
                let geomMean = exp(logSum / Double(max(1, activeBins)))
                let arithMean = Double(totalPower) / Double(max(1, activeBins))
                let flatness = arithMean > 1e-12 ? min(1.0, max(0.0, geomMean / arithMean)) : 0.0
                flatnessSum += flatness

                // 5. ZCR & Dynamic Crest Factor (dB)
                zcrSum += zcr
                let crestDb = 20.0 * log10(Double(max(framePeak, frameRMS)) / Double(max(1e-6, frameRMS)))
                crestSum += min(30.0, max(0.0, crestDb))

                // 6. 4-Band Energy Ratios
                let safeTotal = max(1e-10, Double(totalPower))
                var eBass: Float = 0
                var eLowMid: Float = 0
                var eHighMid: Float = 0
                var eTreble: Float = 0
                magSq.withUnsafeBufferPointer { p in
                    if bassEnd > bassStart {
                        vDSP_sve(p.baseAddress!.advanced(by: bassStart), 1, &eBass, vDSP_Length(bassEnd - bassStart))
                    }
                    if lowMidEnd > bassEnd {
                        vDSP_sve(p.baseAddress!.advanced(by: bassEnd), 1, &eLowMid, vDSP_Length(lowMidEnd - bassEnd))
                    }
                    if highMidEnd > lowMidEnd {
                        vDSP_sve(p.baseAddress!.advanced(by: lowMidEnd), 1, &eHighMid, vDSP_Length(highMidEnd - lowMidEnd))
                    }
                    if halfN > highMidEnd {
                        vDSP_sve(p.baseAddress!.advanced(by: highMidEnd), 1, &eTreble, vDSP_Length(halfN - highMidEnd))
                    }
                }
                bassRatioSum += Double(eBass) / safeTotal
                lowMidRatioSum += Double(eLowMid) / safeTotal
                highMidRatioSum += Double(eHighMid) / safeTotal
                trebleRatioSum += Double(eTreble) / safeTotal

                fluxSum += Double(frameFlux)
                rmsSum += Double(frameRMS)
                totalFrames += 1

                offset += hopSize
            }

            if let bpm = estimateTempo(
                onsetFlux: segmentOnsetFlux,
                hopRateHz: sampleRate / Double(hopSize),
                meanMagnitude: magnitudeSum / Double(max(1, segmentOnsetFlux.count))
            )?.bpm {
                tempoEstimates.append(bpm)
            }
        }

        guard totalFrames > 0 else {
            return SonicAnalysisResult(
                vector: SonicFeatureVector(rawValues: []),
                estimatedBPM: 120.0,
                spectralCentroidHz: 0,
                dynamicCrestDb: 0,
                framesAnalyzed: 0
            )
        }

        let invFrames = 1.0 / Double(totalFrames)
        let meanCentroidHz = centroidSum * invFrames
        let meanRolloffHz = rolloffSum * invFrames
        let meanFlatness = flatnessSum * invFrames
        let meanZCR = zcrSum * invFrames
        let meanCrestDb = crestSum * invFrames
        let meanBass = bassRatioSum * invFrames
        let meanLowMid = lowMidRatioSum * invFrames
        let meanHighMid = highMidRatioSum * invFrames
        let meanTreble = trebleRatioSum * invFrames
        let meanFlux = fluxSum * invFrames
        let meanRMS = rmsSum * invFrames

        let estimatedBPM: Double
        if tempoEstimates.isEmpty {
            estimatedBPM = 120.0
        } else {
            let sortedBPM = tempoEstimates.sorted()
            estimatedBPM = sortedBPM[sortedBPM.count / 2]
        }

        // Pack & balance all 24 dimensions to comparable dynamic scales before L2 normalization
        var raw = [Float](repeating: 0, count: SonicFeatureVector.dimension)
        for c in 0..<mfccCount {
            // Scale MFCCs smoothly into roughly [-1, 1] so timbre & spectral/rhythmic features contribute cleanly together
            raw[c] = Float(tanh((mfccSums[c] * invFrames) / 18.0))
        }
        raw[12] = Float(min(1.0, meanCentroidHz / max(1.0, nyquist)))
        raw[13] = Float(min(1.0, meanRolloffHz / max(1.0, nyquist)))
        raw[14] = Float(min(1.0, max(0.0, meanFlatness)))
        raw[15] = Float(min(1.0, max(0.0, meanZCR * 2.0)))
        raw[16] = Float(min(1.0, max(0.0, meanCrestDb / 24.0)))
        raw[17] = Float(min(1.0, max(0.0, meanBass)))
        raw[18] = Float(min(1.0, max(0.0, meanLowMid)))
        raw[19] = Float(min(1.0, max(0.0, meanHighMid)))
        raw[20] = Float(min(1.0, max(0.0, meanTreble)))
        raw[21] = Float(tanh(meanFlux * 0.25))
        let rmsDb = 20.0 * log10(max(1e-5, meanRMS))
        raw[22] = Float(min(1.0, max(0.0, (rmsDb + 60.0) / 60.0)))
        raw[23] = Float(min(1.0, max(0.0, (estimatedBPM - 60.0) / 120.0)))

        let unitVector = SonicFeatureVector(rawValues: raw)
        return SonicAnalysisResult(
            vector: unitVector,
            estimatedBPM: (estimatedBPM * 10.0).rounded() / 10.0,
            measuredBPM: tempoEstimates.isEmpty ? nil : (estimatedBPM * 10.0).rounded() / 10.0,
            spectralCentroidHz: meanCentroidHz.rounded(),
            dynamicCrestDb: (meanCrestDb * 10.0).rounded() / 10.0,
            framesAnalyzed: totalFrames
        )
    }

    // MARK: - Mel Filterbank, Type-II DCT, and Autocorrelation Tempo

    private static func hzToMel(_ hz: Double) -> Double {
        2595.0 * log10(1.0 + hz / 700.0)
    }

    private static func melToHz(_ mel: Double) -> Double {
        700.0 * (pow(10.0, mel / 2595.0) - 1.0)
    }

    private static func buildMelFilterbank(
        melBands: Int,
        halfN: Int,
        sampleRate: Double,
        minHz: Double,
        maxHz: Double
    ) -> [[(bin: Int, weight: Float)]] {
        let lowMel = hzToMel(minHz)
        let highMel = hzToMel(maxHz)
        let pointCount = melBands + 2
        let binHz = sampleRate / Double(halfN * 2)

        var binPoints = [Int](repeating: 0, count: pointCount)
        for i in 0..<pointCount {
            let mel = lowMel + (highMel - lowMel) * Double(i) / Double(pointCount - 1)
            let hz = melToHz(mel)
            binPoints[i] = max(0, min(halfN - 1, Int(floor(hz / binHz))))
        }

        var filters: [[(bin: Int, weight: Float)]] = []
        filters.reserveCapacity(melBands)
        for m in 0..<melBands {
            let left = binPoints[m]
            let center = max(left + 1, binPoints[m + 1])
            let right = max(center + 1, min(halfN - 1, binPoints[m + 2]))
            var entries: [(Int, Float)] = []
            for k in left..<center where k < halfN {
                let w = Float(k - left) / Float(max(1, center - left))
                if w > 0 { entries.append((k, w)) }
            }
            for k in center...right where k < halfN {
                let w = Float(right - k) / Float(max(1, right - center))
                if w > 0 { entries.append((k, w)) }
            }
            if entries.isEmpty && center < halfN {
                entries.append((center, 1.0))
            }
            filters.append(entries)
        }
        return filters
    }

    private static func buildDCTMatrix(melBands: Int, mfccCount: Int) -> [[Float]] {
        let scale = sqrt(2.0 / Double(melBands))
        var matrix: [[Float]] = []
        matrix.reserveCapacity(mfccCount)
        // Compute coefficients c1...c12 (omitting c0 overall energy)
        for c in 1...mfccCount {
            var row = [Float](repeating: 0, count: melBands)
            for m in 0..<melBands {
                let angle = Double.pi * Double(c) * (Double(m) + 0.5) / Double(melBands)
                row[m] = Float(scale * cos(angle))
            }
            matrix.append(row)
        }
        return matrix
    }

    /// Mean over the same bins as the onset flux, so that both can be compared.
    private static func meanMagnitude(_ mag: [Float]) -> Double {
        var sum: Float = 0
        vDSP_sve(mag, 1, &sum, vDSP_Length(mag.count))
        return Double(sum - (mag.first ?? 0)) / Double(max(1, mag.count))
    }

    /// - Parameter meanMagnitude: mean size of the spectrum the flux comes from. A held tone or steady noise changes by
    ///   about 1 % of it, music by 10 % and more. The tiny change of a held tone is regular and would pass for a beat.
    static func estimateTempo(onsetFlux: [Float], hopRateHz: Double, meanMagnitude: Double = 0) -> TempoEstimate? {
        let n = onsetFlux.count
        guard n >= 24, hopRateHz.isFinite, hopRateHz > 0 else { return nil }

        // Mild 3-tap smoothing so sub-hop beat periods (e.g. 21.53 hops for 120 BPM @ 44.1k/1024)
        // produce a clean autocorrelation peak rather than falling between integer lags.
        var smoothed = [Float](repeating: 0, count: n)
        smoothed[0] = onsetFlux[0]
        smoothed[n - 1] = onsetFlux[n - 1]
        for i in 1..<(n - 1) {
            smoothed[i] = 0.25 * onsetFlux[i - 1] + 0.50 * onsetFlux[i] + 0.25 * onsetFlux[i + 1]
        }

        // Remove DC mean from onset envelope
        var mean: Float = 0
        vDSP_meanv(smoothed, 1, &mean, vDSP_Length(n))
        var negMean = -mean
        var centered = [Float](repeating: 0, count: n)
        vDSP_vsadd(smoothed, 1, &negMean, &centered, 1, vDSP_Length(n))

        var energy: Float = 0
        vDSP_svesq(centered, 1, &energy, vDSP_Length(n))
        guard energy.isFinite, energy > 1e-12, sqrt(Double(energy) / Double(n)) > 0.015 * meanMagnitude else { return nil }

        let minLag = max(2, Int(floor(hopRateHz * 60.0 / 180.0))) // 180 BPM
        let maxLag = min(n / 2, Int(ceil(hopRateHz * 60.0 / 60.0))) // 60 BPM
        guard maxLag > minLag else { return nil }

        let evalLo = max(2, minLag - 1)
        let evalHi = min(n - 5, maxLag + 2)
        guard evalHi >= maxLag else { return nil }

        // Locally energy-normalized autocorrelation in [0, 1] avoids lag-length decay bias.
        var normCorr = [Double](repeating: 0, count: evalHi + 1)
        centered.withUnsafeBufferPointer { ptr in
            let base = ptr.baseAddress!
            for lag in evalLo...evalHi {
                let count = n - lag
                guard count > 4 else { continue }
                let len = vDSP_Length(count)
                var dot: Float = 0
                vDSP_dotpr(base, 1, base.advanced(by: lag), 1, &dot, len)
                guard dot > 0 else { continue }
                var energyA: Float = 0
                var energyB: Float = 0
                vDSP_svesq(base, 1, &energyA, len)
                vDSP_svesq(base.advanced(by: lag), 1, &energyB, len)
                let denom = sqrt(Double(energyA) * Double(energyB))
                if denom > 1e-12 {
                    normCorr[lag] = max(0.0, min(1.0, Double(dot) / denom))
                }
            }
        }

        var bestLag = minLag
        var bestScore = -Double.infinity

        for lag in minLag...maxLag {
            let rc = normCorr[lag]
            var base = rc
            // Reinforce true fundamental beat period using its 2x harmonic lag when peak is real.
            let doubleLag = lag * 2
            if rc > 0.15 && doubleLag <= evalHi {
                base += 0.25 * normCorr[doubleLag]
            }
            // Perceptual tempo prior centered around 116 BPM to resolve half/double-time ambiguity.
            let bpm = 60.0 * hopRateHz / Double(lag)
            let prior = exp(-0.5 * pow((log2(bpm / 116.0)) / 0.55, 2.0))
            let score = base * (0.55 + 0.45 * prior)
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }

        guard bestScore > 0, normCorr[bestLag] >= 0.08 else { return nil }

        func refineLag(_ lag: Int) -> Double {
            guard lag > evalLo && lag < evalHi else { return Double(lag) }
            let yL = normCorr[lag - 1]
            let y0 = normCorr[lag]
            let yR = normCorr[lag + 1]
            let denom = yL - 2.0 * y0 + yR
            guard denom < -1e-9 else { return Double(lag) }
            let delta = max(-0.5, min(0.5, 0.5 * (yL - yR) / denom))
            return Double(lag) + delta
        }

        func localPeakLag(near center: Int) -> Int? {
            let lo = max(minLag, center - 1)
            let hi = min(maxLag, center + 1)
            guard lo <= hi else { return nil }
            var peak = lo
            if lo < hi {
                for lag in (lo + 1)...hi where normCorr[lag] > normCorr[peak] {
                    peak = lag
                }
            }
            return peak
        }

        var chosenLag = bestLag
        var chosenCorr = normCorr[chosenLag]
        let initialRefined = refineLag(chosenLag)
        let initialBPM = 60.0 * hopRateHz / max(1.0, initialRefined)

        // Half/double-time octave disambiguation preferring musical center ~80–160 BPM when peaks are close.
        // Fast songs above 160 BPM therefore read as half. Comparing the two peaks cannot fix that: in simulated drum
        // patterns at 162–178 BPM the fast peak has 0.4–0.6 of the slow one's height, and in songs at 80–90 BPM with
        // eighth notes 0.5–1.1. Every limit that got some fast songs right moved more slow ones to double their tempo.
        if initialBPM < 80.0 && initialBPM * 2.0 <= 160.0 {
            let halfCenter = Int((initialRefined * 0.5).rounded())
            if let halfPeak = localPeakLag(near: halfCenter), normCorr[halfPeak] >= chosenCorr * 0.75 {
                chosenLag = halfPeak
                chosenCorr = normCorr[halfPeak]
            }
        } else if initialBPM > 160.0 && initialBPM * 0.5 >= 80.0 {
            let doubleCenter = Int((initialRefined * 2.0).rounded())
            if let doublePeak = localPeakLag(near: doubleCenter), normCorr[doublePeak] >= chosenCorr * 0.80 {
                chosenLag = doublePeak
                chosenCorr = normCorr[doublePeak]
            }
        }

        let refinedLag = refineLag(chosenLag)
        let finalBPM = min(180.0, max(60.0, 60.0 * hopRateHz / max(1.0, refinedLag)))

        // Honest confidence combining normalized peak correlation and peak-to-background distinctiveness.
        var bgSum = 0.0
        var bgCount = 0
        for lag in minLag...maxLag {
            if abs(lag - chosenLag) <= 2 { continue }
            if abs(lag - chosenLag * 2) <= 2 { continue }
            if abs(lag * 2 - chosenLag) <= 2 { continue }
            bgSum += normCorr[lag]
            bgCount += 1
        }
        let bgMean = bgCount > 0 ? (bgSum / Double(bgCount)) : 0.0
        let distinctiveness = chosenCorr > 1e-6 ? max(0.0, (chosenCorr - bgMean) / chosenCorr) : 0.0
        let confidence = max(0.0, min(1.0, chosenCorr * (0.35 + 0.65 * distinctiveness)))

        return TempoEstimate(bpm: finalBPM, confidence: confidence)
    }

    // MARK: - Downmix Helpers

    private static func downmixToMono(_ interleaved: [Float], frameCount: Int, channels: Int) -> [Float] {
        var mono: [Float] = []
        mono.reserveCapacity(frameCount)
        appendDownmix(interleaved, frameCount: frameCount, channels: channels, into: &mono)
        return mono
    }

    private static func appendDownmix(_ interleaved: [Float], frameCount: Int, channels: Int, into output: inout [Float]) {
        if channels == 1 {
            output.append(contentsOf: interleaved.prefix(frameCount))
            return
        }
        let invCh = 1.0 / Float(channels)
        for i in 0..<frameCount {
            let base = i * channels
            var sum: Float = 0
            for c in 0..<channels { sum += interleaved[base + c] }
            output.append(sum * invCh)
        }
    }
}

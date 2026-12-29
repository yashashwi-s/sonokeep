import Foundation
import Accelerate
import SonoKeepCore

// MARK: - Wave L2 On-Device Harmonic Key, Tuning-Cents & Tempo Analyzer

/// Direct DSP output of `HarmonicKeyAnalyzer.analyze(monoSamples:sampleRate:)`.
public struct HarmonicKeyDetectionResult: Sendable, Equatable {
    /// Highest-correlating musical key, or `nil` for near-silent / unpitched audio.
    public let key: HarmonicKey?
    /// Normalized confidence in `0...1` reflecting best correlation and margin over `secondKey`.
    public let confidence: Double
    /// Runner-up key (exposes relative major/minor or fifth ambiguity).
    public let secondKey: HarmonicKey?
    /// Estimated deviation from A4 = 440 Hz in cents, clamped to `[-50, +50]`.
    /// For example, A4 = 432 Hz yields approximately `-31.77` cents.
    public let tuningCents: Double
    /// Estimated tempo in BPM (`60...180`), or `nil` when no rhythmic periodicity is present.
    public let bpm: Double?
    /// Normalized tempo periodicity confidence in `0...1`.
    public let bpmConfidence: Double
    /// Normalized 12-bin pitch-class distribution (`C = 0 ... B = 11`), summing to `1.0` when pitched.
    public let chromaProfile: [Double]

    public init(
        key: HarmonicKey?,
        confidence: Double,
        secondKey: HarmonicKey?,
        tuningCents: Double,
        bpm: Double?,
        bpmConfidence: Double,
        chromaProfile: [Double]
    ) {
        self.key = key
        self.confidence = confidence.isFinite ? min(1.0, max(0.0, confidence)) : 0.0
        self.secondKey = secondKey
        self.tuningCents = tuningCents.isFinite ? min(50.0, max(-50.0, tuningCents)) : 0.0
        self.bpm = bpm.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.bpmConfidence = bpmConfidence.isFinite ? min(1.0, max(0.0, bpmConfidence)) : 0.0
        if chromaProfile.count == 12 {
            self.chromaProfile = chromaProfile.map { $0.isFinite ? max(0.0, $0) : 0.0 }
        } else {
            var padded = [Double](repeating: 0.0, count: 12)
            for i in 0..<min(12, chromaProfile.count) {
                let v = chromaProfile[i]
                padded[i] = v.isFinite ? max(0.0, v) : 0.0
            }
            self.chromaProfile = padded
        }
    }

    public static let silent = HarmonicKeyDetectionResult(
        key: nil,
        confidence: 0.0,
        secondKey: nil,
        tuningCents: 0.0,
        bpm: nil,
        bpmConfidence: 0.0,
        chromaProfile: [Double](repeating: 0.0, count: 12)
    )
}

/// 100% on-device Apple `Accelerate` (`vDSP`) harmonic key, reference-pitch tuning (cents),
/// and tempo analyzer. Streams audio files through `AudioDecoderFactory.open(track:)` with
/// bounded memory on both macOS 14+ and iOS 17+.
public struct HarmonicKeyAnalyzer: Sendable {
    public static let fftSize: Int = 8192
    public static let hopSize: Int = 4096
    /// Linear RMS threshold corresponding to `-65 dBFS` (`10^(-65/20)`).
    public static let silenceThresholdLinear: Float = 5.62341325e-4

    // Canonical Krumhansl–Kessler (1982) major and minor probe-tone key profiles (tonic at index 0).
    private static let majorProfile: [Double] = [
        6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88
    ]
    private static let minorProfile: [Double] = [
        6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17
    ]
    /// Theoretical self-correlation margin of Krumhansl–Kessler profiles against their closest relative key.
    private static let referenceConfidenceMargin: Double = 0.35

    private static let targetSampleRateMaxHz: Double = 26_000.0
    private static let targetSampleRateNominalHz: Double = 22_050.0
    private static let tuningMinHz: Double = 110.0
    private static let tuningMaxHz: Double = 1_760.0
    private static let chromaMinHz: Double = 55.0
    private static let chromaMaxHz: Double = 1_760.0
    private static let windowDurationSeconds: Double = 30.0
    private static let wholeTrackMaxSeconds: Double = 90.0
    private static let streamChunkFrames: Int = 32_768

    public init() {}

    // MARK: - Direct PCM Analysis

    /// Analyzes mono Float32 PCM samples for musical key, tuning offset in cents, and tempo.
    public static func analyze(monoSamples: [Float], sampleRate: Double) -> HarmonicKeyDetectionResult {
        guard !monoSamples.isEmpty, sampleRate.isFinite, sampleRate > 0 else {
            return .silent
        }

        // 1. Reject near-silence (RMS < -65 dBFS) and guard against non-finite samples.
        let cleanSamples: [Float]
        var overallRMS: Float = 0
        monoSamples.withUnsafeBufferPointer { ptr in
            vDSP_rmsqv(ptr.baseAddress!, 1, &overallRMS, vDSP_Length(monoSamples.count))
        }
        if !overallRMS.isFinite {
            let sanitized = monoSamples.map { $0.isFinite ? $0 : 0 }
            sanitized.withUnsafeBufferPointer { ptr in
                vDSP_rmsqv(ptr.baseAddress!, 1, &overallRMS, vDSP_Length(sanitized.count))
            }
            cleanSamples = sanitized
        } else {
            cleanSamples = monoSamples
        }

        guard overallRMS.isFinite, overallRMS >= silenceThresholdLinear else {
            return .silent
        }

        // 2. Anti-aliased decimation to ~22,050 Hz when input sample rate exceeds 26 kHz.
        let decimated: [Float]
        let effectiveSampleRate: Double
        if sampleRate > targetSampleRateMaxHz {
            var decimator = StreamingDecimator(inputSampleRate: sampleRate)
            var out: [Float] = []
            out.reserveCapacity(cleanSamples.count / decimator.factor + 2)
            decimator.process(cleanSamples, into: &out)
            decimator.flush(into: &out)
            decimated = out
            effectiveSampleRate = decimator.outputSampleRate
        } else {
            decimated = cleanSamples
            effectiveSampleRate = sampleRate
        }

        return analyzeDecimatedWindows([decimated], sampleRate: effectiveSampleRate)
    }

    // MARK: - Streaming Track Analysis

    /// Streams a `Track` through `AudioDecoderFactory.open(track:)`, downmixes to mono, decimates
    /// cleanly to ~22,050 Hz, and samples up to three 30-second windows centered around 20%, 50%,
    /// and 80% of track duration (or the whole track if `<= 90s`).
    public func analyze(track: Track) async throws -> TrackHarmonicAnalysis {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .utility) {
            try Self.analyzeTrackSync(track: track)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func analyzeTrackSync(track: Track) throws -> TrackHarmonicAnalysis {
        try Task.checkCancellation()

        let attrs = try? FileManager.default.attributesOfItem(atPath: track.filePath)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? track.fileSize
        let modTime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970
            ?? track.dateModified.timeIntervalSince1970

        let decoder = try AudioDecoderFactory.open(
            track: track,
            preferDoP: false,
            decimationFactor: .factor32
        )
        defer { decoder.close() }

        let fmt = decoder.format
        let rawSampleRate = fmt.sampleRate.isFinite ? fmt.sampleRate : 44_100.0
        let sampleRate = min(11_289_600.0, max(8_000.0, rawSampleRate))
        let channels = max(1, fmt.channels)
        let totalFrames = fmt.totalFrames

        let windowFrames = Int64((windowDurationSeconds * sampleRate).rounded())
        let wholeTrackLimitFrames = Int64((wholeTrackMaxSeconds * sampleRate).rounded())

        let probeDecimator = StreamingDecimator(inputSampleRate: sampleRate)
        let decimatedSampleRate = probeDecimator.outputSampleRate

        var rawBuf = [Float](repeating: 0, count: streamChunkFrames * channels)
        var monoChunk: [Float] = []
        monoChunk.reserveCapacity(streamChunkFrames)

        var windows: [[Float]] = []

        if totalFrames > wholeTrackLimitFrames {
            let centers: [Double] = [0.20, 0.50, 0.80]
            let halfWindow = windowFrames / 2
            windows.reserveCapacity(centers.count)

            for frac in centers {
                try Task.checkCancellation()
                let centerFrame = Int64((Double(totalFrames) * frac).rounded())
                let startFrame = max(0, min(totalFrames - windowFrames, centerFrame - halfWindow))
                try decoder.seek(toFrame: startFrame)

                let decimatedWindow = try readAndDecimateWindow(
                    decoder: decoder,
                    channels: channels,
                    inputSampleRate: sampleRate,
                    maxFramesToRead: windowFrames,
                    rawBuffer: &rawBuf,
                    monoScratch: &monoChunk
                )
                if !decimatedWindow.isEmpty {
                    windows.append(decimatedWindow)
                }
            }
        } else {
            let maxFrames = totalFrames > 0 ? totalFrames : wholeTrackLimitFrames
            let decimatedWhole = try readAndDecimateWindow(
                decoder: decoder,
                channels: channels,
                inputSampleRate: sampleRate,
                maxFramesToRead: maxFrames,
                rawBuffer: &rawBuf,
                monoScratch: &monoChunk
            )
            if !decimatedWhole.isEmpty {
                windows.append(decimatedWhole)
            }
        }

        try Task.checkCancellation()
        let detection = analyzeDecimatedWindows(windows, sampleRate: decimatedSampleRate)

        return TrackHarmonicAnalysis(
            trackID: track.id,
            fileSize: fileSize,
            modificationTime: modTime,
            key: detection.key,
            confidence: detection.confidence,
            secondKey: detection.secondKey,
            tuningCents: detection.tuningCents,
            bpm: detection.bpm,
            bpmConfidence: detection.bpmConfidence,
            analyzerVersion: TrackHarmonicAnalysis.currentAnalyzerVersion,
            analyzedAt: Date()
        )
    }

    private static func readAndDecimateWindow(
        decoder: any PCMStreamDecoder,
        channels: Int,
        inputSampleRate: Double,
        maxFramesToRead: Int64,
        rawBuffer: inout [Float],
        monoScratch: inout [Float]
    ) throws -> [Float] {
        var decimator = StreamingDecimator(inputSampleRate: inputSampleRate)
        let expectedOut = Int(max(0, maxFramesToRead)) / max(1, decimator.factor) + 8
        var output: [Float] = []
        output.reserveCapacity(min(expectedOut, Int(windowDurationSeconds * targetSampleRateMaxHz) + 64))

        var framesReadTotal: Int64 = 0
        while framesReadTotal < maxFramesToRead {
            try Task.checkCancellation()
            let want = Int(min(Int64(streamChunkFrames), maxFramesToRead - framesReadTotal))
            guard want > 0 else { break }

            let read = try rawBuffer.withUnsafeMutableBufferPointer { ptr -> Int in
                try decoder.readFrames(into: ptr.baseAddress!, maxFrames: want)
            }
            guard read > 0 else { break }

            downmixChunk(rawBuffer, frameCount: read, channels: channels, into: &monoScratch)
            decimator.process(monoScratch, into: &output)
            framesReadTotal += Int64(read)
        }
        decimator.flush(into: &output)
        return output
    }

    private static func downmixChunk(
        _ interleaved: [Float],
        frameCount: Int,
        channels: Int,
        into mono: inout [Float]
    ) {
        mono.removeAll(keepingCapacity: true)
        if channels == 1 {
            for i in 0..<frameCount {
                let s = interleaved[i]
                mono.append(s.isFinite ? s : 0)
            }
            return
        }
        let invCh = 1.0 / Float(channels)
        for i in 0..<frameCount {
            let base = i * channels
            var sum: Float = 0
            for c in 0..<channels {
                let s = interleaved[base + c]
                if s.isFinite { sum += s }
            }
            mono.append(sum * invCh)
        }
    }

    // MARK: - Core 2-Pass vDSP Harmonic & Tuning Engine

    private struct ChromaBinWeight {
        let bin: Int
        let pitchClass: Int
        let weight: Double
    }

    private static func analyzeDecimatedWindows(
        _ windows: [[Float]],
        sampleRate: Double
    ) -> HarmonicKeyDetectionResult {
        guard !windows.isEmpty, sampleRate.isFinite, sampleRate > 0 else {
            return .silent
        }

        // Verify overall signal level across all sampled windows (reject < -65 dBFS).
        var totalSq: Double = 0
        var totalSamples: Int = 0
        for w in windows where !w.isEmpty {
            var sq: Float = 0
            w.withUnsafeBufferPointer { ptr in
                vDSP_svesq(ptr.baseAddress!, 1, &sq, vDSP_Length(w.count))
            }
            if sq.isFinite {
                totalSq += Double(sq)
                totalSamples += w.count
            }
        }
        guard totalSamples >= 1024 else { return .silent }
        let overallRMS = sqrt(totalSq / Double(totalSamples))
        guard overallRMS.isFinite, overallRMS >= Double(silenceThresholdLinear) else {
            return .silent
        }

        let n = fftSize
        let halfN = n / 2
        let hop = hopSize
        let log2n = vDSP_Length(13) // 2^13 == 8192
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return .silent
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        let binHz = sampleRate / Double(n)
        var hannWindow = [Float](repeating: 0, count: n)
        vDSP_hann_window(&hannWindow, vDSP_Length(n), Int32(vDSP_HANN_NORM))

        var frameBuf = [Float](repeating: 0, count: n)
        var windowed = [Float](repeating: 0, count: n)
        var realBuf = [Float](repeating: 0, count: halfN)
        var imagBuf = [Float](repeating: 0, count: halfN)
        var magSq = [Float](repeating: 0, count: halfN)
        var mag = [Float](repeating: 0, count: halfN)

        let tuningLowBin = max(2, Int(ceil(tuningMinHz / binHz)))
        let tuningHighBin = min(halfN - 2, Int(floor(tuningMaxHz / binHz)))
        let canEstimateTuning = tuningHighBin >= tuningLowBin
        let sqrtStart = canEstimateTuning ? max(0, tuningLowBin - 1) : 0
        let sqrtEnd = canEstimateTuning ? min(halfN - 1, tuningHighBin + 1) : -1
        let sqrtCount = canEstimateTuning ? Int32(sqrtEnd - sqrtStart + 1) : Int32(0)

        let chromaLowBin = max(1, Int(floor(chromaMinHz / binHz)))
        let chromaHighBin = min(halfN - 1, Int(ceil(chromaMaxHz / binHz)))
        let chromaBinCount = chromaHighBin >= chromaLowBin ? (chromaHighBin - chromaLowBin + 1) : 0

        func computeFrameSpectrum(from source: [Float], offset: Int, validCount: Int) {
            if validCount == n {
                source.withUnsafeBufferPointer { ptr in
                    vDSP_vmul(ptr.baseAddress!.advanced(by: offset), 1, hannWindow, 1, &windowed, 1, vDSP_Length(n))
                }
            } else {
                for i in 0..<validCount {
                    frameBuf[i] = source[offset + i]
                }
                for i in validCount..<n {
                    frameBuf[i] = 0
                }
                vDSP_vmul(frameBuf, 1, hannWindow, 1, &windowed, 1, vDSP_Length(n))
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
            if canEstimateTuning {
                var countInt = sqrtCount
                mag.withUnsafeMutableBufferPointer { mPtr in
                    magSq.withUnsafeBufferPointer { sPtr in
                        vvsqrtf(
                            mPtr.baseAddress!.advanced(by: sqrtStart),
                            sPtr.baseAddress!.advanced(by: sqrtStart),
                            &countInt
                        )
                    }
                }
            }
        }

        // MARK: Pass 1 — Single-Pass FFT + Tuning Estimation (110...1760 Hz) + Per-Segment Chroma Spectrum Cache
        struct CachedSegment {
            var magSqFlat: [Float] // frameIndex * chromaBinCount + (bin - chromaLowBin)
            var frameWeights: [Double]
        }

        var cachedSegments: [CachedSegment] = []
        cachedSegments.reserveCapacity(windows.count)

        var tuningCosSum = 0.0
        var tuningSinSum = 0.0

        for segment in windows where segment.count >= 1024 {
            let frameOffsets: [(offset: Int, count: Int)]
            if segment.count >= n {
                var list: [(Int, Int)] = []
                list.reserveCapacity((segment.count - n) / hop + 1)
                var off = 0
                while off + n <= segment.count {
                    list.append((off, n))
                    off += hop
                }
                frameOffsets = list
            } else {
                frameOffsets = [(0, segment.count)]
            }

            var cached = CachedSegment(magSqFlat: [], frameWeights: [])
            cached.frameWeights.reserveCapacity(frameOffsets.count)
            if chromaBinCount > 0 {
                cached.magSqFlat.reserveCapacity(frameOffsets.count * chromaBinCount)
            }

            for (off, validCount) in frameOffsets {
                var frameRMS: Float = 0
                segment.withUnsafeBufferPointer { ptr in
                    vDSP_rmsqv(ptr.baseAddress!.advanced(by: off), 1, &frameRMS, vDSP_Length(validCount))
                }
                guard frameRMS.isFinite, frameRMS >= silenceThresholdLinear else { continue }

                computeFrameSpectrum(from: segment, offset: off, validCount: validCount)

                if chromaBinCount > 0 {
                    cached.magSqFlat.append(contentsOf: magSq[chromaLowBin...chromaHighBin])
                }
                cached.frameWeights.append(Double(frameRMS))

                if canEstimateTuning {
                    var frameMaxMag: Float = 0
                    for k in tuningLowBin...tuningHighBin {
                        if mag[k] > frameMaxMag { frameMaxMag = mag[k] }
                    }
                    // Threshold at -26 dB below frame max eliminates Hann sidelobes (-31.5 dB).
                    let peakFloor = max(Float(1e-6), frameMaxMag * 0.05)

                    for k in tuningLowBin...tuningHighBin {
                        let m0 = mag[k]
                        guard m0 >= peakFloor, m0 > mag[k - 1], m0 >= mag[k + 1] else { continue }

                        let yL = log(max(1e-12, Double(mag[k - 1])))
                        let y0 = log(max(1e-12, Double(m0)))
                        let yR = log(max(1e-12, Double(mag[k + 1])))
                        let denom = yL - 2.0 * y0 + yR
                        let delta: Double
                        if denom < -1e-12 {
                            delta = max(-0.5, min(0.5, 0.5 * (yL - yR) / denom))
                        } else {
                            delta = 0.0
                        }

                        let peakHz = (Double(k) + delta) * binHz
                        guard peakHz >= tuningMinHz && peakHz <= tuningMaxHz else { continue }

                        let semitonesFromA4 = 12.0 * log2(peakHz / 440.0)
                        let cents = (semitonesFromA4 - semitonesFromA4.rounded()) * 100.0
                        let angle = cents * (2.0 * Double.pi / 100.0)
                        let weight = Double(magSq[k])

                        tuningCosSum += weight * cos(angle)
                        tuningSinSum += weight * sin(angle)
                    }
                }
            }

            if !cached.frameWeights.isEmpty {
                cachedSegments.append(cached)
            }
        }

        let tuningCents: Double
        if hypot(tuningCosSum, tuningSinSum) > 1e-12 {
            let angle = atan2(tuningSinSum, tuningCosSum)
            let rawCents = angle * (100.0 / (2.0 * Double.pi))
            tuningCents = max(-50.0, min(50.0, rawCents))
        } else {
            tuningCents = 0.0
        }

        // MARK: Pass 2 — Tuning-Compensated 12-Bin Chromagram (55...1760 Hz) + 5-Frame Median Filter
        let referenceA4Hz = 440.0 * pow(2.0, tuningCents / 1200.0)

        var binWeights: [ChromaBinWeight] = []
        if chromaHighBin >= chromaLowBin {
            binWeights.reserveCapacity(chromaBinCount)
            for k in chromaLowBin...chromaHighBin {
                let freqHz = Double(k) * binHz
                guard freqHz >= chromaMinHz && freqHz <= chromaMaxHz else { continue }
                let midi = 69.0 + 12.0 * log2(freqHz / referenceA4Hz)
                let nearest = Int(midi.rounded())
                let semitoneDiff = midi - Double(nearest)
                let weight = exp(-0.5 * pow(semitoneDiff / 0.35, 2.0))
                let pitchClass = ((nearest % 12) + 12) % 12
                binWeights.append(ChromaBinWeight(bin: k - chromaLowBin, pitchClass: pitchClass, weight: weight))
            }
        }

        var weightedChromaSum = [Double](repeating: 0.0, count: 12)
        var totalEnergyWeight = 0.0

        for cached in cachedSegments {
            let activeCount = cached.frameWeights.count
            guard activeCount > 0 else { continue }

            var rawFrames: [[Double]] = []
            rawFrames.reserveCapacity(activeCount)

            for t in 0..<activeCount {
                let base = t * chromaBinCount
                var binPower = [Double](repeating: 0.0, count: 12)
                for entry in binWeights {
                    binPower[entry.pitchClass] += Double(cached.magSqFlat[base + entry.bin]) * entry.weight
                }
                var chromaFrame = [Double](repeating: 0.0, count: 12)
                for pc in 0..<12 {
                    chromaFrame[pc] = sqrt(binPower[pc])
                }
                rawFrames.append(chromaFrame)
            }

            // 5-frame temporal median filter per pitch class within each contiguous window.
            var scratch = [Double]()
            scratch.reserveCapacity(5)
            for t in 0..<activeCount {
                let lo = max(0, t - 2)
                let hi = min(activeCount - 1, t + 2)
                let w = cached.frameWeights[t]
                totalEnergyWeight += w

                for pc in 0..<12 {
                    scratch.removeAll(keepingCapacity: true)
                    for j in lo...hi {
                        scratch.append(rawFrames[j][pc])
                    }
                    scratch.sort()
                    let medianValue = scratch[scratch.count / 2]
                    weightedChromaSum[pc] += medianValue * w
                }
            }
        }

        guard totalEnergyWeight > 0 else {
            return .silent
        }

        var meanChroma = [Double](repeating: 0.0, count: 12)
        var chromaSum = 0.0
        for pc in 0..<12 {
            let v = weightedChromaSum[pc] / totalEnergyWeight
            meanChroma[pc] = v
            chromaSum += v
        }

        guard chromaSum > 1e-12 else {
            return .silent
        }

        let normalizedChroma = meanChroma.map { $0 / chromaSum }

        // MARK: Pass 3 — Pearson Correlation Against All 24 Rotated Krumhansl–Kessler Profiles
        let tempo = aggregateTempo(windows: windows, sampleRate: sampleRate)

        let chromaMean = normalizedChroma.reduce(0.0, +) / 12.0
        var chromaVar = 0.0
        for v in normalizedChroma {
            let d = v - chromaMean
            chromaVar += d * d
        }
        guard chromaVar > 1e-14 else {
            return HarmonicKeyDetectionResult(
                key: nil,
                confidence: 0.0,
                secondKey: nil,
                tuningCents: tuningCents,
                bpm: tempo?.bpm,
                bpmConfidence: tempo?.confidence ?? 0.0,
                chromaProfile: normalizedChroma
            )
        }

        struct KeyScore {
            let key: HarmonicKey
            let correlation: Double
        }

        var scores: [KeyScore] = []
        scores.reserveCapacity(24)
        for tonic in 0..<12 {
            let majorCorr = pearsonCorrelation(chroma: normalizedChroma, rotatedBy: tonic, profile: majorProfile)
            scores.append(KeyScore(key: HarmonicKey.from(pitchClass: tonic, isMajor: true), correlation: majorCorr))
            let minorCorr = pearsonCorrelation(chroma: normalizedChroma, rotatedBy: tonic, profile: minorProfile)
            scores.append(KeyScore(key: HarmonicKey.from(pitchClass: tonic, isMajor: false), correlation: minorCorr))
        }

        scores.sort { lhs, rhs in
            if lhs.correlation != rhs.correlation {
                return lhs.correlation > rhs.correlation
            }
            return lhs.key.keyIndex < rhs.key.keyIndex
        }

        let best = scores[0]
        let second = scores[1]
        let margin = max(0.0, best.correlation - second.correlation)
        let normalizedMargin = min(1.0, margin / referenceConfidenceMargin)
        let confidence = max(0.0, min(1.0, max(0.0, best.correlation) * normalizedMargin))

        return HarmonicKeyDetectionResult(
            key: best.key,
            confidence: confidence,
            secondKey: second.key,
            tuningCents: tuningCents,
            bpm: tempo?.bpm,
            bpmConfidence: tempo?.confidence ?? 0.0,
            chromaProfile: normalizedChroma
        )
    }

    private static func pearsonCorrelation(
        chroma: [Double],
        rotatedBy tonic: Int,
        profile: [Double]
    ) -> Double {
        var meanX = 0.0
        var meanY = 0.0
        for i in 0..<12 {
            meanX += chroma[(tonic + i) % 12]
            meanY += profile[i]
        }
        meanX /= 12.0
        meanY /= 12.0

        var num = 0.0
        var sumSqX = 0.0
        var sumSqY = 0.0
        for i in 0..<12 {
            let dx = chroma[(tonic + i) % 12] - meanX
            let dy = profile[i] - meanY
            num += dx * dy
            sumSqX += dx * dx
            sumSqY += dy * dy
        }
        let denom = sqrt(sumSqX * sumSqY)
        return denom > 1e-12 ? (num / denom) : 0.0
    }

    private static func aggregateTempo(windows: [[Float]], sampleRate: Double) -> TempoEstimate? {
        if windows.count == 1 {
            return SonicAnalysisEngine.estimateTempo(monoSamples: windows[0], sampleRate: sampleRate)
        }
        let estimates = windows.compactMap {
            SonicAnalysisEngine.estimateTempo(monoSamples: $0, sampleRate: sampleRate)
        }
        guard !estimates.isEmpty else { return nil }
        if estimates.count == 1 { return estimates[0] }

        let sorted = estimates.sorted { $0.bpm < $1.bpm }
        if sorted.count == 2 {
            let a = sorted[0]
            let b = sorted[1]
            let relDiff = abs(b.bpm - a.bpm) / max(1.0, a.bpm)
            if relDiff <= 0.04 {
                let totalW = max(1e-6, a.confidence + b.confidence)
                let bpm = (a.bpm * a.confidence + b.bpm * b.confidence) / totalW
                return TempoEstimate(bpm: bpm, confidence: 0.5 * (a.confidence + b.confidence))
            }
            return a.confidence >= b.confidence ? a : b
        }

        let median = sorted[sorted.count / 2]
        let matching = sorted.filter { abs($0.bpm - median.bpm) / max(1.0, median.bpm) <= 0.04 }
        let avgConf = matching.map(\.confidence).reduce(0.0, +) / Double(max(1, matching.count))
        let agreement = Double(matching.count) / Double(sorted.count)
        return TempoEstimate(bpm: median.bpm, confidence: min(1.0, max(0.0, avgConf * (0.5 + 0.5 * agreement))))
    }

    // MARK: - Anti-Aliased Windowed-Sinc Streaming Decimator (vDSP_desamp)

    struct StreamingDecimator {
        let factor: Int
        let outputSampleRate: Double
        private let kernel: [Float]
        private let halfP: Int
        private var buffer: [Float]
        private var scratchOut: [Float] = []

        init(inputSampleRate: Double) {
            let safeRate = inputSampleRate.isFinite ? max(1.0, inputSampleRate) : HarmonicKeyAnalyzer.targetSampleRateNominalHz
            if safeRate > HarmonicKeyAnalyzer.targetSampleRateMaxHz {
                let f = max(2, Int(clamped: floor(safeRate / HarmonicKeyAnalyzer.targetSampleRateNominalHz)))
                self.factor = f
                self.outputSampleRate = safeRate / Double(f)
                let kern = Self.makeLowpassKernel(factor: f)
                self.kernel = kern
                self.halfP = kern.count / 2
                self.buffer = [Float](repeating: 0, count: kern.count / 2)
            } else {
                self.factor = 1
                self.outputSampleRate = safeRate
                self.kernel = []
                self.halfP = 0
                self.buffer = []
            }
        }

        mutating func process(_ chunk: [Float], into output: inout [Float]) {
            guard !chunk.isEmpty else { return }
            if factor == 1 {
                output.append(contentsOf: chunk)
                return
            }
            buffer.append(contentsOf: chunk)
            emitAvailable(into: &output)
        }

        mutating func flush(into output: inout [Float]) {
            guard factor > 1 else { return }
            buffer.append(contentsOf: repeatElement(Float(0), count: halfP))
            emitAvailable(into: &output)
            buffer.removeAll(keepingCapacity: false)
        }

        private mutating func emitAvailable(into output: inout [Float]) {
            let p = kernel.count
            guard p > 0, factor > 0, buffer.count >= max(p, factor) else { return }
            let availableByWindow = (buffer.count - p) / factor + 1
            let availableByStep = buffer.count / factor
            let available = min(availableByWindow, availableByStep)
            guard available > 0 else { return }

            if scratchOut.count < available {
                scratchOut = [Float](repeating: 0, count: available)
            }

            buffer.withUnsafeBufferPointer { inPtr in
                kernel.withUnsafeBufferPointer { fPtr in
                    scratchOut.withUnsafeMutableBufferPointer { outPtr in
                        vDSP_desamp(
                            inPtr.baseAddress!,
                            vDSP_Stride(factor),
                            fPtr.baseAddress!,
                            outPtr.baseAddress!,
                            vDSP_Length(available),
                            vDSP_Length(p)
                        )
                    }
                }
            }

            output.append(contentsOf: scratchOut.prefix(available))
            buffer.removeFirst(min(buffer.count, available * factor))
        }

        private static func makeLowpassKernel(factor: Int) -> [Float] {
            var p = factor >= 16 ? 255 : min(255, max(31, factor * 16 + 1))
            if p % 2 == 0 { p += 1 }
            let mid = p / 2
            let fc = 0.42 / Double(factor)

            var raw = [Double](repeating: 0, count: p)
            var sum = 0.0
            for i in 0..<p {
                let n = Double(i - mid)
                let sinc = (i == mid) ? (2.0 * fc) : (sin(2.0 * Double.pi * fc * n) / (Double.pi * n))
                let denom = Double(p - 1)
                let w = 0.42
                    - 0.50 * cos(2.0 * Double.pi * Double(i) / denom)
                    + 0.08 * cos(4.0 * Double.pi * Double(i) / denom)
                let val = sinc * w
                raw[i] = val
                sum += val
            }

            let invSum = sum != 0 ? (1.0 / sum) : 1.0
            return raw.map { Float($0 * invSum) }
        }
    }
}

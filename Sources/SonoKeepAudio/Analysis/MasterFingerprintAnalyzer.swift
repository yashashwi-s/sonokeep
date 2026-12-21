import Accelerate
import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// Streaming offline analyzer producing one canonical `MasterFingerprint` ("one loudness truth")
/// for any format supported by `AudioDecoderFactory`, with constant memory and no duration cap.
public struct MasterFingerprintAnalyzer: Sendable {

    /// Chunk size in frames for streaming decode passes (65,536 frames ≈ 1.48 s at 44.1 kHz).
    public static let streamingChunkFrames: Int = 65_536

    /// -0.01 dBFS linear amplitude threshold for clipped-run detection (`10^(-0.01 / 20)`).
    internal static let clippedRunThresholdLinear: Double = 0.9988493699365052
    /// Minimum consecutive samples at or above `-0.01 dBFS` to count as a clipped run.
    internal static let clippedRunMinimumLength: Int = 3
    /// Full-scale threshold retained for `MasteringDynamicsReport.clippedSampleCount` parity.
    private static let legacyClippedSampleThresholdLinear: Double = 0.9999
    /// -24.0 dBFS linear floor for amplitude histogram inclusion (`10^(-24 / 20)`).
    private static let histogramFloorLinear: Double = 0.06309573444801933
    /// -120.0 dBFS linear floor (`10^(-120 / 20)`).
    private static let levelFloorLinear: Double = 1e-6

    private static let fftSize: Int = 8_192
    private static let fftHalf: Int = 4_096
    private static let fftHop: Int = 4_096
    private static let fftLog2n: vDSP_Length = 13

    /// Internal extended result carrying per-channel DC offsets and frame-level clipped sample count
    /// so `MasteringDynamicsAnalyzer` can act as a thin zero-duplication adapter over `MasterFingerprintAnalyzer`.
    internal struct DetailedResult: Sendable {
        let fingerprint: MasterFingerprint
        let dcOffsetLeft: Double
        let dcOffsetRight: Double
        let clippedSampleCount: Int
    }

    public init() {}

    /// Analyzes `track` (honoring CUE bounds), using `cache` when provided.
    public func analyze(
        track: Track,
        cache: MasterFingerprintCache? = nil
    ) async throws -> MasterFingerprint {
        let key = MasterFingerprintCache.CacheKey.forTrack(track)
        if let cached = cache?.load(for: key) {
            return cached
        }

        let work = Task.detached(priority: .utility) {
            try Self.analyzeDetailedSync(track: track).fingerprint
        }
        let fingerprint = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
        try Task.checkCancellation()
        cache?.store(fingerprint, for: key)
        return fingerprint
    }

    /// Analyzes an audio file at `url` with optional CUE/trim windowing.
    public func analyze(
        url: URL,
        format: AudioFormat? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil
    ) async throws -> MasterFingerprint {
        let work = Task.detached(priority: .utility) {
            try Self.analyzeDetailedSync(
                url: url,
                format: format,
                startSeconds: startSeconds,
                endSeconds: endSeconds
            ).fingerprint
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Streams arbitrary interleaved Float32 PCM chunks through the exact offline analyzer in constant memory.
    public static func analyzeStreaming(
        sampleRate: Double,
        channels: Int,
        feed: (_ consumeInterleaved: (UnsafeBufferPointer<Float>, Int) -> Void) throws -> Void
    ) rethrows -> MasterFingerprint {
        try analyzeDetailedStreaming(sampleRate: sampleRate, channels: channels, feed: feed).fingerprint
    }

    /// Convenience deterministic analysis over an in-memory interleaved Float32 buffer.
    public static func analyzePCM(
        interleaved: [Float],
        sampleRate: Double,
        channels: Int
    ) -> MasterFingerprint {
        let ch = max(1, channels)
        let totalFrames = interleaved.count / ch
        return analyzeStreaming(sampleRate: sampleRate, channels: ch) { consume in
            guard totalFrames > 0 else { return }
            interleaved.withUnsafeBufferPointer { fullBuf in
                guard let base = fullBuf.baseAddress else { return }
                var offset = 0
                while offset < totalFrames {
                    let count = min(streamingChunkFrames, totalFrames - offset)
                    let slice = UnsafeBufferPointer(start: base.advanced(by: offset * ch), count: count * ch)
                    consume(slice, count)
                    offset += count
                }
            }
        }
    }

    // MARK: - Internal Synchronous & Detailed Entry Points

    internal static func analyzeDetailedSync(track: Track) throws -> DetailedResult {
        let decoder = try AudioDecoderFactory.open(
            track: track,
            preferDoP: false,
            decimationFactor: .factor16
        )
        defer { decoder.close() }
        return try analyzeDecoder(decoder)
    }

    internal static func analyzeDetailedSync(
        url: URL,
        format: AudioFormat? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil
    ) throws -> DetailedResult {
        let decoder = try AudioDecoderFactory.open(
            url: url,
            format: format,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            preferDoP: false,
            decimationFactor: .factor16
        )
        defer { decoder.close() }
        return try analyzeDecoder(decoder)
    }

    private static func analyzeDecoder(_ decoder: any PCMStreamDecoder) throws -> DetailedResult {
        let fmt = decoder.format
        let sampleRate = fmt.sampleRate > 0 ? fmt.sampleRate : 44_100.0
        let channels = max(1, fmt.channels)
        var chunkBuffer = [Float](repeating: 0, count: streamingChunkFrames * channels)

        return try analyzeDetailedStreaming(sampleRate: sampleRate, channels: channels) { consume in
            while true {
                try Task.checkCancellation()
                let framesRead = try chunkBuffer.withUnsafeMutableBufferPointer { buf -> Int in
                    try decoder.readFrames(into: buf.baseAddress!, maxFrames: streamingChunkFrames)
                }
                guard framesRead > 0 else { break }
                chunkBuffer.withUnsafeBufferPointer { buf in
                    let valid = UnsafeBufferPointer(start: buf.baseAddress, count: framesRead * channels)
                    consume(valid, framesRead)
                }
            }
        }
    }

    internal static func analyzeDetailedStreaming(
        sampleRate: Double,
        channels: Int,
        feed: (_ consumeInterleaved: (UnsafeBufferPointer<Float>, Int) -> Void) throws -> Void
    ) rethrows -> DetailedResult {
        let state = StreamingState(sampleRate: sampleRate, channels: channels)
        try feed { buffer, frameCount in
            state.consumeInterleaved(buffer, frameCount: frameCount)
        }
        return state.finalize()
    }

    // MARK: - Constant-Memory Streaming DSP State

    private final class StreamingState {
        let sampleRate: Double
        let channels: Int

        // Offline reference loudness & true-peak detector (exact BS.1770-4 / Tech 3342 / 4x Kaiser-sinc TP)
        private var loudnessDetector: BroadcastLoudnessDetector
        private let timelineHopFrames: Int
        private var framesUntilNextTimeline: Int
        private var shortTermLUFSTimeline: [Float] = []

        // Streaming TT DR14 accumulator
        private var drAccumulator: DynamicRangeScanner.StreamingAccumulator

        // Overall waveform statistics
        private var totalFrames: Int64 = 0
        private var samplePeak: Double = 0.0
        private var overallSumSq: Double = 0.0
        private var channelSum: [Double]
        private var consecutiveClipped: [Int]
        private var clippedRunCount: Int = 0
        private var legacyClippedFrameCount: Int = 0

        // Stereo correlation & M/S ratio accumulators
        private var sumSqL: Double = 0.0
        private var sumSqR: Double = 0.0
        private var sumLR: Double = 0.0
        private var sumSqMid: Double = 0.0
        private var sumSqSide: Double = 0.0

        // 240-bin sample amplitude histogram (-24.0 ... 0.0 dBFS, 0.1 dB width)
        private var histCounts: [Int64] = Array(repeating: 0, count: MasterFingerprint.histogramBinCount)

        // 100 Hz RMS-onset alignment envelope (exact fractional boundary tracking)
        private let envHopExact: Double
        private var envHopIndex: Int64 = 0
        private var nextEnvBoundary: Int64
        private var envSumSq: Double = 0.0
        private var envSampleCount: Int = 0
        private var prevEnvRMS: Double = 0.0
        private var alignmentEnvelope100Hz: [Float] = []

        // 8192-point Hann-windowed 50%-overlap LTAS FFT on mid channel
        private let fftSetup: FFTSetup?
        private let hannWindow: [Float]
        private let windowPowerSum: Double
        private var fftRing: [Float]
        private var fftFillCount: Int = 0
        private var windowedBuf: [Float]
        private var realBuf: [Float]
        private var imagBuf: [Float]
        private var magSqBuf: [Float]
        private var binMagSqAccum: [Double]
        private var nyquistMagSqAccum: Double = 0.0
        private var fftFrameCount: Int = 0

        init(sampleRate: Double, channels: Int) {
            let safeRate = (sampleRate.isFinite && sampleRate >= 8_000.0 && sampleRate <= 1_536_000.0)
                ? sampleRate
                : (sampleRate.isFinite && sampleRate > 0 ? max(8_000.0, min(1_536_000.0, sampleRate)) : 48_000.0)
            let chCount = max(1, channels)

            self.sampleRate = safeRate
            self.channels = chCount
            self.loudnessDetector = BroadcastLoudnessDetector(sampleRate: safeRate)
            let step100ms = max(1, Int((safeRate * 0.1).rounded()))
            self.timelineHopFrames = step100ms * 10
            self.framesUntilNextTimeline = step100ms * 10
            self.drAccumulator = DynamicRangeScanner.StreamingAccumulator(sampleRate: safeRate, channels: chCount)

            self.channelSum = Array(repeating: 0.0, count: chCount)
            self.consecutiveClipped = Array(repeating: 0, count: chCount)

            self.envHopExact = safeRate / MasterFingerprint.alignmentEnvelopeRateHz
            self.nextEnvBoundary = max(1, Int64(self.envHopExact.rounded()))

            let n = MasterFingerprintAnalyzer.fftSize
            let half = MasterFingerprintAnalyzer.fftHalf
            self.fftSetup = vDSP_create_fftsetup(MasterFingerprintAnalyzer.fftLog2n, FFTRadix(kFFTRadix2))
            var win = [Float](repeating: 0, count: n)
            var powerSum = 0.0
            let twoPiOverN = 2.0 * Double.pi / Double(n)
            for i in 0..<n {
                let w = 0.5 * (1.0 - cos(twoPiOverN * Double(i)))
                win[i] = Float(w)
                powerSum += w * w
            }
            self.hannWindow = win
            self.windowPowerSum = powerSum
            self.fftRing = [Float](repeating: 0, count: n)
            self.windowedBuf = [Float](repeating: 0, count: n)
            self.realBuf = [Float](repeating: 0, count: half)
            self.imagBuf = [Float](repeating: 0, count: half)
            self.magSqBuf = [Float](repeating: 0, count: half)
            self.binMagSqAccum = [Double](repeating: 0.0, count: half)
        }

        deinit {
            if let setup = fftSetup {
                vDSP_destroy_fftsetup(setup)
            }
        }

        func consumeInterleaved(_ samples: UnsafeBufferPointer<Float>, frameCount: Int) {
            guard frameCount > 0, let base = samples.baseAddress else { return }
            let chCount = channels
            let safeFrames = min(frameCount, samples.count / chCount)
            guard safeFrames > 0 else { return }

            // 1. Feed streaming TT DR14 accumulator
            drAccumulator.consumeInterleaved(samples, frameCount: safeFrames)

            // 2. Feed offline BroadcastLoudnessDetector aligned to exact 1 Hz timeline boundaries
            var loudOffset = 0
            while loudOffset < safeFrames {
                let slice = min(safeFrames - loudOffset, framesUntilNextTimeline)
                let sliceStart = loudOffset
                if chCount == 1 {
                    loudnessDetector.process(frameCount: slice, sampleRate: sampleRate) { i in
                        (base[sliceStart + i], 0.0)
                    }
                } else {
                    loudnessDetector.process(frameCount: slice, sampleRate: sampleRate) { i in
                        let idx = (sliceStart + i) * chCount
                        return (base[idx], base[idx + 1])
                    }
                }
                loudOffset += slice
                framesUntilNextTimeline -= slice
                if framesUntilNextTimeline == 0 {
                    shortTermLUFSTimeline.append(loudnessDetector.shortTermLUFS)
                    framesUntilNextTimeline = timelineHopFrames
                }
            }

            // 3. Single pass over chunk for peak, RMS, DC, clipping, stereo metrics, histogram,
            //    100 Hz alignment envelope, and mid-channel LTAS FFT frames.
            let clipThresh = MasterFingerprintAnalyzer.clippedRunThresholdLinear
            let clipMinLen = MasterFingerprintAnalyzer.clippedRunMinimumLength
            let legacyClipThresh = MasterFingerprintAnalyzer.legacyClippedSampleThresholdLinear
            let histFloor = MasterFingerprintAnalyzer.histogramFloorLinear
            let histFloorDB = MasterFingerprint.histogramFloorDBFS
            let histInvWidth = 1.0 / MasterFingerprint.histogramBinWidthDB
            let histMaxBin = MasterFingerprint.histogramBinCount - 1
            let fftN = MasterFingerprintAnalyzer.fftSize
            let fftHop = MasterFingerprintAnalyzer.fftHop

            for f in 0..<safeFrames {
                let frameBase = f * chCount
                let mid: Double

                if chCount == 1 {
                    let raw = base[frameBase]
                    let x = raw.isFinite ? Double(raw) : 0.0
                    let ax = abs(x)
                    if ax > samplePeak { samplePeak = ax }
                    overallSumSq += x * x
                    channelSum[0] += x

                    if ax >= legacyClipThresh {
                        legacyClippedFrameCount += 1
                    }
                    if ax >= clipThresh {
                        consecutiveClipped[0] += 1
                        if consecutiveClipped[0] == clipMinLen {
                            clippedRunCount += 1
                        }
                    } else {
                        consecutiveClipped[0] = 0
                    }

                    if ax >= histFloor {
                        let db = 20.0 * log10(ax)
                        let bin = min(histMaxBin, max(0, Int((db - histFloorDB) * histInvWidth + 1e-9)))
                        histCounts[bin] += 1
                    }

                    mid = x
                } else {
                    let rawL = base[frameBase]
                    let rawR = base[frameBase + 1]
                    let l = rawL.isFinite ? Double(rawL) : 0.0
                    let r = rawR.isFinite ? Double(rawR) : 0.0
                    let al = abs(l)
                    let ar = abs(r)

                    if al >= legacyClipThresh || ar >= legacyClipThresh {
                        legacyClippedFrameCount += 1
                    }

                    sumSqL += l * l
                    sumSqR += r * r
                    sumLR += l * r

                    let m = 0.5 * (l + r)
                    let s = 0.5 * (l - r)
                    sumSqMid += m * m
                    sumSqSide += s * s
                    mid = m

                    if chCount == 2 {
                        if al > samplePeak { samplePeak = al }
                        if ar > samplePeak { samplePeak = ar }
                        overallSumSq += l * l + r * r
                        channelSum[0] += l
                        channelSum[1] += r

                        if al >= clipThresh {
                            consecutiveClipped[0] += 1
                            if consecutiveClipped[0] == clipMinLen { clippedRunCount += 1 }
                        } else {
                            consecutiveClipped[0] = 0
                        }
                        if ar >= clipThresh {
                            consecutiveClipped[1] += 1
                            if consecutiveClipped[1] == clipMinLen { clippedRunCount += 1 }
                        } else {
                            consecutiveClipped[1] = 0
                        }

                        if al >= histFloor {
                            let db = 20.0 * log10(al)
                            let bin = min(histMaxBin, max(0, Int((db - histFloorDB) * histInvWidth + 1e-9)))
                            histCounts[bin] += 1
                        }
                        if ar >= histFloor {
                            let db = 20.0 * log10(ar)
                            let bin = min(histMaxBin, max(0, Int((db - histFloorDB) * histInvWidth + 1e-9)))
                            histCounts[bin] += 1
                        }
                    } else {
                        for c in 0..<chCount {
                            let raw = base[frameBase + c]
                            let x = raw.isFinite ? Double(raw) : 0.0
                            let ax = abs(x)
                            if ax > samplePeak { samplePeak = ax }
                            overallSumSq += x * x
                            channelSum[c] += x

                            if ax >= clipThresh {
                                consecutiveClipped[c] += 1
                                if consecutiveClipped[c] == clipMinLen { clippedRunCount += 1 }
                            } else {
                                consecutiveClipped[c] = 0
                            }

                            if ax >= histFloor {
                                let db = 20.0 * log10(ax)
                                let bin = min(histMaxBin, max(0, Int((db - histFloorDB) * histInvWidth + 1e-9)))
                                histCounts[bin] += 1
                            }
                        }
                    }
                }

                totalFrames += 1

                // 100 Hz RMS-onset alignment envelope
                envSumSq += mid * mid
                envSampleCount += 1
                if totalFrames >= nextEnvBoundary {
                    let rms = envSampleCount > 0 ? sqrt(envSumSq / Double(envSampleCount)) : 0.0
                    let onset = max(0.0, rms - prevEnvRMS)
                    alignmentEnvelope100Hz.append(Float(rms + onset))
                    prevEnvRMS = rms
                    envSumSq = 0.0
                    envSampleCount = 0
                    envHopIndex += 1
                    nextEnvBoundary = max(totalFrames + 1, Int64((Double(envHopIndex + 1) * envHopExact).rounded()))
                }

                // Mid-channel 8192-point 50%-overlap LTAS buffer
                fftRing[fftFillCount] = Float(mid)
                fftFillCount += 1
                if fftFillCount == fftN {
                    accumulateCurrentFFTFrame(windowPower: windowPowerSum, useStandardHann: true, validSamples: fftN)
                    // Shift second half (4096..8192) to front (0..4096) for 50% overlap
                    fftRing.withUnsafeMutableBufferPointer { buf in
                        guard let ptr = buf.baseAddress else { return }
                        memmove(ptr, ptr.advanced(by: fftHop), fftHop * MemoryLayout<Float>.size)
                    }
                    fftFillCount = fftHop
                }
            }
        }

        private func accumulateCurrentFFTFrame(windowPower: Double, useStandardHann: Bool, validSamples: Int) {
            guard let setup = fftSetup else { return }
            let n = MasterFingerprintAnalyzer.fftSize
            let half = MasterFingerprintAnalyzer.fftHalf

            if useStandardHann {
                vDSP_vmul(fftRing, 1, hannWindow, 1, &windowedBuf, 1, vDSP_Length(n))
            } else {
                // Short-clip fallback (< 8192 frames): Hann window over valid prefix + zero-pad tail
                if validSamples >= 4 {
                    let twoPi = 2.0 * Double.pi / Double(validSamples)
                    for i in 0..<validSamples {
                        let w = Float(0.5 * (1.0 - cos(twoPi * Double(i))))
                        windowedBuf[i] = fftRing[i] * w
                    }
                } else {
                    for i in 0..<validSamples {
                        windowedBuf[i] = fftRing[i]
                    }
                }
                if validSamples < n {
                    for i in validSamples..<n {
                        windowedBuf[i] = 0.0
                    }
                }
            }

            var nyqSq = 0.0
            windowedBuf.withUnsafeBufferPointer { wBuf in
                realBuf.withUnsafeMutableBufferPointer { rBuf in
                    imagBuf.withUnsafeMutableBufferPointer { iBuf in
                        magSqBuf.withUnsafeMutableBufferPointer { mBuf in
                            guard let wBase = wBuf.baseAddress,
                                  let rBase = rBuf.baseAddress,
                                  let iBase = iBuf.baseAddress,
                                  let mBase = mBuf.baseAddress else { return }
                            var split = DSPSplitComplex(realp: rBase, imagp: iBase)
                            wBase.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                                vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(half))
                            }
                            vDSP_fft_zrip(setup, &split, 1, MasterFingerprintAnalyzer.fftLog2n, FFTDirection(FFT_FORWARD))
                            vDSP_zvmags(&split, 1, mBase, 1, vDSP_Length(half))
                            let nyq = Double(iBase[0])
                            nyqSq = nyq * nyq
                        }
                    }
                }
            }

            // Normalize power immediately by windowPower so full frames and short fallback share identical units
            guard windowPower > 0 else { return }
            let invPowerScale = 1.0 / (2.0 * Double(n) * windowPower)
            let invNyquistScale = 1.0 / (4.0 * Double(n) * windowPower)

            binMagSqAccum.withUnsafeMutableBufferPointer { accBuf in
                magSqBuf.withUnsafeBufferPointer { mBuf in
                    guard let acc = accBuf.baseAddress, let m = mBuf.baseAddress else { return }
                    for k in 1..<half {
                        acc[k] += Double(m[k]) * invPowerScale
                    }
                }
            }
            nyquistMagSqAccum += nyqSq * invNyquistScale
            fftFrameCount += 1
        }

        func finalize() -> DetailedResult {
            let floorDB = MasterFingerprint.levelFloorDB
            let silenceLUFS = MasterFingerprint.silenceFloorLUFS

            guard totalFrames > 0 else {
                let empty = MasterFingerprint(
                    integratedLUFS: silenceLUFS,
                    loudnessRangeLU: 0.0,
                    truePeakDBTP: floorDB,
                    samplePeakDBFS: floorDB,
                    dynamicRangeDR: 0.0,
                    crestFactorDB: 0.0,
                    peakToLoudnessRatioDB: 0.0,
                    clippedRunCount: 0,
                    dcOffset: 0.0,
                    stereoCorrelation: 1.0,
                    sideMidRatioDB: floorDB,
                    amplitudeHistogramBins: Array(repeating: 0, count: MasterFingerprint.histogramBinCount),
                    ltasThirdOctaveDB: Array(repeating: floorDB, count: ThirdOctaveBands.count),
                    shortTermLUFSTimeline: [],
                    alignmentEnvelope100Hz: [],
                    durationSeconds: 0.0,
                    sampleRate: sampleRate,
                    channels: channels
                )
                return DetailedResult(
                    fingerprint: empty,
                    dcOffsetLeft: 0.0,
                    dcOffsetRight: 0.0,
                    clippedSampleCount: 0
                )
            }

            // Emit final short-term LUFS sample for clips < 1.0 s
            if shortTermLUFSTimeline.isEmpty {
                shortTermLUFSTimeline.append(loudnessDetector.shortTermLUFS)
            }

            // Handle short-clip LTAS (< 8192 frames)
            if fftFrameCount == 0 && fftFillCount > 0 {
                var shortWinPower = 0.0
                if fftFillCount >= 4 {
                    let twoPi = 2.0 * Double.pi / Double(fftFillCount)
                    for i in 0..<fftFillCount {
                        let w = 0.5 * (1.0 - cos(twoPi * Double(i)))
                        shortWinPower += w * w
                    }
                } else {
                    shortWinPower = Double(fftFillCount)
                }
                accumulateCurrentFFTFrame(windowPower: shortWinPower, useStandardHann: false, validSamples: fftFillCount)
            }

            let durationSeconds = Double(totalFrames) / sampleRate
            let totalSamples = Double(totalFrames) * Double(channels)

            let samplePeakDBFS: Double
            if samplePeak > MasterFingerprintAnalyzer.levelFloorLinear {
                samplePeakDBFS = max(floorDB, 20.0 * log10(samplePeak))
            } else {
                samplePeakDBFS = floorDB
            }

            // BroadcastLoudnessDetector floors silent TP at -96 dBTP; fall back to samplePeakDBFS below that floor.
            let rawTruePeak = Double(loudnessDetector.truePeakDBTP)
            let truePeakDBTP: Double
            if samplePeak <= MasterFingerprintAnalyzer.levelFloorLinear {
                truePeakDBTP = floorDB
            } else if rawTruePeak > Double(BroadcastLoudnessDetector.silenceFloorDBTP) + 0.01 {
                truePeakDBTP = max(samplePeakDBFS, rawTruePeak)
            } else {
                truePeakDBTP = samplePeakDBFS
            }

            let integratedLUFS = Double(loudnessDetector.integratedLUFS)
            let loudnessRangeLU = max(0.0, Double(loudnessDetector.loudnessRangeLU))

            let overallRMS = sqrt(overallSumSq / totalSamples)
            let overallRMSDBFS = overallRMS > MasterFingerprintAnalyzer.levelFloorLinear
                ? max(floorDB, 20.0 * log10(overallRMS))
                : floorDB
            let crestFactorDB = (samplePeak > MasterFingerprintAnalyzer.levelFloorLinear && overallRMS > MasterFingerprintAnalyzer.levelFloorLinear)
                ? max(0.0, samplePeakDBFS - overallRMSDBFS)
                : 0.0

            let peakToLoudnessRatioDB: Double
            if samplePeak > MasterFingerprintAnalyzer.levelFloorLinear && integratedLUFS > silenceLUFS + 1e-4 {
                peakToLoudnessRatioDB = truePeakDBTP - integratedLUFS
            } else {
                peakToLoudnessRatioDB = 0.0
            }

            let drResult = drAccumulator.finalize()

            let dcPerChannel = channelSum.map { $0 / Double(totalFrames) }
            let dcLeft = dcPerChannel.first ?? 0.0
            let dcRight = channels >= 2 ? dcPerChannel[1] : dcLeft
            let maxAbsDC = dcPerChannel.map { abs($0) }.max() ?? 0.0

            let stereoCorrelation: Double
            let sideMidRatioDB: Double
            if channels == 1 {
                stereoCorrelation = 1.0
                sideMidRatioDB = floorDB
            } else {
                let denom = sqrt(sumSqL * sumSqR)
                stereoCorrelation = denom > 1e-12 ? max(-1.0, min(1.0, sumLR / denom)) : 1.0
                if sumSqSide <= 1e-24 {
                    sideMidRatioDB = floorDB
                } else if sumSqMid <= 1e-24 {
                    sideMidRatioDB = 120.0
                } else {
                    sideMidRatioDB = max(floorDB, min(120.0, 10.0 * log10(sumSqSide / sumSqMid)))
                }
            }

            let invTotalSamples = 1.0 / totalSamples
            var histogramBins = [Float](repeating: 0, count: MasterFingerprint.histogramBinCount)
            for i in 0..<MasterFingerprint.histogramBinCount {
                histogramBins[i] = Float(Double(histCounts[i]) * invTotalSamples)
            }

            let ltasDB = computeThirdOctaveLTAS()

            let fingerprint = MasterFingerprint(
                schemaVersion: MasterFingerprint.currentSchemaVersion,
                integratedLUFS: integratedLUFS,
                loudnessRangeLU: loudnessRangeLU,
                truePeakDBTP: truePeakDBTP,
                samplePeakDBFS: samplePeakDBFS,
                dynamicRangeDR: drResult.dr,
                crestFactorDB: crestFactorDB,
                peakToLoudnessRatioDB: peakToLoudnessRatioDB,
                clippedRunCount: clippedRunCount,
                dcOffset: maxAbsDC,
                stereoCorrelation: stereoCorrelation,
                sideMidRatioDB: sideMidRatioDB,
                amplitudeHistogramBins: histogramBins,
                ltasThirdOctaveDB: ltasDB,
                shortTermLUFSTimeline: shortTermLUFSTimeline,
                alignmentEnvelope100Hz: alignmentEnvelope100Hz,
                durationSeconds: durationSeconds,
                sampleRate: sampleRate,
                channels: channels
            )

            return DetailedResult(
                fingerprint: fingerprint,
                dcOffsetLeft: dcLeft,
                dcOffsetRight: dcRight,
                clippedSampleCount: legacyClippedFrameCount
            )
        }

        /// Folds mean FFT bin powers into the 31 ISO 1/3-octave bands using exact fractional
        /// bin-edge overlap integration so low bands (20–100 Hz) remain flat on pink noise.
        private func computeThirdOctaveLTAS() -> [Double] {
            let floorDB = MasterFingerprint.levelFloorDB
            guard fftFrameCount > 0 else {
                return Array(repeating: floorDB, count: ThirdOctaveBands.count)
            }

            let invFrames = 1.0 / Double(fftFrameCount)
            let n = MasterFingerprintAnalyzer.fftSize
            let half = MasterFingerprintAnalyzer.fftHalf
            let df = sampleRate / Double(n)
            let nyquist = sampleRate * 0.5

            var bandPower = [Double](repeating: 0.0, count: ThirdOctaveBands.count)

            for b in 0..<ThirdOctaveBands.count {
                let edges = ThirdOctaveBands.bandEdgesHz(index: b)
                let bandLo = edges.lower
                let bandHi = edges.upper
                guard bandLo < nyquist else { continue }

                // Candidate bins whose [k - 0.5, k + 0.5] * df can intersect [bandLo, bandHi]
                let kMin = max(1, Int(floor(bandLo / df - 0.5)))
                let kMax = min(half - 1, Int(ceil(bandHi / df + 0.5)))
                var power = 0.0

                if kMin <= kMax {
                    for k in kMin...kMax {
                        let binLo = (Double(k) - 0.5) * df
                        let binHi = (Double(k) + 0.5) * df
                        let overlap = min(binHi, bandHi) - max(binLo, bandLo)
                        if overlap > 0.0 {
                            power += (binMagSqAccum[k] * invFrames) * (overlap / df)
                        }
                    }
                }

                // Nyquist bin occupies [nyquist - 0.5 * df, nyquist]
                let nyqLo = nyquist - 0.5 * df
                let nyqOverlap = min(nyquist, bandHi) - max(nyqLo, bandLo)
                if nyqOverlap > 0.0 {
                    power += (nyquistMagSqAccum * invFrames) * (nyqOverlap / (0.5 * df))
                }

                bandPower[b] = power
            }

            return bandPower.map { power in
                guard power > 1e-12 else { return floorDB }
                return max(floorDB, 10.0 * log10(power))
            }
        }
    }
}

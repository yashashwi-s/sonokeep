import Foundation
import SonoKeepCore

// MARK: - K1 Spectral Waveform 4th-Order Linkwitz-Riley Crossover Accumulator

/// Computes honest per-bucket Low (`< 160 Hz`), Mid (`160 Hz – 2,500 Hz`), and High (`> 2,500 Hz`)
/// mean-square energy directly from original signed multi-channel PCM samples (never rectified).
///
/// Uses cascaded 2nd-order Butterworth sections (`Q = 1/√2`, 4th-order Linkwitz–Riley crossover)
/// per channel with preserved filter state across decoder chunks, and hierarchical bucket compaction
/// so unknown-length streams remain strictly bounded in memory.
public struct SpectralWaveformAccumulator: Sendable {
    private static let butterworthQ: Double = 1.0 / sqrt(2.0)
    /// Maximum frames processed between sub-block state settling & finite validation.
    /// Keeps double-precision IIR decay far above IEEE-754 subnormals (`2.2e-308`) even at 8 kHz
    /// while eliminating per-sample denormal and finiteness branches.
    private static let subBlockFrames: Int = 512

    /// Shared crossover coefficients derived once from `BiquadCoefficients.design`.
    ///
    /// Exploits two exact discrete-time properties of 2nd-order Butterworth (`Q = 1/√2`) RBJ sections:
    /// 1. Numerator symmetry (`b2 == b0`, `b1 == ±2*b0`) allows factoring `b0` out of the cascaded
    ///    biquad recurrences, reducing each Butterworth stage to 2 multiplies per sample.
    /// 2. Linkwitz–Riley all-pass complementarity (`H_LP(z)^2 + H_HP(z)^2 == H_AP(z)`) lets the
    ///    low-band high-pass stage `midHP2(midHP1(x))` be computed identically as `apLow(x) - low`,
    ///    eliminating one full biquad stage per channel while reusing `(lowA1, lowA2)`.
    private struct CrossoverCoefficients: Sendable {
        let lowA1: Double
        let lowA2: Double
        let lowNegA1: Double
        let lowNegA2: Double
        let lowB0Sq: Double
        let highNegA1: Double
        let highNegA2: Double
        let midScale4: Double
        let highScale4: Double

        init(sampleRate: Double) {
            let lowCut = min(SpectralWaveformLayout.lowCrossoverHz, sampleRate * 0.20)
            let highCut = min(SpectralWaveformLayout.highCrossoverHz, sampleRate * 0.45)

            let lowLP = BiquadCoefficients.design(type: .lowPass, frequencyHz: lowCut, sampleRate: sampleRate, q: SpectralWaveformAccumulator.butterworthQ)
            let midLP = BiquadCoefficients.design(type: .lowPass, frequencyHz: highCut, sampleRate: sampleRate, q: SpectralWaveformAccumulator.butterworthQ)
            let highHP = BiquadCoefficients.design(type: .highPass, frequencyHz: highCut, sampleRate: sampleRate, q: SpectralWaveformAccumulator.butterworthQ)

            self.lowA1 = lowLP.a1
            self.lowA2 = lowLP.a2
            self.lowNegA1 = -lowLP.a1
            self.lowNegA2 = -lowLP.a2
            self.lowB0Sq = lowLP.b0 * lowLP.b0
            self.highNegA1 = -highHP.a1
            self.highNegA2 = -highHP.a2

            let midB0Sq = midLP.b0 * midLP.b0
            let highB0Sq = highHP.b0 * highHP.b0
            self.midScale4 = midB0Sq * midB0Sq
            self.highScale4 = highB0Sq * highB0Sq
        }
    }

    /// DF-II transposed state for two independent channels processed in lockstep via `SIMD2<Double>`.
    private struct StereoFilterPair: Sendable {
        var low1z1: SIMD2<Double> = .zero
        var low1z2: SIMD2<Double> = .zero
        var low2z1: SIMD2<Double> = .zero
        var low2z2: SIMD2<Double> = .zero
        var apz1: SIMD2<Double> = .zero
        var apz2: SIMD2<Double> = .zero
        var midLP1z1: SIMD2<Double> = .zero
        var midLP1z2: SIMD2<Double> = .zero
        var midLP2z1: SIMD2<Double> = .zero
        var midLP2z2: SIMD2<Double> = .zero
        var high1z1: SIMD2<Double> = .zero
        var high1z2: SIMD2<Double> = .zero
        var high2z1: SIMD2<Double> = .zero
        var high2z2: SIMD2<Double> = .zero
    }

    /// DF-II transposed state for a single channel (mono or trailing odd channel).
    private struct MonoFilterBank: Sendable {
        var low1z1: Double = 0
        var low1z2: Double = 0
        var low2z1: Double = 0
        var low2z2: Double = 0
        var apz1: Double = 0
        var apz2: Double = 0
        var midLP1z1: Double = 0
        var midLP1z2: Double = 0
        var midLP2z1: Double = 0
        var midLP2z2: Double = 0
        var high1z1: Double = 0
        var high1z2: Double = 0
        var high2z1: Double = 0
        var high2z2: Double = 0
    }

    private struct BucketAccum: Sendable {
        var lowSumSq: Double = 0
        var midSumSq: Double = 0
        var highSumSq: Double = 0
        var sampleCount: Int64 = 0
    }

    public static let maxAnalyzedChannels: Int = 16
    public let targetBuckets: Int
    public let sampleRate: Double
    /// Real interleaved channel stride of incoming PCM frames (never clamped).
    public let channels: Int
    /// Number of channels filtered per frame (independently bounded to `maxAnalyzedChannels`).
    public let analyzedChannels: Int

    private let coeffs: CrossoverCoefficients
    /// Inline primary stereo pair (channels 0 & 1 when `analyzedChannels >= 2`) avoiding heap allocation on stereo tracks.
    private var primaryPair = StereoFilterPair()
    /// Additional stereo pairs for channels `2..<analyzedChannels` (empty for mono and stereo).
    private var extraPairs: [StereoFilterPair] = []
    /// Inline mono filter bank (used for mono `analyzedChannels == 1` or the final odd channel).
    private var oddChannelBank = MonoFilterBank()
    private let hasOddChannel: Bool

    private var fixedBuckets: [BucketAccum]
    private var totalKnownFrames: Int64?

    // Unknown-length streaming accumulation with bounded hierarchical pair-compaction (max 2 * targetBuckets)
    private var streamingBuckets: [BucketAccum] = []
    private var streamingCurrent = BucketAccum()
    private var streamingFramesPerBucket: Int64 = 256
    private var streamingFramesInCurrent: Int64 = 0
    private var processedFrames: Int64 = 0

    public init(
        sampleRate: Double,
        channels: Int,
        targetBuckets: Int = SpectralWaveformLayout.canonicalAnalysisBuckets,
        totalKnownFrames: Int64? = nil
    ) {
        let sr = max(8_000.0, sampleRate.isFinite ? sampleRate : 48_000.0)
        let inputStride = max(1, channels)
        let analyzed = min(Self.maxAnalyzedChannels, inputStride)
        let buckets = max(1, targetBuckets)

        self.sampleRate = sr
        self.channels = inputStride
        self.analyzedChannels = analyzed
        self.targetBuckets = buckets
        self.totalKnownFrames = (totalKnownFrames ?? 0) > 0 ? totalKnownFrames : nil
        self.coeffs = CrossoverCoefficients(sampleRate: sr)

        let totalPairs = analyzed / 2
        if totalPairs > 1 {
            self.extraPairs = Array(repeating: StereoFilterPair(), count: totalPairs - 1)
        }
        self.hasOddChannel = (analyzed & 1) != 0

        if self.totalKnownFrames != nil {
            self.fixedBuckets = Array(repeating: BucketAccum(), count: buckets)
        } else {
            self.fixedBuckets = []
            self.streamingBuckets.reserveCapacity(buckets * 2)
        }
    }

    /// Consumes a chunk of original signed interleaved PCM samples (preserving filter state between chunks).
    public mutating func consumeInterleaved(_ buffer: UnsafeBufferPointer<Float>, frameCount: Int) {
        guard frameCount > 0, let base = buffer.baseAddress else { return }
        let stride = channels
        let analyzed = analyzedChannels
        let safeFrames = min(frameCount, buffer.count / stride)
        guard safeFrames > 0 else { return }

        if let totalFrames = totalKnownFrames, totalFrames > 0 {
            let totalD = Double(totalFrames)
            let bucketsD = Double(targetBuckets)
            let endAbsFrame = processedFrames + Int64(safeFrames)
            var frameCursor = 0

            while frameCursor < safeFrames {
                let absFrame = processedFrames + Int64(frameCursor)
                let bucketIdx = Self.bucketIndex(
                    absFrame: absFrame,
                    bucketsD: bucketsD,
                    totalD: totalD,
                    targetBuckets: targetBuckets
                )
                let nextFrame = Self.nextBucketBoundaryFrame(
                    absFrame: absFrame,
                    endAbsFrame: endAbsFrame,
                    bucketIdx: bucketIdx,
                    bucketsD: bucketsD,
                    totalD: totalD,
                    targetBuckets: targetBuckets
                )
                let sliceFrames = Int(nextFrame - absFrame)
                let sliceBase = base.advanced(by: frameCursor * stride)
                let energy = processSlice(base: sliceBase, frameCount: sliceFrames, stride: stride)

                fixedBuckets[bucketIdx].lowSumSq += energy.low
                fixedBuckets[bucketIdx].midSumSq += energy.mid
                fixedBuckets[bucketIdx].highSumSq += energy.high
                fixedBuckets[bucketIdx].sampleCount += Int64(sliceFrames) * Int64(analyzed)

                frameCursor += sliceFrames
            }
            processedFrames = endAbsFrame
        } else {
            var frameCursor = 0
            while frameCursor < safeFrames {
                let remainingInBucket = Int(clamping: max(1, streamingFramesPerBucket - streamingFramesInCurrent))
                let sliceFrames = min(safeFrames - frameCursor, remainingInBucket)
                let sliceBase = base.advanced(by: frameCursor * stride)
                let energy = processSlice(base: sliceBase, frameCount: sliceFrames, stride: stride)

                streamingCurrent.lowSumSq += energy.low
                streamingCurrent.midSumSq += energy.mid
                streamingCurrent.highSumSq += energy.high
                streamingCurrent.sampleCount += Int64(sliceFrames) * Int64(analyzed)
                streamingFramesInCurrent += Int64(sliceFrames)

                if streamingFramesInCurrent >= streamingFramesPerBucket {
                    streamingBuckets.append(streamingCurrent)
                    streamingCurrent = BucketAccum()
                    streamingFramesInCurrent = 0
                    if streamingBuckets.count >= targetBuckets * 2 {
                        compactStreamingBuckets()
                    }
                }
                frameCursor += sliceFrames
            }
            processedFrames += Int64(safeFrames)
        }
    }

    /// Finalizes accumulated mean-square energy into exactly `targetBuckets` `SpectralWaveformBin` values.
    public mutating func finalize() -> [SpectralWaveformBin] {
        if totalKnownFrames != nil {
            return fixedBuckets.map(Self.toBin)
        }
        if streamingFramesInCurrent > 0 {
            streamingBuckets.append(streamingCurrent)
            streamingCurrent = BucketAccum()
            streamingFramesInCurrent = 0
        }
        guard !streamingBuckets.isEmpty else {
            return Array(repeating: .silent, count: targetBuckets)
        }
        if streamingBuckets.count == targetBuckets {
            return streamingBuckets.map(Self.toBin)
        }
        // Frame-weighted resampling from bounded streaming buckets to exact `targetBuckets`
        let srcCount = streamingBuckets.count
        var output: [SpectralWaveformBin] = []
        output.reserveCapacity(targetBuckets)
        let ratio = Double(srcCount) / Double(targetBuckets)
        for i in 0..<targetBuckets {
            let start = Int(floor(Double(i) * ratio))
            let end = max(start + 1, min(srcCount, Int(ceil(Double(i + 1) * ratio))))
            var merged = BucketAccum()
            for j in start..<end {
                let b = streamingBuckets[j]
                merged.lowSumSq += b.lowSumSq
                merged.midSumSq += b.midSumSq
                merged.highSumSq += b.highSumSq
                merged.sampleCount += b.sampleCount
            }
            output.append(Self.toBin(merged))
        }
        return output
    }

    // MARK: - Bucket Boundary Indexing

    @inline(__always)
    private static func bucketIndex(
        absFrame: Int64,
        bucketsD: Double,
        totalD: Double,
        targetBuckets: Int
    ) -> Int {
        let scaled = Double(absFrame) * bucketsD / totalD
        if scaled <= 0.0 || !scaled.isFinite {
            return 0
        }
        let maxIdx = Double(targetBuckets - 1)
        if scaled >= maxIdx {
            return targetBuckets - 1
        }
        return Int(scaled)
    }

    /// Computes the exact exclusive end frame for `bucketIdx` within `[absFrame, endAbsFrame]`,
    /// guaranteed to assign every frame to the identical bucket as per-frame `bucketIndex`.
    @inline(__always)
    private static func nextBucketBoundaryFrame(
        absFrame: Int64,
        endAbsFrame: Int64,
        bucketIdx: Int,
        bucketsD: Double,
        totalD: Double,
        targetBuckets: Int
    ) -> Int64 {
        if bucketIdx >= targetBuckets - 1 {
            return endAbsFrame
        }
        let raw = ceil(Double(bucketIdx + 1) * totalD / bucketsD)
        var nextFrame: Int64
        if !raw.isFinite || raw >= Double(endAbsFrame) {
            nextFrame = endAbsFrame
        } else if raw <= Double(absFrame + 1) {
            nextFrame = absFrame + 1
        } else {
            nextFrame = Int64(raw)
        }
        while nextFrame > absFrame + 1
            && bucketIndex(absFrame: nextFrame - 1, bucketsD: bucketsD, totalD: totalD, targetBuckets: targetBuckets) > bucketIdx
        {
            nextFrame -= 1
        }
        while nextFrame < endAbsFrame
            && bucketIndex(absFrame: nextFrame, bucketsD: bucketsD, totalD: totalD, targetBuckets: targetBuckets) <= bucketIdx
        {
            nextFrame += 1
        }
        return nextFrame
    }

    // MARK: - Slice Dispatch & Hoisted SIMD2/Scalar LR4 Kernels

    @inline(__always)
    private mutating func processSlice(
        base: UnsafePointer<Float>,
        frameCount: Int,
        stride: Int
    ) -> (low: Double, mid: Double, high: Double) {
        if analyzedChannels == 2 && stride == 2 {
            return Self.processStereoContiguous(
                pair: &primaryPair,
                coeffs: coeffs,
                base: base,
                frameCount: frameCount
            )
        }
        if analyzedChannels == 1 && stride == 1 {
            return Self.processMono(
                bank: &oddChannelBank,
                coeffs: coeffs,
                base: base,
                frameCount: frameCount,
                stride: 1
            )
        }

        var totalLow: Double = 0
        var totalMid: Double = 0
        var totalHigh: Double = 0

        if analyzedChannels >= 2 {
            let r = Self.processStereoStrided(
                pair: &primaryPair,
                coeffs: coeffs,
                base: base,
                frameCount: frameCount,
                stride: stride
            )
            totalLow += r.low
            totalMid += r.mid
            totalHigh += r.high

            for pairIdx in 0..<extraPairs.count {
                let channelOffset = (pairIdx + 1) * 2
                let er = Self.processStereoStrided(
                    pair: &extraPairs[pairIdx],
                    coeffs: coeffs,
                    base: base.advanced(by: channelOffset),
                    frameCount: frameCount,
                    stride: stride
                )
                totalLow += er.low
                totalMid += er.mid
                totalHigh += er.high
            }
        }

        if hasOddChannel {
            let oddChannelOffset = analyzedChannels - 1
            let mr = Self.processMono(
                bank: &oddChannelBank,
                coeffs: coeffs,
                base: base.advanced(by: oddChannelOffset),
                frameCount: frameCount,
                stride: stride
            )
            totalLow += mr.low
            totalMid += mr.mid
            totalHigh += mr.high
        }

        return (totalLow, totalMid, totalHigh)
    }

    @inline(__always)
    private static func settle(_ value: Double) -> Double {
        let size = abs(value)
        return size >= 1e-24 && size < 1e100 ? value : 0.0
    }

    @inline(__always)
    private static func settleSIMD2(_ v: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2<Double>(settle(v.x), settle(v.y))
    }

    @inline(__always)
    private static func isFiniteSIMD2(_ v: SIMD2<Double>) -> Bool {
        v.x.isFinite && v.y.isFinite
    }

    /// Hot path for contiguous interleaved stereo PCM (`channels == 2`, `analyzedChannels == 2`).
    private static func processStereoContiguous(
        pair: inout StereoFilterPair,
        coeffs c: CrossoverCoefficients,
        base: UnsafePointer<Float>,
        frameCount: Int
    ) -> (low: Double, mid: Double, high: Double) {
        let lowA1 = c.lowA1
        let lowA2 = c.lowA2
        let lowNegA1 = c.lowNegA1
        let lowNegA2 = c.lowNegA2
        let lowB0Sq = c.lowB0Sq
        let highNegA1 = c.highNegA1
        let highNegA2 = c.highNegA2

        var totalLow = SIMD2<Double>.zero
        var totalMid = SIMD2<Double>.zero
        var totalHigh = SIMD2<Double>.zero

        var offset = 0
        while offset < frameCount {
            let count = min(subBlockFrames, frameCount - offset)
            let saved = pair

            var low1z1 = pair.low1z1, low1z2 = pair.low1z2
            var low2z1 = pair.low2z1, low2z2 = pair.low2z2
            var apz1 = pair.apz1, apz2 = pair.apz2
            var midLP1z1 = pair.midLP1z1, midLP1z2 = pair.midLP1z2
            var midLP2z1 = pair.midLP2z1, midLP2z2 = pair.midLP2z2
            var high1z1 = pair.high1z1, high1z2 = pair.high1z2
            var high2z1 = pair.high2z1, high2z2 = pair.high2z2

            var lowAcc = SIMD2<Double>.zero
            var midAcc = SIMD2<Double>.zero
            var highAcc = SIMD2<Double>.zero

            let raw = UnsafeRawPointer(base.advanced(by: offset &* 2))
            for i in 0..<count {
                let x = SIMD2<Double>(raw.loadUnaligned(fromByteOffset: i &* 8, as: SIMD2<Float>.self))
                let x2 = x + x

                // Low LR4: unscaled Butterworth LP1 -> LP2, scaled once by lowB0^2
                let l1 = x + low1z1
                low1z1 = x2 + lowNegA1 * l1 + low1z2
                low1z2 = x + lowNegA2 * l1

                let lowU = l1 + low2z1
                low2z1 = (l1 + l1) + lowNegA1 * lowU + low2z2
                low2z2 = l1 + lowNegA2 * lowU

                let low = lowU * lowB0Sq
                lowAcc += low * low

                // Low-band all-pass complementarity: midPre = apLow(x) - low == midHP2(midHP1(x))
                let ap = lowA2 * x + apz1
                apz1 = lowA1 * (x - ap) + apz2
                apz2 = x - lowA2 * ap
                let midPre = ap - low

                // Mid LR4 low-pass: unscaled Butterworth LP1 -> LP2 (scaled once after slice)
                let ml1 = midPre + midLP1z1
                midLP1z1 = (midPre + midPre) + highNegA1 * ml1 + midLP1z2
                midLP1z2 = midPre + highNegA2 * ml1

                let midU = ml1 + midLP2z1
                midLP2z1 = (ml1 + ml1) + highNegA1 * midU + midLP2z2
                midLP2z2 = ml1 + highNegA2 * midU
                midAcc += midU * midU

                // High LR4: unscaled Butterworth HP1 -> HP2 (scaled once after slice)
                let h1 = x + high1z1
                high1z1 = high1z2 - x2 + highNegA1 * h1
                high1z2 = x + highNegA2 * h1

                let highU = h1 + high2z1
                high2z1 = high2z2 - (h1 + h1) + highNegA1 * highU
                high2z2 = h1 + highNegA2 * highU
                highAcc += highU * highU
            }

            if isFiniteSIMD2(lowAcc) && isFiniteSIMD2(midAcc) && isFiniteSIMD2(highAcc) {
                pair.low1z1 = settleSIMD2(low1z1); pair.low1z2 = settleSIMD2(low1z2)
                pair.low2z1 = settleSIMD2(low2z1); pair.low2z2 = settleSIMD2(low2z2)
                pair.apz1 = settleSIMD2(apz1); pair.apz2 = settleSIMD2(apz2)
                pair.midLP1z1 = settleSIMD2(midLP1z1); pair.midLP1z2 = settleSIMD2(midLP1z2)
                pair.midLP2z1 = settleSIMD2(midLP2z1); pair.midLP2z2 = settleSIMD2(midLP2z2)
                pair.high1z1 = settleSIMD2(high1z1); pair.high1z2 = settleSIMD2(high1z2)
                pair.high2z1 = settleSIMD2(high2z1); pair.high2z2 = settleSIMD2(high2z2)
                totalLow += lowAcc
                totalMid += midAcc
                totalHigh += highAcc
            } else {
                pair = saved
                let r = processStereoSanitizedSubBlock(
                    pair: &pair,
                    coeffs: c,
                    ptr: base.advanced(by: offset &* 2),
                    count: count,
                    stride: 2
                )
                totalLow += r.low
                totalMid += r.mid
                totalHigh += r.high
            }

            offset += count
        }

        return (
            totalLow.x + totalLow.y,
            (totalMid.x + totalMid.y) * c.midScale4,
            (totalHigh.x + totalHigh.y) * c.highScale4
        )
    }

    /// General strided stereo pair kernel (used for multichannel audio `channels > 2`).
    private static func processStereoStrided(
        pair: inout StereoFilterPair,
        coeffs c: CrossoverCoefficients,
        base: UnsafePointer<Float>,
        frameCount: Int,
        stride: Int
    ) -> (low: Double, mid: Double, high: Double) {
        let lowA1 = c.lowA1
        let lowA2 = c.lowA2
        let lowNegA1 = c.lowNegA1
        let lowNegA2 = c.lowNegA2
        let lowB0Sq = c.lowB0Sq
        let highNegA1 = c.highNegA1
        let highNegA2 = c.highNegA2

        var totalLow = SIMD2<Double>.zero
        var totalMid = SIMD2<Double>.zero
        var totalHigh = SIMD2<Double>.zero

        var offset = 0
        while offset < frameCount {
            let count = min(subBlockFrames, frameCount - offset)
            let saved = pair

            var low1z1 = pair.low1z1, low1z2 = pair.low1z2
            var low2z1 = pair.low2z1, low2z2 = pair.low2z2
            var apz1 = pair.apz1, apz2 = pair.apz2
            var midLP1z1 = pair.midLP1z1, midLP1z2 = pair.midLP1z2
            var midLP2z1 = pair.midLP2z1, midLP2z2 = pair.midLP2z2
            var high1z1 = pair.high1z1, high1z2 = pair.high1z2
            var high2z1 = pair.high2z1, high2z2 = pair.high2z2

            var lowAcc = SIMD2<Double>.zero
            var midAcc = SIMD2<Double>.zero
            var highAcc = SIMD2<Double>.zero

            var p = base.advanced(by: offset * stride)
            for _ in 0..<count {
                let x = SIMD2<Double>(Double(p[0]), Double(p[1]))
                p = p.advanced(by: stride)
                let x2 = x + x

                let l1 = x + low1z1
                low1z1 = x2 + lowNegA1 * l1 + low1z2
                low1z2 = x + lowNegA2 * l1

                let lowU = l1 + low2z1
                low2z1 = (l1 + l1) + lowNegA1 * lowU + low2z2
                low2z2 = l1 + lowNegA2 * lowU

                let low = lowU * lowB0Sq
                lowAcc += low * low

                let ap = lowA2 * x + apz1
                apz1 = lowA1 * (x - ap) + apz2
                apz2 = x - lowA2 * ap
                let midPre = ap - low

                let ml1 = midPre + midLP1z1
                midLP1z1 = (midPre + midPre) + highNegA1 * ml1 + midLP1z2
                midLP1z2 = midPre + highNegA2 * ml1

                let midU = ml1 + midLP2z1
                midLP2z1 = (ml1 + ml1) + highNegA1 * midU + midLP2z2
                midLP2z2 = ml1 + highNegA2 * midU
                midAcc += midU * midU

                let h1 = x + high1z1
                high1z1 = high1z2 - x2 + highNegA1 * h1
                high1z2 = x + highNegA2 * h1

                let highU = h1 + high2z1
                high2z1 = high2z2 - (h1 + h1) + highNegA1 * highU
                high2z2 = h1 + highNegA2 * highU
                highAcc += highU * highU
            }

            if isFiniteSIMD2(lowAcc) && isFiniteSIMD2(midAcc) && isFiniteSIMD2(highAcc) {
                pair.low1z1 = settleSIMD2(low1z1); pair.low1z2 = settleSIMD2(low1z2)
                pair.low2z1 = settleSIMD2(low2z1); pair.low2z2 = settleSIMD2(low2z2)
                pair.apz1 = settleSIMD2(apz1); pair.apz2 = settleSIMD2(apz2)
                pair.midLP1z1 = settleSIMD2(midLP1z1); pair.midLP1z2 = settleSIMD2(midLP1z2)
                pair.midLP2z1 = settleSIMD2(midLP2z1); pair.midLP2z2 = settleSIMD2(midLP2z2)
                pair.high1z1 = settleSIMD2(high1z1); pair.high1z2 = settleSIMD2(high1z2)
                pair.high2z1 = settleSIMD2(high2z1); pair.high2z2 = settleSIMD2(high2z2)
                totalLow += lowAcc
                totalMid += midAcc
                totalHigh += highAcc
            } else {
                pair = saved
                let r = processStereoSanitizedSubBlock(
                    pair: &pair,
                    coeffs: c,
                    ptr: base.advanced(by: offset * stride),
                    count: count,
                    stride: stride
                )
                totalLow += r.low
                totalMid += r.mid
                totalHigh += r.high
            }

            offset += count
        }

        return (
            totalLow.x + totalLow.y,
            (totalMid.x + totalMid.y) * c.midScale4,
            (totalHigh.x + totalHigh.y) * c.highScale4
        )
    }

    /// Cold fallback replaying a single sub-block with per-sample `isFinite` sanitization if any NaN/Inf occurred.
    private static func processStereoSanitizedSubBlock(
        pair: inout StereoFilterPair,
        coeffs c: CrossoverCoefficients,
        ptr: UnsafePointer<Float>,
        count: Int,
        stride: Int
    ) -> (low: SIMD2<Double>, mid: SIMD2<Double>, high: SIMD2<Double>) {
        let lowA1 = c.lowA1
        let lowA2 = c.lowA2
        let lowNegA1 = c.lowNegA1
        let lowNegA2 = c.lowNegA2
        let lowB0Sq = c.lowB0Sq
        let highNegA1 = c.highNegA1
        let highNegA2 = c.highNegA2

        var low1z1 = pair.low1z1, low1z2 = pair.low1z2
        var low2z1 = pair.low2z1, low2z2 = pair.low2z2
        var apz1 = pair.apz1, apz2 = pair.apz2
        var midLP1z1 = pair.midLP1z1, midLP1z2 = pair.midLP1z2
        var midLP2z1 = pair.midLP2z1, midLP2z2 = pair.midLP2z2
        var high1z1 = pair.high1z1, high1z2 = pair.high1z2
        var high2z1 = pair.high2z1, high2z2 = pair.high2z2

        var lowAcc = SIMD2<Double>.zero
        var midAcc = SIMD2<Double>.zero
        var highAcc = SIMD2<Double>.zero

        var p = ptr
        for _ in 0..<count {
            let s0 = p[0]
            let s1 = p[1]
            p = p.advanced(by: stride)
            let x = SIMD2<Double>(
                s0.isFinite ? Double(s0) : 0.0,
                s1.isFinite ? Double(s1) : 0.0
            )
            let x2 = x + x

            let l1 = x + low1z1
            low1z1 = x2 + lowNegA1 * l1 + low1z2
            low1z2 = x + lowNegA2 * l1

            let lowU = l1 + low2z1
            low2z1 = (l1 + l1) + lowNegA1 * lowU + low2z2
            low2z2 = l1 + lowNegA2 * lowU

            let low = lowU * lowB0Sq
            lowAcc += low * low

            let ap = lowA2 * x + apz1
            apz1 = lowA1 * (x - ap) + apz2
            apz2 = x - lowA2 * ap
            let midPre = ap - low

            let ml1 = midPre + midLP1z1
            midLP1z1 = (midPre + midPre) + highNegA1 * ml1 + midLP1z2
            midLP1z2 = midPre + highNegA2 * ml1

            let midU = ml1 + midLP2z1
            midLP2z1 = (ml1 + ml1) + highNegA1 * midU + midLP2z2
            midLP2z2 = ml1 + highNegA2 * midU
            midAcc += midU * midU

            let h1 = x + high1z1
            high1z1 = high1z2 - x2 + highNegA1 * h1
            high1z2 = x + highNegA2 * h1

            let highU = h1 + high2z1
            high2z1 = high2z2 - (h1 + h1) + highNegA1 * highU
            high2z2 = h1 + highNegA2 * highU
            highAcc += highU * highU
        }

        pair.low1z1 = settleSIMD2(low1z1); pair.low1z2 = settleSIMD2(low1z2)
        pair.low2z1 = settleSIMD2(low2z1); pair.low2z2 = settleSIMD2(low2z2)
        pair.apz1 = settleSIMD2(apz1); pair.apz2 = settleSIMD2(apz2)
        pair.midLP1z1 = settleSIMD2(midLP1z1); pair.midLP1z2 = settleSIMD2(midLP1z2)
        pair.midLP2z1 = settleSIMD2(midLP2z1); pair.midLP2z2 = settleSIMD2(midLP2z2)
        pair.high1z1 = settleSIMD2(high1z1); pair.high1z2 = settleSIMD2(high1z2)
        pair.high2z1 = settleSIMD2(high2z1); pair.high2z2 = settleSIMD2(high2z2)
        return (lowAcc, midAcc, highAcc)
    }

    /// Scalar hoisted LR4 kernel for mono tracks (`channels == 1`) or the trailing odd channel.
    private static func processMono(
        bank: inout MonoFilterBank,
        coeffs c: CrossoverCoefficients,
        base: UnsafePointer<Float>,
        frameCount: Int,
        stride: Int
    ) -> (low: Double, mid: Double, high: Double) {
        let lowA1 = c.lowA1
        let lowA2 = c.lowA2
        let lowNegA1 = c.lowNegA1
        let lowNegA2 = c.lowNegA2
        let lowB0Sq = c.lowB0Sq
        let highNegA1 = c.highNegA1
        let highNegA2 = c.highNegA2

        var totalLow: Double = 0
        var totalMid: Double = 0
        var totalHigh: Double = 0

        var offset = 0
        while offset < frameCount {
            let count = min(subBlockFrames, frameCount - offset)
            let saved = bank

            var low1z1 = bank.low1z1, low1z2 = bank.low1z2
            var low2z1 = bank.low2z1, low2z2 = bank.low2z2
            var apz1 = bank.apz1, apz2 = bank.apz2
            var midLP1z1 = bank.midLP1z1, midLP1z2 = bank.midLP1z2
            var midLP2z1 = bank.midLP2z1, midLP2z2 = bank.midLP2z2
            var high1z1 = bank.high1z1, high1z2 = bank.high1z2
            var high2z1 = bank.high2z1, high2z2 = bank.high2z2

            var lowAcc: Double = 0
            var midAcc: Double = 0
            var highAcc: Double = 0

            var p = base.advanced(by: offset * stride)
            for _ in 0..<count {
                let x = Double(p.pointee)
                p = p.advanced(by: stride)
                let x2 = x + x

                let l1 = x + low1z1
                low1z1 = x2 + lowNegA1 * l1 + low1z2
                low1z2 = x + lowNegA2 * l1

                let lowU = l1 + low2z1
                low2z1 = (l1 + l1) + lowNegA1 * lowU + low2z2
                low2z2 = l1 + lowNegA2 * lowU

                let low = lowU * lowB0Sq
                lowAcc += low * low

                let ap = lowA2 * x + apz1
                apz1 = lowA1 * (x - ap) + apz2
                apz2 = x - lowA2 * ap
                let midPre = ap - low

                let ml1 = midPre + midLP1z1
                midLP1z1 = (midPre + midPre) + highNegA1 * ml1 + midLP1z2
                midLP1z2 = midPre + highNegA2 * ml1

                let midU = ml1 + midLP2z1
                midLP2z1 = (ml1 + ml1) + highNegA1 * midU + midLP2z2
                midLP2z2 = ml1 + highNegA2 * midU
                midAcc += midU * midU

                let h1 = x + high1z1
                high1z1 = high1z2 - x2 + highNegA1 * h1
                high1z2 = x + highNegA2 * h1

                let highU = h1 + high2z1
                high2z1 = high2z2 - (h1 + h1) + highNegA1 * highU
                high2z2 = h1 + highNegA2 * highU
                highAcc += highU * highU
            }

            if lowAcc.isFinite && midAcc.isFinite && highAcc.isFinite {
                bank.low1z1 = settle(low1z1); bank.low1z2 = settle(low1z2)
                bank.low2z1 = settle(low2z1); bank.low2z2 = settle(low2z2)
                bank.apz1 = settle(apz1); bank.apz2 = settle(apz2)
                bank.midLP1z1 = settle(midLP1z1); bank.midLP1z2 = settle(midLP1z2)
                bank.midLP2z1 = settle(midLP2z1); bank.midLP2z2 = settle(midLP2z2)
                bank.high1z1 = settle(high1z1); bank.high1z2 = settle(high1z2)
                bank.high2z1 = settle(high2z1); bank.high2z2 = settle(high2z2)
                totalLow += lowAcc
                totalMid += midAcc
                totalHigh += highAcc
            } else {
                bank = saved
                let r = processMonoSanitizedSubBlock(
                    bank: &bank,
                    coeffs: c,
                    ptr: base.advanced(by: offset * stride),
                    count: count,
                    stride: stride
                )
                totalLow += r.low
                totalMid += r.mid
                totalHigh += r.high
            }

            offset += count
        }

        return (
            totalLow,
            totalMid * c.midScale4,
            totalHigh * c.highScale4
        )
    }

    private static func processMonoSanitizedSubBlock(
        bank: inout MonoFilterBank,
        coeffs c: CrossoverCoefficients,
        ptr: UnsafePointer<Float>,
        count: Int,
        stride: Int
    ) -> (low: Double, mid: Double, high: Double) {
        let lowA1 = c.lowA1
        let lowA2 = c.lowA2
        let lowNegA1 = c.lowNegA1
        let lowNegA2 = c.lowNegA2
        let lowB0Sq = c.lowB0Sq
        let highNegA1 = c.highNegA1
        let highNegA2 = c.highNegA2

        var low1z1 = bank.low1z1, low1z2 = bank.low1z2
        var low2z1 = bank.low2z1, low2z2 = bank.low2z2
        var apz1 = bank.apz1, apz2 = bank.apz2
        var midLP1z1 = bank.midLP1z1, midLP1z2 = bank.midLP1z2
        var midLP2z1 = bank.midLP2z1, midLP2z2 = bank.midLP2z2
        var high1z1 = bank.high1z1, high1z2 = bank.high1z2
        var high2z1 = bank.high2z1, high2z2 = bank.high2z2

        var lowAcc: Double = 0
        var midAcc: Double = 0
        var highAcc: Double = 0

        var p = ptr
        for _ in 0..<count {
            let s = p.pointee
            p = p.advanced(by: stride)
            let x = s.isFinite ? Double(s) : 0.0
            let x2 = x + x

            let l1 = x + low1z1
            low1z1 = x2 + lowNegA1 * l1 + low1z2
            low1z2 = x + lowNegA2 * l1

            let lowU = l1 + low2z1
            low2z1 = (l1 + l1) + lowNegA1 * lowU + low2z2
            low2z2 = l1 + lowNegA2 * lowU

            let low = lowU * lowB0Sq
            lowAcc += low * low

            let ap = lowA2 * x + apz1
            apz1 = lowA1 * (x - ap) + apz2
            apz2 = x - lowA2 * ap
            let midPre = ap - low

            let ml1 = midPre + midLP1z1
            midLP1z1 = (midPre + midPre) + highNegA1 * ml1 + midLP1z2
            midLP1z2 = midPre + highNegA2 * ml1

            let midU = ml1 + midLP2z1
            midLP2z1 = (ml1 + ml1) + highNegA1 * midU + midLP2z2
            midLP2z2 = ml1 + highNegA2 * midU
            midAcc += midU * midU

            let h1 = x + high1z1
            high1z1 = high1z2 - x2 + highNegA1 * h1
            high1z2 = x + highNegA2 * h1

            let highU = h1 + high2z1
            high2z1 = high2z2 - (h1 + h1) + highNegA1 * highU
            high2z2 = h1 + highNegA2 * highU
            highAcc += highU * highU
        }

        bank.low1z1 = settle(low1z1); bank.low1z2 = settle(low1z2)
        bank.low2z1 = settle(low2z1); bank.low2z2 = settle(low2z2)
        bank.apz1 = settle(apz1); bank.apz2 = settle(apz2)
        bank.midLP1z1 = settle(midLP1z1); bank.midLP1z2 = settle(midLP1z2)
        bank.midLP2z1 = settle(midLP2z1); bank.midLP2z2 = settle(midLP2z2)
        bank.high1z1 = settle(high1z1); bank.high1z2 = settle(high1z2)
        bank.high2z1 = settle(high2z1); bank.high2z2 = settle(high2z2)
        return (lowAcc, midAcc, highAcc)
    }

    private mutating func compactStreamingBuckets() {
        var compacted: [BucketAccum] = []
        compacted.reserveCapacity((streamingBuckets.count + 1) / 2)
        var i = 0
        while i < streamingBuckets.count {
            var a = streamingBuckets[i]
            if i + 1 < streamingBuckets.count {
                let b = streamingBuckets[i + 1]
                a.lowSumSq += b.lowSumSq
                a.midSumSq += b.midSumSq
                a.highSumSq += b.highSumSq
                a.sampleCount += b.sampleCount
            }
            compacted.append(a)
            i += 2
        }
        streamingBuckets = compacted
        streamingFramesPerBucket *= 2
    }

    private static func toBin(_ accum: BucketAccum) -> SpectralWaveformBin {
        guard accum.sampleCount > 0 else { return .silent }
        let inv = 1.0 / Double(accum.sampleCount)
        return SpectralWaveformBin(
            lowPower: Float(accum.lowSumSq * inv),
            midPower: Float(accum.midSumSq * inv),
            highPower: Float(accum.highSumSq * inv)
        )
    }
}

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

    private struct ChannelFilterBank: Sendable {
        var lowLP1: MonoBiquadFilter
        var lowLP2: MonoBiquadFilter
        var midHP1: MonoBiquadFilter
        var midHP2: MonoBiquadFilter
        var midLP1: MonoBiquadFilter
        var midLP2: MonoBiquadFilter
        var highHP1: MonoBiquadFilter
        var highHP2: MonoBiquadFilter

        init(
            lowLP: BiquadCoefficients,
            midHP: BiquadCoefficients,
            midLP: BiquadCoefficients,
            highHP: BiquadCoefficients
        ) {
            self.lowLP1 = MonoBiquadFilter(coefficients: lowLP)
            self.lowLP2 = MonoBiquadFilter(coefficients: lowLP)
            self.midHP1 = MonoBiquadFilter(coefficients: midHP)
            self.midHP2 = MonoBiquadFilter(coefficients: midHP)
            self.midLP1 = MonoBiquadFilter(coefficients: midLP)
            self.midLP2 = MonoBiquadFilter(coefficients: midLP)
            self.highHP1 = MonoBiquadFilter(coefficients: highHP)
            self.highHP2 = MonoBiquadFilter(coefficients: highHP)
        }

        @inline(__always)
        mutating func process(_ sample: Float) -> (lowSq: Double, midSq: Double, highSq: Double) {
            let x = sample.isFinite ? sample : 0.0
            let low = Double(lowLP2.processSample(lowLP1.processSample(x)))
            let midPre = midHP2.processSample(midHP1.processSample(x))
            let mid = Double(midLP2.processSample(midLP1.processSample(midPre)))
            let high = Double(highHP2.processSample(highHP1.processSample(x)))
            return (low * low, mid * mid, high * high)
        }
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

    private var banks: [ChannelFilterBank]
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

        let lowCut = min(SpectralWaveformLayout.lowCrossoverHz, sr * 0.20)
        let highCut = min(SpectralWaveformLayout.highCrossoverHz, sr * 0.45)

        let lowLP = BiquadCoefficients.design(type: .lowPass, frequencyHz: lowCut, sampleRate: sr, q: Self.butterworthQ)
        let midHP = BiquadCoefficients.design(type: .highPass, frequencyHz: lowCut, sampleRate: sr, q: Self.butterworthQ)
        let midLP = BiquadCoefficients.design(type: .lowPass, frequencyHz: highCut, sampleRate: sr, q: Self.butterworthQ)
        let highHP = BiquadCoefficients.design(type: .highPass, frequencyHz: highCut, sampleRate: sr, q: Self.butterworthQ)

        self.banks = (0..<analyzed).map { _ in
            ChannelFilterBank(lowLP: lowLP, midHP: midHP, midLP: midLP, highHP: highHP)
        }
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
        let total = totalKnownFrames

        if let totalFrames = total, totalFrames > 0 {
            let totalD = Double(totalFrames)
            let bucketsD = Double(targetBuckets)
            for frame in 0..<safeFrames {
                let absFrame = processedFrames + Int64(frame)
                let bucketIdx = min(targetBuckets - 1, max(0, Int(Double(absFrame) * bucketsD / totalD)))
                let offset = frame * stride
                var lowSq = 0.0
                var midSq = 0.0
                var highSq = 0.0
                for c in 0..<analyzed {
                    let s = base[offset + c]
                    let r = banks[c].process(s)
                    lowSq += r.lowSq
                    midSq += r.midSq
                    highSq += r.highSq
                }
                fixedBuckets[bucketIdx].lowSumSq += lowSq
                fixedBuckets[bucketIdx].midSumSq += midSq
                fixedBuckets[bucketIdx].highSumSq += highSq
                fixedBuckets[bucketIdx].sampleCount += Int64(analyzed)
            }
            processedFrames += Int64(safeFrames)
        } else {
            for frame in 0..<safeFrames {
                let offset = frame * stride
                var lowSq = 0.0
                var midSq = 0.0
                var highSq = 0.0
                for c in 0..<analyzed {
                    let s = base[offset + c]
                    let r = banks[c].process(s)
                    lowSq += r.lowSq
                    midSq += r.midSq
                    highSq += r.highSq
                }
                streamingCurrent.lowSumSq += lowSq
                streamingCurrent.midSumSq += midSq
                streamingCurrent.highSumSq += highSq
                streamingCurrent.sampleCount += Int64(analyzed)
                streamingFramesInCurrent += 1

                if streamingFramesInCurrent >= streamingFramesPerBucket {
                    streamingBuckets.append(streamingCurrent)
                    streamingCurrent = BucketAccum()
                    streamingFramesInCurrent = 0
                    if streamingBuckets.count >= targetBuckets * 2 {
                        compactStreamingBuckets()
                    }
                }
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

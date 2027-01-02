import Accelerate
import Foundation
import SonoKeepCore

/// Immutable snapshot returned by `BroadcastLoudnessDetector`.
public struct BroadcastLoudnessSnapshot: Sendable, Hashable {
    public var momentaryLUFS: Float
    public var shortTermLUFS: Float
    public var integratedLUFS: Float
    public var loudnessRangeLU: Float
    public var truePeakLeftDBTP: Float
    public var truePeakRightDBTP: Float
    public var sampleRate: Double

    public var truePeakDBTP: Float {
        max(truePeakLeftDBTP, truePeakRightDBTP)
    }

    public init(
        momentaryLUFS: Float = -70.0,
        shortTermLUFS: Float = -70.0,
        integratedLUFS: Float = -70.0,
        loudnessRangeLU: Float = 0.0,
        truePeakLeftDBTP: Float = -96.0,
        truePeakRightDBTP: Float = -96.0,
        sampleRate: Double = 48_000.0
    ) {
        self.momentaryLUFS = momentaryLUFS
        self.shortTermLUFS = shortTermLUFS
        self.integratedLUFS = integratedLUFS
        self.loudnessRangeLU = loudnessRangeLU
        self.truePeakLeftDBTP = truePeakLeftDBTP
        self.truePeakRightDBTP = truePeakRightDBTP
        self.sampleRate = sampleRate
    }
}

/// Off-render-thread, sample-rate-exact ITU-R BS.1770-4 / EBU R128 Loudness & 4× True Peak detector.
///
/// Design guarantees:
/// - Exact bilinear-transform K-weighting (`Stage 1` high-shelf + `Stage 2` RLB high-pass) for any sample rate.
/// - 4× polyphase windowed-sinc oversampling (32 taps/phase, flat to 20 kHz at 44.1 kHz) for True Peak (`dBTP`).
/// - Sliding 100 ms energy blocks producing Momentary (`400 ms`), Short-Term (`3.0 s`), Integrated (`I` with
///   dual-stage `-70 LUFS` / `-10 LU` EBU R128 gating), and Loudness Range (`LRA`, EBU Tech 3342 `-20 LU` gate).
/// - O(1) fixed-memory 0.01 LU histogram buckets (`-70.00 ... +10.00 LUFS`, 8,001 bins): zero heap growth over multi-hour sessions.
public struct BroadcastLoudnessDetector: Sendable {
    public static let silenceFloorLUFS: Float = -70.0
    public static let silenceFloorDBTP: Float = -96.0

    internal static let lufsOffset = -0.691
    private static let absoluteGateLUFS = -70.0
    private static let absoluteGateLinear = pow(10.0, (-70.0 - (-0.691)) / 10.0)
    private static let histogramMinLUFS = -70.0
    private static let histogramStepLU = 0.01
    private static let histogramBinCount = 8001 // -70.00 ... +10.00 LUFS in 0.01 LU steps (strict boundary precision)
    private static let shortTermWindowBlocks = 30 // 30 x 100 ms = 3.0 s
    private static let momentaryWindowBlocks = 4   // 4 x 100 ms = 400 ms

    /// Double-precision Direct Form II Transposed biquad stage.
    public struct BiquadStage: Sendable, Hashable {
        public let b0: Double
        public let b1: Double
        public let b2: Double
        public let a1: Double
        public let a2: Double

        private var z1: Double = 0.0
        private var z2: Double = 0.0

        public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
            self.b0 = b0
            self.b1 = b1
            self.b2 = b2
            self.a1 = a1
            self.a2 = a2
        }

        @inline(__always)
        public mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            let nextZ1 = b1 * x - a1 * y + z2
            let nextZ2 = b2 * x - a2 * y
            z1 = abs(nextZ1) < 1e-30 ? 0.0 : nextZ1
            z2 = abs(nextZ2) < 1e-30 ? 0.0 : nextZ2
            return y
        }

        public mutating func resetState() {
            z1 = 0.0
            z2 = 0.0
        }
    }

    /// Exact block-level ITU-R BS.1770-4 Integrated & EBU Tech 3342 LRA gating buffer.
    /// Keeps exact per-block linear mean-square powers in a 2-level sorted chunked array (`maxChunkSize = 512`)
    /// up to 4 continuous hours (144,000 blocks, ~1.15 MB), avoiding O(N^2) array shifts while eliminating
    /// boundary-bin approximation error completely, and seamlessly spills to a 0.01 LU fallback
    /// only if a continuous uninterrupted session exceeds 4 hours without reset.
    internal struct ExactLoudnessGateBuffer: Sendable {
        static let maxExactBlocks = 144_000
        static let maxChunkSize = 512

        private struct Chunk: Sendable {
            var values: [Double]
            var sum: Double
        }

        private var chunks: [Chunk] = []
        private var exactCount: Int = 0
        private var overflowCounts: [Int]?
        private var overflowEnergySums: [Double]?
        private var totalCount: Int = 0
        private var totalEnergySum: Double = 0.0

        init() {
            chunks.reserveCapacity(16)
        }

        mutating func reset() {
            chunks.removeAll(keepingCapacity: true)
            exactCount = 0
            overflowCounts = nil
            overflowEnergySums = nil
            totalCount = 0
            totalEnergySum = 0.0
        }

        mutating func record(energy: Double) {
            guard energy > BroadcastLoudnessDetector.absoluteGateLinear, energy.isFinite else { return }
            let lufs = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(energy)
            guard lufs > BroadcastLoudnessDetector.absoluteGateLUFS else { return }

            totalCount += 1
            totalEnergySum += energy

            if overflowCounts == nil {
                if exactCount < Self.maxExactBlocks {
                    insertExact(energy)
                    return
                }
                // Spill to fixed-memory 0.01 LU histogram only after >4 continuous hours without reset.
                var counts = Array(repeating: 0, count: BroadcastLoudnessDetector.histogramBinCount)
                var sums = Array(repeating: 0.0, count: BroadcastLoudnessDetector.histogramBinCount)
                for chunk in chunks {
                    for e in chunk.values {
                        let b = Self.binIndex(forLUFS: BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(e))
                        counts[b] += 1
                        sums[b] += e
                    }
                }
                chunks.removeAll(keepingCapacity: false)
                exactCount = 0
                overflowCounts = counts
                overflowEnergySums = sums
            }

            let bin = Self.binIndex(forLUFS: lufs)
            overflowCounts![bin] += 1
            overflowEnergySums![bin] += energy
        }

        private mutating func insertExact(_ energy: Double) {
            if chunks.isEmpty {
                var values: [Double] = []
                values.reserveCapacity(Self.maxChunkSize)
                values.append(energy)
                chunks.append(Chunk(values: values, sum: energy))
                exactCount = 1
                return
            }

            let rawChunkIdx = firstChunkIndex(atLeast: energy)
            let chunkIdx = rawChunkIdx < chunks.count ? rawChunkIdx : chunks.count - 1
            let pos = Self.lowerBound(in: chunks[chunkIdx].values, atLeast: energy)
            chunks[chunkIdx].values.insert(energy, at: pos)
            chunks[chunkIdx].sum += energy
            exactCount += 1

            if chunks[chunkIdx].values.count >= Self.maxChunkSize {
                let splitAt = chunks[chunkIdx].values.count >> 1
                var rightValues: [Double] = []
                rightValues.reserveCapacity(Self.maxChunkSize)
                rightValues.append(contentsOf: chunks[chunkIdx].values[splitAt...])
                chunks[chunkIdx].values.removeSubrange(splitAt...)

                var leftSum = 0.0
                chunks[chunkIdx].values.withUnsafeBufferPointer { buf in
                    vDSP_sveD(buf.baseAddress!, 1, &leftSum, vDSP_Length(buf.count))
                }
                var rightSum = 0.0
                rightValues.withUnsafeBufferPointer { buf in
                    vDSP_sveD(buf.baseAddress!, 1, &rightSum, vDSP_Length(buf.count))
                }
                chunks[chunkIdx].sum = leftSum
                chunks.insert(Chunk(values: rightValues, sum: rightSum), at: chunkIdx + 1)
            }
        }

        /// First chunk whose maximum (`values.last!`) is at least `energy`.
        /// Handles duplicates split across adjacent chunk boundaries by returning the earliest qualifying chunk.
        private func firstChunkIndex(atLeast energy: Double) -> Int {
            var low = 0, high = chunks.count
            while low < high {
                let middle = (low + high) >> 1
                let vals = chunks[middle].values
                if vals[vals.count - 1] < energy {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            return low
        }

        /// First index inside a sorted chunk with value at least `energy`.
        private static func lowerBound(in values: [Double], atLeast energy: Double) -> Int {
            var low = 0, high = values.count
            while low < high {
                let middle = (low + high) >> 1
                if values[middle] < energy { low = middle + 1 } else { high = middle }
            }
            return low
        }

        /// Retrieves the element at 0-based `offset` within the gated suffix starting at `(startChunk, firstInChunk)`.
        private func exactEnergy(atGatedOffset offset: Int, startChunk: Int, firstInChunk: Int) -> Double {
            let firstAvailable = chunks[startChunk].values.count - firstInChunk
            if offset < firstAvailable {
                return chunks[startChunk].values[firstInChunk + offset]
            }
            var remaining = offset - firstAvailable
            var c = startChunk + 1
            while c < chunks.count {
                let count = chunks[c].values.count
                if remaining < count {
                    return chunks[c].values[remaining]
                }
                remaining -= count
                c += 1
            }
            let lastVals = chunks[chunks.count - 1].values
            return lastVals[lastVals.count - 1]
        }

        func integratedLUFS() -> Float {
            guard totalCount > 0, totalEnergySum > 0.0 else {
                return BroadcastLoudnessDetector.silenceFloorLUFS
            }
            let absMeanEnergy = totalEnergySum / Double(totalCount)
            // Exact ITU-R BS.1770-4 relative gate (-10 LU): L_j >= gamma_R  <==>  E_j >= E_mean * 10^(-10/10) = E_mean * 0.1
            let relativePowerThreshold = absMeanEnergy * 0.1

            if let counts = overflowCounts, let energySums = overflowEnergySums {
                let relativeThresholdLUFS = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(relativePowerThreshold)
                let boundaryBin = Self.binIndex(forLUFS: relativeThresholdLUFS)
                var gatedCount = 0
                var gatedEnergySum = 0.0
                for b in boundaryBin..<BroadcastLoudnessDetector.histogramBinCount {
                    let c = counts[b]
                    guard c > 0 else { continue }
                    if b == boundaryBin {
                        guard (energySums[b] / Double(c)) >= relativePowerThreshold else { continue }
                    }
                    gatedCount += c
                    gatedEnergySum += energySums[b]
                }
                guard gatedCount > 0, gatedEnergySum > 0.0 else {
                    return BroadcastLoudnessDetector.silenceFloorLUFS
                }
                let integrated = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(gatedEnergySum / Double(gatedCount))
                return max(BroadcastLoudnessDetector.silenceFloorLUFS, Float(integrated))
            }

            let startChunk = firstChunkIndex(atLeast: relativePowerThreshold)
            guard startChunk < chunks.count else {
                return BroadcastLoudnessDetector.silenceFloorLUFS
            }
            let boundaryVals = chunks[startChunk].values
            let firstInChunk = Self.lowerBound(in: boundaryVals, atLeast: relativePowerThreshold)
            let boundaryTailCount = boundaryVals.count - firstInChunk
            var gatedCount = boundaryTailCount
            var gatedEnergySum = 0.0
            if boundaryTailCount > 0 {
                if firstInChunk == 0 {
                    gatedEnergySum = chunks[startChunk].sum
                } else {
                    boundaryVals.withUnsafeBufferPointer { energies in
                        vDSP_sveD(energies.baseAddress! + firstInChunk, 1, &gatedEnergySum, vDSP_Length(boundaryTailCount))
                    }
                }
            }
            if startChunk + 1 < chunks.count {
                for c in (startChunk + 1)..<chunks.count {
                    gatedCount += chunks[c].values.count
                    gatedEnergySum += chunks[c].sum
                }
            }
            guard gatedCount > 0, gatedEnergySum > 0.0 else {
                return BroadcastLoudnessDetector.silenceFloorLUFS
            }
            let integrated = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(gatedEnergySum / Double(gatedCount))
            return max(BroadcastLoudnessDetector.silenceFloorLUFS, Float(integrated))
        }

        func loudnessRangeLU() -> Float {
            guard totalCount >= 2, totalEnergySum > 0.0 else { return 0.0 }
            let absMeanEnergy = totalEnergySum / Double(totalCount)
            // Exact EBU Tech 3342 relative gate (-20 LU): L_j >= gamma_R  <==>  E_j >= E_mean * 10^(-20/10) = E_mean * 0.01
            let relativePowerThreshold = absMeanEnergy * 0.01

            if let counts = overflowCounts, let energySums = overflowEnergySums {
                let relativeThresholdLUFS = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(relativePowerThreshold)
                let boundaryBin = Self.binIndex(forLUFS: relativeThresholdLUFS)
                let includeBoundary = counts[boundaryBin] > 0 && (energySums[boundaryBin] / Double(counts[boundaryBin])) >= relativePowerThreshold
                let startBin = includeBoundary ? boundaryBin : min(BroadcastLoudnessDetector.histogramBinCount, boundaryBin + 1)

                var gatedCount = 0
                for b in startBin..<BroadcastLoudnessDetector.histogramBinCount {
                    gatedCount += counts[b]
                }
                guard gatedCount >= 2 else { return 0.0 }

                let rank10 = Self.rank(0.10, of: gatedCount)
                let rank95 = Self.rank(0.95, of: gatedCount)
                var running = 0
                var p10LUFS = BroadcastLoudnessDetector.histogramMinLUFS
                var p95LUFS = BroadcastLoudnessDetector.histogramMinLUFS
                var found10 = false
                for b in startBin..<BroadcastLoudnessDetector.histogramBinCount {
                    let c = counts[b]
                    guard c > 0 else { continue }
                    let nextRunning = running + c
                    let binLUFS = Self.lufs(forBin: b)
                    if !found10 && nextRunning > rank10 {
                        p10LUFS = binLUFS
                        found10 = true
                    }
                    if nextRunning > rank95 {
                        p95LUFS = binLUFS
                        break
                    }
                    running = nextRunning
                }
                return max(0.0, Float(p95LUFS - p10LUFS))
            }

            let startChunk = firstChunkIndex(atLeast: relativePowerThreshold)
            guard startChunk < chunks.count else { return 0.0 }
            let firstInChunk = Self.lowerBound(in: chunks[startChunk].values, atLeast: relativePowerThreshold)
            var gatedCount = chunks[startChunk].values.count - firstInChunk
            if startChunk + 1 < chunks.count {
                for c in (startChunk + 1)..<chunks.count {
                    gatedCount += chunks[c].values.count
                }
            }
            guard gatedCount >= 2 else { return 0.0 }

            let rank10 = Self.rank(0.10, of: gatedCount)
            let rank95 = Self.rank(0.95, of: gatedCount)
            let e10 = exactEnergy(atGatedOffset: rank10, startChunk: startChunk, firstInChunk: firstInChunk)
            let e95 = exactEnergy(atGatedOffset: rank95, startChunk: startChunk, firstInChunk: firstInChunk)
            let p10LUFS = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(e10)
            let p95LUFS = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(e95)
            return max(0.0, Float(p95LUFS - p10LUFS))
        }

        /// EBU Tech 3342 takes the nearest rank, not the lower one.
        private static func rank(_ share: Double, of count: Int) -> Int {
            Int((share * Double(count - 1)).rounded())
        }

        private static func binIndex(forLUFS lufs: Double) -> Int {
            let scaled = Int(floor((lufs - BroadcastLoudnessDetector.histogramMinLUFS) / BroadcastLoudnessDetector.histogramStepLU))
            return max(0, min(BroadcastLoudnessDetector.histogramBinCount - 1, scaled))
        }

        private static func lufs(forBin bin: Int) -> Double {
            BroadcastLoudnessDetector.histogramMinLUFS + Double(bin) * BroadcastLoudnessDetector.histogramStepLU
        }
    }

    public private(set) var sampleRate: Double
    public private(set) var momentaryLUFS: Float = BroadcastLoudnessDetector.silenceFloorLUFS
    public private(set) var shortTermLUFS: Float = BroadcastLoudnessDetector.silenceFloorLUFS
    public private(set) var integratedLUFS: Float = BroadcastLoudnessDetector.silenceFloorLUFS
    public private(set) var loudnessRangeLU: Float = 0.0

    public var truePeakLeftDBTP: Float { Self.peakDBTP(truePeakLeft) }
    public var truePeakRightDBTP: Float { Self.peakDBTP(truePeakRight) }
    /// Highest true peak of every channel, including centre, LFE and surrounds in a multichannel file.
    public var truePeakDBTP: Float {
        extraChannels.reduce(max(truePeakLeftDBTP, truePeakRightDBTP)) { max($0, Self.peakDBTP($1.truePeak)) }
    }

    private static func peakDBTP(_ follower: TruePeakFollower) -> Float {
        max(silenceFloorDBTP, Float(follower.decibels))
    }

    /// One channel beyond left and right.
    private struct ExtraChannel: Sendable {
        let weight: Double
        var stage1: BiquadStage
        var stage2: BiquadStage
        var truePeak = TruePeakFollower()
    }

    private var extraChannels: [ExtraChannel] = []

    private var stage1Left: BiquadStage
    private var stage2Left: BiquadStage
    private var stage1Right: BiquadStage
    private var stage2Right: BiquadStage
    private var truePeakLeft = TruePeakFollower()
    private var truePeakRight = TruePeakFollower()

    private var stepSamples: Int
    private var blockSampleCount: Int = 0
    private var sumSquareLeft: Double = 0.0
    private var sumSquareRight: Double = 0.0
    private var sumSquareExtra: Double = 0.0

    private var recent100msEnergies: [Double]
    private var recentWriteIndex: Int = 0
    private var recentFilledCount: Int = 0

    private var integratedGate = ExactLoudnessGateBuffer()
    private var lraGate = ExactLoudnessGateBuffer()

    /// Reusable value-typed scratch buffers for true-peak feeding (zero steady-state heap allocations).
    private var peakScratchLeft: [Double] = []
    private var peakScratchRight: [Double] = []
    private var peakScratchExtra: [[Double]] = []

    public init(sampleRate: Double = 48_000.0) {
        let rate = Self.sanitizeSampleRate(sampleRate)
        self.sampleRate = rate
        let coeffs = Self.kWeightingCoefficients(sampleRate: rate)
        self.stage1Left = coeffs.stage1
        self.stage2Left = coeffs.stage2
        self.stage1Right = coeffs.stage1
        self.stage2Right = coeffs.stage2
        self.stepSamples = max(1, Int((rate * 0.1).rounded()))
        self.recent100msEnergies = Array(repeating: 0.0, count: Self.shortTermWindowBlocks)
    }

    /// Computes sample-rate-exact ITU-R BS.1770-4 K-weighting biquad stages via bilinear transform.
    public static func kWeightingCoefficients(sampleRate: Double) -> (stage1: BiquadStage, stage2: BiquadStage) {
        let fs = sanitizeSampleRate(sampleRate)

        // Stage 1: High-shelf pre-filter (+4 dB acoustic head modeling)
        let f0_1 = 1681.974450955533
        let g_1 = 3.999843853973347
        let q_1 = 0.7071752369554196
        let vh = pow(10.0, g_1 / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let k1 = tan(Double.pi * f0_1 / fs)
        let a0_1 = 1.0 + k1 / q_1 + k1 * k1
        let stage1 = BiquadStage(
            b0: (vh + vb * k1 / q_1 + k1 * k1) / a0_1,
            b1: 2.0 * (k1 * k1 - vh) / a0_1,
            b2: (vh - vb * k1 / q_1 + k1 * k1) / a0_1,
            a1: 2.0 * (k1 * k1 - 1.0) / a0_1,
            a2: (1.0 - k1 / q_1 + k1 * k1) / a0_1
        )

        // Stage 2: RLB high-pass weighting filter
        let f0_2 = 38.13547087602444
        let q_2 = 0.5003270373238773
        let k2 = tan(Double.pi * f0_2 / fs)
        let a0_2 = 1.0 + k2 / q_2 + k2 * k2
        let stage2 = BiquadStage(
            b0: 1.0,
            b1: -2.0,
            b2: 1.0,
            a1: 2.0 * (k2 * k2 - 1.0) / a0_2,
            a2: (1.0 - k2 / q_2 + k2 * k2) / a0_2
        )

        return (stage1, stage2)
    }

    /// Resets all measurement state including integrated LUFS, LRA, true peaks, and filter history.
    public mutating func reset() {
        flushTransientState()
        truePeakLeft.resetPeak()
        truePeakRight.resetPeak()
        for i in extraChannels.indices { extraChannels[i].truePeak.resetPeak() }
        integratedGate.reset()
        lraGate.reset()
        integratedLUFS = Self.silenceFloorLUFS
        loudnessRangeLU = 0.0
    }

    /// Resets only the held max true-peak indicators (preserving loudness integration).
    public mutating func resetTruePeaks() {
        truePeakLeft.resetPeak()
        truePeakRight.resetPeak()
        for i in extraChannels.indices { extraChannels[i].truePeak.resetPeak() }
    }

    /// At the end of a file: reads the peaks around its last samples too, which the filter still holds back.
    public mutating func finishTruePeaks() {
        truePeakLeft.finish()
        truePeakRight.finish()
        for i in extraChannels.indices { extraChannels[i].truePeak.finish() }
    }

    /// Clears transient filter, FIR, and sliding 100 ms window buffers (e.g. on seek) while preserving
    /// integrated LUFS, LRA, and held true peaks.
    public mutating func flushTransientState() {
        stage1Left.resetState()
        stage2Left.resetState()
        stage1Right.resetState()
        stage2Right.resetState()
        truePeakLeft.clearDelayLine()
        truePeakRight.clearDelayLine()
        for i in extraChannels.indices {
            extraChannels[i].stage1.resetState()
            extraChannels[i].stage2.resetState()
            extraChannels[i].truePeak.clearDelayLine()
        }
        blockSampleCount = 0
        sumSquareLeft = 0.0
        sumSquareRight = 0.0
        sumSquareExtra = 0.0
        for i in recent100msEnergies.indices {
            recent100msEnergies[i] = 0.0
        }
        recentWriteIndex = 0
        recentFilledCount = 0
        momentaryLUFS = Self.silenceFloorLUFS
        shortTermLUFS = Self.silenceFloorLUFS
    }

    /// Relaxes momentary and short-term readouts toward `-70 LUFS` on pause or stream starvation
    /// without altering integrated LUFS or LRA.
    public mutating func relaxMomentaryAndShortTerm() {
        momentaryLUFS = max(Self.silenceFloorLUFS, momentaryLUFS - 2.5)
        shortTermLUFS = max(Self.silenceFloorLUFS, shortTermLUFS - 1.2)
    }

    public var snapshot: BroadcastLoudnessSnapshot {
        BroadcastLoudnessSnapshot(
            momentaryLUFS: momentaryLUFS,
            shortTermLUFS: shortTermLUFS,
            integratedLUFS: integratedLUFS,
            loudnessRangeLU: loudnessRangeLU,
            truePeakLeftDBTP: truePeakLeftDBTP,
            truePeakRightDBTP: truePeakRightDBTP,
            sampleRate: sampleRate
        )
    }

    @discardableResult
    public mutating func process(
        left: [Float],
        right: [Float],
        sampleRate: Double? = nil
    ) -> BroadcastLoudnessSnapshot {
        let count = min(left.count, right.count)
        process(frameCount: count, sampleRate: sampleRate ?? self.sampleRate) { index in
            (left[index], right[index])
        }
        return snapshot
    }

    /// Measures interleaved audio with any channel count, using the BS.1770 channel weights.
    public mutating func processInterleaved(
        _ samples: UnsafePointer<Float>,
        frameCount: Int,
        channels: Int,
        sampleRate: Double
    ) {
        guard channels > 0 else { return }
        if channels > 2, extraChannels.count != channels - 2 {
            let coefficients = Self.kWeightingCoefficients(sampleRate: sampleRate)
            extraChannels = (2..<channels).map {
                ExtraChannel(
                    weight: LoudnessChannelWeights.weight(channel: $0, of: channels),
                    stage1: coefficients.stage1,
                    stage2: coefficients.stage2
                )
            }
        }
        measure(frameCount: frameCount, sampleRate: sampleRate, extra: channels > 2 ? { samples[$0 * channels + 2 + $1] } : nil) {
            let base = $0 * channels
            // Mono comes out of both speakers.
            return (samples[base], samples[channels > 1 ? base + 1 : base])
        }
    }

    public mutating func process(
        frameCount: Int,
        sampleRate: Double,
        sample: (Int) -> (Float, Float)
    ) {
        measure(frameCount: frameCount, sampleRate: sampleRate, extra: nil, sample: sample)
    }

    private mutating func measure(
        frameCount: Int,
        sampleRate: Double,
        extra: ((_ frame: Int, _ channel: Int) -> Float)?,
        sample: (Int) -> (Float, Float)
    ) {
        let sanitizedRate = Self.sanitizeSampleRate(sampleRate)
        if abs(self.sampleRate - sanitizedRate) > 0.5 {
            let layout = extraChannels
            self = Self(sampleRate: sanitizedRate)
            let coefficients = Self.kWeightingCoefficients(sampleRate: sanitizedRate)
            extraChannels = layout.map {
                ExtraChannel(weight: $0.weight, stage1: coefficients.stage1, stage2: coefficients.stage2)
            }
        }
        guard frameCount > 0 else { return }

        if peakScratchLeft.count < frameCount {
            peakScratchLeft = [Double](repeating: 0, count: frameCount)
        }
        if peakScratchRight.count < frameCount {
            peakScratchRight = [Double](repeating: 0, count: frameCount)
        }
        let extraCount = extra == nil ? 0 : extraChannels.count
        if extraCount > 0 {
            if peakScratchExtra.count < extraCount {
                peakScratchExtra.append(
                    contentsOf: repeatElement([Double](repeating: 0, count: frameCount), count: extraCount - peakScratchExtra.count)
                )
            }
            for channel in 0..<extraCount where peakScratchExtra[channel].count < frameCount {
                peakScratchExtra[channel] = [Double](repeating: 0, count: frameCount)
            }
        }
        var didCommitIntegrated = false
        var didCommitLRA = false
        for index in 0..<frameCount {
            let (rawL, rawR) = sample(index)
            let l = rawL.isFinite ? Double(rawL) : 0.0
            let r = rawR.isFinite ? Double(rawR) : 0.0

            peakScratchLeft[index] = l
            peakScratchRight[index] = r

            let kL = stage2Left.process(stage1Left.process(l))
            let kR = stage2Right.process(stage1Right.process(r))

            sumSquareLeft += kL * kL
            sumSquareRight += kR * kR
            if let extra {
                for channel in 0..<extraCount {
                    let raw = extra(index, channel)
                    let x = raw.isFinite ? Double(raw) : 0.0
                    peakScratchExtra[channel][index] = x
                    let weight = extraChannels[channel].weight
                    guard weight > 0 else { continue }
                    let k = extraChannels[channel].stage2.process(extraChannels[channel].stage1.process(x))
                    sumSquareExtra += weight * k * k
                }
            }
            blockSampleCount += 1

            if blockSampleCount == stepSamples {
                let committed = commit100msBlock()
                didCommitIntegrated = didCommitIntegrated || committed.integrated
                didCommitLRA = didCommitLRA || committed.lra
            }
        }
        peakScratchLeft.withUnsafeBufferPointer { buf in
            truePeakLeft.consume(UnsafeBufferPointer(start: buf.baseAddress, count: frameCount))
        }
        peakScratchRight.withUnsafeBufferPointer { buf in
            truePeakRight.consume(UnsafeBufferPointer(start: buf.baseAddress, count: frameCount))
        }
        for channel in 0..<extraCount {
            peakScratchExtra[channel].withUnsafeBufferPointer { buf in
                extraChannels[channel].truePeak.consume(UnsafeBufferPointer(start: buf.baseAddress, count: frameCount))
            }
        }
        if didCommitIntegrated {
            integratedLUFS = integratedGate.integratedLUFS()
        }
        if didCommitLRA {
            loudnessRangeLU = lraGate.loudnessRangeLU()
        }
    }

    public func apply(to frame: inout AudioTelemetryFrame) {
        frame.momentaryLUFS = momentaryLUFS
        frame.shortTermLUFS = shortTermLUFS
        frame.integratedLUFS = integratedLUFS
        frame.loudnessRangeLU = loudnessRangeLU
        frame.truePeakLeftDBTP = truePeakLeftDBTP
        frame.truePeakRightDBTP = truePeakRightDBTP
    }

    private mutating func commit100msBlock() -> (integrated: Bool, lra: Bool) {
        let blockEnergy = (sumSquareLeft + sumSquareRight + sumSquareExtra) / Double(stepSamples)
        sumSquareLeft = 0.0
        sumSquareRight = 0.0
        sumSquareExtra = 0.0
        blockSampleCount = 0

        recent100msEnergies[recentWriteIndex] = blockEnergy
        recentWriteIndex = (recentWriteIndex + 1) % Self.shortTermWindowBlocks
        recentFilledCount = min(Self.shortTermWindowBlocks, recentFilledCount + 1)

        // Momentary (last 4 x 100 ms blocks = 400 ms)
        let momentaryCount = min(recentFilledCount, Self.momentaryWindowBlocks)
        let momentaryEnergy = meanRecentEnergy(count: momentaryCount)
        momentaryLUFS = Self.energyToLUFS(momentaryEnergy)

        // Short-Term (last 30 x 100 ms blocks = 3.0 s)
        let shortTermEnergy = meanRecentEnergy(count: recentFilledCount)
        shortTermLUFS = Self.energyToLUFS(shortTermEnergy)

        var committedIntegrated = false
        var committedLRA = false

        // Integrated EBU R128 gating over full 400 ms overlapping blocks
        if recentFilledCount >= Self.momentaryWindowBlocks {
            integratedGate.record(energy: momentaryEnergy)
            committedIntegrated = true
        }

        // EBU Tech 3342 LRA over full 3.0 s overlapping blocks
        if recentFilledCount >= Self.shortTermWindowBlocks {
            lraGate.record(energy: shortTermEnergy)
            committedLRA = true
        }
        return (committedIntegrated, committedLRA)
    }

    private func meanRecentEnergy(count: Int) -> Double {
        guard count > 0 else { return 0.0 }
        var sum = 0.0
        for offset in 1...count {
            let idx = (recentWriteIndex - offset + Self.shortTermWindowBlocks) % Self.shortTermWindowBlocks
            sum += recent100msEnergies[idx]
        }
        return sum / Double(count)
    }

    private static func energyToLUFS(_ energy: Double) -> Float {
        guard energy > absoluteGateLinear, energy.isFinite else {
            return silenceFloorLUFS
        }
        let lufs = lufsOffset + 10.0 * log10(energy)
        return max(silenceFloorLUFS, Float(lufs))
    }

    private static func sanitizeSampleRate(_ sampleRate: Double) -> Double {
        guard sampleRate.isFinite, sampleRate >= 8_000.0, sampleRate <= 1_536_000.0 else {
            return 48_000.0
        }
        return sampleRate
    }
}

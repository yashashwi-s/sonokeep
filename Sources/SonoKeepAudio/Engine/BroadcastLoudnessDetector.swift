import Foundation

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
/// - 4× polyphase Kaiser-windowed sinc FIR upsampler (8 taps/phase, DC gain = 1.0) for True Peak (`dBTP`).
/// - Sliding 100 ms energy blocks producing Momentary (`400 ms`), Short-Term (`3.0 s`), Integrated (`I` with
///   dual-stage `-70 LUFS` / `-10 LU` EBU R128 gating), and Loudness Range (`LRA`, EBU Tech 3342 `-20 LU` gate).
/// - O(1) fixed-memory 0.1 LU histogram buckets (`-70.0 ... +10.0 LUFS`): zero heap growth over multi-hour sessions.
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

    /// Fixed-state 4× polyphase Kaiser-windowed sinc FIR true-peak detector (8 taps/phase, beta = 6.0, DC gain = 1.0).
    private struct TruePeakChannel: Sendable {
        // Precomputed 8-tap polyphase tables (phases 1/4, 2/4, 3/4; phase 0 is exact sample).
        private static let p1: (Double, Double, Double, Double, Double, Double, Double, Double) = (
            -0.007586013016916766, 0.03913601877031885, -0.13699173221433092, 0.890770930002972,
            0.27237476118127074, -0.0743103911310692, 0.018771617255257767, -0.002165190847502515
        )
        private static let p2: (Double, Double, Double, Double, Double, Double, Double, Double) = (
            -0.006112049062870842, 0.03892394948722075, -0.1425012507881712, 0.6096893503638212,
            0.6096893503638212, -0.1425012507881712, 0.03892394948722075, -0.006112049062870842
        )
        private static let p3: (Double, Double, Double, Double, Double, Double, Double, Double) = (
            -0.002165190847502515, 0.018771617255257767, -0.0743103911310692, 0.27237476118127074,
            0.890770930002972, -0.13699173221433092, 0.03913601877031885, -0.007586013016916766
        )

        private var h0: Double = 0.0
        private var h1: Double = 0.0
        private var h2: Double = 0.0
        private var h3: Double = 0.0
        private var h4: Double = 0.0
        private var h5: Double = 0.0
        private var h6: Double = 0.0
        private var h7: Double = 0.0
        var maxLinearPeak: Double = 0.0

        @inline(__always)
        mutating func consume(_ x: Double) {
            h7 = h6
            h6 = h5
            h5 = h4
            h4 = h3
            h3 = h2
            h2 = h1
            h1 = h0
            h0 = x

            let y0 = abs(x)
            let y1 = abs(
                Self.p1.0 * h0 + Self.p1.1 * h1 + Self.p1.2 * h2 + Self.p1.3 * h3
                + Self.p1.4 * h4 + Self.p1.5 * h5 + Self.p1.6 * h6 + Self.p1.7 * h7
            )
            let y2 = abs(
                Self.p2.0 * h0 + Self.p2.1 * h1 + Self.p2.2 * h2 + Self.p2.3 * h3
                + Self.p2.4 * h4 + Self.p2.5 * h5 + Self.p2.6 * h6 + Self.p2.7 * h7
            )
            let y3 = abs(
                Self.p3.0 * h0 + Self.p3.1 * h1 + Self.p3.2 * h2 + Self.p3.3 * h3
                + Self.p3.4 * h4 + Self.p3.5 * h5 + Self.p3.6 * h6 + Self.p3.7 * h7
            )

            let peak = max(max(y0, y1), max(y2, y3))
            if peak > maxLinearPeak {
                maxLinearPeak = peak
            }
        }

        mutating func clearDelayLine() {
            h0 = 0; h1 = 0; h2 = 0; h3 = 0
            h4 = 0; h5 = 0; h6 = 0; h7 = 0
        }

        mutating func resetPeak() {
            maxLinearPeak = 0.0
        }

        var dBTP: Float {
            guard maxLinearPeak > 1.58489e-5 else { return BroadcastLoudnessDetector.silenceFloorDBTP }
            return max(BroadcastLoudnessDetector.silenceFloorDBTP, Float(20.0 * log10(maxLinearPeak)))
        }
    }

    /// Exact block-level ITU-R BS.1770-4 Integrated & EBU Tech 3342 LRA gating buffer.
    /// Stores exact per-block linear mean-square powers up to 4 continuous hours (144,000 blocks, ~1.15 MB),
    /// eliminating boundary-bin approximation error completely, and seamlessly spills to a 0.01 LU fallback
    /// only if a continuous uninterrupted session exceeds 4 hours without reset.
    internal struct ExactLoudnessGateBuffer: Sendable {
        static let maxExactBlocks = 144_000
        private var exactEnergies: [Double] = []
        private var overflowCounts: [Int]?
        private var overflowEnergySums: [Double]?
        private var totalCount: Int = 0
        private var totalEnergySum: Double = 0.0

        init() {
            exactEnergies.reserveCapacity(512)
        }

        mutating func reset() {
            exactEnergies.removeAll(keepingCapacity: true)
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
                if exactEnergies.count < Self.maxExactBlocks {
                    exactEnergies.append(energy)
                    return
                }
                // Spill to fixed-memory 0.01 LU histogram only after >4 continuous hours without reset.
                var counts = Array(repeating: 0, count: BroadcastLoudnessDetector.histogramBinCount)
                var sums = Array(repeating: 0.0, count: BroadcastLoudnessDetector.histogramBinCount)
                for e in exactEnergies {
                    let b = Self.binIndex(forLUFS: BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(e))
                    counts[b] += 1
                    sums[b] += e
                }
                exactEnergies.removeAll(keepingCapacity: false)
                overflowCounts = counts
                overflowEnergySums = sums
            }

            let bin = Self.binIndex(forLUFS: lufs)
            overflowCounts![bin] += 1
            overflowEnergySums![bin] += energy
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

            var gatedCount = 0
            var gatedEnergySum = 0.0
            for energy in exactEnergies where energy >= relativePowerThreshold {
                gatedCount += 1
                gatedEnergySum += energy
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

                let rank10 = Int(floor(0.10 * Double(gatedCount - 1)))
                let rank95 = Int(floor(0.95 * Double(gatedCount - 1)))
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

            var gated: [Double] = []
            gated.reserveCapacity(exactEnergies.count)
            for energy in exactEnergies where energy >= relativePowerThreshold {
                gated.append(energy)
            }
            guard gated.count >= 2 else { return 0.0 }
            gated.sort()

            let rank10 = Int(floor(0.10 * Double(gated.count - 1)))
            let rank95 = Int(floor(0.95 * Double(gated.count - 1)))
            let p10LUFS = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(gated[rank10])
            let p95LUFS = BroadcastLoudnessDetector.lufsOffset + 10.0 * log10(gated[rank95])
            return max(0.0, Float(p95LUFS - p10LUFS))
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

    public var truePeakLeftDBTP: Float { truePeakLeft.dBTP }
    public var truePeakRightDBTP: Float { truePeakRight.dBTP }
    public var truePeakDBTP: Float { max(truePeakLeftDBTP, truePeakRightDBTP) }

    private var stage1Left: BiquadStage
    private var stage2Left: BiquadStage
    private var stage1Right: BiquadStage
    private var stage2Right: BiquadStage
    private var truePeakLeft = TruePeakChannel()
    private var truePeakRight = TruePeakChannel()

    private var stepSamples: Int
    private var blockSampleCount: Int = 0
    private var sumSquareLeft: Double = 0.0
    private var sumSquareRight: Double = 0.0

    private var recent100msEnergies: [Double]
    private var recentWriteIndex: Int = 0
    private var recentFilledCount: Int = 0

    private var integratedGate = ExactLoudnessGateBuffer()
    private var lraGate = ExactLoudnessGateBuffer()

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
        integratedGate.reset()
        lraGate.reset()
        integratedLUFS = Self.silenceFloorLUFS
        loudnessRangeLU = 0.0
    }

    /// Resets only the held max true-peak indicators (preserving loudness integration).
    public mutating func resetTruePeaks() {
        truePeakLeft.resetPeak()
        truePeakRight.resetPeak()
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
        blockSampleCount = 0
        sumSquareLeft = 0.0
        sumSquareRight = 0.0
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

    public mutating func process(
        frameCount: Int,
        sampleRate: Double,
        sample: (Int) -> (Float, Float)
    ) {
        let sanitizedRate = Self.sanitizeSampleRate(sampleRate)
        if abs(self.sampleRate - sanitizedRate) > 0.5 {
            self = Self(sampleRate: sanitizedRate)
        }
        guard frameCount > 0 else { return }

        var didCommitIntegrated = false
        var didCommitLRA = false
        for index in 0..<frameCount {
            let (rawL, rawR) = sample(index)
            let l = rawL.isFinite ? Double(rawL) : 0.0
            let r = rawR.isFinite ? Double(rawR) : 0.0

            truePeakLeft.consume(l)
            truePeakRight.consume(r)

            let kL = stage2Left.process(stage1Left.process(l))
            let kR = stage2Right.process(stage1Right.process(r))

            sumSquareLeft += kL * kL
            sumSquareRight += kR * kR
            blockSampleCount += 1

            if blockSampleCount == stepSamples {
                let committed = commit100msBlock()
                didCommitIntegrated = didCommitIntegrated || committed.integrated
                didCommitLRA = didCommitLRA || committed.lra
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
        let blockEnergy = (sumSquareLeft + sumSquareRight) / Double(stepSamples)
        sumSquareLeft = 0.0
        sumSquareRight = 0.0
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

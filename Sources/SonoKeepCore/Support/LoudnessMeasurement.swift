import Accelerate
import Foundation

/// ITU-R BS.1770 channel weights: centre and fronts count once, surrounds +1.5 dB, the LFE not at all.
/// A mono file comes out of both speakers, so its one channel counts twice, like the same sound saved as stereo.
public enum LoudnessChannelWeights {
    public static let surround = 1.4125375446227544

    /// `channel` is the position in SonoKeep's standard SMPTE/ITU order
    /// (5.1: L R C LFE Ls Rs; 6.1: adds Cs; 7.1: adds Lrs Rrs).
    /// Per ITU-R BS.1770-4 / BS.1770-5 Table 3 & Report BS.2217, only side surrounds
    /// (azimuth 60°..120°, elevation < 30°) carry +1.5 dB; fronts, rear center (Cs),
    /// rear surrounds (Lrs/Rrs), and height channels all carry unity weight (1.0).
    public static func weight(channel: Int, of channels: Int) -> Double {
        switch channels {
        case 1: return 2
        case ...3: return 1
        case 4: return channel < 2 ? 1 : surround // L R Ls Rs
        case 5: return channel < 3 ? 1 : surround // L R C Ls Rs
        default:
            if channel == 3 { return 0 }
            return (channel == 4 || channel == 5) ? surround : 1
        }
    }
}

/// Surround is turned down before it is mixed to stereo, so that the sum of its channels never clips. Its loudness is
/// measured on the channels as they are in the file, so whoever levels loudness has to give this back.
public enum SurroundMixLevel {
    /// By how many dB the stereo mix is quieter; 0 for mono and stereo.
    public static func quieterDb(channels: Int) -> Double {
        let side = 0.5.squareRoot()
        let sum: Double
        switch channels {
        case ...2: return 0
        case 3, 4: sum = 1 + side
        case 5, 6: sum = 1 + 2 * side
        case 7: sum = 1.5 + 2 * side
        default: sum = 1 + Double(3 + (channels - 8) / 2) * side + (channels % 2 == 1 ? 0.5 : 0)
        }
        return 20 * log10(sum)
    }
}

/// How an A/B comparison brings two versions to the same loudness.
public struct LevelMatch: Sendable, Equatable {
    public let trimADb: Double
    public let trimBDb: Double

    /// `gainForB` is what B would need to match A. The louder version is always turned down instead of the quieter one
    /// up, because a boosted version can clip and then the test compares distortion.
    public init(gainForB: Double) {
        trimADb = min(0, -gainForB)
        trimBDb = min(0, gainForB)
    }

    /// For example "B −3.50 dB".
    public var label: String {
        if trimADb < -0.005 { return shownNumber("A −%.2f dB", -trimADb) }
        if trimBDb < -0.005 { return shownNumber("B −%.2f dB", -trimBDb) }
        return String(localized: "already equal")
    }
}

/// 4× oversampled peak follower for one channel, as BS.1770 Annex 2 describes. Audio arrives in blocks, so the
/// interpolation filters run through vDSP. Flat to 20 kHz at 44.1 kHz.
public struct TruePeakFollower: Sendable {
    private static let tapsPerPhase = 32

    /// Interpolation filters for the points 1/4, 2/4 and 3/4 of the way between samples. Each sums to 1.
    private static let phases: [[Double]] = {
        let taps = tapsPerPhase
        func bessel(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0, k = 1.0
            while term > 1e-14 * sum {
                term *= (x / (2 * k)) * (x / (2 * k))
                sum += term
                k += 1
            }
            return sum
        }
        let beta = 7.0
        return (1...3).map { phase in
            let fraction = Double(phase) / 4
            var h = (0..<taps).map { n -> Double in
                // Distance in samples from this tap to the interpolated point, just after the centre tap.
                let t = Double(n - (taps / 2 - 1)) - fraction
                let r = t / Double(taps / 2)
                let window = abs(r) < 1 ? bessel(beta * (1 - r * r).squareRoot()) / bessel(beta) : 0
                let sinc = abs(t) < 1e-12 ? 1 : sin(Double.pi * t) / (Double.pi * t)
                return sinc * window
            }
            let sum = h.reduce(0, +)
            for i in h.indices { h[i] /= sum }
            return h
        }
    }()

    /// Exact L1 norm upper bound (`max_p sum(|h_p|)`) across the three polyphase filters, with tiny safety margin.
    /// By Hölder's inequality, `|(h * x)[n]| <= ||h||_1 * ||x||_inf`, so quiet blocks below `peak / maxPhaseL1Norm`
    /// cannot exceed the held true peak.
    private static let maxPhaseL1Norm: Double = {
        let maxNorm = phases.map { filter in
            filter.reduce(0.0) { $0 + abs($1) }
        }.max() ?? 4.0
        return maxNorm * (1.0 + 1e-12)
    }()

    /// Zero-allocation trailing zero block for flushing the FIR filter's group delay at EOF.
    private static let flushZeros = [Double](repeating: 0.0, count: TruePeakFollower.tapsPerPhase / 2)

    /// The last `tapsPerPhase - 1` samples, so peaks between two blocks are seen too.
    private var history = [Double](repeating: 0, count: TruePeakFollower.tapsPerPhase - 1)
    /// Maximum magnitude currently held in `history`, avoiding redundant full-input scans.
    private var historyPeak = 0.0
    /// Reusable value-typed scratch buffers (zero steady-state heap allocations; CoW/Sendable safe).
    private var inputScratch: [Double] = []
    private var outputScratch: [Double] = []
    /// Highest sample or interpolated value so far, linear.
    public private(set) var peak = 0.0

    public init() {}

    public mutating func consume(_ block: [Double]) {
        block.withUnsafeBufferPointer { ptr in
            consume(ptr)
        }
    }

    public mutating func consume(_ block: UnsafeBufferPointer<Double>) {
        let count = block.count
        guard count > 0, let blockBase = block.baseAddress else { return }

        let historyLen = Self.tapsPerPhase - 1
        let points = vDSP_Length(count)
        var blockPeak = 0.0
        vDSP_maxmgvD(blockBase, 1, &blockPeak, points)

        let inputPeak = max(historyPeak, blockPeak)
        // Interpolation cannot exceed `||h||_1 * inputPeak`, so quiet blocks need no filtering.
        if inputPeak * Self.maxPhaseL1Norm > peak {
            let inputLen = historyLen + count
            if inputScratch.count < inputLen {
                inputScratch = [Double](repeating: 0.0, count: inputLen)
            }
            if outputScratch.count < count {
                outputScratch = [Double](repeating: 0.0, count: count)
            }
            inputScratch.withUnsafeMutableBufferPointer { inPtr in
                history.withUnsafeBufferPointer { hPtr in
                    inPtr.baseAddress!.update(from: hPtr.baseAddress!, count: historyLen)
                }
                (inPtr.baseAddress! + historyLen).update(from: blockBase, count: count)
            }

            inputScratch.withUnsafeBufferPointer { inPtr in
                outputScratch.withUnsafeMutableBufferPointer { outPtr in
                    let inBase = inPtr.baseAddress!
                    let outBase = outPtr.baseAddress!
                    for filter in Self.phases {
                        var phasePeak = 0.0
                        filter.withUnsafeBufferPointer { fPtr in
                            vDSP_convD(inBase, 1, fPtr.baseAddress!, 1, outBase, 1, points, vDSP_Length(filter.count))
                        }
                        vDSP_maxmgvD(outBase, 1, &phasePeak, points)
                        blockPeak = max(blockPeak, phasePeak)
                    }
                }
            }
        }
        peak = max(peak, blockPeak)

        // Update rolling 31-sample history in-place (zero heap allocations).
        history.withUnsafeMutableBufferPointer { hPtr in
            let hBase = hPtr.baseAddress!
            if count >= historyLen {
                hBase.update(from: blockBase + (count - historyLen), count: historyLen)
            } else {
                let keep = historyLen - count
                for i in 0..<keep {
                    hBase[i] = hBase[i + count]
                }
                (hBase + keep).update(from: blockBase, count: count)
            }
            var nextHistoryPeak = 0.0
            vDSP_maxmgvD(hBase, 1, &nextHistoryPeak, vDSP_Length(historyLen))
            historyPeak = nextHistoryPeak
        }
    }

    /// Flushes `tapsPerPhase / 2` trailing zeros at end-of-stream so inter-sample peaks in the
    /// final samples of a track are never missed due to the polyphase filter's group delay.
    public mutating func finish() {
        Self.flushZeros.withUnsafeBufferPointer { ptr in
            consume(ptr)
        }
    }

    /// Forgets the audio but keeps the held peak, for example after a seek.
    public mutating func clearDelayLine() {
        for i in history.indices { history[i] = 0 }
        historyPeak = 0.0
    }

    public mutating func resetPeak() {
        peak = 0
    }

    /// The peak in dBTP; −120 for silence.
    public var decibels: Double {
        peak > 1e-6 ? 20 * log10(peak) : -120
    }
}

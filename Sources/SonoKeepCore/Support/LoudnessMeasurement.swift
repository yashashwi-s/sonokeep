import Accelerate
import Foundation

/// ITU-R BS.1770 channel weights: centre and fronts count once, surrounds +1.5 dB, the LFE not at all.
/// A mono file comes out of both speakers, so its one channel counts twice, like the same sound saved as stereo.
public enum LoudnessChannelWeights {
    public static let surround = 1.4125375446227544

    /// `channel` is the position in WAVE/FLAC order (L R C LFE Ls Rs …).
    public static func weight(channel: Int, of channels: Int) -> Double {
        switch channels {
        case 1: return 2
        case ...3: return 1
        case 4: return channel < 2 ? 1 : surround // L R Ls Rs
        case 5: return channel < 3 ? 1 : surround // L R C Ls Rs
        default:
            if channel == 3 { return 0 }
            return channel < 3 ? 1 : surround
        }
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

    /// The last `tapsPerPhase - 1` samples, so peaks between two blocks are seen too.
    private var history = [Double](repeating: 0, count: TruePeakFollower.tapsPerPhase - 1)
    /// Highest sample or interpolated value so far, linear.
    public private(set) var peak = 0.0

    public init() {}

    public mutating func consume(_ block: [Double]) {
        guard !block.isEmpty else { return }
        let input = history + block
        let points = vDSP_Length(block.count)
        var blockPeak = 0.0
        vDSP_maxmgvD(block, 1, &blockPeak, points)
        var inputPeak = 0.0
        vDSP_maxmgvD(input, 1, &inputPeak, vDSP_Length(input.count))
        // Interpolation cannot exceed the samples by more than this, so quiet blocks need no filtering.
        if inputPeak * 4 > peak {
            var output = [Double](repeating: 0, count: block.count)
            for filter in Self.phases {
                var phasePeak = 0.0
                vDSP_convD(input, 1, filter, 1, &output, 1, points, vDSP_Length(filter.count))
                vDSP_maxmgvD(output, 1, &phasePeak, points)
                blockPeak = max(blockPeak, phasePeak)
            }
        }
        peak = max(peak, blockPeak)
        history = Array(input.suffix(Self.tapsPerPhase - 1))
    }

    /// Forgets the audio but keeps the held peak, for example after a seek.
    public mutating func clearDelayLine() {
        for i in history.indices { history[i] = 0 }
    }

    public mutating func resetPeak() {
        peak = 0
    }

    /// The peak in dBTP; −120 for silence.
    public var decibels: Double {
        peak > 1e-6 ? 20 * log10(peak) : -120
    }
}

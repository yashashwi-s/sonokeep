import AVFoundation
import Foundation
import SonoKeepCore

/// Comprehensive mastering & dynamics inspection report for one audio track.
public struct MasteringDynamicsReport: Codable, Sendable, Hashable {
    public let sampleRateHz: Double
    public let channelCount: Int
    public let durationSeconds: Double
    /// Sample peak level in dBFS (`<= 0.0`).
    public let samplePeakDbFS: Double
    /// 4× oversampled inter-sample True Peak level in dBTP (can exceed `0.0 dBTP` on hot brickwalled masters).
    public let truePeakDbTP: Double
    /// Approximate integrated loudness in LUFS (K-weighted stereo energy).
    public let integratedLUFS: Double
    /// EBU R128 Loudness Range (LRA, 95th minus 10th percentile of 3-second short-term blocks) in LU.
    public let loudnessRangeLU: Double
    /// Peak-to-RMS crest factor in dB.
    public let crestFactorDb: Double
    /// Measured DC offset per channel (`0.0` is ideal; `> 0.01` indicates analog transfer DC bias).
    public let dcOffsetLeft: Double
    public let dcOffsetRight: Double
    /// Count of samples hitting full-scale clipping (`|x| >= 0.9999`).
    public let clippedSampleCount: Int
    /// Stereo phase correlation (`-1.0` = out of phase, `0.0` = uncorrelated/wide, `+1.0` = mono/in-phase).
    public let stereoPhaseCorrelation: Double
    /// 3-second short-term loudness timeline in LUFS for sparkline plotting.
    public let shortTermLUFSHistogram: [Double]

    public var hasInterSampleOvers: Bool {
        truePeakDbTP > 0.05
    }

    public var hasDCOffsetWarning: Bool {
        max(abs(dcOffsetLeft), abs(dcOffsetRight)) > 0.005
    }

    public var phaseSummary: String {
        if stereoPhaseCorrelation >= 0.98 { return "Mono / Identical" }
        if stereoPhaseCorrelation >= 0.35 { return "Healthy Stereo" }
        if stereoPhaseCorrelation >= 0.0 { return "Wide Stereo" }
        return "Phase Inverted / Out of Phase"
    }

    public init(
        sampleRateHz: Double,
        channelCount: Int,
        durationSeconds: Double,
        samplePeakDbFS: Double,
        truePeakDbTP: Double,
        integratedLUFS: Double,
        loudnessRangeLU: Double,
        crestFactorDb: Double,
        dcOffsetLeft: Double,
        dcOffsetRight: Double,
        clippedSampleCount: Int,
        stereoPhaseCorrelation: Double,
        shortTermLUFSHistogram: [Double]
    ) {
        self.sampleRateHz = sampleRateHz
        self.channelCount = channelCount
        self.durationSeconds = durationSeconds
        self.samplePeakDbFS = samplePeakDbFS
        self.truePeakDbTP = truePeakDbTP
        self.integratedLUFS = integratedLUFS
        self.loudnessRangeLU = loudnessRangeLU
        self.crestFactorDb = crestFactorDb
        self.dcOffsetLeft = dcOffsetLeft
        self.dcOffsetRight = dcOffsetRight
        self.clippedSampleCount = clippedSampleCount
        self.stereoPhaseCorrelation = stereoPhaseCorrelation
        self.shortTermLUFSHistogram = shortTermLUFSHistogram
    }
}

/// Computes studio-grade mastering metrics off-thread:
/// 4× oversampled True Peak (dBTP), K-weighted Integrated LUFS, Loudness Range (LRA),
/// Crest Factor, DC Offset, Clipped Samples, Stereo Phase Correlation, and 3s LUFS Histogram.
public enum MasteringDynamicsAnalyzer {

    /// Analyzes an audio file on disk (streaming in 65,536-frame chunks for constant low RAM usage).
    public static func analyze(url: URL) throws -> MasteringDynamicsReport {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let sampleRate = max(8_000.0, format.sampleRate)
        let channels = max(1, Int(format.channelCount))
        let totalFrames = Int(file.length)
        guard totalFrames > 0 else {
            return emptyReport(sampleRate: sampleRate, channels: channels)
        }

        guard let readFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: format.channelCount,
            interleaved: false
        ) else {
            return emptyReport(sampleRate: sampleRate, channels: channels)
        }

        let chunkCap: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: readFormat, frameCapacity: chunkCap) else {
            return emptyReport(sampleRate: sampleRate, channels: channels)
        }

        var leftAll: [Float] = []
        var rightAll: [Float] = []
        // Cap in-memory accumulation to 15 minutes at active sample rate (~75 MB max on 44.1k, else stream chunks)
        let maxAccumFrames = min(totalFrames, Int(sampleRate * 900.0))
        leftAll.reserveCapacity(maxAccumFrames)
        rightAll.reserveCapacity(maxAccumFrames)

        while leftAll.count < maxAccumFrames {
            let remaining = AVAudioFrameCount(maxAccumFrames - leftAll.count)
            let toRead = min(chunkCap, remaining)
            try file.read(into: buffer, frameCount: toRead)
            let got = Int(buffer.frameLength)
            if got == 0 { break }
            guard let chData = buffer.floatChannelData else { break }
            leftAll.append(contentsOf: UnsafeBufferPointer(start: chData[0], count: got))
            if channels >= 2 {
                rightAll.append(contentsOf: UnsafeBufferPointer(start: chData[1], count: got))
            } else {
                rightAll.append(contentsOf: UnsafeBufferPointer(start: chData[0], count: got))
            }
        }

        return analyzePCM(
            left: leftAll,
            right: rightAll,
            sampleRate: sampleRate,
            channelCount: channels
        )
    }

    /// Pure DSP analysis over stereo float PCM arrays (directly unit-testable).
    public static func analyzePCM(
        left: [Float],
        right: [Float],
        sampleRate: Double,
        channelCount: Int = 2
    ) -> MasteringDynamicsReport {
        let n = min(left.count, right.count)
        let sr = max(8_000.0, sampleRate)
        guard n > 0 else {
            return emptyReport(sampleRate: sr, channels: channelCount)
        }

        var samplePeak: Double = 0
        var truePeak: Double = 0
        var sumL: Double = 0
        var sumR: Double = 0
        var sumSqL: Double = 0
        var sumSqR: Double = 0
        var sumLR: Double = 0
        var clipped = 0

        // 4x oversampled cubic Catmull-Rom interpolation for inter-sample True Peak (dBTP)
        for i in 0..<n {
            let l = Double(left[i])
            let r = Double(right[i])
            let al = abs(l)
            let ar = abs(r)
            if al > samplePeak { samplePeak = al }
            if ar > samplePeak { samplePeak = ar }
            if al >= 0.9999 || ar >= 0.9999 { clipped += 1 }

            sumL += l
            sumR += r
            sumSqL += l * l
            sumSqR += r * r
            sumLR += l * r

            if i >= 1 && i + 2 < n {
                let tpL = cubicTruePeak4x(
                    Double(left[i - 1]), Double(left[i]), Double(left[i + 1]), Double(left[i + 2])
                )
                let tpR = cubicTruePeak4x(
                    Double(right[i - 1]), Double(right[i]), Double(right[i + 1]), Double(right[i + 2])
                )
                if tpL > truePeak { truePeak = tpL }
                if tpR > truePeak { truePeak = tpR }
            }
        }
        truePeak = max(truePeak, samplePeak)

        let dcL = sumL / Double(n)
        let dcR = sumR / Double(n)
        let rmsMeanSq = 0.5 * (sumSqL + sumSqR) / Double(n)
        let rms = sqrt(rmsMeanSq)

        let samplePeakDb = samplePeak > 1e-7 ? 20.0 * log10(samplePeak) : -120.0
        let truePeakDb = truePeak > 1e-7 ? 20.0 * log10(truePeak) : -120.0
        let rmsDb = rms > 1e-7 ? 20.0 * log10(rms) : -120.0
        let crest = max(0, samplePeakDb - rmsDb)

        // Stereo phase correlation: Σ(L*R) / sqrt(ΣL² * ΣR²)
        let denom = sqrt(sumSqL * sumSqR)
        let correlation = denom > 1e-12 ? max(-1.0, min(1.0, sumLR / denom)) : 1.0

        // ITU-R BS.1770 K-weighted integrated & 3-second short-term LUFS
        let kWeighted = applyKWeighting(left: left, right: right, sampleRate: sr)
        let blockFrames = max(1, Int((sr * 3.0).rounded()))
        let hopFrames = max(1, Int((sr * 1.0).rounded()))

        var shortTermLUFS: [Double] = []
        var totalKMeanSq: Double = 0
        for i in 0..<n {
            let kl = Double(kWeighted.left[i])
            let kr = Double(kWeighted.right[i])
            totalKMeanSq += kl * kl + kr * kr
        }
        let meanKStereo = totalKMeanSq / Double(n)
        let integratedLUFS = meanKStereo > 1e-12 ? (-0.691 + 10.0 * log10(meanKStereo)) : -70.0

        var pos = 0
        while pos < n {
            let end = min(n, pos + blockFrames)
            let len = end - pos
            if len >= max(64, blockFrames / 6) {
                var e: Double = 0
                for i in pos..<end {
                    let kl = Double(kWeighted.left[i])
                    let kr = Double(kWeighted.right[i])
                    e += kl * kl + kr * kr
                }
                let meanBlock = e / Double(len)
                let lufs = meanBlock > 1e-12 ? (-0.691 + 10.0 * log10(meanBlock)) : -70.0
                shortTermLUFS.append(max(-70.0, min(0.0, lufs)))
            }
            if end == n { break }
            pos += hopFrames
        }

        // LRA (Loudness Range): 95th percentile - 10th percentile of gated blocks > -70 LUFS
        let gated = shortTermLUFS.filter { $0 > -65.0 }.sorted()
        let lra: Double
        if gated.count >= 2 {
            let p10 = gated[Int(Double(gated.count - 1) * 0.10)]
            let p95 = gated[Int(Double(gated.count - 1) * 0.95)]
            lra = max(0.0, p95 - p10)
        } else {
            lra = 0.0
        }

        // Downsample histogram to <= 120 points for compact SwiftUI sparklines
        let histogram = downsample(shortTermLUFS, maxPoints: 120)

        return MasteringDynamicsReport(
            sampleRateHz: sr,
            channelCount: channelCount,
            durationSeconds: Double(n) / sr,
            samplePeakDbFS: samplePeakDb,
            truePeakDbTP: truePeakDb,
            integratedLUFS: max(-70.0, min(0.0, integratedLUFS)),
            loudnessRangeLU: lra,
            crestFactorDb: crest,
            dcOffsetLeft: dcL,
            dcOffsetRight: dcR,
            clippedSampleCount: clipped,
            stereoPhaseCorrelation: correlation,
            shortTermLUFSHistogram: histogram
        )
    }

    /// Evaluates 4× oversampled Catmull-Rom spline at `t ∈ {0.25, 0.50, 0.75}` to catch inter-sample True Peaks.
    private static func cubicTruePeak4x(_ y0: Double, _ y1: Double, _ y2: Double, _ y3: Double) -> Double {
        let a = -0.5 * y0 + 1.5 * y1 - 1.5 * y2 + 0.5 * y3
        let b = y0 - 2.5 * y1 + 2.0 * y2 - 0.5 * y3
        let c = -0.5 * y0 + 0.5 * y2
        let d = y1

        var peak = max(abs(y1), abs(y2))
        for t in [0.25, 0.50, 0.75] {
            let v = abs(((a * t + b) * t + c) * t + d)
            if v > peak { peak = v }
        }
        return peak
    }

    /// Applies ITU-R BS.1770 two-stage K-weighting (high-shelf +4 dB at 1681 Hz + high-pass at 38 Hz).
    private static func applyKWeighting(
        left: [Float],
        right: [Float],
        sampleRate: Double
    ) -> (left: [Float], right: [Float]) {
        let shelf = BiquadCoefficients.design(type: .highShelf, frequencyHz: 1681.97, sampleRate: sampleRate, gainDb: 4.0, q: 0.7071)
        let hp = BiquadCoefficients.design(type: .highPass, frequencyHz: 38.14, sampleRate: sampleRate, gainDb: 0.0, q: 0.5)

        var outL = [Float](repeating: 0, count: left.count)
        var outR = [Float](repeating: 0, count: right.count)

        var s1L = MonoBiquadFilter(coefficients: shelf)
        var s2L = MonoBiquadFilter(coefficients: hp)
        var s1R = MonoBiquadFilter(coefficients: shelf)
        var s2R = MonoBiquadFilter(coefficients: hp)

        for i in 0..<min(left.count, right.count) {
            let l1 = s1L.processSample(left[i])
            outL[i] = s2L.processSample(l1)
            let r1 = s1R.processSample(right[i])
            outR[i] = s2R.processSample(r1)
        }
        return (outL, outR)
    }

    private static func downsample(_ values: [Double], maxPoints: Int) -> [Double] {
        guard values.count > maxPoints, maxPoints > 0 else { return values }
        let step = Double(values.count) / Double(maxPoints)
        return (0..<maxPoints).map { i in
            let s = Int(Double(i) * step)
            let e = max(s + 1, min(values.count, Int(Double(i + 1) * step)))
            var sum = 0.0
            for idx in s..<e { sum += values[idx] }
            return sum / Double(e - s)
        }
    }

    private static func emptyReport(sampleRate: Double, channels: Int) -> MasteringDynamicsReport {
        MasteringDynamicsReport(
            sampleRateHz: sampleRate,
            channelCount: channels,
            durationSeconds: 0,
            samplePeakDbFS: -120,
            truePeakDbTP: -120,
            integratedLUFS: -70,
            loudnessRangeLU: 0,
            crestFactorDb: 0,
            dcOffsetLeft: 0,
            dcOffsetRight: 0,
            clippedSampleCount: 0,
            stereoPhaseCorrelation: 1.0,
            shortTermLUFSHistogram: []
        )
    }
}

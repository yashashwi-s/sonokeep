import Foundation
import SonoKeepCore

/// Off-render-thread, sample-clocked VU and sample peak. A sine with RMS amplitude
/// 10^(-18/20) relative to a unit sample has mean absolute amplitude RMS * 2√2/π.
/// This is sample peak, without intersample reconstruction.
public struct AudioMeterDetector: Sendable {
    private static let reference = pow(10.0, -18.0 / 20) * 2 * sqrt(2.0) / Double.pi
    private static let overloadThreshold = pow(10.0, -0.1 / 20)

    private struct Coefficients: Sendable {
        let a, b, c, d: Double
        let decay: Double
        let holdFrames: Int

        init(rate: Double) {
            // Exact state transition for constant rectified input over one sample.
            let omega = 13.512
            let alpha = 0.8127 * omega
            let beta = sqrt(omega * omega - alpha * alpha)
            let damping = exp(-alpha / rate)
            let cosine = damping * cos(beta / rate)
            let sine = damping * sin(beta / rate) / beta
            a = cosine + alpha * sine
            b = sine
            c = -omega * omega * sine
            d = cosine - alpha * sine
            decay = pow(10, -1 / rate) // -20 dB per second
            holdFrames = Int(rate.rounded())
        }
    }

    private struct Channel: Sendable {
        var position = 0.0
        var velocity = 0.0
        var peak = 0.0
        var held = 0.0
        var remaining = 0
        var overload = false

        mutating func consume(_ sample: Float, _ k: Coefficients) {
            let input = sample.isFinite ? abs(Double(sample)) : 0
            let error = position - input
            position = input + k.a * error + k.b * velocity
            velocity = k.c * error + k.d * velocity

            peak = max(peak, input)
            if input >= overloadThreshold { overload = true }
            if remaining > 0 {
                remaining -= 1
            } else {
                held *= k.decay
            }
            let amplitude = min(1, input)
            if amplitude >= held && amplitude > 0 {
                held = amplitude
                remaining = k.holdFrames
            } else if held < 0.001 {
                held = 0
            }
        }

        var vu: Float { Float(20 * log10(max(0.000001, position / reference))) }
        static func db(_ peak: Double) -> Float { Float(20 * log10(min(1, max(0.001, peak)))) }

        mutating func resetPeaks() {
            peak = 0
            held = 0
            remaining = 0
            overload = false
        }
    }

    /// Most goniometer points published per analysis block.
    public static let goniometerCapacity = 64
    /// Integration time of the stereo moments behind correlation and balance.
    public static let stereoIntegrationSeconds = 0.2
    /// Mean-square level per channel (-70 dBFS RMS) below which correlation and balance read 0.
    static let stereoSilenceEnergy = 1e-7

    /// Bias-corrected exponentially weighted online mean, variance, and covariance (West's EWMA update),
    /// eliminating catastrophic `E[x²] - E[x]²` cancellation and startup bias so Pearson correlation stays exact under DC offset.
    private struct StereoField: Sendable {
        var wSum = 0.0
        var meanL = 0.0
        var meanR = 0.0
        var varL = 0.0
        var varR = 0.0
        var covLR = 0.0

        @inline(__always)
        mutating func consume(_ l: Float, _ r: Float, _ weight: Double) {
            let x = l.isFinite ? Double(l) : 0
            let y = r.isFinite ? Double(r) : 0
            wSum = (1.0 - weight) * wSum + weight
            let alpha = weight / wSum
            let dL = x - meanL
            let dR = y - meanR
            meanL += alpha * dL
            meanR += alpha * dR
            let decay = 1.0 - alpha
            varL = decay * (varL + alpha * dL * dL)
            varR = decay * (varR + alpha * dR * dR)
            covLR = decay * (covLR + alpha * dL * dR)
        }

        var isSilent: Bool { varL < stereoSilenceEnergy || varR < stereoSilenceEnergy }

        /// Centered Pearson correlation `Cov(L, R) / sqrt(Var(L) · Var(R))`, `-1...1`; 0 when either AC channel is silent.
        var correlation: Float {
            guard !isSilent else { return 0 }
            let denom = (varL * varR).squareRoot()
            guard denom > 0 else { return 0 }
            let value = covLR / denom
            return value.isFinite ? Float(min(1, max(-1, value))) : 0
        }

        /// `(R_rms - L_rms) / (R_rms + L_rms)` on centered AC energy, `-1` hard left, `+1` hard right; 0 when both are silent.
        var balance: Float {
            let vL = varL, vR = varR
            guard vL >= stereoSilenceEnergy || vR >= stereoSilenceEnergy else { return 0 }
            let l = vL.squareRoot(), r = vR.squareRoot()
            return Float(min(1, max(-1, (r - l) / (r + l))))
        }
    }

    public private(set) var sampleRate: Double
    private var coefficients: Coefficients
    private var left = Channel()
    private var right = Channel()
    private var stereo = StereoField()
    private var stereoWeight: Double
    /// Latest block's 45°-rotated mid/side points, evenly spread over the block. Capacity is reserved once.
    public private(set) var goniometerPoints: [StereoVectorPoint]

    public init(sampleRate: Double = 44_100) {
        let rate = sampleRate.isFinite && sampleRate >= 1 && sampleRate <= 100_000_000 ? sampleRate : 44_100
        self.sampleRate = rate
        coefficients = Coefficients(rate: rate)
        stereoWeight = 1 - exp(-1 / (Self.stereoIntegrationSeconds * rate))
        goniometerPoints = []
        goniometerPoints.reserveCapacity(Self.goniometerCapacity)
    }

    /// Smoothed Pearson phase correlation, `-1...1`. `+1` mono, `-1` polarity-inverted, about 0 for quadrature, 0 on silence.
    public var phaseCorrelation: Float { stereo.correlation }

    /// Normalised RMS balance, `-1...1`. Negative leans left. 0 on silence.
    public var stereoBalance: Float { stereo.balance }

    /// Decays the stereo field while no PCM arrives (paused or starved), so the scope and correlation settle to rest.
    public mutating func relaxStereoField(by factor: Double = 0.5) {
        let k = factor.isFinite ? min(1, max(0, factor)) : 0
        let ampK = k.squareRoot()
        stereo.meanL *= ampK
        stereo.meanR *= ampK
        stereo.varL *= k
        stereo.varR *= k
        stereo.covLR *= k
        let f = Float(k)
        for i in goniometerPoints.indices {
            goniometerPoints[i].x *= f
            goniometerPoints[i].y *= f
        }
        if stereo.varL < Self.stereoSilenceEnergy && stereo.varR < Self.stereoSilenceEnergy {
            goniometerPoints.removeAll(keepingCapacity: true)
            stereo.wSum = 0
            stereo.meanL = 0
            stereo.meanR = 0
        }
    }

    public mutating func resetPeaks() {
        left.resetPeaks()
        right.resetPeaks()
    }

    public var snapshot: AudioMeterSnapshot {
        var frame = AudioMeterSnapshot.silent
        frame.sampleRate = sampleRate
        apply(to: &frame)
        return frame
    }

    @discardableResult
    public mutating func process(left: [Float], right: [Float], sampleRate: Double? = nil) -> AudioMeterSnapshot {
        let count = min(left.count, right.count)
        process(frameCount: count, sampleRate: sampleRate ?? self.sampleRate) { (left[$0], right[$0]) }
        return snapshot
    }

    // The tap supplies indexed samples directly, including both halves of a wrapped ring.
    mutating func process(frameCount: Int, sampleRate: Double, sample: (Int) -> (Float, Float)) {
        if self.sampleRate != sampleRate { self = Self(sampleRate: sampleRate) }
        left.peak = 0
        right.peak = 0
        guard frameCount > 0 else { return }
        let pointCount = min(Self.goniometerCapacity, frameCount)
        var captured = 0
        var nextCapture = 0
        goniometerPoints.removeAll(keepingCapacity: true)
        for index in 0..<frameCount {
            let (l, r) = sample(index)
            left.consume(l, coefficients)
            right.consume(r, coefficients)
            stereo.consume(l, r, stereoWeight)
            if index == nextCapture && captured < pointCount {
                goniometerPoints.append(StereoVectorPoint(left: l, right: r))
                captured += 1
                nextCapture = captured * frameCount / pointCount
            }
        }
    }

    func apply(to frame: inout AudioMeterSnapshot) {
        frame.leftVU = left.vu
        frame.rightVU = right.vu
        frame.leftSamplePeakDB = Channel.db(left.peak)
        frame.rightSamplePeakDB = Channel.db(right.peak)
        frame.leftHeldSamplePeakDB = Channel.db(left.held)
        frame.rightHeldSamplePeakDB = Channel.db(right.held)
        frame.leftOverload = left.overload
        frame.rightOverload = right.overload
        frame.phaseCorrelation = stereo.correlation
        frame.stereoBalance = stereo.balance
        frame.goniometerPoints = goniometerPoints
    }
}

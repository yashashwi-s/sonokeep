import Foundation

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

    public private(set) var sampleRate: Double
    private var coefficients: Coefficients
    private var left = Channel()
    private var right = Channel()

    public init(sampleRate: Double = 44_100) {
        let rate = sampleRate.isFinite && sampleRate >= 1 && sampleRate <= 100_000_000 ? sampleRate : 44_100
        self.sampleRate = rate
        coefficients = Coefficients(rate: rate)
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
        for index in 0..<frameCount {
            let (l, r) = sample(index)
            left.consume(l, coefficients)
            right.consume(r, coefficients)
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
    }
}

import Foundation
import SonoKeepCore

public enum TriggerDetector {
    public static func crossing(_ samples: UnsafeBufferPointer<Float>, level: Float = 0,
                                hysteresis: Float = 0.005, rising: Bool = true, holdoff: Int = 0) -> Double? {
        var result: Double?
        scan(samples, level: level, hysteresis: hysteresis, rising: rising, holdoff: holdoff) {
            result = $0
            return false
        }
        return result
    }

    static func scan(_ samples: UnsafeBufferPointer<Float>, level: Float, hysteresis: Float,
                     rising: Bool, holdoff: Int, confirm: (Double) -> Bool) {
        let sign: Float = rising ? 1 : -1
        let h = abs(hysteresis)
        var armed = false
        var pending: Double?
        var next = Double(max(0, holdoff))
        guard samples.count > 1 else { return }
        for i in 1..<samples.count {
            let s0 = samples[i - 1]
            let s1 = samples[i]
            guard s0.isFinite, s1.isFinite else {
                pending = nil
                armed = false
                continue
            }
            let a = sign * (s0 - level)
            let b = sign * (s1 - level)
            if a <= -h { armed = true }
            if armed && a <= 0 && b >= 0 && b > a && pending == nil {
                pending = Double(i - 1) + Double(-a) / Double(b - a)
            }
            if b < 0 { pending = nil }
            if b >= h, let x = pending {
                if x >= next {
                    if !confirm(x) { return }
                    next = x + Double(max(1, holdoff))
                }
                pending = nil
                armed = false
            }
        }
    }
}

/// Feed overlapping windows with an absolute frame origin on the analysis worker.
struct ScopeTrigger {
    private var previous: [Float] = []
    private var last: Double?
    private var confirmations = 0
    private var waitingSince: UInt64?
    private(set) var frozen = false
    private(set) var locked = false
    private(set) var jitter: Double?
    private(set) var crossingOffset: Double?

    mutating func start(in values: [Float], origin: UInt64, width: Int,
                        sampleRate: Double, settings: BenchSettings) -> Int? {
        guard !frozen, values.count >= width, width > 1 else { return nil }
        let pre = width / 4
        var best = -Double.infinity
        var selected: Double?
        var crossings: [Double] = []
        if waitingSince == nil { waitingSince = origin }
        values.withUnsafeBufferPointer { samples in
            TriggerDetector.scan(samples, level: Float(settings.triggerLevel),
                                 hysteresis: BenchSettings.defaultTriggerHysteresis,
                                 rising: settings.triggerRising, holdoff: 0) { x in
                let offset = Int(x) - pre
                guard offset >= 0, offset + width < samples.count else { return true }
                crossings.append(x)
                let minSpace = Double(max(1, settings.triggerHoldoffSamples))
                guard Double(origin) + x >= (last ?? -minSpace) + minSpace else { return true }
                // Bound correlation cost even for dense high-frequency input.
                var xy = 0.0, xx = 0.0, yy = 0.0, sx = 0.0, sy = 0.0, n = 0.0
                let fraction = Float(x - floor(x))
                for j in stride(from: 0, to: width, by: max(1, width / 128)) {
                    let i = offset + j
                    let a = Double(samples[i] + fraction * (samples[i+1] - samples[i]))
                    let b = previous.count == width ? Double(previous[j]) : a
                    sx += a
                    sy += b
                    xx += a * a
                    yy += b * b
                    xy += a * b
                    n += 1
                }
                let power = (xx - sx * sx / n) * (yy - sy * sy / n)
                guard power > 1e-14 else { return true }
                let score = (xy - sx * sy / n) / sqrt(power)
                if score >= best - 1e-8 { best = score; selected = x }
                return true
            }
        }
        if let x = selected {
            let start = Int(x) - pre
            let fraction = Float(x - floor(x))
            confirmations = previous.count == width && best > 0.90 ? confirmations + 1 : 0
            locked = confirmations >= 3
            previous = (0..<width).map { j in
                let a = values[start + j]
                return a + fraction * (values[start + j + 1] - a)
            }
            crossingOffset = x - Double(start)
            last = Double(origin) + x
            waitingSince = origin + UInt64(values.count)
            frozen = settings.triggerMode == .single
            jitter = nil
            if locked, crossings.count >= 3 {
                let i = crossings.count - 1
                jitter = abs(crossings[i] - 2 * crossings[i - 1] + crossings[i - 2])
            }
            return start
        }
        guard settings.triggerMode == .auto,
              origin + UInt64(values.count) >= (waitingSince ?? origin) + UInt64(sampleRate * 0.15) else { return nil }
        locked = false
        confirmations = 0
        jitter = nil
        crossingOffset = nil
        return values.count - width
    }
}

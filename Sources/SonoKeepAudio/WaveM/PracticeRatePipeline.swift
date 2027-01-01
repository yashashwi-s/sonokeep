import Foundation
import Accelerate
import SonoKeepCore

/// Per-session residual. Rounding a cumulative position prevents clock drift
/// across short repeats, including when each repeat has a different rate.
public struct PracticeFrameBudget: Sendable {
    private var remainder = 0.0
    public init() {}
    public mutating func advance(sourceFrames: Int, rate: Double) -> Int {
        let exact = Double(sourceFrames) / rate + remainder
        let rounded = exact.rounded()
        remainder = exact - rounded
        return Int(rounded)
    }
}

/// Decoder-thread, centered fractional delay FIR. Future taps are held back
/// until available, so no group delay is inserted into the output timeline.
private final class PracticeSinc {
    private static let phaseCount = 1024
    let ratio: Double
    /// `phaseCount + 1` rows of 64 taps. A position between two rows blends them: taking the nearest one left noise
    /// 64 dB below a 15 kHz tone, blending leaves it about 100 dB below.
    private var table: [Float] = []
    private var left = [Float](repeating: 0, count: 31)
    private var right = [Float](repeating: 0, count: 31)
    private var phase = 31.0
    private var hasBegun = false

    init(_ ratio: Double) {
        self.ratio = ratio
        let cutoff = 0.94 / max(1, ratio)
        table.reserveCapacity(64 * (Self.phaseCount + 1))
        for p in 0...Self.phaseCount {
            var sum = 0.0
            for j in 0..<64 {
                let t = Double(j - 31) - Double(p) / Double(Self.phaseCount)
                let a = Double.pi * t
                let win = 0.42 + 0.5 * cos(a / 32) + 0.08 * cos(a / 16)
                let w = win * (t == 0 ? cutoff : sin(a * cutoff) / a)
                table.append(Float(w))
                sum += w
            }
            for j in 0..<64 { table[p * 64 + j] /= Float(sum) }
        }
    }

    /// What the filter sees beyond the first or last sample: the music turned around that sample, so that value and slope go
    /// on. Silence there was a click when the music begins or ends at full level (-22 dBFS at double speed).
    private static func continued(_ samples: ArraySlice<Float>, atEnd: Bool) -> [Float] {
        guard let first = samples.indices.first, let last = samples.indices.last else { return [] }
        return (1...33).map { step in
            atEnd ? 2 * samples[last] - samples[max(first, last - step)] : 2 * samples[first] - samples[min(last, first + step)]
        }
    }

    func feed(_ l: ArraySlice<Float>, _ r: ArraySlice<Float>, finish: Bool) -> StereoExcerpt {
        if !hasBegun, !l.isEmpty {
            hasBegun = true
            left = Self.continued(l, atEnd: false).prefix(31).reversed()
            right = Self.continued(r, atEnd: false).prefix(31).reversed()
        }
        left.append(contentsOf: l)
        right.append(contentsOf: r)
        if finish, hasBegun {
            left.append(contentsOf: Self.continued(left[...], atEnd: true))
            right.append(contentsOf: Self.continued(right[...], atEnd: true))
        }
        var a = [Float](), b = [Float]()
        table.withUnsafeBufferPointer { coefficients in
            left.withUnsafeBufferPointer { x in
                right.withUnsafeBufferPointer { y in
                    while Int(phase) + 32 < x.count {
                        let index = Int(phase)
                        let position = (phase - Double(index)) * Double(Self.phaseCount)
                        let row = min(Self.phaseCount - 1, Int(position))
                        let blend = Float(position - Double(row))
                        let taps = coefficients.baseAddress! + row * 64
                        let start = index - 31
                        var u: Float = 0, u1: Float = 0, v: Float = 0, v1: Float = 0
                        vDSP_dotpr(x.baseAddress! + start, 1, taps, 1, &u, 64)
                        vDSP_dotpr(x.baseAddress! + start, 1, taps + 64, 1, &u1, 64)
                        vDSP_dotpr(y.baseAddress! + start, 1, taps, 1, &v, 64)
                        vDSP_dotpr(y.baseAddress! + start, 1, taps + 64, 1, &v1, 64)
                        a.append(u + (u1 - u) * blend)
                        b.append(v + (v1 - v) * blend)
                        phase += ratio
                    }
                }
            }
        }
        let discard = Int(phase) - 31
        if discard > 0 {
            left.removeFirst(discard)
            right.removeFirst(discard)
            phase -= Double(discard)
        }
        return StereoExcerpt(left: a, right: b)
    }
}

public final class PracticeRatePipeline {
    public let ratios: DriveRatios
    private let sinc: PracticeSinc?
    private let stretch: PlaybackSpeedDSP
    private let sampleRate: Double
    private var budget: PracticeFrameBudget
    private var inputCount = 0
    private var emitted = 0
    private let ramp: Int
    private var pending = StereoExcerpt(left: [], right: [])

    public init(drive: PracticeDrive, sampleRate: Double, budget: PracticeFrameBudget = .init(),
                fadeBoundaries: Bool = false) throws {
        guard sampleRate.isFinite, (8000...1_536_000).contains(sampleRate) else { throw BenchError.unsupported }
        let ratios = try RehearsalMath.ratios(for: drive)
        self.ratios = ratios
        self.sampleRate = sampleRate
        self.budget = budget
        ramp = fadeBoundaries ? max(1, Int(sampleRate * 0.003)) : 0
        sinc = ratios.coupledResampleRatio == 1 ? nil : PracticeSinc(ratios.coupledResampleRatio)
        stretch = PlaybackSpeedDSP(sampleRate: sampleRate)
        try stretch.configurePracticeStretch(ratios.stretchRatio)
    }

    public var frameBudget: PracticeFrameBudget { budget }

    public func process(left: [Float], right: [Float], final: Bool = false) -> StereoExcerpt {
        process(left[...], right[...], final: final)
    }

    func process(_ l: ArraySlice<Float>, _ r: ArraySlice<Float>, final: Bool) -> StereoExcerpt {
        precondition(l.count == r.count)
        inputCount += l.count
        if ratios.isUnity && ramp == 0 {
            if final { _ = budget.advance(sourceFrames: inputCount, rate: 1.0) }
            emitted += l.count
            return StereoExcerpt(left: Array(l), right: Array(r))
        }
        var pcm = sinc?.feed(l, r, finish: final) ?? StereoExcerpt(left: Array(l), right: Array(r))
        let rate = ratios.effectiveMediaRate
        let target = final ? budget.advance(sourceFrames: inputCount, rate: rate) : Int(Double(inputCount) / rate)
        if !stretch.isIdentity {
            // Flush through the transform at the configured stretch ratio, never through raw 1x tail or zero padding.
            var a = [Float](), b = [Float]()
            if !pcm.left.isEmpty {
                _ = stretch.process(inputLeft: pcm.left, inputRight: pcm.right, inputFrames: pcm.left.count,
                                    outLeft: &a, outRight: &b)
            }
            if final {
                let remainingNeeded = max(0, (target - emitted) - pending.left.count - a.count)
                if remainingNeeded > 0 {
                    var tailL = [Float](), tailR = [Float]()
                    _ = stretch.finishPracticeStretch(
                        minimumOutputFrames: remainingNeeded,
                        outLeft: &tailL,
                        outRight: &tailR
                    )
                    a.append(contentsOf: tailL)
                    b.append(contentsOf: tailR)
                } else {
                    stretch.reset()
                }
            }
            pcm = StereoExcerpt(left: a, right: b)
        }
        pending.left.append(contentsOf: pcm.left)
        pending.right.append(contentsOf: pcm.right)
        let count = max(0, final ? target - emitted : min(target - emitted, pending.left.count - ramp))
        var a = Array(pending.left.prefix(count)), b = Array(pending.right.prefix(count))
        pending.left.removeFirst(a.count)
        pending.right.removeFirst(b.count)
        if a.count < count {
            a.append(contentsOf: repeatElement(0, count: count - a.count))
            b.append(contentsOf: repeatElement(0, count: count - b.count))
        }
        if ramp > 0 {
            for i in 0..<count {
                let distance = min(emitted + i, final ? count - 1 - i : ramp)
                if distance < ramp {
                    let gain = Float(distance) / Float(ramp)
                    a[i] *= gain
                    b[i] *= gain
                }
            }
        }
        emitted += count
        return StereoExcerpt(left: a, right: b)
    }
}

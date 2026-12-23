import Accelerate
import Foundation

/// Delay line and peak reading behind the limiter in `ReplayGainProcessor`.
///
/// Two samples just below full scale can stand for a wave that rises well above it between them: a tone at a quarter of
/// the sample rate, sampled 45° off its crest, reads 3 dB too low. The converter plays that wave, not the samples. This
/// reads the wave at three further points between every two samples (four times the sample rate, as ITU-R BS.1770 does)
/// and holds the sound back long enough for the gain to be down before the peak arrives.
///
/// Belongs to the audio thread alone. All memory is allocated once in `init`.
final class TruePeakLookahead: @unchecked Sendable {
    static let blockSize = 512
    /// Samples on each side of the point being read.
    static let reach = 24
    /// Frames the gain takes to go down ahead of a peak.
    static let attack = 32
    static let delay = attack + reach
    /// Long enough that moving between the two adds less slope than the music has.
    static let blendFrames = 128

    private static let taps = 2 * reach
    private static let phases = 3
    private static let window = attack + 1

    /// Oldest first: `delay` held frames, then the current block. Reading from the start gives the delayed sound.
    let left: UnsafeMutablePointer<Float>
    let right: UnsafeMutablePointer<Float>
    /// Highest level around each frame of the current block, `reach` frames late.
    let peaks: UnsafeMutablePointer<Float>
    private let between: UnsafeMutablePointer<Float>
    private let filters: UnsafeMutablePointer<Float>
    /// The last `attack` limiter gains and the last `window` gains that went into the average, both as rings.
    private let recentGains: UnsafeMutablePointer<Float>
    private let averaged: UnsafeMutablePointer<Float>
    private var recentIndex = 0
    private var averagedIndex = 0
    private var averagedSum = Double(TruePeakLookahead.window)
    private var heldFrames = 0

    var envelope: Float = 1
    var hold = 0
    /// 0 is the undelayed sound, `blendFrames` the delayed one.
    private(set) var blend = 0
    var isRunning: Bool { heldFrames > 0 }

    init() {
        func floats(_ count: Int, _ value: Float = 0) -> UnsafeMutablePointer<Float> {
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: count)
            pointer.initialize(repeating: value, count: count)
            return pointer
        }
        left = floats(Self.delay + Self.blockSize)
        right = floats(Self.delay + Self.blockSize)
        peaks = floats(Self.blockSize)
        between = floats(Self.blockSize)
        filters = floats(Self.phases * Self.taps)
        recentGains = floats(Self.attack, 1)
        averaged = floats(Self.window, 1)

        // Windowed sinc (Kaiser, beta 6) for the points 1/4, 2/4 and 3/4 of the way to the next sample.
        for phase in 0..<Self.phases {
            let fraction = Double(phase + 1) / Double(Self.phases + 1)
            var weights = [Double](repeating: 0, count: Self.taps)
            for tap in 0..<Self.taps {
                let distance = Double(tap - Self.reach + 1) - fraction
                let edge = distance / Double(Self.reach)
                let sinc = sin(Double.pi * distance) / (Double.pi * distance)
                weights[tap] = sinc * Self.bessel(6 * max(0, 1 - edge * edge).squareRoot())
            }
            let sum = weights.reduce(0, +)
            for tap in 0..<Self.taps { filters[phase * Self.taps + tap] = Float(weights[tap] / sum) }
        }
    }

    deinit {
        left.deallocate()
        right.deallocate()
        peaks.deallocate()
        between.deallocate()
        filters.deallocate()
        recentGains.deallocate()
        averaged.deallocate()
    }

    /// Modified Bessel function of order zero, the shape of the Kaiser window.
    private static func bessel(_ x: Double) -> Double {
        var sum = 1.0
        var term = 1.0
        for k in 1...30 {
            let factor = x / (2 * Double(k))
            term *= factor * factor
            sum += term
        }
        return sum
    }

    /// Back to the start: nothing held, no gain reduction.
    func stop() {
        guard isRunning else { return }
        left.update(repeating: 0, count: Self.delay)
        right.update(repeating: 0, count: Self.delay)
        recentGains.update(repeating: 1, count: Self.attack)
        averaged.update(repeating: 1, count: Self.window)
        averagedSum = Double(Self.window)
        recentIndex = 0
        averagedIndex = 0
        heldFrames = 0
        envelope = 1
        hold = 0
        blend = 0
    }

    /// Takes in up to `blockSize` frames and reads their peaks.
    func load(left newLeft: UnsafePointer<Float>, right newRight: UnsafePointer<Float>, count: Int) {
        (left + Self.delay).update(from: newLeft, count: count)
        (right + Self.delay).update(from: newRight, count: count)
        vDSP_vclr(peaks, 1, vDSP_Length(count))
        readPeaks(of: left, count: count)
        readPeaks(of: right, count: count)
    }

    /// Peak `i` stands for the frame that arrived `reach` frames before frame `i` of the block, and the way to the next.
    private func readPeaks(of line: UnsafeMutablePointer<Float>, count: Int) {
        let length = vDSP_Length(count)
        let centre = line + (Self.delay - Self.reach)
        vDSP_vmaxmg(peaks, 1, centre, 1, peaks, 1, length)
        for phase in 0..<Self.phases {
            vDSP_conv(
                centre - (Self.reach - 1), 1,
                filters + phase * Self.taps, 1,
                between, 1, length, vDSP_Length(Self.taps)
            )
            vDSP_vmaxmg(peaks, 1, between, 1, peaks, 1, length)
        }
    }

    /// Turns the limiter's jump at a peak into a straight line that ends `attack` frames later, when the peak leaves the
    /// delay. Every gain in the average is one the peak allows, so their mean is too.
    @inline(__always)
    func smoothedGain(_ gain: Float) -> Float {
        let lowest = min(gain, recentGains[recentIndex])
        recentGains[recentIndex] = gain
        recentIndex = recentIndex + 1 == Self.attack ? 0 : recentIndex + 1
        averagedSum += Double(lowest) - Double(averaged[averagedIndex])
        averaged[averagedIndex] = lowest
        averagedIndex = averagedIndex + 1 == Self.window ? 0 : averagedIndex + 1
        return Float(averagedSum / Double(Self.window))
    }

    /// The blend into the delayed sound starts once the delay is full.
    @inline(__always)
    func advanceBlend(towardDelay: Bool) {
        if !towardDelay {
            blend = max(0, blend - 1)
        } else if heldFrames < Self.delay {
            heldFrames += 1
        } else {
            blend = min(Self.blendFrames, blend + 1)
        }
    }

    /// Keeps the end of the block for the next one.
    func finish(count: Int) {
        left.update(from: left + count, count: Self.delay)
        right.update(from: right + count, count: Self.delay)
    }
}

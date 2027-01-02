import Foundation
import XCTest
@testable import SonoKeepAudio

/// Apple's converter, as the player uses it, against limits calculated from published numbers and not from a run:
/// - Band: 20 Hz to 20 kHz, the audio band of AES17. Below 44.1 kHz it shrinks with the rate, 20 / 44.1 of it.
/// - Level: 0.1 dB, the error EBU Tech 3341 allows a loudness meter.
/// - Everything that is not the music (distortion, noise, aliases, images): 98.1 dB below a full-scale sine, which is the
///   rounding noise of a perfect 16-bit recording, 6.02 dB x 16 + 1.76 dB.
/// - Time: the pulses stay within half a sample, the length within one.
final class ResamplingStandardTests: XCTestCase {
    private static let noiseLimit = -(20 * log10(2.0) * 16 + 10 * log10(1.5))
    private static let levelLimit = 0.1

    private static let songRates = [8_000.0, 11_025, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 384_000, 768_000]
    private static let pairs: [(from: Double, to: Double)] = {
        var pairs: [(from: Double, to: Double)] = []
        for to in [44_100.0, 48_000, 96_000, 192_000] {
            for from in songRates where from != to { pairs.append((from, to)) }
        }
        return pairs + [
            (44_100, 88_200), (44_100, 176_400), (44_100, 384_000), (44_100, 768_000), (48_000, 88_200), (48_000, 384_000),
            (48_000, 768_000), (96_000, 88_200), (192_000, 176_400), (768_000, 384_000),
        ]
    }()

    private func edge(_ rate: Double) -> Double { min(20_000, rate * 20 / 44.1) }
    private func name(_ pair: (from: Double, to: Double)) -> String { "\(pair.from / 1000) to \(pair.to / 1000) kHz" }

    /// Read in uneven portions: a sample lost or doubled between two of them would leave far more than the noise allowed.
    func testTonesUpToTheEdgeOfTheBandKeepTheirLevelAndNothingIsAdded() throws {
        for pair in Self.pairs {
            let top = edge(min(pair.from, pair.to))
            let frames = Int(6_144 * max(1, pair.from / pair.to))
            let out = try converted(
                left: tone(997, rate: pair.from, frames: frames), right: tone(top, rate: pair.from, frames: frames),
                pair, portions: [512, 64, 4_096, 37, 333]
            )
            for (samples, hz) in [(out.left, 997.0), (out.right, top)] {
                let (level, rest) = measure(samples, hz: hz, pair)
                let result = "\(name(pair)), \(hz) Hz: level off by \(level) dB, everything else \(rest) dBFS"
                XCTAssertLessThanOrEqual(abs(level), Self.levelLimit, result)
                XCTAssertLessThanOrEqual(rest, Self.noiseLimit, result)
            }
        }
    }

    /// Tones the new rate cannot hold. Left: the lowest one that would fold back into the audio band, right: one that would
    /// come back at 997 Hz.
    func testTonesAboveTheNewBandDoNotFoldBack() throws {
        var checked = 0
        for pair in Self.pairs {
            let lowest = pair.to - edge(pair.to)
            guard lowest < pair.from * 0.49 else { continue }
            let deep = pair.to - 997 < pair.from * 0.49 ? pair.to - 997 : lowest
            let frames = Int(6_144 * max(1, pair.from / pair.to))
            let out = try converted(
                left: tone(lowest, rate: pair.from, frames: frames), right: tone(deep, rate: pair.from, frames: frames), pair
            )
            for (samples, hz) in [(out.left, lowest), (out.right, deep)] {
                let (_, rest) = measure(samples, hz: nil, pair)
                XCTAssertLessThanOrEqual(rest, Self.noiseLimit, "\(name(pair)): of a tone at \(hz) Hz \(rest) dBFS is left")
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 10)
    }

    /// A pulse that begins with the first sample of the song and one that ends with the last. Each is as short as the band
    /// allows: a Gauss curve that has fallen to the noise limit at the edge of the band, and at the first and last sample.
    /// One short message at the end: the results keep only the last lines, and a message for each pair hid other failures.
    func testStartEndAndLengthAreRightToTheSample() throws {
        var wrong: [String] = []
        for pair in Self.pairs {
            let fall = (-2 * log(pow(10, Self.noiseLimit / 20))).squareRoot()
            let width = fall / (2 * .pi * edge(min(pair.from, pair.to)))
            let frames = Int(4_096 * max(1, pair.from / pair.to))
            let centres = [fall * width, Double(frames - 1) / pair.from - fall * width]
            func pulses(_ rate: Double, _ count: Int) -> [Float] {
                (0..<count).map { frame in
                    let time = Double(frame) / rate
                    let heights = centres.map { exp(-pow((time - $0) / width, 2) / 2) }
                    return Float(0.5 * (heights[0] + heights[1]))
                }
            }
            let input = pulses(pair.from, frames)
            let out = try converted(left: input, right: input, pair)
            let wantedLength = Double(frames) * pair.to / pair.from
            if abs(Double(out.left.count) - wantedLength) > 1 {
                wrong.append("\(name(pair)): \(out.left.count) samples instead of \(wantedLength)")
            }
            // Apple's converter rounds the two sides differently, by about 5e-12 where the song is silent. One step of 24 bits is
            // ten thousand times as much, and swapped or shifted sides differ by far more.
            let apart = zip(out.left, out.right).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
            if out.left.count != out.right.count || apart > 1 / 16_777_216 {
                wrong.append("\(name(pair)): left and right differ by \(apart)")
            }

            let half = out.left.count / 2
            for (place, centre, samples, first) in [
                ("start", centres[0], out.left[..<half], 0), ("end", centres[1], out.left[half...], half),
            ] {
                var energy = 0.0, moment = 0.0
                for (index, sample) in samples.enumerated() {
                    let power = Double(sample) * Double(sample)
                    energy += power
                    moment += power * Double(first + index)
                }
                // The integral of the squared curve: 0.25 x width x square root of pi.
                let level = 10 * log10(max(energy, 1e-30) / pair.to / (0.25 * width * Double.pi.squareRoot()))
                let delay = moment / max(energy, 1e-30) - centre * pair.to
                if abs(level) > Self.levelLimit || abs(delay) > 0.5 {
                    wrong.append("\(name(pair)), \(place): level off by \(level) dB, \(delay) samples late")
                }
            }
        }
        XCTAssertTrue(wrong.isEmpty, "\(wrong.count) wrong, the first: \(wrong.prefix(8).joined(separator: "; "))")
    }

    // MARK: - Helpers

    private func tone(_ hz: Double, rate: Double, frames: Int) -> [Float] {
        let step = 2 * Double.pi * hz / rate
        return (0..<frames).map { Float(0.5 * sin(step * Double($0))) }
    }

    /// Level error of a tone of -6.02 dBFS, and everything else against a full-scale sine as in AES17. The tone begins and
    /// ends at once, which is heard as a click at any rate, so the first and last third are left out.
    private func measure(_ samples: [Float], hz: Double?, _ pair: (from: Double, to: Double)) -> (level: Double, rest: Double) {
        let third = samples.count / 3
        guard third > 100 else { return (300, 300) }
        let middle = samples[third..<(2 * third)].map(Double.init)
        var a = 0.0, b = 0.0
        let step = 2 * Double.pi * (hz ?? 0) / pair.to
        if hz != nil {
            var ss = 0.0, cc = 0.0, sc = 0.0, xs = 0.0, xc = 0.0
            for (frame, x) in middle.enumerated() {
                let s = sin(step * Double(frame)), c = cos(step * Double(frame))
                ss += s * s; cc += c * c; sc += s * c; xs += x * s; xc += x * c
            }
            let determinant = ss * cc - sc * sc
            a = (xs * cc - xc * sc) / determinant
            b = (xc * ss - xs * sc) / determinant
        }
        var rest = 0.0
        for (frame, x) in middle.enumerated() {
            let other = x - a * sin(step * Double(frame)) - b * cos(step * Double(frame))
            rest += other * other
        }
        return (10 * log10(max((a * a + b * b) / 0.25, 1e-30)), 10 * log10(max(2 * rest / Double(middle.count), 1e-30)))
    }

    private func converted(
        left: [Float], right: [Float], _ pair: (from: Double, to: Double), portions: [Int] = [4_096]
    ) throws -> (left: [Float], right: [Float]) {
        let decoder = MemoryDecoder(left: left, right: right, rate: pair.from)
        let resampler = StreamingStereoResampler(inputRate: pair.from, outputRate: pair.to)
        XCTAssertTrue(resampler.usesMasteringAVAudioConverter, name(pair))
        var outLeft: [Float] = [], outRight: [Float] = []
        var round = 0
        while true {
            let count = portions[round % portions.count]
            round += 1
            var l = [Float](repeating: 0, count: count), r = l
            let read = try l.withUnsafeMutableBufferPointer { l in
                try r.withUnsafeMutableBufferPointer { r in
                    try resampler.readStereoFrames(from: decoder, left: l.baseAddress!, right: r.baseAddress!, maxOutputFrames: count)
                }
            }
            if read == 0 { return (outLeft, outRight) }
            outLeft += l[0..<read]
            outRight += r[0..<read]
        }
    }

    private final class MemoryDecoder: PCMStreamDecoder, @unchecked Sendable {
        let format: DecodedAudioFormat
        private let left: [Float], right: [Float]
        private var position = 0

        init(left: [Float], right: [Float], rate: Double) {
            self.left = left
            self.right = right
            format = DecodedAudioFormat(
                sampleRate: rate, channels: 2, bitDepth: 32, totalFrames: Int64(left.count), codecName: "PCM", decoderName: "Memory"
            )
        }

        var currentFrame: Int64 { Int64(position) }
        var isAtEnd: Bool { position >= left.count }

        func readFrames(into buffer: UnsafeMutablePointer<Float>, maxFrames: Int) -> Int {
            let count = min(maxFrames, left.count - position)
            for frame in 0..<count {
                buffer[frame * 2] = left[position + frame]
                buffer[frame * 2 + 1] = right[position + frame]
            }
            position += count
            return count
        }

        func seek(toFrame frame: Int64) { position = max(0, min(left.count, Int(frame))) }
        func close() {}
    }
}

import XCTest
@testable import Snd

/// Speed changed again and again while tones play. More rounds: SONOKEEP_SPEED_ROUNDS=2000.
final class RandomSpeedTests: XCTestCase {
    func testAnyOrderOfSpeedsPlaysWithoutAJump() {
        let rounds = ProcessInfo.processInfo.environment["SONOKEEP_SPEED_ROUNDS"].flatMap(Int.init) ?? 60
        for round in 0..<rounds {
            var dice = SeededRandom(UInt64(round))
            let sampleRate = dice.pick([44_100.0, 48_000, 96_000])
            let keepsPitch = dice.chance(50)
            let tones = (0..<3).map { _ in (hertz: Double(80 + dice.below(500)), phase: Double(dice.below(600)) / 100) }
            let source: [Float] = (0..<(Int(sampleRate) / 5 + dice.below(Int(sampleRate)))).map { frame in
                var value = 0.0
                for tone in tones { value += 0.25 * sin(2 * Double.pi * tone.hertz * Double(frame) / sampleRate + tone.phase) }
                let start = min(1, Double(frame) / 400)
                return Float(value * start * start)
            }
            // A new speed bends the wave, at most by its own slope. A jump is far larger.
            var slope: Float = 0
            for frame in 1..<source.count { slope = max(slope, abs(source[frame] - source[frame - 1])) }
            let limit = roughness(source) * 9 + slope * 3 + 0.0005

            let speed = PlaybackSpeedDSP(sampleRate: sampleRate)
            var rate = Double(50 + dice.below(150)) / 100
            speed.configure(rate: rate, preservePitch: keepsPitch, sampleRate: sampleRate)
            var heard: [Float] = [], left: [Float] = [], right: [Float] = []
            var position = 0
            var expected = 0.0
            var story = "\(Int(sampleRate)) Hz, pitch kept: \(keepsPitch), \(rate)"
            while position < source.count {
                let count = min(source.count - position, 1 + dice.below(5_000))
                source.withUnsafeBufferPointer { frames in
                    let start = frames.baseAddress! + position
                    _ = speed.process(inputLeft: start, inputRight: start, inputFrames: count, outLeft: &left, outRight: &right)
                }
                heard += left
                position += count
                expected += Double(count) / rate
                if dice.chance(20) {
                    rate = dice.chance(25) ? 1 : Double(50 + dice.below(150)) / 100
                    if speed.restarts(rate: rate, preservePitch: keepsPitch, sampleRate: sampleRate) {
                        _ = speed.flush(outLeft: &left, outRight: &right)
                        heard += left
                    }
                    speed.configure(rate: rate, preservePitch: keepsPitch, sampleRate: sampleRate)
                    story += ", from \(position): \(rate)"
                }
            }
            _ = speed.flush(outLeft: &left, outRight: &right)
            heard += left
            XCTAssertLessThan(roughness(heard), limit, "round \(round): \(story)")
            XCTAssertEqual(Double(heard.count), expected, accuracy: 0.25 * sampleRate, "round \(round): \(story)")
        }
    }

    /// The third difference: nearly nothing for low tones, as large as the jump where one is.
    private func roughness(_ samples: [Float]) -> Float {
        var most: Float = 0
        for i in 3..<max(3, samples.count) {
            most = max(most, abs(samples[i] - 3 * samples[i - 1] + 3 * samples[i - 2] - samples[i - 3]))
        }
        return most
    }
}
/// Repeatable random numbers.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ limit: Int) -> Int { limit <= 0 ? 0 : Int(next() % UInt64(limit)) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

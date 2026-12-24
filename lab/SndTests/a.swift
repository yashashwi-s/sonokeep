import XCTest
@testable import Snd

final class SpeedRandomTests: XCTestCase {
    struct Dice { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 }
        mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }; mutating func unit() -> Double { Double(next() % 1_000_000) / 1_000_000 } }
    /// Third difference: grows with a jump, tiny for low tones.
    static func rough(_ x: [Float]) -> (Float, Int) { var m: Float = 0, at = 0; if x.count > 3 { for i in 3..<x.count { let d = abs(x[i]-3*x[i-1]+3*x[i-2]-x[i-3]); if d > m { m = d; at = i } } }; return (m, at) }
    func testSpeed() {
        let rounds = Int(ProcessInfo.processInfo.environment["R"] ?? "300")!
        var bad = 0, worst: Float = 0, badLen = 0
        for round in 0..<rounds {
            var d = Dice(s: UInt64(round) &* 7919 &+ 5)
            let sr = [44100.0, 48000, 96000][d.below(3)]
            let tones = (0..<3).map { _ in (80 + d.unit() * 500, d.unit() * 6) }
            let n = Int(sr * (0.2 + d.unit() * 1.0))
            let x: [Float] = (0..<n).map { i in
                var v = 0.0
                for t in tones { v += 0.25 * sin(2 * Double.pi * t.0 * Double(i) / sr + t.1) }
                let soft: Double = min(1, Double(i) / 400)
                return Float(v * soft * soft)
            }
            let keep = d.below(2) == 0
            let dsp = PlaybackSpeedDSP(sampleRate: sr)
            var rate = 0.5 + d.unit() * 1.5; dsp.configure(rate: rate, preservePitch: keep, sampleRate: sr)
            var out: [Float] = [], l: [Float] = [], r: [Float] = [], pos = 0, expected = 0.0, joins: [Int] = [], log = "sr \(sr) keep \(keep) n \(n) r \(rate)"
            while pos < n {
                let c = min(n - pos, 1 + d.below(5000))
                x.withUnsafeBufferPointer { p in _ = dsp.process(inputLeft: p.baseAddress! + pos, inputRight: p.baseAddress! + pos, inputFrames: c, outLeft: &l, outRight: &r) }
                XCTAssertEqual(l, r); out += l; pos += c; expected += Double(c) / rate
                if d.below(6) == 0, pos < n {
                    rate = d.below(4) == 0 ? 1 : 0.5 + d.unit() * 1.5
                    let alwaysFlush = ProcessInfo.processInfo.environment["OLD"] != nil
                    if restartsHere(dsp, rate, keep, sr) || alwaysFlush { _ = dsp.flush(outLeft: &l, outRight: &r); joins.append(out.count); out += l; joins.append(out.count) }
                    log += " @\(pos)->\(rate)"
                    dsp.configure(rate: rate, preservePitch: keep, sampleRate: sr)
                }
            }
            _ = dsp.flush(outLeft: &l, outRight: &r); joins.append(out.count); out += l
            let (m, at) = Self.rough(out), limit = Self.rough(x).0 * 9 + 0.0005 + 3 * zip(x.dropFirst(), x).map { abs($0 - $1) }.max()!
            if m > limit { bad += 1; worst = max(worst, m); if bad <= 12 { print("CLICK round \(round) \(m) limit \(limit) at \(at) of \(out.count), joins \(joins.suffix(4)) \(log.suffix(120))") } }
            if abs(Double(out.count) - expected) > 0.25 * sr { badLen += 1; if badLen < 4 { print("LENGTH round \(round) \(out.count) expected \(expected) \(log)") } }
            if out.contains(where: { !$0.isFinite || abs($0) > 1.2 }) { print("RANGE round \(round)") }
        }
        print("RESULT rounds \(rounds) clicks \(bad) worst \(worst) length \(badLen)")
    }
}
private func restartsHere(_ d: PlaybackSpeedDSP, _ r: Double, _ k: Bool, _ sr: Double) -> Bool { d.restarts(rate: r, preservePitch: k, sampleRate: sr) }

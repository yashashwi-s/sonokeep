import XCTest
import SonoKeepCore
@testable import Snd
final class ChainTests: XCTestCase {
    final class Chain { let sr: Double; let rg, eq, sm, cf, nc: AnyObject; let R: ReplayGainProcessor, E: EqualizerDSP, S: StereoMatrixDSP, C: CrossfeedDSP, N: NightContourDSP
        init(_ sr: Double) { self.sr = sr; R = .init(sampleRate: sr); E = .init(sampleRate: sr); S = .init(); C = .init(sampleRate: sr); N = .init(sampleRate: sr); rg = R; eq = E; sm = S; cf = C; nc = N }
        func run(_ l: inout [Float], _ r: inout [Float], _ a: Int, _ n: Int, _ vol: Float, limited: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void) {
            l.withUnsafeMutableBufferPointer { lb in r.withUnsafeMutableBufferPointer { rb in let p = lb.baseAddress! + a, q = rb.baseAddress! + a
                R.processGainStereo(left: p, right: q, frameCount: n); E.processStereo(left: p, right: q, frameCount: n); S.processStereo(left: p, right: q, frameCount: n); C.processStereo(left: p, right: q, frameCount: n)
                R.processLimiterStereo(left: p, right: q, frameCount: n, dspActive: E.isAudioThreadActive || S.isAudioThreadActive || C.isAudioThreadActive)
                limited(p, q)
                N.processStereo(left: p, right: q, frameCount: n); for i in 0..<n { p[i] *= vol; q[i] *= vol } } } } }
    func testChain() {
        let rounds = Int(ProcessInfo.processInfo.environment["R"] ?? "100")!
        var count: [String: Int] = [:]
        func bad(_ k: String, _ t: String) { count[k, default: 0] += 1; if count[k]! <= 4 { print("CLICK \(k): \(t)") } }
        for round in 0..<rounds { var d = SeededRandom(UInt64(round)); let sr = d.pick([44100.0, 48000, 96000, 192000]); let n = 60_000
            let f = [Double(30 + d.below(200)), Double(300 + d.below(3000)), Double(4000 + d.below(9000))]; let amp = 0.33 * Double(d.below(100)) / 100 + 0.02
            let sl: [Float] = (0..<n).map { i in let t = Double(i) / sr; var v = 0.0; for h in f { v += amp * sin(2 * Double.pi * h * t) }; return Float(v) }
            let sr2: [Float] = (0..<n).map { i in let t = Double(i) / sr; var v = 0.0; for h in f { v += amp * sin(2 * Double.pi * h * t * 1.01 + 1) }; return Float(v) }
            func play(_ seed: UInt64, _ fixed: Bool) -> ([Float], [Float], Float, String) {
                var s = SeededRandom(UInt64(round) &+ 99); var b = SeededRandom(seed); let c = Chain(sr); var l = sl, r = sr2, pos = 0, top: Float = 0, vol: Float = 1, log = ""
                func change() { switch s.below(6) {
                    case 0: c.E.apply(preset: s.pick(EQPreset.builtIns), enabled: s.chance(75)); log += " eq"
                    case 1: c.S.configure(StereoMatrixSettings(isEnabled: s.chance(70), balance: Double(s.below(200) - 100) / 100, monoDownmix: s.chance(30), swapChannels: s.chance(30), invertPolarityLeft: s.chance(20), stereoWidth: Double(s.below(150)) / 100, headroomDb: -Double(s.below(12)))); log += " sm"
                    case 2: c.C.preset = s.pick([.off, .default]); log += " cf"
                    case 3: let v = Double(1 + s.below(100)) / 100; vol = Float(pow(10, -(1 - v) * 3)); var q = NightContourSettings(isEnabled: s.chance(80)); q.listeningVolumeLinear = Double(vol); q.targetTrackLUFS = -Double(s.below(36)); c.N.configure(q); log += " nc\(vol)"
                    case 4: let g = Double(s.below(24)) - 12; c.R.configure(computation: ReplayGainComputation(appliedGainDb: g, linearGain: Float(pow(10, g / 20)), sourceModeUsed: .track, peakValue: nil, wasClippingPrevented: false, usedNonReplayGainPreamp: false, isActive: abs(g) > 1e-4), preventClipping: true, sampleRate: sr); log += " rg\(g)"
                    default: c.E.preampDb = Double(s.below(18)) - 12; log += " pre" } }
                change(); if fixed { change(); change() }; c.R.resetImmediate(); c.E.resetImmediate(); c.C.resetImmediate(); c.N.resetImmediate()
                var next = fixed ? Int.max : 4096
                while pos < n { let k = min(n - pos, 1 + b.below(1024)); if pos >= next { change(); next += 5000 + s.below(9000) }
                    c.run(&l, &r, pos, k, vol) { p, q in for i in 0..<k { top = max(top, abs(p[i]), abs(q[i])) } }; pos += k }
                return (l, r, top, log) }
            let (a, a2, top, log) = play(1, true), (b, b2, _, _) = play(2, true)
            var diff: Float = 0; for i in 0..<n { diff = max(diff, abs(a[i] - b[i]), abs(a2[i] - b2[i])) }
            if diff > 1e-5 { bad("BLOCKS", "round \(round) \(diff)\(log)") }
            if a.contains(where: { !$0.isFinite }) { bad("NAN", "round \(round)\(log)") }
            let peak = max(a.map(abs).max()!, a2.map(abs).max()!); if peak > 1 { bad("OVER", "round \(round) after volume \(peak), limiter \(top)\(log)") }
            let (m, m2, _, ml) = play(3, false); let mp = max(m.map(abs).max()!, m2.map(abs).max()!)
            if m.contains(where: { !$0.isFinite }) { bad("NAN", "moving \(round)") }; if mp > 1.0 { bad("OVERMOVE", "round \(round) \(mp)\(ml)") }
            // everything off again: the samples have to be the file's own
            let c = Chain(sr); c.E.apply(preset: d.pick(EQPreset.builtIns), enabled: true); c.C.preset = .default; c.S.configure(StereoMatrixSettings(isEnabled: true, balance: 0.4)); c.N.configure(NightContourSettings(isEnabled: true, listeningVolumeLinear: 0.05))
            var l = sl, r = sr2; var pos = 0; while pos < n { if pos >= 20480, pos < 20480 + 512 { c.E.apply(preset: nil, enabled: false); c.E.isEnabled = false; c.C.preset = .off; c.S.configure(StereoMatrixSettings()); c.N.configure(NightContourSettings()) }; let k = min(512, n - pos); c.run(&l, &r, pos, k, 1) { _, _ in }; pos += k }
            if let i = (40_000..<n).first(where: { l[$0] != sl[$0] || r[$0] != sr2[$0] }) { bad("NOTEXACT", "round \(round) at \(i) \(l[i]) \(sl[i])") } }
        print("RESULT \(count) of \(rounds)") } }

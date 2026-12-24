import Foundation
import SonoKeepCore

/// Pure-Swift 64-bit psychoacoustic ear-match test signal generator.
///
/// Safety guarantees:
/// - Hard-limited to `<= -24.0 dBFS` (`maxLinear = 10^(-24/20) ≈ 0.0630957`) regardless of requested level.
/// - Every output sample is finite and strictly bounded by `abs(sample) <= Float(pow(10.0, -24.0 / 20.0))`.
/// - 25 ms raised-cosine fade-in/fade-out with exact zero endpoints prevents DAC clicks and pops.
public enum EarMatchSweepGenerator {
    /// Absolute maximum safe test signal ceiling (-24.0 dBFS).
    public static let maxSafeLevelDBFS: Double = -24.0
    /// Linear peak ceiling corresponding to -24.0 dBFS.
    public static let maxSafeLinearPeak: Double = pow(10.0, -24.0 / 20.0)
    /// Click-free raised-cosine edge ramp duration (25 ms).
    public static let fadeDurationSeconds: Double = 0.025

    /// Renders a stereo Float32 psychoacoustic test signal for `config` at `sampleRate`.
    public static func render(
        config: EarMatchProbeConfig,
        sampleRate: Double
    ) -> (left: [Float], right: [Float]) {
        let sr = (sampleRate.isFinite && sampleRate >= 8_000.0) ? min(sampleRate, 768_000.0) : 48_000.0
        let duration = (config.durationSeconds.isFinite && config.durationSeconds > 0.05)
            ? min(config.durationSeconds, 12.0)
            : 1.5
        let frameCount = max(64, Int((sr * duration).rounded()))

        // Enforce strict <= -24.0 dBFS safety ceiling regardless of caller input
        let requestedDb = config.levelDBFS.isFinite ? config.levelDBFS : Self.maxSafeLevelDBFS
        let safeCeilingDb = min(Self.maxSafeLevelDBFS, EarMatchProbeConfig.maxSafeLevelDBFS)
        let clampedDb = max(-96.0, min(requestedDb, safeCeilingDb))
        let targetLinear = min(Self.maxSafeLinearPeak, pow(10.0, clampedDb / 20.0))

        let nyquist = sr * 0.49
        let rawFreq = config.frequencyHz.isFinite ? config.frequencyHz : 1_000.0
        let safeFreq = min(max(rawFreq, 20.0), nyquist)

        // Constant-power L/R balance (-1 = full Left, 0 = unity/unity center, +1 = full Right).
        // Max channel gain is always 1.0 so balance can never boost past -24.0 dBFS.
        let bal = config.balance.isFinite ? max(-1.0, min(1.0, config.balance)) : 0.0
        let leftGain: Double = bal > 0.0 ? cos(bal * Double.pi * 0.5) : 1.0
        let rightGain: Double = bal < 0.0 ? cos((-bal) * Double.pi * 0.5) : 1.0

        let fadeFrames = min(frameCount / 2, max(1, Int((Self.fadeDurationSeconds * sr).rounded())))

        let mono: [Double]
        switch config.mode {
        case .sweptSine:
            mono = renderSweptSine(
                centerFreqHz: safeFreq,
                bandwidthOctaves: config.bandwidthOctaves,
                sampleRate: sr,
                frameCount: frameCount,
                targetLinear: targetLinear,
                nyquist: nyquist
            )

        case .narrowbandNoise:
            mono = renderNarrowbandNoise(
                centerFreqHz: safeFreq,
                bandwidthOctaves: config.bandwidthOctaves,
                sampleRate: sr,
                frameCount: frameCount,
                targetLinear: targetLinear
            )

        case .phantomCenterBalance:
            mono = renderPhantomCenterBalance(
                centerFreqHz: safeFreq,
                sampleRate: sr,
                frameCount: frameCount,
                targetLinear: targetLinear,
                nyquist: nyquist
            )

        case .bassRollOff:
            mono = renderBassRollOff(
                sampleRate: sr,
                frameCount: frameCount,
                targetLinear: targetLinear,
                nyquist: nyquist
            )
        }

        let hardCeiling = Float(Self.maxSafeLinearPeak)
        var left = [Float](repeating: 0.0, count: frameCount)
        var right = [Float](repeating: 0.0, count: frameCount)

        for i in 0..<frameCount {
            let env = raisedCosineEnvelope(index: i, totalFrames: frameCount, fadeFrames: fadeFrames)
            let s = mono[i] * env
            let lRaw = Float(s * leftGain)
            let rRaw = Float(s * rightGain)
            left[i] = lRaw.isFinite ? max(-hardCeiling, min(hardCeiling, lRaw)) : 0.0
            right[i] = rRaw.isFinite ? max(-hardCeiling, min(hardCeiling, rRaw)) : 0.0
        }

        // Exact zero endpoints guarantee click-free playback start and stop
        left[0] = 0.0
        right[0] = 0.0
        left[frameCount - 1] = 0.0
        right[frameCount - 1] = 0.0

        return (left: left, right: right)
    }

    /// Convenience wrapper producing a `StereoExcerpt` ready for isolated `PrivatePCMSource` replay.
    public static func stereoExcerpt(
        config: EarMatchProbeConfig,
        sampleRate: Double
    ) -> StereoExcerpt {
        let rendered = render(config: config, sampleRate: sampleRate)
        return StereoExcerpt(left: rendered.left, right: rendered.right)
    }

    // MARK: - Private 64-bit Signal Generators

    @inline(__always)
    private static func raisedCosineEnvelope(index: Int, totalFrames: Int, fadeFrames: Int) -> Double {
        guard fadeFrames > 0, totalFrames > 1 else { return 0.0 }
        if index == 0 || index == totalFrames - 1 {
            return 0.0
        }
        if index < fadeFrames {
            let t = Double(index) / Double(fadeFrames)
            return 0.5 * (1.0 - cos(Double.pi * t))
        }
        let distFromEnd = totalFrames - 1 - index
        if distFromEnd < fadeFrames {
            let t = Double(distFromEnd) / Double(fadeFrames)
            return 0.5 * (1.0 - cos(Double.pi * t))
        }
        return 1.0
    }

    private static func renderSweptSine(
        centerFreqHz: Double,
        bandwidthOctaves: Double,
        sampleRate: Double,
        frameCount: Int,
        targetLinear: Double,
        nyquist: Double
    ) -> [Double] {
        let bw = bandwidthOctaves.isFinite ? max(0.0, min(6.0, bandwidthOctaves)) : 0.0
        var out = [Double](repeating: 0.0, count: frameCount)
        let twoPiOverSR = 2.0 * Double.pi / sampleRate

        if bw <= 0.01 {
            var phase = 0.0
            let step = twoPiOverSR * centerFreqHz
            for i in 0..<frameCount {
                out[i] = targetLinear * sin(phase)
                phase += step
            }
            return out
        }

        let halfBW = bw * 0.5
        let f0 = max(20.0, centerFreqHz * pow(2.0, -halfBW))
        let f1 = min(nyquist, max(f0, centerFreqHz * pow(2.0, halfBW)))
        let ratio = f1 / f0
        let invSpan = 1.0 / Double(max(1, frameCount - 1))

        var phase = 0.0
        for i in 0..<frameCount {
            let frac = Double(i) * invSpan
            let instFreq = f0 * pow(ratio, frac)
            out[i] = targetLinear * sin(phase)
            phase += twoPiOverSR * instFreq
        }
        return out
    }

    private static func renderNarrowbandNoise(
        centerFreqHz: Double,
        bandwidthOctaves: Double,
        sampleRate: Double,
        frameCount: Int,
        targetLinear: Double
    ) -> [Double] {
        let bw = (bandwidthOctaves.isFinite && bandwidthOctaves > 0.01)
            ? max(0.05, min(4.0, bandwidthOctaves))
            : (1.0 / 3.0)
        let twoPowBW = pow(2.0, bw)
        // Two filters in a row are narrower than one; with this share of the Q both together are as wide as wanted.
        let twoStageShare = (2.0.squareRoot() - 1.0).squareRoot()
        let q = min(24.0, max(0.3, twoStageShare * sqrt(twoPowBW) / max(1e-4, twoPowBW - 1.0)))

        let coeffs = BiquadCoefficients.design(
            type: .bandPass,
            frequencyHz: centerFreqHz,
            sampleRate: sampleRate,
            gainDb: 0.0,
            q: q
        )
        var stage1 = MonoBiquadFilter(coefficients: coeffs)
        var stage2 = MonoBiquadFilter(coefficients: coeffs)

        // Deterministic seeded xorshift64 white noise
        let freqSalt = UInt64(bitPattern: Int64((centerFreqHz * 100.0).rounded()))
        var state: UInt64 = 0x5EED_E4A1_2026_0001 ^ (freqSalt &* 0x9E37_79B9_7F4A_7C15)
        if state == 0 { state = 0x5EED_E4A1_2026_0001 }

        @inline(__always)
        func nextWhite() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            // Map top 53 bits uniformly into [-1.0, 1.0]
            let unit = Double(state >> 11) * (1.0 / Double(UInt64(1) << 53))
            return Float(unit * 2.0 - 1.0)
        }

        // Prime both cascaded bandpass filters so capture starts in steady state
        let warmup = min(4096, max(256, Int((0.05 * sampleRate).rounded())))
        for _ in 0..<warmup {
            let x = nextWhite()
            _ = stage2.processSample(stage1.processSample(x))
        }

        var raw = [Double](repeating: 0.0, count: frameCount)
        var sumSq = 0.0
        var peak = 0.0
        for i in 0..<frameCount {
            let y = Double(stage2.processSample(stage1.processSample(nextWhite())))
            raw[i] = y
            sumSq += y * y
            let ay = abs(y)
            if ay > peak { peak = ay }
        }

        let rms = sqrt(sumSq / Double(frameCount))
        guard rms > 1e-12, peak > 1e-12 else {
            return [Double](repeating: 0.0, count: frameCount)
        }

        // RMS-normalize to match a sine at targetLinear (-3 dB crest) while never exceeding targetLinear peak
        let targetRMS = targetLinear * 0.7071067811865475
        let scale = min(targetRMS / rms, targetLinear / peak)
        for i in 0..<frameCount {
            raw[i] *= scale
        }
        return raw
    }

    private static func renderPhantomCenterBalance(
        centerFreqHz: Double,
        sampleRate: Double,
        frameCount: Int,
        targetLinear: Double,
        nyquist: Double
    ) -> [Double] {
        // Pink-weighted harmonic complex tone (fundamental + gentle octave below & above)
        // for unambiguous phantom-center L/R image localization without harshness
        let f1 = centerFreqHz
        let useSub = (f1 * 0.5) >= 40.0
        let useUpper = (f1 * 2.0) <= nyquist
        let wSub = useSub ? 0.35 : 0.0
        let wUpper = useUpper ? 0.25 : 0.0
        let norm = 1.0 / (1.0 + wSub + wUpper)

        let twoPiOverSR = 2.0 * Double.pi / sampleRate
        let step1 = twoPiOverSR * f1
        let stepSub = twoPiOverSR * (f1 * 0.5)
        let stepUpper = twoPiOverSR * (f1 * 2.0)

        var out = [Double](repeating: 0.0, count: frameCount)
        var p1 = 0.0
        var pSub = 0.0
        var pUpper = 0.0
        for i in 0..<frameCount {
            var v = sin(p1)
            if useSub { v += wSub * sin(pSub) }
            if useUpper { v += wUpper * sin(pUpper) }
            out[i] = targetLinear * norm * v
            p1 += step1
            pSub += stepSub
            pUpper += stepUpper
        }
        return out
    }

    private static func renderBassRollOff(
        sampleRate: Double,
        frameCount: Int,
        targetLinear: Double,
        nyquist: Double
    ) -> [Double] {
        let fStart = 20.0
        let fEnd = min(120.0, nyquist)
        let ratio = max(1.0, fEnd / fStart)
        let invSpan = 1.0 / Double(max(1, frameCount - 1))
        let twoPiOverSR = 2.0 * Double.pi / sampleRate

        var out = [Double](repeating: 0.0, count: frameCount)
        var phase = 0.0
        for i in 0..<frameCount {
            let frac = Double(i) * invSpan
            let instFreq = fStart * pow(ratio, frac)
            out[i] = targetLinear * sin(phase)
            phase += twoPiOverSR * instFreq
        }
        return out
    }
}

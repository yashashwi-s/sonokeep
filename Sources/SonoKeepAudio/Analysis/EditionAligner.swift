import Accelerate
import Foundation
import SonoKeepCore

/// Cross-correlates 100 Hz RMS-onset envelopes across three temporal windows using `vDSP_conv`
/// to recover time offset, linear speed drift (ppm), and peak-to-sidelobe confidence.
public enum EditionAligner {

    /// Maximum physically plausible speed drift (5% = 50,000 ppm) accepted when fitting slope across windows.
    private static let maxPlausibleDriftSlope: Double = 0.05
    /// Half-width around the main correlation peak excluded when measuring sidelobes (0.5 s).
    private static let sidelobeExclusionSeconds: Double = 0.5
    /// Minimum shared duration (seconds) required to use the three-window drift model.
    private static let threeWindowMinDurationSeconds: Double = 15.0
    /// Maximum length per correlation window (seconds) so 0.3%+ speed drift does not smear peaks.
    private static let maxWindowDurationSeconds: Double = 8.0

    private struct WindowEstimate {
        let centerTimeA: Double
        let lagSeconds: Double
        let confidence: Double
        let peakCorrelation: Double
    }

    /// Aligns two `MasterFingerprint`s using their 100 Hz alignment envelopes.
    public static func align(
        fingerprintA: MasterFingerprint,
        fingerprintB: MasterFingerprint,
        maxLagSeconds: Double = 10.0
    ) -> EditionAlignmentResult {
        align(
            envelopeA: fingerprintA.alignmentEnvelope100Hz,
            envelopeB: fingerprintB.alignmentEnvelope100Hz,
            sampleRateHz: MasterFingerprint.alignmentEnvelopeRateHz,
            maxLagSeconds: maxLagSeconds
        )
    }

    /// Aligns Edition B onto Edition A (`t_B = t_A + offsetSeconds + (speedDriftPPM * 1e-6) * t_A`).
    ///
    /// Uses normalized cross-correlation (`vDSP_conv` numerator with prefix-sum local standard deviation)
    /// across three windows (~15–25%, ~45–55%, ~75–85% of shared duration, falling back to 1 window
    /// for clips shorter than 15 s), with parabolic sub-sample peak interpolation.
    public static func align(
        envelopeA: [Float],
        envelopeB: [Float],
        sampleRateHz: Double = MasterFingerprint.alignmentEnvelopeRateHz,
        maxLagSeconds: Double = 10.0
    ) -> EditionAlignmentResult {
        let sr = (sampleRateHz.isFinite && sampleRateHz > 0) ? sampleRateHz : MasterFingerprint.alignmentEnvelopeRateHz
        let sharedCount = min(envelopeA.count, envelopeB.count)
        let minRequiredSamples = max(16, Int((sr * 1.0).rounded()))
        guard sharedCount >= minRequiredSamples else {
            return EditionAlignmentResult(offsetSeconds: 0, speedDriftPPM: 0, confidence: 0, isReliable: false)
        }

        let sharedSeconds = Double(sharedCount) / sr
        let clampedMaxLagSec = max(0.5, maxLagSeconds.isFinite ? maxLagSeconds : 10.0)
        let maxLagSamples = max(1, Int((clampedMaxLagSec * sr).rounded()))

        // Precompute Double prefix sums of B and B^2 once for O(1)-per-lag exact local normalization.
        let bCount = envelopeB.count
        var prefixSumB = [Double](repeating: 0.0, count: bCount + 1)
        var prefixSumSqB = [Double](repeating: 0.0, count: bCount + 1)
        for i in 0..<bCount {
            let v = envelopeB[i].isFinite ? Double(envelopeB[i]) : 0.0
            prefixSumB[i + 1] = prefixSumB[i] + v
            prefixSumSqB[i + 1] = prefixSumSqB[i] + v * v
        }

        // Single-window graceful fallback for clips shorter than 15 seconds.
        if sharedSeconds < threeWindowMinDurationSeconds {
            let windowLen = max(
                min(sharedCount / 2, Int((sr * 4.0).rounded())),
                min(sharedCount - 1, max(16, sharedCount / 3))
            )
            let startA = max(0, (sharedCount - windowLen) / 2)
            guard let est = correlateWindow(
                envelopeA: envelopeA,
                envelopeB: envelopeB,
                prefixSumB: prefixSumB,
                prefixSumSqB: prefixSumSqB,
                winStartA: startA,
                winLen: windowLen,
                maxLagSamples: maxLagSamples,
                sampleRateHz: sr
            ) else {
                return EditionAlignmentResult(offsetSeconds: 0, speedDriftPPM: 0, confidence: 0, isReliable: false)
            }
            return EditionAlignmentResult(
                offsetSeconds: est.lagSeconds,
                speedDriftPPM: 0.0,
                confidence: est.confidence
            )
        }

        // Three windows distributed inside the lag-safe interior so every window can search the full ±maxLag range
        // (4–6 s per window: long enough for rich transient structure on 20 s clips, short enough to avoid 0.3%+ drift smear).
        let rawWinLen = Int((0.20 * Double(sharedCount)).rounded())
        let minWinLen = Int((sr * 3.5).rounded())
        let maxWinLen = Int((sr * 6.0).rounded())
        let winLen = max(min(minWinLen, sharedCount / 3), min(maxWinLen, rawWinLen))

        let nominalStart0 = max(0, Int((0.18 * Double(sharedCount)).rounded()) - winLen / 2)
        let nominalStart2 = max(0, min(sharedCount - winLen, Int((0.82 * Double(sharedCount)).rounded()) - winLen / 2))
        let lagSafeMinStart = min(maxLagSamples, max(0, (sharedCount - winLen) / 4))
        let lagSafeMaxStart = max(lagSafeMinStart, min(sharedCount - winLen, envelopeB.count - winLen - maxLagSamples))

        let start0 = min(lagSafeMaxStart, max(nominalStart0, lagSafeMinStart))
        let start2 = max(start0, min(nominalStart2, lagSafeMaxStart))
        let start1 = (start0 + start2) / 2
        let windowStarts = [start0, start1, start2]

        var estimates: [WindowEstimate] = []
        estimates.reserveCapacity(3)

        for startA in windowStarts {
            if let est = correlateWindow(
                envelopeA: envelopeA,
                envelopeB: envelopeB,
                prefixSumB: prefixSumB,
                prefixSumSqB: prefixSumSqB,
                winStartA: startA,
                winLen: winLen,
                maxLagSamples: maxLagSamples,
                sampleRateHz: sr
            ) {
                estimates.append(est)
            }
        }

        guard !estimates.isEmpty else {
            return EditionAlignmentResult(offsetSeconds: 0, speedDriftPPM: 0, confidence: 0, isReliable: false)
        }

        let threshold = EditionAlignmentResult.reliabilityThreshold
        let reliable = estimates.filter { $0.confidence >= threshold }

        if reliable.count == 3 {
            // Fit ordinary least squares: lag(t) = offset + slope * t
            let fit = linearFit(reliable)
            let maxResidual = reliable.map { abs($0.lagSeconds - (fit.offset + fit.slope * $0.centerTimeA)) }.max() ?? 0.0
            if maxResidual <= 0.10 && abs(fit.slope) <= maxPlausibleDriftSlope {
                let sortedConf = reliable.map(\.confidence).sorted()
                let medianConf = sortedConf[1]
                return EditionAlignmentResult(
                    offsetSeconds: fit.offset,
                    speedDriftPPM: fit.slope * 1_000_000.0,
                    confidence: medianConf
                )
            }
            // One window is an outlier (e.g. repeated section or fade): select most plausible consistent pair
            if let bestPair = bestConsistentPair(from: reliable) {
                return bestPair
            }
        }

        if reliable.count == 2 {
            let e0 = reliable[0]
            let e1 = reliable[1]
            let dt = e1.centerTimeA - e0.centerTimeA
            if abs(dt) > 1e-6 {
                let slope = (e1.lagSeconds - e0.lagSeconds) / dt
                if abs(slope) <= maxPlausibleDriftSlope {
                    let offset = e0.lagSeconds - slope * e0.centerTimeA
                    let conf = min(e0.confidence, e1.confidence)
                    return EditionAlignmentResult(
                        offsetSeconds: offset,
                        speedDriftPPM: slope * 1_000_000.0,
                        confidence: conf
                    )
                }
            }
            let strongest = e0.confidence >= e1.confidence ? e0 : e1
            return EditionAlignmentResult(
                offsetSeconds: strongest.lagSeconds,
                speedDriftPPM: 0.0,
                confidence: strongest.confidence
            )
        }

        if reliable.count == 1 {
            let only = reliable[0]
            return EditionAlignmentResult(
                offsetSeconds: only.lagSeconds,
                speedDriftPPM: 0.0,
                confidence: only.confidence
            )
        }

        // No window met reliability threshold: report best candidate honestly with low confidence.
        let best = estimates.max(by: { $0.confidence < $1.confidence })!
        return EditionAlignmentResult(
            offsetSeconds: best.lagSeconds,
            speedDriftPPM: 0.0,
            confidence: best.confidence,
            isReliable: false
        )
    }

    // MARK: - Normalized Cross-Correlation via vDSP_conv

    private static func correlateWindow(
        envelopeA: [Float],
        envelopeB: [Float],
        prefixSumB: [Double],
        prefixSumSqB: [Double],
        winStartA: Int,
        winLen: Int,
        maxLagSamples: Int,
        sampleRateHz: Double
    ) -> WindowEstimate? {
        guard winLen >= 8, winStartA >= 0, winStartA + winLen <= envelopeA.count else {
            return nil
        }

        // Restrict lags so the correlated B slice lies completely within envelopeB (no zero-padding bias).
        let lagMin = max(-maxLagSamples, -winStartA)
        let lagMax = min(maxLagSamples, envelopeB.count - winLen - winStartA)
        let numLags = lagMax - lagMin + 1
        guard numLags >= 3 else { return nil }

        // Build mean-subtracted, unit-L2-norm template F from envelopeA[winStartA ..< winStartA + winLen].
        var sumA = 0.0
        for p in 0..<winLen {
            let v = envelopeA[winStartA + p]
            sumA += v.isFinite ? Double(v) : 0.0
        }
        let meanA = sumA / Double(winLen)

        var template = [Float](repeating: 0, count: winLen)
        var energyA = 0.0
        for p in 0..<winLen {
            let raw = envelopeA[winStartA + p]
            let centered = (raw.isFinite ? Double(raw) : 0.0) - meanA
            template[p] = Float(centered)
            energyA += centered * centered
        }
        guard energyA > 1e-10 else { return nil }

        let invNormA = Float(1.0 / sqrt(energyA))
        for p in 0..<winLen {
            template[p] *= invNormA
        }

        // Extract contiguous search slice from envelopeB of length (numLags + winLen - 1).
        let searchStartB = winStartA + lagMin
        let signalLen = numLags + winLen - 1
        guard searchStartB >= 0, searchStartB + signalLen <= envelopeB.count else { return nil }

        var rawCorr = [Float](repeating: 0, count: numLags)
        envelopeB.withUnsafeBufferPointer { bBuf in
            template.withUnsafeBufferPointer { fBuf in
                rawCorr.withUnsafeMutableBufferPointer { cBuf in
                    guard let bBase = bBuf.baseAddress,
                          let fBase = fBuf.baseAddress,
                          let cBase = cBuf.baseAddress else { return }
                    // Positive filter stride (+1) computes exact correlation:
                    // C[i] = sum_{p=0}^{winLen-1} B[searchStartB + i + p] * template[p]
                    vDSP_conv(
                        bBase.advanced(by: searchStartB), 1,
                        fBase, 1,
                        cBase, 1,
                        vDSP_Length(numLags),
                        vDSP_Length(winLen)
                    )
                }
            }
        }

        // Convert raw dot products to exact local Pearson correlation r(lag) in [-1, +1].
        let invWinLen = 1.0 / Double(winLen)
        var ncc = [Double](repeating: 0.0, count: numLags)
        var bestIdx = 0
        var bestVal = -Double.greatestFiniteMagnitude

        for i in 0..<numLags {
            let bStart = searchStartB + i
            let bEnd = bStart + winLen
            let sumB = prefixSumB[bEnd] - prefixSumB[bStart]
            let sumSqB = prefixSumSqB[bEnd] - prefixSumSqB[bStart]
            let varB = sumSqB - (sumB * sumB) * invWinLen
            let r: Double
            if varB > 1e-10 {
                let denom = sqrt(varB)
                let val = Double(rawCorr[i]) / denom
                r = val.isFinite ? max(-1.0, min(1.0, val)) : 0.0
            } else {
                r = 0.0
            }
            ncc[i] = r
            if r > bestVal {
                bestVal = r
                bestIdx = i
            }
        }

        guard bestVal > 0.0 else {
            let tMid = (Double(winStartA) + 0.5 * Double(winLen - 1)) / sampleRateHz
            return WindowEstimate(centerTimeA: tMid, lagSeconds: 0.0, confidence: 0.0, peakCorrelation: 0.0)
        }

        // Parabolic sub-sample peak interpolation around bestIdx.
        var subSampleDelta = 0.0
        if bestIdx > 0 && bestIdx < numLags - 1 {
            let ym = ncc[bestIdx - 1]
            let y0 = ncc[bestIdx]
            let yp = ncc[bestIdx + 1]
            let denom = ym - 2.0 * y0 + yp
            if denom < -1e-12 {
                let rawDelta = 0.5 * (ym - yp) / denom
                if rawDelta.isFinite {
                    subSampleDelta = max(-0.5, min(0.5, rawDelta))
                }
            }
        }

        let refinedLagSamples = Double(lagMin + bestIdx) + subSampleDelta
        let refinedLagSeconds = refinedLagSamples / sampleRateHz

        // Peak-to-sidelobe distinctiveness excluding ±0.5 s around the main peak:
        // confidence = bestVal * max(0, bestVal - maxPositiveSidelobe) / stdSidelobe.
        // High only when the correlation peak is both strong AND cleanly separated from the best sidelobe
        // (rejecting both uncorrelated noise and ambiguous verbatim chorus repeats).
        let excludeRadius = max(1, Int((sidelobeExclusionSeconds * sampleRateHz).rounded()))
        var maxPositiveSidelobe = 0.0
        var sidelobeSum = 0.0
        var sidelobeSumSq = 0.0
        var sidelobeCount = 0

        for i in 0..<numLags {
            if abs(i - bestIdx) <= excludeRadius { continue }
            let v = ncc[i]
            if v > maxPositiveSidelobe {
                maxPositiveSidelobe = v
            }
            sidelobeSum += v
            sidelobeSumSq += v * v
            sidelobeCount += 1
        }

        let confidence: Double
        if sidelobeCount == 0 {
            confidence = 0.0
        } else {
            let nSide = Double(sidelobeCount)
            let meanSide = sidelobeSum / nSide
            let varSide = max(0.0, sidelobeSumSq / nSide - meanSide * meanSide)
            let stdSide = max(sqrt(varSide), 1e-4)
            let margin = max(0.0, bestVal - maxPositiveSidelobe)
            confidence = min(100.0, bestVal * (margin / stdSide))
        }

        let tMid = (Double(winStartA) + 0.5 * Double(winLen - 1)) / sampleRateHz
        return WindowEstimate(
            centerTimeA: tMid,
            lagSeconds: refinedLagSeconds,
            confidence: confidence,
            peakCorrelation: bestVal
        )
    }

    private static func linearFit(_ points: [WindowEstimate]) -> (offset: Double, slope: Double) {
        let n = Double(points.count)
        let meanX = points.reduce(0.0) { $0 + $1.centerTimeA } / n
        let meanY = points.reduce(0.0) { $0 + $1.lagSeconds } / n
        var num = 0.0
        var den = 0.0
        for p in points {
            let dx = p.centerTimeA - meanX
            num += dx * (p.lagSeconds - meanY)
            den += dx * dx
        }
        guard den > 1e-12 else { return (meanY, 0.0) }
        let slope = num / den
        let offset = meanY - slope * meanX
        return (offset, slope)
    }

    private static func bestConsistentPair(from points: [WindowEstimate]) -> EditionAlignmentResult? {
        guard points.count >= 2 else { return nil }
        var bestResult: EditionAlignmentResult?
        var bestScore = -Double.greatestFiniteMagnitude

        for i in 0..<points.count {
            for j in (i + 1)..<points.count {
                let a = points[i]
                let b = points[j]
                let dt = b.centerTimeA - a.centerTimeA
                guard abs(dt) > 1e-6 else { continue }
                let slope = (b.lagSeconds - a.lagSeconds) / dt
                guard abs(slope) <= maxPlausibleDriftSlope else { continue }
                let offset = a.lagSeconds - slope * a.centerTimeA
                let conf = min(a.confidence, b.confidence)
                // Prefer high confidence and realistic low speed drift
                let score = conf - abs(slope) * 100.0
                if score > bestScore {
                    bestScore = score
                    bestResult = EditionAlignmentResult(
                        offsetSeconds: offset,
                        speedDriftPPM: slope * 1_000_000.0,
                        confidence: conf
                    )
                }
            }
        }
        return bestResult
    }
}

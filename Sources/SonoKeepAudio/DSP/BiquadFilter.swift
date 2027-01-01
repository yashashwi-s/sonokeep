import Foundation
import SonoKeepCore

/// Double-precision biquad filter coefficients normalized by `a0`.
///
/// Using `Double` precision eliminates low-frequency coefficient quantization noise
/// (e.g. 31 Hz filters running at 192 kHz / 384 kHz sample rates).
public struct BiquadCoefficients: Sendable, Equatable {
    public let b0: Double
    public let b1: Double
    public let b2: Double
    public let a1: Double
    public let a2: Double

    /// Changes nothing in the sound, with the poles of this filter: the zeros sit on them.
    var flattened: BiquadCoefficients { BiquadCoefficients(b0: 1, b1: a1, b2: a2, a1: a1, a2: a2) }

    public static let identity = BiquadCoefficients(b0: 1.0, b1: 0.0, b2: 0.0, a1: 0.0, a2: 0.0)

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    public var isIdentity: Bool {
        abs(b0 - 1.0) < 1e-12 &&
        abs(b1) < 1e-12 &&
        abs(b2) < 1e-12 &&
        abs(a1) < 1e-12 &&
        abs(a2) < 1e-12
    }

    /// Computes normalized biquad coefficients using Robert Bristow-Johnson's Audio EQ Cookbook formulas.
    public static func design(
        type: EQFilterType,
        frequencyHz: Double,
        sampleRate: Double,
        gainDb: Double = 0.0,
        q: Double = 0.7071067811865476
    ) -> BiquadCoefficients {
        guard sampleRate > 0 else { return .identity }

        let safeFreq = min(max(frequencyHz, 1.0), sampleRate * 0.495)
        let safeQ = max(q, 0.05)
        let w0 = 2.0 * Double.pi * safeFreq / sampleRate
        let cosW0 = cos(w0)
        let sinW0 = sin(w0)
        let alpha = sinW0 / (2.0 * safeQ)

        var b0: Double
        var b1: Double
        var b2: Double
        var a0: Double
        var a1: Double
        var a2: Double

        switch type {
        case .peaking:
            if abs(gainDb) < 1e-6 { return .identity }
            let A = pow(10.0, gainDb / 40.0)
            b0 = 1.0 + alpha * A
            b1 = -2.0 * cosW0
            b2 = 1.0 - alpha * A
            a0 = 1.0 + alpha / A
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha / A

        case .lowShelf:
            if abs(gainDb) < 1e-6 { return .identity }
            let A = pow(10.0, gainDb / 40.0)
            let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha
            let aPlus1 = A + 1.0
            let aMinus1 = A - 1.0
            b0 = A * (aPlus1 - aMinus1 * cosW0 + twoSqrtAAlpha)
            b1 = 2.0 * A * (aMinus1 - aPlus1 * cosW0)
            b2 = A * (aPlus1 - aMinus1 * cosW0 - twoSqrtAAlpha)
            a0 = aPlus1 + aMinus1 * cosW0 + twoSqrtAAlpha
            a1 = -2.0 * (aMinus1 + aPlus1 * cosW0)
            a2 = aPlus1 + aMinus1 * cosW0 - twoSqrtAAlpha

        case .highShelf:
            if abs(gainDb) < 1e-6 { return .identity }
            let A = pow(10.0, gainDb / 40.0)
            let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha
            let aPlus1 = A + 1.0
            let aMinus1 = A - 1.0
            b0 = A * (aPlus1 + aMinus1 * cosW0 + twoSqrtAAlpha)
            b1 = -2.0 * A * (aMinus1 + aPlus1 * cosW0)
            b2 = A * (aPlus1 + aMinus1 * cosW0 - twoSqrtAAlpha)
            a0 = aPlus1 - aMinus1 * cosW0 + twoSqrtAAlpha
            a1 = 2.0 * (aMinus1 - aPlus1 * cosW0)
            a2 = aPlus1 - aMinus1 * cosW0 - twoSqrtAAlpha

        case .lowPass:
            b0 = (1.0 - cosW0) * 0.5
            b1 = 1.0 - cosW0
            b2 = (1.0 - cosW0) * 0.5
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha

        case .highPass:
            b0 = (1.0 + cosW0) * 0.5
            b1 = -(1.0 + cosW0)
            b2 = (1.0 + cosW0) * 0.5
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha

        case .notch:
            b0 = 1.0
            b1 = -2.0 * cosW0
            b2 = 1.0
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha

        case .bandPass:
            // Constant 0 dB peak gain bandpass (Robert Bristow-Johnson Audio EQ Cookbook)
            b0 = alpha
            b1 = 0.0
            b2 = -alpha
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha

        case .allPass:
            b0 = 1.0 - alpha
            b1 = -2.0 * cosW0
            b2 = 1.0 + alpha
            a0 = 1.0 + alpha
            a1 = -2.0 * cosW0
            a2 = 1.0 - alpha
        }

        guard abs(a0) > 1e-18 else { return .identity }
        let invA0 = 1.0 / a0
        return BiquadCoefficients(
            b0: b0 * invA0,
            b1: b1 * invA0,
            b2: b2 * invA0,
            a1: a1 * invA0,
            a2: a2 * invA0
        )
    }

    /// Evaluates linear magnitude response `|H(e^{jw})|` at a given frequency.
    public func magnitudeResponse(atFrequencyHz freq: Double, sampleRate: Double) -> Double {
        guard sampleRate > 0, freq >= 0 else { return 1.0 }
        let w = 2.0 * Double.pi * freq / sampleRate
        let cosW = cos(w)
        let sinW = sin(w)
        let cos2W = cos(2.0 * w)
        let sin2W = sin(2.0 * w)

        let numRe = b0 + b1 * cosW + b2 * cos2W
        let numIm = -b1 * sinW - b2 * sin2W
        let denRe = 1.0 + a1 * cosW + a2 * cos2W
        let denIm = -a1 * sinW - a2 * sin2W

        let numMagSq = numRe * numRe + numIm * numIm
        let denMagSq = denRe * denRe + denIm * denIm
        guard denMagSq > 1e-30 else { return 1.0 }
        return sqrt(numMagSq / denMagSq)
    }

    /// Evaluates magnitude response in decibels at a given frequency.
    public func magnitudeResponseDb(atFrequencyHz freq: Double, sampleRate: Double) -> Double {
        let mag = magnitudeResponse(atFrequencyHz: freq, sampleRate: sampleRate)
        return 20.0 * log10(max(mag, 1e-12))
    }

    /// Evaluates exact complex transfer function `H(e^{jω})` returning magnitude in dB and phase in radians (`-π...π`).
    public func complexResponse(atFrequencyHz freq: Double, sampleRate: Double) -> (magnitudeDb: Double, phaseRadians: Double) {
        guard sampleRate > 0, freq >= 0 else { return (0.0, 0.0) }
        if isIdentity { return (0.0, 0.0) }
        let w = 2.0 * Double.pi * freq / sampleRate
        let cosW = cos(w)
        let sinW = sin(w)
        let cos2W = cos(2.0 * w)
        let sin2W = sin(2.0 * w)

        let numRe = b0 + b1 * cosW + b2 * cos2W
        let numIm = -b1 * sinW - b2 * sin2W
        let denRe = 1.0 + a1 * cosW + a2 * cos2W
        let denIm = -a1 * sinW - a2 * sin2W

        let numMagSq = numRe * numRe + numIm * numIm
        let denMagSq = denRe * denRe + denIm * denIm
        guard denMagSq > 1e-30 else { return (0.0, 0.0) }

        let mag = sqrt(numMagSq / denMagSq)
        let magDb = 20.0 * log10(max(mag, 1e-12))
        // arg(num / den) = atan2(numIm, numRe) - atan2(denIm, denRe)
        let phase = atan2(numIm, numRe) - atan2(denIm, denRe)
        return (magDb, phase)
    }
}

/// Direct Form II Transposed mono biquad filter with double-precision internal state.
public struct MonoBiquadFilter: Sendable {
    public var coefficients: BiquadCoefficients
    private var z1: Double = 0.0
    private var z2: Double = 0.0

    public init(coefficients: BiquadCoefficients = .identity) {
        self.coefficients = coefficients
    }

    @inline(__always)
    public mutating func processSample(_ input: Float) -> Float {
        let x = Double(input)
        let y = coefficients.b0 * x + z1
        let nz1 = coefficients.b1 * x - coefficients.a1 * y + z2
        let nz2 = coefficients.b2 * x - coefficients.a2 * y
        z1 = abs(nz1) < 1e-24 ? 0.0 : nz1
        z2 = abs(nz2) < 1e-24 ? 0.0 : nz2
        return Float(y)
    }

    public mutating func reset() {
        z1 = 0.0
        z2 = 0.0
    }
}

/// Filter memory between two blocks: too small to be heard becomes 0, because such numbers are slow to calculate with, and
/// so does "not a number" or infinity from a broken sample, which would otherwise silence all the music after it.
/// Music never comes near 120 dB above full scale; what does is a damaged sample and would roar on for seconds.
@inline(__always)
func settledFilterState(_ value: Double) -> Double {
    let size = abs(value)
    return size >= 1e-24 && size < 1e6 ? value : 0.0
}

/// Direct Form II Transposed stereo biquad filter with double-precision state and per-sample coefficient smoothing.
public struct StereoBiquadFilter: Sendable {
    private var currentCoefficients: BiquadCoefficients
    private var targetCoefficients: BiquadCoefficients
    private var deltaB0: Double = 0.0
    private var deltaB1: Double = 0.0
    private var deltaB2: Double = 0.0
    private var deltaA1: Double = 0.0
    private var deltaA2: Double = 0.0
    private var rampSamplesRemaining: Int = 0

    private var z1L: Double = 0.0
    private var z2L: Double = 0.0
    private var z1R: Double = 0.0
    private var z2R: Double = 0.0

    public var coefficients: BiquadCoefficients {
        get { targetCoefficients }
        set {
            targetCoefficients = newValue
            currentCoefficients = newValue
            rampSamplesRemaining = 0
        }
    }

    public var isSmoothing: Bool {
        rampSamplesRemaining > 0
    }

    public var activeCoefficients: BiquadCoefficients {
        currentCoefficients
    }

    public init(coefficients: BiquadCoefficients = .identity) {
        self.currentCoefficients = coefficients
        self.targetCoefficients = coefficients
    }

    public init(
        type: EQFilterType,
        frequencyHz: Double,
        sampleRate: Double,
        gainDb: Double = 0.0,
        q: Double = 0.7071067811865476
    ) {
        let designed = BiquadCoefficients.design(
            type: type,
            frequencyHz: frequencyHz,
            sampleRate: sampleRate,
            gainDb: gainDb,
            q: q
        )
        self.currentCoefficients = designed
        self.targetCoefficients = designed
    }

    /// Smoothly interpolates coefficients linearly over `rampFrames` samples to prevent clicks/pops.
    /// Convex linear interpolation between two stable 2nd-order IIR coefficient sets stays strictly inside
    /// the Jury stability triangle at every intermediate sample.
    public mutating func setTargetCoefficients(_ target: BiquadCoefficients, rampFrames: Int) {
        if rampFrames <= 1 || target == currentCoefficients {
            targetCoefficients = target
            currentCoefficients = target
            rampSamplesRemaining = 0
            return
        }
        targetCoefficients = target
        let inv = 1.0 / Double(rampFrames)
        deltaB0 = (target.b0 - currentCoefficients.b0) * inv
        deltaB1 = (target.b1 - currentCoefficients.b1) * inv
        deltaB2 = (target.b2 - currentCoefficients.b2) * inv
        deltaA1 = (target.a1 - currentCoefficients.a1) * inv
        deltaA2 = (target.a2 - currentCoefficients.a2) * inv
        rampSamplesRemaining = rampFrames
    }

    @inline(__always)
    public mutating func processSample(left: Float, right: Float) -> (Float, Float) {
        if rampSamplesRemaining > 0 {
            rampSamplesRemaining -= 1
            if rampSamplesRemaining == 0 {
                currentCoefficients = targetCoefficients
            } else {
                currentCoefficients = BiquadCoefficients(
                    b0: currentCoefficients.b0 + deltaB0,
                    b1: currentCoefficients.b1 + deltaB1,
                    b2: currentCoefficients.b2 + deltaB2,
                    a1: currentCoefficients.a1 + deltaA1,
                    a2: currentCoefficients.a2 + deltaA2
                )
            }
        } else if currentCoefficients.isIdentity {
            return (left, right)
        }

        let b0 = currentCoefficients.b0
        let b1 = currentCoefficients.b1
        let b2 = currentCoefficients.b2
        let a1 = currentCoefficients.a1
        let a2 = currentCoefficients.a2

        let xL = Double(left)
        let yL = b0 * xL + z1L
        let nz1L = b1 * xL - a1 * yL + z2L
        let nz2L = b2 * xL - a2 * yL
        z1L = abs(nz1L) < 1e-24 ? 0.0 : nz1L
        z2L = abs(nz2L) < 1e-24 ? 0.0 : nz2L

        let xR = Double(right)
        let yR = b0 * xR + z1R
        let nz1R = b1 * xR - a1 * yR + z2R
        let nz2R = b2 * xR - a2 * yR
        z1R = abs(nz1R) < 1e-24 ? 0.0 : nz1R
        z2R = abs(nz2R) < 1e-24 ? 0.0 : nz2R

        return (Float(yL), Float(yR))
    }

    public mutating func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        if rampSamplesRemaining == 0 && currentCoefficients.isIdentity {
            return
        }

        var b0 = currentCoefficients.b0
        var b1 = currentCoefficients.b1
        var b2 = currentCoefficients.b2
        var a1 = currentCoefficients.a1
        var a2 = currentCoefficients.a2

        var lz1 = z1L
        var lz2 = z2L
        var rz1 = z1R
        var rz2 = z2R

        var startIndex = 0
        if rampSamplesRemaining > 0 {
            let smoothCount = min(frameCount, rampSamplesRemaining)
            let db0 = deltaB0
            let db1 = deltaB1
            let db2 = deltaB2
            let da1 = deltaA1
            let da2 = deltaA2

            for i in 0..<smoothCount {
                b0 += db0
                b1 += db1
                b2 += db2
                a1 += da1
                a2 += da2

                let xL = Double(left[i])
                let yL = b0 * xL + lz1
                lz1 = b1 * xL - a1 * yL + lz2
                lz2 = b2 * xL - a2 * yL
                left[i] = Float(yL)

                let xR = Double(right[i])
                let yR = b0 * xR + rz1
                rz1 = b1 * xR - a1 * yR + rz2
                rz2 = b2 * xR - a2 * yR
                right[i] = Float(yR)
            }

            rampSamplesRemaining -= smoothCount
            if rampSamplesRemaining == 0 {
                currentCoefficients = targetCoefficients
                b0 = targetCoefficients.b0
                b1 = targetCoefficients.b1
                b2 = targetCoefficients.b2
                a1 = targetCoefficients.a1
                a2 = targetCoefficients.a2
            } else {
                currentCoefficients = BiquadCoefficients(b0: b0, b1: b1, b2: b2, a1: a1, a2: a2)
            }
            startIndex = smoothCount
        }

        if startIndex < frameCount && !currentCoefficients.isIdentity {
            for i in startIndex..<frameCount {
                let xL = Double(left[i])
                let yL = b0 * xL + lz1
                lz1 = b1 * xL - a1 * yL + lz2
                lz2 = b2 * xL - a2 * yL
                left[i] = Float(yL)

                let xR = Double(right[i])
                let yR = b0 * xR + rz1
                rz1 = b1 * xR - a1 * yR + rz2
                rz2 = b2 * xR - a2 * yR
                right[i] = Float(yR)
            }
        }

        z1L = settledFilterState(lz1)
        z2L = settledFilterState(lz2)
        z1R = settledFilterState(rz1)
        z2R = settledFilterState(rz2)
    }

    public mutating func processInterleaved(
        samples: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int = 2
    ) {
        guard frameCount > 0, channels >= 1 else { return }
        if rampSamplesRemaining == 0 && currentCoefficients.isIdentity {
            return
        }

        var b0 = currentCoefficients.b0
        var b1 = currentCoefficients.b1
        var b2 = currentCoefficients.b2
        var a1 = currentCoefficients.a1
        var a2 = currentCoefficients.a2

        var lz1 = z1L
        var lz2 = z2L
        var rz1 = z1R
        var rz2 = z2R

        var startIndex = 0
        if rampSamplesRemaining > 0 {
            let smoothCount = min(frameCount, rampSamplesRemaining)
            let db0 = deltaB0
            let db1 = deltaB1
            let db2 = deltaB2
            let da1 = deltaA1
            let da2 = deltaA2

            if channels == 1 {
                for i in 0..<smoothCount {
                    b0 += db0; b1 += db1; b2 += db2; a1 += da1; a2 += da2
                    let xL = Double(samples[i])
                    let yL = b0 * xL + lz1
                    lz1 = b1 * xL - a1 * yL + lz2
                    lz2 = b2 * xL - a2 * yL
                    samples[i] = Float(yL)
                }
            } else {
                for i in 0..<smoothCount {
                    b0 += db0; b1 += db1; b2 += db2; a1 += da1; a2 += da2
                    let base = i * channels
                    let xL = Double(samples[base])
                    let yL = b0 * xL + lz1
                    lz1 = b1 * xL - a1 * yL + lz2
                    lz2 = b2 * xL - a2 * yL
                    samples[base] = Float(yL)

                    let xR = Double(samples[base + 1])
                    let yR = b0 * xR + rz1
                    rz1 = b1 * xR - a1 * yR + rz2
                    rz2 = b2 * xR - a2 * yR
                    samples[base + 1] = Float(yR)
                }
            }

            rampSamplesRemaining -= smoothCount
            if rampSamplesRemaining == 0 {
                currentCoefficients = targetCoefficients
                b0 = targetCoefficients.b0
                b1 = targetCoefficients.b1
                b2 = targetCoefficients.b2
                a1 = targetCoefficients.a1
                a2 = targetCoefficients.a2
            } else {
                currentCoefficients = BiquadCoefficients(b0: b0, b1: b1, b2: b2, a1: a1, a2: a2)
            }
            startIndex = smoothCount
        }

        if startIndex < frameCount && !currentCoefficients.isIdentity {
            if channels == 1 {
                for i in startIndex..<frameCount {
                    let xL = Double(samples[i])
                    let yL = b0 * xL + lz1
                    lz1 = b1 * xL - a1 * yL + lz2
                    lz2 = b2 * xL - a2 * yL
                    samples[i] = Float(yL)
                }
            } else {
                for i in startIndex..<frameCount {
                    let base = i * channels
                    let xL = Double(samples[base])
                    let yL = b0 * xL + lz1
                    lz1 = b1 * xL - a1 * yL + lz2
                    lz2 = b2 * xL - a2 * yL
                    samples[base] = Float(yL)

                    let xR = Double(samples[base + 1])
                    let yR = b0 * xR + rz1
                    rz1 = b1 * xR - a1 * yR + rz2
                    rz2 = b2 * xR - a2 * yR
                    samples[base + 1] = Float(yR)
                }
            }
        }

        z1L = settledFilterState(lz1)
        z2L = settledFilterState(lz2)
        z1R = settledFilterState(rz1)
        z2R = settledFilterState(rz2)
    }

    public mutating func reset() {
        currentCoefficients = targetCoefficients
        rampSamplesRemaining = 0
        z1L = 0.0
        z2L = 0.0
        z1R = 0.0
        z2R = 0.0
    }
}

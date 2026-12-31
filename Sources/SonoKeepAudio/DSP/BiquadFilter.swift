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

@inline(__always)
func settledFilterState(_ value: SIMD2<Double>) -> SIMD2<Double> {
    SIMD2<Double>(settledFilterState(value.x), settledFilterState(value.y))
}

/// Direct Form II Transposed stereo biquad filter with double-precision `SIMD2<Double>` state
/// and per-sample coefficient smoothing.
public struct StereoBiquadFilter: Sendable {
    internal var currentCoefficients: BiquadCoefficients
    internal var targetCoefficients: BiquadCoefficients
    internal var deltaB0: Double = 0.0
    internal var deltaB1: Double = 0.0
    internal var deltaB2: Double = 0.0
    internal var deltaA1: Double = 0.0
    internal var deltaA2: Double = 0.0
    internal var rampSamplesRemaining: Int = 0
    internal var isCurrentIdentity: Bool

    internal var z1: SIMD2<Double> = .zero
    internal var z2: SIMD2<Double> = .zero

    public var coefficients: BiquadCoefficients {
        get { targetCoefficients }
        set {
            targetCoefficients = newValue
            currentCoefficients = newValue
            isCurrentIdentity = newValue.isIdentity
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
        self.isCurrentIdentity = coefficients.isIdentity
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
        self.isCurrentIdentity = designed.isIdentity
    }

    /// Smoothly interpolates coefficients linearly over `rampFrames` samples to prevent clicks/pops.
    /// Convex linear interpolation between two stable 2nd-order IIR coefficient sets stays strictly inside
    /// the Jury stability triangle at every intermediate sample.
    public mutating func setTargetCoefficients(_ target: BiquadCoefficients, rampFrames: Int) {
        if rampFrames <= 1 || target == currentCoefficients {
            targetCoefficients = target
            currentCoefficients = target
            isCurrentIdentity = target.isIdentity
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
                isCurrentIdentity = targetCoefficients.isIdentity
            } else {
                currentCoefficients = BiquadCoefficients(
                    b0: currentCoefficients.b0 + deltaB0,
                    b1: currentCoefficients.b1 + deltaB1,
                    b2: currentCoefficients.b2 + deltaB2,
                    a1: currentCoefficients.a1 + deltaA1,
                    a2: currentCoefficients.a2 + deltaA2
                )
                isCurrentIdentity = false
            }
        } else if isCurrentIdentity {
            return (left, right)
        }

        let x = SIMD2<Double>(Double(left), Double(right))
        let y = currentCoefficients.b0 * x + z1
        let nz1 = currentCoefficients.b1 * x - currentCoefficients.a1 * y + z2
        let nz2 = currentCoefficients.b2 * x - currentCoefficients.a2 * y
        z1 = SIMD2<Double>(abs(nz1.x) < 1e-24 ? 0.0 : nz1.x, abs(nz1.y) < 1e-24 ? 0.0 : nz1.y)
        z2 = SIMD2<Double>(abs(nz2.x) < 1e-24 ? 0.0 : nz2.x, abs(nz2.y) < 1e-24 ? 0.0 : nz2.y)
        return (Float(y.x), Float(y.y))
    }

    public mutating func processStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        if rampSamplesRemaining == 0 && isCurrentIdentity {
            return
        }

        var b0 = currentCoefficients.b0
        var b1 = currentCoefficients.b1
        var b2 = currentCoefficients.b2
        var a1 = currentCoefficients.a1
        var a2 = currentCoefficients.a2

        var vz1 = z1
        var vz2 = z2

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

                let x = SIMD2<Double>(Double(left[i]), Double(right[i]))
                let y = b0 * x + vz1
                vz1 = (b1 * x + vz2) - a1 * y
                vz2 = b2 * x - a2 * y
                left[i] = Float(y.x)
                right[i] = Float(y.y)
            }

            rampSamplesRemaining -= smoothCount
            if rampSamplesRemaining == 0 {
                currentCoefficients = targetCoefficients
                isCurrentIdentity = targetCoefficients.isIdentity
                b0 = targetCoefficients.b0
                b1 = targetCoefficients.b1
                b2 = targetCoefficients.b2
                a1 = targetCoefficients.a1
                a2 = targetCoefficients.a2
            } else {
                currentCoefficients = BiquadCoefficients(b0: b0, b1: b1, b2: b2, a1: a1, a2: a2)
                isCurrentIdentity = false
            }
            startIndex = smoothCount
        }

        if startIndex < frameCount && !isCurrentIdentity {
            let vb0 = SIMD2<Double>(repeating: b0)
            let vb1 = SIMD2<Double>(repeating: b1)
            let vb2 = SIMD2<Double>(repeating: b2)
            let va1 = SIMD2<Double>(repeating: a1)
            let va2 = SIMD2<Double>(repeating: a2)

            for i in startIndex..<frameCount {
                let x = SIMD2<Double>(Double(left[i]), Double(right[i]))
                let y = vb0 * x + vz1
                vz1 = (vb1 * x + vz2) - va1 * y
                vz2 = vb2 * x - va2 * y
                left[i] = Float(y.x)
                right[i] = Float(y.y)
            }
        }

        z1 = settledFilterState(vz1)
        z2 = settledFilterState(vz2)
    }

    public mutating func processInterleaved(
        samples: UnsafeMutablePointer<Float>,
        frameCount: Int,
        channels: Int = 2
    ) {
        guard frameCount > 0, channels >= 1 else { return }
        if rampSamplesRemaining == 0 && isCurrentIdentity {
            return
        }

        var b0 = currentCoefficients.b0
        var b1 = currentCoefficients.b1
        var b2 = currentCoefficients.b2
        var a1 = currentCoefficients.a1
        var a2 = currentCoefficients.a2

        var vz1 = z1
        var vz2 = z2

        var startIndex = 0
        if rampSamplesRemaining > 0 {
            let smoothCount = min(frameCount, rampSamplesRemaining)
            let db0 = deltaB0
            let db1 = deltaB1
            let db2 = deltaB2
            let da1 = deltaA1
            let da2 = deltaA2

            if channels == 1 {
                var lz1 = vz1.x
                var lz2 = vz2.x
                for i in 0..<smoothCount {
                    b0 += db0; b1 += db1; b2 += db2; a1 += da1; a2 += da2
                    let xL = Double(samples[i])
                    let yL = b0 * xL + lz1
                    lz1 = (b1 * xL + lz2) - a1 * yL
                    lz2 = b2 * xL - a2 * yL
                    samples[i] = Float(yL)
                }
                vz1.x = lz1
                vz2.x = lz2
            } else {
                for i in 0..<smoothCount {
                    b0 += db0; b1 += db1; b2 += db2; a1 += da1; a2 += da2
                    let base = i * channels
                    let x = SIMD2<Double>(Double(samples[base]), Double(samples[base + 1]))
                    let y = b0 * x + vz1
                    vz1 = (b1 * x + vz2) - a1 * y
                    vz2 = b2 * x - a2 * y
                    samples[base] = Float(y.x)
                    samples[base + 1] = Float(y.y)
                }
            }

            rampSamplesRemaining -= smoothCount
            if rampSamplesRemaining == 0 {
                currentCoefficients = targetCoefficients
                isCurrentIdentity = targetCoefficients.isIdentity
                b0 = targetCoefficients.b0
                b1 = targetCoefficients.b1
                b2 = targetCoefficients.b2
                a1 = targetCoefficients.a1
                a2 = targetCoefficients.a2
            } else {
                currentCoefficients = BiquadCoefficients(b0: b0, b1: b1, b2: b2, a1: a1, a2: a2)
                isCurrentIdentity = false
            }
            startIndex = smoothCount
        }

        if startIndex < frameCount && !isCurrentIdentity {
            if channels == 1 {
                var lz1 = vz1.x
                var lz2 = vz2.x
                for i in startIndex..<frameCount {
                    let xL = Double(samples[i])
                    let yL = b0 * xL + lz1
                    lz1 = (b1 * xL + lz2) - a1 * yL
                    lz2 = b2 * xL - a2 * yL
                    samples[i] = Float(yL)
                }
                vz1.x = lz1
                vz2.x = lz2
            } else {
                let vb0 = SIMD2<Double>(repeating: b0)
                let vb1 = SIMD2<Double>(repeating: b1)
                let vb2 = SIMD2<Double>(repeating: b2)
                let va1 = SIMD2<Double>(repeating: a1)
                let va2 = SIMD2<Double>(repeating: a2)
                for i in startIndex..<frameCount {
                    let base = i * channels
                    let x = SIMD2<Double>(Double(samples[base]), Double(samples[base + 1]))
                    let y = vb0 * x + vz1
                    vz1 = (vb1 * x + vz2) - va1 * y
                    vz2 = vb2 * x - va2 * y
                    samples[base] = Float(y.x)
                    samples[base + 1] = Float(y.y)
                }
            }
        }

        z1 = settledFilterState(vz1)
        z2 = settledFilterState(vz2)
    }

    /// Processes a contiguous L1-hot `SIMD2<Double>` stereo tile for a single band (supports coefficient smoothing).
    @inline(__always)
    internal mutating func processStereoTile(
        _ tile: UnsafeMutablePointer<SIMD2<Double>>,
        count: Int
    ) {
        if rampSamplesRemaining == 0 && isCurrentIdentity {
            return
        }

        var b0 = currentCoefficients.b0
        var b1 = currentCoefficients.b1
        var b2 = currentCoefficients.b2
        var a1 = currentCoefficients.a1
        var a2 = currentCoefficients.a2

        var vz1 = z1
        var vz2 = z2
        var startIndex = 0

        if rampSamplesRemaining > 0 {
            let smoothCount = min(count, rampSamplesRemaining)
            let db0 = deltaB0
            let db1 = deltaB1
            let db2 = deltaB2
            let da1 = deltaA1
            let da2 = deltaA2

            for i in 0..<smoothCount {
                b0 += db0; b1 += db1; b2 += db2; a1 += da1; a2 += da2
                let x = tile[i]
                let y = b0 * x + vz1
                vz1 = (b1 * x + vz2) - a1 * y
                vz2 = b2 * x - a2 * y
                tile[i] = y
            }

            rampSamplesRemaining -= smoothCount
            if rampSamplesRemaining == 0 {
                currentCoefficients = targetCoefficients
                isCurrentIdentity = targetCoefficients.isIdentity
                b0 = targetCoefficients.b0
                b1 = targetCoefficients.b1
                b2 = targetCoefficients.b2
                a1 = targetCoefficients.a1
                a2 = targetCoefficients.a2
            } else {
                currentCoefficients = BiquadCoefficients(b0: b0, b1: b1, b2: b2, a1: a1, a2: a2)
                isCurrentIdentity = false
            }
            startIndex = smoothCount
        }

        if startIndex < count && !isCurrentIdentity {
            let vb0 = SIMD2<Double>(repeating: b0)
            let vb1 = SIMD2<Double>(repeating: b1)
            let vb2 = SIMD2<Double>(repeating: b2)
            let va1 = SIMD2<Double>(repeating: a1)
            let va2 = SIMD2<Double>(repeating: a2)

            for i in startIndex..<count {
                let x = tile[i]
                let y = vb0 * x + vz1
                vz1 = (vb1 * x + vz2) - va1 * y
                vz2 = vb2 * x - va2 * y
                tile[i] = y
            }
        }

        z1 = settledFilterState(vz1)
        z2 = settledFilterState(vz2)
    }

    public mutating func reset() {
        currentCoefficients = targetCoefficients
        isCurrentIdentity = targetCoefficients.isIdentity
        rampSamplesRemaining = 0
        z1 = .zero
        z2 = .zero
    }
}

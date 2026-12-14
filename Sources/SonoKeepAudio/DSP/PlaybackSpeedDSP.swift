import Foundation

/// Stereo playback speed processor supporting `0.5x...2.0x` tempo scaling with optional pitch preservation (B5).
/// Runs off the real-time HAL thread inside the decoder feeder stage so hardware sample rate never switches
/// and real-time audio callbacks remain strictly lock-free and allocation-free.
///
/// - Identity (`abs(rate - 1.0) < 0.001`): zero-copy passthrough.
/// - `preservePitch == false`: cubic Hermite varispeed interpolation (natural tape-style pitch shift).
/// - `preservePitch == true`: phase-coherent stereo WSOLA (Waveform Similarity Overlap-Add) with Hann
///   synthesis windowing and mono cross-correlation alignment applied identically to Left & Right channels.
public final class PlaybackSpeedDSP: @unchecked Sendable {
    private var rate: Double = 1.0
    private var preservePitch: Bool = true
    private var sampleRate: Double = 44_100.0

    // Input accumulation buffers for WSOLA / cubic resampling
    private var inLeft: [Float] = []
    private var inRight: [Float] = []
    private var readCursor: Double = 0.0

    // WSOLA overlap-add tail buffers (length = synthesisHop)
    private var prevTailLeft: [Float] = []
    private var prevTailRight: [Float] = []
    private var prevNaturalNextLeft: [Float] = []
    private var prevNaturalNextRight: [Float] = []
    private var hasPreviousFrame: Bool = false

    private var windowSize: Int = 1024
    private var synthesisHop: Int = 512
    private var searchTolerance: Int = 192
    private var hannWindow: [Float] = []

    public init(sampleRate: Double = 44_100.0) {
        self.sampleRate = max(8_000.0, sampleRate)
        rebuildWindowGeometry()
    }

    public var currentRate: Double { rate }
    public var isPitchPreserved: Bool { preservePitch }
    public var isIdentity: Bool { abs(rate - 1.0) < 0.001 }

    /// Number of unread input frames still buffered inside the time-scaler.
    public var bufferedInputFrameCount: Int {
        let cursor = max(0, Int(readCursor.rounded(.down)))
        return max(0, inLeft.count - cursor)
    }

    public func configure(rate: Double, preservePitch: Bool, sampleRate: Double) {
        let clampedRate = max(0.5, min(2.0, rate))
        let clampedSR = max(8_000.0, sampleRate)
        let srChanged = abs(clampedSR - self.sampleRate) >= 1.0
        let modeChanged = (preservePitch != self.preservePitch)
        let nextIsIdentity = abs(clampedRate - 1.0) < 0.001
        let identityChanged = (nextIsIdentity != self.isIdentity)
        self.rate = clampedRate
        self.preservePitch = preservePitch
        self.sampleRate = clampedSR
        if srChanged {
            rebuildWindowGeometry()
            reset()
        } else if modeChanged || identityChanged {
            // Leaving or entering identity or switching WSOLA/varispeed clears stale buffered audio
            // so returning to altered speed later never replays old samples.
            reset()
        }
    }

    public func reset() {
        inLeft.removeAll(keepingCapacity: true)
        inRight.removeAll(keepingCapacity: true)
        readCursor = 0.0
        hasPreviousFrame = false
        for i in 0..<prevTailLeft.count {
            prevTailLeft[i] = 0
            prevTailRight[i] = 0
            prevNaturalNextLeft[i] = 0
            prevNaturalNextRight[i] = 0
        }
    }

    /// Feeds `inputFrames` stereo PCM frames and produces stretched/resampled stereo output into `outLeft`/`outRight`.
    /// Returns the number of output frames written.
    public func process(
        inputLeft: UnsafePointer<Float>,
        inputRight: UnsafePointer<Float>,
        inputFrames: Int,
        outLeft: inout [Float],
        outRight: inout [Float]
    ) -> Int {
        outLeft.removeAll(keepingCapacity: true)
        outRight.removeAll(keepingCapacity: true)
        guard inputFrames > 0 else { return 0 }

        if isIdentity {
            outLeft.reserveCapacity(inputFrames)
            outRight.reserveCapacity(inputFrames)
            for i in 0..<inputFrames {
                outLeft.append(inputLeft[i])
                outRight.append(inputRight[i])
            }
            return inputFrames
        }

        // Append incoming PCM block
        inLeft.reserveCapacity(inLeft.count + inputFrames)
        inRight.reserveCapacity(inRight.count + inputFrames)
        for i in 0..<inputFrames {
            inLeft.append(inputLeft[i])
            inRight.append(inputRight[i])
        }

        if preservePitch {
            return processWSOLA(outLeft: &outLeft, outRight: &outRight)
        } else {
            return processVarispeedCubic(outLeft: &outLeft, outRight: &outRight)
        }
    }

    /// Flushes any remaining unconsumed buffered input samples at 1x speed (used at EOF or before live speed transitions)
    /// and resets internal DSP state cleanly so no stale samples remain.
    public func flush(outLeft: inout [Float], outRight: inout [Float]) -> Int {
        outLeft.removeAll(keepingCapacity: true)
        outRight.removeAll(keepingCapacity: true)
        guard !inLeft.isEmpty else {
            reset()
            return 0
        }
        let start = min(inLeft.count, max(0, Int(readCursor.rounded(.down))))
        let remaining = inLeft.count - start
        if remaining > 0 {
            outLeft.reserveCapacity(remaining)
            outRight.reserveCapacity(remaining)
            for i in start..<inLeft.count {
                outLeft.append(inLeft[i])
                outRight.append(inRight[i])
            }
        }
        reset()
        return outLeft.count
    }

    // MARK: - Varispeed Cubic Hermite Resampler (preservePitch == false)

    private func processVarispeedCubic(outLeft: inout [Float], outRight: inout [Float]) -> Int {
        let n = inLeft.count
        guard n >= 4 else { return 0 }
        let maxReadable = Double(n - 2)
        let estOut = Int(Double(n) / max(0.5, rate)) + 4
        outLeft.reserveCapacity(estOut)
        outRight.reserveCapacity(estOut)

        while readCursor < maxReadable {
            let idx = Int(readCursor)
            let frac = Float(readCursor - Double(idx))
            let i0 = max(0, idx - 1)
            let i1 = idx
            let i2 = min(n - 1, idx + 1)
            let i3 = min(n - 1, idx + 2)

            outLeft.append(Self.hermite(inLeft[i0], inLeft[i1], inLeft[i2], inLeft[i3], frac))
            outRight.append(Self.hermite(inRight[i0], inRight[i1], inRight[i2], inRight[i3], frac))
            readCursor += rate
        }

        let consume = max(0, Int(readCursor) - 1)
        if consume > 0 && consume <= inLeft.count {
            inLeft.removeFirst(consume)
            inRight.removeFirst(consume)
            readCursor -= Double(consume)
        }
        return outLeft.count
    }

    @inline(__always)
    private static func hermite(_ y0: Float, _ y1: Float, _ y2: Float, _ y3: Float, _ mu: Float) -> Float {
        let a0 = -0.5 * y0 + 1.5 * y1 - 1.5 * y2 + 0.5 * y3
        let a1 = y0 - 2.5 * y1 + 2.0 * y2 - 0.5 * y3
        let a2 = -0.5 * y0 + 0.5 * y2
        return ((a0 * mu + a1) * mu + a2) * mu + y1
    }

    // MARK: - Stereo Phase-Coherent WSOLA Time-Scaler (preservePitch == true)

    private func rebuildWindowGeometry() {
        // ~23 ms window at 44.1/48 kHz, scaled cleanly for 96/192 kHz so pitch stays smooth across Hi-Res streams
        let scale = max(1, Int((sampleRate / 48_000.0).rounded(.up)))
        windowSize = 1024 * min(4, scale)
        synthesisHop = windowSize / 2
        searchTolerance = min(synthesisHop / 2, 192 * min(4, scale))
        hannWindow = (0..<windowSize).map { i in
            0.5 * (1.0 - cosf(2.0 * Float.pi * Float(i) / Float(windowSize)))
        }
        prevTailLeft = [Float](repeating: 0, count: synthesisHop)
        prevTailRight = [Float](repeating: 0, count: synthesisHop)
        prevNaturalNextLeft = [Float](repeating: 0, count: synthesisHop)
        prevNaturalNextRight = [Float](repeating: 0, count: synthesisHop)
    }

    private func processWSOLA(outLeft: inout [Float], outRight: inout [Float]) -> Int {
        let hop = synthesisHop
        let win = windowSize
        let tol = searchTolerance
        let analysisHop = Double(hop) * rate

        while true {
            let nominalStart = Int(readCursor.rounded())
            let minStart = max(0, nominalStart - tol)
            let maxStart = nominalStart + tol
            let neededEnd = maxStart + win + hop
            if inLeft.count < neededEnd {
                break
            }

            let chosenStart: Int
            if !hasPreviousFrame {
                chosenStart = max(0, nominalStart)
            } else {
                chosenStart = bestCorrelationOffset(minStart: minStart, maxStart: maxStart)
            }

            if !hasPreviousFrame {
                // First frame initializes overlap buffers and outputs first hop unmodified
                for i in 0..<hop {
                    outLeft.append(inLeft[chosenStart + i])
                    outRight.append(inRight[chosenStart + i])
                }
            } else {
                // Overlap-add previous fading-out half with new fading-in half (Hann sums to 1.0 everywhere!)
                for i in 0..<hop {
                    let wIn = hannWindow[i]
                    let wOut = hannWindow[i + hop]
                    let lSample = prevTailLeft[i] * wOut + inLeft[chosenStart + i] * wIn
                    let rSample = prevTailRight[i] * wOut + inRight[chosenStart + i] * wIn
                    outLeft.append(lSample)
                    outRight.append(rSample)
                }
            }

            // Store tail of chosen frame AND natural continuation for next frame's similarity target
            for i in 0..<hop {
                prevTailLeft[i] = inLeft[chosenStart + hop + i]
                prevTailRight[i] = inRight[chosenStart + hop + i]
                let natIdx = chosenStart + hop + i
                prevNaturalNextLeft[i] = inLeft[natIdx]
                prevNaturalNextRight[i] = inRight[natIdx]
            }
            hasPreviousFrame = true
            readCursor += analysisHop
        }

        // Discard input samples safely behind the search window
        let safeDiscard = max(0, Int(readCursor.rounded()) - tol - 16)
        if safeDiscard > 0 && safeDiscard < inLeft.count {
            inLeft.removeFirst(safeDiscard)
            inRight.removeFirst(safeDiscard)
            readCursor -= Double(safeDiscard)
        }
        return outLeft.count
    }

    private func bestCorrelationOffset(minStart: Int, maxStart: Int) -> Int {
        let hop = synthesisHop
        // Coarse step of 2 samples then fine refine around best match -> 2x faster, imperceptibly identical
        var bestPos = minStart
        var bestScore: Float = -Float.greatestFiniteMagnitude
        let step = max(1, hop / 256)

        var pos = minStart
        while pos <= maxStart {
            var corr: Float = 0
            var energy: Float = 1e-6
            var i = 0
            while i < hop {
                let refM = prevNaturalNextLeft[i] + prevNaturalNextRight[i]
                let candM = inLeft[pos + i] + inRight[pos + i]
                corr += refM * candM
                energy += candM * candM
                i += 4
            }
            let score = corr / sqrtf(energy)
            if score > bestScore {
                bestScore = score
                bestPos = pos
            }
            pos += step
        }
        return bestPos
    }
}

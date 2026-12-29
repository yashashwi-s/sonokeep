import Foundation
import Accelerate
import SonoKeepCore

/// Stereo playback speed processor supporting `0.5x...2.0x` tempo scaling with optional pitch preservation (B5).
/// Runs off the real-time HAL thread inside the decoder feeder stage so hardware sample rate never switches
/// and real-time audio callbacks remain strictly lock-free and allocation-free.
///
/// - Identity (`abs(rate - 1.0) < 0.001`): zero-copy passthrough.
/// - `preservePitch == false`: band-limited sinc interpolation (natural tape-style pitch shift).
/// - `preservePitch == true`: phase-coherent stereo WSOLA (Waveform Similarity Overlap-Add) with Hann
///   synthesis windowing and cross-correlation alignment applied identically to Left & Right channels.
public final class PlaybackSpeedDSP: @unchecked Sendable {
    private var rate: Double = 1.0
    private var preservePitch: Bool = true
    private var sampleRate: Double = 44_100.0

    // Input accumulation buffers for WSOLA and varispeed
    private var inLeft: [Float] = []
    private var inRight: [Float] = []
    private var readCursor: Double = 0.0

    // WSOLA overlap-add tail buffers (length = synthesisHop)
    private var prevTailLeft: [Float] = []
    private var prevTailRight: [Float] = []
    private var hasPreviousFrame: Bool = false

    private var windowSize: Int = 3072
    private var synthesisHop: Int = 1536
    private var searchTolerance: Int = 768
    private var hannWindow: [Float] = []

    private var varispeedFilter: VarispeedFilter?
    private var isVarispeedPrimed = false
    /// Output frames since the filter began on silence, up to `startFrames`.
    private var framesSinceStart = 0
    private static let startFrames = 128

    public init(sampleRate: Double = 44_100.0) {
        self.sampleRate = max(8_000.0, sampleRate)
        rebuildWindowGeometry()
    }

    public var currentRate: Double { rate }
    public var isPitchPreserved: Bool { preservePitch }
    private var precise = false
    public var isIdentity: Bool { precise ? rate == 1 : abs(rate - 1.0) < 0.001 }

    /// Practice has validated independent pitch and tempo. A one-cent change
    /// must survive even when it is inside the legacy speed control's detent.
    func configurePracticeStretch(_ ratio: Double) throws {
        guard ratio.isFinite, RehearsalMath.internalStretchRatioRange.contains(ratio) else {
            throw RehearsalMathError.unsupportedStretchRatio(ratio)
        }
        precise = true
        rate = ratio
        preservePitch = true
        reset()
    }

    /// Number of unread input frames still buffered inside the time-scaler.
    public var bufferedInputFrameCount: Int {
        let cursor = max(0, Int(readCursor.rounded(.down)))
        return max(0, inLeft.count - cursor)
    }

    /// How much music has to go in after a reset until `outputFrames` come out.
    func inputFrames(forFirst outputFrames: Int) -> Int {
        guard !isIdentity else { return outputFrames }
        // At its own pitch the first piece comes out only when the whole search window is filled.
        let heldBack = preservePitch ? windowSize + searchTolerance + synthesisHop : 0
        return max(outputFrames, Int((Double(outputFrames) * rate).rounded(.up))) + heldBack
    }

    public func configure(rate: Double, preservePitch: Bool, sampleRate: Double) {
        let restarts = restarts(rate: rate, preservePitch: preservePitch, sampleRate: sampleRate)
        let clampedSR = max(8_000.0, sampleRate)
        let srChanged = abs(clampedSR - self.sampleRate) >= 1.0
        precise = false
        self.rate = max(0.5, min(2.0, rate))
        self.preservePitch = preservePitch
        self.sampleRate = clampedSR
        if srChanged { rebuildWindowGeometry() }
        // Leaving or entering identity or switching WSOLA/varispeed clears stale buffered audio
        // so returning to altered speed later never replays old samples.
        if restarts { reset() }
    }

    /// Whether `configure` with these values drops the buffered input, so that it has to be played with `flush` before.
    /// Between two altered speeds of the same kind the sound goes on without a seam.
    func restarts(rate: Double, preservePitch: Bool, sampleRate: Double) -> Bool {
        let nextIsIdentity = abs(max(0.5, min(2.0, rate)) - 1.0) < 0.001
        return abs(max(8_000.0, sampleRate) - self.sampleRate) >= 1.0
            || preservePitch != self.preservePitch
            || nextIsIdentity != isIdentity
    }

    public func reset() {
        inLeft.removeAll(keepingCapacity: true)
        inRight.removeAll(keepingCapacity: true)
        readCursor = 0.0
        hasPreviousFrame = false
        isVarispeedPrimed = false
        for i in 0..<prevTailLeft.count {
            prevTailLeft[i] = 0
            prevTailRight[i] = 0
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

        inLeft.append(contentsOf: UnsafeBufferPointer(start: inputLeft, count: inputFrames))
        inRight.append(contentsOf: UnsafeBufferPointer(start: inputRight, count: inputFrames))

        if preservePitch {
            return processWSOLA(outLeft: &outLeft, outRight: &outRight)
        } else {
            return processVarispeed(outLeft: &outLeft, outRight: &outRight)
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
        if !preservePitch {
            // Glides from the place between two samples, where the last output came from, onto the next whole sample.
            let position = max(0, min(Double(inLeft.count), readCursor))
            let distance = Double(inLeft.count) - position
            let frames = Int(distance.rounded(.up))
            for i in 0..<frames {
                let (left, right) = interpolated(at: position + Double(i) * distance / Double(frames))
                outLeft.append(left)
                outRight.append(right)
            }
            reset()
            return outLeft.count
        }
        var start = min(inLeft.count, max(0, Int(readCursor.rounded(.down))))
        let hop = synthesisHop
        if hasPreviousFrame, inLeft.count >= hop {
            // The last frame is still fading out. Join it to the rest instead of cutting it off with a click. Played fast,
            // less than one fade may be left; then the join begins a little earlier.
            let latest = inLeft.count - hop
            let earliest = max(0, min(latest, start - searchTolerance))
            start = bestCorrelationOffset(minStart: earliest, maxStart: max(earliest, min(latest, start + searchTolerance)))
            crossfadeTail(into: start, outLeft: &outLeft, outRight: &outRight)
            start += hop
        }
        if start < inLeft.count {
            outLeft.append(contentsOf: inLeft[start...])
            outRight.append(contentsOf: inRight[start...])
        }
        reset()
        return outLeft.count
    }

    /// Finishes time-scaled playback at the configured rate without feeding artificial trailing zeros into WSOLA's
    /// cross-correlation search (which would otherwise shrink candidate energy and drag the final frames into silence).
    /// Produces at least `minimumOutputFrames` when real audio is buffered, then resets internal state.
    func finishPracticeStretch(
        minimumOutputFrames: Int,
        outLeft: inout [Float],
        outRight: inout [Float]
    ) -> Int {
        outLeft.removeAll(keepingCapacity: true)
        outRight.removeAll(keepingCapacity: true)
        guard minimumOutputFrames > 0, !inLeft.isEmpty else {
            reset()
            return 0
        }
        guard !isIdentity, preservePitch else {
            return flush(outLeft: &outLeft, outRight: &outRight)
        }

        let validEnd = inLeft.count
        let hop = synthesisHop
        let win = windowSize
        let tol = searchTolerance
        let analysisHop = Double(hop) * rate

        if validEnd < hop {
            if hasPreviousFrame {
                crossfadeTail(into: 0, length: validEnd, outLeft: &outLeft, outRight: &outRight)
            } else {
                outLeft.append(contentsOf: inLeft)
                outRight.append(contentsOf: inRight)
            }
            reset()
            return outLeft.count
        }

        // Keep every candidate head [start ..< start + hop] and at least `minCrossfade` samples of its natural tail
        // inside real audio so neither the correlation search nor the final overlap-add sees artificial zero padding.
        let minCrossfade = min(hop / 4, validEnd - hop)
        let maxValidStart = validEnd - hop - minCrossfade
        var prevValid = hasPreviousFrame ? hop : 0

        outLeft.reserveCapacity(minimumOutputFrames + hop)
        outRight.reserveCapacity(minimumOutputFrames + hop)

        while outLeft.count < minimumOutputFrames {
            let nominalStart = Int(readCursor.rounded())
            let minStart: Int
            let maxStart: Int
            if nominalStart + tol <= validEnd - win {
                minStart = max(0, nominalStart - tol)
                maxStart = nominalStart + tol
            } else {
                maxStart = min(nominalStart + tol, maxValidStart)
                minStart = max(0, min(nominalStart - tol, maxStart - tol))
            }

            let chosenStart: Int
            if !hasPreviousFrame {
                chosenStart = min(max(0, nominalStart), maxValidStart)
                for i in 0..<hop {
                    outLeft.append(inLeft[chosenStart + i])
                    outRight.append(inRight[chosenStart + i])
                }
            } else {
                if prevValid > 0 {
                    chosenStart = bestCorrelationOffset(
                        minStart: minStart,
                        maxStart: maxStart,
                        matchLength: prevValid
                    )
                } else {
                    chosenStart = maxStart
                }
                if prevValid == hop {
                    crossfadeTail(into: chosenStart, outLeft: &outLeft, outRight: &outRight)
                } else {
                    crossfadeTail(into: chosenStart, length: prevValid, outLeft: &outLeft, outRight: &outRight)
                    for i in prevValid..<hop {
                        outLeft.append(inLeft[chosenStart + i])
                        outRight.append(inRight[chosenStart + i])
                    }
                }
            }

            let availTail = min(hop, max(0, validEnd - (chosenStart + hop)))
            for i in 0..<availTail {
                prevTailLeft[i] = inLeft[chosenStart + hop + i]
                prevTailRight[i] = inRight[chosenStart + hop + i]
            }
            prevValid = availTail
            hasPreviousFrame = true
            readCursor += analysisHop
        }

        reset()
        return outLeft.count
    }

    // MARK: - Varispeed (preservePitch == false)

    /// Straight line between two samples.
    private func interpolated(at position: Double) -> (Float, Float) {
        let index = min(inLeft.count - 1, Int(position))
        let next = min(inLeft.count - 1, index + 1)
        let share = Float(position - Double(index))
        return (inLeft[index] + (inLeft[next] - inLeft[index]) * share, inRight[index] + (inRight[next] - inRight[index]) * share)
    }

    /// Interpolation filter for one speed: a Kaiser-windowed sinc, sampled at `phaseCount` positions between two samples.
    private struct VarispeedFilter {
        static let phaseCount = 512
        let rate: Double
        let halfWidth: Int
        /// `phaseCount + 1` rows of `2 * halfWidth` taps.
        let taps: [Float]

        init(rate: Double) {
            self.rate = rate
            // Played faster, the top of the input would fold back into the audible range, so the filter closes with speed.
            let stretch = max(1, rate)
            halfWidth = Int((32 * stretch).rounded(.up))
            let width = 2 * halfWidth
            let beta = 9.0
            func bessel(_ x: Double) -> Double {
                var sum = 1.0, term = 1.0, k = 1.0
                while term > 1e-12 * sum {
                    term *= (x / (2 * k)) * (x / (2 * k))
                    sum += term
                    k += 1
                }
                return sum
            }
            // The window is smooth, so a table with linear interpolation is as good and much faster.
            let windowTable = (0...1024).map { i -> Double in
                let r = Double(i) / 1024
                return bessel(beta * (1 - r * r).squareRoot()) / bessel(beta)
            }
            var taps = [Float](repeating: 0, count: (Self.phaseCount + 1) * width)
            for phase in 0...Self.phaseCount {
                let fraction = Double(phase) / Double(Self.phaseCount)
                var row = [Double](repeating: 0, count: width)
                for n in 0..<width {
                    let t = Double(n - (halfWidth - 1)) - fraction
                    let r = min(1, abs(t) / Double(halfWidth)) * 1024
                    let index = min(1023, Int(r))
                    let window = windowTable[index] + (windowTable[index + 1] - windowTable[index]) * (r - Double(index))
                    let x = Double.pi * t / stretch
                    row[n] = (abs(x) < 1e-9 ? 1 : sin(x) / x) * window
                }
                let sum = row.reduce(0, +)
                for n in 0..<width { taps[phase * width + n] = Float(row[n] / sum) }
            }
            self.taps = taps
        }
    }

    private func processVarispeed(outLeft: inout [Float], outRight: inout [Float]) -> Int {
        if varispeedFilter?.rate != rate {
            varispeedFilter = VarispeedFilter(rate: rate)
        }
        guard let filter = varispeedFilter else { return 0 }
        let half = filter.halfWidth
        let width = 2 * half
        if !isVarispeedPrimed {
            // Silence before the first sample, so the output starts exactly with it.
            inLeft.insert(contentsOf: repeatElement(0, count: half), at: 0)
            inRight.insert(contentsOf: repeatElement(0, count: half), at: 0)
            readCursor += Double(half)
            isVarispeedPrimed = true
            framesSinceStart = 0
        }

        let n = inLeft.count
        let estimate = Int(Double(n) / max(0.5, rate)) + 4
        outLeft.reserveCapacity(estimate)
        outRight.reserveCapacity(estimate)
        let length = vDSP_Length(width)
        inLeft.withUnsafeBufferPointer { left in
            inRight.withUnsafeBufferPointer { right in
                filter.taps.withUnsafeBufferPointer { taps in
                    while true {
                        let index = Int(readCursor)
                        // A higher speed set while playing needs more samples on both sides than the last one kept.
                        guard index + half < n else { break }
                        let first = index - half + 1
                        let position = (readCursor - Double(index)) * Double(VarispeedFilter.phaseCount)
                        let phase = min(VarispeedFilter.phaseCount - 1, Int(position))
                        let blend = Float(position - Double(phase))
                        if first >= 0 {
                            let row = taps.baseAddress! + phase * width
                            var l0: Float = 0, l1: Float = 0, r0: Float = 0, r1: Float = 0
                            vDSP_dotpr(left.baseAddress! + first, 1, row, 1, &l0, length)
                            vDSP_dotpr(left.baseAddress! + first, 1, row + width, 1, &l1, length)
                            vDSP_dotpr(right.baseAddress! + first, 1, row, 1, &r0, length)
                            vDSP_dotpr(right.baseAddress! + first, 1, row + width, 1, &r1, length)
                            var outL = l0 + (l1 - l0) * blend
                            var outR = r0 + (r1 - r0) * blend
                            if framesSinceStart < Self.startFrames {
                                // Music may have played up to here at normal speed. The filter still sees silence before
                                // this place and would begin with a jump, so the plain samples lead over to it.
                                let share = Float(max(0, framesSinceStart - half)) / Float(Self.startFrames - half)
                                let plain = Float(readCursor - Double(index))
                                let plainL = left[index] + (left[index + 1] - left[index]) * plain
                                let plainR = right[index] + (right[index + 1] - right[index]) * plain
                                outL = plainL + (outL - plainL) * share
                                outR = plainR + (outR - plainR) * share
                                framesSinceStart += 1
                            }
                            outLeft.append(outL)
                            outRight.append(outR)
                        } else {
                            outLeft.append(left[index])
                            outRight.append(right[index])
                        }
                        readCursor += rate
                    }
                }
            }
        }

        // Keep enough history for the widest filter, so a speed change while playing stays seamless.
        let consume = min(inLeft.count, max(0, Int(readCursor) - 65))
        if consume > 0 {
            inLeft.removeFirst(consume)
            inRight.removeFirst(consume)
            readCursor -= Double(consume)
        }
        return outLeft.count
    }

    // MARK: - Stereo Phase-Coherent WSOLA Time-Scaler (preservePitch == true)

    /// 1 up to 48 kHz, 2 up to 96 kHz, 4 above that up to 192 kHz, 8 for 384 kHz.
    private var geometryScale: Int {
        var scale = 1
        while Double(scale) * 48_000 < sampleRate - 1, scale < 8 { scale *= 2 }
        return scale
    }

    private func rebuildWindowGeometry() {
        // Frames must line up on a whole period of the lowest note. 64 ms frames with a 32 ms search reach down to
        // 32 Hz; the 23 ms frames and 8 ms search used before turned bass notes and chords into a warble.
        let scale = geometryScale
        windowSize = 3072 * scale
        synthesisHop = windowSize / 2
        searchTolerance = synthesisHop / 2
        hannWindow = (0..<windowSize).map { i in
            0.5 * (1.0 - cosf(2.0 * Float.pi * Float(i) / Float(windowSize)))
        }
        prevTailLeft = [Float](repeating: 0, count: synthesisHop)
        prevTailRight = [Float](repeating: 0, count: synthesisHop)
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
            let neededEnd = maxStart + win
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
                crossfadeTail(into: chosenStart, outLeft: &outLeft, outRight: &outRight)
            }

            // Store tail of chosen frame AND natural continuation for next frame's similarity target
            for i in 0..<hop {
                prevTailLeft[i] = inLeft[chosenStart + hop + i]
                prevTailRight[i] = inRight[chosenStart + hop + i]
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

    /// Overlap-adds the fading-out half of the last frame with the fading-in half at `start`. The two windows sum to 1.
    private func crossfadeTail(into start: Int, outLeft: inout [Float], outRight: inout [Float]) {
        let hop = synthesisHop
        for i in 0..<hop {
            let fadeIn = hannWindow[i]
            let fadeOut = hannWindow[i + hop]
            outLeft.append(prevTailLeft[i] * fadeOut + inLeft[start + i] * fadeIn)
            outRight.append(prevTailRight[i] * fadeOut + inRight[start + i] * fadeIn)
        }
    }

    /// Overlap-adds `length` valid tail samples (`0..<synthesisHop`) using a matching raised-cosine ramp so
    /// partial tails near EOF finish smoothly without a step discontinuity.
    private func crossfadeTail(into start: Int, length: Int, outLeft: inout [Float], outRight: inout [Float]) {
        guard length > 0 else { return }
        let invLen = Float.pi / Float(length)
        for i in 0..<length {
            let fadeIn = 0.5 * (1.0 - cosf(invLen * Float(i)))
            let fadeOut = 1.0 - fadeIn
            outLeft.append(prevTailLeft[i] * fadeOut + inLeft[start + i] * fadeIn)
            outRight.append(prevTailRight[i] * fadeOut + inRight[start + i] * fadeIn)
        }
    }

    /// The start in `minStart...maxStart` where the input looks most like the natural continuation of the last frame.
    private func bestCorrelationOffset(minStart: Int, maxStart: Int, matchLength: Int? = nil) -> Int {
        guard maxStart > minStart else { return minStart }
        let length = min(synthesisHop, matchLength ?? synthesisHop)
        guard length > 0 else { return (minStart + maxStart) / 2 }
        // One offset for both channels. Choosing the stronger reference also
        // works for pure side signals which cancel completely in a mono sum.
        var l: Float = 0, r: Float = 0
        vDSP_svesq(prevTailLeft, 1, &l, vDSP_Length(length))
        vDSP_svesq(prevTailRight, 1, &r, vDSP_Length(length))
        guard max(l, r) > 1e-12 else { return (minStart + maxStart) / 2 }
        let reference = l >= r ? prevTailLeft : prevTailRight
        let input = l >= r ? inLeft : inRight

        return reference.withUnsafeBufferPointer { ref in
            input.withUnsafeBufferPointer { signal in
                // Above 48 kHz, search an averaged-down copy first and settle the exact sample afterwards.
                let factor = geometryScale
                guard factor > 1, length >= factor * 8, maxStart - minStart >= factor else {
                    return minStart + Self.bestMatch(
                        reference: ref.baseAddress!, length: length,
                        signal: signal.baseAddress! + minStart, offsets: maxStart - minStart + 1
                    )
                }
                func averaged(_ source: UnsafePointer<Float>, count: Int) -> [Float] {
                    var output = [Float](repeating: 0, count: count)
                    let filter = [Float](repeating: 1 / Float(factor), count: factor)
                    vDSP_desamp(source, factor, filter, &output, vDSP_Length(count), vDSP_Length(factor))
                    return output
                }
                let shortLength = length / factor
                let shortOffsets = (maxStart - minStart) / factor + 1
                let coarse = minStart + factor * Self.bestMatch(
                    reference: averaged(ref.baseAddress!, count: shortLength), length: shortLength,
                    signal: averaged(signal.baseAddress! + minStart, count: shortLength + shortOffsets - 1),
                    offsets: shortOffsets
                )
                let from = max(minStart, coarse - factor)
                let to = min(maxStart, coarse + factor)
                return from + Self.bestMatch(
                    reference: ref.baseAddress!, length: length,
                    signal: signal.baseAddress! + from, offsets: to - from + 1
                )
            }
        }
    }

    /// Offset with the highest normalised cross-correlation. `signal` holds `length + offsets - 1` samples.
    private static func bestMatch(
        reference: UnsafePointer<Float>,
        length: Int,
        signal: UnsafePointer<Float>,
        offsets: Int
    ) -> Int {
        var correlation = [Float](repeating: 0, count: offsets)
        vDSP_conv(signal, 1, reference, 1, &correlation, 1, vDSP_Length(offsets), vDSP_Length(length))
        var energy = 0.0
        for i in 0..<length { energy += Double(signal[i]) * Double(signal[i]) }
        var best = -Double.infinity
        var position = 0
        for offset in 0..<offsets {
            let score = Double(correlation[offset]) / max(1e-12, energy).squareRoot()
            if score > best {
                best = score
                position = offset
            }
            if offset + 1 < offsets {
                let leaving = Double(signal[offset]), entering = Double(signal[offset + length])
                energy += entering * entering - leaving * leaving
            }
        }
        return position
    }
}

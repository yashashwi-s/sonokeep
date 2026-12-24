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

    /// Tape-style speed never jumps: it moves to the new speed in 20 ms, and the filter fades over with it.
    private struct Glide {
        let from: Double
        let to: Double
        let length: Int
        /// Tiny extra speed, so that a glide back to normal speed ends exactly on a sample.
        let correction: Double
        let oldFilter: VarispeedFilter
        var position = 0

        /// Share of the new speed, a rounded step from 0 to 1.
        var share: Double { 0.5 - 0.5 * cos(Double.pi * (Double(position) + 0.5) / Double(length)) }
        var rate: Double {
            from + (to - from) * share + correction * (1 - cos(2 * Double.pi * (Double(position) + 0.5) / Double(length)))
        }
    }

    private var glide: Glide?
    /// Tape-style audio is still being played, although normal speed or kept pitch has been asked for.
    private var isLeavingTape = false
    /// The last frames that were played at normal speed. Starting tape-style speed from silence instead is a click.
    private var recentLeft: [Float] = []
    private var recentRight: [Float] = []
    private static let glideSeconds = 0.02
    /// As many frames as the widest filter reaches back.
    private static let historyFrames = 64

    public init(sampleRate: Double = 44_100.0) {
        self.sampleRate = max(8_000.0, sampleRate)
        rebuildWindowGeometry()
    }

    public var currentRate: Double { rate }
    public var isPitchPreserved: Bool { preservePitch }
    private var precise = false
    public var isIdentity: Bool { isNormalSpeed && !isLeavingTape }
    private var isNormalSpeed: Bool { precise ? rate == 1 : abs(rate - 1.0) < 0.001 }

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

    /// Changes the speed of music that is playing, without a click and without losing a frame.
    ///
    /// Frames that must be played at normal speed before the next `process` result are put into `outLeft` and
    /// `outRight`; their number is returned. `offset` is how many frames further in the song the player then is than
    /// counting frames times speed says: the join picks the best matching place, and a glide passes other speeds.
    /// `immediately` ends tape-style speed without a glide, for output whose samples must not be touched from here on.
    public func change(
        rate newRate: Double,
        preservePitch newPreservePitch: Bool,
        immediately: Bool = false,
        outLeft: inout [Float],
        outRight: inout [Float]
    ) -> (drained: Int, offset: Double) {
        outLeft.removeAll(keepingCapacity: true)
        outRight.removeAll(keepingCapacity: true)
        let target = max(0.5, min(2.0, newRate))
        if immediately {
            let waiting = Double(bufferedInputFrameCount)
            let count = waiting > 0 ? flush(outLeft: &outLeft, outRight: &outRight) : 0
            reset()
            precise = false
            rate = target
            preservePitch = newPreservePitch
            return (count, waiting - Double(count))
        }
        let wasTape = isLeavingTape || (!preservePitch && !isNormalSpeed)
        var drained = 0, offset = 0.0
        if !wasTape {
            if bufferedInputFrameCount > 0 {
                let waiting = Double(inLeft.count) - readCursor
                drained = flush(outLeft: &outLeft, outRight: &outRight)
                offset = waiting - Double(drained)
                remember(outLeft, outRight, frames: drained)
            } else {
                reset(keepingRecent: true)
            }
        }
        precise = false
        let playing = !wasTape || isLeavingTape ? 1 : rate
        rate = target
        preservePitch = newPreservePitch
        let isTape = !newPreservePitch && !isNormalSpeed
        isLeavingTape = wasTape && !isTape
        guard wasTape || isTape else { return (drained, offset) }
        if !wasTape { primeVarispeed() }
        let next = isTape ? target : 1
        return (drained, offset + Double(glideFrames) * (playing - next) / 2)
    }

    /// Keeps the end of music that is played at normal speed without passing through `process`.
    public func remember(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, frames: Int) {
        let count = min(frames, Self.historyFrames)
        guard count > 0 else { return }
        recentLeft.append(contentsOf: UnsafeBufferPointer(start: left + frames - count, count: count))
        recentRight.append(contentsOf: UnsafeBufferPointer(start: right + frames - count, count: count))
        let surplus = recentLeft.count - Self.historyFrames
        if surplus > 0 {
            recentLeft.removeFirst(surplus)
            recentRight.removeFirst(surplus)
        }
    }

    /// Sets the speed for music that starts afresh. While music plays, use `change`.
    public func configure(rate: Double, preservePitch: Bool, sampleRate: Double) {
        let clampedRate = max(0.5, min(2.0, rate))
        let clampedSR = max(8_000.0, sampleRate)
        let srChanged = abs(clampedSR - self.sampleRate) >= 1.0
        let modeChanged = (preservePitch != self.preservePitch)
        let nextIsIdentity = abs(clampedRate - 1.0) < 0.001
        let identityChanged = isLeavingTape || (nextIsIdentity != self.isIdentity)
        precise = false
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
        reset(keepingRecent: false)
    }

    private func reset(keepingRecent: Bool) {
        if !keepingRecent {
            recentLeft.removeAll(keepingCapacity: true)
            recentRight.removeAll(keepingCapacity: true)
        }
        glide = nil
        isLeavingTape = false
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

        if preservePitch, !isLeavingTape {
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
        if isVarispeedPrimed {
            return finishVarispeed(outLeft: &outLeft, outRight: &outRight)
        }
        var start = min(inLeft.count, max(0, Int(readCursor.rounded(.down))))
        let hop = synthesisHop
        if preservePitch, hasPreviousFrame, inLeft.count >= hop {
            // The last frame is still fading out. Join it to the rest instead of cutting it off with a click. Above
            // 1.5x less than a frame may be left ahead; then the join reaches back into what is kept for the search.
            let latest = inLeft.count - hop
            start = bestCorrelationOffset(
                minStart: max(0, min(latest, start - searchTolerance)),
                maxStart: min(latest, start + searchTolerance)
            )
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

    // MARK: - Varispeed (preservePitch == false)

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

        /// The sound at a position between two samples, or nil when the filter needs samples that are not there yet.
        @inline(__always)
        func frame(
            at cursor: Double,
            left: UnsafeBufferPointer<Float>,
            right: UnsafeBufferPointer<Float>,
            taps: UnsafePointer<Float>
        ) -> (left: Float, right: Float)? {
            let index = Int(cursor)
            guard index + halfWidth < left.count else { return nil }
            let first = index - halfWidth + 1
            guard first >= 0 else { return (left[index], right[index]) }
            let width = 2 * halfWidth
            let position = (cursor - Double(index)) * Double(Self.phaseCount)
            let phase = min(Self.phaseCount - 1, Int(position))
            let blend = Float(position - Double(phase))
            let row = taps + phase * width
            let length = vDSP_Length(width)
            var l0: Float = 0, l1: Float = 0, r0: Float = 0, r1: Float = 0
            vDSP_dotpr(left.baseAddress! + first, 1, row, 1, &l0, length)
            vDSP_dotpr(left.baseAddress! + first, 1, row + width, 1, &l1, length)
            vDSP_dotpr(right.baseAddress! + first, 1, row, 1, &r0, length)
            vDSP_dotpr(right.baseAddress! + first, 1, row + width, 1, &r1, length)
            return (l0 + (l1 - l0) * blend, r0 + (r1 - r0) * blend)
        }
    }

    private var glideFrames: Int { max(1, Int(sampleRate * Self.glideSeconds)) }

    /// Puts the frames played last in front of the input; at the start of the music that is silence.
    private func primeVarispeed() {
        let missing = Self.historyFrames - recentLeft.count
        inLeft.insert(contentsOf: recentLeft, at: 0)
        inRight.insert(contentsOf: recentRight, at: 0)
        inLeft.insert(contentsOf: repeatElement(0, count: missing), at: 0)
        inRight.insert(contentsOf: repeatElement(0, count: missing), at: 0)
        readCursor += Double(Self.historyFrames)
        isVarispeedPrimed = true
        varispeedFilter = nil
        glide = nil
    }

    /// The speed tape-style audio is heading for.
    private var varispeedTarget: Double { isLeavingTape ? 1 : rate }

    private func processVarispeed(outLeft: inout [Float], outRight: inout [Float]) -> Int {
        let isFresh = !isVarispeedPrimed
        if isFresh { primeVarispeed() }
        let n = inLeft.count
        let estimate = Int(Double(n) / 0.5) + 4
        outLeft.reserveCapacity(estimate)
        outRight.reserveCapacity(estimate)

        while true {
            if glide == nil, varispeedFilter?.rate != varispeedTarget {
                let target = varispeedTarget
                if isFresh {
                    varispeedFilter = VarispeedFilter(rate: target)
                } else {
                    // Music is playing: glide. A change during a glide waits for its end, at most 20 ms.
                    let old = varispeedFilter ?? VarispeedFilter(rate: 1)
                    let length = glideFrames
                    var correction = 0.0
                    if isLeavingTape {
                        let end = readCursor + Double(length) * (old.rate + target) / 2
                        correction = (end.rounded(.up) - end) / Double(length)
                    }
                    glide = Glide(from: old.rate, to: target, length: length, correction: correction, oldFilter: old)
                    varispeedFilter = VarispeedFilter(rate: target)
                }
            }
            guard let filter = varispeedFilter else { return 0 }
            guard let current = glide else {
                if isLeavingTape {
                    finishLeavingTape(outLeft: &outLeft, outRight: &outRight)
                    return outLeft.count
                }
                renderVarispeed(filter, outLeft: &outLeft, outRight: &outRight)
                break
            }
            guard renderGlide(current, into: filter, outLeft: &outLeft, outRight: &outRight) else { break }
            glide = nil
            if isLeavingTape { readCursor = readCursor.rounded() }
        }

        // Keep enough history for the widest filter, so a speed change while playing stays seamless.
        let consume = min(inLeft.count, max(0, Int(readCursor) - Self.historyFrames - 1))
        if consume > 0 {
            inLeft.removeFirst(consume)
            inRight.removeFirst(consume)
            readCursor -= Double(consume)
        }
        return outLeft.count
    }

    /// The song's end: the last frames are played at the speed of the ones before.
    private func finishVarispeed(outLeft: inout [Float], outRight: inout [Float]) -> Int {
        let end = Double(inLeft.count)
        inLeft.append(contentsOf: repeatElement(0, count: Self.historyFrames))
        inRight.append(contentsOf: repeatElement(0, count: Self.historyFrames))
        let start = readCursor
        let speed = varispeedTarget
        _ = processVarispeed(outLeft: &outLeft, outRight: &outRight)
        let count = min(outLeft.count, max(0, Int(((end - start) / speed).rounded(.up))))
        outLeft.removeLast(outLeft.count - count)
        outRight.removeLast(outRight.count - count)
        reset()
        return count
    }

    /// The glide has reached normal speed exactly on a sample: from here on the input is played as it is, or goes to
    /// the stage that keeps the pitch, whose first frame is untouched too.
    private func finishLeavingTape(outLeft: inout [Float], outRight: inout [Float]) {
        let start = Int(readCursor)
        let restLeft = Array(inLeft[start...]), restRight = Array(inRight[start...])
        let first = max(0, start - Self.historyFrames)
        let pastLeft = Array(inLeft[first..<start]), pastRight = Array(inRight[first..<start])
        reset()
        remember(pastLeft, pastRight, frames: pastLeft.count)
        if isIdentity {
            remember(restLeft, restRight, frames: restLeft.count)
            outLeft.append(contentsOf: restLeft)
            outRight.append(contentsOf: restRight)
        } else {
            inLeft = restLeft
            inRight = restRight
            _ = processWSOLA(outLeft: &outLeft, outRight: &outRight)
        }
    }

    /// Plays on at a steady speed as far as the input reaches.
    private func renderVarispeed(_ filter: VarispeedFilter, outLeft: inout [Float], outRight: inout [Float]) {
        inLeft.withUnsafeBufferPointer { left in
            inRight.withUnsafeBufferPointer { right in
                filter.taps.withUnsafeBufferPointer { taps in
                    while let frame = filter.frame(at: readCursor, left: left, right: right, taps: taps.baseAddress!) {
                        outLeft.append(frame.left)
                        outRight.append(frame.right)
                        readCursor += filter.rate
                    }
                }
            }
        }
    }

    /// Plays on while the speed moves. Returns false when the input ends before the glide does.
    private func renderGlide(
        _ start: Glide,
        into filter: VarispeedFilter,
        outLeft: inout [Float],
        outRight: inout [Float]
    ) -> Bool {
        var current = start
        inLeft.withUnsafeBufferPointer { left in
            inRight.withUnsafeBufferPointer { right in
                filter.taps.withUnsafeBufferPointer { newTaps in
                    current.oldFilter.taps.withUnsafeBufferPointer { oldTaps in
                        while current.position < current.length,
                              let new = filter.frame(at: readCursor, left: left, right: right, taps: newTaps.baseAddress!),
                              let old = current.oldFilter.frame(
                                  at: readCursor, left: left, right: right, taps: oldTaps.baseAddress!
                              ) {
                            let share = Float(current.share)
                            outLeft.append(old.left + (new.left - old.left) * share)
                            outRight.append(old.right + (new.right - old.right) * share)
                            readCursor += current.rate
                            current.position += 1
                        }
                    }
                }
            }
        }
        glide = current
        return current.position == current.length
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

    /// The start in `minStart...maxStart` where the input looks most like the natural continuation of the last frame.
    private func bestCorrelationOffset(minStart: Int, maxStart: Int) -> Int {
        guard maxStart > minStart else { return minStart }
        let hop = synthesisHop
        // One offset for both channels. Choosing the stronger reference also
        // works for pure side signals which cancel completely in a mono sum.
        var l: Float = 0, r: Float = 0
        vDSP_svesq(prevTailLeft, 1, &l, vDSP_Length(hop))
        vDSP_svesq(prevTailRight, 1, &r, vDSP_Length(hop))
        guard max(l, r) > 1e-12 else { return (minStart + maxStart) / 2 }
        let reference = l >= r ? prevTailLeft : prevTailRight
        let input = l >= r ? inLeft : inRight

        return reference.withUnsafeBufferPointer { ref in
            input.withUnsafeBufferPointer { signal in
                // Above 48 kHz, search an averaged-down copy first and settle the exact sample afterwards.
                let factor = geometryScale
                guard factor > 1 else {
                    return minStart + Self.bestMatch(
                        reference: ref.baseAddress!, length: hop,
                        signal: signal.baseAddress! + minStart, offsets: maxStart - minStart + 1
                    )
                }
                func averaged(_ source: UnsafePointer<Float>, count: Int) -> [Float] {
                    var output = [Float](repeating: 0, count: count)
                    let filter = [Float](repeating: 1 / Float(factor), count: factor)
                    vDSP_desamp(source, factor, filter, &output, vDSP_Length(count), vDSP_Length(factor))
                    return output
                }
                let shortHop = hop / factor
                let shortOffsets = (maxStart - minStart) / factor + 1
                let coarse = minStart + factor * Self.bestMatch(
                    reference: averaged(ref.baseAddress!, count: shortHop), length: shortHop,
                    signal: averaged(signal.baseAddress! + minStart, count: shortHop + shortOffsets - 1),
                    offsets: shortOffsets
                )
                let from = max(minStart, coarse - factor)
                let to = min(maxStart, coarse + factor)
                return from + Self.bestMatch(
                    reference: ref.baseAddress!, length: hop,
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

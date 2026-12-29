import Foundation

/// Wait-free POD segment boundary marker passed from the background decode thread
/// to the real-time audio render thread so ReplayGain and track transitions occur
/// at the exact output sample frame with zero gap and zero allocations.
public struct MobileGaplessSegmentMarker: Sendable, Equatable {
    public var ringFrame: UInt64
    public var markerID: UInt64
    public var generation: UInt64
    public var trackStartSeconds: Double
    public var replayGainLinear: Float
    public var replayGainBypassed: Bool
    public var preventClipping: Bool
    public var sampleRate: Double
    public var wasCrossfaded: Bool
    public var effectiveRate: Double
    public var isLoopWrap: Bool
    /// The first frame of a song or place that was jumped to. Its gain comes in along with the fades around the jump.
    public var isNewStream: Bool = false

    public static let empty = MobileGaplessSegmentMarker(
        ringFrame: 0,
        markerID: 0,
        generation: 0,
        trackStartSeconds: 0.0,
        replayGainLinear: 1.0,
        replayGainBypassed: true,
        preventClipping: true,
        sampleRate: 48_000.0,
        wasCrossfaded: false,
        effectiveRate: 1.0,
        isLoopWrap: false
    )

    public init(
        ringFrame: UInt64,
        markerID: UInt64,
        generation: UInt64,
        trackStartSeconds: Double = 0.0,
        replayGainLinear: Float = 1.0,
        replayGainBypassed: Bool = true,
        preventClipping: Bool = true,
        sampleRate: Double = 48_000.0,
        wasCrossfaded: Bool = false,
        effectiveRate: Double = 1.0,
        isLoopWrap: Bool = false,
        isNewStream: Bool = false
    ) {
        self.ringFrame = ringFrame
        self.markerID = markerID
        self.generation = generation
        self.trackStartSeconds = trackStartSeconds
        self.replayGainLinear = replayGainLinear
        self.replayGainBypassed = replayGainBypassed
        self.preventClipping = preventClipping
        self.sampleRate = sampleRate
        self.wasCrossfaded = wasCrossfaded
        self.effectiveRate = effectiveRate
        self.isLoopWrap = isLoopWrap
        self.isNewStream = isNewStream
    }
}

/// Wait-free POD render event pushed from the real-time audio thread and drained on `@MainActor`.
public struct MobileRenderEvent: Sendable, Equatable {
    public enum Kind: UInt8, Sendable, Equatable {
        case none = 0
        case segmentAdvanced = 1
        case streamCompleted = 2
        case sleepFadeFinished = 3
        case practiceWrap = 4
    }

    public var kind: Kind
    public var generation: UInt64
    public var markerID: UInt64

    public static let empty = MobileRenderEvent(kind: .none, generation: 0, markerID: 0)

    public init(kind: Kind, generation: UInt64, markerID: UInt64 = 0) {
        self.kind = kind
        self.generation = generation
        self.markerID = markerID
    }
}

/// Power-of-two wait-free Single-Producer Single-Consumer queue for trivial POD structs.
/// Allocates once at initialization; push/peek/pop perform zero locks and zero heap allocations.
public final class MobileLockFreePODQueue<Element>: @unchecked Sendable {
    public let capacity: Int
    private let mask: UInt64
    private let storage: UnsafeMutablePointer<Element>
    private let writeIndex = CompatAtomicUInt64(0)
    private let readIndex = CompatAtomicUInt64(0)

    public init(capacityPowerOfTwo: Int = 64, defaultValue: Element) {
        var cap = 4
        while cap < capacityPowerOfTwo { cap <<= 1 }
        self.capacity = cap
        self.mask = UInt64(cap - 1)
        self.storage = UnsafeMutablePointer<Element>.allocate(capacity: cap)
        self.storage.initialize(repeating: defaultValue, count: cap)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    public var count: Int {
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .acquiring)
        let diff = Int64(bitPattern: w &- r)
        if diff <= 0 { return 0 }
        if diff >= Int64(capacity) { return capacity }
        return Int(diff)
    }

    public var isEmpty: Bool {
        count == 0
    }

    public var availableCapacity: Int {
        max(0, capacity - count)
    }

    @discardableResult
    public func push(_ value: Element) -> Bool {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        if Int64(bitPattern: w &- r) >= Int64(capacity) {
            return false
        }
        storage[Int(w & mask)] = value
        writeIndex.store(w &+ 1, ordering: .releasing)
        return true
    }

    public func peek() -> Element? {
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        guard Int64(bitPattern: w &- r) > 0 else { return nil }
        return storage[Int(r & mask)]
    }

    public func pop() -> Element? {
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)
        guard Int64(bitPattern: w &- r) > 0 else { return nil }
        let value = storage[Int(r & mask)]
        readIndex.store(r &+ 1, ordering: .releasing)
        return value
    }

    /// Resets indices (caller must ensure both producer and consumer are quiescent).
    public func reset() {
        writeIndex.store(0, ordering: .releasing)
        readIndex.store(0, ordering: .releasing)
    }
}

/// Bounded wait-free Single-Producer Single-Consumer stereo Float32 PCM ring buffer
/// designed for low-memory iOS/iPadOS background playback (< 50 MB total screen-off budget).
///
/// Producer: background decode queue.
/// Consumer: real-time `AVAudioSourceNode` render callback.
public final class MobileGaplessRingBuffer: @unchecked Sendable {
    public let capacityFrames: Int
    private let mask: UInt64
    private let leftStorage: UnsafeMutablePointer<Float>
    private let rightStorage: UnsafeMutablePointer<Float>
    private let writeIndex = CompatAtomicUInt64(0)
    private let readIndex = CompatAtomicUInt64(0)
    private let flushRequested = CompatAtomicBool(false)
    private let flushTargetWriteFrame = CompatAtomicUInt64(0)
    /// Where the music that is heard now ends. Another flush before the next read moves the target, but not this.
    private let heardMusicEnd = CompatAtomicUInt64(0)
    /// Where the music ends when nothing more of it comes, see `fadeOutAtTheEnd()`.
    private let announcedEnd = CompatAtomicUInt64(0)

    /// What a flush cuts off is not thrown away at once: a wave that ends in the middle clicks. Its next few milliseconds
    /// fade out while what follows, a new song or another place in this one, fades in. Used by the consumer only.
    let fadeFrames: Int
    private let fadeOut: UnsafeMutablePointer<Float>
    private let tailLeft: UnsafeMutablePointer<Float>
    private let tailRight: UnsafeMutablePointer<Float>
    private var tailPosition: Int
    private var fadeInPosition: Int
    private var endFadeStart: UInt64 = 0
    private var endFadeEnd: UInt64 = 0

    /// Returns a bounded power-of-two capacity holding ~2-4 seconds of stereo Float32 PCM
    /// while capping RAM strictly <= 4 MB (<= 1 MB at 44.1/48 kHz, <= 2 MB at 96 kHz).
    public static func recommendedCapacityFrames(
        forSampleRate sampleRate: Double,
        targetSeconds: Double = 2.5
    ) -> Int {
        let clampedRate = max(8_000.0, min(384_000.0, sampleRate))
        let clampedSeconds = max(1.0, min(4.0, targetSeconds))
        let desiredFrames = max(65_536, Int(ceil(clampedRate * clampedSeconds)))
        var cap = 1024
        // Cap at 524,288 frames (4 MB total for stereo Float32) to preserve < 50 MB background memory.
        while cap < desiredFrames && cap < 524_288 {
            cap <<= 1
        }
        return cap
    }

    /// Approximate allocated PCM storage footprint in bytes (left + right Float32 buffers).
    public var memoryFootprintBytes: Int {
        capacityFrames * 2 * MemoryLayout<Float>.size
    }

    @inline(__always)
    public static func clampedUsedFrames(write w: UInt64, read r: UInt64, capacity: Int) -> Int {
        let signedDiff = Int64(bitPattern: w &- r)
        if signedDiff <= 0 { return 0 }
        if signedDiff >= Int64(capacity) { return capacity }
        return Int(signedDiff)
    }

    /// - Parameter fadeFrames: length of the fades around a flush. 0 cuts.
    public init(capacityPowerOfTwo: Int = 131_072, fadeFrames: Int = 0) {
        var cap = 1024
        while cap < capacityPowerOfTwo { cap <<= 1 }
        self.capacityFrames = cap
        self.mask = UInt64(cap - 1)
        self.leftStorage = UnsafeMutablePointer<Float>.allocate(capacity: cap)
        self.rightStorage = UnsafeMutablePointer<Float>.allocate(capacity: cap)
        self.leftStorage.initialize(repeating: 0, count: cap)
        self.rightStorage.initialize(repeating: 0, count: cap)

        let fade = max(0, min(fadeFrames, cap))
        self.fadeFrames = fade
        self.fadeOut = UnsafeMutablePointer<Float>.allocate(capacity: max(1, fade))
        self.tailLeft = UnsafeMutablePointer<Float>.allocate(capacity: max(1, fade))
        self.tailRight = UnsafeMutablePointer<Float>.allocate(capacity: max(1, fade))
        self.fadeOut.initialize(repeating: 0, count: max(1, fade))
        self.tailLeft.initialize(repeating: 0, count: max(1, fade))
        self.tailRight.initialize(repeating: 0, count: max(1, fade))
        for i in 0..<fade { fadeOut[i] = Float(0.5 + 0.5 * cos(Double.pi * Double(i) / Double(fade))) }
        self.tailPosition = fade
        self.fadeInPosition = fade
    }

    deinit {
        leftStorage.deallocate()
        rightStorage.deallocate()
        fadeOut.deallocate()
        tailLeft.deallocate()
        tailRight.deallocate()
    }

    public var currentWriteFrame: UInt64 {
        writeIndex.load(ordering: .acquiring)
    }

    public var currentReadFrame: UInt64 {
        readIndex.load(ordering: .acquiring)
    }

    /// The first frame the next `read` takes: behind everything a waiting flush is going to skip.
    var nextReadFrame: UInt64 {
        let r = readIndex.load(ordering: .acquiring)
        guard flushRequested.load(ordering: .acquiring) else { return r }
        let target = flushTargetWriteFrame.load(ordering: .acquiring)
        return Int64(bitPattern: target &- r) > 0 ? target : r
    }

    public var isFlushPending: Bool {
        flushRequested.load(ordering: .acquiring)
    }

    public var availableToRead: Int {
        var r = readIndex.load(ordering: .acquiring)
        if flushRequested.load(ordering: .acquiring) {
            let target = flushTargetWriteFrame.load(ordering: .acquiring)
            if Int64(bitPattern: target &- r) > 0 {
                r = target
            }
        }
        let w = writeIndex.load(ordering: .acquiring)
        return Self.clampedUsedFrames(write: w, read: r, capacity: capacityFrames)
    }

    public var availableToWrite: Int {
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        return max(0, capacityFrames - Self.clampedUsedFrames(write: w, read: r, capacity: capacityFrames))
    }

    /// Resets indices (caller must ensure both producer and consumer are quiescent).
    public func reset() {
        flushRequested.store(false, ordering: .releasing)
        flushTargetWriteFrame.store(0, ordering: .releasing)
        announcedEnd.store(0, ordering: .releasing)
        endFadeStart = 0
        endFadeEnd = 0
        writeIndex.store(0, ordering: .releasing)
        readIndex.store(0, ordering: .releasing)
        tailPosition = fadeFrames
        fadeInPosition = fadeFrames
    }

    /// Called by the producer when it stops writing for a while, because another song is being opened. Should that take
    /// longer than the buffer lasts, the music fades out at its end instead of breaking off in the middle of a wave.
    func fadeOutAtTheEnd() {
        announcedEnd.store(writeIndex.load(ordering: .relaxed), ordering: .releasing)
    }

    /// Takes over a newly announced end. The fade is shorter when fewer frames are left. Consumer only.
    private func noteAnnouncedEnd(from r: UInt64) {
        let end = announcedEnd.load(ordering: .acquiring)
        guard end != endFadeEnd, fadeFrames > 0 else { return }
        endFadeEnd = end
        endFadeStart = end &- UInt64(min(fadeFrames, Self.clampedUsedFrames(write: end, read: r, capacity: capacityFrames)))
    }

    @inline(__always)
    private func endGain(at frame: UInt64) -> Float {
        let done = Int64(bitPattern: frame &- endFadeStart), length = Int64(bitPattern: endFadeEnd &- endFadeStart)
        return done > 0 && done < length ? fadeOut[Int(done) * fadeFrames / Int(length)] : 1
    }

    /// Requests a lock-free consumer-owned flush up to the current `writeIndex`.
    /// Safe while the real-time render thread is active.
    @discardableResult
    public func requestFlush() -> UInt64 {
        let target = writeIndex.load(ordering: .acquiring)
        if !flushRequested.load(ordering: .acquiring) { heardMusicEnd.store(target, ordering: .releasing) }
        flushTargetWriteFrame.store(target, ordering: .releasing)
        flushRequested.store(true, ordering: .releasing)
        return target
    }

    /// Flushes buffered frames: advances `readIndex` synchronously only when `consumerIsStopped == true`,
    /// otherwise defers to the consumer thread via `requestFlush()`.
    @discardableResult
    public func flush(consumerIsStopped: Bool) -> UInt64 {
        let target = writeIndex.load(ordering: .acquiring)
        if consumerIsStopped {
            flushRequested.store(false, ordering: .releasing)
            flushTargetWriteFrame.store(target, ordering: .releasing)
            readIndex.store(target, ordering: .releasing)
            return target
        }
        return requestFlush()
    }

    @discardableResult
    public func write(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        frameCount: Int
    ) -> Int {
        guard frameCount > 0 else { return 0 }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)
        let free = max(0, capacityFrames - Self.clampedUsedFrames(write: w, read: r, capacity: capacityFrames))
        let count = min(frameCount, free)
        guard count > 0 else { return 0 }

        let startPos = Int(w & mask)
        let firstPart = min(count, capacityFrames - startPos)
        let secondPart = count - firstPart

        leftStorage.advanced(by: startPos).update(from: left, count: firstPart)
        rightStorage.advanced(by: startPos).update(from: right, count: firstPart)

        if secondPart > 0 {
            leftStorage.update(from: left.advanced(by: firstPart), count: secondPart)
            rightStorage.update(from: right.advanced(by: firstPart), count: secondPart)
        }

        writeIndex.store(w &+ UInt64(count), ordering: .releasing)
        return count
    }

    /// Frames from the buffer, or from the end of what a flush cut off when there are none yet.
    @discardableResult
    public func read(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> Int {
        guard frameCount > 0 else { return 0 }
        var r = readIndex.load(ordering: .relaxed)
        noteAnnouncedEnd(from: r)
        applyFlush(from: &r)
        let w = writeIndex.load(ordering: .acquiring)
        let avail = Self.clampedUsedFrames(write: w, read: r, capacity: capacityFrames)
        let count = min(frameCount, avail)
        guard count > 0 else { return mixTail(left: left, right: right, frameCount: frameCount, filled: 0) }

        let startPos = Int(r & mask)
        let firstPart = min(count, capacityFrames - startPos)
        let secondPart = count - firstPart

        left.update(from: leftStorage.advanced(by: startPos), count: firstPart)
        right.update(from: rightStorage.advanced(by: startPos), count: firstPart)

        if secondPart > 0 {
            left.advanced(by: firstPart).update(from: leftStorage, count: secondPart)
            right.advanced(by: firstPart).update(from: rightStorage, count: secondPart)
        }

        readIndex.store(r &+ UInt64(count), ordering: .releasing)
        if Int64(bitPattern: endFadeEnd &- r) > 0, Int64(bitPattern: r &+ UInt64(count) &- endFadeStart) > 0 {
            for i in 0..<count {
                let gain = endGain(at: r &+ UInt64(i))
                left[i] *= gain
                right[i] *= gain
            }
        }
        if fadeInPosition < fadeFrames {
            let fading = min(count, fadeFrames - fadeInPosition)
            for i in 0..<fading {
                let gain = 1 - fadeOut[fadeInPosition + i]
                left[i] *= gain
                right[i] *= gain
            }
            fadeInPosition += fading
        }
        return mixTail(left: left, right: right, frameCount: frameCount, filled: count)
    }

    /// Only the end of what a flush cut off. What was written after it stays in the buffer.
    func readTail(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        var r = readIndex.load(ordering: .relaxed)
        noteAnnouncedEnd(from: r)
        applyFlush(from: &r)
        return mixTail(left: left, right: right, frameCount: frameCount, filled: 0)
    }

    private func applyFlush(from r: inout UInt64) {
        if flushRequested.exchange(false, ordering: .acquiringAndReleasing) {
            let target = flushTargetWriteFrame.load(ordering: .acquiring)
            if Int64(bitPattern: target &- r) > 0 {
                // Before `readIndex` moves, because the producer may write over these frames right after.
                keepTail(from: r, count: min(fadeFrames, Self.clampedUsedFrames(write: heardMusicEnd.load(ordering: .acquiring), read: r, capacity: capacityFrames)))
                r = target
                readIndex.store(r, ordering: .releasing)
            } else {
                // The buffer had run dry. After the silence the music fades in too.
                fadeInPosition = 0
            }
        }
    }

    /// Faded copy of the frames a flush is about to skip, over a shorter time when only a few are left. If an earlier tail is still sounding, its rest goes on in this one.
    private func keepTail(from r: UInt64, count: Int) {
        guard fadeFrames > 0 else { return }
        let fadedIn = fadeInPosition
        for i in 0..<fadeFrames {
            let rest = tailPosition + i
            var l = rest < fadeFrames ? tailLeft[rest] : 0
            var rr = rest < fadeFrames ? tailRight[rest] : 0
            if i < count {
                let position = Int((r &+ UInt64(i)) & mask)
                let gain = endGain(at: r &+ UInt64(i)) * fadeOut[i * fadeFrames / count] * (fadedIn + i < fadeFrames ? 1 - fadeOut[fadedIn + i] : 1)
                l += leftStorage[position] * gain
                rr += rightStorage[position] * gain
            }
            tailLeft[i] = l
            tailRight[i] = rr
        }
        tailPosition = 0
        fadeInPosition = 0
    }

    /// - Returns: how many frames hold sound now.
    private func mixTail(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        filled: Int
    ) -> Int {
        guard tailPosition < fadeFrames else { return filled }
        let count = min(frameCount, fadeFrames - tailPosition)
        for i in 0..<count {
            left[i] = (i < filled ? left[i] : 0) + tailLeft[tailPosition + i]
            right[i] = (i < filled ? right[i] : 0) + tailRight[tailPosition + i]
        }
        tailPosition += count
        return max(filled, count)
    }
}

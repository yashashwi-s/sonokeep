import Foundation

/// Exactly one render producer and one serial consumer. All payloads and
/// headers live until the owning render state has quiesced. Producer cursors
/// are never reset by a seek or a subscription change.
final class ProbeSlabs: @unchecked Sendable {
    static let capacity = 256
    static let frames = 512
    static let scratchFrames = 8192

    struct Header {
        var epoch: UInt64 = 0
        var generation: UInt64 = 0
        var start: UInt64 = 0
        var count = 0
        var sampleRate = 0.0
        var mediaOrigin = 0.0
        var rate = 1.0
        var dropped: UInt64 = 0
        var reliable = false
        var hasDry = false
        var delayFrames = 0
    }

    private let gate = CompatAtomicUInt64(0)
    private let difference = CompatAtomicUInt64(0)
    private let head = CompatAtomicUInt64(0)
    private let tail = CompatAtomicUInt64(0)
    private let gaps = CompatAtomicUInt64(0)
    private let headers = UnsafeMutablePointer<Header>.allocate(capacity: capacity)
    private let pcm = UnsafeMutablePointer<Float>.allocate(capacity: capacity * frames * 4)
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: scratchFrames * 2)
    private var dryCount = 0
    private var dryEpoch: UInt64 = 0
    private var output: UInt64 = 0
    private var dropped: UInt64 = 0
    var droppedGapCount: UInt64 { gaps.load(ordering: .acquiring) }
    var enabled: Bool { gate.load(ordering: .acquiring) != 0 }

    init() {
        headers.initialize(repeating: Header(), count: Self.capacity)
        pcm.initialize(repeating: 0, count: Self.capacity * Self.frames * 4)
        scratch.initialize(repeating: 0, count: Self.scratchFrames * 2)
    }

    deinit {
        headers.deinitialize(count: Self.capacity)
        headers.deallocate()
        pcm.deallocate()
        scratch.deallocate()
    }

    func enable(epoch: UInt64) { gate.store(epoch, ordering: .releasing) }
    func armDifference(_ armed: Bool) { difference.store(armed ? 1 : 0, ordering: .releasing) }

    /// Quiescent-only reset (only call when both producer and consumer are stopped, e.g. teardown or tests).
    func resetQuiescent() {
        gate.store(0, ordering: .releasing)
        difference.store(0, ordering: .releasing)
        head.store(0, ordering: .releasing)
        tail.store(0, ordering: .releasing)
        gaps.store(0, ordering: .releasing)
        dryCount = 0
        dryEpoch = 0
        output = 0
        dropped = 0
        for i in 0..<Self.capacity {
            headers[i] = Header()
        }
    }

    @inline(__always)
    func beginChunk() {
        dryCount = 0
        dryEpoch = gate.load(ordering: .acquiring)
    }

    @inline(__always)
    func captureDry(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, count: Int) {
        guard dryEpoch != 0, difference.load(ordering: .acquiring) != 0, count > 0,
              dryCount + count <= Self.scratchFrames else { return }
        (scratch + dryCount).update(from: left, count: count)
        (scratch + Self.scratchFrames + dryCount).update(from: right, count: count)
        dryCount += count
    }

    @inline(__always)
    func push(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, count: Int, sampleRate: Double,
              generation: UInt64, mediaStart: Double, rate: Double, reliable: Bool, isDoP: Bool = false,
              delayFrames: Int = 0) {
        guard !isDoP, count > 0 else { return }
        let epoch = gate.load(ordering: .acquiring)
        guard epoch != 0 else { return }
        let start = output
        output &+= UInt64(count)
        let dry = reliable && dryEpoch == epoch && dryCount == count && difference.load(ordering: .acquiring) != 0
        let limit = tail.load(ordering: .acquiring)
        var w = head.load(ordering: .acquiring)
        var offset = 0
        while offset < count {
            guard w &- limit < UInt64(Self.capacity) else {
                dropped &+= 1
                gaps.store(dropped, ordering: .releasing)
                break
            }
            let index = Int(w & 255)
            let n = min(Self.frames, count - offset)
            let dest = pcm + index * Self.frames * 4
            dest.update(from: left + offset, count: n)
            (dest + Self.frames).update(from: right + offset, count: n)
            if dry {
                (dest + 2 * Self.frames).update(from: scratch + offset, count: n)
                (dest + 3 * Self.frames).update(from: scratch + Self.scratchFrames + offset, count: n)
            }
            headers[index] = Header(epoch: epoch, generation: generation, start: start &+ UInt64(offset), count: n,
                sampleRate: sampleRate, mediaOrigin: mediaStart + Double(offset) * rate / sampleRate, rate: rate,
                dropped: dropped, reliable: reliable, hasDry: dry, delayFrames: delayFrames)
            w &+= 1
            offset += n
        }
        head.store(w, ordering: .releasing)
    }

    /// Consumer only. The pointer is borrowed until body returns.
    func drain(_ body: (Header, UnsafePointer<Float>) -> Void) {
        let stop = head.load(ordering: .acquiring)
        var r = tail.load(ordering: .acquiring)
        while r != stop {
            let i = Int(r & 255)
            body(headers[i], UnsafePointer(pcm + i * Self.frames * 4))
            r &+= 1
            tail.store(r, ordering: .releasing)
        }
    }
}

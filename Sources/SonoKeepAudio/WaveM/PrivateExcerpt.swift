import Foundation
import SonoKeepCore

public struct StereoExcerpt: Sendable {
    public var left, right: [Float]
    public init(left: [Float], right: [Float]) { self.left = left; self.right = right }

    mutating func fade(sampleRate: Double, gain: Float) {
        let n = left.count
        let ramp = max(1, Int(sampleRate * 0.005))
        for i in 0..<n {
            let g = gain * Float(min(ramp, i, n - 1 - i)) / Float(ramp)
            left[i] *= g
            right[i] *= g
        }
    }
}

public enum BenchError: Error, LocalizedError, Sendable, Equatable {
    case unavailable
    case stale
    case uncertain
    case busy
    case unsupported

    public var errorDescription: String? {
        switch self {
        case .unavailable: return String(localized: "Bench or private audition is unavailable on the current output.")
        case .stale: return String(localized: "The captured audio epoch is no longer current.")
        case .uncertain: return String(localized: "Source mapping or capture continuity is uncertain.")
        case .busy: return String(localized: "Private audio replay buffer is busy.")
        case .unsupported: return String(localized: "Unsupported audio format or parameter.")
        }
    }
}

public struct PrivateExcerpt: Sendable {
    public let dry, wet, delta: StereoExcerpt
    public let gain: Float

    /// The first preRollFrames prime the filter and are never replayed.
    public init(left: [Float], right: [Float], sampleRate: Double, preset: CrossfeedPreset,
                preRollFrames: Int = 0) throws {
        guard sampleRate.isFinite, (8000...1_536_000).contains(sampleRate),
              left.count == right.count, preRollFrames >= 0, left.count > preRollFrames,
              left.count - preRollFrames <= Int(2 * sampleRate),
              left.allSatisfy(\.isFinite), right.allSatisfy(\.isFinite) else { throw BenchError.unavailable }
        var l = left, r = right
        CrossfeedDSP(preset: preset, sampleRate: sampleRate).processStereo(left: &l, right: &r, frameCount: left.count)
        var a = StereoExcerpt(left: Array(left.dropFirst(preRollFrames)), right: Array(right.dropFirst(preRollFrames)))
        var b = StereoExcerpt(left: Array(l.dropFirst(preRollFrames)), right: Array(r.dropFirst(preRollFrames)))
        var d = b
        var peak: Float = 0
        for i in a.left.indices {
            d.left[i] -= a.left[i]
            d.right[i] -= a.right[i]
            peak = max(peak, abs(a.left[i]), abs(a.right[i]), abs(b.left[i]), abs(b.right[i]), abs(d.left[i]), abs(d.right[i]))
        }
        gain = peak > 0 ? min(1, 0.89 / peak) : 1
        a.fade(sampleRate: sampleRate, gain: gain)
        b.fade(sampleRate: sampleRate, gain: gain)
        d.fade(sampleRate: sampleRate, gain: gain)
        dry = a
        wet = b
        delta = d
    }

    public subscript(output: CrossfeedListen) -> StereoExcerpt {
        switch output { case .dry: return dry; case .wet: return wet; case .difference: return delta }
    }

    static func decode(track: Track, range: Range<Double>, sampleRate: Double) throws -> StereoExcerpt {
        guard range.lowerBound.isFinite, range.upperBound.isFinite, range.lowerBound >= 0, !range.isEmpty,
              !track.filePath.contains("://"), track.filePath.hasPrefix("/"),
              (8000...768000).contains(sampleRate) else { throw BenchError.unavailable }
        let url = URL(fileURLWithPath: track.filePath)
        let info = try url.resourceValues(forKeys: [.volumeIsLocalKey, .isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard info.volumeIsLocal == true, info.isRegularFile == true,
              info.isUbiquitousItem != true || info.ubiquitousItemDownloadingStatus == .current else { throw BenchError.unavailable }
        let decoder = try AudioDecoderFactory.open(url: url, format: track.format, startSeconds: track.cueStartSeconds,
                                                   endSeconds: track.cueEndSeconds, preferDoP: false, decimationFactor: .factor32)
        defer { decoder.close() }
        guard !decoder.format.isDoP else { throw BenchError.unsupported }
        try decoder.seek(toSeconds: range.lowerBound)
        let resampler = StreamingStereoResampler(inputRate: decoder.format.sampleRate, outputRate: sampleRate)
        let n = Int(min(6, range.upperBound - range.lowerBound) * sampleRate)
        var l = [Float](repeating: 0, count: n), r = l
        var done = 0
        while done < n {
            try Task.checkCancellation()
            let read = try l.withUnsafeMutableBufferPointer { a in
                try r.withUnsafeMutableBufferPointer { b in
                    try resampler.readStereoFrames(from: decoder, left: a.baseAddress! + done,
                        right: b.baseAddress! + done, maxOutputFrames: min(4096, n - done))
                }
            }
            if read == 0 { break }
            done += read
        }
        guard done > 0 else { throw BenchError.unavailable }
        var result = StereoExcerpt(left: Array(l.prefix(done)), right: Array(r.prefix(done)))
        result.fade(sampleRate: sampleRate, gain: 1)
        return result
    }
}

/// Single control producer and render consumer. Buffers belong to the producer
/// until the render cursor releases a slot. The callback never releases storage.
final class PrivatePCMSource: @unchecked Sendable {
    private struct Slot {
        var data: UnsafeMutablePointer<Float>?
        var frames = 0
        var token: UInt64 = 0
    }
    private let slots = UnsafeMutablePointer<Slot>.allocate(capacity: 4)
    private let read = CompatAtomicUInt64(0), write = CompatAtomicUInt64(0), active = CompatAtomicUInt64(0)
    private let completedToken = CompatAtomicUInt64(0)
    private var offset = 0
    init() { slots.initialize(repeating: Slot(), count: 4) }
    deinit {
        for i in 0..<4 { slots[i].data?.deallocate() }
        slots.deinitialize(count: 4)
        slots.deallocate()
    }
    func stop() {
        active.store(0, ordering: .releasing)
    }
    var isActive: Bool {
        let a = active.load(ordering: .acquiring)
        return a != 0 && completedToken.load(ordering: .acquiring) != a
    }

    /// Atomically consumes a natural EOF completion event emitted by `render(...)` via CAS on `active`.
    /// Returns `true` at most once per completed private excerpt and never races with `stop()` or a newer `play()`.
    func consumeNaturalCompletion() -> Bool {
        let a = active.load(ordering: .acquiring)
        guard a != 0, completedToken.load(ordering: .acquiring) == a else { return false }
        return active.compareExchange(expected: a, desired: 0, ordering: .acquiringAndReleasing)
    }

    /// Quiescent-only reset (only call when render is stopped).
    func resetQuiescent() {
        active.store(0, ordering: .releasing)
        completedToken.store(0, ordering: .releasing)
        read.store(0, ordering: .releasing)
        write.store(0, ordering: .releasing)
        offset = 0
        for i in 0..<4 {
            slots[i].data?.deallocate()
            slots[i] = Slot()
        }
    }

    @MainActor func play(_ pcm: StereoExcerpt) throws {
        let w = write.load(ordering: .acquiring)
        let n = pcm.left.count
        guard w &- read.load(ordering: .acquiring) < 4, n > 0, pcm.right.count == n else { throw BenchError.busy }
        let slot = slots + Int(w & 3)
        slot.pointee.data?.deallocate()
        let data = UnsafeMutablePointer<Float>.allocate(capacity: 2 * n)
        pcm.left.withUnsafeBufferPointer { data.initialize(from: $0.baseAddress!, count: n) }
        pcm.right.withUnsafeBufferPointer { (data + n).initialize(from: $0.baseAddress!, count: n) }
        let nextToken = w &+ 1
        slot.pointee = Slot(data: data, frames: n, token: nextToken)
        active.store(nextToken, ordering: .releasing)
        write.store(nextToken, ordering: .releasing)
    }

    @inline(__always)
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, count: Int, gain: Float) -> Bool {
        var r = read.load(ordering: .acquiring)
        let w = write.load(ordering: .acquiring)
        let activeToken = active.load(ordering: .acquiring)
        if r == w {
            if activeToken != 0 && completedToken.load(ordering: .acquiring) != activeToken {
                left.update(repeating: 0, count: count)
                right.update(repeating: 0, count: count)
                return true
            }
            return false
        }
        while r != w {
            let slot = slots[Int(r & 3)]
            if activeToken != 0, slot.token == activeToken, let src = slot.data {
                let length = min(count, slot.frames - offset)
                for i in 0..<length {
                    left[i] = src[offset + i] * gain
                    right[i] = src[slot.frames + offset + i] * gain
                }
                if length < count {
                    (left + length).update(repeating: 0, count: count - length)
                    (right + length).update(repeating: 0, count: count - length)
                }
                offset += length
                if offset >= slot.frames {
                    offset = 0
                    read.store(r &+ 1, ordering: .releasing)
                    completedToken.store(slot.token, ordering: .releasing)
                }
                return true
            }
            offset = 0
            r &+= 1
            read.store(r, ordering: .releasing)
        }
        let latestActive = active.load(ordering: .acquiring)
        if latestActive != 0 && completedToken.load(ordering: .acquiring) != latestActive {
            left.update(repeating: 0, count: count)
            right.update(repeating: 0, count: count)
            return true
        }
        return false
    }
}

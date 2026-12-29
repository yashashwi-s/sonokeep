import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// `PCMStreamDecoder` adapter wrapping `NativeSandboxAudioReader` for SonoKeep's 5 built-in
/// native sandbox codecs (Opus, Ogg Vorbis, WavPack, Monkey's Audio APE, WMAv1/WMAv2),
/// supporting full CUE sheet sub-track windows and sample-accurate seeking with zero subprocesses.
public final class NativeCodecStreamDecoder: PCMStreamDecoder, @unchecked Sendable {
    public let url: URL
    public let format: DecodedAudioFormat

    private let lock = NSLock()
    private let reader: NativeSandboxAudioReader
    private let cueStartFrame: Int64
    private let cueEndFrame: Int64?
    private var absoluteFrame: Int64
    private var reachedEOF: Bool = false
    private var closed: Bool = false

    public init(
        url: URL,
        format hintFormat: AudioFormat? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil
    ) throws {
        let nativeReader = try NativeSandboxAudioReader(url: url, format: hintFormat)
        let info = nativeReader.format
        let sampleRate = info.sampleRate

        let rawStart = max(0, Int64(clamped: ((startSeconds ?? 0.0) * sampleRate).rounded()))
        let clampedStart = info.totalFrames > 0 ? min(rawStart, info.totalFrames) : rawStart

        let endFrame: Int64?
        if let endSec = endSeconds {
            let rawEnd = Int64(clamped: (endSec * sampleRate).rounded())
            let bounded = info.totalFrames > 0 ? min(rawEnd, info.totalFrames) : rawEnd
            endFrame = max(clampedStart, bounded)
        } else {
            endFrame = info.totalFrames > 0 ? info.totalFrames : nil
        }

        let effectiveTotalFrames: Int64
        if let end = endFrame {
            effectiveTotalFrames = max(0, end - clampedStart)
        } else {
            effectiveTotalFrames = max(0, info.totalFrames - clampedStart)
        }

        if clampedStart > 0 {
            try nativeReader.seek(toFrame: clampedStart)
        }

        self.url = url
        self.reader = nativeReader
        self.cueStartFrame = clampedStart
        self.cueEndFrame = endFrame
        self.absoluteFrame = clampedStart
        self.reachedEOF = (endFrame != nil && clampedStart >= endFrame!)
        self.format = DecodedAudioFormat(
            sampleRate: sampleRate,
            channels: info.channels,
            bitDepth: info.bitDepth,
            totalFrames: effectiveTotalFrames,
            codecName: info.codecName,
            decoderName: info.decoderName,
            isFloatingPoint: info.isFloatingPoint
        )
    }

    deinit {
        close()
    }

    public var currentFrame: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return max(0, absoluteFrame - cueStartFrame)
    }

    public var isAtEnd: Bool {
        lock.lock()
        defer { lock.unlock() }
        if closed || reachedEOF { return true }
        if let end = cueEndFrame, absoluteFrame >= end { return true }
        return false
    }

    public func readFrames(
        into interleavedBuffer: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        guard !closed, !reachedEOF, maxFrames > 0 else { return 0 }

        var toRequest = maxFrames
        if let end = cueEndFrame {
            let remaining = end - absoluteFrame
            if remaining <= 0 {
                reachedEOF = true
                return 0
            }
            toRequest = min(toRequest, Int(remaining))
        }

        let read = try reader.readFrames(into: interleavedBuffer, maxFrames: toRequest)
        if read == 0 {
            reachedEOF = true
            return 0
        }
        // A WavPack file can hold samples that are infinite. The limiter would turn the music down for a moment at each of them.
        if format.isFloatingPoint {
            for index in 0..<(read * format.channels) where !interleavedBuffer[index].isFinite { interleavedBuffer[index] = 0 }
        }

        absoluteFrame += Int64(read)
        if let end = cueEndFrame, absoluteFrame >= end {
            reachedEOF = true
        }
        return read
    }

    public func seek(toFrame frame: Int64) throws {
        lock.lock()
        defer { lock.unlock() }

        guard !closed else { return }
        let targetAbs = cueStartFrame + max(0, min(frame, (cueEndFrame ?? .max) - cueStartFrame))

        try reader.seek(toFrame: targetAbs)
        absoluteFrame = targetAbs
        reachedEOF = (cueEndFrame != nil && targetAbs >= cueEndFrame!)
    }

    public func close() {
        lock.lock()
        closed = true
        lock.unlock()
        reader.close()
    }
}

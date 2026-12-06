import Foundation
import AudioToolbox
import CSonoKeepCodecs
import SonoKeepCore

/// Unified in-process PCM Float32 decoder for SonoKeep's 5 built-in sandbox-native codecs:
/// Ogg Opus (CoreAudio `kAudioFormatOpus`), Ogg Vorbis (`sk_vorbis`), WavPack (`sk_wavpack`),
/// Monkey's Audio APE (`sk_ape`), and Windows Media Audio WMAv1/WMAv2 (`sk_wma`).
///
/// Runs 100% in-process with zero `Process()` calls and zero FFmpeg dependency.
public final class NativeSandboxAudioReader: @unchecked Sendable {
    public struct FormatInfo: Sendable, Equatable {
        public let sampleRate: Double
        public let channels: Int
        public let bitDepth: Int
        public let totalFrames: Int64
        public let codecName: String
        public let decoderName: String

        public var durationSeconds: Double {
            guard sampleRate > 0, totalFrames > 0 else { return 0 }
            return Double(totalFrames) / sampleRate
        }
    }

    private enum Backend {
        case opus(NativeOpusDecoder)
        case vorbis(OpaquePointer)
        case wavpack(OpaquePointer)
        case ape(OpaquePointer)
        case wma(OpaquePointer)
    }

    public static let supportedFormats: Set<AudioFormat> = [.opus, .ogg, .wavpack, .ape, .wma]

    public static func supports(_ format: AudioFormat) -> Bool {
        supportedFormats.contains(format)
    }

    public let url: URL
    public let audioFormat: AudioFormat
    public let format: FormatInfo

    private let lock = NSLock()
    private var backend: Backend?
    private var _currentFrame: Int64 = 0
    private var reachedEOF: Bool = false
    private var closed: Bool = false

    public init(url: URL, format hintFormat: AudioFormat? = nil) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }

        let resolved: AudioFormat
        if let hintFormat, Self.supports(hintFormat) {
            resolved = hintFormat
        } else {
            let headData = (try? Self.readHeaderPrefix(url: url, maxBytes: 128)) ?? Data()
            resolved = MetadataIO.detectFormat(data: headData, fileExtension: url.pathExtension)
        }

        guard Self.supports(resolved) else {
            throw SonoKeepError.unsupportedFormat("NativeSandboxAudioReader does not support \(resolved.displayName) (\(url.lastPathComponent)).")
        }

        self.url = url
        self.audioFormat = resolved

        switch resolved {
        case .opus:
            let dec = try NativeOpusDecoder(url: url)
            self.backend = .opus(dec)
            self.format = FormatInfo(
                sampleRate: dec.info.sampleRate,
                channels: dec.info.channels,
                bitDepth: dec.info.bitDepth,
                totalFrames: dec.info.totalFrames,
                codecName: "Opus",
                decoderName: "SonoKeep Native Ogg Opus (CoreAudio)"
            )

        case .ogg:
            var info = SKCodecInfo()
            var err = SK_CODEC_OK
            guard let ptr = url.path.withCString({ sk_vorbis_open_file($0, &info, &err) }) else {
                throw Self.mapCError(err, codec: "Ogg Vorbis", fileName: url.lastPathComponent)
            }
            self.backend = .vorbis(ptr)
            self.format = Self.makeFormatInfo(from: info, fallbackCodec: "Ogg Vorbis", decoderName: "SonoKeep Native Vorbis I")

        case .wavpack:
            var info = SKCodecInfo()
            var err = SK_CODEC_OK
            guard let ptr = url.path.withCString({ sk_wavpack_open_file($0, &info, &err) }) else {
                throw Self.mapCError(err, codec: "WavPack", fileName: url.lastPathComponent)
            }
            self.backend = .wavpack(ptr)
            self.format = Self.makeFormatInfo(from: info, fallbackCodec: "WavPack", decoderName: "SonoKeep Native WavPack")

        case .ape:
            var info = SKCodecInfo()
            var err = SK_CODEC_OK
            guard let ptr = url.path.withCString({ sk_ape_open_file($0, &info, &err) }) else {
                throw Self.mapCError(err, codec: "Monkey's Audio", fileName: url.lastPathComponent)
            }
            self.backend = .ape(ptr)
            self.format = Self.makeFormatInfo(from: info, fallbackCodec: "Monkey's Audio", decoderName: "SonoKeep Native APE")

        case .wma:
            var info = SKCodecInfo()
            var err = SK_CODEC_OK
            guard let ptr = url.path.withCString({ sk_wma_open_file($0, &info, &err) }) else {
                throw Self.mapCError(err, codec: "WMA", fileName: url.lastPathComponent)
            }
            self.backend = .wma(ptr)
            self.format = Self.makeFormatInfo(from: info, fallbackCodec: "WMA", decoderName: "SonoKeep Native WMA")

        default:
            throw SonoKeepError.unsupportedFormat("Unsupported native sandbox codec: \(resolved.displayName)")
        }
    }

    deinit {
        close()
    }

    public var currentFrame: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return _currentFrame
    }

    public var isAtEnd: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed || reachedEOF
    }

    /// Reads up to `maxFrames` interleaved Float32 frames into `interleavedBuffer`.
    /// Returns the number of frames read (0 at EOF).
    public func readFrames(
        into interleavedBuffer: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        guard !closed, !reachedEOF, maxFrames > 0, let active = backend else { return 0 }

        switch active {
        case .opus(let dec):
            let read = try dec.readFrames(into: interleavedBuffer, maxFrames: maxFrames)
            if read == 0 {
                reachedEOF = true
            } else {
                _currentFrame += Int64(read)
            }
            return read

        case .vorbis(let ptr):
            var err = SK_CODEC_OK
            let read = sk_vorbis_read_f32(ptr, interleavedBuffer, Int64(maxFrames), &err)
            return try handleCReadResult(read, err: err, codec: "Ogg Vorbis")

        case .wavpack(let ptr):
            var err = SK_CODEC_OK
            let read = sk_wavpack_read_f32(ptr, interleavedBuffer, Int64(maxFrames), &err)
            return try handleCReadResult(read, err: err, codec: "WavPack")

        case .ape(let ptr):
            var err = SK_CODEC_OK
            let read = sk_ape_read_f32(ptr, interleavedBuffer, Int64(maxFrames), &err)
            return try handleCReadResult(read, err: err, codec: "Monkey's Audio")

        case .wma(let ptr):
            var err = SK_CODEC_OK
            let read = sk_wma_read_f32(ptr, interleavedBuffer, Int64(maxFrames), &err)
            return try handleCReadResult(read, err: err, codec: "WMA")
        }
    }

    /// Seeks to an absolute PCM frame position from the start of the stream.
    public func seek(toFrame frame: Int64) throws {
        lock.lock()
        defer { lock.unlock() }

        guard !closed, let active = backend else { return }
        let clamped = max(0, format.totalFrames > 0 ? min(frame, format.totalFrames) : frame)

        switch active {
        case .opus(let dec):
            try dec.seek(toFrame: clamped)
            _currentFrame = clamped
            reachedEOF = (format.totalFrames > 0 && clamped >= format.totalFrames)

        case .vorbis(let ptr):
            let status = sk_vorbis_seek(ptr, clamped)
            try handleCSeekStatus(status, targetFrame: clamped, codec: "Ogg Vorbis")

        case .wavpack(let ptr):
            let status = sk_wavpack_seek(ptr, clamped)
            try handleCSeekStatus(status, targetFrame: clamped, codec: "WavPack")

        case .ape(let ptr):
            let status = sk_ape_seek(ptr, clamped)
            try handleCSeekStatus(status, targetFrame: clamped, codec: "Monkey's Audio")

        case .wma(let ptr):
            let status = sk_wma_seek(ptr, clamped)
            try handleCSeekStatus(status, targetFrame: clamped, codec: "WMA")
        }
    }

    public func close() {
        lock.lock()
        closed = true
        let active = backend
        backend = nil
        lock.unlock()

        guard let active else { return }
        switch active {
        case .opus(let dec):
            dec.close()
        case .vorbis(let ptr):
            sk_vorbis_close(ptr)
        case .wavpack(let ptr):
            sk_wavpack_close(ptr)
        case .ape(let ptr):
            sk_ape_close(ptr)
        case .wma(let ptr):
            sk_wma_close(ptr)
        }
    }

    // MARK: - High-Level Analysis Helpers (ReplayGain, DR14, Fingerprinting)

    /// Decodes the entire file into planar Float32 channels (`channels[ch][frame]`) at its native sample rate.
    public static func decodePlanarFloatPCM(from url: URL) throws -> (channels: [[Float]], sampleRate: Double) {
        let reader = try NativeSandboxAudioReader(url: url)
        defer { reader.close() }

        let chCount = max(1, min(8, reader.format.channels))
        let sampleRate = reader.format.sampleRate
        var planar = Array(repeating: [Float](), count: chCount)
        if reader.format.totalFrames > 0 && reader.format.totalFrames <= 60_000_000 {
            let cap = Int(reader.format.totalFrames)
            for ch in 0..<chCount {
                planar[ch].reserveCapacity(cap)
            }
        }

        let chunkFrames = 8192
        var interleaved = [Float](repeating: 0, count: chunkFrames * chCount)

        while true {
            let read = try interleaved.withUnsafeMutableBufferPointer { buf in
                try reader.readFrames(into: buf.baseAddress!, maxFrames: chunkFrames)
            }
            if read == 0 { break }
            for f in 0..<read {
                let base = f * chCount
                for ch in 0..<chCount {
                    planar[ch].append(interleaved[base + ch])
                }
            }
        }

        return (planar, sampleRate)
    }

    /// Decodes up to `maxSeconds` of audio downmixed to mono and resampled cleanly to `targetSampleRate`.
    public static func decodeMonoFloatPCM(
        from url: URL,
        targetSampleRate: Double,
        maxSeconds: Double
    ) throws -> [Float] {
        let reader = try NativeSandboxAudioReader(url: url)
        defer { reader.close() }

        let srcRate = reader.format.sampleRate
        let chCount = max(1, min(8, reader.format.channels))
        guard srcRate > 0, targetSampleRate > 0 else { return [] }

        let maxSourceFrames = Int(ceil(srcRate * maxSeconds)) + 1024
        var monoSource: [Float] = []
        monoSource.reserveCapacity(min(maxSourceFrames, 262_144))

        let chunkFrames = 8192
        var interleaved = [Float](repeating: 0, count: chunkFrames * chCount)
        let invCh = 1.0 / Float(chCount)

        while monoSource.count < maxSourceFrames {
            let remaining = maxSourceFrames - monoSource.count
            let toRead = min(chunkFrames, remaining)
            let read = try interleaved.withUnsafeMutableBufferPointer { buf in
                try reader.readFrames(into: buf.baseAddress!, maxFrames: toRead)
            }
            if read == 0 { break }
            if chCount == 1 {
                monoSource.append(contentsOf: interleaved.prefix(read))
            } else {
                for f in 0..<read {
                    let base = f * chCount
                    var sum: Float = 0
                    for ch in 0..<chCount {
                        sum += interleaved[base + ch]
                    }
                    monoSource.append(sum * invCh)
                }
            }
        }

        guard !monoSource.isEmpty else { return [] }
        let maxOutFrames = Int(targetSampleRate * maxSeconds)
        if abs(srcRate - targetSampleRate) < 1.0 {
            return Array(monoSource.prefix(maxOutFrames))
        }

        return resampleMono(monoSource, from: srcRate, to: targetSampleRate, maxOutputFrames: maxOutFrames)
    }

    /// Resamples mono Float32 PCM using macOS `AudioConverter` (high-quality anti-aliased CoreAudio SRC)
    /// with a clean linear fallback if the system converter cannot be instantiated.
    private static func resampleMono(
        _ input: [Float],
        from srcRate: Double,
        to dstRate: Double,
        maxOutputFrames: Int
    ) -> [Float] {
        var inDesc = AudioStreamBasicDescription(
            mSampleRate: srcRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var outDesc = inDesc
        outDesc.mSampleRate = dstRate

        var convRef: AudioConverterRef?
        if AudioConverterNew(&inDesc, &outDesc, &convRef) == noErr, let conv = convRef {
            defer { AudioConverterDispose(conv) }

            final class PCMFeed {
                let ptr: UnsafePointer<Float>
                let count: Int
                var offset: Int = 0
                init(ptr: UnsafePointer<Float>, count: Int) {
                    self.ptr = ptr
                    self.count = count
                }
            }

            let expectedOut = min(maxOutputFrames, max(1, Int((Double(input.count) * dstRate / srcRate).rounded())))
            var output = [Float](repeating: 0, count: expectedOut)

            let produced: Int = input.withUnsafeBufferPointer { inBuf in
                guard let base = inBuf.baseAddress else { return 0 }
                let feed = PCMFeed(ptr: base, count: input.count)
                let proc: AudioConverterComplexInputDataProc = { _, ioPkts, ioData, _, userData in
                    let f = Unmanaged<PCMFeed>.fromOpaque(userData!).takeUnretainedValue()
                    let avail = f.count - f.offset
                    if avail <= 0 {
                        ioPkts.pointee = 0
                        return noErr
                    }
                    let take = min(avail, Int(ioPkts.pointee))
                    ioPkts.pointee = UInt32(take)
                    ioData.pointee.mNumberBuffers = 1
                    ioData.pointee.mBuffers.mNumberChannels = 1
                    ioData.pointee.mBuffers.mDataByteSize = UInt32(take * 4)
                    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: f.ptr.advanced(by: f.offset))
                    f.offset += take
                    return noErr
                }

                var outFrames = UInt32(expectedOut)
                let st = output.withUnsafeMutableBytes { outRaw in
                    var abl = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: 1,
                            mDataByteSize: outFrames * 4,
                            mData: outRaw.baseAddress
                        )
                    )
                    return AudioConverterFillComplexBuffer(
                        conv,
                        proc,
                        Unmanaged.passUnretained(feed).toOpaque(),
                        &outFrames,
                        &abl,
                        nil
                    )
                }
                return (st == noErr && outFrames > 0) ? Int(outFrames) : 0
            }

            if produced > 0 {
                if produced < output.count {
                    output.removeSubrange(produced..<output.count)
                }
                return output
            }
        }

        // Fallback linear interpolation resampler
        let ratio = srcRate / dstRate
        let outCount = min(maxOutputFrames, max(1, Int(Double(input.count) / ratio)))
        var out = [Float](repeating: 0, count: outCount)
        let lastIdx = input.count - 1
        for i in 0..<outCount {
            let pos = Double(i) * ratio
            let idx = Int(pos)
            if idx >= lastIdx {
                out[i] = input[lastIdx]
            } else {
                let frac = Float(pos - Double(idx))
                out[i] = input[idx] * (1.0 - frac) + input[idx + 1] * frac
            }
        }
        return out
    }

    // MARK: - Helpers

    private func handleCReadResult(_ read: Int64, err: SKCodecError, codec: String) throws -> Int {
        if read < 0 {
            reachedEOF = true
            throw Self.mapCError(err, codec: codec, fileName: url.lastPathComponent)
        }
        if read == 0 {
            reachedEOF = true
            return 0
        }
        _currentFrame += read
        return Int(read)
    }

    private func handleCSeekStatus(_ status: SKCodecError, targetFrame: Int64, codec: String) throws {
        guard status == SK_CODEC_OK else {
            throw Self.mapCError(status, codec: codec, fileName: url.lastPathComponent)
        }
        _currentFrame = targetFrame
        reachedEOF = (format.totalFrames > 0 && targetFrame >= format.totalFrames)
    }

    private static func makeFormatInfo(
        from info: SKCodecInfo,
        fallbackCodec: String,
        decoderName: String
    ) -> FormatInfo {
        let name: String = withUnsafeBytes(of: info.codec_name) { raw in
            let bytes = raw.prefix { $0 != 0 }
            let decoded = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return decoded.isEmpty ? fallbackCodec : decoded
        }
        return FormatInfo(
            sampleRate: Double(max(1, info.sample_rate)),
            channels: max(1, Int(info.channels)),
            bitDepth: max(8, Int(info.bit_depth)),
            totalFrames: max(0, info.total_frames),
            codecName: name,
            decoderName: decoderName
        )
    }

    private static func mapCError(_ err: SKCodecError, codec: String, fileName: String) -> SonoKeepError {
        switch err {
        case SK_CODEC_ERR_IO:
            return .fileNotFound(fileName)
        case SK_CODEC_ERR_UNSUPPORTED:
            return .unsupportedFormat("Unsupported \(codec) stream in \(fileName).")
        case SK_CODEC_ERR_FORMAT, SK_CODEC_ERR_CORRUPT:
            return .corruptFile("Invalid or corrupt \(codec) stream in \(fileName).")
        default:
            return .audioEngineError("\(codec) decoder error (\(err.rawValue)) for \(fileName).")
        }
    }

    private static func readHeaderPrefix(url: URL, maxBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return (try handle.read(upToCount: maxBytes)) ?? Data()
    }
}

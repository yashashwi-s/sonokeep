import Foundation
import AudioToolbox
import CSonoKeepCodecs
import SonoKeepCore

/// Unified in-process PCM Float32 decoder for SonoKeep's 4 built-in sandbox-native codecs:
/// Ogg Opus (CoreAudio `kAudioFormatOpus`), Ogg Vorbis (`sk_vorbis`), WavPack (`sk_wavpack`),
/// and Monkey's Audio APE (`sk_ape`).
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
        public var isFloatingPoint = false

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
    }

    public static let supportedFormats: Set<AudioFormat> = [.opus, .ogg, .wavpack, .ape]

    public static func supports(_ format: AudioFormat) -> Bool {
        supportedFormats.contains(format)
    }

    public let url: URL
    public let audioFormat: AudioFormat
    public let format: FormatInfo

    private let lock = NSLock()
    private var backend: Backend?
    /// The songs of a chained Opus file, and which of them the decoder is for. The other decoders do this themselves.
    private var opusParts: [NativeOpusDecoder.Part] = []
    private var opusPart = 0
    private var wavPackOrder: [Int]?
    private var leftOpusDamage = 0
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
            throw SonoKeepError.unsupportedFormat(String(localized: "NativeSandboxAudioReader does not support \(resolved.displayName) (\(url.lastPathComponent))."))
        }

        self.url = url
        self.audioFormat = resolved

        switch resolved {
        case .opus:
            let dec = try NativeOpusDecoder(url: url)
            let (parts, totalFrames) = dec.findParts()
            self.opusParts = parts
            self.backend = .opus(dec)
            self.format = FormatInfo(
                sampleRate: dec.info.sampleRate,
                channels: dec.info.channels,
                bitDepth: dec.info.bitDepth,
                totalFrames: totalFrames,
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
            self.wavPackOrder = info.channels > 2
                ? SurroundChannelOrder.toStandard(waveSpeakers: info.channel_mask, channels: Int(info.channels)) : nil
            self.format = Self.makeFormatInfo(from: info, fallbackCodec: "WavPack", decoderName: "SonoKeep Native WavPack")

        case .ape:
            var info = SKCodecInfo()
            var err = SK_CODEC_OK
            guard let ptr = url.path.withCString({ sk_ape_open_file($0, &info, &err) }) else {
                throw Self.mapCError(err, codec: "Monkey's Audio", fileName: url.lastPathComponent)
            }
            self.backend = .ape(ptr)
            self.format = Self.makeFormatInfo(from: info, fallbackCodec: "Monkey's Audio", decoderName: "SonoKeep Native APE")

        default:
            throw SonoKeepError.unsupportedFormat(String(localized: "Unsupported native sandbox codec: \(resolved.displayName)"))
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

    /// How many damaged places have been read so far. They are played as silence, so that the rest of the song is still heard.
    var damagedPlaces: Int {
        lock.lock()
        defer { lock.unlock() }
        switch backend {
        case .opus(let dec): return leftOpusDamage + dec.damagedPlaces
        case .vorbis(let ptr): return Int(sk_vorbis_damaged_places(ptr))
        case .wavpack(let ptr): return Int(sk_wavpack_damaged_places(ptr))
        case .ape(let ptr): return Int(sk_ape_damaged_places(ptr))
        case nil: return 0
        }
    }

    /// The error for a file with such places.
    var damageError: SonoKeepError {
        Self.mapCError(SK_CODEC_ERR_CORRUPT, codec: audioFormat.displayName, fileName: url.lastPathComponent)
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
            var read = try dec.readFrames(into: interleavedBuffer, maxFrames: maxFrames)
            while read == 0, opusPart + 1 < opusParts.count {
                read = try enterOpusPart(opusPart + 1, leaving: dec).readFrames(into: interleavedBuffer, maxFrames: maxFrames)
            }
            if read == 0 {
                reachedEOF = true
            } else {
                _currentFrame += Int64(read)
            }
            return read

        case .vorbis(let ptr):
            var err = SK_CODEC_OK
            let read = sk_vorbis_read_f32(ptr, interleavedBuffer, Int64(maxFrames), &err)
            let count = try handleCReadResult(read, err: err, codec: "Ogg Vorbis")
            if count > 0, format.channels >= 3 {
                Self.reorderVorbisToSMPTEInPlace(interleavedBuffer, channels: format.channels, frames: count)
            }
            return count

        case .wavpack(let ptr):
            var err = SK_CODEC_OK
            let read = sk_wavpack_read_f32(ptr, interleavedBuffer, Int64(maxFrames), &err)
            let count = try handleCReadResult(read, err: err, codec: "WavPack")
            if let wavPackOrder { SurroundChannelOrder.apply(wavPackOrder, to: interleavedBuffer, frames: count) }
            return count

        case .ape(let ptr):
            var err = SK_CODEC_OK
            let read = sk_ape_read_f32(ptr, interleavedBuffer, Int64(maxFrames), &err)
            return try handleCReadResult(read, err: err, codec: "Monkey's Audio")
        }
    }

    /// Seeks to an absolute PCM frame position from the start of the stream.
    public func seek(toFrame frame: Int64) throws {
        lock.lock()
        defer { lock.unlock() }

        guard !closed, let active = backend else { return }
        // Songs of unknown length have no end to stop at, and the decoders add to this number.
        let clamped = max(0, min(frame, format.totalFrames > 0 ? format.totalFrames : 1 << 53))

        switch active {
        case .opus(let dec):
            let index = opusParts.lastIndex { $0.firstFrame <= clamped } ?? 0
            let current = index == opusPart ? dec : try enterOpusPart(index, leaving: dec)
            try current.seek(toFrame: clamped - opusParts[index].firstFrame)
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
        }
    }

    /// Reorders Vorbis I / Ogg Opus surround channels in-place into SMPTE / Apple / WAVE channel order
    /// expected by `AudioPlaybackEngine` and CoreAudio (`3ch: L,R,C`, `5ch: L,R,C,Ls,Rs`,
    /// `6ch: L,R,C,LFE,Ls,Rs`, `7ch: L,R,C,LFE,Ls,Rs,Cs`, `8ch: L,R,C,LFE,Ls,Rs,Lrs,Rrs`).
    public static func reorderVorbisToSMPTEInPlace(
        _ buffer: UnsafeMutablePointer<Float>,
        channels: Int,
        frames: Int
    ) {
        guard frames > 0 else { return }
        switch channels {
        case 3:
            // Vorbis [L, C, R] -> SMPTE [L, R, C]
            for f in 0..<frames {
                let b = f * 3
                let c = buffer[b + 1]
                buffer[b + 1] = buffer[b + 2]
                buffer[b + 2] = c
            }
        case 5:
            // Vorbis [L, C, R, Ls, Rs] -> SMPTE [L, R, C, Ls, Rs]
            for f in 0..<frames {
                let b = f * 5
                let c = buffer[b + 1]
                buffer[b + 1] = buffer[b + 2]
                buffer[b + 2] = c
            }
        case 6:
            // Vorbis [L, C, R, Ls, Rs, LFE] -> SMPTE [L, R, C, LFE, Ls, Rs]
            for f in 0..<frames {
                let b = f * 6
                let c = buffer[b + 1]
                let r = buffer[b + 2]
                let ls = buffer[b + 3]
                let rs = buffer[b + 4]
                let lfe = buffer[b + 5]
                buffer[b + 1] = r
                buffer[b + 2] = c
                buffer[b + 3] = lfe
                buffer[b + 4] = ls
                buffer[b + 5] = rs
            }
        case 7:
            // Vorbis [L, C, R, SL, SR, RC, LFE] -> SMPTE [L, R, C, LFE, Ls, Rs, Cs]
            for f in 0..<frames {
                let b = f * 7
                let c = buffer[b + 1]
                let r = buffer[b + 2]
                let sl = buffer[b + 3]
                let sr = buffer[b + 4]
                let rc = buffer[b + 5]
                let lfe = buffer[b + 6]
                buffer[b + 1] = r
                buffer[b + 2] = c
                buffer[b + 3] = lfe
                buffer[b + 4] = sl
                buffer[b + 5] = sr
                buffer[b + 6] = rc
            }
        case 8:
            // Vorbis [L, C, R, SL, SR, RL, RR, LFE] -> SMPTE [L, R, C, LFE, Ls, Rs, Lrs, Rrs]
            for f in 0..<frames {
                let b = f * 8
                let c = buffer[b + 1]
                let r = buffer[b + 2]
                let sl = buffer[b + 3]
                let sr = buffer[b + 4]
                let rl = buffer[b + 5]
                let rr = buffer[b + 6]
                let lfe = buffer[b + 7]
                buffer[b + 1] = r
                buffer[b + 2] = c
                buffer[b + 3] = lfe
                buffer[b + 4] = sl
                buffer[b + 5] = sr
                buffer[b + 6] = rl
                buffer[b + 7] = rr
            }
        default:
            break
        }
    }

    // MARK: - High-Level Analysis Helpers (Fingerprinting)

    /// Decodes up to `maxSeconds` of audio downmixed to mono and resampled cleanly to `targetSampleRate`.
    public static func decodeMonoFloatPCM(
        from url: URL,
        targetSampleRate: Double,
        maxSeconds: Double
    ) throws -> [Float] {
        let reader = try NativeSandboxAudioReader(url: url)
        defer { reader.close() }

        let srcRate = reader.format.sampleRate
        let chCount = max(1, reader.format.channels)
        guard srcRate > 0, targetSampleRate > 0 else { return [] }

        let maxSourceFrames = Int(clamped: ceil(srcRate * maxSeconds)) + 1024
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

            let expectedOut = min(maxOutputFrames, max(1, Int(clamped: (Double(input.count) * dstRate / srcRate).rounded())))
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

    private func enterOpusPart(_ index: Int, leaving decoder: NativeOpusDecoder) throws -> NativeOpusDecoder {
        let next = try decoder.decoder(for: opusParts[index])
        leftOpusDamage += decoder.damagedPlaces
        decoder.close()
        backend = .opus(next)
        opusPart = index
        return next
    }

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
            decoderName: decoderName,
            isFloatingPoint: info.is_float != 0
        )
    }

    private static func mapCError(_ err: SKCodecError, codec: String, fileName: String) -> SonoKeepError {
        switch err {
        case SK_CODEC_ERR_IO:
            return .fileNotFound(fileName)
        case SK_CODEC_ERR_UNSUPPORTED:
            return .unsupportedFormat(String(localized: "Unsupported \(codec) stream in \(fileName)."))
        case SK_CODEC_ERR_FORMAT, SK_CODEC_ERR_CORRUPT:
            return .corruptFile(String(localized: "Invalid or corrupt \(codec) stream in \(fileName)."))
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

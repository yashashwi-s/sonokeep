import Foundation
import AudioToolbox
import SonoKeepCore
import SonoKeepMetadata

/// Describes the PCM stream properties produced by a `PCMStreamDecoder`.
public struct DecodedAudioFormat: Sendable, Equatable {
    public let sampleRate: Double
    public let channels: Int
    public let bitDepth: Int
    public let totalFrames: Int64
    public let codecName: String
    public let decoderName: String
    public let isDoP: Bool
    public let sourceDSDRate: Int?
    /// The file holds floating-point samples, so its bit depth counts differently from whole numbers.
    public let isFloatingPoint: Bool

    public var durationSeconds: Double {
        guard sampleRate > 0, totalFrames > 0 else { return 0 }
        return Double(totalFrames) / sampleRate
    }

    public init(
        sampleRate: Double,
        channels: Int,
        bitDepth: Int,
        totalFrames: Int64,
        codecName: String,
        decoderName: String,
        isDoP: Bool = false,
        sourceDSDRate: Int? = nil,
        isFloatingPoint: Bool = false
    ) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitDepth = bitDepth
        self.totalFrames = totalFrames
        self.codecName = codecName
        self.decoderName = decoderName
        self.isDoP = isDoP
        self.sourceDSDRate = sourceDSDRate
        self.isFloatingPoint = isFloatingPoint
    }
}

/// Unified pull-based interleaved Float32 PCM stream decoder supporting sample-accurate seeking
/// and CUE sheet sub-track windows.
public protocol PCMStreamDecoder: AnyObject, Sendable {
    var format: DecodedAudioFormat { get }
    var currentFrame: Int64 { get }
    var isAtEnd: Bool { get }

    /// Reads up to `maxFrames` interleaved Float32 frames into `interleavedBuffer`
    /// (`maxFrames * format.channels` Float elements). Returns frames read (0 at EOF).
    func readFrames(into interleavedBuffer: UnsafeMutablePointer<Float>, maxFrames: Int) throws -> Int

    /// Seeks relative to the start of the track (or CUE sub-track window).
    func seek(toFrame frame: Int64) throws

    /// Seeks relative to the start of the track (or CUE sub-track window) in seconds.
    func seek(toSeconds seconds: Double) throws

    /// Releases underlying OS file/process resources.
    func close()
}

public extension PCMStreamDecoder {
    func seek(toSeconds seconds: Double) throws {
        let frame = Int64(clamped: (max(0.0, seconds) * format.sampleRate).rounded())
        try seek(toFrame: frame)
    }
}

// MARK: - Native Apple ExtAudioFile Decoder (MP3, AAC, ALAC, FLAC, WAV, AIFF)

/// Native macOS `AudioToolbox` `ExtAudioFile` decoder delivering Float32 interleaved PCM
/// at native sample rate and channel count, with exact CUE sheet sub-track bounds.
public final class ExtAudioFileDecoder: PCMStreamDecoder, @unchecked Sendable {
    public let url: URL
    public let format: DecodedAudioFormat

    private let lock = NSLock()
    private var song: CoreAudioSongFile?
    private var extFile: ExtAudioFileRef? { song?.ext }
    private let fileFormatID: AudioFormatID
    private let fileTypeHint: AudioFileTypeID
    private let framesPerPacket: Int64
    private let channelOrder: [Int]?
    private let cueStartFrame: Int64
    private let cueEndFrame: Int64?
    private var absoluteFrame: Int64
    private var reachedEOF: Bool = false
    private var totalDecodedFrames: Int64 = 0
    private var _recoveredCorruptSpanCount: Int = 0

    /// Number of mid-file corrupted packet spans recovered during playback (e.g., damaged AAC frames).
    public var recoveredCorruptSpanCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _recoveredCorruptSpanCount
    }

    public init(
        url: URL,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil
    ) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }

        // Inspect real magic bytes BEFORE opening in CoreAudio so mismatched extensions
        // (e.g., FLAC renamed .mp3) use the true container parser and random bytes are rejected.
        guard let magicFormat = MetadataIO.detectMagicFormat(at: url) else {
            throw SonoKeepError.corruptFile("Unrecognized or corrupt audio header in \(url.lastPathComponent)")
        }

        let (song, usedHint) = try Self.openWithMagicFormat(url: url, magicFormat: magicFormat)
        let ext = song.ext

        do {
            var fileASBD = AudioStreamBasicDescription()
            var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            let fmtStatus = ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileDataFormat, &asbdSize, &fileASBD)
            guard fmtStatus == noErr, fileASBD.mSampleRate > 0, fileASBD.mChannelsPerFrame > 0 else {
                throw SonoKeepError.corruptFile("Invalid audio format in \(url.lastPathComponent)")
            }

            guard Self.isFormatID(fileASBD.mFormatID, compatibleWith: magicFormat) else {
                throw SonoKeepError.corruptFile(
                    "Audio stream codec mismatch in \(url.lastPathComponent) (detected \(magicFormat.displayName), CoreAudio reported \(fileASBD.mFormatID))"
                )
            }

            var fileLengthFrames: Int64 = 0
            var lenSize = UInt32(MemoryLayout<Int64>.size)
            _ = ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileLengthFrames, &lenSize, &fileLengthFrames)

            let sampleRate = fileASBD.mSampleRate
            let channels = Int(fileASBD.mChannelsPerFrame)
            let bitDepth = Self.resolveBitDepth(from: fileASBD)
            let codecName = Self.codecDisplayName(for: fileASBD.mFormatID, fallbackExtension: url.pathExtension)

            var clientASBD = Self.makeClientFloatASBD(sampleRate: sampleRate, channels: channels)
            let setStatus = ExtAudioFileSetProperty(
                ext,
                kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &clientASBD
            )
            guard setStatus == noErr else {
                throw SonoKeepError.audioEngineError("Unable to configure PCM audio format for \(url.lastPathComponent).")
            }

            let startFrame = max(0, Int64(clamped: ((startSeconds ?? 0.0) * sampleRate).rounded()))
            let clampedStart = fileLengthFrames > 0 ? min(startFrame, fileLengthFrames) : startFrame
            let endFrame: Int64?
            if let endSec = endSeconds {
                let rawEnd = Int64(clamped: (endSec * sampleRate).rounded())
                let bounded = fileLengthFrames > 0 ? min(rawEnd, fileLengthFrames) : rawEnd
                endFrame = max(clampedStart, bounded)
            } else {
                endFrame = fileLengthFrames > 0 ? fileLengthFrames : nil
            }

            let effectiveTotalFrames: Int64
            if let end = endFrame {
                effectiveTotalFrames = max(0, end - clampedStart)
            } else {
                effectiveTotalFrames = max(0, fileLengthFrames - clampedStart)
            }

            if clampedStart > 0 {
                let seekStatus = song.seek(toFrame: clampedStart)
                guard seekStatus == noErr else {
                    throw SonoKeepError.audioEngineError("Unable to seek to the CUE start position in \(url.lastPathComponent).")
                }
            }

            self.url = url
            self.song = song
            self.fileFormatID = fileASBD.mFormatID
            self.fileTypeHint = usedHint
            self.framesPerPacket = max(Int64(fileASBD.mFramesPerPacket), 1024)
            self.channelOrder = SurroundChannelOrder.toStandard(for: ext, channels: channels)
            self.cueStartFrame = clampedStart
            self.cueEndFrame = endFrame
            self.absoluteFrame = clampedStart
            self.format = DecodedAudioFormat(
                sampleRate: sampleRate,
                channels: channels,
                bitDepth: bitDepth,
                totalFrames: effectiveTotalFrames,
                codecName: codecName,
                decoderName: "Apple CoreAudio (ExtAudioFile)",
                isFloatingPoint: fileASBD.mFormatID == kAudioFormatLinearPCM && (fileASBD.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            )
        } catch {
            song.close()
            throw error
        }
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
        if reachedEOF { return true }
        if let end = cueEndFrame, absoluteFrame >= end { return true }
        return false
    }

    public func readFrames(
        into interleavedBuffer: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        guard let ext = extFile, maxFrames > 0, !reachedEOF else { return 0 }

        var framesToRequest = maxFrames
        if let end = cueEndFrame {
            let remaining = end - absoluteFrame
            if remaining <= 0 {
                reachedEOF = true
                return 0
            }
            framesToRequest = min(framesToRequest, Int(remaining))
        }

        let channels = format.channels
        var ioFrames = UInt32(framesToRequest)
        let byteSize = UInt32(framesToRequest * channels * MemoryLayout<Float>.size)

        var bufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(
                mNumberChannels: UInt32(channels),
                mDataByteSize: byteSize,
                mData: UnsafeMutableRawPointer(interleavedBuffer)
            )
        )

        let status = ExtAudioFileRead(ext, &ioFrames, &bufferList)
        let isAACStream = Self.isAACFormatID(fileFormatID)

        if status != noErr {
            if isAACStream {
                return try recoverFromCorruptAACFrameLocked(
                    into: interleavedBuffer,
                    maxFrames: framesToRequest
                )
            }
            throw SonoKeepError.audioEngineError("Unable to read audio frames from \(url.lastPathComponent).")
        }

        if ioFrames == 0 {
            // CoreAudio sometimes reports 0 frames early on a mid-file corrupt AAC packet rather than an OSStatus error.
            if isAACStream,
               let end = cueEndFrame,
               absoluteFrame + max(framesPerPacket * 2, 2048) < end {
                return try recoverFromCorruptAACFrameLocked(
                    into: interleavedBuffer,
                    maxFrames: framesToRequest
                )
            }
            reachedEOF = true
            return 0
        }

        let readCount = Int(ioFrames)
        Self.sanitizeNonFiniteSamples(interleavedBuffer, sampleCount: readCount * channels)
        if let channelOrder { SurroundChannelOrder.apply(channelOrder, to: interleavedBuffer, frames: readCount) }
        absoluteFrame += Int64(readCount)
        totalDecodedFrames += Int64(readCount)
        if let end = cueEndFrame, absoluteFrame >= end {
            reachedEOF = true
        }
        return readCount
    }

    private func recoverFromCorruptAACFrameLocked(
        into interleavedBuffer: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> Int {
        let channels = format.channels
        let limitFrame = cueEndFrame ?? (cueStartFrame + format.totalFrames)
        guard limitFrame > 0 else {
            reachedEOF = true
            return 0
        }

        let baseStep = max(framesPerPacket, 1024)
        var probeFrame = absoluteFrame + baseStep
        var attempts = 0
        let maxAttempts = 256

        while probeFrame < limitFrame && attempts < maxAttempts {
            attempts += 1

            // Reopen a fresh ExtAudioFile+AudioConverter if seeking on the existing one fails or after initial wedge
            if attempts == 1 || (attempts % 4 == 0) {
                reopenExtAudioFileLocked()
            }
            guard let ext = extFile else { break }

            let seekStatus = ExtAudioFileSeek(ext, probeFrame)
            if seekStatus == noErr {
                let remaining = Int(min(Int64(maxFrames), limitFrame - probeFrame))
                if remaining > 0 {
                    var probeIOFrames = UInt32(remaining)
                    let probeByteSize = UInt32(remaining * channels * MemoryLayout<Float>.size)
                    var probeBuf = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: UInt32(channels),
                            mDataByteSize: probeByteSize,
                            mData: UnsafeMutableRawPointer(interleavedBuffer)
                        )
                    )
                    let readStatus = ExtAudioFileRead(ext, &probeIOFrames, &probeBuf)
                    if readStatus == noErr && probeIOFrames > 0 {
                        let recovered = Int(probeIOFrames)
                        Self.sanitizeNonFiniteSamples(interleavedBuffer, sampleCount: recovered * channels)
                        if let channelOrder {
                            SurroundChannelOrder.apply(channelOrder, to: interleavedBuffer, frames: recovered)
                        }
                        absoluteFrame = probeFrame + Int64(recovered)
                        totalDecodedFrames += Int64(recovered)
                        _recoveredCorruptSpanCount += 1
                        if let end = cueEndFrame, absoluteFrame >= end {
                            reachedEOF = true
                        }
                        return recovered
                    }
                }
            }

            // Step packet-by-packet across small damage, then widen step for multi-second corrupt regions
            let stride: Int64
            if attempts < 32 {
                stride = baseStep
            } else if attempts < 96 {
                stride = baseStep * 4
            } else {
                stride = baseStep * 16
            }
            probeFrame += stride
        }

        reachedEOF = true
        absoluteFrame = limitFrame
        if totalDecodedFrames == 0 {
            throw SonoKeepError.corruptFile("AAC audio stream in \(url.lastPathComponent) contains no decodable frames.")
        }
        return 0
    }

    private func reopenExtAudioFileLocked() {
        guard let reopened = CoreAudioSongFile.open(url, typeHint: fileTypeHint).song else { return }
        var clientASBD = Self.makeClientFloatASBD(sampleRate: format.sampleRate, channels: format.channels)
        guard ExtAudioFileSetProperty(
            reopened.ext,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientASBD
        ) == noErr else {
            reopened.close()
            return
        }
        song?.close()
        song = reopened
    }

    public func seek(toFrame frame: Int64) throws {
        lock.lock()
        defer { lock.unlock() }

        guard let song else { return }
        // Measured from the end of this song, so a song of unknown length cannot push the sum past the limit.
        let targetAbs = cueStartFrame + max(0, min(frame, (cueEndFrame ?? .max) - cueStartFrame))

        let status = song.seek(toFrame: targetAbs)
        guard status == noErr else {
            throw SonoKeepError.audioEngineError("Unable to seek within \(url.lastPathComponent).")
        }

        absoluteFrame = targetAbs
        reachedEOF = (cueEndFrame != nil && targetAbs >= cueEndFrame!)
    }

    public func close() {
        lock.lock()
        let closing = song
        song = nil
        lock.unlock()
        closing?.close()
    }

    private static func makeClientFloatASBD(sampleRate: Double, channels: Int) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(channels * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }

    private static func sanitizeNonFiniteSamples(_ buffer: UnsafeMutablePointer<Float>, sampleCount: Int) {
        for i in 0..<sampleCount {
            if !buffer[i].isFinite {
                buffer[i] = 0
            }
        }
    }

    private static func isAACFormatID(_ formatID: AudioFormatID) -> Bool {
        formatID == kAudioFormatMPEG4AAC
            || formatID == kAudioFormatMPEG4AAC_HE
            || formatID == kAudioFormatMPEG4AAC_HE_V2
            || formatID == kAudioFormatMPEG4AAC_LD
            || formatID == kAudioFormatMPEG4AAC_ELD
    }

    private static func openWithMagicFormat(
        url: URL,
        magicFormat: AudioFormat
    ) throws -> (CoreAudioSongFile, AudioFileTypeID) {
        let hints = candidateFileTypeHints(for: magicFormat, url: url)
        guard !hints.isEmpty else {
            throw SonoKeepError.unsupportedFormat("\(magicFormat.displayName) is not supported by CoreAudio ExtAudioFile.")
        }
        var lastStatus: OSStatus = noErr
        for hint in hints {
            let (song, status) = CoreAudioSongFile.open(url, typeHint: hint)
            if let song { return (song, hint) }
            lastStatus = status
        }
        throw SonoKeepError.corruptFile(
            "Unable to open \(url.lastPathComponent) as \(magicFormat.displayName) (CoreAudio status \(lastStatus))."
        )
    }

    private static func candidateFileTypeHints(for format: AudioFormat, url: URL) -> [AudioFileTypeID] {
        switch format {
        case .flac:
            return [kAudioFileFLACType]
        case .mp3:
            return [kAudioFileMP3Type]
        case .wav:
            return [kAudioFileWAVEType]
        case .aiff:
            if let handle = try? FileHandle(forReadingFrom: url),
               let head = try? handle.read(upToCount: 12),
               head.count >= 12,
               String(decoding: head[8..<12], as: UTF8.self) == "AIFC" {
                try? handle.close()
                return [kAudioFileAIFCType, kAudioFileAIFFType]
            }
            return [kAudioFileAIFFType, kAudioFileAIFCType]
        case .aac, .alac:
            if let handle = try? FileHandle(forReadingFrom: url),
               let head = try? handle.read(upToCount: 12),
               head.count >= 12 {
                try? handle.close()
                if head[0] == 0xFF && (head[1] & 0xF6) == 0xF0 {
                    return [kAudioFileAAC_ADTSType, kAudioFileM4AType, kAudioFileMPEG4Type]
                }
                let brand = String(decoding: head[8..<12], as: UTF8.self)
                if brand == "mp42" || brand == "isom" || brand == "mp41" {
                    return [kAudioFileMPEG4Type, kAudioFileM4AType]
                }
            }
            return [kAudioFileM4AType, kAudioFileMPEG4Type, kAudioFileAAC_ADTSType]
        default:
            return []
        }
    }

    private static func isFormatID(_ formatID: AudioFormatID, compatibleWith magicFormat: AudioFormat) -> Bool {
        switch magicFormat {
        case .flac:
            return formatID == kAudioFormatFLAC
        case .mp3:
            return formatID == kAudioFormatMPEGLayer3
                || formatID == kAudioFormatMPEGLayer2
                || formatID == kAudioFormatMPEGLayer1
        case .wav:
            return formatID == kAudioFormatLinearPCM
                || formatID == kAudioFormatULaw
                || formatID == kAudioFormatALaw
        case .aiff:
            return formatID == kAudioFormatLinearPCM
                || formatID == kAudioFormatAppleIMA4
                || formatID == kAudioFormatULaw
                || formatID == kAudioFormatALaw
        case .aac, .alac:
            return isAACFormatID(formatID)
                || formatID == kAudioFormatAppleLossless
                || formatID == kAudioFormatFLAC
                || formatID == kAudioFormatOpus
        default:
            return false
        }
    }

    private static func resolveBitDepth(from asbd: AudioStreamBasicDescription) -> Int {
        if asbd.mBitsPerChannel > 0 {
            return Int(asbd.mBitsPerChannel)
        }
        // For ALAC / FLAC, CoreAudio encodes bit depth in mFormatFlags
        switch asbd.mFormatID {
        case kAudioFormatAppleLossless, kAudioFormatFLAC:
            switch asbd.mFormatFlags {
            case 1: return 16
            case 2: return 20
            case 3: return 24
            case 4: return 32
            default: return 16
            }
        default:
            return 16
        }
    }

    private static func codecDisplayName(for formatID: AudioFormatID, fallbackExtension: String) -> String {
        switch formatID {
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "AAC"
        case kAudioFormatLinearPCM:
            let ext = fallbackExtension.lowercased()
            return (ext == "aif" || ext == "aiff" || ext == "aifc") ? "AIFF" : "WAV (PCM)"
        default:
            return fallbackExtension.isEmpty ? "PCM" : fallbackExtension.uppercased()
        }
    }
}

// MARK: - DSD Stream Decoder Adapter

/// `PCMStreamDecoder` adapter wrapping `DSDDecoder` with CUE sub-track windowing and DoP / PCM-decimated modes.
public final class DSDStreamDecoder: PCMStreamDecoder, @unchecked Sendable {
    public let format: DecodedAudioFormat

    private let lock = NSLock()
    private let dsdDecoder: DSDDecoder
    private let cueStartFrame: Int64
    private let cueEndFrame: Int64
    private var relativeFrame: Int64 = 0
    private var closed: Bool = false

    public init(
        url: URL,
        preferDoP: Bool = false,
        decimationFactor: DSDDecimationFactor = .factor16,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil
    ) throws {
        let mode: DSDOutputMode = preferDoP ? .dop : .pcmDecimated(factor: decimationFactor)
        let decoder = try DSDDecoder(url: url, outputMode: mode)

        let outRate = Double(decoder.outputSampleRate)
        let startFrame = max(0, min(decoder.totalOutputFrames, Int64(clamped: ((startSeconds ?? 0.0) * outRate).rounded())))
        let endFrame: Int64
        if let endSec = endSeconds {
            endFrame = max(startFrame, min(decoder.totalOutputFrames, Int64(clamped: (endSec * outRate).rounded())))
        } else {
            endFrame = decoder.totalOutputFrames
        }

        if startFrame > 0 {
            try decoder.seek(toOutputFrame: startFrame)
        }

        self.dsdDecoder = decoder
        self.cueStartFrame = startFrame
        self.cueEndFrame = endFrame

        let dsdBadge = "DSD\(decoder.header.dsdMultiple)"
        self.format = DecodedAudioFormat(
            sampleRate: outRate,
            channels: decoder.header.channelCount,
            bitDepth: preferDoP ? 24 : 32,
            totalFrames: max(0, endFrame - startFrame),
            codecName: "\(dsdBadge) (\(decoder.header.container.rawValue.uppercased()))",
            decoderName: preferDoP ? "DSD DoP v1.1 Packer" : "DSD-to-PCM \(decimationFactor.rawValue):1 FIR Decimator",
            isDoP: preferDoP,
            sourceDSDRate: decoder.header.dsdSampleRate
        )
    }

    deinit {
        close()
    }

    public var currentFrame: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return relativeFrame
    }

    public var isAtEnd: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed || (cueStartFrame + relativeFrame) >= cueEndFrame
    }

    /// Indicates whether the backing DSF/DFF file was truncated on disk and clamped to available bytes.
    public var isTruncated: Bool {
        dsdDecoder.isTruncated
    }

    /// Next DoP marker parity (`false` -> `0x05`, `true` -> `0xFA`) for gapless DSD continuity.
    public var nextDoPMarkerParity: Bool {
        lock.lock()
        defer { lock.unlock() }
        return dsdDecoder.nextDoPMarkerParity
    }

    /// Sets the next DoP marker parity (`false` -> `0x05`, `true` -> `0xFA`) for gapless DSD continuity.
    public func setDoPMarkerParity(_ parity: Bool) {
        lock.lock()
        dsdDecoder.setDoPMarkerParity(parity)
        lock.unlock()
    }

    /// Joins this song to the one that just ended without a gap in the DSD filter.
    func continueFilter(after previous: DSDStreamDecoder) {
        guard previous !== self else { return }
        previous.lock.lock()
        defer { previous.lock.unlock() }
        lock.lock()
        defer { lock.unlock() }
        dsdDecoder.continueFilter(after: previous.dsdDecoder)
    }

    public func readFrames(
        into interleavedBuffer: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, maxFrames > 0 else { return 0 }

        let remaining = cueEndFrame - (cueStartFrame + relativeFrame)
        guard remaining > 0 else { return 0 }
        let toRead = min(maxFrames, Int(remaining))
        let read = try dsdDecoder.readFrames(into: interleavedBuffer, maxFrames: toRead)
        relativeFrame += Int64(read)
        return read
    }

    public func seek(toFrame frame: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        let clampedRel = max(0, min(frame, format.totalFrames))
        try dsdDecoder.seek(toOutputFrame: cueStartFrame + clampedRel)
        relativeFrame = clampedRel
    }

    public func close() {
        lock.lock()
        closed = true
        lock.unlock()
        dsdDecoder.close()
    }
}

// MARK: - FFmpeg Pipe Decoder (Ogg Vorbis, Opus, WavPack, APE, WMA & Fallback)

/// Decodes formats not natively supported by Apple's `ExtAudioFile` (Ogg Vorbis, Opus, WavPack,
/// Monkey's Audio APE, WMA) by piping raw 32-bit float PCM from system `ffmpeg`, with full
/// seeking (`-ss`) and CUE sub-track duration (`-t`) support.
public final class FFmpegPipeDecoder: PCMStreamDecoder, @unchecked Sendable {
    private final class BoundedStderrTail: @unchecked Sendable {
        private let lock = NSLock()
        private let maxBytes: Int
        private var bytes: [UInt8] = []

        init(maxBytes: Int = 4096) {
            self.maxBytes = max(256, maxBytes)
        }

        func append(_ data: Data) {
            guard !data.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            if data.count >= maxBytes {
                let start = data.index(data.endIndex, offsetBy: -maxBytes)
                bytes = Array(data[start..<data.endIndex])
                return
            }
            bytes.append(contentsOf: data)
            if bytes.count > maxBytes {
                bytes.removeFirst(bytes.count - maxBytes)
            }
        }

        func reset() {
            lock.lock()
            bytes.removeAll(keepingCapacity: true)
            lock.unlock()
        }

        func text() -> String {
            lock.lock()
            let snapshot = bytes
            lock.unlock()
            return String(decoding: snapshot, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public let url: URL
    public let format: DecodedAudioFormat

    private let lock = NSLock()
    private let ffmpegPath: String
    private let cueStartSeconds: Double
    private let cueEndSeconds: Double?
    #if os(macOS)
    private var process: Process?
    #endif
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private let stderrTail = BoundedStderrTail(maxBytes: 4096)
    private var wasIntentionallyTerminated: Bool = false
    private var leftoverBytes: [UInt8] = []
    private var _currentFrame: Int64 = 0
    private var reachedEOF: Bool = false
    private var closed: Bool = false

    public static func locateBinary(named name: String) -> String? {
        #if MAC_APP_STORE || !os(macOS)
        return nil
        #else
        if name == "ffmpeg", let bookmarked = ExternalFFmpegBookmarkStore.shared.resolvedFFmpegURL {
            return bookmarked.path
        }
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        let fm = FileManager.default
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
        #endif
    }

    public init(
        url: URL,
        hintSampleRate: Int? = nil,
        hintChannels: Int? = nil,
        hintBitDepth: Int? = nil,
        hintDurationSeconds: Double? = nil,
        hintCodecName: String? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil
    ) throws {
        #if MAC_APP_STORE || !os(macOS)
        throw SonoKeepError.unsupportedFormat("External FFmpeg decoding is not available in this build for \(url.lastPathComponent).")
        #else
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        guard let ffmpeg = Self.locateBinary(named: "ffmpeg") else {
            throw SonoKeepError.unsupportedFormat("ffmpeg binary not found to decode \(url.lastPathComponent)")
        }

        let probed = Self.probeStreamInfo(url: url)
        let sampleRate = Double(probed?.sampleRate ?? ((hintSampleRate ?? 0) > 0 ? hintSampleRate! : 44_100))
        let channels = max(1, probed?.channels ?? ((hintChannels ?? 0) > 0 ? hintChannels! : 2))
        let bitDepth = probed?.bitDepth ?? ((hintBitDepth ?? 0) > 0 ? hintBitDepth! : 16)
        let totalDuration = probed?.duration ?? max(0.0, hintDurationSeconds ?? 0.0)
        let codecName = probed?.codecName ?? (hintCodecName?.isEmpty == false ? hintCodecName! : url.pathExtension.uppercased())

        let startSec = max(0.0, startSeconds ?? 0.0)
        let effectiveDuration: Double
        if let endSec = endSeconds, endSec > startSec {
            effectiveDuration = endSec - startSec
        } else if totalDuration > startSec {
            effectiveDuration = totalDuration - startSec
        } else {
            effectiveDuration = 0.0
        }

        self.url = url
        self.ffmpegPath = ffmpeg
        self.cueStartSeconds = startSec
        self.cueEndSeconds = endSeconds
        self.format = DecodedAudioFormat(
            sampleRate: sampleRate,
            channels: channels,
            bitDepth: bitDepth,
            totalFrames: Int64(clamped: (effectiveDuration * sampleRate).rounded()),
            codecName: codecName,
            decoderName: "FFmpeg PCM Pipe"
        )

        try startProcessLocked(offsetWithinTrackSeconds: 0.0)
        #endif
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
        return reachedEOF || closed
    }

    public func readFrames(
        into interleavedBuffer: UnsafeMutablePointer<Float>,
        maxFrames: Int
    ) throws -> Int {
        lock.lock()
        defer { lock.unlock() }

        guard !closed, !reachedEOF, let handle = stdoutHandle, maxFrames > 0 else { return 0 }

        let bytesPerFrame = format.channels * MemoryLayout<Float>.size
        let targetBytes = maxFrames * bytesPerFrame
        var collected = Data()
        collected.reserveCapacity(targetBytes)

        if !leftoverBytes.isEmpty {
            let take = min(leftoverBytes.count, targetBytes)
            collected.append(contentsOf: leftoverBytes[0..<take])
            leftoverBytes.removeFirst(take)
        }

        while collected.count < targetBytes {
            let remaining = targetBytes - collected.count
            let chunk = try handle.readChunk(upToCount: remaining)
            if chunk.isEmpty {
                reachedEOF = true
                try checkUnexpectedExitStatusLocked()
                break
            }
            collected.append(chunk)
        }

        let completeFrames = collected.count / bytesPerFrame
        let completeBytes = completeFrames * bytesPerFrame
        let remainder = collected.count - completeBytes
        if remainder > 0 {
            leftoverBytes.append(contentsOf: collected[completeBytes..<collected.count])
        }

        guard completeFrames > 0 else {
            return 0
        }

        collected.withUnsafeBytes { rawBuf in
            guard let src = rawBuf.baseAddress else { return }
            memcpy(UnsafeMutableRawPointer(interleavedBuffer), src, completeBytes)
        }

        _currentFrame += Int64(completeFrames)
        return completeFrames
    }

    public func seek(toFrame frame: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }

        let clampedFrame = max(0, format.totalFrames > 0 ? min(frame, format.totalFrames) : frame)
        let offsetSec = Double(clampedFrame) / format.sampleRate
        terminateProcessLocked()
        leftoverBytes.removeAll(keepingCapacity: true)
        reachedEOF = false
        _currentFrame = clampedFrame
        try startProcessLocked(offsetWithinTrackSeconds: offsetSec)
    }

    public func close() {
        lock.lock()
        closed = true
        terminateProcessLocked()
        lock.unlock()
    }

    internal static func decodeArguments(
        inputPath: String,
        absoluteStart: Double,
        durationSeconds: Double?,
        sampleRate: Double,
        channels: Int
    ) -> [String] {
        var args: [String] = [
            "-nostdin",
            "-v", "error",
            "-protocol_whitelist", "file,pipe"
        ]
        if absoluteStart > 0.0001 {
            args += ["-ss", String(format: "%.6f", absoluteStart)]
        }
        args += ["-i", inputPath]

        if let durationSeconds, durationSeconds > 0.0001 {
            args += ["-t", String(format: "%.6f", durationSeconds)]
        }

        args += [
            "-vn",
            "-sn",
            "-dn",
            "-f", "f32le",
            "-acodec", "pcm_f32le",
            "-ar", "\(Int(clamped: sampleRate.rounded()))",
            "-ac", "\(channels)",
            "pipe:1"
        ]
        return args
    }

    internal static func probeArguments(inputPath: String) -> [String] {
        [
            "-v", "error",
            "-protocol_whitelist", "file",
            "-select_streams", "a:0",
            "-show_entries", "stream=sample_rate,channels,bits_per_raw_sample,codec_name,duration:format=duration",
            "-of", "default=noprint_wrappers=1",
            "-i", inputPath
        ]
    }

    private func startProcessLocked(offsetWithinTrackSeconds: Double) throws {
        #if MAC_APP_STORE || !os(macOS)
        throw SonoKeepError.unsupportedFormat("External FFmpeg decoding is not available in this build.")
        #else
        let absoluteStart = cueStartSeconds + max(0.0, offsetWithinTrackSeconds)
        var durationSeconds: Double?
        if let endSec = cueEndSeconds {
            let remaining = max(0.0, endSec - absoluteStart)
            if remaining <= 0.0001 {
                reachedEOF = true
                return
            }
            durationSeconds = remaining
        }

        let args = Self.decodeArguments(
            inputPath: url.path,
            absoluteStart: absoluteStart,
            durationSeconds: durationSeconds,
            sampleRate: format.sampleRate,
            channels: format.channels
        )

        stderrTail.reset()
        wasIntentionallyTerminated = false

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpegPath)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let capturedTail = stderrTail
        let errReadHandle = errPipe.fileHandleForReading
        errReadHandle.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                capturedTail.append(data)
            }
        }

        do {
            try proc.run()
        } catch {
            errReadHandle.readabilityHandler = nil
            try? errReadHandle.close()
            try? outPipe.fileHandleForReading.close()
            throw SonoKeepError.audioEngineError("Failed to launch ffmpeg: \(error.localizedDescription)")
        }

        self.process = proc
        self.stdoutHandle = outPipe.fileHandleForReading
        self.stderrHandle = errReadHandle
        #endif
    }

    private func checkUnexpectedExitStatusLocked() throws {
        #if os(macOS)
        guard !wasIntentionallyTerminated, !closed, let proc = process else { return }
        if proc.isRunning {
            proc.waitUntilExit()
        }
        if let errHandle = stderrHandle {
            errHandle.readabilityHandler = nil
            if let remaining = try? errHandle.readToEnd(), !remaining.isEmpty {
                stderrTail.append(remaining)
            }
            try? errHandle.close()
            stderrHandle = nil
        }
        let status = proc.terminationStatus
        if status != 0 {
            let detail = stderrTail.text()
            if detail.isEmpty {
                throw SonoKeepError.audioEngineError(
                    "FFmpeg decoding failed for \(url.lastPathComponent) with exit code \(status)."
                )
            }
            throw SonoKeepError.audioEngineError(
                "FFmpeg decoding failed for \(url.lastPathComponent) (exit code \(status)): \(detail)"
            )
        }
        #endif
    }

    private func terminateProcessLocked() {
        wasIntentionallyTerminated = true
        if let handle = stdoutHandle {
            try? handle.close()
            stdoutHandle = nil
        }
        if let errHandle = stderrHandle {
            errHandle.readabilityHandler = nil
            try? errHandle.close()
            stderrHandle = nil
        }
        #if os(macOS)
        if let proc = process {
            if proc.isRunning {
                proc.terminate()
                proc.waitUntilExit()
            }
            process = nil
        }
        #endif
        stderrTail.reset()
    }

    private struct ProbedStreamInfo {
        let sampleRate: Int?
        let channels: Int?
        let bitDepth: Int?
        let duration: Double?
        let codecName: String?
    }

    private static func probeStreamInfo(url: URL) -> ProbedStreamInfo? {
        #if MAC_APP_STORE || !os(macOS)
        return nil
        #else
        guard let ffprobe = locateBinary(named: "ffprobe") else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffprobe)
        proc.arguments = Self.probeArguments(inputPath: url.path)
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        var sr: Int?
        var ch: Int?
        var bits: Int?
        var dur: Double?
        var codec: String?

        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let val = parts[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "sample_rate": sr = Int(val)
            case "channels": ch = Int(val)
            case "bits_per_raw_sample": bits = Int(val)
            case "duration":
                if let d = Double(val), d > 0 { dur = dur ?? d }
            case "codec_name":
                if !val.isEmpty { codec = val.uppercased() }
            default: break
            }
        }
        return ProbedStreamInfo(sampleRate: sr, channels: ch, bitDepth: bits, duration: dur, codecName: codec)
        #endif
    }
}

// MARK: - Decoder Factory

/// Automatically selects the best native or FFmpeg decoder for a `Track` or file URL.
public enum AudioDecoderFactory {
    public static func open(
        track: Track,
        preferDoP: Bool = false,
        decimationFactor: DSDDecimationFactor = .factor16
    ) throws -> any PCMStreamDecoder {
        let url = URL(fileURLWithPath: track.filePath)
        let format = track.format != .unknown ? track.format : AudioFormat.from(fileExtension: url.pathExtension)
        return try open(
            url: url,
            format: format,
            startSeconds: track.cueStartSeconds,
            endSeconds: track.cueEndSeconds,
            hintSampleRate: track.sampleRate > 0 ? track.sampleRate : nil,
            hintChannels: track.channels > 0 ? track.channels : nil,
            hintBitDepth: track.bitDepth > 0 ? track.bitDepth : nil,
            hintDurationSeconds: track.durationSeconds > 0 ? track.durationSeconds : nil,
            hintCodecName: track.codecName.isEmpty ? nil : track.codecName,
            preferDoP: preferDoP,
            decimationFactor: decimationFactor
        )
    }

    public static func open(
        url: URL,
        format: AudioFormat? = nil,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        hintSampleRate: Int? = nil,
        hintChannels: Int? = nil,
        hintBitDepth: Int? = nil,
        hintDurationSeconds: Double? = nil,
        hintCodecName: String? = nil,
        preferDoP: Bool = false,
        decimationFactor: DSDDecimationFactor = .factor16
    ) throws -> any PCMStreamDecoder {
        let decoder = try openDecoder(
            url: url,
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            hintSampleRate: hintSampleRate,
            hintChannels: hintChannels,
            hintBitDepth: hintBitDepth,
            hintDurationSeconds: hintDurationSeconds,
            hintCodecName: hintCodecName,
            preferDoP: preferDoP,
            decimationFactor: decimationFactor
        )
        // A damaged header can claim 65,535 channels or a rate of 4 GHz. Everything after this point sizes its
        // buffers from these two numbers. The highest real rate is DSD1024 converted at 8:1.
        let opened = decoder.format
        guard (1_000...6_200_000).contains(opened.sampleRate), (1...32).contains(opened.channels) else {
            decoder.close()
            throw SonoKeepError.corruptFile("Invalid audio format in \(url.lastPathComponent)")
        }
        return decoder
    }

    private static func openDecoder(
        url: URL,
        startSeconds: Double?,
        endSeconds: Double?,
        hintSampleRate: Int?,
        hintChannels: Int?,
        hintBitDepth: Int?,
        hintDurationSeconds: Double?,
        hintCodecName: String?,
        preferDoP: Bool,
        decimationFactor: DSDDecimationFactor
    ) throws -> any PCMStreamDecoder {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }

        // Always inspect real magic bytes first so mismatched extensions (e.g. FLAC renamed .mp3)
        // route to the true decoder and random/corrupt bytes are rejected cleanly.
        guard let magicFormat = MetadataIO.detectMagicFormat(at: url) else {
            throw SonoKeepError.corruptFile("Unrecognized or corrupt audio header in \(url.lastPathComponent)")
        }
        let resolved = magicFormat

        switch resolved {
        case .dsf, .dff:
            return try DSDStreamDecoder(
                url: url,
                preferDoP: preferDoP,
                decimationFactor: decimationFactor,
                startSeconds: startSeconds,
                endSeconds: endSeconds
            )

        case .flac, .alac, .mp3, .aac, .wav, .aiff:
            #if MAC_APP_STORE || !os(macOS)
            return try ExtAudioFileDecoder(
                url: url,
                startSeconds: startSeconds,
                endSeconds: endSeconds
            )
            #else
            do {
                return try ExtAudioFileDecoder(
                    url: url,
                    startSeconds: startSeconds,
                    endSeconds: endSeconds
                )
            } catch {
                // Fallback to FFmpeg if ExtAudioFile rejects an unusual stream variant
                return try FFmpegPipeDecoder(
                    url: url,
                    hintSampleRate: hintSampleRate,
                    hintChannels: hintChannels,
                    hintBitDepth: hintBitDepth,
                    hintDurationSeconds: hintDurationSeconds,
                    hintCodecName: hintCodecName,
                    startSeconds: startSeconds,
                    endSeconds: endSeconds
                )
            }
            #endif

        case .ogg, .opus, .wavpack, .ape:
            return try NativeCodecStreamDecoder(
                url: url,
                format: resolved,
                startSeconds: startSeconds,
                endSeconds: endSeconds
            )

        case .wma:
            #if MAC_APP_STORE || !os(macOS)
            throw SonoKeepError.unsupportedFormat(String(localized: "WMA files can’t be played here. Convert the song to another format first."))
            #else
            return try FFmpegPipeDecoder(
                url: url,
                hintSampleRate: hintSampleRate,
                hintChannels: hintChannels,
                hintBitDepth: hintBitDepth,
                hintDurationSeconds: hintDurationSeconds,
                hintCodecName: hintCodecName,
                startSeconds: startSeconds,
                endSeconds: endSeconds
            )
            #endif

        case .unknown:
            if let native = try? ExtAudioFileDecoder(url: url, startSeconds: startSeconds, endSeconds: endSeconds) {
                return native
            }
            if let sandboxNative = try? NativeCodecStreamDecoder(url: url, format: nil, startSeconds: startSeconds, endSeconds: endSeconds) {
                return sandboxNative
            }
            #if MAC_APP_STORE || !os(macOS)
            throw SonoKeepError.unsupportedFormat(String(localized: "“\(url.lastPathComponent)” is not in a format SonoKeep can play."))
            #else
            return try FFmpegPipeDecoder(
                url: url,
                hintSampleRate: hintSampleRate,
                hintChannels: hintChannels,
                hintBitDepth: hintBitDepth,
                hintDurationSeconds: hintDurationSeconds,
                hintCodecName: hintCodecName,
                startSeconds: startSeconds,
                endSeconds: endSeconds
            )
            #endif
        }
    }
}

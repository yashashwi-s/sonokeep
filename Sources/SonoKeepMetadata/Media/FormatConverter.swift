import Foundation
import AudioToolbox
import SonoKeepCore

public struct ConversionResult: Codable, Sendable, Hashable {
    public var sourcePath: String
    public var outputPath: String
    public var presetID: String
    public var outputTrack: Track
    /// How far the song was turned down so that whole numbers hold its peaks. Nil for nearly every song.
    public var turnedDownDb: Double?

    public init(sourcePath: String, outputPath: String, presetID: String, outputTrack: Track, turnedDownDb: Double? = nil) {
        self.sourcePath = sourcePath
        self.outputPath = outputPath
        self.presetID = presetID
        self.outputTrack = outputTrack
        self.turnedDownDb = turnedDownDb
    }
}

public enum FormatConverter {

    /// Target formats encoded natively on macOS via Apple CoreAudio (`ExtAudioFile`) with zero `ffmpeg` dependency.
    public static let nativeTargetFormats: Set<AudioFormat> = [.wav, .aiff, .alac, .aac]

    /// Returns `true` when `targetFormat` can be encoded natively via Apple CoreAudio `ExtAudioFile`.
    public static func supportsNativeCoreAudio(targetFormat: AudioFormat) -> Bool {
        nativeTargetFormats.contains(targetFormat)
    }

    /// Converts an audio track to `preset.targetFormat`, using native Apple CoreAudio (`ExtAudioFile`)
    /// for WAV, AIFF, ALAC, and AAC (zero `ffmpeg` dependency!) and falling back cleanly to `ffmpeg`
    /// for FLAC/MP3/Ogg/Opus or exotic inputs (WavPack/APE/WMA/DSD).
    /// Always preserves full metadata (multi-value, classical, custom, ReplayGain, lyrics) and embedded artwork via `MetadataIO`.
    public static func convert(
        track: Track,
        outputURL: URL,
        preset: ConversionPreset,
        artworksOverride: [EmbeddedArtwork]? = nil,
        trimStartSeconds: Double? = nil,
        trimEndSeconds: Double? = nil
    ) async throws -> ConversionResult {
        let sourceURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
        let resolvedOutputURL = outputURL.standardizedFileURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw SonoKeepError.fileNotFound(sourceURL.path)
        }
        if Self.refersToSamePathOrFile(sourceURL, resolvedOutputURL) {
            throw SonoKeepError.tagWriteFailure(
                String(localized: "Refused to overwrite source file during format conversion: \(sourceURL.path)")
            )
        }

        try fm.createDirectory(at: resolvedOutputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Automatically apply virtual CUE sub-track trim bounds when converting a CUE track directly
        let isCueTrack = track.cueSheetPath != nil || track.cueTrackNumber != nil
        // Both on whole samples: at 32 kHz the 75ths of a second of a CUE sheet are not, and the end of one song and the
        // start of the next would be rounded apart by a sample.
        func onSample(_ seconds: Double?) -> Double? {
            guard let seconds, track.sampleRate > 0 else { return seconds }
            return (seconds * Double(track.sampleRate)).rounded() / Double(track.sampleRate)
        }
        let effectiveTrimStart = onSample(trimStartSeconds ?? (isCueTrack ? track.cueStartSeconds : nil))
        let effectiveTrimEnd = onSample(trimEndSeconds ?? (isCueTrack ? track.cueEndSeconds : nil))

        // Extract source artwork if preserveArtwork is enabled and no override was passed
        let artworksToWrite: [EmbeddedArtwork]
        if preset.preserveArtwork {
            if let artworksOverride {
                artworksToWrite = artworksOverride
            } else {
                artworksToWrite = (try? MetadataIO.extractArtworks(from: sourceURL)) ?? []
            }
        } else {
            artworksToWrite = []
        }

        let ext = outputURL.pathExtension.isEmpty ? preset.targetFormat.defaultFileExtension : outputURL.pathExtension
        let tempOut = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".mb-conv-\(UUID().uuidString).\(ext)")
        defer {
            if fm.fileExists(atPath: tempOut.path) {
                try? fm.removeItem(at: tempOut)
            }
        }

        let level = try await levelThatFits(sourceURL, preset: preset, sourceSampleRate: track.sampleRate)

        var encodedNatively = false
        var nativeError: Error?

        if supportsNativeCoreAudio(targetFormat: preset.targetFormat) {
            do {
                try convertWithCoreAudio(
                    sourceURL: sourceURL,
                    outputURL: tempOut,
                    preset: preset,
                    sourceBitDepth: track.bitDepth,
                    trimStartSeconds: effectiveTrimStart,
                    trimEndSeconds: effectiveTrimEnd,
                    level: level
                )
                guard holdsSound(tempOut) else {
                    throw SonoKeepError.audioEngineError(String(localized: "Unsupported native CoreAudio format"))
                }
                encodedNatively = true
            } catch {
                nativeError = error
                try? fm.removeItem(at: tempOut)
            }
        }

        if !encodedNatively {
            #if MAC_APP_STORE
            if let nativeError {
                throw SonoKeepError.audioEngineError(
                    String(localized: "Native CoreAudio conversion failed: \(nativeError.localizedDescription)")
                )
            }
            throw SonoKeepError.unsupportedFormat(
                String(localized: "The App Store version of SonoKeep can’t create \(preset.targetFormat.displayName) files. Choose ALAC, WAV, AIFF or AAC.")
            )
            #else
            guard let ffmpeg = ExternalToolLocator.ffmpegURL else {
                if let nativeError {
                    throw SonoKeepError.audioEngineError(
                        String(localized: "Native CoreAudio conversion failed (\(nativeError.localizedDescription)) and ffmpeg is not installed")
                    )
                }
                throw SonoKeepError.audioEngineError("ffmpeg is required to encode \(preset.targetFormat.displayName)")
            }

            try convertWithFFmpeg(
                ffmpeg: ffmpeg,
                sourceURL: sourceURL,
                outputURL: tempOut,
                preset: preset,
                sourceFormat: track.format != .unknown ? track.format : AudioFormat.from(fileExtension: sourceURL.pathExtension),
                sourceBitDepth: track.bitDepth,
                sourceSampleRate: track.sampleRate,
                trimStartSeconds: effectiveTrimStart,
                trimEndSeconds: effectiveTrimEnd,
                level: level
            )
            #endif
        }
        // ffmpeg reports success for a file that was cut off, and Apple's decoder simply ends there.
        if let whole = declaredSeconds(of: sourceURL),
           let copied = try? MetadataIO.readTrack(at: tempOut).track.durationSeconds {
            try requireWholeSource(
                url: sourceURL, wholeSeconds: whole, copiedSeconds: copied,
                startSeconds: effectiveTrimStart, endSeconds: effectiveTrimEnd
            )
        }

        // Write full preserved metadata & artwork using pure-Swift binary codecs
        if preset.preserveTags || !artworksToWrite.isEmpty {
            let encodedBytes = try Data(contentsOf: tempOut, options: .mappedIfSafe)
            var tagTrack = preset.preserveTags ? track : Track(filePath: tempOut.path)
            tagTrack.filePath = tempOut.path
            tagTrack.format = preset.targetFormat
            tagTrack.moveReleaseDateToEditedYear()
            // Standalone output files are never virtual CUE sub-tracks
            tagTrack.cueSheetPath = nil
            tagTrack.cueTrackNumber = nil
            tagTrack.cueStartSeconds = nil
            tagTrack.cueEndSeconds = nil
            tagTrack.tagTypes.removeAll { $0 == .cue }
            if level < 1 {
                let louder = -20 * log10(Double(level))
                tagTrack.replayGainTrackDb = tagTrack.replayGainTrackDb.map { $0 + louder }
                tagTrack.replayGainAlbumDb = tagTrack.replayGainAlbumDb.map { $0 + louder }
                tagTrack.replayGainTrackPeak = tagTrack.replayGainTrackPeak.map { $0 * Double(level) }
                tagTrack.replayGainAlbumPeak = tagTrack.replayGainAlbumPeak.map { $0 * Double(level) }
            }

            let taggedBytes = try MetadataIO.serializeUpdatedFile(
                originalData: encodedBytes,
                fileExtension: ext,
                track: tagTrack,
                artworks: artworksToWrite
            )
            try taggedBytes.write(to: tempOut, options: [.atomic])
        }

        if fm.fileExists(atPath: outputURL.path) {
            _ = try fm.replaceItemAt(outputURL, withItemAt: tempOut)
        } else {
            try fm.moveItem(at: tempOut, to: outputURL)
        }

        var (readBack, _) = try MetadataIO.readTrack(at: outputURL, sourceID: track.sourceID)
        readBack.cueSheetPath = nil
        readBack.cueTrackNumber = nil
        readBack.cueStartSeconds = nil
        readBack.cueEndSeconds = nil
        readBack.tagTypes.removeAll { $0 == .cue }
        return ConversionResult(
            sourcePath: sourceURL.path,
            outputPath: outputURL.path,
            presetID: preset.id,
            outputTrack: readBack,
            turnedDownDb: level < 1 ? -20 * log10(Double(level)) : nil
        )
    }

    /// How much of its level a floating-point song keeps in a format of whole numbers. Such a song may go above full
    /// scale, and FLAC, ALAC and AIFF would cut those peaks off, so it is turned down just enough. 1 for every other song.
    static func levelThatFits(_ url: URL, preset: ConversionPreset, sourceSampleRate: Int) async throws -> Float {
        guard [.flac, .alac, .aiff].contains(preset.targetFormat), isFloatingPoint(url) else { return 1 }
        var peak: Float = 0
        if let rate = preset.targetSampleRate, rate > 0, rate != sourceSampleRate {
            // A new sample rate meets the wave between the old samples. That peak is an estimate, so a tenth of a decibel more.
            peak = Float(try await ReplayGainScanner.scanTrack(at: url).truePeak * 1.012)
        } else {
            try ReplayGainScanner.streamInterleavedPCM(from: url) { samples, frames, channels, _ in
                for index in 0..<(frames * channels) { peak = max(peak, abs(samples[index])) }
            }
        }
        // A hundredth of a decibel of room, so the peak itself is not cut either.
        return peak > 1 && peak.isFinite ? 0.9988 / peak : 1
    }

    /// Whether a finished file gives back any sound. Apple's encoder has reported success for a 5.1 file with 24 bits and
    /// loud noise in Apple Lossless that nothing could be read from.
    static func holdsSound(_ url: URL) -> Bool {
        struct Found: Error {}
        do {
            try ReplayGainScanner.streamInterleavedPCM(from: url) { _, frames, _, _ in
                if frames > 0 { throw Found() }
            }
            return false
        } catch {
            return error is Found
        }
    }

    static func isFloatingPoint(_ url: URL) -> Bool {
        if let song = CoreAudioSongFile.open(url).song {
            defer { song.close() }
            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            guard ExtAudioFileGetProperty(song.ext, kExtAudioFileProperty_FileDataFormat, &size, &format) == noErr else { return false }
            return holdsFloats(format)
        }
        guard let reader = try? NativeSandboxAudioReader(url: url) else { return false }
        defer { reader.close() }
        return reader.format.isFloatingPoint
    }

    private static func holdsFloats(_ format: AudioStreamBasicDescription) -> Bool {
        format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
    }

    // MARK: - Native Apple CoreAudio (ExtAudioFile) Transcoder

    /// Converts any CoreAudio-readable audio file (FLAC, ALAC, WAV, AIFF, MP3, AAC) natively
    /// to WAV, AIFF, ALAC, or AAC using `AudioToolbox` `ExtAudioFile` with zero external tools.
    public static func convertWithCoreAudio(
        sourceURL: URL,
        outputURL: URL,
        preset: ConversionPreset,
        sourceBitDepth: Int = 16,
        trimStartSeconds: Double? = nil,
        trimEndSeconds: Double? = nil,
        level: Float = 1
    ) throws {
        guard supportsNativeCoreAudio(targetFormat: preset.targetFormat) else {
            throw SonoKeepError.unsupportedFormat(
                "Native CoreAudio encoder supports WAV, AIFF, ALAC, and AAC (requested \(preset.targetFormat.displayName))"
            )
        }
        if Self.refersToSamePathOrFile(sourceURL, outputURL) {
            throw SonoKeepError.tagWriteFailure(
                String(localized: "Refused to overwrite source file during CoreAudio conversion: \(sourceURL.path)")
            )
        }

        let (song, openStatus) = CoreAudioSongFile.open(sourceURL)
        guard let song else {
            // Decode built-in native sandbox codecs (Opus, Ogg Vorbis, WavPack, APE, WMA)
            // directly into CoreAudio ExtAudioFileWrite with zero subprocesses!
            if let reader = try? NativeSandboxAudioReader(url: sourceURL) {
                defer { reader.close() }
                try convertFromNativeSandboxReaderToCoreAudio(
                    reader: reader,
                    outputURL: outputURL,
                    preset: preset,
                    sourceBitDepth: sourceBitDepth,
                    trimStartSeconds: trimStartSeconds,
                    trimEndSeconds: trimEndSeconds,
                    level: level
                )
                return
            }
            throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileOpenURL failed (\(openStatus))")
        }
        defer { song.close() }
        let inFile = song.ext

        var inASBD = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let fmtStatus = ExtAudioFileGetProperty(inFile, kExtAudioFileProperty_FileDataFormat, &propSize, &inASBD)
        guard fmtStatus == noErr else {
            throw SonoKeepError.audioEngineError("CoreAudio failed to read input format (\(fmtStatus))")
        }

        let srcRate = inASBD.mSampleRate > 0 ? inASBD.mSampleRate : 44100.0
        try requireConvertibleChannelCount(Int(inASBD.mChannelsPerFrame))
        let channels = max(1, Int(inASBD.mChannelsPerFrame))

        // Determine source bit depth accurately (including ALAC format flags)
        let detectedBitDepth: Int
        if inASBD.mFormatID == kAudioFormatAppleLossless || (inASBD.mFormatID == kAudioFormatFLAC && inASBD.mFormatFlags != 0) {
            // Both name the depth with the same flags.
            switch inASBD.mFormatFlags {
            case kAppleLosslessFormatFlag_32BitSourceData: detectedBitDepth = 32
            case kAppleLosslessFormatFlag_24BitSourceData: detectedBitDepth = 24
            case kAppleLosslessFormatFlag_20BitSourceData: detectedBitDepth = 20
            default: detectedBitDepth = 16
            }
        } else if inASBD.mBitsPerChannel > 0 {
            detectedBitDepth = Int(inASBD.mBitsPerChannel)
        } else if sourceBitDepth > 0 {
            detectedBitDepth = sourceBitDepth
        } else {
            detectedBitDepth = 16
        }

        var outRate = (preset.targetSampleRate ?? 0) > 0 ? Double(preset.targetSampleRate!) : srcRate
        if preset.targetFormat == .aac && outRate > 48000.0 {
            // Standard AAC-LC max sample rate is 48 kHz (preserve 44.1 kHz family cleanly)
            let is441Family = Int(clamped: outRate.rounded()) % 44100 == 0
            outRate = is441Family ? 44100.0 : 48000.0
        }

        let outBits: Int
        if detectedBitDepth >= 32 {
            outBits = 32
        } else if detectedBitDepth > 16 {
            outBits = 24
        } else {
            outBits = 16
        }
        let fileType: AudioFileTypeID
        var destASBD: AudioStreamBasicDescription
        var clientASBD: AudioStreamBasicDescription

        switch preset.targetFormat {
        case .wav:
            fileType = kAudioFileWAVEType
            let destBytesPerFrame = UInt32(channels * (outBits / 8))
            destASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: destBytesPerFrame,
                mFramesPerPacket: 1,
                mBytesPerFrame: destBytesPerFrame,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: UInt32(outBits),
                mReserved: 0
            )
            clientASBD = makeClientIntegerPCM(sampleRate: outRate, channels: channels, use32Bit: outBits >= 24)
            if holdsFloats(inASBD) {
                // WAV can hold floating-point samples as they are, also those above full scale.
                destASBD = makeFloatPCM(sampleRate: outRate, channels: channels, bits: detectedBitDepth > 32 ? 64 : 32)
                clientASBD = destASBD
            }

        case .aiff:
            fileType = kAudioFileAIFFType
            let destBytesPerFrame = UInt32(channels * (outBits / 8))
            destASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: destBytesPerFrame,
                mFramesPerPacket: 1,
                mBytesPerFrame: destBytesPerFrame,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: UInt32(outBits),
                mReserved: 0
            )
            clientASBD = makeClientIntegerPCM(sampleRate: outRate, channels: channels, use32Bit: outBits >= 24)

        case .alac:
            fileType = kAudioFileM4AType
            let alacFlag: UInt32
            if outBits >= 32 {
                alacFlag = kAppleLosslessFormatFlag_32BitSourceData
            } else if outBits >= 24 {
                alacFlag = kAppleLosslessFormatFlag_24BitSourceData
            } else {
                alacFlag = kAppleLosslessFormatFlag_16BitSourceData
            }
            destASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatAppleLossless,
                mFormatFlags: alacFlag,
                mBytesPerPacket: 0,
                mFramesPerPacket: 4096,
                mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 0,
                mReserved: 0
            )
            clientASBD = makeClientIntegerPCM(sampleRate: outRate, channels: channels, use32Bit: outBits >= 24)

        case .aac:
            fileType = kAudioFileM4AType
            destASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatMPEG4AAC,
                mFormatFlags: 0,
                mBytesPerPacket: 0,
                mFramesPerPacket: 1024,
                mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 0,
                mReserved: 0
            )
            let bytesPerFrame = UInt32(channels * 4)
            clientASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: bytesPerFrame,
                mFramesPerPacket: 1,
                mBytesPerFrame: bytesPerFrame,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 32,
                mReserved: 0
            )

        default:
            throw SonoKeepError.unsupportedFormat(String(localized: "Unsupported native CoreAudio format"))
        }

        if level < 1 { clientASBD = makeFloatPCM(sampleRate: outRate, channels: channels, bits: 32) }

        // Create output file
        let surroundLayout = fileType == kAudioFileM4AType ? SurroundChannelOrder.appleCodecLayout(channels: channels) : nil
        var outFileRef: ExtAudioFileRef?
        let createStatus = createOutputFile(
            at: outputURL,
            type: fileType,
            format: &destASBD,
            layoutTag: surroundLayout?.tag,
            file: &outFileRef
        )
        guard createStatus == noErr, let outFile = outFileRef else {
            throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileCreateWithURL failed (\(createStatus))")
        }

        // Dispose explicitly inside a do/catch-style scope so the container header is finalized before returning!
        var disposed = false
        defer {
            if !disposed {
                ExtAudioFileDispose(outFile)
            }
        }

        let asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let inClientStatus = ExtAudioFileSetProperty(inFile, kExtAudioFileProperty_ClientDataFormat, asbdSize, &clientASBD)
        guard inClientStatus == noErr else {
            throw SonoKeepError.audioEngineError("CoreAudio failed to set input client PCM format (\(inClientStatus))")
        }

        let outClientStatus = ExtAudioFileSetProperty(outFile, kExtAudioFileProperty_ClientDataFormat, asbdSize, &clientASBD)
        guard outClientStatus == noErr else {
            throw SonoKeepError.audioEngineError("CoreAudio failed to set output client PCM format (\(outClientStatus))")
        }

        let isExactCopy = outRate == srcRate
            && [kAudioFormatLinearPCM, kAudioFormatAppleLossless, kAudioFormatFLAC].contains(inASBD.mFormatID)
        ConversionQuality.useBest(for: inFile, dither: clientASBD.mBitsPerChannel == 16 && !isExactCopy)
        if preset.targetFormat == .aac {
            ConversionQuality.setAACBitrate(preset.bitrateKbps ?? 256, for: outFile)
        }

        // Optional start seek (in source file frames)
        if let start = trimStartSeconds, start > 0 {
            let startFrame = Int64(clamped: (start * srcRate).rounded())
            let seekStatus = song.seek(toFrame: startFrame)
            guard seekStatus == noErr else {
                throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileSeek failed (\(seekStatus))")
            }
        }

        // Optional output frame limit for trimEndSeconds
        let maxOutputFrames: Int64?
        if let end = trimEndSeconds {
            let start = max(0.0, trimStartSeconds ?? 0.0)
            let dur = max(0.0, end - start)
            maxOutputFrames = Int64(clamped: (dur * outRate).rounded())
        } else {
            maxOutputFrames = nil
        }

        // Chunked PCM copy
        let chunkFrames = 8192
        let bytesPerFrame = Int(clientASBD.mBytesPerFrame)
        var rawBuffer = [UInt8](repeating: 0, count: chunkFrames * bytesPerFrame)
        let toStandard = SurroundChannelOrder.toStandard(for: inFile, channels: channels)
        // Channels that were put into the app's order go back into the order of the new file.
        let fileOrder = surroundLayout?.order ?? (toStandard == nil ? nil : SurroundChannelOrder.toWave(channels: channels))
        let channelOrder = SurroundChannelOrder.combined(toStandard, then: fileOrder)
        var totalWrittenFrames: Int64 = 0

        while true {
            var framesToRead: UInt32
            if let limit = maxOutputFrames {
                let remaining = limit - totalWrittenFrames
                if remaining <= 0 { break }
                framesToRead = UInt32(min(Int64(chunkFrames), remaining))
            } else {
                framesToRead = UInt32(chunkFrames)
            }

            let readStatus: OSStatus = rawBuffer.withUnsafeMutableBytes { rawBuf in
                var bufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: framesToRead * UInt32(bytesPerFrame),
                        mData: rawBuf.baseAddress
                    )
                )
                return ExtAudioFileRead(inFile, &framesToRead, &bufferList)
            }
            guard readStatus == noErr else {
                throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileRead failed (\(readStatus))")
            }
            if framesToRead == 0 { break }
            if let channelOrder {
                rawBuffer.withUnsafeMutableBytes { rawBuf in
                    if clientASBD.mBitsPerChannel == 16 {
                        SurroundChannelOrder.apply(
                            channelOrder, to: rawBuf.baseAddress!.assumingMemoryBound(to: Int16.self), frames: Int(framesToRead)
                        )
                    } else if clientASBD.mBitsPerChannel == 64 {
                        SurroundChannelOrder.apply(
                            channelOrder, to: rawBuf.baseAddress!.assumingMemoryBound(to: Double.self), frames: Int(framesToRead)
                        )
                    } else {
                        SurroundChannelOrder.apply(
                            channelOrder, to: rawBuf.baseAddress!.assumingMemoryBound(to: Int32.self), frames: Int(framesToRead)
                        )
                    }
                }
            }

            if level < 1 {
                rawBuffer.withUnsafeMutableBytes { rawBuf in
                    let samples = rawBuf.baseAddress!.assumingMemoryBound(to: Float.self)
                    for index in 0..<(Int(framesToRead) * channels) { samples[index] *= level }
                }
            }

            let writeStatus: OSStatus = rawBuffer.withUnsafeMutableBytes { rawBuf in
                var bufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: framesToRead * UInt32(bytesPerFrame),
                        mData: rawBuf.baseAddress
                    )
                )
                return ExtAudioFileWrite(outFile, framesToRead, &bufferList)
            }
            guard writeStatus == noErr else {
                throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileWrite failed (\(writeStatus))")
            }

            totalWrittenFrames += Int64(framesToRead)
        }

        // Flush & finalize container atoms / RIFF chunks to disk before MetadataIO reads the file
        let disposeStatus = ExtAudioFileDispose(outFile)
        disposed = true
        guard disposeStatus == noErr else {
            throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileDispose failed (\(disposeStatus))")
        }
    }

    /// FLAC and ALAC hold 8 channels at most. Dropping the others without a word would lose part of the music.
    private static func requireConvertibleChannelCount(_ count: Int) throws {
        guard count <= 8 else {
            throw SonoKeepError.unsupportedFormat(String(localized: "This file has \(String(count)) channels. SonoKeep can convert files with up to 8."))
        }
    }

    private static func convertFromNativeSandboxReaderToCoreAudio(
        reader: NativeSandboxAudioReader,
        outputURL: URL,
        preset: ConversionPreset,
        sourceBitDepth: Int,
        trimStartSeconds: Double?,
        trimEndSeconds: Double?,
        level: Float
    ) throws {
        let info = reader.format
        let srcRate = info.sampleRate > 0 ? info.sampleRate : 44100.0
        try requireConvertibleChannelCount(info.channels)
        let channels = max(1, info.channels)
        let detectedBitDepth = info.bitDepth > 0 ? info.bitDepth : (sourceBitDepth > 0 ? sourceBitDepth : 16)

        var outRate = (preset.targetSampleRate ?? 0) > 0 ? Double(preset.targetSampleRate!) : srcRate
        if preset.targetFormat == .aac && outRate > 48000.0 {
            let is441Family = Int(clamped: outRate.rounded()) % 44100 == 0
            outRate = is441Family ? 44100.0 : 48000.0
        }

        let outBits: Int
        if detectedBitDepth >= 32 {
            outBits = 32
        } else if detectedBitDepth > 16 {
            outBits = 24
        } else {
            outBits = 16
        }

        let fileType: AudioFileTypeID
        var destASBD: AudioStreamBasicDescription

        switch preset.targetFormat {
        case .wav:
            fileType = kAudioFileWAVEType
            let destBytesPerFrame = UInt32(channels * (outBits / 8))
            destASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: destBytesPerFrame,
                mFramesPerPacket: 1,
                mBytesPerFrame: destBytesPerFrame,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: UInt32(outBits),
                mReserved: 0
            )
            if info.isFloatingPoint { destASBD = makeFloatPCM(sampleRate: outRate, channels: channels, bits: 32) }
        case .aiff:
            fileType = kAudioFileAIFFType
            let destBytesPerFrame = UInt32(channels * (outBits / 8))
            destASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsBigEndian | kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: destBytesPerFrame,
                mFramesPerPacket: 1,
                mBytesPerFrame: destBytesPerFrame,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: UInt32(outBits),
                mReserved: 0
            )
        case .alac:
            fileType = kAudioFileM4AType
            let alacFlag: UInt32
            if outBits >= 32 {
                alacFlag = kAppleLosslessFormatFlag_32BitSourceData
            } else if outBits >= 24 {
                alacFlag = kAppleLosslessFormatFlag_24BitSourceData
            } else {
                alacFlag = kAppleLosslessFormatFlag_16BitSourceData
            }
            destASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatAppleLossless,
                mFormatFlags: alacFlag,
                mBytesPerPacket: 0,
                mFramesPerPacket: 4096,
                mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 0,
                mReserved: 0
            )
        case .aac:
            fileType = kAudioFileM4AType
            destASBD = AudioStreamBasicDescription(
                mSampleRate: outRate,
                mFormatID: kAudioFormatMPEG4AAC,
                mFormatFlags: 0,
                mBytesPerPacket: 0,
                mFramesPerPacket: 1024,
                mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 0,
                mReserved: 0
            )
        default:
            throw SonoKeepError.unsupportedFormat(String(localized: "Unsupported native CoreAudio format"))
        }

        let clientBytesPerFrame = UInt32(channels * MemoryLayout<Float>.size)
        var clientASBD = AudioStreamBasicDescription(
            mSampleRate: srcRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: clientBytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: clientBytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )

        let surroundLayout = fileType == kAudioFileM4AType ? SurroundChannelOrder.appleCodecLayout(channels: channels) : nil
        var outFileRef: ExtAudioFileRef?
        let createStatus = createOutputFile(
            at: outputURL,
            type: fileType,
            format: &destASBD,
            layoutTag: surroundLayout?.tag,
            file: &outFileRef
        )
        guard createStatus == noErr, let outFile = outFileRef else {
            throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileCreateWithURL failed (\(createStatus))")
        }

        var disposed = false
        defer {
            if !disposed {
                ExtAudioFileDispose(outFile)
            }
        }

        let asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let outClientStatus = ExtAudioFileSetProperty(outFile, kExtAudioFileProperty_ClientDataFormat, asbdSize, &clientASBD)
        guard outClientStatus == noErr else {
            throw SonoKeepError.audioEngineError("CoreAudio failed to set output client PCM format (\(outClientStatus))")
        }

        let isExactCopy = outRate == srcRate && reader.audioFormat.isLossless
        ConversionQuality.useBest(for: outFile, dither: preset.targetFormat != .aac && outBits == 16 && !isExactCopy)
        if preset.targetFormat == .aac {
            ConversionQuality.setAACBitrate(preset.bitrateKbps ?? 256, for: outFile)
        }

        if let start = trimStartSeconds, start > 0 {
            let startFrame = Int64(clamped: (start * srcRate).rounded())
            try reader.seek(toFrame: startFrame)
        }

        let maxSourceFrames: Int64?
        if let end = trimEndSeconds {
            let start = max(0.0, trimStartSeconds ?? 0.0)
            let dur = max(0.0, end - start)
            maxSourceFrames = Int64(clamped: (dur * srcRate).rounded())
        } else {
            maxSourceFrames = nil
        }

        let chunkFrames = 8192
        var floatBuf = [Float](repeating: 0, count: chunkFrames * channels)
        var totalWrittenSourceFrames: Int64 = 0

        while true {
            let toRequest: Int
            if let limit = maxSourceFrames {
                let remaining = limit - totalWrittenSourceFrames
                if remaining <= 0 { break }
                toRequest = min(chunkFrames, Int(remaining))
            } else {
                toRequest = chunkFrames
            }

            let framesRead = try floatBuf.withUnsafeMutableBufferPointer { buf in
                try reader.readFrames(into: buf.baseAddress!, maxFrames: toRequest)
            }
            if framesRead == 0 { break }
            if level < 1 {
                for index in 0..<(framesRead * channels) { floatBuf[index] *= level }
            }
            if let order = surroundLayout?.order ?? SurroundChannelOrder.toWave(channels: channels) {
                floatBuf.withUnsafeMutableBufferPointer {
                    SurroundChannelOrder.apply(order, to: $0.baseAddress!, frames: framesRead)
                }
            }

            let writeStatus: OSStatus = floatBuf.withUnsafeBytes { rawBuf in
                var bufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(framesRead) * clientBytesPerFrame,
                        mData: UnsafeMutableRawPointer(mutating: rawBuf.baseAddress)
                    )
                )
                return ExtAudioFileWrite(outFile, UInt32(framesRead), &bufferList)
            }
            guard writeStatus == noErr else {
                throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileWrite failed (\(writeStatus))")
            }
            totalWrittenSourceFrames += Int64(framesRead)
        }

        // The silence in place of damaged music must not pass for the song either, least of all for a lossless one.
        if reader.damagedPlaces > 0, reader.audioFormat.isLossless { throw reader.damageError }
        try requireWholeSource(
            url: reader.url,
            format: info,
            copiedFrames: totalWrittenSourceFrames,
            startSeconds: trimStartSeconds,
            endSeconds: trimEndSeconds
        )

        let disposeStatus = ExtAudioFileDispose(outFile)
        disposed = true
        guard disposeStatus == noErr else {
            throw SonoKeepError.audioEngineError("CoreAudio ExtAudioFileDispose failed (\(disposeStatus))")
        }
    }

    /// A file that was cut off (half a download, a failed copy) still plays up to the cut, but a copy of it
    /// must not pass for the whole song.
    static func requireWholeSource(
        url: URL,
        format: NativeSandboxAudioReader.FormatInfo,
        copiedFrames: Int64,
        startSeconds: Double?,
        endSeconds: Double?
    ) throws {
        guard format.totalFrames > 0, format.sampleRate > 0 else { return }
        try requireWholeSource(
            url: url, wholeSeconds: format.durationSeconds, copiedSeconds: Double(copiedFrames) / format.sampleRate,
            startSeconds: startSeconds, endSeconds: endSeconds
        )
    }

    private static func requireWholeSource(
        url: URL, wholeSeconds: Double, copiedSeconds: Double, startSeconds: Double?, endSeconds: Double?
    ) throws {
        let start = max(0, startSeconds ?? 0)
        let wanted = min(wholeSeconds, endSeconds ?? wholeSeconds) - start
        if wanted - copiedSeconds > 0.5 {
            throw cutOff(url, seconds: start + copiedSeconds, of: wholeSeconds)
        }
    }

    static func cutOff(_ url: URL, seconds: Double, of whole: Double) -> SonoKeepError {
        .corruptFile(String(localized: "\(url.lastPathComponent) is cut off: only \(Int(clamped: seconds)) of its \(Int(clamped: whole)) seconds are there."))
    }

    /// How long the song is by what its file says, also when the end of the file is missing. Nil when the file does not
    /// say it for certain, and for whole MP4 and WAV files, where nothing is missing.
    static func declaredSeconds(of url: URL) -> Double? {
        guard let data = try? SongFileBytes.load(url), let track = try? MetadataIO.readTrack(data: data, at: url).track else { return nil }
        switch track.format {
        case .flac, .wavpack, .ape, .aiff:
            return track.durationSeconds > 0 ? track.durationSeconds : nil
        case .alac, .aac:
            // Its length can count chapters and pictures too, so it is only of use when the sound is not all there.
            return track.isCorrupt && track.durationSeconds > 0 ? track.durationSeconds : nil
        case .mp3:
            let sound = ID3TagCodec.locateMP3TagRegions(in: data)
            guard sound.leadingEnd < sound.trailingStart else { return nil }
            let stream = ID3TagCodec.inspectMPEGStream(data: data, audioStart: sound.leadingEnd, audioEnd: sound.trailingStart, countsFrames: false)
            return stream.foundValidFrame && !stream.lengthIsEstimated ? stream.durationSeconds : nil
        case .wav:
            return RIFFAndDSDCodec.secondsOfCutWAV(data)
        default:
            return nil
        }
    }

    private static func createOutputFile(
        at url: URL,
        type: AudioFileTypeID,
        format: inout AudioStreamBasicDescription,
        layoutTag: AudioChannelLayoutTag?,
        file: inout ExtAudioFileRef?
    ) -> OSStatus {
        let flags = AudioFileFlags.eraseFile.rawValue
        if let layoutTag {
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = layoutTag
            if ExtAudioFileCreateWithURL(url as CFURL, type, &format, &layout, flags, &file) == noErr { return noErr }
        }
        return ExtAudioFileCreateWithURL(url as CFURL, type, &format, nil, flags, &file)
    }

    private static func makeFloatPCM(sampleRate: Double, channels: Int, bits: UInt32) -> AudioStreamBasicDescription {
        let bytesPerFrame = UInt32(channels) * (bits / 8)
        return AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: bits,
            mReserved: 0
        )
    }

    private static func makeClientIntegerPCM(sampleRate: Double, channels: Int, use32Bit: Bool) -> AudioStreamBasicDescription {
        let bits: UInt32 = use32Bit ? 32 : 16
        let bytesPerFrame = UInt32(channels) * (bits / 8)
        return AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: bits,
            mReserved: 0
        )
    }

    // MARK: - FFmpeg Fallback Transcoder

    internal static func ffmpegConversionArguments(
        sourcePath: String,
        outputPath: String,
        preset: ConversionPreset,
        sourceFormat: AudioFormat,
        sourceBitDepth: Int,
        sourceSampleRate: Int,
        trimStartSeconds: Double?,
        trimEndSeconds: Double?,
        level: Float,
        codecArgs: [String]
    ) -> [String] {
        var args: [String] = [
            "-y",
            "-v", "error",
            "-protocol_whitelist", "file",
            "-i", sourcePath
        ]
        // Place -ss AFTER -i for sample-accurate seeking on VBR MP3/AAC/Ogg/Opus CUE splits
        if let start = trimStartSeconds, start > 0 {
            args.append(contentsOf: ["-ss", String(format: "%.6f", start)])
        }
        if let end = trimEndSeconds {
            let start = max(0, trimStartSeconds ?? 0)
            let dur = end - start
            if dur > 0 {
                args.append(contentsOf: ["-t", String(format: "%.6f", dur)])
            }
        }

        // Audio only (strip embedded MJPEG video streams; crisp tags + artwork are written via MetadataIO right after!)
        args.append(contentsOf: ["-vn", "-map_metadata", "-1"])

        var filters = level < 1 ? [String(format: "volume=%.6f:precision=double", Double(level))] : []
        if let filter = pcmFilter(
            preset: preset, sourceFormat: sourceFormat, sourceBitDepth: sourceBitDepth, sourceSampleRate: sourceSampleRate
        ) {
            filters.append(filter)
        }
        if !filters.isEmpty { args.append(contentsOf: ["-af", filters.joined(separator: ",")]) }

        args.append(contentsOf: codecArgs)
        args.append(outputPath)
        return args
    }

    private static func convertWithFFmpeg(
        ffmpeg: URL,
        sourceURL: URL,
        outputURL: URL,
        preset: ConversionPreset,
        sourceFormat: AudioFormat,
        sourceBitDepth: Int,
        sourceSampleRate: Int,
        trimStartSeconds: Double?,
        trimEndSeconds: Double?,
        level: Float
    ) throws {
        #if MAC_APP_STORE
        throw SonoKeepError.unsupportedFormat(String(localized: "External FFmpeg conversion is disabled in Mac App Store builds."))
        #else
        let codecArgs = buildCodecArgs(
            preset: preset,
            sourceBitDepth: sourceFormat.isDSD ? 24 : sourceBitDepth,
            ffmpeg: ffmpeg
        )
        let args = ffmpegConversionArguments(
            sourcePath: sourceURL.path,
            outputPath: outputURL.path,
            preset: preset,
            sourceFormat: sourceFormat,
            sourceBitDepth: sourceBitDepth,
            sourceSampleRate: sourceSampleRate,
            trimStartSeconds: trimStartSeconds,
            trimEndSeconds: trimEndSeconds,
            level: level,
            codecArgs: codecArgs
        )

        let res = try ExternalToolLocator.runProcess(executable: ffmpeg, arguments: args)
        guard res.exitCode == 0 else {
            let err = String(decoding: res.stderr, as: UTF8.self)
            throw SonoKeepError.audioEngineError(String(localized: "Format conversion to \(preset.targetFormat.displayName) failed: \(err)"))
        }
        #endif
    }

    /// Batch-converts tracks into `outputDirectory` naming files via `filenamePattern` using bounded
    /// parallel `TaskGroup` execution while preserving deterministic output naming and result ordering.
    public static func convertBatch(
        tracks: [Track],
        outputDirectory: URL,
        preset: ConversionPreset,
        filenamePattern: String = "%track:02d% %title%",
        artworksByTrackID: [UUID: [EmbeddedArtwork]] = [:],
        maxConcurrent: Int = 2
    ) async throws -> [ConversionResult] {
        guard !tracks.isEmpty else { return [] }
        let fm = FileManager.default
        let standardizedDir = outputDirectory.standardizedFileURL
        try fm.createDirectory(at: standardizedDir, withIntermediateDirectories: true)

        var usedPaths: Set<String> = []
        let ext = preset.targetFormat.defaultFileExtension

        // Pre-compute non-colliding destination URLs sequentially so naming is 100% deterministic and race-free.
        var jobs: [(index: Int, track: Track, outputURL: URL)] = []
        jobs.reserveCapacity(tracks.count)
        for (idx, track) in tracks.enumerated() {
            let sourceURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
            let formatted = TagWorkbench.formatTemplate(filenamePattern, for: track)
            let stem = FileOrganizer.sanitizePathComponent(formatted.isEmpty ? track.displayTitle : formatted)
            var dest = standardizedDir.appendingPathComponent("\(stem).\(ext)")
            var suffix = 2
            while usedPaths.contains(dest.path.lowercased())
                || fm.fileExists(atPath: dest.path)
                || Self.refersToSamePathOrFile(sourceURL, dest) {
                dest = standardizedDir.appendingPathComponent("\(stem) (\(suffix)).\(ext)")
                suffix += 1
            }
            usedPaths.insert(dest.path.lowercased())
            jobs.append((index: idx, track: track, outputURL: dest))
        }

        let workerLimit = max(1, min(maxConcurrent, jobs.count))
        var orderedResults = Array<ConversionResult?>(repeating: nil, count: jobs.count)

        try await withThrowingTaskGroup(of: (Int, ConversionResult).self) { group in
            var nextJobIdx = 0

            func enqueueNext() {
                guard nextJobIdx < jobs.count else { return }
                let job = jobs[nextJobIdx]
                nextJobIdx += 1
                group.addTask {
                    let converted = try await convert(
                        track: job.track, outputURL: job.outputURL, preset: preset, artworksOverride: artworksByTrackID[job.track.id]
                    )
                    return (job.index, converted)
                }
            }

            for _ in 0..<workerLimit {
                enqueueNext()
            }

            while let (idx, converted) = try await group.next() {
                orderedResults[idx] = converted
                enqueueNext()
            }
        }

        return orderedResults.compactMap { $0 }
    }

    private static func refersToSamePathOrFile(_ lhs: URL, _ rhs: URL) -> Bool {
        let lhsCanon = lhs.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let rhsCanon = rhs.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        if lhsCanon == rhsCanon {
            return true
        }
        if let lhsID = (try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
           let rhsID = (try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier {
            return lhsID.isEqual(rhsID)
        }
        return false
    }

    /// Change of sample rate and rounding to 16 bits, where one of them is needed. ffmpeg's defaults fold a 23 kHz tone back
    /// to 21.1 kHz at -20 dB when 96 kHz becomes 44.1 kHz and take 1.3 dB off 20 kHz; with these settings that is -124 dB
    /// and 0.0 dB. It also rounds to 16 bits without dither.
    static func pcmFilter(
        preset: ConversionPreset, sourceFormat: AudioFormat, sourceBitDepth: Int, sourceSampleRate: Int
    ) -> String? {
        var rate = preset.targetSampleRate.flatMap { $0 > 0 ? $0 : nil }
        let wanted = rate ?? sourceSampleRate
        let playerRate = wanted % 11_025 == 0 ? 44_100 : 48_000
        switch preset.targetFormat {
        case .opus:
            // Opus always runs at 48 kHz.
            rate = 48_000
        case .mp3 where wanted > 48_000, .aac where wanted > 48_000, .ogg where wanted > 48_000 && sourceFormat.isDSD:
            rate = playerRate
        default:
            // DSD holds music up to about 50 kHz and noise above it, and DSD128 comes out at a rate FLAC can't store.
            if rate == nil, sourceFormat.isDSD { rate = 176_400 }
        }

        let becomes16Bit = sourceBitDepth <= 16 && !sourceFormat.isDSD
            && ([.wav, .aiff].contains(preset.targetFormat)
                || ([.flac, .alac, .wavpack].contains(preset.targetFormat) && sourceFormat.isLossless && sourceBitDepth > 0))
        let isCopy = rate == nil && sourceFormat.isLossless

        var options: [String] = []
        if let rate {
            options.append("osr=\(rate):internal_sample_fmt=dblp:filter_size=256:phase_shift=10")
            options.append("cutoff=0.975:filter_type=kaiser:kaiser_beta=12")
        }
        if becomes16Bit, !isCopy { options.append("osf=s16:dither_method=triangular") }
        return options.isEmpty ? nil : "aresample=" + options.joined(separator: ":")
    }

    private static func buildCodecArgs(preset: ConversionPreset, sourceBitDepth: Int, ffmpeg: URL) -> [String] {
        switch preset.targetFormat {
        case .flac:
            let level = max(0, min(12, preset.flacCompressionLevel ?? 5))
            return ["-c:a", "flac", "-compression_level", "\(level)"]
        case .alac:
            return ["-c:a", "alac"]
        case .wav:
            let pcmCodec: String
            if sourceBitDepth >= 32 {
                pcmCodec = "pcm_s32le"
            } else if sourceBitDepth >= 24 {
                pcmCodec = "pcm_s24le"
            } else {
                pcmCodec = "pcm_s16le"
            }
            return ["-c:a", pcmCodec]
        case .aiff:
            let pcmCodec: String
            if sourceBitDepth >= 32 {
                pcmCodec = "pcm_s32be"
            } else if sourceBitDepth >= 24 {
                pcmCodec = "pcm_s24be"
            } else {
                pcmCodec = "pcm_s16be"
            }
            return ["-c:a", pcmCodec]
        case .mp3:
            let br = max(64, min(320, preset.bitrateKbps ?? 320))
            return ["-c:a", "libmp3lame", "-b:a", "\(br)k"]
        case .aac:
            let br = max(64, min(512, preset.bitrateKbps ?? 256))
            return ["-c:a", "aac", "-b:a", "\(br)k"]
        case .opus:
            let br = max(32, min(510, preset.bitrateKbps ?? 192))
            return ["-c:a", "libopus", "-b:a", "\(br)k"]
        case .ogg:
            let br = max(64, min(500, preset.bitrateKbps ?? 256))
            if hasFFmpegEncoder("libvorbis", ffmpeg: ffmpeg) {
                return ["-c:a", "libvorbis", "-b:a", "\(br)k"]
            } else {
                // Built-in ffmpeg Vorbis encoder
                return ["-c:a", "vorbis", "-strict", "-2", "-b:a", "\(br)k"]
            }
        case .wavpack:
            return ["-c:a", "wavpack"]
        default:
            return ["-c:a", "flac"]
        }
    }

    private static func hasFFmpegEncoder(_ name: String, ffmpeg: URL) -> Bool {
        #if MAC_APP_STORE
        return false
        #else
        guard let res = try? ExternalToolLocator.runProcess(executable: ffmpeg, arguments: ["-hide_banner", "-encoders"]),
              res.exitCode == 0 else {
            return false
        }
        let text = String(decoding: res.stdout, as: UTF8.self)
        return text.contains(" \(name) ")
        #endif
    }
}

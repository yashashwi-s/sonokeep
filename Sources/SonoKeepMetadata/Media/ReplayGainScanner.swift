import Foundation
import AudioToolbox
import SonoKeepCore

public struct ReplayGainResult: Codable, Sendable, Hashable {
    public var trackGainDb: Double
    public var trackPeak: Double
    public var integratedLUFS: Double
    public var truePeak: Double

    public init(trackGainDb: Double, trackPeak: Double, integratedLUFS: Double, truePeak: Double) {
        self.trackGainDb = trackGainDb
        self.trackPeak = trackPeak
        self.integratedLUFS = integratedLUFS
        self.truePeak = truePeak
    }
}

public struct AlbumReplayGainResult: Codable, Sendable, Hashable {
    public var albumGainDb: Double
    public var albumPeak: Double
    public var albumLUFS: Double
    public var trackResults: [UUID: ReplayGainResult]

    public init(
        albumGainDb: Double,
        albumPeak: Double,
        albumLUFS: Double,
        trackResults: [UUID: ReplayGainResult]
    ) {
        self.albumGainDb = albumGainDb
        self.albumPeak = albumPeak
        self.albumLUFS = albumLUFS
        self.trackResults = trackResults
    }
}

public enum ReplayGainScanner {

    /// ReplayGain 2.0 reference target loudness (-18.0 LUFS / LKFS).
    public static let referenceTargetLUFS: Double = -18.0
    private static let absoluteGateLUFS: Double = -70.0
    private static let relativeGateOffsetLU: Double = -10.0

    // MARK: - Biquad Filter (Direct Form II Transposed, Double precision)

    private struct Biquad {
        let b0: Double, b1: Double, b2: Double
        let a1: Double, a2: Double
        var z1: Double = 0
        var z2: Double = 0

        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    /// Computes exact ITU-R BS.1770-4 Stage 1 (pre-filter high shelf) and Stage 2 (RLB high-pass)
    /// biquad coefficients analytically for ANY sample rate (44.1 kHz through 384 kHz).
    private static func makeKWeightingFilters(sampleRate fs: Double) -> (stage1: Biquad, stage2: Biquad) {
        let safeFs = max(8000.0, fs)

        // Stage 1: Acoustic head-model high-shelf (+3.99984385 dB @ 1681.97445 Hz, Q = 0.70717524)
        let f0Shelf = 1681.974450955533
        let gShelf = 3.999843853973347
        let qShelf = 0.7071752369554196
        let k1 = tan(.pi * f0Shelf / safeFs)
        let vh = pow(10.0, gShelf / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let a0_1 = 1.0 + k1 / qShelf + k1 * k1
        let stage1 = Biquad(
            b0: (vh + vb * k1 / qShelf + k1 * k1) / a0_1,
            b1: 2.0 * (k1 * k1 - vh) / a0_1,
            b2: (vh - vb * k1 / qShelf + k1 * k1) / a0_1,
            a1: 2.0 * (k1 * k1 - 1.0) / a0_1,
            a2: (1.0 - k1 / qShelf + k1 * k1) / a0_1
        )

        // Stage 2: RLB 2nd-order high-pass (38.13547 Hz, Q = 0.50032704)
        let f0HP = 38.13547087602444
        let qHP = 0.5003270373238773
        let k2 = tan(.pi * f0HP / safeFs)
        let a0_2 = 1.0 + k2 / qHP + k2 * k2
        let stage2 = Biquad(
            b0: 1.0,
            b1: -2.0,
            b2: 1.0,
            a1: 2.0 * (k2 * k2 - 1.0) / a0_2,
            a2: (1.0 - k2 / qHP + k2 * k2) / a0_2
        )

        return (stage1, stage2)
    }

    private static func channelWeight(channelIndex: Int, totalChannels: Int) -> Double {
        if totalChannels <= 3 { return 1.0 }
        // Standard 5.1 channel order: L(0), R(1), C(2), LFE(3), Ls(4), Rs(5)
        switch channelIndex {
        case 0, 1, 2: return 1.0
        case 3: return 0.0 // LFE excluded per BS.1770-4
        case 4, 5: return 1.4125375446227544 // +1.5 dB surround weighting
        default: return 1.0
        }
    }

    // MARK: - Core ITU-R BS.1770-4 / EBU R128 Analyzer

    private struct BlockAnalysis {
        let blockEnergies: [Double] // Weighted 400ms block powers (z_sum)
        let samplePeak: Double
        let truePeak: Double
    }

    /// Analyzes planar Float32 PCM channels (`samples[channel][frame]`) at `sampleRate` Hz
    /// and returns ReplayGain 2.0 Track Gain, Sample/True Peak, and Integrated LUFS.
    public static func analyzePCM(samples: [[Float]], sampleRate: Double) -> ReplayGainResult {
        let analysis = computeBlocks(samples: samples, sampleRate: sampleRate)
        let lufs = integrateBlockEnergies(analysis.blockEnergies)
        let gainDb = lufs.isFinite ? (referenceTargetLUFS - lufs) : 0.0
        let peak = max(analysis.samplePeak, analysis.truePeak)
        return ReplayGainResult(
            trackGainDb: (gainDb * 100.0).rounded() / 100.0,
            trackPeak: peak,
            integratedLUFS: lufs,
            truePeak: analysis.truePeak
        )
    }

    private static func computeBlocks(samples: [[Float]], sampleRate: Double) -> BlockAnalysis {
        let numChannels = samples.count
        guard numChannels > 0, let frameCount = samples.first?.count, frameCount > 0, sampleRate > 0 else {
            return BlockAnalysis(blockEnergies: [], samplePeak: 0, truePeak: 0)
        }

        var samplePeak: Double = 0.0
        var truePeak: Double = 0.0

        // 1. Measure sample peak + 4x Catmull-Rom cubic interpolated true peak per channel
        // 2. Apply 2-stage K-weighting filter to each channel and store squared weighted samples
        var weightedSumSq = [Double](repeating: 0.0, count: frameCount)

        for ch in 0..<numChannels {
            let chanData = samples[ch]
            let count = min(frameCount, chanData.count)
            let weight = channelWeight(channelIndex: ch, totalChannels: numChannels)
            var (s1, s2) = makeKWeightingFilters(sampleRate: sampleRate)

            var prev1: Double = 0
            var prev2: Double = 0
            var prev3: Double = 0

            for n in 0..<count {
                let x = Double(chanData[n])
                let ax = abs(x)
                if ax > samplePeak { samplePeak = ax }

                // 4x cubic interpolation for inter-sample true peak (t = 0.25, 0.5, 0.75)
                if n >= 3 {
                    let p0 = prev3, p1 = prev2, p2 = prev1, p3 = x
                    let c0 = p1
                    let c1 = 0.5 * (p2 - p0)
                    let c2 = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3
                    let c3 = 0.5 * (p3 - p0) + 1.5 * (p1 - p2)
                    for step in 1...3 {
                        let t = Double(step) * 0.25
                        let yInterp = abs(((c3 * t + c2) * t + c1) * t + c0)
                        if yInterp > truePeak { truePeak = yInterp }
                    }
                }
                prev3 = prev2
                prev2 = prev1
                prev1 = x

                if weight > 0 {
                    let y = s2.process(s1.process(x))
                    weightedSumSq[n] += weight * y * y
                }
            }
        }
        truePeak = max(truePeak, samplePeak)

        // 3. 400 ms gating blocks with 75% overlap (100 ms hop)
        let blockSize = max(1, Int((sampleRate * 0.400).rounded()))
        let hopSize = max(1, Int((sampleRate * 0.100).rounded()))

        // Prefix sum for O(1) window energy computation
        var prefix = [Double](repeating: 0.0, count: frameCount + 1)
        for i in 0..<frameCount {
            prefix[i + 1] = prefix[i] + weightedSumSq[i]
        }

        var blockEnergies: [Double] = []
        if frameCount >= blockSize {
            var start = 0
            while start + blockSize <= frameCount {
                let sum = prefix[start + blockSize] - prefix[start]
                blockEnergies.append(sum / Double(blockSize))
                start += hopSize
            }
        } else {
            // Audio shorter than 400ms: use single block over available frames
            blockEnergies.append(prefix[frameCount] / Double(frameCount))
        }

        return BlockAnalysis(blockEnergies: blockEnergies, samplePeak: samplePeak, truePeak: truePeak)
    }

    private static func integrateBlockEnergies(_ blockEnergies: [Double]) -> Double {
        guard !blockEnergies.isEmpty else { return -70.0 }

        // Gate 1: Absolute gate > -70.0 LUFS
        // -0.691 + 10 * log10(z) > -70.0  <=>  z > 10^((-70.0 + 0.691) / 10)
        let absThresholdZ = pow(10.0, (absoluteGateLUFS + 0.691) / 10.0)
        let aboveAbs = blockEnergies.filter { $0 > absThresholdZ }
        guard !aboveAbs.isEmpty else { return -70.0 }

        let meanAbsZ = aboveAbs.reduce(0.0, +) / Double(aboveAbs.count)
        let ungatedLUFS = -0.691 + 10.0 * log10(meanAbsZ)

        // Gate 2: Relative gate > (ungatedLUFS - 10.0 LU)
        let relThresholdLUFS = ungatedLUFS + relativeGateOffsetLU
        let relThresholdZ = pow(10.0, (relThresholdLUFS + 0.691) / 10.0)
        let aboveRel = aboveAbs.filter { $0 > relThresholdZ }
        guard !aboveRel.isEmpty else { return ungatedLUFS }

        let finalMeanZ = aboveRel.reduce(0.0, +) / Double(aboveRel.count)
        return -0.691 + 10.0 * log10(finalMeanZ)
    }

    // MARK: - File & Album Scanning

    /// Scans a single audio file on disk and returns its ReplayGain 2.0 track gain & peak.
    public static func scanTrack(at url: URL) async throws -> ReplayGainResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let (channels, sampleRate) = try decodePlanarFloatPCM(from: url)
        return analyzePCM(samples: channels, sampleRate: sampleRate)
    }

    /// Scans every track in an album, computing both per-track ReplayGain AND true block-pooled EBU R128 Album ReplayGain.
    public static func scanAlbum(tracks: [Track]) async throws -> AlbumReplayGainResult {
        var trackResults: [UUID: ReplayGainResult] = [:]
        var pooledBlocks: [Double] = []
        var maxAlbumPeak: Double = 0.0

        for track in tracks {
            let url = URL(fileURLWithPath: track.filePath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw SonoKeepError.fileNotFound(track.filePath)
            }
            let (channels, sampleRate) = try decodePlanarFloatPCM(from: url)
            let analysis = computeBlocks(samples: channels, sampleRate: sampleRate)

            let trackLUFS = integrateBlockEnergies(analysis.blockEnergies)
            let trackGain = trackLUFS.isFinite ? (referenceTargetLUFS - trackLUFS) : 0.0
            let peak = max(analysis.samplePeak, analysis.truePeak)

            trackResults[track.id] = ReplayGainResult(
                trackGainDb: (trackGain * 100.0).rounded() / 100.0,
                trackPeak: peak,
                integratedLUFS: trackLUFS,
                truePeak: analysis.truePeak
            )

            pooledBlocks.append(contentsOf: analysis.blockEnergies)
            if peak > maxAlbumPeak { maxAlbumPeak = peak }
        }

        let albumLUFS = integrateBlockEnergies(pooledBlocks)
        let albumGain = albumLUFS.isFinite ? (referenceTargetLUFS - albumLUFS) : 0.0

        return AlbumReplayGainResult(
            albumGainDb: (albumGain * 100.0).rounded() / 100.0,
            albumPeak: maxAlbumPeak,
            albumLUFS: albumLUFS,
            trackResults: trackResults
        )
    }

    /// Permanently bakes a gain adjustment (in dB) into the audio stream via `ffmpeg` volume filter,
    /// optionally creating a `.pre-gain.bak` backup first and preserving tags + artwork.
    @discardableResult
    public static func applyPermanentGainAdjustment(
        url: URL,
        gainDb: Double,
        outputURL: URL,
        createBackup: Bool = true,
        policy: TagWritePolicy = .canWriteTags
    ) async throws -> URL {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation("Refused permanent gain adjustment on '\(url.lastPathComponent)' while in read-only mode")
        }
        #if MAC_APP_STORE
        throw SonoKeepError.unsupportedFormat("Permanent audio gain baking is unavailable in Mac App Store builds.")
        #else
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        guard let ffmpeg = ExternalToolLocator.ffmpegURL else {
            throw SonoKeepError.audioEngineError("ffmpeg is required for permanent audio gain adjustment")
        }

        let fm = FileManager.default
        if createBackup && url.standardizedFileURL == outputURL.standardizedFileURL {
            let backupURL = url.appendingPathExtension("pre-gain.bak")
            if !fm.fileExists(atPath: backupURL.path) {
                try fm.copyItem(at: url, to: backupURL)
            }
        }

        let (origTrack, origArtworks) = (try? MetadataIO.readTrack(at: url)) ?? (Track(filePath: url.path), [])

        let tempOut = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".gain-\(UUID().uuidString).\(outputURL.pathExtension)")
        defer { try? fm.removeItem(at: tempOut) }

        let gainFilter = String(format: "volume=%.2fdB", gainDb)
        var ffmpegArgs: [String] = [
            "-y", "-v", "error",
            "-i", url.path,
            "-vn",
            "-af", gainFilter
        ]
        // Preserve lossless codecs and high quality bitrates rather than ffmpeg defaults
        switch origTrack.format {
        case .flac:
            ffmpegArgs += ["-c:a", "flac", "-compression_level", "5"]
        case .alac:
            ffmpegArgs += ["-c:a", "alac"]
        case .wav:
            ffmpegArgs += ["-c:a", origTrack.bitDepth >= 24 ? "pcm_s24le" : "pcm_s16le"]
        case .aiff:
            ffmpegArgs += ["-c:a", origTrack.bitDepth >= 24 ? "pcm_s24be" : "pcm_s16be"]
        case .mp3:
            let br = max(192, origTrack.bitrateKbps > 0 ? origTrack.bitrateKbps : 320)
            ffmpegArgs += ["-c:a", "libmp3lame", "-b:a", "\(br)k"]
        case .aac:
            let br = max(192, origTrack.bitrateKbps > 0 ? origTrack.bitrateKbps : 256)
            ffmpegArgs += ["-c:a", "aac", "-b:a", "\(br)k"]
        case .opus:
            let br = max(128, origTrack.bitrateKbps > 0 ? origTrack.bitrateKbps : 192)
            ffmpegArgs += ["-c:a", "libopus", "-b:a", "\(br)k"]
        case .ogg:
            ffmpegArgs += ["-c:a", "libvorbis", "-q:a", "7"]
        default:
            break
        }
        ffmpegArgs.append(tempOut.path)

        let res = try ExternalToolLocator.runProcess(
            executable: ffmpeg,
            arguments: ffmpegArgs
        )
        guard res.exitCode == 0 else {
            let err = String(decoding: res.stderr, as: UTF8.self)
            throw SonoKeepError.audioEngineError("ffmpeg permanent gain adjustment failed: \(err)")
        }

        // Preserve tags (clearing old ReplayGain values since gain is now baked in) + artwork
        var updatedTrack = origTrack
        updatedTrack.filePath = tempOut.path
        updatedTrack.replayGainTrackDb = nil
        updatedTrack.replayGainTrackPeak = nil
        updatedTrack.replayGainAlbumDb = nil
        updatedTrack.replayGainAlbumPeak = nil

        if let rawTemp = try? Data(contentsOf: tempOut),
           let retagged = try? MetadataIO.serializeUpdatedFile(
               originalData: rawTemp,
               fileExtension: outputURL.pathExtension,
               track: updatedTrack,
               artworks: origArtworks
           ) {
            try retagged.write(to: tempOut, options: .atomic)
        }

        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: outputURL.path) {
            _ = try fm.replaceItemAt(outputURL, withItemAt: tempOut)
        } else {
            try fm.moveItem(at: tempOut, to: outputURL)
        }
        return outputURL
        #endif
    }

    // MARK: - Multi-Channel Float32 PCM Decoding (Native Built-in Codecs + ExtAudioFile + Non-MAS Fallback)

    internal static func decodePlanarFloatPCM(from url: URL) throws -> (channels: [[Float]], sampleRate: Double) {
        let detected = detectCodecFormat(for: url)
        if NativeSandboxAudioReader.supports(detected) {
            return try NativeSandboxAudioReader.decodePlanarFloatPCM(from: url)
        }
        #if MAC_APP_STORE
        if let native = try? decodeWithExtAudioFile(url: url), !native.channels.isEmpty {
            return native
        }
        return try NativeSandboxAudioReader.decodePlanarFloatPCM(from: url)
        #else
        if let native = try? decodeWithExtAudioFile(url: url), !native.channels.isEmpty {
            return native
        }
        if let builtin = try? NativeSandboxAudioReader.decodePlanarFloatPCM(from: url), !builtin.channels.isEmpty {
            return builtin
        }
        return try decodeWithFFmpeg(url: url)
        #endif
    }

    private static func detectCodecFormat(for url: URL) -> AudioFormat {
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let head = try? handle.read(upToCount: 128), !head.isEmpty {
                return MetadataIO.detectFormat(data: head, fileExtension: url.pathExtension)
            }
        }
        return AudioFormat.from(fileExtension: url.pathExtension)
    }

    private static func decodeWithExtAudioFile(url: URL) throws -> (channels: [[Float]], sampleRate: Double) {
        var extFile: ExtAudioFileRef?
        let openStatus = ExtAudioFileOpenURL(url as CFURL, &extFile)
        guard openStatus == noErr, let file = extFile else {
            throw SonoKeepError.audioEngineError("ExtAudioFileOpenURL failed (\(openStatus))")
        }
        defer { ExtAudioFileDispose(file) }

        var fileFormat = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &propSize, &fileFormat) == noErr else {
            throw SonoKeepError.audioEngineError("Failed to read file audio format")
        }

        let sampleRate = fileFormat.mSampleRate > 0 ? fileFormat.mSampleRate : 44100.0
        let chCount = max(1, min(8, Int(fileFormat.mChannelsPerFrame)))

        var clientFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(chCount * 4),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(chCount * 4),
            mChannelsPerFrame: UInt32(chCount),
            mBitsPerChannel: 32,
            mReserved: 0
        )

        guard ExtAudioFileSetProperty(
            file,
            kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &clientFormat
        ) == noErr else {
            throw SonoKeepError.audioEngineError("Failed to configure client PCM format")
        }

        var planar = Array(repeating: [Float](), count: chCount)
        let chunkFrames = 8192
        var interleaved = [Float](repeating: 0, count: chunkFrames * chCount)

        while true {
            var framesToRead = UInt32(chunkFrames)
            let status: OSStatus = interleaved.withUnsafeMutableBytes { rawBuf in
                var bufferList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(chCount),
                        mDataByteSize: framesToRead * UInt32(chCount * 4),
                        mData: rawBuf.baseAddress
                    )
                )
                return ExtAudioFileRead(file, &framesToRead, &bufferList)
            }
            guard status == noErr else {
                throw SonoKeepError.audioEngineError("ExtAudioFileRead failed (\(status))")
            }
            if framesToRead == 0 { break }

            let nFrames = Int(framesToRead)
            for ch in 0..<chCount {
                planar[ch].reserveCapacity(planar[ch].count + nFrames)
            }
            for f in 0..<nFrames {
                let base = f * chCount
                for ch in 0..<chCount {
                    planar[ch].append(interleaved[base + ch])
                }
            }
        }

        return (planar, sampleRate)
    }

    private static func decodeWithFFmpeg(url: URL) throws -> (channels: [[Float]], sampleRate: Double) {
        #if MAC_APP_STORE
        throw SonoKeepError.unsupportedFormat("Cannot decode \(url.lastPathComponent) for ReplayGain without native CoreAudio support.")
        #else
        guard let ffmpeg = ExternalToolLocator.ffmpegURL else {
            throw SonoKeepError.unsupportedFormat("Cannot decode \(url.lastPathComponent) for ReplayGain (ffmpeg not found)")
        }
        // Inspect native sample rate & channel count via MetadataIO (fallback 48000 / 2)
        let meta = try? MetadataIO.readTrack(at: url).track
        let sr = (meta?.sampleRate ?? 0) > 0 && !(meta?.format.isDSD ?? false) ? Double(meta!.sampleRate) : 48000.0
        let chCount = max(1, min(6, meta?.channels ?? 2))

        let res = try ExternalToolLocator.runProcess(
            executable: ffmpeg,
            arguments: [
                "-v", "error",
                "-i", url.path,
                "-vn",
                "-ac", "\(chCount)",
                "-ar", "\(Int(sr))",
                "-f", "f32le",
                "pipe:1"
            ]
        )
        guard res.exitCode == 0 else {
            let err = String(decoding: res.stderr, as: UTF8.self)
            throw SonoKeepError.audioEngineError("ffmpeg ReplayGain decode failed: \(err)")
        }

        let totalFloats = res.stdout.count / 4
        let frameCount = totalFloats / chCount
        guard frameCount > 0 else { return ([], sr) }

        var planar = Array(repeating: [Float](repeating: 0, count: frameCount), count: chCount)
        res.stdout.withUnsafeBytes { rawBuf in
            let ptr = rawBuf.bindMemory(to: Float.self)
            for f in 0..<frameCount {
                let base = f * chCount
                for ch in 0..<chCount {
                    planar[ch][f] = ptr[base + ch]
                }
            }
        }
        return (planar, sr)
        #endif
    }
}

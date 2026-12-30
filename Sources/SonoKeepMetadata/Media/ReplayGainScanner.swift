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

    /// The gain that brings `lufs` to the reference level. Silence measures -70 LUFS, the bottom of the scale; it
    /// keeps its level instead of getting 52 dB of hiss.
    public static func gain(forLUFS lufs: Double) -> Double {
        lufs.isFinite && lufs > -70.0 ? referenceTargetLUFS - lufs : 0.0
    }

    /// Loudness of songs played one after the other, from what each measured and how long it lasts.
    public static func albumLUFS(songs: [(lufs: Double, seconds: Double)]) -> Double {
        let audible = songs.filter { $0.lufs.isFinite && $0.lufs > -70.0 }
        let total = audible.reduce(0.0) { $0 + max(1.0, $1.seconds) }
        guard total > 0 else { return -70.0 }
        let energy = audible.reduce(0.0) { $0 + max(1.0, $1.seconds) * pow(10.0, $1.lufs / 10.0) }
        return 10.0 * log10(max(1e-12, energy / total))
    }

    // MARK: - Core ITU-R BS.1770-4 / EBU R128 Analyzer

    /// What one track contributes: enough for its own result and for pooling into an album.
    internal struct BlockAnalysis: Sendable {
        var blockEnergies: [Double] = [] // Weighted 400 ms block powers (z_sum)
        var samplePeak = 0.0
        var truePeak = 0.0

        var trackResult: ReplayGainResult {
            let lufs = integrateBlockEnergies(blockEnergies)
            let gainDb = gain(forLUFS: lufs)
            return ReplayGainResult(
                trackGainDb: (gainDb * 100.0).rounded() / 100.0,
                trackPeak: max(samplePeak, truePeak),
                integratedLUFS: lufs,
                truePeak: truePeak
            )
        }
    }

    /// Measures a track as it is decoded. Memory grows by one number per 100 ms, whatever the file's length.
    internal struct LoudnessAccumulator {
        private struct Channel {
            let weight: Double
            var stage1: Biquad
            var stage2: Biquad
            var truePeak = TruePeakFollower()
            var hopEnergies: [Double] = []
            var hopSum = 0.0
        }

        private let channelCount: Int
        private let hopFrames: Int
        private var channels: [Channel]
        private var framesInHop = 0
        private var samplePeak = 0.0

        init(sampleRate: Double, channels count: Int) {
            channelCount = max(1, count)
            hopFrames = max(1, Int(clamped: (sampleRate * 0.1).rounded()))
            let filters = makeKWeightingFilters(sampleRate: sampleRate)
            channels = (0..<channelCount).map {
                Channel(
                    weight: LoudnessChannelWeights.weight(channel: $0, of: count),
                    stage1: filters.stage1,
                    stage2: filters.stage2
                )
            }
        }

        mutating func consumeInterleaved(_ samples: UnsafePointer<Float>, frameCount: Int) {
            let stride = channelCount
            consume(frameCount: frameCount) { channel, block in
                for frame in 0..<frameCount {
                    block[frame] = Double(samples[frame * stride + channel])
                }
            }
        }

        /// `fill` writes one channel of the next `frameCount` frames into the buffer it is given.
        mutating func consume(frameCount: Int, fill: (_ channel: Int, _ block: inout [Double]) -> Void) {
            guard frameCount > 0 else { return }
            var block = [Double](repeating: 0, count: frameCount)
            for index in 0..<channelCount {
                fill(index, &block)
                var channel = channels[index]
                for frame in 0..<frameCount {
                    let x = block[frame]
                    if !x.isFinite { block[frame] = 0 } else if abs(x) > samplePeak { samplePeak = abs(x) }
                }
                channel.truePeak.consume(block)
                if channel.weight > 0 {
                    var filled = framesInHop
                    for x in block {
                        let y = channel.stage2.process(channel.stage1.process(x))
                        channel.hopSum += y * y
                        filled += 1
                        if filled == hopFrames {
                            channel.hopEnergies.append(channel.hopSum)
                            channel.hopSum = 0
                            filled = 0
                        }
                    }
                }
                channels[index] = channel
            }
            framesInHop = (framesInHop + frameCount) % hopFrames
        }

        /// 400 ms blocks, one every 100 ms. A track shorter than 400 ms counts as a single block.
        func finish() -> BlockAnalysis {
            let hops = channels.map(\.hopEnergies.count).max() ?? 0
            let energies = (0..<hops).map { hop in
                channels.reduce(0.0) { $1.weight > 0 ? $0 + $1.weight * $1.hopEnergies[hop] : $0 }
            }
            var analysis = BlockAnalysis()
            analysis.samplePeak = samplePeak
            analysis.truePeak = max(samplePeak, channels.map(\.truePeak.peak).max() ?? 0)
            if hops >= 4 {
                analysis.blockEnergies = (0...(hops - 4)).map { start in
                    energies[start..<(start + 4)].reduce(0, +) / Double(4 * hopFrames)
                }
            } else {
                let frames = hops * hopFrames + framesInHop
                let tail = channels.reduce(0.0) { $0 + $1.weight * $1.hopSum }
                if frames > 0 {
                    analysis.blockEnergies = [(energies.reduce(0, +) + tail) / Double(frames)]
                }
            }
            return analysis
        }
    }

    /// Analyzes planar Float32 PCM channels (`samples[channel][frame]`) at `sampleRate` Hz
    /// and returns ReplayGain 2.0 Track Gain, Sample/True Peak, and Integrated LUFS.
    public static func analyzePCM(samples: [[Float]], sampleRate: Double) -> ReplayGainResult {
        guard let frameCount = samples.first?.count, frameCount > 0, sampleRate > 0 else {
            return BlockAnalysis().trackResult
        }
        var accumulator = LoudnessAccumulator(sampleRate: sampleRate, channels: samples.count)
        var start = 0
        while start < frameCount {
            let count = min(65_536, frameCount - start)
            accumulator.consume(frameCount: count) { channel, block in
                let source = samples[channel]
                for frame in 0..<count {
                    block[frame] = start + frame < source.count ? Double(source[start + frame]) : 0
                }
            }
            start += count
        }
        return accumulator.finish().trackResult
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
    /// A song of a CUE album is only the part of the file between its two times.
    public static func scanTrack(
        at url: URL, startSeconds: Double? = nil, endSeconds: Double? = nil
    ) async throws -> ReplayGainResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        return try measureBlocks(at: url, startSeconds: startSeconds, endSeconds: endSeconds).trackResult
    }

    private static func measureBlocks(
        at url: URL, startSeconds: Double? = nil, endSeconds: Double? = nil
    ) throws -> BlockAnalysis {
        var accumulator: LoudnessAccumulator?
        try streamInterleavedPCM(from: url, startSeconds: startSeconds, endSeconds: endSeconds) { samples, frameCount, channels, sampleRate in
            if accumulator == nil {
                accumulator = LoudnessAccumulator(sampleRate: sampleRate, channels: channels)
            }
            accumulator!.consumeInterleaved(samples, frameCount: frameCount)
        }
        return accumulator?.finish() ?? BlockAnalysis()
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
            try Task.checkCancellation()
            let analysis = try measureBlocks(at: url, startSeconds: track.cueStartSeconds, endSeconds: track.cueEndSeconds)
            let result = analysis.trackResult
            trackResults[track.id] = result

            pooledBlocks.append(contentsOf: analysis.blockEnergies)
            maxAlbumPeak = max(maxAlbumPeak, result.trackPeak)
        }

        let albumLUFS = integrateBlockEnergies(pooledBlocks)
        let albumGain = gain(forLUFS: albumLUFS)

        return AlbumReplayGainResult(
            albumGainDb: (albumGain * 100.0).rounded() / 100.0,
            albumPeak: maxAlbumPeak,
            albumLUFS: albumLUFS,
            trackResults: trackResults
        )
    }

    /// The part of a wanted gain that fits below full scale, for a file whose highest true peak is `truePeak`. Cuts pass
    /// unchanged. MP3, AAC, Opus and Ogg move the peaks a little when they are encoded again and get 1 dB of room.
    public static func gainWithoutClipping(_ gainDb: Double, truePeak: Double, lossyFormat: Bool) -> Double {
        guard gainDb.isFinite else { return 0 }
        guard gainDb > 0, truePeak > 0 else { return gainDb }
        let room = -20 * log10(truePeak) - (lossyFormat ? 1.0 : 0.1)
        // Less than a twentieth of a decibel is not worth writing the file again.
        return room < 0.05 ? 0 : min(gainDb, (room * 100).rounded(.down) / 100)
    }

    /// The `ffmpeg` filter and codec for a baked-in gain. The file keeps its bit depth: 16-bit results are rounded with
    /// dither, so quiet passages stay free of distortion.
    static func permanentGainArguments(
        gainDb: Double, format: AudioFormat, bitDepth: Int, bitrateKbps: Int, isFloatingPoint: Bool = false
    ) -> [String] {
        let gain = String(format: "volume=%.2fdB:precision=double", gainDb)
        if isFloatingPoint {
            // Whole numbers would cut off what such a file holds above full scale.
            switch format {
            case .wav: return ["-af", gain, "-c:a", bitDepth > 32 ? "pcm_f64le" : "pcm_f32le"]
            case .aiff: return ["-af", gain, "-c:a", bitDepth > 32 ? "pcm_f64be" : "pcm_f32be"]
            case .wavpack: return ["-af", gain + ",aresample=osf=fltp", "-c:a", "wavpack"]
            default: break
            }
        }
        let bits = bitDepth > 0 ? bitDepth : 24
        let filter: String
        switch format {
        case .flac, .alac, .wav, .aiff: filter = bits <= 16 ? gain + ",aresample=osf=s16:dither_method=triangular" : gain
        // Without a wanted format ffmpeg writes every WavPack file with 32-bit floating-point samples.
        case .wavpack: filter = gain + (bits <= 16 ? ",aresample=osf=s16p:dither_method=triangular" : ",aresample=osf=s32p")
        default: filter = gain
        }
        func bitrate(least: Int, unknown: Int) -> [String] {
            ["-b:a", "\(max(least, bitrateKbps > 0 ? bitrateKbps : unknown))k"]
        }
        let codec: [String]
        switch format {
        case .flac: codec = ["-c:a", "flac", "-compression_level", "5"]
        case .alac: codec = ["-c:a", "alac"]
        case .wav: codec = ["-c:a", bits >= 32 ? "pcm_s32le" : bits > 16 ? "pcm_s24le" : "pcm_s16le"]
        case .aiff: codec = ["-c:a", bits >= 32 ? "pcm_s32be" : bits > 16 ? "pcm_s24be" : "pcm_s16be"]
        case .mp3: codec = ["-c:a", "libmp3lame"] + bitrate(least: 192, unknown: 320)
        case .aac: codec = ["-c:a", "aac"] + bitrate(least: 192, unknown: 256)
        case .opus: codec = ["-c:a", "libopus"] + bitrate(least: 128, unknown: 192)
        case .ogg: codec = ["-c:a", "libvorbis", "-q:a", "7"]
        case .wavpack: codec = (17...24).contains(bits) ? ["-bits_per_raw_sample", "24", "-c:a", "wavpack"] : ["-c:a", "wavpack"]
        default: codec = []
        }
        return ["-af", filter] + codec
    }

    internal static func permanentGainCommandArguments(
        inputPath: String,
        outputPath: String,
        gainDb: Double,
        format: AudioFormat,
        bitDepth: Int,
        bitrateKbps: Int,
        isFloatingPoint: Bool = false
    ) -> [String] {
        var ffmpegArgs = [
            "-y",
            "-v", "error",
            "-protocol_whitelist", "file",
            "-i", inputPath,
            "-vn"
        ]
        ffmpegArgs += permanentGainArguments(
            gainDb: gainDb,
            format: format,
            bitDepth: bitDepth,
            bitrateKbps: bitrateKbps,
            isFloatingPoint: isFloatingPoint
        )
        ffmpegArgs.append(outputPath)
        return ffmpegArgs
    }

    /// Permanently bakes a gain adjustment (in dB) into the audio stream via `ffmpeg` volume filter,
    /// optionally creating a `.pre-gain.bak` backup first and preserving tags + artwork.
    /// A raise stops where the song's true peak reaches full scale; a song that is already there is left as it is.
    @discardableResult
    public static func applyPermanentGainAdjustment(
        url: URL,
        gainDb: Double,
        outputURL: URL,
        createBackup: Bool = true,
        policy: TagWritePolicy = .canWriteTags
    ) async throws -> URL {
        guard policy == .canWriteTags else {
            throw SonoKeepError.readOnlyPolicyViolation(String(localized: "Refused permanent gain adjustment on '\(url.lastPathComponent)' while in read-only mode"))
        }
        #if MAC_APP_STORE
        throw SonoKeepError.unsupportedFormat(String(localized: "Permanent audio gain baking is unavailable in Mac App Store builds."))
        #else
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        guard let ffmpeg = ExternalToolLocator.ffmpegURL else {
            throw SonoKeepError.audioEngineError(String(localized: "ffmpeg is required for permanent audio gain adjustment"))
        }

        // Without the original tags the new file would be written with none, so stop instead of carrying on.
        let (origTrack, origArtworks) = try MetadataIO.readTrack(at: url)

        var safeGainDb = gainDb
        if gainDb > 0 {
            let peak = try measureBlocks(at: url).truePeak
            safeGainDb = gainWithoutClipping(gainDb, truePeak: peak, lossyFormat: !origTrack.format.isLossless)
            guard safeGainDb > 0 else {
                throw SonoKeepError.audioEngineError(
                    String(localized: "The song already reaches full volume, so it can't be made louder without distortion.")
                )
            }
        }

        let fm = FileManager.default
        if createBackup && url.standardizedFileURL == outputURL.standardizedFileURL {
            let backupURL = url.appendingPathExtension("pre-gain.bak")
            if !fm.fileExists(atPath: backupURL.path) {
                // Under its name only when it is complete: a copy that was cut off by a quit would pass for the backup.
                let copy = SafeTagWriter.temporarySiblingURL(for: backupURL)
                defer { try? fm.removeItem(at: copy) }
                try fm.copyItem(at: SafeTagWriter.realFile(url), to: copy)
                try fm.moveItem(at: copy, to: backupURL)
            }
        }

        let tempOut = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".gain-\(UUID().uuidString).\(outputURL.pathExtension)")
        defer { try? fm.removeItem(at: tempOut) }

        let ffmpegArgs = permanentGainCommandArguments(
            inputPath: url.path,
            outputPath: tempOut.path,
            gainDb: safeGainDb,
            format: origTrack.format,
            bitDepth: origTrack.bitDepth,
            bitrateKbps: origTrack.bitrateKbps,
            isFloatingPoint: FormatConverter.isFloatingPoint(url)
        )

        let res = try ExternalToolLocator.runProcess(
            executable: ffmpeg,
            arguments: ffmpegArgs
        )
        guard res.exitCode == 0 else {
            let err = String(decoding: res.stderr, as: UTF8.self)
            throw SonoKeepError.audioEngineError(String(localized: "ffmpeg permanent gain adjustment failed: \(err)"))
        }

        // Preserve tags (clearing old ReplayGain values since gain is now baked in) + artwork
        var updatedTrack = origTrack
        updatedTrack.filePath = tempOut.path
        updatedTrack.replayGainTrackDb = nil
        updatedTrack.replayGainTrackPeak = nil
        updatedTrack.replayGainAlbumDb = nil
        updatedTrack.replayGainAlbumPeak = nil

        // If the tags can't be written the song stays as it is: a changed copy without them would replace it.
        let retagged = try MetadataIO.serializeUpdatedFile(
            originalData: Data(contentsOf: tempOut),
            fileExtension: outputURL.pathExtension,
            track: updatedTrack,
            artworks: origArtworks
        )
        try retagged.write(to: tempOut, options: .atomic)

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

    /// Receives interleaved Float32 chunks in order.
    internal typealias PCMConsumer = (
        _ samples: UnsafePointer<Float>, _ frameCount: Int, _ channels: Int, _ sampleRate: Double
    ) throws -> Void

    /// Decodes only the part of a file between two times, for the songs of a CUE album.
    internal static func streamInterleavedPCM(
        from url: URL, startSeconds: Double?, endSeconds: Double?, consume: PCMConsumer
    ) throws {
        struct PartIsOver: Error {}
        var position = 0
        do {
            try streamInterleavedPCM(from: url) { samples, frames, channels, rate in
                let first = Int(clamped: ((startSeconds ?? 0) * rate).rounded())
                let last = endSeconds.map { Int(clamped: ($0 * rate).rounded()) } ?? Int.max
                let from = min(frames, max(0, first - position))
                let to = min(frames, max(0, last - position))
                if to > from { try consume(samples + from * channels, to - from, channels, rate) }
                position += frames
                if position >= last { throw PartIsOver() }
            }
        } catch is PartIsOver {}
    }

    /// Decodes a file chunk by chunk, so an hour-long mix needs no more memory than a short song.
    internal static func streamInterleavedPCM(from url: URL, consume: PCMConsumer) throws {
        if NativeSandboxAudioReader.supports(detectCodecFormat(for: url)) {
            return try streamWithNativeReader(url: url, consume: consume)
        }
        // A decoder may only be swapped for the next one before it has delivered audio, or the audio would count twice.
        var delivered = false
        let once: PCMConsumer = { samples, frames, channels, rate in
            delivered = true
            try consume(samples, frames, channels, rate)
        }
        do {
            try streamWithExtAudioFile(url: url, consume: once)
            if delivered { return }
        } catch {
            if delivered { throw error }
        }
        #if MAC_APP_STORE
        try streamWithNativeReader(url: url, consume: consume)
        #else
        do {
            try streamWithNativeReader(url: url, consume: once)
            if delivered { return }
        } catch {
            if delivered { throw error }
        }
        try streamWithFFmpeg(url: url, consume: consume)
        #endif
    }

    private static func streamWithNativeReader(url: URL, consume: PCMConsumer) throws {
        let reader = try NativeSandboxAudioReader(url: url)
        defer { reader.close() }
        let channels = max(1, reader.format.channels)
        let chunkFrames = 16_384
        var interleaved = [Float](repeating: 0, count: chunkFrames * channels)
        while true {
            try Task.checkCancellation()
            let read = try interleaved.withUnsafeMutableBufferPointer {
                try reader.readFrames(into: $0.baseAddress!, maxFrames: chunkFrames)
            }
            guard read > 0 else { return }
            try interleaved.withUnsafeBufferPointer {
                try consume($0.baseAddress!, read, channels, reader.format.sampleRate)
            }
        }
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

    private static func streamWithExtAudioFile(url: URL, consume: PCMConsumer) throws {
        let (song, openStatus) = CoreAudioSongFile.open(url)
        guard let song else {
            throw SonoKeepError.audioEngineError("ExtAudioFileOpenURL failed (\(openStatus))")
        }
        defer { song.close() }
        let file = song.ext

        var fileFormat = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &propSize, &fileFormat) == noErr else {
            throw SonoKeepError.audioEngineError(String(localized: "Failed to read file audio format"))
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

        let chunkFrames = 16_384
        var interleaved = [Float](repeating: 0, count: chunkFrames * chCount)
        let channelOrder = SurroundChannelOrder.toStandard(for: file, channels: chCount)

        while true {
            try Task.checkCancellation()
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
            guard framesToRead > 0 else { return }
            if let channelOrder {
                interleaved.withUnsafeMutableBufferPointer {
                    SurroundChannelOrder.apply(channelOrder, to: $0.baseAddress!, frames: Int(framesToRead))
                }
            }
            try interleaved.withUnsafeBufferPointer {
                try consume($0.baseAddress!, Int(framesToRead), chCount, sampleRate)
            }
        }
    }

    internal static func ffmpegDecodeArguments(
        inputPath: String,
        channels: Int,
        sampleRate: Double
    ) -> [String] {
        [
            "-v", "error",
            "-protocol_whitelist", "file,pipe",
            "-i", inputPath,
            "-vn",
            "-ac", "\(channels)",
            "-ar", "\(Int(clamped: sampleRate.rounded()))",
            "-f", "f32le",
            "pipe:1"
        ]
    }

    private static func streamWithFFmpeg(url: URL, consume: PCMConsumer) throws {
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
            arguments: ffmpegDecodeArguments(
                inputPath: url.path,
                channels: chCount,
                sampleRate: sr
            )
        )
        guard res.exitCode == 0 else {
            let err = String(decoding: res.stderr, as: UTF8.self)
            throw SonoKeepError.audioEngineError("ffmpeg ReplayGain decode failed: \(err)")
        }

        let totalFloats = res.stdout.count / 4
        let frameCount = totalFloats / chCount
        guard frameCount > 0 else { return }
        try res.stdout.withUnsafeBytes {
            try consume($0.bindMemory(to: Float.self).baseAddress!, frameCount, chCount, sr)
        }
        #endif
    }
}

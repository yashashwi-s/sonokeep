import AudioToolbox
import AVFoundation
import Foundation
import SonoKeepCore

// MARK: - Wave 8B: foobar2000-Grade Read-Only Batch Audio Integrity Verifier

public enum IntegrityCheckStatus: String, Codable, Sendable, Hashable {
    case verified
    case warning
    case corrupt
    case missing
}

public struct AudioIntegrityResult: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let title: String
    public let filePath: String
    public let formatLabel: String
    public let status: IntegrityCheckStatus
    public let decodedFrames: Int64
    public let expectedDurationSeconds: Double
    public let decodedDurationSeconds: Double
    public let detail: String

    public init(
        trackID: UUID,
        title: String,
        filePath: String,
        formatLabel: String,
        status: IntegrityCheckStatus,
        decodedFrames: Int64,
        expectedDurationSeconds: Double,
        decodedDurationSeconds: Double,
        detail: String
    ) {
        self.trackID = trackID
        self.title = title
        self.filePath = filePath
        self.formatLabel = formatLabel
        self.status = status
        self.decodedFrames = decodedFrames
        self.expectedDurationSeconds = expectedDurationSeconds
        self.decodedDurationSeconds = decodedDurationSeconds
        self.detail = detail
    }
}

public struct AudioIntegrityBatchReport: Codable, Sendable {
    public let generatedAt: Date
    public let results: [AudioIntegrityResult]

    public var verifiedCount: Int { results.filter { $0.status == .verified }.count }
    public var warningCount: Int { results.filter { $0.status == .warning }.count }
    public var corruptCount: Int { results.filter { $0.status == .corrupt }.count }
    public var missingCount: Int { results.filter { $0.status == .missing }.count }

    public init(generatedAt: Date = Date(), results: [AudioIntegrityResult]) {
        self.generatedAt = generatedAt
        self.results = results
    }

    /// Exports an archivist CSV verification audit log.
    public func exportCSV() -> String {
        var lines: [String] = ["status,format,title,decoded_seconds,expected_seconds,detail,file_path"]
        for r in results {
            let cols = [
                r.status.rawValue,
                csvEscape(r.formatLabel),
                csvEscape(r.title),
                String(format: "%.2f", r.decodedDurationSeconds),
                String(format: "%.2f", r.expectedDurationSeconds),
                csvEscape(r.detail),
                csvEscape(r.filePath)
            ]
            lines.append(cols.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func csvEscape(_ s: String) -> String {
        RFC4180CSV.escape(s)
    }
}

/// Strictly read-only streaming audio integrity verifier (inspired by foobar2000's `foo_verifier`).
/// Validates container headers, decodes audio frames end-to-end, detects truncation or unreadable payloads,
/// and never modifies a single byte of any music file.
public enum AudioIntegrityVerifier {

    /// Verifies a single track file on disk (read-only).
    public static func verify(track: Track) -> AudioIntegrityResult {
        let url = URL(fileURLWithPath: track.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .missing,
                decodedFrames: 0,
                expectedDurationSeconds: track.durationSeconds,
                decodedDurationSeconds: 0,
                detail: String(localized: "File not found on disk")
            )
        }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64, size > 0 else {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .corrupt,
                decodedFrames: 0,
                expectedDurationSeconds: track.durationSeconds,
                decodedDurationSeconds: 0,
                detail: String(localized: "Zero-byte file")
            )
        }

        // Container magic sanity check for FLAC / WAV / AIFF / OGG / Opus / DSD / WavPack / APE
        // FLAC and Opus also come inside an MP4. CoreAudio reads both there.
        let isInMP4 = (track.format == .flac || track.format == .opus) && MetadataIO.detectMagicFormat(at: url) == .aac
        if !isInMP4, let headerProblem = checkContainerMagic(url: url, expectedFormat: track.format) {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .corrupt,
                decodedFrames: 0,
                expectedDurationSeconds: track.durationSeconds,
                decodedDurationSeconds: 0,
                detail: headerProblem
            )
        }

        // Stream-decode every frame via native AVAudioFile (covers FLAC, ALAC, WAV, AIFF, MP3, AAC, M4A)
        // or fallback cleanly to NativeSandboxAudioReader for Ogg Vorbis / Opus / WavPack / APE.
        switch track.format {
        case .ogg, .opus, .wavpack, .ape:
            if isInMP4 { return verifyWithAVAudioFile(track: track, url: url, isInMP4: true) }
            return verifyWithNativeSandboxCodec(track: track, url: url)
        case .dsf, .dff:
            return verifyDSDContainer(track: track, url: url, fileSize: size)
        default:
            return verifyWithAVAudioFile(track: track, url: url, isInMP4: isInMP4)
        }
    }

    /// Batch-verifies an array of tracks with progress reporting and cancellation support.
    public static func verifyBatch(
        tracks: [Track],
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> AudioIntegrityBatchReport {
        var results: [AudioIntegrityResult] = []
        results.reserveCapacity(tracks.count)
        let total = tracks.count
        for (idx, track) in tracks.enumerated() {
            if Task.isCancelled { break }
            let res = verify(track: track)
            results.append(res)
            onProgress?(idx + 1, total)
        }
        return AudioIntegrityBatchReport(results: results)
    }

    private static func verifyWithAVAudioFile(track: Track, url: URL, isInMP4: Bool) -> AudioIntegrityResult {
        do {
            // Apple's file class can count more samples in an MP4 than there are, and calls the end of the file an error.
            // Healthy songs were called damaged. The reader of the player just says that there is no more.
            if isInMP4 || FLACBlockSizes.read(at: url) != nil {
                return try verifyAsThePlayerReads(track: track, url: url)
            }
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            let sr = max(1.0, format.sampleRate)
            let declaredFrames = file.length
            guard declaredFrames > 0 else {
                return AudioIntegrityResult(
                    trackID: track.id,
                    title: track.displayTitle,
                    filePath: track.filePath,
                    formatLabel: track.format.displayName,
                    status: .corrupt,
                    decodedFrames: 0,
                    expectedDurationSeconds: track.durationSeconds,
                    decodedDurationSeconds: 0,
                    detail: String(localized: "Audio container declares 0 frames")
                )
            }

            let chunkCap: AVAudioFrameCount = 32_768
            guard let pcmFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sr,
                channels: format.channelCount,
                interleaved: false
            ), let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: chunkCap) else {
                return AudioIntegrityResult(
                    trackID: track.id,
                    title: track.displayTitle,
                    filePath: track.filePath,
                    formatLabel: track.format.displayName,
                    status: .corrupt,
                    decodedFrames: 0,
                    expectedDurationSeconds: track.durationSeconds,
                    decodedDurationSeconds: 0,
                    detail: String(localized: "Invalid PCM audio format")
                )
            }

            var decodedTotal: Int64 = 0
            while file.framePosition < declaredFrames {
                let remaining = declaredFrames - file.framePosition
                let toRead = AVAudioFrameCount(min(Int64(chunkCap), remaining))
                guard toRead > 0 else { break }
                buffer.frameLength = 0
                try file.read(into: buffer, frameCount: toRead)
                if buffer.frameLength == 0 { break }
                decodedTotal += Int64(buffer.frameLength)
            }

            return result(track: track, decodedFrames: decodedTotal, declaredFrames: declaredFrames, sampleRate: sr)
        } catch {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .corrupt,
                decodedFrames: 0,
                expectedDurationSeconds: track.durationSeconds,
                decodedDurationSeconds: 0,
                detail: String(localized: "Decode failed: \(error.localizedDescription)")
            )
        }
    }

    /// Decodes with the reader of the player. Apple's own file class refuses FLAC files with two block sizes.
    private static func verifyAsThePlayerReads(track: Track, url: URL) throws -> AudioIntegrityResult {
        let (song, status) = CoreAudioSongFile.open(url)
        guard let song else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        defer { song.close() }
        func check(_ status: OSStatus) throws {
            guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        var file = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileGetProperty(song.ext, kExtAudioFileProperty_FileDataFormat, &size, &file))
        var declaredFrames: Int64 = 0
        var lengthSize = UInt32(MemoryLayout<Int64>.size)
        try check(ExtAudioFileGetProperty(song.ext, kExtAudioFileProperty_FileLengthFrames, &lengthSize, &declaredFrames))
        let channels = max(1, file.mChannelsPerFrame)
        var client = AudioStreamBasicDescription(
            mSampleRate: file.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        try check(ExtAudioFileSetProperty(song.ext, kExtAudioFileProperty_ClientDataFormat, size, &client))
        let chunk: UInt32 = 32_768
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(chunk * client.mBytesPerFrame), alignment: 16)
        defer { buffer.deallocate() }
        var decodedFrames: Int64 = 0
        while true {
            var frames = chunk
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: channels, mDataByteSize: chunk * client.mBytesPerFrame, mData: buffer))
            try check(ExtAudioFileRead(song.ext, &frames, &list))
            if frames == 0 { break }
            decodedFrames += Int64(frames)
        }
        return result(track: track, decodedFrames: decodedFrames, declaredFrames: declaredFrames, sampleRate: max(1, file.mSampleRate))
    }

    private static func result(track: Track, decodedFrames: Int64, declaredFrames: Int64, sampleRate: Double) -> AudioIntegrityResult {
        let decodedSec = Double(decodedFrames) / sampleRate
        // Apple's reader shortens some songs to what is left of the file. The file itself still says how long it was.
        let declaredSec = max(Double(declaredFrames) / sampleRate, FormatConverter.declaredSeconds(of: URL(fileURLWithPath: track.filePath)) ?? 0)
        if decodedFrames == 0 {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .corrupt,
                decodedFrames: 0,
                expectedDurationSeconds: track.durationSeconds,
                decodedDurationSeconds: 0,
                detail: String(localized: "Stream produced zero decodable frames")
            )
        }

        // Detect significant premature truncation (> 1.5s shorter than header length)
        if declaredSec - decodedSec > 1.5 {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .warning,
                decodedFrames: decodedFrames,
                expectedDurationSeconds: track.durationSeconds > 0 ? track.durationSeconds : declaredSec,
                decodedDurationSeconds: decodedSec,
                detail: String(localized: "Truncated stream: decoded \(shownNumber("%.1f", decodedSec))s vs header \(shownNumber("%.1f", declaredSec))s")
            )
        }

        return AudioIntegrityResult(
            trackID: track.id,
            title: track.displayTitle,
            filePath: track.filePath,
            formatLabel: track.format.displayName,
            status: .verified,
            decodedFrames: decodedFrames,
            expectedDurationSeconds: track.durationSeconds > 0 ? track.durationSeconds : declaredSec,
            decodedDurationSeconds: decodedSec,
            detail: String(localized: "Stream decoded cleanly (\(decodedFrames.formatted()) frames)")
        )
    }

    private static func verifyWithNativeSandboxCodec(track: Track, url: URL) -> AudioIntegrityResult {
        do {
            let reader = try NativeSandboxAudioReader(url: url, format: track.format)
            defer { reader.close() }
            let info = reader.format
            let channels = max(1, info.channels)
            let chunkFrames = 8192
            var scratch = [Float](repeating: 0, count: chunkFrames * channels)
            var decodedTotal: Int64 = 0
            while true {
                let got = try scratch.withUnsafeMutableBufferPointer { buf in
                    try reader.readFrames(into: buf.baseAddress!, maxFrames: chunkFrames)
                }
                if got == 0 { break }
                decodedTotal += Int64(got)
            }
            if reader.damagedPlaces > 0 { throw reader.damageError }
            guard info.sampleRate > 0, decodedTotal > 0 else {
                return AudioIntegrityResult(
                    trackID: track.id,
                    title: track.displayTitle,
                    filePath: track.filePath,
                    formatLabel: track.format.displayName,
                    status: .corrupt,
                    decodedFrames: 0,
                    expectedDurationSeconds: track.durationSeconds,
                    decodedDurationSeconds: 0,
                    detail: String(localized: "Native codec decoded 0 frames")
                )
            }
            let decodedDuration = Double(decodedTotal) / info.sampleRate
            if info.totalFrames > 0, info.durationSeconds - decodedDuration > 0.5 {
                return AudioIntegrityResult(
                    trackID: track.id,
                    title: track.displayTitle,
                    filePath: track.filePath,
                    formatLabel: track.format.displayName,
                    status: .warning,
                    decodedFrames: decodedTotal,
                    expectedDurationSeconds: track.durationSeconds > 0 ? track.durationSeconds : info.durationSeconds,
                    decodedDurationSeconds: decodedDuration,
                    detail: String(localized: "Truncated stream: decoded \(shownNumber("%.1f", decodedDuration))s vs header \(shownNumber("%.1f", info.durationSeconds))s")
                )
            }
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .verified,
                decodedFrames: decodedTotal,
                expectedDurationSeconds: track.durationSeconds > 0 ? track.durationSeconds : info.durationSeconds,
                decodedDurationSeconds: decodedDuration,
                detail: String(localized: "Native codec decoded cleanly (\(decodedTotal.formatted()) frames)")
            )
        } catch {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .corrupt,
                decodedFrames: 0,
                expectedDurationSeconds: track.durationSeconds,
                decodedDurationSeconds: 0,
                detail: String(localized: "Native codec verification failed: \(error.localizedDescription)")
            )
        }
    }

    private static func verifyDSDContainer(track: Track, url: URL, fileSize: Int64) -> AudioIntegrityResult {
        guard fileSize >= 92 else {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .corrupt,
                decodedFrames: 0,
                expectedDurationSeconds: track.durationSeconds,
                decodedDurationSeconds: 0,
                detail: String(localized: "Truncated DSD header")
            )
        }
        // The header says how much sound belongs to the song. Without this, half a file passed as verified.
        let found = MetadataIO.validateFileIntegrity(at: url)
        if found.isCorrupt {
            return AudioIntegrityResult(
                trackID: track.id,
                title: track.displayTitle,
                filePath: track.filePath,
                formatLabel: track.format.displayName,
                status: .warning,
                decodedFrames: 0,
                expectedDurationSeconds: track.durationSeconds,
                decodedDurationSeconds: 0,
                detail: found.reason ?? String(localized: "Truncated DSD header")
            )
        }
        return AudioIntegrityResult(
            trackID: track.id,
            title: track.displayTitle,
            filePath: track.filePath,
            formatLabel: track.format.displayName,
            status: .verified,
            decodedFrames: 0,
            expectedDurationSeconds: track.durationSeconds,
            decodedDurationSeconds: track.durationSeconds,
            detail: String(localized: "DSD container header verified (\(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)))")
        )
    }

    private static func checkContainerMagic(url: URL, expectedFormat: AudioFormat) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return String(localized: "Cannot open file for reading")
        }
        defer { try? handle.close() }
        // `readData(ofLength:)` ends the app when the drive is gone or a folder has the name of the song.
        guard let header = try? handle.readChunk(upToCount: 16) else {
            return String(localized: "Cannot open file for reading")
        }
        guard header.count >= 4 else { return String(localized: "File truncated (< 4 bytes)") }
        let magic4 = String(decoding: header.prefix(4), as: UTF8.self)
        switch expectedFormat {
        case .flac:
            // FLAC files either start with "fLaC" or an ID3v2 tag ("ID3") preceding "fLaC"
            if magic4 != "fLaC" && !magic4.hasPrefix("ID3") {
                return String(localized: "Invalid FLAC signature (expected 'fLaC', found '\(magic4)')")
            }
        case .wav:
            if !["RIFF", "RF64", "BW64"].contains(magic4) {
                return String(localized: "Invalid WAV signature (expected 'RIFF')")
            }
        case .aiff:
            if magic4 != "FORM" {
                return String(localized: "Invalid AIFF signature (expected 'FORM')")
            }
        case .ogg, .opus:
            if magic4 != "OggS" {
                return String(localized: "Invalid Ogg container signature (expected 'OggS')")
            }
        case .wavpack:
            if magic4 != "wvpk" && !magic4.hasPrefix("ID3") {
                return String(localized: "Invalid WavPack signature (expected 'wvpk')")
            }
        case .ape:
            if magic4 != "MAC " && !magic4.hasPrefix("ID3") {
                return String(localized: "Invalid Monkey's Audio signature (expected 'MAC ')")
            }
        case .dsf:
            if magic4 != "DSD " {
                return String(localized: "Invalid DSF signature (expected 'DSD ')")
            }
        case .dff:
            if magic4 != "FRM8" {
                return String(localized: "Invalid DSDIFF signature (expected 'FRM8')")
            }
        default:
            break
        }
        return nil
    }
}

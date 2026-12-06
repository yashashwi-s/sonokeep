import Foundation
import CryptoKit
import SonoKeepCore

public enum MetadataIO {

    /// Detects audio format using magic bytes first, falling back to file extension.
    public static func detectFormat(data: Data, fileExtension ext: String) -> AudioFormat {
        if data.count >= 12 {
            let head4 = String(decoding: data[0..<4], as: UTF8.self)
            if head4 == "fLaC" { return .flac }
            if head4 == "OggS" {
                // Peek inside first page payload for OpusHead vs vorbis
                if data.count >= 36 {
                    let segCount = Int(data[26])
                    let payloadStart = 27 + segCount
                    if payloadStart + 8 <= data.count {
                        let sig = String(decoding: data[payloadStart..<(payloadStart + 8)], as: UTF8.self)
                        if sig == "OpusHead" { return .opus }
                    }
                }
                return .ogg
            }
            if head4 == "RIFF" && String(decoding: data[8..<12], as: UTF8.self) == "WAVE" { return .wav }
            if head4 == "FORM" {
                let formType = String(decoding: data[8..<12], as: UTF8.self)
                if formType == "AIFF" || formType == "AIFC" { return .aiff }
            }
            if head4 == "wvpk" { return .wavpack }
            if head4 == "MAC " { return .ape }
            if head4 == "DSD " { return .dsf }
            if head4 == "FRM8" && data.count >= 16 && String(decoding: data[12..<16], as: UTF8.self) == "DSD " { return .dff }
            if data.count >= 16 && data[0] == 0x30 && data[1] == 0x26 && data[2] == 0xB2 && data[3] == 0x75 { return .wma }
            let boxType = String(decoding: data[4..<8], as: UTF8.self)
            if boxType == "ftyp" || boxType == "moov" || boxType == "mdat" || boxType == "free" {
                return .aac // Refined to .alac vs .aac by MP4TagCodec
            }
            if head4.hasPrefix("ID3") {
                // Could be MP3 or rarely FLAC with leading ID3v2
                if ext.lowercased() == "flac" { return .flac }
                return .mp3
            }
            // Raw MP3 frame sync (0xFF 0xE0)
            if data[0] == 0xFF && (data[1] & 0xE0) == 0xE0 && ext.lowercased() == "mp3" {
                return .mp3
            }
        }
        return AudioFormat.from(fileExtension: ext)
    }

    /// Reads complete track metadata, audio technical properties, and embedded artworks from disk.
    public static func readTrack(at url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !data.isEmpty else {
            throw SonoKeepError.corruptFile("Audio file is empty: \(url.lastPathComponent)")
        }

        let format = detectFormat(data: data, fileExtension: url.pathExtension)
        var (track, artworks): (Track, [EmbeddedArtwork])

        switch format {
        case .mp3:
            (track, artworks) = try ID3TagCodec.readMP3(data: data, url: url, sourceID: sourceID)
        case .flac:
            (track, artworks) = try FLACVorbisCodec.readFLAC(data: data, url: url, sourceID: sourceID)
        case .ogg, .opus:
            (track, artworks) = try OggOpusCodec.readOggOrOpus(data: data, url: url, sourceID: sourceID)
        case .aac, .alac:
            (track, artworks) = try MP4TagCodec.readMP4(data: data, url: url, sourceID: sourceID)
        case .wavpack:
            (track, artworks) = try APEv2Codec.readWavPack(data: data, url: url, sourceID: sourceID)
        case .ape:
            (track, artworks) = try APEv2Codec.readMonkeysAudio(data: data, url: url, sourceID: sourceID)
        case .wav:
            (track, artworks) = try RIFFAndDSDCodec.readWAV(data: data, url: url, sourceID: sourceID)
        case .aiff:
            (track, artworks) = try RIFFAndDSDCodec.readAIFF(data: data, url: url, sourceID: sourceID)
        case .dsf:
            (track, artworks) = try RIFFAndDSDCodec.readDSF(data: data, url: url, sourceID: sourceID)
        case .dff:
            (track, artworks) = try RIFFAndDSDCodec.readDFF(data: data, url: url, sourceID: sourceID)
        case .wma:
            (track, artworks) = try RIFFAndDSDCodec.readWMA(data: data, url: url, sourceID: sourceID)
        case .unknown:
            throw SonoKeepError.unsupportedFormat("Unsupported audio file: \(url.lastPathComponent)")
        }

        // Populate filesystem & volume metadata
        if let res = try? url.resourceValues(forKeys: [
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .volumeUUIDStringKey
        ]) {
            if let sz = res.fileSize { track.fileSize = Int64(sz) }
            if let mod = res.contentModificationDate { track.dateModified = mod }
            if let vol = res.volumeUUIDString { track.volumeUUID = vol }
        }

        track.isHiRes = track.computedIsHiRes
        return (track, artworks)
    }

    /// Extracts all embedded artworks from an audio file.
    public static func extractArtworks(from url: URL) throws -> [EmbeddedArtwork] {
        try readTrack(at: url).artworks
    }

    /// Parses and returns EVERY raw tag frame, Vorbis comment, MP4 atom, APEv2 item, RIFF INFO chunk,
    /// ID3v1 field, or ASF descriptor actually stored inside the audio file, along with exact byte sizes.
    public static func inspectRawFrames(at url: URL) throws -> [RawTagFrame] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !data.isEmpty else {
            throw SonoKeepError.corruptFile("Audio file is empty: \(url.lastPathComponent)")
        }
        return try inspectRawFrames(data: data, fileExtension: url.pathExtension)
    }

    /// Parses raw tag frames directly from in-memory file bytes.
    public static func inspectRawFrames(data: Data, fileExtension: String) throws -> [RawTagFrame] {
        guard !data.isEmpty else {
            throw SonoKeepError.corruptFile("Audio data is empty")
        }
        let format = detectFormat(data: data, fileExtension: fileExtension)
        switch format {
        case .mp3:
            return ID3TagCodec.inspectMP3RawFrames(data: data)
        case .flac:
            return FLACVorbisCodec.inspectFLACRawFrames(data: data)
        case .ogg, .opus:
            return OggOpusCodec.inspectRawFrames(data: data)
        case .aac, .alac:
            return MP4TagCodec.inspectMP4RawFrames(data: data)
        case .wavpack, .ape:
            return APEv2Codec.inspectRawFrames(in: data)
        case .wav:
            return RIFFAndDSDCodec.inspectWAVRawFrames(data: data)
        case .aiff:
            return RIFFAndDSDCodec.inspectAIFFRawFrames(data: data)
        case .dsf:
            return RIFFAndDSDCodec.inspectDSFRawFrames(data: data)
        case .dff:
            return RIFFAndDSDCodec.inspectDFFRawFrames(data: data)
        case .wma:
            return RIFFAndDSDCodec.inspectWMARawFrames(data: data)
        case .unknown:
            throw SonoKeepError.unsupportedFormat("Unsupported audio format: .\(fileExtension)")
        }
    }

    /// Checks container headers, frame syncs, and chunk sizes for corruption or truncation.
    public static func validateFileIntegrity(at url: URL) -> (isCorrupt: Bool, reason: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (true, "File not found on disk")
        }
        do {
            let (track, _) = try readTrack(at: url)
            if track.isCorrupt {
                return (true, track.corruptionReason ?? "Container header integrity check failed")
            }
            if track.fileSize == 0 {
                return (true, "Empty 0-byte audio file")
            }
            return (false, nil)
        } catch {
            return (true, error.localizedDescription)
        }
    }

    /// Streams file bytes in 1 MB chunks to compute an exact SHA-256 hex digest with low memory usage.
    public static func computeFileSHA256(at url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunkSize = 1024 * 1024
        while true {
            let chunk = try handle.read(upToCount: chunkSize)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Low-level serializer producing complete updated file bytes for a given track and artwork list.
    internal static func serializeUpdatedFile(
        originalData: Data,
        fileExtension: String,
        track: Track,
        artworks: [EmbeddedArtwork],
        id3Version: ID3Version? = nil
    ) throws -> Data {
        let format = detectFormat(data: originalData, fileExtension: fileExtension)
        switch format {
        case .mp3:
            return try ID3TagCodec.writeMP3(originalData: originalData, track: track, artworks: artworks, version: id3Version)
        case .flac:
            return try FLACVorbisCodec.writeFLACData(originalData: originalData, track: track, artworks: artworks)
        case .ogg, .opus:
            return try OggOpusCodec.writeOggOrOpus(originalData: originalData, track: track, artworks: artworks)
        case .aac, .alac:
            return try MP4TagCodec.writeMP4(originalData: originalData, track: track, artworks: artworks)
        case .wavpack, .ape:
            return APEv2Codec.writeAPEv2(originalData: originalData, track: track, artworks: artworks)
        case .wav:
            return try RIFFAndDSDCodec.writeWAV(originalData: originalData, track: track, artworks: artworks)
        case .aiff:
            return try RIFFAndDSDCodec.writeAIFF(originalData: originalData, track: track, artworks: artworks)
        case .dsf:
            return try RIFFAndDSDCodec.writeDSF(originalData: originalData, track: track, artworks: artworks)
        case .dff, .wma, .unknown:
            throw SonoKeepError.unsupportedFormat("Tag writing is not supported for \(format.displayName)")
        }
    }
}

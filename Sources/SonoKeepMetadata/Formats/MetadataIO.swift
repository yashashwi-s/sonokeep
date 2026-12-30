import Foundation
import CryptoKit
import SonoKeepCore

public enum MetadataIO {

    private static let asfHeaderGUID = Data([
        0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11,
        0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C
    ])

    /// Inspects raw magic bytes (and real frame syncs for MP3/ADTS) to identify the true container format.
    /// Returns `nil` when bytes do not match any valid audio header (e.g. random/corrupt bytes).
    public static func detectMagicFormat(data: Data) -> AudioFormat? {
        guard data.count >= 4 else { return nil }
        let base = data.startIndex
        let head4 = String(decoding: data[base..<(base + 4)], as: UTF8.self)

        if head4 == "fLaC" { return .flac }

        if head4 == "OggS" {
            guard data.count >= 28 else { return nil }
            // The first pages of all streams stand together at the beginning. A video can come before the music.
            var page = 0
            while page + 27 <= data.count, data[base + page + 5] & 0x02 != 0 {
                let payloadStart = page + 27 + Int(data[base + page + 26])
                guard payloadStart + 8 <= data.count else { break }
                let signature = data[(base + payloadStart)..<(base + payloadStart + 8)]
                if signature.elementsEqual("OpusHead".utf8) { return .opus }
                if signature.dropFirst().starts(with: "vorbis".utf8) { break }
                page = payloadStart + data[(base + page + 27)..<(base + payloadStart)].reduce(0) { $0 + Int($1) }
            }
            return .ogg
        }

        if RIFFAndDSDCodec.isWAV(data) { return .wav }

        if head4 == "FORM" && data.count >= 12 {
            let formType = String(decoding: data[(base + 8)..<(base + 12)], as: UTF8.self)
            if formType == "AIFF" || formType == "AIFC" { return .aiff }
        }

        if head4 == "wvpk" && data.count >= 32 { return .wavpack }
        if head4 == "MAC " && data.count >= 32 { return .ape }
        if head4 == "DSD " && data.count >= 28 { return .dsf }
        if head4 == "FRM8" && data.count >= 16 &&
            String(decoding: data[(base + 12)..<(base + 16)], as: UTF8.self) == "DSD " {
            return .dff
        }
        if data.count >= 16 && data[base..<(base + 16)] == asfHeaderGUID {
            return .wma
        }

        if data.count >= 12 {
            let boxSize = (UInt32(data[base]) << 24)
                | (UInt32(data[base + 1]) << 16)
                | (UInt32(data[base + 2]) << 8)
                | UInt32(data[base + 3])
            let boxType = String(decoding: data[(base + 4)..<(base + 8)], as: UTF8.self)
            if boxType == "ftyp" && boxSize >= 12 && Int(boxSize) <= data.count {
                return .aac // Refined to .alac vs .aac by MP4TagCodec
            }
            if (boxType == "moov" || boxType == "mdat" || boxType == "free" || boxType == "wide") &&
                (boxSize == 0 || boxSize == 1 || (boxSize >= 8 && Int(boxSize) <= data.count)) {
                let topAtoms = MP4TagCodec.parseChildAtoms(in: data, range: 0..<data.count)
                if topAtoms.contains(where: { $0.type == "ftyp" || $0.type == "moov" }) {
                    return .aac
                }
            }
        }

        // Leading ID3v2 tag(s): skip past them to distinguish FLAC-with-ID3 vs MP3 vs corrupt ID3-only garbage
        if data.count >= 10,
           data[base] == 0x49, data[base + 1] == 0x44, data[base + 2] == 0x33,
           data[base + 3] <= 4,
           data[base + 6] < 0x80, data[base + 7] < 0x80, data[base + 8] < 0x80, data[base + 9] < 0x80 {
            let (leadEnd, trailStart) = ID3TagCodec.locateMP3TagRegions(in: data)
            if leadEnd > 0 && leadEnd + 4 <= data.count {
                let postMagic = String(decoding: data[(base + leadEnd)..<(base + leadEnd + 4)], as: UTF8.self)
                if postMagic == "fLaC" {
                    return .flac
                }
                if postMagic == "MAC " { return .ape }
                if postMagic == "wvpk" { return .wavpack }
            }
            if leadEnd > 0 && leadEnd < trailStart {
                let mpeg = ID3TagCodec.inspectMPEGStream(data: data, audioStart: leadEnd, audioEnd: trailStart, countsFrames: false)
                if mpeg.foundValidFrame {
                    return .mp3
                }
            }
            return nil
        }

        // Raw MPEG audio stream (confirmed consecutive frames or exact single-frame stream)
        let (_, trailStart) = ID3TagCodec.locateMP3TagRegions(in: data)
        if trailStart >= 4 {
            let mpeg = ID3TagCodec.inspectMPEGStream(data: data, audioStart: 0, audioEnd: trailStart, countsFrames: false)
            if mpeg.foundValidFrame {
                return .mp3
            }
        }

        // Raw ADTS AAC stream (confirmed consecutive ADTS frames)
        if hasValidADTSFrames(in: data) {
            return .aac
        }

        return nil
    }

    /// Inspects file header magic bytes on disk with bounded I/O (handles large ID3v2 cover art without mapping huge files).
    /// Returns `nil` if the file has no recognized valid audio magic bytes / frame syncs.
    public static func detectMagicFormat(at url: URL) -> AudioFormat? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize >= 4 else { return nil }
        guard (try? handle.seek(toOffset: 0)) != nil,
              let head = try? handle.read(upToCount: 65_536),
              head.count >= 4 else {
            return nil
        }

        // Check MP4 `ftyp` against full fileSize (in case `ftyp` + `moov` fits in header or file > 64 KB)
        if head.count >= 12 {
            let boxSize = (UInt32(head[0]) << 24)
                | (UInt32(head[1]) << 16)
                | (UInt32(head[2]) << 8)
                | UInt32(head[3])
            let boxType = String(decoding: head[4..<8], as: UTF8.self)
            if boxType == "ftyp" && boxSize >= 12 && UInt64(boxSize) <= fileSize {
                return .aac
            }
        }

        // Handle MP3/FLAC with large leading ID3v2 tag (e.g., multi-MB artwork) by skipping directly past stacked ID3v2 tags
        if head.count >= 10,
           head[0] == 0x49, head[1] == 0x44, head[2] == 0x33,
           head[3] <= 4,
           head[6] < 0x80, head[7] < 0x80, head[8] < 0x80, head[9] < 0x80 {
            var offset: UInt64 = 0
            while offset + 10 <= fileSize {
                guard (try? handle.seek(toOffset: offset)) != nil,
                      let hdr = try? handle.read(upToCount: 10),
                      hdr.count == 10,
                      hdr[0] == 0x49, hdr[1] == 0x44, hdr[2] == 0x33,
                      hdr[3] <= 4,
                      hdr[6] < 0x80, hdr[7] < 0x80, hdr[8] < 0x80, hdr[9] < 0x80 else {
                    break
                }
                let flags = hdr[5]
                let syncSize = ((UInt64(hdr[6]) & 0x7F) << 21)
                    | ((UInt64(hdr[7]) & 0x7F) << 14)
                    | ((UInt64(hdr[8]) & 0x7F) << 7)
                    | (UInt64(hdr[9]) & 0x7F)
                let next = offset + 10 + syncSize + ((flags & 0x10) != 0 ? 10 : 0)
                guard next <= fileSize else { return nil }
                offset = next
            }
            guard offset > 0, offset < fileSize,
                  (try? handle.seek(toOffset: offset)) != nil,
                  let audioSlice = try? handle.read(upToCount: 65_536),
                  audioSlice.count >= 4 else {
                return nil
            }
            switch String(decoding: audioSlice[0..<4], as: UTF8.self) {
            case "fLaC": return .flac
            case "MAC ": return .ape
            case "wvpk": return .wavpack
            default: break
            }
            var audioEnd = audioSlice.count
            // If we read to EOF, strip trailing ID3v1/APEv2 from the slice before checking MPEG frames
            if offset + UInt64(audioSlice.count) >= fileSize {
                let (_, trailStart) = ID3TagCodec.locateMP3TagRegions(in: audioSlice)
                audioEnd = trailStart
            }
            if audioEnd >= 4, ID3TagCodec.inspectMPEGStream(data: audioSlice, audioStart: 0, audioEnd: audioEnd, countsFrames: false).foundValidFrame {
                return .mp3
            }
            return nil
        }

        // For files > 64 KB starting with `moov`/`mdat`/`free`/`wide`, look at the whole layout
        if fileSize > UInt64(head.count), head.count >= 12 {
            let boxType = String(decoding: head[4..<8], as: UTF8.self)
            if boxType == "moov" || boxType == "mdat" || boxType == "free" || boxType == "wide" {
                if let parts = try? SongFileBytes.load(url) {
                    return detectMagicFormat(data: parts)
                }
            }
        }

        return detectMagicFormat(data: head)
    }

    private static func hasValidADTSFrames(in data: Data) -> Bool {
        let base = data.startIndex
        let count = data.count
        guard count >= 7 else { return false }
        func parseADTSLength(at offset: Int) -> Int? {
            guard offset + 7 <= count else { return nil }
            let b0 = data[base + offset]
            let b1 = data[base + offset + 1]
            let b2 = data[base + offset + 2]
            let b3 = data[base + offset + 3]
            let b4 = data[base + offset + 4]
            let b5 = data[base + offset + 5]
            // Sync 0xFFF, layer bits == 00
            guard b0 == 0xFF && (b1 & 0xF6) == 0xF0 else { return nil }
            let srIndex = (b2 >> 2) & 0x0F
            guard srIndex <= 12 else { return nil }
            let frameLen = (Int(b3 & 0x03) << 11) | (Int(b4) << 3) | Int((b5 >> 5) & 0x07)
            guard frameLen >= 7 && offset + frameLen <= count else { return nil }
            return frameLen
        }
        guard let len1 = parseADTSLength(at: 0) else { return false }
        if len1 == count { return true }
        guard let len2 = parseADTSLength(at: len1) else { return false }
        if len1 + len2 == count { return true }
        return parseADTSLength(at: len1 + len2) != nil
    }

    /// Detects audio format using magic bytes first, falling back to file extension.
    public static func detectFormat(data: Data, fileExtension ext: String) -> AudioFormat {
        if let magic = detectMagicFormat(data: data) {
            return magic
        }
        return AudioFormat.from(fileExtension: ext)
    }

    /// Detects audio format on disk using magic bytes first, falling back to file extension.
    public static func detectFormat(at url: URL) -> AudioFormat {
        if let magic = detectMagicFormat(at: url) {
            return magic
        }
        return AudioFormat.from(fileExtension: url.pathExtension)
    }

    /// Reads complete track metadata, audio technical properties, and embedded artworks from disk.
    public static func readTrack(at url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        return try readTrack(data: SongFileBytes.load(url), at: url, sourceID: sourceID)
    }

    /// `data` holds at least the parts of the file at `url` that `SongFileBytes` loads.
    static func readTrack(data: Data, at url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        guard !data.isEmpty else {
            throw SonoKeepError.corruptFile(String(localized: "Audio file is empty: \(url.lastPathComponent)"))
        }

        let format = detectFormat(data: data, fileExtension: url.pathExtension)
        if format == .ape || format == .wavpack, data.starts(with: "ID3".utf8) {
            // Some programs put the tag of an MP3 in front of these. It counts where the file's own tag says nothing.
            let start = data.startIndex, end = start + ID3TagCodec.locateMP3TagRegions(in: data).leadingEnd
            let sound = data.subdata(in: end..<data.endIndex)
            guard !sound.starts(with: "ID3".utf8) else {
                throw SonoKeepError.corruptFile(String(localized: "Unrecognized or corrupt audio header in \(url.lastPathComponent)"))
            }
            var (track, artworks) = try readTrack(data: sound, at: url, sourceID: sourceID)
            if !track.tagTypes.contains(.apev2) {
                try? ID3TagCodec.parseID3v2(data: data.subdata(in: start..<end), into: &track, artworks: &artworks)
                ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
            }
            return (track, artworks)
        }
        var (track, artworks): (Track, [EmbeddedArtwork])

        switch format {
        case .mp3:
            (track, artworks) = try ID3TagCodec.readMP3(data: data, url: url, sourceID: sourceID)
        case .flac:
            (track, artworks) = try FLACVorbisCodec.readFLAC(data: data, url: url, sourceID: sourceID)
        case .ogg, .opus:
            (track, artworks) = try OggOpusCodec.readOggOrOpus(data: data, url: url, sourceID: sourceID)
        case .aac, .alac:
            if let raw = try RawAACReader.read(data: data, url: url, sourceID: sourceID) {
                (track, artworks) = raw
            } else {
                (track, artworks) = try MP4TagCodec.readMP4(data: data, url: url, sourceID: sourceID)
            }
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
            throw SonoKeepError.unsupportedFormat(String(localized: "Unsupported audio file: \(url.lastPathComponent)"))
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

        track.removeImpossibleNumbers()
        for field in [\Track.artists, \.albumArtists, \.genres, \.composers, \.conductors, \.performers, \.moods, \.styles]
        where track[keyPath: field].count > TagParseHelpers.mostValues {
            track[keyPath: field] = Array(track[keyPath: field].prefix(TagParseHelpers.mostValues))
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
        let data = try SongFileBytes.load(url)
        guard !data.isEmpty else {
            throw SonoKeepError.corruptFile(String(localized: "Audio file is empty: \(url.lastPathComponent)"))
        }
        return try inspectRawFrames(data: data, fileExtension: url.pathExtension)
    }

    /// Parses raw tag frames directly from in-memory file bytes.
    public static func inspectRawFrames(data: Data, fileExtension: String) throws -> [RawTagFrame] {
        guard !data.isEmpty else {
            throw SonoKeepError.corruptFile(String(localized: "Audio data is empty"))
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
            throw SonoKeepError.unsupportedFormat(String(localized: "Unsupported audio format: .\(fileExtension)"))
        }
    }

    /// Checks container headers, frame syncs, and chunk sizes for corruption or truncation.
    public static func validateFileIntegrity(at url: URL) -> (isCorrupt: Bool, reason: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (true, String(localized: "File not found on disk"))
        }
        if detectMagicFormat(at: url) == nil {
            return (true, String(localized: "Unrecognized or corrupt audio header in \(url.lastPathComponent)"))
        }
        do {
            let (track, _) = try readTrack(at: url)
            if track.isCorrupt {
                return (true, track.corruptionReason ?? String(localized: "Container header integrity check failed"))
            }
            if track.fileSize == 0 {
                return (true, String(localized: "Empty 0-byte audio file"))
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
            let chunk = try handle.readChunk(upToCount: chunkSize)
            guard !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Writes the edits that exist only in the library into a copy of the song, for example one made for a portable
    /// player. The original file is never touched. `cover` is one that only the library has.
    public static func writeUserEdits(of track: Track, intoCopyAt url: URL, cover: Data? = nil) throws {
        var (updated, artworks) = try readTrack(at: url)
        if let cover { artworks = pictures(artworks, withFrontCover: cover) }
        let onDisk = updated
        updated.copyUserEdits(from: track)
        if track.hasLyricsFlag == true, track.lyricsPlain == nil, track.lyricsSyncedLRC == nil {
            // The row was loaded without its lyrics, which does not mean that there are none.
            updated.lyricsPlain = onDisk.lyricsPlain
            updated.lyricsSyncedLRC = onDisk.lyricsSyncedLRC
        }
        updated = SafeTagWriter.reconcilingReleaseDateWithEditedYear(updated, previous: onDisk)
        let original = try SongFileBytes.whole(url)
        let edited = try serializeUpdatedFile(
            originalData: original, fileExtension: url.pathExtension, track: updated, artworks: artworks
        )
        try edited.write(to: url, options: .atomic)
    }

    /// The pictures of a file with another front cover, for a copy of a song whose cover was chosen in the library only.
    public static func pictures(_ pictures: [EmbeddedArtwork], withFrontCover data: Data) -> [EmbeddedArtwork] {
        let info = ImageInspectHelper.dimensionsAndMime(for: data)
        let cover = EmbeddedArtwork(kind: .frontCover, mimeType: info.mime, width: info.width, height: info.height, data: data)
        var result = pictures
        if let place = result.firstIndex(where: { $0.kind == .frontCover }) {
            result[place] = cover
        } else {
            // Some players only look at the first picture.
            result.insert(cover, at: 0)
        }
        return result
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
            // Without an MP4 around the sound there is no place for tags. The edit is kept in the library.
            if try RawAACReader.read(data: originalData, url: URL(fileURLWithPath: track.filePath), sourceID: nil) != nil {
                throw SonoKeepError.unsupportedFormat(String(localized: "Tag writing is not supported for \(format.displayName)"))
            }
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
            throw SonoKeepError.unsupportedFormat(String(localized: "Tag writing is not supported for \(format.displayName)"))
        }
    }
}

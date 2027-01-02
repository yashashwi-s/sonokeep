import Foundation
import SonoKeepCore

public enum ID3Version: UInt8, Sendable {
    case v23 = 3
    case v24 = 4
}

public enum ID3TagCodec {

    // MARK: - ID3v1 Genre Table (0...191)

    public static let id3v1Genres: [String] = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop",
        "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap",
        "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks",
        "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
        "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock",
        "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream",
        "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk", "Jungle",
        "Native US", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi",
        "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock",
        "Folk", "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival",
        "Celtic", "Bluegrass", "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock", "Symphonic Rock", "Slow Rock",
        "Big Band", "Chorus", "Easy Listening", "Acoustic", "Humour", "Speech", "Chanson", "Opera",
        "Chamber Music", "Sonata", "Symphony", "Booty Bass", "Primus", "Porn Groove", "Satire", "Slow Jam",
        "Club", "Tango", "Samba", "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle",
        "Duet", "Punk Rock", "Drum Solo", "A Cappella", "Euro-House", "Dance Hall", "Goa", "Drum & Bass",
        "Club-House", "Hardcore Techno", "Terror", "Indie", "BritPop", "Negerpunk", "Polsk Punk", "Beat",
        "Christian Gangsta Rap", "Heavy Metal", "Black Metal", "Crossover", "Contemporary Christian", "Christian Rock", "Merengue", "Salsa",
        "Thrash Metal", "Anime", "Jpop", "Synthpop", "Abstract", "Art Rock", "Baroque", "Bhangra",
        "Big Beat", "Breakbeat", "Chillout", "Downtempo", "Dub", "EBM", "Eclectic", "Electro",
        "Electroclash", "Emo", "Experimental", "Garage", "Global", "IDM", "Illbient", "Industro-Goth",
        "Jam Band", "Krautrock", "Leftfield", "Lounge", "Math Rock", "New Romantic", "Nu-Breakz", "Post-Punk",
        "Post-Rock", "Psytrance", "Shoegaze", "Space Rock", "Trop Rock", "World Music", "Neoclassical", "Audiobook",
        "Audio Theatre", "Neue Deutsche Welle", "Podcast", "Indie-Rock", "G-Funk", "Dubstep", "Garage Rock", "Psybient"
    ]

    // MARK: - Public MP3 Read / Write Entry Points

    public static func readMP3(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .mp3,
            codecName: "MP3",
            sampleRate: 44100,
            bitDepth: 16,
            channels: 2,
            isLossless: false,
            isHiRes: false
        )
        var apeArtworks: [EmbeddedArtwork] = []
        var id3Artworks: [EmbeddedArtwork] = []
        var audioStart = 0
        var audioEnd = data.count

        // 1. Check trailing ID3v1 (last 128 bytes)
        if data.count >= 128 {
            let tailStart = data.count - 128
            if APEv2Codec.endsWithID3v1(data, at: data.count) {
                parseID3v1(data: Data(data[tailStart..<data.count]), into: &track)
                track.tagTypes.append(.id3v1)
                audioEnd = tailStart
            }
        }

        // 2. Check trailing APEv2 (either before ID3v1 or at EOF)
        if let apeSpan = APEv2Codec.findTagRange(in: data, searchEnd: audioEnd) {
            if let apeData = try? APEv2Codec.readTagBytes(in: data, range: apeSpan) {
                APEv2Codec.applyTagItems(apeData.items, artworks: &apeArtworks, to: &track)
                track.tagTypes.append(.apev2)
            }
            audioEnd = apeSpan.lowerBound
        }

        // 3. Loop over stacked leading ID3v2 headers (outermost header takes precedence over inner/APEv2/ID3v1)
        var leadingTagSpans: [(range: Range<Int>, majorVersion: UInt8)] = []
        while audioStart + 10 <= audioEnd,
              data[audioStart] == 0x49,
              data[audioStart + 1] == 0x44,
              data[audioStart + 2] == 0x33 { // "ID3"
            let majorVersion = data[audioStart + 3]
            let flags = data[audioStart + 5]
            let syncSize = ((UInt32(data[audioStart + 6]) & 0x7F) << 21)
                | ((UInt32(data[audioStart + 7]) & 0x7F) << 14)
                | ((UInt32(data[audioStart + 8]) & 0x7F) << 7)
                | (UInt32(data[audioStart + 9]) & 0x7F)
            let hasFooter = (flags & 0x10) != 0
            let totalTagSize = 10 + Int(syncSize) + (hasFooter ? 10 : 0)
            let tagEnd = audioStart + totalTagSize
            if tagEnd <= data.count {
                leadingTagSpans.append((audioStart..<tagEnd, majorVersion))
                audioStart = tagEnd
            } else {
                track.isCorrupt = true
                track.corruptionReason = "ID3v2 tag declares \(totalTagSize) bytes but file is only \(data.count) bytes"
                break
            }
        }

        for span in leadingTagSpans.reversed() {
            // Without a copy where possible: with a cover of some megabytes every one takes milliseconds.
            let tagData = span.range.lowerBound == 0 ? data[span.range] : Data(data[span.range])
            var spanArtworks: [EmbeddedArtwork] = []
            try parseID3v2(data: tagData, into: &track, artworks: &spanArtworks)
            if !spanArtworks.isEmpty {
                id3Artworks = spanArtworks
            }
            let tagType: TagContainerType = span.majorVersion == 4 ? .id3v24 : .id3v23
            if !track.tagTypes.contains(tagType) {
                track.tagTypes.append(tagType)
            }
        }

        // Prefer ID3v2 artworks when present so dual-tagged (ID3v2 + APEv2) MP3s never double artwork.
        let artworks = !id3Artworks.isEmpty ? id3Artworks : apeArtworks

        // 4. Inspect MPEG audio frames for sampleRate, bitrate, channels, duration, corruption
        if audioStart < audioEnd {
            let mpegInfo = inspectMPEGStream(data: data, audioStart: audioStart, audioEnd: audioEnd)
            if mpegInfo.foundValidFrame {
                track.sampleRate = mpegInfo.sampleRate
                track.channels = mpegInfo.channels
                track.bitrateKbps = mpegInfo.bitrateKbps
                track.durationSeconds = mpegInfo.durationSeconds
                track.codecName = mpegInfo.codecName
                if mpegInfo.isTruncated && !track.isCorrupt {
                    track.isCorrupt = true
                    track.corruptionReason = mpegInfo.truncationReason
                }
            } else if !track.isCorrupt {
                track.isCorrupt = true
                track.corruptionReason = "No valid MPEG audio frame sync found"
            }
        } else if !track.isCorrupt {
            track.isCorrupt = true
            track.corruptionReason = "MP3 contains no audio frame data"
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    /// Locates exact leading (stacked ID3v2) and trailing (APEv2 + ID3v1) tag boundaries in an MP3 buffer.
    internal static func locateMP3TagRegions(in data: Data) -> (leadingEnd: Int, trailingStart: Int) {
        var leadingEnd = 0
        while leadingEnd + 10 <= data.count,
              data[leadingEnd] == 0x49,
              data[leadingEnd + 1] == 0x44,
              data[leadingEnd + 2] == 0x33 {
            let flags = data[leadingEnd + 5]
            let syncSize = ((UInt32(data[leadingEnd + 6]) & 0x7F) << 21)
                | ((UInt32(data[leadingEnd + 7]) & 0x7F) << 14)
                | ((UInt32(data[leadingEnd + 8]) & 0x7F) << 7)
                | (UInt32(data[leadingEnd + 9]) & 0x7F)
            let hasFooter = (flags & 0x10) != 0
            let next = leadingEnd + 10 + Int(syncSize) + (hasFooter ? 10 : 0)
            guard next <= data.count else { break }
            leadingEnd = next
        }

        var trailingStart = data.count
        if trailingStart >= leadingEnd + 128 {
            let v1Start = trailingStart - 128
            if APEv2Codec.endsWithID3v1(data, at: trailingStart) {
                trailingStart = v1Start
            }
        }
        if let apeSpan = APEv2Codec.findTagRange(in: data, searchEnd: trailingStart),
           apeSpan.lowerBound >= leadingEnd {
            trailingStart = apeSpan.lowerBound
        }

        return (leadingEnd, trailingStart)
    }

    public static func writeMP3(
        originalData: Data,
        track: Track,
        artworks: [EmbeddedArtwork],
        version: ID3Version? = nil
    ) throws -> Data {
        // Determine target ID3v2 version: honor explicit override, else preserve existing tag version (default v2.4).
        let detectedExistingVersion: ID3Version?
        if originalData.count >= 10,
           originalData[0] == 0x49,
           originalData[1] == 0x44,
           originalData[2] == 0x33 {
            detectedExistingVersion = (originalData[3] == 3) ? .v23 : .v24
        } else {
            detectedExistingVersion = nil
        }
        let targetVersion = version ?? detectedExistingVersion ?? .v24

        // Locate start of MPEG audio stream (skipping any existing ID3v2 headers, including stacked ones).
        var audioStart = 0
        var existingTags: [Data] = []
        while audioStart + 10 <= originalData.count,
              originalData[audioStart] == 0x49,
              originalData[audioStart + 1] == 0x44,
              originalData[audioStart + 2] == 0x33 {
            let flags = originalData[audioStart + 5]
            let syncSize = ((UInt32(originalData[audioStart + 6]) & 0x7F) << 21)
                | ((UInt32(originalData[audioStart + 7]) & 0x7F) << 14)
                | ((UInt32(originalData[audioStart + 8]) & 0x7F) << 7)
                | (UInt32(originalData[audioStart + 9]) & 0x7F)
            let hasFooter = (flags & 0x10) != 0
            let next = audioStart + 10 + Int(syncSize) + (hasFooter ? 10 : 0)
            guard next <= originalData.count else { break }
            existingTags.append(Data(originalData[audioStart..<next]))
            audioStart = next
        }
        guard !holdsMusic(originalData, before: audioStart) else {
            throw SonoKeepError.corruptFile("The size of the ID3 tag is damaged; aborting write to prevent audio loss")
        }

        // What the file says now, across all of its tags. Fields that already have the new value stay as they are.
        let previous = try? readMP3(data: originalData, url: URL(fileURLWithPath: track.filePath))

        // Trailing APEv2 and ID3v1 tags follow the edit too, so a cleared or edited field can never come back
        // from them on the next read.
        var audioEnd = originalData.count
        var trailingID3v1 = Data()
        if audioEnd >= audioStart + 128 {
            let v1Start = audioEnd - 128
            if APEv2Codec.endsWithID3v1(originalData, at: audioEnd) {
                audioEnd = v1Start
                trailingID3v1 = updatedID3v1(
                    existing: Data(originalData[v1Start...]),
                    previous: previous?.track,
                    track: track
                )
            }
        }
        var trailingAPE = Data()
        if let apeSpan = APEv2Codec.findTagRange(in: originalData, searchEnd: audioEnd),
           apeSpan.lowerBound >= audioStart {
            audioEnd = apeSpan.lowerBound
            trailingAPE = APEv2Codec.updateTag(
                in: originalData,
                range: apeSpan,
                previous: previous,
                track: track,
                artworks: artworks,
                addsMissing: false
            )
        }

        let id3v2Bytes = updateID3v2(
            existingTags: existingTags,
            previous: previous,
            track: track,
            artworks: artworks,
            version: targetVersion,
            paddingBytes: 512
        )
        var out = Data(capacity: id3v2Bytes.count + max(0, audioEnd - audioStart) + trailingAPE.count + trailingID3v1.count)
        out.append(id3v2Bytes)
        if audioStart < audioEnd {
            out.append(originalData[audioStart..<audioEnd])
        }
        out.append(trailingAPE)
        out.append(trailingID3v1)
        return out
    }

    /// Keeps a trailing ID3v1 tag as it is unless the edit changed one of its fields.
    internal static func updatedID3v1(existing: Data, previous: Track?, track: Track) -> Data {
        let before = previous ?? {
            var parsed = Track(filePath: "")
            parseID3v1(data: existing, into: &parsed)
            return parsed
        }()
        let rebuilt = buildID3v1(from: track)
        return buildID3v1(from: before) == rebuilt ? existing : rebuilt
    }

    /// The version to write when an ID3v2 tag keeps its own version.
    internal static func storedVersion(of tag: Data) -> ID3Version {
        tag.count > 3 && tag[tag.startIndex + 3] == 3 ? .v23 : .v24
    }

    // MARK: - ID3v1 Reader

    public static func parseID3v1(data: Data, into track: inout Track) {
        guard data.count >= 128 else { return }
        guard data[0] == 0x54 && data[1] == 0x41 && data[2] == 0x47 else { return }

        let isV11 = data[125] == 0 && data[126] != 0
        func bytes(_ start: Int, _ len: Int) -> Data {
            Data(data[start..<(start + len)].prefix { $0 != 0 })
        }
        func wholeField(_ start: Int, _ len: Int) -> Data {
            let stored = bytes(start, len)
            return stored.count == len ? LegacyTagText.withoutCutCharacter(stored) : stored
        }
        let legacyText = LegacyTagText(
            fields: [wholeField(3, 30), wholeField(33, 30), wholeField(63, 30), wholeField(97, isV11 ? 28 : 30)]
        )
        func readTrimmed(_ start: Int, _ len: Int) -> String {
            let stored = bytes(start, len)
            let str = stored.count == len ? legacyText.cutText(stored) : legacyText.text(stored)
            return str.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let title = readTrimmed(3, 30)
        let artist = readTrimmed(33, 30)
        let album = readTrimmed(63, 30)
        let yearStr = readTrimmed(93, 4)
        let comment = isV11 ? readTrimmed(97, 28) : readTrimmed(97, 30)
        let trackNum = isV11 ? Int(data[126]) : nil
        let genreIdx = Int(data[127])

        if !title.isEmpty { track.title = title }
        if !artist.isEmpty { track.artists = [artist] }
        if !album.isEmpty { track.album = album }
        if let y = TagParseHelpers.parseYear(from: yearStr) { track.year = y }
        if !comment.isEmpty { track.comment = comment }
        if let t = trackNum, t > 0 { track.trackNumber = t }
        if genreIdx < id3v1Genres.count {
            track.genres = [id3v1Genres[genreIdx]]
        }
    }

    /// Builds a 128-byte ID3v1.1 trailing tag block for legacy compatibility.
    public static func buildID3v1(from track: Track) -> Data {
        func fixedField(_ s: String, length: Int) -> Data {
            var bytes = Data((s.data(using: .isoLatin1) ?? Data(s.utf8)).prefix(length))
            if bytes.count < length {
                bytes.append(Data(repeating: 0x00, count: length - bytes.count))
            }
            return bytes
        }

        var d = Data(capacity: 128)
        d.append(Data("TAG".utf8))
        d.append(fixedField(track.title, length: 30))
        d.append(fixedField(track.artistDisplay, length: 30))
        d.append(fixedField(track.album, length: 30))
        d.append(fixedField(track.year.map { "\($0)" } ?? "", length: 4))
        if let tn = track.trackNumber, (1...255).contains(tn) {
            d.append(fixedField(track.comment ?? "", length: 28))
            d.append(0x00)
            d.append(UInt8(tn))
        } else {
            d.append(fixedField(track.comment ?? "", length: 30))
        }
        let genreCode: UInt8
        if let firstGenre = track.genres.first,
           let idx = id3v1Genres.firstIndex(where: { $0.caseInsensitiveCompare(firstGenre) == .orderedSame }) {
            genreCode = UInt8(idx)
        } else {
            genreCode = 255
        }
        d.append(genreCode)
        return d
    }

    // MARK: - ID3v2 Parser (Reusable for MP3, WAV, AIFF, DSF, DFF)

    public static func parseID3v2(
        data: Data,
        into track: inout Track,
        artworks: inout [EmbeddedArtwork]
    ) throws {
        guard data.count >= 10 else {
            throw SonoKeepError.tagParseFailure("ID3v2 data too short")
        }
        guard data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33 else {
            throw SonoKeepError.tagParseFailure("Missing ID3 header signature")
        }

        let majorVersion = data[3]
        let flags = data[5]
        let tagUnsync = (flags & 0x80) != 0
        let hasExtHeader = (flags & 0x40) != 0

        let declaredBodySize = Int(
            ((UInt32(data[6]) & 0x7F) << 21)
            | ((UInt32(data[7]) & 0x7F) << 14)
            | ((UInt32(data[8]) & 0x7F) << 7)
            | (UInt32(data[9]) & 0x7F)
        )
        let bodyEnd = min(data.count, 10 + declaredBodySize)
        var body = Data(data[10..<bodyEnd])

        // Up to ID3v2.3, tag-level unsync applies to the whole body before frame header parsing.
        if tagUnsync && majorVersion <= 3 {
            body = removeUnsynchronization(body)
        }

        var offset = 0
        // Skip extended header if present
        if hasExtHeader && offset + 4 <= body.count {
            if majorVersion == 4 {
                let extSize = Int(readSyncsafe32(body, at: offset))
                offset += max(6, extSize)
            } else if majorVersion == 3 {
                let extSize = Int(readUInt32BE(body, at: offset))
                offset += 4 + extSize
            }
        }

        // Clear v1 fields if we're parsing v2 so v2 cleanly overrides v1
        var v2Artists: [String] = []
        var v2AlbumArtists: [String] = []
        var v2Genres: [String] = []
        var v2Composers: [String] = []
        var v2Conductors: [String] = []
        var v2Performers: [String] = []
        var v2Moods: [String] = []
        var v2Styles: [String] = []
        var sawTitle = false
        var sawAlbum = false
        var sawComment = false
        var sawDate = false
        var groupingFromTIT1: String? = nil
        var explicitWork: String? = nil
        var dayAndMonth: String? = nil // TDAT ("DDMM"), stored apart from TYER before ID3v2.4

        let isV22 = (majorVersion == 2)
        let headerSize = isV22 ? 6 : 10
        var legacyText: LegacyTagText? = nil

        while offset + headerSize <= body.count {
            // Padding starts with 0x00
            if body[offset] == 0x00 { break }

            let frameID: String
            var frameSize: Int
            var frameFlags: UInt16 = 0

            if isV22 {
                let rawID = String(decoding: body[offset..<(offset + 3)], as: UTF8.self)
                frameID = mapV22FrameID(rawID)
                frameSize = Int((UInt32(body[offset + 3]) << 16) | (UInt32(body[offset + 4]) << 8) | UInt32(body[offset + 5]))
                offset += 6
            } else {
                frameID = String(decoding: body[offset..<(offset + 4)], as: UTF8.self)
                // Validate frame ID ASCII A-Z / 0-9
                guard frameID.unicodeScalars.allSatisfy({
                    ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x30 && $0.value <= 0x39)
                }) else {
                    break
                }
                if majorVersion == 4 {
                    frameSize = resolveID3v24FrameSize(in: body, headerOffset: offset)
                } else {
                    frameSize = resolveID3v23FrameSize(in: body, headerOffset: offset)
                }
                frameFlags = (UInt16(body[offset + 8]) << 8) | UInt16(body[offset + 9])
                offset += 10
            }

            guard frameSize >= 0 else { break }
            if frameSize == 0 { continue }
            let (frameEnd, frameOverflow) = offset.addingReportingOverflow(frameSize)
            guard !frameOverflow && frameEnd <= body.count else { break }
            var payload = Data(body[offset..<frameEnd])
            offset = frameEnd

            // Handle frame-level flags (compression/encryption/grouping/unsync/data-length-indicator)
            if majorVersion == 4 {
                let hasGroupID = (frameFlags & 0x0040) != 0
                let frameCompressed = (frameFlags & 0x0008) != 0
                let frameEncrypted = (frameFlags & 0x0004) != 0
                let frameUnsync = (frameFlags & 0x0002) != 0
                let hasDataLengthIndicator = (frameFlags & 0x0001) != 0
                if frameCompressed || frameEncrypted { continue }
                if tagUnsync || frameUnsync {
                    payload = removeUnsynchronization(payload)
                }
                if hasGroupID && payload.count >= 1 {
                    payload = Data(payload.dropFirst(1))
                }
                if hasDataLengthIndicator && payload.count >= 4 {
                    payload = Data(payload.dropFirst(4))
                }
            } else if majorVersion == 3 {
                let frameCompressed = (frameFlags & 0x0080) != 0
                let frameEncrypted = (frameFlags & 0x0040) != 0
                let hasGroupID = (frameFlags & 0x0020) != 0
                if frameCompressed || frameEncrypted { continue }
                if hasGroupID && payload.count >= 1 {
                    payload = Data(payload.dropFirst(1))
                }
            }

            if holdsAccents(id: frameID, payload: payload) {
                let reader = legacyText ?? self.legacyText(in: storedFrames(in: data)?.frames ?? [])
                legacyText = reader
                payload = unicodePayload(payload, id: frameID, reader: reader, encoding: 3) ?? payload
            }

            // Dispatch frame
            switch frameID {
            case "TIT2":
                let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: false)
                if let first = vals.first, !first.isEmpty {
                    track.title = first
                    sawTitle = true
                }
            case "TPE1":
                let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: true)
                TagParseHelpers.appendUnique(vals, to: &v2Artists)
            case "TALB":
                let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: false)
                if let first = vals.first, !first.isEmpty {
                    track.album = first
                    sawAlbum = true
                }
            case "TPE2":
                let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: true)
                TagParseHelpers.appendUnique(vals, to: &v2AlbumArtists)
            case "TCON":
                let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: true)
                for raw in vals {
                    for g in parseID3GenreValue(raw) {
                        TagParseHelpers.appendUnique(g, to: &v2Genres)
                    }
                }
            case "TCOM":
                let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: true)
                TagParseHelpers.appendUnique(vals, to: &v2Composers)
            case "TPE3":
                let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: true)
                TagParseHelpers.appendUnique(vals, to: &v2Conductors)
            case "TRCK":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first {
                    let (n, total) = TagParseHelpers.parseTrackPair(raw)
                    if let n { track.trackNumber = n }
                    if let total { track.trackTotal = total }
                }
            case "TPOS":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first {
                    let (n, total) = TagParseHelpers.parseDiscOrMovementPair(raw)
                    if let n { track.discNumber = n }
                    if let total { track.discTotal = total }
                }
            case "TDRC", "TYER":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    // A date from the APEv2 tag of the same file stays only when it is the same one, just more exact.
                    if frameID == "TDRC" || (!sawDate && track.releaseDate?.hasPrefix(raw) != true) {
                        track.releaseDate = raw
                    }
                    sawDate = true
                    if let y = TagParseHelpers.parseYear(from: raw) {
                        track.year = y
                    }
                }
            case "TDAT":
                dayAndMonth = decodeTextFrame(payload, majorVersion: majorVersion).first
            case "TDOR", "TORY":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first,
                   let y = TagParseHelpers.parseYear(from: raw) {
                    track.originalYear = y
                }
            case "TIT1":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    if track.grouping == nil {
                        track.grouping = raw
                        groupingFromTIT1 = raw
                    }
                    if track.work == nil { track.work = raw }
                }
            case "GRP1":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.grouping = raw
                    groupingFromTIT1 = nil
                }
            case "MVNM":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.movement = raw
                }
            case "MVIN":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first {
                    let (n, total) = TagParseHelpers.parseDiscOrMovementPair(raw)
                    if let n { track.movementNumber = n }
                    if let total { track.movementTotal = total }
                }
            case "TCOP":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.copyright = raw
                }
            case "TSRC":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.isrc = raw
                }
            case "TPUB":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.recordLabel = raw
                }
            case "TBPM":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first,
                   let bpm = TagParseHelpers.believableBPM(raw) {
                    track.bpm = bpm
                }
            case "TKEY":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.musicalKey = raw
                }
            case "TCMP":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first {
                    track.isCompilation = TagParseHelpers.parseBoolFlag(raw)
                }
            case "TSOT":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.sortTitle = raw
                }
            case "TSOP":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.sortArtist = raw
                }
            case "TSOA":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.sortAlbum = raw
                }
            case "TSO2":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.sortAlbumArtist = raw
                }
            case "TSOC":
                if let raw = decodeTextFrame(payload, majorVersion: majorVersion).first, !raw.isEmpty {
                    track.sortComposer = raw
                }
            case "TMOO":
                let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: true)
                TagParseHelpers.appendUnique(vals, to: &v2Moods)
            case "TIPL", "TMCL", "IPLS":
                guard let encoding = payload.first else { continue }
                var pairs = decodeNullSeparatedStrings(Data(payload.dropFirst()), encoding: encoding)
                if pairs.count == 1 {
                    // Older versions of this app joined v2.3 pairs into one "role; name; role; name" string.
                    pairs = TagParseHelpers.splitMultiValues(pairs[0])
                }
                var idx = 0
                while idx + 1 < pairs.count {
                    let role = pairs[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = pairs[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    idx += 2
                    guard !name.isEmpty else { continue }
                    let lowerRole = role.lowercased()
                    if lowerRole == "conductor" {
                        TagParseHelpers.appendUnique(name, to: &v2Conductors)
                    } else if lowerRole == "orchestra" || lowerRole == "ensemble" {
                        track.orchestra = name
                    } else {
                        let entry = role.isEmpty ? name : "\(name) (\(role))"
                        TagParseHelpers.appendUnique(entry, to: &v2Performers)
                    }
                }
            case "TXXX":
                if let (desc, values) = decodeTXXXFrame(payload, majorVersion: majorVersion) {
                    if desc.uppercased() == "WORK" { explicitWork = values.first }
                    applyTXXX(description: desc, values: values, to: &track, moods: &v2Moods, styles: &v2Styles, performers: &v2Performers)
                }
            case "COMM":
                if let (desc, text) = decodeCOMMOrUSLT(payload) {
                    let lowerDesc = desc.lowercased()
                    if lowerDesc == "itunpgap" {
                        track.isGapless = TagParseHelpers.parseBoolFlag(text)
                    } else if !lowerDesc.hasPrefix("itun") && !text.isEmpty {
                        if !sawComment || desc.isEmpty {
                            track.comment = text
                            sawComment = true
                        }
                    }
                }
            case "USLT":
                if let (_, text) = decodeCOMMOrUSLT(payload), !text.isEmpty {
                    track.lyricsPlain = text
                }
            case "SYLT":
                if let lrc = decodeSYLTFrame(payload), !lrc.isEmpty {
                    track.lyricsSyncedLRC = lrc
                }
            case "POPM":
                if let (rating, count) = decodePOPMFrame(payload) {
                    if rating > 0 {
                        track.rating = TagParseHelpers.popmToRating(rating)
                    }
                    if let count = TagParseHelpers.believableCount(count), count > track.playCount {
                        track.playCount = count
                    }
                }
            case "PCNT":
                if let count = TagParseHelpers.believableCount(decodeBigEndianVariableInt(payload)),
                   count > track.playCount {
                    track.playCount = count
                }
            case "APIC":
                if let art = decodeAPICFrame(payload, isV22: isV22) {
                    artworks.append(art)
                }
            default:
                break
            }
        }

        _ = sawTitle
        _ = sawAlbum
        // The writer stores Work in TIT1 and TXXX:WORK, so that TIT1 is not a grouping.
        if let groupingFromTIT1, groupingFromTIT1 == explicitWork, track.grouping == groupingFromTIT1 {
            track.grouping = nil
        }
        if let releaseDate = track.releaseDate, releaseDate.count == 4, TagParseHelpers.parseYear(from: releaseDate) != nil,
           let dayAndMonth, dayAndMonth.count == 4,
           let day = Int(dayAndMonth.prefix(2)), let month = Int(dayAndMonth.suffix(2)),
           (1...31).contains(day), (1...12).contains(month) {
            track.releaseDate = releaseDate + String(format: "-%02d-%02d", month, day)
        }
        if !v2Artists.isEmpty { track.artists = v2Artists }
        if !v2AlbumArtists.isEmpty { track.albumArtists = v2AlbumArtists }
        if !v2Genres.isEmpty { track.genres = v2Genres }
        if !v2Composers.isEmpty { track.composers = v2Composers }
        if !v2Conductors.isEmpty { track.conductors = v2Conductors }
        if !v2Performers.isEmpty { track.performers = v2Performers }
        if !v2Moods.isEmpty { track.moods = v2Moods }
        if !v2Styles.isEmpty { track.styles = v2Styles }
    }

    // MARK: - Updating an Existing Tag

    /// A frame as stored in a file, with v2.2 identifiers mapped to their four-letter names.
    private struct StoredFrame {
        let id: String
        let flags: UInt16
        let payload: Data
        /// Compressed or encrypted: the content cannot be read, so it only fits a tag of the same version.
        let isOpaque: Bool
    }

    private static func storedFrames(in data: Data) -> (majorVersion: UInt8, frames: [StoredFrame])? {
        guard data.count >= 10,
              data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 else {
            return nil
        }

        let majorVersion = data[3]
        let flags = data[5]
        let tagUnsync = (flags & 0x80) != 0
        let hasExtHeader = (flags & 0x40) != 0

        let declaredBodySize = Int(
            ((UInt32(data[6]) & 0x7F) << 21)
            | ((UInt32(data[7]) & 0x7F) << 14)
            | ((UInt32(data[8]) & 0x7F) << 7)
            | (UInt32(data[9]) & 0x7F)
        )
        let bodyEnd = min(data.count, 10 + declaredBodySize)
        var body = Data(data[10..<bodyEnd])

        if tagUnsync && majorVersion <= 3 {
            body = removeUnsynchronization(body)
        }

        var offset = 0
        if hasExtHeader && offset + 4 <= body.count {
            if majorVersion == 4 {
                let extSize = Int(readSyncsafe32(body, at: offset))
                offset += max(6, extSize)
            } else if majorVersion == 3 {
                let extSize = Int(readUInt32BE(body, at: offset))
                offset += 4 + extSize
            }
        }

        let isV22 = (majorVersion == 2)
        let headerSize = isV22 ? 6 : 10
        var stored: [StoredFrame] = []

        while offset + headerSize <= body.count {
            if body[offset] == 0x00 { break }

            let frameID: String
            let frameSize: Int
            var frameFlags: UInt16 = 0

            if isV22 {
                let rawID = String(decoding: body[offset..<(offset + 3)], as: UTF8.self)
                frameID = mapV22FrameID(rawID)
                frameSize = Int((UInt32(body[offset + 3]) << 16) | (UInt32(body[offset + 4]) << 8) | UInt32(body[offset + 5]))
                offset += 6
            } else {
                frameID = String(decoding: body[offset..<(offset + 4)], as: UTF8.self)
                guard frameID.unicodeScalars.allSatisfy({
                    ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x30 && $0.value <= 0x39)
                }) else {
                    break
                }
                if majorVersion == 4 {
                    frameSize = resolveID3v24FrameSize(in: body, headerOffset: offset)
                } else {
                    frameSize = resolveID3v23FrameSize(in: body, headerOffset: offset)
                }
                frameFlags = (UInt16(body[offset + 8]) << 8) | UInt16(body[offset + 9])
                offset += 10
            }

            guard frameSize >= 0 else { break }
            if frameSize == 0 { continue }
            let (frameEnd, frameOverflow) = offset.addingReportingOverflow(frameSize)
            guard !frameOverflow && frameEnd <= body.count else { break }
            var payload = Data(body[offset..<frameEnd])
            offset = frameEnd

            guard frameID.utf8.count == 4 else { continue }

            var outFlags: UInt16 = 0
            var isOpaque = false
            if majorVersion == 4 {
                let hasGroupID = (frameFlags & 0x0040) != 0
                let frameUnsync = (frameFlags & 0x0002) != 0
                let hasDataLengthIndicator = (frameFlags & 0x0001) != 0
                isOpaque = (frameFlags & 0x000C) != 0
                if isOpaque {
                    outFlags = frameFlags & 0x004F // grouping, compression, encryption, unsync and length flags as-is
                    // The bytes stay unsynchronised. The new tag does not say so for all frames, so this one has to.
                    if tagUnsync { outFlags |= 0x0002 }
                } else {
                    if tagUnsync || frameUnsync {
                        payload = removeUnsynchronization(payload)
                    }
                    if hasGroupID && payload.count >= 1 {
                        payload = Data(payload.dropFirst(1))
                    }
                    if hasDataLengthIndicator && payload.count >= 4 {
                        payload = Data(payload.dropFirst(4))
                    }
                }
            } else if majorVersion == 3 {
                let hasGroupID = (frameFlags & 0x0020) != 0
                isOpaque = (frameFlags & 0x00C0) != 0
                if isOpaque {
                    outFlags = frameFlags & 0x00E0
                } else if hasGroupID && payload.count >= 1 {
                    payload = Data(payload.dropFirst(1))
                }
            }
            stored.append(StoredFrame(id: frameID, flags: outFlags, payload: payload, isOpaque: isOpaque))
        }

        return (majorVersion, stored)
    }

    /// A text frame that says it is Latin-1 and has more than plain letters.
    private static func holdsAccents(id: String, payload: Data) -> Bool {
        guard payload.first == 0 else { return false }
        switch id {
        case "COMM", "USLT", "IPLS", "GRP1", "MVNM": return LegacyTagText.holdsHighBytes(payload)
        default: return id.hasPrefix("T") && LegacyTagText.holdsHighBytes(payload)
        }
    }

    private static func textStart(id: String) -> Int {
        id == "COMM" || id == "USLT" ? 4 : 1 // Comments and lyrics have a language of three letters.
    }

    private static func legacyText(in frames: [StoredFrame]) -> LegacyTagText {
        LegacyTagText(fields: frames.flatMap { frame -> [Data] in
            guard !frame.isOpaque, holdsAccents(id: frame.id, payload: frame.payload) else { return [] }
            return frame.payload.dropFirst(textStart(id: frame.id)).split(separator: 0).map { Data($0) }
        })
    }

    /// The same frame in UTF-8 (3) or UTF-16 (1), or nil when its text really is Latin-1.
    private static func unicodePayload(_ payload: Data, id: String, reader: LegacyTagText, encoding: UInt8) -> Data? {
        let start = textStart(id: id)
        guard payload.count > start else { return nil }
        var isLatin = true
        let parts = payload.dropFirst(start).split(separator: 0, omittingEmptySubsequences: false).map { part -> String in
            let text = reader.text(Data(part))
            if isLatin, text != String(data: Data(part), encoding: .isoLatin1) { isLatin = false }
            return text
        }
        guard !isLatin else { return nil }
        var unicode = Data([encoding]) + payload.dropFirst().prefix(start - 1)
        for (index, part) in parts.enumerated() {
            if index > 0 { unicode.append(contentsOf: encoding == 1 ? [0, 0] : [0]) }
            unicode.append(encoding == 1 ? encodeUTF16WithBOM(part) : Data(part.utf8))
        }
        return unicode
    }

    /// The frames of a tag that is about to be written again. Text in an encoding ID3 has no name for becomes Unicode,
    /// so that it still reads right when only a part of it is left.
    private static func framesToKeep(in data: Data) -> (majorVersion: UInt8, frames: [StoredFrame])? {
        guard let stored = storedFrames(in: data) else { return nil }
        let reader = legacyText(in: stored.frames)
        return (stored.majorVersion, stored.frames.map { frame in
            guard !frame.isOpaque, holdsAccents(id: frame.id, payload: frame.payload),
                  let payload = unicodePayload(frame.payload, id: frame.id, reader: reader, encoding: stored.majorVersion == 4 ? 3 : 1)
            else { return frame }
            return StoredFrame(id: frame.id, flags: frame.flags, payload: payload, isOpaque: false)
        })
    }

    /// Names the Track field a frame belongs to, or nil for frames the app does not model.
    /// Frames that share a field share a name.
    private static func fieldGroup(id: String, payload: Data, majorVersion: UInt8) -> String? {
        switch id {
        case "TIT2", "TPE1", "TALB", "TPE2", "TCON", "TCOM", "TRCK", "TPOS", "MVIN",
             "TCOP", "TSRC", "TPUB", "TBPM", "TKEY", "TCMP",
             "TSOT", "TSOP", "TSOA", "TSO2", "TSOC", "USLT", "SYLT", "APIC":
            return id
        case "TPE3", "TMCL", "TIPL", "IPLS":
            return "CREDITS"
        case "TDRC", "TYER", "TDAT", "TIME":
            return "DATE"
        case "TDOR", "TORY":
            return "ORIGINALDATE"
        case "TIT1", "GRP1":
            return "WORK"
        case "MVNM":
            return "MOVEMENT"
        case "TMOO":
            return "MOOD"
        case "POPM", "PCNT":
            return "STATS"
        case "COMM":
            guard let (description, _) = decodeCOMMOrUSLT(payload) else { return nil }
            if description.isEmpty { return "COMM" }
            return description.lowercased() == "itunpgap" ? "GAPLESS" : nil
        case "TXXX":
            guard let (description, _) = decodeTXXXFrame(payload, majorVersion: majorVersion),
                  !description.isEmpty else {
                return nil
            }
            switch description.uppercased() {
            case "WORK": return "WORK"
            case "MOVEMENT", "MOVEMENTNAME": return "MOVEMENT"
            case "ORCHESTRA", "PERFORMER": return "CREDITS"
            case "MOOD": return "MOOD"
            case "GAPLESS": return "GAPLESS"
            case "RATING", "PLAYCOUNT", "PLAY_COUNT": return "STATS"
            case "BARCODE", "UPC": return "BARCODE"
            case "CATALOGNUMBER", "CATALOG NUMBER": return "CATALOGNUMBER"
            case "MUSICBRAINZ RELEASE TRACK ID", "MUSICBRAINZ_RELEASETRACKID": return "MBRELEASETRACK"
            case "MUSICBRAINZ TRACK ID", "MUSICBRAINZ_TRACKID", "MUSICBRAINZ RECORDING ID": return "MBRECORDING"
            case "MUSICBRAINZ ALBUM ID", "MUSICBRAINZ_ALBUMID": return "MBRELEASE"
            case "MUSICBRAINZ ARTIST ID", "MUSICBRAINZ_ARTISTID": return "MBARTIST"
            case "DISCOGS_RELEASE_ID", "DISCOGS RELEASE ID": return "DISCOGS"
            case "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_TRACK_PEAK", "REPLAYGAIN_ALBUM_GAIN",
                 "REPLAYGAIN_ALBUM_PEAK", "STYLE", "SKIPCOUNT", "LOVED":
                return description.uppercased()
            default:
                return "TXXX:" + description
            }
        default:
            return nil
        }
    }

    /// The stored frame encoded for a tag of `version`, or nil when it has to be rebuilt from its values.
    private static func encodedFrame(_ frame: StoredFrame, from majorVersion: UInt8, to version: ID3Version) -> Data? {
        if majorVersion == version.rawValue {
            return encodeFrame(id: frame.id, payload: frame.payload, flags: frame.flags, version: version)
        }
        guard !frame.isOpaque, let encoding = frame.payload.first else { return nil }
        // ID3v2.3 has no UTF-8 or BOM-less UTF-16 text.
        let needsReencoding = version == .v23 && encoding >= 2

        switch frame.id {
        case "POPM", "PCNT":
            return encodeFrame(id: frame.id, payload: frame.payload, version: version)
        case "SYLT":
            return needsReencoding ? nil : encodeFrame(id: frame.id, payload: frame.payload, version: version)
        case "APIC":
            if majorVersion == 2 || needsReencoding { return nil }
            return encodeFrame(id: frame.id, payload: frame.payload, version: version)
        case "COMM", "USLT":
            guard needsReencoding else {
                return encodeFrame(id: frame.id, payload: frame.payload, version: version)
            }
            guard let (description, text) = decodeCOMMOrUSLT(frame.payload) else { return nil }
            var payload = Data([0x01])
            payload.append(frame.payload.dropFirst().prefix(3))
            payload.append(encodeUTF16WithBOM(description))
            payload.append(contentsOf: [0x00, 0x00])
            payload.append(encodeUTF16WithBOM(text))
            return encodeFrame(id: frame.id, payload: payload, version: version)
        case "TXXX":
            guard let (description, values) = decodeTXXXFrame(frame.payload, majorVersion: majorVersion),
                  !values.isEmpty else { return nil }
            return encodeFrame(
                id: frame.id,
                payload: userTextPayload(description: description, values: values, version: version),
                version: version
            )
        case "TPE1", "TPE2", "TPE3", "TCON", "TCOM", "TMOO", "TMCL", "TIPL", "IPLS",
             "TDRC", "TYER", "TDAT", "TIME", "TDOR", "TORY":
            return nil // Multi-value and date frames are laid out differently in each version.
        default:
            guard needsReencoding, frame.id.hasPrefix("T") else {
                return encodeFrame(id: frame.id, payload: frame.payload, version: version)
            }
            let values = decodeTextFrame(frame.payload, majorVersion: majorVersion)
            guard !values.isEmpty else { return nil }
            return encodeFrame(id: frame.id, payload: textPayload(values, version: version), version: version)
        }
    }

    /// Updates the ID3v2 tag(s) found in a file, leaving every frame the edit did not change as it was.
    /// `existingTags` lists stacked tags in file order; the first one wins on read. `previous` is what the whole
    /// file held before the edit, for files that also store values in another kind of tag.
    internal static func updateID3v2(
        existingTags: [Data],
        previous: (track: Track, artworks: [EmbeddedArtwork])? = nil,
        track: Track,
        artworks: [EmbeddedArtwork],
        version: ID3Version,
        paddingBytes: Int
    ) -> Data {
        guard let outerTag = existingTags.first, let stored = framesToKeep(in: outerTag) else {
            return buildID3v2(from: track, artworks: artworks, version: version, paddingBytes: paddingBytes)
        }
        let major = stored.majorVersion
        let isV22 = major == 2

        var beforeTrack = Track(filePath: "")
        var ignoredArtworks: [EmbeddedArtwork] = []
        try? parseID3v2(data: outerTag, into: &beforeTrack, artworks: &ignoredArtworks)
        // Stacked tags are merged into one, so there the values of the tags underneath count as new.
        let previous = existingTags.count == 1 ? previous : nil

        // The app shows one comment, one set of lyrics and one rating. Find the frame each comes from.
        var commentIndex: Int? = nil
        var commentIsNamed = false
        var lyricsIndex: Int? = nil
        var syncedIndex: Int? = nil
        var ratingIndex: Int? = nil
        var ratingIsSet = false
        for (index, frame) in stored.frames.enumerated() where !frame.isOpaque {
            switch frame.id {
            case "COMM":
                guard let (description, text) = decodeCOMMOrUSLT(frame.payload), !text.isEmpty,
                      !description.lowercased().hasPrefix("itun") else { break }
                if description.isEmpty {
                    commentIndex = index
                    commentIsNamed = false
                } else if commentIndex == nil {
                    commentIndex = index
                    commentIsNamed = true
                }
            case "USLT":
                if let (_, text) = decodeCOMMOrUSLT(frame.payload), !text.isEmpty { lyricsIndex = index }
            case "SYLT":
                if let lrc = decodeSYLTFrame(frame.payload), !lrc.isEmpty { syncedIndex = index }
            case "POPM":
                guard let (rating, _) = decodePOPMFrame(frame.payload) else { break }
                if rating > 0 || !ratingIsSet { ratingIndex = index }
                if rating > 0 { ratingIsSet = true }
            default:
                break
            }
        }

        var original: [TagEntry] = []
        var rewritten = Set<String>()
        var pictures: [(art: EmbeddedArtwork, bytes: Data)] = []
        for (index, frame) in stored.frames.enumerated() {
            var group = frame.isOpaque
                ? nil
                : fieldGroup(id: frame.id, payload: frame.payload, majorVersion: major)
            var isSecondary = false
            var picture: EmbeddedArtwork? = nil
            switch frame.id {
            case _ where frame.isOpaque:
                break
            case "COMM":
                if commentIsNamed && index == commentIndex {
                    group = "COMM"
                    isSecondary = true
                } else if group == "COMM" {
                    isSecondary = index != commentIndex
                }
            case "USLT":
                if decodeCOMMOrUSLT(frame.payload) == nil { group = nil }
                isSecondary = index != lyricsIndex
            case "SYLT":
                if decodeSYLTFrame(frame.payload) == nil { group = nil }
                isSecondary = index != syncedIndex
            case "POPM":
                // With the rating cleared, another player's rating would show up instead.
                isSecondary = index != ratingIndex && track.rating > 0
            case "TRCK", "TPOS":
                // Vinyl-style "A1" has no number to show, so no edit can have changed it.
                let newNumber = frame.id == "TRCK" ? track.trackNumber : track.discNumber
                if newNumber == nil, let raw = decodeTextFrame(frame.payload, majorVersion: major).first,
                   TagParseHelpers.isUnreadableNumber(raw) {
                    group = nil
                }
            case "APIC":
                picture = decodeAPICFrame(frame.payload, isV22: isV22)
                if picture == nil { group = nil }
            default:
                break
            }
            guard let bytes = encodedFrame(frame, from: major, to: version) else {
                if let group { rewritten.insert(group) }
                continue
            }
            if let picture { pictures.append((picture, bytes)) }
            original.append(TagEntry(group: group, bytes: bytes, isSecondary: isSecondary))
        }

        // Frames the app does not model in the stacked tags underneath move into the one tag that is written.
        for tag in existingTags.dropFirst() {
            guard let inner = framesToKeep(in: tag) else { continue }
            for frame in inner.frames {
                guard frame.isOpaque
                        || fieldGroup(id: frame.id, payload: frame.payload, majorVersion: inner.majorVersion) == nil,
                      let bytes = encodedFrame(frame, from: inner.majorVersion, to: version),
                      !original.contains(where: { $0.bytes == bytes }) else { continue }
                original.append(TagEntry(group: nil, bytes: bytes))
            }
        }

        func language(ofFrameAt index: Int?) -> Data? {
            guard let index, stored.frames[index].payload.count >= 4 else { return nil }
            return Data(stored.frames[index].payload.dropFirst().prefix(3))
        }
        let languages: [String: Data] = [
            "COMM": language(ofFrameAt: commentIndex),
            "USLT": language(ofFrameAt: lyricsIndex),
            "SYLT": language(ofFrameAt: syncedIndex)
        ].compactMapValues { $0 }
        let ratingOwner = ratingIndex.flatMap { index -> String? in
            let payload = stored.frames[index].payload
            guard let end = payload.firstIndex(of: 0x00) else { return nil }
            return String(data: Data(payload[payload.startIndex..<end]), encoding: .isoLatin1)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func entries(for source: Track) -> [TagEntry] {
            modeledFrames(
                from: source,
                version: version,
                popmOwner: ratingOwner ?? "SonoKeep"
            ).map { frame in
                var payload = frame.payload
                if let language = languages[frame.id], payload.count >= 4 {
                    payload.replaceSubrange(1..<4, with: language)
                }
                return TagEntry(
                    group: fieldGroup(id: frame.id, payload: frame.payload, majorVersion: version.rawValue),
                    bytes: encodeFrame(id: frame.id, payload: payload, version: version)
                )
            }
        }

        let newPictures = artworks.compactMap { art -> TagEntry? in
            if let kept = pictures.first(where: { $0.art == art }) {
                return TagEntry(group: "APIC", bytes: kept.bytes)
            }
            guard !art.data.isEmpty else { return nil }
            let payload = picturePayload(art, version: version)
            return TagEntry(group: "APIC", bytes: encodeFrame(id: "APIC", payload: payload, version: version))
        }
        let oldPictures = previous?.artworks == artworks
            ? newPictures
            : pictures.map { TagEntry(group: "APIC", bytes: $0.bytes) }

        return assembleID3v2(
            frames: TagEntryMerge.merge(
                original: original,
                before: entries(for: previous?.track ?? beforeTrack) + oldPictures,
                after: entries(for: track) + newPictures,
                rewritten: rewritten
            ),
            version: version,
            paddingBytes: paddingBytes
        )
    }

    // MARK: - ID3v2 Builder (Reusable for MP3, WAV, AIFF, DSF)

    public static func buildID3v2(
        from track: Track,
        artworks: [EmbeddedArtwork],
        version: ID3Version = .v24,
        paddingBytes: Int = 256,
        preservedRawFrames: [(id: String, flags: UInt16, payload: Data)] = [],
        popmOwner: String = "SonoKeep"
    ) -> Data {
        var frames = modeledFrames(from: track, version: version, popmOwner: popmOwner)
            .map { encodeFrame(id: $0.id, payload: $0.payload, version: version) }
        for art in artworks where !art.data.isEmpty {
            frames.append(encodeFrame(id: "APIC", payload: picturePayload(art, version: version), version: version))
        }
        // Unmodeled raw frames preserved verbatim from the original tag
        for rawFrame in preservedRawFrames {
            frames.append(encodeFrame(id: rawFrame.id, payload: rawFrame.payload, flags: rawFrame.flags, version: version))
        }
        return assembleID3v2(frames: frames, version: version, paddingBytes: paddingBytes)
    }

    private static func encodeFrame(id: String, payload: Data, flags: UInt16 = 0, version: ID3Version) -> Data {
        guard id.utf8.count == 4, !payload.isEmpty else { return Data() }
        var frame = Data(id.utf8)
        frame.append(version == .v24
            ? BinaryEncode.syncsafe32(UInt32(payload.count))
            : BinaryEncode.uint32BE(UInt32(payload.count)))
        frame.append(Data([UInt8((flags >> 8) & 0xFF), UInt8(flags & 0xFF)]))
        frame.append(payload)
        return frame
    }

    private static func assembleID3v2(frames: [Data], version: ID3Version, paddingBytes: Int) -> Data {
        let size = frames.reduce(0) { $0 + $1.count } + max(0, paddingBytes)
        var out = Data(capacity: 10 + size)
        out.append(Data("ID3".utf8))
        out.append(version.rawValue)
        out.append(0x00) // minor revision
        out.append(0x00) // flags
        out.append(BinaryEncode.syncsafe32(UInt32(size)))
        for frame in frames {
            out.append(frame)
        }
        if paddingBytes > 0 {
            out.append(Data(repeating: 0x00, count: paddingBytes))
        }
        return out
    }

    private static func cleanedValues(_ values: [String]) -> [String] {
        values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func textPayload(_ values: [String], version: ID3Version) -> Data {
        let cleaned = cleanedValues(values)
        guard !cleaned.isEmpty else { return Data() }
        if version == .v24 {
            var d = Data([0x03]) // UTF-8
            d.append(Data(cleaned.joined(separator: "\0").utf8))
            return d
        }
        // UTF-16 with BOM for universal v2.3 compatibility
        var d = Data([0x01])
        d.append(encodeUTF16WithBOM(cleaned.joined(separator: "; ")))
        return d
    }

    private static func userTextPayload(description: String, values: [String], version: ID3Version) -> Data {
        let cleaned = cleanedValues(values)
        guard !cleaned.isEmpty else { return Data() }
        if version == .v24 {
            var d = Data([0x03])
            d.append(Data(description.utf8))
            d.append(0x00)
            d.append(Data(cleaned.joined(separator: "\0").utf8))
            return d
        }
        var d = Data([0x01])
        d.append(encodeUTF16WithBOM(description))
        d.append(Data([0x00, 0x00]))
        d.append(encodeUTF16WithBOM(cleaned.joined(separator: "; ")))
        return d
    }

    /// Role/name pairs. Unlike other v2.3 text, IPLS is a list of separate strings in both versions.
    private static func creditsPayload(_ pairs: [String], version: ID3Version) -> Data {
        if version == .v24 {
            var d = Data([0x03])
            d.append(Data(pairs.joined(separator: "\0").utf8))
            return d
        }
        var d = Data([0x01])
        for (index, value) in pairs.enumerated() {
            if index > 0 { d.append(contentsOf: [0x00, 0x00]) }
            d.append(encodeUTF16WithBOM(value))
        }
        return d
    }

    private static func picturePayload(_ art: EmbeddedArtwork, version: ID3Version) -> Data {
        var apic = Data()
        let mime = art.mimeType.isEmpty ? (ImageInspectHelper.detectMimeType(art.data) ?? "image/jpeg") : art.mimeType
        if version == .v23 {
            apic.append(0x01) // UTF-16 with BOM
            apic.append(Data(mime.utf8))
            apic.append(0x00)
            apic.append(art.kind.id3PictureType)
            apic.append(contentsOf: [0xFF, 0xFE])
            apic.append(art.description.data(using: .utf16LittleEndian) ?? Data())
            apic.append(contentsOf: [0x00, 0x00])
        } else {
            apic.append(0x03) // UTF-8
            apic.append(Data(mime.utf8))
            apic.append(0x00)
            apic.append(art.kind.id3PictureType)
            apic.append(Data(art.description.utf8))
            apic.append(0x00)
        }
        apic.append(art.data)
        return apic
    }

    /// The frames this app writes for `track`, in order. Pictures are added by the caller.
    private static func modeledFrames(
        from track: Track,
        version: ID3Version,
        popmOwner: String
    ) -> [(id: String, payload: Data)] {
        var frames: [(id: String, payload: Data)] = []

        func appendFrame(_ id: String, payload: Data) {
            guard !payload.isEmpty else { return }
            frames.append((id, payload))
        }

        func appendText(_ id: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            appendFrame(id, payload: textPayload([value], version: version))
        }

        func appendMultiText(_ id: String, _ values: [String]) {
            appendFrame(id, payload: textPayload(values, version: version))
        }

        func appendTXXX(_ description: String, _ values: [String]) {
            appendFrame("TXXX", payload: userTextPayload(description: description, values: values, version: version))
        }

        // Core text frames
        appendText("TIT2", track.title)
        appendMultiText("TPE1", track.artists)
        appendText("TALB", track.album)
        appendMultiText("TPE2", track.albumArtists)
        appendMultiText("TCON", track.genres)
        appendMultiText("TCOM", track.composers)
        appendMultiText("TPE3", track.conductors)

        if let tn = track.trackNumber {
            let val = track.trackTotal.map { "\(tn)/\($0)" } ?? "\(tn)"
            appendText("TRCK", val)
        }
        if let dn = track.discNumber {
            let val = track.discTotal.map { "\(dn)/\($0)" } ?? "\(dn)"
            appendText("TPOS", val)
        }
        if let releaseDate = track.releaseDate, !releaseDate.isEmpty {
            appendText(version == .v24 ? "TDRC" : "TYER", version == .v24 ? releaseDate : String(releaseDate.prefix(4)))
            if version == .v23 {
                let parts = releaseDate.prefix(10).split(separator: "-")
                if parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                   parts.allSatisfy({ Int($0) != nil }) {
                    appendText("TDAT", "\(parts[2])\(parts[1])")
                }
            }
        } else if let year = track.year {
            appendText(version == .v24 ? "TDRC" : "TYER", "\(year)")
        }
        if let originalYear = track.originalYear {
            appendText(version == .v24 ? "TDOR" : "TORY", "\(originalYear)")
        }

        // Classical work / movement / grouping
        if let work = track.work, !work.isEmpty {
            appendText("TIT1", work)
            appendTXXX("WORK", [work])
        }
        if let grouping = track.grouping, !grouping.isEmpty {
            appendText("GRP1", grouping)
        }
        if let movement = track.movement, !movement.isEmpty {
            appendText("MVNM", movement)
        }
        if let mn = track.movementNumber {
            let val = track.movementTotal.map { "\(mn)/\($0)" } ?? "\(mn)"
            appendText("MVIN", val)
        }
        if let orchestra = track.orchestra, !orchestra.isEmpty {
            appendTXXX("ORCHESTRA", [orchestra])
        }

        // Performers & orchestra in TMCL (v2.4) / TIPL
        if !track.performers.isEmpty || (track.orchestra != nil && !(track.orchestra!.isEmpty)) {
            var pairs: [String] = []
            if let orch = track.orchestra, !orch.isEmpty {
                pairs.append("orchestra")
                pairs.append(orch)
            }
            for perf in track.performers {
                if let open = perf.lastIndex(of: "("), perf.hasSuffix(")") {
                    let name = String(perf[..<open]).trimmingCharacters(in: .whitespaces)
                    let role = String(perf[perf.index(after: open)..<perf.index(before: perf.endIndex)]).trimmingCharacters(in: .whitespaces)
                    pairs.append(role.isEmpty ? "performer" : role)
                    pairs.append(name)
                } else {
                    pairs.append("performer")
                    pairs.append(perf)
                }
            }
            if !pairs.isEmpty {
                appendFrame(version == .v24 ? "TMCL" : "IPLS", payload: creditsPayload(pairs, version: version))
            }
        }

        // Standard metadata
        appendText("TCOP", track.copyright)
        appendText("TSRC", track.isrc)
        appendText("TPUB", track.recordLabel)
        if let bpm = track.bpm { appendText("TBPM", "\(bpm)") }
        appendText("TKEY", track.musicalKey)
        if track.isCompilation { appendText("TCMP", "1") }

        // Sort tags
        appendText("TSOT", track.sortTitle)
        appendText("TSOP", track.sortArtist)
        appendText("TSOA", track.sortAlbum)
        appendText("TSO2", track.sortAlbumArtist)
        appendText("TSOC", track.sortComposer)

        // Mood & Style
        if !track.moods.isEmpty {
            if version == .v24 {
                appendMultiText("TMOO", track.moods)
            }
            appendTXXX("MOOD", track.moods)
        }
        if !track.styles.isEmpty {
            appendTXXX("STYLE", track.styles)
        }

        // Comment
        if let comment = track.comment, !comment.isEmpty {
            var comm = Data()
            if version == .v23 {
                comm.append(0x01) // UTF-16 with BOM (ID3v2.3 compliant)
                comm.append(Data("eng".utf8))
                comm.append(contentsOf: [0xFF, 0xFE, 0x00, 0x00]) // empty UTF-16 description + null terminator
                comm.append(contentsOf: [0xFF, 0xFE])
                comm.append(comment.data(using: .utf16LittleEndian) ?? Data())
            } else {
                comm.append(0x03) // UTF-8
                comm.append(Data("eng".utf8))
                comm.append(0x00) // empty description
                comm.append(Data(comment.utf8))
            }
            appendFrame("COMM", payload: comm)
        }

        // Lyrics: USLT + SYLT
        if let plain = track.lyricsPlain, !plain.isEmpty {
            var uslt = Data()
            if version == .v23 {
                uslt.append(0x01) // UTF-16 with BOM (ID3v2.3 compliant)
                uslt.append(Data("eng".utf8))
                uslt.append(contentsOf: [0xFF, 0xFE, 0x00, 0x00])
                uslt.append(contentsOf: [0xFF, 0xFE])
                uslt.append(plain.data(using: .utf16LittleEndian) ?? Data())
            } else {
                uslt.append(0x03) // UTF-8
                uslt.append(Data("eng".utf8))
                uslt.append(0x00) // empty descriptor
                uslt.append(Data(plain.utf8))
            }
            appendFrame("USLT", payload: uslt)
        }
        if let lrc = track.lyricsSyncedLRC, !lrc.isEmpty {
            let sylt = encodeSYLTFrame(fromLRC: lrc, version: version)
            if !sylt.isEmpty {
                appendFrame("SYLT", payload: sylt)
            }
        }

        // Rating & PlayCount (POPM + PCNT)
        if track.rating > 0 || track.playCount > 0 {
            let resolvedOwner = popmOwner.isEmpty ? "SonoKeep" : popmOwner
            var popm = Data(resolvedOwner.utf8)
            popm.append(0x00)
            popm.append(TagParseHelpers.ratingToPopm(track.rating))
            popm.append(BinaryEncode.uint32BE(UInt32(clamping: track.playCount)))
            appendFrame("POPM", payload: popm)
        }
        if track.playCount > 0 {
            appendFrame("PCNT", payload: BinaryEncode.uint32BE(UInt32(clamping: track.playCount)))
        }

        // ReplayGain TXXX
        if let v = track.replayGainTrackDb { appendTXXX("REPLAYGAIN_TRACK_GAIN", [TagParseHelpers.formatReplayGainDb(v)]) }
        if let v = track.replayGainTrackPeak { appendTXXX("REPLAYGAIN_TRACK_PEAK", [TagParseHelpers.formatReplayGainPeak(v)]) }
        if let v = track.replayGainAlbumDb { appendTXXX("REPLAYGAIN_ALBUM_GAIN", [TagParseHelpers.formatReplayGainDb(v)]) }
        if let v = track.replayGainAlbumPeak { appendTXXX("REPLAYGAIN_ALBUM_PEAK", [TagParseHelpers.formatReplayGainPeak(v)]) }

        // Release / External IDs / Extended fields
        if let v = track.barcode, !v.isEmpty { appendTXXX("BARCODE", [v]) }
        if let v = track.catalogNumber, !v.isEmpty { appendTXXX("CATALOGNUMBER", [v]) }
        if track.isGapless { appendTXXX("GAPLESS", ["1"]) }
        if track.skipCount > 0 { appendTXXX("SKIPCOUNT", ["\(track.skipCount)"]) }
        if track.isLoved { appendTXXX("LOVED", ["1"]) }
        if let v = track.musicBrainzTrackID, !v.isEmpty { appendTXXX("MusicBrainz Release Track Id", [v]) }
        if let v = track.musicBrainzRecordingID, !v.isEmpty { appendTXXX("MusicBrainz Track Id", [v]) }
        if let v = track.musicBrainzReleaseID, !v.isEmpty { appendTXXX("MusicBrainz Album Id", [v]) }
        if let v = track.musicBrainzArtistID, !v.isEmpty { appendTXXX("MusicBrainz Artist Id", [v]) }
        if let v = track.discogsReleaseID, !v.isEmpty { appendTXXX("DISCOGS_RELEASE_ID", [v]) }

        // Arbitrary Custom Fields (sorted for deterministic output)
        for key in track.customFields.keys.sorted() {
            if let values = track.customFields[key], !values.isEmpty {
                appendTXXX(key, values)
            }
        }

        return frames
    }

    // MARK: - Frame Decoding Helpers

    private static func decodeTextFrame(_ payload: Data, majorVersion: UInt8, splitSemicolon: Bool = false) -> [String] {
        guard payload.count >= 2 else { return [] }
        let encoding = payload[0]
        let raw = Data(payload.dropFirst())
        let parts = decodeNullSeparatedStrings(raw, encoding: encoding)
        if majorVersion == 4 {
            return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        var result: [String] = []
        for p in parts {
            if splitSemicolon && p.contains(";") {
                result.append(contentsOf: TagParseHelpers.splitMultiValues(p, allowSemicolon: true))
            } else {
                let t = p.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { result.append(t) }
            }
        }
        return result
    }

    private static let singleValueDescriptions: Set<String> = [
        "WORK", "MOVEMENT", "MOVEMENTNAME", "ORCHESTRA", "BARCODE", "UPC", "CATALOGNUMBER", "CATALOG NUMBER"
    ]

    private static func decodeTXXXFrame(_ payload: Data, majorVersion: UInt8) -> (String, [String])? {
        guard payload.count >= 2 else { return nil }
        let encoding = payload[0]
        let body = Data(payload.dropFirst())
        let parts = decodeNullSeparatedStrings(body, encoding: encoding)
        guard !parts.isEmpty else { return nil }
        let desc = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        var values = Array(parts.dropFirst()).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        // A field with a single value keeps its semicolons: only the first part would be read.
        if majorVersion != 4 && values.count == 1 && values[0].contains(";") && !singleValueDescriptions.contains(desc.uppercased()) {
            values = TagParseHelpers.splitMultiValues(values[0], allowSemicolon: true)
        }
        return (desc, values)
    }

    private static func applyTXXX(
        description: String,
        values: [String],
        to track: inout Track,
        moods: inout [String],
        styles: inout [String],
        performers: inout [String]
    ) {
        guard !description.isEmpty, !values.isEmpty else { return }
        let first = values[0]
        switch description.uppercased() {
        case "REPLAYGAIN_TRACK_GAIN":
            if let v = TagParseHelpers.parseReplayGainDb(first) { track.replayGainTrackDb = v }
        case "REPLAYGAIN_TRACK_PEAK":
            if let v = TagParseHelpers.parseReplayGainPeak(first) { track.replayGainTrackPeak = v }
        case "REPLAYGAIN_ALBUM_GAIN":
            if let v = TagParseHelpers.parseReplayGainDb(first) { track.replayGainAlbumDb = v }
        case "REPLAYGAIN_ALBUM_PEAK":
            if let v = TagParseHelpers.parseReplayGainPeak(first) { track.replayGainAlbumPeak = v }
        case "MUSICBRAINZ RELEASE TRACK ID", "MUSICBRAINZ_RELEASETRACKID":
            track.musicBrainzTrackID = first
        case "MUSICBRAINZ TRACK ID", "MUSICBRAINZ_TRACKID", "MUSICBRAINZ RECORDING ID":
            track.musicBrainzRecordingID = first
        case "MUSICBRAINZ ALBUM ID", "MUSICBRAINZ_ALBUMID":
            track.musicBrainzReleaseID = first
        case "MUSICBRAINZ ARTIST ID", "MUSICBRAINZ_ARTISTID":
            track.musicBrainzArtistID = first
        case "DISCOGS_RELEASE_ID", "DISCOGS RELEASE ID":
            track.discogsReleaseID = first
        case "BARCODE", "UPC":
            track.barcode = first
        case "CATALOGNUMBER", "CATALOG NUMBER":
            track.catalogNumber = first
        case "WORK":
            track.work = first
        case "MOVEMENT", "MOVEMENTNAME":
            if track.movement == nil { track.movement = first }
        case "ORCHESTRA":
            track.orchestra = first
        case "PERFORMER":
            TagParseHelpers.appendUnique(values, to: &performers)
        case "MOOD":
            TagParseHelpers.appendUnique(values, to: &moods)
        case "STYLE":
            TagParseHelpers.appendUnique(values, to: &styles)
        case "GAPLESS":
            track.isGapless = TagParseHelpers.parseBoolFlag(first)
        case "SKIPCOUNT":
            if let s = TagParseHelpers.believableCount(Int(first)) { track.skipCount = s }
        case "LOVED":
            track.isLoved = TagParseHelpers.parseBoolFlag(first)
        case "RATING":
            if let r = TagParseHelpers.parseRatingString(first) { track.rating = r }
        case "PLAYCOUNT", "PLAY_COUNT":
            if let p = TagParseHelpers.believableCount(Int(first)) { track.playCount = max(track.playCount, p) }
        default:
            var existing = track.customFields[description] ?? []
            TagParseHelpers.appendUnique(values, to: &existing)
            track.customFields[description] = existing
        }
    }

    private static func decodeCOMMOrUSLT(_ payload: Data) -> (description: String, text: String)? {
        guard payload.count >= 5 else { return nil }
        let encoding = payload[0]
        // bytes 1...3 are 3-char ISO-639-2 language code
        let body = Data(payload.dropFirst(4))
        let (desc, rest) = splitFirstNullTerminated(body, encoding: encoding)
        let text = decodeSingleString(rest, encoding: encoding)
        return (desc, text)
    }

    private static func decodeSYLTFrame(_ payload: Data) -> String? {
        guard payload.count >= 7 else { return nil }
        let encoding = payload[0]
        // bytes 1...3: language
        let timestampFormat = payload[4] // 0x02 = ms, 0x01 = MPEG frames
        // byte 5: content type
        let afterHeader = Data(payload.dropFirst(6))
        let (_, entriesData) = splitFirstNullTerminated(afterHeader, encoding: encoding)

        var lines: [String] = []
        var cursor = 0
        while cursor < entriesData.count, lines.count < 100_000 {
            let (end, next) = firstTerminator(in: entriesData, from: cursor, encoding: encoding)
            guard entriesData.count - next >= 4 else { break }
            let text = decodeSingleString(Data(entriesData[cursor..<end]), encoding: encoding)
            let ts = readUInt32BE(entriesData, at: next)
            cursor = next + 4

            let seconds: Double = (timestampFormat == 2) ? (Double(ts) / 1000.0) : (Double(ts) * 0.026122)
            let mins = Int(seconds) / 60
            let secs = seconds - Double(mins * 60)
            let cleanedText = text.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
            lines.append(String(format: "[%02d:%05.2f]%@", mins, secs, cleanedText))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func encodeSYLTFrame(fromLRC lrc: String, version: ID3Version = .v24) -> Data {
        let parsed = LyricsData(syncedLRC: lrc).parsedSyncedLines
        guard !parsed.isEmpty else { return Data() }
        var d = Data()
        if version == .v23 {
            d.append(0x01) // UTF-16 with BOM (ID3v2.3 compliant)
            d.append(Data("eng".utf8))
            d.append(0x02) // milliseconds
            d.append(0x01) // lyrics
            d.append(contentsOf: [0xFF, 0xFE, 0x00, 0x00]) // empty UTF-16 descriptor
            for line in parsed {
                d.append(encodeUTF16WithBOM(line.text))
                d.append(contentsOf: [0x00, 0x00])
                let ms = UInt32(clamped: max(0, (line.timestampSeconds * 1000.0).rounded()))
                d.append(BinaryEncode.uint32BE(ms))
            }
        } else {
            d.append(0x03) // UTF-8
            d.append(Data("eng".utf8))
            d.append(0x02) // milliseconds
            d.append(0x01) // lyrics
            d.append(0x00) // empty descriptor
            for line in parsed {
                d.append(Data(line.text.utf8))
                d.append(0x00)
                let ms = UInt32(clamped: max(0, (line.timestampSeconds * 1000.0).rounded()))
                d.append(BinaryEncode.uint32BE(ms))
            }
        }
        return d
    }

    private static func decodePOPMFrame(_ payload: Data) -> (rating: UInt8, playCount: Int?)? {
        guard let nulIdx = payload.firstIndex(of: 0x00) else { return nil }
        let ratingIdx = payload.index(after: nulIdx)
        guard ratingIdx < payload.endIndex else { return nil }
        let rating = payload[ratingIdx]
        let countStart = payload.index(after: ratingIdx)
        let count: Int?
        if countStart < payload.endIndex {
            count = decodeBigEndianVariableInt(Data(payload[countStart..<payload.endIndex]))
        } else {
            count = nil
        }
        return (rating, count)
    }

    private static func decodeBigEndianVariableInt(_ data: Data) -> Int? {
        guard !data.isEmpty && data.count <= 8 else { return nil }
        var val: UInt64 = 0
        for b in data {
            val = (val << 8) | UInt64(b)
        }
        return Int(min(val, UInt64(Int.max)))
    }

    private static func decodeAPICFrame(_ payload: Data, isV22: Bool) -> EmbeddedArtwork? {
        guard payload.count >= 5 else { return nil }
        let encoding = payload[0]
        let mime: String
        let picTypeByte: UInt8
        let afterType: Data

        if isV22 {
            let fmt = String(decoding: payload[1..<4], as: UTF8.self).uppercased()
            mime = (fmt == "PNG") ? "image/png" : "image/jpeg"
            picTypeByte = payload[4]
            afterType = payload.dropFirst(5)
        } else {
            let mimeBody = payload.dropFirst(1)
            guard let nulIdx = mimeBody.firstIndex(of: 0x00) else { return nil }
            let rawMime = String(decoding: mimeBody[mimeBody.startIndex..<nulIdx], as: UTF8.self)
            let typeIdx = mimeBody.index(after: nulIdx)
            guard typeIdx < mimeBody.endIndex else { return nil }
            mime = rawMime.isEmpty ? "image/jpeg" : rawMime
            picTypeByte = mimeBody[typeIdx]
            afterType = mimeBody[mimeBody.index(after: typeIdx)..<mimeBody.endIndex]
        }

        let (desc, imageData) = splitFirstNullTerminated(afterType, encoding: encoding)
        guard !imageData.isEmpty else { return nil }
        let info = ImageInspectHelper.dimensionsAndMime(for: imageData, fallbackMime: mime)
        return EmbeddedArtwork(
            kind: ArtworkKind.from(id3PictureType: picTypeByte),
            mimeType: info.mime,
            description: desc,
            width: info.width,
            height: info.height,
            data: imageData
        )
    }

    private static func parseID3GenreValue(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Pure numeric genre code (ID3v2.4 style: "17")
        if let idx = Int(trimmed), idx >= 0 && idx < id3v1Genres.count {
            return [id3v1Genres[idx]]
        }

        // Parenthesized ID3v2.3 codes e.g. "(17)" or "(17)Rock" or "(17)(32)"
        if trimmed.hasPrefix("(") {
            var results: [String] = []
            var cursor = trimmed.startIndex
            while cursor < trimmed.endIndex {
                if trimmed[cursor] == "(" {
                    if let close = trimmed[cursor...].firstIndex(of: ")") {
                        let inner = String(trimmed[trimmed.index(after: cursor)..<close])
                        if let idx = Int(inner), idx >= 0 && idx < id3v1Genres.count {
                            TagParseHelpers.appendUnique(id3v1Genres[idx], to: &results)
                        } else if inner == "RX" {
                            TagParseHelpers.appendUnique("Remix", to: &results)
                        } else if inner == "CR" {
                            TagParseHelpers.appendUnique("Cover", to: &results)
                        }
                        cursor = trimmed.index(after: close)
                        continue
                    }
                }
                let remainder = String(trimmed[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !remainder.isEmpty {
                    TagParseHelpers.appendUnique(remainder, to: &results)
                }
                break
            }
            if !results.isEmpty { return results }
        }

        return [trimmed]
    }

    // MARK: - String Encoding Utilities

    private static func isUTF16Encoding(_ encoding: UInt8) -> Bool {
        encoding == 1 || encoding == 2
    }

    private static func splitFirstNullTerminated(_ data: Data, encoding: UInt8) -> (String, Data) {
        if isUTF16Encoding(encoding) {
            var i = 0
            while i + 1 < data.count {
                if data[data.startIndex + i] == 0x00 && data[data.startIndex + i + 1] == 0x00 {
                    let head = Data(data[data.startIndex..<(data.startIndex + i)])
                    let tail = Data(data[(data.startIndex + i + 2)..<data.endIndex])
                    return (decodeSingleString(head, encoding: encoding), tail)
                }
                i += 2
            }
            return (decodeSingleString(Data(data), encoding: encoding), Data())
        } else {
            if let idx = data.firstIndex(of: 0x00) {
                let head = Data(data[data.startIndex..<idx])
                let tail = Data(data[data.index(after: idx)..<data.endIndex])
                return (decodeSingleString(head, encoding: encoding), tail)
            }
            return (decodeSingleString(Data(data), encoding: encoding), Data())
        }
    }

    /// Where the string that begins at `start` ends, and where the next one begins.
    private static func firstTerminator(in data: Data, from start: Int, encoding: UInt8) -> (end: Int, next: Int) {
        let wide = isUTF16Encoding(encoding)
        let found = data[start...].withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int? in
            guard wide else { return bytes.firstIndex(of: 0) }
            return stride(from: 0, to: bytes.count - 1, by: 2).first { bytes[$0] == 0 && bytes[$0 + 1] == 0 }
        }
        guard let found else { return (data.endIndex, data.endIndex) }
        return (start + found, start + found + (wide ? 2 : 1))
    }

    private static func decodeNullSeparatedStrings(_ data: Data, encoding: UInt8) -> [String] {
        var result: [String] = []
        // Many taggers write one byte-order mark for the whole list, so later strings follow the first one.
        let listByteOrder: Data? = {
            guard isUTF16Encoding(encoding), data.count >= 2 else { return nil }
            let mark = Data(data.prefix(2))
            return mark == Data([0xFF, 0xFE]) || mark == Data([0xFE, 0xFF]) ? mark : nil
        }()
        // Without copying what is left for every string: a damaged frame can be megabytes of zeros. No field has this many values.
        var start = data.startIndex
        while start < data.endIndex, result.count < 10_000 {
            let (end, next) = firstTerminator(in: data, from: start, encoding: encoding)
            var piece = Data(data[start..<end])
            if let listByteOrder, data.endIndex - start >= 2, !(data[start] == 0 && data[start + 1] == 0) {
                let mark = Data(data[start..<(start + 2)])
                if mark != Data([0xFF, 0xFE]) && mark != Data([0xFE, 0xFF]) {
                    piece = listByteOrder + piece
                }
            }
            result.append(decodeSingleString(piece, encoding: encoding))
            start = next
        }
        // Strip trailing empty element caused by a single trailing NUL terminator
        while result.last == "" && result.count > 1 {
            result.removeLast()
        }
        return result
    }

    /// Many programs close a comment or lyrics with a zero. It is not part of the text.
    private static func decodeSingleString(_ data: Data, encoding: UInt8) -> String {
        var text = decodeWithZeros(data, encoding: encoding).unicodeScalars
        while text.last == "\0" { text.removeLast() }
        return String(text)
    }

    private static func decodeWithZeros(_ data: Data, encoding: UInt8) -> String {
        guard !data.isEmpty else { return "" }
        let base = data.startIndex
        switch encoding {
        case 0: // ISO-8859-1
            return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        case 1: // UTF-16 with BOM (Windows taggers sometimes omit the BOM and write UTF-16LE)
            if data.count >= 2 && data[base] == 0xFF && data[base + 1] == 0xFE {
                return String(data: Data(data.dropFirst(2)), encoding: .utf16LittleEndian) ?? ""
            } else if data.count >= 2 && data[base] == 0xFE && data[base + 1] == 0xFF {
                return String(data: Data(data.dropFirst(2)), encoding: .utf16BigEndian) ?? ""
            }
            var evenZeros = 0, oddZeros = 0
            let pairCount = data.count / 2
            for p in 0..<pairCount {
                if data[base + p * 2] == 0x00 { evenZeros += 1 }
                if data[base + p * 2 + 1] == 0x00 { oddZeros += 1 }
            }
            if oddZeros > evenZeros {
                return String(data: data, encoding: .utf16LittleEndian) ?? ""
            }
            if evenZeros > oddZeros {
                return String(data: data, encoding: .utf16BigEndian) ?? ""
            }
            return String(data: data, encoding: .utf16LittleEndian) ?? String(data: data, encoding: .utf16) ?? ""
        case 2: // UTF-16BE (honor and strip an accidental BOM if a tagger wrote one)
            if data.count >= 2 && data[base] == 0xFF && data[base + 1] == 0xFE {
                return String(data: Data(data.dropFirst(2)), encoding: .utf16LittleEndian) ?? ""
            } else if data.count >= 2 && data[base] == 0xFE && data[base + 1] == 0xFF {
                return String(data: Data(data.dropFirst(2)), encoding: .utf16BigEndian) ?? ""
            }
            return String(data: data, encoding: .utf16BigEndian) ?? ""
        default: // 3 = UTF-8
            return String(decoding: data, as: UTF8.self)
        }
    }

    private static func encodeUTF16WithBOM(_ text: String) -> Data {
        var d = Data([0xFF, 0xFE]) // UTF-16LE BOM
        if let bytes = text.data(using: .utf16LittleEndian) {
            d.append(bytes)
        }
        return d
    }

    /// Takes the zero out of every FF 00. Whole runs are copied at once: a cover of some megabytes goes through here.
    static func removeUnsynchronization(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count)
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var start = 0, position = 0
            while position < bytes.count, let found = memchr(base + position, 0xFF, bytes.count - position) {
                position = UnsafeRawPointer(found) - base + 1
                if position < bytes.count, bytes[position] == 0 {
                    out.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[start..<position]))
                    position += 1
                    start = position
                }
            }
            out.append(contentsOf: UnsafeRawBufferPointer(rebasing: bytes[start...]))
        }
        return out
    }

    private static func readSyncsafe32(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return ((UInt32(data[i]) & 0x7F) << 21)
            | ((UInt32(data[i + 1]) & 0x7F) << 14)
            | ((UInt32(data[i + 2]) & 0x7F) << 7)
            | (UInt32(data[i + 3]) & 0x7F)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func isLikelyFrameID(_ data: Data, at offset: Int) -> Bool {
        guard offset + 4 <= data.count else { return false }
        for k in 0..<4 {
            let b = data[data.startIndex + offset + k]
            if !((b >= 0x41 && b <= 0x5A) || (b >= 0x30 && b <= 0x39)) {
                return false
            }
        }
        return true
    }

    /// Returns true if `end` is a structurally plausible ID3v2.4 frame boundary:
    /// the exact end of the tag body, all-zero padding through the end of the tag,
    /// or a 4-byte ASCII frame ID whose own header and declared frame size fit in the tag.
    private static func isValidID3v24FrameBoundary(in body: Data, at end: Int) -> Bool {
        guard end >= 0 && end <= body.count else { return false }
        if end == body.count { return true }
        let base = body.startIndex
        if body[base + end] == 0x00 {
            var idx = end + 1
            while idx < body.count {
                if body[base + idx] != 0x00 { return false }
                idx += 1
            }
            return true
        }
        guard end + 10 <= body.count, isLikelyFrameID(body, at: end) else {
            return false
        }
        let remaining = body.count - (end + 10)
        let nextRawU32 = readUInt32BE(body, at: end + 4)
        if (nextRawU32 & 0x8080_8080) != 0 {
            return UInt64(nextRawU32) <= UInt64(remaining)
        }
        let nextSyncSz = readSyncsafe32(body, at: end + 4)
        return UInt64(nextSyncSz) <= UInt64(remaining)
    }

    /// Resolves an ID3v2.4 frame size field, handling buggy taggers that write non-syncsafe 32-bit sizes.
    /// Per ID3v2.4 §6.2, any byte with bit 7 set (`0x80`) cannot be a valid synchsafe integer and must be
    /// decoded as raw big-endian UInt32. When all bytes are < 0x80 and synchsafe differs from plain,
    /// prefer the synchsafe size if it lands on a valid frame boundary (tag end, all-zero padding to end,
    /// or a valid next frame that fits), else prefer the plain size if it does, else fall back.
    private static func resolveID3v24FrameSize(in body: Data, headerOffset offset: Int) -> Int {
        let rawU32 = readUInt32BE(body, at: offset + 4)
        let rawSz = Int(rawU32)
        if (rawU32 & 0x8080_8080) != 0 {
            return rawSz
        }
        let syncSz = Int(readSyncsafe32(body, at: offset + 4))
        guard rawSz != syncSz else {
            return syncSz
        }
        let remaining = body.count - (offset + 10)
        guard remaining >= 0 else {
            return syncSz
        }
        if syncSz <= remaining && isValidID3v24FrameBoundary(in: body, at: offset + 10 + syncSz) {
            return syncSz
        }
        if rawSz <= remaining && isValidID3v24FrameBoundary(in: body, at: offset + 10 + rawSz) {
            return rawSz
        }
        if syncSz <= remaining {
            let probeIdx = offset + 10 + syncSz
            let looksValidAfterSync = probeIdx == body.count
                || body[body.startIndex + probeIdx] == 0x00
                || (probeIdx + 4 <= body.count && isLikelyFrameID(body, at: probeIdx))
            if looksValidAfterSync {
                return syncSz
            }
            if rawSz <= remaining {
                return rawSz
            }
        }
        return syncSz
    }

    /// Resolves an ID3v2.3 frame size field, preferring the spec plain UInt32BE size while recovering when
    /// a buggy tagger wrote a synchsafe size >= 128 bytes instead.
    private static func resolveID3v23FrameSize(in body: Data, headerOffset offset: Int) -> Int {
        let rawU32 = readUInt32BE(body, at: offset + 4)
        let rawSz = Int(rawU32)
        if (rawU32 & 0x8080_8080) != 0 {
            return rawSz
        }
        let syncSz = Int(readSyncsafe32(body, at: offset + 4))
        guard rawSz != syncSz else {
            return rawSz
        }
        let remaining = body.count - (offset + 10)
        guard remaining >= 0 else {
            return rawSz
        }
        if rawSz <= remaining && isValidID3v24FrameBoundary(in: body, at: offset + 10 + rawSz) {
            return rawSz
        }
        if syncSz <= remaining && isValidID3v24FrameBoundary(in: body, at: offset + 10 + syncSz) {
            return syncSz
        }
        return rawSz
    }

    private static func mapV22FrameID(_ id3: String) -> String {
        switch id3 {
        case "TT2": return "TIT2"
        case "TP1": return "TPE1"
        case "TAL": return "TALB"
        case "TP2": return "TPE2"
        case "TCO": return "TCON"
        case "TCM": return "TCOM"
        case "TP3": return "TPE3"
        case "TRK": return "TRCK"
        case "TPA": return "TPOS"
        case "TYE": return "TYER"
        case "TT1": return "TIT1"
        case "TCR": return "TCOP"
        case "TPB": return "TPUB"
        case "TBP": return "TBPM"
        case "TKE": return "TKEY"
        case "TCP": return "TCMP"
        case "TXX": return "TXXX"
        case "COM": return "COMM"
        case "ULT": return "USLT"
        case "SLT": return "SYLT"
        case "POP": return "POPM"
        case "CNT": return "PCNT"
        case "PIC": return "APIC"
        case "IPL": return "TIPL"
        case "UFI": return "UFID"
        case "WXX": return "WXXX"
        case "WAR": return "WOAR"
        case "GEO": return "GEOB"
        case "TT3": return "TIT3"
        case "TXT": return "TEXT"
        case "TP4": return "TPE4"
        case "TOR": return "TORY"
        case "TDA": return "TDAT"
        case "TIM": return "TIME"
        case "TRD": return "TRDA"
        case "TRC": return "TSRC"
        case "TLA": return "TLAN"
        case "TLE": return "TLEN"
        case "TMT": return "TMED"
        case "TFT": return "TFLT"
        case "TDY": return "TDLY"
        case "TSI": return "TSIZ"
        case "TEN": return "TENC"
        case "TSS": return "TSSE"
        case "TOA": return "TOPE"
        case "TOF": return "TOFN"
        case "TOL": return "TOLY"
        case "TOT": return "TOAL"
        case "TST": return "TSOT"
        case "TSP": return "TSOP"
        case "TSA": return "TSOA"
        case "TS2": return "TSO2"
        case "TSC": return "TSOC"
        case "WAF": return "WOAF"
        case "WAS": return "WOAS"
        case "WCM": return "WCOM"
        case "WCP": return "WCOP"
        case "WPB": return "WPUB"
        case "MCI": return "MCDI"
        case "RVA": return "RVAD"
        case "EQU": return "EQUA"
        case "BUF": return "RBUF"
        case "LNK": return "LINK"
        case "MLL": return "MLLT"
        case "REV": return "RVRB"
        case "STC": return "SYTC"
        case "ETC": return "ETCO"
        case "TCT": return "TCAT"
        case "TDR": return "TDRL"
        default: return id3
        }
    }

    // MARK: - MPEG Frame Inspector (Sample Rate, Bitrate, Channels, Xing/VBRI, Integrity)

    public struct MPEGStreamInfo: Sendable {
        public var foundValidFrame: Bool = false
        public var sampleRate: Int = 44100
        public var channels: Int = 2
        public var bitrateKbps: Int = 0
        public var durationSeconds: Double = 0
        public var codecName: String = "MP3"
        public var isTruncated: Bool = false
        public var truncationReason: String? = nil
        /// The file does not say how long it is, and `durationSeconds` comes from the bitrate of the first frame.
        var lengthIsEstimated = false
        var firstFrameOffset = 0
    }

    private static let bitrateV1L1 = [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448, 0]
    private static let bitrateV1L2 = [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 0]
    private static let bitrateV1L3 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
    private static let bitrateV2L1 = [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256, 0]
    private static let bitrateV2L23 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0]

    private static let sampleRateTable: [[Int]] = [
        [11025, 12000, 8000, 0],  // MPEG 2.5 (verBits = 0)
        [0, 0, 0, 0],             // reserved (verBits = 1)
        [22050, 24000, 16000, 0], // MPEG 2   (verBits = 2)
        [44100, 48000, 32000, 0]  // MPEG 1   (verBits = 3)
    ]

    /// Whether MPEG frames follow one another from inside the tags across their end. The size in the tag is wrong then, and
    /// what it covers is the beginning of the song.
    private static func holdsMusic(_ data: Data, before tagEnd: Int) -> Bool {
        guard tagEnd > 0 else { return false }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            func frameLength(at index: Int) -> Int? {
                guard index + 4 <= bytes.count, bytes[index] == 0xFF, bytes[index + 1] & 0xE0 == 0xE0 else { return nil }
                let version = Int(bytes[index + 1] >> 3 & 3), layer = Int(bytes[index + 1] >> 1 & 3)
                let bitrateIndex = Int(bytes[index + 2] >> 4), padding = Int(bytes[index + 2] >> 1 & 1)
                let sampleRate = sampleRateTable[version][Int(bytes[index + 2] >> 2 & 3)]
                guard layer != 0, sampleRate > 0 else { return nil }
                let table = version == 3
                    ? (layer == 3 ? bitrateV1L1 : layer == 2 ? bitrateV1L2 : bitrateV1L3)
                    : (layer == 3 ? bitrateV2L1 : bitrateV2L23)
                let bitrate = table[bitrateIndex] * 1_000
                guard bitrate > 0 else { return nil }
                if layer == 3 { return (12 * bitrate / sampleRate + padding) * 4 }
                return (layer == 1 && version != 3 ? 72 : 144) * bitrate / sampleRate + padding
            }
            // The usual case: the song begins where the tag ends.
            if frameLength(at: tagEnd) != nil { return false }
            var start = 10
            while start < tagEnd {
                guard bytes[start] == 0xFF, frameLength(at: start) != nil else { start += 1; continue }
                var position = start, frames = 0
                while position < tagEnd, let length = frameLength(at: position) {
                    position += length
                    frames += 1
                }
                if frames >= 3, position >= tagEnd, position == bytes.count || frameLength(at: position) != nil { return true }
                start += 1
            }
            return false
        }
    }

    /// `countsFrames`: a stream that does not say how long it is, and whose bitrate varies, is counted frame by frame.
    public static func inspectMPEGStream(data: Data, audioStart: Int, audioEnd: Int, countsFrames: Bool = true) -> MPEGStreamInfo {
        var info = MPEGStreamInfo()
        let searchLimit = min(audioEnd, audioStart + 65536)
        var pos = audioStart

        struct FrameHeader {
            let offset: Int
            let verBits: Int
            let layerBits: Int
            let bitrateKbps: Int
            let sampleRate: Int
            let channels: Int
            let padding: Int
            let samplesPerFrame: Int
            let frameLength: Int
        }

        func parseFrameHeader(at idx: Int) -> FrameHeader? {
            guard idx + 4 <= audioEnd else { return nil }
            let b0 = data[idx]
            let b1 = data[idx + 1]
            let b2 = data[idx + 2]
            let b3 = data[idx + 3]

            // Sync word: 11 set bits (0xFF followed by 0xE0)
            guard b0 == 0xFF && (b1 & 0xE0) == 0xE0 else { return nil }

            let verBits = Int((b1 >> 3) & 0x03)
            let layerBits = Int((b1 >> 1) & 0x03)
            let bitrateIdx = Int((b2 >> 4) & 0x0F)
            let sampleRateIdx = Int((b2 >> 2) & 0x03)
            let padding = Int((b2 >> 1) & 0x01)
            let channelMode = Int((b3 >> 6) & 0x03)

            guard verBits != 1, layerBits != 0, bitrateIdx != 0, bitrateIdx != 15, sampleRateIdx != 3 else {
                return nil
            }

            let sampleRate = sampleRateTable[verBits][sampleRateIdx]
            guard sampleRate > 0 else { return nil }

            let bitrate: Int
            if verBits == 3 { // MPEG 1
                switch layerBits {
                case 3: bitrate = bitrateV1L1[bitrateIdx]
                case 2: bitrate = bitrateV1L2[bitrateIdx]
                default: bitrate = bitrateV1L3[bitrateIdx]
                }
            } else { // MPEG 2 / 2.5
                bitrate = (layerBits == 3) ? bitrateV2L1[bitrateIdx] : bitrateV2L23[bitrateIdx]
            }
            guard bitrate > 0 else { return nil }

            let samplesPerFrame: Int
            let frameLength: Int
            if layerBits == 3 { // Layer I
                samplesPerFrame = 384
                frameLength = (12 * bitrate * 1000 / sampleRate + padding) * 4
            } else if layerBits == 2 { // Layer II
                samplesPerFrame = 1152
                frameLength = 144 * bitrate * 1000 / sampleRate + padding
            } else { // Layer III
                samplesPerFrame = (verBits == 3) ? 1152 : 576
                let coeff = (verBits == 3) ? 144 : 72
                frameLength = coeff * bitrate * 1000 / sampleRate + padding
            }
            guard frameLength >= 4 else { return nil }

            let channels = (channelMode == 3) ? 1 : 2
            return FrameHeader(
                offset: idx,
                verBits: verBits,
                layerBits: layerBits,
                bitrateKbps: bitrate,
                sampleRate: sampleRate,
                channels: channels,
                padding: padding,
                samplesPerFrame: samplesPerFrame,
                frameLength: frameLength
            )
        }

        var firstFrame: FrameHeader?
        while pos + 4 <= searchLimit {
            if let hdr = parseFrameHeader(at: pos) {
                let nextIdx = pos + hdr.frameLength
                // Single-frame minimal stream: must start at audioStart (or after zero-padding only) and fill exact audioEnd.
                if nextIdx == audioEnd {
                    var onlyZeroPrefix = true
                    if pos > audioStart {
                        for z in audioStart..<pos where data[z] != 0 {
                            onlyZeroPrefix = false
                            break
                        }
                    }
                    if onlyZeroPrefix {
                        firstFrame = hdr
                        break
                    }
                } else if let nextHdr = parseFrameHeader(at: nextIdx),
                          nextHdr.verBits == hdr.verBits,
                          nextHdr.layerBits == hdr.layerBits,
                          nextHdr.sampleRate == hdr.sampleRate {
                    // Multi-frame stream: require a 3rd matching consecutive frame unless frame 2 reaches audioEnd cleanly.
                    let thirdIdx = nextIdx + nextHdr.frameLength
                    if thirdIdx >= audioEnd - 4 && thirdIdx <= audioEnd {
                        firstFrame = hdr
                        break
                    } else if let thirdHdr = parseFrameHeader(at: thirdIdx),
                              thirdHdr.verBits == hdr.verBits,
                              thirdHdr.layerBits == hdr.layerBits,
                              thirdHdr.sampleRate == hdr.sampleRate {
                        firstFrame = hdr
                        break
                    }
                }
            }
            pos += 1
        }

        guard let frame = firstFrame else { return info }
        info.foundValidFrame = true
        info.sampleRate = frame.sampleRate
        info.channels = frame.channels
        info.bitrateKbps = frame.bitrateKbps
        info.codecName = frame.layerBits == 1 ? "MP3" : (frame.layerBits == 2 ? "MP2" : "MP1")

        let audioBytes = audioEnd - frame.offset

        // Reject Xing/Info/VBRI headers whose declared frame count cannot match any real MPEG bitrate (8...448 kbps,
        // with 4...640 kbps margin). Random bytes there otherwise report hundreds of days or thousands of kbps.
        func isPlausibleVBRHeader(totalFrames: UInt32, totalBytes: UInt32?) -> Bool {
            guard totalFrames > 0 else { return false }
            let duration = Double(totalFrames) * Double(frame.samplesPerFrame) / Double(frame.sampleRate)
            guard duration > 0 && duration.isFinite else { return false }
            let audioKbps = Double(audioBytes) * 8.0 / duration / 1000.0
            guard audioKbps <= 640.0 else { return false }
            let declaredBytes = totalBytes.map { Int($0) } ?? 0
            if declaredBytes > 0 && audioBytes < Int(Double(declaredBytes) * 0.85) {
                let declaredKbps = Double(declaredBytes) * 8.0 / duration / 1000.0
                return (4.0...640.0).contains(declaredKbps) && duration <= 24 * 3600
            }
            return audioKbps >= 4.0
        }

        // Check Xing / Info header inside first frame
        let sideInfoLen: Int
        if frame.verBits == 3 {
            sideInfoLen = (frame.channels == 1) ? 17 : 32
        } else {
            sideInfoLen = (frame.channels == 1) ? 9 : 17
        }
        let xingOffset = frame.offset + 4 + sideInfoLen
        if xingOffset + 16 <= audioEnd {
            let tag = String(decoding: data[xingOffset..<(xingOffset + 4)], as: UTF8.self)
            if tag == "Xing" || tag == "Info" {
                let xingFlags = readUInt32BE(data, at: xingOffset + 4)
                var cursor = xingOffset + 8
                var totalFrames: UInt32?
                var totalBytes: UInt32?
                if (xingFlags & 0x01) != 0 && cursor + 4 <= audioEnd {
                    totalFrames = readUInt32BE(data, at: cursor)
                    cursor += 4
                }
                if (xingFlags & 0x02) != 0 && cursor + 4 <= audioEnd {
                    totalBytes = readUInt32BE(data, at: cursor)
                    cursor += 4
                }
                if let totalFrames, isPlausibleVBRHeader(totalFrames: totalFrames, totalBytes: totalBytes) {
                    info.durationSeconds = Double(totalFrames) * Double(frame.samplesPerFrame) / Double(frame.sampleRate)
                    if info.durationSeconds > 0 {
                        info.bitrateKbps = Int(clamped: (Double(audioBytes) * 8.0 / info.durationSeconds / 1000.0).rounded())
                    }
                    if let totalBytes, totalBytes > 0, audioBytes < Int(Double(totalBytes) * 0.85) {
                        info.isTruncated = true
                        info.truncationReason = "MP3 Xing header declares \(totalBytes) audio bytes but only \(audioBytes) bytes present"
                    }
                    return info
                }
            }
        }

        // Check VBRI header at offset + 36
        let vbriOffset = frame.offset + 36
        if vbriOffset + 26 <= audioEnd {
            let tag = String(decoding: data[vbriOffset..<(vbriOffset + 4)], as: UTF8.self)
            if tag == "VBRI" {
                let totalBytes = readUInt32BE(data, at: vbriOffset + 10)
                let totalFrames = readUInt32BE(data, at: vbriOffset + 14)
                if isPlausibleVBRHeader(totalFrames: totalFrames, totalBytes: totalBytes > 0 ? totalBytes : nil) {
                    info.durationSeconds = Double(totalFrames) * Double(frame.samplesPerFrame) / Double(frame.sampleRate)
                    if info.durationSeconds > 0 {
                        info.bitrateKbps = Int(clamped: (Double(audioBytes) * 8.0 / info.durationSeconds / 1000.0).rounded())
                    }
                    if totalBytes > 0 && audioBytes < Int(Double(totalBytes) * 0.85) {
                        info.isTruncated = true
                        info.truncationReason = "MP3 VBRI header declares \(totalBytes) bytes but only \(audioBytes) present"
                    }
                    return info
                }
            }
        }

        // No length in the file: right as long as the bitrate stays the same.
        info.lengthIsEstimated = true
        info.firstFrameOffset = frame.offset
        if frame.bitrateKbps > 0 {
            info.durationSeconds = Double(audioBytes) * 8.0 / Double(frame.bitrateKbps * 1000)
        }
        if countsFrames, bitrateVaries(in: data, from: frame.offset, to: audioEnd) {
            let seconds = secondsOfFrames(in: data, from: frame.offset, to: audioEnd)
            if seconds > 0 {
                info.durationSeconds = seconds
                info.bitrateKbps = Int(clamped: (Double(audioBytes) * 8.0 / seconds / 1000.0).rounded())
            }
        }
        if frame.offset + frame.frameLength > audioEnd {
            info.isTruncated = true
            info.truncationReason = "First MPEG frame extends past end of file"
        }
        return info
    }

    // MARK: - Variable bitrate without a header that says so

    /// The places that tell whether the bitrate varies: the start, the end and three between them.
    static func bitratePlaces(from start: Int, to end: Int) -> [Range<Int>] {
        guard start < end else { return [] }
        let between = (1...3).map { start + (end - start) / 4 * $0 }.map { $0..<min(end, $0 + 8 * 1024) }
        return [start..<min(end, start + 16 * 1024)] + between + [max(start, end - 16 * 1024)..<end]
    }

    /// Whether one of `bitratePlaces` has another bitrate than the first frame, which is at `start`.
    static func bitrateVaries(in data: Data, from start: Int, to end: Int) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let first = MPEGFrame(bytes, at: start) else { return false }
            return bitratePlaces(from: start, to: end).contains { place in
                var position = place.lowerBound
                // Three frames in a row are no accident.
                while let found = nextFrames(bytes, from: position, to: place.upperBound, count: 3) {
                    position = found
                    while let frame = MPEGFrame(bytes, at: position), position + frame.length <= place.upperBound, frame.kind == first.kind {
                        if frame.bitrate != first.bitrate { return true }
                        position += frame.length
                    }
                    position += 1
                }
                return false
            }
        }
    }

    /// The length of all whole frames. What lies between them, such as the tags of joined files, is left out.
    private static func secondsOfFrames(in data: Data, from start: Int, to end: Int) -> Double {
        data.withUnsafeBytes { bytes in
            var seconds = 0.0
            var position = start
            while let found = nextFrames(bytes, from: position, to: end, count: 2) {
                position = found
                guard let first = MPEGFrame(bytes, at: position) else { break }
                var samples = 0
                while let frame = MPEGFrame(bytes, at: position), frame.kind == first.kind, position + frame.length <= end {
                    samples += frame.samples
                    position += frame.length
                }
                seconds += Double(samples) / Double(first.sampleRate)
            }
            return seconds
        }
    }

    /// Where the next `count` whole frames of one kind follow one another.
    private static func nextFrames(_ bytes: UnsafeRawBufferPointer, from start: Int, to end: Int, count: Int) -> Int? {
        guard let base = bytes.baseAddress, end <= bytes.count else { return nil }
        var start = start
        while start + 4 <= end {
            guard let sync = memchr(base + start, 0xFF, end - start) else { return nil }
            start = UnsafeRawPointer(sync) - base
            var position = start, found = 0
            let first = MPEGFrame(bytes, at: start)
            while found < count, let frame = MPEGFrame(bytes, at: position), frame.kind == first?.kind, position + frame.length <= end {
                position += frame.length
                found += 1
            }
            if found == count { return start }
            start += 1
        }
        return nil
    }

    /// What the four bytes at the start of an MPEG frame say. Nil for everything else, and for frames of free size.
    private struct MPEGFrame {
        /// The version, the layer and the sample rate, which stay the same in one stream.
        let kind: UInt16
        let bitrate: Int
        let sampleRate: Int
        let samples: Int
        let length: Int

        init?(_ bytes: UnsafeRawBufferPointer, at index: Int) {
            guard index >= 0, index + 4 <= bytes.count, bytes[index] == 0xFF, bytes[index + 1] & 0xE0 == 0xE0 else { return nil }
            let version = Int(bytes[index + 1] >> 3 & 3), layer = Int(bytes[index + 1] >> 1 & 3), third = bytes[index + 2]
            guard version != 1, layer != 0, third & 0x0C != 0x0C else { return nil }
            let table = version == 3
                ? (layer == 3 ? bitrateV1L1 : layer == 2 ? bitrateV1L2 : bitrateV1L3)
                : (layer == 3 ? bitrateV2L1 : bitrateV2L23)
            bitrate = table[Int(third >> 4)]
            sampleRate = sampleRateTable[version][Int(third >> 2 & 3)]
            guard bitrate > 0, sampleRate > 0 else { return nil }
            let padding = Int(third >> 1 & 1)
            samples = layer == 3 ? 384 : layer == 1 && version != 3 ? 576 : 1152
            length = layer == 3 ? (12_000 * bitrate / sampleRate + padding) * 4 : samples / 8 * 1_000 * bitrate / sampleRate + padding
            kind = UInt16(bytes[index + 1] & 0x1E) << 8 | UInt16(third & 0x0C)
        }
    }

    // MARK: - Raw Extended Frame Inspection (Mp3tag / foobar2000 Inspector)

    public static func inspectMP3RawFrames(data: Data) -> [RawTagFrame] {
        var frames: [RawTagFrame] = []
        var audioEnd = data.count

        // 1. Stacked leading ID3v2 headers
        var leadPos = 0
        while leadPos + 10 <= data.count,
              data[leadPos] == 0x49,
              data[leadPos + 1] == 0x44,
              data[leadPos + 2] == 0x33 {
            let flags = data[leadPos + 5]
            let syncSize = ((UInt32(data[leadPos + 6]) & 0x7F) << 21)
                | ((UInt32(data[leadPos + 7]) & 0x7F) << 14)
                | ((UInt32(data[leadPos + 8]) & 0x7F) << 7)
                | (UInt32(data[leadPos + 9]) & 0x7F)
            let hasFooter = (flags & 0x10) != 0
            let totalTagSize = 10 + Int(syncSize) + (hasFooter ? 10 : 0)
            let next = min(data.count, leadPos + totalTagSize)
            frames.append(contentsOf: inspectID3v2RawFrames(data: Data(data[leadPos..<next])))
            if next <= leadPos { break }
            leadPos = next
        }

        // 2. Trailing ID3v1
        var v1Frames: [RawTagFrame] = []
        if data.count >= 128 {
            let tailStart = data.count - 128
            if APEv2Codec.endsWithID3v1(data, at: data.count) {
                v1Frames = inspectID3v1RawFrames(data: Data(data[tailStart..<data.count]))
                audioEnd = tailStart
            }
        }

        // 3. Trailing APEv2 before ID3v1 or at EOF
        if let apeSpan = APEv2Codec.findTagRange(in: data, searchEnd: audioEnd) {
            frames.append(contentsOf: APEv2Codec.inspectTagRange(in: data, range: apeSpan))
        }

        frames.append(contentsOf: v1Frames)
        return frames
    }

    public static func inspectID3v1RawFrames(data: Data) -> [RawTagFrame] {
        guard data.count >= 128, data[0] == 0x54, data[1] == 0x41, data[2] == 0x47 else {
            return []
        }

        func readTrimmed(_ start: Int, _ len: Int) -> String {
            let slice = data[start..<(start + len)]
            let trimmedBytes = slice.prefix { $0 != 0 }
            let str = String(bytes: trimmedBytes, encoding: .isoLatin1) ?? ""
            return str.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var result: [RawTagFrame] = []
        let title = readTrimmed(3, 30)
        if !title.isEmpty {
            result.append(RawTagFrame(container: .id3v1, frameID: "TITLE", value: title, byteSize: 30))
        }
        let artist = readTrimmed(33, 30)
        if !artist.isEmpty {
            result.append(RawTagFrame(container: .id3v1, frameID: "ARTIST", value: artist, byteSize: 30))
        }
        let album = readTrimmed(63, 30)
        if !album.isEmpty {
            result.append(RawTagFrame(container: .id3v1, frameID: "ALBUM", value: album, byteSize: 30))
        }
        let yearStr = readTrimmed(93, 4)
        if !yearStr.isEmpty {
            result.append(RawTagFrame(container: .id3v1, frameID: "YEAR", value: yearStr, byteSize: 4))
        }
        let isV11 = data[125] == 0 && data[126] != 0
        let comment = isV11 ? readTrimmed(97, 28) : readTrimmed(97, 30)
        if !comment.isEmpty {
            result.append(RawTagFrame(container: .id3v1, frameID: "COMMENT", value: comment, byteSize: isV11 ? 28 : 30))
        }
        if isV11 && data[126] > 0 {
            result.append(RawTagFrame(container: .id3v1, frameID: "TRACK", value: "\(data[126])", byteSize: 1))
        }
        let genreIdx = Int(data[127])
        if genreIdx < id3v1Genres.count {
            result.append(RawTagFrame(container: .id3v1, frameID: "GENRE", value: id3v1Genres[genreIdx], byteSize: 1))
        }
        return result
    }

    public static func inspectID3v2RawFrames(
        data: Data,
        containerOverride: TagContainerType? = nil
    ) -> [RawTagFrame] {
        guard data.count >= 10,
              data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 else {
            return []
        }

        let majorVersion = data[3]
        let flags = data[5]
        let tagUnsync = (flags & 0x80) != 0
        let hasExtHeader = (flags & 0x40) != 0
        let container: TagContainerType = containerOverride ?? (majorVersion == 4 ? .id3v24 : .id3v23)

        let declaredBodySize = Int(
            ((UInt32(data[6]) & 0x7F) << 21)
            | ((UInt32(data[7]) & 0x7F) << 14)
            | ((UInt32(data[8]) & 0x7F) << 7)
            | (UInt32(data[9]) & 0x7F)
        )
        let bodyEnd = min(data.count, 10 + declaredBodySize)
        var body = Data(data[10..<bodyEnd])

        if tagUnsync && majorVersion <= 3 {
            body = removeUnsynchronization(body)
        }

        var offset = 0
        if hasExtHeader && offset + 4 <= body.count {
            if majorVersion == 4 {
                let extSize = Int(readSyncsafe32(body, at: offset))
                offset += max(6, extSize)
            } else if majorVersion == 3 {
                let extSize = Int(readUInt32BE(body, at: offset))
                offset += 4 + extSize
            }
        }

        let isV22 = (majorVersion == 2)
        let headerSize = isV22 ? 6 : 10
        var frames: [RawTagFrame] = []

        while offset + headerSize <= body.count {
            if body[offset] == 0x00 { break }

            let rawFrameID: String
            let mappedFrameID: String
            let frameSize: Int
            var frameFlags: UInt16 = 0

            if isV22 {
                rawFrameID = String(decoding: body[offset..<(offset + 3)], as: UTF8.self)
                mappedFrameID = mapV22FrameID(rawFrameID)
                frameSize = Int((UInt32(body[offset + 3]) << 16) | (UInt32(body[offset + 4]) << 8) | UInt32(body[offset + 5]))
                offset += 6
            } else {
                rawFrameID = String(decoding: body[offset..<(offset + 4)], as: UTF8.self)
                mappedFrameID = rawFrameID
                guard rawFrameID.unicodeScalars.allSatisfy({
                    ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x30 && $0.value <= 0x39)
                }) else {
                    break
                }
                if majorVersion == 4 {
                    frameSize = resolveID3v24FrameSize(in: body, headerOffset: offset)
                } else {
                    frameSize = resolveID3v23FrameSize(in: body, headerOffset: offset)
                }
                frameFlags = (UInt16(body[offset + 8]) << 8) | UInt16(body[offset + 9])
                offset += 10
            }

            guard frameSize >= 0 else { break }
            if frameSize == 0 { continue }
            let (frameEnd, frameOverflow) = offset.addingReportingOverflow(frameSize)
            guard !frameOverflow && frameEnd <= body.count else { break }
            let storedByteSize = headerSize + frameSize
            var payload = Data(body[offset..<frameEnd])
            offset = frameEnd

            if majorVersion == 4 {
                let hasGroupID = (frameFlags & 0x0040) != 0
                let frameCompressed = (frameFlags & 0x0008) != 0
                let frameEncrypted = (frameFlags & 0x0004) != 0
                let frameUnsync = (frameFlags & 0x0002) != 0
                let hasDataLengthIndicator = (frameFlags & 0x0001) != 0
                if frameCompressed || frameEncrypted {
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: rawFrameID,
                        description: frameEncrypted ? "encrypted" : "compressed",
                        value: "<binary \(payload.count) bytes>",
                        byteSize: storedByteSize
                    ))
                    continue
                }
                if tagUnsync || frameUnsync {
                    payload = removeUnsynchronization(payload)
                }
                if hasGroupID && payload.count >= 1 {
                    payload = Data(payload.dropFirst(1))
                }
                if hasDataLengthIndicator && payload.count >= 4 {
                    payload = Data(payload.dropFirst(4))
                }
            } else if majorVersion == 3 {
                let frameCompressed = (frameFlags & 0x0080) != 0
                let frameEncrypted = (frameFlags & 0x0040) != 0
                let hasGroupID = (frameFlags & 0x0020) != 0
                if frameCompressed || frameEncrypted {
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: rawFrameID,
                        description: frameEncrypted ? "encrypted" : "compressed",
                        value: "<binary \(payload.count) bytes>",
                        byteSize: storedByteSize
                    ))
                    continue
                }
                if hasGroupID && payload.count >= 1 {
                    payload = Data(payload.dropFirst(1))
                }
            }

            switch mappedFrameID {
            case "TXXX":
                if let (desc, values) = decodeTXXXFrame(payload, majorVersion: majorVersion) {
                    let displayID = desc.isEmpty ? "TXXX" : "TXXX:\(desc)"
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: displayID,
                        description: desc,
                        value: values.joined(separator: "; "),
                        byteSize: storedByteSize
                    ))
                }
            case "WXXX":
                if payload.count >= 2 {
                    let enc = payload[0]
                    let (desc, rest) = splitFirstNullTerminated(Data(payload.dropFirst()), encoding: enc)
                    let urlStr = String(data: rest, encoding: .isoLatin1) ?? String(decoding: rest, as: UTF8.self)
                    let displayID = desc.isEmpty ? "WXXX" : "WXXX:\(desc)"
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: displayID,
                        description: desc,
                        value: urlStr.trimmingCharacters(in: CharacterSet(charactersIn: "\0 \r\n")),
                        byteSize: storedByteSize
                    ))
                }
            case "COMM", "USLT":
                if let (desc, text) = decodeCOMMOrUSLT(payload) {
                    let lang = payload.count >= 4 ? String(decoding: payload[1..<4], as: UTF8.self) : ""
                    let fullDesc = desc.isEmpty ? lang : (lang.isEmpty ? desc : "\(lang):\(desc)")
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: mappedFrameID,
                        description: fullDesc,
                        value: text,
                        byteSize: storedByteSize
                    ))
                }
            case "SYLT":
                let lang = payload.count >= 4 ? String(decoding: payload[1..<4], as: UTF8.self) : ""
                let lrc = decodeSYLTFrame(payload) ?? "<binary \(payload.count) bytes>"
                frames.append(RawTagFrame(
                    container: container,
                    frameID: "SYLT",
                    description: lang,
                    value: lrc,
                    byteSize: storedByteSize
                ))
            case "APIC":
                if let art = decodeAPICFrame(payload, isV22: isV22) {
                    let desc = art.description.isEmpty ? art.kind.rawValue : art.description
                    let summary = "\(art.mimeType) (\(art.width)x\(art.height), \(art.data.count) bytes)"
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: "APIC",
                        description: desc,
                        value: summary,
                        byteSize: storedByteSize
                    ))
                } else {
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: "APIC",
                        value: "<picture \(payload.count) bytes>",
                        byteSize: storedByteSize
                    ))
                }
            case "POPM":
                let email: String
                if let nulIdx = payload.firstIndex(of: 0x00) {
                    email = String(data: payload[payload.startIndex..<nulIdx], encoding: .isoLatin1) ?? ""
                } else {
                    email = ""
                }
                if let (rating, count) = decodePOPMFrame(payload) {
                    let val = count.map { "rating=\(rating), count=\($0)" } ?? "rating=\(rating)"
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: "POPM",
                        description: email,
                        value: val,
                        byteSize: storedByteSize
                    ))
                }
            case "PCNT":
                let countStr = decodeBigEndianVariableInt(payload).map(String.init) ?? "<binary \(payload.count) bytes>"
                frames.append(RawTagFrame(
                    container: container,
                    frameID: "PCNT",
                    value: countStr,
                    byteSize: storedByteSize
                ))
            case "PRIV":
                if let nulIdx = payload.firstIndex(of: 0x00) {
                    let owner = String(data: payload[payload.startIndex..<nulIdx], encoding: .isoLatin1) ?? ""
                    let binCount = payload.distance(from: payload.index(after: nulIdx), to: payload.endIndex)
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: "PRIV",
                        description: owner,
                        value: "<binary \(binCount) bytes>",
                        byteSize: storedByteSize
                    ))
                } else {
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: "PRIV",
                        value: "<binary \(payload.count) bytes>",
                        byteSize: storedByteSize
                    ))
                }
            default:
                if mappedFrameID.hasPrefix("T") {
                    let vals = decodeTextFrame(payload, majorVersion: majorVersion, splitSemicolon: false)
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: rawFrameID,
                        value: vals.joined(separator: "; "),
                        byteSize: storedByteSize
                    ))
                } else if mappedFrameID.hasPrefix("W") {
                    let urlStr = (String(data: payload, encoding: .isoLatin1) ?? String(decoding: payload, as: UTF8.self))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\0 \r\n"))
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: rawFrameID,
                        value: urlStr,
                        byteSize: storedByteSize
                    ))
                } else {
                    frames.append(RawTagFrame(
                        container: container,
                        frameID: rawFrameID,
                        value: "<binary \(payload.count) bytes>",
                        byteSize: storedByteSize
                    ))
                }
            }
        }

        return frames
    }
}

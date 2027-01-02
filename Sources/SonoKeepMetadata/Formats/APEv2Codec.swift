import Foundation
import SonoKeepCore

public enum APEv2Codec {

    public struct APEItem: Sendable {
        public var key: String
        public var isBinary: Bool
        public var rawValue: Data

        public var textValues: [String] {
            guard !isBinary else { return [] }
            let raw = String(decoding: rawValue, as: UTF8.self)
            return raw.split(separator: "\0").map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
        }
    }

    public struct ParsedAPETag: Sendable {
        public var items: [APEItem]
        public var range: Range<Int>
    }

    private static let apePreamble = Data("APETAGEX".utf8)

    private static let wavpackSampleRates: [Int] = [
        6000, 8000, 9600, 11025, 12000, 16000, 22050, 24000,
        32000, 44100, 48000, 64000, 88200, 96000, 192000, 0
    ]

    // MARK: - Locate & Parse APEv2 Tag Block

    /// Searches for a trailing APEv2 footer ending at `searchEnd` (typically file EOF or before ID3v1).
    public static func findTagRange(in data: Data, searchEnd: Int? = nil) -> Range<Int>? {
        let end = min(data.count, searchEnd ?? data.count)
        guard end >= 32 else { return nil }
        let footerStart = end - 32
        guard data[footerStart..<(footerStart + 8)] == apePreamble else { return nil }

        let version = readUInt32LE(data, at: footerStart + 8)
        guard version == 2000 || version == 1000 else { return nil }

        let tagSize = Int(readUInt32LE(data, at: footerStart + 12)) // items + footer (excludes 32-byte header)
        let flags = readUInt32LE(data, at: footerStart + 20)
        let hasHeader = (flags & 0x80000000) != 0

        guard tagSize >= 32 else { return nil }
        let totalSize = tagSize + (hasHeader ? 32 : 0)
        let tagStart = end - totalSize
        guard tagStart >= 0 else { return nil }

        // If header bit is set, verify preamble at tagStart (tolerate missing header gracefully)
        if hasHeader && data[tagStart..<(tagStart + 8)] != apePreamble {
            let noHeaderStart = end - tagSize
            guard noHeaderStart >= 0 else { return nil }
            return noHeaderStart..<end
        }
        return tagStart..<end
    }

    public static func readTagBytes(in data: Data, range: Range<Int>) throws -> ParsedAPETag {
        ParsedAPETag(items: try storedItems(in: data, range: range).map { $0.item }, range: range)
    }

    /// Items together with their stored bytes (size, flags, key and value).
    private static func storedItems(in data: Data, range: Range<Int>) throws -> [(item: APEItem, bytes: Data)] {
        guard range.count >= 32 else {
            throw SonoKeepError.tagParseFailure("APEv2 tag shorter than 32 bytes")
        }
        let footerStart = range.upperBound - 32
        guard data[footerStart..<(footerStart + 8)] == apePreamble else {
            throw SonoKeepError.tagParseFailure("Missing APETAGEX footer")
        }
        let itemCount = Int(readUInt32LE(data, at: footerStart + 16))
        let flags = readUInt32LE(data, at: footerStart + 20)
        let hasHeader = (flags & 0x80000000) != 0 &&
            range.lowerBound + 32 <= footerStart &&
            data[range.lowerBound..<(range.lowerBound + 8)] == apePreamble

        var offset = hasHeader ? (range.lowerBound + 32) : range.lowerBound
        var items: [(item: APEItem, bytes: Data)] = []

        for _ in 0..<min(itemCount, 10_000) {
            guard offset + 8 <= footerStart else { break }
            let itemStart = offset
            let valueLen = Int(readUInt32LE(data, at: offset))
            let itemFlags = readUInt32LE(data, at: offset + 4)
            offset += 8

            guard let nulIdx = data[offset..<footerStart].firstIndex(of: 0x00) else { break }
            let key = String(decoding: data[offset..<nulIdx], as: UTF8.self)
            offset = nulIdx + 1

            guard offset + valueLen <= footerStart else { break }
            let valData = Data(data[offset..<(offset + valueLen)])
            offset += valueLen

            let isBinary = ((itemFlags >> 1) & 0x03) == 1
            items.append((APEItem(key: key, isBinary: isBinary, rawValue: valData), Data(data[itemStart..<offset])))
        }

        return items
    }

    // MARK: - Read WavPack (.wv)

    /// Rates outside WavPack's short list (176.4 kHz, for one) and surround channel counts are kept in
    /// small records inside the first block instead of its header.
    /// DSD music has a record too: the listed rate times this factor is its number of bytes in a second.
    private static func wavpackBlockDetails(in data: Data) -> (sampleRate: Int?, channels: Int?, dsdFactor: Int) {
        var sampleRate: Int?
        var channels: Int?
        var dsdFactor = 1
        let blockEnd = min(data.count, 8 + Int(readUInt32LE(data, at: 4)))
        var position = 32
        while position + 2 <= blockEnd {
            let id = data[position]
            let isLarge = (id & 0x80) != 0
            guard position + (isLarge ? 4 : 2) <= blockEnd else { break }
            var length = Int(data[position + 1])
            position += 2
            if isLarge {
                length |= Int(data[position]) << 8 | Int(data[position + 1]) << 16
                position += 2
            }
            length *= 2
            guard length <= blockEnd - position else { break }
            let used = (id & 0x40) != 0 && length > 0 ? length - 1 : length
            switch id & 0x3F {
            case 0x27 where (1...4).contains(used):
                let rate = (0..<used).reduce(0) { $0 | Int(data[position + $1]) << (8 * $1) }
                if (1...16_777_215).contains(rate) { sampleRate = rate }
            case 0x0D where (1...7).contains(used):
                let count = Int(data[position]) | (used >= 6 ? Int(data[position + 5] & 0x0F) << 8 : 0)
                if (1...32).contains(count) { channels = count }
            case 0x0E where used >= 1 && data[position] < 8:
                dsdFactor = 1 << Int(data[position])
            default:
                break
            }
            position += length
        }
        return (sampleRate, channels, dsdFactor)
    }

    /// How much of the end `samplesUpToLastBlock` looks at.
    static let lastBlockSearch = 1024 * 1024

    /// Whether an ID3v1 tag ends at `end`. Where an APEv2 tag ends there, the letters "TAG" 128 bytes before are a part of its
    /// text, as in "VINTAGE".
    static func endsWithID3v1(_ data: Data, at end: Int) -> Bool {
        guard end >= 128, data[end - 128] == 0x54, data[end - 127] == 0x41, data[end - 126] == 0x47 else { return false }
        return !data[(end - 32)..<(end - 24)].elementsEqual("APETAGEX".utf8)
    }

    /// Where the tags at the end begin.
    static func soundEnd(in data: Data) -> Int {
        var end = data.count
        if endsWithID3v1(data, at: end) { end -= 128 }
        return findTagRange(in: data, searchEnd: end)?.lowerBound ?? end
    }

    /// The length of a WavPack file whose first block does not know it, as programs write it that send the music on
    /// through a pipe. The last block knows its place in the song. 0 when there is none.
    private static func samplesUpToLastBlock(in data: Data) -> UInt64 {
        let end = soundEnd(in: data)
        var start = end - 32
        while start >= 0, start >= end - lastBlockSearch {
            // "wvpk", the version, and samples: blocks without them hold only a checksum.
            if data[start] == 0x77, data[start + 1] == 0x76, data[start + 2] == 0x70, data[start + 3] == 0x6B,
               data[start + 8] == data[8], data[start + 9] == data[9], start + 8 + Int(readUInt32LE(data, at: start + 4)) <= end {
                let samples = UInt64(readUInt32LE(data, at: start + 20))
                if samples > 0, samples <= 1 << 24 {
                    func place(_ block: Int) -> UInt64 {
                        UInt64(readUInt32LE(data, at: block + 16)) | (data[9] >= 4 && data[8] >= 0x10 ? UInt64(data[block + 10]) << 32 : 0)
                    }
                    let first = place(0), last = place(start)
                    return last >= first ? last - first + samples : 0
                }
            }
            start -= 1
        }
        return 0
    }

    public static func readWavPack(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        guard data.count >= 32, String(decoding: data[0..<4], as: UTF8.self) == "wvpk" else {
            throw SonoKeepError.corruptFile("Invalid WavPack file: missing wvpk header")
        }

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .wavpack,
            codecName: "WavPack",
            isLossless: true
        )
        var artworks: [EmbeddedArtwork] = []

        let version = UInt16(data[8]) | (UInt16(data[9]) << 8)
        let totalSamplesLow = UInt64(readUInt32LE(data, at: 12))
        let totalSamplesHigh: UInt64 = (version >= 0x0410) ? UInt64(data[11]) : 0
        var totalSamples = (totalSamplesLow == 0xFFFFFFFF) ? 0 : ((totalSamplesHigh << 32) | totalSamplesLow)
        if totalSamples == 0 { totalSamples = samplesUpToLastBlock(in: data) }
        let flags = readUInt32LE(data, at: 24)

        let bytesPerSample = Int((flags & 0x03) + 1)
        let isMono = (flags & 0x04) != 0
        let isHybrid = (flags & 0x08) != 0
        let srIdx = Int((flags >> 23) & 0x0F)
        let isDSD = (flags & 0x80000000) != 0
        let isFloat = (flags & 0x80) != 0
        let details = wavpackBlockDetails(in: data)

        track.bitDepth = isDSD ? 1 : (isFloat ? 32 : bytesPerSample * 8)
        track.channels = details.channels ?? (isMono ? 1 : 2)
        track.isLossless = !isHybrid
        if isHybrid { track.codecName = Track.lossyWavPackCodecName }
        let listedRate = (srIdx < wavpackSampleRates.count && wavpackSampleRates[srIdx] > 0) ? wavpackSampleRates[srIdx] : 44100
        let baseSR = (details.sampleRate ?? listedRate) * (isDSD ? details.dsdFactor : 1)
        track.sampleRate = isDSD ? (baseSR * 8) : baseSR
        track.isHiRes = track.isLossless && (track.sampleRate > 48000 || track.bitDepth > 16 || isDSD)

        if baseSR > 0 && totalSamples > 0 {
            track.durationSeconds = Double(totalSamples) / Double(baseSR)
            if track.durationSeconds > 0 {
                track.bitrateKbps = Int(clamped: (Double(data.count) * 8.0 / track.durationSeconds / 1000.0).rounded())
            }
        }

        // Check trailing ID3v1 or APEv2
        var searchEnd = data.count
        if endsWithID3v1(data, at: searchEnd) {
            ID3TagCodec.parseID3v1(data: Data(data[(searchEnd - 128)..<searchEnd]), into: &track)
            track.tagTypes.append(.id3v1)
            searchEnd -= 128
        }
        if let span = findTagRange(in: data, searchEnd: searchEnd),
           let parsed = try? readTagBytes(in: data, range: span) {
            applyTagItems(parsed.items, artworks: &artworks, to: &track)
            track.tagTypes.append(.apev2)
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    // MARK: - Read Monkey's Audio (.ape)

    public static func readMonkeysAudio(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        guard data.count >= 32, String(decoding: data[0..<4], as: UTF8.self) == "MAC " else {
            throw SonoKeepError.corruptFile("Invalid Monkey's Audio file: missing MAC header")
        }

        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .ape,
            codecName: "Monkey's Audio",
            isLossless: true
        )
        var artworks: [EmbeddedArtwork] = []

        let version = UInt16(data[4]) | (UInt16(data[5]) << 8)
        if version >= 3980 && data.count >= 76 {
            let descBytes = Int(readUInt32LE(data, at: 8))
            if descBytes >= 52 && descBytes + 24 <= data.count {
                let blocksPerFrame = UInt64(readUInt32LE(data, at: descBytes + 4))
                let finalFrameBlocks = UInt64(readUInt32LE(data, at: descBytes + 8))
                let totalFrames = UInt64(readUInt32LE(data, at: descBytes + 12))
                let bitsPerSample = Int(UInt16(data[descBytes + 16]) | (UInt16(data[descBytes + 17]) << 8))
                let channels = Int(UInt16(data[descBytes + 18]) | (UInt16(data[descBytes + 19]) << 8))
                let sampleRate = Int(readUInt32LE(data, at: descBytes + 20))

                if bitsPerSample > 0 { track.bitDepth = bitsPerSample }
                if channels > 0 { track.channels = channels }
                if sampleRate > 0 { track.sampleRate = sampleRate }
                if totalFrames > 0 && sampleRate > 0 {
                    let totalBlocks = (totalFrames - 1) * blocksPerFrame + finalFrameBlocks
                    track.durationSeconds = Double(totalBlocks) / Double(sampleRate)
                }
            }
        } else {
            let compressionLevel = UInt16(data[6]) | (UInt16(data[7]) << 8)
            let formatFlags = UInt16(data[8]) | (UInt16(data[9]) << 8)
            let channels = Int(UInt16(data[10]) | (UInt16(data[11]) << 8))
            let sampleRate = Int(readUInt32LE(data, at: 12))
            let totalFrames = UInt64(readUInt32LE(data, at: 24))
            let finalFrameBlocks = UInt64(readUInt32LE(data, at: 28))

            let bits = (formatFlags & 0x01) != 0 ? 8 : ((formatFlags & 0x08) != 0 ? 24 : 16)
            let blocksPerFrame: UInt64
            if version >= 3950 {
                blocksPerFrame = 294912
            } else if version >= 3900 || (version >= 3800 && compressionLevel == 4000) {
                blocksPerFrame = 73728
            } else {
                blocksPerFrame = 9216
            }
            track.bitDepth = bits
            if channels > 0 { track.channels = channels }
            if sampleRate > 0 { track.sampleRate = sampleRate }
            if totalFrames > 0 && sampleRate > 0 {
                let totalBlocks = (totalFrames - 1) * blocksPerFrame + finalFrameBlocks
                track.durationSeconds = Double(totalBlocks) / Double(sampleRate)
            }
        }

        track.isHiRes = track.sampleRate > 48000 || track.bitDepth > 16
        if track.durationSeconds > 0 {
            track.bitrateKbps = Int(clamped: (Double(data.count) * 8.0 / track.durationSeconds / 1000.0).rounded())
        }

        // Trailing APEv2
        var searchEnd = data.count
        if endsWithID3v1(data, at: searchEnd) {
            ID3TagCodec.parseID3v1(data: Data(data[(searchEnd - 128)..<searchEnd]), into: &track)
            track.tagTypes.append(.id3v1)
            searchEnd -= 128
        }
        if let span = findTagRange(in: data, searchEnd: searchEnd),
           let parsed = try? readTagBytes(in: data, range: span) {
            applyTagItems(parsed.items, artworks: &artworks, to: &track)
            track.tagTypes.append(.apev2)
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    /// Locates the start of trailing APEv2 and/or ID3v1 tags (for compact tag-region rollback).
    internal static func locateTrailingTagStart(in data: Data) -> Int {
        var end = data.count
        if endsWithID3v1(data, at: end) {
            end -= 128
        }
        if let span = findTagRange(in: data, searchEnd: end) {
            end = span.lowerBound
        }
        return end
    }

    // MARK: - Write APEv2 (for WavPack, Monkey's Audio, or MP3 APEv2)

    public static func writeAPEv2(
        originalData: Data,
        track: Track,
        artworks: [EmbeddedArtwork]
    ) -> Data {
        // A trailing ID3v1 tag follows the edit too, so cleared/edited fields cannot come back from it on reread.
        var audioEnd = originalData.count
        var trailingID3v1 = Data()
        var previous: (track: Track, artworks: [EmbeddedArtwork])? = nil
        if endsWithID3v1(originalData, at: audioEnd) {
            audioEnd -= 128
            let url = URL(fileURLWithPath: track.filePath)
            previous = (try? readWavPack(data: originalData, url: url)) ?? (try? readMonkeysAudio(data: originalData, url: url))
            trailingID3v1 = ID3TagCodec.updatedID3v1(
                existing: Data(originalData[audioEnd...]),
                previous: previous?.track,
                track: track
            )
        }

        let newTag: Data
        if let existingSpan = findTagRange(in: originalData, searchEnd: audioEnd) {
            newTag = updateTag(
                in: originalData,
                range: existingSpan,
                previous: previous,
                track: track,
                artworks: artworks
            )
            audioEnd = existingSpan.lowerBound
        } else {
            newTag = buildAPEv2Tag(from: track, artworks: artworks)
        }

        var out = Data(capacity: audioEnd + newTag.count + trailingID3v1.count)
        out.append(originalData[0..<audioEnd])
        out.append(newTag)
        out.append(trailingID3v1)
        return out
    }

    // MARK: - Updating an Existing Tag

    /// Names the Track field an item key belongs to. Keys that share a field share a name.
    private static func fieldGroup(forKey key: String) -> String {
        let upperKey = key.uppercased()
        if upperKey.hasPrefix("COVER ART") { return "COVER ART" }
        switch upperKey {
        case "ALBUM ARTIST": return "ALBUMARTIST"
        case "MOVEMENTNAME": return "MOVEMENT"
        case "MOVEMENTTOTAL": return "MOVEMENTNUMBER"
        case "DATE": return "YEAR"
        case "CATALOG": return "CATALOGNUMBER"
        case "PUBLISHER": return "LABEL"
        case "KEY": return "INITIALKEY"
        case "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "GENRE", "COMPOSER", "CONDUCTOR", "PERFORMER",
             "ORCHESTRA", "WORK", "MOVEMENT", "MOVEMENTNUMBER", "TRACK", "DISC", "YEAR", "ORIGINALYEAR",
             "COMMENT", "GROUPING", "COPYRIGHT", "ISRC", "BARCODE", "CATALOGNUMBER", "LABEL", "BPM",
             "INITIALKEY", "COMPILATION", "GAPLESS", "TITLESORT", "ARTISTSORT", "ALBUMSORT",
             "ALBUMARTISTSORT", "COMPOSERSORT", "MOOD", "STYLE", "LYRICS", "SYNCEDLYRICS",
             "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_TRACK_PEAK", "REPLAYGAIN_ALBUM_GAIN", "REPLAYGAIN_ALBUM_PEAK",
             "MUSICBRAINZ_RELEASETRACKID", "MUSICBRAINZ_TRACKID", "MUSICBRAINZ_ALBUMID", "MUSICBRAINZ_ARTISTID",
             "DISCOGS_RELEASE_ID", "RATING", "PLAYCOUNT", "SKIPCOUNT", "LOVED":
            return upperKey
        default:
            return "CUSTOM:" + key
        }
    }

    /// Updates a stored APEv2 tag with `track`, leaving every item the edit did not change as it was.
    /// Returns empty data when no item is left. Pass `addsMissing: false` for a tag that only accompanies
    /// a main ID3v2 tag: it then follows the fields it already holds and gains no new ones. `previous` is what
    /// the whole file held before the edit, for files that also store values in another kind of tag.
    internal static func updateTag(
        in data: Data,
        range: Range<Int>,
        previous: (track: Track, artworks: [EmbeddedArtwork])? = nil,
        track: Track,
        artworks: [EmbeddedArtwork],
        addsMissing: Bool = true
    ) -> Data {
        guard let stored = try? storedItems(in: data, range: range) else {
            return addsMissing ? buildAPEv2Tag(from: track, artworks: artworks) : Data()
        }

        var beforeTrack = Track(filePath: "")
        var ignoredArtworks: [EmbeddedArtwork] = []
        applyTagItems(stored.map { $0.item }, artworks: &ignoredArtworks, to: &beforeTrack)

        var original: [TagEntry] = []
        var pictures: [(art: EmbeddedArtwork, key: String, bytes: Data)] = []
        for (item, bytes) in stored {
            var group: String? = fieldGroup(forKey: item.key)
            if group == "COVER ART" {
                var parsed: [EmbeddedArtwork] = []
                var ignoredTrack = Track(filePath: "")
                applyTagItems([item], artworks: &parsed, to: &ignoredTrack)
                if let art = parsed.first {
                    pictures.append((art, item.key, bytes))
                } else {
                    group = nil
                }
            } else if item.isBinary {
                group = nil
            } else if group == "TRACK" || group == "DISC" {
                // Vinyl-style "A1" has no number to show, so no edit can have changed it.
                let newNumber = group == "TRACK" ? track.trackNumber : track.discNumber
                if newNumber == nil, let raw = item.textValues.first, TagParseHelpers.isUnreadableNumber(raw) {
                    group = nil
                }
            }
            original.append(TagEntry(group: group, bytes: bytes))
        }

        func entries(for source: Track) -> [TagEntry] {
            modeledItems(from: source).map { TagEntry(group: fieldGroup(forKey: $0.key), bytes: $0.bytes) }
        }

        // Item keys must stay unique, so new pictures avoid the keys of the ones that stay.
        var kept: [Int: (key: String, bytes: Data)] = [:]
        for (index, art) in artworks.enumerated() {
            if let match = pictures.first(where: { picture in
                picture.art == art && !kept.values.contains { $0.key == picture.key }
            }) {
                kept[index] = (match.key, match.bytes)
            }
        }
        var usedKeys = Set(kept.values.map { $0.key })
        var pictureEntries: [TagEntry] = []
        for (index, art) in artworks.enumerated() {
            if let bytes = kept[index]?.bytes {
                pictureEntries.append(TagEntry(group: "COVER ART", bytes: bytes))
            } else if !art.data.isEmpty {
                let bytes = pictureItem(art, index: index, usedKeys: &usedKeys)
                pictureEntries.append(TagEntry(group: "COVER ART", bytes: bytes))
            }
        }

        let oldPictures = previous?.artworks == artworks
            ? pictureEntries
            : pictures.map { TagEntry(group: "COVER ART", bytes: $0.bytes) }

        let items = TagEntryMerge.merge(
            original: original,
            before: entries(for: previous?.track ?? beforeTrack) + oldPictures,
            after: entries(for: track) + pictureEntries,
            addsMissing: addsMissing
        )
        if items == original.map(\.bytes) {
            return Data(data[range])
        }
        return items.isEmpty ? Data() : assembleTag(items: items)
    }

    // MARK: - Apply & Build APEv2 Items

    public static func applyTagItems(
        _ items: [APEItem],
        artworks: inout [EmbeddedArtwork],
        to track: inout Track
    ) {
        var artists: [String] = []
        var albumArtists: [String] = []
        var genres: [String] = []
        var composers: [String] = []
        var conductors: [String] = []
        var performers: [String] = []
        var moods: [String] = []
        var styles: [String] = []

        for item in items {
            let upperKey = item.key.uppercased()
            if upperKey.hasPrefix("COVER ART") {
                if let nulIdx = item.rawValue.firstIndex(of: 0x00) {
                    let desc = String(decoding: item.rawValue[item.rawValue.startIndex..<nulIdx], as: UTF8.self)
                    let imgData = Data(item.rawValue[item.rawValue.index(after: nulIdx)..<item.rawValue.endIndex])
                    guard !imgData.isEmpty else { continue }
                    let kind: ArtworkKind
                    if upperKey.contains("BACK") {
                        kind = .backCover
                    } else if upperKey.contains("BOOKLET") || upperKey.contains("LEAFLET") {
                        kind = .booklet
                    } else if upperKey.contains("MEDIA") || upperKey.contains("DISC") {
                        kind = .media
                    } else if upperKey.contains("ARTIST") {
                        kind = .artist
                    } else {
                        kind = .frontCover
                    }
                    let info = ImageInspectHelper.dimensionsAndMime(for: imgData)
                    artworks.append(EmbeddedArtwork(
                        kind: kind,
                        mimeType: info.mime,
                        description: desc,
                        width: info.width,
                        height: info.height,
                        data: imgData
                    ))
                }
                continue
            }
            if item.isBinary {
                // Non-cover binary APE items are preserved verbatim on rewrite rather than decoded as cover art or text.
                continue
            }

            let vals = item.textValues
            guard let first = vals.first, !first.isEmpty else { continue }

            switch upperKey {
            case "TITLE": track.title = first
            case "ARTIST": TagParseHelpers.appendUnique(vals, to: &artists)
            case "ALBUM": track.album = first
            case "ALBUM ARTIST", "ALBUMARTIST": TagParseHelpers.appendUnique(vals, to: &albumArtists)
            case "GENRE": TagParseHelpers.appendUnique(vals, to: &genres)
            case "COMPOSER": TagParseHelpers.appendUnique(vals, to: &composers)
            case "CONDUCTOR": TagParseHelpers.appendUnique(vals, to: &conductors)
            case "PERFORMER": TagParseHelpers.appendUnique(vals, to: &performers)
            case "ORCHESTRA": track.orchestra = first
            case "WORK": track.work = first
            case "MOVEMENT", "MOVEMENTNAME": track.movement = first
            case "MOVEMENTNUMBER":
                let (n, t) = TagParseHelpers.parseDiscOrMovementPair(first)
                if let n { track.movementNumber = n }
                if let t { track.movementTotal = t }
            case "MOVEMENTTOTAL":
                if let t = TagParseHelpers.believableDiscOrMovementNumber(Int(first)) { track.movementTotal = t }
            case "TRACK":
                let (n, t) = TagParseHelpers.parseTrackPair(first)
                if let n { track.trackNumber = n }
                if let t { track.trackTotal = t }
            case "DISC":
                let (n, t) = TagParseHelpers.parseDiscOrMovementPair(first)
                if let n { track.discNumber = n }
                if let t { track.discTotal = t }
            case "YEAR", "DATE":
                if let y = TagParseHelpers.parseYear(from: first) {
                    track.releaseDate = first
                    track.year = y
                }
            case "ORIGINALYEAR":
                if let y = TagParseHelpers.parseYear(from: first) { track.originalYear = y }
            case "COMMENT": track.comment = first
            case "GROUPING": track.grouping = first
            case "COPYRIGHT": track.copyright = first
            case "ISRC": track.isrc = first
            case "BARCODE": track.barcode = first
            case "CATALOGNUMBER", "CATALOG": track.catalogNumber = first
            case "LABEL", "PUBLISHER": track.recordLabel = first
            case "BPM":
                if let bpm = TagParseHelpers.believableBPM(first) { track.bpm = bpm }
            case "INITIALKEY", "KEY": track.musicalKey = first
            case "COMPILATION": track.isCompilation = TagParseHelpers.parseBoolFlag(first)
            case "GAPLESS": track.isGapless = TagParseHelpers.parseBoolFlag(first)
            case "TITLESORT": track.sortTitle = first
            case "ARTISTSORT": track.sortArtist = first
            case "ALBUMSORT": track.sortAlbum = first
            case "ALBUMARTISTSORT": track.sortAlbumArtist = first
            case "COMPOSERSORT": track.sortComposer = first
            case "MOOD": TagParseHelpers.appendUnique(vals, to: &moods)
            case "STYLE": TagParseHelpers.appendUnique(vals, to: &styles)
            case "LYRICS": track.lyricsPlain = first
            case "SYNCEDLYRICS": track.lyricsSyncedLRC = first
            case "REPLAYGAIN_TRACK_GAIN":
                if let v = TagParseHelpers.parseReplayGainDb(first) { track.replayGainTrackDb = v }
            case "REPLAYGAIN_TRACK_PEAK":
                if let v = TagParseHelpers.parseReplayGainPeak(first) { track.replayGainTrackPeak = v }
            case "REPLAYGAIN_ALBUM_GAIN":
                if let v = TagParseHelpers.parseReplayGainDb(first) { track.replayGainAlbumDb = v }
            case "REPLAYGAIN_ALBUM_PEAK":
                if let v = TagParseHelpers.parseReplayGainPeak(first) { track.replayGainAlbumPeak = v }
            case "MUSICBRAINZ_RELEASETRACKID": track.musicBrainzTrackID = first
            case "MUSICBRAINZ_TRACKID": track.musicBrainzRecordingID = first
            case "MUSICBRAINZ_ALBUMID": track.musicBrainzReleaseID = first
            case "MUSICBRAINZ_ARTISTID": track.musicBrainzArtistID = first
            case "DISCOGS_RELEASE_ID": track.discogsReleaseID = first
            case "RATING":
                if let r = TagParseHelpers.parseRatingString(first) { track.rating = r }
            case "PLAYCOUNT":
                if let p = TagParseHelpers.believableCount(Int(first)) { track.playCount = p }
            case "SKIPCOUNT":
                if let s = TagParseHelpers.believableCount(Int(first)) { track.skipCount = s }
            case "LOVED":
                track.isLoved = TagParseHelpers.parseBoolFlag(first)
            default:
                var existing = track.customFields[item.key] ?? []
                TagParseHelpers.appendUnique(vals, to: &existing)
                track.customFields[item.key] = existing
            }
        }

        if !artists.isEmpty { track.artists = artists }
        if !albumArtists.isEmpty { track.albumArtists = albumArtists }
        if !genres.isEmpty { track.genres = genres }
        if !composers.isEmpty { track.composers = composers }
        if !conductors.isEmpty { track.conductors = conductors }
        if !performers.isEmpty { track.performers = performers }
        if !moods.isEmpty { track.moods = moods }
        if !styles.isEmpty { track.styles = styles }
    }

    public static func buildAPEv2Tag(
        from track: Track,
        artworks: [EmbeddedArtwork],
        preservedBinaryItems: [APEItem] = []
    ) -> Data {
        var items = modeledItems(from: track).map { $0.bytes }
        var usedKeys: Set<String> = []
        for (index, art) in artworks.enumerated() where !art.data.isEmpty {
            items.append(pictureItem(art, index: index, usedKeys: &usedKeys))
        }
        // Preserved non-cover binary APE items
        for binItem in preservedBinaryItems {
            items.append(encodeItem(key: binItem.key, value: binItem.rawValue, isBinary: true))
        }
        return assembleTag(items: items)
    }

    private static func encodeItem(key: String, value: Data, isBinary: Bool) -> Data {
        var item = Data()
        item.append(BinaryEncode.uint32LE(UInt32(value.count)))
        item.append(BinaryEncode.uint32LE(isBinary ? 0x02 : 0)) // bits 1-2: 0 = UTF-8 text, 1 = binary
        item.append(Data(key.utf8))
        item.append(0x00)
        item.append(value)
        return item
    }

    private static func pictureItem(_ art: EmbeddedArtwork, index: Int, usedKeys: inout Set<String>) -> Data {
        let baseKey: String
        switch art.kind {
        case .frontCover: baseKey = "Cover Art (Front)"
        case .backCover: baseKey = "Cover Art (Back)"
        case .booklet: baseKey = "Cover Art (Booklet)"
        case .media: baseKey = "Cover Art (Media)"
        case .artist: baseKey = "Cover Art (Artist)"
        case .other: baseKey = "Cover Art (Other)"
        }
        var key = baseKey
        var suffix = index + 1
        while usedKeys.contains(key) {
            key = "\(baseKey) \(suffix)"
            suffix += 1
        }
        usedKeys.insert(key)

        let ext = art.mimeType.lowercased().contains("png") ? "png" : "jpg"
        let descName = art.description.isEmpty ? "cover.\(ext)" : art.description
        var valData = Data(descName.utf8)
        valData.append(0x00)
        valData.append(art.data)
        return encodeItem(key: key, value: valData, isBinary: true)
    }

    /// The text items this app writes for `track`, in order.
    private static func modeledItems(from track: Track) -> [(key: String, bytes: Data)] {
        var encodedItems: [(key: String, bytes: Data)] = []

        func addText(_ key: String, _ values: [String]) {
            let cleaned = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !cleaned.isEmpty else { return }
            let value = Data(cleaned.joined(separator: "\0").utf8)
            encodedItems.append((key, encodeItem(key: key, value: value, isBinary: false)))
        }

        func addSingle(_ key: String, _ value: String?) {
            if let value, !value.isEmpty { addText(key, [value]) }
        }

        addSingle("Title", track.title)
        addText("Artist", track.artists)
        addSingle("Album", track.album)
        addText("Album Artist", track.albumArtists)
        addText("Genre", track.genres)
        addText("Composer", track.composers)
        addText("Conductor", track.conductors)
        addText("Performer", track.performers)
        addSingle("Orchestra", track.orchestra)
        addSingle("Work", track.work)
        addSingle("Movement", track.movement)
        if let mn = track.movementNumber {
            addSingle("MovementNumber", track.movementTotal.map { "\(mn)/\($0)" } ?? "\(mn)")
        }
        if let tn = track.trackNumber {
            addSingle("Track", track.trackTotal.map { "\(tn)/\($0)" } ?? "\(tn)")
        }
        if let dn = track.discNumber {
            addSingle("Disc", track.discTotal.map { "\(dn)/\($0)" } ?? "\(dn)")
        }
        if let rd = track.releaseDate, !rd.isEmpty {
            addSingle("Year", rd)
        } else if let y = track.year {
            addSingle("Year", "\(y)")
        }
        if let oy = track.originalYear { addSingle("OriginalYear", "\(oy)") }
        addSingle("Comment", track.comment)
        addSingle("Grouping", track.grouping)
        addSingle("Copyright", track.copyright)
        addSingle("ISRC", track.isrc)
        addSingle("Barcode", track.barcode)
        addSingle("CatalogNumber", track.catalogNumber)
        addSingle("Label", track.recordLabel)
        if let bpm = track.bpm { addSingle("BPM", "\(bpm)") }
        addSingle("InitialKey", track.musicalKey)
        if track.isCompilation { addSingle("Compilation", "1") }
        if track.isGapless { addSingle("Gapless", "1") }

        addSingle("TitleSort", track.sortTitle)
        addSingle("ArtistSort", track.sortArtist)
        addSingle("AlbumSort", track.sortAlbum)
        addSingle("AlbumArtistSort", track.sortAlbumArtist)
        addSingle("ComposerSort", track.sortComposer)

        addText("Mood", track.moods)
        addText("Style", track.styles)
        addSingle("Lyrics", track.lyricsPlain)
        addSingle("SyncedLyrics", track.lyricsSyncedLRC)

        if let v = track.replayGainTrackDb { addSingle("REPLAYGAIN_TRACK_GAIN", TagParseHelpers.formatReplayGainDb(v)) }
        if let v = track.replayGainTrackPeak { addSingle("REPLAYGAIN_TRACK_PEAK", TagParseHelpers.formatReplayGainPeak(v)) }
        if let v = track.replayGainAlbumDb { addSingle("REPLAYGAIN_ALBUM_GAIN", TagParseHelpers.formatReplayGainDb(v)) }
        if let v = track.replayGainAlbumPeak { addSingle("REPLAYGAIN_ALBUM_PEAK", TagParseHelpers.formatReplayGainPeak(v)) }

        addSingle("MUSICBRAINZ_RELEASETRACKID", track.musicBrainzTrackID)
        addSingle("MUSICBRAINZ_TRACKID", track.musicBrainzRecordingID)
        addSingle("MUSICBRAINZ_ALBUMID", track.musicBrainzReleaseID)
        addSingle("MUSICBRAINZ_ARTISTID", track.musicBrainzArtistID)
        addSingle("DISCOGS_RELEASE_ID", track.discogsReleaseID)

        if track.rating > 0 { addSingle("Rating", "\(track.rating)") }
        if track.playCount > 0 { addSingle("PlayCount", "\(track.playCount)") }
        if track.skipCount > 0 { addSingle("SkipCount", "\(track.skipCount)") }
        if track.isLoved { addSingle("Loved", "1") }

        for key in track.customFields.keys.sorted() {
            if let vals = track.customFields[key] {
                addText(key, vals)
            }
        }

        return encodedItems
    }

    private static func assembleTag(items encodedItems: [Data]) -> Data {
        var itemsBlob = Data()
        for item in encodedItems {
            itemsBlob.append(item)
        }

        let itemCount = UInt32(encodedItems.count)
        let tagSize = UInt32(itemsBlob.count + 32) // items + footer

        func buildHeaderOrFooter(isHeader: Bool) -> Data {
            var block = Data(capacity: 32)
            block.append(apePreamble)
            block.append(BinaryEncode.uint32LE(2000)) // APEv2
            block.append(BinaryEncode.uint32LE(tagSize))
            block.append(BinaryEncode.uint32LE(itemCount))
            // Bit 31: contains header (1); Bit 30: contains footer (0); Bit 29: is header (1/0)
            let flags: UInt32 = 0x80000000 | (isHeader ? 0x20000000 : 0x00000000)
            block.append(BinaryEncode.uint32LE(flags))
            block.append(Data(repeating: 0x00, count: 8))
            return block
        }

        var out = Data(capacity: 32 + itemsBlob.count + 32)
        out.append(buildHeaderOrFooter(isHeader: true))
        out.append(itemsBlob)
        out.append(buildHeaderOrFooter(isHeader: false))
        return out
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    // MARK: - Raw Extended Frame Inspection

    public static func inspectRawFrames(in data: Data, searchEnd: Int? = nil) -> [RawTagFrame] {
        var frames: [RawTagFrame] = []
        var end = min(data.count, searchEnd ?? data.count)

        var v1Frames: [RawTagFrame] = []
        if endsWithID3v1(data, at: end) {
            v1Frames = ID3TagCodec.inspectID3v1RawFrames(data: Data(data[(end - 128)..<end]))
            end -= 128
        }

        if let span = findTagRange(in: data, searchEnd: end) {
            frames.append(contentsOf: inspectTagRange(in: data, range: span))
        }
        frames.append(contentsOf: v1Frames)
        return frames
    }

    public static func inspectTagRange(in data: Data, range: Range<Int>) -> [RawTagFrame] {
        guard let parsed = try? readTagBytes(in: data, range: range) else { return [] }
        var frames: [RawTagFrame] = []
        frames.reserveCapacity(parsed.items.count)

        for item in parsed.items {
            let storedBytes = 8 + item.key.utf8.count + 1 + item.rawValue.count
            if item.key.uppercased().hasPrefix("COVER ART") {
                if let nulIdx = item.rawValue.firstIndex(of: 0x00) {
                    let desc = String(decoding: item.rawValue[item.rawValue.startIndex..<nulIdx], as: UTF8.self)
                    let imgData = Data(item.rawValue[item.rawValue.index(after: nulIdx)..<item.rawValue.endIndex])
                    let info = ImageInspectHelper.dimensionsAndMime(for: imgData)
                    let summary = imgData.isEmpty
                        ? "<binary 0 bytes>"
                        : "\(info.mime) (\(info.width)x\(info.height), \(imgData.count) bytes)"
                    frames.append(RawTagFrame(
                        container: .apev2,
                        frameID: item.key,
                        description: desc,
                        value: summary,
                        byteSize: storedBytes
                    ))
                } else {
                    frames.append(RawTagFrame(
                        container: .apev2,
                        frameID: item.key,
                        value: "<binary \(item.rawValue.count) bytes>",
                        byteSize: storedBytes
                    ))
                }
            } else if item.isBinary {
                frames.append(RawTagFrame(
                    container: .apev2,
                    frameID: item.key,
                    value: "<binary \(item.rawValue.count) bytes>",
                    byteSize: storedBytes
                ))
            } else {
                frames.append(RawTagFrame(
                    container: .apev2,
                    frameID: item.key,
                    value: item.textValues.joined(separator: "; "),
                    byteSize: storedBytes
                ))
            }
        }
        return frames
    }
}

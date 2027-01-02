import Foundation
import SonoKeepCore

// MARK: - Reusable Vorbis Comment & FLAC Picture Codec

public enum VorbisCommentCodec {

    public static let defaultVendor = "SonoKeep 1.0"

    /// Parses a standard Vorbis Comment payload (vendor length + vendor + comment count + comments).
    public static func parse(
        data: Data,
        into track: inout Track,
        artworks: inout [EmbeddedArtwork]
    ) throws {
        var reader = BinaryReader(data: data)
        let vendorLen = Int(try reader.readUInt32LE())
        guard vendorLen <= reader.remaining else {
            throw SonoKeepError.tagParseFailure("Invalid Vorbis vendor string length \(vendorLen)")
        }
        _ = try reader.readBytes(vendorLen)

        let count = Int(try reader.readUInt32LE())
        guard count < 100_000 else {
            throw SonoKeepError.tagParseFailure("Unreasonable Vorbis comment count \(count)")
        }

        var artists: [String] = []
        var albumArtists: [String] = []
        var genres: [String] = []
        var composers: [String] = []
        var conductors: [String] = []
        var performers: [String] = []
        var moods: [String] = []
        var styles: [String] = []

        for _ in 0..<count {
            // A damaged list can name more comments than it holds. The ones in front of that are still read.
            guard let itemLen = try? Int(reader.readUInt32LE()), itemLen <= reader.remaining else { break }
            let rawBytes = try reader.readBytes(itemLen)
            let entry = String(decoding: rawBytes, as: UTF8.self)
            guard let eqIdx = entry.firstIndex(of: "=") else { continue }
            let rawKey = String(entry[..<eqIdx])
            let key = rawKey.uppercased()
            let val = String(entry[entry.index(after: eqIdx)...])
            let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)

            switch key {
            case "TITLE":
                if !trimmed.isEmpty { track.title = trimmed }
            case "ARTIST":
                TagParseHelpers.appendUnique(trimmed, to: &artists)
            case "ALBUM":
                if !trimmed.isEmpty { track.album = trimmed }
            case "ALBUMARTIST", "ALBUM ARTIST":
                TagParseHelpers.appendUnique(trimmed, to: &albumArtists)
            case "GENRE":
                TagParseHelpers.appendUnique(trimmed, to: &genres)
            case "COMPOSER":
                TagParseHelpers.appendUnique(trimmed, to: &composers)
            case "CONDUCTOR":
                TagParseHelpers.appendUnique(trimmed, to: &conductors)
            case "PERFORMER":
                TagParseHelpers.appendUnique(trimmed, to: &performers)
            case "ORCHESTRA", "ENSEMBLE":
                if !trimmed.isEmpty { track.orchestra = trimmed }
            case "WORK":
                if !trimmed.isEmpty { track.work = trimmed }
            case "MOVEMENT", "MOVEMENTNAME":
                if !trimmed.isEmpty { track.movement = trimmed }
            case "MOVEMENTNUMBER":
                let (n, total) = TagParseHelpers.parseDiscOrMovementPair(trimmed)
                if let n { track.movementNumber = n }
                if let total { track.movementTotal = total }
            case "MOVEMENTTOTAL":
                if let t = TagParseHelpers.believableDiscOrMovementNumber(Int(trimmed)) { track.movementTotal = t }
            case "TRACKNUMBER":
                let (n, total) = TagParseHelpers.parseTrackPair(trimmed)
                if let n { track.trackNumber = n }
                if let total { track.trackTotal = total }
            case "TRACKTOTAL", "TOTALTRACKS":
                if let t = TagParseHelpers.believableTrackNumber(Int(trimmed)) { track.trackTotal = t }
            case "DISCNUMBER":
                let (n, total) = TagParseHelpers.parseDiscOrMovementPair(trimmed)
                if let n { track.discNumber = n }
                if let total { track.discTotal = total }
            case "DISCTOTAL", "TOTALDISCS":
                if let t = TagParseHelpers.believableDiscOrMovementNumber(Int(trimmed)) { track.discTotal = t }
            case "DATE", "YEAR":
                if !trimmed.isEmpty {
                    if key == "DATE" || track.releaseDate == nil {
                        track.releaseDate = trimmed
                    }
                    if let y = TagParseHelpers.parseYear(from: trimmed) {
                        track.year = y
                    }
                }
            case "ORIGINALDATE", "ORIGINALYEAR":
                if let y = TagParseHelpers.parseYear(from: trimmed) {
                    track.originalYear = y
                }
            case "COMMENT", "DESCRIPTION":
                if !val.isEmpty { track.comment = val }
            case "GROUPING", "CONTENTGROUP":
                if !trimmed.isEmpty { track.grouping = trimmed }
            case "COPYRIGHT":
                if !trimmed.isEmpty { track.copyright = trimmed }
            case "ISRC":
                if !trimmed.isEmpty { track.isrc = trimmed }
            case "BARCODE", "UPC":
                if !trimmed.isEmpty { track.barcode = trimmed }
            case "CATALOGNUMBER":
                if !trimmed.isEmpty { track.catalogNumber = trimmed }
            case "LABEL", "ORGANIZATION", "PUBLISHER":
                if !trimmed.isEmpty { track.recordLabel = trimmed }
            case "BPM", "TEMPO":
                if let bpm = TagParseHelpers.believableBPM(trimmed) { track.bpm = bpm }
            case "INITIALKEY", "KEY":
                if !trimmed.isEmpty { track.musicalKey = trimmed }
            case "COMPILATION":
                track.isCompilation = TagParseHelpers.parseBoolFlag(trimmed)
            case "GAPLESS":
                track.isGapless = TagParseHelpers.parseBoolFlag(trimmed)
            case "TITLESORT":
                if !trimmed.isEmpty { track.sortTitle = trimmed }
            case "ARTISTSORT":
                if !trimmed.isEmpty { track.sortArtist = trimmed }
            case "ALBUMSORT":
                if !trimmed.isEmpty { track.sortAlbum = trimmed }
            case "ALBUMARTISTSORT":
                if !trimmed.isEmpty { track.sortAlbumArtist = trimmed }
            case "COMPOSERSORT":
                if !trimmed.isEmpty { track.sortComposer = trimmed }
            case "MOOD":
                TagParseHelpers.appendUnique(trimmed, to: &moods)
            case "STYLE":
                TagParseHelpers.appendUnique(trimmed, to: &styles)
            case "LYRICS", "UNSYNCEDLYRICS":
                if !val.isEmpty { track.lyricsPlain = val }
            case "SYNCEDLYRICS":
                if !val.isEmpty { track.lyricsSyncedLRC = val }
            case "REPLAYGAIN_TRACK_GAIN":
                if let v = TagParseHelpers.parseReplayGainDb(trimmed) { track.replayGainTrackDb = v }
            case "REPLAYGAIN_TRACK_PEAK":
                if let v = TagParseHelpers.parseReplayGainPeak(trimmed) { track.replayGainTrackPeak = v }
            case "REPLAYGAIN_ALBUM_GAIN":
                if let v = TagParseHelpers.parseReplayGainDb(trimmed) { track.replayGainAlbumDb = v }
            case "REPLAYGAIN_ALBUM_PEAK":
                if let v = TagParseHelpers.parseReplayGainPeak(trimmed) { track.replayGainAlbumPeak = v }
            case "R128_TRACK_GAIN":
                if track.replayGainTrackDb == nil, let q78 = Double(trimmed), q78.isFinite {
                    let db = (q78 / 256.0) + 5.0
                    if (-60.0...60.0).contains(db) { track.replayGainTrackDb = db }
                }
            case "R128_ALBUM_GAIN":
                if track.replayGainAlbumDb == nil, let q78 = Double(trimmed), q78.isFinite {
                    let db = (q78 / 256.0) + 5.0
                    if (-60.0...60.0).contains(db) { track.replayGainAlbumDb = db }
                }
            case "MUSICBRAINZ_RELEASETRACKID":
                if !trimmed.isEmpty { track.musicBrainzTrackID = trimmed }
            case "MUSICBRAINZ_TRACKID", "MUSICBRAINZ_RECORDINGID":
                if !trimmed.isEmpty { track.musicBrainzRecordingID = trimmed }
            case "MUSICBRAINZ_ALBUMID":
                if !trimmed.isEmpty { track.musicBrainzReleaseID = trimmed }
            case "MUSICBRAINZ_ARTISTID":
                if !trimmed.isEmpty { track.musicBrainzArtistID = trimmed }
            case "DISCOGS_RELEASE_ID":
                if !trimmed.isEmpty { track.discogsReleaseID = trimmed }
            case "RATING":
                if let r = TagParseHelpers.parseRatingString(trimmed) { track.rating = r }
            case "FMPS_RATING":
                if let r = TagParseHelpers.parseFMPSRatingString(trimmed) { track.rating = r }
            case "PLAYCOUNT", "PLAY_COUNT", "FMPS_PLAYCOUNT":
                if let p = TagParseHelpers.believableCount(Int(trimmed)) {
                    track.playCount = max(track.playCount, p)
                }
            case "SKIPCOUNT":
                if let s = TagParseHelpers.believableCount(Int(trimmed)) { track.skipCount = s }
            case "LOVED":
                track.isLoved = TagParseHelpers.parseBoolFlag(trimmed)
            case "METADATA_BLOCK_PICTURE":
                if let picBytes = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
                   let art = try? parseFLACPictureBlock(picBytes) {
                    artworks.append(art)
                }
            default:
                if !trimmed.isEmpty {
                    var existing = track.customFields[rawKey] ?? []
                    TagParseHelpers.appendUnique(trimmed, to: &existing)
                    track.customFields[rawKey] = existing
                }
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

    /// Builds a Vorbis Comment payload. When `embedArtworksAsMetadataBlockPicture` is true (Ogg/Opus),
    /// artworks are serialized as base64 `METADATA_BLOCK_PICTURE` comments.
    public static func build(
        from track: Track,
        artworks: [EmbeddedArtwork] = [],
        embedArtworksAsMetadataBlockPicture: Bool = false,
        vendor: String = defaultVendor
    ) -> Data {
        let entries = commentEntries(
            from: track,
            artworks: embedArtworksAsMetadataBlockPicture ? artworks : []
        )
        return serialize(entries: entries.map { Data("\($0.0)=\($0.1)".utf8) }, vendor: vendor)
    }

    /// The comments this app writes for `track`, in order.
    private static func commentEntries(
        from track: Track,
        artworks: [EmbeddedArtwork]
    ) -> [(String, String)] {
        var entries: [(String, String)] = []

        func add(_ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            entries.append((key, value))
        }

        func addAll(_ key: String, _ values: [String]) {
            for v in values {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { entries.append((key, t)) }
            }
        }

        add("TITLE", track.title)
        addAll("ARTIST", track.artists)
        add("ALBUM", track.album)
        addAll("ALBUMARTIST", track.albumArtists)
        addAll("GENRE", track.genres)
        addAll("COMPOSER", track.composers)
        addAll("CONDUCTOR", track.conductors)
        addAll("PERFORMER", track.performers)
        add("ORCHESTRA", track.orchestra)
        add("WORK", track.work)
        add("MOVEMENT", track.movement)
        if let mn = track.movementNumber { add("MOVEMENTNUMBER", "\(mn)") }
        if let mt = track.movementTotal { add("MOVEMENTTOTAL", "\(mt)") }

        if let tn = track.trackNumber { add("TRACKNUMBER", "\(tn)") }
        if let tt = track.trackTotal { add("TRACKTOTAL", "\(tt)") }
        if let dn = track.discNumber { add("DISCNUMBER", "\(dn)") }
        if let dt = track.discTotal { add("DISCTOTAL", "\(dt)") }

        if let rd = track.releaseDate, !rd.isEmpty {
            add("DATE", rd)
        } else if let y = track.year {
            add("DATE", "\(y)")
        }
        if let oy = track.originalYear { add("ORIGINALYEAR", "\(oy)") }

        add("COMMENT", track.comment)
        add("GROUPING", track.grouping)
        add("COPYRIGHT", track.copyright)
        add("ISRC", track.isrc)
        add("BARCODE", track.barcode)
        add("CATALOGNUMBER", track.catalogNumber)
        add("LABEL", track.recordLabel)
        if let bpm = track.bpm { add("BPM", "\(bpm)") }
        add("INITIALKEY", track.musicalKey)
        if track.isCompilation { add("COMPILATION", "1") }
        if track.isGapless { add("GAPLESS", "1") }

        add("TITLESORT", track.sortTitle)
        add("ARTISTSORT", track.sortArtist)
        add("ALBUMSORT", track.sortAlbum)
        add("ALBUMARTISTSORT", track.sortAlbumArtist)
        add("COMPOSERSORT", track.sortComposer)

        addAll("MOOD", track.moods)
        addAll("STYLE", track.styles)

        add("LYRICS", track.lyricsPlain)
        add("SYNCEDLYRICS", track.lyricsSyncedLRC)

        if let v = track.replayGainTrackDb { add("REPLAYGAIN_TRACK_GAIN", TagParseHelpers.formatReplayGainDb(v)) }
        if let v = track.replayGainTrackPeak { add("REPLAYGAIN_TRACK_PEAK", TagParseHelpers.formatReplayGainPeak(v)) }
        if let v = track.replayGainAlbumDb { add("REPLAYGAIN_ALBUM_GAIN", TagParseHelpers.formatReplayGainDb(v)) }
        if let v = track.replayGainAlbumPeak { add("REPLAYGAIN_ALBUM_PEAK", TagParseHelpers.formatReplayGainPeak(v)) }

        add("MUSICBRAINZ_RELEASETRACKID", track.musicBrainzTrackID)
        add("MUSICBRAINZ_TRACKID", track.musicBrainzRecordingID)
        add("MUSICBRAINZ_ALBUMID", track.musicBrainzReleaseID)
        add("MUSICBRAINZ_ARTISTID", track.musicBrainzArtistID)
        add("DISCOGS_RELEASE_ID", track.discogsReleaseID)

        if track.rating > 0 {
            let clamped = min(100, track.rating)
            add("RATING", "\(clamped)")
            add("FMPS_RATING", String(format: "%.2f", Double(clamped) / 100.0))
        }
        if track.playCount > 0 { add("PLAYCOUNT", "\(track.playCount)") }
        if track.skipCount > 0 { add("SKIPCOUNT", "\(track.skipCount)") }
        if track.isLoved { add("LOVED", "1") }

        // Custom fields (sorted keys for determinism)
        for key in track.customFields.keys.sorted() {
            if let vals = track.customFields[key] {
                addAll(key, vals)
            }
        }

        for art in artworks where !art.data.isEmpty {
            let picData = buildFLACPictureBlock(art)
            entries.append(("METADATA_BLOCK_PICTURE", picData.base64EncodedString()))
        }
        return entries
    }

    private static func serialize(entries: [Data], vendor: String) -> Data {
        var out = Data()
        let vendorBytes = Data(vendor.utf8)
        out.append(BinaryEncode.uint32LE(UInt32(vendorBytes.count)))
        out.append(vendorBytes)
        out.append(BinaryEncode.uint32LE(UInt32(entries.count)))
        for line in entries {
            out.append(BinaryEncode.uint32LE(UInt32(line.count)))
            out.append(line)
        }
        return out
    }

    // MARK: - Updating an Existing Comment Block

    /// Splits a comment payload into its stored `KEY=value` lines plus any bytes after the last one.
    private static func rawComments(in data: Data) -> (lines: [Data], trailing: Data)? {
        var reader = BinaryReader(data: data)
        guard let vendorLen = try? Int(reader.readUInt32LE()), vendorLen <= reader.remaining,
              (try? reader.skip(vendorLen)) != nil,
              let count = try? Int(reader.readUInt32LE()), count < 100_000 else {
            return nil
        }
        var lines: [Data] = []
        for _ in 0..<count {
            guard let length = try? Int(reader.readUInt32LE()), length <= reader.remaining,
                  let line = try? reader.readBytes(length) else {
                return (lines, Data())
            }
            lines.append(line)
        }
        return (lines, (try? reader.readBytes(reader.remaining)) ?? Data())
    }

    private static func splitComment(_ line: Data) -> (key: String, value: String)? {
        let entry = String(decoding: line, as: UTF8.self)
        guard let eqIdx = entry.firstIndex(of: "=") else { return nil }
        return (String(entry[..<eqIdx]), String(entry[entry.index(after: eqIdx)...]))
    }

    /// Names the Track field a comment key belongs to. Keys that share a field share a name.
    private static func fieldGroup(forKey rawKey: String) -> String {
        let key = rawKey.uppercased()
        switch key {
        case "ALBUM ARTIST": return "ALBUMARTIST"
        case "ENSEMBLE": return "ORCHESTRA"
        case "MOVEMENTNAME": return "MOVEMENT"
        case "TOTALTRACKS": return "TRACKTOTAL"
        case "TOTALDISCS": return "DISCTOTAL"
        case "YEAR": return "DATE"
        case "ORIGINALDATE": return "ORIGINALYEAR"
        case "DESCRIPTION": return "COMMENT"
        case "CONTENTGROUP": return "GROUPING"
        case "UPC": return "BARCODE"
        case "ORGANIZATION", "PUBLISHER": return "LABEL"
        case "TEMPO": return "BPM"
        case "KEY": return "INITIALKEY"
        case "UNSYNCEDLYRICS": return "LYRICS"
        case "R128_TRACK_GAIN": return "REPLAYGAIN_TRACK_GAIN"
        case "R128_ALBUM_GAIN": return "REPLAYGAIN_ALBUM_GAIN"
        case "MUSICBRAINZ_RECORDINGID": return "MUSICBRAINZ_TRACKID"
        case "FMPS_RATING": return "RATING"
        case "PLAY_COUNT", "FMPS_PLAYCOUNT": return "PLAYCOUNT"
        case "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "GENRE", "COMPOSER", "CONDUCTOR", "PERFORMER",
             "ORCHESTRA", "WORK", "MOVEMENT", "MOVEMENTNUMBER", "MOVEMENTTOTAL",
             "TRACKNUMBER", "TRACKTOTAL", "DISCNUMBER", "DISCTOTAL", "DATE", "ORIGINALYEAR",
             "COMMENT", "GROUPING", "COPYRIGHT", "ISRC", "BARCODE", "CATALOGNUMBER", "LABEL", "BPM",
             "INITIALKEY", "COMPILATION", "GAPLESS", "TITLESORT", "ARTISTSORT", "ALBUMSORT",
             "ALBUMARTISTSORT", "COMPOSERSORT", "MOOD", "STYLE", "LYRICS", "SYNCEDLYRICS",
             "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_TRACK_PEAK", "REPLAYGAIN_ALBUM_GAIN", "REPLAYGAIN_ALBUM_PEAK",
             "MUSICBRAINZ_RELEASETRACKID", "MUSICBRAINZ_TRACKID", "MUSICBRAINZ_ALBUMID", "MUSICBRAINZ_ARTISTID",
             "DISCOGS_RELEASE_ID", "RATING", "PLAYCOUNT", "SKIPCOUNT", "LOVED", "METADATA_BLOCK_PICTURE":
            return key
        default:
            return "CUSTOM:" + rawKey
        }
    }

    /// Updates stored comment payloads with `track`, leaving every comment the edit did not change as it was.
    /// Pictures are handled here only when `embedArtworksAsMetadataBlockPicture` is true (Ogg/Opus).
    internal static func update(
        existing payloads: [Data],
        track: Track,
        artworks: [EmbeddedArtwork] = [],
        embedArtworksAsMetadataBlockPicture: Bool = false,
        vendor: String = defaultVendor
    ) -> Data {
        let lines = payloads.flatMap { rawComments(in: $0)?.lines ?? [] }

        var beforeTrack = Track(filePath: "")
        var ignoredArtworks: [EmbeddedArtwork] = []
        for payload in payloads {
            try? parse(data: payload, into: &beforeTrack, artworks: &ignoredArtworks)
        }

        var original: [TagEntry] = []
        var keyInUse: [String: String] = [:]
        var usedIndex: [String: Int] = [:]
        var storedKeys = Set<String>()
        var pictures: [(art: EmbeddedArtwork, line: Data)] = []

        // "3/12" stores number and total in one comment, so the two then change together.
        var totalsStoredWithNumber: [String: String] = [:]
        for case let (rawKey, value)? in lines.map({ splitComment($0) }) where value.contains("/") {
            switch rawKey.uppercased() {
            case "TRACKNUMBER": totalsStoredWithNumber["TRACKTOTAL"] = "TRACKNUMBER"
            case "DISCNUMBER": totalsStoredWithNumber["DISCTOTAL"] = "DISCNUMBER"
            case "MOVEMENTNUMBER": totalsStoredWithNumber["MOVEMENTTOTAL"] = "MOVEMENTNUMBER"
            default: break
            }
        }
        func group(forKey rawKey: String) -> String {
            let name = fieldGroup(forKey: rawKey)
            return totalsStoredWithNumber[name] ?? name
        }

        for line in lines {
            guard let (rawKey, value) = splitComment(line) else {
                original.append(TagEntry(group: nil, bytes: line))
                continue
            }
            let name = group(forKey: rawKey)
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            var isKept = false
            switch name {
            case "METADATA_BLOCK_PICTURE":
                if let bytes = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
                   let art = try? parseFLACPictureBlock(bytes) {
                    pictures.append((art, line))
                } else {
                    isKept = true
                }
            case "TRACKNUMBER":
                // Vinyl-style "A1" has no number to show, so no edit can have changed it.
                isKept = track.trackNumber == nil && TagParseHelpers.isUnreadableNumber(value)
            case "DISCNUMBER":
                isKept = track.discNumber == nil && TagParseHelpers.isUnreadableNumber(value)
            default:
                break
            }
            if isKept {
                original.append(TagEntry(group: nil, bytes: line))
                continue
            }
            storedKeys.insert(rawKey.uppercased())
            if usedIndex[name] == nil || !trimmed.isEmpty {
                usedIndex[name] = original.count
                keyInUse[name] = rawKey
            }
            original.append(TagEntry(group: name, bytes: line))
        }

        // COMMENT/DESCRIPTION and LABEL/ORGANIZATION/PUBLISHER hold different things in many files.
        // Only the one shown in the app takes the new value.
        for name in ["COMMENT", "LABEL"] {
            for index in original.indices where original[index].group == name && index != usedIndex[name] {
                original[index].isSecondary = true
            }
        }

        func entries(for source: Track) -> [TagEntry] {
            commentEntries(from: source, artworks: []).flatMap { (key, value) -> [TagEntry] in
                let name = group(forKey: key)
                switch name {
                case "COMMENT", "LABEL":
                    return [TagEntry(group: name, bytes: Data("\(keyInUse[name] ?? key)=\(value)".utf8))]
                case "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_ALBUM_GAIN":
                    let isAlbum = name == "REPLAYGAIN_ALBUM_GAIN"
                    let r128Key = isAlbum ? "R128_ALBUM_GAIN" : "R128_TRACK_GAIN"
                    guard storedKeys.contains(r128Key),
                          let gain = isAlbum ? source.replayGainAlbumDb : source.replayGainTrackDb else {
                        return [TagEntry(group: name, bytes: Data("\(key)=\(value)".utf8))]
                    }
                    let q78 = Int(max(-32768, min(32767, ((gain - 5.0) * 256.0).rounded())))
                    var result = [TagEntry(group: name, bytes: Data("\(r128Key)=\(q78)".utf8))]
                    if storedKeys.contains(key) {
                        result.append(TagEntry(group: name, bytes: Data("\(key)=\(value)".utf8)))
                    }
                    return result
                default:
                    return [TagEntry(group: name, bytes: Data("\(key)=\(value)".utf8))]
                }
            }
        }

        var before = entries(for: beforeTrack)
        var after = entries(for: track)
        if embedArtworksAsMetadataBlockPicture {
            let name = "METADATA_BLOCK_PICTURE"
            before += pictures.map { TagEntry(group: name, bytes: $0.line) }
            after += artworks.compactMap { art -> TagEntry? in
                if let kept = pictures.first(where: { $0.art == art }) {
                    return TagEntry(group: name, bytes: kept.line)
                }
                guard !art.data.isEmpty else { return nil }
                let encoded = buildFLACPictureBlock(art).base64EncodedString()
                return TagEntry(group: name, bytes: Data("\(name)=\(encoded)".utf8))
            }
        }

        return serialize(
            entries: TagEntryMerge.merge(
                original: original,
                before: before,
                after: after,
                // FLAC stores pictures in their own blocks, so one found in a comment moves there.
                rewritten: embedArtworksAsMetadataBlockPicture ? [] : ["METADATA_BLOCK_PICTURE"]
            ),
            vendor: vendor
        )
    }

    /// Bytes after the last comment that a rewrite must keep (Opus sets the low bit of the first one, RFC 7845 5.2).
    internal static func opusTrailingData(in payload: Data) -> Data {
        guard let trailing = rawComments(in: payload)?.trailing, let first = trailing.first, first & 1 == 1 else {
            return Data()
        }
        return trailing
    }

    // MARK: - FLAC PICTURE Block (Type 6)

    public static func parseFLACPictureBlock(_ data: Data) throws -> EmbeddedArtwork {
        var reader = BinaryReader(data: data)
        let picType = try reader.readUInt32BE()
        let mimeLen = Int(try reader.readUInt32BE())
        let mime = try reader.readASCII(mimeLen)
        let descLen = Int(try reader.readUInt32BE())
        let descBytes = try reader.readBytes(descLen)
        let desc = String(decoding: descBytes, as: UTF8.self)
        let width = Int(try reader.readUInt32BE())
        let height = Int(try reader.readUInt32BE())
        _ = try reader.readUInt32BE() // colorDepth
        _ = try reader.readUInt32BE() // indexedColors
        let imgLen = Int(try reader.readUInt32BE())
        let imgData = try reader.readBytes(imgLen)

        let info = ImageInspectHelper.dimensionsAndMime(for: imgData, fallbackMime: mime.isEmpty ? "image/jpeg" : mime)
        return EmbeddedArtwork(
            kind: ArtworkKind.from(id3PictureType: UInt8(min(255, picType))),
            mimeType: info.mime,
            description: desc,
            width: width > 0 ? width : info.width,
            height: height > 0 ? height : info.height,
            data: imgData
        )
    }

    public static func buildFLACPictureBlock(_ artwork: EmbeddedArtwork) -> Data {
        let info = ImageInspectHelper.dimensionsAndMime(for: artwork.data, fallbackMime: artwork.mimeType)
        let mime = artwork.mimeType.isEmpty ? info.mime : artwork.mimeType
        let mimeBytes = Data(mime.utf8)
        let descBytes = Data(artwork.description.utf8)
        let w = UInt32(clamping: artwork.width > 0 ? artwork.width : info.width)
        let h = UInt32(clamping: artwork.height > 0 ? artwork.height : info.height)

        var out = Data()
        out.append(BinaryEncode.uint32BE(UInt32(artwork.kind.id3PictureType)))
        out.append(BinaryEncode.uint32BE(UInt32(mimeBytes.count)))
        out.append(mimeBytes)
        out.append(BinaryEncode.uint32BE(UInt32(descBytes.count)))
        out.append(descBytes)
        out.append(BinaryEncode.uint32BE(w))
        out.append(BinaryEncode.uint32BE(h))
        out.append(BinaryEncode.uint32BE(24)) // color depth
        out.append(BinaryEncode.uint32BE(0))  // indexed colors
        out.append(BinaryEncode.uint32BE(UInt32(artwork.data.count)))
        out.append(artwork.data)
        return out
    }

    // MARK: - Raw Extended Frame Inspection

    public static func inspectRawFrames(data: Data) -> [RawTagFrame] {
        var reader = BinaryReader(data: data)
        guard let vendorLen = try? Int(reader.readUInt32LE()),
              vendorLen <= reader.remaining else {
            return []
        }
        _ = try? reader.readBytes(vendorLen)

        guard let count = try? Int(reader.readUInt32LE()), count < 100_000 else {
            return []
        }

        var frames: [RawTagFrame] = []
        frames.reserveCapacity(count)

        for _ in 0..<count {
            guard let itemLen = try? Int(reader.readUInt32LE()),
                  itemLen <= reader.remaining,
                  let rawBytes = try? reader.readBytes(itemLen) else {
                break
            }
            let storedBytes = 4 + itemLen
            let entry = String(decoding: rawBytes, as: UTF8.self)
            guard let eqIdx = entry.firstIndex(of: "=") else {
                frames.append(RawTagFrame(
                    container: .vorbis,
                    frameID: "COMMENT",
                    value: entry,
                    byteSize: storedBytes
                ))
                continue
            }
            let rawKey = String(entry[..<eqIdx])
            let val = String(entry[entry.index(after: eqIdx)...])

            if rawKey.uppercased() == "METADATA_BLOCK_PICTURE" {
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if let picBytes = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters),
                   let art = try? parseFLACPictureBlock(picBytes) {
                    let desc = art.description.isEmpty ? art.kind.rawValue : art.description
                    let summary = "\(art.mimeType) (\(art.width)x\(art.height), \(art.data.count) bytes)"
                    frames.append(RawTagFrame(
                        container: .vorbis,
                        frameID: rawKey,
                        description: desc,
                        value: summary,
                        byteSize: storedBytes
                    ))
                } else {
                    frames.append(RawTagFrame(
                        container: .vorbis,
                        frameID: rawKey,
                        value: "<picture \(val.utf8.count) base64 bytes>",
                        byteSize: storedBytes
                    ))
                }
            } else {
                frames.append(RawTagFrame(
                    container: .vorbis,
                    frameID: rawKey,
                    value: val,
                    byteSize: storedBytes
                ))
            }
        }
        return frames
    }
}

// MARK: - FLAC Container Codec

public enum FLACVorbisCodec {

    private struct MetadataBlock {
        let type: UInt8
        let payload: Data
    }

    /// How much of the end `samplesUpToLastFrame` looks at: more than the largest frame of nearly every file.
    static let lastFrameSearch = 256 * 1024

    /// The length of a FLAC whose header says 0, as programs write it that send the music on through a pipe. The last
    /// frame knows its place in the song.
    static func samplesUpToLastFrame(in data: Data, firstFrame: Int) -> Int? {
        data.withUnsafeBytes { bytes in
            // The last frame can be shorter than its longest possible header.
            func byte(_ index: Int) -> UInt8 { index < bytes.count ? bytes[index] : 0 }
            /// The number of the frame, or of its first sample when the frames have different lengths, and its samples.
            func frame(at start: Int) -> (number: Int, samples: Int)? {
                guard byte(start) == 0xFF, byte(start + 1) & 0xFE == 0xF8, byte(start + 3) & 1 == 0 else { return nil }
                var position = start + 5
                var number = Int(byte(start + 4))
                if number >= 0x80 {
                    let more = (~byte(start + 4)).leadingZeroBitCount - 1
                    guard (1...6).contains(more) else { return nil }
                    number &= 0x3F >> more
                    for _ in 0..<more {
                        guard byte(position) & 0xC0 == 0x80 else { return nil }
                        number = number << 6 | Int(byte(position) & 0x3F)
                        position += 1
                    }
                }
                let samples: Int
                switch byte(start + 2) >> 4 {
                case 0: return nil
                case 1: samples = 192
                case let code where code <= 5: samples = 576 << Int(code - 2)
                case 6: samples = Int(byte(position)) + 1; position += 1
                case 7: samples = Int(byte(position)) << 8 + Int(byte(position + 1)) + 1; position += 2
                case let code: samples = 256 << Int(code - 8)
                }
                switch byte(start + 2) & 0x0F {
                case 12: position += 1
                case 13, 14: position += 2
                case 15: return nil
                default: break
                }
                guard position < bytes.count else { return nil }
                var checksum: UInt8 = 0
                for index in start..<position {
                    checksum ^= byte(index)
                    for _ in 0..<8 { checksum = checksum & 0x80 != 0 ? checksum << 1 ^ 0x07 : checksum << 1 }
                }
                return checksum == byte(position) ? (number, samples) : nil
            }
            guard let first = frame(at: firstFrame) else { return nil }
            var start = bytes.count - 8
            while start >= firstFrame, start >= bytes.count - lastFrameSearch {
                // The same kind of blocks, sample rate and bit depth as the first frame.
                if bytes[start] == 0xFF, bytes[start + 1] == bytes[firstFrame + 1], bytes[start + 2] & 0x0F == bytes[firstFrame + 2] & 0x0F,
                   bytes[start + 3] & 0x0E == bytes[firstFrame + 3] & 0x0E, let last = frame(at: start) {
                    // Some songs are cut out of longer ones and do not begin at 0.
                    let begin = last.number - first.number
                    guard begin >= 0 else { return nil }
                    return (bytes[start + 1] & 1 == 1 ? begin : begin * first.samples) + last.samples
                }
                start -= 1
            }
            return nil
        }
    }

    public static func readFLAC(data: Data, url: URL, sourceID: UUID? = nil) throws -> (track: Track, artworks: [EmbeddedArtwork]) {
        var track = Track(
            sourceID: sourceID,
            filePath: url.path,
            fileSize: Int64(data.count),
            format: .flac,
            tagTypes: [.vorbis],
            codecName: "FLAC",
            isLossless: true
        )
        var artworks: [EmbeddedArtwork] = []

        var reader = BinaryReader(data: data)

        // Tolerate rare leading ID3v2 tag before "fLaC"
        if data.count >= 10 && data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33 {
            let flags = data[5]
            let syncSize = ((UInt32(data[6]) & 0x7F) << 21)
                | ((UInt32(data[7]) & 0x7F) << 14)
                | ((UInt32(data[8]) & 0x7F) << 7)
                | (UInt32(data[9]) & 0x7F)
            let id3Total = 10 + Int(syncSize) + ((flags & 0x10) != 0 ? 10 : 0)
            if id3Total <= data.count {
                try? ID3TagCodec.parseID3v2(data: Data(data[0..<id3Total]), into: &track, artworks: &artworks)
                track.tagTypes.insert(.id3v24, at: 0)
                try reader.seek(to: id3Total)
            }
        }

        guard reader.remaining >= 4 else {
            throw SonoKeepError.corruptFile("FLAC file too small")
        }
        let magic = try reader.readASCII(4)
        guard magic == "fLaC" else {
            throw SonoKeepError.corruptFile("Missing fLaC header signature")
        }

        var sawStreamInfo = false
        var isLast = false

        while !isLast && reader.remaining >= 4 {
            let headerByte = try reader.readUInt8()
            isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = Int(try reader.readUInt24BE())

            guard blockLen <= reader.remaining else {
                track.isCorrupt = true
                track.corruptionReason = "FLAC metadata block type \(blockType) truncated (declared \(blockLen) bytes, remaining \(reader.remaining))"
                break
            }

            let payload = try reader.readBytes(blockLen)

            switch blockType {
            case 0: // STREAMINFO
                sawStreamInfo = true
                if payload.count >= 34 {
                    var srReader = BinaryReader(data: payload, offset: 10)
                    let packed = try srReader.readUInt64BE()
                    let sampleRate = Int((packed >> 44) & 0xFFFFF)
                    let channels = Int(((packed >> 41) & 0x07) + 1)
                    let bitDepth = Int(((packed >> 36) & 0x1F) + 1)
                    let totalSamples = packed & 0x0FFFFFFFFF

                    track.sampleRate = sampleRate
                    track.channels = channels
                    track.bitDepth = bitDepth
                    track.isHiRes = sampleRate > 48000 || bitDepth > 16
                    if sampleRate > 0 && totalSamples > 0 {
                        track.durationSeconds = Double(totalSamples) / Double(sampleRate)
                    }
                } else {
                    track.isCorrupt = true
                    track.corruptionReason = "Invalid FLAC STREAMINFO length (\(payload.count))"
                }
            case 4: // VORBIS_COMMENT
                // The sound is all there without its tags, so the song still belongs into the library.
                do {
                    try VorbisCommentCodec.parse(data: payload, into: &track, artworks: &artworks)
                } catch {
                    track.isCorrupt = true
                    track.corruptionReason = "FLAC tags are damaged: \(error.localizedDescription)"
                }
            case 6: // PICTURE
                if let art = try? VorbisCommentCodec.parseFLACPictureBlock(payload) {
                    artworks.append(art)
                }
            default:
                break
            }
        }

        if !sawStreamInfo {
            track.isCorrupt = true
            track.corruptionReason = "FLAC missing STREAMINFO block"
        } else {
            if track.durationSeconds <= 0, track.sampleRate > 0, let samples = samplesUpToLastFrame(in: data, firstFrame: reader.offset) {
                track.durationSeconds = Double(samples) / Double(track.sampleRate)
            }
            // Compute bitrate AFTER all metadata blocks so embedded cover art / padding never inflates audio bitrate.
            if track.durationSeconds > 0 {
                let audioBytes = max(0, data.count - reader.offset)
                track.bitrateKbps = Int(clamped: (Double(audioBytes) * 8.0 / track.durationSeconds / 1000.0).rounded())
            }
            if !track.isCorrupt {
                // Verify FLAC audio frame sync code (14 bits: 11111111 111110xx -> 0xFF 0xF8 or 0xFF 0xF9)
                if reader.remaining >= 2 {
                    let b0 = data[reader.offset]
                    let b1 = data[reader.offset + 1]
                    if !(b0 == 0xFF && (b1 & 0xFC) == 0xF8) {
                        track.isCorrupt = true
                        track.corruptionReason = "Invalid FLAC audio frame sync at offset \(reader.offset)"
                    }
                } else if track.durationSeconds > 0 {
                    track.isCorrupt = true
                    track.corruptionReason = "FLAC missing audio frames after metadata blocks"
                }
            }
        }

        ImageInspectHelper.applyArtworkSummary(artworks: artworks, to: &track)
        return (track, artworks)
    }

    /// Locates the exact byte offset where FLAC audio frames begin (after optional ID3v2 + "fLaC" + metadata blocks).
    internal static func locateAudioStartOffset(in data: Data) throws -> Int {
        try parseFLACStructure(data).audioStartOffset
    }

    /// The block that describes the music, with a checksum of it. Empty when there is none.
    internal static func streamInfo(in data: Data) -> Data {
        (try? parseFLACStructure(data).preservedBlocks.first { $0.type == 0 }?.payload) ?? Data()
    }

    /// Everything in front of the music as an edit will leave it, without padding.
    internal static func headerAfterEdit(of originalData: Data, track: Track, artworks: [EmbeddedArtwork]) throws -> Data {
        let parsed = try parseFLACStructure(originalData)
        return try Data("fLaC".utf8) + buildMetadataSection(
            existing: parsed, track: track, artworks: artworks, paddingBytes: nil,
            vendor: parsed.existingVendor ?? VorbisCommentCodec.defaultVendor
        )
    }

    /// The blocks of the header, each with its kind in front, and what stands before them.
    internal static func blocksWithoutPadding(in data: Data) throws -> [Data] {
        let start = try parseFLACStructure(data).flacMagicOffset
        var blocks = [Data(data[data.startIndex..<(data.startIndex + start)])]
        var reader = BinaryReader(data: data)
        try reader.seek(to: start + 4)
        var isLast = false
        while !isLast, reader.remaining >= 4 {
            let head = try reader.readUInt8()
            isLast = head & 0x80 != 0
            let payload = try reader.readBytes(Int(reader.readUInt24BE()))
            if head & 0x7F != 1 { blocks.append(Data([head & 0x7F]) + payload) }
        }
        return blocks
    }

    /// Serializes updated FLAC file bytes (used for atomic temp-file replacement).
    public static func writeFLACData(
        originalData: Data,
        track: Track,
        artworks: [EmbeddedArtwork],
        defaultPaddingBytes: Int = 4096
    ) throws -> Data {
        let parsed = try parseFLACStructure(originalData)
        let newMetadata = try buildMetadataSection(
            existing: parsed,
            track: track,
            artworks: artworks,
            paddingBytes: defaultPaddingBytes,
            vendor: parsed.existingVendor ?? VorbisCommentCodec.defaultVendor
        )

        var out = Data(capacity: 4 + newMetadata.count + (originalData.count - parsed.audioStartOffset))
        out.append(Data("fLaC".utf8))
        out.append(newMetadata)
        if parsed.audioStartOffset < originalData.count {
            out.append(originalData[parsed.audioStartOffset..<originalData.count])
        }
        return out
    }

    /// Writes metadata atomically via a sibling temp file + `replaceItemAt`.
    /// When the existing FLAC metadata + padding region can fit the updated VORBIS_COMMENT + PICTURE blocks
    /// without shifting audio frames, uses an APFS copy-on-write sibling clone (`copyItem`) + header patch
    /// + `replaceItemAt` and returns `true`; otherwise performs a full atomic rewrite and returns `false`.
    public static func writeFLACInPlaceIfPossible(
        at url: URL,
        track: Track,
        artworks: [EmbeddedArtwork],
        defaultPaddingBytes: Int = 4096
    ) throws -> Bool {
        try writeFLACInPlaceIfPossible(at: url, track: track, artworks: artworks, defaultPaddingBytes: defaultPaddingBytes, ifStill: nil)
    }

    /// Leaves the file alone and throws when it is not the one of `stamp` any more.
    static func writeFLACInPlaceIfPossible(
        at url: URL,
        track: Track,
        artworks: [EmbeddedArtwork],
        defaultPaddingBytes: Int = 4096,
        ifStill stamp: SafeTagWriter.FileStamp?
    ) throws -> Bool {
        let url = SafeTagWriter.realFile(url)
        let stamp = stamp ?? SafeTagWriter.FileStamp(of: url)
        let parsed = try parseFLACStructure(SongFileBytes.load(url))
        let vendor = parsed.existingVendor ?? VorbisCommentCodec.defaultVendor
        let fm = FileManager.default
        let tmpURL = SafeTagWriter.temporarySiblingURL(for: url)
        defer { try? fm.removeItem(at: tmpURL) }

        // Only eligible for padding-preserving write if file starts cleanly at offset 0 with "fLaC"
        let availableMetaBytes = parsed.audioStartOffset - 4
        let rawMetaWithoutPadding = try buildMetadataSection(
            existing: parsed,
            track: track,
            artworks: artworks,
            paddingBytes: nil,
            vendor: vendor
        )

        if parsed.flacMagicOffset == 0 && (
            rawMetaWithoutPadding.count == availableMetaBytes ||
            rawMetaWithoutPadding.count + 4 <= availableMetaBytes
        ) && availableMetaBytes - rawMetaWithoutPadding.count - 4 <= 0xFFFFFF /* the largest padding block */ {
            let exactPadding = availableMetaBytes - rawMetaWithoutPadding.count
            let finalMeta: Data
            if exactPadding == 0 {
                finalMeta = rawMetaWithoutPadding
            } else {
                // exactPadding >= 4 -> 4-byte block header + (exactPadding - 4) zero bytes
                finalMeta = try buildMetadataSection(
                    existing: parsed,
                    track: track,
                    artworks: artworks,
                    paddingBytes: exactPadding - 4,
                    vendor: vendor
                )
            }
            guard finalMeta.count == availableMetaBytes else {
                throw SonoKeepError.tagWriteFailure("FLAC in-place metadata size mismatch")
            }
            // Clone to sibling temp file (instant APFS CoW), patch metadata region, then atomically replace
            try fm.copyItem(at: url, to: tmpURL)
            SafeTagWriter.unlock(tmpURL)
            let handle = try FileHandle(forUpdating: tmpURL)
            do {
                try handle.seek(toOffset: 4)
                try handle.write(contentsOf: finalMeta)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            try stamp?.check(url)
            _ = try fm.replaceItemAt(url, withItemAt: tmpURL, backupItemName: nil, options: [])
            return true
        }

        // Fall back to full atomic rewrite
        let head = Data("fLaC".utf8) + (try buildMetadataSection(
            existing: parsed,
            track: track,
            artworks: artworks,
            paddingBytes: defaultPaddingBytes,
            vendor: vendor
        ))
        try SongFileBytes.write(head, andRestOf: url, from: parsed.audioStartOffset, to: tmpURL)
        DriveFlush.keepOrder(tmpURL)
        try stamp?.check(url)
        _ = try fm.replaceItemAt(url, withItemAt: tmpURL, backupItemName: nil, options: [])
        return false
    }

    // MARK: - Internal FLAC Structure Helpers

    private struct ParsedFLAC {
        let flacMagicOffset: Int
        let preservedBlocks: [MetadataBlock]
        let commentPayloads: [Data]
        let picturePayloads: [Data]
        let audioStartOffset: Int
        let existingVendor: String?
    }

    private static func parseFLACStructure(_ data: Data) throws -> ParsedFLAC {
        var reader = BinaryReader(data: data)
        var flacStart = 0

        if data.count >= 10 && data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33 {
            let flags = data[5]
            let syncSize = ((UInt32(data[6]) & 0x7F) << 21)
                | ((UInt32(data[7]) & 0x7F) << 14)
                | ((UInt32(data[8]) & 0x7F) << 7)
                | (UInt32(data[9]) & 0x7F)
            let id3Total = 10 + Int(syncSize) + ((flags & 0x10) != 0 ? 10 : 0)
            if id3Total <= data.count {
                flacStart = id3Total
                try reader.seek(to: id3Total)
            }
        }

        guard reader.remaining >= 4, try reader.readASCII(4) == "fLaC" else {
            throw SonoKeepError.corruptFile("Invalid FLAC file: missing fLaC marker")
        }

        var preserved: [MetadataBlock] = []
        var commentPayloads: [Data] = []
        var picturePayloads: [Data] = []
        var existingVendor: String? = nil
        var isLast = false
        while !isLast && reader.remaining >= 4 {
            let hdr = try reader.readUInt8()
            isLast = (hdr & 0x80) != 0
            let blockType = hdr & 0x7F
            let blockLen = Int(try reader.readUInt24BE())
            guard blockLen <= reader.remaining else {
                throw SonoKeepError.corruptFile("Truncated FLAC metadata block")
            }
            let payload = try reader.readBytes(blockLen)
            if blockType == 6 {
                picturePayloads.append(payload)
            }
            if blockType == 4 {
                commentPayloads.append(payload)
                var vcReader = BinaryReader(data: payload)
                if let vendorLen = try? Int(vcReader.readUInt32LE()),
                   vendorLen <= vcReader.remaining,
                   let vendorBytes = try? vcReader.readBytes(vendorLen) {
                    let parsedVendor = String(decoding: vendorBytes, as: UTF8.self)
                    if !parsedVendor.isEmpty {
                        existingVendor = parsedVendor
                    }
                }
            }
            // Keep STREAMINFO (0), APPLICATION (2), SEEKTABLE (3), CUESHEET (5).
            // PADDING (1) is dropped; VORBIS_COMMENT (4) and PICTURE (6) are updated separately.
            if blockType != 1 && blockType != 4 && blockType != 6 {
                preserved.append(MetadataBlock(type: blockType, payload: payload))
            }
        }

        guard preserved.contains(where: { $0.type == 0 }) else {
            throw SonoKeepError.corruptFile("FLAC missing STREAMINFO block")
        }

        return ParsedFLAC(
            flacMagicOffset: flacStart,
            preservedBlocks: preserved,
            commentPayloads: commentPayloads,
            picturePayloads: picturePayloads,
            audioStartOffset: reader.offset,
            existingVendor: existingVendor
        )
    }

    private static func buildMetadataSection(
        existing: ParsedFLAC,
        track: Track,
        artworks: [EmbeddedArtwork],
        paddingBytes: Int?,
        vendor: String = VorbisCommentCodec.defaultVendor
    ) throws -> Data {
        let preservedBlocks = existing.preservedBlocks
        var blocks: [MetadataBlock] = []

        // STREAMINFO MUST always be first
        if let streamInfo = preservedBlocks.first(where: { $0.type == 0 }) {
            blocks.append(streamInfo)
        }
        // Other preserved blocks (SEEKTABLE, CUESHEET, APPLICATION)
        for b in preservedBlocks where b.type != 0 {
            blocks.append(b)
        }

        // VORBIS_COMMENT block (type 4), preserving the encoder vendor string and every unchanged comment
        let vcPayload = VorbisCommentCodec.update(
            existing: existing.commentPayloads,
            track: track,
            vendor: vendor
        )
        guard vcPayload.count <= 0xFFFFFF else {
            throw SonoKeepError.tagWriteFailure("FLAC VORBIS_COMMENT block exceeds 24-bit maximum size (\(vcPayload.count) > 16777215 bytes)")
        }
        blocks.append(MetadataBlock(type: 4, payload: vcPayload))

        // PICTURE blocks (type 6): pictures already in the file keep their stored bytes, and ones the app
        // cannot read are left alone.
        var storedPictures: [(art: EmbeddedArtwork, payload: Data)] = []
        for payload in existing.picturePayloads {
            if let art = try? VorbisCommentCodec.parseFLACPictureBlock(payload) {
                storedPictures.append((art, payload))
            } else {
                blocks.append(MetadataBlock(type: 6, payload: payload))
            }
        }
        // Fail loudly instead of silently dropping or corrupting >16 MiB artwork
        for art in artworks {
            if let stored = storedPictures.first(where: { $0.art == art }) {
                blocks.append(MetadataBlock(type: 6, payload: stored.payload))
                continue
            }
            guard !art.data.isEmpty else { continue }
            let picPayload = VorbisCommentCodec.buildFLACPictureBlock(art)
            guard picPayload.count <= 0xFFFFFF else {
                throw SonoKeepError.tagWriteFailure("FLAC PICTURE block exceeds 24-bit maximum size (\(picPayload.count) > 16777215 bytes)")
            }
            blocks.append(MetadataBlock(type: 6, payload: picPayload))
        }

        // Optional PADDING block (type 1)
        if let paddingBytes, paddingBytes >= 0 {
            blocks.append(MetadataBlock(type: 1, payload: Data(repeating: 0x00, count: min(paddingBytes, 0xFFFFFF))))
        }

        var out = Data()
        for (idx, block) in blocks.enumerated() {
            guard block.payload.count <= 0xFFFFFF else {
                throw SonoKeepError.tagWriteFailure("FLAC metadata block type \(block.type) exceeds 24-bit maximum size (\(block.payload.count) > 16777215 bytes)")
            }
            let isLastFlag: UInt8 = (idx == blocks.count - 1) ? 0x80 : 0x00
            out.append(isLastFlag | (block.type & 0x7F))
            out.append(BinaryEncode.uint24BE(UInt32(block.payload.count)))
            out.append(block.payload)
        }
        return out
    }

    // MARK: - Raw Extended Frame Inspection

    public static func inspectFLACRawFrames(data: Data) -> [RawTagFrame] {
        var frames: [RawTagFrame] = []
        var reader = BinaryReader(data: data)

        // Optional leading ID3v2
        if data.count >= 10 && data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33 {
            let flags = data[5]
            let syncSize = ((UInt32(data[6]) & 0x7F) << 21)
                | ((UInt32(data[7]) & 0x7F) << 14)
                | ((UInt32(data[8]) & 0x7F) << 7)
                | (UInt32(data[9]) & 0x7F)
            let id3Total = 10 + Int(syncSize) + ((flags & 0x10) != 0 ? 10 : 0)
            if id3Total <= data.count {
                frames.append(contentsOf: ID3TagCodec.inspectID3v2RawFrames(data: Data(data[0..<id3Total])))
                try? reader.seek(to: id3Total)
            }
        }

        guard reader.remaining >= 4, (try? reader.readASCII(4)) == "fLaC" else {
            return frames
        }

        var isLast = false
        while !isLast && reader.remaining >= 4 {
            guard let hdr = try? reader.readUInt8(),
                  let blockLen = try? Int(reader.readUInt24BE()),
                  blockLen <= reader.remaining,
                  let payload = try? reader.readBytes(blockLen) else {
                break
            }
            isLast = (hdr & 0x80) != 0
            let blockType = hdr & 0x7F

            switch blockType {
            case 4: // VORBIS_COMMENT
                frames.append(contentsOf: VorbisCommentCodec.inspectRawFrames(data: payload))
            case 6: // PICTURE
                let storedBytes = 4 + blockLen
                if let art = try? VorbisCommentCodec.parseFLACPictureBlock(payload) {
                    let desc = art.description.isEmpty ? art.kind.rawValue : art.description
                    let summary = "\(art.mimeType) (\(art.width)x\(art.height), \(art.data.count) bytes)"
                    frames.append(RawTagFrame(
                        container: .vorbis,
                        frameID: "METADATA_BLOCK_PICTURE",
                        description: desc,
                        value: summary,
                        byteSize: storedBytes
                    ))
                } else {
                    frames.append(RawTagFrame(
                        container: .vorbis,
                        frameID: "METADATA_BLOCK_PICTURE",
                        value: "<picture \(blockLen) bytes>",
                        byteSize: storedBytes
                    ))
                }
            default:
                break
            }
        }

        return frames
    }
}

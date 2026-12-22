import Foundation
import SonoKeepCore

// MARK: - foobar2000 Models

public struct FPLTrackEntry: Codable, Sendable, Hashable {
    public var filePath: String
    public var originalPath: String
    public var subsong: Int
    public var fileSize: Int64?
    public var fileModifiedDate: Date?
    public var durationSeconds: Double
    public var replayGainAlbumDb: Double?
    public var replayGainTrackDb: Double?
    public var replayGainAlbumPeak: Double?
    public var replayGainTrackPeak: Double?
    public var metadata: [String: [String]]
    public var technicalInfo: [String: String]

    public init(
        filePath: String,
        originalPath: String? = nil,
        subsong: Int = 0,
        fileSize: Int64? = nil,
        fileModifiedDate: Date? = nil,
        durationSeconds: Double = 0,
        replayGainAlbumDb: Double? = nil,
        replayGainTrackDb: Double? = nil,
        replayGainAlbumPeak: Double? = nil,
        replayGainTrackPeak: Double? = nil,
        metadata: [String: [String]] = [:],
        technicalInfo: [String: String] = [:]
    ) {
        self.filePath = filePath
        self.originalPath = originalPath ?? filePath
        self.subsong = subsong
        self.fileSize = fileSize
        self.fileModifiedDate = fileModifiedDate
        self.durationSeconds = durationSeconds
        self.replayGainAlbumDb = replayGainAlbumDb
        self.replayGainTrackDb = replayGainTrackDb
        self.replayGainAlbumPeak = replayGainAlbumPeak
        self.replayGainTrackPeak = replayGainTrackPeak
        self.metadata = metadata
        self.technicalInfo = technicalInfo
    }

    public func firstMetadataValue(forKeys keys: [String]) -> String? {
        for key in keys {
            if let vals = metadata[key], let first = vals.first, !first.isEmpty { return first }
        }
        let lowered = Set(keys.map { $0.lowercased() })
        for (k, vals) in metadata where lowered.contains(k.lowercased()) {
            if let first = vals.first, !first.isEmpty { return first }
        }
        return nil
    }

    public func allMetadataValues(forKeys keys: [String]) -> [String] {
        let lowered = Set(keys.map { $0.lowercased() })
        var out: [String] = []
        for (k, vals) in metadata where lowered.contains(k.lowercased()) {
            for v in vals {
                TagParseHelpers.appendUnique(v, to: &out)
            }
        }
        return out
    }

    public func technicalValue(forKeys keys: [String]) -> String? {
        let lowered = Set(keys.map { $0.lowercased() })
        for (k, v) in technicalInfo where lowered.contains(k.lowercased()) {
            if !v.isEmpty { return v }
        }
        return nil
    }
}

public struct FPLPlaylist: Codable, Sendable, Hashable {
    public var name: String
    public var entries: [FPLTrackEntry]
    public var warnings: [String]

    public init(name: String, entries: [FPLTrackEntry] = [], warnings: [String] = []) {
        self.name = name
        self.entries = entries
        self.warnings = warnings
    }
}

public struct FoobarPlaybackStatistic: Codable, Sendable, Hashable {
    public var entryID: String?
    public var filePath: String
    public var originalPath: String
    public var subsong: Int
    /// SonoKeep 0...100 rating scale (20 = 1 star, 100 = 5 stars).
    public var rating: Int?
    public var playCount: Int?
    public var added: Date?
    public var firstPlayed: Date?
    public var lastPlayed: Date?

    public var starRating: Double? {
        rating.map { Double($0) / 20.0 }
    }

    public init(
        entryID: String? = nil,
        filePath: String,
        originalPath: String? = nil,
        subsong: Int = 0,
        rating: Int? = nil,
        playCount: Int? = nil,
        added: Date? = nil,
        firstPlayed: Date? = nil,
        lastPlayed: Date? = nil
    ) {
        self.entryID = entryID
        self.filePath = filePath
        self.originalPath = originalPath ?? filePath
        self.subsong = subsong
        self.rating = rating
        self.playCount = playCount
        self.added = added
        self.firstPlayed = firstPlayed
        self.lastPlayed = lastPlayed
    }
}

public enum FoobarStatsMergeStrategy: String, Codable, Sendable, Hashable {
    case takeMaximum
    case preferFoobar
    case fillMissingOnly
}

public struct FoobarStatsMergeResult: Codable, Sendable, Hashable {
    public var updatedTracks: [Track]
    public var matchedTrackIDs: [UUID]
    public var unmatchedPaths: [String]
    public var updatedCount: Int

    public init(
        updatedTracks: [Track] = [],
        matchedTrackIDs: [UUID] = [],
        unmatchedPaths: [String] = [],
        updatedCount: Int = 0
    ) {
        self.updatedTracks = updatedTracks
        self.matchedTrackIDs = matchedTrackIDs
        self.unmatchedPaths = unmatchedPaths
        self.updatedCount = updatedCount
    }
}

public struct FoobarImportResult: Codable, Sendable, Hashable {
    public var tracks: [Track]
    public var manualPlaylists: [ManualPlaylist]
    public var playbackStatistics: [FoobarPlaybackStatistic]
    public var warnings: [String]
    public var remappedPathCount: Int

    public init(
        tracks: [Track] = [],
        manualPlaylists: [ManualPlaylist] = [],
        playbackStatistics: [FoobarPlaybackStatistic] = [],
        warnings: [String] = [],
        remappedPathCount: Int = 0
    ) {
        self.tracks = tracks
        self.manualPlaylists = manualPlaylists
        self.playbackStatistics = playbackStatistics
        self.warnings = warnings
        self.remappedPathCount = remappedPathCount
    }
}

// MARK: - foobar2000 Importer

public enum Foobar2000Importer {

    /// Fixed 16-byte foobar2000 `.fpl` binary playlist magic header.
    public static let fplMagic = Data([
        0xE1, 0xA0, 0x9C, 0x91, 0xF8, 0x3C, 0x77, 0x42,
        0x85, 0x2C, 0x3B, 0xCC, 0x14, 0x01, 0xD3, 0xF2
    ])

    /// 100-nanosecond intervals between 1601-01-01 (Windows FILETIME epoch) and 1970-01-01 (Unix epoch).
    private static let windowsFileTimeToUnixTicks: UInt64 = 116_444_736_000_000_000

    // MARK: - Windows FILETIME Conversion

    public static func dateFromWindowsFileTime(_ fileTime: UInt64) -> Date? {
        guard fileTime > windowsFileTimeToUnixTicks else { return nil }
        let unixTicks = fileTime - windowsFileTimeToUnixTicks
        let seconds = Double(unixTicks) / 10_000_000.0
        guard seconds.isFinite, seconds > 0, seconds < 4_102_444_800 else { return nil } // before year 2100
        return Date(timeIntervalSince1970: seconds)
    }

    public static func windowsFileTime(from date: Date) -> UInt64 {
        let unixSeconds = date.timeIntervalSince1970
        guard unixSeconds > 0 else { return 0 }
        let unixTicks = UInt64(clamped: (unixSeconds * 10_000_000.0).rounded())
        return windowsFileTimeToUnixTicks + unixTicks
    }

    // MARK: - Native Binary `.fpl` Parser

    public static func parseFPL(
        from url: URL,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> FPLPlaylist {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url)
        return try parseFPL(
            data: data,
            name: url.deletingPathExtension().lastPathComponent,
            baseDirectory: url.deletingLastPathComponent(),
            pathRemappings: pathRemappings
        )
    }

    public static func parseFPL(
        data: Data,
        name: String = "foobar2000 Playlist",
        baseDirectory: URL? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> FPLPlaylist {
        guard data.count >= 24 else {
            throw SonoKeepError.tagParseFailure("FPL file is too small (\(data.count) bytes)")
        }

        let rules = pathRemappings.map { PathRemappingRule(from: $0.from, to: $0.to) }
        var reader = BinaryReader(data: data)

        let headerMagic = try reader.readBytes(16)
        guard headerMagic == fplMagic else {
            throw SonoKeepError.tagParseFailure("Invalid foobar2000 .fpl magic signature")
        }

        let stringPoolSize = Int(try reader.readUInt32LE())
        guard stringPoolSize >= 0, stringPoolSize <= reader.remaining else {
            throw SonoKeepError.tagParseFailure("FPL string table size (\(stringPoolSize)) exceeds file length")
        }
        let stringPool = try reader.readBytes(stringPoolSize)

        guard reader.remaining >= 4 else {
            throw SonoKeepError.tagParseFailure("FPL missing track count")
        }
        let trackCount = Int(try reader.readUInt32LE())
        guard trackCount <= 500_000 else {
            throw SonoKeepError.tagParseFailure("FPL track count (\(trackCount)) exceeds safety limit")
        }

        var entries: [FPLTrackEntry] = []
        entries.reserveCapacity(min(trackCount, 4096))
        var warnings: [String] = []

        for idx in 0..<trackCount {
            guard reader.remaining >= 12 else {
                warnings.append("FPL truncated at track index \(idx) of \(trackCount)")
                break
            }

            let flags = try reader.readUInt32LE()
            let fileNameOffset = Int(try reader.readUInt32LE())
            let subsong = Int(try reader.readUInt32LE())

            let originalPath = readNullTerminatedUTF8(from: stringPool, at: fileNameOffset) ?? ""
            let remappedPath = ImporterPathRemapper.remap(originalPath, rules: rules, baseDirectory: baseDirectory).path

            var fileSize: Int64? = nil
            var fileModifiedDate: Date? = nil
            var durationSeconds: Double = 0
            var rgAlbumDb: Double? = nil
            var rgTrackDb: Double? = nil
            var rgAlbumPeak: Double? = nil
            var rgTrackPeak: Double? = nil
            var metadata: [String: [String]] = [:]
            var technicalInfo: [String: String] = [:]

            // Bit 0 (0x01) marks cached track info + metadata key-value tables
            if (flags & 0x01) != 0 {
                // Fixed block: fileSize(8) + fileTime(8) + duration(8) + 4*float32(16) + 4*uint32(16) = 56 bytes
                guard reader.remaining >= 56 else {
                    warnings.append("FPL track \(idx) metadata block truncated")
                    break
                }

                let rawSize = try reader.readUInt64LE()
                if rawSize != UInt64.max && rawSize <= UInt64(Int64.max) {
                    fileSize = Int64(rawSize)
                }

                let rawFileTime = try reader.readUInt64LE()
                fileModifiedDate = dateFromWindowsFileTime(rawFileTime)

                let durBits = try reader.readUInt64LE()
                let dur = Double(bitPattern: durBits)
                if dur.isFinite && dur >= 0 {
                    durationSeconds = dur
                }

                let rawRgAlbum = Float(bitPattern: try reader.readUInt32LE())
                let rawRgTrack = Float(bitPattern: try reader.readUInt32LE())
                let rawRpkAlbum = Float(bitPattern: try reader.readUInt32LE())
                let rawRpkTrack = Float(bitPattern: try reader.readUInt32LE())

                if rawRgAlbum.isFinite && rawRgAlbum > -999.0 && rawRgAlbum < 999.0 {
                    rgAlbumDb = Double(rawRgAlbum)
                }
                if rawRgTrack.isFinite && rawRgTrack > -999.0 && rawRgTrack < 999.0 {
                    rgTrackDb = Double(rawRgTrack)
                }
                if rawRpkAlbum.isFinite && rawRpkAlbum >= 0.0 && rawRpkAlbum < 100.0 {
                    rgAlbumPeak = Double(rawRpkAlbum)
                }
                if rawRpkTrack.isFinite && rawRpkTrack >= 0.0 && rawRpkTrack < 100.0 {
                    rgTrackPeak = Double(rawRpkTrack)
                }

                let keysCount = Int(try reader.readUInt32LE())
                let keyPrimaryCount = Int(try reader.readUInt32LE())
                let keySecondaryCount = Int(try reader.readUInt32LE())
                _ = try reader.readUInt32LE() // keySecondaryOffset

                // Sanity clamp
                guard keyPrimaryCount <= 10_000, keySecondaryCount <= 10_000, keysCount <= 20_000 else {
                    throw SonoKeepError.tagParseFailure("FPL track \(idx) has invalid key table counts")
                }

                // Read primary metadata key-value pairs (e.g., artist, title, album, genre, date, tracknumber)
                for _ in 0..<keyPrimaryCount {
                    guard reader.remaining >= 8 else { break }
                    let keyOff = Int(try reader.readUInt32LE())
                    let valOff = Int(try reader.readUInt32LE())
                    if let key = readNullTerminatedUTF8(from: stringPool, at: keyOff), !key.isEmpty,
                       let val = readNullTerminatedUTF8(from: stringPool, at: valOff) {
                        metadata[key.lowercased(), default: []].append(val)
                    }
                }

                // Read any extra multi-value entries when keysCount > keyPrimaryCount + keySecondaryCount
                // (standard primary/secondary layout stores keySecondaryCount pairs next)
                for _ in 0..<keySecondaryCount {
                    guard reader.remaining >= 8 else { break }
                    let keyOff = Int(try reader.readUInt32LE())
                    let valOff = Int(try reader.readUInt32LE())
                    if let key = readNullTerminatedUTF8(from: stringPool, at: keyOff), !key.isEmpty,
                       let val = readNullTerminatedUTF8(from: stringPool, at: valOff) {
                        technicalInfo[key.lowercased()] = val
                    }
                }

                // Bit 2 (0x04) in foobar2000 FPL adds 4 trailing uint32 fields (e.g. cuesheet/extended flags)
                if (flags & 0x04) != 0, reader.remaining >= 16 {
                    _ = try reader.readBytes(16)
                }
            }

            if !remappedPath.isEmpty {
                entries.append(FPLTrackEntry(
                    filePath: remappedPath,
                    originalPath: originalPath,
                    subsong: subsong,
                    fileSize: fileSize,
                    fileModifiedDate: fileModifiedDate,
                    durationSeconds: durationSeconds,
                    replayGainAlbumDb: rgAlbumDb,
                    replayGainTrackDb: rgTrackDb,
                    replayGainAlbumPeak: rgAlbumPeak,
                    replayGainTrackPeak: rgTrackPeak,
                    metadata: metadata,
                    technicalInfo: technicalInfo
                ))
            }
        }

        return FPLPlaylist(name: name, entries: entries, warnings: warnings)
    }

    /// Serializes `FPLTrackEntry` records into a valid foobar2000 binary `.fpl` payload.
    public static func serializeFPL(entries: [FPLTrackEntry], includeMetadata: Bool = true) -> Data {
        var stringPool = Data()
        var stringOffsets: [String: UInt32] = [:]

        func intern(_ s: String) -> UInt32 {
            if let existing = stringOffsets[s] { return existing }
            let offset = UInt32(stringPool.count)
            stringPool.append(Data(s.utf8))
            stringPool.append(0x00)
            stringOffsets[s] = offset
            return offset
        }

        // Pre-intern all strings to construct the unified string table first
        struct EncodedEntry {
            let entry: FPLTrackEntry
            let pathOffset: UInt32
            let primaryPairs: [(UInt32, UInt32)]
            let secondaryPairs: [(UInt32, UInt32)]
        }

        var encodedEntries: [EncodedEntry] = []
        for entry in entries {
            let pathOff = intern(entry.originalPath)
            var primaryPairs: [(UInt32, UInt32)] = []
            var secondaryPairs: [(UInt32, UInt32)] = []

            if includeMetadata {
                for key in entry.metadata.keys.sorted() {
                    let vals = entry.metadata[key] ?? []
                    for v in vals {
                        primaryPairs.append((intern(key), intern(v)))
                    }
                }
                for key in entry.technicalInfo.keys.sorted() {
                    if let v = entry.technicalInfo[key] {
                        secondaryPairs.append((intern(key), intern(v)))
                    }
                }
            }

            encodedEntries.append(EncodedEntry(
                entry: entry,
                pathOffset: pathOff,
                primaryPairs: primaryPairs,
                secondaryPairs: secondaryPairs
            ))
        }

        var out = Data()
        out.append(fplMagic)
        out.append(BinaryEncode.uint32LE(UInt32(stringPool.count)))
        out.append(stringPool)
        out.append(BinaryEncode.uint32LE(UInt32(encodedEntries.count)))

        for enc in encodedEntries {
            let hasInfo = includeMetadata
            let flags: UInt32 = hasInfo ? 0x01 : 0x00
            out.append(BinaryEncode.uint32LE(flags))
            out.append(BinaryEncode.uint32LE(enc.pathOffset))
            out.append(BinaryEncode.uint32LE(UInt32(max(0, enc.entry.subsong))))

            if hasInfo {
                let sz = enc.entry.fileSize.map { UInt64(max(0, $0)) } ?? UInt64.max
                out.append(BinaryEncode.uint64LE(sz))
                let ft = enc.entry.fileModifiedDate.map { windowsFileTime(from: $0) } ?? 0
                out.append(BinaryEncode.uint64LE(ft))
                out.append(BinaryEncode.uint64LE(enc.entry.durationSeconds.bitPattern))

                let rgAlbum = Float(enc.entry.replayGainAlbumDb ?? -1000.0)
                let rgTrack = Float(enc.entry.replayGainTrackDb ?? -1000.0)
                let rpkAlbum = Float(enc.entry.replayGainAlbumPeak ?? -1.0)
                let rpkTrack = Float(enc.entry.replayGainTrackPeak ?? -1.0)
                out.append(BinaryEncode.uint32LE(rgAlbum.bitPattern))
                out.append(BinaryEncode.uint32LE(rgTrack.bitPattern))
                out.append(BinaryEncode.uint32LE(rpkAlbum.bitPattern))
                out.append(BinaryEncode.uint32LE(rpkTrack.bitPattern))

                let primaryCount = UInt32(enc.primaryPairs.count)
                let secondaryCount = UInt32(enc.secondaryPairs.count)
                out.append(BinaryEncode.uint32LE(primaryCount + secondaryCount))
                out.append(BinaryEncode.uint32LE(primaryCount))
                out.append(BinaryEncode.uint32LE(secondaryCount))
                out.append(BinaryEncode.uint32LE(primaryCount))

                for (kOff, vOff) in enc.primaryPairs {
                    out.append(BinaryEncode.uint32LE(kOff))
                    out.append(BinaryEncode.uint32LE(vOff))
                }
                for (kOff, vOff) in enc.secondaryPairs {
                    out.append(BinaryEncode.uint32LE(kOff))
                    out.append(BinaryEncode.uint32LE(vOff))
                }
            }
        }

        return out
    }

    // MARK: - Playlist Import (.fpl, .m3u8, .m3u, .xspf)

    public static func importPlaylist(
        from url: URL,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = [],
        existingTracksByPath: [String: UUID] = [:]
    ) throws -> FoobarImportResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        let ext = url.pathExtension.lowercased()
        let rules = pathRemappings.map { PathRemappingRule(from: $0.from, to: $0.to) }

        var canonicalLookup: [String: UUID] = [:]
        for (p, id) in existingTracksByPath {
            canonicalLookup[CanonicalPath.key(p)] = id
        }

        if ext == "fpl" {
            let fpl = try parseFPL(from: url, pathRemappings: pathRemappings)
            var tracks: [Track] = []
            var memberIDs: [UUID] = []
            var remappedCount = 0

            for entry in fpl.entries {
                if entry.filePath != entry.originalPath {
                    remappedCount += 1
                }
                let key = CanonicalPath.key(entry.filePath)
                if let existingID = canonicalLookup[key] {
                    memberIDs.append(existingID)
                } else {
                    let track = trackFromFPLEntry(entry, sourceID: sourceID)
                    canonicalLookup[key] = track.id
                    tracks.append(track)
                    memberIDs.append(track.id)
                }
            }

            let playlist = ManualPlaylist(name: fpl.name, trackIDs: memberIDs)
            return FoobarImportResult(
                tracks: tracks,
                manualPlaylists: [playlist],
                warnings: fpl.warnings,
                remappedPathCount: remappedCount
            )
        }

        if ext == "m3u8" || ext == "m3u" || ext == "xspf" {
            let importedPair = try MusicBeeImporter.importPlaylist(
                from: url,
                pathRemappings: pathRemappings,
                existingTracksByPath: existingTracksByPath
            )

            var tracks: [Track] = []
            var memberIDs: [UUID] = []
            var remappedCount = 0

            for entry in importedPair.imported.entries {
                let key = CanonicalPath.key(entry.filePath)
                if let existingID = canonicalLookup[key] {
                    memberIDs.append(existingID)
                } else {
                    let extLower = URL(fileURLWithPath: entry.filePath).pathExtension.lowercased()
                    let format = AudioFormat.from(fileExtension: extLower)
                    let track = Track(
                        sourceID: sourceID,
                        filePath: entry.filePath,
                        format: format,
                        codecName: format.displayName,
                        durationSeconds: entry.durationSeconds ?? 0,
                        isLossless: format.isLossless,
                        title: entry.title ?? "",
                        artists: entry.artist.map { TagParseHelpers.splitMultiValues($0) } ?? [],
                        album: entry.album ?? ""
                    )
                    canonicalLookup[key] = track.id
                    tracks.append(track)
                    memberIDs.append(track.id)
                }
                if !rules.isEmpty {
                    remappedCount += 1
                }
            }

            let playlist = ManualPlaylist(name: importedPair.imported.name, trackIDs: memberIDs)
            return FoobarImportResult(
                tracks: tracks,
                manualPlaylists: [playlist],
                remappedPathCount: remappedCount
            )
        }

        throw SonoKeepError.unsupportedFormat("Foobar2000Importer supports .fpl, .m3u8, .m3u, and .xspf playlists (got .\(ext))")
    }

    // MARK: - `foo_playcount` Playback Statistics XML (`playback_statistics.xml`)

    private final class FooPlaycountXMLDelegate: NSObject, XMLParserDelegate {
        struct RawEntry {
            var id: String?
            var paths: [(path: String, subsong: Int)] = []
            var ratingRaw: String?
            var countRaw: String?
            var addedRaw: String?
            var firstPlayedRaw: String?
            var lastPlayedRaw: String?
        }

        var entries: [RawEntry] = []

        private var inEntry = false
        private var inItem = false
        private var currentEntry = RawEntry()
        private var currentItemPath: String?
        private var currentItemSubsong: Int = 0
        private var buffer = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let tag = elementName.lowercased()
            buffer = ""

            if tag == "entry" {
                inEntry = true
                currentEntry = RawEntry(
                    id: attr(attributeDict, ["id"]),
                    paths: [],
                    ratingRaw: attr(attributeDict, ["rating"]),
                    countRaw: attr(attributeDict, ["count", "playcount", "play_count"]),
                    addedRaw: attr(attributeDict, ["added", "dateadded", "date_added"]),
                    firstPlayedRaw: attr(attributeDict, ["firstplayed", "first_played"]),
                    lastPlayedRaw: attr(attributeDict, ["lastplayed", "last_played"])
                )
                if let directPath = attr(attributeDict, ["path", "filepath", "location"]) {
                    let sub = Int(attr(attributeDict, ["subsong"]) ?? "0") ?? 0
                    currentEntry.paths.append((directPath, sub))
                }
            } else if tag == "item" && inEntry {
                inItem = true
                currentItemPath = attr(attributeDict, ["path", "filepath", "location"])
                currentItemSubsong = Int(attr(attributeDict, ["subsong"]) ?? "0") ?? 0

                // Some exports place stats attributes directly on <Item>
                if currentEntry.ratingRaw == nil { currentEntry.ratingRaw = attr(attributeDict, ["rating"]) }
                if currentEntry.countRaw == nil { currentEntry.countRaw = attr(attributeDict, ["count", "playcount", "play_count"]) }
                if currentEntry.addedRaw == nil { currentEntry.addedRaw = attr(attributeDict, ["added", "dateadded"]) }
                if currentEntry.firstPlayedRaw == nil { currentEntry.firstPlayedRaw = attr(attributeDict, ["firstplayed", "first_played"]) }
                if currentEntry.lastPlayedRaw == nil { currentEntry.lastPlayedRaw = attr(attributeDict, ["lastplayed", "last_played"]) }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            buffer.append(string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let tag = elementName.lowercased()
            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)

            if inItem {
                switch tag {
                case "path", "filepath", "location":
                    if !text.isEmpty { currentItemPath = text }
                case "subsong":
                    if let s = Int(text) { currentItemSubsong = s }
                case "rating":
                    if !text.isEmpty { currentEntry.ratingRaw = text }
                case "count", "playcount", "play_count":
                    if !text.isEmpty { currentEntry.countRaw = text }
                case "added", "dateadded", "date_added":
                    if !text.isEmpty { currentEntry.addedRaw = text }
                case "firstplayed", "first_played":
                    if !text.isEmpty { currentEntry.firstPlayedRaw = text }
                case "lastplayed", "last_played":
                    if !text.isEmpty { currentEntry.lastPlayedRaw = text }
                case "item":
                    if let p = currentItemPath, !p.isEmpty {
                        currentEntry.paths.append((p, currentItemSubsong))
                    }
                    currentItemPath = nil
                    currentItemSubsong = 0
                    inItem = false
                default:
                    break
                }
            } else if inEntry {
                switch tag {
                case "path", "filepath", "location":
                    if !text.isEmpty { currentEntry.paths.append((text, 0)) }
                case "rating":
                    if !text.isEmpty { currentEntry.ratingRaw = text }
                case "count", "playcount", "play_count":
                    if !text.isEmpty { currentEntry.countRaw = text }
                case "added", "dateadded", "date_added":
                    if !text.isEmpty { currentEntry.addedRaw = text }
                case "firstplayed", "first_played":
                    if !text.isEmpty { currentEntry.firstPlayedRaw = text }
                case "lastplayed", "last_played":
                    if !text.isEmpty { currentEntry.lastPlayedRaw = text }
                case "entry":
                    entries.append(currentEntry)
                    inEntry = false
                default:
                    break
                }
            }

            buffer = ""
        }

        private func attr(_ dict: [String: String], _ keys: [String]) -> String? {
            let lowered = Set(keys)
            for (k, v) in dict where lowered.contains(k.lowercased()) {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
            return nil
        }
    }

    public static func importPlaybackStatistics(
        from xmlURL: URL,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> [FoobarPlaybackStatistic] {
        guard FileManager.default.fileExists(atPath: xmlURL.path) else {
            throw SonoKeepError.fileNotFound(xmlURL.path)
        }
        let data = try Data(contentsOf: xmlURL)
        return try importPlaybackStatistics(
            data: data,
            baseDirectory: xmlURL.deletingLastPathComponent(),
            pathRemappings: pathRemappings
        )
    }

    public static func importPlaybackStatistics(
        data: Data,
        baseDirectory: URL? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> [FoobarPlaybackStatistic] {
        let delegate = FooPlaycountXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw SonoKeepError.tagParseFailure(
                "Failed to parse foo_playcount XML: \(parser.parserError?.localizedDescription ?? "Unknown XML error")"
            )
        }

        let rules = pathRemappings.map { PathRemappingRule(from: $0.from, to: $0.to) }
        var stats: [FoobarPlaybackStatistic] = []

        for raw in delegate.entries {
            let rating: Int? = raw.ratingRaw.flatMap { parseFoobarRating($0) }
            let playCount: Int? = raw.countRaw.flatMap { Int($0) }.map { max(0, $0) }
            let added = raw.addedRaw.flatMap { parseFoobarTimestamp($0) }
            let firstPlayed = raw.firstPlayedRaw.flatMap { parseFoobarTimestamp($0) }
            let lastPlayed = raw.lastPlayedRaw.flatMap { parseFoobarTimestamp($0) }

            for (origPath, subsong) in raw.paths {
                let remapped = ImporterPathRemapper.remap(origPath, rules: rules, baseDirectory: baseDirectory).path
                guard !remapped.isEmpty else { continue }
                stats.append(FoobarPlaybackStatistic(
                    entryID: raw.id,
                    filePath: remapped,
                    originalPath: origPath,
                    subsong: subsong,
                    rating: rating,
                    playCount: playCount,
                    added: added,
                    firstPlayed: firstPlayed,
                    lastPlayed: lastPlayed
                ))
            }
        }

        return stats
    }

    /// Merges parsed `foo_playcount` playback statistics into an existing array of SonoKeep `Track`s.
    public static func applyPlaybackStatistics(
        _ stats: [FoobarPlaybackStatistic],
        to tracks: [Track],
        strategy: FoobarStatsMergeStrategy = .takeMaximum
    ) -> FoobarStatsMergeResult {
        var merged = tracks
        // Index tracks by (canonicalPath, subsong) and canonicalPath
        var indexByPathAndSubsong: [String: Int] = [:]
        var indexByPath: [String: Int] = [:]

        for (i, t) in merged.enumerated() {
            let key = CanonicalPath.key(t.filePath)
            indexByPath[key] = i
            let sub = t.cueTrackNumber ?? 0
            indexByPathAndSubsong["\(key)#\(sub)"] = i
        }

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        var matchedIDs: [UUID] = []
        var unmatchedPaths: [String] = []
        var updatedCount = 0

        for stat in stats {
            let key = CanonicalPath.key(stat.filePath)
            let idx = indexByPathAndSubsong["\(key)#\(stat.subsong)"] ?? indexByPath[key]
            guard let trackIdx = idx else {
                unmatchedPaths.append(stat.filePath)
                continue
            }

            var track = merged[trackIdx]
            let originalTrack = track

            if let incomingRating = stat.rating {
                switch strategy {
                case .preferFoobar:
                    track.rating = incomingRating
                case .takeMaximum:
                    track.rating = max(track.rating, incomingRating)
                case .fillMissingOnly:
                    if track.rating == 0 { track.rating = incomingRating }
                }
            }

            if let incomingPlays = stat.playCount {
                switch strategy {
                case .preferFoobar:
                    track.playCount = incomingPlays
                case .takeMaximum:
                    track.playCount = max(track.playCount, incomingPlays)
                case .fillMissingOnly:
                    if track.playCount == 0 { track.playCount = incomingPlays }
                }
            }

            if let incomingAdded = stat.added {
                switch strategy {
                case .preferFoobar:
                    track.dateAdded = incomingAdded
                case .takeMaximum:
                    // Earlier dateAdded preserves original library acquisition date
                    if incomingAdded < track.dateAdded {
                        track.dateAdded = incomingAdded
                    }
                case .fillMissingOnly:
                    break
                }
            }

            if let incomingLastPlayed = stat.lastPlayed {
                switch strategy {
                case .preferFoobar:
                    track.lastPlayed = incomingLastPlayed
                case .takeMaximum:
                    if let cur = track.lastPlayed {
                        track.lastPlayed = max(cur, incomingLastPlayed)
                    } else {
                        track.lastPlayed = incomingLastPlayed
                    }
                case .fillMissingOnly:
                    if track.lastPlayed == nil {
                        track.lastPlayed = incomingLastPlayed
                    }
                }
            }

            if let firstPlayed = stat.firstPlayed {
                let formatted = isoFormatter.string(from: firstPlayed)
                if strategy == .preferFoobar || track.customFields["FOOBAR_FIRST_PLAYED"] == nil {
                    track.customFields["FOOBAR_FIRST_PLAYED"] = [formatted]
                }
            }

            matchedIDs.append(track.id)
            if track != originalTrack {
                merged[trackIdx] = track
                updatedCount += 1
            }
        }

        return FoobarStatsMergeResult(
            updatedTracks: merged,
            matchedTrackIDs: matchedIDs,
            unmatchedPaths: unmatchedPaths,
            updatedCount: updatedCount
        )
    }

    /// Convenience combined import: imports one or more playlists (`.fpl`, `.m3u8`, `.xspf`)
    /// and optionally applies a `foo_playcount` `playback_statistics.xml` file in one call.
    public static func importLibrary(
        playlistURLs: [URL],
        playbackStatisticsURL: URL? = nil,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> FoobarImportResult {
        var allTracks: [Track] = []
        var trackIDByPath: [String: UUID] = [:]
        var playlists: [ManualPlaylist] = []
        var warnings: [String] = []
        var remappedCount = 0

        for url in playlistURLs {
            let sub = try importPlaylist(
                from: url,
                sourceID: sourceID,
                pathRemappings: pathRemappings,
                existingTracksByPath: trackIDByPath
            )
            for t in sub.tracks {
                trackIDByPath[CanonicalPath.key(t.filePath)] = t.id
                allTracks.append(t)
            }
            playlists.append(contentsOf: sub.manualPlaylists)
            warnings.append(contentsOf: sub.warnings)
            remappedCount += sub.remappedPathCount
        }

        var stats: [FoobarPlaybackStatistic] = []
        if let statsURL = playbackStatisticsURL {
            stats = try importPlaybackStatistics(from: statsURL, pathRemappings: pathRemappings)
            let merged = applyPlaybackStatistics(stats, to: allTracks, strategy: .preferFoobar)
            allTracks = merged.updatedTracks
        }

        return FoobarImportResult(
            tracks: allTracks,
            manualPlaylists: playlists,
            playbackStatistics: stats,
            warnings: warnings,
            remappedPathCount: remappedCount
        )
    }

    // MARK: - Internal Helpers

    private static func readNullTerminatedUTF8(from pool: Data, at offset: Int) -> String? {
        guard offset >= 0 && offset < pool.count else { return nil }
        let startIdx = pool.startIndex + offset
        var endIdx = startIdx
        while endIdx < pool.endIndex && pool[endIdx] != 0 {
            endIdx += 1
        }
        return String(decoding: pool[startIdx..<endIdx], as: UTF8.self)
    }

    private static func trackFromFPLEntry(_ entry: FPLTrackEntry, sourceID: UUID?) -> Track {
        let ext = URL(fileURLWithPath: entry.filePath).pathExtension.lowercased()
        let format = AudioFormat.from(fileExtension: ext)

        let title = entry.firstMetadataValue(forKeys: ["title"]) ?? ""
        let artists = entry.allMetadataValues(forKeys: ["artist"])
        let album = entry.firstMetadataValue(forKeys: ["album"]) ?? ""
        let albumArtists = entry.allMetadataValues(forKeys: ["album artist", "albumartist"])
        let genres = entry.allMetadataValues(forKeys: ["genre"])
        let composers = entry.allMetadataValues(forKeys: ["composer"])
        let moods = entry.allMetadataValues(forKeys: ["mood"])

        let trackPair = entry.firstMetadataValue(forKeys: ["tracknumber", "track"]).map { TagParseHelpers.parsePair($0) } ?? (nil, nil)
        let totalTracks = trackPair.1 ?? entry.firstMetadataValue(forKeys: ["totaltracks"]).flatMap(Int.init)
        let discPair = entry.firstMetadataValue(forKeys: ["discnumber", "disc"]).map { TagParseHelpers.parsePair($0) } ?? (nil, nil)
        let totalDiscs = discPair.1 ?? entry.firstMetadataValue(forKeys: ["totaldiscs"]).flatMap(Int.init)
        let year = entry.firstMetadataValue(forKeys: ["date", "year"]).flatMap { TagParseHelpers.parseYear(from: $0) }
        let rating = entry.firstMetadataValue(forKeys: ["rating"]).flatMap { parseFoobarRating($0) } ?? 0

        let sampleRate = entry.technicalValue(forKeys: ["samplerate", "sample_rate"]).flatMap(Int.init) ?? 44100
        let bitDepth = entry.technicalValue(forKeys: ["bitspersample", "bit_depth", "bitdepth"]).flatMap(Int.init) ?? 16
        let channels = entry.technicalValue(forKeys: ["channels"]).flatMap(Int.init) ?? 2
        let bitrate = entry.technicalValue(forKeys: ["bitrate"]).flatMap(Int.init) ?? 0
        let codecName = entry.technicalValue(forKeys: ["codec"]) ?? format.displayName
        let isLossless = format.isLossless || (entry.technicalValue(forKeys: ["encoding"])?.lowercased() == "lossless")

        return Track(
            sourceID: sourceID,
            filePath: entry.filePath,
            fileSize: entry.fileSize ?? 0,
            dateModified: entry.fileModifiedDate ?? Date(),
            format: format,
            codecName: codecName,
            sampleRate: sampleRate > 0 ? sampleRate : 44100,
            bitDepth: bitDepth > 0 ? bitDepth : 16,
            channels: max(1, channels),
            bitrateKbps: max(0, bitrate),
            durationSeconds: max(0, entry.durationSeconds),
            isLossless: isLossless,
            isHiRes: isLossless && (sampleRate > 48000 || bitDepth > 16),
            cueTrackNumber: entry.subsong > 0 ? entry.subsong : nil,
            replayGainTrackDb: entry.replayGainTrackDb,
            replayGainTrackPeak: entry.replayGainTrackPeak,
            replayGainAlbumDb: entry.replayGainAlbumDb,
            replayGainAlbumPeak: entry.replayGainAlbumPeak,
            title: title,
            artists: artists,
            album: album,
            albumArtists: albumArtists,
            genres: genres,
            trackNumber: trackPair.0,
            trackTotal: totalTracks,
            discNumber: discPair.0,
            discTotal: totalDiscs,
            year: year,
            comment: entry.firstMetadataValue(forKeys: ["comment"]),
            grouping: entry.firstMetadataValue(forKeys: ["grouping", "contentgroup"]),
            composers: composers,
            moods: moods,
            rating: rating
        )
    }

    private static func parseFoobarRating(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Double(trimmed), d.isFinite else { return nil }
        if d <= 0 { return 0 }
        if d <= 5.0 {
            return MusicBeeImporter.starsToRating(d)
        }
        return max(0, min(100, Int(clamped: d.rounded())))
    }

    private static func parseFoobarTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Windows FILETIME: 18-digit integer (100ns ticks since 1601-01-01)
        if let ticks = UInt64(trimmed), ticks > windowsFileTimeToUnixTicks {
            return dateFromWindowsFileTime(ticks)
        }
        // Standard ISO-8601 or "yyyy-MM-dd HH:mm:ss"
        return MusicBeeImporter.parseDateString(trimmed)
    }
}

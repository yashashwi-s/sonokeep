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

    /// Reads the format of foobar2000 0.9 and later: the magic number, a table of texts, then one record per entry.
    /// Checked against playlists saved by foobar2000 0.9.1 to 1.3.9.
    public static func parseFPL(
        data: Data,
        name: String = "foobar2000 Playlist",
        baseDirectory: URL? = nil,
        pathRemappings: [(from: String, to: String)] = []
    ) throws -> FPLPlaylist {
        var reader = BinaryReader(data: data)
        guard data.count >= 24, try reader.readBytes(16) == fplMagic else {
            throw PlaylistFileError(
                String(localized: "This isn't a playlist that foobar2000 saved. In foobar2000, choose File > Save Playlist, then import that file.")
            )
        }
        let damaged = String(localized: "This foobar2000 playlist is damaged. Save it again in foobar2000, then import it.")
        let textSize = Int(try reader.readUInt32LE())
        guard textSize + 4 <= reader.remaining else { throw PlaylistFileError(damaged) }
        var texts = FPLTexts(bytes: [UInt8](try reader.readBytes(textSize)))
        let entryCount = Int(try reader.readUInt32LE())

        let rules = pathRemappings.map { PathRemappingRule(from: $0.from, to: $0.to) }
        var entries: [FPLTrackEntry] = []
        entries.reserveCapacity(min(entryCount, reader.remaining / 12))
        var warnings: [String] = []
        var otherPlaces = 0

        for index in 0..<entryCount {
            guard let entry = try readFPLEntry(&reader, texts: &texts) else {
                if index == 0 { throw PlaylistFileError(damaged) }
                warnings.append(String(localized: "The playlist file is damaged. Entries read: \(index) of \(entryCount)."))
                break
            }
            // foobar2000 writes paths as they are, so "100%25.flac" is a file name and nothing to decode.
            let place = ["file://", "file-relative://"].first { entry.originalPath.lowercased().hasPrefix($0) }
            let written = String(entry.originalPath.dropFirst(place?.count ?? 0))
            var moved = entry
            moved.filePath = ImporterPathRemapper.remap(written, rules: rules, baseDirectory: baseDirectory).path
            if moved.filePath.isEmpty {
                otherPlaces += 1
            } else {
                entries.append(moved)
            }
        }
        if otherPlaces > 0 {
            warnings.append(String(localized: "Radio streams and files inside archives were left out: \(otherPlaces)."))
        }
        return FPLPlaylist(name: name, entries: entries, warnings: warnings)
    }

    /// The texts of a playlist, each stored once and found by its position.
    private struct FPLTexts {
        let bytes: [UInt8]
        private var known: [Int: String] = [:]

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func text(at position: Int) -> String? {
            if let text = known[position] { return text }
            guard bytes.indices.contains(position) else { return nil }
            let text = String(decoding: bytes[position...].prefix { $0 != 0 }, as: UTF8.self)
            known[position] = text
            return text
        }
    }

    /// Nil when the file ends in the middle of an entry.
    private static func readFPLEntry(_ reader: inout BinaryReader, texts: inout FPLTexts) throws -> FPLTrackEntry? {
        guard reader.remaining >= 12 else { return nil }
        let flags = try reader.readUInt32LE()
        let path = texts.text(at: Int(try reader.readUInt32LE())) ?? ""
        var entry = FPLTrackEntry(filePath: path, subsong: Int(try reader.readUInt32LE()))
        // An entry that was never opened, such as a radio stream, has no more than its address.
        guard flags & 0x01 != 0 else { return entry }

        guard reader.remaining >= 44 else { return nil }
        let size = try reader.readUInt64LE()
        entry.fileSize = size <= UInt64(Int64.max) ? Int64(size) : nil
        entry.fileModifiedDate = dateFromWindowsFileTime(try reader.readUInt64LE())
        let duration = Double(bitPattern: try reader.readUInt64LE())
        entry.durationSeconds = duration.isFinite ? max(0, duration) : 0
        // Without a value, foobar2000 writes -1000 for the gain and -1 for the peak.
        func gain(_ value: Float) -> Double? { value.isFinite && abs(value) < 999 ? Double(value) : nil }
        func peak(_ value: Float) -> Double? { value.isFinite && value >= 0 && value < 100 ? Double(value) : nil }
        entry.replayGainAlbumDb = gain(Float(bitPattern: try reader.readUInt32LE()))
        entry.replayGainTrackDb = gain(Float(bitPattern: try reader.readUInt32LE()))
        entry.replayGainAlbumPeak = peak(Float(bitPattern: try reader.readUInt32LE()))
        entry.replayGainTrackPeak = peak(Float(bitPattern: try reader.readUInt32LE()))

        let count = Int(try reader.readUInt32LE())
        guard count <= reader.remaining / 4 else { return nil }
        var numbers: [Int] = []
        numbers.reserveCapacity(count)
        for _ in 0..<count { numbers.append(Int(try reader.readUInt32LE())) }
        readFPLTags(numbers, texts: &texts, into: &entry)

        if flags & 0x04 != 0 {
            guard reader.remaining >= 64 else { return nil }
            try reader.skip(64)
        }
        return entry
    }

    /// The tags of an entry: how many there are, how many facts about the file, and where those facts begin. Then a pair
    /// (first value, name) for each tag, the number of values, the values, and a pair (name, value) for each fact.
    /// A tag owns the values up to the first value of the next tag, which is how a song has two artists.
    private static func readFPLTags(_ numbers: [Int], texts: inout FPLTexts, into entry: inout FPLTrackEntry) {
        guard numbers.count >= 4 else { return }
        let tagCount = numbers[0], factCount = numbers[1]
        let firstFact = 3 + numbers[2], firstValue = 3 + 2 * tagCount + 1
        guard firstValue <= numbers.count else { return }
        let valueCount = min(numbers[firstValue - 1], numbers.count - firstValue)

        var previousEnd = 0
        for tag in 0..<tagCount {
            let start = numbers[3 + 2 * tag]
            let end = min(tag + 1 < tagCount ? numbers[3 + 2 * (tag + 1)] : valueCount, valueCount)
            guard start >= previousEnd, start < end else { continue }
            previousEnd = end
            guard let name = texts.text(at: numbers[4 + 2 * tag])?.lowercased(), !name.isEmpty else { continue }
            for value in start..<end {
                if let text = texts.text(at: numbers[firstValue + value]) { entry.metadata[name, default: []].append(text) }
            }
        }
        for fact in 0..<factCount {
            let place = firstFact + 2 * fact
            guard place + 1 < numbers.count else { break }
            guard let name = texts.text(at: numbers[place])?.lowercased(), !name.isEmpty else { continue }
            entry.technicalInfo[name] = texts.text(at: numbers[place + 1])
        }
    }

    // MARK: - Playlist Import (.fpl, .m3u8, .m3u, .xspf)

    /// Reads a playlist. Songs of `library` keep their identity, the others are returned as new songs.
    public static func importPlaylist(
        from url: URL,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = [],
        library: [Track] = []
    ) throws -> FoobarImportResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        var songs = FoobarSongIndex(library)
        var newSongs: [Track] = []
        var members: [UUID] = []

        func add(_ song: Track) {
            let known = songs.index(path: song.filePath, subsong: 0)
            if known == nil {
                songs.append(song)
                newSongs.append(song)
            }
            members.append(known.map { songs.tracks[$0].id } ?? song.id)
        }

        switch url.pathExtension.lowercased() {
        case "fpl":
            let playlist = try parseFPL(from: url, pathRemappings: pathRemappings)
            var warnings = playlist.warnings
            var cueSongs = 0
            for entry in playlist.entries {
                if let known = songs.index(path: entry.filePath, subsong: entry.subsong) {
                    members.append(songs.tracks[known].id)
                } else if entry.subsong > 0 || entry.filePath.lowercased().hasSuffix(".cue") {
                    // Where such a song begins and ends is only known once SonoKeep has read the CUE sheet itself.
                    cueSongs += 1
                } else {
                    add(trackFromFPLEntry(entry, sourceID: sourceID))
                }
            }
            if cueSongs > 0 {
                warnings.append(String(localized: "Songs from CUE sheets that aren't in your library: \(cueSongs). Add their folder to SonoKeep, then import the playlist again."))
            }
            return FoobarImportResult(
                tracks: newSongs,
                manualPlaylists: [ManualPlaylist(name: playlist.name, trackIDs: members)],
                warnings: warnings
            )

        case "m3u8", "m3u", "xspf":
            let playlist = try MusicBeeImporter.importPlaylist(from: url, pathRemappings: pathRemappings).imported
            for entry in playlist.entries {
                let format = AudioFormat.from(fileExtension: URL(fileURLWithPath: entry.filePath).pathExtension.lowercased())
                add(Track(
                    sourceID: sourceID,
                    filePath: entry.filePath,
                    format: format,
                    codecName: format.displayName,
                    durationSeconds: entry.durationSeconds ?? 0,
                    isLossless: format.isLossless,
                    title: entry.title ?? "",
                    artists: entry.artist.map { TagParseHelpers.splitMultiValues($0) } ?? [],
                    album: entry.album ?? ""
                ))
            }
            return FoobarImportResult(tracks: newSongs, manualPlaylists: [ManualPlaylist(name: playlist.name, trackIDs: members)])

        default:
            throw PlaylistFileError(String(localized: "Unsupported playlist format: .\(url.pathExtension)"))
        }
    }

    /// Finds songs the way foobar2000 names them: by file, and by number for the songs of a CUE sheet. foobar2000 names
    /// the sheet there, SonoKeep the audio file.
    private struct FoobarSongIndex {
        private(set) var tracks: [Track] = []
        private var places: [String: Int] = [:]

        init(_ tracks: [Track]) {
            for track in tracks { append(track) }
        }

        mutating func append(_ track: Track) {
            let index = tracks.count
            tracks.append(track)
            let file = CanonicalPath.key(track.filePath)
            guard let number = track.cueTrackNumber else {
                if places[file] == nil { places[file] = index }
                return
            }
            for path in [file, track.cueSheetPath.map { CanonicalPath.key($0) }].compactMap({ $0 }) where places["\(path)#\(number)"] == nil {
                places["\(path)#\(number)"] = index
            }
        }

        func index(path: String, subsong: Int) -> Int? {
            let file = CanonicalPath.key(path)
            return places["\(file)#\(subsong)"] ?? places[file]
        }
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
            let rating: Int? = raw.ratingRaw.flatMap { statisticsRating($0) }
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
        let songs = FoobarSongIndex(tracks)

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        var matchedIDs: [UUID] = []
        var unmatchedPaths: [String] = []
        var updatedCount = 0

        for stat in stats {
            guard let trackIdx = songs.index(path: stat.filePath, subsong: stat.subsong) else {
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

    // MARK: - Internal Helpers

    private static func trackFromFPLEntry(_ entry: FPLTrackEntry, sourceID: UUID?) -> Track {
        let ext = URL(fileURLWithPath: entry.filePath).pathExtension.lowercased()
        let format = AudioFormat.from(fileExtension: ext)

        let title = entry.firstMetadataValue(forKeys: ["title"]) ?? ""
        let artists = entry.allMetadataValues(forKeys: ["artist"])
        let album = entry.firstMetadataValue(forKeys: ["album"]) ?? ""
        let albumArtists = entry.allMetadataValues(forKeys: ["album artist", "albumartist", "band"])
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

    /// The statistics file stores a rating as 0 to 255, a fifth for each star. Files made by other tools have 1 to 5.
    private static func statisticsRating(_ raw: String) -> Int? {
        guard let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite else { return nil }
        guard value > 5 else { return parseFoobarRating(raw) }
        return max(1, Int((min(value, 255) / 51).rounded())) * 20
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

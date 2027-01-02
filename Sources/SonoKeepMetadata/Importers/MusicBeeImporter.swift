import Foundation
import SonoKeepCore

// MARK: - Shared Windows-to-macOS & Relative Path Remapper

public struct PathRemappingRule: Codable, Sendable, Hashable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }

    public static func windowsToMacOS(windowsRoot: String, macOSRoot: URL) -> PathRemappingRule {
        PathRemappingRule(from: windowsRoot, to: macOSRoot.standardizedFileURL.path)
    }
}

public enum ImporterPathRemapper {
    /// Normalizes a raw file path or `file://` URI (Windows drive letters, UNC paths, macOS POSIX,
    /// or relative paths) and applies user-supplied prefix remappings (`C:\Music` -> `/Users/me/Music`).
    public static func remap(
        _ rawPath: String,
        rules: [PathRemappingRule],
        baseDirectory: URL? = nil
    ) -> (path: String, wasRemapped: Bool) {
        var working = rawPath
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !working.isEmpty else { return ("", false) }

        // file://localhost/C:/..., file:///C:/..., file://C:\...
        let lower = working.lowercased()
        if lower.hasPrefix("file://") {
            working = String(working.dropFirst(lower.hasPrefix("file://localhost/") ? "file://localhost".count : "file://".count))
            // An address never has a backslash. A path with one is written as it is, and "100%25.flac" is its name.
            if !working.contains("\\") { working = working.removingPercentEncoding ?? working }
        } else if working.contains("://"), working.prefixMatch(of: #/[A-Za-z][A-Za-z0-9+.\-]+:\/\//#) != nil {
            // A radio stream or a file inside an archive ("unpack://zip|...") is no file on this Mac
            return ("", false)
        }

        // Convert Windows backslashes to forward slashes. In a whole path of a Mac, "AC\DC" is the name of a folder.
        let isUNC = working.hasPrefix("\\\\") || working.hasPrefix("//")
        if isUNC || !working.hasPrefix("/") || isWindowsDrivePath(String(working.dropFirst())) {
            working = working.replacingOccurrences(of: "\\", with: "/")
        }

        // Strip leading slash before a Windows drive letter: "/C:/Music/..." -> "C:/Music/..."
        if working.count >= 3,
           working.first == "/",
           working[working.index(working.startIndex, offsetBy: 1)].isLetter,
           working[working.index(working.startIndex, offsetBy: 2)] == ":" {
            working.removeFirst()
        }

        working = working.precomposedStringWithCanonicalMapping

        // Apply prefix remappings (longest prefix first, case-insensitive for Windows/UNC paths)
        let sortedRules = rules
            .filter { !$0.from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { normalizePrefix($0.from).count > normalizePrefix($1.from).count }

        var wasRemapped = false
        for rule in sortedRules {
            let normFrom = normalizePrefix(rule.from)
            let normTo = normalizeReplacement(rule.to)
            guard !normFrom.isEmpty else { continue }

            let matchCaseInsensitive = isWindowsDrivePath(normFrom) || normFrom.hasPrefix("//") || isWindowsDrivePath(working) || isUNC
            if let remainder = stripPrefix(from: working, prefix: normFrom, caseInsensitive: matchCaseInsensitive) {
                working = joinPath(base: normTo, remainder: remainder)
                wasRemapped = true
                break
            }
        }

        // Resolve relative path if still neither POSIX-absolute nor Windows-absolute
        if !working.hasPrefix("/") && !isWindowsDrivePath(working) && !working.hasPrefix("//") {
            if let baseDirectory {
                let resolved = baseDirectory.appendingPathComponent(working).standardizedFileURL.path
                working = resolved.precomposedStringWithCanonicalMapping
            }
        } else if working.hasPrefix("/") && !working.hasPrefix("//") {
            working = URL(fileURLWithPath: working).standardizedFileURL.path.precomposedStringWithCanonicalMapping
        }

        return (working, wasRemapped)
    }

    public static func remap(
        _ rawPath: String,
        pathRemappings: [(from: String, to: String)],
        baseDirectory: URL? = nil
    ) -> (path: String, wasRemapped: Bool) {
        remap(rawPath, rules: pathRemappings.map { PathRemappingRule(from: $0.from, to: $0.to) }, baseDirectory: baseDirectory)
    }

    /// Whether a path can lead to a file on a Mac. "C:/Music/a.mp3" and "//server/Music/a.mp3" cannot.
    public static func isMacPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.hasPrefix("//")
    }

    public static func isWindowsDrivePath(_ path: String) -> Bool {
        guard path.count >= 2 else { return false }
        let idx0 = path.startIndex
        let idx1 = path.index(after: idx0)
        return path[idx0].isLetter && path[idx1] == ":"
    }

    private static func normalizePrefix(_ raw: String) -> String {
        var s = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .precomposedStringWithCanonicalMapping
        if s.count >= 3,
           s.first == "/",
           s[s.index(s.startIndex, offsetBy: 1)].isLetter,
           s[s.index(s.startIndex, offsetBy: 2)] == ":" {
            s.removeFirst()
        }
        while s.count > 1 && s.hasSuffix("/") && !(s.count == 3 && isWindowsDrivePath(s)) {
            s.removeLast()
        }
        return s
    }

    private static func normalizeReplacement(_ raw: String) -> String {
        var s = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .precomposedStringWithCanonicalMapping
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    private static func stripPrefix(from path: String, prefix: String, caseInsensitive: Bool) -> String? {
        let compareOptions: String.CompareOptions = caseInsensitive ? [.caseInsensitive, .anchored] : [.anchored]
        guard let range = path.range(of: prefix, options: compareOptions) else { return nil }
        let remainder = String(path[range.upperBound...])
        // Enforce directory boundary unless prefix already ends with '/'
        if remainder.isEmpty {
            return ""
        }
        if prefix.hasSuffix("/") {
            return remainder
        }
        guard remainder.hasPrefix("/") else {
            return nil
        }
        return String(remainder.dropFirst())
    }

    private static func joinPath(base: String, remainder: String) -> String {
        let trimmedRem = remainder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmedRem.isEmpty {
            return base
        }
        if base == "/" {
            return "/\(trimmedRem)"
        }
        return "\(base)/\(trimmedRem)"
    }
}

// MARK: - MusicBee Importer

public struct MusicBeeImportResult: Codable, Sendable, Hashable {
    public var tracks: [Track]
    public var manualPlaylists: [ManualPlaylist]
    public var smartPlaylists: [SmartPlaylist]
    public var folders: [PlaylistFolder]
    public var warnings: [String]
    public var remappedPathCount: Int

    public init(
        tracks: [Track] = [],
        manualPlaylists: [ManualPlaylist] = [],
        smartPlaylists: [SmartPlaylist] = [],
        folders: [PlaylistFolder] = [],
        warnings: [String] = [],
        remappedPathCount: Int = 0
    ) {
        self.tracks = tracks
        self.manualPlaylists = manualPlaylists
        self.smartPlaylists = smartPlaylists
        self.folders = folders
        self.warnings = warnings
        self.remappedPathCount = remappedPathCount
    }
}

public enum MusicBeeImporter {

    // MARK: - Rating Conversion Helpers (0-100 <-> 0-5 Stars)

    /// Converts SonoKeep's internal 0...100 rating scale cleanly to a 0.0...5.0 star scale.
    public static func ratingToStars(_ rating0To100: Int) -> Double {
        let clamped = max(0, min(100, rating0To100))
        return Double(clamped) / 20.0
    }

    /// Converts a 0.0...5.0 star rating (supporting half-stars) into SonoKeep's 0...100 rating scale.
    public static func starsToRating(_ stars: Double) -> Int {
        guard stars.isFinite, stars > 0 else { return 0 }
        let clamped = min(5.0, max(0.0, stars))
        return Int(clamped: (clamped * 20.0).rounded())
    }

    /// Parses MusicBee rating representations: 0...100 integer/float, 0...5 star values (with half-stars),
    /// or MusicBee Love/Bomb markers (`"L"`, `"Love"`, `"B"`).
    public static func parseMusicBeeRating(_ raw: String) -> (rating: Int, isLoved: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (0, false) }
        let upper = trimmed.uppercased()
        if upper == "L" || upper == "LOVE" || upper == "LOVED" {
            return (0, true)
        }
        if upper == "B" || upper == "BOMB" {
            return (0, false)
        }
        if let numeric = Double(trimmed), numeric.isFinite {
            if numeric <= 0 { return (0, false) }
            if numeric <= 5.0 {
                return (starsToRating(numeric), false)
            }
            return (max(0, min(100, Int(clamped: numeric.rounded()))), false)
        }
        return (0, false)
    }

    /// Remaps a MusicBee track or playlist path (including Windows `C:\Music\...` paths and `file://` URIs)
    /// into a canonical macOS path using user-supplied remapping rules.
    public static func remapPath(
        _ rawPath: String,
        pathRemappings: [(from: String, to: String)],
        baseDirectory: URL? = nil
    ) -> String {
        ImporterPathRemapper.remap(rawPath, pathRemappings: pathRemappings, baseDirectory: baseDirectory).path
    }

    // MARK: - Library XML Import (iTunes-Compatible MusicBee XML & Native MusicBee XML)

    public static func importLibrary(
        from xmlURL: URL,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = [],
        additionalPlaylistURLs: [URL] = [],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> MusicBeeImportResult {
        guard FileManager.default.fileExists(atPath: xmlURL.path) else {
            throw SonoKeepError.fileNotFound(xmlURL.path)
        }
        let data = try Data(contentsOf: xmlURL)
        let baseDir = xmlURL.deletingLastPathComponent()
        var result = try importLibrary(
            data: data,
            baseDirectory: baseDir,
            sourceID: sourceID,
            pathRemappings: pathRemappings,
            onProgress: onProgress
        )

        if !additionalPlaylistURLs.isEmpty {
            var trackIDByCanonicalPath: [String: UUID] = [:]
            for track in result.tracks {
                trackIDByCanonicalPath[CanonicalPath.key(track.filePath)] = track.id
            }

            for plURL in additionalPlaylistURLs {
                do {
                    let imported = try importPlaylist(
                        from: plURL,
                        pathRemappings: pathRemappings,
                        existingTracksByPath: trackIDByCanonicalPath
                    )
                    result.manualPlaylists.append(imported.playlist)
                    if !imported.unmatchedPaths.isEmpty {
                        result.warnings.append(
                            "\(imported.playlist.name): " + String(localized: "Matched \(imported.playlist.trackIDs.count) of \(imported.imported.entries.count) songs in your library.")
                        )
                    }
                } catch {
                    let reason = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not import playlist file."))
                    result.warnings.append("\(plURL.lastPathComponent): \(reason)")
                }
            }
        }

        return result
    }

    public static func importLibrary(
        from xmlURL: URL,
        sourceID: UUID? = nil,
        remappingRules: [PathRemappingRule],
        additionalPlaylistURLs: [URL] = [],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> MusicBeeImportResult {
        try importLibrary(
            from: xmlURL,
            sourceID: sourceID,
            pathRemappings: remappingRules.map { ($0.from, $0.to) },
            additionalPlaylistURLs: additionalPlaylistURLs,
            onProgress: onProgress
        )
    }

    /// `onProgress` hears after every hundredth song, and at the end, how many are read and how many there are. The import
    /// ends when it throws; nothing has been changed by then.
    public static func importLibrary(
        data: Data,
        baseDirectory: URL? = nil,
        sourceID: UUID? = nil,
        pathRemappings: [(from: String, to: String)] = [],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)? = nil
    ) throws -> MusicBeeImportResult {
        let rules = pathRemappings.map { PathRemappingRule(from: $0.from, to: $0.to) }
        if isPlistXML(data) {
            return try importPlistLibrary(
                data: data,
                baseDirectory: baseDirectory,
                sourceID: sourceID,
                rules: rules,
                onProgress: onProgress
            )
        }
        return try importNativeMusicBeeXML(
            data: data,
            baseDirectory: baseDirectory,
            sourceID: sourceID,
            rules: rules,
            onProgress: onProgress
        )
    }

    // MARK: - Playlist Import (.m3u8 / .m3u / .xspf) with Windows-to-macOS Remapping

    public static func importPlaylist(
        from url: URL,
        pathRemappings: [(from: String, to: String)] = [],
        existingTracksByPath: [String: UUID] = [:]
    ) throws -> (playlist: ManualPlaylist, imported: ImportedPlaylist, unmatchedPaths: [String]) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        guard let format = PlaylistFileFormat.from(fileExtension: url.pathExtension),
              format == .m3u8 || format == .m3u || format == .xspf else {
            throw SonoKeepError.unsupportedFormat("MusicBee playlist import supports .m3u8, .m3u, and .xspf (got .\(url.pathExtension))")
        }
        let data = try Data(contentsOf: url)
        return try importPlaylistData(
            data,
            format: format,
            defaultName: url.deletingPathExtension().lastPathComponent,
            baseDirectory: url.deletingLastPathComponent(),
            pathRemappings: pathRemappings,
            existingTracksByPath: existingTracksByPath
        )
    }

    public static func importPlaylistData(
        _ data: Data,
        format: PlaylistFileFormat,
        defaultName: String,
        baseDirectory: URL,
        pathRemappings: [(from: String, to: String)] = [],
        existingTracksByPath: [String: UUID] = [:]
    ) throws -> (playlist: ManualPlaylist, imported: ImportedPlaylist, unmatchedPaths: [String]) {
        let rules = pathRemappings.map { PathRemappingRule(from: $0.from, to: $0.to) }
        let imported: ImportedPlaylist

        switch format {
        case .m3u, .m3u8:
            let text = TextEncodingDetector.decode(data)
            imported = parseM3UWithRemapping(
                text: text,
                format: format,
                defaultName: defaultName,
                baseDirectory: baseDirectory,
                rules: rules
            )
        case .xspf:
            imported = try parseXSPFWithRemapping(
                data: data,
                defaultName: defaultName,
                baseDirectory: baseDirectory,
                rules: rules
            )
        default:
            throw SonoKeepError.unsupportedFormat("MusicBee playlist import supports .m3u8, .m3u, and .xspf")
        }

        // Normalize lookup map by canonical key
        var lookup: [String: UUID] = [:]
        for (path, uuid) in existingTracksByPath {
            lookup[CanonicalPath.key(path)] = uuid
        }

        var matchedIDs: [UUID] = []
        var unmatched: [String] = []
        for entry in imported.entries {
            let key = CanonicalPath.key(entry.filePath)
            if let id = lookup[key] {
                matchedIDs.append(id)
            } else {
                unmatched.append(entry.filePath)
            }
        }

        let playlist = ManualPlaylist(name: imported.name, trackIDs: matchedIDs)
        return (playlist, imported, unmatched)
    }

    // MARK: - iTunes-Compatible MusicBee XML (Plist)

    private static func isPlistXML(_ data: Data) -> Bool {
        let prefixCount = min(data.count, 512)
        let prefix = String(decoding: data.prefix(prefixCount), as: UTF8.self).lowercased()
        return prefix.contains("<plist")
    }

    private static func importPlistLibrary(
        data: Data,
        baseDirectory: URL?,
        sourceID: UUID?,
        rules: [PathRemappingRule],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)?
    ) throws -> MusicBeeImportResult {
        let plistObj: Any
        do {
            plistObj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw PlaylistFileError(String(localized: "The file couldn't be read because its data appears damaged."))
        }
        guard let root = plistObj as? [String: Any] else {
            throw PlaylistFileError(String(localized: "The file couldn't be read because its data appears damaged."))
        }

        var result = MusicBeeImportResult()
        var trackIDMap: [Int: UUID] = [:]

        if let tracksDict = root["Tracks"] as? [String: [String: Any]] {
            let sortedEntries = tracksDict.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }
            var elsewhereCount = 0
            for (index, (keyStr, dict)) in sortedEntries.enumerated() {
                if index > 0, index % 100 == 0 { try onProgress?(index, sortedEntries.count) }
                if (dict["Has Video"] as? Bool) == true || (dict["Movie"] as? Bool) == true || (dict["TV Show"] as? Bool) == true {
                    continue
                }
                guard let parsed = parsePlistTrackDict(dict, sourceID: sourceID, rules: rules, baseDirectory: baseDirectory) else {
                    elsewhereCount += 1
                    continue
                }
                if parsed.wasRemapped {
                    result.remappedPathCount += 1
                }
                let mbID = (dict["Track ID"] as? Int) ?? Int(keyStr) ?? 0
                trackIDMap[mbID] = parsed.track.id
                result.tracks.append(parsed.track)
            }
            if !sortedEntries.isEmpty { try onProgress?(sortedEntries.count, sortedEntries.count) }
            nameSongsElsewhere(elsewhereCount, in: &result)
        }

        if let playlistsArr = root["Playlists"] as? [[String: Any]] {
            var persistentIDToFolderUUID: [String: UUID] = [:]
            for pl in playlistsArr {
                if (pl["Folder"] as? Bool) == true, let pid = pl["Playlist Persistent ID"] as? String {
                    persistentIDToFolderUUID[pid] = UUID()
                }
            }

            var folderOrder = 0
            for pl in playlistsArr {
                guard let name = pl["Name"] as? String, !name.isEmpty else { continue }
                if (pl["Master"] as? Bool) == true { continue }
                if let distKind = pl["Distinguished Kind"] as? Int {
                    let skipKinds: Set<Int> = [2, 3, 4, 5, 10, 19, 26, 32, 65]
                    if skipKinds.contains(distKind) && pl["Smart Criteria"] == nil {
                        continue
                    }
                }

                let parentPID = pl["Parent Persistent ID"] as? String
                let parentFolderID = parentPID.flatMap { persistentIDToFolderUUID[$0] }

                if (pl["Folder"] as? Bool) == true {
                    let pid = pl["Playlist Persistent ID"] as? String
                    let folderUUID = pid.flatMap { persistentIDToFolderUUID[$0] } ?? UUID()
                    result.folders.append(PlaylistFolder(
                        id: folderUUID,
                        name: name,
                        parentFolderID: parentFolderID,
                        sortOrder: folderOrder
                    ))
                    folderOrder += 1
                    continue
                }

                if let criteriaData = pl["Smart Criteria"] as? Data {
                    let infoData = pl["Smart Info"] as? Data
                    let (smart, decodeWarnings) = ITunesLibraryImporter.decodeSmartPlaylist(
                        name: name,
                        folderID: parentFolderID,
                        criteriaData: criteriaData,
                        infoData: infoData
                    )
                    result.smartPlaylists.append(smart)
                    result.warnings.append(contentsOf: decodeWarnings)
                    continue
                }

                var memberIDs: [UUID] = []
                if let items = pl["Playlist Items"] as? [[String: Any]] {
                    for item in items {
                        if let tid = item["Track ID"] as? Int, let uuid = trackIDMap[tid] {
                            memberIDs.append(uuid)
                        }
                    }
                }
                let desc = (pl["Description"] as? String) ?? ""
                result.manualPlaylists.append(ManualPlaylist(
                    name: name,
                    folderID: parentFolderID,
                    trackIDs: memberIDs,
                    description: desc
                ))
            }
        }

        return result
    }

    /// Radio stations and songs whose file MusicBee does not know.
    private static func nameSongsElsewhere(_ count: Int, in result: inout MusicBeeImportResult) {
        guard count > 0 else { return }
        result.warnings.append(String(localized: "Songs that are not stored on this Mac were left out (\(count))."))
    }

    private static func parsePlistTrackDict(
        _ d: [String: Any],
        sourceID: UUID?,
        rules: [PathRemappingRule],
        baseDirectory: URL?
    ) -> (track: Track, wasRemapped: Bool)? {
        let rawLocation = (d["Location"] as? String) ?? (d["FilePath"] as? String) ?? (d["Path"] as? String) ?? ""
        guard !rawLocation.isEmpty else { return nil }

        let remapped = ImporterPathRemapper.remap(rawLocation, rules: rules, baseDirectory: baseDirectory)
        let filePath = remapped.path
        guard !filePath.isEmpty else { return nil }

        let ext = URL(fileURLWithPath: filePath).pathExtension.lowercased()
        let kindStr = (d["Kind"] as? String ?? "").lowercased()
        let format = detectFormat(ext: ext, kindLower: kindStr)

        let totalTimeMs = intValue(d, keys: ["Total Time", "TotalTime", "DurationMs"]) ?? 0
        let durationSec: Double
        if totalTimeMs > 0 {
            durationSec = Double(totalTimeMs) / 1000.0
        } else if let sec = doubleValue(d, keys: ["Duration", "DurationSeconds"]) {
            durationSec = sec
        } else {
            durationSec = 0
        }

        let sampleRate = intValue(d, keys: ["Sample Rate", "SampleRate"]) ?? 44100
        let bitrate = intValue(d, keys: ["Bit Rate", "BitRate", "Bitrate"]) ?? 0
        let channels = intValue(d, keys: ["Channels"]) ?? 2
        let bitDepth = intValue(d, keys: ["Bit Depth", "BitDepth", "Sample Size", "SampleSize"]) ?? 16
        let fileSize = Int64(intValue(d, keys: ["Size", "FileSize"]) ?? 0)
        let isLossless = format.isLossless || kindStr.contains("lossless") || kindStr.contains("flac")

        // Rating & Love handling
        let isRatingComputed = (d["Rating Computed"] as? Bool) == true
        var rating = 0
        var isLoved = boolValue(d, keys: ["Loved", "Love", "IsLoved", "Favorite"])
        if !isRatingComputed {
            if let number = doubleValue(d, keys: ["Rating"]) {
                // Stars come with halves, "3.5".
                rating = number <= 5 ? starsToRating(number) : Int(clamped: min(100, number).rounded())
            } else if let strR = stringValue(d, keys: ["Rating"]) {
                let parsed = parseMusicBeeRating(strR)
                rating = parsed.rating
                if parsed.isLoved { isLoved = true }
            }
        }
        if let loveStr = stringValue(d, keys: ["Rating Love", "RatingLove", "Love"]),
           ["L", "LOVE", "LOVED", "1", "TRUE", "YES"].contains(loveStr.uppercased()) {
            isLoved = true
        }

        let playCount = TagParseHelpers.believableCount(intValue(d, keys: ["Play Count", "PlayCount"])) ?? 0
        let skipCount = TagParseHelpers.believableCount(intValue(d, keys: ["Skip Count", "SkipCount"])) ?? 0
        let dateAdded = dateValue(d, keys: ["Date Added", "DateAdded"]) ?? Date()
        let dateModified = dateValue(d, keys: ["Date Modified", "DateModified"]) ?? dateAdded
        let lastPlayed = dateValue(d, keys: ["Play Date UTC", "Last Played", "LastPlayed", "PlayDateUTC"])

        let moods = stringValue(d, keys: ["Mood", "Moods"]).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let styles = stringValue(d, keys: ["Style", "Styles"]).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let artists = stringValue(d, keys: ["Artist"]).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let albumArtists = stringValue(d, keys: ["Album Artist", "AlbumArtist"]).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let genres = stringValue(d, keys: ["Genre"]).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let composers = stringValue(d, keys: ["Composer"]).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let conductors = stringValue(d, keys: ["Conductor"]).map { TagParseHelpers.splitMultiValues($0) } ?? []
        let performers = stringValue(d, keys: ["Performer"]).map { TagParseHelpers.splitMultiValues($0) } ?? []

        // ReplayGain fields (MusicBee exports these as strings like "-7.45 dB" or floats)
        let rgTrackDb = replayGainDbValue(d, keys: ["ReplayGain Track Gain", "ReplayGainTrackGain", "Track Gain", "REPLAYGAIN_TRACK_GAIN"])
        let rgTrackPeak = doubleValue(d, keys: ["ReplayGain Track Peak", "ReplayGainTrackPeak", "Track Peak", "REPLAYGAIN_TRACK_PEAK"])
        let rgAlbumDb = replayGainDbValue(d, keys: ["ReplayGain Album Gain", "ReplayGainAlbumGain", "Album Gain", "REPLAYGAIN_ALBUM_GAIN"])
        let rgAlbumPeak = doubleValue(d, keys: ["ReplayGain Album Peak", "ReplayGainAlbumPeak", "Album Peak", "REPLAYGAIN_ALBUM_PEAK"])

        // Capture MusicBee custom tags (`Custom1`..`Custom16`, `Tag1`..`Tag16`, `Occasion`, `Quality`, `Tempo`)
        var customFields: [String: [String]] = [:]
        for idx in 1...16 {
            for prefix in ["Custom", "Tag"] {
                let key = "\(prefix)\(idx)"
                if let val = stringValue(d, keys: [key]), !val.isEmpty {
                    customFields[key.uppercased()] = TagParseHelpers.splitMultiValues(val)
                }
            }
        }
        for extraKey in ["Occasion", "Quality", "Tempo", "Encoder"] {
            if let val = stringValue(d, keys: [extraKey]), !val.isEmpty {
                customFields[extraKey.uppercased()] = TagParseHelpers.splitMultiValues(val)
            }
        }

        let track = Track(
            sourceID: sourceID,
            filePath: filePath,
            fileSize: fileSize,
            dateAdded: dateAdded,
            dateModified: dateModified,
            format: format,
            codecName: format.displayName,
            sampleRate: sampleRate > 0 ? sampleRate : 44100,
            bitDepth: bitDepth > 0 ? bitDepth : 16,
            channels: max(1, channels),
            bitrateKbps: max(0, bitrate),
            durationSeconds: max(0, durationSec),
            isLossless: isLossless,
            isHiRes: isLossless && (sampleRate > 48000 || bitDepth > 16),
            replayGainTrackDb: rgTrackDb,
            replayGainTrackPeak: rgTrackPeak,
            replayGainAlbumDb: rgAlbumDb,
            replayGainAlbumPeak: rgAlbumPeak,
            lyricsPlain: stringValue(d, keys: ["Lyrics"]),
            title: stringValue(d, keys: ["Name", "Title"]) ?? "",
            artists: artists,
            album: stringValue(d, keys: ["Album"]) ?? "",
            albumArtists: albumArtists,
            genres: genres,
            trackNumber: intValue(d, keys: ["Track Number", "TrackNumber", "TrackNo"]),
            trackTotal: intValue(d, keys: ["Track Count", "TrackCount"]),
            discNumber: intValue(d, keys: ["Disc Number", "DiscNumber", "DiscNo"]),
            discTotal: intValue(d, keys: ["Disc Count", "DiscCount"]),
            year: intValue(d, keys: ["Year"]),
            originalYear: intValue(d, keys: ["Original Year", "OriginalYear"]),
            comment: stringValue(d, keys: ["Comments", "Comment"]),
            grouping: stringValue(d, keys: ["Grouping"]),
            isrc: stringValue(d, keys: ["ISRC"]),
            barcode: stringValue(d, keys: ["Barcode"]),
            catalogNumber: stringValue(d, keys: ["Catalog Number", "CatalogNumber"]),
            recordLabel: stringValue(d, keys: ["Publisher", "Label", "RecordLabel"]),
            bpm: intValue(d, keys: ["BPM"]),
            isCompilation: boolValue(d, keys: ["Compilation", "IsCompilation"]),
            isGapless: boolValue(d, keys: ["Part Of Gapless Album", "Gapless"]),
            sortTitle: stringValue(d, keys: ["Sort Name", "SortTitle"]),
            sortArtist: stringValue(d, keys: ["Sort Artist", "SortArtist"]),
            sortAlbum: stringValue(d, keys: ["Sort Album", "SortAlbum"]),
            sortAlbumArtist: stringValue(d, keys: ["Sort Album Artist", "SortAlbumArtist"]),
            sortComposer: stringValue(d, keys: ["Sort Composer", "SortComposer"]),
            composers: composers,
            work: stringValue(d, keys: ["Work"]),
            movement: stringValue(d, keys: ["Movement Name", "Movement"]),
            movementNumber: intValue(d, keys: ["Movement Number"]),
            movementTotal: intValue(d, keys: ["Movement Count"]),
            conductors: conductors,
            performers: performers,
            orchestra: stringValue(d, keys: ["Orchestra"]),
            moods: moods,
            styles: styles,
            customFields: customFields,
            rating: rating,
            playCount: playCount,
            skipCount: skipCount,
            lastPlayed: lastPlayed,
            isLoved: isLoved
        )

        return (track, remapped.wasRemapped)
    }

    // MARK: - Native Element-Based MusicBee XML Parser

    private final class NativeMusicBeeXMLDelegate: NSObject, XMLParserDelegate {
        struct RawPlaylist {
            var name: String
            var paths: [String]
        }

        var trackFieldsList: [[String: String]] = []
        var playlists: [RawPlaylist] = []

        private var inTrack = false
        private var currentTrackFields: [String: String] = [:]
        private var inPlaylist = false
        private var currentPlaylistName = ""
        private var currentPlaylistPaths: [String] = []
        private var currentElement = ""
        private var buffer = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let tag = elementName.lowercased()
            currentElement = elementName
            buffer = ""

            if tag == "track" && !inPlaylist {
                inTrack = true
                currentTrackFields = [:]
                for (k, v) in attributeDict {
                    currentTrackFields[k] = v
                }
            } else if tag == "playlist" {
                inPlaylist = true
                currentPlaylistName = attributeDict["Name"] ?? attributeDict["name"] ?? ""
                currentPlaylistPaths = []
            } else if inPlaylist && (tag == "trackpath" || tag == "path" || tag == "item" || tag == "track") {
                if let attrPath = attributeDict["Path"] ?? attributeDict["path"] ?? attributeDict["FilePath"] {
                    currentPlaylistPaths.append(attrPath)
                }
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

            if inTrack {
                if tag == "track" {
                    trackFieldsList.append(currentTrackFields)
                    currentTrackFields = [:]
                    inTrack = false
                } else if !text.isEmpty {
                    currentTrackFields[elementName] = text
                }
            } else if inPlaylist {
                if tag == "playlist" {
                    if !currentPlaylistName.isEmpty {
                        playlists.append(RawPlaylist(name: currentPlaylistName, paths: currentPlaylistPaths))
                    }
                    inPlaylist = false
                    currentPlaylistName = ""
                    currentPlaylistPaths = []
                } else if tag == "name" && !text.isEmpty && currentPlaylistName.isEmpty {
                    currentPlaylistName = text
                } else if (tag == "trackpath" || tag == "path" || tag == "location" || tag == "filepath") && !text.isEmpty {
                    currentPlaylistPaths.append(text)
                }
            }

            buffer = ""
            currentElement = ""
        }
    }

    private static func importNativeMusicBeeXML(
        data: Data,
        baseDirectory: URL?,
        sourceID: UUID?,
        rules: [PathRemappingRule],
        onProgress: ((_ done: Int, _ total: Int) throws -> Void)?
    ) throws -> MusicBeeImportResult {
        let delegate = NativeMusicBeeXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw PlaylistFileError(String(localized: "The file couldn't be read because its data appears damaged."))
        }

        var result = MusicBeeImportResult()
        var trackIDByCanonicalPath: [String: UUID] = [:]

        let songCount = delegate.trackFieldsList.count
        var elsewhereCount = 0
        for (index, fields) in delegate.trackFieldsList.enumerated() {
            if index > 0, index % 100 == 0 { try onProgress?(index, songCount) }
            var anyDict: [String: Any] = [:]
            for (k, v) in fields {
                anyDict[k] = v
            }
            guard let parsed = parsePlistTrackDict(anyDict, sourceID: sourceID, rules: rules, baseDirectory: baseDirectory) else {
                elsewhereCount += 1
                continue
            }
            if parsed.wasRemapped {
                result.remappedPathCount += 1
            }
            trackIDByCanonicalPath[CanonicalPath.key(parsed.track.filePath)] = parsed.track.id
            result.tracks.append(parsed.track)
        }
        if songCount > 0 { try onProgress?(songCount, songCount) }
        nameSongsElsewhere(elsewhereCount, in: &result)

        for rawPl in delegate.playlists {
            var ids: [UUID] = []
            for p in rawPl.paths {
                let remapped = ImporterPathRemapper.remap(p, rules: rules, baseDirectory: baseDirectory).path
                if let uuid = trackIDByCanonicalPath[CanonicalPath.key(remapped)] {
                    ids.append(uuid)
                }
            }
            result.manualPlaylists.append(ManualPlaylist(name: rawPl.name, trackIDs: ids))
        }

        return result
    }

    // MARK: - M3U8 / XSPF Remapped Parsers

    internal static func parseM3UWithRemapping(
        text: String,
        format: PlaylistFileFormat,
        defaultName: String,
        baseDirectory: URL,
        rules: [PathRemappingRule]
    ) -> ImportedPlaylist {
        let normalized = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var name = defaultName
        var entries: [PlaylistEntry] = []
        var pendingTitle: String?
        var pendingArtist: String?
        var pendingDuration: Double?

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("#PLAYLIST:") {
                let n = String(line.dropFirst("#PLAYLIST:".count)).trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { name = n }
                continue
            }

            if line.hasPrefix("#EXTINF:") {
                let rest = String(line.dropFirst("#EXTINF:".count))
                if let comma = rest.firstIndex(of: ",") {
                    let durStr = String(rest[..<comma]).trimmingCharacters(in: .whitespaces)
                    if let d = Double(durStr), d >= 0 { pendingDuration = d }
                    let label = String(rest[rest.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
                    if let sepRange = label.range(of: " - ") {
                        pendingArtist = String(label[..<sepRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                        pendingTitle = String(label[sepRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    } else if !label.isEmpty {
                        pendingTitle = label
                    }
                }
                continue
            }

            if line.hasPrefix("#") { continue }

            let resolved = ImporterPathRemapper.remap(line, rules: rules, baseDirectory: baseDirectory).path
            if !resolved.isEmpty {
                entries.append(PlaylistEntry(
                    filePath: resolved,
                    title: pendingTitle,
                    artist: pendingArtist,
                    durationSeconds: pendingDuration
                ))
            }
            pendingTitle = nil
            pendingArtist = nil
            pendingDuration = nil
        }

        return ImportedPlaylist(name: name, format: format, entries: entries)
    }

    private final class RemappedXSPFDelegate: NSObject, XMLParserDelegate {
        private static let maxBufferBytes = 1_048_576

        let baseDirectory: URL
        let rules: [PathRemappingRule]
        var playlistTitle: String?
        var entries: [PlaylistEntry] = []

        private var elementStack: [String] = []
        private var extensionDepth = 0
        private var trackDepth = 0
        private var buffer = ""
        private var curLocation = ""
        private var curTitle: String?
        private var curCreator: String?
        private var curAlbum: String?
        private var curDurationSec: Double?

        init(baseDirectory: URL, rules: [PathRemappingRule]) {
            self.baseDirectory = baseDirectory
            self.rules = rules
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let tag = elementName.lowercased()
            elementStack.append(tag)
            buffer = ""
            if tag == "extension" {
                extensionDepth += 1
                return
            }
            guard extensionDepth == 0 else { return }
            if tag == "track" {
                trackDepth += 1
                if trackDepth == 1 {
                    curLocation = ""
                    curTitle = nil
                    curCreator = nil
                    curAlbum = nil
                    curDurationSec = nil
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard extensionDepth == 0, buffer.utf8.count < Self.maxBufferBytes else { return }
            buffer.append(string)
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            guard extensionDepth == 0, buffer.utf8.count < Self.maxBufferBytes else { return }
            buffer.append(String(decoding: CDATABlock, as: UTF8.self))
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let tag = elementName.lowercased()
            let parent = elementStack.count >= 2 ? elementStack[elementStack.count - 2] : nil
            if !elementStack.isEmpty {
                elementStack.removeLast()
            }

            if extensionDepth > 0 {
                if tag == "extension" { extensionDepth -= 1 }
                buffer = ""
                return
            }

            let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)

            if trackDepth > 0 {
                if tag == "track" {
                    if trackDepth == 1, !curLocation.isEmpty {
                        // A place in XSPF is an address, also without "file://" in front: "My%20Song.mp3".
                        let isPlain = curLocation.contains("://") || curLocation.contains("\\")
                        let place = isPlain ? curLocation : curLocation.removingPercentEncoding ?? curLocation
                        let resolved = ImporterPathRemapper.remap(place, rules: rules, baseDirectory: baseDirectory).path
                        if !resolved.isEmpty {
                            entries.append(PlaylistEntry(
                                filePath: resolved,
                                title: curTitle,
                                artist: curCreator,
                                album: curAlbum,
                                durationSeconds: curDurationSec
                            ))
                        }
                    }
                    trackDepth -= 1
                } else if trackDepth == 1 && parent == "track" {
                    switch tag {
                    case "location":
                        if !text.isEmpty {
                            if curLocation.isEmpty {
                                curLocation = text
                            } else if !PlaylistFileIO.isLocalXSPFLocation(curLocation),
                                      PlaylistFileIO.isLocalXSPFLocation(text) {
                                curLocation = text
                            }
                        }
                    case "title":
                        if !text.isEmpty { curTitle = text }
                    case "creator":
                        if !text.isEmpty { curCreator = text }
                    case "album":
                        if !text.isEmpty { curAlbum = text }
                    case "duration":
                        if let ms = Double(text), ms.isFinite, ms >= 0 { curDurationSec = ms / 1000.0 }
                    default:
                        break
                    }
                }
            } else if tag == "title" && parent == "playlist" && !text.isEmpty && playlistTitle == nil {
                playlistTitle = text
            }
            buffer = ""
        }
    }

    internal static func parseXSPFWithRemapping(
        data: Data,
        defaultName: String,
        baseDirectory: URL,
        rules: [PathRemappingRule]
    ) throws -> ImportedPlaylist {
        let delegate = RemappedXSPFDelegate(baseDirectory: baseDirectory, rules: rules)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw PlaylistFileError(String(localized: "The file couldn't be read because its data appears damaged."))
        }
        return ImportedPlaylist(
            name: delegate.playlistTitle ?? defaultName,
            format: .xspf,
            entries: delegate.entries
        )
    }

    // MARK: - Value Extraction Helpers

    private static func detectFormat(ext: String, kindLower: String) -> AudioFormat {
        if kindLower.contains("apple lossless") { return .alac }
        if kindLower.contains("flac") { return .flac }
        if kindLower.contains("mpeg") || ext == "mp3" { return .mp3 }
        if kindLower.contains("aac") || ext == "m4a" || ext == "aac" { return .aac }
        return AudioFormat.from(fileExtension: ext)
    }

    private static func value(_ dict: [String: Any], keys: [String]) -> Any? {
        for key in keys {
            if let v = dict[key] { return v }
        }
        // Case-insensitive fallback
        let loweredTargets = Set(keys.map { $0.lowercased() })
        for (k, v) in dict where loweredTargets.contains(k.lowercased()) {
            return v
        }
        return nil
    }

    private static func stringValue(_ dict: [String: Any], keys: [String]) -> String? {
        guard let v = value(dict, keys: keys) else { return nil }
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        return nil
    }

    private static func intValue(_ dict: [String: Any], keys: [String]) -> Int? {
        guard let v = value(dict, keys: keys) else { return nil }
        if let i = v as? Int { return i }
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = Int(trimmed) { return i }
            if let d = Double(trimmed), d.isFinite { return Int(clamped: d.rounded()) }
        }
        return nil
    }

    private static func doubleValue(_ dict: [String: Any], keys: [String]) -> Double? {
        guard let v = value(dict, keys: keys) else { return nil }
        if let d = v as? Double { return d.isFinite ? d : nil }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let d = Double(trimmed), d.isFinite { return d }
        }
        return nil
    }

    private static func replayGainDbValue(_ dict: [String: Any], keys: [String]) -> Double? {
        guard let v = value(dict, keys: keys) else { return nil }
        if let d = v as? Double { return d.isFinite ? d : nil }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String {
            return TagParseHelpers.parseReplayGainDb(s)
        }
        return nil
    }

    private static func boolValue(_ dict: [String: Any], keys: [String]) -> Bool {
        guard let v = value(dict, keys: keys) else { return false }
        if let b = v as? Bool { return b }
        if let i = v as? Int { return i != 0 }
        if let s = v as? String { return TagParseHelpers.parseBoolFlag(s) }
        return false
    }

    private static func dateValue(_ dict: [String: Any], keys: [String]) -> Date? {
        guard let v = value(dict, keys: keys) else { return nil }
        if let date = v as? Date { return date }
        if let s = v as? String {
            return parseDateString(s)
        }
        return nil
    }

    internal static func parseDateString(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: trimmed) { return d }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }

        let formats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd",
            "MM/dd/yyyy HH:mm:ss",
            "yyyy/MM/dd HH:mm:ss"
        ]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        for fmt in formats {
            df.dateFormat = fmt
            if let d = df.date(from: trimmed) { return d }
        }
        return nil
    }
}

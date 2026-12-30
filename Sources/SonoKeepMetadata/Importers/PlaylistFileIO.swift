import Foundation
import SonoKeepCore

public enum PlaylistFileFormat: String, Codable, CaseIterable, Sendable, Hashable {
    case m3u
    case m3u8
    case pls
    case xspf
    case cue

    public var fileExtension: String { rawValue }

    public static func from(fileExtension ext: String) -> PlaylistFileFormat? {
        PlaylistFileFormat(rawValue: ext.lowercased())
    }
}

public struct PlaylistEntry: Codable, Sendable, Hashable {
    public var filePath: String
    public var title: String?
    public var artist: String?
    public var album: String?
    public var durationSeconds: Double?

    public init(
        filePath: String,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        durationSeconds: Double? = nil
    ) {
        self.filePath = filePath
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
    }
}

public struct ImportedPlaylist: Codable, Sendable, Hashable {
    public var name: String
    public var format: PlaylistFileFormat
    public var entries: [PlaylistEntry]

    public init(name: String, format: PlaylistFileFormat, entries: [PlaylistEntry]) {
        self.name = name
        self.format = format
        self.entries = entries
    }
}

/// Why a playlist file can't be read, in words for the person who chose it.
public struct PlaylistFileError: LocalizedError {
    public let errorDescription: String?

    init(_ message: String) { errorDescription = message }
}

public enum PlaylistFileIO {

    // MARK: - Import (M3U, M3U8, PLS, XSPF, CUE)

    public static func importPlaylist(from url: URL) throws -> ImportedPlaylist {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SonoKeepError.fileNotFound(url.path)
        }
        guard let format = PlaylistFileFormat.from(fileExtension: url.pathExtension) else {
            throw PlaylistFileError(String(localized: "Unsupported playlist format: .\(url.pathExtension)"))
        }

        let baseDir = url.deletingLastPathComponent()
        let defaultName = url.deletingPathExtension().lastPathComponent

        switch format {
        case .m3u, .m3u8:
            let data = try Data(contentsOf: url)
            let text = TextEncodingDetector.decode(data)
            return parseM3U(text: text, format: format, defaultName: defaultName, baseDirectory: baseDir)

        case .pls:
            let data = try Data(contentsOf: url)
            let text = TextEncodingDetector.decode(data)
            return parsePLS(text: text, defaultName: defaultName, baseDirectory: baseDir)

        case .xspf:
            let data = try Data(contentsOf: url)
            return try parseXSPF(data: data, defaultName: defaultName, baseDirectory: baseDir)

        case .cue:
            let sheet = try CueSheetEngine.parse(url: url)
            let entries = sheet.tracks.map { ct in
                let trackAudioFile = CueSheetEngine.audioFileName(for: ct, in: sheet)
                let resolvedAudio = resolvePath(trackAudioFile, relativeTo: baseDir)
                return PlaylistEntry(
                    filePath: resolvedAudio,
                    title: ct.title,
                    artist: ct.performer ?? sheet.albumPerformer,
                    album: sheet.albumTitle,
                    durationSeconds: ct.durationSeconds
                )
            }
            let name = sheet.albumTitle.isEmpty ? defaultName : sheet.albumTitle
            return ImportedPlaylist(name: name, format: .cue, entries: entries)
        }
    }

    // MARK: - Export (M3U, M3U8, PLS, XSPF, CUE)

    public static func exportPlaylist(
        name: String,
        tracks: [Track],
        to url: URL,
        format: PlaylistFileFormat,
        useRelativePaths: Bool = true
    ) throws {
        let baseDir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)

        let content: String
        switch format {
        case .m3u, .m3u8:
            content = serializeM3U(name: name, tracks: tracks, baseDirectory: baseDir, useRelativePaths: useRelativePaths)
        case .pls:
            content = serializePLS(tracks: tracks, baseDirectory: baseDir, useRelativePaths: useRelativePaths)
        case .xspf:
            content = serializeXSPF(name: name, tracks: tracks, baseDirectory: baseDir, useRelativePaths: useRelativePaths)
        case .cue:
            content = serializeCUEPlaylist(name: name, tracks: tracks, baseDirectory: baseDir, useRelativePaths: useRelativePaths)
        }

        let encoding: String.Encoding = (format == .m3u) ? .utf8 : .utf8
        try content.write(to: url, atomically: true, encoding: encoding)
    }

    // MARK: - M3U / M3U8

    private static func parseM3U(
        text: String,
        format: PlaylistFileFormat,
        defaultName: String,
        baseDirectory: URL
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
                    if let d = Double(durStr), d.isFinite, d >= 0 { pendingDuration = d }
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

            let resolved = resolvePath(line, relativeTo: baseDirectory)
            entries.append(PlaylistEntry(
                filePath: resolved,
                title: pendingTitle,
                artist: pendingArtist,
                durationSeconds: pendingDuration
            ))
            pendingTitle = nil
            pendingArtist = nil
            pendingDuration = nil
        }

        return ImportedPlaylist(name: name, format: format, entries: entries)
    }

    private static func serializeM3U(
        name: String,
        tracks: [Track],
        baseDirectory: URL,
        useRelativePaths: Bool
    ) -> String {
        var lines: [String] = ["#EXTM3U"]
        if !name.isEmpty {
            lines.append("#PLAYLIST:\(oneLine(name))")
        }
        for track in tracks {
            let dur = Int(clamped: track.effectiveDurationSeconds.rounded())
            let label = track.artistDisplay.isEmpty ? track.displayTitle : "\(track.artistDisplay) - \(track.displayTitle)"
            lines.append("#EXTINF:\(dur),\(oneLine(label))")
            let path = formatExportPath(track.filePath, relativeTo: baseDirectory, useRelative: useRelativePaths)
            // A line that starts with "#" is a comment in M3U, so a folder such as "#1 Hits" needs "./" in front. A space
            // there would be cut off.
            lines.append(path.hasPrefix("#") || path.hasPrefix(" ") ? "./" + path : path)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// An M3U8 list to give away: the songs under their place in the music folder, or under their file names.
    public static func portableM3U8(name: String, tracks: [Track]) -> String {
        var lines = ["#EXTM3U"]
        if !name.isEmpty { lines.append("#PLAYLIST:\(oneLine(name))") }
        for track in tracks {
            let label = track.artistDisplay.isEmpty ? track.displayTitle : "\(track.artistDisplay) - \(track.displayTitle)"
            lines.append("#EXTINF:\(Int(clamped: track.effectiveDurationSeconds.rounded())),\(oneLine(label))")
            let place = track.relativePath.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                ?? (track.filePath as NSString).lastPathComponent
            lines.append(place.hasPrefix("#") || place.hasPrefix(" ") ? "./" + place : place)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - PLS

    private static func parsePLS(
        text: String,
        defaultName: String,
        baseDirectory: URL
    ) -> ImportedPlaylist {
        let normalized = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var files: [Int: String] = [:]
        var titles: [Int: String] = [:]
        var lengths: [Int: Double] = [:]

        for rawLine in normalized.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("["), !line.hasPrefix(";") else { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            let lowerKey = key.lowercased()

            if lowerKey.hasPrefix("file"), let idx = Int(lowerKey.dropFirst(4)), !val.isEmpty {
                files[idx] = resolvePath(val, relativeTo: baseDirectory)
            } else if lowerKey.hasPrefix("title"), let idx = Int(lowerKey.dropFirst(5)) {
                titles[idx] = val
            } else if lowerKey.hasPrefix("length"), let idx = Int(lowerKey.dropFirst(6)), let d = Double(val), d.isFinite, d >= 0 {
                lengths[idx] = d
            }
        }

        let entries = files.keys.sorted().map { idx -> PlaylistEntry in
            let rawTitle = titles[idx]
            var artist: String?
            var title = rawTitle
            if let rt = rawTitle, let sep = rt.range(of: " - ") {
                artist = String(rt[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
                title = String(rt[sep.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
            return PlaylistEntry(
                filePath: files[idx]!,
                title: title,
                artist: artist,
                durationSeconds: lengths[idx]
            )
        }

        return ImportedPlaylist(name: defaultName, format: .pls, entries: entries)
    }

    private static func serializePLS(
        tracks: [Track],
        baseDirectory: URL,
        useRelativePaths: Bool
    ) -> String {
        var lines: [String] = ["[playlist]"]
        for (idx, track) in tracks.enumerated() {
            let n = idx + 1
            let path = formatExportPath(track.filePath, relativeTo: baseDirectory, useRelative: useRelativePaths)
            let label = track.artistDisplay.isEmpty ? track.displayTitle : "\(track.artistDisplay) - \(track.displayTitle)"
            let dur = Int(clamped: track.effectiveDurationSeconds.rounded())
            lines.append("File\(n)=\(path.hasPrefix(" ") ? "./" + path : path)")
            lines.append("Title\(n)=\(oneLine(label))")
            lines.append("Length\(n)=\(dur)")
        }
        lines.append("NumberOfEntries=\(tracks.count)")
        lines.append("Version=2")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - XSPF (XML Shareable Playlist Format)

    private final class XSPFParserDelegate: NSObject, XMLParserDelegate {
        private static let maxBufferBytes = 1_048_576

        let baseDirectory: URL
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
        private var curDurationMs: Double?

        init(baseDirectory: URL) {
            self.baseDirectory = baseDirectory
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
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
                    curDurationMs = nil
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

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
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
                        let resolved = PlaylistFileIO.resolvePath(curLocation, relativeTo: baseDirectory)
                        entries.append(PlaylistEntry(
                            filePath: resolved,
                            title: curTitle,
                            artist: curCreator,
                            album: curAlbum,
                            durationSeconds: curDurationMs
                        ))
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
                        if let ms = Double(text), ms.isFinite, ms >= 0 { curDurationMs = ms / 1000.0 }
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

    private static func parseXSPF(data: Data, defaultName: String, baseDirectory: URL) throws -> ImportedPlaylist {
        let delegate = XSPFParserDelegate(baseDirectory: baseDirectory)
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

    private static func serializeXSPF(
        name: String,
        tracks: [Track],
        baseDirectory: URL,
        useRelativePaths: Bool
    ) -> String {
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <playlist version="1" xmlns="http://xspf.org/ns/0/">
          <title>\(xmlEscape(name))</title>
          <trackList>

        """
        for track in tracks {
            let loc: String
            if useRelativePaths {
                let rel = formatExportPath(track.filePath, relativeTo: baseDirectory, useRelative: true)
                loc = rel.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? rel
            } else {
                loc = URL(fileURLWithPath: track.filePath).absoluteString
            }
            let durMs = Int(clamped: (track.effectiveDurationSeconds * 1000.0).rounded())
            xml += "    <track>\n"
            xml += "      <location>\(xmlEscape(loc))</location>\n"
            xml += "      <title>\(xmlEscape(track.displayTitle))</title>\n"
            if !track.artistDisplay.isEmpty {
                xml += "      <creator>\(xmlEscape(track.artistDisplay))</creator>\n"
            }
            if !track.album.isEmpty {
                xml += "      <album>\(xmlEscape(track.album))</album>\n"
            }
            if durMs > 0 {
                xml += "      <duration>\(durMs)</duration>\n"
            }
            xml += "    </track>\n"
        }
        xml += "  </trackList>\n</playlist>\n"
        return xml
    }

    private static func serializeCUEPlaylist(
        name: String,
        tracks: [Track],
        baseDirectory: URL,
        useRelativePaths: Bool
    ) -> String {
        var lines: [String] = []
        lines.append("TITLE \"\(oneLine(name).replacingOccurrences(of: "\"", with: "'"))\"")
        func frames(_ seconds: Double?) -> Int { max(0, Int(clamped: ((seconds ?? 0) * 75).rounded())) }
        var previous: (path: String, end: Int)?
        for (idx, track) in tracks.enumerated() {
            let exported = formatExportPath(track.filePath, relativeTo: baseDirectory, useRelative: useRelativePaths)
            let path = exported.hasPrefix(" ") ? "./" + exported : exported
            let fileType = track.format == .mp3 ? "MP3" : "WAVE"
            // A song out of the one file of an album begins where it begins in there. The song that follows on from it gets no
            // FILE line of its own, because players take that as the end of the one before.
            let start = frames(track.cueStartSeconds), end = frames(track.cueEndSeconds)
            if previous?.path != path || previous?.end != start || start == 0 {
                lines.append("FILE \"\(path)\" \(fileType)")
            }
            previous = (path, end)
            lines.append(String(format: "  TRACK %02d AUDIO", idx + 1))
            lines.append("    TITLE \"\(oneLine(track.displayTitle).replacingOccurrences(of: "\"", with: "'"))\"")
            if !track.artistDisplay.isEmpty {
                lines.append("    PERFORMER \"\(oneLine(track.artistDisplay).replacingOccurrences(of: "\"", with: "'"))\"")
            }
            lines.append(String(format: "    INDEX 01 %02d:%02d:%02d", start / 4_500, start / 75 % 60, start % 75))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Path Resolution & XML Escaping Helpers

    /// Returns true if an XSPF `<location>` string refers to a local file path or `file://` URI
    /// rather than a remote/network URI scheme (such as `http://`, `https://`, `ftp://`).
    internal static func isLocalXSPFLocation(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = trimmed[..<schemeRange.lowerBound]
            if let first = scheme.unicodeScalars.first,
               (first.value >= 0x41 && first.value <= 0x5A) || (first.value >= 0x61 && first.value <= 0x7A),
               scheme.unicodeScalars.allSatisfy({
                   ($0.value >= 0x41 && $0.value <= 0x5A)
                   || ($0.value >= 0x61 && $0.value <= 0x7A)
                   || ($0.value >= 0x30 && $0.value <= 0x39)
                   || $0 == "+" || $0 == "-" || $0 == "."
               }) {
                return scheme.lowercased() == "file"
            }
        }
        return true
    }

    internal static func resolvePath(_ raw: String, relativeTo baseDirectory: URL) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("file://") {
            let afterScheme = String(trimmed.dropFirst("file://".count))
            let localPath: String?
            if afterScheme.hasPrefix("/") {
                localPath = afterScheme
            } else if afterScheme.lowercased().hasPrefix("localhost/") {
                localPath = String(afterScheme.dropFirst("localhost".count))
            } else {
                localPath = nil
            }
            if let localPath {
                return localPath.removingPercentEncoding ?? localPath
            }
            if let url = URL(string: trimmed) {
                return url.path
            }
        }
        func absolute(_ path: String) -> String {
            (path.hasPrefix("/") ? URL(fileURLWithPath: path) : baseDirectory.appendingPathComponent(path)).standardizedFileURL.path
        }
        // "%41" and "\" are legal in a Mac file name, so a file with exactly this name wins.
        if trimmed.contains("%") || trimmed.contains("\\") {
            let asWritten = absolute(trimmed)
            if FileManager.default.fileExists(atPath: asWritten) { return asWritten }
        }
        // Convert Windows backslashes if playlist came from Windows MusicBee!
        let normalizedSlash = trimmed.replacingOccurrences(of: "\\", with: "/")
        return absolute(normalizedSlash.removingPercentEncoding ?? normalizedSlash)
    }

    /// The library songs a playlist file means, in its order. A song that isn't found at its path is looked for by file
    /// name; among several with the same name, the one whose folders match best wins, then the one with the same title.
    /// The songs of a CUE sheet all have the path of one audio file, so there the title decides.
    public static func matchTracks(_ entries: [PlaylistEntry], in library: [Track]) -> [UUID] {
        matches(for: entries, in: library).compactMap { $0 }
    }

    /// The same with a gap for every song that is not in the library.
    public static func matches(for entries: [PlaylistEntry], in library: [Track]) -> [UUID?] {
        let byPath = Dictionary(grouping: library) { $0.filePath.lowercased() }
        lazy var byFilename = Dictionary(grouping: library) { ($0.filePath as NSString).lastPathComponent.lowercased() }
        return entries.map { entry -> UUID? in
            let path = entry.filePath.lowercased()
            let samePath = byPath[path]
            let candidates = samePath ?? byFilename[(path as NSString).lastPathComponent] ?? []
            guard candidates.count > 1 || (samePath == nil && !candidates.isEmpty) else { return candidates.first?.id }
            let wanted = path.split(separator: "/").reversed()
            let title = entry.title?.lowercased()
            // An artist with " - " in the name was cut at the wrong place when the file was read.
            let label = entry.artist.map { "\($0) - \(entry.title ?? "")".lowercased() }
            func score(_ track: Track) -> (Int, Int, Int) {
                let shared = zip(wanted, track.filePath.lowercased().split(separator: "/").reversed()).prefix { $0 == $1 }.count
                let isTitle = (title != nil && track.title.lowercased() == title)
                    || (label != nil && "\(track.artistDisplay) - \(track.displayTitle)".lowercased() == label)
                // Two songs of one album can have the same title.
                let isLength = entry.durationSeconds.map { abs($0 - track.effectiveDurationSeconds) < 1 } ?? false
                return (shared, isTitle ? 1 : 0, isLength ? 1 : 0)
            }
            var best = candidates[0]
            var bestScore = score(best)
            for candidate in candidates.dropFirst() {
                let candidateScore = score(candidate)
                if candidateScore > bestScore { (best, bestScore) = (candidate, candidateScore) }
            }
            // "01 Track.mp3" of another album: other folders, another title and another length.
            if samePath == nil, bestScore == (1, 0, 0), let title, let seconds = entry.durationSeconds, seconds > 0,
               best.effectiveDurationSeconds > 0, abs(seconds - best.effectiveDurationSeconds) > 5,
               title != ((path as NSString).lastPathComponent as NSString).deletingPathExtension {
                return nil
            }
            return best.id
        }
    }

    internal static func formatExportPath(_ filePath: String, relativeTo baseDirectory: URL, useRelative: Bool) -> String {
        let target = URL(fileURLWithPath: filePath).standardizedFileURL
        guard useRelative else { return target.path }

        let baseComps = baseDirectory.standardizedFileURL.pathComponents
        let targetComps = target.pathComponents

        var common = 0
        while common < baseComps.count && common < targetComps.count && baseComps[common] == targetComps[common] {
            common += 1
        }
        // If no shared component beyond "/", fall back to absolute path
        guard common > 1 else { return target.path }

        let upLevels = baseComps.count - common
        var relParts = Array(repeating: "..", count: upLevels)
        relParts.append(contentsOf: targetComps.dropFirst(common))
        return relParts.joined(separator: "/")
    }

    /// A line break in a title would begin a new entry of the list.
    private static func oneLine(_ s: String) -> String {
        s.components(separatedBy: .newlines).joined(separator: " ")
    }

    private static func xmlEscape(_ s: String) -> String {
        // One control character, which XML does not allow, and no program can open the whole list.
        String(String.UnicodeScalarView(s.unicodeScalars.filter {
            $0.value >= 0x20 ? $0.value != 0xFFFE && $0.value != 0xFFFF : [0x09, 0x0A, 0x0D].contains($0.value)
        })).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

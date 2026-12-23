import Foundation

// MARK: - Streaming Playlist Match Models

/// Confidence level assigned to each imported playlist entry when matched against the local library.
public enum StreamingMatchConfidence: String, Codable, Sendable, Hashable, CaseIterable {
    case exact
    case strong
    case fuzzy
    case unmatched

    public var displayName: String {
        switch self {
        case .exact: return String(localized: "Exact")
        case .strong: return String(localized: "Strong")
        case .fuzzy: return String(localized: "Fuzzy")
        case .unmatched: return String(localized: "Missing")
        }
    }
}

/// Normalized track row parsed from a Spotify CSV export, M3U/M3U8 playlist, or plain text list.
public struct StreamingPlaylistEntry: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let index: Int
    public let title: String
    public let artist: String
    public let album: String
    public let durationMs: Int?
    public let rawLine: String?

    public init(
        id: UUID = UUID(),
        index: Int,
        title: String,
        artist: String,
        album: String = "",
        durationMs: Int? = nil,
        rawLine: String? = nil
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.rawLine = rawLine
    }
}

/// Match result for a single imported streaming playlist entry.
public struct StreamingTrackMatch: Sendable, Hashable, Identifiable {
    public var id: UUID { entry.id }
    public let entry: StreamingPlaylistEntry
    public let matchedTrack: Track?
    public let confidence: StreamingMatchConfidence
    public let score: Double
    public let matchReason: String

    public init(
        entry: StreamingPlaylistEntry,
        matchedTrack: Track?,
        confidence: StreamingMatchConfidence,
        score: Double,
        matchReason: String
    ) {
        self.entry = entry
        self.matchedTrack = matchedTrack
        self.confidence = confidence
        self.score = score
        self.matchReason = matchReason
    }
}

/// Missing tracks grouped by normalized `(artist, album)` for building a clean ownership checklist.
public struct MissingAlbumGroup: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let artist: String
    public let album: String
    public let missingTracks: [StreamingPlaylistEntry]

    public init(
        id: String,
        artist: String,
        album: String,
        missingTracks: [StreamingPlaylistEntry]
    ) {
        self.id = id
        self.artist = artist
        self.album = album
        self.missingTracks = missingTracks
    }
}

/// Complete report comparing an imported Spotify/Apple Music playlist against the local library.
public struct StreamingMatchReport: Sendable, Hashable {
    public let sourceName: String
    public let totalEntries: Int
    public let items: [StreamingTrackMatch]
    public let matchedTracks: [Track]
    public let unmatchedEntries: [StreamingPlaylistEntry]
    public let missingAlbums: [MissingAlbumGroup]

    public var matchedCount: Int { matchedTracks.count }
    public var unmatchedCount: Int { unmatchedEntries.count }
    public var exactCount: Int { items.filter { $0.confidence == .exact }.count }
    public var strongCount: Int { items.filter { $0.confidence == .strong }.count }
    public var fuzzyCount: Int { items.filter { $0.confidence == .fuzzy }.count }

    public init(
        sourceName: String,
        totalEntries: Int,
        items: [StreamingTrackMatch],
        matchedTracks: [Track],
        unmatchedEntries: [StreamingPlaylistEntry],
        missingAlbums: [MissingAlbumGroup]
    ) {
        self.sourceName = sourceName
        self.totalEntries = totalEntries
        self.items = items
        self.matchedTracks = matchedTracks
        self.unmatchedEntries = unmatchedEntries
        self.missingAlbums = missingAlbums
    }

    /// Generates a clean Markdown shopping checklist of albums not yet owned in the local library,
    /// grouped by Artist -> Album -> missing tracks, with zero tracking links.
    public func missingAlbumsChecklistMarkdown(title: String? = nil) -> String {
        let heading = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? sourceName

        var lines: [String] = []
        lines.append("# Missing Albums Checklist: \(heading)")
        lines.append("")

        if missingAlbums.isEmpty {
            lines.append("Matched all \(matchedCount) of \(totalEntries) tracks in your local library. No missing albums.")
            return lines.joined(separator: "\n") + "\n"
        }

        let albumWord = missingAlbums.count == 1 ? "album" : "albums"
        let missingWord = unmatchedCount == 1 ? "track" : "tracks"
        lines.append("Matched \(matchedCount) of \(totalEntries) tracks in your local library. \(unmatchedCount) missing \(missingWord) across \(missingAlbums.count) \(albumWord).")
        lines.append("")

        // Group MissingAlbumGroup entries by normalized artist while preserving alphabetical order
        var groupsByArtist: [(artist: String, albums: [MissingAlbumGroup])] = []
        var artistIndexByKey: [String: Int] = [:]

        for group in missingAlbums {
            let artistKey = FuzzySearchMatcher.normalize(group.artist, stripLeadingThe: true)
            if let existingIdx = artistIndexByKey[artistKey] {
                groupsByArtist[existingIdx].albums.append(group)
            } else {
                artistIndexByKey[artistKey] = groupsByArtist.count
                groupsByArtist.append((artist: group.artist, albums: [group]))
            }
        }

        for artistSection in groupsByArtist {
            lines.append("## \(artistSection.artist)")
            lines.append("")
            for albumGroup in artistSection.albums {
                lines.append("- [ ] **\(albumGroup.album)**")
                for track in albumGroup.missingTracks {
                    lines.append("  - [ ] \(track.title)")
                }
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }
}

// MARK: - Streaming Playlist Parser & Library Matcher

/// Pure-Swift importer and matcher for leaving Spotify / Apple Music:
/// parses Exportify / TuneMyMusic CSV exports, M3U/M3U8 playlists, and plain `Artist - Title` text lists,
/// matches them locally with diacritic/punctuation/leading-"The"/edition normalization + edit-distance fallback,
/// and builds a clean Markdown shopping checklist of missing albums.
public enum StreamingPlaylistMatcher {

    // MARK: - File & Text Parsing

    /// Reads and parses a CSV, M3U/M3U8, or plain text playlist file from disk.
    public static func parse(url: URL) throws -> (sourceName: String, entries: [StreamingPlaylistEntry]) {
        let rawData = try Data(contentsOf: url)
        let text: String
        if let utf8 = String(data: rawData, encoding: .utf8) {
            text = utf8
        } else if let latin1 = String(data: rawData, encoding: .isoLatin1) {
            text = latin1
        } else {
            text = String(decoding: rawData, as: UTF8.self)
        }
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.lowercased()
        let entries = parse(contents: text, fileExtension: ext)
        return (sourceName: name.isEmpty ? String(localized: "Imported Playlist") : name, entries: entries)
    }

    /// Auto-detects format (Spotify CSV, M3U/M3U8, or plain `Artist - Title` text) and parses entries.
    public static func parse(contents: String, fileExtension: String? = nil) -> [StreamingPlaylistEntry] {
        let cleaned = stripUTF8BOM(contents)
        let ext = fileExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() ?? ""

        if ext == "csv" {
            return parseSpotifyCSV(cleaned)
        }
        if ext == "m3u" || ext == "m3u8" {
            return parseM3U(cleaned)
        }

        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#EXTM3U") || trimmed.contains("#EXTINF:") {
            return parseM3U(cleaned)
        }
        if looksLikeSpotifyCSV(cleaned) {
            return parseSpotifyCSV(cleaned)
        }
        return parsePlainTextList(cleaned)
    }

    /// RFC 4180 CSV parser supporting quoted fields, embedded commas, embedded newlines, and `""` escaped quotes.
    public static func parseCSVRecords(_ text: String) -> [[String]] {
        let input = stripUTF8BOM(text)
        guard !input.isEmpty else { return [] }

        var records: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        var idx = input.startIndex
        while idx < input.endIndex {
            let ch = input[idx]
            if inQuotes {
                if ch == "\"" {
                    let next = input.index(after: idx)
                    if next < input.endIndex && input[next] == "\"" {
                        currentField.append("\"")
                        idx = input.index(after: next)
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\r" || ch == "\n" {
                    currentRow.append(currentField)
                    currentField = ""
                    if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        records.append(currentRow)
                    }
                    currentRow = []
                    if ch == "\r" {
                        let next = input.index(after: idx)
                        if next < input.endIndex && input[next] == "\n" {
                            idx = input.index(after: next)
                            continue
                        }
                    }
                } else {
                    currentField.append(ch)
                }
            }
            idx = input.index(after: idx)
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                records.append(currentRow)
            }
        }

        return records
    }

    /// Parses Exportify, TuneMyMusic, Soundiiz, and Apple Music CSV exports.
    public static func parseSpotifyCSV(_ text: String) -> [StreamingPlaylistEntry] {
        let rows = parseCSVRecords(text)
        guard rows.count >= 2 else { return [] }

        let headers = rows[0].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }

        let titleCol = firstMatchingColumn(in: headers, candidates: [
            "track name", "track", "song name", "song", "title", "name"
        ])
        let artistCol = firstMatchingColumn(in: headers, candidates: [
            "artist name(s)", "artist name", "artists", "artist", "track artist(s)", "track artist", "album artist name(s)"
        ])
        let albumCol = firstMatchingColumn(in: headers, candidates: [
            "album name", "album"
        ])
        let durationMsCol = firstMatchingColumn(in: headers, candidates: [
            "duration (ms)", "track duration (ms)", "duration_ms", "duration ms"
        ])
        let durationSecCol = firstMatchingColumn(in: headers, candidates: [
            "duration (sec)", "duration (s)", "duration_s", "duration"
        ])

        guard let tCol = titleCol else { return [] }

        var entries: [StreamingPlaylistEntry] = []
        entries.reserveCapacity(rows.count - 1)

        for row in rows.dropFirst() {
            let title = fieldValue(in: row, at: tCol)
            let artist = artistCol.map { fieldValue(in: row, at: $0) } ?? ""
            let album = albumCol.map { fieldValue(in: row, at: $0) } ?? ""
            guard !title.isEmpty || !artist.isEmpty else { continue }

            var durationMs: Int? = nil
            if let dCol = durationMsCol {
                let raw = fieldValue(in: row, at: dCol)
                if let parsed = Int(raw) {
                    durationMs = parsed
                } else if let dbl = Double(raw) {
                    durationMs = Int(clamped: dbl.rounded())
                }
            } else if let sCol = durationSecCol {
                let raw = fieldValue(in: row, at: sCol)
                durationMs = parseDurationToMs(raw)
            }

            entries.append(StreamingPlaylistEntry(
                index: entries.count,
                title: title,
                artist: artist,
                album: album,
                durationMs: durationMs
            ))
        }

        return entries
    }

    /// Parses M3U / M3U8 `#EXTINF` metadata lines (`Artist - Title`) and optional `#EXTALB` / `#EXTART` directives.
    public static func parseM3U(_ text: String) -> [StreamingPlaylistEntry] {
        let lines = stripUTF8BOM(text).components(separatedBy: .newlines)
        var entries: [StreamingPlaylistEntry] = []

        var pendingDurationMs: Int? = nil
        var pendingArtist: String? = nil
        var pendingTitle: String? = nil
        var pendingAlbum: String = ""
        var pendingRawLine: String? = nil

        func flushPendingIfNeeded() {
            guard let title = pendingTitle else { return }
            if !title.isEmpty {
                entries.append(StreamingPlaylistEntry(
                    index: entries.count,
                    title: title,
                    artist: pendingArtist ?? "",
                    album: pendingAlbum,
                    durationMs: pendingDurationMs,
                    rawLine: pendingRawLine
                ))
            }
            pendingDurationMs = nil
            pendingArtist = nil
            pendingTitle = nil
            pendingAlbum = ""
            pendingRawLine = nil
        }

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if trimmed.hasPrefix("#EXTINF:") {
                flushPendingIfNeeded()
                let afterPrefix = String(trimmed.dropFirst("#EXTINF:".count))
                if let commaIdx = afterPrefix.firstIndex(of: ",") {
                    let durationToken = afterPrefix[..<commaIdx]
                        .trimmingCharacters(in: .whitespaces)
                        .split(separator: " ")
                        .first
                        .map(String.init) ?? ""
                    if let secs = Double(durationToken), secs > 0 {
                        pendingDurationMs = Int(clamped: (secs * 1000.0).rounded())
                    }
                    let label = afterPrefix[afterPrefix.index(after: commaIdx)...]
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let (artist, title) = splitArtistAndTitle(label)
                    if !artist.isEmpty || pendingArtist == nil {
                        pendingArtist = artist
                    }
                    pendingTitle = title
                    pendingRawLine = trimmed
                }
            } else if trimmed.hasPrefix("#EXTALB:") {
                pendingAlbum = String(trimmed.dropFirst("#EXTALB:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if trimmed.hasPrefix("#EXTART:") {
                let art = String(trimmed.dropFirst("#EXTART:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !art.isEmpty { pendingArtist = art }
            } else if trimmed.hasPrefix("#") {
                continue
            } else {
                // Path or URI line following #EXTINF (or standalone path without #EXTINF)
                if pendingTitle != nil {
                    flushPendingIfNeeded()
                } else {
                    let stem = URL(fileURLWithPath: trimmed.replacingOccurrences(of: "\\", with: "/"))
                        .deletingPathExtension()
                        .lastPathComponent
                    let cleanedStem = stripLeadingTrackNumber(stem)
                    let (artist, title) = splitArtistAndTitle(cleanedStem)
                    if !title.isEmpty {
                        let resolvedArtist = artist.isEmpty ? (pendingArtist ?? "") : artist
                        entries.append(StreamingPlaylistEntry(
                            index: entries.count,
                            title: title,
                            artist: resolvedArtist,
                            album: pendingAlbum,
                            rawLine: trimmed
                        ))
                        pendingAlbum = ""
                        pendingArtist = nil
                    }
                }
            }
        }

        flushPendingIfNeeded()
        return entries
    }

    /// Parses plain-text `Artist - Title` lists (one track per line).
    public static func parsePlainTextList(_ text: String) -> [StreamingPlaylistEntry] {
        let lines = stripUTF8BOM(text).components(separatedBy: .newlines)
        var entries: [StreamingPlaylistEntry] = []

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let withoutBullet = stripLeadingListPrefix(trimmed)
            guard !withoutBullet.isEmpty else { continue }
            let (artist, title) = splitArtistAndTitle(withoutBullet)
            guard !title.isEmpty else { continue }
            entries.append(StreamingPlaylistEntry(
                index: entries.count,
                title: title,
                artist: artist,
                album: "",
                rawLine: trimmed
            ))
        }

        return entries
    }

    // MARK: - Library Matching Engine

    /// Matches `entries` against local `library` tracks in playlist order with 4 confidence tiers
    /// (`.exact`, `.strong`, `.fuzzy`, `.unmatched`) and builds missing-album groupings.
    public static func match(
        entries: [StreamingPlaylistEntry],
        against library: [Track],
        sourceName: String = String(localized: "Imported Playlist")
    ) -> StreamingMatchReport {
        let indexed = LibraryMatchIndex(tracks: library)

        var items: [StreamingTrackMatch] = []
        items.reserveCapacity(entries.count)
        var matchedTracks: [Track] = []
        var unmatchedEntries: [StreamingPlaylistEntry] = []

        for entry in entries {
            let result = indexed.match(entry)
            items.append(result)
            if let track = result.matchedTrack {
                matchedTracks.append(track)
            } else {
                unmatchedEntries.append(entry)
            }
        }

        let missingAlbums = buildMissingAlbums(from: unmatchedEntries)
        return StreamingMatchReport(
            sourceName: sourceName,
            totalEntries: entries.count,
            items: items,
            matchedTracks: matchedTracks,
            unmatchedEntries: unmatchedEntries,
            missingAlbums: missingAlbums
        )
    }

    // MARK: - Music String Normalization

    /// Diacritic-folded, punctuation-normalized, leading-"the" stripped normalization
    /// with optional removal of trailing edition/remaster/featuring suffixes.
    public static func normalizeMusicText(_ raw: String, stripEditionNoise: Bool = false) -> String {
        guard !raw.isEmpty else { return "" }
        let working = stripEditionNoise ? stripEditionSuffixes(raw) : raw
        let normalized = FuzzySearchMatcher.normalize(working, stripLeadingThe: true)
        if !normalized.isEmpty {
            return normalized
        }
        return FuzzySearchMatcher.normalize(raw, stripLeadingThe: true)
    }

    /// Splits a multi-artist string (e.g. `"Daft Punk; Pharrell Williams"` or `"Miles Davis, John Coltrane"`)
    /// into normalized individual artist keys plus the full joined normalized key.
    public static func normalizedArtistKeys(from raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        var keys: [String] = []
        var seen = Set<String>()

        let full = normalizeMusicText(raw, stripEditionNoise: false)
        if !full.isEmpty && seen.insert(full).inserted {
            keys.append(full)
        }

        // Split on common multi-artist delimiters used by Exportify, TuneMyMusic, and tags
        let unified = raw
            .replacingOccurrences(of: ";", with: "|")
            .replacingOccurrences(of: " feat. ", with: "|", options: .caseInsensitive)
            .replacingOccurrences(of: " ft. ", with: "|", options: .caseInsensitive)
            .replacingOccurrences(of: " featuring ", with: "|", options: .caseInsensitive)
            .replacingOccurrences(of: " & ", with: "|")
            .replacingOccurrences(of: " x ", with: "|", options: .caseInsensitive)

        for part in unified.split(separator: "|") {
            let norm = normalizeMusicText(String(part), stripEditionNoise: false)
            if !norm.isEmpty && seen.insert(norm).inserted {
                keys.append(norm)
            }
        }

        // Also split on commas when there are multiple tokens (while preserving whole "Earth, Wind & Fire" above)
        if raw.contains(",") {
            for part in raw.split(separator: ",") {
                let norm = normalizeMusicText(String(part), stripEditionNoise: false)
                if norm.count >= 2 && seen.insert(norm).inserted {
                    keys.append(norm)
                }
            }
        }

        return keys
    }

    // MARK: - Indexed Local Matcher

    private struct IndexedTrack {
        let track: Track
        let rawTitleFolded: String
        let rawArtistFolded: String
        let normTitle: String
        let coreTitle: String
        let coreTitleBytes: [UInt8]
        let artistKeys: Set<String>
        let primaryArtistKey: String
        let primaryArtistBytes: [UInt8]
        let normAlbum: String
        let durationSeconds: Double
    }

    private struct LibraryMatchIndex {
        let items: [IndexedTrack]
        let byExactKey: [String: [Int]]
        let byCoreTitle: [String: [Int]]
        let byArtistKey: [String: [Int]]
        let byAlbumKey: [String: [Int]]
        let byTitleToken: [String: [Int]]

        init(tracks: [Track]) {
            var indexed: [IndexedTrack] = []
            indexed.reserveCapacity(tracks.count)

            var exactMap: [String: [Int]] = [:]
            var coreTitleMap: [String: [Int]] = [:]
            var artistMap: [String: [Int]] = [:]
            var albumMap: [String: [Int]] = [:]
            var tokenMap: [String: [Int]] = [:]

            for (idx, track) in tracks.enumerated() {
                let displayTitle = track.displayTitle
                let displayArtist = track.artistDisplay.isEmpty
                    ? AlbumGrouper.resolvedAlbumArtist(for: track)
                    : track.artistDisplay

                let rawTitleFolded = displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let rawArtistFolded = displayArtist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let normTitle = StreamingPlaylistMatcher.normalizeMusicText(displayTitle, stripEditionNoise: false)
                let coreTitle = StreamingPlaylistMatcher.normalizeMusicText(displayTitle, stripEditionNoise: true)

                var artistKeySet = Set<String>()
                var orderedArtistKeys: [String] = []
                for artist in track.artists {
                    for k in StreamingPlaylistMatcher.normalizedArtistKeys(from: artist) {
                        if artistKeySet.insert(k).inserted { orderedArtistKeys.append(k) }
                    }
                }
                for albumArtist in track.albumArtists {
                    for k in StreamingPlaylistMatcher.normalizedArtistKeys(from: albumArtist) {
                        if artistKeySet.insert(k).inserted { orderedArtistKeys.append(k) }
                    }
                }
                for k in StreamingPlaylistMatcher.normalizedArtistKeys(from: displayArtist) {
                    if artistKeySet.insert(k).inserted { orderedArtistKeys.append(k) }
                }

                let primaryArtist = orderedArtistKeys.first ?? ""
                let baseAlbum = AlbumGrouper.stripDiscSuffix(from: track.album).baseTitle
                let normAlbum = StreamingPlaylistMatcher.normalizeMusicText(baseAlbum, stripEditionNoise: true)

                let entry = IndexedTrack(
                    track: track,
                    rawTitleFolded: rawTitleFolded,
                    rawArtistFolded: rawArtistFolded,
                    normTitle: normTitle,
                    coreTitle: coreTitle,
                    coreTitleBytes: Array(coreTitle.utf8),
                    artistKeys: artistKeySet,
                    primaryArtistKey: primaryArtist,
                    primaryArtistBytes: Array(primaryArtist.utf8),
                    normAlbum: normAlbum,
                    durationSeconds: track.effectiveDurationSeconds
                )
                indexed.append(entry)

                if !normTitle.isEmpty {
                    for aKey in artistKeySet {
                        exactMap["\(normTitle)|\(aKey)", default: []].append(idx)
                    }
                }
                if !coreTitle.isEmpty {
                    coreTitleMap[coreTitle, default: []].append(idx)
                    for token in FuzzySearchMatcher.tokenize(coreTitle) where token.count >= 3 {
                        tokenMap[token, default: []].append(idx)
                    }
                }
                for aKey in artistKeySet {
                    artistMap[aKey, default: []].append(idx)
                }
                if !normAlbum.isEmpty {
                    albumMap[normAlbum, default: []].append(idx)
                }
            }

            self.items = indexed
            self.byExactKey = exactMap
            self.byCoreTitle = coreTitleMap
            self.byArtistKey = artistMap
            self.byAlbumKey = albumMap
            self.byTitleToken = tokenMap
        }

        func match(_ entry: StreamingPlaylistEntry) -> StreamingTrackMatch {
            let normTitle = StreamingPlaylistMatcher.normalizeMusicText(entry.title, stripEditionNoise: false)
            let coreTitle = StreamingPlaylistMatcher.normalizeMusicText(entry.title, stripEditionNoise: true)
            let queryArtistKeys = StreamingPlaylistMatcher.normalizedArtistKeys(from: entry.artist)
            let queryArtistSet = Set(queryArtistKeys)
            let primaryQueryArtist = queryArtistKeys.first ?? ""
            let baseQueryAlbum = AlbumGrouper.stripDiscSuffix(from: entry.album).baseTitle
            let normAlbum = StreamingPlaylistMatcher.normalizeMusicText(baseQueryAlbum, stripEditionNoise: true)
            let queryDurationSec = entry.durationMs.map { Double($0) / 1000.0 }

            guard !normTitle.isEmpty || !coreTitle.isEmpty else {
                return StreamingTrackMatch(
                    entry: entry,
                    matchedTrack: nil,
                    confidence: .unmatched,
                    score: 0.0,
                    matchReason: "Empty track title"
                )
            }

            // 1. Exact normalized title + artist match
            if !normTitle.isEmpty && !queryArtistKeys.isEmpty {
                var exactCandidates: [Int] = []
                var seen = Set<Int>()
                for aKey in queryArtistKeys {
                    if let hits = byExactKey["\(normTitle)|\(aKey)"] {
                        for idx in hits where seen.insert(idx).inserted {
                            exactCandidates.append(idx)
                        }
                    }
                }
                if let bestIdx = pickBestCandidate(
                    exactCandidates,
                    normAlbum: normAlbum,
                    queryDurationSec: queryDurationSec
                ) {
                    let isRawExact = items[bestIdx].rawTitleFolded == entry.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        && items[bestIdx].rawArtistFolded == entry.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return StreamingTrackMatch(
                        entry: entry,
                        matchedTrack: items[bestIdx].track,
                        confidence: .exact,
                        score: isRawExact ? 1.0 : 0.98,
                        matchReason: isRawExact ? "Exact title and artist" : "Normalized title and artist"
                    )
                }
            }

            // 2. Strong match: core title (edition/remaster stripped) + artist overlap
            if !coreTitle.isEmpty, let coreHits = byCoreTitle[coreTitle], !coreHits.isEmpty {
                let artistMatches = coreHits.filter { idx in
                    if queryArtistSet.isEmpty { return true }
                    return !items[idx].artistKeys.isDisjoint(with: queryArtistSet)
                }
                if let bestIdx = pickBestCandidate(
                    artistMatches,
                    normAlbum: normAlbum,
                    queryDurationSec: queryDurationSec
                ) {
                    return StreamingTrackMatch(
                        entry: entry,
                        matchedTrack: items[bestIdx].track,
                        confidence: .strong,
                        score: 0.92,
                        matchReason: queryArtistSet.isEmpty ? "Title match" : "Normalized title (edition-folded) and artist"
                    )
                }

                // 2b. Strong match: album + title match (e.g. collaboration or compilation artist difference)
                if !normAlbum.isEmpty {
                    let albumMatches = coreHits.filter { items[$0].normAlbum == normAlbum }
                    if let bestIdx = pickBestCandidate(
                        albumMatches,
                        normAlbum: normAlbum,
                        queryDurationSec: queryDurationSec
                    ) {
                        return StreamingTrackMatch(
                            entry: entry,
                            matchedTrack: items[bestIdx].track,
                            confidence: .strong,
                            score: 0.88,
                            matchReason: "Album and title match"
                        )
                    }
                }
            }

            // 3. Fuzzy edit-distance fallback
            var candidateIndices = Set<Int>()
            for aKey in queryArtistKeys {
                if let hits = byArtistKey[aKey] {
                    candidateIndices.formUnion(hits)
                }
            }
            if !normAlbum.isEmpty, let albumHits = byAlbumKey[normAlbum] {
                candidateIndices.formUnion(albumHits)
            }
            // Also gather tracks sharing rare title tokens (handles typos in artist name)
            let titleTokens = FuzzySearchMatcher.tokenize(coreTitle).filter { $0.count >= 3 }
            for tok in titleTokens {
                if let hits = byTitleToken[tok], hits.count <= 400 {
                    candidateIndices.formUnion(hits)
                }
            }
            // For small libraries where even all tokens had typos, scan full catalog safely
            if candidateIndices.isEmpty && items.count <= 2000 {
                candidateIndices = Set(0..<items.count)
            }

            let queryTitleBytes = Array(coreTitle.utf8)
            let queryArtistBytes = Array(primaryQueryArtist.utf8)

            var bestFuzzy: (idx: Int, score: Double, reason: String)? = nil

            for idx in candidateIndices {
                let candidate = items[idx]
                let titleSim = similarity(queryTitleBytes, candidate.coreTitleBytes)
                guard titleSim >= 0.72 else { continue }

                let artistSim: Double
                let albumExact = !normAlbum.isEmpty && candidate.normAlbum == normAlbum
                if queryArtistSet.isEmpty {
                    artistSim = albumExact ? 0.95 : 0.75
                } else if !candidate.artistKeys.isDisjoint(with: queryArtistSet) {
                    artistSim = 1.0
                } else {
                    var bestASim = similarity(queryArtistBytes, candidate.primaryArtistBytes)
                    for qA in queryArtistKeys {
                        let qBytes = Array(qA.utf8)
                        for cA in candidate.artistKeys {
                            if cA.contains(qA) || qA.contains(cA) {
                                bestASim = max(bestASim, 0.86)
                            } else {
                                let s = similarity(qBytes, Array(cA.utf8))
                                if s > bestASim { bestASim = s }
                            }
                        }
                    }
                    artistSim = bestASim
                }

                let passesGate: Bool
                if artistSim >= 0.72 && titleSim >= 0.72 {
                    passesGate = true
                } else if albumExact && titleSim >= 0.78 {
                    passesGate = true
                } else {
                    passesGate = false
                }
                guard passesGate else { continue }

                var combined = titleSim * 0.62 + artistSim * 0.33 + (albumExact ? 0.05 : 0.0)
                if let qDur = queryDurationSec, qDur > 0, candidate.durationSeconds > 0 {
                    let diff = abs(qDur - candidate.durationSeconds)
                    if diff <= 5.0 {
                        combined += 0.03
                    } else if diff > 60.0 {
                        combined -= 0.08
                    }
                }
                let clamped = max(0.0, min(0.84, combined))
                guard clamped >= 0.68 else { continue }

                if let current = bestFuzzy {
                    if clamped > current.score
                        || (abs(clamped - current.score) < 0.005 && isPreferredTrack(candidate.track, over: items[current.idx].track)) {
                        bestFuzzy = (idx, clamped, albumExact ? "Fuzzy title on matching album" : "Fuzzy title and artist match")
                    }
                } else {
                    bestFuzzy = (idx, clamped, albumExact ? "Fuzzy title on matching album" : "Fuzzy title and artist match")
                }
            }

            if let winner = bestFuzzy {
                return StreamingTrackMatch(
                    entry: entry,
                    matchedTrack: items[winner.idx].track,
                    confidence: .fuzzy,
                    score: winner.score,
                    matchReason: winner.reason
                )
            }

            return StreamingTrackMatch(
                entry: entry,
                matchedTrack: nil,
                confidence: .unmatched,
                score: 0.0,
                matchReason: "Not found in local library"
            )
        }

        private func pickBestCandidate(
            _ indices: [Int],
            normAlbum: String,
            queryDurationSec: Double?
        ) -> Int? {
            guard !indices.isEmpty else { return nil }
            if indices.count == 1 { return indices[0] }

            return indices.max { lhsIdx, rhsIdx in
                let lhs = items[lhsIdx]
                let rhs = items[rhsIdx]

                let lhsAlbumHit = !normAlbum.isEmpty && lhs.normAlbum == normAlbum
                let rhsAlbumHit = !normAlbum.isEmpty && rhs.normAlbum == normAlbum
                if lhsAlbumHit != rhsAlbumHit { return !lhsAlbumHit }

                if let qDur = queryDurationSec, qDur > 0,
                   lhs.durationSeconds > 0, rhs.durationSeconds > 0 {
                    let lhsDiff = abs(lhs.durationSeconds - qDur)
                    let rhsDiff = abs(rhs.durationSeconds - qDur)
                    if abs(lhsDiff - rhsDiff) > 4.0 {
                        return lhsDiff > rhsDiff
                    }
                }

                return !isPreferredTrack(lhs.track, over: rhs.track)
            }
        }

        private func isPreferredTrack(_ lhs: Track, over rhs: Track) -> Bool {
            if lhs.isOffline != rhs.isOffline { return !lhs.isOffline }
            let lhsLossless = lhs.isLossless || lhs.format.isLossless
            let rhsLossless = rhs.isLossless || rhs.format.isLossless
            if lhsLossless != rhsLossless { return lhsLossless }
            if lhs.sampleRate != rhs.sampleRate { return lhs.sampleRate > rhs.sampleRate }
            if lhs.bitDepth != rhs.bitDepth { return lhs.bitDepth > rhs.bitDepth }
            if lhs.bitrateKbps != rhs.bitrateKbps { return lhs.bitrateKbps > rhs.bitrateKbps }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        private func similarity(_ a: [UInt8], _ b: [UInt8]) -> Double {
            let maxLen = max(a.count, b.count)
            guard maxLen > 0 else { return 0.0 }
            if a == b { return 1.0 }
            let maxDist = max(1, min(6, Int(clamped: ceil(Double(maxLen) * 0.30))))
            guard let dist = FuzzySearchMatcher.damerauLevenshtein(a, b, maxDistance: maxDist) else {
                return 0.0
            }
            return max(0.0, 1.0 - (Double(dist) / Double(maxLen)))
        }
    }

    // MARK: - Missing Album Grouping

    private static func buildMissingAlbums(from unmatched: [StreamingPlaylistEntry]) -> [MissingAlbumGroup] {
        guard !unmatched.isEmpty else { return [] }

        struct Bucket {
            var artist: String
            var album: String
            var tracks: [StreamingPlaylistEntry]
            var seenTitleKeys: Set<String>
        }

        var buckets: [String: Bucket] = [:]

        for entry in unmatched {
            let cleanArtist = entry.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayArtist = cleanArtist.isEmpty ? "Unknown Artist" : cleanArtist

            let cleanAlbum = AlbumGrouper.stripDiscSuffix(from: entry.album).baseTitle
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let displayAlbum = cleanAlbum.isEmpty ? "Unspecified Album" : cleanAlbum

            let artistKey = normalizeMusicText(displayArtist, stripEditionNoise: false)
            let albumKey = normalizeMusicText(displayAlbum, stripEditionNoise: true)
            let groupKey = "\(artistKey)|\(albumKey)"
            let titleKey = normalizeMusicText(entry.title, stripEditionNoise: true)

            if var existing = buckets[groupKey] {
                if titleKey.isEmpty || existing.seenTitleKeys.insert(titleKey).inserted {
                    existing.tracks.append(entry)
                }
                buckets[groupKey] = existing
            } else {
                var seenTitles = Set<String>()
                if !titleKey.isEmpty { seenTitles.insert(titleKey) }
                buckets[groupKey] = Bucket(
                    artist: displayArtist,
                    album: displayAlbum,
                    tracks: [entry],
                    seenTitleKeys: seenTitles
                )
            }
        }

        return buckets.map { key, bucket in
            MissingAlbumGroup(
                id: key,
                artist: bucket.artist,
                album: bucket.album,
                missingTracks: bucket.tracks
            )
        }
        .sorted { lhs, rhs in
            let aCmp = lhs.artist.localizedStandardCompare(rhs.artist)
            if aCmp != .orderedSame { return aCmp == .orderedAscending }
            return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
        }
    }

    // MARK: - Parsing Utilities

    private static func stripUTF8BOM(_ text: String) -> String {
        if text.hasPrefix("\u{FEFF}") {
            return String(text.dropFirst())
        }
        return text
    }

    private static func looksLikeSpotifyCSV(_ text: String) -> Bool {
        guard let firstLine = text.components(separatedBy: .newlines).first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            return false
        }
        let lower = firstLine.lowercased()
        let hasComma = lower.contains(",")
        let hasTrackCol = lower.contains("track name") || lower.contains("song name") || lower.contains("\"title\"") || lower.hasPrefix("title,") || lower.hasPrefix("track,")
        let hasArtistCol = lower.contains("artist name") || lower.contains("artist")
        return hasComma && hasTrackCol && hasArtistCol
    }

    private static func firstMatchingColumn(in headers: [String], candidates: [String]) -> Int? {
        for candidate in candidates {
            if let idx = headers.firstIndex(of: candidate) {
                return idx
            }
        }
        return nil
    }

    private static func fieldValue(in row: [String], at index: Int) -> String {
        guard row.indices.contains(index) else { return "" }
        return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseDurationToMs(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 {
                return Int(clamped: ((parts[0] * 60.0 + parts[1]) * 1000.0).rounded())
            } else if parts.count == 3 {
                return Int(clamped: ((parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]) * 1000.0).rounded())
            }
            return nil
        }
        if let val = Double(trimmed), val > 0 {
            // Heuristic: values >= 10_000 are likely already milliseconds
            if val >= 10_000 {
                return Int(clamped: val.rounded())
            }
            return Int(clamped: (val * 1000.0).rounded())
        }
        return nil
    }

    private static func splitArtistAndTitle(_ line: String) -> (artist: String, title: String) {
        let separators = [" - ", " \u{2013} ", " \u{2014} "]
        for sep in separators {
            if let range = line.range(of: sep) {
                let artist = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let title = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !artist.isEmpty && !title.isEmpty {
                    return (artist, title)
                }
            }
        }
        return ("", line.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func stripLeadingTrackNumber(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"^\s*\d{1,3}\s*[\.\-\)]\s*"#) else {
            return text
        }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let leadingListPrefixRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "^\\s*(?:\\d{1,4}[\\.\\)]\\s+|[\\-\\*\u{2022}]\\s+)"
    )

    private static func stripLeadingListPrefix(_ text: String) -> String {
        guard let regex = leadingListPrefixRegex else {
            return text
        }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let editionNoisePatterns: [NSRegularExpression] = {
        let patterns = [
            #"(?i)\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring)\s+[^\)\]]+[\)\]]"#,
            #"(?i)\s*[\(\[]\s*(?:\d{4}\s+)?(?:remaster(?:ed)?|deluxe|expanded|anniversary|bonus\s+track|radio\s+edit|album\s+version|single\s+version|mono|stereo|explicit|clean)[^\)\]]*[\)\]]"#,
            #"(?i)\s+-\s+(?:\d{4}\s+)?(?:remaster(?:ed)?(?:\s+\d{4})?|deluxe(?:\s+edition)?|bonus\s+track|radio\s+edit|single\s+version|album\s+version|mono|stereo)\b.*$"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static func stripEditionSuffixes(_ raw: String) -> String {
        var working = raw
        for regex in editionNoisePatterns {
            let ns = working as NSString
            let range = NSRange(location: 0, length: ns.length)
            working = regex.stringByReplacingMatches(in: working, range: range, withTemplate: "")
        }
        return working.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

import Foundation
import os
import SQLite3

// MARK: - LibraryDatabase Virtualized Summary Query Extensions

extension LibraryDatabase {

    /// Covering lightweight column list for `TrackRowSummary` projections.
    /// Zero waveform blobs, zero lyrics, zero JSON array decoding.
    internal static let trackRowSummarySelectColumnsSQL: String = """
    t.rowid,
    t.id,
    CASE WHEN t.title != '' THEN t.title ELSE t.effective_sort_title END,
    t.artist_display,
    t.album,
    t.album_artist_display,
    t.genre_display,
    t.year,
    CASE WHEN t.cue_start_seconds IS NOT NULL AND t.cue_end_seconds IS NOT NULL AND t.cue_end_seconds > t.cue_start_seconds
         THEN (t.cue_end_seconds - t.cue_start_seconds)
         ELSE t.duration_seconds END,
    t.track_number,
    t.disc_number,
    t.format,
    t.sample_rate,
    t.bit_depth,
    t.bitrate_kbps,
    t.is_lossless,
    t.is_hires,
    t.is_offline,
    t.rating,
    t.play_count,
    t.is_loved,
    t.dynamic_range_dr,
    t.spectral_verdict,
    t.album_type,
    t.resume_position_seconds,
    t.date_added,
    t.composer_display,
    t.work,
    t.movement,
    t.conductors_json,
    t.replaygain_track_db,
    t.is_skipped_in_automation,
    t.file_path,
    t.disc_total,
    t.movement_number,
    t.replaygain_album_db,
    t.effective_cutoff_hz
    """

    internal static func readTrackRowSummary(from stmt: OpaquePointer) -> (rowID: Int64, summary: TrackRowSummary) {
        let rowID = columnInt64(stmt, 0)
        let id = columnUUID(stmt, 1) ?? UUID()
        let title = columnString(stmt, 2)
        let artist = columnString(stmt, 3)
        let album = columnString(stmt, 4)
        let albumArtist = columnString(stmt, 5)
        let genre = columnString(stmt, 6)
        let year = columnOptionalInt(stmt, 7)
        let duration = columnDouble(stmt, 8)
        let trackNumber = columnOptionalInt(stmt, 9)
        let discNumber = columnOptionalInt(stmt, 10)
        let format = AudioFormat(rawValue: columnString(stmt, 11)) ?? .unknown
        let sampleRate = columnInt(stmt, 12)
        let bitDepth = columnInt(stmt, 13)
        let bitrateKbps = columnInt(stmt, 14)
        let isLossless = columnBool(stmt, 15) || format.isLossless
        let isHiRes = columnBool(stmt, 16)
        let isOffline = columnBool(stmt, 17)
        let rating = columnInt(stmt, 18)
        let playCount = columnInt(stmt, 19)
        let loved = columnBool(stmt, 20)
        let dynamicRange = columnOptionalInt(stmt, 21)
        let spectralVerdict = columnOptionalString(stmt, 22)
        let albumType = columnOptionalString(stmt, 23)
        let resumePos = columnOptionalDouble(stmt, 24)
        let dateAdded = columnOptionalDate(stmt, 25)
        let composer = columnString(stmt, 26)
        let work = columnString(stmt, 27)
        let movement = columnString(stmt, 28)
        let conductor = decodeStringArray(columnString(stmt, 29)).joined(separator: "; ")
        let replayGainTrackDb = columnOptionalDouble(stmt, 30)
        let isSkippedInAutomation = columnBool(stmt, 31)

        var summary = TrackRowSummary(
            id: id,
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            genre: genre,
            year: year,
            duration: duration,
            trackNumber: trackNumber,
            discNumber: discNumber,
            format: format,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            bitrateKbps: bitrateKbps,
            isLossless: isLossless,
            isHiRes: isHiRes,
            isOffline: isOffline,
            rating: rating,
            playCount: playCount,
            loved: loved,
            isSkippedInAutomation: isSkippedInAutomation,
            dynamicRange: dynamicRange,
            spectralVerdict: spectralVerdict,
            albumType: albumType,
            resumePositionSeconds: resumePos,
            dateAdded: dateAdded,
            composer: composer,
            work: work,
            movement: movement,
            conductor: conductor,
            replayGainTrackDb: replayGainTrackDb
        )
        summary.filePath = columnString(stmt, 32)
        summary.discTotal = columnOptionalInt(stmt, 33)
        summary.movementNumber = columnOptionalInt(stmt, 34)
        summary.replayGainAlbumDb = columnOptionalDouble(stmt, 35)
        summary.effectiveCutoffHz = columnOptionalDouble(stmt, 36)
        return (rowID, summary)
    }

    internal static func buildSQLFilterClauses(
        hints: [SearchSQLPrefilter],
        sourceID: UUID?
    ) -> (clauses: [String], binds: [(OpaquePointer, Int32) -> Void]) {
        var clauses: [String] = []
        var bindActions: [(OpaquePointer, Int32) -> Void] = []

        if let sourceID {
            clauses.append("t.source_id = ?")
            let sid = sourceID.uuidString
            bindActions.append { stmt, idx in Self.bindText(stmt, idx, sid) }
        }

        for hint in hints {
            switch hint {
            case .year(let c):
                appendNumericPrefilterSQL(column: "t.year", constraint: c, clauses: &clauses, binds: &bindActions)
            case .originalYear(let c):
                appendNumericPrefilterSQL(column: "t.original_year", constraint: c, clauses: &clauses, binds: &bindActions)
            case .rating(let c):
                appendNumericPrefilterSQL(column: "t.rating", constraint: c, clauses: &clauses, binds: &bindActions)
            case .plays(let c):
                appendNumericPrefilterSQL(column: "t.play_count", constraint: c, clauses: &clauses, binds: &bindActions)
            case .skips(let c):
                appendNumericPrefilterSQL(column: "t.skip_count", constraint: c, clauses: &clauses, binds: &bindActions)
            case .bitrate(let c):
                appendNumericPrefilterSQL(column: "t.bitrate_kbps", constraint: c, clauses: &clauses, binds: &bindActions)
            case .sampleRate(let c):
                appendNumericPrefilterSQL(column: "t.sample_rate", constraint: c, clauses: &clauses, binds: &bindActions)
            case .bitDepth(let c):
                appendNumericPrefilterSQL(column: "t.bit_depth", constraint: c, clauses: &clauses, binds: &bindActions)
            case .bpm(let c):
                appendNumericPrefilterSQL(column: "t.bpm", constraint: c, clauses: &clauses, binds: &bindActions)
            case .duration(let c):
                let expr = "(CASE WHEN t.cue_start_seconds IS NOT NULL AND t.cue_end_seconds IS NOT NULL AND t.cue_end_seconds > t.cue_start_seconds THEN (t.cue_end_seconds - t.cue_start_seconds) ELSE t.duration_seconds END)"
                appendNumericPrefilterSQL(column: expr, constraint: c, clauses: &clauses, binds: &bindActions)
            case .dynamicRange(let c):
                appendNumericPrefilterSQL(column: "t.dynamic_range_dr", constraint: c, clauses: &clauses, binds: &bindActions)
            case .isLossless(let flag):
                let expr = "(t.is_lossless = 1 OR t.format IN ('flac','alac','wav','aiff','wavpack','ape','dsf','dff'))"
                clauses.append(flag ? expr : "NOT \(expr)")
            case .isHiRes(let flag):
                let expr = "(t.is_hires = 1 OR t.format IN ('dsf','dff') OR ((t.is_lossless = 1 OR t.format IN ('flac','alac','wav','aiff','wavpack','ape','dsf','dff')) AND (t.sample_rate > 48000 OR t.bit_depth > 16)))"
                clauses.append(flag ? expr : "NOT \(expr)")
            case .isOffline(let flag):
                clauses.append("t.is_offline = \(flag ? 1 : 0)")
            case .isCorrupt(let flag):
                clauses.append("t.is_corrupt = \(flag ? 1 : 0)")
            case .isLoved(let flag):
                clauses.append("t.is_loved = \(flag ? 1 : 0)")
            case .isCompilation(let flag):
                clauses.append("t.is_compilation = \(flag ? 1 : 0)")
            case .hasArtwork(let flag):
                clauses.append(flag ? "(t.has_front_cover = 1 OR t.artwork_hash IS NOT NULL)" : "(t.has_front_cover = 0 AND t.artwork_hash IS NULL)")
            case .hasLyrics(let flag):
                let expr = "((t.lyrics_plain IS NOT NULL AND TRIM(t.lyrics_plain) != '') OR (t.lyrics_synced_lrc IS NOT NULL AND TRIM(t.lyrics_synced_lrc) != ''))"
                clauses.append(flag ? expr : "NOT \(expr)")
            case .hasReplayGain(let flag):
                clauses.append(flag ? "(t.replaygain_track_db IS NOT NULL OR t.replaygain_album_db IS NOT NULL)" : "(t.replaygain_track_db IS NULL AND t.replaygain_album_db IS NULL)")
            case .formats(let list):
                if list.count == 1 {
                    clauses.append("t.format = ?")
                    let fmt = list[0]
                    bindActions.append { stmt, idx in Self.bindText(stmt, idx, fmt) }
                } else if !list.isEmpty {
                    let placeholders = Array(repeating: "?", count: list.count).joined(separator: ", ")
                    clauses.append("t.format IN (\(placeholders))")
                    for fmt in list {
                        bindActions.append { stmt, idx in Self.bindText(stmt, idx, fmt) }
                    }
                }
            }
        }
        return (clauses, bindActions)
    }

    private static func appendNumericPrefilterSQL(
        column: String,
        constraint: SearchNumericConstraint,
        clauses: inout [String],
        binds: inout [(OpaquePointer, Int32) -> Void]
    ) {
        switch constraint {
        case .equal(let v):
            clauses.append("\(column) = ?")
            binds.append { sqlite3_bind_double($0, $1, v) }
        case .notEqual(let v):
            clauses.append("\(column) != ?")
            binds.append { sqlite3_bind_double($0, $1, v) }
        case .greaterThan(let v):
            clauses.append("\(column) > ?")
            binds.append { sqlite3_bind_double($0, $1, v) }
        case .greaterThanOrEqual(let v):
            clauses.append("\(column) >= ?")
            binds.append { sqlite3_bind_double($0, $1, v) }
        case .lessThan(let v):
            clauses.append("\(column) < ?")
            binds.append { sqlite3_bind_double($0, $1, v) }
        case .lessThanOrEqual(let v):
            clauses.append("\(column) <= ?")
            binds.append { sqlite3_bind_double($0, $1, v) }
        case .range(let lo, let hi):
            clauses.append("(\(column) >= ? AND \(column) <= ?)")
            binds.append { sqlite3_bind_double($0, $1, lo) }
            binds.append { sqlite3_bind_double($0, $1, hi) }
        }
    }

    internal static func alphabetSortColumn(for field: String) -> String? {
        switch field {
        case "title": return "t.effective_sort_title"
        case "artist": return "t.effective_sort_artist"
        case "album": return "t.effective_sort_album"
        case "albumArtist", "album_artist": return "t.effective_sort_album_artist"
        case "genre": return "t.genre_display"
        case "composer": return "t.effective_sort_composer"
        case "work": return "t.work"
        default: return nil
        }
    }

    /// Locale-aware bucket key preserving `#` for digits/symbols, `A`-`Z` for Latin (diacritic-folded),
    /// and a clean distinct initial/script bucket for non-Latin titles so CJK/Cyrillic/Greek do not collapse into `#`.
    public static func alphabetBucket(for raw: String, locale: Locale = .current) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstChar = trimmed.first else { return "#" }
        let s = String(firstChar)
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: locale).uppercased()
        if let scalar = folded.unicodeScalars.first {
            if scalar.value >= 65 && scalar.value <= 90 {
                return String(scalar)
            }
            if CharacterSet.letters.contains(scalar) {
                // Group non-Latin scripts cleanly without exploding rail density
                let v = scalar.value
                if (0x3040...0x30FF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xAC00...0xD7AF).contains(v) {
                    return "漢"
                }
                return s.uppercased(with: locale)
            }
        }
        return "#"
    }

    /// Lightweight deterministic representative artwork query for cold virtualized Thumbnail Browser facets (M7).
    /// Matches `fetchDistinctBrowserFacets` multi-value splitting for genres/artists/albumArtists and picks both
    /// `(artwork_hash, file_path)` from ONE deterministic representative track per facet value.
    public func fetchFacetRepresentativeArtwork(
        fields: [BrowserPaneField],
        sourceID: UUID?
    ) throws -> [[String: (hash: String?, path: String?)]] {
        let handle = try requireHandle()
        var results: [[String: (hash: String?, path: String?)]] = []
        results.reserveCapacity(fields.count)
        let whereSQL = sourceID != nil ? " WHERE t.source_id = ?" : ""
        let decoder = JSONDecoder()

        for field in fields {
            enum Mode { case scalar(String), jsonArray(String) }
            let mode: Mode?
            switch field {
            case .album: mode = .scalar("t.album")
            case .genre: mode = .jsonArray("t.genres_json")
            case .artist: mode = .jsonArray("t.artists_json")
            case .albumArtist: mode = .scalar("t.album_artist_display")
            default: mode = nil
            }
            guard let mode else {
                results.append([:])
                continue
            }

            let colName: String
            switch mode {
            case .scalar(let c), .jsonArray(let c): colName = c
            }

            // The song of each value with a cover and the first path supplies both (hash, path), or the first path if none has a cover.
            // With a single MIN, SQLite takes the other columns from the row of the smallest value. So only these rows are sorted.
            let sql = """
            SELECT \(colName), t.artwork_hash, t.file_path,
                   MIN(CASE WHEN t.artwork_hash != '' THEN '0' ELSE '1' END || t.file_path) AS place
            FROM tracks t\(whereSQL)
            GROUP BY \(colName) COLLATE BINARY
            ORDER BY place;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            if let sourceID {
                Self.bindText(stmt, 1, sourceID.uuidString)
            }
            var map: [String: (hash: String?, path: String?)] = [:]
            // Only the first song of a value counts, so the many songs with the same text need no second look.
            var seen = Set<String>()
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let rawVal = Self.columnString(stmt, 0)
                    guard seen.insert(rawVal).inserted else { continue }
                    let hash = Self.columnOptionalString(stmt, 1).flatMap { $0.isEmpty ? nil : $0 }
                    let path = Self.columnOptionalString(stmt, 2)
                    switch mode {
                    case .scalar:
                        if !PlainText.isBlank(rawVal) && map[rawVal] == nil {
                            map[rawVal] = (hash, path)
                        }
                    case .jsonArray:
                        if let data = rawVal.data(using: .utf8),
                           let arr = try? decoder.decodeStored([String].self, from: data) {
                            for item in arr where !PlainText.isBlank(item) && map[item] == nil {
                                map[item] = (hash, path)
                            }
                        }
                    }
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("Facet artwork query failed (code \(rc)): \(Self.errorMessage(handle))")
                }
            }
            results.append(map)
        }
        return results
    }
}

public struct AlphabetIndexAnchor: Sendable, Hashable, Identifiable {
    public let letter: String
    public let firstRowIndex: Int
    public var id: String { letter }

    public init(letter: String, firstRowIndex: Int) {
        self.letter = letter
        self.firstRowIndex = firstRowIndex
    }
}

// MARK: - Virtualized SQLite Windowed Track Store (Bounded LRU Page Cache)

/// High-scale virtualized track store backed by `LibraryDatabase` with a strictly bounded
/// LRU page cache (`pageSize` rows/page, at most `maxCachedPages` pages resident in RAM at any time).
///
/// Designed for 500,000+ track libraries:
/// - Never materializes all tracks into RAM (`maxCachedPages * pageSize` = 4,000 lightweight `TrackRowSummary` rows max).
/// - Synchronous O(1) `cachedRow(at:...)` lookup safe for AppKit `NSTableViewDataSource` without actor hops.
/// - Searches, selections, counts and the A–Z bar share the row lists in `LibraryDatabase+TrackRows.swift`.
public final class VirtualizedTrackStore: @unchecked Sendable {

    public struct QueryKey: Sendable, Hashable {
        public let query: String
        public let sort: TrackSortSpec
        public let sourceID: UUID?

        public init(query: String = "", sort: TrackSortSpec = TrackSortSpec(), sourceID: UUID? = nil) {
            self.query = Self.normalizeQuery(query)
            self.sort = sort
            self.sourceID = sourceID
        }

        @inline(__always)
        internal static func normalizeQuery(_ raw: String) -> String {
            if raw.isEmpty { return "" }
            if let first = raw.first, let last = raw.last, !first.isWhitespace, !last.isWhitespace {
                return raw
            }
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private struct PageKey: Hashable {
        let queryKey: QueryKey
        let pageIndex: Int
    }

    private final class CachedPage: @unchecked Sendable {
        let rows: [TrackRowSummary]
        var accessTick: UInt64
        /// What own tags say about each row, by their expression. Only of tags the list shows.
        var tagTexts: [String: [String]] = [:]

        init(rows: [TrackRowSummary], accessTick: UInt64) {
            self.rows = rows
            self.accessTick = accessTick
        }
    }

    private struct CountKey: Hashable {
        let query: String
        let sourceID: UUID?
    }

    private struct QueryMetadata {
        var totalCount: Int?
        var accessTick: UInt64
    }

    private struct AlphabetAnchorKey: Hashable {
        let queryKey: QueryKey
        let localeIdentifier: String
        let virtualTagsHash: Int
    }

    private struct CacheState {
        var pages: [PageKey: CachedPage] = [:]
        var lastHitPageKey: PageKey? = nil
        var lastHitPage: CachedPage? = nil
        var metadata: [CountKey: QueryMetadata] = [:]
        var alphabetAnchors: [AlphabetAnchorKey: [AlphabetIndexAnchor]] = [:]
        var fetchedPageCounter: Int = 0
        var tick: UInt64 = 0
        var generation: UInt64 = 0
        /// Changes with every new state of the library. Row lists of an older state are not used again.
        var libraryState = VirtualizedTrackStore.nextState()
        /// Also changes when only ratings or plays did, which matters for lists that look at them.
        var marksState = VirtualizedTrackStore.nextState()
        /// The custom tags the kept lists were made with. Nil until a list needs them.
        var virtualTags: [VirtualTagDefinition]?
    }

    private static let stateCounter = OSAllocatedUnfairLock(initialState: UInt64(0))

    /// Several stores can share one database, so a number is never given out twice.
    private static func nextState() -> UInt64 {
        stateCounter.withLock { $0 += 1; return $0 }
    }

    public let database: LibraryDatabase
    public let pageSize: Int
    public let maxCachedPages: Int

    private let lock = OSAllocatedUnfairLock(initialState: CacheState())
    private let maxCachedMetadataEntries = 16

    public init(
        database: LibraryDatabase,
        pageSize: Int = 250,
        maxCachedPages: Int = 16
    ) {
        self.database = database
        self.pageSize = max(1, pageSize)
        self.maxCachedPages = max(1, maxCachedPages)
    }

    // MARK: - Diagnostics & Cache Inspection

    /// Current number of cached pages resident in RAM (always `<= maxCachedPages`).
    public var cachedPageCount: Int {
        lock.withLock { $0.pages.count }
    }

    /// Current total number of `TrackRowSummary` rows resident in RAM (always `<= maxCachedPages * pageSize`).
    public var residentRowCount: Int {
        lock.withLock { state in
            state.pages.values.reduce(0) { $0 + $1.rows.count }
        }
    }

    /// Total SQLite page fetches executed (used for direct-jump instrumentation tests).
    public var fetchedPageCountForDiagnostics: Int {
        lock.withLock { $0.fetchedPageCounter }
    }

    /// Clears all cached pages and query metadata. Call whenever the underlying database mutates.
    public func invalidate() {
        lock.withLock { state in
            state.pages.removeAll(keepingCapacity: false)
            state.lastHitPageKey = nil
            state.lastHitPage = nil
            state.metadata.removeAll(keepingCapacity: false)
            state.alphabetAnchors.removeAll(keepingCapacity: false)
            state.generation &+= 1
            state.libraryState = Self.nextState()
            state.marksState = Self.nextState()
        }
    }

    public enum ListeningMarkFields: Sendable {
        case ratingAndLoved, playCounts

        fileprivate static let allSortFields = ratingAndLoved.sortFields.union(playCounts.sortFields)

        fileprivate var sortFields: Set<String> {
            switch self {
            case .ratingAndLoved: return ["rating", "loved", "isLoved", "is_loved"]
            case .playCounts: return ["playCount", "play_count", "lastPlayed", "last_played", "skipCount", "skip_count"]
            }
        }
    }

    /// Shows changed ratings, loved marks or play counts in the pages already loaded, so visible rows do not go blank
    /// until the database answers. Once the change is `saved`, pages whose order or contents can depend on
    /// these values are dropped, so they are read again in their new order.
    public func updateListeningMarks(of tracks: [Track], saved: Bool, changedFields: ListeningMarkFields = .ratingAndLoved) {
        guard !tracks.isEmpty else { return }
        let marks = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        lock.withLock { state in
            var keepsQuery: [String: Bool] = [:]
            func isUnaffected(_ query: String) -> Bool {
                if let known = keepsQuery[query] { return known }
                let unaffected = SearchQueryParser.parse(query).isFreeTextOnly
                keepsQuery[query] = unaffected
                return unaffected
            }
            for (key, page) in state.pages {
                let field = key.queryKey.sort.field
                if saved, changedFields.sortFields.contains(field) || !isUnaffected(key.queryKey.query)
                    || Self.looksAtMarks(field, state.virtualTags) {
                    state.pages.removeValue(forKey: key)
                    continue
                }
                guard page.rows.contains(where: { marks[$0.id] != nil }) else { continue }
                var rows = page.rows
                for index in rows.indices {
                    guard let track = marks[rows[index].id] else { continue }
                    rows[index].rating = track.rating
                    rows[index].loved = track.isLoved
                    rows[index].playCount = track.playCount
                }
                let changed = CachedPage(rows: rows, accessTick: page.accessTick)
                changed.tagTexts = page.tagTexts
                for (expression, var texts) in page.tagTexts where Self.looksAtMarks(expression) {
                    guard let tag = try? VirtualTagEngine.shared.compile(expression: expression) else { continue }
                    for index in rows.indices {
                        if let track = marks[rows[index].id] { texts[index] = tag.evaluate(for: track) }
                    }
                    changed.tagTexts[expression] = texts
                }
                state.pages[key] = changed
            }
            state.lastHitPageKey = nil
            state.lastHitPage = nil
            if saved {
                state.metadata = state.metadata.filter { isUnaffected($0.key.query) }
                state.alphabetAnchors = state.alphabetAnchors.filter { isUnaffected($0.key.queryKey.query) }
                state.marksState = Self.nextState()
            }
            // A page being read right now may still hold the old values.
            state.generation &+= 1
        }
    }

    /// Whether a list sorted by a custom tag can change its order with a rating, a heart or a play.
    private static func looksAtMarks(_ sortField: String, _ virtualTags: [VirtualTagDefinition]?) -> Bool {
        guard sortField.hasPrefix("virtual:") else { return false }
        let key = sortField.dropFirst("virtual:".count)
        guard let expression = virtualTags?.first(where: { $0.key == key })?.expression else { return true }
        return looksAtMarks(expression)
    }

    private static func looksAtMarks(_ expression: String) -> Bool {
        ["rating", "is_loved", "play_count", "skip_count"].contains(where: expression.lowercased().contains)
    }

    /// Drops the lists made with other custom tags than the ones asked for now. Editing a tag changes what they show and in which order.
    private func keepOnlyLists(with virtualTags: [VirtualTagDefinition], for query: String, sort: TrackSortSpec = TrackSortSpec()) {
        guard lock.withLock({ $0.virtualTags != virtualTags }) else { return }
        func needsTags(_ query: String) -> Bool { SearchQueryParser.parse(query).referencesVirtualTags }
        guard sort.field.hasPrefix("virtual:") || needsTags(query) else { return }
        lock.withLock { state in
            defer { state.virtualTags = virtualTags }
            guard state.virtualTags != nil, state.virtualTags != virtualTags else { return }
            state.pages = state.pages.filter { !$0.key.queryKey.sort.field.hasPrefix("virtual:") && !needsTags($0.key.queryKey.query) }
            state.metadata = state.metadata.filter { !needsTags($0.key.query) }
            state.lastHitPageKey = nil
            state.lastHitPage = nil
            // A page being read right now may still follow the old tags.
            state.generation &+= 1
        }
    }

    private static func hashVirtualTags(_ virtualTags: [VirtualTagDefinition]) -> Int {
        var hasher = Hasher()
        for vt in virtualTags {
            hasher.combine(vt.key)
            hasher.combine(vt.expression)
        }
        return hasher.finalize()
    }

    /// The request for the database, with the names of the row lists that are still right.
    private func request(
        query: String, sourceID: UUID?, sort: TrackSortSpec = TrackSortSpec(), virtualTags: [VirtualTagDefinition]
    ) -> TrackListRequest {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let looksAtMarks = !SearchQueryParser.parse(query).isFreeTextOnly
        let sortsByMarks = ListeningMarkFields.allSortFields.contains(sort.field) || sort.field.hasPrefix("virtual:")
        let snapshot = lock.withLock {
            TrackListRequest.Snapshot(
                matches: looksAtMarks ? $0.marksState : $0.libraryState, order: sortsByMarks ? $0.marksState : $0.libraryState
            )
        }
        return TrackListRequest(query: query, sourceID: sourceID, sort: sort, virtualTags: virtualTags, snapshot: snapshot)
    }

    /// Returns cached or SQLite-computed A-Z jump anchors keyed by `(query, sourceID, sort, locale, virtualTags, generation)`.
    public func alphabetIndexAnchors(
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        locale: Locale = .current
    ) async throws -> [AlphabetIndexAnchor] {
        guard LibraryDatabase.alphabetSortColumn(for: sort.field) != nil else { return [] }
        try Task.checkCancellation()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let qKey = QueryKey(query: trimmed, sort: sort, sourceID: sourceID)
        let vTagsHash = Self.hashVirtualTags(virtualTags)
        let anchorKey = AlphabetAnchorKey(
            queryKey: qKey,
            localeIdentifier: locale.identifier,
            virtualTagsHash: vTagsHash
        )
        let (cached, generation) = lock.withLock { state -> ([AlphabetIndexAnchor]?, UInt64) in
            (state.alphabetAnchors[anchorKey], state.generation)
        }
        if let cached { return cached }
        let anchors = try await database.alphabetAnchors(
            request(query: trimmed, sourceID: sourceID, sort: sort, virtualTags: virtualTags), locale: locale
        )
        try Task.checkCancellation()
        lock.withLock { state in
            guard state.generation == generation else { return }
            if state.alphabetAnchors.count >= maxCachedMetadataEntries {
                state.alphabetAnchors.removeAll(keepingCapacity: true)
            }
            state.alphabetAnchors[anchorKey] = anchors
        }
        return anchors
    }

    /// The first row of the list whose song starts with `text`.
    public func rowIndex(
        startingWith text: String, sort: TrackSortSpec, query: String, sourceID: UUID?, virtualTags: [VirtualTagDefinition]
    ) async throws -> Int? {
        try await database.firstLine(request(query: query, sourceID: sourceID, sort: sort, virtualTags: virtualTags), startingWith: text)
    }

    /// Number, length and size of the listed songs, or of the selected ones, for the status bar.
    public func scopeAggregateStats(
        query: String = "",
        sourceID: UUID? = nil,
        selectedTrackIDs: Set<UUID>? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) async throws -> (count: Int, durationSeconds: Double, totalBytes: Int64) {
        try Task.checkCancellation()
        return try await database.trackTotals(
            request(query: query, sourceID: sourceID, virtualTags: virtualTags), selected: selectedTrackIDs
        )
    }

    // MARK: - Synchronous Lock-Protected Cache Access (for NSTableViewDataSource)

    /// Returns a cached `TrackRowSummary` at `rowIndex` synchronously using a pre-normalized `QueryKey`.
    public func cachedRow(
        at rowIndex: Int,
        queryKey: QueryKey
    ) -> TrackRowSummary? {
        guard rowIndex >= 0 else { return nil }
        let pageIdx = rowIndex / pageSize
        let localIdx = rowIndex % pageSize
        let pKey = PageKey(queryKey: queryKey, pageIndex: pageIdx)

        return lock.withLock { state in
            // Fast path: consecutive column/row lookups on the same page skip dictionary hashing and LRU mutation.
            if let lastKey = state.lastHitPageKey, lastKey == pKey, let entry = state.lastHitPage {
                guard localIdx < entry.rows.count else { return nil }
                return entry.rows[localIdx]
            }
            guard let entry = state.pages[pKey], localIdx < entry.rows.count else {
                return nil
            }
            state.tick &+= 1
            entry.accessTick = state.tick
            state.lastHitPageKey = pKey
            state.lastHitPage = entry
            return entry.rows[localIdx]
        }
    }

    /// Returns a cached `TrackRowSummary` at `rowIndex` synchronously if its page is resident in the LRU cache.
    public func cachedRow(
        at rowIndex: Int,
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil
    ) -> TrackRowSummary? {
        guard rowIndex >= 0 else { return nil }
        let qKey = QueryKey(query: query, sort: sort, sourceID: sourceID)
        return cachedRow(at: rowIndex, queryKey: qKey)
    }

    /// What an own tag says about the song at `rowIndex`. Nil until `readTagTexts` has worked it out for this page.
    public func cachedTagText(
        _ tag: VirtualTagDefinition, at rowIndex: Int, sort: TrackSortSpec, query: String, sourceID: UUID?
    ) -> String? {
        guard rowIndex >= 0 else { return nil }
        let pKey = PageKey(queryKey: QueryKey(query: query, sort: sort, sourceID: sourceID), pageIndex: rowIndex / pageSize)
        return lock.withLock { state in
            let page = state.lastHitPageKey == pKey ? state.lastHitPage : state.pages[pKey]
            guard let texts = page?.tagTexts[tag.expression], rowIndex % pageSize < texts.count else { return nil }
            return texts[rowIndex % pageSize]
        }
    }

    /// Returns the cached total count for `(query, sourceID)` if already computed, without awaiting SQLite.
    public func cachedCount(matching query: String = "", sourceID: UUID? = nil) -> Int? {
        let cKey = CountKey(query: QueryKey.normalizeQuery(query), sourceID: sourceID)
        return lock.withLock { $0.metadata[cKey]?.totalCount }
    }

    // MARK: - Async Query & Windowed Pagination API

    /// Returns the total number of tracks matching `query` (and optional `sourceID`).
    public func count(
        matching query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) async throws -> Int {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cKey = CountKey(query: trimmed, sourceID: sourceID)
        keepOnlyLists(with: virtualTags, for: trimmed)

        let (cached, generation) = lock.withLock { state -> (Int?, UInt64) in
            if var meta = state.metadata[cKey], let total = meta.totalCount {
                state.tick &+= 1
                meta.accessTick = state.tick
                state.metadata[cKey] = meta
                return (total, state.generation)
            }
            return (nil, state.generation)
        }
        if let cached { return cached }

        let total = try await database.trackCount(request(query: trimmed, sourceID: sourceID, virtualTags: virtualTags))

        lock.withLock { state in
            guard state.generation == generation else { return }
            state.tick &+= 1
            var meta = state.metadata[cKey] ?? QueryMetadata(totalCount: nil, accessTick: state.tick)
            meta.totalCount = total
            meta.accessTick = state.tick
            state.metadata[cKey] = meta
            trimMetadataIfNeeded(&state)
        }
        return total
    }

    /// Fetches `limit` lightweight `TrackRowSummary` rows starting at `offset`, backed by the bounded LRU page cache.
    public func fetchPage(
        offset: Int,
        limit: Int? = nil,
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) async throws -> [TrackRowSummary] {
        let effectiveOffset = max(0, offset)
        let effectiveLimit = max(0, limit ?? pageSize)
        guard effectiveLimit > 0 else { return [] }

        let qKey = QueryKey(query: query, sort: sort, sourceID: sourceID)
        let startPage = effectiveOffset / pageSize
        let endRow = effectiveOffset + effectiveLimit - 1
        let endPage = endRow / pageSize

        if startPage == endPage {
            let pageRows = try await loadOrFetchPage(
                pageIndex: startPage,
                queryKey: qKey,
                virtualTags: virtualTags
            )
            let localStart = effectiveOffset - (startPage * pageSize)
            guard localStart < pageRows.count else { return [] }
            let localEnd = min(localStart + effectiveLimit, pageRows.count)
            return Array(pageRows[localStart..<localEnd])
        }

        var combined: [TrackRowSummary] = []
        combined.reserveCapacity(effectiveLimit)
        for pIdx in startPage...endPage {
            let pageRows = try await loadOrFetchPage(
                pageIndex: pIdx,
                queryKey: qKey,
                virtualTags: virtualTags
            )
            let pageOrigin = pIdx * pageSize
            let sliceStart = max(0, effectiveOffset - pageOrigin)
            let sliceEnd = min(pageRows.count, effectiveOffset + effectiveLimit - pageOrigin)
            if sliceStart < sliceEnd {
                combined.append(contentsOf: pageRows[sliceStart..<sliceEnd])
            }
            if pageRows.count < pageSize {
                break
            }
        }
        return combined
    }

    /// Fetches a specific page index (0-based) into the bounded LRU cache and returns its rows.
    @discardableResult
    public func prefetchPage(
        pageIndex: Int,
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) async throws -> [TrackRowSummary] {
        guard pageIndex >= 0 else { return [] }
        let qKey = QueryKey(query: query, sort: sort, sourceID: sourceID)
        return try await loadOrFetchPage(pageIndex: pageIndex, queryKey: qKey, virtualTags: virtualTags)
    }

    /// Works out own tags for the songs of a loaded page, once for each song. The texts stay and go with the page, so a changed
    /// song or tag never shows an old one. False when the page is gone or could not be read.
    public func readTagTexts(
        _ tags: [VirtualTagDefinition], pageIndex: Int, sort: TrackSortSpec, query: String, sourceID: UUID?
    ) async -> Bool {
        let pKey = PageKey(queryKey: QueryKey(query: query, sort: sort, sourceID: sourceID), pageIndex: pageIndex)
        let expressions = Set(tags.map(\.expression))
        // Like the page itself: a rating or a play saved meanwhile makes it read once more.
        for _ in 0..<3 {
            let (page, missing, generation) = lock.withLock { state -> (CachedPage?, Set<String>, UInt64) in
                let page = state.pages[pKey]
                return (page, page.map { expressions.subtracting($0.tagTexts.keys) } ?? [], state.generation)
            }
            guard let page else { return false }
            if missing.isEmpty { return true }
            guard let songs = try? await database.songs(page.rows.map(\.id)) else { return false }
            let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var texts: [String: [String]] = [:]
            for expression in missing {
                let tag = try? VirtualTagEngine.shared.compile(expression: expression)
                texts[expression] = page.rows.map { row in byID[row.id].flatMap { tag?.evaluate(for: $0) } ?? "" }
            }
            let read = texts
            let isKept = lock.withLock { state -> Bool in
                guard state.generation == generation, state.pages[pKey] === page else { return false }
                page.tagTexts.merge(read) { _, new in new }
                return true
            }
            if isKept { return true }
        }
        return false
    }

    /// Resolves `ids` into exact on-screen SQLite ORDER BY order matching `(query, sort, sourceID)`,
    /// even when some or all of `ids` are not currently loaded in the LRU page cache.
    public func orderedTrackIDs(
        matching ids: Set<UUID>,
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) async throws -> [UUID] {
        guard !ids.isEmpty else { return [] }
        return try await database.trackIDs(request(query: query, sourceID: sourceID, sort: sort, virtualTags: virtualTags), among: ids)
    }

    /// Resolves all matching track IDs in exact on-screen order for `(query, sort, sourceID)`,
    /// so playback queues match the table row for row.
    public func orderedTrackIDs(
        query: String = "",
        sourceID: UUID? = nil,
        sort: TrackSortSpec = TrackSortSpec(),
        onlineOnly: Bool = true,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        limit: Int? = nil
    ) async throws -> [UUID] {
        try await database.trackIDs(
            request(query: query, sourceID: sourceID, sort: sort, virtualTags: virtualTags), onlineOnly: onlineOnly, limit: limit
        )
    }

    /// Resolves the 0-based on-screen row indexes for `targetIDs` in the active `(query, sort, sourceID)` order
    /// so selection can be cleanly remapped when crossing into virtualized mode or when live scans insert rows.
    public func rowIndexes(
        forTrackIDs targetIDs: Set<UUID>,
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) async throws -> IndexSet {
        guard !targetIDs.isEmpty else { return IndexSet() }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        keepOnlyLists(with: virtualTags, for: trimmed, sort: sort)
        return try await database.rowIndexes(
            request(query: trimmed, sourceID: sourceID, sort: sort, virtualTags: virtualTags),
            forTrackIDs: targetIDs
        )
    }

    /// Resolves an arbitrary `IndexSet` of 0-based on-screen row indices into track IDs in ascending
    /// screen order. Reads synchronously from the LRU cache when all requested rows are already cached;
    /// otherwise asks the database without thrashing the bounded page cache.
    public func trackIDs(
        atRowIndexes rowIndexes: IndexSet,
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) async throws -> [UUID] {
        guard !rowIndexes.isEmpty else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let qKey = QueryKey(query: trimmed, sort: sort, sourceID: sourceID)
        keepOnlyLists(with: virtualTags, for: trimmed, sort: sort)

        // Fast path: if every requested row is already resident in the bounded page cache, return synchronously.
        let cachedIDs = lock.withLock { state -> [UUID]? in
            var ids: [UUID] = []
            ids.reserveCapacity(rowIndexes.count)
            for row in rowIndexes where row >= 0 {
                let pKey = PageKey(queryKey: qKey, pageIndex: row / pageSize)
                let localIdx = row % pageSize
                guard let entry = state.pages[pKey], localIdx < entry.rows.count else { return nil }
                ids.append(entry.rows[localIdx].id)
            }
            return ids
        }
        if let cachedIDs { return cachedIDs }
        return try await database.trackIDs(
            request(query: trimmed, sourceID: sourceID, sort: sort, virtualTags: virtualTags), atLines: Array(rowIndexes.rangeView)
        )
    }

    // MARK: - Internal LRU Page Loader

    private func loadOrFetchPage(
        pageIndex: Int,
        queryKey: QueryKey,
        virtualTags: [VirtualTagDefinition]
    ) async throws -> [TrackRowSummary] {
        let pKey = PageKey(queryKey: queryKey, pageIndex: pageIndex)
        let cKey = CountKey(query: queryKey.query, sourceID: queryKey.sourceID)
        keepOnlyLists(with: virtualTags, for: queryKey.query, sort: queryKey.sort)

        // A rating or a play saved while the page is read makes it old before it is kept. Nobody asks for it again then, and
        // its rows would stay empty on screen.
        var attemptsLeft = 3
        while true {
            attemptsLeft -= 1
            let lookup = lock.withLock { state -> (rows: [TrackRowSummary]?, generation: UInt64) in
                guard let hit = state.pages[pKey] else { return (nil, state.generation) }
                if state.lastHitPageKey != pKey {
                    state.tick &+= 1
                    hit.accessTick = state.tick
                    state.lastHitPageKey = pKey
                    state.lastHitPage = hit
                }
                return (hit.rows, state.generation)
            }
            if let hitRows = lookup.rows { return hitRows }

            let fetched = try await database.trackRows(
                request(query: queryKey.query, sourceID: queryKey.sourceID, sort: queryKey.sort, virtualTags: virtualTags),
                offset: pageIndex * pageSize,
                limit: pageSize
            )

            let isKept = lock.withLock { state -> Bool in
                guard state.generation == lookup.generation else { return false }
                state.fetchedPageCounter += 1
                state.tick &+= 1
                state.pages[pKey] = CachedPage(rows: fetched.rows, accessTick: state.tick)
                evictLRUPagesIfNeeded(&state)

                if !queryKey.query.isEmpty {
                    var meta = state.metadata[cKey] ?? QueryMetadata(totalCount: nil, accessTick: state.tick)
                    if let total = fetched.total, meta.totalCount == nil { meta.totalCount = total }
                    meta.accessTick = state.tick
                    state.metadata[cKey] = meta
                    trimMetadataIfNeeded(&state)
                }
                return true
            }
            if isKept || attemptsLeft == 0 || Task.isCancelled { return fetched.rows }
        }
    }

    private func evictLRUPagesIfNeeded(_ state: inout CacheState) {
        while state.pages.count > maxCachedPages {
            var oldestKey: PageKey?
            var oldestTick: UInt64 = .max
            for (key, entry) in state.pages {
                if entry.accessTick < oldestTick {
                    oldestTick = entry.accessTick
                    oldestKey = key
                }
            }
            if let victim = oldestKey {
                state.pages.removeValue(forKey: victim)
                if state.lastHitPageKey == victim {
                    state.lastHitPageKey = nil
                    state.lastHitPage = nil
                }
            } else {
                break
            }
        }
    }

    private func trimMetadataIfNeeded(_ state: inout CacheState) {
        while state.metadata.count > maxCachedMetadataEntries {
            var oldestKey: CountKey?
            var oldestTick: UInt64 = .max
            for (key, entry) in state.metadata {
                if entry.accessTick < oldestTick {
                    oldestTick = entry.accessTick
                    oldestKey = key
                }
            }
            if let victim = oldestKey {
                state.metadata.removeValue(forKey: victim)
            } else {
                break
            }
        }
    }
}

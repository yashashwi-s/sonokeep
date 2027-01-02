import Foundation
import SQLite3

/// What the track list of a large library shows: everything, one source or a search, in one order.
struct TrackListRequest: Sendable {
    /// Names one state of the library. Lists made for it are used again until something changes.
    struct Snapshot: Hashable, Sendable {
        var matches: UInt64
        var order: UInt64
    }

    var query = ""
    var sourceID: UUID?
    var sort = TrackSortSpec()
    var virtualTags = VirtualTagDefinition.builtIns
    /// Nil makes new lists and keeps none.
    var snapshot: Snapshot?
}

/// The lists of the last searches and orders. A song takes eight bytes, so a few lists cost little.
struct TrackRowCache {
    struct MatchKey: Hashable {
        let query: String
        let sourceID: UUID?
        let virtualTags: [VirtualTagDefinition]
        let snapshot: UInt64
    }

    struct OrderKey: Hashable {
        let sort: TrackSortSpec
        let virtualTags: [VirtualTagDefinition]
        let snapshot: UInt64
    }

    private var matches: [(key: MatchKey, rows: [Int64])] = []
    private var orders: [(key: OrderKey, rows: [Int64])] = []

    func matches(for key: MatchKey) -> [Int64]? { matches.last { $0.key == key }?.rows }
    func order(for key: OrderKey) -> [Int64]? { orders.last { $0.key == key }?.rows }

    mutating func keep(_ rows: [Int64], for key: MatchKey) {
        matches = matches.filter { $0.key != key }.suffix(3) + [(key, rows)]
    }

    mutating func keep(_ rows: [Int64], for key: OrderKey) {
        orders = orders.filter { $0.key != key }.suffix(2) + [(key, rows)]
    }
}

/// Answers "is this row one of them?" without hashing. SQLite numbers rows from 1, so the numbers lie close together.
private struct RowSet {
    private var bits: [UInt64] = []
    private var far: Set<Int64> = []

    init(_ rows: some Collection<Int64>) {
        let near = Int64(1) << 27
        bits = Array(repeating: 0, count: Int(min(rows.max() ?? 0, near) >> 6) + 1)
        for row in rows {
            if row >= 0 && row < near { bits[Int(row >> 6)] |= 1 << UInt64(row & 63) } else { far.insert(row) }
        }
    }

    func contains(_ row: Int64) -> Bool {
        let index = Int(row >> 6)
        if row >= 0 && index < bits.count { return bits[index] & (1 << UInt64(row & 63)) != 0 }
        return !far.isEmpty && far.contains(row)
    }
}

// MARK: - Track Lists of Large Libraries

/// First the rows that match, then their order. Pages, selections, the queue, counts, totals and the A–Z bar all read the
/// same two lists, so they always agree.
extension LibraryDatabase {
    /// Up to here SQLite is asked for these rows only. For more it is faster to read one index from start to end.
    private static let fewRows = 1_000

    // MARK: Matching rows

    /// The rows the request shows, by row number. Nil means the whole library.
    private func matchingRows(_ request: TrackListRequest) throws -> [Int64]? {
        let query = SearchQueryParser.parse(request.query)
        if query.isEmpty && request.sourceID == nil { return nil }
        let key = request.snapshot.map {
            TrackRowCache.MatchKey(
                query: request.query, sourceID: request.sourceID,
                virtualTags: query.referencesVirtualTags ? request.virtualTags : [], snapshot: $0.matches
            )
        }
        if let key, let known = rowCache.matches(for: key) { return known }
        let rows = try findRows(query, sourceID: request.sourceID, virtualTags: request.virtualTags).sorted()
        if let key { rowCache.keep(rows, for: key) }
        return rows
    }

    private func findRows(_ query: SearchQuery, sourceID: UUID?, virtualTags: [VirtualTagDefinition]) throws -> [Int64] {
        if query.isPureFTSAndSQLFilterable {
            let words = query.ftsMatchQuery()
            let (filters, filterBinds) = Self.buildSQLFilterClauses(hints: query.sqlPrefilters(), sourceID: sourceID)
            if let words {
                do {
                    let rows = try filters.isEmpty
                        ? rowNumbers("SELECT rowid FROM tracks_fts WHERE tracks_fts MATCH ?;") { Self.bindText($0, 1, words) }
                        : rowNumbers("""
                        SELECT t.rowid FROM tracks t
                        WHERE t.rowid IN (SELECT rowid FROM tracks_fts WHERE tracks_fts MATCH ?) AND \(filters.joined(separator: " AND "));
                        """) { stmt in
                            Self.bindText(stmt, 1, words)
                            for (index, bind) in filterBinds.enumerated() { bind(stmt, Int32(index + 2)) }
                        }
                    // The index knows how words begin. A search that finds nothing there looks inside words below.
                    if !rows.isEmpty || !query.mayMissPrefixFTS { return rows }
                } catch let error as CancellationError {
                    throw error
                } catch {
                    // Words the index cannot read are compared song by song below.
                }
            } else if !filters.isEmpty {
                return try rowNumbers("SELECT t.rowid FROM tracks t WHERE \(filters.joined(separator: " AND "));") { stmt in
                    for (index, bind) in filterBinds.enumerated() { bind(stmt, Int32(index + 1)) }
                }
            }
        }
        return try Array(rows(of: searchTrackIDs(query: query, sourceID: sourceID, virtualTags: virtualTags)).keys)
    }

    // MARK: Order

    /// Every row the request shows, in the order it shows them.
    private func orderedRows(_ request: TrackListRequest) throws -> [Int64] {
        try inOrder(matchingRows(request), request)
    }

    private func inOrder(_ rows: [Int64]?, _ request: TrackListRequest) throws -> [Int64] {
        guard let rows else { return try wholeOrder(request) }
        guard rows.count > 1 else { return rows }
        if rows.count <= Self.fewRows, !request.sort.field.hasPrefix("virtual:"), knownOrder(request) == nil {
            var ordered: [Int64] = []
            ordered.reserveCapacity(rows.count)
            try readRows("", of: rows, orderBy: Self.rowOrder(for: request.sort).sql) { ordered.append(sqlite3_column_int64($0, 0)) }
            return ordered
        }
        let set = RowSet(rows)
        return try wholeOrder(request).filter(set.contains)
    }

    private func orderKey(_ request: TrackListRequest) -> TrackRowCache.OrderKey? {
        request.snapshot.map {
            TrackRowCache.OrderKey(
                sort: request.sort, virtualTags: request.sort.field.hasPrefix("virtual:") ? request.virtualTags : [], snapshot: $0.order
            )
        }
    }

    private func knownOrder(_ request: TrackListRequest) -> [Int64]? {
        orderKey(request).flatMap { rowCache.order(for: $0) }
    }

    private func wholeOrder(_ request: TrackListRequest) throws -> [Int64] {
        if let known = knownOrder(request) { return known }
        let rows = request.sort.field.hasPrefix("virtual:")
            ? try virtualTagOrder(request)
            : try rowNumbers("SELECT t.rowid FROM tracks t ORDER BY \(Self.rowOrder(for: request.sort).sql);")
        if let key = orderKey(request) { rowCache.keep(rows, for: key) }
        return rows
    }

    /// Virtual tags are worked out song by song. Songs with the same value stay in album order.
    private func virtualTagOrder(_ request: TrackListRequest) throws -> [Int64] {
        var albums = request
        albums.sort = TrackSortSpec(field: "album", ascending: true)
        let albumOrder = try wholeOrder(albums)
        let name = request.sort.field.dropFirst("virtual:".count)
        guard let tag = request.virtualTags.first(where: { $0.key == name }).flatMap({ try? VirtualTagEngine.shared.compile($0) }) else {
            return albumOrder
        }
        var valueOfRow: [Int64: String] = [:]
        valueOfRow.reserveCapacity(albumOrder.count)
        try step(prepare("SELECT \(Self.trackListSelectColumnsSQL), t.rowid FROM tracks t;")) { stmt in
            let row = sqlite3_column_int64(stmt, sqlite3_column_count(stmt) - 1)
            valueOfRow[row] = tag.evaluate(for: Self.readTrack(from: stmt, hasOmittedBlobs: true))
        }
        var groups: [String: [Int64]] = [:]
        for row in albumOrder { groups[valueOfRow[row] ?? "", default: []].append(row) }
        let values = groups.keys.sorted {
            $0.localizedStandardCompare($1) == (request.sort.ascending ? .orderedAscending : .orderedDescending)
        }
        return values.flatMap { groups[$0] ?? [] }
    }

    enum OrderSource {
        /// An index holds exactly this order.
        case index
        /// An index holds the groups, such as the albums, and SQLite sorts the songs inside each group.
        case indexedGroups
        /// SQLite has to sort the whole library.
        case sorting
    }

    /// The order of a sort field. Going down, songs of one album or artist still run from the first track to the last.
    /// Songs without a year or a measured value come last in both directions. `TrackListSorter` does the same in memory.
    static func rowOrder(for sort: TrackSortSpec) -> (sql: String, source: OrderSource) {
        let dir = sort.ascending ? "ASC" : "DESC"
        let groups: OrderSource = sort.ascending ? .index : .indexedGroups
        // Going down they come last anyway.
        let emptyLast = sort.ascending ? " NULLS LAST" : ""
        func text(_ column: String, then rest: String = "") -> (String, OrderSource) {
            ("\(column) COLLATE MAC_LOCALIZED \(dir), \(rest)t.rowid ASC", groups)
        }
        func value(_ column: String) -> (String, OrderSource) { ("\(column) \(dir), t.rowid \(dir)", .index) }
        switch sort.field {
        case "title": return text("t.effective_sort_title")
        case "artist": return text("t.effective_sort_artist")
        case "albumArtist", "album_artist":
            // SQLite puts the few songs of each album in order, the index holds the rest.
            return (text(
                "t.effective_sort_album_artist",
                then: "t.effective_sort_album COLLATE MAC_LOCALIZED ASC, COALESCE(t.disc_number, 1) ASC, t.track_number ASC, "
            ).0, .indexedGroups)
        case "genre": return text("t.genre_display")
        case "composer": return text("t.effective_sort_composer", then: "t.work COLLATE MAC_LOCALIZED ASC, ")
        case "work": return text("t.work")
        case "year": return ("t.year \(dir)\(emptyLast), t.rowid ASC", groups)
        case "duration": return value("t.duration_seconds")
        case "format": return value("t.format")
        case "rating": return value("t.rating")
        case "playCount", "play_count": return value("t.play_count")
        case "dateAdded", "date_added": return value("t.date_added")
        case "lastPlayed", "last_played": return value("t.last_played")
        case "dynamicRange", "dynamic_range", "dr": return ("t.dynamic_range_dr \(dir)\(emptyLast), t.rowid \(dir)", .index)
        case "replayGain", "replaygain":
            // The column shows the gain of the album when the song has none of its own.
            return ("COALESCE(t.replaygain_track_db, t.replaygain_album_db) \(dir)\(emptyLast), t.rowid ASC", .sorting)
        case "conductor":
            // The names as they are shown, "A; B", not the list ["A","B"] they are kept in.
            return ("REPLACE(TRIM(t.conductors_json, '[]\"'), '\",\"', '; ') COLLATE MAC_LOCALIZED \(dir), t.rowid ASC", .sorting)
        case "albumType", "album_type": return value("t.album_type")
        case "spectralVerdict", "spectral_verdict": return value("t.spectral_verdict")
        case "filePath", "path": return value("t.file_path")
        case "integrity":
            let ranks = SpectralVerdict.allCases.map { "WHEN '\($0.rawValue)' THEN \($0.severityRank)" }.joined(separator: " ")
            return ("CASE t.spectral_verdict \(ranks) ELSE \(SpectralVerdict.unscanned.severityRank) END \(dir), t.rowid ASC", .sorting)
        case "bitrate", "trackNumber", "track_number": return (orderByClause(for: sort), groups)
        case "movement", "sampleRate", "sample_rate", "bitDepth", "bit_depth",
             "skipCount", "skip_count", "dateModified", "date_modified", "peakToLoudnessRatio", "plr":
            return (orderByClause(for: sort), .sorting)
        // A song without a disc number is on the first disc. The index has those in front of disc 1, so SQLite puts each album in order.
        default: return (text("t.effective_sort_album", then: "COALESCE(t.disc_number, 1) ASC, t.track_number ASC, ").0, .indexedGroups)
        }
    }

    /// The rows of one page, read along the index. Newer versions of SQLite look at a small limit and then rather sort the whole
    /// library, in album order going down for example. They do not work out a sum, so "+ 0" keeps them on the index.
    static func pageSQL(for sort: TrackSortSpec) -> String {
        "SELECT t.rowid FROM tracks t ORDER BY \(rowOrder(for: sort).sql) LIMIT ? + 0 OFFSET ?;"
    }

    /// The same page for the orders where an index holds the albums and SQLite sorts the songs inside each. It would sort every
    /// album above the page too, so far down the list this begins with the album or artist that stands there. Nil for all other orders.
    static func farPageSQL(for sort: TrackSortSpec) -> (rowAtLine: String, itsGroup: String, page: String)? {
        let order = rowOrder(for: sort)
        let isByArtist = sort.field == "albumArtist" || sort.field == "album_artist"
        // Going down, other columns count as groups too. Theirs are found in their own index or not at all.
        guard order.source == .indexedGroups, isByArtist || order.sql.hasPrefix("t.effective_sort_album COLLATE") else { return nil }
        let dir = sort.ascending ? "ASC" : "DESC"
        let name = isByArtist ? "effective_sort_album_artist" : "effective_sort_album"
        // Exactly as the index has them, read from its end when going down.
        let indexOrder = "t.\(name) COLLATE MAC_LOCALIZED \(dir), "
            + (isByArtist ? "t.effective_sort_album COLLATE MAC_LOCALIZED \(dir)" : "t.disc_number \(dir), t.track_number \(dir)") + ", t.rowid \(dir)"
        func songs(_ comparison: String) -> String {
            "SELECT t.rowid FROM tracks t WHERE t.\(name) COLLATE MAC_LOCALIZED \(comparison) (SELECT \(name) FROM tracks WHERE rowid = ?)"
        }
        return (
            "SELECT t.rowid FROM tracks t ORDER BY \(indexOrder) LIMIT 1 + 0 OFFSET ?;",
            songs("=") + " ORDER BY \(indexOrder);",
            songs(sort.ascending ? ">=" : "<=") + " ORDER BY \(order.sql) LIMIT ? + 0 OFFSET ?;"
        )
    }

    private func farPage(_ sort: TrackSortSpec, start: Int, limit: Int) throws -> [Int64]? {
        guard let sql = Self.farPageSQL(for: sort),
              let row = try rowNumbers(sql.rowAtLine, bind: { sqlite3_bind_int64($0, 1, Int64(start)) }).first,
              let songsAbove = try rowNumbers(sql.itsGroup, bind: { sqlite3_bind_int64($0, 1, row) }).firstIndex(of: row) else { return nil }
        return try rowNumbers(sql.page) { stmt in
            sqlite3_bind_int64(stmt, 1, row)
            sqlite3_bind_int64(stmt, 2, Int64(limit))
            sqlite3_bind_int64(stmt, 3, Int64(songsAbove))
        }
    }

    // MARK: What the list needs

    /// One page of rows, and the number of all rows when it is known anyway.
    nonisolated func trackRows(_ request: TrackListRequest, offset: Int, limit: Int) async throws -> (rows: [TrackRowSummary], total: Int?) {
        guard limit > 0 else { return ([], nil) }
        let start = max(0, offset)
        let order = Self.rowOrder(for: request.sort)
        let trimmed = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isQuick = order.source == .index || (order.source == .indexedGroups && start < 5_000)
        if trimmed.isEmpty, request.sourceID == nil, order.source != .sorting, !request.sort.field.hasPrefix("virtual:") {
            let hasCachedOrder = request.snapshot.flatMap { snap in
                rowCacheLock.withLock {
                    $0.order(for: TrackRowCache.OrderKey(sort: request.sort, virtualTags: [], snapshot: snap.order))
                }
            } != nil
            if !hasCachedOrder, isQuick {
                if let result = try await performConcurrentRead({ handle -> (rows: [TrackRowSummary], total: Int?) in
                    let page = try Self.rowNumbers(using: handle, sql: Self.pageSQL(for: request.sort)) { stmt in
                        sqlite3_bind_int64(stmt, 1, Int64(limit))
                        sqlite3_bind_int64(stmt, 2, Int64(start))
                    }
                    return (try Self.rowSummaries(using: handle, rows: page), nil)
                }) {
                    return result
                }
            }
        }
        return try await trackRowsOnActor(request, offset: offset, limit: limit)
    }

    private func trackRowsOnActor(_ request: TrackListRequest, offset: Int, limit: Int) throws -> (rows: [TrackRowSummary], total: Int?) {
        guard limit > 0 else { return ([], nil) }
        let start = max(0, offset)
        let order = Self.rowOrder(for: request.sort)
        // Near the top of the whole library an index gives the page at once.
        let isQuick = order.source == .index || order.source == .indexedGroups && start < 5_000
        if order.source != .sorting, !request.sort.field.hasPrefix("virtual:"), knownOrder(request) == nil, try matchingRows(request) == nil {
            if isQuick {
                let page = try rowNumbers(Self.pageSQL(for: request.sort)) { stmt in
                    sqlite3_bind_int64(stmt, 1, Int64(limit))
                    sqlite3_bind_int64(stmt, 2, Int64(start))
                }
                return (try rowSummaries(page), nil)
            }
            if let page = try farPage(request.sort, start: start, limit: limit) { return (try rowSummaries(page), nil) }
        }
        let rows = try orderedRows(request)
        guard start < rows.count else { return ([], rows.count) }
        return (try rowSummaries(rows[start..<min(rows.count, start + limit)]), rows.count)
    }

    nonisolated func trackCount(_ request: TrackListRequest) async throws -> Int {
        let trimmed = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, request.sourceID == nil {
            if let count = try await performConcurrentRead({ handle -> Int in
                let stats = try Self.rowNumbers(using: handle, sql: "SELECT total_tracks FROM library_stats_totals WHERE singleton = 1 AND initialized = 1;")
                if let total = stats.first { return Int(total) }
                let counted = try Self.rowNumbers(using: handle, sql: "SELECT COUNT(*) FROM tracks;")
                return Int(counted.first ?? 0)
            }) {
                return count
            }
        }
        return try await trackCountOnActor(request)
    }

    private func trackCountOnActor(_ request: TrackListRequest) throws -> Int {
        if let rows = try matchingRows(request) { return rows.count }
        let stats = try rowNumbers("SELECT total_tracks FROM library_stats_totals WHERE singleton = 1 AND initialized = 1;")
        return try stats.first.map(Int.init) ?? fetchTrackCount()
    }

    /// The songs in the given lines of the list, from top to bottom.
    func trackIDs(_ request: TrackListRequest, atLines lines: [Range<Int>]) throws -> [UUID] {
        let rows = try orderedRows(request)
        return try trackIDs(of: lines.flatMap { rows[$0.clamped(to: 0..<rows.count)] })
    }

    /// Those of `ids` that the list shows, from top to bottom.
    func trackIDs(_ request: TrackListRequest, among ids: Set<UUID>) throws -> [UUID] {
        let chosen = try rows(of: ids)
        var rows = Array(chosen.keys)
        if let matches = try matchingRows(request) { rows = rows.filter(RowSet(matches).contains) }
        return try inOrder(rows.sorted(), request).compactMap { chosen[$0] }
    }

    /// All songs of a list from top to bottom, for the queue.
    public func fetchOrderedTrackIDs(
        query: String = "",
        sourceID: UUID? = nil,
        sort: TrackSortSpec = TrackSortSpec(),
        onlineOnly: Bool = true,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        limit: Int? = nil
    ) throws -> [UUID] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try trackIDs(
            TrackListRequest(query: query, sourceID: sourceID, sort: sort, virtualTags: virtualTags), onlineOnly: onlineOnly, limit: limit
        )
    }

    func trackIDs(_ request: TrackListRequest, onlineOnly: Bool, limit: Int? = nil) throws -> [UUID] {
        var rows = try orderedRows(request)
        if onlineOnly {
            let offline = try rowNumbers("SELECT rowid FROM tracks WHERE is_offline = 1;")
            if !offline.isEmpty {
                let set = RowSet(offline)
                rows.removeAll(where: set.contains)
            }
        }
        return try trackIDs(of: limit.map { Array(rows.prefix(max(0, $0))) } ?? rows)
    }

    /// Up to here target UUIDs are resolved via batched `IN (?, ...)` lookups; above this, one covering scan of `(rowid, id)` avoids hundreds of queries.
    private static let largeTargetIDScanThreshold = 2_000

    /// The 0-based lines where `targetIDs` appear in the list, without reading every song's UUID.
    func rowIndexes(_ request: TrackListRequest, forTrackIDs targetIDs: Set<UUID>) throws -> IndexSet {
        guard !targetIDs.isEmpty else { return IndexSet() }
        let matchedRows: [Int64]
        if targetIDs.count <= Self.largeTargetIDScanThreshold {
            let chosen = try rows(of: targetIDs)
            guard !chosen.isEmpty else { return IndexSet() }
            if chosen.count == 1, let targetRow = chosen.keys.first {
                let ordered = try orderedRows(request)
                guard let idx = ordered.firstIndex(of: targetRow) else { return IndexSet() }
                return IndexSet(integer: idx)
            }
            matchedRows = Array(chosen.keys)
        } else {
            var scanned: [Int64] = []
            scanned.reserveCapacity(min(targetIDs.count, 65_536))
            var totalRows = 0
            try step(prepare("SELECT t.rowid, t.id FROM tracks t;")) { stmt in
                totalRows += 1
                if let id = Self.columnUUID(stmt, 1), targetIDs.contains(id) {
                    scanned.append(sqlite3_column_int64(stmt, 0))
                }
            }
            guard !scanned.isEmpty else { return IndexSet() }
            if scanned.count == totalRows {
                let count = try matchingRows(request)?.count ?? totalRows
                return count > 0 ? IndexSet(integersIn: 0..<count) : IndexSet()
            }
            if scanned.count == 1 {
                let ordered = try orderedRows(request)
                guard let idx = ordered.firstIndex(of: scanned[0]) else { return IndexSet() }
                return IndexSet(integer: idx)
            }
            matchedRows = scanned
        }
        let ordered = try orderedRows(request)
        let targetSet = RowSet(matchedRows)
        var indexes = IndexSet()
        var found = 0
        var runStart: Int?
        for (idx, row) in ordered.enumerated() {
            if targetSet.contains(row) {
                if runStart == nil { runStart = idx }
                found += 1
                if found == matchedRows.count {
                    indexes.insert(integersIn: runStart!...idx)
                    return indexes
                }
            } else if let start = runStart {
                indexes.insert(integersIn: start..<idx)
                runStart = nil
            }
        }
        if let start = runStart {
            indexes.insert(integersIn: start..<ordered.count)
        }
        return indexes
    }

    /// Number, length and size of the listed songs, or of the selected ones.
    func trackTotals(
        _ request: TrackListRequest, selected: Set<UUID>? = nil
    ) throws -> (count: Int, durationSeconds: Double, totalBytes: Int64) {
        if (selected?.isEmpty ?? true),
           request.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let sql: String
            if request.sourceID != nil {
                sql = "SELECT COUNT(*), COALESCE(SUM(duration_seconds), 0), COALESCE(SUM(file_size), 0) FROM tracks WHERE source_id = ?;"
            } else {
                sql = "SELECT COUNT(*), COALESCE(SUM(duration_seconds), 0), COALESCE(SUM(file_size), 0) FROM tracks;"
            }
            let stmt = try prepare(sql)
            if let sourceID = request.sourceID {
                Self.bindText(stmt, 1, sourceID.uuidString)
            }
            var total: (count: Int, durationSeconds: Double, totalBytes: Int64) = (0, 0, 0)
            try step(stmt) { row in
                total = (
                    count: Int(sqlite3_column_int64(row, 0)),
                    durationSeconds: sqlite3_column_double(row, 1),
                    totalBytes: sqlite3_column_int64(row, 2)
                )
            }
            return total
        }
        var total: (count: Int, durationSeconds: Double, totalBytes: Int64) = (0, 0, 0)
        let listed: [Int64]?
        if let selected, !selected.isEmpty { listed = try Array(rows(of: selected).keys) } else { listed = try matchingRows(request) }
        try readRows(", t.duration_seconds, t.file_size", of: listed) { stmt in
            total.count += 1
            total.durationSeconds += sqlite3_column_double(stmt, 1)
            total.totalBytes += sqlite3_column_int64(stmt, 2)
        }
        return total
    }

    /// How long the given songs are, in seconds. Songs that are not in the library are left out.
    public func trackLengths(of ids: Set<UUID>) throws -> [UUID: Double] {
        let chosen = try rows(of: ids)
        var lengths: [UUID: Double] = [:]
        lengths.reserveCapacity(chosen.count)
        let length = """
            CASE WHEN t.cue_start_seconds IS NOT NULL AND t.cue_end_seconds IS NOT NULL AND t.cue_end_seconds > t.cue_start_seconds
            THEN t.cue_end_seconds - t.cue_start_seconds ELSE t.duration_seconds END
            """
        try readRows(", \(length)", of: Array(chosen.keys)) { stmt in
            if let id = chosen[sqlite3_column_int64(stmt, 0)] { lengths[id] = sqlite3_column_double(stmt, 1) }
        }
        return lengths
    }

    /// Where each letter begins in the list. Empty when the list is not in the order of a text column.
    func alphabetAnchors(_ request: TrackListRequest, locale: Locale) throws -> [AlphabetIndexAnchor] {
        guard let column = Self.alphabetSortColumn(for: request.sort.field) else { return [] }
        var anchors: [AlphabetIndexAnchor] = []
        var seen = Set<String>()
        var line = 0
        var lastInitial: UInt32?
        try readRows(
            ", substr(ltrim(COALESCE(\(column), '')), 1, 1)", of: matchingRows(request), orderBy: Self.rowOrder(for: request.sort).sql
        ) { stmt in
            // One letter is at most four bytes. Comparing those is much cheaper than making a String for every song.
            var initial: UInt32 = 0
            if let text = sqlite3_column_text(stmt, 1) {
                for index in 0..<min(4, Int(sqlite3_column_bytes(stmt, 1))) { initial = initial << 8 | UInt32(text[index]) }
            }
            if initial != lastInitial {
                lastInitial = initial
                let letter = Self.alphabetBucket(for: Self.columnString(stmt, 1), locale: locale)
                if seen.insert(letter).inserted { anchors.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: line)) }
            }
            line += 1
        }
        return anchors
    }

    /// The first line whose song starts with `text`, for finding a song by typing its name. Compares the column the list
    /// is sorted by, or the title, first as it is sorted ("Beatles, The") and then as it is shown ("The Beatles").
    func firstLine(_ request: TrackListRequest, startingWith text: String) throws -> Int? {
        guard let first = text.unicodeScalars.first else { return nil }
        let sorted = Self.alphabetSortColumn(for: request.sort.field) ?? "t.effective_sort_title"
        let shown: String
        switch sorted {
        case "t.effective_sort_title": shown = "t.title"
        case "t.effective_sort_artist": shown = "t.artist_display"
        case "t.effective_sort_album": shown = "t.album"
        case "t.effective_sort_album_artist": shown = "t.album_artist_display"
        case "t.effective_sort_composer": shown = "t.composer_display"
        default: shown = sorted
        }
        // Most songs start with another plain letter. Those are passed over without making a String.
        let letter = first.isASCII ? UInt8(ascii: first) | 0x20 : nil
        for column in sorted == shown ? [sorted] : [sorted, shown] {
            var found: [Int64] = []
            try step(prepare("SELECT t.rowid, \(column) FROM tracks t;")) { stmt in
                guard let bytes = sqlite3_column_text(stmt, 1) else { return }
                if bytes[0] < 0x80, letter != bytes[0] | 0x20 { return }
                if Self.columnString(stmt, 1).range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil {
                    found.append(sqlite3_column_int64(stmt, 0))
                }
            }
            guard !found.isEmpty else { continue }
            let set = RowSet(found)
            if let line = try orderedRows(request).firstIndex(where: set.contains) { return line }
        }
        return nil
    }

    // MARK: Reading

    /// The songs of a page, for own tags. Nobody waits for a page that was scrolled past meanwhile.
    func songs(_ ids: [UUID]) throws -> [Track] {
        try Task.checkCancellation()
        return try fetchTracks(ids: ids)
    }

    private nonisolated static func rowSummaries(using handle: OpaquePointer, rows: some Collection<Int64>) throws -> [TrackRowSummary] {
        guard !rows.isEmpty else { return [] }
        var found: [Int64: TrackRowSummary] = [:]
        found.reserveCapacity(rows.count)
        let list = rows.map(String.init).joined(separator: ",")
        try step(using: handle, Self.prepare(handle, sql: "SELECT \(Self.trackRowSummarySelectColumnsSQL) FROM tracks t WHERE t.rowid IN (\(list));")) {
            let (row, summary) = Self.readTrackRowSummary(from: $0)
            found[row] = summary
        }
        return rows.compactMap { found[$0] }
    }

    private func rowSummaries(_ rows: some Collection<Int64>) throws -> [TrackRowSummary] {
        try Self.rowSummaries(using: try requireHandle(), rows: rows)
    }

    private func trackIDs(of rows: [Int64]) throws -> [UUID] {
        guard !rows.isEmpty else { return [] }
        var ids: [Int64: UUID] = [:]
        ids.reserveCapacity(rows.count)
        try readRows(", t.id", of: rows) { ids[sqlite3_column_int64($0, 0)] = UUID(uuidString: Self.columnString($0, 1)) }
        return rows.compactMap { ids[$0] }
    }

    private func rows(of ids: Set<UUID>) throws -> [Int64: UUID] {
        var found: [Int64: UUID] = [:]
        found.reserveCapacity(ids.count)
        let list = Array(ids)
        for start in stride(from: 0, to: list.count, by: 500) {
            let part = list[start..<min(list.count, start + 500)]
            let marks = Array(repeating: "?", count: part.count).joined(separator: ",")
            let stmt = try prepare("SELECT t.rowid, t.id FROM tracks t WHERE t.id IN (\(marks));")
            for (index, id) in part.enumerated() { Self.bindText(stmt, Int32(index + 1), id.uuidString) }
            try step(stmt) { found[sqlite3_column_int64($0, 0)] = UUID(uuidString: Self.columnString($0, 1)) }
        }
        return found
    }

    private nonisolated static func rowNumbers(using handle: OpaquePointer, sql: String, bind: (OpaquePointer) -> Void = { _ in }) throws -> [Int64] {
        let stmt = try Self.prepare(handle, sql: sql)
        bind(stmt)
        var rows: [Int64] = []
        try step(using: handle, stmt) { rows.append(sqlite3_column_int64($0, 0)) }
        return rows
    }

    private func rowNumbers(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }) throws -> [Int64] {
        try Self.rowNumbers(using: try requireHandle(), sql: sql, bind: bind)
    }

    /// Reads the row number and `columns` of the given rows, or of all rows for nil.
    private func readRows(
        _ columns: String, of rows: [Int64]?, orderBy: String? = nil, _ body: (OpaquePointer) throws -> Void
    ) throws {
        if let rows, rows.isEmpty { return }
        let isFew = rows.map { $0.count <= Self.fewRows } ?? false
        var sql = "SELECT t.rowid\(columns) FROM tracks t"
        if let rows, isFew { sql += " WHERE t.rowid IN (\(rows.map(String.init).joined(separator: ",")))" }
        if let orderBy { sql += " ORDER BY \(orderBy)" }
        let stmt = try prepare(sql + ";")
        guard let rows, !isFew else { return try step(stmt, body) }
        let set = RowSet(rows)
        try step(stmt) { if set.contains(sqlite3_column_int64($0, 0)) { try body($0) } }
    }

    /// Runs a statement to its end and closes it. Stops when nobody waits for the answer any more.
    private nonisolated static func step(using handle: OpaquePointer, _ stmt: OpaquePointer, _ body: (OpaquePointer) throws -> Void) throws {
        defer { sqlite3_finalize(stmt) }
        var steps = 0
        while true {
            if steps & 0xFFF == 0 { try Task.checkCancellation() }
            steps += 1
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try body(stmt)
            case SQLITE_DONE: return
            case let code: throw SonoKeepError.databaseError("Reading the track list failed (code \(code)): \(Self.errorMessage(handle))")
            }
        }
    }

    /// Runs a statement to its end and closes it. Stops when nobody waits for the answer any more.
    private func step(_ stmt: OpaquePointer, _ body: (OpaquePointer) throws -> Void) throws {
        try Self.step(using: try requireHandle(), stmt, body)
    }
}

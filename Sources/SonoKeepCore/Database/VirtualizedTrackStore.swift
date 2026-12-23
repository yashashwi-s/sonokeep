import Foundation
import os
import SQLite3

// MARK: - LibraryDatabase Virtualized Summary Query Extensions

extension LibraryDatabase {

    /// Covering lightweight column list for `TrackRowSummary` projections.
    /// Zero waveform blobs, zero lyrics, zero file paths, zero JSON array decoding.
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
    t.is_skipped_in_automation
    """

    internal static func readTrackRowSummary(from stmt: OpaquePointer) -> (rowID: Int64, summary: TrackRowSummary) {
        let rowID = columnInt64(stmt, 0)
        let id = UUID(uuidString: columnString(stmt, 1)) ?? UUID()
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

        let summary = TrackRowSummary(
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
        return (rowID, summary)
    }

    /// Index-aligned ORDER BY clause that matches SQLite B-tree indexes directly (no temp B-tree sort).
    /// Uniform ASC/DESC directions allow both forward and reverse covering index scans.
    internal static func indexedOrderByClause(for sort: TrackSortSpec) -> String {
        let dir = sort.ascending ? "ASC" : "DESC"
        switch sort.field {
        case "title":
            return "t.effective_sort_title COLLATE MAC_LOCALIZED \(dir), t.rowid \(dir)"
        case "artist":
            return "t.effective_sort_artist COLLATE MAC_LOCALIZED \(dir), t.rowid \(dir)"
        case "album":
            return "t.effective_sort_album COLLATE MAC_LOCALIZED \(dir), t.disc_number \(dir), t.track_number \(dir), t.rowid \(dir)"
        case "albumArtist", "album_artist":
            return "t.effective_sort_album_artist COLLATE MAC_LOCALIZED \(dir), t.effective_sort_album COLLATE MAC_LOCALIZED \(dir), t.rowid \(dir)"
        case "genre":
            return "t.genre_display COLLATE MAC_LOCALIZED \(dir), t.rowid \(dir)"
        case "composer":
            return "t.effective_sort_composer COLLATE MAC_LOCALIZED \(dir), t.work COLLATE MAC_LOCALIZED \(dir), t.rowid \(dir)"
        case "work":
            return "t.work COLLATE MAC_LOCALIZED \(dir), t.rowid \(dir)"
        case "year":
            return "t.year \(dir), t.rowid \(dir)"
        case "duration":
            return "t.duration_seconds \(dir), t.rowid \(dir)"
        case "format":
            return "t.format \(dir), t.rowid \(dir)"
        case "rating":
            return "t.rating \(dir), t.rowid \(dir)"
        case "playCount", "play_count":
            return "t.play_count \(dir), t.rowid \(dir)"
        case "dateAdded", "date_added":
            return "t.date_added \(dir), t.rowid \(dir)"
        case "lastPlayed", "last_played":
            return "t.last_played \(dir), t.rowid \(dir)"
        case "dynamicRange", "dynamic_range", "dr":
            return "t.dynamic_range_dr \(dir), t.rowid \(dir)"
        case "albumType", "album_type":
            return "t.album_type \(dir), t.rowid \(dir)"
        case "spectralVerdict", "spectral_verdict":
            return "t.spectral_verdict \(dir), t.rowid \(dir)"
        case "filePath", "path":
            return "t.file_path \(dir), t.rowid \(dir)"
        default:
            return "t.effective_sort_album COLLATE MAC_LOCALIZED \(dir), t.disc_number \(dir), t.track_number \(dir), t.rowid \(dir)"
        }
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

    /// Probes FTS5 up to `maxProbe + 1` matching rowids in a single pass, returning the rowids themselves
    /// so callers can reuse them directly without running a second FTS5 scan!
    internal func probeFTSRowIDs(ftsMatch: String, maxProbe: Int) throws -> [Int64] {
        let stmt = try prepare("SELECT f.rowid FROM tracks_fts f WHERE tracks_fts MATCH ? LIMIT \(maxProbe + 1);")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, ftsMatch)
        var rowIDs: [Int64] = []
        rowIDs.reserveCapacity(min(maxProbe + 1, 1024))
        while sqlite3_step(stmt) == SQLITE_ROW {
            rowIDs.append(Self.columnInt64(stmt, 0))
        }
        return rowIDs
    }

    /// Counts tracks matching `parsedQuery` (and optional `sourceID`) using O(1) materialized stats,
    /// covering indexes, or FTS5 doclist scans without materializing rows in RAM.
    public func countTrackRowSummaries(
        parsedQuery: SearchQuery,
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) throws -> Int {
        if parsedQuery.isEmpty {
            if let sourceID {
                let stmt = try prepare("SELECT COUNT(*) FROM tracks WHERE source_id = ?;")
                defer { sqlite3_finalize(stmt) }
                Self.bindText(stmt, 1, sourceID.uuidString)
                return (sqlite3_step(stmt) == SQLITE_ROW) ? Self.columnInt(stmt, 0) : 0
            }
            // O(1) read from materialized stats when initialized
            let statsStmt = try prepare("SELECT total_tracks, initialized FROM library_stats_totals WHERE singleton = 1 LIMIT 1;")
            defer { sqlite3_finalize(statsStmt) }
            if sqlite3_step(statsStmt) == SQLITE_ROW && Self.columnInt(statsStmt, 1) == 1 {
                return Self.columnInt(statsStmt, 0)
            }
            return try fetchTrackCount()
        }

        let ftsQuery = parsedQuery.containsCJKTextTerms ? nil : parsedQuery.ftsMatchQuery()
        let sqlHints = parsedQuery.sqlPrefilters()

        if parsedQuery.isPureFTSAndSQLFilterable {
            let (filterClauses, filterBinds) = Self.buildSQLFilterClauses(hints: sqlHints, sourceID: sourceID)
            if let ftsQuery {
                if filterClauses.isEmpty {
                    if let stmt = try? prepare("SELECT COUNT(*) FROM tracks_fts WHERE tracks_fts MATCH ?;") {
                        defer { sqlite3_finalize(stmt) }
                        Self.bindText(stmt, 1, ftsQuery)
                        if sqlite3_step(stmt) == SQLITE_ROW {
                            let ftsCount = Self.columnInt(stmt, 0)
                            if ftsCount > 0 || !parsedQuery.mayMissPrefixFTS {
                                return ftsCount
                            }
                            // Fall through to exact fallback for mid-word substrings / source names
                        }
                    }
                } else {
                    let sql = """
                    SELECT COUNT(*)
                    FROM tracks_fts f
                    CROSS JOIN tracks t ON t.rowid = f.rowid
                    WHERE tracks_fts MATCH ? AND \(filterClauses.joined(separator: " AND "));
                    """
                    if let stmt = try? prepare(sql) {
                        defer { sqlite3_finalize(stmt) }
                        Self.bindText(stmt, 1, ftsQuery)
                        for (idx, bind) in filterBinds.enumerated() {
                            bind(stmt, Int32(idx + 2))
                        }
                        if sqlite3_step(stmt) == SQLITE_ROW {
                            let ftsCount = Self.columnInt(stmt, 0)
                            if ftsCount > 0 || !parsedQuery.mayMissPrefixFTS {
                                return ftsCount
                            }
                        }
                    }
                }
            } else if !filterClauses.isEmpty {
                let sql = "SELECT COUNT(*) FROM tracks t WHERE \(filterClauses.joined(separator: " AND "));"
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                for (idx, bind) in filterBinds.enumerated() {
                    bind(stmt, Int32(idx + 1))
                }
                return (sqlite3_step(stmt) == SQLITE_ROW) ? Self.columnInt(stmt, 0) : 0
            }
        }

        // Exact fallback for regex, negation, virtual tags, CJK, or mid-word substrings
        return try searchTrackIDs(query: parsedQuery, sourceID: sourceID, virtualTags: virtualTags).count
    }

    /// Unified query-branching plan shared by `fetchTrackRowSummaryPage`,
    /// `fetchOrderedTrackIDs(matching:)`, `fetchOrderedTrackIDs(query:)`, and
    /// `fetchTrackIDs(atRowRanges:)` so screen, selection, and playback queue order
    /// stay 100% identical across empty, pure SQL filter, selective FTS, broad FTS,
    /// and exact-fallback queries.
    internal enum TrackQueryPlan {
        case emptyQuery(orderBy: String)
        case pureSQLFilter(clauses: [String], binds: [(OpaquePointer, Int32) -> Void], orderBy: String)
        case selectiveFTS(rowIDs: [Int64], filterClauses: [String], filterBinds: [(OpaquePointer, Int32) -> Void], orderBy: String)
        case broadFTS(
            ftsMatch: String,
            probedRowIDs: [Int64]?,
            sqlHints: [SearchSQLPrefilter],
            filterClauses: [String],
            filterBinds: [(OpaquePointer, Int32) -> Void]
        )
        case emptyResult
        case exactFallback(parsedQuery: SearchQuery, orderBy: String)
    }

    internal func resolveTrackQueryPlan(
        parsedQuery: SearchQuery,
        sort: TrackSortSpec,
        sourceID: UUID?,
        knownBroadFTSMatch: String? = nil,
        broadThreshold: Int = 1_000
    ) -> TrackQueryPlan {
        let indexedOrder = Self.indexedOrderByClause(for: sort)

        // 1. Empty search query -> direct indexed sort scan
        if parsedQuery.isEmpty {
            return .emptyQuery(orderBy: indexedOrder)
        }

        let ftsQuery = parsedQuery.containsCJKTextTerms ? nil : parsedQuery.ftsMatchQuery()
        let exactFTSQuery = parsedQuery.containsCJKTextTerms ? nil : parsedQuery.ftsExactMatchQuery()
        let sqlHints = parsedQuery.sqlPrefilters()

        // 2. Pure FTS5 + SQL prefilter fast path
        if parsedQuery.isPureFTSAndSQLFilterable {
            let (filterClauses, filterBinds) = Self.buildSQLFilterClauses(hints: sqlHints, sourceID: sourceID)

            if let ftsQuery {
                // 2a. Already identified as a broad FTS5 query
                if let broadMatch = knownBroadFTSMatch {
                    return .broadFTS(
                        ftsMatch: broadMatch,
                        probedRowIDs: nil,
                        sqlHints: sqlHints,
                        filterClauses: filterClauses,
                        filterBinds: filterBinds
                    )
                }

                // 2b. Exact-first lazy FTS5 probe
                if let exactFTSQuery, exactFTSQuery != ftsQuery,
                   let exactRowIDs = try? probeFTSRowIDs(ftsMatch: exactFTSQuery, maxProbe: broadThreshold),
                   exactRowIDs.count > broadThreshold {
                    return .broadFTS(
                        ftsMatch: exactFTSQuery,
                        probedRowIDs: exactRowIDs,
                        sqlHints: sqlHints,
                        filterClauses: filterClauses,
                        filterBinds: filterBinds
                    )
                }

                // 2c. Full prefix FTS5 probe
                if let prefixRowIDs = try? probeFTSRowIDs(ftsMatch: ftsQuery, maxProbe: broadThreshold) {
                    if prefixRowIDs.isEmpty {
                        if !parsedQuery.mayMissPrefixFTS {
                            return .emptyResult
                        }
                        // Fall through to exact fallback for mid-word substrings / source names
                    } else if prefixRowIDs.count > broadThreshold {
                        return .broadFTS(
                            ftsMatch: ftsQuery,
                            probedRowIDs: prefixRowIDs,
                            sqlHints: sqlHints,
                            filterClauses: filterClauses,
                            filterBinds: filterBinds
                        )
                    } else {
                        return .selectiveFTS(
                            rowIDs: prefixRowIDs,
                            filterClauses: filterClauses,
                            filterBinds: filterBinds,
                            orderBy: indexedOrder
                        )
                    }
                }
            } else if !filterClauses.isEmpty {
                return .pureSQLFilter(
                    clauses: filterClauses,
                    binds: filterBinds,
                    orderBy: indexedOrder
                )
            }
        }

        // 3. Exact fallback (regex, negation, virtual tags, CJK, mid-word substrings)
        return .exactFallback(parsedQuery: parsedQuery, orderBy: Self.orderByClause(for: sort))
    }

    /// Fetches a single lightweight `TrackRowSummary` page without ever materializing the full library.
    ///
    /// - Empty query: direct covering/sort-index scan with two-stage `rowid` offset skipping (`< 2 ms` at 500k).
    /// - Selective FTS5 query (`<= broadThreshold` matches): globally sorted in SQLite (`< 8 ms`).
    /// - Broad FTS5 query (`> broadThreshold` matches, e.g. `Jazz`, `Rock`, `Composition`, `Blue Note`):
    ///   early-exit `rowid`-ordered FTS5 windowed scan (with optional keyset `afterRowID` cursor!) so SQLite
    ///   stops immediately after `limit` rows instead of sorting 100k–500k rows (`< 15 ms` at 500k!).
    internal func fetchTrackRowSummaryPage(
        offset: Int,
        limit: Int,
        sort: TrackSortSpec,
        parsedQuery: SearchQuery,
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        knownBroadFTSMatch: String? = nil,
        afterFTSRowID: Int64? = nil,
        broadThreshold: Int = 1_000
    ) throws -> (rows: [TrackRowSummary], lastRowID: Int64?, broadFTSMatch: String?, exactProbeCount: Int?) {
        let safeOffset = max(0, offset)
        let safeLimit = max(0, limit)
        guard safeLimit > 0 else { return ([], nil, nil, nil) }

        let plan = resolveTrackQueryPlan(
            parsedQuery: parsedQuery,
            sort: sort,
            sourceID: sourceID,
            knownBroadFTSMatch: knownBroadFTSMatch,
            broadThreshold: broadThreshold
        )

        switch plan {
        case .emptyQuery(let orderBy):
            let rowsWithIDs: [(rowID: Int64, summary: TrackRowSummary)]
            if safeOffset == 0 {
                var sql = "SELECT \(Self.trackRowSummarySelectColumnsSQL) FROM tracks t"
                if sourceID != nil {
                    sql += " WHERE t.source_id = ?"
                }
                sql += " ORDER BY \(orderBy) LIMIT ?;"
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                var paramIdx: Int32 = 1
                if let sourceID {
                    Self.bindText(stmt, paramIdx, sourceID.uuidString)
                    paramIdx += 1
                }
                sqlite3_bind_int64(stmt, paramIdx, Int64(safeLimit))
                rowsWithIDs = try Self.stepSummaryRows(stmt, reserveCapacity: safeLimit, handle: try requireHandle())
            } else {
                // Two-stage index-only offset skip: walk only the B-tree index to find the page's rowids,
                // then fetch full lightweight projections by primary-key rowid.
                var idSQL = "SELECT t.rowid FROM tracks t"
                if sourceID != nil {
                    idSQL += " WHERE t.source_id = ?"
                }
                idSQL += " ORDER BY \(orderBy) LIMIT ? OFFSET ?;"
                let idStmt = try prepare(idSQL)
                defer { sqlite3_finalize(idStmt) }
                var paramIdx: Int32 = 1
                if let sourceID {
                    Self.bindText(idStmt, paramIdx, sourceID.uuidString)
                    paramIdx += 1
                }
                sqlite3_bind_int64(idStmt, paramIdx, Int64(safeLimit))
                sqlite3_bind_int64(idStmt, paramIdx + 1, Int64(safeOffset))

                var rowIDs: [Int64] = []
                rowIDs.reserveCapacity(safeLimit)
                while sqlite3_step(idStmt) == SQLITE_ROW {
                    rowIDs.append(Self.columnInt64(idStmt, 0))
                }
                rowsWithIDs = try fetchTrackRowSummariesByRowIDs(rowIDs)
            }
            return (rowsWithIDs.map(\.summary), rowsWithIDs.last?.rowID, nil, nil)

        case .broadFTS(let ftsMatch, let probedRowIDs, let sqlHints, let filterClauses, let filterBinds):
            if let probedRowIDs {
                if filterClauses.isEmpty && safeOffset + safeLimit <= probedRowIDs.count {
                    let sliceIDs = Array(probedRowIDs[safeOffset..<(safeOffset + safeLimit)])
                    let rowsWithIDs = try fetchTrackRowSummariesByRowIDs(sliceIDs)
                    return (rowsWithIDs.map(\.summary), rowsWithIDs.last?.rowID, ftsMatch, nil)
                }
                if let fastHiRes = try tryExecuteBroadFTSCoveringHiResPage(
                    ftsMatch: ftsMatch,
                    hints: sqlHints,
                    sourceID: sourceID,
                    offset: safeOffset,
                    limit: safeLimit,
                    afterFTSRowID: afterFTSRowID
                ) {
                    return fastHiRes
                }
                if !filterClauses.isEmpty && safeOffset == 0 {
                    return try executeBroadFTSPageReusingProbe(
                        ftsMatch: ftsMatch,
                        probedRowIDs: probedRowIDs,
                        limit: safeLimit,
                        filterClauses: filterClauses,
                        filterBinds: filterBinds
                    )
                }
            } else if let fastHiRes = try tryExecuteBroadFTSCoveringHiResPage(
                ftsMatch: ftsMatch,
                hints: sqlHints,
                sourceID: sourceID,
                offset: safeOffset,
                limit: safeLimit,
                afterFTSRowID: afterFTSRowID
            ) {
                return fastHiRes
            }
            return try executeBroadFTSPage(
                ftsMatch: ftsMatch,
                offset: safeOffset,
                limit: safeLimit,
                filterClauses: filterClauses,
                filterBinds: filterBinds,
                afterFTSRowID: afterFTSRowID
            )

        case .selectiveFTS(let prefixRowIDs, let filterClauses, let filterBinds, let orderBy):
            // Selective FTS5 query (<= broadThreshold hits): reuse probed rowids directly with exact SQLite ORDER BY!
            let exactCount: Int? = filterClauses.isEmpty ? prefixRowIDs.count : nil
            let placeholders = Array(repeating: "?", count: prefixRowIDs.count).joined(separator: ", ")
            var clauses = ["t.rowid IN (\(placeholders))"]
            clauses.append(contentsOf: filterClauses)
            let sql = """
            SELECT \(Self.trackRowSummarySelectColumnsSQL)
            FROM tracks t
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY \(orderBy)
            LIMIT ? OFFSET ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var bindIdx: Int32 = 1
            for rid in prefixRowIDs {
                sqlite3_bind_int64(stmt, bindIdx, rid)
                bindIdx += 1
            }
            for bind in filterBinds {
                bind(stmt, bindIdx)
                bindIdx += 1
            }
            sqlite3_bind_int64(stmt, bindIdx, Int64(safeLimit))
            sqlite3_bind_int64(stmt, bindIdx + 1, Int64(safeOffset))
            let rowsWithIDs = try Self.stepSummaryRows(stmt, reserveCapacity: safeLimit, handle: try requireHandle())
            return (rowsWithIDs.map(\.summary), rowsWithIDs.last?.rowID, nil, exactCount)

        case .pureSQLFilter(let filterClauses, let filterBinds, let orderBy):
            let sql = """
            SELECT \(Self.trackRowSummarySelectColumnsSQL)
            FROM tracks t
            WHERE \(filterClauses.joined(separator: " AND "))
            ORDER BY \(orderBy)
            LIMIT ? OFFSET ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var bindIdx: Int32 = 1
            for bind in filterBinds {
                bind(stmt, bindIdx)
                bindIdx += 1
            }
            sqlite3_bind_int64(stmt, bindIdx, Int64(safeLimit))
            sqlite3_bind_int64(stmt, bindIdx + 1, Int64(safeOffset))
            let rowsWithIDs = try Self.stepSummaryRows(stmt, reserveCapacity: safeLimit, handle: try requireHandle())
            return (rowsWithIDs.map(\.summary), rowsWithIDs.last?.rowID, nil, nil)

        case .emptyResult:
            return ([], nil, nil, 0)

        case .exactFallback(let parsedQuery, _):
            return try fetchExactFallbackSummaryPage(
                offset: safeOffset,
                limit: safeLimit,
                sort: sort,
                parsedQuery: parsedQuery,
                sourceID: sourceID,
                virtualTags: virtualTags
            )
        }
    }

    /// Two-stage covering-index fast path for broad FTS5 + `hires:true` queries:
    /// checks `idx_tracks_v4_effective_hires` (~1.2 MB partial index) BEFORE touching the main `tracks` table,
    /// avoiding thousands of discarded table reads on low-selectivity genre+hires combinations.
    private func tryExecuteBroadFTSCoveringHiResPage(
        ftsMatch: String,
        hints: [SearchSQLPrefilter],
        sourceID: UUID?,
        offset: Int,
        limit: Int,
        afterFTSRowID: Int64?
    ) throws -> (rows: [TrackRowSummary], lastRowID: Int64?, broadFTSMatch: String?, exactProbeCount: Int?)? {
        guard sourceID == nil,
              hints.count == 1,
              case .isHiRes(true) = hints[0] else {
            return nil
        }

        let useKeyset = (afterFTSRowID != nil)
        var sql = """
        SELECT f.rowid
        FROM tracks_fts f
        WHERE tracks_fts MATCH ?
        """
        if useKeyset {
            sql += " AND f.rowid > ?"
        }
        sql += """
         AND EXISTS (
            SELECT 1 FROM tracks h INDEXED BY idx_tracks_v4_effective_hires
            WHERE (h.is_hires = h.is_hires) = 1
              AND (h.is_hires = 1 OR h.format IN ('dsf','dff') OR ((h.is_lossless = 1 OR h.format IN ('flac','alac','wav','aiff','wavpack','ape','dsf','dff')) AND (h.sample_rate > 48000 OR h.bit_depth > 16)))
              AND h.rowid = f.rowid
        )
        LIMIT ?
        """
        if !useKeyset {
            sql += " OFFSET ?"
        }
        sql += ";"

        // Gracefully return nil if a legacy DB lacks the partial index
        guard let stmt = try? prepare(sql) else { return nil }
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        Self.bindText(stmt, bindIdx, ftsMatch)
        bindIdx += 1
        if let cursor = afterFTSRowID {
            sqlite3_bind_int64(stmt, bindIdx, cursor)
            bindIdx += 1
        }
        sqlite3_bind_int64(stmt, bindIdx, Int64(limit))
        if !useKeyset {
            sqlite3_bind_int64(stmt, bindIdx + 1, Int64(offset))
        }

        var rowIDs: [Int64] = []
        rowIDs.reserveCapacity(limit)
        while sqlite3_step(stmt) == SQLITE_ROW {
            rowIDs.append(Self.columnInt64(stmt, 0))
        }
        let rowsWithIDs = try fetchTrackRowSummariesByRowIDs(rowIDs)
        return (rowsWithIDs.map(\.summary), rowsWithIDs.last?.rowID, ftsMatch, nil)
    }

    private func executeBroadFTSPageReusingProbe(
        ftsMatch: String,
        probedRowIDs: [Int64],
        limit: Int,
        filterClauses: [String],
        filterBinds: [(OpaquePointer, Int32) -> Void]
    ) throws -> (rows: [TrackRowSummary], lastRowID: Int64?, broadFTSMatch: String?, exactProbeCount: Int?) {
        let handle = try requireHandle()
        var collected: [(rowID: Int64, summary: TrackRowSummary)] = []
        collected.reserveCapacity(limit)

        // Filter already-probed FTS5 rowids in chunks without re-scanning FTS5 from row 0
        let chunkSize = 500
        var idx = 0
        while idx < probedRowIDs.count && collected.count < limit {
            let end = min(idx + chunkSize, probedRowIDs.count)
            let chunk = probedRowIDs[idx..<end]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            var clauses = ["t.rowid IN (\(placeholders))"]
            clauses.append(contentsOf: filterClauses)
            let remaining = limit - collected.count
            let sql = """
            SELECT \(Self.trackRowSummarySelectColumnsSQL)
            FROM tracks t
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY t.rowid ASC
            LIMIT ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var bindIdx: Int32 = 1
            for rid in chunk {
                sqlite3_bind_int64(stmt, bindIdx, rid)
                bindIdx += 1
            }
            for bind in filterBinds {
                bind(stmt, bindIdx)
                bindIdx += 1
            }
            sqlite3_bind_int64(stmt, bindIdx, Int64(remaining))
            let batch = try Self.stepSummaryRows(stmt, reserveCapacity: remaining, handle: handle)
            collected.append(contentsOf: batch)
            idx = end
        }

        if collected.count < limit, let cursorRowID = probedRowIDs.last {
            let remainder = try executeBroadFTSPage(
                ftsMatch: ftsMatch,
                offset: 0,
                limit: limit - collected.count,
                filterClauses: filterClauses,
                filterBinds: filterBinds,
                afterFTSRowID: cursorRowID
            )
            let mergedSummaries = collected.map(\.summary) + remainder.rows
            return (mergedSummaries, remainder.lastRowID ?? collected.last?.rowID, ftsMatch, nil)
        }

        return (collected.map(\.summary), collected.last?.rowID, ftsMatch, nil)
    }

    private func executeBroadFTSPage(
        ftsMatch: String,
        offset: Int,
        limit: Int,
        filterClauses: [String],
        filterBinds: [(OpaquePointer, Int32) -> Void],
        afterFTSRowID: Int64?
    ) throws -> (rows: [TrackRowSummary], lastRowID: Int64?, broadFTSMatch: String?, exactProbeCount: Int?) {
        var clauses: [String] = ["tracks_fts MATCH ?"]
        var binds: [(OpaquePointer, Int32) -> Void] = [
            { stmt, idx in Self.bindText(stmt, idx, ftsMatch) }
        ]
        let useKeyset = (afterFTSRowID != nil)
        if let cursorRowID = afterFTSRowID {
            clauses.append("f.rowid > ?")
            binds.append { stmt, idx in sqlite3_bind_int64(stmt, idx, cursorRowID) }
        }
        clauses.append(contentsOf: filterClauses)
        binds.append(contentsOf: filterBinds)

        var sql = """
        SELECT \(Self.trackRowSummarySelectColumnsSQL)
        FROM tracks_fts f
        CROSS JOIN tracks t ON t.rowid = f.rowid
        WHERE \(clauses.joined(separator: " AND "))
        LIMIT ?
        """
        if !useKeyset {
            sql += " OFFSET ?"
        }
        sql += ";"

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var bindIdx: Int32 = 1
        for bind in binds {
            bind(stmt, bindIdx)
            bindIdx += 1
        }
        sqlite3_bind_int64(stmt, bindIdx, Int64(limit))
        if !useKeyset {
            sqlite3_bind_int64(stmt, bindIdx + 1, Int64(offset))
        }
        let rowsWithIDs = try Self.stepSummaryRows(stmt, reserveCapacity: limit, handle: try requireHandle())
        return (rowsWithIDs.map(\.summary), rowsWithIDs.last?.rowID, ftsMatch, nil)
    }

    private func fetchExactFallbackSummaryPage(
        offset: Int,
        limit: Int,
        sort: TrackSortSpec,
        parsedQuery: SearchQuery,
        sourceID: UUID?,
        virtualTags: [VirtualTagDefinition]
    ) throws -> (rows: [TrackRowSummary], lastRowID: Int64?, broadFTSMatch: String?, exactProbeCount: Int?) {
        let result = try searchTrackSummaryPageExactFallback(
            parsedQuery: parsedQuery,
            sourceID: sourceID,
            virtualTags: virtualTags,
            sort: sort,
            offset: offset,
            limit: limit
        )
        return (result.rows, nil, nil, result.totalCount)
    }

    private func fetchTrackRowSummariesByRowIDs(_ rowIDs: [Int64]) throws -> [(rowID: Int64, summary: TrackRowSummary)] {
        guard !rowIDs.isEmpty else { return [] }
        let handle = try requireHandle()
        var byRowID: [Int64: TrackRowSummary] = [:]
        byRowID.reserveCapacity(rowIDs.count)

        let chunkSize = 500
        var idx = 0
        while idx < rowIDs.count {
            let end = min(idx + chunkSize, rowIDs.count)
            let chunk = rowIDs[idx..<end]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let stmt = try prepare("SELECT \(Self.trackRowSummarySelectColumnsSQL) FROM tracks t WHERE t.rowid IN (\(placeholders));")
            defer { sqlite3_finalize(stmt) }
            for (i, rid) in chunk.enumerated() {
                sqlite3_bind_int64(stmt, Int32(i + 1), rid)
            }
            let rows = try Self.stepSummaryRows(stmt, reserveCapacity: chunk.count, handle: handle)
            for item in rows {
                byRowID[item.rowID] = item.summary
            }
            idx = end
        }

        var ordered: [(rowID: Int64, summary: TrackRowSummary)] = []
        ordered.reserveCapacity(rowIDs.count)
        for rid in rowIDs {
            if let summary = byRowID[rid] {
                ordered.append((rid, summary))
            }
        }
        return ordered
    }

    /// Resolves an arbitrary subset of track IDs (`ids`) into exact on-screen order matching
    /// `fetchTrackRowSummaryPage` for the given `sort`, `query`, and `sourceID`.
    ///
    /// Uses the shared `resolveTrackQueryPlan` helper and a single global SQLite `ORDER BY`
    /// (via a savepoint-scoped temporary table when `ids.count > 500`) so selections of any size —
    /// including 600+ uncached Shift-clicked rows — preserve exact screen order without ever hitting
    /// SQLite's bind-variable limit.
    public func fetchOrderedTrackIDs(
        matching ids: Set<UUID>,
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        knownBroadFTSMatch: String? = nil,
        broadThreshold: Int = 1_000
    ) throws -> [UUID] {
        guard !ids.isEmpty else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = SearchQueryParser.parse(trimmed)
        let plan = resolveTrackQueryPlan(
            parsedQuery: parsed,
            sort: sort,
            sourceID: sourceID,
            knownBroadFTSMatch: knownBroadFTSMatch,
            broadThreshold: broadThreshold
        )

        switch plan {
        case .emptyQuery(let orderBy):
            var extraClauses: [String] = []
            var extraBinds: [(OpaquePointer, Int32) -> Void] = []
            if let sourceID {
                extraClauses.append("t.source_id = ?")
                let sid = sourceID.uuidString
                extraBinds.append { stmt, idx in Self.bindText(stmt, idx, sid) }
            }
            return try queryOrderedTrackIDs(
                matching: ids,
                extraClauses: extraClauses,
                extraBinds: extraBinds,
                orderBy: orderBy
            )

        case .pureSQLFilter(let filterClauses, let filterBinds, let orderBy):
            return try queryOrderedTrackIDs(
                matching: ids,
                extraClauses: filterClauses,
                extraBinds: filterBinds,
                orderBy: orderBy
            )

        case .selectiveFTS(let rowIDs, let filterClauses, let filterBinds, let orderBy):
            let allowedRowIDs = Set(rowIDs)
            let orderedPairs = try queryOrderedRowAndTrackIDs(
                matching: ids,
                extraClauses: filterClauses,
                extraBinds: filterBinds,
                orderBy: orderBy
            )
            return orderedPairs.compactMap { allowedRowIDs.contains($0.rowID) ? $0.id : nil }

        case .broadFTS(let ftsMatch, _, _, let filterClauses, let filterBinds):
            // Broad FTS5 pages stream in ascending rowid order; filter in SQLite using the EXACT
            // FTS5 match string the screen used rather than Swift substring matching.
            var clauses = ["t.rowid IN (SELECT rowid FROM tracks_fts WHERE tracks_fts MATCH ?)"]
            var binds: [(OpaquePointer, Int32) -> Void] = [
                { stmt, idx in Self.bindText(stmt, idx, ftsMatch) }
            ]
            clauses.append(contentsOf: filterClauses)
            binds.append(contentsOf: filterBinds)
            return try queryOrderedTrackIDs(
                matching: ids,
                extraClauses: clauses,
                extraBinds: binds,
                orderBy: "t.rowid ASC"
            )

        case .emptyResult:
            return []

        case .exactFallback(let parsedQuery, let orderBy):
            var extraClauses: [String] = []
            var extraBinds: [(OpaquePointer, Int32) -> Void] = []
            if let sourceID {
                extraClauses.append("t.source_id = ?")
                let sid = sourceID.uuidString
                extraBinds.append { stmt, idx in Self.bindText(stmt, idx, sid) }
            }
            let candidates = try queryOrderedTracks(
                matching: ids,
                extraClauses: extraClauses,
                extraBinds: extraBinds,
                orderBy: orderBy
            )
            let sourceNameMap: [UUID: String] = parsedQuery.referencesSourcesOrFreeText ? try fetchSourceNameMap() : [:]
            let needsVirtualTags = parsedQuery.referencesVirtualTags
            let compiledVirtualTags: [CompiledVirtualTag] = needsVirtualTags
                ? virtualTags.compactMap { try? VirtualTagEngine.shared.compile($0) }
                : []
            return candidates.compactMap { track in
                var vtags: [String: String] = [:]
                if needsVirtualTags {
                    vtags.reserveCapacity(compiledVirtualTags.count)
                    for compiled in compiledVirtualTags {
                        vtags[compiled.key] = compiled.evaluate(for: track)
                    }
                }
                let srcName = track.sourceID.flatMap { sourceNameMap[$0] }
                return parsedQuery.matches(track: track, virtualTags: vtags, sourceName: srcName) ? track.id : nil
            }
        }
    }

    /// Resolves one or more contiguous 0-based on-screen row ranges into track IDs in ascending
    /// screen order using one `SELECT t.id ... LIMIT ? OFFSET ?` per contiguous range without
    /// hydrating `TrackRowSummary` rows or thrashing the bounded page cache.
    internal func fetchTrackIDs(
        atRowRanges ranges: [Range<Int>],
        sort: TrackSortSpec = TrackSortSpec(),
        query: String = "",
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        knownBroadFTSMatch: String? = nil,
        broadThreshold: Int = 1_000
    ) throws -> (ids: [UUID], broadFTSMatch: String?) {
        let validRanges = ranges.filter { $0.lowerBound >= 0 && !$0.isEmpty }
        guard !validRanges.isEmpty else { return ([], nil) }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = SearchQueryParser.parse(trimmed)
        let plan = resolveTrackQueryPlan(
            parsedQuery: parsed,
            sort: sort,
            sourceID: sourceID,
            knownBroadFTSMatch: knownBroadFTSMatch,
            broadThreshold: broadThreshold
        )

        let totalRequested = validRanges.reduce(0) { $0 + $1.count }
        let handle = try requireHandle()
        func stepUUIDs(_ stmt: OpaquePointer, reserve: Int) throws -> [UUID] {
            var out: [UUID] = []
            out.reserveCapacity(min(reserve, 4096))
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    if let uuid = UUID(uuidString: Self.columnString(stmt, 0)) {
                        out.append(uuid)
                    }
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("Range track IDs query failed (code \(rc)): \(Self.errorMessage(handle))")
                }
            }
            return out
        }

        switch plan {
        case .emptyQuery(let orderBy):
            var result: [UUID] = []
            result.reserveCapacity(totalRequested)
            var sql = "SELECT t.id FROM tracks t"
            if sourceID != nil {
                sql += " WHERE t.source_id = ?"
            }
            sql += " ORDER BY \(orderBy) LIMIT ? OFFSET ?;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for range in validRanges {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                var bindIdx: Int32 = 1
                if let sourceID {
                    Self.bindText(stmt, bindIdx, sourceID.uuidString)
                    bindIdx += 1
                }
                sqlite3_bind_int64(stmt, bindIdx, Int64(range.count))
                sqlite3_bind_int64(stmt, bindIdx + 1, Int64(range.lowerBound))
                result.append(contentsOf: try stepUUIDs(stmt, reserve: range.count))
            }
            return (result, nil)

        case .pureSQLFilter(let filterClauses, let filterBinds, let orderBy):
            var result: [UUID] = []
            result.reserveCapacity(totalRequested)
            let sql = "SELECT t.id FROM tracks t WHERE \(filterClauses.joined(separator: " AND ")) ORDER BY \(orderBy) LIMIT ? OFFSET ?;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for range in validRanges {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                var bindIdx: Int32 = 1
                for bind in filterBinds {
                    bind(stmt, bindIdx)
                    bindIdx += 1
                }
                sqlite3_bind_int64(stmt, bindIdx, Int64(range.count))
                sqlite3_bind_int64(stmt, bindIdx + 1, Int64(range.lowerBound))
                result.append(contentsOf: try stepUUIDs(stmt, reserve: range.count))
            }
            return (result, nil)

        case .selectiveFTS(let rowIDs, let filterClauses, let filterBinds, let orderBy):
            var result: [UUID] = []
            result.reserveCapacity(totalRequested)
            for range in validRanges {
                let ids = try queryTrackIDsInRowIDSet(
                    rowIDs,
                    extraClauses: filterClauses,
                    extraBinds: filterBinds,
                    orderBy: orderBy,
                    limit: range.count,
                    offset: range.lowerBound
                )
                result.append(contentsOf: ids)
            }
            return (result, nil)

        case .broadFTS(let ftsMatch, _, _, let filterClauses, let filterBinds):
            var result: [UUID] = []
            result.reserveCapacity(totalRequested)
            var clauses = ["tracks_fts MATCH ?"]
            var binds: [(OpaquePointer, Int32) -> Void] = [
                { stmt, idx in Self.bindText(stmt, idx, ftsMatch) }
            ]
            clauses.append(contentsOf: filterClauses)
            binds.append(contentsOf: filterBinds)
            let sql = """
            SELECT t.id
            FROM tracks_fts f
            CROSS JOIN tracks t ON t.rowid = f.rowid
            WHERE \(clauses.joined(separator: " AND "))
            LIMIT ? OFFSET ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for range in validRanges {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                var bindIdx: Int32 = 1
                for bind in binds {
                    bind(stmt, bindIdx)
                    bindIdx += 1
                }
                sqlite3_bind_int64(stmt, bindIdx, Int64(range.count))
                sqlite3_bind_int64(stmt, bindIdx + 1, Int64(range.lowerBound))
                result.append(contentsOf: try stepUUIDs(stmt, reserve: range.count))
            }
            return (result, ftsMatch)

        case .emptyResult:
            return ([], nil)

        case .exactFallback(let parsedQuery, _):
            let maxUpperBound = validRanges.map(\.upperBound).max() ?? 0
            let filtered = try searchTracks(
                parsedQuery: parsedQuery,
                virtualTags: virtualTags,
                sort: sort,
                limit: maxUpperBound,
                sourceID: sourceID
            )
            var result: [UUID] = []
            result.reserveCapacity(totalRequested)
            for range in validRanges {
                guard range.lowerBound < filtered.count else { continue }
                let end = min(range.upperBound, filtered.count)
                for idx in range.lowerBound..<end {
                    result.append(filtered[idx].id)
                }
            }
            return (result, nil)
        }
    }

    internal func queryTrackIDsInRowIDSet(
        _ rowIDs: [Int64],
        extraClauses: [String],
        extraBinds: [(OpaquePointer, Int32) -> Void],
        orderBy: String,
        limit: Int?,
        offset: Int?
    ) throws -> [UUID] {
        guard !rowIDs.isEmpty else { return [] }
        let handle = try requireHandle()
        func stepUUIDs(_ stmt: OpaquePointer) throws -> [UUID] {
            var results: [UUID] = []
            results.reserveCapacity(min(limit ?? rowIDs.count, 4096))
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    if let uuid = UUID(uuidString: Self.columnString(stmt, 0)) {
                        results.append(uuid)
                    }
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("RowID-scoped track IDs query failed (code \(rc)): \(Self.errorMessage(handle))")
                }
            }
            return results
        }

        let limitClause: String
        switch (limit, offset) {
        case (let l?, let o?):
            _ = (l, o)
            limitClause = " LIMIT ? OFFSET ?"
        case (let l?, nil):
            _ = l
            limitClause = " LIMIT ?"
        default:
            limitClause = ""
        }

        if rowIDs.count <= 900 {
            let placeholders = Array(repeating: "?", count: rowIDs.count).joined(separator: ", ")
            var clauses = ["t.rowid IN (\(placeholders))"]
            clauses.append(contentsOf: extraClauses)
            let sql = "SELECT t.id FROM tracks t WHERE \(clauses.joined(separator: " AND ")) ORDER BY \(orderBy)\(limitClause);"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var bindIdx: Int32 = 1
            for rid in rowIDs {
                sqlite3_bind_int64(stmt, bindIdx, rid)
                bindIdx += 1
            }
            for bind in extraBinds {
                bind(stmt, bindIdx)
                bindIdx += 1
            }
            if let limit {
                sqlite3_bind_int64(stmt, bindIdx, Int64(limit))
                bindIdx += 1
                if let offset {
                    sqlite3_bind_int64(stmt, bindIdx, Int64(offset))
                }
            }
            return try stepUUIDs(stmt)
        }

        try Self.executeRaw(handle, sql: "SAVEPOINT sk_fts_rowids;")
        do {
            try Self.executeRaw(
                handle,
                sql: "CREATE TEMP TABLE IF NOT EXISTS temp_fts_rowids (rid INTEGER PRIMARY KEY) WITHOUT ROWID;"
            )
            try Self.executeRaw(handle, sql: "DELETE FROM temp_fts_rowids;")

            let batchSize = 450
            var pos = 0
            while pos < rowIDs.count {
                let end = min(pos + batchSize, rowIDs.count)
                let slice = rowIDs[pos..<end]
                let placeholders = Array(repeating: "(?)", count: slice.count).joined(separator: ", ")
                let ins = try prepare("INSERT OR IGNORE INTO temp_fts_rowids (rid) VALUES \(placeholders);")
                defer { sqlite3_finalize(ins) }
                for (i, rid) in slice.enumerated() {
                    sqlite3_bind_int64(ins, Int32(i + 1), rid)
                }
                guard sqlite3_step(ins) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError("Failed populating temp_fts_rowids: \(Self.errorMessage(handle))")
                }
                pos = end
            }

            let whereSQL = extraClauses.isEmpty ? "" : " WHERE \(extraClauses.joined(separator: " AND "))"
            let sql = """
            SELECT t.id
            FROM temp_fts_rowids r
            JOIN tracks t ON t.rowid = r.rid\(whereSQL)
            ORDER BY \(orderBy)\(limitClause);
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var bindIdx: Int32 = 1
            for bind in extraBinds {
                bind(stmt, bindIdx)
                bindIdx += 1
            }
            if let limit {
                sqlite3_bind_int64(stmt, bindIdx, Int64(limit))
                bindIdx += 1
                if let offset {
                    sqlite3_bind_int64(stmt, bindIdx, Int64(offset))
                }
            }
            let result = try stepUUIDs(stmt)
            try Self.executeRaw(handle, sql: "DELETE FROM temp_fts_rowids;")
            try Self.executeRaw(handle, sql: "RELEASE SAVEPOINT sk_fts_rowids;")
            return result
        } catch {
            try? Self.executeRaw(handle, sql: "ROLLBACK TO SAVEPOINT sk_fts_rowids;")
            try? Self.executeRaw(handle, sql: "RELEASE SAVEPOINT sk_fts_rowids;")
            throw error
        }
    }

    private func withScopedSelectedIDs<T>(
        _ ids: Set<UUID>,
        directThreshold: Int = 500,
        direct: ([UUID]) throws -> T,
        viaTempTable: () throws -> T
    ) throws -> T {
        if ids.count <= directThreshold {
            return try direct(Array(ids))
        }
        let handle = try requireHandle()
        try Self.executeRaw(handle, sql: "SAVEPOINT sk_ordered_sel;")
        do {
            try Self.executeRaw(
                handle,
                sql: "CREATE TEMP TABLE IF NOT EXISTS temp_selected_track_ids (id TEXT PRIMARY KEY) WITHOUT ROWID;"
            )
            try Self.executeRaw(handle, sql: "DELETE FROM temp_selected_track_ids;")

            let allIDs = Array(ids)
            let batchSize = 450
            var offset = 0
            while offset < allIDs.count {
                let end = min(offset + batchSize, allIDs.count)
                let slice = allIDs[offset..<end]
                let placeholders = Array(repeating: "(?)", count: slice.count).joined(separator: ", ")
                let stmt = try prepare("INSERT OR IGNORE INTO temp_selected_track_ids (id) VALUES \(placeholders);")
                defer { sqlite3_finalize(stmt) }
                for (i, id) in slice.enumerated() {
                    Self.bindText(stmt, Int32(i + 1), id.uuidString)
                }
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError("Failed populating temp_selected_track_ids: \(Self.errorMessage(handle))")
                }
                offset = end
            }

            let result = try viaTempTable()
            try Self.executeRaw(handle, sql: "DELETE FROM temp_selected_track_ids;")
            try Self.executeRaw(handle, sql: "RELEASE SAVEPOINT sk_ordered_sel;")
            return result
        } catch {
            try? Self.executeRaw(handle, sql: "ROLLBACK TO SAVEPOINT sk_ordered_sel;")
            try? Self.executeRaw(handle, sql: "RELEASE SAVEPOINT sk_ordered_sel;")
            throw error
        }
    }

    private func queryOrderedTrackIDs(
        matching ids: Set<UUID>,
        extraClauses: [String],
        extraBinds: [(OpaquePointer, Int32) -> Void],
        orderBy: String
    ) throws -> [UUID] {
        let pairs = try queryOrderedRowAndTrackIDs(
            matching: ids,
            extraClauses: extraClauses,
            extraBinds: extraBinds,
            orderBy: orderBy
        )
        return pairs.map(\.id)
    }

    private func queryOrderedRowAndTrackIDs(
        matching ids: Set<UUID>,
        extraClauses: [String],
        extraBinds: [(OpaquePointer, Int32) -> Void],
        orderBy: String
    ) throws -> [(rowID: Int64, id: UUID)] {
        let handle = try requireHandle()
        func stepPairs(_ stmt: OpaquePointer) throws -> [(rowID: Int64, id: UUID)] {
            var results: [(rowID: Int64, id: UUID)] = []
            results.reserveCapacity(ids.count)
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let rowID = Self.columnInt64(stmt, 0)
                    if let uuid = UUID(uuidString: Self.columnString(stmt, 1)) {
                        results.append((rowID, uuid))
                    }
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("Ordered track IDs query failed (code \(rc)): \(Self.errorMessage(handle))")
                }
            }
            return results
        }

        return try withScopedSelectedIDs(
            ids,
            direct: { idList in
                let placeholders = Array(repeating: "?", count: idList.count).joined(separator: ", ")
                var clauses = ["t.id IN (\(placeholders))"]
                clauses.append(contentsOf: extraClauses)
                let sql = "SELECT t.rowid, t.id FROM tracks t WHERE \(clauses.joined(separator: " AND ")) ORDER BY \(orderBy);"
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                var bindIdx: Int32 = 1
                for id in idList {
                    Self.bindText(stmt, bindIdx, id.uuidString)
                    bindIdx += 1
                }
                for bind in extraBinds {
                    bind(stmt, bindIdx)
                    bindIdx += 1
                }
                return try stepPairs(stmt)
            },
            viaTempTable: {
                let whereSQL = extraClauses.isEmpty ? "" : " WHERE \(extraClauses.joined(separator: " AND "))"
                let sql = """
                SELECT t.rowid, t.id
                FROM temp_selected_track_ids s
                JOIN tracks t ON t.id = s.id\(whereSQL)
                ORDER BY \(orderBy);
                """
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                for (i, bind) in extraBinds.enumerated() {
                    bind(stmt, Int32(i + 1))
                }
                return try stepPairs(stmt)
            }
        )
    }

    private func queryOrderedTracks(
        matching ids: Set<UUID>,
        extraClauses: [String],
        extraBinds: [(OpaquePointer, Int32) -> Void],
        orderBy: String
    ) throws -> [Track] {
        let handle = try requireHandle()
        func stepTracks(_ stmt: OpaquePointer) throws -> [Track] {
            var results: [Track] = []
            results.reserveCapacity(ids.count)
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    results.append(Self.readTrack(from: stmt, hasOmittedBlobs: true))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("Ordered tracks query failed (code \(rc)): \(Self.errorMessage(handle))")
                }
            }
            return results
        }

        return try withScopedSelectedIDs(
            ids,
            direct: { idList in
                let placeholders = Array(repeating: "?", count: idList.count).joined(separator: ", ")
                var clauses = ["t.id IN (\(placeholders))"]
                clauses.append(contentsOf: extraClauses)
                let sql = "SELECT \(Self.trackListSelectColumnsSQL) FROM tracks t WHERE \(clauses.joined(separator: " AND ")) ORDER BY \(orderBy);"
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                var bindIdx: Int32 = 1
                for id in idList {
                    Self.bindText(stmt, bindIdx, id.uuidString)
                    bindIdx += 1
                }
                for bind in extraBinds {
                    bind(stmt, bindIdx)
                    bindIdx += 1
                }
                return try stepTracks(stmt)
            },
            viaTempTable: {
                let whereSQL = extraClauses.isEmpty ? "" : " WHERE \(extraClauses.joined(separator: " AND "))"
                let sql = """
                SELECT \(Self.trackListSelectColumnsSQL)
                FROM temp_selected_track_ids s
                JOIN tracks t ON t.id = s.id\(whereSQL)
                ORDER BY \(orderBy);
                """
                let stmt = try prepare(sql)
                defer { sqlite3_finalize(stmt) }
                for (i, bind) in extraBinds.enumerated() {
                    bind(stmt, Int32(i + 1))
                }
                return try stepTracks(stmt)
            }
        )
    }

    internal func requiresExactFallback(
        parsedQuery: SearchQuery,
        sourceID: UUID?,
        broadThreshold: Int = 1_000
    ) -> Bool {
        let plan = resolveTrackQueryPlan(
            parsedQuery: parsedQuery,
            sort: TrackSortSpec(),
            sourceID: sourceID,
            knownBroadFTSMatch: nil,
            broadThreshold: broadThreshold
        )
        if case .exactFallback = plan { return true }
        return false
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

    /// Computes indexed A-Z / `#` / script jump anchors in SQLite without loading full Track rows or intermediate pages.
    /// Uses SQLite's exact `MAC_LOCALIZED` collation (`ORDER BY ch COLLATE MAC_LOCALIZED`) so bucket offsets
    /// match sorted rows identically across locales, diacritics, symbols, and scripts (H8, M8).
    public func fetchAlphabetIndexAnchors(
        sort: TrackSortSpec,
        parsedQuery: SearchQuery,
        sourceID: UUID?,
        virtualTags: [VirtualTagDefinition],
        locale: Locale = .current,
        precomputedFallbackIDs: Set<UUID>? = nil,
        broadThreshold: Int = 1_000
    ) throws -> [AlphabetIndexAnchor] {
        guard let column = Self.alphabetSortColumn(for: sort.field) else {
            return []
        }
        let handle = try requireHandle()
        let plan = resolveTrackQueryPlan(
            parsedQuery: parsedQuery,
            sort: sort,
            sourceID: sourceID,
            knownBroadFTSMatch: nil,
            broadThreshold: broadThreshold
        )

        /// Converts SQLite `MAC_LOCALIZED`-ordered `(initial, count)` groups directly into exact bucket offsets.
        func buildCollationExactAnchors(_ orderedInitialCounts: [(initial: String, count: Int)]) -> [AlphabetIndexAnchor] {
            var anchors: [AlphabetIndexAnchor] = []
            var seen = Set<String>()
            var offset = 0
            for (initial, cnt) in orderedInitialCounts where cnt > 0 {
                let bucket = Self.alphabetBucket(for: initial, locale: locale)
                if seen.insert(bucket).inserted {
                    anchors.append(AlphabetIndexAnchor(letter: bucket, firstRowIndex: offset))
                }
                offset += cnt
            }
            return anchors
        }

        func collectInitialCounts(_ stmt: OpaquePointer) throws -> [(initial: String, count: Int)] {
            var counts: [(initial: String, count: Int)] = []
            counts.reserveCapacity(64)
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    counts.append((Self.columnString(stmt, 0), Self.columnInt(stmt, 1)))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("Alphabet anchor query failed (code \(rc)): \(Self.errorMessage(handle))")
                }
            }
            return counts
        }

        func collectOrderedColumn(_ stmt: OpaquePointer) throws -> [AlphabetIndexAnchor] {
            var anchors: [AlphabetIndexAnchor] = []
            var seen = Set<String>()
            var rowIndex = 0
            while true {
                if (rowIndex & 0x7FF) == 0 { try Task.checkCancellation() }
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let bucket = Self.alphabetBucket(for: Self.columnString(stmt, 0), locale: locale)
                    if seen.insert(bucket).inserted {
                        anchors.append(AlphabetIndexAnchor(letter: bucket, firstRowIndex: rowIndex))
                    }
                    rowIndex += 1
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("Alphabet anchor query failed (code \(rc)): \(Self.errorMessage(handle))")
                }
            }
            return anchors
        }

        let dir = sort.ascending ? "ASC" : "DESC"

        switch plan {
        case .emptyResult:
            return []

        case .broadFTS:
            // Broad FTS5 pages intentionally paginate in FTS rowid order (`executeBroadFTSPage`) so
            // 100k-500k result sets stay < 15 ms. Because rows are not alphabetically ordered under
            // `.broadFTS`, hide the A-Z index rather than jumping to mismatched offsets (M8).
            return []

        case .emptyQuery:
            let whereSQL = sourceID != nil ? " WHERE t.source_id = ?" : ""
            let sql = "SELECT substr(ltrim(COALESCE(\(column), '')), 1, 1) AS ch, COUNT(*) FROM tracks t\(whereSQL) GROUP BY ch ORDER BY ch COLLATE MAC_LOCALIZED \(dir);"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            if let sourceID {
                Self.bindText(stmt, 1, sourceID.uuidString)
            }
            return buildCollationExactAnchors(try collectInitialCounts(stmt))

        case .pureSQLFilter(let clauses, let binds, _):
            let whereSQL = clauses.isEmpty ? "" : " WHERE \(clauses.joined(separator: " AND "))"
            let sql = "SELECT substr(ltrim(COALESCE(\(column), '')), 1, 1) AS ch, COUNT(*) FROM tracks t\(whereSQL) GROUP BY ch ORDER BY ch COLLATE MAC_LOCALIZED \(dir);"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for (i, bind) in binds.enumerated() {
                bind(stmt, Int32(i + 1))
            }
            return buildCollationExactAnchors(try collectInitialCounts(stmt))

        case .selectiveFTS(let rowIDs, let filterClauses, let filterBinds, let orderBy):
            guard !rowIDs.isEmpty else { return [] }
            let placeholders = Array(repeating: "?", count: rowIDs.count).joined(separator: ", ")
            var clauses = ["t.rowid IN (\(placeholders))"]
            clauses.append(contentsOf: filterClauses)
            let sql = "SELECT \(column) FROM tracks t WHERE \(clauses.joined(separator: " AND ")) ORDER BY \(orderBy);"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var bindIdx: Int32 = 1
            for rid in rowIDs {
                sqlite3_bind_int64(stmt, bindIdx, rid)
                bindIdx += 1
            }
            for bind in filterBinds {
                bind(stmt, bindIdx)
                bindIdx += 1
            }
            return try collectOrderedColumn(stmt)

        case .exactFallback(let fallbackQuery, let orderBy):
            // Reuse precomputed fallback IDs when supplied by VirtualizedTrackStore (zero double decoding!).
            let matchedIDs: Set<UUID>
            if let precomputedFallbackIDs {
                matchedIDs = precomputedFallbackIDs
            } else {
                matchedIDs = try searchTrackIDs(query: fallbackQuery, sourceID: sourceID, virtualTags: virtualTags)
            }
            guard !matchedIDs.isEmpty else { return [] }
            return try withScopedSelectedIDs(
                matchedIDs,
                direct: { idList in
                    let placeholders = Array(repeating: "?", count: idList.count).joined(separator: ", ")
                    let sql = "SELECT \(column) FROM tracks t WHERE t.id IN (\(placeholders)) ORDER BY \(orderBy);"
                    let stmt = try prepare(sql)
                    defer { sqlite3_finalize(stmt) }
                    for (i, id) in idList.enumerated() {
                        Self.bindText(stmt, Int32(i + 1), id.uuidString)
                    }
                    return try collectOrderedColumn(stmt)
                },
                viaTempTable: {
                    let sql = """
                    SELECT \(column)
                    FROM temp_selected_track_ids s
                    JOIN tracks t ON t.id = s.id
                    ORDER BY \(orderBy);
                    """
                    let stmt = try prepare(sql)
                    defer { sqlite3_finalize(stmt) }
                    return try collectOrderedColumn(stmt)
                }
            )
        }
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
            enum Mode { case scalar(String), jsonArray(String), joinedArray(String) }
            let mode: Mode?
            switch field {
            case .album: mode = .scalar("t.album")
            case .genre: mode = .jsonArray("t.genres_json")
            case .artist: mode = .jsonArray("t.artists_json")
            case .albumArtist: mode = .joinedArray("t.album_artists_json")
            default: mode = nil
            }
            guard let mode else {
                results.append([:])
                continue
            }

            let colName: String
            switch mode {
            case .scalar(let c), .jsonArray(let c), .joinedArray(let c): colName = c
            }

            // Order tracks with non-empty artwork_hash first, then deterministically by file_path ASC,
            // so the first row seen for every facet value supplies a consistent (hash, path) from ONE track.
            let sql = """
            SELECT \(colName), t.artwork_hash, t.file_path
            FROM tracks t\(whereSQL)
            ORDER BY CASE WHEN t.artwork_hash IS NOT NULL AND t.artwork_hash != '' THEN 0 ELSE 1 END,
                     t.file_path ASC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            if let sourceID {
                Self.bindText(stmt, 1, sourceID.uuidString)
            }
            var map: [String: (hash: String?, path: String?)] = [:]
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let rawVal = Self.columnString(stmt, 0)
                    let hash = Self.columnOptionalString(stmt, 1).flatMap { $0.isEmpty ? nil : $0 }
                    let path = Self.columnOptionalString(stmt, 2)
                    switch mode {
                    case .scalar:
                        let key = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !key.isEmpty && map[key] == nil {
                            map[key] = (hash, path)
                        }
                    case .jsonArray:
                        if let data = rawVal.data(using: .utf8),
                           let arr = try? decoder.decode([String].self, from: data) {
                            for item in arr {
                                let key = item.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !key.isEmpty && map[key] == nil {
                                    map[key] = (hash, path)
                                }
                            }
                        }
                    case .joinedArray:
                        if let data = rawVal.data(using: .utf8),
                           let arr = try? decoder.decode([String].self, from: data) {
                            let joined = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                                .joined(separator: "; ")
                            if !joined.isEmpty && map[joined] == nil {
                                map[joined] = (hash, path)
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

    /// Single-scope SQLite aggregate (count, total duration, total bytes) for Status Bar without hydrating tracks.
    public func fetchScopeAggregateStats(
        parsedQuery: SearchQuery,
        sourceID: UUID?,
        selectedTrackIDs: Set<UUID>?,
        virtualTags: [VirtualTagDefinition],
        precomputedFallbackIDs: Set<UUID>? = nil,
        broadThreshold: Int = 1_000
    ) throws -> (count: Int, durationSeconds: Double, totalBytes: Int64) {
        let handle = try requireHandle()
        func stepAgg(_ stmt: OpaquePointer) throws -> (Int, Double, Int64) {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                return (
                    Self.columnInt(stmt, 0),
                    sqlite3_column_double(stmt, 1),
                    Self.columnInt64(stmt, 2)
                )
            } else if rc == SQLITE_DONE {
                return (0, 0, 0)
            }
            throw SonoKeepError.databaseError("Scope aggregate query failed (code \(rc)): \(Self.errorMessage(handle))")
        }

        if let selectedTrackIDs, !selectedTrackIDs.isEmpty {
            return try withScopedSelectedIDs(
                selectedTrackIDs,
                direct: { idList in
                    let placeholders = Array(repeating: "?", count: idList.count).joined(separator: ", ")
                    let sql = "SELECT COUNT(*), COALESCE(SUM(t.duration_seconds), 0), COALESCE(SUM(t.file_size), 0) FROM tracks t WHERE t.id IN (\(placeholders));"
                    let stmt = try prepare(sql)
                    defer { sqlite3_finalize(stmt) }
                    for (i, id) in idList.enumerated() {
                        Self.bindText(stmt, Int32(i + 1), id.uuidString)
                    }
                    return try stepAgg(stmt)
                },
                viaTempTable: {
                    let sql = """
                    SELECT COUNT(*), COALESCE(SUM(t.duration_seconds), 0), COALESCE(SUM(t.file_size), 0)
                    FROM temp_selected_track_ids s
                    JOIN tracks t ON t.id = s.id;
                    """
                    let stmt = try prepare(sql)
                    defer { sqlite3_finalize(stmt) }
                    return try stepAgg(stmt)
                }
            )
        }

        let plan = resolveTrackQueryPlan(
            parsedQuery: parsedQuery,
            sort: TrackSortSpec(),
            sourceID: sourceID,
            knownBroadFTSMatch: nil,
            broadThreshold: broadThreshold
        )
        switch plan {
        case .emptyResult:
            return (0, 0, 0)
        case .emptyQuery:
            let whereSQL = sourceID != nil ? " WHERE t.source_id = ?" : ""
            let sql = "SELECT COUNT(*), COALESCE(SUM(t.duration_seconds), 0), COALESCE(SUM(t.file_size), 0) FROM tracks t\(whereSQL);"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            if let sourceID { Self.bindText(stmt, 1, sourceID.uuidString) }
            return try stepAgg(stmt)
        case .pureSQLFilter(let clauses, let binds, _):
            let whereSQL = clauses.isEmpty ? "" : " WHERE \(clauses.joined(separator: " AND "))"
            let sql = "SELECT COUNT(*), COALESCE(SUM(t.duration_seconds), 0), COALESCE(SUM(t.file_size), 0) FROM tracks t\(whereSQL);"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for (i, bind) in binds.enumerated() { bind(stmt, Int32(i + 1)) }
            return try stepAgg(stmt)
        case .selectiveFTS(let rowIDs, let filterClauses, let filterBinds, _):
            guard !rowIDs.isEmpty else { return (0, 0, 0) }
            let placeholders = Array(repeating: "?", count: rowIDs.count).joined(separator: ", ")
            var clauses = ["t.rowid IN (\(placeholders))"]
            clauses.append(contentsOf: filterClauses)
            let sql = "SELECT COUNT(*), COALESCE(SUM(t.duration_seconds), 0), COALESCE(SUM(t.file_size), 0) FROM tracks t WHERE \(clauses.joined(separator: " AND "));"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            var bindIdx: Int32 = 1
            for rid in rowIDs { sqlite3_bind_int64(stmt, bindIdx, rid); bindIdx += 1 }
            for bind in filterBinds { bind(stmt, bindIdx); bindIdx += 1 }
            return try stepAgg(stmt)
        case .broadFTS(let ftsMatch, _, _, let filterClauses, let filterBinds):
            var clauses = ["tracks_fts MATCH ?"]
            clauses.append(contentsOf: filterClauses)
            let sql = """
            SELECT COUNT(*), COALESCE(SUM(t.duration_seconds), 0), COALESCE(SUM(t.file_size), 0)
            FROM tracks_fts
            JOIN tracks t ON t.rowid = tracks_fts.rowid
            WHERE \(clauses.joined(separator: " AND "));
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, ftsMatch)
            for (i, bind) in filterBinds.enumerated() { bind(stmt, Int32(i + 2)) }
            return try stepAgg(stmt)
        case .exactFallback(let fallbackQuery, _):
            let matchedIDs: Set<UUID>
            if let precomputedFallbackIDs {
                matchedIDs = precomputedFallbackIDs
            } else {
                matchedIDs = try searchTrackIDs(query: fallbackQuery, sourceID: sourceID, virtualTags: virtualTags)
            }
            guard !matchedIDs.isEmpty else { return (0, 0, 0) }
            return try fetchScopeAggregateStats(
                parsedQuery: SearchQuery(rawQuery: "", root: nil),
                sourceID: nil,
                selectedTrackIDs: matchedIDs,
                virtualTags: virtualTags
            )
        }
    }

    private static func stepSummaryRows(
        _ stmt: OpaquePointer,
        reserveCapacity capacity: Int,
        handle: OpaquePointer
    ) throws -> [(rowID: Int64, summary: TrackRowSummary)] {
        var results: [(rowID: Int64, summary: TrackRowSummary)] = []
        results.reserveCapacity(min(capacity, 1024))
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                results.append(readTrackRowSummary(from: stmt))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SonoKeepError.databaseError("TrackRowSummary query failed (code \(rc)): \(errorMessage(handle))")
            }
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
/// - Async `count(matching:)` & `fetchPage(offset:limit:sort:query:)` using SQLite covering indexes + FTS5 early-exit windows.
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
        let lastFTSRowID: Int64?
        var accessTick: UInt64

        init(rows: [TrackRowSummary], lastFTSRowID: Int64?, accessTick: UInt64) {
            self.rows = rows
            self.lastFTSRowID = lastFTSRowID
            self.accessTick = accessTick
        }
    }

    private struct CountKey: Hashable {
        let query: String
        let sourceID: UUID?
    }

    private struct QueryMetadata {
        var totalCount: Int?
        var broadFTSMatch: String?
        var accessTick: UInt64
    }

    private struct AlphabetAnchorKey: Hashable {
        let queryKey: QueryKey
        let localeIdentifier: String
        let virtualTagsHash: Int
    }

    private struct ExactFallbackKey: Hashable {
        let query: String
        let sourceID: UUID?
        let virtualTagsHash: Int
    }

    private struct CacheState {
        var pages: [PageKey: CachedPage] = [:]
        var lastHitPageKey: PageKey? = nil
        var lastHitPage: CachedPage? = nil
        var metadata: [CountKey: QueryMetadata] = [:]
        var alphabetAnchors: [AlphabetAnchorKey: [AlphabetIndexAnchor]] = [:]
        var exactFallbackIDs: [ExactFallbackKey: Set<UUID>] = [:]
        var fetchedPageCounter: Int = 0
        var tick: UInt64 = 0
        var generation: UInt64 = 0
    }

    public let database: LibraryDatabase
    public let pageSize: Int
    public let maxCachedPages: Int
    public let broadQuerySortThreshold: Int

    private let lock = OSAllocatedUnfairLock(initialState: CacheState())
    private let maxCachedMetadataEntries = 16

    public init(
        database: LibraryDatabase,
        pageSize: Int = 250,
        maxCachedPages: Int = 16,
        broadQuerySortThreshold: Int = 1_000
    ) {
        self.database = database
        self.pageSize = max(1, pageSize)
        self.maxCachedPages = max(1, maxCachedPages)
        self.broadQuerySortThreshold = max(100, broadQuerySortThreshold)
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
            state.exactFallbackIDs.removeAll(keepingCapacity: false)
            state.generation &+= 1
        }
    }

    public enum ListeningMarkFields: Sendable {
        case ratingAndLoved, playCounts

        fileprivate var sortFields: Set<String> {
            switch self {
            case .ratingAndLoved: return ["rating", "loved", "isLoved", "is_loved"]
            case .playCounts: return ["playCount", "play_count", "lastPlayed", "last_played"]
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
                if saved, changedFields.sortFields.contains(key.queryKey.sort.field) || !isUnaffected(key.queryKey.query) {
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
                state.pages[key] = CachedPage(rows: rows, lastFTSRowID: page.lastFTSRowID, accessTick: page.accessTick)
            }
            state.lastHitPageKey = nil
            state.lastHitPage = nil
            if saved {
                state.metadata = state.metadata.filter { isUnaffected($0.key.query) }
                state.alphabetAnchors = state.alphabetAnchors.filter { isUnaffected($0.key.queryKey.query) }
                state.exactFallbackIDs = state.exactFallbackIDs.filter { isUnaffected($0.key.query) }
            }
            // A page being read right now may still hold the old values.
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

    private func cachedOrComputeExactFallbackIDs(
        trimmedQuery: String,
        parsed: SearchQuery,
        sourceID: UUID?,
        virtualTags: [VirtualTagDefinition],
        vTagsHash: Int
    ) async throws -> Set<UUID>? {
        guard !trimmedQuery.isEmpty else { return nil }
        let fbKey = ExactFallbackKey(query: trimmedQuery, sourceID: sourceID, virtualTagsHash: vTagsHash)
        let (cached, generation) = lock.withLock { state -> (Set<UUID>?, UInt64) in
            (state.exactFallbackIDs[fbKey], state.generation)
        }
        if let cached { return cached }
        // Only precompute & cache when the query actually takes exactFallback.
        let needsFallback = await database.requiresExactFallback(
            parsedQuery: parsed,
            sourceID: sourceID,
            broadThreshold: broadQuerySortThreshold
        )
        guard needsFallback else { return nil }
        let ids = try await database.searchTrackIDs(query: parsed, sourceID: sourceID, virtualTags: virtualTags)
        try Task.checkCancellation()
        lock.withLock { state in
            guard state.generation == generation else { return }
            if state.exactFallbackIDs.count >= 8 {
                state.exactFallbackIDs.removeAll(keepingCapacity: true)
            }
            state.exactFallbackIDs[fbKey] = ids
        }
        return ids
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
        let parsed = SearchQueryParser.parse(trimmed)
        let fallbackIDs = try await cachedOrComputeExactFallbackIDs(
            trimmedQuery: trimmed,
            parsed: parsed,
            sourceID: sourceID,
            virtualTags: virtualTags,
            vTagsHash: vTagsHash
        )
        let anchors = try await database.fetchAlphabetIndexAnchors(
            sort: sort,
            parsedQuery: parsed,
            sourceID: sourceID,
            virtualTags: virtualTags,
            locale: locale,
            precomputedFallbackIDs: fallbackIDs,
            broadThreshold: broadQuerySortThreshold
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

    /// Single-scope SQLite aggregate reusing cached exact-fallback match IDs so Status Bar never triggers a second Track scan (H7, H8).
    public func scopeAggregateStats(
        query: String = "",
        sourceID: UUID? = nil,
        selectedTrackIDs: Set<UUID>? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) async throws -> (count: Int, durationSeconds: Double, totalBytes: Int64) {
        try Task.checkCancellation()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = SearchQueryParser.parse(trimmed)
        let fallbackIDs: Set<UUID>?
        if selectedTrackIDs == nil || selectedTrackIDs?.isEmpty == true {
            let vTagsHash = Self.hashVirtualTags(virtualTags)
            fallbackIDs = try await cachedOrComputeExactFallbackIDs(
                trimmedQuery: trimmed,
                parsed: parsed,
                sourceID: sourceID,
                virtualTags: virtualTags,
                vTagsHash: vTagsHash
            )
        } else {
            fallbackIDs = nil
        }
        return try await database.fetchScopeAggregateStats(
            parsedQuery: parsed,
            sourceID: sourceID,
            selectedTrackIDs: selectedTrackIDs,
            virtualTags: virtualTags,
            precomputedFallbackIDs: fallbackIDs,
            broadThreshold: broadQuerySortThreshold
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

        let parsed = SearchQueryParser.parse(trimmed)
        let total = try await database.countTrackRowSummaries(
            parsedQuery: parsed,
            sourceID: sourceID,
            virtualTags: virtualTags
        )

        lock.withLock { state in
            guard state.generation == generation else { return }
            state.tick &+= 1
            var meta = state.metadata[cKey] ?? QueryMetadata(totalCount: nil, broadFTSMatch: nil, accessTick: state.tick)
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
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cKey = CountKey(query: trimmed, sourceID: sourceID)
        let knownBroadMatch = lock.withLock { $0.metadata[cKey]?.broadFTSMatch }
        return try await database.fetchOrderedTrackIDs(
            matching: ids,
            sort: sort,
            query: trimmed,
            sourceID: sourceID,
            virtualTags: virtualTags,
            knownBroadFTSMatch: knownBroadMatch,
            broadThreshold: broadQuerySortThreshold
        )
    }

    /// Resolves all matching track IDs in exact on-screen order for `(query, sort, sourceID)`,
    /// reusing any cached broad-FTS match metadata so playback queues match the table row-for-row.
    public func orderedTrackIDs(
        query: String = "",
        sourceID: UUID? = nil,
        sort: TrackSortSpec = TrackSortSpec(),
        onlineOnly: Bool = true,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        limit: Int? = nil
    ) async throws -> [UUID] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cKey = CountKey(query: trimmed, sourceID: sourceID)
        let knownBroadMatch = lock.withLock { $0.metadata[cKey]?.broadFTSMatch }
        return try await database.fetchOrderedTrackIDs(
            query: trimmed,
            sourceID: sourceID,
            sort: sort,
            onlineOnly: onlineOnly,
            virtualTags: virtualTags,
            limit: limit,
            knownBroadFTSMatch: knownBroadMatch,
            broadThreshold: broadQuerySortThreshold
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
        let ordered = try await orderedTrackIDs(
            query: query,
            sourceID: sourceID,
            sort: sort,
            // The list shows offline songs too, so they count as rows here.
            onlineOnly: false,
            virtualTags: virtualTags,
            limit: nil
        )
        var indexes = IndexSet()
        var remaining = targetIDs.count
        for (idx, id) in ordered.enumerated() {
            if targetIDs.contains(id) {
                indexes.insert(idx)
                remaining -= 1
                if remaining == 0 {
                    break
                }
            }
        }
        return indexes
    }

    /// Resolves an arbitrary `IndexSet` of 0-based on-screen row indices into track IDs in ascending
    /// screen order. Reads synchronously from the LRU cache when all requested rows are already cached;
    /// otherwise executes one lightweight `SELECT t.id ... LIMIT ? OFFSET ?` per contiguous range
    /// without thrashing the bounded page cache.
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
        let cKey = CountKey(query: trimmed, sourceID: sourceID)

        // Fast path: if every requested row is already resident in the bounded page cache, return synchronously.
        let cachedAttempt = lock.withLock { state -> (ids: [UUID]?, generation: UInt64, knownBroadMatch: String?) in
            var ids: [UUID] = []
            ids.reserveCapacity(rowIndexes.count)
            for row in rowIndexes where row >= 0 {
                let pKey = PageKey(queryKey: qKey, pageIndex: row / pageSize)
                let localIdx = row % pageSize
                guard let entry = state.pages[pKey], localIdx < entry.rows.count else {
                    return (nil, state.generation, state.metadata[cKey]?.broadFTSMatch)
                }
                ids.append(entry.rows[localIdx].id)
            }
            return (ids, state.generation, state.metadata[cKey]?.broadFTSMatch)
        }
        if let cachedIDs = cachedAttempt.ids {
            return cachedIDs
        }

        let ranges = rowIndexes.rangeView.compactMap { range -> Range<Int>? in
            let lo = max(0, range.lowerBound)
            let hi = max(0, range.upperBound)
            return lo < hi ? (lo..<hi) : nil
        }
        guard !ranges.isEmpty else { return [] }

        let fetched = try await database.fetchTrackIDs(
            atRowRanges: ranges,
            sort: sort,
            query: trimmed,
            sourceID: sourceID,
            virtualTags: virtualTags,
            knownBroadFTSMatch: cachedAttempt.knownBroadMatch,
            broadThreshold: broadQuerySortThreshold
        )

        if !trimmed.isEmpty, let broadMatch = fetched.broadFTSMatch {
            lock.withLock { state in
                guard state.generation == cachedAttempt.generation else { return }
                state.tick &+= 1
                var meta = state.metadata[cKey] ?? QueryMetadata(totalCount: nil, broadFTSMatch: nil, accessTick: state.tick)
                if meta.broadFTSMatch == nil {
                    meta.broadFTSMatch = broadMatch
                }
                meta.accessTick = state.tick
                state.metadata[cKey] = meta
                trimMetadataIfNeeded(&state)
            }
        }

        return fetched.ids
    }

    // MARK: - Internal LRU Page Loader

    private func loadOrFetchPage(
        pageIndex: Int,
        queryKey: QueryKey,
        virtualTags: [VirtualTagDefinition]
    ) async throws -> [TrackRowSummary] {
        let pKey = PageKey(queryKey: queryKey, pageIndex: pageIndex)
        let cKey = CountKey(query: queryKey.query, sourceID: queryKey.sourceID)

        let lookup = lock.withLock { state -> (rows: [TrackRowSummary]?, generation: UInt64, knownBroadMatch: String?, prevLastRowID: Int64?) in
            if let hit = state.pages[pKey] {
                if state.lastHitPageKey != pKey {
                    state.tick &+= 1
                    hit.accessTick = state.tick
                    state.lastHitPageKey = pKey
                    state.lastHitPage = hit
                }
                return (hit.rows, state.generation, nil, nil)
            }
            let knownBroadMatch = state.metadata[cKey]?.broadFTSMatch
            var prevCursor: Int64? = nil
            if knownBroadMatch != nil && pageIndex > 0 {
                let prevKey = PageKey(queryKey: queryKey, pageIndex: pageIndex - 1)
                prevCursor = state.pages[prevKey]?.lastFTSRowID
            }
            return (nil, state.generation, knownBroadMatch, prevCursor)
        }

        if let hitRows = lookup.rows {
            return hitRows
        }

        let parsed = SearchQueryParser.parse(queryKey.query)
        let fetched = try await database.fetchTrackRowSummaryPage(
            offset: pageIndex * pageSize,
            limit: pageSize,
            sort: queryKey.sort,
            parsedQuery: parsed,
            sourceID: queryKey.sourceID,
            virtualTags: virtualTags,
            knownBroadFTSMatch: lookup.knownBroadMatch,
            afterFTSRowID: lookup.prevLastRowID,
            broadThreshold: broadQuerySortThreshold
        )

        lock.withLock { state in
            guard state.generation == lookup.generation else { return }
            state.fetchedPageCounter += 1
            state.tick &+= 1
            state.pages[pKey] = CachedPage(
                rows: fetched.rows,
                lastFTSRowID: fetched.broadFTSMatch != nil ? fetched.lastRowID : nil,
                accessTick: state.tick
            )
            evictLRUPagesIfNeeded(&state)

            if !queryKey.query.isEmpty {
                var meta = state.metadata[cKey] ?? QueryMetadata(totalCount: nil, broadFTSMatch: nil, accessTick: state.tick)
                if meta.broadFTSMatch == nil, let broadMatch = fetched.broadFTSMatch {
                    meta.broadFTSMatch = broadMatch
                }
                if let exact = fetched.exactProbeCount, meta.totalCount == nil {
                    meta.totalCount = exact
                }
                meta.accessTick = state.tick
                state.metadata[cKey] = meta
                trimMetadataIfNeeded(&state)
            }
        }

        return fetched.rows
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

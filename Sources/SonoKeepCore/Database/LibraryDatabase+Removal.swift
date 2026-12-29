import Foundation
import SQLite3

/// What `restoreRemovedTracks` needs to bring removed songs back. The rows themselves wait in the database connection.
public struct RemovedTracksRecord: Sendable {
    fileprivate let number: Int
    /// The manual playlists that held any of the songs, as they were before.
    fileprivate let playlists: [UUID: [UUID]]
    public let trackIDs: [UUID]
}

/// Removing songs from the library in a way that can be undone.
///
/// The removed rows move as they are, column by column, into a scratch database attached to this connection. It is a file
/// in the temporary folder, not memory, because a removal can be a whole library, and it is deleted when the library is
/// closed, which is also when an undo ends. Plays, bookmarks, loops and measurements stay in their tables under the
/// song's ID, so they fit again as soon as the row is back.
extension LibraryDatabase {

    /// Removes songs and takes them out of the manual playlists. Files are not touched.
    /// - Returns: a record for `restoreRemovedTracks`, or `nil` if none of the songs is in the library.
    public func removeTracksKeepingRecord(ids: [UUID], originDeviceID: String = "local") throws -> RemovedTracksRecord? {
        guard !ids.isEmpty else { return nil }
        try attachRemovalStore()
        removalCount += 1
        let n = removalCount
        return try withTransaction {
            try execute("CREATE TABLE removed.ids_\(n) (id TEXT PRIMARY KEY);")
            try forEachRow("INSERT OR IGNORE INTO removed.ids_\(n) (id) VALUES (?);", ids.map(\.uuidString))

            let trackColumns = try columnNames(of: "tracks").map { "t.\($0)" }.joined(separator: ", ")
            let searchColumns = try columnNames(of: "tracks_fts").map { "f.\($0)" }.joined(separator: ", ")
            let lyricsColumns = try columnNames(of: "tracks_lyrics_fts").map { "f.\($0)" }.joined(separator: ", ")
            // CROSS JOIN makes SQLite start from the removed songs, however large the library is.
            try execute("""
            CREATE TABLE removed.tracks_\(n) AS
                SELECT t.rowid AS old_rowid, \(trackColumns)
                FROM removed.ids_\(n) i CROSS JOIN main.tracks t ON t.id = i.id;
            CREATE UNIQUE INDEX removed.tracks_\(n)_id ON tracks_\(n)(id);
            CREATE INDEX removed.tracks_\(n)_path ON tracks_\(n)(file_path);
            CREATE TABLE removed.search_\(n) AS
                SELECT f.rowid AS old_rowid, \(searchColumns)
                FROM removed.tracks_\(n) r CROSS JOIN main.tracks_fts f ON f.rowid = r.old_rowid;
            CREATE TABLE removed.lyrics_\(n) AS
                SELECT f.rowid AS old_rowid, \(lyricsColumns)
                FROM removed.tracks_\(n) r CROSS JOIN main.tracks_lyrics_fts f ON f.rowid = r.old_rowid;
            CREATE TABLE removed.values_\(n) AS
                SELECT v.track_id, v.field, v.value
                FROM removed.tracks_\(n) r CROSS JOIN main.track_multi_values v ON v.track_id = r.id
                ORDER BY v.rowid;
            CREATE TABLE removed.fields_\(n) AS
                SELECT v.track_id, v.key, v.value
                FROM removed.tracks_\(n) r CROSS JOIN main.track_custom_fields v ON v.track_id = r.id
                ORDER BY v.rowid;
            """)
            let removedIDs = try uuids("SELECT id FROM removed.tracks_\(n);")
            guard !removedIDs.isEmpty else {
                try forgetRemoval(n)
                return nil
            }

            // Other rows for the same files that were there already. A row that turns up later was added by a scan.
            try execute("""
            CREATE TABLE removed.others_\(n) (id TEXT PRIMARY KEY);
            INSERT OR IGNORE INTO removed.others_\(n) (id)
                SELECT DISTINCT t.id
                FROM removed.tracks_\(n) r CROSS JOIN main.tracks t ON t.file_path = r.file_path
                WHERE t.id NOT IN (SELECT id FROM removed.ids_\(n));
            """)
            let removedPathRows = try removedTrackIdentities(table: "tracks_\(n)")
            let removedPathKeys = Set(removedPathRows.map { CanonicalPath.key($0.filePath) })
            let removedIDStrings = Set(removedIDs.map(\.uuidString))
            let canonicalOtherIDs = try canonicalMainTrackCandidates(
                forFoldersOf: removedPathRows.map(\.filePath), pathKeys: removedPathKeys
            ).map(\.idString).filter { !removedIDStrings.contains($0) }
            if !canonicalOtherIDs.isEmpty {
                try forEachRow("INSERT OR IGNORE INTO removed.others_\(n) (id) VALUES (?);", canonicalOtherIDs)
            }

            let removedSet = Set(ids)
            var playlistsBefore: [UUID: [UUID]] = [:]
            for playlistID in try uuids("""
            SELECT DISTINCT p.playlist_id
            FROM removed.ids_\(n) i CROSS JOIN main.manual_playlist_tracks p ON p.track_id = i.id;
            """) {
                guard var playlist = try fetchManualPlaylist(id: playlistID) else { continue }
                playlistsBefore[playlistID] = playlist.trackIDs
                playlist.trackIDs.removeAll { removedSet.contains($0) }
                playlist.dateModified = Date()
                try upsertManualPlaylist(playlist, originDeviceID: originDeviceID)
            }

            try deleteTracks(ids: ids, originDeviceID: originDeviceID, joinsTransaction: true)
            return RemovedTracksRecord(number: n, playlists: playlistsBefore, trackIDs: removedIDs)
        }
    }

    /// Brings the songs of a removal back exactly as they were, with their place in the library and in the playlists.
    /// If the same files were scanned in again meanwhile, the original songs replace those new entries.
    /// - Returns: such new entries, which are gone now, and the song that stands for each (new ID → restored ID).
    @discardableResult
    public func restoreRemovedTracks(_ record: RemovedTracksRecord, originDeviceID: String = "local") throws -> [UUID: UUID] {
        let n = record.number
        let handle = try requireHandle()
        return try withTransaction {
            let columns = try columnNames(of: "tracks")
            let names = columns.joined(separator: ", ")
            // The folder a song came from may have been removed since.
            let values = columns.map { column in
                column == "\"source_id\""
                    ? "(SELECT s.id FROM main.sources s WHERE s.id = r.source_id)"
                    : "r.\(column)"
            }.joined(separator: ", ")
            let searchColumns = try columnNames(of: "tracks_fts")
            let lyricsColumns = try columnNames(of: "tracks_lyrics_fts")

            // The old place, or one at the end if a newer song has taken it.
            try execute("""
            CREATE TABLE removed.back_\(n) AS
                SELECT r.id AS id, r.old_rowid AS old_rowid,
                       CASE WHEN EXISTS (SELECT 1 FROM main.tracks t WHERE t.rowid = r.old_rowid)
                            THEN NULL ELSE r.old_rowid END AS new_rowid
                FROM removed.tracks_\(n) r
                WHERE NOT EXISTS (SELECT 1 FROM main.tracks t WHERE t.id = r.id)
                ORDER BY r.old_rowid;
            UPDATE removed.back_\(n) SET new_rowid = rowid + MAX(
                (SELECT COALESCE(MAX(t.rowid), 0) FROM main.tracks t),
                (SELECT COALESCE(MAX(r.old_rowid), 0) FROM removed.tracks_\(n) r)
            ) WHERE new_rowid IS NULL;
            CREATE UNIQUE INDEX removed.back_\(n)_id ON back_\(n)(id);
            CREATE UNIQUE INDEX removed.back_\(n)_old ON back_\(n)(old_rowid);
            INSERT INTO main.tracks (rowid, \(names))
                SELECT b.new_rowid, \(values)
                FROM removed.back_\(n) b CROSS JOIN removed.tracks_\(n) r ON r.id = b.id
                ORDER BY b.new_rowid;
            INSERT INTO main.tracks_fts (rowid, \(searchColumns.joined(separator: ", ")))
                SELECT b.new_rowid, \(searchColumns.map { "f.\($0)" }.joined(separator: ", "))
                FROM removed.search_\(n) f CROSS JOIN removed.back_\(n) b ON b.old_rowid = f.old_rowid;
            INSERT INTO main.tracks_lyrics_fts (rowid, \(lyricsColumns.joined(separator: ", ")))
                SELECT b.new_rowid, \(lyricsColumns.map { "f.\($0)" }.joined(separator: ", "))
                FROM removed.lyrics_\(n) f CROSS JOIN removed.back_\(n) b ON b.old_rowid = f.old_rowid;
            INSERT INTO main.track_multi_values (track_id, field, value)
                SELECT v.track_id, v.field, v.value
                FROM removed.values_\(n) v CROSS JOIN removed.back_\(n) b ON b.id = v.track_id
                ORDER BY v.rowid;
            INSERT INTO main.track_custom_fields (track_id, key, value)
                SELECT v.track_id, v.key, v.value
                FROM removed.fields_\(n) v CROSS JOIN removed.back_\(n) b ON b.id = v.track_id
                ORDER BY v.rowid;
            """)

            let statsStmt = try prepare("""
            SELECT t.rowid, t.duration_seconds, t.cue_start_seconds, t.cue_end_seconds, t.file_size,
                   t.is_hires, t.is_lossless, t.format, t.sample_rate, t.bit_depth, t.is_offline, t.is_corrupt,
                   t.album, t.is_compilation, t.album_artist_display, t.artists_json, t.genres_json
            FROM removed.back_\(n) b CROSS JOIN main.tracks t ON t.id = b.id;
            """)
            defer { sqlite3_finalize(statsStmt) }
            var statsDelta = LibraryStatsDelta()
            while sqlite3_step(statsStmt) == SQLITE_ROW { statsDelta.recordSQLRow(statsStmt, startCol: 1, sign: +1) }
            try Self.applyLibraryStatsDelta(statsDelta, handle: handle)

            let logStmt = try prepare("""
            INSERT INTO main.change_log (entity_type, entity_id, op, payload_json, origin_device_id, updated_at)
            SELECT ?, b.id, ?, '{}', ?, ? FROM removed.back_\(n) b;
            """)
            defer { sqlite3_finalize(logStmt) }
            Self.bindText(logStmt, 1, ChangeLogEntityType.track.rawValue)
            Self.bindText(logStmt, 2, ChangeLogOperation.upsert.rawValue)
            Self.bindText(logStmt, 3, originDeviceID)
            sqlite3_bind_double(logStmt, 4, Date().timeIntervalSince1970)
            guard sqlite3_step(logStmt) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }

            let rescanned = try rescannedTwins(of: n)
            if !rescanned.isEmpty {
                try adoptRescannedPaths(rescanned)
                try replaceTracks(rescanned, originDeviceID: originDeviceID)
            }

            let restoredIDs = Set(record.trackIDs)
            for (playlistID, before) in record.playlists {
                guard var playlist = try fetchManualPlaylist(id: playlistID) else { continue }
                playlist.trackIDs = Self.puttingBack(restoredIDs, from: before, into: playlist.trackIDs)
                playlist.dateModified = Date()
                try upsertManualPlaylist(playlist, originDeviceID: originDeviceID)
            }
            try forgetRemoval(n)
            return rescanned
        }
    }

    /// Lets go of a removal that nobody will undo.
    public func discardRemovedTracks(_ record: RemovedTracksRecord) throws {
        try withTransaction { try forgetRemoval(record.number) }
    }

    /// Puts entries back where they were in `before`, and keeps what has been added, removed or moved since.
    static func puttingBack(_ restored: Set<UUID>, from before: [UUID], into current: [UUID]) -> [UUID] {
        if current == before.filter({ !restored.contains($0) }) { return before }
        var result = current
        // Each entry goes behind the one it followed.
        var position = 0
        for entry in before {
            if restored.contains(entry) {
                result.insert(entry, at: position)
                position += 1
            } else if let next = result[position...].firstIndex(of: entry) ?? result.firstIndex(of: entry) {
                position = next + 1
            }
        }
        return result
    }

    // MARK: - Moved folders

    /// Where the removed songs of a folder were, with the number of their removal.
    func removedPaths(sourceID: UUID) throws -> [(table: Int, id: String, path: String, sheet: String?)] {
        var songs: [(table: Int, id: String, path: String, sheet: String?)] = []
        for n in stride(from: 1, through: removalCount, by: 1) {
            // Undone and forgotten removals have no table any more.
            guard try !columnNames(of: "tracks_\(n)", in: "removed").isEmpty else { continue }
            try execute("CREATE INDEX IF NOT EXISTS removed.search_\(n)_row ON search_\(n)(old_rowid);")
            let stmt = try prepare("SELECT id, file_path, cue_sheet_path FROM removed.tracks_\(n) WHERE source_id = ?;")
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, sourceID.uuidString)
            while sqlite3_step(stmt) == SQLITE_ROW {
                songs.append((n, Self.columnString(stmt, 0), Self.columnString(stmt, 1), Self.columnOptionalString(stmt, 2)))
            }
        }
        return songs
    }

    func setRemovedPath(table n: Int, id: String, path: String, relativePath: String?, sheet: String?) throws {
        let handle = try requireHandle()
        let track = try prepare("""
        UPDATE removed.tracks_\(n) SET file_path = ?, relative_path = COALESCE(?, relative_path), cue_sheet_path = ? WHERE id = ?;
        """)
        defer { sqlite3_finalize(track) }
        Self.bindText(track, 1, path)
        Self.bindOptionalText(track, 2, relativePath)
        Self.bindOptionalText(track, 3, sheet)
        Self.bindText(track, 4, id)
        let search = try prepare("""
        UPDATE removed.search_\(n) SET file_path = ? WHERE old_rowid = (SELECT old_rowid FROM removed.tracks_\(n) WHERE id = ?);
        """)
        defer { sqlite3_finalize(search) }
        Self.bindText(search, 1, path)
        Self.bindText(search, 2, id)
        guard sqlite3_step(track) == SQLITE_DONE, sqlite3_step(search) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    // MARK: - Scratch database

    private static let removalStorePrefix = "sonokeep-removed-"

    /// Attached outside a transaction, as SQLite demands.
    private func attachRemovalStore() throws {
        guard removalCount == 0 else { return }
        var path = ":memory:"
        if !isInMemory {
            Self.deleteAbandonedRemovalStores()
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(Self.removalStorePrefix)\(getpid())-\(UUID().uuidString).sqlite")
            keepRemovalStore(at: file)
            path = file.path
        }
        let handle = try requireHandle()
        let stmt = try prepare("ATTACH DATABASE ? AS removed;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, path)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }
        // Worth nothing after a crash, so it needs neither a journal on disk nor waiting for the disk.
        try execute("PRAGMA removed.journal_mode = MEMORY; PRAGMA removed.synchronous = OFF;")
    }

    /// Files that a crash left behind. The name says which process made them.
    private static func deleteAbandonedRemovalStores() {
        let folder = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(removalStorePrefix) {
            guard let owner = pid_t(name.dropFirst(removalStorePrefix.count).prefix { $0.isNumber }),
                  kill(owner, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func forgetRemoval(_ n: Int) throws {
        for table in ["ids", "tracks", "search", "lyrics", "values", "fields", "others", "back"] {
            try execute("DROP TABLE IF EXISTS removed.\(table)_\(n);")
        }
    }

    private struct RemovalTrackRow {
        let idString: String
        let filePath: String
        let cueSheetPath: String?
        let cueTrackNumber: Int?
    }

    private struct RemovalCanonicalIdentity: Hashable {
        let pathKey: String
        let cueSheetKey: String?
        let cueTrackNumber: Int?
    }

    private func removedTrackIdentities(table: String) throws -> [RemovalTrackRow] {
        let stmt = try prepare("SELECT id, file_path, cue_sheet_path, cue_track_number FROM removed.\(table);")
        defer { sqlite3_finalize(stmt) }
        var rows: [RemovalTrackRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(RemovalTrackRow(
                idString: Self.columnString(stmt, 0),
                filePath: Self.columnString(stmt, 1),
                cueSheetPath: Self.columnOptionalString(stmt, 2),
                cueTrackNumber: Self.columnOptionalInt(stmt, 3)
            ))
        }
        return rows
    }

    /// Songs in the library whose path has one of `pathKeys`, which are the keys of songs in the folders of `filePaths`.
    private func canonicalMainTrackCandidates(forFoldersOf filePaths: [String], pathKeys: Set<String>) throws -> [RemovalTrackRow] {
        guard !filePaths.isEmpty else { return [] }
        let folders = Set(filePaths.map { ($0 as NSString).deletingLastPathComponent })
        var results: [RemovalTrackRow] = []
        var seenIDs = Set<String>()
        func appendRow(_ stmt: OpaquePointer) {
            let filePath = Self.columnString(stmt, 1)
            guard pathKeys.contains(CanonicalPath.key(filePath)) else { return }
            let idStr = Self.columnString(stmt, 0)
            guard seenIDs.insert(idStr).inserted else { return }
            results.append(RemovalTrackRow(
                idString: idStr,
                filePath: filePath,
                cueSheetPath: Self.columnOptionalString(stmt, 2),
                cueTrackNumber: Self.columnOptionalInt(stmt, 3)
            ))
        }

        if folders.count > 128 {
            // The index on the path has all paths side by side, a tenth of the size of the songs.
            let paths = try prepare("SELECT rowid, file_path FROM main.tracks;")
            defer { sqlite3_finalize(paths) }
            var rows: [Int64] = []
            while sqlite3_step(paths) == SQLITE_ROW {
                if pathKeys.contains(CanonicalPath.key(Self.columnString(paths, 1))) { rows.append(sqlite3_column_int64(paths, 0)) }
            }
            let stmt = try prepare("SELECT id, file_path, cue_sheet_path, cue_track_number FROM main.tracks WHERE rowid = ?;")
            defer { sqlite3_finalize(stmt) }
            for row in rows.sorted() {
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, row)
                if sqlite3_step(stmt) == SQLITE_ROW { appendRow(stmt) }
            }
            return results
        }

        let rangeStmt = try prepare("SELECT id, file_path, cue_sheet_path, cue_track_number FROM main.tracks WHERE file_path >= ? AND file_path < ?;")
        defer { sqlite3_finalize(rangeStmt) }
        let mixedStmt = try prepare("SELECT id, file_path, cue_sheet_path, cue_track_number FROM main.tracks WHERE file_path >= ? AND file_path <= ?;")
        defer { sqlite3_finalize(mixedStmt) }

        for folder in folders {
            if Self.mayHaveMixedUnicodeNormalization(folder) {
                for prefix in Self.canonicalMixedUnicodeRangePrefixes(folder, expandPrivate: true) {
                    sqlite3_reset(mixedStmt)
                    sqlite3_clear_bindings(mixedStmt)
                    Self.bindText(mixedStmt, 1, prefix)
                    Self.bindText(mixedStmt, 2, prefix + "\u{10FFFF}")
                    while sqlite3_step(mixedStmt) == SQLITE_ROW { appendRow(mixedStmt) }
                }
            } else {
                let forms = Self.canonicalPrefixForms(folder).map { $0.hasSuffix("/") ? $0 : $0 + "/" }
                for form in forms {
                    sqlite3_reset(rangeStmt)
                    sqlite3_clear_bindings(rangeStmt)
                    Self.bindText(rangeStmt, 1, form)
                    Self.bindText(rangeStmt, 2, String(form.dropLast()) + "0")
                    while sqlite3_step(rangeStmt) == SQLITE_ROW { appendRow(rangeStmt) }
                }
            }
        }
        return results
    }

    /// Entries that a scan has made for the same files since the removal (new ID → restored ID).
    private func rescannedTwins(of n: Int) throws -> [UUID: UUID] {
        let stmt = try prepare("""
        SELECT t.id, r.id
        FROM removed.back_\(n) b
        CROSS JOIN removed.tracks_\(n) r ON r.id = b.id
        CROSS JOIN main.tracks t ON t.file_path = r.file_path
        WHERE t.cue_sheet_path IS r.cue_sheet_path AND t.cue_track_number IS r.cue_track_number
          AND t.id NOT IN (SELECT id FROM removed.ids_\(n))
          AND t.id NOT IN (SELECT id FROM removed.others_\(n));
        """)
        defer { sqlite3_finalize(stmt) }
        var twins: [UUID: UUID] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let new = UUID(uuidString: Self.columnString(stmt, 0)), let old = UUID(uuidString: Self.columnString(stmt, 1)) {
                twins[new] = old
            }
        }

        // Also catch files rescanned with another letter case, NFC/NFD spelling, or `/private` prefix.
        let backStmt = try prepare("""
        SELECT r.id, r.file_path, r.cue_sheet_path, r.cue_track_number
        FROM removed.back_\(n) b
        CROSS JOIN removed.tracks_\(n) r ON r.id = b.id;
        """)
        defer { sqlite3_finalize(backStmt) }
        var restoredByIdentity: [RemovalCanonicalIdentity: UUID] = [:]
        var restoredPaths: [String] = []
        while sqlite3_step(backStmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: Self.columnString(backStmt, 0)) else { continue }
            let path = Self.columnString(backStmt, 1)
            let sheet = Self.columnOptionalString(backStmt, 2)
            let cueNum = Self.columnOptionalInt(backStmt, 3)
            restoredPaths.append(path)
            let key = RemovalCanonicalIdentity(
                pathKey: CanonicalPath.key(path),
                cueSheetKey: sheet.map(CanonicalPath.key),
                cueTrackNumber: cueNum
            )
            if restoredByIdentity[key] == nil {
                restoredByIdentity[key] = id
            }
        }
        guard !restoredByIdentity.isEmpty else { return twins }

        var excludedIDs = Set<String>()
        for sql in ["SELECT id FROM removed.ids_\(n);", "SELECT id FROM removed.others_\(n);"] {
            let exStmt = try prepare(sql)
            defer { sqlite3_finalize(exStmt) }
            while sqlite3_step(exStmt) == SQLITE_ROW {
                excludedIDs.insert(Self.columnString(exStmt, 0))
            }
        }

        for candidate in try canonicalMainTrackCandidates(
            forFoldersOf: restoredPaths, pathKeys: Set(restoredByIdentity.keys.map(\.pathKey))
        ) {
            guard !excludedIDs.contains(candidate.idString),
                  let candidateID = UUID(uuidString: candidate.idString),
                  twins[candidateID] == nil else { continue }
            let identity = RemovalCanonicalIdentity(
                pathKey: CanonicalPath.key(candidate.filePath),
                cueSheetKey: candidate.cueSheetPath.map(CanonicalPath.key),
                cueTrackNumber: candidate.cueTrackNumber
            )
            if let restoredID = restoredByIdentity[identity], restoredID != candidateID {
                twins[candidateID] = restoredID
            }
        }
        return twins
    }

    /// Updates a restored track's stored path bytes when a rescanned twin found the same file under newer letter case or Unicode spelling.
    private func adoptRescannedPaths(_ replacements: [UUID: UUID]) throws {
        let handle = try requireHandle()
        let readStmt = try prepare("SELECT rowid, file_path, relative_path, cue_sheet_path FROM main.tracks WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(readStmt) }
        let updTrackStmt = try prepare("UPDATE main.tracks SET file_path = ?, relative_path = COALESCE(?, relative_path), cue_sheet_path = ? WHERE id = ?;")
        defer { sqlite3_finalize(updTrackStmt) }
        let updFtsStmt = try prepare("UPDATE main.tracks_fts SET file_path = ? WHERE rowid = ?;")
        defer { sqlite3_finalize(updFtsStmt) }

        func fetchPathRow(_ id: UUID) -> (rowID: Int64, path: String, rel: String?, sheet: String?)? {
            sqlite3_reset(readStmt)
            sqlite3_clear_bindings(readStmt)
            Self.bindText(readStmt, 1, id.uuidString)
            guard sqlite3_step(readStmt) == SQLITE_ROW else { return nil }
            return (
                Self.columnInt64(readStmt, 0),
                Self.columnString(readStmt, 1),
                Self.columnOptionalString(readStmt, 2),
                Self.columnOptionalString(readStmt, 3)
            )
        }

        var moves: [MovedMarks] = []
        for (newID, restoredID) in replacements {
            guard let twin = fetchPathRow(newID), let restored = fetchPathRow(restoredID) else { continue }
            let pathDiffers = !twin.path.utf8.elementsEqual(restored.path.utf8)
            let sheetDiffers: Bool
            switch (twin.sheet, restored.sheet) {
            case (nil, nil): sheetDiffers = false
            case (let a?, let b?): sheetDiffers = !a.utf8.elementsEqual(b.utf8)
            default: sheetDiffers = true
            }
            guard pathDiffers || sheetDiffers else { continue }

            sqlite3_reset(updTrackStmt)
            sqlite3_clear_bindings(updTrackStmt)
            Self.bindText(updTrackStmt, 1, twin.path)
            Self.bindOptionalText(updTrackStmt, 2, twin.rel)
            Self.bindOptionalText(updTrackStmt, 3, twin.sheet)
            Self.bindText(updTrackStmt, 4, restoredID.uuidString)
            guard sqlite3_step(updTrackStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            sqlite3_reset(updFtsStmt)
            sqlite3_clear_bindings(updFtsStmt)
            Self.bindText(updFtsStmt, 1, twin.path)
            sqlite3_bind_int64(updFtsStmt, 2, restored.rowID)
            guard sqlite3_step(updFtsStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            moves.append(MovedMarks(
                trackID: restoredID.uuidString,
                oldPath: restored.path,
                oldSheet: restored.sheet,
                newPath: twin.path,
                newSheet: twin.sheet
            ))
        }
        try moveMarks(moves)
    }

    private func columnNames(of table: String, in schema: String = "main") throws -> [String] {
        let stmt = try prepare("SELECT name FROM pragma_table_info('\(table)', '\(schema)');")
        defer { sqlite3_finalize(stmt) }
        var names: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW { names.append("\"\(Self.columnString(stmt, 0))\"") }
        return names
    }

    private func uuids(_ sql: String) throws -> [UUID] {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var ids: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = UUID(uuidString: Self.columnString(stmt, 0)) { ids.append(id) }
        }
        return ids
    }

    private func forEachRow(_ sql: String, _ values: [String]) throws {
        let handle = try requireHandle()
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        for value in values {
            sqlite3_reset(stmt)
            Self.bindText(stmt, 1, value)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }
        }
    }
}

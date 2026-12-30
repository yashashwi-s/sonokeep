import Foundation
import SQLite3

/// The library file can't be read to the end.
public struct LibraryFileDamagedError: LocalizedError {
    public init() {}
    public var errorDescription: String? { String(localized: "The library file is damaged.") }
}

extension LibraryDatabase {

    // MARK: - Live WAL Online Backup & Integrity Verification

    /// Performs a safe online SQLite backup using `sqlite3_backup_init` / `step` / `finish`
    /// to a temporary sibling file, then atomically moves it into `destinationURL`.
    public func createBackup(to destinationURL: URL) throws {
        let sourceHandle = try requireHandle()
        // The open library would go on in the file that was replaced, and everything from then on would be lost.
        if let own = databaseURL, CanonicalPath.key(own.resolvingSymlinksInPath().path) == CanonicalPath.key(destinationURL.resolvingSymlinksInPath().path) {
            throw SonoKeepError.databaseError(String(localized: "Backup Unavailable"))
        }

        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).tmp-\(UUID().uuidString)")
        defer {
            for ending in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: tempURL.path + ending) }
        }

        var destHandle: OpaquePointer?
        let openRC = sqlite3_open_v2(
            tempURL.path,
            &destHandle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
            nil
        )
        guard openRC == SQLITE_OK, let dest = destHandle else {
            let msg = destHandle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open backup destination"
            if let destHandle { sqlite3_close_v2(destHandle) }
            throw SonoKeepError.databaseError("Backup open failed: \(msg)")
        }

        var backupError: Error?
        do {
            try Self.registerMacLocalizedCollation(on: dest)
            guard let backup = sqlite3_backup_init(dest, "main", sourceHandle, "main") else {
                throw SonoKeepError.databaseError("sqlite3_backup_init failed: \(Self.errorMessage(dest))")
            }

            var stepRC: Int32 = SQLITE_OK
            repeat {
                stepRC = sqlite3_backup_step(backup, 256)
                if stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED {
                    sqlite3_sleep(10)
                }
            } while stepRC == SQLITE_OK || stepRC == SQLITE_BUSY || stepRC == SQLITE_LOCKED

            let finishRC = sqlite3_backup_finish(backup)
            if stepRC != SQLITE_DONE {
                throw SonoKeepError.databaseError("sqlite3_backup_step failed (code \(stepRC)): \(Self.errorMessage(dest))")
            }
            if finishRC != SQLITE_OK {
                throw SonoKeepError.databaseError("sqlite3_backup_finish failed (code \(finishRC)): \(Self.errorMessage(dest))")
            }
        } catch {
            backupError = error
        }

        sqlite3_close_v2(dest)
        if let backupError {
            throw backupError
        }
        // A copy of a damaged library must not take the place of an earlier good backup.
        guard Self.isIntactLibrary(at: tempURL) else { throw LibraryFileDamagedError() }
        if let own = databaseURL { try Self.putAlbumNotes(of: own, into: tempURL) }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            // Keeps the old backup until the new one is in place.
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        }
    }

    /// Copies the library file at `source` through a connection of its own, so the app can keep using it meanwhile.
    /// Nothing is put at `destination` when the copy turns out to be damaged.
    public nonisolated static func copyLibraryFile(at source: URL, to destination: URL) throws {
        let folder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        deleteAbandonedCopies(in: folder)
        let temporary = folder.appendingPathComponent("\(unfinishedCopyPrefix)\(UUID().uuidString).sqlite")
        defer {
            for ending in ["", "-wal", "-shm", "-journal"] {
                try? FileManager.default.removeItem(atPath: temporary.path + ending)
            }
        }
        do {
            let from = try openFile(source, flags: SQLITE_OPEN_READWRITE)
            defer { sqlite3_close_v2(from) }
            let to = try openFile(temporary, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
            defer { sqlite3_close_v2(to) }
            guard let backup = sqlite3_backup_init(to, "main", from, "main") else {
                throw SonoKeepError.databaseError(errorMessage(to))
            }
            // One step holds one state of the library. Several would start over after every change the app makes.
            let result = sqlite3_backup_step(backup, -1)
            sqlite3_backup_finish(backup)
            if result == SQLITE_CORRUPT || result == SQLITE_NOTADB { throw LibraryFileDamagedError() }
            guard result == SQLITE_DONE else { throw SonoKeepError.databaseError(errorMessage(to)) }
        }
        guard isIntactLibrary(at: temporary) else { throw LibraryFileDamagedError() }
        try putAlbumNotes(of: source, into: temporary)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    /// The album notes live in a file beside the library, so a backup, which is one file, takes them along in a table of its own.
    /// Versions that don't know the table leave it alone.
    /// Only for a copy that is known to be intact: writing into a damaged one fails with a message that says something else.
    private nonisolated static func putAlbumNotes(of library: URL, into file: URL) throws {
        let copy = try openFile(file, flags: SQLITE_OPEN_READWRITE)
        defer { sqlite3_close_v2(copy) }
        // A library that was once opened from a backup by an older version may still hold the notes of that day.
        try executeRaw(copy, sql: "DROP TABLE IF EXISTS \(albumNotesTable);")
        let notesFile = library.deletingLastPathComponent().appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
        if let notes = try? Data(contentsOf: notesFile), !notes.isEmpty {
            try executeRaw(copy, sql: "CREATE TABLE \(albumNotesTable) (notes BLOB);")
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(copy, "INSERT INTO \(albumNotesTable) VALUES (?);", -1, &statement, nil) == SQLITE_OK, let statement else {
                throw SonoKeepError.databaseError(errorMessage(copy))
            }
            defer { sqlite3_finalize(statement) }
            bindBlob(statement, 1, notes)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw SonoKeepError.databaseError(errorMessage(copy)) }
        }
        // All this stands in a log beside the file until now, and only the file becomes the backup. Closing writes the log into
        // it too, but says nothing when the disk is full by then: half of it is no library any more.
        guard sqlite3_wal_checkpoint_v2(copy, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK else {
            throw SonoKeepError.databaseError(errorMessage(copy))
        }
    }

    /// The album notes a backup brought along, taken out of its opened copy. Nil for a backup without any.
    public nonisolated static func takeAlbumNotes(outOf library: URL) -> Data? {
        guard let handle = try? openFile(library, flags: SQLITE_OPEN_READWRITE) else { return nil }
        defer { sqlite3_close_v2(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT notes FROM \(albumNotesTable) LIMIT 1;", -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        var notes: Data?
        if sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) {
            notes = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        }
        sqlite3_finalize(statement)
        try? executeRaw(handle, sql: "DROP TABLE \(albumNotesTable);")
        return notes
    }

    private nonisolated static let albumNotesTable = "backup_album_notes"

    private nonisolated static let unfinishedCopyPrefix = ".unfinished-backup-"

    /// Copies as large as the library that nobody sees, left behind when the app ended in the middle of a backup.
    private nonisolated static func deleteAbandonedCopies(in folder: URL) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(unfinishedCopyPrefix) {
            let file = folder.appendingPathComponent(name)
            guard let date = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date,
                  abs(date.timeIntervalSinceNow) > 3_600 else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Whether the file is a SonoKeep library that can be read to the end.
    public nonisolated static func isIntactLibrary(at url: URL) -> Bool {
        guard let handle = try? openFile(url, flags: SQLITE_OPEN_READWRITE) else { return false }
        defer { sqlite3_close_v2(handle) }
        func firstValues(_ sql: String) -> [String]? {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
            defer { sqlite3_finalize(statement) }
            var values: [String] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: values.append(columnString(statement, 0))
                case SQLITE_DONE: return values
                default: return nil
                }
            }
        }
        return firstValues("SELECT COUNT(*) FROM tracks;") != nil && firstValues("PRAGMA quick_check(1);") == ["ok"]
    }

    /// Makes the copy of a backup ready for use. Throws when it is damaged. Damage in an index or in the search costs no song
    /// and `quick_check` does not see it, but later changes would fail. So these are made anew from the songs.
    public nonisolated static func prepareRestoredLibrary(at url: URL) throws {
        guard isIntactLibrary(at: url) else { throw LibraryFileDamagedError() }
        let handle = try openFile(url, flags: SQLITE_OPEN_READWRITE)
        defer { sqlite3_close_v2(handle) }
        guard !indexesMatchTheirRows(handle) else { return }
        do {
            try executeRaw(handle, sql: "BEGIN IMMEDIATE; REINDEX;")
            for table in searchTables where tableExists(handle, name: table) {
                try executeRaw(handle, sql: "INSERT INTO \(table)(\(table)) VALUES('rebuild');")
            }
            try executeRaw(handle, sql: "COMMIT;")
        } catch { throw LibraryFileDamagedError() }
        // The full check would still find fault with names the system cannot sort (see `nameIndexes`), and nobody could go back.
        guard isIntactLibrary(at: url) else { throw LibraryFileDamagedError() }
    }

    private nonisolated static let searchTables = ["tracks_fts", "tracks_lyrics_fts"]

    private nonisolated static func indexesMatchTheirRows(_ handle: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA integrity_check(1);", -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, columnString(statement, 0) == "ok" else { return false }
        return searchTables.allSatisfy { table in
            !tableExists(handle, name: table)
                || (try? executeRaw(handle, sql: "INSERT INTO \(table)(\(table)) VALUES('integrity-check');")) != nil
        }
    }

    private nonisolated static func openFile(_ url: URL, flags: Int32) throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, flags | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            let message = handle.map { errorMessage($0) } ?? url.lastPathComponent
            if let handle { sqlite3_close_v2(handle) }
            throw SonoKeepError.databaseError(message)
        }
        sqlite3_busy_timeout(handle, 10_000)
        try registerMacLocalizedCollation(on: handle)
        return handle
    }

    /// Runs a WAL checkpoint (for file-backed DBs) and verifies database consistency via
    /// `PRAGMA quick_check` (or `PRAGMA integrity_check` when `full == true`).
    public func checkIntegrity(full: Bool = false) throws -> Bool {
        let handle = try requireHandle()
        if !isInMemory {
            sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_PASSIVE, nil, nil)
        }

        let sql = full ? "PRAGMA integrity_check;" : "PRAGMA quick_check;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var rows: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(Self.columnString(stmt, 0))
        }
        return rows.count == 1 && rows[0].lowercased() == "ok"
    }

    /// Forces a fast WAL checkpoint into the main database file.
    /// Run `optimizeSearchIndex()` separately when full FTS5 segment compaction and `ANALYZE` are desired.
    public func checkpointWAL() throws {
        guard !isInMemory else { return }
        let handle = try requireHandle()
        let rc = sqlite3_wal_checkpoint_v2(handle, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        guard rc == SQLITE_OK else {
            throw SonoKeepError.databaseError("WAL checkpoint failed: \(Self.errorMessage(handle))")
        }
    }

    /// Rebuilds the database file to reclaim unused space and resynchronizes FTS5 rowids.
    public func vacuum() throws {
        try execute("VACUUM;")
        try rebuildFTSIndex()
    }

    // MARK: - Portable Library Export (JSON & RFC 4180 CSV)

    /// Exports tracks to a pretty-printed ISO-8601 JSON file.
    public func exportTracksToJSON(url: URL, tracks: [Track]? = nil) throws {
        let rows = try tracks ?? fetchAllTracks(sort: TrackSortSpec(field: "albumArtist", ascending: true))
        // List rows leave out lyrics to save memory. Read them back so the export is complete.
        let missingLyrics = rows.filter { $0.hasLyricsFlag == true && $0.lyricsPlain == nil && $0.lyricsSyncedLRC == nil }
        let full = Dictionary(
            try fetchTracks(ids: missingLyrics.map(\.id), includeBlobs: true).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let list = rows.map { row in
            guard let stored = full[row.id] else { return row }
            var complete = row
            complete.lyricsPlain = stored.lyricsPlain
            complete.lyricsSyncedLRC = stored.lyricsSyncedLRC
            return complete
        }
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(list)
        try data.write(to: url, options: .atomic)
    }

    /// Exports tracks to an RFC 4180 compliant CSV file with optional UTF-8 BOM and complete metadata including multi-value and custom fields.
    public func exportTracksToCSV(
        url: URL,
        tracks: [Track]? = nil,
        includeUTF8BOM: Bool = true
    ) throws {
        let list = try tracks ?? fetchAllTracks(sort: TrackSortSpec(field: "albumArtist", ascending: true))
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let iso = ISO8601DateFormatter()
        let headers = [
            "ID", "FilePath", "SourceID", "IsOffline", "IsCorrupt",
            "Title", "Artists", "Album", "AlbumArtists", "Genres",
            "TrackNumber", "TrackTotal", "DiscNumber", "DiscTotal",
            "Year", "OriginalYear", "ReleaseDate",
            "Composers", "Work", "Movement", "MovementNumber", "MovementTotal",
            "Conductors", "Performers", "Orchestra",
            "Moods", "Styles", "RecordLabel", "CatalogNumber", "Barcode", "ISRC",
            "Grouping", "Comment", "BPM", "MusicalKey", "IsCompilation", "IsGapless",
            "Format", "Codec", "SampleRate", "BitDepth", "Channels", "BitrateKbps",
            "DurationSeconds", "FileSize", "IsLossless", "IsHiRes",
            "ReplayGainTrackDb", "ReplayGainTrackPeak", "ReplayGainAlbumDb", "ReplayGainAlbumPeak",
            "DynamicRangeDR", "PeakToLoudnessRatio",
            "Rating", "PlayCount", "SkipCount", "IsLoved", "LastPlayed", "DateAdded", "DateModified",
            "HasArtwork", "ArtworkWidth", "ArtworkHeight", "HasLyrics",
            "MusicBrainzRecordingID", "MusicBrainzReleaseID", "DiscogsReleaseID",
            "CustomFieldsJSON"
        ]

        var csv = includeUTF8BOM ? "\u{FEFF}" : ""
        csv.reserveCapacity(max(4096, list.count * 280))
        csv.append(headers.map(Self.csvEscape).joined(separator: ","))
        csv.append("\r\n")

        for track in list {
            let row: [String] = [
                track.id.uuidString,
                track.filePath,
                track.sourceID?.uuidString ?? "",
                track.isOffline ? "true" : "false",
                track.isCorrupt ? "true" : "false",
                track.title,
                track.artists.joined(separator: "; "),
                track.album,
                track.albumArtists.joined(separator: "; "),
                track.genres.joined(separator: "; "),
                track.trackNumber.map(String.init) ?? "",
                track.trackTotal.map(String.init) ?? "",
                track.discNumber.map(String.init) ?? "",
                track.discTotal.map(String.init) ?? "",
                track.year.map(String.init) ?? "",
                track.originalYear.map(String.init) ?? "",
                track.releaseDate ?? "",
                track.composers.joined(separator: "; "),
                track.work ?? "",
                track.movement ?? "",
                track.movementNumber.map(String.init) ?? "",
                track.movementTotal.map(String.init) ?? "",
                track.conductors.joined(separator: "; "),
                track.performers.joined(separator: "; "),
                track.orchestra ?? "",
                track.moods.joined(separator: "; "),
                track.styles.joined(separator: "; "),
                track.recordLabel ?? "",
                track.catalogNumber ?? "",
                track.barcode ?? "",
                track.isrc ?? "",
                track.grouping ?? "",
                track.comment ?? "",
                track.bpm.map(String.init) ?? "",
                track.musicalKey ?? "",
                track.isCompilation ? "true" : "false",
                track.isGapless ? "true" : "false",
                track.format.displayName,
                track.codecName,
                String(track.sampleRate),
                String(track.bitDepth),
                String(track.channels),
                String(track.bitrateKbps),
                String(format: "%.3f", track.effectiveDurationSeconds),
                String(track.fileSize),
                (track.isLossless || track.format.isLossless) ? "true" : "false",
                (track.computedIsHiRes || ((track.isLossless || track.format.isLossless) && (track.sampleRate > 48000 || track.bitDepth > 16))) ? "true" : "false",
                track.replayGainTrackDb.map { String(format: "%.2f", $0) } ?? "",
                track.replayGainTrackPeak.map { String(format: "%.6f", $0) } ?? "",
                track.replayGainAlbumDb.map { String(format: "%.2f", $0) } ?? "",
                track.replayGainAlbumPeak.map { String(format: "%.6f", $0) } ?? "",
                track.dynamicRangeDR.map(String.init) ?? "",
                track.peakToLoudnessRatio.map { String(format: "%.2f", $0) } ?? "",
                String(track.rating),
                String(track.playCount),
                String(track.skipCount),
                track.isLoved ? "true" : "false",
                track.lastPlayed.map { iso.string(from: $0) } ?? "",
                iso.string(from: track.dateAdded),
                iso.string(from: track.dateModified),
                (track.hasFrontCover || track.artworkHash != nil) ? "true" : "false",
                String(track.artworkWidth),
                String(track.artworkHeight),
                track.hasLyrics ? "true" : "false",
                track.musicBrainzRecordingID ?? "",
                track.musicBrainzReleaseID ?? "",
                track.discogsReleaseID ?? "",
                Self.encodeCustomFields(track.customFields)
            ]
            csv.append(row.map(Self.csvEscape).joined(separator: ","))
            csv.append("\r\n")
        }

        guard let data = csv.data(using: .utf8) else {
            throw SonoKeepError.databaseError("Failed to encode CSV as UTF-8")
        }
        try data.write(to: url, options: .atomic)
    }

    internal nonisolated static func csvEscape(_ field: String) -> String {
        RFC4180CSV.escape(field)
    }
}

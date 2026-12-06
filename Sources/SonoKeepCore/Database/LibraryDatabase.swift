import Foundation
import os
import SQLite3

let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Represents a cached artwork image stored in `artwork_cache`.
public struct CachedArtwork: Codable, Sendable, Hashable {
    public var hash: String
    public var mimeType: String
    public var width: Int
    public var height: Int
    public var data: Data

    public init(hash: String, mimeType: String, width: Int, height: Int, data: Data) {
        self.hash = hash
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.data = data
    }
}

/// Custom C-compatible SQLite collation delegating to Foundation's `localizedStandardCompare`
/// for native Unicode/ICU sorting of Japanese, Chinese, Korean, Cyrillic, accented Latin, and natural numbers.
private func macLocalizedCollationCallback(
    _: UnsafeMutableRawPointer?,
    len1: Int32,
    ptr1: UnsafeRawPointer?,
    len2: Int32,
    ptr2: UnsafeRawPointer?
) -> Int32 {
    if len1 == len2 {
        if len1 == 0 { return 0 }
        if let ptr1, let ptr2, memcmp(ptr1, ptr2, Int(len1)) == 0 {
            return 0
        }
    }

    let s1: String
    if let ptr1, len1 > 0 {
        let buf = UnsafeBufferPointer(start: ptr1.assumingMemoryBound(to: UInt8.self), count: Int(len1))
        s1 = String(decoding: buf, as: UTF8.self)
    } else {
        s1 = ""
    }

    let s2: String
    if let ptr2, len2 > 0 {
        let buf = UnsafeBufferPointer(start: ptr2.assumingMemoryBound(to: UInt8.self), count: Int(len2))
        s2 = String(decoding: buf, as: UTF8.self)
    } else {
        s2 = ""
    }

    switch s1.localizedStandardCompare(s2) {
    case .orderedAscending: return -1
    case .orderedSame: return 0
    case .orderedDescending: return 1
    }
}

/// Pure C SQLite3 portable library database actor designed for 200,000+ tracks with WAL mode,
/// FTS5 instant search, multi-value indexing, ICU/Foundation `MAC_LOCALIZED` collation,
/// online WAL backups, integrity checks, and CSV/JSON export.
public actor LibraryDatabase {
    private struct SendableSQLiteHandle: @unchecked Sendable {
        let pointer: OpaquePointer
    }

    private struct SQLiteHandleBox: @unchecked Sendable {
        var handle: SendableSQLiteHandle?
    }

    private nonisolated let handleLock = OSAllocatedUnfairLock(initialState: SQLiteHandleBox(handle: nil))
    public nonisolated let databaseURL: URL?
    internal nonisolated let isInMemory: Bool

    public static let currentSchemaVersion: Int = 4

    /// Opens or creates a portable SQLite database at `url`.
    public init(url: URL) throws {
        self.databaseURL = url
        self.isInMemory = false

        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open database at \(url.path)"
            if let handle { sqlite3_close_v2(handle) }
            throw SonoKeepError.databaseError(msg)
        }
        let wrappedOpened = SendableSQLiteHandle(pointer: opened)
        handleLock.withLock { $0.handle = wrappedOpened }
        do {
            try Self.configureConnection(opened, isInMemory: false)
            try Self.createSchemaAndSeed(opened)
        } catch {
            handleLock.withLock { $0.handle = nil }
            sqlite3_close_v2(opened)
            throw error
        }
    }

    /// Opens an in-memory SQLite database (`:memory:`), ideal for fast isolated unit tests.
    public init(inMemory: Bool = true) throws {
        guard inMemory else {
            throw SonoKeepError.databaseError("Use init(url:) for file-backed databases")
        }
        self.databaseURL = nil
        self.isInMemory = true

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(":memory:", &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open in-memory database"
            if let handle { sqlite3_close_v2(handle) }
            throw SonoKeepError.databaseError(msg)
        }
        let wrappedOpened = SendableSQLiteHandle(pointer: opened)
        handleLock.withLock { $0.handle = wrappedOpened }
        do {
            try Self.configureConnection(opened, isInMemory: true)
            try Self.createSchemaAndSeed(opened)
        } catch {
            handleLock.withLock { $0.handle = nil }
            sqlite3_close_v2(opened)
            throw error
        }
    }

    public static func inMemory() throws -> LibraryDatabase {
        try LibraryDatabase(inMemory: true)
    }

    deinit {
        let handle = handleLock.withLock { box -> SendableSQLiteHandle? in
            let existing = box.handle
            box.handle = nil
            return existing
        }
        if let handle {
            sqlite3_close_v2(handle.pointer)
        }
    }

    /// Synchronously checkpoints WAL (for file-backed DBs) and closes the SQLite connection without awaiting actor isolation.
    /// Safe to invoke during `applicationWillTerminate` without deadlocking.
    public nonisolated func closeSynchronously() {
        let handle = handleLock.withLock { box -> SendableSQLiteHandle? in
            let existing = box.handle
            box.handle = nil
            return existing
        }
        guard let handle else { return }
        if !isInMemory {
            sqlite3_wal_checkpoint_v2(handle.pointer, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        }
        sqlite3_close_v2(handle.pointer)
    }

    /// Cleanly checkpoints WAL (for file-backed DBs) and closes the SQLite connection.
    public func close() {
        closeSynchronously()
    }

    /// Optimizes the FTS5 search index (merging all segments into a single B-tree)
    /// and refreshes SQLite query planner statistics.
    public func optimizeSearchIndex() throws {
        try execute("""
        INSERT INTO tracks_fts(tracks_fts) VALUES('optimize');
        ANALYZE;
        """)
    }

    // MARK: - Connection Configuration & Schema Creation

    private static func configureConnection(_ handle: OpaquePointer, isInMemory: Bool) throws {
        let rc = sqlite3_create_collation_v2(
            handle,
            "MAC_LOCALIZED",
            SQLITE_UTF8,
            nil,
            macLocalizedCollationCallback,
            nil
        )
        guard rc == SQLITE_OK else {
            throw SonoKeepError.databaseError("Failed to register MAC_LOCALIZED collation: \(errorMessage(handle))")
        }

        var pragmas: [String] = []
        if !isInMemory {
            pragmas.append("PRAGMA journal_mode = WAL;")
            pragmas.append("PRAGMA journal_size_limit = 67108864;")
            pragmas.append("PRAGMA wal_autocheckpoint = 2000;")
        }
        pragmas.append(contentsOf: [
            "PRAGMA synchronous = NORMAL;",
            "PRAGMA foreign_keys = ON;",
            "PRAGMA temp_store = MEMORY;",
            "PRAGMA mmap_size = 268435456;",
            "PRAGMA cache_size = -32768;",
            "PRAGMA busy_timeout = 5000;"
        ])

        for pragma in pragmas {
            try executeRaw(handle, sql: pragma)
        }
    }

    private static func isAlreadyAtCurrentSchemaVersion(_ handle: OpaquePointer) -> Bool {
        var verStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT MAX(version) FROM schema_version;", -1, &verStmt, nil) == SQLITE_OK,
              let vs = verStmt else {
            return false
        }
        defer { sqlite3_finalize(vs) }
        guard sqlite3_step(vs) == SQLITE_ROW, columnInt(vs, 0) >= currentSchemaVersion else {
            return false
        }

        var statsStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT initialized FROM library_stats_totals WHERE singleton = 1;", -1, &statsStmt, nil) == SQLITE_OK,
              let ss = statsStmt else {
            return false
        }
        defer { sqlite3_finalize(ss) }
        return sqlite3_step(ss) == SQLITE_ROW && columnInt(ss, 0) == 1
    }

    private static func createSchemaAndSeed(_ handle: OpaquePointer) throws {
        // Fast-path cold open for databases already migrated to currentSchemaVersion:
        // avoids redundant write-lock transactions, DDL parsing, and re-seeding on startup.
        if isAlreadyAtCurrentSchemaVersion(handle) {
            return
        }

        try executeRaw(handle, sql: """
        BEGIN IMMEDIATE;

        CREATE TABLE IF NOT EXISTS schema_version (
            version INTEGER PRIMARY KEY,
            applied_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS sources (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            root_path TEXT NOT NULL UNIQUE,
            volume_uuid TEXT,
            volume_name TEXT,
            is_external INTEGER NOT NULL DEFAULT 0,
            is_network INTEGER NOT NULL DEFAULT 0,
            is_online INTEGER NOT NULL DEFAULT 1,
            management_mode TEXT NOT NULL,
            managed_pattern TEXT NOT NULL,
            filter_json TEXT NOT NULL,
            watch_enabled INTEGER NOT NULL DEFAULT 1,
            is_inbox INTEGER NOT NULL DEFAULT 0,
            last_scan_date REAL,
            bookmark_data BLOB
        );

        CREATE TABLE IF NOT EXISTS tracks (
            id TEXT PRIMARY KEY,
            source_id TEXT REFERENCES sources(id) ON DELETE SET NULL,
            file_path TEXT NOT NULL,
            volume_uuid TEXT,
            relative_path TEXT,
            is_offline INTEGER NOT NULL DEFAULT 0,
            file_size INTEGER NOT NULL DEFAULT 0,
            file_hash TEXT,
            audio_fingerprint TEXT,
            date_added REAL NOT NULL,
            date_modified REAL NOT NULL,
            is_corrupt INTEGER NOT NULL DEFAULT 0,
            corruption_reason TEXT,
            format TEXT NOT NULL,
            tag_types_json TEXT NOT NULL,
            codec_name TEXT NOT NULL,
            sample_rate INTEGER NOT NULL DEFAULT 44100,
            bit_depth INTEGER NOT NULL DEFAULT 16,
            channels INTEGER NOT NULL DEFAULT 2,
            bitrate_kbps INTEGER NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            is_lossless INTEGER NOT NULL DEFAULT 0,
            is_hires INTEGER NOT NULL DEFAULT 0,
            cue_sheet_path TEXT,
            cue_track_number INTEGER,
            cue_start_seconds REAL,
            cue_end_seconds REAL,
            replaygain_track_db REAL,
            replaygain_track_peak REAL,
            replaygain_album_db REAL,
            replaygain_album_peak REAL,
            dynamic_range_dr INTEGER,
            peak_to_loudness_ratio REAL,
            waveform_blob BLOB,
            artwork_hash TEXT,
            artwork_width INTEGER NOT NULL DEFAULT 0,
            artwork_height INTEGER NOT NULL DEFAULT 0,
            has_front_cover INTEGER NOT NULL DEFAULT 0,
            has_back_cover INTEGER NOT NULL DEFAULT 0,
            has_booklet INTEGER NOT NULL DEFAULT 0,
            lyrics_plain TEXT,
            lyrics_synced_lrc TEXT,
            title TEXT NOT NULL COLLATE MAC_LOCALIZED,
            artists_json TEXT NOT NULL,
            album TEXT NOT NULL COLLATE MAC_LOCALIZED,
            album_artists_json TEXT NOT NULL,
            genres_json TEXT NOT NULL,
            track_number INTEGER,
            track_total INTEGER,
            disc_number INTEGER,
            disc_total INTEGER,
            year INTEGER,
            original_year INTEGER,
            release_date TEXT,
            comment TEXT,
            grouping TEXT,
            copyright TEXT,
            isrc TEXT,
            barcode TEXT,
            catalog_number TEXT,
            record_label TEXT COLLATE MAC_LOCALIZED,
            bpm INTEGER,
            musical_key TEXT,
            is_compilation INTEGER NOT NULL DEFAULT 0,
            is_gapless INTEGER NOT NULL DEFAULT 0,
            sort_title TEXT COLLATE MAC_LOCALIZED,
            sort_artist TEXT COLLATE MAC_LOCALIZED,
            sort_album TEXT COLLATE MAC_LOCALIZED,
            sort_album_artist TEXT COLLATE MAC_LOCALIZED,
            sort_composer TEXT COLLATE MAC_LOCALIZED,
            composers_json TEXT NOT NULL,
            work TEXT COLLATE MAC_LOCALIZED,
            movement TEXT COLLATE MAC_LOCALIZED,
            movement_number INTEGER,
            movement_total INTEGER,
            conductors_json TEXT NOT NULL,
            performers_json TEXT NOT NULL,
            orchestra TEXT,
            moods_json TEXT NOT NULL,
            styles_json TEXT NOT NULL,
            custom_fields_json TEXT NOT NULL,
            mb_track_id TEXT,
            mb_recording_id TEXT,
            mb_release_id TEXT,
            mb_artist_id TEXT,
            discogs_release_id TEXT,
            rating INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0,
            skip_count INTEGER NOT NULL DEFAULT 0,
            last_played REAL,
            is_loved INTEGER NOT NULL DEFAULT 0,
            artist_display TEXT NOT NULL COLLATE MAC_LOCALIZED,
            album_artist_display TEXT NOT NULL COLLATE MAC_LOCALIZED,
            genre_display TEXT NOT NULL COLLATE MAC_LOCALIZED,
            composer_display TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_title TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_album TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_artist TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_album_artist TEXT NOT NULL COLLATE MAC_LOCALIZED,
            effective_sort_composer TEXT NOT NULL COLLATE MAC_LOCALIZED,
            spectral_verdict TEXT,
            effective_cutoff_hz REAL,
            resume_position_seconds REAL,
            album_type TEXT
        );

        CREATE INDEX IF NOT EXISTS idx_tracks_file_path ON tracks(file_path);
        CREATE INDEX IF NOT EXISTS idx_tracks_source_id ON tracks(source_id);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_album ON tracks(effective_sort_album COLLATE MAC_LOCALIZED, disc_number, track_number);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_album_artist ON tracks(effective_sort_album_artist COLLATE MAC_LOCALIZED, effective_sort_album COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_title ON tracks(effective_sort_title COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_artist ON tracks(effective_sort_artist COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_sort_composer ON tracks(effective_sort_composer COLLATE MAC_LOCALIZED, work COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_year ON tracks(year);
        CREATE INDEX IF NOT EXISTS idx_tracks_rating ON tracks(rating);
        CREATE INDEX IF NOT EXISTS idx_tracks_play_count ON tracks(play_count);
        CREATE INDEX IF NOT EXISTS idx_tracks_date_added ON tracks(date_added);
        CREATE INDEX IF NOT EXISTS idx_tracks_last_played ON tracks(last_played);
        CREATE INDEX IF NOT EXISTS idx_tracks_format ON tracks(format);
        CREATE INDEX IF NOT EXISTS idx_tracks_hires_lossless ON tracks(is_hires, is_lossless);
        CREATE INDEX IF NOT EXISTS idx_tracks_offline ON tracks(is_offline);
        CREATE INDEX IF NOT EXISTS idx_tracks_file_hash ON tracks(file_hash);
        CREATE INDEX IF NOT EXISTS idx_tracks_work ON tracks(work COLLATE MAC_LOCALIZED);

        CREATE TABLE IF NOT EXISTS track_multi_values (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            field TEXT NOT NULL,
            value TEXT NOT NULL COLLATE MAC_LOCALIZED
        );
        CREATE INDEX IF NOT EXISTS idx_tmv_track_id ON track_multi_values(track_id);
        CREATE INDEX IF NOT EXISTS idx_tmv_field_value ON track_multi_values(field, value COLLATE MAC_LOCALIZED);

        CREATE TABLE IF NOT EXISTS track_custom_fields (
            track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
            key TEXT NOT NULL,
            value TEXT NOT NULL COLLATE MAC_LOCALIZED
        );
        CREATE INDEX IF NOT EXISTS idx_tcf_track_id ON track_custom_fields(track_id);
        CREATE INDEX IF NOT EXISTS idx_tcf_key_value ON track_custom_fields(key, value COLLATE MAC_LOCALIZED);

        CREATE VIRTUAL TABLE IF NOT EXISTS tracks_fts USING fts5(
            track_id UNINDEXED,
            title,
            artists,
            album,
            album_artists,
            genres,
            composers,
            work,
            movement,
            conductors,
            performers,
            comment,
            record_label,
            moods,
            styles,
            file_path,
            custom_values,
            orchestra,
            grouping,
            tokenize='unicode61 remove_diacritics 2',
            prefix='2 3'
        );

        CREATE TABLE IF NOT EXISTS playlist_folders (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            parent_folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            sort_order INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS manual_playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            date_created REAL NOT NULL,
            date_modified REAL NOT NULL,
            description TEXT NOT NULL DEFAULT ''
        );

        CREATE TABLE IF NOT EXISTS manual_playlist_tracks (
            playlist_id TEXT NOT NULL REFERENCES manual_playlists(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            track_id TEXT NOT NULL,
            PRIMARY KEY (playlist_id, position)
        );
        CREATE INDEX IF NOT EXISTS idx_mpt_track_id ON manual_playlist_tracks(track_id);

        CREATE TABLE IF NOT EXISTS smart_playlists (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            folder_id TEXT REFERENCES playlist_folders(id) ON DELETE SET NULL,
            definition_json TEXT NOT NULL,
            date_created REAL NOT NULL,
            date_modified REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS virtual_tags (
            id TEXT PRIMARY KEY,
            key TEXT NOT NULL UNIQUE,
            display_name TEXT NOT NULL,
            expression TEXT NOT NULL,
            is_built_in INTEGER NOT NULL DEFAULT 0,
            description TEXT NOT NULL DEFAULT ''
        );

        CREATE TABLE IF NOT EXISTS tag_transactions (
            id TEXT PRIMARY KEY,
            operation_name TEXT NOT NULL,
            created_at REAL NOT NULL,
            file_moves_json TEXT NOT NULL,
            is_restored INTEGER NOT NULL DEFAULT 0,
            write_policy_at_commit TEXT NOT NULL DEFAULT 'canWriteTags',
            modified_files_on_disk INTEGER NOT NULL DEFAULT 1
        );
        CREATE INDEX IF NOT EXISTS idx_tag_tx_created ON tag_transactions(created_at DESC);

        CREATE TABLE IF NOT EXISTS tag_snapshots (
            id TEXT PRIMARY KEY,
            transaction_id TEXT NOT NULL REFERENCES tag_transactions(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL,
            file_path TEXT NOT NULL,
            created_at REAL NOT NULL,
            operation_name TEXT NOT NULL,
            previous_track_json TEXT NOT NULL,
            raw_tag_backup_path TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_tag_snap_tx ON tag_snapshots(transaction_id);
        CREATE INDEX IF NOT EXISTS idx_tag_snap_track ON tag_snapshots(track_id);

        CREATE TABLE IF NOT EXISTS scrobble_queue (
            id TEXT PRIMARY KEY,
            service TEXT NOT NULL,
            track_id TEXT,
            artist TEXT NOT NULL,
            title TEXT NOT NULL,
            album TEXT,
            album_artist TEXT,
            duration_seconds REAL NOT NULL,
            played_at REAL NOT NULL,
            musicbrainz_recording_id TEXT,
            retry_count INTEGER NOT NULL DEFAULT 0,
            last_error TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_scrobble_played_at ON scrobble_queue(played_at);

        CREATE TABLE IF NOT EXISTS play_history (
            id TEXT PRIMARY KEY,
            track_id TEXT NOT NULL,
            track_title TEXT NOT NULL,
            artist_display TEXT NOT NULL,
            album TEXT NOT NULL,
            played_at REAL NOT NULL,
            duration_played_seconds REAL NOT NULL,
            completed INTEGER NOT NULL DEFAULT 1
        );
        CREATE INDEX IF NOT EXISTS idx_play_history_played_at ON play_history(played_at DESC);
        CREATE INDEX IF NOT EXISTS idx_play_history_track ON play_history(track_id);

        CREATE TABLE IF NOT EXISTS play_stat_changes (
            id TEXT PRIMARY KEY,
            track_id TEXT NOT NULL,
            file_hash TEXT,
            rating INTEGER NOT NULL,
            play_count_delta INTEGER NOT NULL DEFAULT 0,
            skip_count_delta INTEGER NOT NULL DEFAULT 0,
            last_played REAL,
            recorded_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_psc_recorded_at ON play_stat_changes(recorded_at);

        CREATE TABLE IF NOT EXISTS artwork_cache (
            hash TEXT PRIMARY KEY,
            mime_type TEXT NOT NULL,
            width INTEGER NOT NULL DEFAULT 0,
            height INTEGER NOT NULL DEFAULT 0,
            data BLOB NOT NULL,
            cached_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS saved_layouts (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            layout_json TEXT NOT NULL,
            is_built_in INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS app_preferences (
            key TEXT PRIMARY KEY,
            value_json TEXT NOT NULL,
            updated_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS tag_action_groups (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL COLLATE MAC_LOCALIZED,
            payload_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS library_stats_totals (
            singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
            total_tracks INTEGER NOT NULL DEFAULT 0,
            total_albums INTEGER NOT NULL DEFAULT 0,
            total_artists INTEGER NOT NULL DEFAULT 0,
            total_genres INTEGER NOT NULL DEFAULT 0,
            total_duration_seconds REAL NOT NULL DEFAULT 0,
            total_bytes INTEGER NOT NULL DEFAULT 0,
            hires_track_count INTEGER NOT NULL DEFAULT 0,
            lossless_track_count INTEGER NOT NULL DEFAULT 0,
            offline_track_count INTEGER NOT NULL DEFAULT 0,
            corrupt_track_count INTEGER NOT NULL DEFAULT 0,
            initialized INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS library_stats_distinct (
            kind TEXT NOT NULL,
            key TEXT NOT NULL,
            ref_count INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (kind, key)
        ) WITHOUT ROWID;

        CREATE TABLE IF NOT EXISTS play_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            track_id TEXT NOT NULL,
            played_at REAL NOT NULL,
            duration_seconds REAL NOT NULL,
            completed INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_play_events_played_at ON play_events(played_at);
        CREATE INDEX IF NOT EXISTS idx_play_events_track_id ON play_events(track_id);

        CREATE TABLE IF NOT EXISTS sonic_features (
            track_id TEXT PRIMARY KEY,
            vector BLOB NOT NULL,
            bpm REAL,
            energy REAL,
            brightness REAL,
            analyzed_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS inbox_items (
            id TEXT PRIMARY KEY,
            file_path TEXT NOT NULL UNIQUE,
            folder_path TEXT NOT NULL,
            detected_at REAL NOT NULL,
            status TEXT NOT NULL,
            suggested_json TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_inbox_items_status_detected ON inbox_items(status, detected_at DESC);

        COMMIT;
        """)

        // Apply idempotent migrations for existing databases before creating indexes on new columns
        try runColumnMigrations(handle)
        try runFTSMigrations(handle)

        try executeRaw(handle, sql: """
        BEGIN IMMEDIATE;
        CREATE INDEX IF NOT EXISTS idx_tracks_dynamic_range ON tracks(dynamic_range_dr);
        CREATE INDEX IF NOT EXISTS idx_tracks_source_offline ON tracks(source_id, is_offline);
        CREATE INDEX IF NOT EXISTS idx_tracks_source_path ON tracks(source_id, file_path);
        CREATE INDEX IF NOT EXISTS idx_tracks_genre_display ON tracks(genre_display);
        CREATE INDEX IF NOT EXISTS idx_tracks_genre_localized ON tracks(genre_display COLLATE MAC_LOCALIZED);
        CREATE INDEX IF NOT EXISTS idx_tracks_duration ON tracks(duration_seconds);
        CREATE INDEX IF NOT EXISTS idx_tracks_album_type ON tracks(album_type);
        CREATE INDEX IF NOT EXISTS idx_tracks_spectral_verdict ON tracks(spectral_verdict);
        CREATE INDEX IF NOT EXISTS idx_tracks_resume_position ON tracks(resume_position_seconds) WHERE resume_position_seconds IS NOT NULL;
        CREATE INDEX IF NOT EXISTS idx_tracks_v4_effective_hires ON tracks(is_hires = is_hires)
            WHERE (is_hires = 1 OR format IN ('dsf','dff') OR ((is_lossless = 1 OR format IN ('flac','alac','wav','aiff','wavpack','ape','dsf','dff')) AND (sample_rate > 48000 OR bit_depth > 16)));
        CREATE INDEX IF NOT EXISTS idx_tracks_loved ON tracks(is_loved);
        CREATE INDEX IF NOT EXISTS idx_tracks_artwork_hash ON tracks(artwork_hash);
        CREATE INDEX IF NOT EXISTS idx_scrobble_service_played ON scrobble_queue(service, played_at);
        INSERT OR IGNORE INTO schema_version(version, applied_at) VALUES (\(currentSchemaVersion), strftime('%s','now'));
        COMMIT;
        """)

        // Ensure transactional library stats cache is initialized (rebuilding once if migrating a populated v1 DB)
        try ensureLibraryStatsInitialized(handle)

        // Seed built-in virtual tags, layouts, and tag action groups without overwriting user customizations
        try seedBuiltIns(handle)
    }

    private static func existingColumnNames(_ handle: OpaquePointer, table: String) throws -> Set<String> {
        var stmt: OpaquePointer?
        let sql = "PRAGMA table_info(\(table));"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(prepared) }
        var cols = Set<String>()
        while sqlite3_step(prepared) == SQLITE_ROW {
            cols.insert(columnString(prepared, 1).lowercased())
        }
        return cols
    }

    private static func runColumnMigrations(_ handle: OpaquePointer) throws {
        let trackCols = try existingColumnNames(handle, table: "tracks")
        if !trackCols.contains("dynamic_range_dr") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN dynamic_range_dr INTEGER;")
        }
        if !trackCols.contains("peak_to_loudness_ratio") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN peak_to_loudness_ratio REAL;")
        }
        if !trackCols.contains("spectral_verdict") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN spectral_verdict TEXT;")
        }
        if !trackCols.contains("effective_cutoff_hz") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN effective_cutoff_hz REAL;")
        }
        if !trackCols.contains("resume_position_seconds") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN resume_position_seconds REAL;")
        }
        if !trackCols.contains("album_type") {
            try executeRaw(handle, sql: "ALTER TABLE tracks ADD COLUMN album_type TEXT;")
        }

        let sourceCols = try existingColumnNames(handle, table: "sources")
        if !sourceCols.contains("is_inbox") {
            try executeRaw(handle, sql: "ALTER TABLE sources ADD COLUMN is_inbox INTEGER NOT NULL DEFAULT 0;")
        }
        if !sourceCols.contains("bookmark_data") {
            try executeRaw(handle, sql: "ALTER TABLE sources ADD COLUMN bookmark_data BLOB;")
        }

        let txCols = try existingColumnNames(handle, table: "tag_transactions")
        if !txCols.contains("write_policy_at_commit") {
            try executeRaw(handle, sql: "ALTER TABLE tag_transactions ADD COLUMN write_policy_at_commit TEXT NOT NULL DEFAULT 'canWriteTags';")
        }
        if !txCols.contains("modified_files_on_disk") {
            try executeRaw(handle, sql: "ALTER TABLE tag_transactions ADD COLUMN modified_files_on_disk INTEGER NOT NULL DEFAULT 1;")
        }
    }

    /// Canonical FTS5 schema. Columns are appended (never reordered) so `INSERT` column lists stay explicit.
    internal static let tracksFTSCreateSQL = """
    CREATE VIRTUAL TABLE tracks_fts USING fts5(
        track_id UNINDEXED,
        title,
        artists,
        album,
        album_artists,
        genres,
        composers,
        work,
        movement,
        conductors,
        performers,
        comment,
        record_label,
        moods,
        styles,
        file_path,
        custom_values,
        orchestra,
        grouping,
        tokenize='unicode61 remove_diacritics 2',
        prefix='2 3'
    );
    """

    /// Shared FTS5 `INSERT` used by upserts, migrations and full rebuilds.
    internal static let tracksFTSInsertSQL = """
    INSERT INTO tracks_fts (
        rowid, track_id, title, artists, album, album_artists, genres, composers,
        work, movement, conductors, performers, comment, record_label, moods, styles,
        file_path, custom_values, orchestra, grouping
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    """

    private static func runFTSMigrations(_ handle: OpaquePointer) throws {
        var checkStmt: OpaquePointer?
        let checkSQL = "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'tracks_fts';"
        guard sqlite3_prepare_v2(handle, checkSQL, -1, &checkStmt, nil) == SQLITE_OK, let prepared = checkStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        var existingSQL: String?
        if sqlite3_step(prepared) == SQLITE_ROW {
            existingSQL = columnOptionalString(prepared, 0)
        }
        sqlite3_finalize(prepared)

        guard let sql = existingSQL else { return }
        let normalized = sql.lowercased()
        let hasPrefixIndex = normalized.contains("prefix='2 3'") ||
            normalized.contains("prefix=\"2 3\"") ||
            sql.range(of: #"prefix\s*=\s*['"]2\s+3['"]"#, options: [.regularExpression, .caseInsensitive]) != nil
        let hasOrchestraAndGrouping = sql.range(of: #"\borchestra\b"#, options: [.regularExpression, .caseInsensitive]) != nil &&
            sql.range(of: #"\bgrouping\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        if hasPrefixIndex && hasOrchestraAndGrouping {
            return
        }

        try executeRaw(handle, sql: "BEGIN IMMEDIATE;")
        do {
            try recreateAndRepopulateFTS(handle)
            try executeRaw(handle, sql: """
            INSERT INTO tracks_fts(tracks_fts) VALUES('optimize');
            ANALYZE;
            COMMIT;
            """)
        } catch {
            try? executeRaw(handle, sql: "ROLLBACK;")
            throw error
        }
    }

    /// Drops `tracks_fts`, recreates it with the canonical schema, and repopulates every row from `tracks`
    /// using the CURRENT `tracks.rowid` values. Must be called inside an open transaction.
    internal static func recreateAndRepopulateFTS(_ handle: OpaquePointer) throws {
        try executeRaw(handle, sql: "DROP TABLE IF EXISTS tracks_fts;")
        try executeRaw(handle, sql: tracksFTSCreateSQL)

        var selStmt: OpaquePointer?
        let selSQL = """
        SELECT rowid, id, title, artist_display, album, album_artists_json,
               genre_display, composer_display, work, movement, conductors_json,
               performers_json, comment, record_label, moods_json, styles_json,
               file_path, custom_fields_json, orchestra, grouping
        FROM tracks;
        """
        guard sqlite3_prepare_v2(handle, selSQL, -1, &selStmt, nil) == SQLITE_OK,
              let sel = selStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(sel) }

        var insStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, tracksFTSInsertSQL, -1, &insStmt, nil) == SQLITE_OK,
              let ins = insStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(ins) }

        while true {
            let rc = sqlite3_step(sel)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw SonoKeepError.databaseError("FTS5 rebuild scan failed: \(errorMessage(handle))")
            }
            let rowID = columnInt64(sel, 0)
            let idStr = columnString(sel, 1)
            let rawTitle = columnString(sel, 2)
            let artistDisplay = columnString(sel, 3)
            let album = columnString(sel, 4)
            let albumArtists = decodeStringArray(columnString(sel, 5)).joined(separator: "; ")
            let genreDisplay = columnString(sel, 6)
            let composerDisplay = columnString(sel, 7)
            let work = columnOptionalString(sel, 8) ?? ""
            let movement = columnOptionalString(sel, 9) ?? ""
            let conductors = decodeStringArray(columnString(sel, 10)).joined(separator: "; ")
            let performers = decodeStringArray(columnString(sel, 11)).joined(separator: "; ")
            let comment = columnOptionalString(sel, 12) ?? ""
            let recordLabel = columnOptionalString(sel, 13) ?? ""
            let moods = decodeStringArray(columnString(sel, 14)).joined(separator: "; ")
            let styles = decodeStringArray(columnString(sel, 15)).joined(separator: "; ")
            let filePath = columnString(sel, 16)
            let customFields = decodeCustomFields(columnString(sel, 17))
            let orchestra = columnOptionalString(sel, 18) ?? ""
            let grouping = columnOptionalString(sel, 19) ?? ""

            let titleForFTS = rawTitle.isEmpty
                ? URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
                : rawTitle

            let customValuesJoined: String
            if customFields.isEmpty {
                customValuesJoined = ""
            } else {
                var parts: [String] = []
                for (_, vals) in customFields {
                    parts.append(contentsOf: vals)
                }
                customValuesJoined = parts.joined(separator: " ")
            }

            sqlite3_reset(ins)
            sqlite3_clear_bindings(ins)
            sqlite3_bind_int64(ins, 1, rowID)
            bindText(ins, 2, idStr)
            bindText(ins, 3, titleForFTS)
            bindText(ins, 4, artistDisplay)
            bindText(ins, 5, album)
            bindText(ins, 6, albumArtists)
            bindText(ins, 7, genreDisplay)
            bindText(ins, 8, composerDisplay)
            bindText(ins, 9, work)
            bindText(ins, 10, movement)
            bindText(ins, 11, conductors)
            bindText(ins, 12, performers)
            bindText(ins, 13, comment)
            bindText(ins, 14, recordLabel)
            bindText(ins, 15, moods)
            bindText(ins, 16, styles)
            bindText(ins, 17, filePath)
            bindText(ins, 18, customValuesJoined)
            bindText(ins, 19, orchestra)
            bindText(ins, 20, grouping)

            guard sqlite3_step(ins) == SQLITE_DONE else {
                throw SonoKeepError.databaseError("FTS5 repopulate failed: \(errorMessage(handle))")
            }
        }
    }

    private static func seedBuiltIns(_ handle: OpaquePointer) throws {
        var vtStmt: OpaquePointer?
        let vtSQL = """
        INSERT OR IGNORE INTO virtual_tags (id, key, display_name, expression, is_built_in, description)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(handle, vtSQL, -1, &vtStmt, nil) == SQLITE_OK, let vt = vtStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(vt) }

        for tag in VirtualTagDefinition.builtIns {
            sqlite3_reset(vt)
            sqlite3_clear_bindings(vt)
            bindText(vt, 1, tag.id.uuidString)
            bindText(vt, 2, tag.key)
            bindText(vt, 3, tag.displayName)
            bindText(vt, 4, tag.expression)
            sqlite3_bind_int(vt, 5, tag.isBuiltIn ? 1 : 0)
            bindText(vt, 6, tag.description)
            guard sqlite3_step(vt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }

        // Migrate legacy built-in classical_work_key separator to middle dot if unmodified
        if let classicalTag = VirtualTagDefinition.builtIns.first(where: { $0.key == "classical_work_key" }) {
            var updStmt: OpaquePointer?
            let updSQL = "UPDATE virtual_tags SET expression = ? WHERE id = ? AND is_built_in = 1 AND expression LIKE '% \u{2014} %';"
            if sqlite3_prepare_v2(handle, updSQL, -1, &updStmt, nil) == SQLITE_OK, let upd = updStmt {
                defer { sqlite3_finalize(upd) }
                bindText(upd, 1, classicalTag.expression)
                bindText(upd, 2, classicalTag.id.uuidString)
                _ = sqlite3_step(upd)
            }
        }

        var layoutStmt: OpaquePointer?
        let layoutSQL = """
        INSERT OR IGNORE INTO saved_layouts (id, name, layout_json, is_built_in)
        VALUES (?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(handle, layoutSQL, -1, &layoutStmt, nil) == SQLITE_OK, let ls = layoutStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(ls) }

        let encoder = JSONEncoder()
        for layout in SavedLayout.builtIns {
            sqlite3_reset(ls)
            sqlite3_clear_bindings(ls)
            let json = String(data: try encoder.encode(layout), encoding: .utf8) ?? "{}"
            bindText(ls, 1, layout.id.uuidString)
            bindText(ls, 2, layout.name)
            bindText(ls, 3, json)
            sqlite3_bind_int(ls, 4, layout.isBuiltIn ? 1 : 0)
            guard sqlite3_step(ls) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }

        try seedTagActionGroupsIfEmpty(handle)
    }

    internal static func seedTagActionGroupsIfEmpty(_ handle: OpaquePointer) throws {
        var countStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM tag_action_groups;", -1, &countStmt, nil) == SQLITE_OK,
              let cs = countStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(cs) }
        var existingCount = 0
        if sqlite3_step(cs) == SQLITE_ROW {
            existingCount = columnInt(cs, 0)
        }
        guard existingCount == 0 else { return }

        var tagStmt: OpaquePointer?
        let tagSQL = """
        INSERT OR IGNORE INTO tag_action_groups (id, name, payload_json)
        VALUES (?, ?, ?);
        """
        guard sqlite3_prepare_v2(handle, tagSQL, -1, &tagStmt, nil) == SQLITE_OK, let ts = tagStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(ts) }

        let encoder = JSONEncoder()
        for group in TagActionGroup.builtIns {
            sqlite3_reset(ts)
            sqlite3_clear_bindings(ts)
            let json = String(data: try encoder.encode(group), encoding: .utf8) ?? "{}"
            bindText(ts, 1, group.id.uuidString)
            bindText(ts, 2, group.name)
            bindText(ts, 3, json)
            guard sqlite3_step(ts) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }
    }

    // MARK: - Internal SQLite Helpers

    internal func requireHandle() throws -> OpaquePointer {
        guard let handle = handleLock.withLock({ $0.handle }) else {
            throw SonoKeepError.databaseError("Database connection is closed")
        }
        return handle.pointer
    }

    internal static func errorMessage(_ handle: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(handle))
    }

    internal func errorMessage() -> String {
        guard let handle = handleLock.withLock({ $0.handle }) else { return "Database closed" }
        return Self.errorMessage(handle.pointer)
    }

    internal static func executeRaw(_ handle: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? errorMessage(handle)
            if let errMsg { sqlite3_free(errMsg) }
            throw SonoKeepError.databaseError(message)
        }
    }

    internal func execute(_ sql: String) throws {
        let handle = try requireHandle()
        try Self.executeRaw(handle, sql: sql)
    }

    internal func prepare(_ sql: String) throws -> OpaquePointer {
        let handle = try requireHandle()
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw SonoKeepError.databaseError("SQLite prepare failed: \(Self.errorMessage(handle)) [SQL: \(sql)]")
        }
        return prepared
    }

    internal func withTransaction<T>(_ body: () throws -> T) throws -> T {
        let handle = try requireHandle()
        try Self.executeRaw(handle, sql: "BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try Self.executeRaw(handle, sql: "COMMIT;")
            return result
        } catch {
            try? Self.executeRaw(handle, sql: "ROLLBACK;")
            throw error
        }
    }

    // MARK: - Statement Bind & Column Helpers

    internal static func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    }

    internal static func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal static func bindOptionalInt(_ stmt: OpaquePointer, _ index: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal static func bindOptionalDouble(_ stmt: OpaquePointer, _ index: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal static func bindOptionalDate(_ stmt: OpaquePointer, _ index: Int32, _ value: Date?) {
        if let value {
            sqlite3_bind_double(stmt, index, value.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    internal static func bindBlob(_ stmt: OpaquePointer, _ index: Int32, _ data: Data?) {
        guard let data, !data.isEmpty else {
            sqlite3_bind_null(stmt, index)
            return
        }
        _ = data.withUnsafeBytes { rawBuf in
            sqlite3_bind_blob(stmt, index, rawBuf.baseAddress, Int32(data.count), SQLITE_TRANSIENT_DESTRUCTOR)
        }
    }

    internal static func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    internal static func columnOptionalString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    internal static func columnInt(_ stmt: OpaquePointer, _ index: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, index))
    }

    internal static func columnInt64(_ stmt: OpaquePointer, _ index: Int32) -> Int64 {
        sqlite3_column_int64(stmt, index)
    }

    internal static func columnOptionalInt(_ stmt: OpaquePointer, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }

    internal static func columnDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double {
        sqlite3_column_double(stmt, index)
    }

    internal static func columnOptionalDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    internal static func columnBool(_ stmt: OpaquePointer, _ index: Int32) -> Bool {
        sqlite3_column_int(stmt, index) != 0
    }

    internal static func columnDate(_ stmt: OpaquePointer, _ index: Int32) -> Date {
        Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    internal static func columnOptionalDate(_ stmt: OpaquePointer, _ index: Int32) -> Date? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    internal static func columnData(_ stmt: OpaquePointer, _ index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0 else { return Data() }
        return Data(bytes: bytes, count: count)
    }

    // MARK: - Fast Compact Codecs for High-Scale Track Inserts/Reads

    internal static func encodeStringArray(_ array: [String]) -> String {
        guard !array.isEmpty else { return "[]" }
        var out = "["
        for (idx, item) in array.enumerated() {
            if idx > 0 { out.append(",") }
            appendJSONEscapedString(item, to: &out)
        }
        out.append("]")
        return out
    }

    internal static func decodeStringArray(_ json: String) -> [String] {
        if json.isEmpty || json == "[]" { return [] }
        let bytes = Array(json.utf8)
        var i = 0
        let n = bytes.count
        while i < n && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) { i += 1 }
        guard i < n && bytes[i] == 0x5B else { // '['
            return fallbackDecodeStringArray(json)
        }
        i += 1
        var result: [String] = []
        var buffer: [UInt8] = []
        while i < n {
            while i < n && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) { i += 1 }
            guard i < n else { return fallbackDecodeStringArray(json) }
            if bytes[i] == 0x5D { // ']'
                return result
            }
            guard bytes[i] == 0x22 else { // '"'
                return fallbackDecodeStringArray(json)
            }
            i += 1
            let start = i
            var hasEscape = false
            while i < n {
                let b = bytes[i]
                if b == 0x22 { // '"'
                    break
                } else if b == 0x5C { // '\'
                    hasEscape = true
                    i += 1
                    guard i < n else { return fallbackDecodeStringArray(json) }
                    if bytes[i] == 0x75 { // '\u' -> delegate to JSONSerialization for full surrogate support
                        return fallbackDecodeStringArray(json)
                    }
                    i += 1
                } else {
                    i += 1
                }
            }
            guard i < n && bytes[i] == 0x22 else { return fallbackDecodeStringArray(json) }
            if !hasEscape {
                result.append(String(decoding: bytes[start..<i], as: UTF8.self))
            } else {
                buffer.removeAll(keepingCapacity: true)
                var j = start
                while j < i {
                    let b = bytes[j]
                    if b == 0x5C, j + 1 < i {
                        j += 1
                        switch bytes[j] {
                        case 0x22: buffer.append(0x22) // \"
                        case 0x5C: buffer.append(0x5C) // \\
                        case 0x2F: buffer.append(0x2F) // \/
                        case 0x62: buffer.append(0x08) // \b
                        case 0x66: buffer.append(0x0C) // \f
                        case 0x6E: buffer.append(0x0A) // \n
                        case 0x72: buffer.append(0x0D) // \r
                        case 0x74: buffer.append(0x09) // \t
                        default: return fallbackDecodeStringArray(json)
                        }
                    } else {
                        buffer.append(b)
                    }
                    j += 1
                }
                result.append(String(decoding: buffer, as: UTF8.self))
            }
            i += 1 // consume closing '"'
            while i < n && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) { i += 1 }
            guard i < n else { return fallbackDecodeStringArray(json) }
            if bytes[i] == 0x2C { // ','
                i += 1
            } else if bytes[i] == 0x5D { // ']'
                return result
            } else {
                return fallbackDecodeStringArray(json)
            }
        }
        return fallbackDecodeStringArray(json)
    }

    private static func fallbackDecodeStringArray(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return []
        }
        return decoded
    }

    internal static func encodeCustomFields(_ dict: [String: [String]]) -> String {
        guard !dict.isEmpty else { return "{}" }
        var out = "{"
        var first = true
        for (key, vals) in dict {
            if !first { out.append(",") }
            first = false
            appendJSONEscapedString(key, to: &out)
            out.append(":")
            out.append(encodeStringArray(vals))
        }
        out.append("}")
        return out
    }

    internal static func decodeCustomFields(_ json: String) -> [String: [String]] {
        if json.isEmpty || json == "{}" { return [:] }
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: [String]] else {
            return [:]
        }
        return decoded
    }

    public static func encodeWaveform(_ peaks: [Float]) -> Data? {
        guard !peaks.isEmpty else { return nil }
        var data = Data(capacity: peaks.count * MemoryLayout<UInt32>.size)
        for peak in peaks {
            var bits = peak.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }

    public static func decodeWaveform(_ data: Data?) -> [Float] {
        guard let data, data.count >= 4 else { return [] }
        let count = data.count / 4
        var result: [Float] = []
        result.reserveCapacity(count)
        data.withUnsafeBytes { rawBuf in
            for i in 0..<count {
                let offset = i * 4
                let b0 = UInt32(rawBuf[offset])
                let b1 = UInt32(rawBuf[offset + 1]) << 8
                let b2 = UInt32(rawBuf[offset + 2]) << 16
                let b3 = UInt32(rawBuf[offset + 3]) << 24
                result.append(Float(bitPattern: b0 | b1 | b2 | b3))
            }
        }
        return result
    }

    private static func appendJSONEscapedString(_ str: String, to out: inout String) {
        out.append("\"")
        for scalar in str.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00...0x1F:
                out.append(String(format: "\\u%04x", scalar.value))
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
    }
}

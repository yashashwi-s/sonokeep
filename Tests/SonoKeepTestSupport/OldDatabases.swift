/// Tables as the version people have today made them.
public enum OldDatabases {
    /// Authentic Build 4 (schema v4) `tracks` table DDL without v5 `user_edited_fields` / `legacy_metadata_guard` columns.
    public static let v4TracksTableDDL = """
    CREATE TABLE tracks (
        id TEXT PRIMARY KEY, source_id TEXT, file_path TEXT NOT NULL, volume_uuid TEXT, relative_path TEXT,
        is_offline INTEGER NOT NULL DEFAULT 0, file_size INTEGER NOT NULL DEFAULT 0, file_hash TEXT, audio_fingerprint TEXT,
        date_added REAL NOT NULL, date_modified REAL NOT NULL, is_corrupt INTEGER NOT NULL DEFAULT 0, corruption_reason TEXT,
        format TEXT NOT NULL, tag_types_json TEXT NOT NULL, codec_name TEXT NOT NULL,
        sample_rate INTEGER NOT NULL DEFAULT 44100, bit_depth INTEGER NOT NULL DEFAULT 16, channels INTEGER NOT NULL DEFAULT 2,
        bitrate_kbps INTEGER NOT NULL DEFAULT 0, duration_seconds REAL NOT NULL DEFAULT 0,
        is_lossless INTEGER NOT NULL DEFAULT 0, is_hires INTEGER NOT NULL DEFAULT 0,
        cue_sheet_path TEXT, cue_track_number INTEGER, cue_start_seconds REAL, cue_end_seconds REAL,
        replaygain_track_db REAL, replaygain_track_peak REAL, replaygain_album_db REAL, replaygain_album_peak REAL,
        dynamic_range_dr INTEGER, peak_to_loudness_ratio REAL, waveform_blob BLOB,
        artwork_hash TEXT, artwork_width INTEGER NOT NULL DEFAULT 0, artwork_height INTEGER NOT NULL DEFAULT 0,
        has_front_cover INTEGER NOT NULL DEFAULT 0, has_back_cover INTEGER NOT NULL DEFAULT 0, has_booklet INTEGER NOT NULL DEFAULT 0,
        lyrics_plain TEXT, lyrics_synced_lrc TEXT,
        title TEXT NOT NULL, artists_json TEXT NOT NULL, album TEXT NOT NULL, album_artists_json TEXT NOT NULL, genres_json TEXT NOT NULL,
        track_number INTEGER, track_total INTEGER, disc_number INTEGER, disc_total INTEGER, year INTEGER, original_year INTEGER,
        release_date TEXT, comment TEXT, grouping TEXT, copyright TEXT, isrc TEXT, barcode TEXT, catalog_number TEXT, record_label TEXT,
        bpm INTEGER, musical_key TEXT, is_compilation INTEGER NOT NULL DEFAULT 0, is_gapless INTEGER NOT NULL DEFAULT 0,
        sort_title TEXT, sort_artist TEXT, sort_album TEXT, sort_album_artist TEXT, sort_composer TEXT,
        composers_json TEXT NOT NULL, work TEXT, movement TEXT, movement_number INTEGER, movement_total INTEGER,
        conductors_json TEXT NOT NULL, performers_json TEXT NOT NULL, orchestra TEXT,
        moods_json TEXT NOT NULL, styles_json TEXT NOT NULL, custom_fields_json TEXT NOT NULL,
        mb_track_id TEXT, mb_recording_id TEXT, mb_release_id TEXT, mb_artist_id TEXT, discogs_release_id TEXT,
        rating INTEGER NOT NULL DEFAULT 0, play_count INTEGER NOT NULL DEFAULT 0, skip_count INTEGER NOT NULL DEFAULT 0,
        last_played REAL, is_loved INTEGER NOT NULL DEFAULT 0,
        artist_display TEXT NOT NULL, album_artist_display TEXT NOT NULL, genre_display TEXT NOT NULL, composer_display TEXT NOT NULL,
        effective_sort_title TEXT NOT NULL, effective_sort_album TEXT NOT NULL, effective_sort_artist TEXT NOT NULL,
        effective_sort_album_artist TEXT NOT NULL, effective_sort_composer TEXT NOT NULL,
        spectral_verdict TEXT, effective_cutoff_hz REAL, resume_position_seconds REAL, album_type TEXT
    );
    """

    public static let v4TagHistoryTablesDDL = """
    CREATE TABLE tag_transactions (
        id TEXT PRIMARY KEY, operation_name TEXT NOT NULL, created_at REAL NOT NULL, file_moves_json TEXT NOT NULL,
        is_restored INTEGER NOT NULL DEFAULT 0, write_policy_at_commit TEXT NOT NULL DEFAULT 'neverModifyFiles',
        modified_files_on_disk INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE tag_snapshots (
        id TEXT PRIMARY KEY, transaction_id TEXT NOT NULL REFERENCES tag_transactions(id) ON DELETE CASCADE,
        track_id TEXT NOT NULL, file_path TEXT NOT NULL, created_at REAL NOT NULL, operation_name TEXT NOT NULL,
        previous_track_json TEXT NOT NULL, raw_tag_backup_path TEXT
    );
    """
}

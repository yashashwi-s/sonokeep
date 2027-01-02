import Foundation
import SQLite3

/// Lightweight track fingerprint returned by `LibraryDatabase.fetchScanManifest(sourceID:)` for fast incremental scans.
public struct TrackScanFingerprint: Sendable, Hashable {
    public let id: UUID
    public let filePath: String
    public let fileSize: Int64
    public let dateModified: Date
    public let cueSheetPath: String?
    public let cueTrackNumber: Int?
    public let isOffline: Bool
    public let sourceID: UUID?
    public let hasLegacyMetadataGuard: Bool
    /// No length was found in the file. Version 1.0 could not read it from fragmented M4A files.
    public let hasNoLength: Bool
    /// Title, artists and album when they have accents next to each other, as text read with the wrong encoding does.
    public let unusualText: [String]

    public init(
        id: UUID,
        filePath: String,
        fileSize: Int64,
        dateModified: Date,
        cueSheetPath: String? = nil,
        cueTrackNumber: Int? = nil,
        isOffline: Bool = false,
        sourceID: UUID? = nil,
        hasLegacyMetadataGuard: Bool = false,
        hasNoLength: Bool = false,
        unusualText: [String] = []
    ) {
        self.id = id
        self.filePath = filePath
        self.fileSize = fileSize
        self.dateModified = dateModified
        self.cueSheetPath = cueSheetPath
        self.cueTrackNumber = cueTrackNumber
        self.isOffline = isOffline
        self.sourceID = sourceID
        self.hasLegacyMetadataGuard = hasLegacyMetadataGuard
        self.hasNoLength = hasNoLength
        self.unusualText = unusualText
    }
}

private extension Track {
    mutating func fillEmptyNames(from other: Track) {
        if title.isEmpty { title = other.title }
        if album.isEmpty { album = other.album }
        if artists.isEmpty { artists = other.artists }
        if albumArtists.isEmpty { albumArtists = other.albumArtists }
        if genres.isEmpty { genres = other.genres }
        year = year ?? other.year
        trackNumber = trackNumber ?? other.trackNumber
        discNumber = discNumber ?? other.discNumber
    }
}

extension LibraryDatabase {

    // MARK: - Track Column Definitions

    private static let trackColumnsList: [String] = [
        "id", "source_id", "file_path", "volume_uuid", "relative_path", "is_offline",
        "file_size", "file_hash", "audio_fingerprint", "date_added", "date_modified",
        "is_corrupt", "corruption_reason", "format", "tag_types_json", "codec_name",
        "sample_rate", "bit_depth", "channels", "bitrate_kbps", "duration_seconds",
        "is_lossless", "is_hires", "cue_sheet_path", "cue_track_number", "cue_start_seconds",
        "cue_end_seconds", "replaygain_track_db", "replaygain_track_peak",
        "replaygain_album_db", "replaygain_album_peak", "waveform_blob", "artwork_hash",
        "artwork_width", "artwork_height", "has_front_cover", "has_back_cover", "has_booklet",
        "lyrics_plain", "lyrics_synced_lrc", "title", "artists_json", "album",
        "album_artists_json", "genres_json", "track_number", "track_total", "disc_number",
        "disc_total", "year", "original_year", "release_date", "comment", "grouping",
        "copyright", "isrc", "barcode", "catalog_number", "record_label", "bpm",
        "musical_key", "is_compilation", "is_gapless", "sort_title", "sort_artist",
        "sort_album", "sort_album_artist", "sort_composer", "composers_json", "work",
        "movement", "movement_number", "movement_total", "conductors_json", "performers_json",
        "orchestra", "moods_json", "styles_json", "custom_fields_json", "mb_track_id",
        "mb_recording_id", "mb_release_id", "mb_artist_id", "discogs_release_id",
        "rating", "play_count", "skip_count", "last_played", "is_loved",
        "artist_display", "album_artist_display", "genre_display", "composer_display",
        "effective_sort_title", "effective_sort_album", "effective_sort_artist",
        "effective_sort_album_artist", "effective_sort_composer",
        "dynamic_range_dr", "peak_to_loudness_ratio",
        "spectral_verdict", "effective_cutoff_hz", "resume_position_seconds", "album_type",
        "user_edited_fields", "legacy_metadata_guard",
        "content_sha256", "album_release_type", "rating_updated_at", "loved_updated_at",
        "tags_updated_at", "play_count_synced_baseline", "is_skipped_in_automation"
    ]

    internal static let trackSelectColumnsSQL: String = trackColumnsList.map { "t.\($0)" }.joined(separator: ", ")

    /// Lightweight column projection for bulk list & search queries that omits `waveform_blob`,
    /// `lyrics_plain`, and `lyrics_synced_lrc`, appending a boolean `has_lyrics` indicator at column 100.
    internal static let trackListSelectColumnsSQL: String = {
        let cols = trackColumnsList.map { col -> String in
            switch col {
            case "waveform_blob", "lyrics_plain", "lyrics_synced_lrc":
                return "NULL"
            default:
                return "t.\(col)"
            }
        }
        let hasLyricsExpr = "CASE WHEN (t.lyrics_plain IS NOT NULL AND TRIM(t.lyrics_plain) != '') OR (t.lyrics_synced_lrc IS NOT NULL AND TRIM(t.lyrics_synced_lrc) != '') THEN 1 ELSE 0 END"
        return (cols + [hasLyricsExpr]).joined(separator: ", ")
    }()

    private static let trackUpsertSQL: String = {
        let cols = trackColumnsList.joined(separator: ", ")
        let placeholders = Array(repeating: "?", count: trackColumnsList.count).joined(separator: ", ")
        let updates = trackColumnsList.dropFirst().map { col -> String in
            switch col {
            case "waveform_blob":
                return "\(col) = COALESCE(excluded.\(col), tracks.\(col))"
            default:
                return "\(col) = excluded.\(col)"
            }
        }.joined(separator: ", ")
        return "INSERT INTO tracks (\(cols)) VALUES (\(placeholders)) ON CONFLICT(id) DO UPDATE SET \(updates);"
    }()

    /// Used ONLY when saving a lightweight list-loaded `Track` whose lyrics blobs were intentionally omitted
    /// (`track.hasLyricsFlag == true && track.lyricsPlain == nil && track.lyricsSyncedLRC == nil`),
    /// so intentionally cleared or undone lyrics (`hasLyricsFlag != true`) overwrite `lyrics_plain`/`lyrics_synced_lrc` with `NULL` (M1).
    private static let trackUpsertPreservingOmittedLyricsSQL: String = {
        let cols = trackColumnsList.joined(separator: ", ")
        let placeholders = Array(repeating: "?", count: trackColumnsList.count).joined(separator: ", ")
        let updates = trackColumnsList.dropFirst().map { col -> String in
            switch col {
            case "waveform_blob", "lyrics_plain", "lyrics_synced_lrc":
                return "\(col) = COALESCE(excluded.\(col), tracks.\(col))"
            default:
                return "\(col) = excluded.\(col)"
            }
        }.joined(separator: ", ")
        return "INSERT INTO tracks (\(cols)) VALUES (\(placeholders)) ON CONFLICT(id) DO UPDATE SET \(updates);"
    }()

    // MARK: - Batch Upsert & Delete

    public func upsertTrack(_ track: Track, originDeviceID: String = "local") throws {
        try upsertTracks([track], originDeviceID: originDeviceID)
    }

    /// Saves songs as a scan has read them. Between reading a file and saving it the song may have been played, rated or
    /// edited; what the library knows that is newer stays. Returns the songs as they are stored now, for the lists on screen.
    ///
    /// With `leavingOutRefused` a song the library refuses is left out, so it neither keeps the others out nor ends the scan.
    @discardableResult
    public func upsertScannedTracks(_ tracks: [Track], leavingOutRefused: Bool = false) throws -> [Track] {
        // Part after part touches the same pages of the library. Letting more of them gather writes each less often.
        let handle = try requireHandle()
        sqlite3_wal_autocheckpoint(handle, Self.pagesBeforeCheckpoint * 4)
        defer { sqlite3_wal_autocheckpoint(handle, Self.pagesBeforeCheckpoint) }
        do {
            return try saveScannedTracks(tracks)
        } catch {
            guard leavingOutRefused, !Self.concernsAllSongs(error), savesAnOrdinarySong(of: tracks.first?.sourceID) else { throw error }
            var saved: [Track] = []
            for track in tracks {
                do {
                    saved += try saveScannedTracks([track])
                } catch where !Self.concernsAllSongs(error) {
                    continue
                }
            }
            return saved
        }
    }

    /// A full or unreadable drive or a locked library. No other song can be saved then, and trying each takes long. "Malformed" is
    /// not among them: SQLite says so too when the system's order of texts contradicts itself for the garbage of one damaged tag.
    private static func concernsAllSongs(_ error: Error) -> Bool {
        guard case SonoKeepError.databaseError(let message) = error else { return false }
        return [
            SQLITE_FULL, SQLITE_IOERR, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_READONLY, SQLITE_CANTOPEN, SQLITE_NOMEM
        ].contains { message.contains(String(cString: sqlite3_errstr($0))) }
    }

    /// False when the library refuses every song, for example because the music folder was removed meanwhile. Leaves nothing behind.
    private func savesAnOrdinarySong(of sourceID: UUID?) -> Bool {
        struct Undone: Error {}
        do {
            try withTransaction {
                let song = Track(sourceID: sourceID, filePath: "/ordinary.flac", title: "Ordinary")
                try upsertTracks([song], originDeviceID: "local", joinsTransaction: true)
                throw Undone()
            }
            return true
        } catch {
            return error is Undone
        }
    }

    private func saveScannedTracks(_ tracks: [Track]) throws -> [Track] {
        try withTransaction {
            let stored = Dictionary(try fetchTracks(ids: tracks.map(\.id)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            func isNewer(_ date: Date?, than other: Date?) -> Bool {
                guard let date else { return false }
                return date > other ?? .distantPast
            }
            let merged = try tracks.map { scanned -> Track in
                guard let now = stored[scanned.id] else { return scanned }
                var track = scanned
                let editedFields = now.userEditedFields.union(scanned.userEditedFields)
                if isNewer(now.tagsUpdatedAt, than: scanned.tagsUpdatedAt) || Self.fileWasWrittenAfterReading(scanned, stored: now) {
                    if let edited = try fetchTrack(id: scanned.id) {
                        track = edited
                        track.isOffline = scanned.isOffline
                        track.filePath = scanned.filePath
                        track.relativePath = scanned.relativePath
                        track.sourceID = scanned.sourceID
                    }
                } else if !editedFields.isEmpty, var edited = try fetchTrack(id: scanned.id) {
                    // An edit that stays in the library changes no date. Fields whose edit was undone count too.
                    edited.userEditedFields = editedFields
                    track.copyUserEdits(from: edited)
                    track.userEditedFields = now.userEditedFields
                }
                track.playCount = max(track.playCount, now.playCount)
                track.skipCount = max(track.skipCount, now.skipCount)
                track.lastPlayed = [track.lastPlayed, now.lastPlayed].compactMap { $0 }.max()
                track.playCountSyncedBaseline = max(track.playCountSyncedBaseline, now.playCountSyncedBaseline)
                track.resumePositionSeconds = now.resumePositionSeconds
                track.isSkippedInAutomation = now.isSkippedInAutomation
                let fileUnchanged = track.fileSize == now.fileSize
                    && abs(track.dateModified.timeIntervalSince(now.dateModified)) < 0.001
                if let dr = now.dynamicRangeDR, fileUnchanged || track.dynamicRangeDR == nil {
                    track.dynamicRangeDR = dr
                }
                if let plr = now.peakToLoudnessRatio, fileUnchanged || track.peakToLoudnessRatio == nil {
                    track.peakToLoudnessRatio = plr
                }
                if let verdict = now.spectralVerdict, fileUnchanged || track.spectralVerdict == nil {
                    track.spectralVerdict = verdict
                }
                if let cutoff = now.effectiveCutoffHz, fileUnchanged || track.effectiveCutoffHz == nil {
                    track.effectiveCutoffHz = cutoff
                }
                if track.albumType == nil {
                    track.albumType = now.albumType
                }
                if fileUnchanged {
                    if track.fileHash == nil { track.fileHash = now.fileHash }
                    if track.audioFingerprint == nil { track.audioFingerprint = now.audioFingerprint }
                }
                if isNewer(now.ratingUpdatedAt, than: track.ratingUpdatedAt) {
                    track.rating = now.rating
                    track.ratingUpdatedAt = now.ratingUpdatedAt
                }
                if isNewer(now.lovedUpdatedAt, than: track.lovedUpdatedAt) {
                    track.isLoved = now.isLoved
                    track.lovedUpdatedAt = now.lovedUpdatedAt
                }
                return track
            }
            try upsertTracks(merged, originDeviceID: "local", joinsTransaction: true)
            return merged
        }
    }

    /// True when the app has written tags into the file after the scan had read it: the library then holds the newer values.
    /// An older copy put in place of the file is no such case, because then the file does not match the library.
    private static func fileWasWrittenAfterReading(_ scanned: Track, stored: Track) -> Bool {
        guard stored.cueSheetPath == nil, stored.dateModified.timeIntervalSince(scanned.dateModified) > 0.001,
              stored.filePath == scanned.filePath,
              let file = try? FileManager.default.attributesOfItem(atPath: scanned.filePath),
              let size = (file[.size] as? NSNumber)?.int64Value, let date = file[.modificationDate] as? Date else { return false }
        return size == stored.fileSize && abs(date.timeIntervalSince(stored.dateModified)) < 0.001
    }

    /// Batch upserts tracks in a single SQLite transaction using prepared statements,
    /// keeping `track_multi_values`, `track_custom_fields`, `tracks_fts`, and materialized stats synchronized.
    public func upsertTracks(_ tracks: [Track], originDeviceID: String = "local") throws {
        try upsertTracks(tracks, originDeviceID: originDeviceID, joinsTransaction: false)
    }

    /// With `joinsTransaction` the caller's transaction also undoes this when something fails.
    internal func upsertTracks(_ tracks: [Track], originDeviceID: String, joinsTransaction: Bool) throws {
        guard !tracks.isEmpty else { return }
        let handle = try requireHandle()

        try withTransaction(joins: joinsTransaction) {
            let findRowStmt = try prepare("""
            SELECT rowid, duration_seconds, cue_start_seconds, cue_end_seconds, file_size,
                   is_hires, is_lossless, format, sample_rate, bit_depth, is_offline, is_corrupt,
                   album, is_compilation, album_artist_display, artists_json, genres_json, file_path, cue_sheet_path,
                   lyrics_plain IS ?2 AND lyrics_synced_lrc IS ?3,
                   custom_fields_json = '{}' AND artists_json = ?4 AND album_artists_json = ?5 AND genres_json = ?6 AND composers_json = ?7
                   AND conductors_json = ?8 AND performers_json = ?9 AND moods_json = ?10 AND styles_json = ?11
            FROM tracks WHERE id = ?1;
            """)
            defer { sqlite3_finalize(findRowStmt) }

            let upsertStmt = try prepare(Self.trackUpsertSQL)
            defer { sqlite3_finalize(upsertStmt) }

            let upsertPreserveLyricsStmt = try prepare(Self.trackUpsertPreservingOmittedLyricsSQL)
            defer { sqlite3_finalize(upsertPreserveLyricsStmt) }

            let delFtsStmt = try prepare("DELETE FROM tracks_fts WHERE rowid = ?;")
            defer { sqlite3_finalize(delFtsStmt) }

            let insFtsStmt = try prepare(Self.tracksFTSInsertSQL)
            defer { sqlite3_finalize(insFtsStmt) }

            let delLyricsFtsStmt = try prepare("DELETE FROM tracks_lyrics_fts WHERE rowid = ?;")
            defer { sqlite3_finalize(delLyricsFtsStmt) }

            let insLyricsFtsStmt = try prepare("INSERT INTO tracks_lyrics_fts (rowid, track_id, lyrics_text) VALUES (?, ?, ?);")
            defer { sqlite3_finalize(insLyricsFtsStmt) }

            let insChangeLogStmt = try prepare("""
            INSERT INTO change_log (entity_type, entity_id, op, payload_json, origin_device_id, updated_at)
            VALUES (?, ?, ?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(insChangeLogStmt) }
            let nowEpoch = Date().timeIntervalSince1970

            let delTmvStmt = try prepare("DELETE FROM track_multi_values WHERE track_id = ?;")
            defer { sqlite3_finalize(delTmvStmt) }

            let insTmvStmt = try prepare("INSERT INTO track_multi_values (track_id, field, value) VALUES (?, ?, ?);")
            defer { sqlite3_finalize(insTmvStmt) }

            let delTcfStmt = try prepare("DELETE FROM track_custom_fields WHERE track_id = ?;")
            defer { sqlite3_finalize(delTcfStmt) }

            let insTcfStmt = try prepare("INSERT INTO track_custom_fields (track_id, key, value) VALUES (?, ?, ?);")
            defer { sqlite3_finalize(insTcfStmt) }

            var statsDelta = LibraryStatsDelta()
            var moves: [MovedMarks] = []
            var searchRows: [(track: Track, rowID: Int64, isKnown: Bool, keepsLyrics: Bool)] = []
            searchRows.reserveCapacity(tracks.count)

            for original in tracks {
                var track = original
                track.removeImpossibleNumbers()
                let idStr = track.id.uuidString

                // Check existing rowid so FTS5, multi-value tables, and materialized stats stay cleanly synchronized
                sqlite3_reset(findRowStmt)
                sqlite3_clear_bindings(findRowStmt)
                Self.bindText(findRowStmt, 1, idStr)
                Self.bindOptionalText(findRowStmt, 2, track.lyricsPlain)
                Self.bindOptionalText(findRowStmt, 3, track.lyricsSyncedLRC)
                for (index, values) in [track.artists, track.albumArtists, track.genres, track.composers, track.conductors,
                                        track.performers, track.moods, track.styles].enumerated() {
                    Self.bindText(findRowStmt, Int32(index + 4), Self.encodeStringArray(values))
                }
                var existingRowID: Int64?
                var hasSameLyrics = false, hasSameValues = false
                if sqlite3_step(findRowStmt) == SQLITE_ROW {
                    existingRowID = sqlite3_column_int64(findRowStmt, 0)
                    statsDelta.recordSQLRow(findRowStmt, startCol: 1, sign: -1)
                    hasSameLyrics = Self.columnBool(findRowStmt, 19)
                    hasSameValues = track.customFields.isEmpty && Self.columnBool(findRowStmt, 20)
                    let oldPath = Self.columnString(findRowStmt, 17), oldSheet = Self.columnOptionalString(findRowStmt, 18)
                    // To Swift an "é" of one sign and one of two are the same. SQLite would not find the marks any more.
                    if !oldPath.utf8.elementsEqual(track.filePath.utf8)
                        || oldSheet.map({ Array($0.utf8) }) != track.cueSheetPath.map({ Array($0.utf8) }) {
                        moves.append(MovedMarks(
                            trackID: idStr, oldPath: oldPath, oldSheet: oldSheet, newPath: track.filePath, newSheet: track.cueSheetPath
                        ))
                    }
                }
                sqlite3_reset(findRowStmt)

                if existingRowID != nil, !hasSameValues {
                    sqlite3_reset(delTmvStmt)
                    sqlite3_clear_bindings(delTmvStmt)
                    Self.bindText(delTmvStmt, 1, idStr)
                    guard sqlite3_step(delTmvStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }

                    sqlite3_reset(delTcfStmt)
                    sqlite3_clear_bindings(delTcfStmt)
                    Self.bindText(delTcfStmt, 1, idStr)
                    guard sqlite3_step(delTcfStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }

                // Upsert main track row (preserve existing DB lyrics ONLY when incoming Track omitted lyrics blobs)
                let preserveOmittedLyrics = (track.hasLyricsFlag == true && track.lyricsPlain == nil && track.lyricsSyncedLRC == nil)
                let activeUpsertStmt = preserveOmittedLyrics ? upsertPreserveLyricsStmt : upsertStmt
                sqlite3_reset(activeUpsertStmt)
                sqlite3_clear_bindings(activeUpsertStmt)
                Self.bindTrack(track, to: activeUpsertStmt)
                guard sqlite3_step(activeUpsertStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError("Track upsert failed: \(Self.errorMessage(handle))")
                }

                let rowID = existingRowID ?? sqlite3_last_insert_rowid(handle)
                statsDelta.recordTrack(track, sign: 1)

                searchRows.append((track, rowID, existingRowID != nil, preserveOmittedLyrics || hasSameLyrics))

                // Record compact change_log row for incremental Wi-Fi delta sync
                sqlite3_reset(insChangeLogStmt)
                sqlite3_clear_bindings(insChangeLogStmt)
                Self.bindText(insChangeLogStmt, 1, ChangeLogEntityType.track.rawValue)
                Self.bindText(insChangeLogStmt, 2, idStr)
                Self.bindText(insChangeLogStmt, 3, ChangeLogOperation.upsert.rawValue)
                Self.bindText(insChangeLogStmt, 4, "{}")
                Self.bindText(insChangeLogStmt, 5, originDeviceID)
                sqlite3_bind_double(insChangeLogStmt, 6, nowEpoch)
                guard sqlite3_step(insChangeLogStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }

                if hasSameValues { continue }

                // Populate track_multi_values
                try Self.insertMultiValues(trackID: idStr, field: "artist", values: track.artists, stmt: insTmvStmt, handle: handle)
                try Self.insertMultiValues(trackID: idStr, field: "album_artist", values: track.albumArtists, stmt: insTmvStmt, handle: handle)
                try Self.insertMultiValues(trackID: idStr, field: "genre", values: track.genres, stmt: insTmvStmt, handle: handle)
                try Self.insertMultiValues(trackID: idStr, field: "composer", values: track.composers, stmt: insTmvStmt, handle: handle)
                try Self.insertMultiValues(trackID: idStr, field: "conductor", values: track.conductors, stmt: insTmvStmt, handle: handle)
                try Self.insertMultiValues(trackID: idStr, field: "performer", values: track.performers, stmt: insTmvStmt, handle: handle)
                try Self.insertMultiValues(trackID: idStr, field: "mood", values: track.moods, stmt: insTmvStmt, handle: handle)
                try Self.insertMultiValues(trackID: idStr, field: "style", values: track.styles, stmt: insTmvStmt, handle: handle)

                // Populate track_custom_fields
                if !track.customFields.isEmpty {
                    for (key, vals) in track.customFields {
                        for val in vals where !val.isEmpty {
                            sqlite3_reset(insTcfStmt)
                            sqlite3_clear_bindings(insTcfStmt)
                            Self.bindText(insTcfStmt, 1, idStr)
                            Self.bindText(insTcfStmt, 2, key)
                            Self.bindText(insTcfStmt, 3, val)
                            guard sqlite3_step(insTcfStmt) == SQLITE_DONE else {
                                throw SonoKeepError.databaseError(Self.errorMessage(handle))
                            }
                        }
                    }
                }
            }

            // The search indexes come last, each in one go. SQLite makes them write out what they have gathered whenever a
            // statement above starts, so song by song they wrote a piece of index for each one.
            for row in searchRows {
                let track = row.track
                if row.isKnown {
                    sqlite3_reset(delFtsStmt)
                    sqlite3_clear_bindings(delFtsStmt)
                    sqlite3_bind_int64(delFtsStmt, 1, row.rowID)
                    guard sqlite3_step(delFtsStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
                let titleForFTS = track.title.isEmpty ? track.displayTitle : track.title
                let customValuesJoined: String
                if track.customFields.isEmpty {
                    customValuesJoined = ""
                } else {
                    var parts: [String] = []
                    for (_, vals) in track.customFields {
                        parts.append(contentsOf: vals)
                    }
                    customValuesJoined = parts.joined(separator: " ")
                }

                sqlite3_reset(insFtsStmt)
                sqlite3_clear_bindings(insFtsStmt)
                sqlite3_bind_int64(insFtsStmt, 1, row.rowID)
                Self.bindText(insFtsStmt, 2, track.id.uuidString)
                Self.bindText(insFtsStmt, 3, titleForFTS)
                Self.bindText(insFtsStmt, 4, track.artistDisplay)
                Self.bindText(insFtsStmt, 5, track.album)
                Self.bindText(insFtsStmt, 6, track.albumArtists.joined(separator: "; "))
                Self.bindText(insFtsStmt, 7, track.genreDisplay)
                Self.bindText(insFtsStmt, 8, track.composerDisplay)
                Self.bindText(insFtsStmt, 9, track.work ?? "")
                Self.bindText(insFtsStmt, 10, track.movement ?? "")
                Self.bindText(insFtsStmt, 11, track.conductorDisplay)
                Self.bindText(insFtsStmt, 12, track.performerDisplay)
                Self.bindText(insFtsStmt, 13, track.comment ?? "")
                Self.bindText(insFtsStmt, 14, track.recordLabel ?? "")
                Self.bindText(insFtsStmt, 15, track.moods.joined(separator: "; "))
                Self.bindText(insFtsStmt, 16, track.styles.joined(separator: "; "))
                Self.bindText(insFtsStmt, 17, track.filePath)
                Self.bindText(insFtsStmt, 18, customValuesJoined)
                Self.bindText(insFtsStmt, 19, track.orchestra ?? "")
                Self.bindText(insFtsStmt, 20, track.grouping ?? "")
                guard sqlite3_step(insFtsStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError("FTS5 insert failed: \(Self.errorMessage(handle))")
                }
            }
            // Version 1.0 knows nothing of this index. A song it removed left its lyrics here, and a new song can get its number.
            var lastLyricsRow: Int64 = 0
            if searchRows.contains(where: { !$0.isKnown }) {
                let last = try prepare("SELECT COALESCE(MAX(id), 0) FROM tracks_lyrics_fts_content;")
                defer { sqlite3_finalize(last) }
                if sqlite3_step(last) == SQLITE_ROW { lastLyricsRow = sqlite3_column_int64(last, 0) }
            }
            for row in searchRows where !row.keepsLyrics {
                let track = row.track
                if row.isKnown || row.rowID <= lastLyricsRow {
                    sqlite3_reset(delLyricsFtsStmt)
                    sqlite3_clear_bindings(delLyricsFtsStmt)
                    sqlite3_bind_int64(delLyricsFtsStmt, 1, row.rowID)
                    guard sqlite3_step(delLyricsFtsStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
                let pLyric = track.lyricsPlain?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let sLyric = track.lyricsSyncedLRC?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !pLyric.isEmpty || !sLyric.isEmpty {
                    let combinedLyrics = pLyric.isEmpty ? sLyric : (sLyric.isEmpty ? pLyric : "\(pLyric)\n\(sLyric)")
                    sqlite3_reset(insLyricsFtsStmt)
                    sqlite3_clear_bindings(insLyricsFtsStmt)
                    sqlite3_bind_int64(insLyricsFtsStmt, 1, row.rowID)
                    Self.bindText(insLyricsFtsStmt, 2, track.id.uuidString)
                    Self.bindText(insLyricsFtsStmt, 3, combinedLyrics)
                    guard sqlite3_step(insLyricsFtsStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError("Lyrics FTS5 insert failed: \(Self.errorMessage(handle))")
                    }
                }
            }

            try moveMarks(moves)
            try Self.applyLibraryStatsDelta(statsDelta, handle: handle)
        }

        if tracks.count >= 500 {
            // The songs are saved by now, and this only tidies the search index. On a full disk it failed, and whoever called
            // took the files back for songs that are in the library.
            let tidy = "INSERT INTO tracks_fts(tracks_fts, rank) VALUES('merge', 1000);"
            if sqlite3_get_autocommit(handle) == 0 { try execute(tidy) } else { try? execute(tidy) }
        }
    }

    private static func insertMultiValues(
        trackID: String,
        field: String,
        values: [String],
        stmt: OpaquePointer,
        handle: OpaquePointer
    ) throws {
        guard !values.isEmpty else { return }
        for val in values where !val.isEmpty {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            bindText(stmt, 1, trackID)
            bindText(stmt, 2, field)
            bindText(stmt, 3, val)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
        }
    }

    public func deleteTrack(id: UUID, originDeviceID: String = "local") throws {
        try deleteTracks(ids: [id], originDeviceID: originDeviceID)
    }

    public func deleteTracks(ids: [UUID], originDeviceID: String = "local") throws {
        try deleteTracks(ids: ids, originDeviceID: originDeviceID, joinsTransaction: false)
    }

    /// With `joinsTransaction` the caller's transaction also undoes this when something fails.
    internal func deleteTracks(ids: [UUID], originDeviceID: String, joinsTransaction: Bool) throws {
        guard !ids.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction(joins: joinsTransaction) {
            let findStmt = try prepare("""
            SELECT rowid, duration_seconds, cue_start_seconds, cue_end_seconds, file_size,
                   is_hires, is_lossless, format, sample_rate, bit_depth, is_offline, is_corrupt,
                   album, is_compilation, album_artist_display, artists_json, genres_json
            FROM tracks WHERE id = ?;
            """)
            defer { sqlite3_finalize(findStmt) }
            let delFtsStmt = try prepare("DELETE FROM tracks_fts WHERE rowid = ?;")
            defer { sqlite3_finalize(delFtsStmt) }
            let delLyricsFtsStmt = try prepare("DELETE FROM tracks_lyrics_fts WHERE rowid = ?;")
            defer { sqlite3_finalize(delLyricsFtsStmt) }
            let delPlaylistTrackStmt = try prepare("DELETE FROM manual_playlist_tracks WHERE track_id = ?;")
            defer { sqlite3_finalize(delPlaylistTrackStmt) }
            let delTrackStmt = try prepare("DELETE FROM tracks WHERE id = ?;")
            defer { sqlite3_finalize(delTrackStmt) }
            let insChangeLogStmt = try prepare("""
            INSERT INTO change_log (entity_type, entity_id, op, payload_json, origin_device_id, updated_at)
            VALUES (?, ?, ?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(insChangeLogStmt) }
            let nowEpoch = Date().timeIntervalSince1970

            var statsDelta = LibraryStatsDelta()
            var searchRows: [Int64] = []

            for id in ids {
                let idStr = id.uuidString
                sqlite3_reset(findStmt)
                sqlite3_clear_bindings(findStmt)
                Self.bindText(findStmt, 1, idStr)
                if sqlite3_step(findStmt) == SQLITE_ROW {
                    let rowID = sqlite3_column_int64(findStmt, 0)
                    statsDelta.recordSQLRow(findStmt, startCol: 1, sign: -1)
                    sqlite3_reset(findStmt)
                    searchRows.append(rowID)
                }

                sqlite3_reset(delPlaylistTrackStmt)
                sqlite3_clear_bindings(delPlaylistTrackStmt)
                Self.bindText(delPlaylistTrackStmt, 1, idStr)
                guard sqlite3_step(delPlaylistTrackStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }

                sqlite3_reset(delTrackStmt)
                sqlite3_clear_bindings(delTrackStmt)
                Self.bindText(delTrackStmt, 1, idStr)
                guard sqlite3_step(delTrackStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }

                sqlite3_reset(insChangeLogStmt)
                sqlite3_clear_bindings(insChangeLogStmt)
                Self.bindText(insChangeLogStmt, 1, ChangeLogEntityType.track.rawValue)
                Self.bindText(insChangeLogStmt, 2, idStr)
                Self.bindText(insChangeLogStmt, 3, ChangeLogOperation.delete.rawValue)
                Self.bindText(insChangeLogStmt, 4, "{}")
                Self.bindText(insChangeLogStmt, 5, originDeviceID)
                sqlite3_bind_double(insChangeLogStmt, 6, nowEpoch)
                guard sqlite3_step(insChangeLogStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }

            // Each search index in one go, as in `upsertTracks`.
            for stmt in [delFtsStmt, delLyricsFtsStmt] {
                for rowID in searchRows {
                    sqlite3_reset(stmt)
                    sqlite3_bind_int64(stmt, 1, rowID)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }

            try Self.applyLibraryStatsDelta(statsDelta, handle: handle)
        }
    }

    /// Bookmarks and practice loops know their song by its ID and by its file, so they go along when the file has a new place.
    /// Otherwise the next song in the old place would show them, and a song that is scanned in anew would not.
    internal func moveMarks(_ moves: [MovedMarks]) throws {
        guard !moves.isEmpty else { return }
        let handle = try requireHandle()
        for table in ["track_bookmarks", "track_practice_loops"] {
            let stmt = try prepare("""
            UPDATE \(table) SET track_path = ?, cue_sheet_path = ?
            WHERE track_path = ? AND cue_sheet_path IS ?
              AND (track_id = ? OR NOT EXISTS (SELECT 1 FROM tracks t WHERE t.id = track_id));
            """)
            defer { sqlite3_finalize(stmt) }
            for move in moves {
                sqlite3_reset(stmt)
                Self.bindText(stmt, 1, move.newPath)
                Self.bindOptionalText(stmt, 2, move.newSheet)
                Self.bindText(stmt, 3, move.oldPath)
                Self.bindOptionalText(stmt, 4, move.oldSheet)
                Self.bindText(stmt, 5, move.trackID)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }
            }
        }
    }

    internal struct MovedMarks {
        let trackID: String, oldPath: String, oldSheet: String?, newPath: String, newSheet: String?
    }

    /// Removes rows that another row for the same audio file now stands for (old ID → remaining ID).
    /// Playlist entries, listening history, notes, linked editions and saved queues move to the remaining row. Bookmarks
    /// and practice loops do too, except those of a whole file that is now cut into songs: their times count from its start.
    public func replaceTracks(_ replacements: [UUID: UUID], originDeviceID: String = "local") throws {
        guard !replacements.isEmpty else { return }
        let handle = try requireHandle()
        // Transactions inside each other made this take minutes for the songs of a whole drive.
        try withTransaction(joins: true) {
            let playlistStmt = try prepare("SELECT DISTINCT playlist_id FROM manual_playlist_tracks WHERE track_id = ?;")
            defer { sqlite3_finalize(playlistStmt) }
            var playlistIDs = Set<UUID>()
            for oldID in replacements.keys {
                sqlite3_reset(playlistStmt)
                sqlite3_clear_bindings(playlistStmt)
                Self.bindText(playlistStmt, 1, oldID.uuidString)
                while sqlite3_step(playlistStmt) == SQLITE_ROW {
                    if let id = UUID(uuidString: Self.columnString(playlistStmt, 0)) {
                        playlistIDs.insert(id)
                    }
                }
            }
            for id in playlistIDs {
                guard var playlist = try fetchManualPlaylist(id: id) else { continue }
                playlist.trackIDs = playlist.trackIDs.map { replacements[$0] ?? $0 }
                playlist.dateModified = Date()
                try upsertManualPlaylist(playlist, originDeviceID: originDeviceID)
            }

            for queue in try fetchSavedQueues() where queue.trackIDs.contains(where: { replacements[$0] != nil }) {
                var queue = queue
                queue.trackIDs = queue.trackIDs.map { replacements[$0] ?? $0 }
                try upsertSavedQueue(queue)
            }

            for table in ["play_history", "play_events", "track_marginalia", "vault_integrity_ledger", "physical_edition_links"] {
                // An edition may already be linked to the remaining row.
                let updStmt = try prepare("UPDATE OR REPLACE \(table) SET track_id = ? WHERE track_id = ?;")
                defer { sqlite3_finalize(updStmt) }
                for (oldID, newID) in replacements {
                    sqlite3_reset(updStmt)
                    sqlite3_clear_bindings(updStmt)
                    Self.bindText(updStmt, 1, newID.uuidString)
                    Self.bindText(updStmt, 2, oldID.uuidString)
                    guard sqlite3_step(updStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }

            for table in ["track_bookmarks", "track_practice_loops"] {
                let updStmt = try prepare("""
                UPDATE \(table) SET track_id = n.id, track_path = n.file_path, cue_sheet_path = n.cue_sheet_path
                FROM tracks n WHERE track_id = ? AND n.id = ? AND n.cue_track_number IS \(table).cue_track_number;
                """)
                defer { sqlite3_finalize(updStmt) }
                for (oldID, newID) in replacements {
                    sqlite3_reset(updStmt)
                    Self.bindText(updStmt, 1, oldID.uuidString)
                    Self.bindText(updStmt, 2, newID.uuidString)
                    guard sqlite3_step(updStmt) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }
                }
            }

            try deleteTracks(ids: Array(replacements.keys), originDeviceID: originDeviceID, joinsTransaction: true)
        }
    }

    /// Like `replaceTracks`, for two rows that both stood for the same song: what the user did with either of them counts.
    /// A song that was rated or played itself does not get the rating, plays and edits of another one that only had the same
    /// file name.
    public func mergeTracks(_ replacements: [UUID: UUID]) throws {
        var replacements = replacements.filter { $0.key != $0.value }
        guard !replacements.isEmpty else { return }
        // Three rows for one file: each goes to the one that stays in the end.
        for (gone, kept) in replacements {
            var last = kept, steps = 0
            while let next = replacements[last], next != gone, steps < 100 { (last, steps) = (next, steps + 1) }
            replacements[gone] = last
        }
        // Rows that go into each other in a circle would all be deleted. They stay.
        replacements = replacements.filter { replacements[$0.value] == nil }
        try withTransaction {
            var kept: [UUID: Track] = [:]
            for (goneID, keptID) in replacements {
                guard let gone = try fetchTrack(id: goneID), let stored = try fetchTrack(id: keptID) else { continue }
                var track = kept[keptID] ?? stored
                if stored.isUsedAndAnotherSong(than: gone) {
                    kept[keptID] = track
                    continue
                }
                track.dateAdded = min(track.dateAdded, gone.dateAdded)
                track.playCount += gone.playCount
                track.playCountSyncedBaseline += gone.playCountSyncedBaseline
                track.skipCount += gone.skipCount
                track.lastPlayed = [track.lastPlayed, gone.lastPlayed].compactMap { $0 }.max()
                let ratingDate = track.ratingUpdatedAt ?? .distantPast, goneRatingDate = gone.ratingUpdatedAt ?? .distantPast
                if goneRatingDate > ratingDate || (track.rating == 0 && track.ratingUpdatedAt == nil) {
                    (track.rating, track.ratingUpdatedAt) = (gone.rating, gone.ratingUpdatedAt)
                }
                let heartDate = track.lovedUpdatedAt ?? .distantPast, goneHeartDate = gone.lovedUpdatedAt ?? .distantPast
                if goneHeartDate > heartDate || (!track.isLoved && track.lovedUpdatedAt == nil) {
                    (track.isLoved, track.lovedUpdatedAt) = (gone.isLoved, gone.lovedUpdatedAt)
                }
                track.isSkippedInAutomation = track.isSkippedInAutomation || gone.isSkippedInAutomation
                track.resumePositionSeconds = track.resumePositionSeconds ?? gone.resumePositionSeconds
                if track.userEditedFields.isEmpty, !gone.userEditedFields.isEmpty {
                    track.copyUserEdits(from: gone)
                    track.userEditedFields = gone.userEditedFields
                }
                // A file without tags has its names only from the player it was imported from.
                if gone.fileSize == 0 || gone.fileSize == track.fileSize { track.fillEmptyNames(from: gone) }
                kept[keptID] = track
            }
            try upsertTracks(Array(kept.values), originDeviceID: "local", joinsTransaction: true)
            try replaceTracks(replacements.filter { kept[$0.value] != nil })
        }
    }

    /// After a folder got a new name or place: a row that stood for the same file before, such as the one of a song deleted
    /// there earlier, goes into the row of the song that is there now. Returns the rows that are gone.
    @discardableResult
    public func mergeRowsOfSameSongs(in folder: String, sourceID: UUID, keepingOldest: Bool = false) throws -> Set<UUID> {
        let dir = Self.normalizeDirectoryPrefix(folder)
        let isOlder = "(t.date_added < o.date_added OR (t.date_added = o.date_added AND t.id < o.id))"
        let stays = keepingOldest ? isOlder : "(t.is_offline < o.is_offline OR (t.is_offline = o.is_offline AND \(isOlder)))"
        let stmt = try prepare("""
        SELECT o.id, t.id
        FROM tracks t JOIN tracks o ON o.file_path = t.file_path AND o.id != t.id
            AND o.cue_track_number IS t.cue_track_number AND o.cue_sheet_path IS t.cue_sheet_path
        WHERE t.source_id = ? AND t.file_path >= ? AND t.file_path < ?
            AND \(stays);
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, sourceID.uuidString)
        Self.bindText(stmt, 2, dir == "/" ? "/" : dir + "/")
        Self.bindText(stmt, 3, dir == "/" ? "0" : dir + "0")
        var replacements: [UUID: UUID] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let gone = UUID(uuidString: Self.columnString(stmt, 0)), let kept = UUID(uuidString: Self.columnString(stmt, 1)) else { continue }
            replacements[gone] = kept
        }
        try mergeTracks(replacements)
        return Set(replacements.keys)
    }

    // MARK: - Track Queries

    public func fetchTrack(id: UUID) throws -> Track? {
        let stmt = try prepare("SELECT \(Self.trackSelectColumnsSQL) FROM tracks t WHERE t.id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readTrack(from: stmt)
    }

    public func fetchTrack(filePath: String) throws -> Track? {
        let stmt = try prepare("SELECT \(Self.trackSelectColumnsSQL) FROM tracks t WHERE t.file_path = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, filePath)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readTrack(from: stmt)
    }

    /// Resolves a track by file path with exact multi-track CUE identity matching when `cueSheetPath` / `cueTrackNumber` are present (B5).
    /// Prevents shared-image CUE bookmarks from resolving to an arbitrary track when track UUIDs change after rescan.
    public func fetchTrack(filePath: String, cueSheetPath: String?, cueTrackNumber: Int?) throws -> Track? {
        if let cueSheetPath, let cueTrackNumber {
            let stmt = try prepare("""
            SELECT \(Self.trackSelectColumnsSQL)
            FROM tracks t
            WHERE t.file_path = ? AND t.cue_sheet_path = ? AND t.cue_track_number = ?
            LIMIT 1;
            """)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, filePath)
            Self.bindText(stmt, 2, cueSheetPath)
            sqlite3_bind_int(stmt, 3, Int32(clamping: cueTrackNumber))
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Self.readTrack(from: stmt)
            }
            return nil
        }
        if let cueTrackNumber {
            let stmt = try prepare("""
            SELECT \(Self.trackSelectColumnsSQL)
            FROM tracks t
            WHERE t.file_path = ? AND t.cue_track_number = ?
            LIMIT 1;
            """)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, filePath)
            sqlite3_bind_int(stmt, 2, Int32(clamping: cueTrackNumber))
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Self.readTrack(from: stmt)
            }
            return nil
        }
        let nonCueStmt = try prepare("""
        SELECT \(Self.trackSelectColumnsSQL)
        FROM tracks t
        WHERE t.file_path = ? AND t.cue_sheet_path IS NULL AND t.cue_track_number IS NULL
        LIMIT 1;
        """)
        defer { sqlite3_finalize(nonCueStmt) }
        Self.bindText(nonCueStmt, 1, filePath)
        if sqlite3_step(nonCueStmt) == SQLITE_ROW {
            return Self.readTrack(from: nonCueStmt)
        }
        return try fetchTrack(filePath: filePath)
    }

    /// Fetches all tracks belonging to the canonical album of `album` (stripping trailing disc suffixes like "(Disc 1)",
    /// normalizing Unicode NFC/NFD, and applying full Unicode case-folding so e.g. "été" matches "Été (Disc 2)", B1).
    public func fetchTracks(matchingAlbum album: String) throws -> [Track] {
        let (baseAlbum, _) = AlbumGrouper.stripDiscSuffix(from: album)
        let cleaned = baseAlbum.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let targetNorm = AlbumGrouper.normalizeGroupingToken(cleaned)

        // 1. Scan DISTINCT album titles (tiny compared to full track rows) and match with Swift's full Unicode
        //    NFC + case-folding + disc-suffix canonicalizer so non-ASCII case differences never split albums.
        let distinctStmt = try prepare("SELECT DISTINCT album COLLATE BINARY FROM tracks WHERE album != '';")
        defer { sqlite3_finalize(distinctStmt) }
        var matchingRawAlbums: [String] = []
        while sqlite3_step(distinctStmt) == SQLITE_ROW {
            guard let cStr = sqlite3_column_text(distinctStmt, 0) else { continue }
            let rawAlbum = String(cString: cStr)
            let (candBase, _) = AlbumGrouper.stripDiscSuffix(from: rawAlbum)
            if AlbumGrouper.normalizeGroupingToken(candBase) == targetNorm {
                matchingRawAlbums.append(rawAlbum)
            }
        }
        guard !matchingRawAlbums.isEmpty else { return [] }

        // 2. Fetch full Track rows for all matching raw album strings in chunked IN clauses.
        //    The first two conditions change nothing in the result. They let SQLite use the index of the albums.
        var results: [Track] = []
        let chunkSize = 400
        var offset = 0
        while offset < matchingRawAlbums.count {
            let chunk = Array(matchingRawAlbums[offset..<min(offset + chunkSize, matchingRawAlbums.count)])
            let placeholders = (1...chunk.count).map { "?\($0)" }.joined(separator: ",")
            let sql = """
            SELECT \(Self.trackSelectColumnsSQL)
            FROM tracks t
            WHERE t.is_offline IN (0, 1) AND t.album COLLATE NOCASE IN (\(placeholders)) AND t.album IN (\(placeholders))
            ORDER BY COALESCE(t.disc_number, 1) ASC, COALESCE(t.track_number, 0) ASC, t.title COLLATE NOCASE ASC, t.rowid ASC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for (idx, rawAlbum) in chunk.enumerated() {
                Self.bindText(stmt, Int32(idx + 1), rawAlbum)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(Self.readTrack(from: stmt))
            }
            offset += chunkSize
        }
        return results
    }

    /// Returns all track rows matching `filePath` (e.g., all CUE virtual tracks sharing an image file).
    public func fetchTracks(filePath: String) throws -> [Track] {
        // A scan asks this for each new file. The short question is answered five times faster than the long one.
        let known = try prepare("SELECT 1 FROM tracks WHERE file_path = ? LIMIT 1;")
        defer { sqlite3_finalize(known) }
        Self.bindText(known, 1, filePath)
        guard sqlite3_step(known) != SQLITE_DONE else { return [] }

        let stmt = try prepare("""
        SELECT \(Self.trackSelectColumnsSQL)
        FROM tracks t
        WHERE t.file_path = ?
        ORDER BY COALESCE(t.cue_track_number, 0) ASC, t.id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, filePath)
        var results: [Track] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(Self.readTrack(from: stmt))
        }
        return results
    }

    /// Songs marked as away in a folder, whose path is written the way the library has it.
    public func fetchOfflineTracks(in folder: String) throws -> [Track] {
        let dir = Self.normalizeDirectoryPrefix(folder)
        let stmt = try prepare("SELECT id FROM tracks WHERE file_path >= ? AND file_path < ? AND is_offline = 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, dir == "/" ? "/" : dir + "/")
        Self.bindText(stmt, 2, dir == "/" ? "0" : dir + "0")
        var ids: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = UUID(uuidString: Self.columnString(stmt, 0)) { ids.append(id) }
        }
        return try fetchTracks(ids: ids, includeBlobs: true)
    }

    /// Songs added since `date` that nobody has rated, loved or played yet, with files of one of these sizes.
    /// The plus signs keep SQLite with the index of the date. It took the one of the hearts, which is nearly the whole library.
    public func fetchUntouchedTracks(addedSince date: Date, fileSizes: Set<Int64>) throws -> [Track] {
        let stmt = try prepare("""
        SELECT id, file_size FROM tracks
        WHERE date_added >= ? AND +is_offline = 0 AND +play_count = 0 AND +rating = 0 AND +is_loved = 0;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
        var ids: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if fileSizes.contains(Self.columnInt64(stmt, 1)), let id = UUID(uuidString: Self.columnString(stmt, 0)) { ids.append(id) }
        }
        return try fetchTracks(ids: ids)
    }

    /// Songs whose file had this size and time when it was last read. A file that is moved keeps both.
    public func fetchTracks(fileSize: Int64, modified: Date) throws -> [Track] {
        guard fileSize > 0 else { return [] }
        let stmt = try prepare("""
        SELECT id FROM tracks
        WHERE rowid IN (SELECT rowid FROM tracks WHERE file_size = ?) AND ABS(date_modified - ?) < 1;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, fileSize)
        sqlite3_bind_double(stmt, 2, modified.timeIntervalSince1970)
        var ids: [UUID] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = UUID(uuidString: Self.columnString(stmt, 0)) { ids.append(id) }
        }
        return try fetchTracks(ids: ids, includeBlobs: true)
    }

    /// Like `fetchTracks(filePath:)`, but also finds rows that stored the file name with other letter case
    /// or another accent form. Only looks inside the file's folder, so the path index stays in use.
    public func fetchTracks(canonicalFilePath filePath: String) throws -> [Track] {
        let exact = try fetchTracks(filePath: filePath)
        guard exact.isEmpty else { return exact }

        let targetKey = CanonicalPath.key(filePath)
        let folder = (filePath as NSString).deletingLastPathComponent
        var matchedIDs: [UUID] = []
        var seenIDs = Set<UUID>()
        if Self.mayHaveMixedUnicodeNormalization(folder) {
            let prefixes = Self.canonicalMixedUnicodeRangePrefixes(folder, expandPrivate: true)
            let stmt = try prepare("SELECT id, file_path FROM tracks WHERE file_path >= ? AND file_path <= ?;")
            defer { sqlite3_finalize(stmt) }
            for prefix in prefixes {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, prefix)
                Self.bindText(stmt, 2, prefix + "\u{10FFFF}")
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if CanonicalPath.key(Self.columnString(stmt, 1)) == targetKey,
                       let id = UUID(uuidString: Self.columnString(stmt, 0)),
                       seenIDs.insert(id).inserted {
                        matchedIDs.append(id)
                    }
                }
            }
        } else {
            let forms = Self.canonicalPrefixForms(folder).map { $0.hasSuffix("/") ? $0 : $0 + "/" }
            let stmt = try prepare("SELECT id, file_path FROM tracks WHERE file_path >= ? AND file_path < ?;")
            defer { sqlite3_finalize(stmt) }
            for form in forms {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, form)
                Self.bindText(stmt, 2, String(form.dropLast()) + "0")
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if CanonicalPath.key(Self.columnString(stmt, 1)) == targetKey,
                       let id = UUID(uuidString: Self.columnString(stmt, 0)),
                       seenIDs.insert(id).inserted {
                        matchedIDs.append(id)
                    }
                }
            }
        }
        return try fetchTracks(ids: matchedIDs, includeBlobs: true)
    }

    /// Updates only the file hash and audio fingerprint, so a long duplicate scan keeps ratings, plays and
    /// tag edits made while it ran.
    public func updateContentIdentifiers(of tracks: [Track]) throws {
        guard !tracks.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("UPDATE tracks SET file_hash = ?, audio_fingerprint = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            for track in tracks {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindOptionalText(stmt, 1, track.fileHash)
                Self.bindOptionalText(stmt, 2, track.audioFingerprint)
                Self.bindText(stmt, 3, track.id.uuidString)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    /// Updates ONLY the `waveform_blob` column for `trackID` so late waveform scans never overwrite user ratings/tags.
    public func updateWaveform(trackID: UUID, peaks: Data) throws {
        let handle = try requireHandle()
        let stmt = try prepare("UPDATE tracks SET waveform_blob = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindBlob(stmt, 1, peaks)
        Self.bindText(stmt, 2, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Updates ONLY the `waveform_blob` column for `trackID` from an array of normalized waveform peak floats.
    public func updateWaveform(trackID: UUID, peaks: [Float]) throws {
        try updateWaveform(trackID: trackID, peaks: Self.encodeWaveform(peaks) ?? Data())
    }

    /// Fetches the waveform peak array for a single track directly from `waveform_blob`.
    public func fetchWaveform(trackID: UUID) throws -> [Float] {
        let stmt = try prepare("SELECT waveform_blob FROM tracks WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return [] }
        return Self.decodeWaveform(Self.columnData(stmt, 0))
    }

    /// Fetches plain and synced LRC lyrics for a single track directly from SQLite.
    public func fetchLyrics(trackID: UUID) throws -> (plain: String?, syncedLRC: String?) {
        let stmt = try prepare("SELECT lyrics_plain, lyrics_synced_lrc FROM tracks WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (nil, nil) }
        return (Self.columnOptionalString(stmt, 0), Self.columnOptionalString(stmt, 1))
    }

    /// Updates ONLY `lyrics_plain` and `lyrics_synced_lrc` for `trackID` (allowing explicit clearing with `nil`).
    public func updateLyrics(trackID: UUID, plain: String?, syncedLRC: String?) throws {
        let handle = try requireHandle()
        let now = Date()
        try withTransaction {
            let findRow = try prepare("SELECT rowid FROM tracks WHERE id = ? LIMIT 1;")
            defer { sqlite3_finalize(findRow) }
            Self.bindText(findRow, 1, trackID.uuidString)
            let rowID: Int64? = sqlite3_step(findRow) == SQLITE_ROW ? sqlite3_column_int64(findRow, 0) : nil

            let stmt = try prepare("UPDATE tracks SET lyrics_plain = ?, lyrics_synced_lrc = ?, tags_updated_at = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            Self.bindOptionalText(stmt, 1, plain)
            Self.bindOptionalText(stmt, 2, syncedLRC)
            sqlite3_bind_double(stmt, 3, now.timeIntervalSince1970)
            Self.bindText(stmt, 4, trackID.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            if let rowID {
                let delLyrics = try prepare("DELETE FROM tracks_lyrics_fts WHERE rowid = ?;")
                defer { sqlite3_finalize(delLyrics) }
                sqlite3_bind_int64(delLyrics, 1, rowID)
                guard sqlite3_step(delLyrics) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }

                let p = plain?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let s = syncedLRC?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !p.isEmpty || !s.isEmpty {
                    let combined = p.isEmpty ? s : (s.isEmpty ? p : "\(p)\n\(s)")
                    let insLyrics = try prepare("INSERT INTO tracks_lyrics_fts (rowid, track_id, lyrics_text) VALUES (?, ?, ?);")
                    defer { sqlite3_finalize(insLyrics) }
                    sqlite3_bind_int64(insLyrics, 1, rowID)
                    Self.bindText(insLyrics, 2, trackID.uuidString)
                    Self.bindText(insLyrics, 3, combined)
                    guard sqlite3_step(insLyrics) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }

            try Self.insertChangeLogRow(
                handle: handle,
                entityType: .track,
                entityID: trackID.uuidString,
                op: .tagEdit,
                payloadJSON: "{\"fields\":[\"lyrics\"]}",
                originDeviceID: "local",
                updatedAt: now
            )
        }
    }

    /// Single-query scan manifest for a source, keyed by `file_path`, for fast incremental rescans.
    public func fetchScanManifest(sourceID: UUID) throws -> [String: [TrackScanFingerprint]] {
        try fetchScanManifest(sourceID: sourceID, comparison: "=")
    }

    /// The same for the songs of all other music folders and those of none.
    public func fetchScanManifest(outside sourceID: UUID) throws -> [String: [TrackScanFingerprint]] {
        try fetchScanManifest(sourceID: sourceID, comparison: "IS NOT")
    }

    /// The same for the songs of no music folder, as an import from another player leaves them until their folder is added.
    public func fetchScanManifestOfNoSource() throws -> [String: [TrackScanFingerprint]] {
        try fetchScanManifest(sourceID: nil, comparison: "IS")
    }

    /// The files of the songs of a music folder that are not marked as away, a part at a time, so that whatever else is asked of
    /// the library goes in between. Goes on after `rowID`; `last` is nil at the end.
    public func fetchPathsOfSongsThere(sourceID: UUID, after rowID: Int64 = 0, limit: Int = 5_000) throws -> (paths: [String], last: Int64?) {
        let stmt = try prepare("""
        SELECT rowid, file_path FROM tracks
        WHERE source_id = ? AND is_offline = 0 AND rowid > ?
        ORDER BY rowid LIMIT ?;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, sourceID.uuidString)
        sqlite3_bind_int64(stmt, 2, rowID)
        sqlite3_bind_int64(stmt, 3, Int64(limit))
        var paths: [String] = []
        var last: Int64?
        while sqlite3_step(stmt) == SQLITE_ROW {
            last = Self.columnInt64(stmt, 0)
            paths.append(Self.columnString(stmt, 1))
        }
        return (paths, last)
    }

    /// How many songs belong to no music folder.
    public func countTracksOfNoSource() throws -> Int {
        let stmt = try prepare("SELECT COUNT(*) FROM tracks WHERE source_id IS NULL;")
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    private func fetchScanManifest(sourceID: UUID?, comparison: String) throws -> [String: [TrackScanFingerprint]] {
        let stmt = try prepare("""
        SELECT id, file_path, file_size, date_modified, cue_sheet_path, cue_track_number, is_offline, source_id, legacy_metadata_guard,
               duration_seconds <= 0 AND is_corrupt = 0,
               title, artists_json, album
        FROM tracks
        WHERE source_id \(comparison) ?;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindOptionalText(stmt, 1, sourceID?.uuidString)

        var manifest: [String: [TrackScanFingerprint]] = [:]
        manifest.reserveCapacity(try fetchTrackCount())
        // Only songs cut from one file share a path. Sorting those few is much cheaper than sorting the library.
        var sharedPaths = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: Self.columnString(stmt, 0)) else { continue }
            let filePath = Self.columnString(stmt, 1)
            var unusualText: [String] = []
            if Self.hasTwoLatin1Signs(stmt, 10) || Self.hasTwoLatin1Signs(stmt, 11) || Self.hasTwoLatin1Signs(stmt, 12) {
                unusualText = "\(Self.columnString(stmt, 10))\n\(Self.columnString(stmt, 12))".components(separatedBy: "\n")
                    + ((try? JSONDecoder().decodeStored([String].self, from: Data(Self.columnString(stmt, 11).utf8))) ?? [])
            }
            let fp = TrackScanFingerprint(
                id: id,
                filePath: filePath,
                fileSize: Self.columnInt64(stmt, 2),
                dateModified: Self.columnDate(stmt, 3),
                cueSheetPath: Self.columnOptionalString(stmt, 4),
                cueTrackNumber: Self.columnOptionalInt(stmt, 5),
                isOffline: Self.columnBool(stmt, 6),
                sourceID: UUID(uuidString: Self.columnString(stmt, 7)),
                hasLegacyMetadataGuard: Self.columnBool(stmt, 8),
                hasNoLength: Self.columnBool(stmt, 9),
                unusualText: unusualText
            )
            manifest[filePath, default: []].append(fp)
            if fp.cueTrackNumber != nil || fp.cueSheetPath != nil { sharedPaths.insert(filePath) }
        }
        for path in sharedPaths {
            manifest[path]?.sort { ($0.cueTrackNumber ?? 0) < ($1.cueTrackNumber ?? 0) }
        }
        return manifest
    }

    /// True when the text in a column has two neighbours between U+0080 and U+00FF, as text read in the wrong alphabet does.
    /// Such a sign is C2 or C3 and one more byte in UTF-8.
    private static func hasTwoLatin1Signs(_ stmt: OpaquePointer, _ column: Int32) -> Bool {
        guard let text = sqlite3_column_text(stmt, column) else { return false }
        var place = 0, afterSign = -1
        while text[place] != 0 {
            if text[place] == 0xC2 || text[place] == 0xC3, text[place + 1] != 0 {
                if afterSign == place { return true }
                place += 2
                afterSign = place
            } else {
                place += 1
            }
        }
        return false
    }

    /// Rebuilds the FTS5 index cleanly from `tracks` so `tracks_fts.rowid` stays synchronized with `tracks.rowid`.
    public func rebuildFTSIndex() throws {
        let handle = try requireHandle()
        try withTransaction {
            try Self.recreateAndRepopulateFTS(handle)
            try Self.executeRaw(handle, sql: "INSERT INTO tracks_fts(tracks_fts) VALUES('optimize');")
        }
        // Only makes later queries faster. The index is saved by now, so this is no reason to call the work failed.
        try? Self.executeRaw(handle, sql: "ANALYZE;")
    }

    public func fetchTracks(ids: [UUID], includeBlobs: Bool = false) throws -> [Track] {
        guard !ids.isEmpty else { return [] }
        var byID: [UUID: Track] = [:]
        byID.reserveCapacity(ids.count)

        let selectCols = includeBlobs ? Self.trackSelectColumnsSQL : Self.trackListSelectColumnsSQL

        // Chunk in batches of 500 to stay safely below SQLite's variable limit
        let chunkSize = 500
        var idx = 0
        while idx < ids.count {
            let end = min(idx + chunkSize, ids.count)
            let chunk = Array(ids[idx..<end])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let stmt = try prepare("SELECT \(selectCols) FROM tracks t WHERE t.id IN (\(placeholders));")
            defer { sqlite3_finalize(stmt) }
            for (i, id) in chunk.enumerated() {
                Self.bindText(stmt, Int32(i + 1), id.uuidString)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let track = Self.readTrack(from: stmt, hasOmittedBlobs: !includeBlobs)
                byID[track.id] = track
            }
            idx = end
        }

        // Preserve requested order
        return ids.compactMap { byID[$0] }
    }

    public func fetchAllTracks(
        sort: TrackSortSpec = TrackSortSpec(),
        limit: Int? = nil,
        offset: Int = 0
    ) throws -> [Track] {
        var sql = "SELECT \(Self.trackListSelectColumnsSQL) FROM tracks t ORDER BY \(Self.orderByClause(for: sort))"
        if let limit {
            sql += " LIMIT \(max(0, limit)) OFFSET \(max(0, offset))"
        }
        sql += ";"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var results: [Track] = []
        // A song takes over a kilobyte, so moving the list each time it grows costs more than counting first.
        results.reserveCapacity(min(max(0, limit ?? .max), try fetchTrackCount()))
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(Self.readTrack(from: stmt, hasOmittedBlobs: true))
        }
        return results
    }

    /// Targeted query returning only online, non-corrupt tracks missing ReplayGain metadata
    /// so background loudness scanning never loads a 50k-track library into memory.
    public func fetchTracksMissingReplayGain(limit: Int? = nil) throws -> [Track] {
        var sql = """
        SELECT \(Self.trackListSelectColumnsSQL)
        FROM tracks t
        WHERE t.replaygain_track_db IS NULL
          AND t.is_offline = 0
          AND t.is_corrupt = 0
        ORDER BY t.date_added DESC
        """
        if let limit, limit > 0 {
            sql += " LIMIT \(limit)"
        }
        sql += ";"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var results: [Track] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(Self.readTrack(from: stmt, hasOmittedBlobs: true))
        }
        return results
    }

    /// How many songs `fetchTracksMissingReplayGain` would return, without reading them.
    public func countTracksMissingReplayGain() throws -> Int {
        let stmt = try prepare("""
        SELECT COUNT(*) FROM tracks
        WHERE replaygain_track_db IS NULL AND is_offline = 0 AND is_corrupt = 0;
        """)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Self.columnInt(stmt, 0)
    }

    /// Targeted query returning only tracks whose local play count exceeds the synced baseline
    /// so incremental delta sync never loads all 50k tracks into RAM.
    public func fetchTracksWithPendingPlayCountDelta() throws -> [Track] {
        let sql = """
        SELECT \(Self.trackListSelectColumnsSQL)
        FROM tracks t
        WHERE t.play_count > t.play_count_synced_baseline;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var results: [Track] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(Self.readTrack(from: stmt, hasOmittedBlobs: true))
        }
        return results
    }

    public func fetchTrackCount() throws -> Int {
        let stmt = try prepare("SELECT COUNT(*) FROM tracks;")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Self.columnInt(stmt, 0)
    }

    /// Audit #1: Resolves lowercased file paths to track IDs directly in SQLite so `.m3u8` imports
    /// work accurately in virtualized mode even when `allTracks` is empty. A path that belongs to several songs, as in an
    /// album with a CUE sheet, is left out, because the path alone does not say which one is meant.
    public func fetchTrackIDsByLowercasedPaths(_ lowercasedPaths: [String]) throws -> [String: UUID] {
        let wanted = Set(lowercasedPaths.filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return [:] }
        // One pass over the index of the paths. SQLite's own LOWER leaves "Ä" as it is, so the letters are made small here. That takes
        // long, so it is done only for paths with the same digits, spaces and signs as a wanted one. No change of letters touches those.
        func withoutLetters(_ path: some Sequence<UInt8>) -> Int {
            path.reduce(0) { 0x20...0x3A ~= $1 ? $0 &* 31 &+ Int($1) : $0 }
        }
        let marks = Set(wanted.map { withoutLetters($0.utf8) })
        var rowOfPath: [String: Int64] = [:]
        var shared = Set<String>()
        let paths = try prepare("SELECT rowid, file_path FROM tracks;")
        defer { sqlite3_finalize(paths) }
        while sqlite3_step(paths) == SQLITE_ROW {
            guard let text = sqlite3_column_text(paths, 1) else { continue }
            let bytes = UnsafeBufferPointer(start: text, count: strlen(UnsafeRawPointer(text).assumingMemoryBound(to: CChar.self)))
            guard marks.contains(withoutLetters(bytes)) else { continue }
            let key = Self.columnString(paths, 1).lowercased()
            guard wanted.contains(key) else { continue }
            if rowOfPath.updateValue(sqlite3_column_int64(paths, 0), forKey: key) != nil { shared.insert(key) }
        }
        for key in shared { rowOfPath[key] = nil }

        var result: [String: UUID] = [:]
        result.reserveCapacity(rowOfPath.count)
        let ids = try prepare("SELECT id FROM tracks WHERE rowid = ?;")
        defer { sqlite3_finalize(ids) }
        for (key, row) in rowOfPath {
            sqlite3_reset(ids)
            sqlite3_bind_int64(ids, 1, row)
            if sqlite3_step(ids) == SQLITE_ROW { result[key] = UUID(uuidString: Self.columnString(ids, 0)) }
        }
        return result
    }

    /// Resolves incoming file paths against SQLite tracks using `CanonicalPath.key` (Unicode NFC +
    /// standardized path + case-folded) so merges never duplicate tracks in 10,000+ virtualized
    /// libraries or with NFD/NFC accented filenames.
    public func fetchTracksByCanonicalPaths(_ paths: [String]) throws -> [String: Track] {
        var targetKeys = Set<String>()
        targetKeys.reserveCapacity(paths.count)
        for path in paths where !path.isEmpty {
            targetKeys.insert(CanonicalPath.key(path))
        }
        guard !targetKeys.isEmpty else { return [:] }

        let stmt = try prepare("SELECT id, file_path FROM tracks;")
        defer { sqlite3_finalize(stmt) }

        var matchedIDByKey: [String: UUID] = [:]
        matchedIDByKey.reserveCapacity(min(targetKeys.count, 1024))
        while sqlite3_step(stmt) == SQLITE_ROW {
            let filePath = Self.columnString(stmt, 1)
            guard !filePath.isEmpty else { continue }
            let key = CanonicalPath.key(filePath)
            if targetKeys.contains(key),
               matchedIDByKey[key] == nil,
               let uuid = UUID(uuidString: Self.columnString(stmt, 0)) {
                matchedIDByKey[key] = uuid
                if matchedIDByKey.count == targetKeys.count {
                    break
                }
            }
        }
        guard !matchedIDByKey.isEmpty else { return [:] }

        let tracks = try fetchTracks(ids: Array(matchedIDByKey.values))
        var result: [String: Track] = [:]
        result.reserveCapacity(tracks.count)
        for track in tracks {
            let key = CanonicalPath.key(track.filePath)
            if result[key] == nil {
                result[key] = track
            }
        }
        return result
    }

    /// Queries distinct values indexed in `track_multi_values` for a given field (`artist`, `genre`, `composer`, etc.).
    public func fetchIndexedMultiValues(field: String) throws -> [String] {
        let stmt = try prepare("""
        SELECT DISTINCT value FROM track_multi_values
        WHERE field = ?
        ORDER BY value COLLATE MAC_LOCALIZED ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, field)
        var values: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let v = Self.columnString(stmt, 0)
            if !v.isEmpty { values.append(v) }
        }
        return values
    }

    // MARK: - Instant Search (FTS5 + Indexed SQL Pre-filtering + Exact Post-Verification)

    public func searchTracks(
        query: String,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        sort: TrackSortSpec = TrackSortSpec(),
        limit: Int? = nil
    ) throws -> [Track] {
        let parsed = SearchQueryParser.parse(query)
        return try searchTracks(parsedQuery: parsed, virtualTags: virtualTags, sort: sort, limit: limit)
    }

    public func searchTracks(
        parsedQuery: SearchQuery,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns,
        sort: TrackSortSpec = TrackSortSpec(),
        limit: Int? = nil,
        sourceID: UUID? = nil
    ) throws -> [Track] {
        if parsedQuery.isEmpty {
            if let sourceID {
                let stmt = try prepareCandidateStatement(
                    ftsMatch: nil,
                    hints: [],
                    sourceID: sourceID,
                    sort: sort,
                    includeOrderBy: true
                )
                defer { sqlite3_finalize(stmt) }
                let handle = try requireHandle()
                var rows: [Track] = []
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        rows.append(Self.readTrack(from: stmt, hasOmittedBlobs: true))
                        if let limit, rows.count >= limit { break }
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw SonoKeepError.databaseError("Search query step failed (code \(rc)): \(Self.errorMessage(handle))")
                    }
                }
                return rows
            }
            return try fetchAllTracks(sort: sort, limit: limit, offset: 0)
        }

        let ftsQuery = parsedQuery.containsCJKTextTerms ? nil : parsedQuery.ftsMatchQuery()
        let sqlHints = parsedQuery.sqlPrefilters()
        let likePrefilter = parsedQuery.sqlLikePrefilter()
        let sourceNameMap: [UUID: String] = parsedQuery.referencesSourcesOrFreeText ? try fetchSourceNameMap() : [:]
        let wantedTags = parsedQuery.virtualTagKeys
        let compiledVirtualTags = virtualTags
            .filter { wantedTags.contains($0.key.lowercased()) }
            .compactMap { try? VirtualTagEngine.shared.compile($0) }

        let rowCheck = SearchRowCheck(parsedQuery, sourceNames: sourceNameMap)
        let places = SearchRowCheck.Places(in: Self.trackColumnsList)

        func executeSearch(ftsMatch: String?) throws -> [Track] {
            let handle = try requireHandle()
            let stmt = try prepareCandidateStatement(
                ftsMatch: ftsMatch,
                likePrefilter: ftsMatch == nil ? likePrefilter : nil,
                hints: sqlHints,
                sourceID: sourceID,
                sourceNameMap: sourceNameMap,
                sort: sort,
                includeOrderBy: true
            )
            defer { sqlite3_finalize(stmt) }

            var matched: [Track] = []
            if let limit {
                matched.reserveCapacity(min(limit, 256))
            }

            while true {
                let stepRC = sqlite3_step(stmt)
                if stepRC == SQLITE_ROW {
                    // Most rows of a search inside words do not match. They need no whole song.
                    let isMatch = places.flatMap { rowCheck?.matches(stmt, $0) }
                    if isMatch == false { continue }
                    let track = Self.readTrack(from: stmt, hasOmittedBlobs: true)
                    if isMatch == true {
                        matched.append(track)
                        if let limit, matched.count >= limit { break }
                        continue
                    }
                    var vtags: [String: String] = [:]
                    for compiled in compiledVirtualTags {
                        vtags[compiled.key] = compiled.evaluate(for: track)
                    }
                    let srcName = track.sourceID.flatMap { sourceNameMap[$0] }
                    if parsedQuery.matches(track: track, virtualTags: vtags, sourceName: srcName) {
                        matched.append(track)
                        if let limit, matched.count >= limit {
                            break
                        }
                    }
                } else if stepRC == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("Search query step failed (code \(stepRC)): \(Self.errorMessage(handle))")
                }
            }
            return matched
        }

        if let ftsQuery {
            if let ftsResults = try? executeSearch(ftsMatch: ftsQuery) {
                if !ftsResults.isEmpty || !parsedQuery.mayMissPrefixFTS {
                    return ftsResults
                }
                // Prefix-only FTS5 returned 0 rows; fall back to SQL-prefiltered scan for
                // mid-word substring matches (e.g. "atles" -> "The Beatles") and source names.
                return try executeSearch(ftsMatch: nil)
            }
            // Graceful fallback if unusual punctuation prevented FTS5 query parsing
            return try executeSearch(ftsMatch: nil)
        }
        return try executeSearch(ftsMatch: nil)
    }

    /// Returns the set of matching track IDs for `query`, optionally scoped to `sourceID`,
    /// with full search parity including mid-word substring and source-name fallback.
    public func searchTrackIDs(
        query: SearchQuery,
        sourceID: UUID? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) throws -> Set<UUID> {
        if query.isEmpty {
            let sql = sourceID != nil ? "SELECT id FROM tracks WHERE source_id = ?;" : "SELECT id FROM tracks;"
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            if let sourceID {
                Self.bindText(stmt, 1, sourceID.uuidString)
            }
            var ids = Set<UUID>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let uuid = UUID(uuidString: Self.columnString(stmt, 0)) {
                    ids.insert(uuid)
                }
            }
            return ids
        }

        let ftsQuery = query.containsCJKTextTerms ? nil : query.ftsMatchQuery()
        let sqlHints = query.sqlPrefilters()
        let likePrefilter = query.sqlLikePrefilter()
        // H7/H8: Zero-Track-hydration single free-text SQL prefilter + exact field verification.
        // Reuses `buildSQLLikeClause` (all 18 candidate columns + NFC/NFD + source names) and verifies
        // only lightweight candidate columns with `SearchTextMatcher` for 100% parity with
        // `SearchQueryParser.matchesFreeText` (including performers, moods, styles, and custom field values,
        // without matching custom field keys or hydrating full `Track` structs).
        if case .term(.freeText(let rawNeedle, _)) = query.root,
           !query.referencesVirtualTags,
           let likePre = likePrefilter {
            let trimmed = rawNeedle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.contains(";") {
                let sourceNames = try fetchSourceNameMap()
                var binds: [(OpaquePointer, Int32) -> Void] = []
                if let likeClause = Self.buildSQLLikeClause(likePre, sourceNameMap: sourceNames, binds: &binds) {
                    var clauses = [likeClause]
                    if let sourceID {
                        clauses.append("t.source_id = ?")
                        binds.append { stmt, idx in Self.bindText(stmt, idx, sourceID.uuidString) }
                    }
                    let sql = """
                    SELECT t.id, t.title, t.artist_display, t.album, t.album_artist_display,
                           t.genre_display, t.composer_display, t.work, t.movement, t.orchestra,
                           t.comment, t.grouping, t.record_label, t.file_path, t.source_id,
                           t.conductors_json, t.performers_json, t.moods_json, t.styles_json,
                           t.custom_fields_json
                    FROM tracks t
                    WHERE \(clauses.joined(separator: " AND "));
                    """
                    let stmt = try prepare(sql)
                    defer { sqlite3_finalize(stmt) }
                    for (i, bind) in binds.enumerated() {
                        bind(stmt, Int32(i + 1))
                    }
                    let matcher = SearchTextMatcher.contains(rawNeedle)
                    let decoder = JSONDecoder()
                    var matched = Set<UUID>()
                    var steps = 0
                    while true {
                        if (steps & 0x7FF) == 0 { try Task.checkCancellation() }
                        steps += 1
                        let rc = sqlite3_step(stmt)
                        if rc == SQLITE_ROW {
                            var hit = false
                            for col: Int32 in 1...13 {
                                if let s = Self.columnOptionalString(stmt, col), !s.isEmpty, matcher.matches(s) {
                                    hit = true
                                    break
                                }
                            }
                            if !hit,
                               let srcStr = Self.columnOptionalString(stmt, 14),
                               let srcUUID = UUID(uuidString: srcStr),
                               let srcName = sourceNames[srcUUID],
                               matcher.matches(srcName) {
                                hit = true
                            }
                            if !hit {
                                for col: Int32 in 15...18 {
                                    if let json = Self.columnOptionalString(stmt, col),
                                       json.count > 2,
                                       let data = json.data(using: .utf8),
                                       let arr = try? decoder.decodeStored([String].self, from: data),
                                       matcher.matchesAny(arr) {
                                        hit = true
                                        break
                                    }
                                }
                            }
                            if !hit,
                               let json = Self.columnOptionalString(stmt, 19),
                               json.count > 2,
                               let data = json.data(using: .utf8),
                               let dict = try? decoder.decodeStored([String: [String]].self, from: data) {
                                for (_, values) in dict {
                                    if matcher.matchesAny(values) {
                                        hit = true
                                        break
                                    }
                                }
                            }
                            if hit, let id = UUID(uuidString: Self.columnString(stmt, 0)) {
                                matched.insert(id)
                            }
                        } else if rc == SQLITE_DONE {
                            break
                        } else {
                            throw SonoKeepError.databaseError("Fast free-text search IDs failed (code \(rc)): \(Self.errorMessage(try requireHandle()))")
                        }
                    }
                    return matched
                }
            }
        }

        let sourceNameMap: [UUID: String] = query.referencesSourcesOrFreeText ? try fetchSourceNameMap() : [:]
        let wantedTags = query.virtualTagKeys
        let compiledVirtualTags = virtualTags
            .filter { wantedTags.contains($0.key.lowercased()) }
            .compactMap { try? VirtualTagEngine.shared.compile($0) }

        // A search for text only is answered from the text columns alone.
        let rowCheck = SearchRowCheck(query, sourceNames: sourceNameMap)
        let columns = rowCheck?.isComplete == true ? SearchRowCheck.columns : nil
        let places = SearchRowCheck.Places(in: columns ?? Self.trackColumnsList)

        func executeSearchIDs(ftsMatch: String?) throws -> Set<UUID> {
            let handle = try requireHandle()
            let stmt = try prepareCandidateStatement(
                ftsMatch: ftsMatch,
                likePrefilter: ftsMatch == nil ? likePrefilter : nil,
                hints: sqlHints,
                sourceID: sourceID,
                sourceNameMap: sourceNameMap,
                sort: TrackSortSpec(),
                includeOrderBy: false,
                columns: columns
            )
            defer { sqlite3_finalize(stmt) }

            var matched = Set<UUID>()
            var scannedRows = 0
            while true {
                if (scannedRows & 0x7FF) == 0 {
                    try Task.checkCancellation()
                }
                scannedRows += 1
                let stepRC = sqlite3_step(stmt)
                if stepRC == SQLITE_ROW {
                    if let rowCheck, let places, let isMatch = rowCheck.matches(stmt, places) {
                        if isMatch { matched.insert(UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID()) }
                        continue
                    }
                    let track = Self.readTrack(from: stmt, hasOmittedBlobs: true)
                    var vtags: [String: String] = [:]
                    for compiled in compiledVirtualTags {
                        vtags[compiled.key] = compiled.evaluate(for: track)
                    }
                    let srcName = track.sourceID.flatMap { sourceNameMap[$0] }
                    if query.matches(track: track, virtualTags: vtags, sourceName: srcName) {
                        matched.insert(track.id)
                    }
                } else if stepRC == SQLITE_DONE {
                    break
                } else {
                    throw SonoKeepError.databaseError("Search track IDs step failed (code \(stepRC)): \(Self.errorMessage(handle))")
                }
            }
            return matched
        }

        if let ftsQuery {
            if let ftsResults = try? executeSearchIDs(ftsMatch: ftsQuery) {
                if !ftsResults.isEmpty || !query.mayMissPrefixFTS {
                    return ftsResults
                }
                return try executeSearchIDs(ftsMatch: nil)
            }
            return try executeSearchIDs(ftsMatch: nil)
        }
        return try executeSearchIDs(ftsMatch: nil)
    }

    private func prepareCandidateStatement(
        ftsMatch: String?,
        likePrefilter: SearchSQLLikePrefilter? = nil,
        hints: [SearchSQLPrefilter],
        sourceID: UUID? = nil,
        sourceNameMap: [UUID: String] = [:],
        sort: TrackSortSpec,
        includeOrderBy: Bool = true,
        columns: [String]? = nil
    ) throws -> OpaquePointer {
        let selected = columns.map { $0.map { "t.\($0)" }.joined(separator: ", ") } ?? Self.trackListSelectColumnsSQL
        var sql: String
        var clauses: [String] = []
        var bindActions: [(OpaquePointer, Int32) -> Void] = []

        if let ftsMatch {
            sql = "SELECT \(selected) FROM tracks_fts f CROSS JOIN tracks t ON t.rowid = f.rowid"
            clauses.append("tracks_fts MATCH ?")
            bindActions.append { stmt, idx in Self.bindText(stmt, idx, ftsMatch) }
        } else {
            sql = "SELECT \(selected) FROM tracks t"
        }

        if let sourceID {
            clauses.append("t.source_id = ?")
            let sid = sourceID.uuidString
            bindActions.append { stmt, idx in Self.bindText(stmt, idx, sid) }
        }

        if ftsMatch == nil, let likePrefilter {
            if let likeClause = Self.buildSQLLikeClause(
                likePrefilter,
                sourceNameMap: sourceNameMap,
                binds: &bindActions
            ) {
                clauses.append(likeClause)
            }
        }

        for hint in hints {
            switch hint {
            case .year(let c):
                Self.appendNumericSQL(column: "t.year", constraint: c, clauses: &clauses, binds: &bindActions)
            case .originalYear(let c):
                Self.appendNumericSQL(column: "t.original_year", constraint: c, clauses: &clauses, binds: &bindActions)
            case .rating(let c):
                Self.appendNumericSQL(column: "t.rating", constraint: c, clauses: &clauses, binds: &bindActions)
            case .plays(let c):
                Self.appendNumericSQL(column: "t.play_count", constraint: c, clauses: &clauses, binds: &bindActions)
            case .skips(let c):
                Self.appendNumericSQL(column: "t.skip_count", constraint: c, clauses: &clauses, binds: &bindActions)
            case .bitrate(let c):
                Self.appendNumericSQL(column: "t.bitrate_kbps", constraint: c, clauses: &clauses, binds: &bindActions)
            case .sampleRate(let c):
                Self.appendNumericSQL(column: "t.sample_rate", constraint: c, clauses: &clauses, binds: &bindActions)
            case .bitDepth(let c):
                Self.appendNumericSQL(column: "t.bit_depth", constraint: c, clauses: &clauses, binds: &bindActions)
            case .bpm(let c):
                Self.appendNumericSQL(column: "t.bpm", constraint: c, clauses: &clauses, binds: &bindActions)
            case .duration(let c):
                let effectiveDurationExpr = "(CASE WHEN t.cue_start_seconds IS NOT NULL AND t.cue_end_seconds IS NOT NULL AND t.cue_end_seconds > t.cue_start_seconds THEN (t.cue_end_seconds - t.cue_start_seconds) ELSE t.duration_seconds END)"
                Self.appendNumericSQL(column: effectiveDurationExpr, constraint: c, clauses: &clauses, binds: &bindActions)
            case .dynamicRange(let c):
                Self.appendNumericSQL(column: "t.dynamic_range_dr", constraint: c, clauses: &clauses, binds: &bindActions)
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

        if !clauses.isEmpty {
            sql += " WHERE " + clauses.joined(separator: " AND ")
        }
        if includeOrderBy {
            sql += " ORDER BY \(Self.orderByClause(for: sort))"
        }
        sql += ";"

        let stmt = try prepare(sql)
        for (idx, bind) in bindActions.enumerated() {
            bind(stmt, Int32(idx + 1))
        }
        return stmt
    }

    private static func escapeSQLLikeNeedle(_ raw: String) -> String {
        var escaped = "%"
        escaped.reserveCapacity(raw.count + 4)
        for ch in raw {
            if ch == "\\" || ch == "%" || ch == "_" {
                escaped.append("\\")
            }
            escaped.append(ch)
        }
        escaped.append("%")
        return escaped
    }

    private static func buildSQLLikeClause(
        _ prefilter: SearchSQLLikePrefilter,
        sourceNameMap: [UUID: String],
        binds: inout [(OpaquePointer, Int32) -> Void]
    ) -> String? {
        switch prefilter {
        case .and(let items):
            let parts = items.compactMap { buildSQLLikeClause($0, sourceNameMap: sourceNameMap, binds: &binds) }
            guard !parts.isEmpty else { return nil }
            return parts.count == 1 ? parts[0] : "(" + parts.joined(separator: " AND ") + ")"

        case .or(let items):
            var localBinds: [(OpaquePointer, Int32) -> Void] = []
            var parts: [String] = []
            parts.reserveCapacity(items.count)
            for item in items {
                guard let part = buildSQLLikeClause(item, sourceNameMap: sourceNameMap, binds: &localBinds) else {
                    return nil
                }
                parts.append(part)
            }
            guard !parts.isEmpty else { return nil }
            binds.append(contentsOf: localBinds)
            return parts.count == 1 ? parts[0] : "(" + parts.joined(separator: " OR ") + ")"

        case .match(let scope, let needle):
            let nfc = needle.precomposedStringWithCanonicalMapping
            let nfd = needle.decomposedStringWithCanonicalMapping
            let patterns: [String] = (Array(nfd.utf8) != Array(nfc.utf8))
                ? [escapeSQLLikeNeedle(nfc), escapeSQLLikeNeedle(nfd)]
                : [escapeSQLLikeNeedle(nfc)]

            let columns: [String]
            switch scope {
            case .anyText:
                columns = [
                    "t.title",
                    "t.artist_display",
                    "t.album",
                    "t.album_artist_display",
                    "t.genre_display",
                    "t.composer_display",
                    "t.work",
                    "t.movement",
                    "t.conductors_json",
                    "t.performers_json",
                    "t.orchestra",
                    "t.comment",
                    "t.grouping",
                    "t.record_label",
                    "t.moods_json",
                    "t.styles_json",
                    "t.file_path",
                    "t.custom_fields_json"
                ]
            case .title:
                columns = ["t.title", "t.effective_sort_title"]
            case .artist:
                columns = ["t.artist_display", "t.artists_json"]
            case .album:
                columns = ["t.album"]
            case .albumArtist:
                columns = ["t.album_artist_display", "t.artist_display"]
            case .genre:
                columns = ["t.genre_display", "t.genres_json"]
            case .composer:
                columns = ["t.composer_display", "t.composers_json"]
            case .work:
                columns = ["t.work"]
            case .movement:
                columns = ["t.movement"]
            case .conductor:
                columns = ["t.conductors_json"]
            case .performer:
                columns = ["t.performers_json"]
            case .orchestra:
                columns = ["t.orchestra"]
            case .comment:
                columns = ["t.comment"]
            case .grouping:
                columns = ["t.grouping"]
            case .label:
                columns = ["t.record_label"]
            case .mood:
                columns = ["t.moods_json"]
            case .style:
                columns = ["t.styles_json"]
            case .path:
                columns = ["t.file_path"]
            case .customField:
                columns = ["t.custom_fields_json"]
            }

            var disjuncts: [String] = []
            disjuncts.reserveCapacity(columns.count * patterns.count + 1)
            for col in columns {
                for pat in patterns {
                    disjuncts.append("\(col) LIKE ? ESCAPE '\\'")
                    binds.append { stmt, idx in Self.bindText(stmt, idx, pat) }
                }
            }

            if scope == .anyText, !sourceNameMap.isEmpty {
                let matcher = SearchTextMatcher.contains(needle)
                let matchedSourceIDs = sourceNameMap.compactMap { (id, name) in
                    matcher.matches(name) ? id.uuidString : nil
                }
                if matchedSourceIDs.count == 1 {
                    disjuncts.append("t.source_id = ?")
                    let sid = matchedSourceIDs[0]
                    binds.append { stmt, idx in Self.bindText(stmt, idx, sid) }
                } else if !matchedSourceIDs.isEmpty {
                    let placeholders = Array(repeating: "?", count: matchedSourceIDs.count).joined(separator: ", ")
                    disjuncts.append("t.source_id IN (\(placeholders))")
                    for sid in matchedSourceIDs {
                        binds.append { stmt, idx in Self.bindText(stmt, idx, sid) }
                    }
                }
            }

            guard !disjuncts.isEmpty else { return nil }
            return "(" + disjuncts.joined(separator: " OR ") + ")"
        }
    }

    private static func appendNumericSQL(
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

    // MARK: - Play Recording & Ratings (with PlayStatChangeEvent sync hooks)

    /// `onlyOnce` leaves out a play of this song at exactly this time that is there already.
    public func recordPlay(
        trackID: UUID,
        completed: Bool = true,
        durationPlayed: Double = 0,
        playedAt: Date = Date(),
        onlyOnce: Bool = false
    ) throws {
        guard let track = try fetchTrack(id: trackID) else {
            throw SonoKeepError.databaseError("Track not found for recordPlay: \(trackID.uuidString)")
        }

        let handle = try requireHandle()
        if onlyOnce {
            let known = try prepare("SELECT 1 FROM play_events WHERE track_id = ? AND played_at = ? LIMIT 1;")
            defer { sqlite3_finalize(known) }
            Self.bindText(known, 1, trackID.uuidString)
            sqlite3_bind_double(known, 2, playedAt.timeIntervalSince1970)
            if sqlite3_step(known) == SQLITE_ROW { return }
        }
        try withTransaction {
            if completed {
                let upd = try prepare("UPDATE tracks SET play_count = play_count + 1, last_played = MAX(COALESCE(last_played, 0), ?) WHERE id = ?;")
                defer { sqlite3_finalize(upd) }
                sqlite3_bind_double(upd, 1, playedAt.timeIntervalSince1970)
                Self.bindText(upd, 2, trackID.uuidString)
                guard sqlite3_step(upd) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            } else {
                let upd = try prepare("UPDATE tracks SET skip_count = skip_count + 1 WHERE id = ?;")
                defer { sqlite3_finalize(upd) }
                Self.bindText(upd, 1, trackID.uuidString)
                guard sqlite3_step(upd) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }

            let hist = try prepare("""
            INSERT INTO play_history (id, track_id, track_title, artist_display, album, played_at, duration_played_seconds, completed)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(hist) }
            Self.bindText(hist, 1, UUID().uuidString)
            Self.bindText(hist, 2, trackID.uuidString)
            Self.bindText(hist, 3, track.displayTitle)
            Self.bindText(hist, 4, track.artistDisplay)
            Self.bindText(hist, 5, track.album)
            sqlite3_bind_double(hist, 6, playedAt.timeIntervalSince1970)
            sqlite3_bind_double(hist, 7, durationPlayed)
            sqlite3_bind_int(hist, 8, completed ? 1 : 0)
            guard sqlite3_step(hist) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            let evt = try prepare("""
            INSERT INTO play_events (track_id, played_at, duration_seconds, completed)
            VALUES (?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(evt) }
            Self.bindText(evt, 1, trackID.uuidString)
            sqlite3_bind_double(evt, 2, playedAt.timeIntervalSince1970)
            sqlite3_bind_double(evt, 3, durationPlayed)
            sqlite3_bind_int(evt, 4, completed ? 1 : 0)
            guard sqlite3_step(evt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            let change = try prepare("""
            INSERT INTO play_stat_changes (id, track_id, file_hash, rating, play_count_delta, skip_count_delta, last_played, recorded_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(change) }
            Self.bindText(change, 1, UUID().uuidString)
            Self.bindText(change, 2, trackID.uuidString)
            Self.bindOptionalText(change, 3, track.fileHash)
            sqlite3_bind_int(change, 4, Int32(clamping: track.rating))
            sqlite3_bind_int(change, 5, completed ? 1 : 0)
            sqlite3_bind_int(change, 6, completed ? 0 : 1)
            Self.bindOptionalDate(change, 7, completed ? playedAt : track.lastPlayed)
            sqlite3_bind_double(change, 8, Date().timeIntervalSince1970)
            guard sqlite3_step(change) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            let deltaJSON = completed
                ? "{\"playDelta\":1,\"skipDelta\":0,\"playedAt\":\(playedAt.timeIntervalSince1970)}"
                : "{\"playDelta\":0,\"skipDelta\":1}"
            try Self.insertChangeLogRow(
                handle: handle,
                entityType: .track,
                entityID: trackID.uuidString,
                op: .playDelta,
                payloadJSON: deltaJSON,
                originDeviceID: "local",
                updatedAt: playedAt
            )
        }
    }

    /// Updates the recorded duration on a completed play row (play_history + play_events)
    /// once playback actually finishes or is skipped, preventing both seek inflation and threshold under-counting (P0-A).
    public func updateLatestPlayDuration(
        trackID: UUID,
        playedAt: Date,
        durationPlayed: Double
    ) throws {
        guard durationPlayed > 0 else { return }
        let handle = try requireHandle()
        let ts = playedAt.timeIntervalSince1970
        try withTransaction {
            let hist = try prepare("""
            UPDATE play_history
            SET duration_played_seconds = MAX(duration_played_seconds, ?)
            WHERE track_id = ? AND ABS(played_at - ?) < 2.0;
            """)
            defer { sqlite3_finalize(hist) }
            sqlite3_bind_double(hist, 1, durationPlayed)
            Self.bindText(hist, 2, trackID.uuidString)
            sqlite3_bind_double(hist, 3, ts)
            guard sqlite3_step(hist) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            let evt = try prepare("""
            UPDATE play_events
            SET duration_seconds = MAX(duration_seconds, ?)
            WHERE track_id = ? AND ABS(played_at - ?) < 2.0;
            """)
            defer { sqlite3_finalize(evt) }
            sqlite3_bind_double(evt, 1, durationPlayed)
            Self.bindText(evt, 2, trackID.uuidString)
            sqlite3_bind_double(evt, 3, ts)
            guard sqlite3_step(evt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
        }
    }

    /// P0-1: Fast SQLite distinct facet lookup for ColumnBrowserView when running in virtualized large-library mode
    /// (> 10k tracks) so Column Browser never appears empty before full hydration.
    /// What the sidebar shows about a library whose songs are not in memory.
    public struct SidebarFacts: Sendable, Equatable {
        public var hasClassicalTracks = false
        public var inboxAlbumCount = 0
        public init() {}
    }

    public func fetchSidebarFacts(inboxSourceIDs: [UUID]) throws -> SidebarFacts {
        var facts = SidebarFacts()

        func probeExists(_ sql: String) throws -> Bool {
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW && Self.columnBool(stmt, 0)
        }

        // Fast indexed short-circuit probes avoid scanning all tracks on cold launch in 50k-500k libraries.
        if try probeExists("SELECT EXISTS(SELECT 1 FROM tracks WHERE work COLLATE MAC_LOCALIZED > '' LIMIT 1);") {
            facts.hasClassicalTracks = true
        } else if try probeExists("SELECT EXISTS(SELECT 1 FROM track_multi_values WHERE field = 'composer' LIMIT 1);") {
            facts.hasClassicalTracks = true
        } else {
            let statsInitStmt = try prepare("SELECT initialized FROM library_stats_totals WHERE singleton = 1;")
            let statsInitialized: Bool = {
                defer { sqlite3_finalize(statsInitStmt) }
                return sqlite3_step(statsInitStmt) == SQLITE_ROW && Self.columnInt(statsInitStmt, 0) == 1
            }()
            if statsInitialized {
                // Scans only the distinct genre rows in WITHOUT ROWID PK (kind, key), keeping 100% substring parity
                // for "Classical", "Neoclassical", "Postclassical", etc.
                facts.hasClassicalTracks = try probeExists("""
                SELECT EXISTS(
                    SELECT 1 FROM library_stats_distinct
                    WHERE kind = 'genre' AND ref_count > 0 AND key LIKE '%classical%'
                    LIMIT 1
                );
                """)
            } else {
                facts.hasClassicalTracks = try probeExists("""
                SELECT EXISTS(SELECT 1 FROM tracks
                WHERE COALESCE(composer_display, '') != '' OR COALESCE(work, '') != '' OR genre_display LIKE '%classical%');
                """)
            }
        }

        guard !inboxSourceIDs.isEmpty else { return facts }
        let inbox = try prepare("""
        SELECT COUNT(DISTINCT lower(album_artist_display) || '|' || lower(CASE WHEN album = '' THEN title ELSE album END))
        FROM tracks WHERE source_id IN (\(inboxSourceIDs.map { _ in "?" }.joined(separator: ", ")));
        """)
        defer { sqlite3_finalize(inbox) }
        for (index, id) in inboxSourceIDs.enumerated() { Self.bindText(inbox, Int32(index + 1), id.uuidString) }
        if sqlite3_step(inbox) == SQLITE_ROW { facts.inboxAlbumCount = Self.columnInt(inbox, 0) }
        return facts
    }

    public func fetchDistinctBrowserFacets(
        fields: [BrowserPaneField],
        sourceID: UUID?,
        sourceNames: [UUID: String] = [:]
    ) throws -> [[String]] {
        func sorted(_ values: some Sequence<String>) -> [String] { values.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
        let whereClause = sourceID != nil ? " WHERE source_id = ?" : ""
        /// Names are told apart by their bytes here. Comparing them by the rules of the language is only needed for the order.
        /// `missing` is the row for songs without a value, which the browser of a library in memory has too.
        func queryStrings(_ sql: String, isJSONArray: Bool = false, missing: String? = nil) throws -> [String] {
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            if let sid = sourceID {
                Self.bindText(stmt, 1, sid.uuidString)
            }
            var set = Set<String>()
            let decoder = JSONDecoder()
            while sqlite3_step(stmt) == SQLITE_ROW {
                let raw = Self.columnString(stmt, 0)
                if let missing, raw.isEmpty || isJSONArray && raw == "[]" { set.insert(missing) }
                guard !PlainText.isBlank(raw) else { continue }
                if isJSONArray, let data = raw.data(using: .utf8),
                   let arr = try? decoder.decodeStored([String].self, from: data) {
                    for item in arr where !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        set.insert(item)
                    }
                } else {
                    set.insert(raw)
                }
            }
            return sorted(set)
        }

        var results: [[String]] = []
        results.reserveCapacity(fields.count)
        for field in fields {
            switch field {
            case .genre:
                // "indie rock" and "Indie Rock" are one genre here, shown with its capital letters.
                var shown: [String: String] = [:]
                for genre in try queryStrings("SELECT DISTINCT genres_json FROM tracks\(whereClause);", isJSONArray: true, missing: "(No Genre)") {
                    let key = genre.lowercased()
                    if shown[key] == nil || shown[key] == key { shown[key] = genre }
                }
                results.append(sorted(shown.values))
            case .albumArtist:
                // The name shown in the list, which is the song's own artist when the album has none.
                results.append(try queryStrings("SELECT DISTINCT album_artist_display COLLATE BINARY FROM tracks\(whereClause);", missing: "(Unknown Artist)"))
            case .artist:
                results.append(try queryStrings("SELECT DISTINCT artists_json FROM tracks\(whereClause);", isJSONArray: true, missing: "(Unknown Artist)"))
            case .album:
                results.append(try queryStrings("SELECT DISTINCT album COLLATE BINARY FROM tracks\(whereClause);", missing: "(No Album)"))
            case .composer:
                results.append(try queryStrings("SELECT DISTINCT composers_json FROM tracks\(whereClause);", isJSONArray: true, missing: "(No Composer)"))
            case .work:
                results.append(try queryStrings("SELECT DISTINCT work COLLATE BINARY FROM tracks\(whereClause);", missing: "(No Work)"))
            case .conductor:
                results.append(try queryStrings("SELECT DISTINCT conductors_json FROM tracks\(whereClause);", isJSONArray: true, missing: "(No Conductor)"))
            case .year:
                results.append(try queryStrings("SELECT DISTINCT CAST(year AS TEXT) FROM tracks\(whereClause);", missing: "(Unknown Year)"))
            case .decade:
                // The word of the tag "decade" for songs without a year.
                results.append(try queryStrings("""
                SELECT DISTINCT CASE WHEN year > 0 THEN CAST((year / 10) * 10 AS TEXT) || 's' ELSE 'Unknown' END FROM tracks\(whereClause);
                """))
            case .format:
                let rawFmts = try queryStrings("SELECT DISTINCT format FROM tracks\(whereClause);")
                results.append(sorted(Set(rawFmts.map { AudioFormat(rawValue: $0)?.displayName ?? $0.uppercased() })))
            case .hiRes:
                let rawHiRes = try queryStrings("""
                SELECT DISTINCT CASE
                    WHEN is_hires = 1 OR format IN ('dsf', 'dff') OR (is_lossless = 1 AND (sample_rate > 48000 OR bit_depth > 16)) THEN 'Hi-Res'
                    WHEN is_lossless = 1 THEN 'CD Lossless'
                    ELSE 'Lossy'
                END FROM tracks\(whereClause);
                """)
                results.append(rawHiRes)
            case .recordLabel:
                results.append(try queryStrings("SELECT DISTINCT record_label COLLATE BINARY FROM tracks\(whereClause);", missing: "(No Label)"))
            case .source:
                let rawSources = try queryStrings("SELECT DISTINCT source_id FROM tracks\(whereClause);", missing: "(Unassigned)")
                let mapped = rawSources.map { UUID(uuidString: $0).flatMap { sourceNames[$0] } ?? "(Unassigned)" }
                results.append(sorted(Set(mapped)))
            }
        }
        return results
    }

    private enum VirtualTagProjectionColumn {
        case title, filePath, artistsJSON, album, albumArtistsJSON, genresJSON
        case composersJSON, work, movement, conductorsJSON, performersJSON, orchestra
        case year, originalYear, trackNumber, discNumber, bpm, musicalKey
        case rating, playCount, skipCount
        case durationSeconds, cueStartSeconds, cueEndSeconds
        case format, codecName, bitrateKbps, sampleRate, bitDepth, channels, fileSize
        case isLossless, isHiRes, isOffline, isCorrupt, isLoved, isCompilation
        case hasFrontCover, artworkHash, hasLyrics
        case replayGainTrackDb, replayGainAlbumDb, dynamicRangeDR, peakToLoudnessRatio
        case recordLabel, grouping, comment, moodsJSON, stylesJSON, customFieldsJSON

        var selectExpression: String {
            switch self {
            case .title: return "t.title COLLATE BINARY"
            case .filePath: return "t.file_path COLLATE BINARY"
            case .artistsJSON: return "t.artists_json COLLATE BINARY"
            case .album: return "t.album COLLATE BINARY"
            case .albumArtistsJSON: return "t.album_artists_json COLLATE BINARY"
            case .genresJSON: return "t.genres_json COLLATE BINARY"
            case .composersJSON: return "t.composers_json COLLATE BINARY"
            case .work: return "t.work COLLATE BINARY"
            case .movement: return "t.movement COLLATE BINARY"
            case .conductorsJSON: return "t.conductors_json COLLATE BINARY"
            case .performersJSON: return "t.performers_json COLLATE BINARY"
            case .orchestra: return "t.orchestra COLLATE BINARY"
            case .year: return "t.year"
            case .originalYear: return "t.original_year"
            case .trackNumber: return "t.track_number"
            case .discNumber: return "t.disc_number"
            case .bpm: return "t.bpm"
            case .musicalKey: return "t.musical_key COLLATE BINARY"
            case .rating: return "t.rating"
            case .playCount: return "t.play_count"
            case .skipCount: return "t.skip_count"
            case .durationSeconds: return "t.duration_seconds"
            case .cueStartSeconds: return "t.cue_start_seconds"
            case .cueEndSeconds: return "t.cue_end_seconds"
            case .format: return "t.format COLLATE BINARY"
            case .codecName: return "t.codec_name COLLATE BINARY"
            case .bitrateKbps: return "t.bitrate_kbps"
            case .sampleRate: return "t.sample_rate"
            case .bitDepth: return "t.bit_depth"
            case .channels: return "t.channels"
            case .fileSize: return "t.file_size"
            case .isLossless: return "t.is_lossless"
            case .isHiRes: return "t.is_hires"
            case .isOffline: return "t.is_offline"
            case .isCorrupt: return "t.is_corrupt"
            case .isLoved: return "t.is_loved"
            case .isCompilation: return "t.is_compilation"
            case .hasFrontCover: return "t.has_front_cover"
            case .artworkHash: return "t.artwork_hash COLLATE BINARY"
            case .hasLyrics:
                return "CASE WHEN (t.lyrics_plain IS NOT NULL AND TRIM(t.lyrics_plain) != '') OR (t.lyrics_synced_lrc IS NOT NULL AND TRIM(t.lyrics_synced_lrc) != '') THEN 1 ELSE 0 END"
            case .replayGainTrackDb: return "t.replaygain_track_db"
            case .replayGainAlbumDb: return "t.replaygain_album_db"
            case .dynamicRangeDR: return "t.dynamic_range_dr"
            case .peakToLoudnessRatio: return "t.peak_to_loudness_ratio"
            case .recordLabel: return "t.record_label COLLATE BINARY"
            case .grouping: return "t.grouping COLLATE BINARY"
            case .comment: return "t.comment COLLATE BINARY"
            case .moodsJSON: return "t.moods_json COLLATE BINARY"
            case .stylesJSON: return "t.styles_json COLLATE BINARY"
            case .customFieldsJSON: return "t.custom_fields_json COLLATE BINARY"
            }
        }

        static func requiredColumns(for compiled: CompiledVirtualTag) -> [VirtualTagProjectionColumn] {
            var cols: [VirtualTagProjectionColumn] = []
            var seen: Set<VirtualTagProjectionColumn> = []
            func add(_ col: VirtualTagProjectionColumn) {
                if seen.insert(col).inserted {
                    cols.append(col)
                }
            }
            for id in compiled.referencedIdentifiers {
                switch id {
                case "title":
                    add(.title)
                case "display_title":
                    add(.title); add(.filePath)
                case "artist":
                    add(.artistsJSON)
                case "album":
                    add(.album)
                case "album_artist", "albumartist":
                    add(.albumArtistsJSON)
                case "genre":
                    add(.genresJSON)
                case "composer":
                    add(.composersJSON)
                case "work":
                    add(.work)
                case "movement":
                    add(.movement)
                case "conductor":
                    add(.conductorsJSON)
                case "performer":
                    add(.performersJSON)
                case "orchestra":
                    add(.orchestra)
                case "year":
                    add(.year)
                case "original_year":
                    add(.originalYear)
                case "track_number":
                    add(.trackNumber)
                case "disc_number":
                    add(.discNumber)
                case "bpm":
                    add(.bpm)
                case "musical_key":
                    add(.musicalKey)
                case "rating", "star_rating":
                    add(.rating)
                case "play_count":
                    add(.playCount)
                case "skip_count":
                    add(.skipCount)
                case "duration":
                    add(.durationSeconds); add(.cueStartSeconds); add(.cueEndSeconds)
                case "format":
                    add(.format)
                case "codec":
                    add(.codecName)
                case "bitrate":
                    add(.bitrateKbps)
                case "sample_rate":
                    add(.sampleRate)
                case "bit_depth":
                    add(.bitDepth)
                case "channels":
                    add(.channels)
                case "file_size":
                    add(.fileSize)
                case "is_lossless":
                    add(.isLossless); add(.format)
                case "is_hires":
                    add(.isHiRes); add(.isLossless); add(.format); add(.sampleRate); add(.bitDepth)
                case "is_dsd":
                    add(.format)
                case "is_offline":
                    add(.isOffline)
                case "is_corrupt":
                    add(.isCorrupt)
                case "is_loved":
                    add(.isLoved)
                case "is_compilation":
                    add(.isCompilation)
                case "has_artwork":
                    add(.hasFrontCover); add(.artworkHash)
                case "has_lyrics":
                    add(.hasLyrics)
                case "has_replaygain":
                    add(.replayGainTrackDb); add(.replayGainAlbumDb)
                case "dr", "dynamic_range":
                    add(.dynamicRangeDR)
                case "plr", "peak_to_loudness_ratio":
                    add(.peakToLoudnessRatio)
                case "file_path":
                    add(.filePath)
                case "record_label":
                    add(.recordLabel)
                case "grouping":
                    add(.grouping)
                case "comment":
                    add(.comment)
                case "mood":
                    add(.moodsJSON)
                case "style":
                    add(.stylesJSON)
                default:
                    break
                }
            }
            if compiled.referencesCustomFields {
                add(.customFieldsJSON)
            }
            return cols
        }
    }

    /// Fetches sorted distinct values for an extra Column Browser facet (`virtual:<key>` or
    /// `custom:<field>` / `<field>`) directly from SQLite without retaining full `Track` records
    /// in memory.
    public func fetchDistinctExtraFacetValues(
        fieldKey: String,
        virtualTags: [VirtualTagDefinition],
        sourceID: UUID? = nil
    ) throws -> [String] {
        let name = String(fieldKey.split(separator: ":", maxSplits: 1).last ?? "")

        if fieldKey.hasPrefix("virtual:"), let def = virtualTags.first(where: { $0.key == name }) {
            let whereClause = sourceID != nil ? " WHERE t.source_id = ?" : ""
            guard let compiled = try? VirtualTagEngine.shared.compile(def) else {
                let stmt = try prepare("SELECT 1 FROM tracks t\(whereClause) LIMIT 1;")
                defer { sqlite3_finalize(stmt) }
                if let sourceID { Self.bindText(stmt, 1, sourceID.uuidString) }
                return sqlite3_step(stmt) == SQLITE_ROW ? [""] : []
            }

            let columns = VirtualTagProjectionColumn.requiredColumns(for: compiled)
            if columns.isEmpty {
                let stmt = try prepare("SELECT 1 FROM tracks t\(whereClause) LIMIT 1;")
                defer { sqlite3_finalize(stmt) }
                if let sourceID { Self.bindText(stmt, 1, sourceID.uuidString) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    return [compiled.evaluate(for: Track(filePath: ""))]
                }
                return []
            }

            let selectList = columns.map(\.selectExpression).joined(separator: ", ")
            let stmt = try prepare("SELECT DISTINCT \(selectList) FROM tracks t\(whereClause);")
            defer { sqlite3_finalize(stmt) }
            if let sourceID {
                Self.bindText(stmt, 1, sourceID.uuidString)
            }

            let templateTrack = Track(filePath: "")
            var distinct = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                var track = templateTrack
                for (offset, col) in columns.enumerated() {
                    let idx = Int32(offset)
                    switch col {
                    case .title: track.title = Self.columnString(stmt, idx)
                    case .filePath: track.filePath = Self.columnString(stmt, idx)
                    case .artistsJSON: track.artists = Self.columnStringArray(stmt, idx)
                    case .album: track.album = Self.columnString(stmt, idx)
                    case .albumArtistsJSON: track.albumArtists = Self.columnStringArray(stmt, idx)
                    case .genresJSON: track.genres = Self.columnStringArray(stmt, idx)
                    case .composersJSON: track.composers = Self.columnStringArray(stmt, idx)
                    case .work: track.work = Self.columnOptionalString(stmt, idx)
                    case .movement: track.movement = Self.columnOptionalString(stmt, idx)
                    case .conductorsJSON: track.conductors = Self.columnStringArray(stmt, idx)
                    case .performersJSON: track.performers = Self.columnStringArray(stmt, idx)
                    case .orchestra: track.orchestra = Self.columnOptionalString(stmt, idx)
                    case .year: track.year = Self.columnOptionalInt(stmt, idx)
                    case .originalYear: track.originalYear = Self.columnOptionalInt(stmt, idx)
                    case .trackNumber: track.trackNumber = Self.columnOptionalInt(stmt, idx)
                    case .discNumber: track.discNumber = Self.columnOptionalInt(stmt, idx)
                    case .bpm: track.bpm = Self.columnOptionalInt(stmt, idx)
                    case .musicalKey: track.musicalKey = Self.columnOptionalString(stmt, idx)
                    case .rating: track.rating = Self.columnInt(stmt, idx)
                    case .playCount: track.playCount = Self.columnInt(stmt, idx)
                    case .skipCount: track.skipCount = Self.columnInt(stmt, idx)
                    case .durationSeconds: track.durationSeconds = Track.believableSeconds(Self.columnDouble(stmt, idx)) ?? 0
                    case .cueStartSeconds: track.cueStartSeconds = Self.columnOptionalDouble(stmt, idx)
                    case .cueEndSeconds: track.cueEndSeconds = Self.columnOptionalDouble(stmt, idx)
                    case .format: track.format = AudioFormat(rawValue: Self.columnString(stmt, idx)) ?? .unknown
                    case .codecName: track.codecName = Self.columnString(stmt, idx)
                    case .bitrateKbps: track.bitrateKbps = Self.columnInt(stmt, idx)
                    case .sampleRate: track.sampleRate = Self.columnInt(stmt, idx)
                    case .bitDepth: track.bitDepth = Self.columnInt(stmt, idx)
                    case .channels: track.channels = Self.columnInt(stmt, idx)
                    case .fileSize: track.fileSize = Self.columnFileSize(stmt, idx)
                    case .isLossless: track.isLossless = Self.columnBool(stmt, idx)
                    case .isHiRes: track.isHiRes = Self.columnBool(stmt, idx)
                    case .isOffline: track.isOffline = Self.columnBool(stmt, idx)
                    case .isCorrupt: track.isCorrupt = Self.columnBool(stmt, idx)
                    case .isLoved: track.isLoved = Self.columnBool(stmt, idx)
                    case .isCompilation: track.isCompilation = Self.columnBool(stmt, idx)
                    case .hasFrontCover: track.hasFrontCover = Self.columnBool(stmt, idx)
                    case .artworkHash: track.artworkHash = Self.columnOptionalString(stmt, idx)
                    case .hasLyrics: track.hasLyricsFlag = Self.columnBool(stmt, idx) ? true : nil
                    case .replayGainTrackDb: track.replayGainTrackDb = Self.columnOptionalDouble(stmt, idx)
                    case .replayGainAlbumDb: track.replayGainAlbumDb = Self.columnOptionalDouble(stmt, idx)
                    case .dynamicRangeDR: track.dynamicRangeDR = Self.columnOptionalInt(stmt, idx)
                    case .peakToLoudnessRatio: track.peakToLoudnessRatio = Self.columnOptionalDouble(stmt, idx)
                    case .recordLabel: track.recordLabel = Self.columnOptionalString(stmt, idx)
                    case .grouping: track.grouping = Self.columnOptionalString(stmt, idx)
                    case .comment: track.comment = Self.columnOptionalString(stmt, idx)
                    case .moodsJSON: track.moods = Self.columnStringArray(stmt, idx)
                    case .stylesJSON: track.styles = Self.columnStringArray(stmt, idx)
                    case .customFieldsJSON: track.customFields = Self.decodeCustomFields(Self.columnString(stmt, idx))
                    }
                }
                distinct.insert(compiled.evaluate(for: track))
            }
            return distinct.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }

        // Custom field path: use the covering `idx_tcf_key_value` index on `track_custom_fields`.
        let sql: String
        if sourceID != nil {
            sql = """
            SELECT DISTINCT tcf.value COLLATE BINARY
            FROM track_custom_fields tcf
            JOIN tracks t ON t.id = tcf.track_id
            WHERE tcf.key = ? AND t.source_id = ?;
            """
        } else {
            sql = "SELECT DISTINCT value COLLATE BINARY FROM track_custom_fields WHERE key = ?;"
        }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, name)
        if let sourceID {
            Self.bindText(stmt, 2, sourceID.uuidString)
        }
        var distinct = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            distinct.insert(Self.columnString(stmt, 0))
        }
        return distinct.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func setRating(trackID: UUID, rating: Int, now: Date = Date()) throws {
        guard let track = try fetchTrack(id: trackID) else {
            throw SonoKeepError.databaseError("Track not found for setRating: \(trackID.uuidString)")
        }
        let clamped = max(0, min(100, rating))
        let updatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: track.ratingUpdatedAt, now: now)
        let handle = try requireHandle()
        try withTransaction {
            let upd = try prepare("UPDATE tracks SET rating = ?, rating_updated_at = ? WHERE id = ?;")
            defer { sqlite3_finalize(upd) }
            sqlite3_bind_int(upd, 1, Int32(clamped))
            sqlite3_bind_double(upd, 2, updatedAt.timeIntervalSince1970)
            Self.bindText(upd, 3, trackID.uuidString)
            guard sqlite3_step(upd) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            let change = try prepare("""
            INSERT INTO play_stat_changes (id, track_id, file_hash, rating, play_count_delta, skip_count_delta, last_played, recorded_at)
            VALUES (?, ?, ?, ?, 0, 0, ?, ?);
            """)
            defer { sqlite3_finalize(change) }
            Self.bindText(change, 1, UUID().uuidString)
            Self.bindText(change, 2, trackID.uuidString)
            Self.bindOptionalText(change, 3, track.fileHash)
            sqlite3_bind_int(change, 4, Int32(clamped))
            Self.bindOptionalDate(change, 5, track.lastPlayed)
            sqlite3_bind_double(change, 6, updatedAt.timeIntervalSince1970)
            guard sqlite3_step(change) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            try Self.insertChangeLogRow(
                handle: handle,
                entityType: .track,
                entityID: trackID.uuidString,
                op: .rating,
                payloadJSON: "{\"rating\":\(clamped),\"updatedAt\":\(updatedAt.timeIntervalSince1970)}",
                originDeviceID: "local",
                updatedAt: updatedAt
            )
        }
    }

    public func setLoved(trackID: UUID, isLoved: Bool, now: Date = Date()) throws {
        let existing = try fetchTrack(id: trackID)
        let updatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: existing?.lovedUpdatedAt, now: now)
        let handle = try requireHandle()
        try withTransaction {
            let upd = try prepare("UPDATE tracks SET is_loved = ?, loved_updated_at = ? WHERE id = ?;")
            defer { sqlite3_finalize(upd) }
            sqlite3_bind_int(upd, 1, isLoved ? 1 : 0)
            sqlite3_bind_double(upd, 2, updatedAt.timeIntervalSince1970)
            Self.bindText(upd, 3, trackID.uuidString)
            guard sqlite3_step(upd) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            try Self.insertChangeLogRow(
                handle: handle,
                entityType: .track,
                entityID: trackID.uuidString,
                op: .loved,
                payloadJSON: "{\"isLoved\":\(isLoved ? "true" : "false"),\"updatedAt\":\(updatedAt.timeIntervalSince1970)}",
                originDeviceID: "local",
                updatedAt: updatedAt
            )
        }
    }

    /// Records the size and time of files the app itself has just written.
    public func updateFileStamps(_ stamps: [UUID: (fileSize: Int64, dateModified: Date)]) throws {
        guard !stamps.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("UPDATE tracks SET file_size = ?, date_modified = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            let totals = try prepare("""
            UPDATE library_stats_totals
            SET total_bytes = MAX(0, total_bytes + ? - (SELECT file_size FROM tracks WHERE id = ?))
            WHERE singleton = 1 AND EXISTS (SELECT 1 FROM tracks WHERE id = ?);
            """)
            defer { sqlite3_finalize(totals) }
            for (id, stamp) in stamps {
                sqlite3_reset(totals)
                sqlite3_bind_int64(totals, 1, stamp.fileSize)
                Self.bindText(totals, 2, id.uuidString)
                Self.bindText(totals, 3, id.uuidString)
                guard sqlite3_step(totals) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, stamp.fileSize)
                sqlite3_bind_double(stmt, 2, stamp.dateModified.timeIntervalSince1970)
                Self.bindText(stmt, 3, id.uuidString)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func updateResumePosition(trackID: UUID, seconds: Double?) throws {
        let handle = try requireHandle()
        let stmt = try prepare("UPDATE tracks SET resume_position_seconds = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindOptionalDouble(stmt, 1, seconds)
        Self.bindText(stmt, 2, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func updateSpectralAnalysis(trackID: UUID, verdict: String?, effectiveCutoffHz: Double?) throws {
        let handle = try requireHandle()
        let stmt = try prepare("UPDATE tracks SET spectral_verdict = ?, effective_cutoff_hz = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindOptionalText(stmt, 1, verdict)
        Self.bindOptionalDouble(stmt, 2, effectiveCutoffHz)
        Self.bindText(stmt, 3, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Updates only the measured loudness columns, so a long scan keeps ratings, plays and tag edits made while it ran.
    public func updateDynamicRange(_ measurements: [UUID: (dynamicRangeDR: Int, peakToLoudnessRatio: Double?)]) throws {
        guard !measurements.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("UPDATE tracks SET dynamic_range_dr = ?, peak_to_loudness_ratio = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            for (trackID, measured) in measurements {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindOptionalInt(stmt, 1, measured.dynamicRangeDR)
                Self.bindOptionalDouble(stmt, 2, measured.peakToLoudnessRatio)
                Self.bindText(stmt, 3, trackID.uuidString)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func updateAlbumType(trackID: UUID, albumType: String?) throws {
        let handle = try requireHandle()
        let stmt = try prepare("UPDATE tracks SET album_type = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindOptionalText(stmt, 1, albumType)
        Self.bindText(stmt, 2, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Batch updates ratings for multiple tracks in a single SQLite transaction, recording `play_stat_changes`.
    public func setTracksRating(trackIDs: [UUID], rating: Int) throws {
        guard !trackIDs.isEmpty else { return }
        let clamped = max(0, min(100, rating))
        let handle = try requireHandle()
        let recordedAt = Date().timeIntervalSince1970

        try withTransaction {
            let metaStmt = try prepare("SELECT file_hash, last_played, rating_updated_at FROM tracks WHERE id = ? LIMIT 1;")
            defer { sqlite3_finalize(metaStmt) }
            let updStmt = try prepare("UPDATE tracks SET rating = ?, rating_updated_at = ? WHERE id = ?;")
            defer { sqlite3_finalize(updStmt) }
            let changeStmt = try prepare("""
            INSERT INTO play_stat_changes (id, track_id, file_hash, rating, play_count_delta, skip_count_delta, last_played, recorded_at)
            VALUES (?, ?, ?, ?, 0, 0, ?, ?);
            """)
            defer { sqlite3_finalize(changeStmt) }

            let baseNow = Date(timeIntervalSince1970: recordedAt)
            for trackID in trackIDs {
                let idStr = trackID.uuidString
                sqlite3_reset(metaStmt)
                sqlite3_clear_bindings(metaStmt)
                Self.bindText(metaStmt, 1, idStr)
                guard sqlite3_step(metaStmt) == SQLITE_ROW else { continue }
                let fileHash = Self.columnOptionalString(metaStmt, 0)
                let lastPlayed = Self.columnOptionalDate(metaStmt, 1)
                let prevUpdatedAt = Self.columnOptionalDate(metaStmt, 2)
                let ts = SyncMergeEngine.nextMonotonicTimestamp(after: prevUpdatedAt, now: baseNow)

                sqlite3_reset(updStmt)
                sqlite3_clear_bindings(updStmt)
                sqlite3_bind_int(updStmt, 1, Int32(clamped))
                sqlite3_bind_double(updStmt, 2, ts.timeIntervalSince1970)
                Self.bindText(updStmt, 3, idStr)
                guard sqlite3_step(updStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }

                sqlite3_reset(changeStmt)
                sqlite3_clear_bindings(changeStmt)
                Self.bindText(changeStmt, 1, UUID().uuidString)
                Self.bindText(changeStmt, 2, idStr)
                Self.bindOptionalText(changeStmt, 3, fileHash)
                sqlite3_bind_int(changeStmt, 4, Int32(clamped))
                Self.bindOptionalDate(changeStmt, 5, lastPlayed)
                sqlite3_bind_double(changeStmt, 6, ts.timeIntervalSince1970)
                guard sqlite3_step(changeStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }

                try Self.insertChangeLogRow(
                    handle: handle,
                    entityType: .track,
                    entityID: idStr,
                    op: .rating,
                    payloadJSON: "{\"rating\":\(clamped),\"updatedAt\":\(ts.timeIntervalSince1970)}",
                    originDeviceID: "local",
                    updatedAt: ts
                )
            }
        }
    }

    /// Batch updates `is_loved` for multiple tracks in a single SQLite transaction.
    public func setTracksLoved(trackIDs: [UUID], isLoved: Bool) throws {
        guard !trackIDs.isEmpty else { return }
        let handle = try requireHandle()
        let baseNow = Date()
        try withTransaction {
            let metaStmt = try prepare("SELECT loved_updated_at FROM tracks WHERE id = ? LIMIT 1;")
            defer { sqlite3_finalize(metaStmt) }
            let updStmt = try prepare("UPDATE tracks SET is_loved = ?, loved_updated_at = ? WHERE id = ?;")
            defer { sqlite3_finalize(updStmt) }
            let flag: Int32 = isLoved ? 1 : 0
            for trackID in trackIDs {
                let idStr = trackID.uuidString
                sqlite3_reset(metaStmt)
                sqlite3_clear_bindings(metaStmt)
                Self.bindText(metaStmt, 1, idStr)
                let prevUpdatedAt: Date? = sqlite3_step(metaStmt) == SQLITE_ROW ? Self.columnOptionalDate(metaStmt, 0) : nil
                let ts = SyncMergeEngine.nextMonotonicTimestamp(after: prevUpdatedAt, now: baseNow)

                sqlite3_reset(updStmt)
                sqlite3_clear_bindings(updStmt)
                sqlite3_bind_int(updStmt, 1, flag)
                sqlite3_bind_double(updStmt, 2, ts.timeIntervalSince1970)
                Self.bindText(updStmt, 3, idStr)
                guard sqlite3_step(updStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }

                try Self.insertChangeLogRow(
                    handle: handle,
                    entityType: .track,
                    entityID: idStr,
                    op: .loved,
                    payloadJSON: "{\"isLoved\":\(isLoved ? "true" : "false"),\"updatedAt\":\(ts.timeIntervalSince1970)}",
                    originDeviceID: "local",
                    updatedAt: ts
                )
            }
        }
    }

    // MARK: - Directory Rename & Offline Helpers

    private static func normalizeDirectoryPrefix(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    /// Candidate UTF-8 byte prefixes for SQLite `file_path` range queries covering raw bytes
    /// (including Unicode compatibility singletons such as U+FA19, U+F9DC, U+2126, U+212B),
    /// Unicode NFC/NFD, and `/private/{var,tmp,etc}` equivalence while preserving letter case.
    internal static func canonicalPrefixForms(_ dir: String, expandPrivate: Bool = true) -> [String] {
        let normalizedDir = normalizeDirectoryPrefix(dir)
        let spelling = expandPrivate
            ? normalizeDirectoryPrefix(CanonicalPath.spelling(normalizedDir))
            : normalizedDir.precomposedStringWithCanonicalMapping
        var bases: [String] = []
        var seenBaseBytes = Set<[UInt8]>()
        func appendBase(_ value: String) {
            if seenBaseBytes.insert(Array(value.utf8)).inserted {
                bases.append(value)
            }
        }
        appendBase(normalizedDir)
        appendBase(spelling)
        if expandPrivate {
            let initialBases = bases
            for base in initialBases {
                for folder in ["/var", "/tmp", "/etc"] {
                    if base.utf8.elementsEqual(folder.utf8) || base.utf8.starts(with: (folder + "/").utf8) {
                        appendBase("/private" + base)
                    }
                    let privateFolder = "/private" + folder
                    if base.utf8.elementsEqual(privateFolder.utf8) || base.utf8.starts(with: (privateFolder + "/").utf8) {
                        appendBase(String(base.dropFirst("/private".count)))
                    }
                }
            }
        }
        var forms: [String] = []
        var seenBytes = Set<[UInt8]>()
        for base in bases {
            for variant in [base, base.precomposedStringWithCanonicalMapping, base.decomposedStringWithCanonicalMapping] {
                if seenBytes.insert(Array(variant.utf8)).inserted {
                    forms.append(variant)
                }
            }
        }
        return forms
    }

    /// True when `ch` has more than one canonically equivalent UTF-8 byte representation
    /// (e.g., decomposable accented/Hangul/Japanese characters or compatibility singletons).
    private static func hasMultipleCanonicalUTF8Forms(_ ch: Character) -> Bool {
        let s = String(ch)
        let nfc = s.precomposedStringWithCanonicalMapping
        let nfd = s.decomposedStringWithCanonicalMapping
        return !s.utf8.elementsEqual(nfc.utf8) || !nfc.utf8.elementsEqual(nfd.utf8)
    }

    /// True when `path` has at least two characters whose canonical UTF-8 encodings can vary,
    /// so a stored SQLite path could mix raw/NFC/NFD encodings across characters or components.
    internal static func mayHaveMixedUnicodeNormalization(_ path: String) -> Bool {
        guard !path.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        var varyingCount = 0
        for ch in path where hasMultipleCanonicalUTF8Forms(ch) {
            varyingCount += 1
            if varyingCount >= 2 { return true }
        }
        return false
    }

    /// Narrow UTF-8 B-tree range prefixes for `idx_tracks_source_path` when `dirRaw` has >=2
    /// canonically varying characters (e.g. Korean/Japanese/multi-accented/compatibility paths).
    /// Every canonically equivalent UTF-8 spelling of `dirRaw` (raw, NFC, NFD, mixed per-component,
    /// or partial Hangul LV+T) is guaranteed to start with one of these prefixes.
    internal static func canonicalMixedUnicodeRangePrefixes(_ dirRaw: String, expandPrivate: Bool = true) -> [String] {
        var invariantPrefix = ""
        var firstVarying: Character?
        for ch in dirRaw {
            if hasMultipleCanonicalUTF8Forms(ch) {
                firstVarying = ch
                break
            }
            invariantPrefix.append(ch)
        }

        var rawPrefixes: [String] = []
        if let ch = firstVarying {
            let s = String(ch)
            let nfc = s.precomposedStringWithCanonicalMapping
            let nfd = s.decomposedStringWithCanonicalMapping
            let rawFirst = s.unicodeScalars.first
            let nfcFirst = nfc.unicodeScalars.first
            let nfdFirst = nfd.unicodeScalars.first
            let isHangulSyllable = nfcFirst.map { (0xAC00...0xD7A3).contains($0.value) } ?? false

            if let rawFirst, let nfcFirst, let nfdFirst, (nfd.unicodeScalars.count <= 2 || isHangulSyllable) {
                rawPrefixes.append(invariantPrefix + String(rawFirst))
                rawPrefixes.append(invariantPrefix + String(nfcFirst))
                rawPrefixes.append(invariantPrefix + String(nfdFirst))
                if isHangulSyllable {
                    let offset = nfcFirst.value - 0xAC00
                    if offset % 28 != 0, let lvScalar = UnicodeScalar(0xAC00 + (offset / 28) * 28) {
                        rawPrefixes.append(invariantPrefix + String(lvScalar))
                    }
                }
            } else {
                rawPrefixes.append(invariantPrefix)
            }
        } else {
            rawPrefixes.append(invariantPrefix)
        }

        var expanded: [String] = []
        var seenBytes = Set<[UInt8]>()
        func appendPrefix(_ prefix: String) {
            if expandPrivate && prefix.isEmpty { return }
            if seenBytes.insert(Array(prefix.utf8)).inserted {
                expanded.append(prefix)
            }
        }
        for prefix in rawPrefixes {
            appendPrefix(prefix)
            guard expandPrivate else { continue }
            for folder in ["/var", "/tmp", "/etc"] {
                if prefix.utf8.elementsEqual(folder.utf8) || prefix.utf8.starts(with: (folder + "/").utf8) {
                    appendPrefix("/private" + prefix)
                }
                let privateFolder = "/private" + folder
                if prefix.utf8.elementsEqual(privateFolder.utf8) || prefix.utf8.starts(with: (privateFolder + "/").utf8) {
                    appendPrefix(String(prefix.dropFirst("/private".count)))
                }
            }
        }
        return expanded
    }

    private static func stripUTF8DirectoryPrefix(_ path: String, directory: String) -> String? {
        if path.utf8.elementsEqual(directory.utf8) {
            return ""
        }
        if directory == "/" {
            return path.utf8.first == UInt8(ascii: "/") ? path : nil
        }
        let dirUTF8 = directory.utf8
        guard path.utf8.count > dirUTF8.count, path.utf8.starts(with: dirUTF8) else {
            return nil
        }
        let slashIndex = path.utf8.index(path.utf8.startIndex, offsetBy: dirUTF8.count)
        guard path.utf8[slashIndex] == UInt8(ascii: "/") else {
            return nil
        }
        return String(path[slashIndex...])
    }

    private static func canonicalPathMatchesDirectory(_ path: String, directoryCanonical: String) -> Bool {
        let canonical = CanonicalPath.spelling(path)
        return stripUTF8DirectoryPrefix(canonical, directory: directoryCanonical) != nil
    }

    private static func slashCount(in path: String) -> Int {
        path.utf8.reduce(into: 0) { count, byte in
            if byte == UInt8(ascii: "/") { count += 1 }
        }
    }

    private static func hasPrivateSystemPrefix(_ path: String) -> Bool {
        for folder in ["/private/var", "/private/tmp", "/private/etc"] {
            if path.utf8.elementsEqual(folder.utf8) || path.utf8.starts(with: (folder + "/").utf8) {
                return true
            }
        }
        return false
    }

    /// Slices `path` at the `targetSlashes + 1`-th `/` separator (i.e. right after `sourceRoot`'s component depth).
    private static func splitAtRootDepth(_ path: String, rootSlashCount: Int, rootHasPrivate: Bool) -> (root: String, hasTrailingSlash: Bool) {
        let adjustedSlashes = rootSlashCount + ((!rootHasPrivate && hasPrivateSystemPrefix(path)) ? 1 : 0)
        var seen = 0
        var idx = path.utf8.startIndex
        while idx < path.utf8.endIndex {
            if path.utf8[idx] == UInt8(ascii: "/") {
                seen += 1
                if seen == adjustedSlashes + 1 {
                    return (String(path[..<idx]), true)
                }
            }
            idx = path.utf8.index(after: idx)
        }
        return (path, false)
    }

    private static func extractRelativeSuffix(
        from dirRaw: String,
        dirCanonical: String,
        sourceRoot: String,
        sourceRootCanonical: String
    ) -> String? {
        guard sourceRootCanonical != "/",
              let canonicalTail = stripUTF8DirectoryPrefix(dirCanonical, directory: sourceRootCanonical),
              canonicalTail.utf8.first == UInt8(ascii: "/") else {
            return nil
        }
        for rootForm in canonicalPrefixForms(sourceRoot) {
            if let rawTail = stripUTF8DirectoryPrefix(dirRaw, directory: rootForm),
               rawTail.utf8.first == UInt8(ascii: "/") {
                return String(rawTail.dropFirst())
            }
        }
        let split = splitAtRootDepth(
            dirRaw,
            rootSlashCount: slashCount(in: sourceRootCanonical),
            rootHasPrivate: hasPrivateSystemPrefix(sourceRootCanonical)
        )
        if split.hasTrailingSlash,
           normalizeDirectoryPrefix(CanonicalPath.spelling(split.root)).utf8.elementsEqual(sourceRootCanonical.utf8) {
            let afterRoot = dirRaw.utf8.index(dirRaw.utf8.startIndex, offsetBy: split.root.utf8.count + 1)
            return String(dirRaw[afterRoot...])
        }
        return String(canonicalTail.dropFirst())
    }

    private enum DirectoryQueryPlan {
        case exactForms([String])
        case narrowRanges([String])
    }

    /// Discovers all stored UTF-8 spellings of `sourceRoot` present in `tracks` for `sourceID`
    /// using an O(k log N) B-tree skip-scan on `idx_tracks_source_path`, where k is the number
    /// of distinct root prefixes actually stored (typically 1). Returns `nil` if the safety step
    /// cap is exceeded so the caller can fall back to an un-anchored range scan.
    private func discoverStoredSourceRootForms(
        sourceID: UUID,
        sourceRoot: String,
        sourceRootCanonical: String
    ) throws -> [String]? {
        var forms = Self.canonicalPrefixForms(sourceRoot)
        guard Self.mayHaveMixedUnicodeNormalization(sourceRoot) else {
            return forms
        }
        var seenBytes = Set(forms.map { Array($0.utf8) })
        let rootRanges = Self.canonicalMixedUnicodeRangePrefixes(sourceRoot, expandPrivate: true)
        let rootSlashCount = Self.slashCount(in: sourceRootCanonical)
        let rootHasPrivate = Self.hasPrivateSystemPrefix(sourceRootCanonical)

        let stmt = try prepare("""
        SELECT file_path
        FROM tracks
        WHERE source_id = ? AND file_path >= ? AND file_path <= ?
        ORDER BY file_path ASC
        LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }

        let maxSkipSteps = 64
        var steps = 0
        for rangePrefix in rootRanges {
            var cursor = rangePrefix
            let upper = rangePrefix + "\u{10FFFF}"
            // The query keeps to `upper`. Swift orders letters with a second spelling differently from SQLite, so nothing is compared here.
            while true {
                steps += 1
                if steps > maxSkipSteps { return nil }
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, sourceID.uuidString)
                Self.bindText(stmt, 2, cursor)
                Self.bindText(stmt, 3, upper)
                guard sqlite3_step(stmt) == SQLITE_ROW else { break }
                let filePath = Self.columnString(stmt, 0)
                let split = Self.splitAtRootDepth(filePath, rootSlashCount: rootSlashCount, rootHasPrivate: rootHasPrivate)
                if split.hasTrailingSlash {
                    let candidate = split.root
                    if Self.normalizeDirectoryPrefix(CanonicalPath.spelling(candidate)).utf8.elementsEqual(sourceRootCanonical.utf8),
                       seenBytes.insert(Array(candidate.utf8)).inserted {
                        forms.append(candidate)
                    }
                    // Every path under `candidate + "/"` sorts strictly below `candidate + "0"` ('/' < '0').
                    cursor = candidate + "0"
                } else {
                    if Self.normalizeDirectoryPrefix(CanonicalPath.spelling(filePath)).utf8.elementsEqual(sourceRootCanonical.utf8),
                       seenBytes.insert(Array(filePath.utf8)).inserted {
                        forms.append(filePath)
                    }
                    cursor = filePath + "\u{01}"
                }
            }
        }
        return forms
    }

    private func directoryQueryPlan(
        sourceID: UUID,
        dirRaw: String,
        dirCanonical: String,
        sourceRoot: String?,
        sourceRootCanonical: String?
    ) throws -> DirectoryQueryPlan {
        if let sourceRoot,
           let sourceRootCanonical,
           let relativeRaw = Self.extractRelativeSuffix(
               from: dirRaw,
               dirCanonical: dirCanonical,
               sourceRoot: sourceRoot,
               sourceRootCanonical: sourceRootCanonical
           ),
           let rootForms = try discoverStoredSourceRootForms(
               sourceID: sourceID,
               sourceRoot: sourceRoot,
               sourceRootCanonical: sourceRootCanonical
           ) {
            if !Self.mayHaveMixedUnicodeNormalization(relativeRaw) {
                let relForms = Self.canonicalPrefixForms(relativeRaw, expandPrivate: false)
                var combined: [String] = []
                var seen = Set<[UInt8]>()
                for rootForm in rootForms {
                    for relForm in relForms {
                        let candidate = rootForm + "/" + relForm
                        if seen.insert(Array(candidate.utf8)).inserted {
                            combined.append(candidate)
                        }
                    }
                }
                return .exactForms(combined)
            } else {
                let relPrefixes = Self.canonicalMixedUnicodeRangePrefixes(relativeRaw, expandPrivate: false)
                var combined: [String] = []
                var seen = Set<[UInt8]>()
                for rootForm in rootForms {
                    for relPrefix in relPrefixes {
                        let candidate = rootForm + "/" + relPrefix
                        if seen.insert(Array(candidate.utf8)).inserted {
                            combined.append(candidate)
                        }
                    }
                }
                return .narrowRanges(combined)
            }
        }

        if Self.mayHaveMixedUnicodeNormalization(dirRaw) {
            return .narrowRanges(Self.canonicalMixedUnicodeRangePrefixes(dirRaw, expandPrivate: true))
        } else {
            return .exactForms(Self.canonicalPrefixForms(dirRaw, expandPrivate: true))
        }
    }

    /// Rewrites `file_path`, `relative_path`, `cue_sheet_path`, and `tracks_fts.file_path` for all tracks
    /// under `oldPrefix` in `sourceID` when a directory is renamed or moved. Returns the updated track count.
    @discardableResult
    public func updateTrackPathsForDirectoryRename(
        sourceID: UUID,
        oldPrefix: String,
        newPrefix: String
    ) throws -> Int {
        let oldDir = Self.normalizeDirectoryPrefix(oldPrefix)
        let newDir = Self.normalizeDirectoryPrefix(newPrefix)
        guard !oldDir.isEmpty, !oldDir.utf8.elementsEqual(newDir.utf8) else { return 0 }

        let handle = try requireHandle()
        let sourceRoot: String? = try fetchSource(id: sourceID).map { Self.normalizeDirectoryPrefix($0.rootPath) }
        let sourceRootCanonical: String? = sourceRoot.map { Self.normalizeDirectoryPrefix(CanonicalPath.spelling($0)) }
        let oldCanonical = Self.normalizeDirectoryPrefix(CanonicalPath.spelling(oldDir))
        let oldForms = Self.canonicalPrefixForms(oldDir)

        return try withTransaction {
            var rows: [(rowID: Int64, id: String, filePath: String, relativePath: String?, cueSheetPath: String?)] = []
            var seenRowIDs = Set<Int64>()
            let plan = try directoryQueryPlan(
                sourceID: sourceID,
                dirRaw: oldDir,
                dirCanonical: oldCanonical,
                sourceRoot: sourceRoot,
                sourceRootCanonical: sourceRootCanonical
            )
            switch plan {
            case .narrowRanges(let narrowPrefixes):
                let selStmt = try prepare("""
                SELECT rowid, id, file_path, relative_path, cue_sheet_path
                FROM tracks
                WHERE source_id = ? AND file_path >= ? AND file_path <= ?;
                """)
                defer { sqlite3_finalize(selStmt) }
                for prefix in narrowPrefixes {
                    sqlite3_reset(selStmt)
                    sqlite3_clear_bindings(selStmt)
                    Self.bindText(selStmt, 1, sourceID.uuidString)
                    Self.bindText(selStmt, 2, prefix)
                    Self.bindText(selStmt, 3, prefix + "\u{10FFFF}")
                    while sqlite3_step(selStmt) == SQLITE_ROW {
                        let rowID = Self.columnInt64(selStmt, 0)
                        guard seenRowIDs.insert(rowID).inserted else { continue }
                        let filePath = Self.columnString(selStmt, 2)
                        guard Self.canonicalPathMatchesDirectory(filePath, directoryCanonical: oldCanonical) else { continue }
                        rows.append((
                            rowID: rowID,
                            id: Self.columnString(selStmt, 1),
                            filePath: filePath,
                            relativePath: Self.columnOptionalString(selStmt, 3),
                            cueSheetPath: Self.columnOptionalString(selStmt, 4)
                        ))
                    }
                }
            case .exactForms(let queryForms):
                let exactStmt = try prepare("""
                SELECT rowid, id, file_path, relative_path, cue_sheet_path
                FROM tracks
                WHERE source_id = ? AND file_path = ?;
                """)
                defer { sqlite3_finalize(exactStmt) }
                let rangeStmt = try prepare("""
                SELECT rowid, id, file_path, relative_path, cue_sheet_path
                FROM tracks
                WHERE source_id = ? AND file_path >= ? AND file_path < ?;
                """)
                defer { sqlite3_finalize(rangeStmt) }
                for form in queryForms {
                    sqlite3_reset(exactStmt)
                    sqlite3_clear_bindings(exactStmt)
                    Self.bindText(exactStmt, 1, sourceID.uuidString)
                    Self.bindText(exactStmt, 2, form)
                    while sqlite3_step(exactStmt) == SQLITE_ROW {
                        let rowID = Self.columnInt64(exactStmt, 0)
                        guard seenRowIDs.insert(rowID).inserted else { continue }
                        rows.append((
                            rowID: rowID,
                            id: Self.columnString(exactStmt, 1),
                            filePath: Self.columnString(exactStmt, 2),
                            relativePath: Self.columnOptionalString(exactStmt, 3),
                            cueSheetPath: Self.columnOptionalString(exactStmt, 4)
                        ))
                    }

                    let rangeStart = form == "/" ? "/" : form + "/"
                    let rangeEnd = form == "/" ? "0" : form + "0"
                    sqlite3_reset(rangeStmt)
                    sqlite3_clear_bindings(rangeStmt)
                    Self.bindText(rangeStmt, 1, sourceID.uuidString)
                    Self.bindText(rangeStmt, 2, rangeStart)
                    Self.bindText(rangeStmt, 3, rangeEnd)
                    while sqlite3_step(rangeStmt) == SQLITE_ROW {
                        let rowID = Self.columnInt64(rangeStmt, 0)
                        guard seenRowIDs.insert(rowID).inserted else { continue }
                        rows.append((
                            rowID: rowID,
                            id: Self.columnString(rangeStmt, 1),
                            filePath: Self.columnString(rangeStmt, 2),
                            relativePath: Self.columnOptionalString(rangeStmt, 3),
                            cueSheetPath: Self.columnOptionalString(rangeStmt, 4)
                        ))
                    }
                }
            }

            let updTrackStmt = try prepare("""
            UPDATE tracks
            SET file_path = ?, relative_path = ?, cue_sheet_path = ?
            WHERE id = ?;
            """)
            defer { sqlite3_finalize(updTrackStmt) }

            let updFtsStmt = try prepare("UPDATE tracks_fts SET file_path = ? WHERE rowid = ?;")
            defer { sqlite3_finalize(updFtsStmt) }

            // With at most one letter of a second spelling, `oldForms` already holds every way to write the folder.
            let mixedSpellings = Self.mayHaveMixedUnicodeNormalization(oldDir) || Self.mayHaveMixedUnicodeNormalization(oldCanonical)
            let oldSlashCount = Self.slashCount(in: oldCanonical)
            let oldHasPrivate = Self.hasPrivateSystemPrefix(oldCanonical)
            func rewritePath(_ original: String) -> String {
                for form in oldForms {
                    if let suffix = Self.stripUTF8DirectoryPrefix(original, directory: form) {
                        if suffix.isEmpty { return newDir }
                        return newDir == "/" ? suffix : newDir + suffix
                    }
                }
                guard mixedSpellings else { return original }
                if oldCanonical != "/" {
                    let split = Self.splitAtRootDepth(original, rootSlashCount: oldSlashCount, rootHasPrivate: oldHasPrivate)
                    if split.hasTrailingSlash {
                        if Self.normalizeDirectoryPrefix(CanonicalPath.spelling(split.root)).utf8.elementsEqual(oldCanonical.utf8) {
                            let suffixStart = original.utf8.index(original.utf8.startIndex, offsetBy: split.root.utf8.count)
                            let suffix = String(original[suffixStart...])
                            return newDir == "/" ? suffix : newDir + suffix
                        }
                    } else if Self.normalizeDirectoryPrefix(CanonicalPath.spelling(original)).utf8.elementsEqual(oldCanonical.utf8) {
                        return newDir
                    }
                }
                let origCanonical = CanonicalPath.spelling(original)
                if let suffix = Self.stripUTF8DirectoryPrefix(origCanonical, directory: oldCanonical) {
                    if suffix.isEmpty { return newDir }
                    return newDir == "/" ? suffix : newDir + suffix
                }
                return original
            }

            let sourceRootSlashCount = sourceRootCanonical.map(Self.slashCount(in:))
            let sourceRootHasPrivate = sourceRootCanonical.map(Self.hasPrivateSystemPrefix) ?? false
            func computeRelativePath(_ newFilePath: String, fallback: String?) -> String? {
                if let root = sourceRoot,
                   let rel = Self.stripUTF8DirectoryPrefix(newFilePath, directory: root),
                   rel.utf8.first == UInt8(ascii: "/") {
                    return String(rel.dropFirst())
                } else if let rootCanonical = sourceRootCanonical {
                    if rootCanonical != "/", let slashCount = sourceRootSlashCount {
                        let split = Self.splitAtRootDepth(
                            newFilePath,
                            rootSlashCount: slashCount,
                            rootHasPrivate: sourceRootHasPrivate
                        )
                        if split.hasTrailingSlash,
                           Self.normalizeDirectoryPrefix(CanonicalPath.spelling(split.root)).utf8.elementsEqual(rootCanonical.utf8) {
                            let afterRoot = newFilePath.utf8.index(newFilePath.utf8.startIndex, offsetBy: split.root.utf8.count + 1)
                            return String(newFilePath[afterRoot...])
                        }
                    }
                    let newCanonical = CanonicalPath.spelling(newFilePath)
                    if let rel = Self.stripUTF8DirectoryPrefix(newCanonical, directory: rootCanonical),
                       rel.utf8.first == UInt8(ascii: "/") {
                        return String(rel.dropFirst())
                    }
                }
                return fallback
            }

            var updatedCount = 0
            var moves: [MovedMarks] = []
            for row in rows {
                let newFilePath = rewritePath(row.filePath)
                let newCuePath = row.cueSheetPath.map(rewritePath)
                let newRelativePath = computeRelativePath(newFilePath, fallback: row.relativePath)

                sqlite3_reset(updTrackStmt)
                sqlite3_clear_bindings(updTrackStmt)
                Self.bindText(updTrackStmt, 1, newFilePath)
                Self.bindOptionalText(updTrackStmt, 2, newRelativePath)
                Self.bindOptionalText(updTrackStmt, 3, newCuePath)
                Self.bindText(updTrackStmt, 4, row.id)
                guard sqlite3_step(updTrackStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }

                sqlite3_reset(updFtsStmt)
                sqlite3_clear_bindings(updFtsStmt)
                Self.bindText(updFtsStmt, 1, newFilePath)
                sqlite3_bind_int64(updFtsStmt, 2, row.rowID)
                guard sqlite3_step(updFtsStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
                moves.append(MovedMarks(
                    trackID: row.id, oldPath: row.filePath, oldSheet: row.cueSheetPath, newPath: newFilePath, newSheet: newCuePath
                ))

                updatedCount += 1
            }
            // Songs that were taken out and may come back again belong to the new place as well.
            for (table, id, path, sheet) in try removedPaths(sourceID: sourceID) {
                let newPath = rewritePath(path), newSheet = sheet.map(rewritePath)
                let pathChanged = !newPath.utf8.elementsEqual(path.utf8)
                let sheetChanged: Bool
                switch (sheet, newSheet) {
                case (nil, nil): sheetChanged = false
                case (let a?, let b?): sheetChanged = !a.utf8.elementsEqual(b.utf8)
                default: sheetChanged = true
                }
                guard pathChanged || sheetChanged else { continue }
                let relativePath = computeRelativePath(newPath, fallback: nil)
                try setRemovedPath(table: table, id: id, path: newPath, relativePath: relativePath, sheet: newSheet)
                moves.append(MovedMarks(trackID: id, oldPath: path, oldSheet: sheet, newPath: newPath, newSheet: newSheet))
            }
            try moveMarks(moves)
            return updatedCount
        }
    }

    /// Marks all currently online tracks inside `dirPrefix` under `sourceID` as offline,
    /// updating materialized library stats consistently. Returns the number of tracks newly marked offline.
    @discardableResult
    public func markDirectoryOffline(sourceID: UUID, dirPrefix: String) throws -> Int {
        let dir = Self.normalizeDirectoryPrefix(dirPrefix)
        guard !dir.isEmpty else { return 0 }

        let handle = try requireHandle()
        let sourceRoot: String? = try fetchSource(id: sourceID).map { Self.normalizeDirectoryPrefix($0.rootPath) }
        let sourceRootCanonical: String? = sourceRoot.map { Self.normalizeDirectoryPrefix(CanonicalPath.spelling($0)) }
        let dirCanonical = Self.normalizeDirectoryPrefix(CanonicalPath.spelling(dir))

        return try withTransaction {
            var changed = 0
            let plan = try directoryQueryPlan(
                sourceID: sourceID,
                dirRaw: dir,
                dirCanonical: dirCanonical,
                sourceRoot: sourceRoot,
                sourceRootCanonical: sourceRootCanonical
            )
            switch plan {
            case .narrowRanges(let narrowPrefixes):
                let selStmt = try prepare("""
                SELECT id, file_path
                FROM tracks
                WHERE source_id = ? AND file_path >= ? AND file_path <= ? AND is_offline = 0;
                """)
                defer { sqlite3_finalize(selStmt) }
                var seenIDs = Set<String>()
                var matchingIDs: [String] = []
                for prefix in narrowPrefixes {
                    sqlite3_reset(selStmt)
                    sqlite3_clear_bindings(selStmt)
                    Self.bindText(selStmt, 1, sourceID.uuidString)
                    Self.bindText(selStmt, 2, prefix)
                    Self.bindText(selStmt, 3, prefix + "\u{10FFFF}")
                    while sqlite3_step(selStmt) == SQLITE_ROW {
                        let id = Self.columnString(selStmt, 0)
                        guard seenIDs.insert(id).inserted else { continue }
                        let filePath = Self.columnString(selStmt, 1)
                        if Self.canonicalPathMatchesDirectory(filePath, directoryCanonical: dirCanonical) {
                            matchingIDs.append(id)
                        }
                    }
                }
                if !matchingIDs.isEmpty {
                    let updStmt = try prepare("UPDATE tracks SET is_offline = 1 WHERE id = ? AND is_offline = 0;")
                    defer { sqlite3_finalize(updStmt) }
                    for id in matchingIDs {
                        sqlite3_reset(updStmt)
                        sqlite3_clear_bindings(updStmt)
                        Self.bindText(updStmt, 1, id)
                        guard sqlite3_step(updStmt) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(Self.errorMessage(handle))
                        }
                        changed += Int(sqlite3_changes(handle))
                    }
                }
            case .exactForms(let queryForms):
                let exactUpdStmt = try prepare("""
                UPDATE tracks
                SET is_offline = 1
                WHERE source_id = ? AND file_path = ? AND is_offline = 0;
                """)
                defer { sqlite3_finalize(exactUpdStmt) }
                let rangeUpdStmt = try prepare("""
                UPDATE tracks
                SET is_offline = 1
                WHERE source_id = ? AND file_path >= ? AND file_path < ? AND is_offline = 0;
                """)
                defer { sqlite3_finalize(rangeUpdStmt) }
                for form in queryForms {
                    sqlite3_reset(exactUpdStmt)
                    sqlite3_clear_bindings(exactUpdStmt)
                    Self.bindText(exactUpdStmt, 1, sourceID.uuidString)
                    Self.bindText(exactUpdStmt, 2, form)
                    guard sqlite3_step(exactUpdStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                    changed += Int(sqlite3_changes(handle))

                    let rangeStart = form == "/" ? "/" : form + "/"
                    let rangeEnd = form == "/" ? "0" : form + "0"
                    sqlite3_reset(rangeUpdStmt)
                    sqlite3_clear_bindings(rangeUpdStmt)
                    Self.bindText(rangeUpdStmt, 1, sourceID.uuidString)
                    Self.bindText(rangeUpdStmt, 2, rangeStart)
                    Self.bindText(rangeUpdStmt, 3, rangeEnd)
                    guard sqlite3_step(rangeUpdStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                    changed += Int(sqlite3_changes(handle))
                }
            }

            if changed > 0 {
                var statsDelta = LibraryStatsDelta()
                statsDelta.offline = changed
                try Self.applyLibraryStatsDelta(statsDelta, handle: handle)
            }
            return changed
        }
    }

    // MARK: - Library Stats (O(1) Transactional Materialized Summary), Albums, Classical Works, Folder Tree, Column Browser

    internal struct LibraryStatsDelta {
        var tracks: Int = 0
        var durationSeconds: Double = 0
        var bytes: Int64 = 0
        var hiRes: Int = 0
        var lossless: Int = 0
        var offline: Int = 0
        var corrupt: Int = 0
        var albumRefs: [String: Int] = [:]
        var artistRefs: [String: Int] = [:]
        var genreRefs: [String: Int] = [:]

        var isZero: Bool {
            tracks == 0 && durationSeconds == 0 && bytes == 0 &&
            hiRes == 0 && lossless == 0 && offline == 0 && corrupt == 0 &&
            albumRefs.isEmpty && artistRefs.isEmpty && genreRefs.isEmpty
        }

        /// A name as SQLite keeps it: some taggers leave a zero byte between two artists, and there it ends. Otherwise "a",
        /// zero, "b" and "a" were two names here and the same one twice in the table, and the library did not open any more.
        private static func name(_ text: String) -> String {
            guard let end = text.utf8.firstIndex(of: 0) else { return text }
            return String(text[..<end])
        }

        mutating func recordTrack(_ track: Track, sign: Int) {
            let s = sign >= 0 ? 1 : -1
            tracks += s
            durationSeconds += Double(s) * (Track.believableSeconds(track.effectiveDurationSeconds) ?? 0)
            bytes &+= Int64(s) &* track.fileSize
            let effLossless = track.isLossless || track.format.isLossless
            let effHiRes = track.computedIsHiRes || (effLossless && (track.sampleRate > 48000 || track.bitDepth > 16))
            if effHiRes { hiRes += s }
            if effLossless { lossless += s }
            if track.isOffline { offline += s }
            if track.isCorrupt { corrupt += s }
            let album = Self.name(track.album)
            if !album.isEmpty {
                let albumKey = "\(Self.name(track.albumArtistDisplay).lowercased())|\(album.lowercased())"
                albumRefs[albumKey, default: 0] += s
            }
            if track.artists.count == 1 {
                let a = Self.name(track.artists[0])
                if !a.isEmpty {
                    artistRefs[a.lowercased(), default: 0] += s
                }
            } else if track.artists.count > 1 {
                var seen = Set<String>()
                for a in track.artists.map(Self.name) where !a.isEmpty {
                    let key = a.lowercased()
                    if seen.insert(key).inserted {
                        artistRefs[key, default: 0] += s
                    }
                }
            }
            if track.genres.count == 1 {
                let g = Self.name(track.genres[0])
                if !g.isEmpty {
                    genreRefs[g.lowercased(), default: 0] += s
                }
            } else if track.genres.count > 1 {
                var seen = Set<String>()
                for g in track.genres.map(Self.name) where !g.isEmpty {
                    let key = g.lowercased()
                    if seen.insert(key).inserted {
                        genreRefs[key, default: 0] += s
                    }
                }
            }
        }

        mutating func recordSQLRow(_ stmt: OpaquePointer, startCol: Int32, sign: Int) {
            let s = sign >= 0 ? 1 : -1
            let duration = LibraryDatabase.columnDouble(stmt, startCol)
            let cueStart = LibraryDatabase.columnOptionalDouble(stmt, startCol + 1)
            let cueEnd = LibraryDatabase.columnOptionalDouble(stmt, startCol + 2)
            let effDuration: Double
            if let cs = cueStart, let ce = cueEnd, ce > cs {
                effDuration = ce - cs
            } else {
                effDuration = duration
            }
            let fileSize = LibraryDatabase.columnInt64(stmt, startCol + 3)
            let isHiResFlag = LibraryDatabase.columnBool(stmt, startCol + 4)
            let isLosslessFlag = LibraryDatabase.columnBool(stmt, startCol + 5)
            let format = AudioFormat(rawValue: LibraryDatabase.columnString(stmt, startCol + 6)) ?? .unknown
            let sampleRate = LibraryDatabase.columnInt(stmt, startCol + 7)
            let bitDepth = LibraryDatabase.columnInt(stmt, startCol + 8)
            let isOffline = LibraryDatabase.columnBool(stmt, startCol + 9)
            let isCorrupt = LibraryDatabase.columnBool(stmt, startCol + 10)
            let album = LibraryDatabase.columnString(stmt, startCol + 11)
            let albumArtistDisp = LibraryDatabase.columnString(stmt, startCol + 13)
            let artists = LibraryDatabase.decodeStringArray(LibraryDatabase.columnString(stmt, startCol + 14))
            let genres = LibraryDatabase.decodeStringArray(LibraryDatabase.columnString(stmt, startCol + 15))

            let effLossless = isLosslessFlag || format.isLossless
            let effHiRes = isHiResFlag || format.isDSD || (effLossless && (sampleRate > 48000 || bitDepth > 16))

            tracks += s
            // A length or size nobody can believe must neither end the app at every start nor keep the totals from being saved.
            durationSeconds += Double(s) * (Track.believableSeconds(effDuration) ?? 0)
            bytes &+= Int64(s) &* fileSize
            if effHiRes { hiRes += s }
            if effLossless { lossless += s }
            if isOffline { offline += s }
            if isCorrupt { corrupt += s }
            if !album.isEmpty {
                let albumKey = "\(albumArtistDisp.lowercased())|\(album.lowercased())"
                albumRefs[albumKey, default: 0] += s
            }
            if artists.count == 1 {
                let a = Self.name(artists[0])
                if !a.isEmpty {
                    artistRefs[a.lowercased(), default: 0] += s
                }
            } else if artists.count > 1 {
                var seen = Set<String>()
                for a in artists.map(Self.name) where !a.isEmpty {
                    let key = a.lowercased()
                    if seen.insert(key).inserted {
                        artistRefs[key, default: 0] += s
                    }
                }
            }
            if genres.count == 1 {
                let g = Self.name(genres[0])
                if !g.isEmpty {
                    genreRefs[g.lowercased(), default: 0] += s
                }
            } else if genres.count > 1 {
                var seen = Set<String>()
                for g in genres.map(Self.name) where !g.isEmpty {
                    let key = g.lowercased()
                    if seen.insert(key).inserted {
                        genreRefs[key, default: 0] += s
                    }
                }
            }
        }
    }

    internal static func ensureLibraryStatsInitialized(_ handle: OpaquePointer) throws {
        var checkStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT initialized FROM library_stats_totals WHERE singleton = 1;", -1, &checkStmt, nil) == SQLITE_OK,
              let cs = checkStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(cs) }
        if sqlite3_step(cs) == SQLITE_ROW && columnInt(cs, 0) == 1 {
            return
        }

        var countStmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM tracks;", -1, &countStmt, nil) == SQLITE_OK,
              let cnt = countStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(cnt) }
        let trackCount = (sqlite3_step(cnt) == SQLITE_ROW) ? columnInt(cnt, 0) : 0

        if trackCount == 0 {
            try executeRaw(handle, sql: """
            BEGIN IMMEDIATE;
            DELETE FROM library_stats_distinct;
            INSERT OR REPLACE INTO library_stats_totals (
                singleton, total_tracks, total_albums, total_artists, total_genres,
                total_duration_seconds, total_bytes, hires_track_count,
                lossless_track_count, offline_track_count, corrupt_track_count, initialized
            ) VALUES (1, 0, 0, 0, 0, 0.0, 0, 0, 0, 0, 0, 1);
            COMMIT;
            """)
        } else {
            _ = try rebuildLibraryStatsCache(handle)
        }
    }

    /// One spelling for a name in `library_stats_distinct`. To Swift an "é" of one sign and one of two are the same name, to
    /// SQLite they are two, and an album that has both was counted twice or stayed in the count after its last song.
    private static func statsKey(_ name: String) -> String {
        name.utf8.allSatisfy { $0 < 0x80 } ? name : name.precomposedStringWithCanonicalMapping
    }

    /// A size nobody can believe, from a damaged library, would end the app where the sizes of many songs are added up.
    internal static func columnFileSize(_ stmt: OpaquePointer, _ index: Int32) -> Int64 {
        min(max(columnInt64(stmt, index), 0), 1 << 50)
    }

    /// Totals that are saved must count every song. Those only shown may leave out what can't be read.
    private static func countAllSongs(_ handle: OpaquePointer, orFail: Bool) throws -> LibraryStatsDelta {
        var scanStmt: OpaquePointer?
        let scanSQL = """
        SELECT duration_seconds, cue_start_seconds, cue_end_seconds, file_size,
               is_hires, is_lossless, format, sample_rate, bit_depth, is_offline, is_corrupt,
               album, is_compilation, album_artist_display, artists_json, genres_json
        FROM tracks;
        """
        guard sqlite3_prepare_v2(handle, scanSQL, -1, &scanStmt, nil) == SQLITE_OK,
              let stmt = scanStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(stmt) }

        var delta = LibraryStatsDelta()
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
            delta.recordSQLRow(stmt, startCol: 0, sign: 1)
            result = sqlite3_step(stmt)
        }
        if orFail, result != SQLITE_DONE { throw SonoKeepError.databaseError(errorMessage(handle)) }
        return delta
    }

    @discardableResult
    internal static func rebuildLibraryStatsCache(_ handle: OpaquePointer) throws -> LibraryStats {
        try executeRaw(handle, sql: "BEGIN IMMEDIATE;")
        do {
            try executeRaw(handle, sql: "DELETE FROM library_stats_distinct;")

            let delta = try countAllSongs(handle, orFail: true)

            // Two names that are one to SQLite are counted together. A count must never keep a library from opening.
            var insDistStmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, """
            INSERT INTO library_stats_distinct (kind, key, ref_count) VALUES (?, ?, ?)
            ON CONFLICT(kind, key) DO UPDATE SET ref_count = ref_count + excluded.ref_count;
            """, -1, &insDistStmt, nil) == SQLITE_OK,
                  let insDist = insDistStmt else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
            defer { sqlite3_finalize(insDist) }

            var countDistStmt: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM library_stats_distinct WHERE kind = ?;", -1, &countDistStmt, nil) == SQLITE_OK,
                  let countDist = countDistStmt else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
            defer { sqlite3_finalize(countDist) }

            func insertDistinct(_ kind: String, refs: [String: Int]) throws -> Int {
                for (key, refCount) in refs where refCount > 0 {
                    sqlite3_reset(insDist)
                    sqlite3_clear_bindings(insDist)
                    bindText(insDist, 1, kind)
                    bindText(insDist, 2, statsKey(key))
                    sqlite3_bind_int64(insDist, 3, Int64(refCount))
                    guard sqlite3_step(insDist) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(errorMessage(handle))
                    }
                }
                sqlite3_reset(countDist)
                bindText(countDist, 1, kind)
                guard sqlite3_step(countDist) == SQLITE_ROW else { throw SonoKeepError.databaseError(errorMessage(handle)) }
                defer { sqlite3_reset(countDist) }
                return columnInt(countDist, 0)
            }

            let albumCount = try insertDistinct("album", refs: delta.albumRefs)
            let artistCount = try insertDistinct("artist", refs: delta.artistRefs)
            let genreCount = try insertDistinct("genre", refs: delta.genreRefs)

            var totalsStmt: OpaquePointer?
            let totalsSQL = """
            INSERT OR REPLACE INTO library_stats_totals (
                singleton, total_tracks, total_albums, total_artists, total_genres,
                total_duration_seconds, total_bytes, hires_track_count,
                lossless_track_count, offline_track_count, corrupt_track_count, initialized
            ) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1);
            """
            guard sqlite3_prepare_v2(handle, totalsSQL, -1, &totalsStmt, nil) == SQLITE_OK,
                  let ts = totalsStmt else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }
            defer { sqlite3_finalize(ts) }

            sqlite3_bind_int64(ts, 1, Int64(delta.tracks))
            sqlite3_bind_int64(ts, 2, Int64(albumCount))
            sqlite3_bind_int64(ts, 3, Int64(artistCount))
            sqlite3_bind_int64(ts, 4, Int64(genreCount))
            sqlite3_bind_double(ts, 5, delta.durationSeconds)
            sqlite3_bind_int64(ts, 6, delta.bytes)
            sqlite3_bind_int64(ts, 7, Int64(delta.hiRes))
            sqlite3_bind_int64(ts, 8, Int64(delta.lossless))
            sqlite3_bind_int64(ts, 9, Int64(delta.offline))
            sqlite3_bind_int64(ts, 10, Int64(delta.corrupt))
            guard sqlite3_step(ts) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(errorMessage(handle))
            }

            try executeRaw(handle, sql: "COMMIT;")
            return LibraryStats(
                totalTracks: delta.tracks,
                totalAlbums: albumCount,
                totalArtists: artistCount,
                totalGenres: genreCount,
                totalDurationSeconds: delta.durationSeconds,
                totalBytes: delta.bytes,
                hiResTrackCount: delta.hiRes,
                losslessTrackCount: delta.lossless,
                offlineTrackCount: delta.offline,
                corruptTrackCount: delta.corrupt
            )
        } catch {
            try? executeRaw(handle, sql: "ROLLBACK;")
            throw error
        }
    }

    internal static func applyLibraryStatsDelta(_ delta: LibraryStatsDelta, handle: OpaquePointer) throws {
        guard !delta.isZero else { return }

        var selectRefStmt: OpaquePointer?
        var upsertRefStmt: OpaquePointer?
        var deleteRefStmt: OpaquePointer?

        guard sqlite3_prepare_v2(handle, "SELECT ref_count FROM library_stats_distinct WHERE kind = ? AND key = ?;", -1, &selectRefStmt, nil) == SQLITE_OK,
              let selRef = selectRefStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(selRef) }

        guard sqlite3_prepare_v2(handle, """
        INSERT INTO library_stats_distinct (kind, key, ref_count) VALUES (?, ?, ?)
        ON CONFLICT(kind, key) DO UPDATE SET ref_count = excluded.ref_count;
        """, -1, &upsertRefStmt, nil) == SQLITE_OK,
              let upsRef = upsertRefStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(upsRef) }

        guard sqlite3_prepare_v2(handle, "DELETE FROM library_stats_distinct WHERE kind = ? AND key = ?;", -1, &deleteRefStmt, nil) == SQLITE_OK,
              let delRef = deleteRefStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(delRef) }

        // Taken away more often than it was counted: these numbers were made by a version that kept other spellings apart.
        var mustBeCountedAnew = false
        func applyDistinctRefs(kind: String, refs: [String: Int]) throws -> Int {
            var distinctDelta = 0
            for (name, change) in refs where change != 0 {
                let key = statsKey(name)
                sqlite3_reset(selRef)
                bindText(selRef, 1, kind)
                bindText(selRef, 2, key)
                let oldCount = (sqlite3_step(selRef) == SQLITE_ROW) ? columnInt(selRef, 0) : 0
                let newCount = max(0, oldCount + change)
                if oldCount + change < 0 { mustBeCountedAnew = true }

                if oldCount == 0 && newCount > 0 {
                    sqlite3_reset(upsRef)
                    bindText(upsRef, 1, kind)
                    bindText(upsRef, 2, key)
                    sqlite3_bind_int64(upsRef, 3, Int64(newCount))
                    guard sqlite3_step(upsRef) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(errorMessage(handle))
                    }
                    distinctDelta += 1
                } else if oldCount > 0 && newCount == 0 {
                    sqlite3_reset(delRef)
                    bindText(delRef, 1, kind)
                    bindText(delRef, 2, key)
                    guard sqlite3_step(delRef) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(errorMessage(handle))
                    }
                    distinctDelta -= 1
                } else if oldCount > 0 && newCount > 0 {
                    sqlite3_reset(upsRef)
                    bindText(upsRef, 1, kind)
                    bindText(upsRef, 2, key)
                    sqlite3_bind_int64(upsRef, 3, Int64(newCount))
                    guard sqlite3_step(upsRef) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(errorMessage(handle))
                    }
                }
            }
            return distinctDelta
        }

        let albumDelta = try applyDistinctRefs(kind: "album", refs: delta.albumRefs)
        let artistDelta = try applyDistinctRefs(kind: "artist", refs: delta.artistRefs)
        let genreDelta = try applyDistinctRefs(kind: "genre", refs: delta.genreRefs)

        var updStmt: OpaquePointer?
        let updSQL = """
        UPDATE library_stats_totals SET
            total_tracks = MAX(0, total_tracks + ?),
            total_albums = MAX(0, total_albums + ?),
            total_artists = MAX(0, total_artists + ?),
            total_genres = MAX(0, total_genres + ?),
            total_duration_seconds = CASE WHEN total_tracks + ? <= 0 THEN 0.0 ELSE MAX(0.0, total_duration_seconds + ?) END,
            total_bytes = MAX(0, total_bytes + ?),
            hires_track_count = MAX(0, hires_track_count + ?),
            lossless_track_count = MAX(0, lossless_track_count + ?),
            offline_track_count = MAX(0, offline_track_count + ?),
            corrupt_track_count = MAX(0, corrupt_track_count + ?)
        WHERE singleton = 1;
        """
        guard sqlite3_prepare_v2(handle, updSQL, -1, &updStmt, nil) == SQLITE_OK,
              let upd = updStmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(upd) }

        sqlite3_bind_int64(upd, 1, Int64(delta.tracks))
        sqlite3_bind_int64(upd, 2, Int64(albumDelta))
        sqlite3_bind_int64(upd, 3, Int64(artistDelta))
        sqlite3_bind_int64(upd, 4, Int64(genreDelta))
        sqlite3_bind_int64(upd, 5, Int64(delta.tracks))
        sqlite3_bind_double(upd, 6, delta.durationSeconds)
        sqlite3_bind_int64(upd, 7, delta.bytes)
        sqlite3_bind_int64(upd, 8, Int64(delta.hiRes))
        sqlite3_bind_int64(upd, 9, Int64(delta.lossless))
        sqlite3_bind_int64(upd, 10, Int64(delta.offline))
        sqlite3_bind_int64(upd, 11, Int64(delta.corrupt))

        guard sqlite3_step(upd) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        if mustBeCountedAnew { try executeRaw(handle, sql: "UPDATE library_stats_totals SET initialized = 0;") }
    }

    /// Recomputes and persists `LibraryStats` from scratch across all tracks in the database.
    @discardableResult
    public func rebuildLibraryStats() throws -> LibraryStats {
        let handle = try requireHandle()
        return try Self.rebuildLibraryStatsCache(handle)
    }

    public nonisolated func fetchLibraryStats() async throws -> LibraryStats {
        if let cached = try await performConcurrentRead({ handle in
            try Self.readInitializedLibraryStats(using: handle)
        }), let stats = cached {
            return stats
        }
        return try await fetchLibraryStatsOnActor()
    }

    private func fetchLibraryStatsOnActor() throws -> LibraryStats {
        let handle = try requireHandle()
        if let stats = try Self.readInitializedLibraryStats(using: handle) {
            return stats
        }

        do { return try rebuildLibraryStats() } catch {
            // The totals can't be saved. That is no reason to show an empty library: they are counted for now.
            let songs = try Self.countAllSongs(handle, orFail: false)
            return LibraryStats(
                totalTracks: songs.tracks, totalAlbums: songs.albumRefs.count, totalArtists: songs.artistRefs.count,
                totalGenres: songs.genreRefs.count, totalDurationSeconds: songs.durationSeconds, totalBytes: songs.bytes,
                hiResTrackCount: songs.hiRes, losslessTrackCount: songs.lossless, offlineTrackCount: songs.offline,
                corruptTrackCount: songs.corrupt
            )
        }
    }

    private nonisolated static func readInitializedLibraryStats(using handle: OpaquePointer) throws -> LibraryStats? {
        let stmt = try Self.prepare(handle, sql: """
        SELECT total_tracks, total_albums, total_artists, total_genres,
               total_duration_seconds, total_bytes, hires_track_count,
               lossless_track_count, offline_track_count, corrupt_track_count, initialized
        FROM library_stats_totals
        WHERE singleton = 1
        LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }

        if sqlite3_step(stmt) == SQLITE_ROW && Self.columnInt(stmt, 10) == 1 {
            return LibraryStats(
                totalTracks: Self.columnInt(stmt, 0),
                totalAlbums: Self.columnInt(stmt, 1),
                totalArtists: Self.columnInt(stmt, 2),
                totalGenres: Self.columnInt(stmt, 3),
                totalDurationSeconds: Self.columnDouble(stmt, 4),
                totalBytes: Self.columnInt64(stmt, 5),
                hiResTrackCount: Self.columnInt(stmt, 6),
                losslessTrackCount: Self.columnInt(stmt, 7),
                offlineTrackCount: Self.columnInt(stmt, 8),
                corruptTrackCount: Self.columnInt(stmt, 9)
            )
        }
        return nil
    }

    public func fetchAlbums(tracks: [Track]? = nil) throws -> [AlbumSummary] {
        let sourceTracks = try tracks ?? fetchAllTracks()
        return Self.buildAlbums(from: sourceTracks)
    }

    /// The album of `buildAlbums` a song is on, or nil for a song without an album.
    private nonisolated static func albumKey(of track: Track) -> String? {
        let albumName = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !albumName.isEmpty else { return nil }
        let artistName = track.albumArtistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(artistName.lowercased())|\(albumName.lowercased())"
    }

    /// How many albums `buildAlbums` makes of these songs, without making them.
    public nonisolated static func albumCount(in tracks: [Track]) -> Int {
        var keys = Set<String>()
        var last: (album: String, artists: [String])?
        for track in tracks {
            // Songs of one album mostly follow each other.
            if let last, last.album == track.album, last.artists == track.albumArtists { continue }
            last = track.albumArtists.isEmpty ? nil : (track.album, track.albumArtists)
            if let key = albumKey(of: track) { keys.insert(key) }
        }
        return keys.count
    }

    public nonisolated static func buildAlbums(from tracks: [Track]) -> [AlbumSummary] {
        var buckets: [String: [Track]] = [:]
        for track in tracks {
            guard let key = albumKey(of: track) else { continue }
            buckets[key, default: []].append(track)
        }

        var summaries: [AlbumSummary] = []
        summaries.reserveCapacity(buckets.count)

        for (_, albumTracks) in buckets {
            let ordered = albumTracks.sorted { a, b in
                let d1 = a.discNumber ?? 1
                let d2 = b.discNumber ?? 1
                if d1 != d2 { return d1 < d2 }
                let t1 = a.trackNumber ?? Int.max
                let t2 = b.trackNumber ?? Int.max
                if t1 != t2 { return t1 < t2 }
                return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            }
            let first = ordered[0]
            let isCompilation = ordered.contains(where: \.isCompilation)
            let years = ordered.compactMap(\.year).filter { $0 > 0 }
            let totalDuration = ordered.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            let artHash = ordered.compactMap(\.artworkHash).first
            let isLossless = ordered.allSatisfy { $0.isLossless || $0.format.isLossless }
            let isHiRes = ordered.contains { $0.computedIsHiRes || (($0.isLossless || $0.format.isLossless) && ($0.sampleRate > 48000 || $0.bitDepth > 16)) }
            let discCount = max(1, ordered.compactMap(\.discNumber).max() ?? 1)
            let genres = Array(Set(ordered.flatMap(\.genres).filter { !$0.isEmpty }))
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

            summaries.append(AlbumSummary(
                album: first.album,
                albumArtist: first.albumArtistDisplay,
                year: years.min(),
                trackCount: ordered.count,
                totalDurationSeconds: totalDuration,
                artworkHash: artHash,
                isHiRes: isHiRes,
                isLossless: isLossless,
                isCompilation: isCompilation,
                discCount: discCount,
                genres: genres,
                trackIDs: ordered.map(\.id)
            ))
        }

        return summaries.sorted { lhs, rhs in
            let artistCmp = lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
            if artistCmp != .orderedSame { return artistCmp == .orderedAscending }
            // Albums without a year come last, as in a large library.
            let y1 = lhs.year ?? Int.max, y2 = rhs.year ?? Int.max
            if y1 != y2 { return y1 < y2 }
            let albumCmp = lhs.album.localizedStandardCompare(rhs.album)
            if albumCmp != .orderedSame { return albumCmp == .orderedAscending }
            // The buckets come in any order, and the albums must not change places with every new build.
            return lhs.id < rhs.id
        }
    }

    // MARK: - Indexed SQLite Album Summaries (50k–200k+ Track Scale)

    /// Aggregates albums directly inside SQLite via indexed `GROUP BY` without loading full `Track` structs into RAM.
    public nonisolated func fetchAlbumSummaries(
        filter: AlbumQueryFilter = AlbumQueryFilter(),
        sort: AlbumSortOrder = .albumArtist,
        search: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async throws -> [AlbumSummaryRow] {
        if let rows = try await performConcurrentRead({ handle in
            try Self.fetchAlbumSummaries(using: handle, filter: filter, sort: sort, search: search, limit: limit, offset: offset)
        }) {
            return rows
        }
        return try await fetchAlbumSummariesOnActor(filter: filter, sort: sort, search: search, limit: limit, offset: offset)
    }

    private func fetchAlbumSummariesOnActor(
        filter: AlbumQueryFilter,
        sort: AlbumSortOrder,
        search: String?,
        limit: Int?,
        offset: Int?
    ) throws -> [AlbumSummaryRow] {
        try Self.fetchAlbumSummaries(using: try requireHandle(), filter: filter, sort: sort, search: search, limit: limit, offset: offset)
    }

    private nonisolated static func fetchAlbumSummaries(
        using handle: OpaquePointer,
        filter: AlbumQueryFilter,
        sort: AlbumSortOrder,
        search: String?,
        limit: Int?,
        offset: Int?
    ) throws -> [AlbumSummaryRow] {
        var whereClauses: [String] = []
        var whereBinds: [(OpaquePointer, Int32) -> Void] = []

        if !filter.includeOffline {
            whereClauses.append("t.is_offline = 0")
        }
        whereClauses.append("t.album != ''")

        if let sourceID = filter.sourceID {
            whereClauses.append("t.source_id = ?")
            let sid = sourceID.uuidString
            whereBinds.append { stmt, idx in Self.bindText(stmt, idx, sid) }
        }

        if let genre = filter.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
            whereClauses.append("""
            EXISTS (
                SELECT 1 FROM track_multi_values tmv
                WHERE tmv.track_id = t.id AND tmv.field = 'genre' AND tmv.value = ?
            )
            """)
            whereBinds.append { stmt, idx in Self.bindText(stmt, idx, genre) }
        }

        if let artist = filter.artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
            whereClauses.append("(t.album_artist_display COLLATE NOCASE = ? OR t.artist_display COLLATE NOCASE = ?)")
            whereBinds.append { stmt, idx in Self.bindText(stmt, idx, artist) }
            whereBinds.append { stmt, idx in Self.bindText(stmt, idx, artist) }
        }

        if let rawSearch = search?.trimmingCharacters(in: .whitespacesAndNewlines), !rawSearch.isEmpty {
            let escaped = rawSearch
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let pattern = "%\(escaped)%"
            whereClauses.append("(t.album LIKE ? ESCAPE '\\' OR t.album_artist_display LIKE ? ESCAPE '\\' OR t.artist_display LIKE ? ESCAPE '\\')")
            whereBinds.append { stmt, idx in Self.bindText(stmt, idx, pattern) }
            whereBinds.append { stmt, idx in Self.bindText(stmt, idx, pattern) }
            whereBinds.append { stmt, idx in Self.bindText(stmt, idx, pattern) }
        }

        var havingClauses: [String] = []
        var havingBinds: [(OpaquePointer, Int32) -> Void] = []

        switch filter.quality {
        case .all:
            break
        case .lossless:
            havingClauses.append("all_lossless = 1")
        case .hiRes:
            havingClauses.append("any_hires = 1")
        }

        var wantedReleaseTypes = Set(
            filter.releaseTypes
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        if let singleType = filter.releaseType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !singleType.isEmpty {
            wantedReleaseTypes.insert(singleType)
        }
        if !wantedReleaseTypes.isEmpty {
            let sortedTypes = wantedReleaseTypes.sorted()
            let placeholders = Array(repeating: "?", count: sortedTypes.count).joined(separator: ", ")
            havingClauses.append("LOWER(release_type) IN (\(placeholders))")
            for rt in sortedTypes {
                havingBinds.append { stmt, idx in Self.bindText(stmt, idx, rt) }
            }
        }

        let orderBySQL: String
        switch sort {
        case .albumArtist:
            orderBySQL = "eff_artist COLLATE NOCASE ASC, CASE WHEN album_year IS NULL OR album_year <= 0 THEN 999999 ELSE album_year END ASC, t.album COLLATE NOCASE ASC"
        case .albumTitle:
            orderBySQL = "t.album COLLATE NOCASE ASC, eff_artist COLLATE NOCASE ASC"
        case .yearNewest:
            orderBySQL = "COALESCE(album_year, 0) DESC, t.album COLLATE NOCASE ASC"
        case .yearOldest:
            orderBySQL = "CASE WHEN album_year IS NULL OR album_year <= 0 THEN 999999 ELSE album_year END ASC, t.album COLLATE NOCASE ASC"
        case .dateAddedNewest:
            orderBySQL = "latest_added DESC, t.album COLLATE NOCASE ASC"
        case .dateAddedOldest:
            orderBySQL = "latest_added ASC, t.album COLLATE NOCASE ASC"
        case .trackCount:
            orderBySQL = "track_count DESC, t.album COLLATE NOCASE ASC"
        case .duration:
            orderBySQL = "total_duration DESC, t.album COLLATE NOCASE ASC"
        }

        var sql = """
        SELECT
            t.album,
            t.album_artist_display AS eff_artist,
            MIN(CASE WHEN t.year > 0 THEN t.year END) AS album_year,
            COUNT(*) AS track_count,
            SUM(CASE WHEN t.cue_start_seconds IS NOT NULL AND t.cue_end_seconds IS NOT NULL AND t.cue_end_seconds > t.cue_start_seconds
                     THEN t.cue_end_seconds - t.cue_start_seconds
                     ELSE t.duration_seconds END) AS total_duration,
            MAX(CASE WHEN t.artwork_hash IS NOT NULL AND t.artwork_hash != '' THEN t.artwork_hash END) AS artwork_hash,
            MIN(CASE WHEN t.is_lossless = 1 OR t.format IN ('flac','alac','wav','aiff','wavpack','ape','dsf','dff') THEN 1 ELSE 0 END) AS all_lossless,
            MAX(CASE WHEN t.is_hires = 1 OR t.format IN ('dsf','dff') OR ((t.is_lossless = 1 OR t.format IN ('flac','alac','wav','aiff','wavpack','ape','dsf','dff')) AND (t.sample_rate > 48000 OR t.bit_depth > 16)) THEN 1 ELSE 0 END) AS any_hires,
            COALESCE(MAX(CASE WHEN t.album_type IS NOT NULL AND t.album_type != '' THEN t.album_type END), CASE WHEN MAX(t.is_compilation) = 1 THEN 'compilation' ELSE 'studio' END) AS release_type,
            MAX(t.date_added) AS latest_added,
            MAX(t.sample_rate) AS max_sr,
            MAX(t.bit_depth) AS max_bd,
            MIN(t.id) AS rep_track_id,
            \(Self.hasOtherSigns("t.album")) OR \(Self.hasOtherSigns("t.album_artist_display"))
        FROM tracks t
        WHERE \(whereClauses.joined(separator: " AND "))
        GROUP BY t.album COLLATE NOCASE, t.album_artist_display COLLATE NOCASE
        """

        if !havingClauses.isEmpty {
            sql += "\nHAVING \(havingClauses.joined(separator: " AND "))"
        }
        sql += "\nORDER BY \(orderBySQL)"

        let safeLimit = limit.map { max(0, $0) }
        let safeOffset = offset.map { max(0, $0) }
        if safeLimit == 0 {
            return []
        }
        sql += ";"

        let stmt = try Self.prepare(handle, sql: sql)
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        for bind in whereBinds {
            bind(stmt, bindIdx)
            bindIdx += 1
        }
        for bind in havingBinds {
            bind(stmt, bindIdx)
            bindIdx += 1
        }

        let wanted = min(safeOffset ?? 0, Int.max / 2)..<(min(safeOffset ?? 0, Int.max / 2) + min(safeLimit ?? .max, Int.max / 2))
        // An album that is put together has more songs than its parts, so in these orders it belongs somewhere else than its first part.
        let changesPlace = [.trackCount, .duration, .yearNewest, .dateAddedOldest].contains(sort)
        let page = changesPlace ? 0..<(Int.max / 2) : wanted
        var rows: [AlbumSummaryRow] = []
        // SQLite knows the capitals of A to Z only, and an "é" of one sign is another text to it than one of two. The rows it makes
        // of such an album have the same `id`, so they are one album here, as in a library that is held in memory. That is also
        // why it is not told the limit: where a page begins depends on the albums in front of it.
        var albumCount = 0
        var places: [String: Int] = [:]
        var mayGrow = false
        var grown = Set<String>()

        while true {
            // A full page is done when no album on it can be written in another way further down.
            if albumCount >= page.upperBound, !mayGrow { break }
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let mayBeThereAlready = Self.columnBool(stmt, 13)
                if !mayBeThereAlready, !page.contains(albumCount) {
                    albumCount += 1
                    continue
                }
                let albumName = Self.columnString(stmt, 0)
                let albumArtist = Self.columnString(stmt, 1)
                let canonicalID = "\(albumArtist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(albumName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
                let known = mayBeThereAlready ? places[canonicalID] : nil
                if mayBeThereAlready, known == nil { places[canonicalID] = albumCount }
                if !page.contains(known ?? albumCount) {
                    if known == nil { albumCount += 1 }
                    continue
                }
                let year = Self.columnOptionalInt(stmt, 2)
                let trackCount = Self.columnInt(stmt, 3)
                let totalDuration = Self.columnDouble(stmt, 4)
                let artworkHash = Self.columnOptionalString(stmt, 5)
                let isLossless = Self.columnBool(stmt, 6)
                let isHiRes = Self.columnBool(stmt, 7)
                let releaseType = Self.columnString(stmt, 8)
                let dateAdded = Self.columnDate(stmt, 9)
                let maxSampleRate = Self.columnInt(stmt, 10)
                let maxBitDepth = Self.columnInt(stmt, 11)
                let repID = UUID(uuidString: Self.columnString(stmt, 12)) ?? UUID()

                let row = AlbumSummaryRow(
                    id: canonicalID,
                    album: albumName,
                    albumArtist: albumArtist,
                    year: year,
                    trackCount: trackCount,
                    totalDuration: totalDuration,
                    artworkHash: artworkHash,
                    isLossless: isLossless,
                    isHiRes: isHiRes,
                    releaseType: releaseType.isEmpty ? "studio" : releaseType,
                    dateAdded: dateAdded,
                    maxSampleRate: maxSampleRate,
                    maxBitDepth: maxBitDepth,
                    representativeTrackID: repID
                )
                if let known {
                    rows[known - page.lowerBound] = Self.joined(rows[known - page.lowerBound], row)
                    grown.insert(canonicalID)
                    continue
                }
                rows.append(row)
                if mayBeThereAlready { mayGrow = true }
                albumCount += 1
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SonoKeepError.databaseError("fetchAlbumSummaries failed (code \(rc)): \(Self.errorMessage(handle))")
            }
        }
        guard changesPlace else { return rows }
        func comesBefore(_ first: AlbumSummaryRow, _ other: AlbumSummaryRow) -> Bool {
            switch sort {
            case .trackCount: first.trackCount > other.trackCount
            case .duration: first.totalDuration > other.totalDuration
            case .yearNewest: (first.year ?? 0) > (other.year ?? 0)
            default: first.dateAdded < other.dateAdded
            }
        }
        if !grown.isEmpty {
            let moving = rows.filter { grown.contains($0.id) }.sorted(by: comesBefore)
            var ordered: [AlbumSummaryRow] = [], next = 0
            ordered.reserveCapacity(rows.count)
            for row in rows where !grown.contains(row.id) {
                while next < moving.count, comesBefore(moving[next], row) {
                    ordered.append(moving[next])
                    next += 1
                }
                ordered.append(row)
            }
            rows = ordered + moving[next...]
        }
        return Array(rows.dropFirst(wanted.lowerBound).prefix(wanted.count))
    }

    /// Whether a column holds more than plain letters, digits and signs. Only then can a name be written in two ways that SQLite
    /// tells apart.
    private static func hasOtherSigns(_ column: String) -> String { "\(column) GLOB '*[^ -~]*'" }

    /// One album whose name is written in two ways.
    private static func joined(_ first: AlbumSummaryRow, _ other: AlbumSummaryRow) -> AlbumSummaryRow {
        AlbumSummaryRow(
            id: first.id, album: first.album, albumArtist: first.albumArtist,
            year: [first.year, other.year].compactMap { $0 }.min(),
            trackCount: first.trackCount + other.trackCount,
            totalDuration: first.totalDuration + other.totalDuration,
            artworkHash: first.artworkHash ?? other.artworkHash,
            isLossless: first.isLossless && other.isLossless,
            isHiRes: first.isHiRes || other.isHiRes,
            releaseType: first.releaseType == "studio" ? other.releaseType : first.releaseType,
            dateAdded: max(first.dateAdded, other.dateAdded),
            maxSampleRate: max(first.maxSampleRate, other.maxSampleRate),
            maxBitDepth: max(first.maxBitDepth, other.maxBitDepth),
            representativeTrackID: first.representativeTrackID
        )
    }

    /// How the spellings of a name can begin: as it is written, up to its first letter that has capitals or that can be written as
    /// one sign or as several, then with each form of that letter.
    static func beginnings(ofSpellings name: String) -> [String] {
        var start = ""
        for letter in name {
            let forms = [String(letter), letter.lowercased(), letter.uppercased()]
            if letter.isASCII || forms.allSatisfy({ form in
                [form, form.precomposedStringWithCanonicalMapping, form.decomposedStringWithCanonicalMapping].allSatisfy { $0.utf8.elementsEqual(String(letter).utf8) }
            }) {
                start.append(letter)
                continue
            }
            var found: [String] = []
            func add(_ form: String) {
                if !found.contains(where: { $0.utf8.elementsEqual(form.utf8) }) { found.append(form) }
            }
            for form in forms {
                let signs = Array(form.decomposedStringWithCanonicalMapping.unicodeScalars), marks = signs.dropFirst().prefix(4)
                // "ệ" can be one sign, "ê" or "ẹ" and a mark, or "e" and two marks.
                for chosen in 0..<(1 << marks.count) {
                    var text = String.UnicodeScalarView([signs[0]])
                    for (place, mark) in marks.enumerated() where chosen & (1 << place) != 0 { text.append(mark) }
                    let joined = String(text).precomposedStringWithCanonicalMapping
                    if chosen == 0, !marks.isEmpty {
                        for mark in marks { add(start + joined + String(mark)) }
                    } else {
                        add(start + joined)
                    }
                }
            }
            return found
        }
        return [start]
    }

    /// The names as they are written in the library, for a query that tells spellings apart (see `fetchAlbumSummaries`).
    private nonisolated static func storedSpellings(
        using handle: OpaquePointer,
        ofAlbum album: String,
        artists: [String]
    ) throws -> (albums: [String], artists: [String]) {
        func isPlain(_ name: String) -> Bool { name.utf8.allSatisfy { $0 < 0x80 } }
        guard !([album] + artists).allSatisfy(isPlain) else { return ([album], artists) }
        func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let albumKey = key(album), artistKeys = Set(artists.map(key))
        var albums = [album], names = artists
        func add(_ name: String, to list: inout [String]) {
            if !list.contains(where: { $0.utf8.elementsEqual(name.utf8) }) { list.append(name) }
        }
        // The index on albums has all capitals of A to Z in one place. Another letter is looked for where each of its forms
        // stands: reading the whole index took more than a tenth of a second for each album opened in a large Japanese or Russian library.
        let stmt = try Self.prepare(handle, sql: """
        SELECT DISTINCT album COLLATE BINARY, album_artist_display COLLATE BINARY FROM tracks
        WHERE is_offline IN (0, 1) AND album COLLATE NOCASE \(isPlain(album) ? "= ?" : ">= ? AND album COLLATE NOCASE < ?");
        """)
        defer { sqlite3_finalize(stmt) }
        for beginning in isPlain(album) ? [album] : Self.beginnings(ofSpellings: album.trimmingCharacters(in: .whitespacesAndNewlines)) {
            sqlite3_reset(stmt)
            Self.bindText(stmt, 1, beginning)
            if !isPlain(album) { Self.bindText(stmt, 2, beginning + "\u{10FFFF}") }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let name = Self.columnString(stmt, 0), artist = Self.columnString(stmt, 1)
                guard key(name) == albumKey, artistKeys.contains(key(artist)) else { continue }
                add(name, to: &albums)
                add(artist, to: &names)
            }
        }
        return (albums, names)
    }

    /// Fetches all tracks belonging to a specific `(album, albumArtist)` using the composite album index,
    /// ordered by disc number, track number, and title.
    public nonisolated func fetchTracksForAlbum(
        album: String,
        albumArtist: String,
        includeOffline: Bool = true
    ) async throws -> [Track] {
        if let tracks = try await performConcurrentRead({ handle in
            try Self.fetchTracksForAlbum(using: handle, album: album, albumArtist: albumArtist, includeOffline: includeOffline)
        }) {
            return tracks
        }
        return try await fetchTracksForAlbumOnActor(album: album, albumArtist: albumArtist, includeOffline: includeOffline)
    }

    private func fetchTracksForAlbumOnActor(
        album: String,
        albumArtist: String,
        includeOffline: Bool
    ) throws -> [Track] {
        try Self.fetchTracksForAlbum(using: try requireHandle(), album: album, albumArtist: albumArtist, includeOffline: includeOffline)
    }

    private nonisolated static func fetchTracksForAlbum(
        using handle: OpaquePointer,
        album: String,
        albumArtist: String,
        includeOffline: Bool
    ) throws -> [Track] {
        let offlineClause = includeOffline ? "t.is_offline IN (0, 1)" : "t.is_offline = 0"
        // `AlbumGrouper` writes these two names for tags that leave them out or shorten them.
        let artists: [String]
        switch albumArtist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "various artists": artists = ["Various Artists", "Various", "VA", "V.A.", "V/A"]
        case "unknown artist": artists = ["Unknown Artist", ""]
        default: artists = [albumArtist]
        }
        let names = try Self.storedSpellings(using: handle, ofAlbum: album, artists: artists)
        func marks(_ values: [String]) -> String { values.map { _ in "?" }.joined(separator: ", ") }

        let stmt = try Self.prepare(handle, sql: """
        SELECT \(Self.trackListSelectColumnsSQL)
        FROM tracks t
        WHERE \(offlineClause)
          AND t.album COLLATE NOCASE IN (\(marks(names.albums)))
          AND t.album_artist_display COLLATE NOCASE IN (\(marks(names.artists)))
        ORDER BY COALESCE(t.disc_number, 1) ASC,
                 COALESCE(t.track_number, 999999) ASC,
                 t.effective_sort_title COLLATE MAC_LOCALIZED ASC,
                 t.rowid ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        for (index, name) in (names.albums + names.artists).enumerated() {
            Self.bindText(stmt, Int32(index + 1), name)
        }

        var tracks: [Track] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            tracks.append(Self.readTrack(from: stmt, hasOmittedBlobs: true))
        }
        return tracks
    }

    public func fetchClassicalWorks(tracks: [Track]? = nil) throws -> [ClassicalWorkSummary] {
        let sourceTracks = try tracks ?? fetchAllTracks()
        return Self.buildClassicalWorks(from: sourceTracks)
    }

    public nonisolated static func buildClassicalWorks(from tracks: [Track]) -> [ClassicalWorkSummary] {
        var buckets: [String: [Track]] = [:]
        for track in tracks {
            let work = (track.work ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !work.isEmpty else { continue }
            let composer = track.composerDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            let conductor = track.conductorDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
            let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = "\(composer.lowercased())|\(work.lowercased())|\(conductor.lowercased())|\(album.lowercased())"
            buckets[key, default: []].append(track)
        }

        var summaries: [ClassicalWorkSummary] = []
        summaries.reserveCapacity(buckets.count)

        for (_, movements) in buckets {
            // Without a number of its own for every movement, the album's order counts: disc by disc, track by track.
            let isNumberedThrough = Set(movements.compactMap(\.movementNumber)).count == movements.count
            let ordered = movements.sorted { a, b in
                if !isNumberedThrough, a.discNumber ?? 1 != b.discNumber ?? 1 { return a.discNumber ?? 1 < b.discNumber ?? 1 }
                if !isNumberedThrough, a.trackNumber != b.trackNumber { return a.trackNumber ?? Int.max < b.trackNumber ?? Int.max }
                let m1 = a.movementNumber ?? a.trackNumber ?? Int.max
                let m2 = b.movementNumber ?? b.trackNumber ?? Int.max
                if m1 != m2 { return m1 < m2 }
                let d1 = a.discNumber ?? 1
                let d2 = b.discNumber ?? 1
                if d1 != d2 { return d1 < d2 }
                return (a.movement ?? a.displayTitle).localizedStandardCompare(b.movement ?? b.displayTitle) == .orderedAscending
            }
            let first = ordered[0]
            let composer = first.composerDisplay.isEmpty ? "Unknown Composer" : first.composerDisplay
            let totalDuration = ordered.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            summaries.append(ClassicalWorkSummary(
                composer: composer,
                work: first.work ?? "",
                conductor: first.conductorDisplay,
                orchestra: first.orchestra ?? "",
                album: first.album,
                movementCount: ordered.count,
                totalDurationSeconds: totalDuration,
                trackIDs: ordered.map(\.id)
            ))
        }

        return summaries.sorted(by: isClassicalWorkInOrder)
    }

    public nonisolated static func isClassicalWorkInOrder(_ lhs: ClassicalWorkSummary, _ rhs: ClassicalWorkSummary) -> Bool {
        let compCmp = lhs.composer.localizedStandardCompare(rhs.composer)
        if compCmp != .orderedSame { return compCmp == .orderedAscending }
        let workCmp = lhs.work.localizedStandardCompare(rhs.work)
        if workCmp != .orderedSame { return workCmp == .orderedAscending }
        let conductorCmp = lhs.conductor.localizedStandardCompare(rhs.conductor)
        if conductorCmp != .orderedSame { return conductorCmp == .orderedAscending }
        // Piano recordings have none. They must not change places with every new build.
        let albumCmp = lhs.album.localizedStandardCompare(rhs.album)
        return albumCmp != .orderedSame ? albumCmp == .orderedAscending : lhs.id < rhs.id
    }

    public func buildFolderTree(
        tracks: [Track]? = nil,
        sources: [LibrarySource]? = nil
    ) throws -> [FolderTreeNode] {
        let allTracks = try tracks ?? fetchAllTracks()
        let allSources = try sources ?? fetchSources()
        return Self.buildFolderTree(from: allTracks, sources: allSources)
    }

    public nonisolated static func buildFolderTree(
        from tracks: [Track],
        sources: [LibrarySource]
    ) -> [FolderTreeNode] {
        final class MutableNode {
            let name: String
            let path: String
            var directCount: Int = 0
            var offlineCount: Int = 0
            var totalCount: Int = 0
            var forceOffline: Bool = false
            var children: [String: MutableNode] = [:]

            init(name: String, path: String, forceOffline: Bool = false) {
                self.name = name
                self.path = path
                self.forceOffline = forceOffline
            }

            func freeze() -> FolderTreeNode {
                let sortedChildren = children.values
                    .map { $0.freeze() }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                let childTrackTotal = sortedChildren.reduce(0) { $0 + $1.trackCount }
                let combinedTracks = directCount + childTrackTotal
                let offline: Bool
                if forceOffline {
                    offline = true
                } else if combinedTracks == 0 {
                    offline = false
                } else {
                    let allDirectOffline = (directCount == 0) || (offlineCount == directCount)
                    let allChildrenOffline = sortedChildren.allSatisfy(\.isOffline)
                    offline = allDirectOffline && allChildrenOffline
                }
                return FolderTreeNode(
                    name: name,
                    path: path,
                    trackCount: combinedTracks,
                    isOffline: offline,
                    children: sortedChildren
                )
            }
        }

        // Standardize source paths
        let normalizedSources: [(source: LibrarySource, cleanRoot: String)] = sources.map { src in
            let clean = URL(fileURLWithPath: src.rootPath).standardizedFileURL.path
            return (src, clean)
        }.sorted { $0.cleanRoot.count > $1.cleanRoot.count }

        var roots: [String: MutableNode] = [:]
        for (src, cleanRoot) in normalizedSources {
            roots[cleanRoot] = MutableNode(
                name: src.name.isEmpty ? URL(fileURLWithPath: cleanRoot).lastPathComponent : src.name,
                path: cleanRoot,
                forceOffline: !src.isOnline
            )
        }

        /// Songs of one album lie in one folder. A folder's node is looked up once for each source its songs name.
        struct Place: Hashable { let folder: String; let sourceID: UUID? }
        var nodes: [Place: MutableNode] = [:]

        for track in tracks {
            // Cutting off the file name here is much faster than the system's way. Only a path that ends with "/" needs that.
            let cut = track.filePath.utf8.last == 0x2F ? nil : track.filePath.utf8.lastIndex(of: 0x2F)
            let folder = cut.map { String(track.filePath[...$0]) } ?? (track.filePath as NSString).deletingLastPathComponent
            let place = Place(folder: folder, sourceID: track.sourceID)
            if let known = nodes[place] {
                known.directCount += 1
                if track.isOffline { known.offlineCount += 1 }
                continue
            }
            let dirPath = URL(fileURLWithPath: track.filePath).deletingLastPathComponent().standardizedFileURL.path

            // Match to source by sourceID or path prefix
            var matchedRoot: (rootPath: String, node: MutableNode)?
            if let sid = track.sourceID,
               let srcEntry = normalizedSources.first(where: { $0.source.id == sid }),
               let rootNode = roots[srcEntry.cleanRoot],
               dirPath == srcEntry.cleanRoot || dirPath.hasPrefix(srcEntry.cleanRoot + "/") {
                matchedRoot = (srcEntry.cleanRoot, rootNode)
            } else if let srcEntry = normalizedSources.first(where: { dirPath == $0.cleanRoot || dirPath.hasPrefix($0.cleanRoot + "/") }),
                      let rootNode = roots[srcEntry.cleanRoot] {
                matchedRoot = (srcEntry.cleanRoot, rootNode)
            }

            if let (rootPath, rootNode) = matchedRoot {
                let relative: String
                if dirPath == rootPath {
                    relative = ""
                } else {
                    relative = String(dirPath.dropFirst(rootPath.count + 1))
                }
                var current = rootNode
                var currentPath = rootPath
                if !relative.isEmpty {
                    for component in relative.split(separator: "/") {
                        let compStr = String(component)
                        currentPath = currentPath == "/" ? "/\(compStr)" : "\(currentPath)/\(compStr)"
                        if let existing = current.children[compStr] {
                            current = existing
                        } else {
                            let child = MutableNode(name: compStr, path: currentPath)
                            current.children[compStr] = child
                            current = child
                        }
                    }
                }
                current.directCount += 1
                if track.isOffline { current.offlineCount += 1 }
                nodes[place] = current
            } else {
                // Fallback: group by top-level directory component
                let components = dirPath.split(separator: "/").map(String.init)
                guard let first = components.first else { continue }
                let topPath = "/\(first)"
                let topNode: MutableNode
                if let existing = roots[topPath] {
                    topNode = existing
                } else {
                    let node = MutableNode(name: first, path: topPath)
                    roots[topPath] = node
                    topNode = node
                }
                var current = topNode
                var currentPath = topPath
                for comp in components.dropFirst() {
                    currentPath += "/\(comp)"
                    if let existing = current.children[comp] {
                        current = existing
                    } else {
                        let child = MutableNode(name: comp, path: currentPath)
                        current.children[comp] = child
                        current = child
                    }
                }
                current.directCount += 1
                if track.isOffline { current.offlineCount += 1 }
                nodes[place] = current
            }
        }

        return roots.values
            .map { $0.freeze() }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func fetchColumnBrowserValues(
        field: BrowserPaneField,
        tracks: [Track]? = nil,
        virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    ) throws -> [String] {
        let sourceTracks = try tracks ?? fetchAllTracks()
        let sourceNames = try fetchSourceNameMap()
        let engine = VirtualTagEngine.shared

        var unique = Set<String>()
        let decadeDef = virtualTags.first(where: { $0.key == "decade" }) ?? VirtualTagDefinition.builtIns[0]
        let hiResDef = virtualTags.first(where: { $0.key == "hi_res" }) ?? VirtualTagDefinition.builtIns[1]
        let compiledDecade = (field == .decade) ? (try? engine.compile(decadeDef)) : nil
        let compiledHiRes = (field == .hiRes) ? (try? engine.compile(hiResDef)) : nil

        for track in sourceTracks {
            switch field {
            case .genre:
                for g in track.genres where !g.isEmpty { unique.insert(g) }
            case .albumArtist:
                let list = track.albumArtists.isEmpty ? track.artists : track.albumArtists
                for a in list where !a.isEmpty { unique.insert(a) }
            case .artist:
                for a in track.artists where !a.isEmpty { unique.insert(a) }
            case .album:
                if !track.album.isEmpty { unique.insert(track.album) }
            case .composer:
                for c in track.composers where !c.isEmpty { unique.insert(c) }
            case .work:
                if let w = track.work, !w.isEmpty { unique.insert(w) }
            case .conductor:
                for c in track.conductors where !c.isEmpty { unique.insert(c) }
            case .year:
                if let y = track.year, y > 0 { unique.insert(String(y)) }
            case .decade:
                let val = compiledDecade?.evaluate(for: track) ?? engine.evaluate(definition: decadeDef, for: track)
                if !val.isEmpty { unique.insert(val) }
            case .format:
                unique.insert(track.format.displayName)
            case .hiRes:
                let val = compiledHiRes?.evaluate(for: track) ?? engine.evaluate(definition: hiResDef, for: track)
                if !val.isEmpty { unique.insert(val) }
            case .recordLabel:
                if let label = track.recordLabel, !label.isEmpty { unique.insert(label) }
            case .source:
                if let sid = track.sourceID, let name = sourceNames[sid], !name.isEmpty {
                    unique.insert(name)
                }
            }
        }

        return unique.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - SQL Sort Builder

    internal static func orderByClause(for sort: TrackSortSpec) -> String {
        let dir = sort.ascending ? "ASC" : "DESC"
        let primary: String
        switch sort.field {
        case "title":
            primary = "t.effective_sort_title COLLATE MAC_LOCALIZED \(dir), t.effective_sort_album COLLATE MAC_LOCALIZED ASC, COALESCE(t.disc_number, 1) ASC, COALESCE(t.track_number, 999999) ASC"
        case "artist":
            primary = "t.effective_sort_artist COLLATE MAC_LOCALIZED \(dir), t.effective_sort_album COLLATE MAC_LOCALIZED ASC, COALESCE(t.disc_number, 1) ASC, COALESCE(t.track_number, 999999) ASC"
        case "album":
            primary = "t.effective_sort_album COLLATE MAC_LOCALIZED \(dir), t.effective_sort_album_artist COLLATE MAC_LOCALIZED ASC, COALESCE(t.disc_number, 1) ASC, COALESCE(t.track_number, 999999) ASC, t.effective_sort_title COLLATE MAC_LOCALIZED ASC"
        case "albumArtist", "album_artist":
            primary = "t.effective_sort_album_artist COLLATE MAC_LOCALIZED \(dir), COALESCE(t.year, 0) ASC, t.effective_sort_album COLLATE MAC_LOCALIZED ASC, COALESCE(t.disc_number, 1) ASC, COALESCE(t.track_number, 999999) ASC"
        case "genre":
            primary = "t.genre_display COLLATE MAC_LOCALIZED \(dir), t.effective_sort_album_artist COLLATE MAC_LOCALIZED ASC, t.effective_sort_album COLLATE MAC_LOCALIZED ASC"
        case "composer":
            primary = "t.effective_sort_composer COLLATE MAC_LOCALIZED \(dir), COALESCE(t.work, '') COLLATE MAC_LOCALIZED ASC, COALESCE(t.movement_number, 999999) ASC, COALESCE(t.track_number, 999999) ASC"
        case "work":
            primary = "COALESCE(t.work, '') COLLATE MAC_LOCALIZED \(dir), COALESCE(t.movement_number, 999999) ASC"
        case "movement":
            primary = "COALESCE(t.movement, '') COLLATE MAC_LOCALIZED \(dir)"
        case "conductor":
            primary = "t.conductors_json COLLATE MAC_LOCALIZED \(dir)"
        case "trackNumber", "track_number":
            primary = "COALESCE(t.disc_number, 1) \(dir), COALESCE(t.track_number, 999999) \(dir)"
        case "year":
            primary = "COALESCE(t.year, 0) \(dir), t.effective_sort_album COLLATE MAC_LOCALIZED ASC"
        case "duration":
            primary = "t.duration_seconds \(dir)"
        case "format":
            primary = "t.format \(dir), t.sample_rate \(dir), t.bit_depth \(dir)"
        case "bitrate":
            primary = "t.bitrate_kbps \(dir)"
        case "sampleRate", "sample_rate":
            primary = "t.sample_rate \(dir), t.bit_depth \(dir)"
        case "bitDepth", "bit_depth":
            primary = "t.bit_depth \(dir)"
        case "rating":
            primary = "t.rating \(dir), t.effective_sort_title COLLATE MAC_LOCALIZED ASC"
        case "playCount", "play_count":
            primary = "t.play_count \(dir), t.effective_sort_title COLLATE MAC_LOCALIZED ASC"
        case "skipCount", "skip_count":
            primary = "t.skip_count \(dir)"
        case "dateAdded", "date_added":
            primary = "t.date_added \(dir)"
        case "dateModified", "date_modified":
            primary = "t.date_modified \(dir)"
        case "lastPlayed", "last_played":
            primary = "COALESCE(t.last_played, 0) \(dir)"
        case "replayGain", "replaygain":
            primary = "COALESCE(t.replaygain_track_db, -999.0) \(dir)"
        case "dynamicRange", "dynamic_range", "dr":
            primary = "COALESCE(t.dynamic_range_dr, -1) \(dir)"
        case "peakToLoudnessRatio", "plr":
            primary = "COALESCE(t.peak_to_loudness_ratio, -1.0) \(dir)"
        case "filePath", "path":
            primary = "t.file_path COLLATE MAC_LOCALIZED \(dir)"
        default:
            primary = "t.effective_sort_album COLLATE MAC_LOCALIZED \(dir), COALESCE(t.disc_number, 1) ASC, COALESCE(t.track_number, 999999) ASC, t.effective_sort_title COLLATE MAC_LOCALIZED ASC"
        }
        return "\(primary), t.rowid ASC"
    }

    // MARK: - Track Row Binding & Hydration

    private static func bindTrack(_ track: Track, to stmt: OpaquePointer) {
        bindText(stmt, 1, track.id.uuidString)
        bindOptionalText(stmt, 2, track.sourceID?.uuidString)
        bindText(stmt, 3, track.filePath)
        bindOptionalText(stmt, 4, track.volumeUUID)
        bindOptionalText(stmt, 5, track.relativePath)
        sqlite3_bind_int(stmt, 6, track.isOffline ? 1 : 0)

        sqlite3_bind_int64(stmt, 7, track.fileSize)
        bindOptionalText(stmt, 8, track.fileHash)
        bindOptionalText(stmt, 9, track.audioFingerprint)
        sqlite3_bind_double(stmt, 10, track.dateAdded.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 11, track.dateModified.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 12, track.isCorrupt ? 1 : 0)
        bindOptionalText(stmt, 13, track.corruptionReason)

        bindText(stmt, 14, track.format.rawValue)
        bindText(stmt, 15, encodeStringArray(track.tagTypes.map(\.rawValue)))
        bindText(stmt, 16, track.codecName)
        sqlite3_bind_int(stmt, 17, Int32(clamping: track.sampleRate))
        sqlite3_bind_int(stmt, 18, Int32(clamping: track.bitDepth))
        sqlite3_bind_int(stmt, 19, Int32(clamping: track.channels))
        sqlite3_bind_int(stmt, 20, Int32(clamping: track.bitrateKbps))
        sqlite3_bind_double(stmt, 21, track.durationSeconds)
        sqlite3_bind_int(stmt, 22, track.isLossless ? 1 : 0)
        sqlite3_bind_int(stmt, 23, track.isHiRes ? 1 : 0)

        bindOptionalText(stmt, 24, track.cueSheetPath)
        bindOptionalInt(stmt, 25, track.cueTrackNumber)
        bindOptionalDouble(stmt, 26, track.cueStartSeconds)
        bindOptionalDouble(stmt, 27, track.cueEndSeconds)

        bindOptionalDouble(stmt, 28, track.replayGainTrackDb)
        bindOptionalDouble(stmt, 29, track.replayGainTrackPeak)
        bindOptionalDouble(stmt, 30, track.replayGainAlbumDb)
        bindOptionalDouble(stmt, 31, track.replayGainAlbumPeak)
        bindBlob(stmt, 32, encodeWaveform(track.waveformPeaks))

        bindOptionalText(stmt, 33, track.artworkHash)
        sqlite3_bind_int(stmt, 34, Int32(clamping: track.artworkWidth))
        sqlite3_bind_int(stmt, 35, Int32(clamping: track.artworkHeight))
        sqlite3_bind_int(stmt, 36, track.hasFrontCover ? 1 : 0)
        sqlite3_bind_int(stmt, 37, track.hasBackCover ? 1 : 0)
        sqlite3_bind_int(stmt, 38, track.hasBooklet ? 1 : 0)
        bindOptionalText(stmt, 39, track.lyricsPlain)
        bindOptionalText(stmt, 40, track.lyricsSyncedLRC)

        bindText(stmt, 41, track.title)
        bindText(stmt, 42, encodeStringArray(track.artists))
        bindText(stmt, 43, track.album)
        bindText(stmt, 44, encodeStringArray(track.albumArtists))
        bindText(stmt, 45, encodeStringArray(track.genres))
        bindOptionalInt(stmt, 46, track.trackNumber)
        bindOptionalInt(stmt, 47, track.trackTotal)
        bindOptionalInt(stmt, 48, track.discNumber)
        bindOptionalInt(stmt, 49, track.discTotal)
        bindOptionalInt(stmt, 50, track.year)
        bindOptionalInt(stmt, 51, track.originalYear)
        bindOptionalText(stmt, 52, track.releaseDate)
        bindOptionalText(stmt, 53, track.comment)
        bindOptionalText(stmt, 54, track.grouping)
        bindOptionalText(stmt, 55, track.copyright)
        bindOptionalText(stmt, 56, track.isrc)
        bindOptionalText(stmt, 57, track.barcode)
        bindOptionalText(stmt, 58, track.catalogNumber)
        bindOptionalText(stmt, 59, track.recordLabel)
        bindOptionalInt(stmt, 60, track.bpm)
        bindOptionalText(stmt, 61, track.musicalKey)
        sqlite3_bind_int(stmt, 62, track.isCompilation ? 1 : 0)
        sqlite3_bind_int(stmt, 63, track.isGapless ? 1 : 0)

        bindOptionalText(stmt, 64, track.sortTitle)
        bindOptionalText(stmt, 65, track.sortArtist)
        bindOptionalText(stmt, 66, track.sortAlbum)
        bindOptionalText(stmt, 67, track.sortAlbumArtist)
        bindOptionalText(stmt, 68, track.sortComposer)

        bindText(stmt, 69, encodeStringArray(track.composers))
        bindOptionalText(stmt, 70, track.work)
        bindOptionalText(stmt, 71, track.movement)
        bindOptionalInt(stmt, 72, track.movementNumber)
        bindOptionalInt(stmt, 73, track.movementTotal)
        bindText(stmt, 74, encodeStringArray(track.conductors))
        bindText(stmt, 75, encodeStringArray(track.performers))
        bindOptionalText(stmt, 76, track.orchestra)

        bindText(stmt, 77, encodeStringArray(track.moods))
        bindText(stmt, 78, encodeStringArray(track.styles))
        bindText(stmt, 79, encodeCustomFields(track.customFields))

        bindOptionalText(stmt, 80, track.musicBrainzTrackID)
        bindOptionalText(stmt, 81, track.musicBrainzRecordingID)
        bindOptionalText(stmt, 82, track.musicBrainzReleaseID)
        bindOptionalText(stmt, 83, track.musicBrainzArtistID)
        bindOptionalText(stmt, 84, track.discogsReleaseID)

        sqlite3_bind_int(stmt, 85, Int32(clamping: track.rating))
        sqlite3_bind_int(stmt, 86, Int32(clamping: track.playCount))
        sqlite3_bind_int(stmt, 87, Int32(clamping: track.skipCount))
        bindOptionalDate(stmt, 88, track.lastPlayed)
        sqlite3_bind_int(stmt, 89, track.isLoved ? 1 : 0)

        let artistDisp = track.artistDisplay
        let albumArtistDisp = track.albumArtistDisplay
        let genreDisp = track.genreDisplay
        let composerDisp = track.composerDisplay
        bindText(stmt, 90, artistDisp)
        bindText(stmt, 91, albumArtistDisp)
        bindText(stmt, 92, genreDisp)
        bindText(stmt, 93, composerDisp)

        let effTitle = (track.sortTitle?.isEmpty == false ? track.sortTitle! : track.displayTitle)
        let effAlbum = (track.sortAlbum?.isEmpty == false ? track.sortAlbum! : track.album)
        let effArtist = (track.sortArtist?.isEmpty == false ? track.sortArtist! : artistDisp)
        let effAlbumArtist = (track.sortAlbumArtist?.isEmpty == false ? track.sortAlbumArtist! : albumArtistDisp)
        let effComposer = (track.sortComposer?.isEmpty == false ? track.sortComposer! : composerDisp)
        bindText(stmt, 94, effTitle)
        bindText(stmt, 95, effAlbum)
        bindText(stmt, 96, effArtist)
        bindText(stmt, 97, effAlbumArtist)
        bindText(stmt, 98, effComposer)
        bindOptionalInt(stmt, 99, track.dynamicRangeDR)
        bindOptionalDouble(stmt, 100, track.peakToLoudnessRatio)
        bindOptionalText(stmt, 101, track.spectralVerdict)
        bindOptionalDouble(stmt, 102, track.effectiveCutoffHz)
        bindOptionalDouble(stmt, 103, track.resumePositionSeconds)
        bindOptionalText(stmt, 104, track.albumType)
        bindText(stmt, 105, encodeEditedFields(track.userEditedFields))
        sqlite3_bind_int(stmt, 106, track.hasLegacyMetadataGuard ? 1 : 0)
        bindOptionalText(stmt, 107, track.contentSHA256)
        bindText(stmt, 108, track.albumReleaseType.rawValue)
        bindOptionalDate(stmt, 109, track.ratingUpdatedAt)
        bindOptionalDate(stmt, 110, track.lovedUpdatedAt)
        bindOptionalDate(stmt, 111, track.tagsUpdatedAt)
        sqlite3_bind_int(stmt, 112, Int32(clamping: track.playCountSyncedBaseline))
        sqlite3_bind_int(stmt, 113, track.isSkippedInAutomation ? 1 : 0)
    }

    internal static func readTrack(from stmt: OpaquePointer, hasOmittedBlobs: Bool = false) -> Track {
        let id = columnUUID(stmt, 0) ?? UUID()
        let sourceID = columnUUID(stmt, 1)
        let format = AudioFormat(rawValue: columnString(stmt, 13)) ?? .unknown
        let tagTypes = columnStringArray(stmt, 14).compactMap(TagContainerType.init(rawValue:))

        let waveformPeaks: [Float] = hasOmittedBlobs ? [] : decodeWaveform(columnData(stmt, 31))
        let lyricsPlain: String? = hasOmittedBlobs ? nil : columnOptionalString(stmt, 38)
        let lyricsSyncedLRC: String? = hasOmittedBlobs ? nil : columnOptionalString(stmt, 39)
        let hasLyricsFlag: Bool? = hasOmittedBlobs ? (columnBool(stmt, Int32(trackColumnsList.count)) ? true : nil) : nil

        return Track(
            id: id,
            sourceID: sourceID,
            filePath: columnString(stmt, 2),
            volumeUUID: columnOptionalString(stmt, 3),
            relativePath: columnOptionalString(stmt, 4),
            isOffline: columnBool(stmt, 5),
            fileSize: columnFileSize(stmt, 6),
            fileHash: columnOptionalString(stmt, 7),
            audioFingerprint: columnOptionalString(stmt, 8),
            dateAdded: columnDate(stmt, 9),
            dateModified: columnDate(stmt, 10),
            isCorrupt: columnBool(stmt, 11),
            corruptionReason: columnOptionalString(stmt, 12),
            format: format,
            tagTypes: tagTypes,
            codecName: columnString(stmt, 15),
            sampleRate: columnInt(stmt, 16),
            bitDepth: columnInt(stmt, 17),
            channels: columnInt(stmt, 18),
            bitrateKbps: columnInt(stmt, 19),
            durationSeconds: Track.believableSeconds(columnDouble(stmt, 20)) ?? 0,
            isLossless: columnBool(stmt, 21),
            isHiRes: columnBool(stmt, 22),
            cueSheetPath: columnOptionalString(stmt, 23),
            cueTrackNumber: columnOptionalInt(stmt, 24),
            cueStartSeconds: columnOptionalDouble(stmt, 25),
            cueEndSeconds: columnOptionalDouble(stmt, 26),
            replayGainTrackDb: columnOptionalDouble(stmt, 27),
            replayGainTrackPeak: columnOptionalDouble(stmt, 28),
            replayGainAlbumDb: columnOptionalDouble(stmt, 29),
            replayGainAlbumPeak: columnOptionalDouble(stmt, 30),
            dynamicRangeDR: columnOptionalInt(stmt, 98),
            peakToLoudnessRatio: columnOptionalDouble(stmt, 99),
            waveformPeaks: waveformPeaks,
            artworkHash: columnOptionalString(stmt, 32),
            artworkWidth: columnInt(stmt, 33),
            artworkHeight: columnInt(stmt, 34),
            hasFrontCover: columnBool(stmt, 35),
            hasBackCover: columnBool(stmt, 36),
            hasBooklet: columnBool(stmt, 37),
            lyricsPlain: lyricsPlain,
            lyricsSyncedLRC: lyricsSyncedLRC,
            title: columnString(stmt, 40),
            artists: columnStringArray(stmt, 41),
            album: columnString(stmt, 42),
            albumArtists: columnStringArray(stmt, 43),
            genres: columnStringArray(stmt, 44),
            trackNumber: columnOptionalInt(stmt, 45),
            trackTotal: columnOptionalInt(stmt, 46),
            discNumber: columnOptionalInt(stmt, 47),
            discTotal: columnOptionalInt(stmt, 48),
            year: columnOptionalInt(stmt, 49),
            originalYear: columnOptionalInt(stmt, 50),
            releaseDate: columnOptionalString(stmt, 51),
            comment: columnOptionalString(stmt, 52),
            grouping: columnOptionalString(stmt, 53),
            copyright: columnOptionalString(stmt, 54),
            isrc: columnOptionalString(stmt, 55),
            barcode: columnOptionalString(stmt, 56),
            catalogNumber: columnOptionalString(stmt, 57),
            recordLabel: columnOptionalString(stmt, 58),
            bpm: columnOptionalInt(stmt, 59),
            musicalKey: columnOptionalString(stmt, 60),
            isCompilation: columnBool(stmt, 61),
            isGapless: columnBool(stmt, 62),
            sortTitle: columnOptionalString(stmt, 63),
            sortArtist: columnOptionalString(stmt, 64),
            sortAlbum: columnOptionalString(stmt, 65),
            sortAlbumArtist: columnOptionalString(stmt, 66),
            sortComposer: columnOptionalString(stmt, 67),
            composers: columnStringArray(stmt, 68),
            work: columnOptionalString(stmt, 69),
            movement: columnOptionalString(stmt, 70),
            movementNumber: columnOptionalInt(stmt, 71),
            movementTotal: columnOptionalInt(stmt, 72),
            conductors: columnStringArray(stmt, 73),
            performers: columnStringArray(stmt, 74),
            orchestra: columnOptionalString(stmt, 75),
            moods: columnStringArray(stmt, 76),
            styles: columnStringArray(stmt, 77),
            customFields: decodeCustomFields(columnString(stmt, 78)),
            musicBrainzTrackID: columnOptionalString(stmt, 79),
            musicBrainzRecordingID: columnOptionalString(stmt, 80),
            musicBrainzReleaseID: columnOptionalString(stmt, 81),
            musicBrainzArtistID: columnOptionalString(stmt, 82),
            discogsReleaseID: columnOptionalString(stmt, 83),
            rating: columnInt(stmt, 84),
            playCount: columnInt(stmt, 85),
            skipCount: columnInt(stmt, 86),
            lastPlayed: columnOptionalDate(stmt, 87),
            isLoved: columnBool(stmt, 88),
            isSkippedInAutomation: columnBool(stmt, 112),
            hasLyricsFlag: hasLyricsFlag,
            spectralVerdict: columnOptionalString(stmt, 100),
            effectiveCutoffHz: columnOptionalDouble(stmt, 101),
            resumePositionSeconds: columnOptionalDouble(stmt, 102),
            albumType: columnOptionalString(stmt, 103),
            userEditedFields: decodeEditedFields(columnString(stmt, 104)),
            hasLegacyMetadataGuard: columnBool(stmt, 105),
            contentSHA256: columnOptionalString(stmt, 106),
            albumReleaseType: AlbumReleaseType(rawValue: columnString(stmt, 107)) ?? .album,
            ratingUpdatedAt: columnOptionalDate(stmt, 108),
            lovedUpdatedAt: columnOptionalDate(stmt, 109),
            tagsUpdatedAt: columnOptionalDate(stmt, 110),
            playCountSyncedBaseline: columnInt(stmt, 111)
        )
    }
}

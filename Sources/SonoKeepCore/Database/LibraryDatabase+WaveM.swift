import Foundation
import SQLite3

// MARK: - Wave M Side Tables (schema stays v7; created idempotently in fast and full paths)

extension LibraryDatabase {
    static let waveMTableNames: [String] = [
        "map_measurements",
        "credit_occurrence",
        "credit_dirty"
    ]

    static let waveMIndexNames: [String] = [
        "idx_map_measurements_version",
        "idx_credit_occurrence_unique",
        "idx_credit_occurrence_track",
        "idx_credit_occurrence_release"
    ]

    static let waveMSchema = """
        CREATE TABLE IF NOT EXISTS map_measurements (
            track_id TEXT PRIMARY KEY,
            file_size INTEGER NOT NULL DEFAULT 0,
            mtime REAL NOT NULL DEFAULT 0,
            cue_start REAL,
            cue_end REAL,
            analyzer_version INTEGER NOT NULL DEFAULT 1,
            centroid_hz REAL,
            tilt_db_oct REAL,
            measured_dr REAL,
            fingerprint_version INTEGER
        );
        CREATE INDEX IF NOT EXISTS idx_map_measurements_version
            ON map_measurements(analyzer_version, fingerprint_version);

        CREATE TABLE IF NOT EXISTS credit_occurrence (
            entity_kind TEXT NOT NULL,
            entity_key TEXT NOT NULL,
            track_id TEXT NOT NULL,
            role TEXT NOT NULL,
            source_key TEXT NOT NULL,
            raw_value TEXT NOT NULL,
            release_key TEXT
        );
        CREATE UNIQUE INDEX IF NOT EXISTS idx_credit_occurrence_unique
            ON credit_occurrence(entity_kind, entity_key, track_id, role, source_key, raw_value);
        CREATE INDEX IF NOT EXISTS idx_credit_occurrence_track
            ON credit_occurrence(track_id, entity_kind, entity_key);
        CREATE INDEX IF NOT EXISTS idx_credit_occurrence_release
            ON credit_occurrence(release_key, track_id);

        CREATE TABLE IF NOT EXISTS credit_dirty (
            track_id TEXT PRIMARY KEY,
            revision INTEGER NOT NULL DEFAULT 1
        ) WITHOUT ROWID;

        DROP TRIGGER IF EXISTS trg_tracks_credit_dirty_insert;
        DROP TRIGGER IF EXISTS trg_tracks_credit_dirty_update;
        DROP TRIGGER IF EXISTS trg_tracks_credit_dirty_delete;

        CREATE TRIGGER IF NOT EXISTS trg_tracks_credit_dirty_insert_v2
        AFTER INSERT ON tracks
        WHEN EXISTS (SELECT 1 FROM app_preferences WHERE key = 'wave_m_credit_index_cursor')
        BEGIN
            INSERT INTO credit_dirty(track_id, revision)
            VALUES (NEW.id, 1)
            ON CONFLICT(track_id) DO UPDATE SET revision = credit_dirty.revision + 1;
        END;

        CREATE TRIGGER IF NOT EXISTS trg_tracks_credit_dirty_update_v2
        AFTER UPDATE OF artists_json, album_artists_json, composers_json, conductors_json,
                        performers_json, custom_fields_json, orchestra, record_label,
                        catalog_number, album, year, original_year, is_compilation,
                        mb_release_id, discogs_release_id, is_offline, is_corrupt
        ON tracks
        BEGIN
            INSERT INTO credit_dirty(track_id, revision)
            VALUES (NEW.id, 1)
            ON CONFLICT(track_id) DO UPDATE SET revision = credit_dirty.revision + 1;
        END;

        CREATE TRIGGER IF NOT EXISTS trg_tracks_credit_dirty_delete_v2
        AFTER DELETE ON tracks
        BEGIN
            INSERT INTO credit_dirty(track_id, revision)
            VALUES (OLD.id, 1)
            ON CONFLICT(track_id) DO UPDATE SET revision = credit_dirty.revision + 1;
        END;
        """

    private static let creditCursorPreferenceKey = "wave_m_credit_index_cursor"
    private static let creditCursorDoneSentinel = "__DONE__"

    // MARK: - Sound Map Measurements & Keyset-Paged Projections

    public func upsertMapMeasurement(_ record: MapMeasurementRecord) throws {
        try upsertMapMeasurements([record])
    }

    public func upsertMapMeasurements(_ records: [MapMeasurementRecord]) throws {
        guard !records.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("""
            INSERT INTO map_measurements (
                track_id, file_size, mtime, cue_start, cue_end, analyzer_version,
                centroid_hz, tilt_db_oct, measured_dr, fingerprint_version
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(track_id) DO UPDATE SET
                file_size = excluded.file_size,
                mtime = excluded.mtime,
                cue_start = excluded.cue_start,
                cue_end = excluded.cue_end,
                analyzer_version = excluded.analyzer_version,
                centroid_hz = excluded.centroid_hz,
                tilt_db_oct = excluded.tilt_db_oct,
                measured_dr = excluded.measured_dr,
                fingerprint_version = excluded.fingerprint_version;
            """)
            defer { sqlite3_finalize(stmt) }
            for r in records {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, r.trackID.uuidString)
                sqlite3_bind_int64(stmt, 2, r.fileSize)
                sqlite3_bind_double(stmt, 3, r.modificationTime)
                Self.bindOptionalDouble(stmt, 4, r.cueStartSeconds)
                Self.bindOptionalDouble(stmt, 5, r.cueEndSeconds)
                sqlite3_bind_int64(stmt, 6, Int64(r.analyzerVersion))
                Self.bindOptionalDouble(stmt, 7, r.centroidHz)
                Self.bindOptionalDouble(stmt, 8, r.tiltDBPerOctave)
                Self.bindOptionalDouble(stmt, 9, r.measuredDR)
                Self.bindOptionalInt(stmt, 10, r.fingerprintVersion)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func fetchMapMeasurement(trackID: UUID) throws -> MapMeasurementRecord? {
        let stmt = try prepare("""
        SELECT track_id, file_size, mtime, cue_start, cue_end, analyzer_version,
               centroid_hz, tilt_db_oct, measured_dr, fingerprint_version
        FROM map_measurements
        WHERE track_id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let id = UUID(uuidString: Self.columnString(stmt, 0)) else {
            return nil
        }
        return MapMeasurementRecord(
            trackID: id,
            fileSize: Self.columnInt64(stmt, 1),
            modificationTime: Self.columnDouble(stmt, 2),
            cueStartSeconds: Self.columnOptionalDouble(stmt, 3),
            cueEndSeconds: Self.columnOptionalDouble(stmt, 4),
            analyzerVersion: Self.columnInt(stmt, 5),
            centroidHz: Self.columnOptionalDouble(stmt, 6),
            tiltDBPerOctave: Self.columnOptionalDouble(stmt, 7),
            measuredDR: Self.columnOptionalDouble(stmt, 8),
            fingerprintVersion: Self.columnOptionalInt(stmt, 9)
        )
    }

    public func deleteMapMeasurement(trackID: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM map_measurements WHERE track_id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Keyset-paged projection over `tracks` joined with `sonic_features`, `track_harmonic_analysis`,
    /// and `map_measurements` in batches (e.g. 512). Selects compact scalars and 96-byte vectors only:
    /// zero artwork blobs, lyrics, or full `Track` hydration.
    public func mapRows(afterID: UUID?, limit: Int = 512) throws -> [MapRow] {
        let safeLimit = max(1, limit)
        let whereClause = afterID == nil ? "" : "WHERE t.id > ?"
        let sql = """
        SELECT
            t.id,
            t.file_size,
            t.date_modified,
            t.cue_start_seconds,
            t.cue_end_seconds,
            t.cue_track_number,
            t.is_offline,
            t.is_corrupt,
            t.is_skipped_in_automation,
            t.dynamic_range_dr,
            t.bpm,
            t.musical_key,
            t.artist_display,
            t.mb_recording_id,
            sf.vector,
            sf.energy,
            sf.brightness,
            sf.analyzed_at,
            h.file_size,
            h.mtime,
            h.key_index,
            h.confidence,
            h.tuning_cents,
            h.bpm,
            h.bpm_confidence,
            h.analyzer_version,
            mm.file_size,
            mm.mtime,
            mm.cue_start,
            mm.cue_end,
            mm.analyzer_version,
            mm.centroid_hz,
            mm.tilt_db_oct,
            mm.measured_dr,
            mm.fingerprint_version
        FROM tracks t
        LEFT JOIN sonic_features sf ON sf.track_id = t.id
        LEFT JOIN track_harmonic_analysis h ON h.track_id = t.id
        LEFT JOIN map_measurements mm ON mm.track_id = t.id
        \(whereClause)
        ORDER BY t.id ASC
        LIMIT ?;
        """

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        if let afterID {
            Self.bindText(stmt, bindIdx, afterID.uuidString)
            bindIdx += 1
        }
        sqlite3_bind_int64(stmt, bindIdx, Int64(safeLimit))

        var rows: [MapRow] = []
        rows.reserveCapacity(min(safeLimit, 512))

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let trackID = UUID(uuidString: Self.columnString(stmt, 0)) else { continue }
            let fileSize = Self.columnInt64(stmt, 1)
            let dateModified = Self.columnDouble(stmt, 2)
            let cueStart = Self.columnOptionalDouble(stmt, 3)
            let cueEnd = Self.columnOptionalDouble(stmt, 4)
            let cueTrackNumber = Self.columnOptionalInt(stmt, 5)
            let isOffline = Self.columnBool(stmt, 6)
            let isCorrupt = Self.columnBool(stmt, 7)
            let isSkipped = Self.columnBool(stmt, 8)
            let trackDR = Self.columnOptionalInt(stmt, 9).flatMap { $0 > 0 ? Double($0) : nil }
            let tagBPM = Self.columnOptionalInt(stmt, 10).flatMap { ($0 > 0 && $0 <= 400) ? Double($0) : nil }
            let tagKey = Self.columnOptionalString(stmt, 11).flatMap(HarmonicKey.parse)
            let artistKey = CreditID.normalizeKey(Self.columnString(stmt, 12))
            let recordingID = Self.columnOptionalString(stmt, 13)

            let vector = Self.decodeValidatedSonicVector(Self.columnData(stmt, 14))
            let sfEnergy = Self.columnOptionalDouble(stmt, 15)
            let sfBrightness = Self.columnOptionalDouble(stmt, 16)
            let sfExists = sqlite3_column_type(stmt, 17) != SQLITE_NULL
            let sfAnalyzedAt = sfExists ? Self.columnDouble(stmt, 17) : 0.0

            // Freshness check for `track_harmonic_analysis`.
            let harmonicExists = sqlite3_column_type(stmt, 18) != SQLITE_NULL
            var harmonicIsFresh = false
            var hKey: HarmonicKey?
            var hKeyConf = 0.0
            var hTuningCents = 0.0
            var hBPM: Double?
            var hBPMConf = 0.0
            if harmonicExists {
                let hSize = Self.columnInt64(stmt, 18)
                let hMtime = Self.columnDouble(stmt, 19)
                let hVersion = Self.columnInt(stmt, 25)
                harmonicIsFresh = (hSize == fileSize)
                    && (abs(hMtime - dateModified) < 1.0)
                    && (hVersion >= TrackHarmonicAnalysis.currentAnalyzerVersion)
                if harmonicIsFresh {
                    hKey = Self.columnOptionalInt(stmt, 20).flatMap(HarmonicKey.init(keyIndex:))
                    hKeyConf = Self.columnDouble(stmt, 21)
                    hTuningCents = Self.columnDouble(stmt, 22)
                    hBPM = Self.columnOptionalDouble(stmt, 23).flatMap { ($0.isFinite && $0 > 0.0) ? $0 : nil }
                    hBPMConf = Self.columnDouble(stmt, 24)
                }
            }

            // Revision validation for `map_measurements` and legacy `sonic_features`.
            let mmExists = sqlite3_column_type(stmt, 26) != SQLITE_NULL
            var mmMatches = false
            var centroidHz: Double?
            var tiltDBPerOctave: Double?
            var measuredDR: Double?

            if mmExists {
                let mmRecord = MapMeasurementRecord(
                    trackID: trackID,
                    fileSize: Self.columnInt64(stmt, 26),
                    modificationTime: Self.columnDouble(stmt, 27),
                    cueStartSeconds: Self.columnOptionalDouble(stmt, 28),
                    cueEndSeconds: Self.columnOptionalDouble(stmt, 29),
                    analyzerVersion: Self.columnInt(stmt, 30),
                    centroidHz: Self.columnOptionalDouble(stmt, 31),
                    tiltDBPerOctave: Self.columnOptionalDouble(stmt, 32),
                    measuredDR: Self.columnOptionalDouble(stmt, 33),
                    fingerprintVersion: Self.columnOptionalInt(stmt, 34)
                )
                mmMatches = mmRecord.matchesRevision(
                    fileSize: fileSize,
                    modificationTime: dateModified,
                    cueStartSeconds: cueStart,
                    cueEndSeconds: cueEnd
                )
                if mmMatches {
                    centroidHz = mmRecord.centroidHz
                    tiltDBPerOctave = mmRecord.tiltDBPerOctave
                    measuredDR = mmRecord.measuredDR
                }
            }

            let provenance: MapRowProvenance
            if vector == nil {
                provenance = .unmapped
            } else if mmExists {
                provenance = mmMatches ? .measured : .stale
            } else if sfExists {
                // Legacy rows whose analyzed_at predates file modification are stale;
                // other unversioned rows are clearly provisional until rescanned.
                provenance = (sfAnalyzedAt < dateModified - 1e-3) ? .stale : .provisional
            } else {
                provenance = .unmapped
            }

            // Precedence: explicit valid BPM/key tags, else fresh harmonic analysis with confidence >= 0.6.
            // Never infer certainty from `sonic_features.bpm`.
            let resolvedKey: HarmonicKey?
            let resolvedKeyConf: Double
            if let tagKey {
                resolvedKey = tagKey
                resolvedKeyConf = 1.0
            } else if harmonicIsFresh, let hKey, hKeyConf >= SoundMapBuilder.keyConfidenceThreshold {
                resolvedKey = hKey
                resolvedKeyConf = hKeyConf
            } else {
                resolvedKey = nil
                resolvedKeyConf = 0.0
            }

            let resolvedBPM: Double?
            let resolvedBPMConf: Double
            if let tagBPM {
                resolvedBPM = tagBPM
                resolvedBPMConf = 1.0
            } else if harmonicIsFresh, let hBPM, hBPMConf >= SoundMapBuilder.bpmConfidenceThreshold {
                resolvedBPM = hBPM
                resolvedBPMConf = hBPMConf
            } else {
                resolvedBPM = nil
                resolvedBPMConf = 0.0
            }

            let resolvedEnergy: Double = {
                if let vec = vector {
                    return min(1.0, max(0.0, Double(vec.values[22])))
                }
                if let e = sfEnergy, e.isFinite {
                    return min(1.0, max(0.0, e))
                }
                return 0.5
            }()

            let profile = HarmonicTrackProfile(
                trackID: trackID,
                key: resolvedKey,
                keyConfidence: resolvedKeyConf,
                tuningCents: harmonicIsFresh ? hTuningCents : 0.0,
                bpm: resolvedBPM,
                bpmConfidence: resolvedBPMConf,
                energy: resolvedEnergy
            )

            rows.append(
                MapRow(
                    trackID: trackID,
                    vector: vector,
                    provenance: provenance,
                    isAvailable: !isOffline && !isCorrupt,
                    isSkippedInAutomation: isSkipped,
                    dynamicRangeDR: measuredDR ?? trackDR,
                    centroidHz: centroidHz,
                    tiltDBPerOctave: tiltDBPerOctave,
                    brightnessProxy: vector.map { Double($0.values[12]) } ?? sfBrightness,
                    energyProxy: vector.map { Double($0.values[22]) } ?? sfEnergy,
                    harmonicProfile: profile,
                    artistKey: artistKey,
                    recordingID: recordingID,
                    cueTrackNumber: cueTrackNumber
                )
            )
        }
        return rows
    }

    /// Strict 96-byte little-endian `Float32` decode rejecting NaN/Inf and zero-norm vectors.
    private static func decodeValidatedSonicVector(_ data: Data?) -> SonicFeatureVector? {
        guard let data, data.count == SonicFeatureVector.byteCount else { return nil }
        var floats = [Float](repeating: 0.0, count: SonicFeatureVector.dimension)
        var allFinite = true
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else {
                allFinite = false
                return
            }
            for i in 0..<SonicFeatureVector.dimension {
                let bits = base.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                let value = Float(bitPattern: UInt32(littleEndian: bits))
                if !value.isFinite {
                    allFinite = false
                    return
                }
                floats[i] = value
            }
        }
        guard allFinite else { return nil }
        let vec = SonicFeatureVector(rawValues: floats)
        return vec.isNonZero ? vec : nil
    }

    // MARK: - Session Lines Credit Index & Dirty Queue

    /// Marks the specified track IDs dirty in `credit_dirty`, coalescing revisions transactionally.
    public func markCreditDirty(trackIDs: [UUID]) throws {
        guard !trackIDs.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("""
            INSERT OR REPLACE INTO credit_dirty (track_id, revision)
            VALUES (?, COALESCE((SELECT revision FROM credit_dirty WHERE track_id = ?), 0) + 1);
            """)
            defer { sqlite3_finalize(stmt) }
            for id in trackIDs {
                let idStr = id.uuidString
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, idStr)
                Self.bindText(stmt, 2, idStr)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    /// Processes up to `limit` tracks from `credit_dirty` (cleaning deleted orphans and clearing each
    /// dirty row ONLY for the exact revision processed) plus bounded lazy backfill via a stored cursor.
    /// Returns the number of tracks processed in this batch.
    @discardableResult
    public func refreshCreditIndex(limit: Int = 256) throws -> Int {
        let safeLimit = max(1, limit)
        let handle = try requireHandle()
        var processedCount = 0

        try withTransaction {
            processedCount = 0
            // Phase 1: Drain coalesced dirty tracks in deterministic track_id order.
            var dirtyBatch: [(trackID: String, revision: Int64)] = []
            do {
                let stmt = try prepare("SELECT track_id, revision FROM credit_dirty ORDER BY track_id ASC LIMIT ?;")
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, Int64(safeLimit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    dirtyBatch.append((Self.columnString(stmt, 0), Self.columnInt64(stmt, 1)))
                }
            }

            let clearDirtyStmt = try prepare("DELETE FROM credit_dirty WHERE track_id = ? AND revision = ?;")
            defer { sqlite3_finalize(clearDirtyStmt) }

            for item in dirtyBatch {
                try reindexCreditOccurrencesForTrack(trackIDString: item.trackID, handle: handle)
                sqlite3_reset(clearDirtyStmt)
                sqlite3_clear_bindings(clearDirtyStmt)
                Self.bindText(clearDirtyStmt, 1, item.trackID)
                sqlite3_bind_int64(clearDirtyStmt, 2, item.revision)
                guard sqlite3_step(clearDirtyStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
                processedCount += 1
            }

            // Phase 2: Bounded lazy backfill over tracks past the persisted cursor.
            let remaining = safeLimit - processedCount
            guard remaining > 0 else { return }

            let storedCursor = try fetchCreditBackfillCursor()
            if storedCursor == Self.creditCursorDoneSentinel {
                return
            }

            let backfillSQL: String
            if let cursor = storedCursor, !cursor.isEmpty {
                backfillSQL = """
                SELECT t.id FROM tracks t
                WHERE t.id > ?
                  AND NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = t.id)
                ORDER BY t.id ASC
                LIMIT ?;
                """
            } else {
                backfillSQL = """
                SELECT t.id FROM tracks t
                WHERE NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = t.id)
                ORDER BY t.id ASC
                LIMIT ?;
                """
            }

            var backfillIDs: [String] = []
            do {
                let stmt = try prepare(backfillSQL)
                defer { sqlite3_finalize(stmt) }
                if let cursor = storedCursor, !cursor.isEmpty {
                    Self.bindText(stmt, 1, cursor)
                    sqlite3_bind_int64(stmt, 2, Int64(remaining))
                } else {
                    sqlite3_bind_int64(stmt, 1, Int64(remaining))
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    backfillIDs.append(Self.columnString(stmt, 0))
                }
            }

            for trackIDStr in backfillIDs {
                try reindexCreditOccurrencesForTrack(trackIDString: trackIDStr, handle: handle)
                processedCount += 1
            }

            if backfillIDs.count < remaining {
                try saveCreditBackfillCursor(Self.creditCursorDoneSentinel, handle: handle)
            } else if let lastID = backfillIDs.last {
                try saveCreditBackfillCursor(lastID, handle: handle)
            }
        }

        return processedCount
    }

    /// Keyset-paged lookup of non-dirty, non-orphan `CreditOccurrence` rows for `entity`.
    public func creditOccurrences(
        entity: CreditID,
        after cursor: CreditCursor? = nil,
        limit: Int = 512
    ) throws -> [CreditOccurrence] {
        let safeLimit = max(1, limit)
        let cursorPredicate = cursor == nil
            ? ""
            : "AND (co.track_id, co.role, co.source_key, co.raw_value) > (?, ?, ?, ?)"

        let sql = """
        SELECT
            co.entity_kind,
            co.entity_key,
            co.track_id,
            co.role,
            co.source_key,
            co.raw_value,
            co.release_key,
            COALESCE(NULLIF(t.original_year, 0), NULLIF(t.year, 0)),
            t.album,
            t.title,
            t.disc_number,
            t.track_number,
            t.is_offline,
            t.is_corrupt,
            t.is_compilation,
            t.artists_json,
            t.mb_artist_id
        FROM credit_occurrence co
        INNER JOIN tracks t ON t.id = co.track_id
        WHERE co.entity_kind = ?
          AND co.entity_key = ?
          \(cursorPredicate)
          AND NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = co.track_id)
        ORDER BY co.track_id ASC, co.role ASC, co.source_key ASC, co.raw_value ASC
        LIMIT ?;
        """

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, entity.kind.rawValue)
        Self.bindText(stmt, 2, entity.normalizedKey)
        var bindIdx: Int32 = 3
        if let cursor {
            Self.bindText(stmt, bindIdx, cursor.lastTrackID); bindIdx += 1
            Self.bindText(stmt, bindIdx, cursor.lastRole); bindIdx += 1
            Self.bindText(stmt, bindIdx, cursor.lastSourceKey); bindIdx += 1
            Self.bindText(stmt, bindIdx, cursor.lastRawValue); bindIdx += 1
        }
        sqlite3_bind_int64(stmt, bindIdx, Int64(safeLimit))
        return Self.readCreditOccurrences(stmt)
    }

    /// Fetches all non-dirty occurrences attached to `trackIDs` using `idx_credit_occurrence_track`.
    public func creditOccurrences(forTrackIDs trackIDs: [UUID]) throws -> [CreditOccurrence] {
        guard !trackIDs.isEmpty else { return [] }
        let unique = Array(Set(trackIDs.map(\.uuidString))).sorted()
        var results: [CreditOccurrence] = []
        let chunkSize = 400
        var start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(unique.count, start + chunkSize)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = """
            SELECT
                co.entity_kind,
                co.entity_key,
                co.track_id,
                co.role,
                co.source_key,
                co.raw_value,
                co.release_key,
                COALESCE(NULLIF(t.original_year, 0), NULLIF(t.year, 0)),
                t.album,
                t.title,
                t.disc_number,
                t.track_number,
                t.is_offline,
                t.is_corrupt,
                t.is_compilation,
                t.artists_json,
                t.mb_artist_id
            FROM credit_occurrence co
            INNER JOIN tracks t ON t.id = co.track_id
            WHERE co.track_id IN (\(placeholders))
              AND NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = co.track_id)
            ORDER BY co.track_id ASC, co.entity_kind ASC, co.entity_key ASC, co.role ASC;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            for (offset, idStr) in chunk.enumerated() {
                Self.bindText(stmt, Int32(offset + 1), idStr)
            }
            results.append(contentsOf: Self.readCreditOccurrences(stmt))
            start += chunkSize
        }
        return results
    }

    /// Fetches non-dirty occurrences sharing a confirmed `releaseKey` using `idx_credit_occurrence_release`.
    public func creditOccurrences(
        inReleaseKey releaseKey: String,
        excludingTrackID: UUID? = nil,
        limit: Int = 512
    ) throws -> [CreditOccurrence] {
        guard !releaseKey.isEmpty else { return [] }
        let safeLimit = max(1, limit)
        let excludeClause = excludingTrackID == nil ? "" : "AND co.track_id != ?"
        let sql = """
        SELECT
            co.entity_kind,
            co.entity_key,
            co.track_id,
            co.role,
            co.source_key,
            co.raw_value,
            co.release_key,
            COALESCE(NULLIF(t.original_year, 0), NULLIF(t.year, 0)),
            t.album,
            t.title,
            t.disc_number,
            t.track_number,
            t.is_offline,
            t.is_corrupt,
            t.is_compilation,
            t.artists_json,
            t.mb_artist_id
        FROM credit_occurrence co
        INNER JOIN tracks t ON t.id = co.track_id
        WHERE co.release_key = ?
          \(excludeClause)
          AND NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = co.track_id)
        ORDER BY co.track_id ASC, co.entity_kind ASC, co.entity_key ASC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, releaseKey)
        var bindIdx: Int32 = 2
        if let excludingTrackID {
            Self.bindText(stmt, bindIdx, excludingTrackID.uuidString)
            bindIdx += 1
        }
        sqlite3_bind_int64(stmt, bindIdx, Int64(safeLimit))
        return Self.readCreditOccurrences(stmt)
    }

    /// Number of distinct releases associated with `entity` (used for the `0.18 * ln(1 + distinctReleases)` hub penalty).
    public func distinctReleaseCount(for entity: CreditID) throws -> Int {
        let stmt = try prepare("""
        SELECT COUNT(DISTINCT COALESCE(co.release_key, t.album_artist_display || '|' || t.album))
        FROM credit_occurrence co
        INNER JOIN tracks t ON t.id = co.track_id
        WHERE co.entity_kind = ?
          AND co.entity_key = ?
          AND NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = co.track_id);
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, entity.kind.rawValue)
        Self.bindText(stmt, 2, entity.normalizedKey)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Self.columnInt(stmt, 0)
    }

    /// Returns exact credit-index coverage counters (`indexedTracks`, `totalTracks`, `dirtyCount`).
    public func creditIndexCoverage() throws -> (indexedTracks: Int, totalTracks: Int, dirtyCount: Int) {
        let totalStmt = try prepare("SELECT COUNT(*) FROM tracks;")
        defer { sqlite3_finalize(totalStmt) }
        let totalTracks = sqlite3_step(totalStmt) == SQLITE_ROW ? Self.columnInt(totalStmt, 0) : 0

        let dirtyStmt = try prepare("SELECT COUNT(*) FROM credit_dirty;")
        defer { sqlite3_finalize(dirtyStmt) }
        let dirtyCount = sqlite3_step(dirtyStmt) == SQLITE_ROW ? Self.columnInt(dirtyStmt, 0) : 0

        let cursor = try fetchCreditBackfillCursor()
        let indexedTracks: Int
        if cursor == Self.creditCursorDoneSentinel {
            let stmt = try prepare("""
            SELECT COUNT(*) FROM tracks t
            WHERE NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = t.id);
            """)
            defer { sqlite3_finalize(stmt) }
            indexedTracks = sqlite3_step(stmt) == SQLITE_ROW ? Self.columnInt(stmt, 0) : 0
        } else if let cursor, !cursor.isEmpty {
            let stmt = try prepare("""
            SELECT COUNT(*) FROM tracks t
            WHERE t.id <= ?
              AND NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = t.id);
            """)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, cursor)
            indexedTracks = sqlite3_step(stmt) == SQLITE_ROW ? Self.columnInt(stmt, 0) : 0
        } else {
            let stmt = try prepare("""
            SELECT COUNT(DISTINCT co.track_id)
            FROM credit_occurrence co
            INNER JOIN tracks t ON t.id = co.track_id
            WHERE NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = co.track_id);
            """)
            defer { sqlite3_finalize(stmt) }
            indexedTracks = sqlite3_step(stmt) == SQLITE_ROW ? Self.columnInt(stmt, 0) : 0
        }

        return (indexedTracks: indexedTracks, totalTracks: totalTracks, dirtyCount: dirtyCount)
    }

    /// Fetches normalized genres and parsed Camelot key for optional `ThreadQuery` filtering.
    public func creditTrackFilterMetadata(forTrackIDs trackIDs: [UUID]) throws -> [UUID: CreditTrackFilterMetadata] {
        guard !trackIDs.isEmpty else { return [:] }
        let unique = Array(Set(trackIDs.map(\.uuidString))).sorted()
        var out: [UUID: CreditTrackFilterMetadata] = [:]
        let chunkSize = 400
        var start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(unique.count, start + chunkSize)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let stmt = try prepare("""
            SELECT id, genres_json, musical_key
            FROM tracks
            WHERE id IN (\(placeholders));
            """)
            defer { sqlite3_finalize(stmt) }
            for (offset, idStr) in chunk.enumerated() {
                Self.bindText(stmt, Int32(offset + 1), idStr)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = UUID(uuidString: Self.columnString(stmt, 0)) else { continue }
                let genres = Set(Self.decodeStringArray(Self.columnString(stmt, 1)).map(CreditID.normalizeKey).filter { !$0.isEmpty })
                let key = Self.columnOptionalString(stmt, 2).flatMap(HarmonicKey.parse)?.camelotCode
                out[id] = CreditTrackFilterMetadata(genres: genres, camelotKey: key)
            }
            start += chunkSize
        }
        return out
    }

    /// Returns `EXPLAIN QUERY PLAN` lines for the primary credit lookup query (for index-plan verification tests).
    public func explainCreditQueryPlan(for entity: CreditID) throws -> [String] {
        let stmt = try prepare("""
        EXPLAIN QUERY PLAN
        SELECT co.track_id
        FROM credit_occurrence co
        INNER JOIN tracks t ON t.id = co.track_id
        WHERE co.entity_kind = ?
          AND co.entity_key = ?
          AND NOT EXISTS (SELECT 1 FROM credit_dirty cd WHERE cd.track_id = co.track_id)
        ORDER BY co.track_id ASC, co.role ASC, co.source_key ASC, co.raw_value ASC
        LIMIT 64;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, entity.kind.rawValue)
        Self.bindText(stmt, 2, entity.normalizedKey)
        var lines: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            lines.append(Self.columnString(stmt, 3))
        }
        return lines
    }

    // MARK: - Credit Indexing Internals

    private func fetchCreditBackfillCursor() throws -> String? {
        let stmt = try prepare("SELECT value_json FROM app_preferences WHERE key = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, Self.creditCursorPreferenceKey)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let raw = Self.columnString(stmt, 0)
        if let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decodeStored(String.self, from: data) {
            return decoded
        }
        return raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    private func saveCreditBackfillCursor(_ cursor: String, handle: OpaquePointer) throws {
        let encoded = (try? JSONEncoder().encode(cursor)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        let stmt = try prepare("""
        INSERT INTO app_preferences (key, value_json, updated_at)
        VALUES (?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET
            value_json = excluded.value_json,
            updated_at = excluded.updated_at;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, Self.creditCursorPreferenceKey)
        Self.bindText(stmt, 2, encoded)
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    private func reindexCreditOccurrencesForTrack(trackIDString: String, handle: OpaquePointer) throws {
        // Always delete previous occurrences first so deleted tracks clean up orphans completely.
        do {
            let delStmt = try prepare("DELETE FROM credit_occurrence WHERE track_id = ?;")
            defer { sqlite3_finalize(delStmt) }
            Self.bindText(delStmt, 1, trackIDString)
            guard sqlite3_step(delStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
        }

        // Load compact scalar columns from `tracks` (no blobs, no Cartesian joins).
        let trackStmt = try prepare("""
        SELECT orchestra, record_label, catalog_number, year, original_year,
               mb_release_id, discogs_release_id,
               artists_json, album_artists_json, composers_json,
               conductors_json, performers_json, custom_fields_json
        FROM tracks
        WHERE id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(trackStmt) }
        Self.bindText(trackStmt, 1, trackIDString)
        guard sqlite3_step(trackStmt) == SQLITE_ROW else {
            return // Track was deleted; orphan cleanup already completed above.
        }

        let orchestra = Self.columnOptionalString(trackStmt, 0)
        let recordLabel = Self.columnOptionalString(trackStmt, 1)
        let catalogNumber = Self.columnOptionalString(trackStmt, 2)
        let year = Self.columnOptionalInt(trackStmt, 3)
        let originalYear = Self.columnOptionalInt(trackStmt, 4)
        let mbReleaseID = Self.columnOptionalString(trackStmt, 5)
        let discogsReleaseID = Self.columnOptionalString(trackStmt, 6)
        let artistsJSON = Self.columnString(trackStmt, 7)
        let albumArtistsJSON = Self.columnString(trackStmt, 8)
        let composersJSON = Self.columnString(trackStmt, 9)
        let conductorsJSON = Self.columnString(trackStmt, 10)
        let performersJSON = Self.columnString(trackStmt, 11)
        let customFieldsJSON = Self.columnString(trackStmt, 12)

        // Check if this track is explicitly linked to a physical edition.
        var linkedEditionID: String?
        do {
            let linkStmt = try prepare("SELECT edition_id FROM physical_edition_links WHERE track_id = ? ORDER BY edition_id ASC LIMIT 1;")
            defer { sqlite3_finalize(linkStmt) }
            Self.bindText(linkStmt, 1, trackIDString)
            if sqlite3_step(linkStmt) == SQLITE_ROW {
                linkedEditionID = Self.columnOptionalString(linkStmt, 0)
            }
        }

        let releaseKey = Self.confirmedReleaseKey(
            mbReleaseID: mbReleaseID,
            discogsReleaseID: discogsReleaseID,
            physicalEditionID: linkedEditionID,
            recordLabel: recordLabel,
            catalogNumber: catalogNumber,
            year: originalYear ?? year
        )

        // Read `track_multi_values` separately (no Cartesian join with `track_custom_fields`).
        var multiByField: [String: [String]] = [:]
        do {
            let tmvStmt = try prepare("""
            SELECT field, value FROM track_multi_values
            WHERE track_id = ? AND field IN ('artist', 'album_artist', 'composer', 'conductor', 'performer');
            """)
            defer { sqlite3_finalize(tmvStmt) }
            Self.bindText(tmvStmt, 1, trackIDString)
            while sqlite3_step(tmvStmt) == SQLITE_ROW {
                let field = Self.columnString(tmvStmt, 0)
                let val = Self.columnString(tmvStmt, 1)
                if !val.isEmpty {
                    multiByField[field, default: []].append(val)
                }
            }
        }

        // Fall back to `Track`'s source arrays if multi-value table lacks entries for a field.
        if multiByField["artist"] == nil { multiByField["artist"] = Self.decodeStringArray(artistsJSON) }
        if multiByField["album_artist"] == nil { multiByField["album_artist"] = Self.decodeStringArray(albumArtistsJSON) }
        if multiByField["composer"] == nil { multiByField["composer"] = Self.decodeStringArray(composersJSON) }
        if multiByField["conductor"] == nil { multiByField["conductor"] = Self.decodeStringArray(conductorsJSON) }
        if multiByField["performer"] == nil { multiByField["performer"] = Self.decodeStringArray(performersJSON) }

        // Read `track_custom_fields` separately.
        var customPairs: [(key: String, value: String)] = []
        do {
            let tcfStmt = try prepare("SELECT key, value FROM track_custom_fields WHERE track_id = ?;")
            defer { sqlite3_finalize(tcfStmt) }
            Self.bindText(tcfStmt, 1, trackIDString)
            while sqlite3_step(tcfStmt) == SQLITE_ROW {
                let key = Self.columnString(tcfStmt, 0)
                let value = Self.columnString(tcfStmt, 1)
                if !key.isEmpty && !value.isEmpty {
                    customPairs.append((key, value))
                }
            }
        }
        if customPairs.isEmpty {
            let decodedCustom = Self.decodeCustomFields(customFieldsJSON)
            for (k, vals) in decodedCustom {
                for v in vals where !v.isEmpty {
                    customPairs.append((k, v))
                }
            }
        }

        let insStmt = try prepare("""
        INSERT OR IGNORE INTO credit_occurrence (
            entity_kind, entity_key, track_id, role, source_key, raw_value, release_key
        ) VALUES (?, ?, ?, ?, ?, ?, ?);
        """)
        defer { sqlite3_finalize(insStmt) }

        func insertOccurrence(
            kind: CreditEntityKind,
            normalizedKey: String,
            role: CreditRole,
            sourceKey: String,
            rawValue: String
        ) throws {
            guard !normalizedKey.isEmpty else { return }
            sqlite3_reset(insStmt)
            sqlite3_clear_bindings(insStmt)
            Self.bindText(insStmt, 1, kind.rawValue)
            Self.bindText(insStmt, 2, normalizedKey)
            Self.bindText(insStmt, 3, trackIDString)
            Self.bindText(insStmt, 4, role.rawValue)
            Self.bindText(insStmt, 5, sourceKey)
            Self.bindText(insStmt, 6, rawValue)
            Self.bindOptionalText(insStmt, 7, releaseKey)
            guard sqlite3_step(insStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
        }

        // Treat each multi-value element as indivisible (never split on &, /, commas, or "and").
        let fieldRolePairs: [(String, CreditRole)] = [
            ("artist", .artist),
            ("album_artist", .albumArtist),
            ("composer", .composer),
            ("conductor", .conductor),
            ("performer", .performer)
        ]
        for (field, role) in fieldRolePairs {
            for raw in multiByField[field] ?? [] {
                let norm = CreditID.normalizeKey(raw)
                guard !norm.isEmpty else { continue }
                try insertOccurrence(kind: .contributor, normalizedKey: norm, role: role, sourceKey: field, rawValue: raw)
            }
        }

        // Orchestra uses its own typed `.orchestra` kind.
        if let orchestra {
            let norm = CreditID.normalizeKey(orchestra)
            if !norm.isEmpty {
                try insertOccurrence(kind: .orchestra, normalizedKey: norm, role: .orchestra, sourceKey: "orchestra", rawValue: orchestra)
            }
        }

        // Explicit custom-field aliases (`PRODUCER`, `ENGINEER`, `RECORDINGENGINEER`, `SOLOIST`, etc.).
        for pair in customPairs {
            guard let role = CreditRole.role(forCustomFieldKey: pair.key) else { continue }
            let kind: CreditEntityKind = (role == .orchestra) ? .orchestra : .contributor
            let norm = CreditID.normalizeKey(pair.value)
            guard !norm.isEmpty else { continue }
            try insertOccurrence(kind: kind, normalizedKey: norm, role: role, sourceKey: "custom:\(pair.key)", rawValue: pair.value)
        }

        // Publication lines: require nonempty label; catalog series requires nonempty label + alphabetic prefix before serial number.
        if let recordLabel {
            let normLabel = CreditID.normalizeKey(recordLabel)
            if !normLabel.isEmpty {
                try insertOccurrence(kind: .label, normalizedKey: normLabel, role: .label, sourceKey: "record_label", rawValue: recordLabel)
                if let catPrefix = CreditRole.catalogSeriesPrefix(from: catalogNumber),
                   let rawCatalog = catalogNumber {
                    let seriesKey = "\(normLabel)|\(CreditID.normalizeKey(catPrefix))"
                    try insertOccurrence(kind: .catalogSeries, normalizedKey: seriesKey, role: .catalogSeries, sourceKey: "catalog_number", rawValue: rawCatalog)
                }
            }
        }
    }

    /// Derives a defensible confirmed release key ONLY from reliable release IDs or explicit
    /// label + catalog number (+ year). Unknown releases return `nil` so unrelated editions never merge.
    private static func confirmedReleaseKey(
        mbReleaseID: String?,
        discogsReleaseID: String?,
        physicalEditionID: String?,
        recordLabel: String?,
        catalogNumber: String?,
        year: Int?
    ) -> String? {
        if let mb = mbReleaseID.map(CreditID.normalizeKey), !mb.isEmpty {
            return "mb:\(mb)"
        }
        if let discogs = discogsReleaseID.map(CreditID.normalizeKey), !discogs.isEmpty {
            return "discogs:\(discogs)"
        }
        if let phys = physicalEditionID.map(CreditID.normalizeKey), !phys.isEmpty {
            return "phys:\(phys)"
        }
        if let label = recordLabel.map(CreditID.normalizeKey), !label.isEmpty,
           let catalog = catalogNumber.map(CreditID.normalizeKey), !catalog.isEmpty {
            if let yr = year, yr > 0 {
                return "labelcat:\(label)|\(catalog)|\(yr)"
            }
            return "labelcat:\(label)|\(catalog)"
        }
        return nil
    }

    private static func readCreditOccurrences(_ stmt: OpaquePointer) -> [CreditOccurrence] {
        var out: [CreditOccurrence] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let kind = CreditEntityKind(rawValue: columnString(stmt, 0)),
                  let trackID = UUID(uuidString: columnString(stmt, 2)),
                  let role = CreditRole(rawValue: columnString(stmt, 3)) else {
                continue
            }
            let entityKey = columnString(stmt, 1)
            let sourceKey = columnString(stmt, 4)
            let rawValue = columnString(stmt, 5)
            let releaseKey = columnOptionalString(stmt, 6)
            let releaseYear = columnOptionalInt(stmt, 7)
            let albumTitle = columnString(stmt, 8)
            let trackTitle = columnString(stmt, 9)
            let discNumber = columnOptionalInt(stmt, 10)
            let trackNumber = columnOptionalInt(stmt, 11)
            let isOffline = columnBool(stmt, 12)
            let isCorrupt = columnBool(stmt, 13)
            let isCompilation = columnBool(stmt, 14)
            let artistsJSON = columnString(stmt, 15)
            let mbArtistID = columnOptionalString(stmt, 16)

            // Only attach single-artist MBID when the track has an unambiguous single artist entry.
            let externalArtistID: String?
            if role == .artist,
               let mbArtistID,
               !mbArtistID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               decodeStringArray(artistsJSON).count == 1 {
                externalArtistID = mbArtistID.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                externalArtistID = nil
            }

            let entity = CreditID(kind: kind, displayName: rawValue, normalizedKey: entityKey)
            out.append(
                CreditOccurrence(
                    entity: entity,
                    role: role,
                    trackID: trackID,
                    sourceKey: sourceKey,
                    rawValue: rawValue,
                    releaseKey: releaseKey,
                    releaseYear: releaseYear,
                    albumTitle: albumTitle,
                    trackTitle: trackTitle,
                    discNumber: discNumber,
                    trackNumber: trackNumber,
                    isPlayable: !isOffline && !isCorrupt,
                    isCompilation: isCompilation,
                    externalArtistID: externalArtistID
                )
            )
        }
        return out
    }
}

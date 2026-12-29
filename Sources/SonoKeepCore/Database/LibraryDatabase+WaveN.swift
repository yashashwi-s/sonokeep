import Foundation
import SQLite3

// MARK: - Wave N Side Tables (schema stays v7; created idempotently in fast and full paths)

extension LibraryDatabase {
    /// Names of every Wave N side table, checked individually on the v7 reopen fast path.
    static let waveNTableNames: [String] = [
        "track_marginalia",
        "vault_integrity_ledger",
        "hearing_dose_daily",
        "sidecar_tombstones"
    ]

    static let waveNIndexNames: [String] = [
        "idx_track_marginalia_track_ts",
        "idx_vault_ledger_track_verified",
        "idx_vault_ledger_status",
        "idx_hearing_dose_updated",
        "idx_sidecar_tombstones_deleted",
        "idx_play_events_track_played"
    ]

    static let waveNSchema = """
        CREATE TABLE IF NOT EXISTS track_marginalia (
            id TEXT PRIMARY KEY,
            track_id TEXT NOT NULL,
            timestamp_seconds REAL NOT NULL DEFAULT 0,
            note TEXT NOT NULL,
            category TEXT NOT NULL DEFAULT 'listening',
            booklet_page_index INTEGER,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_track_marginalia_track_ts
            ON track_marginalia(track_id, timestamp_seconds ASC);

        CREATE TABLE IF NOT EXISTS vault_integrity_ledger (
            id TEXT PRIMARY KEY,
            track_id TEXT NOT NULL,
            file_path TEXT NOT NULL,
            verified_at REAL NOT NULL,
            flac_md5_valid INTEGER,
            sha256_hex TEXT,
            decoded_pcm_sha256 TEXT,
            status TEXT NOT NULL DEFAULT 'unverified',
            detail TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_vault_ledger_track_verified
            ON vault_integrity_ledger(track_id, verified_at DESC);
        CREATE INDEX IF NOT EXISTS idx_vault_ledger_status
            ON vault_integrity_ledger(status);

        CREATE TABLE IF NOT EXISTS hearing_dose_daily (
            day_key TEXT PRIMARY KEY,
            listening_seconds REAL NOT NULL DEFAULT 0,
            estimated_equivalent_spl_db REAL NOT NULL DEFAULT 0,
            niosh_dose_percent REAL NOT NULL DEFAULT 0,
            who_dose_percent REAL NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_hearing_dose_updated
            ON hearing_dose_daily(updated_at DESC);

        CREATE TABLE IF NOT EXISTS sidecar_tombstones (
            entity_kind TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            deleted_at REAL NOT NULL,
            track_id TEXT,
            album_key TEXT,
            PRIMARY KEY (entity_kind, entity_id)
        );
        CREATE INDEX IF NOT EXISTS idx_sidecar_tombstones_deleted
            ON sidecar_tombstones(deleted_at DESC);

        CREATE INDEX IF NOT EXISTS idx_play_events_track_played
            ON play_events(track_id, played_at);
        """

    /// Idempotently creates any missing Wave N side tables, columns, and indexes on an open SQLite handle.
    internal static func ensureWaveNSchemaLocked(_ handle: OpaquePointer, catalog: SchemaCatalog? = nil) throws {
        let resolvedCatalog = catalog ?? loadSchemaCatalog(handle)
        let missingTable = waveNTableNames.contains { !resolvedCatalog.hasTable($0) }
        let missingIndex = waveNIndexNames.contains { !resolvedCatalog.hasIndex($0) }
        if missingTable || missingIndex {
            try executeRaw(handle, sql: waveNSchema)
        }
        var tombstoneColumns: Set<String> = []
        var infoStmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, "PRAGMA table_info(sidecar_tombstones);", -1, &infoStmt, nil) == SQLITE_OK,
           let stmt = infoStmt {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                tombstoneColumns.insert(columnString(stmt, 1).lowercased())
            }
        }
        if !tombstoneColumns.isEmpty {
            if !tombstoneColumns.contains("track_id") {
                try executeRaw(handle, sql: "ALTER TABLE sidecar_tombstones ADD COLUMN track_id TEXT;")
            }
            if !tombstoneColumns.contains("album_key") {
                try executeRaw(handle, sql: "ALTER TABLE sidecar_tombstones ADD COLUMN album_key TEXT;")
            }
        }
    }

    // MARK: - Track Marginalia CRUD

    private static let marginaliaColumns = """
        id, track_id, timestamp_seconds, note, category, booklet_page_index, created_at, updated_at
        """

    public func upsertTrackMarginalia(_ item: TrackMarginalia) throws {
        try upsertTrackMarginalia([item])
    }

    public func upsertTrackMarginalia(_ items: [TrackMarginalia]) throws {
        guard !items.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("""
            INSERT INTO track_marginalia (\(Self.marginaliaColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                track_id = excluded.track_id,
                timestamp_seconds = excluded.timestamp_seconds,
                note = excluded.note,
                category = excluded.category,
                booklet_page_index = excluded.booklet_page_index,
                updated_at = \(Self.laterEditTimeSQL("track_marginalia.updated_at", "excluded.updated_at"));
            """)
            defer { sqlite3_finalize(stmt) }
            for item in items {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, item.id.uuidString)
                Self.bindText(stmt, 2, item.trackID.uuidString)
                sqlite3_bind_double(stmt, 3, item.timestampSeconds)
                Self.bindText(stmt, 4, item.note)
                Self.bindText(stmt, 5, item.category.rawValue)
                Self.bindOptionalInt(stmt, 6, item.bookletPageIndex)
                sqlite3_bind_double(stmt, 7, item.createdAt.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 8, item.updatedAt.timeIntervalSince1970)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func fetchTrackMarginalia(trackID: UUID) throws -> [TrackMarginalia] {
        let stmt = try prepare("""
        SELECT \(Self.marginaliaColumns)
        FROM track_marginalia
        WHERE track_id = ?
        ORDER BY timestamp_seconds ASC, created_at ASC, id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        return Self.readMarginaliaRows(stmt)
    }

    public func fetchAllTrackMarginalia() throws -> [TrackMarginalia] {
        let stmt = try prepare("""
        SELECT \(Self.marginaliaColumns)
        FROM track_marginalia
        ORDER BY track_id ASC, timestamp_seconds ASC, created_at ASC, id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        return Self.readMarginaliaRows(stmt)
    }

    public func deleteTrackMarginalia(id: UUID, now: Date = Date()) throws {
        try deleteForSync(from: "track_marginalia", id: id.uuidString, kind: SidecarMergeEngine.EntityKind.marginalia,
                          columns: "updated_at, track_id, NULL", now: now)
    }

    public func deleteAllTrackMarginalia(trackID: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM track_marginalia WHERE track_id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    private static func readMarginaliaRows(_ stmt: OpaquePointer) -> [TrackMarginalia] {
        var result: [TrackMarginalia] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: columnString(stmt, 0)),
                  let trackID = UUID(uuidString: columnString(stmt, 1)) else { continue }
            result.append(TrackMarginalia(
                id: id,
                trackID: trackID,
                timestampSeconds: columnDouble(stmt, 2),
                note: columnString(stmt, 3),
                category: MarginaliaCategory(rawValue: columnString(stmt, 4)) ?? .listening,
                bookletPageIndex: columnOptionalInt(stmt, 5),
                createdAt: columnDate(stmt, 6),
                updatedAt: columnDate(stmt, 7)
            ))
        }
        return result
    }

    // MARK: - Vault Integrity Ledger CRUD

    private static let vaultLedgerColumns = """
        id, track_id, file_path, verified_at, flac_md5_valid, sha256_hex, decoded_pcm_sha256, status, detail
        """

    public func upsertVaultLedgerEntry(_ entry: VaultLedgerEntry) throws {
        try upsertVaultLedgerEntries([entry])
    }

    public func upsertVaultLedgerEntries(_ entries: [VaultLedgerEntry]) throws {
        guard !entries.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("""
            INSERT INTO vault_integrity_ledger (\(Self.vaultLedgerColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                track_id = excluded.track_id,
                file_path = excluded.file_path,
                verified_at = excluded.verified_at,
                flac_md5_valid = excluded.flac_md5_valid,
                sha256_hex = excluded.sha256_hex,
                decoded_pcm_sha256 = excluded.decoded_pcm_sha256,
                status = excluded.status,
                detail = excluded.detail;
            """)
            defer { sqlite3_finalize(stmt) }
            for entry in entries {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, entry.id.uuidString)
                Self.bindText(stmt, 2, entry.trackID.uuidString)
                Self.bindText(stmt, 3, entry.filePath)
                sqlite3_bind_double(stmt, 4, entry.verifiedAt.timeIntervalSince1970)
                Self.bindOptionalInt(stmt, 5, entry.flacMD5Valid.map { $0 ? 1 : 0 })
                Self.bindOptionalText(stmt, 6, entry.sha256Hex)
                Self.bindOptionalText(stmt, 7, entry.decodedPCMSHA256)
                Self.bindText(stmt, 8, entry.status.rawValue)
                Self.bindOptionalText(stmt, 9, entry.detail)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func fetchVaultLedgerEntries(trackID: UUID) throws -> [VaultLedgerEntry] {
        let stmt = try prepare("""
        SELECT \(Self.vaultLedgerColumns)
        FROM vault_integrity_ledger
        WHERE track_id = ?
        ORDER BY verified_at DESC, id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        return Self.readVaultLedgerRows(stmt)
    }

    public func fetchLatestVaultLedgerEntry(trackID: UUID) throws -> VaultLedgerEntry? {
        let stmt = try prepare("""
        SELECT \(Self.vaultLedgerColumns)
        FROM vault_integrity_ledger
        WHERE track_id = ?
        ORDER BY verified_at DESC, id ASC
        LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        return Self.readVaultLedgerRows(stmt).first
    }

    public func fetchVaultLedgerEntries(
        status: VaultVerificationStatus? = nil,
        limit: Int? = nil
    ) throws -> [VaultLedgerEntry] {
        var sql = "SELECT \(Self.vaultLedgerColumns) FROM vault_integrity_ledger"
        if status != nil {
            sql += " WHERE status = ?"
        }
        sql += " ORDER BY verified_at DESC, id ASC"
        if let limit, limit >= 0 {
            sql += " LIMIT \(limit)"
        }
        sql += ";"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        if let status {
            Self.bindText(stmt, 1, status.rawValue)
        }
        return Self.readVaultLedgerRows(stmt)
    }

    /// The newest check of every track, newest first. One row per track, unlike the full history.
    public func fetchLatestVaultLedgerEntries() throws -> [VaultLedgerEntry] {
        let stmt = try prepare("""
        SELECT \(Self.vaultLedgerColumns)
        FROM vault_integrity_ledger AS entry
        WHERE NOT EXISTS (
            SELECT 1 FROM vault_integrity_ledger AS newer
            WHERE newer.track_id = entry.track_id
              AND (newer.verified_at > entry.verified_at
                   OR (newer.verified_at = entry.verified_at AND newer.id < entry.id))
        )
        ORDER BY verified_at DESC, id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        return Self.readVaultLedgerRows(stmt)
    }

    /// The newest check in which the file was good, used as the reference for later checks.
    public func fetchLastGoodVaultLedgerEntry(trackID: UUID) throws -> VaultLedgerEntry? {
        let stmt = try prepare("""
        SELECT \(Self.vaultLedgerColumns)
        FROM vault_integrity_ledger
        WHERE track_id = ? AND status = ? AND sha256_hex IS NOT NULL
        ORDER BY verified_at DESC, id ASC
        LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        Self.bindText(stmt, 2, VaultVerificationStatus.verified.rawValue)
        return Self.readVaultLedgerRows(stmt).first
    }

    public func deleteVaultLedgerEntry(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM vault_integrity_ledger WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func deleteVaultLedgerEntries(trackID: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM vault_integrity_ledger WHERE track_id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    private static func readVaultLedgerRows(_ stmt: OpaquePointer) -> [VaultLedgerEntry] {
        var result: [VaultLedgerEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: columnString(stmt, 0)),
                  let trackID = UUID(uuidString: columnString(stmt, 1)) else { continue }
            result.append(VaultLedgerEntry(
                id: id,
                trackID: trackID,
                filePath: columnString(stmt, 2),
                verifiedAt: columnDate(stmt, 3),
                flacMD5Valid: columnOptionalInt(stmt, 4).map { $0 != 0 },
                sha256Hex: columnOptionalString(stmt, 5),
                decodedPCMSHA256: columnOptionalString(stmt, 6),
                status: VaultVerificationStatus(rawValue: columnString(stmt, 7)) ?? .unverified,
                detail: columnOptionalString(stmt, 8)
            ))
        }
        return result
    }

    // MARK: - Hearing Dose Daily CRUD

    private static let hearingDoseColumns = """
        day_key, listening_seconds, estimated_equivalent_spl_db, niosh_dose_percent, who_dose_percent, updated_at
        """

    public func upsertHearingDoseDaily(_ record: HearingDoseDailyRecord) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO hearing_dose_daily (\(Self.hearingDoseColumns))
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(day_key) DO UPDATE SET
            listening_seconds = excluded.listening_seconds,
            estimated_equivalent_spl_db = excluded.estimated_equivalent_spl_db,
            niosh_dose_percent = excluded.niosh_dose_percent,
            who_dose_percent = excluded.who_dose_percent,
            updated_at = excluded.updated_at;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, record.dayKey)
        sqlite3_bind_double(stmt, 2, record.listeningSeconds)
        sqlite3_bind_double(stmt, 3, record.estimatedEquivalentSPLdB)
        sqlite3_bind_double(stmt, 4, record.nioshDosePercent)
        sqlite3_bind_double(stmt, 5, record.whoDosePercent)
        sqlite3_bind_double(stmt, 6, record.updatedAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Accumulates an incremental exposure slice into today's `hearing_dose_daily` row atomically.
    @discardableResult
    public func recordHearingDoseExposure(
        addSeconds: Double,
        atSPLdB: Double,
        now: Date = Date()
    ) throws -> HearingDoseDailyRecord {
        let key = HearingDoseMath.dayKey(for: now)
        return try withTransaction {
            let existing = try fetchHearingDoseDaily(dayKey: key)
            let updated = HearingDoseMath.accumulate(
                existing: existing,
                addSeconds: addSeconds,
                atSPLdB: atSPLdB,
                now: now
            )
            try upsertHearingDoseDaily(updated)
            return updated
        }
    }

    public func fetchHearingDoseDaily(dayKey: String) throws -> HearingDoseDailyRecord? {
        let stmt = try prepare("""
        SELECT \(Self.hearingDoseColumns)
        FROM hearing_dose_daily
        WHERE day_key = ?
        LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, dayKey)
        return Self.readHearingDoseRows(stmt).first
    }

    public func fetchHearingDoseDailyHistory(limit: Int = 30) throws -> [HearingDoseDailyRecord] {
        let safeLimit = max(0, limit)
        let stmt = try prepare("""
        SELECT \(Self.hearingDoseColumns)
        FROM hearing_dose_daily
        ORDER BY day_key DESC
        LIMIT ?;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(safeLimit))
        return Self.readHearingDoseRows(stmt)
    }

    public func deleteHearingDoseDaily(dayKey: String) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM hearing_dose_daily WHERE day_key = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, dayKey)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    private static func readHearingDoseRows(_ stmt: OpaquePointer) -> [HearingDoseDailyRecord] {
        var result: [HearingDoseDailyRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(HearingDoseDailyRecord(
                dayKey: columnString(stmt, 0),
                listeningSeconds: columnDouble(stmt, 1),
                estimatedEquivalentSPLdB: columnDouble(stmt, 2),
                nioshDosePercent: columnDouble(stmt, 3),
                whoDosePercent: columnDouble(stmt, 4),
                updatedAt: columnDate(stmt, 5)
            ))
        }
        return result
    }

    // MARK: - Sidecar Tombstones, Durable Play-Event Dedup & Atomic Bundle Apply

    /// Deletes a row together with its tombstone. The tombstone is always later than the row, also when the row comes
    /// from a device whose clock runs ahead; with an earlier one the next sync would bring the row back.
    /// `columns` names the time of the last change, the track ID and the album key.
    func deleteForSync(
        from table: String, id: String, kind: String, columns: String, now: Date
    ) throws {
        let handle = try requireHandle()
        try withTransaction {
            let find = try prepare("SELECT \(columns) FROM \(table) WHERE id = ?;")
            defer { sqlite3_finalize(find) }
            Self.bindText(find, 1, id)
            if sqlite3_step(find) == SQLITE_ROW {
                try upsertSidecarTombstone(SidecarTombstone(
                    entityKind: kind,
                    entityID: id,
                    deletedAt: SyncMergeEngine.nextMonotonicTimestamp(after: Self.columnDate(find, 0), now: now),
                    trackID: Self.columnOptionalString(find, 1).flatMap(UUID.init(uuidString:)),
                    albumKey: Self.columnOptionalString(find, 2)
                ))
            }
            let delete = try prepare("DELETE FROM \(table) WHERE id = ?;")
            defer { sqlite3_finalize(delete) }
            Self.bindText(delete, 1, id)
            guard sqlite3_step(delete) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
        }
    }

    /// The time to store for a change. Older than the stored one means an edit made here to something that came from a
    /// device whose clock runs ahead (a sync never writes an older row), so it has to count as the later one.
    static func laterEditTimeSQL(_ stored: String, _ new: String) -> String {
        "CASE WHEN \(new) < \(stored) THEN \(stored) + 0.001 ELSE \(new) END"
    }

    /// `date`, or a moment after the deletion if the same thing was deleted later than that by another device's clock.
    public func editTime(afterDeletionOf entityID: String, entityKind: String, date: Date = Date()) throws -> Date {
        let stmt = try prepare("SELECT deleted_at FROM sidecar_tombstones WHERE entity_kind = ? AND entity_id = LOWER(?);")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, SidecarMergeEngine.canonicalEntityKind(entityKind))
        Self.bindText(stmt, 2, entityID.trimmingCharacters(in: .whitespacesAndNewlines))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return date }
        return SyncMergeEngine.nextMonotonicTimestamp(after: Self.columnDate(stmt, 0), now: date)
    }

    /// For Undo of a deletion: forgets the deletion and returns the date for what comes back. It is later than the
    /// deletion, also when that was dated by a device whose clock runs ahead. Otherwise the next sync deletes it again.
    public func takeBackDeletion(of entityID: String, entityKind: String, now: Date = Date()) throws -> Date {
        let date = try editTime(afterDeletionOf: entityID, entityKind: entityKind, date: now)
        try deleteSidecarTombstone(entityKind: entityKind, entityID: entityID)
        return date
    }

    public func upsertSidecarTombstone(_ tombstone: SidecarTombstone) throws {
        try upsertSidecarTombstones([tombstone])
    }

    public func upsertSidecarTombstones(_ tombstones: [SidecarTombstone]) throws {
        guard !tombstones.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("""
            INSERT INTO sidecar_tombstones (entity_kind, entity_id, deleted_at, track_id, album_key)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(entity_kind, entity_id) DO UPDATE SET
                deleted_at = MAX(sidecar_tombstones.deleted_at, excluded.deleted_at),
                track_id = COALESCE(excluded.track_id, sidecar_tombstones.track_id),
                album_key = COALESCE(excluded.album_key, sidecar_tombstones.album_key);
            """)
            defer { sqlite3_finalize(stmt) }
            for tombstone in tombstones {
                let kind = SidecarMergeEngine.canonicalEntityKind(tombstone.entityKind)
                let entityID = tombstone.entityID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !kind.isEmpty, !entityID.isEmpty else { continue }
                let cleanedAlbumKey = tombstone.albumKey?.trimmingCharacters(in: .whitespacesAndNewlines)
                let nonEmptyAlbumKey = (cleanedAlbumKey?.isEmpty == false) ? cleanedAlbumKey : nil
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, kind)
                Self.bindText(stmt, 2, entityID)
                sqlite3_bind_double(stmt, 3, tombstone.deletedAt.timeIntervalSince1970)
                Self.bindOptionalText(stmt, 4, tombstone.trackID?.uuidString)
                Self.bindOptionalText(stmt, 5, nonEmptyAlbumKey)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func fetchSidecarTombstones() throws -> [SidecarTombstone] {
        let stmt = try prepare("""
        SELECT entity_kind, entity_id, deleted_at, track_id, album_key
        FROM sidecar_tombstones
        ORDER BY entity_kind ASC, entity_id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        var result: [SidecarTombstone] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let rawTrackID = Self.columnOptionalString(stmt, 3)
            let rawAlbumKey = Self.columnOptionalString(stmt, 4)
            result.append(SidecarTombstone(
                entityKind: Self.columnString(stmt, 0),
                entityID: Self.columnString(stmt, 1),
                deletedAt: Self.columnDate(stmt, 2),
                trackID: rawTrackID.flatMap(UUID.init(uuidString:)),
                albumKey: rawAlbumKey
            ))
        }
        return result
    }

    public func deleteSidecarTombstone(entityKind: String, entityID: String) throws {
        let handle = try requireHandle()
        let kind = SidecarMergeEngine.canonicalEntityKind(entityKind)
        let stmt = try prepare("DELETE FROM sidecar_tombstones WHERE entity_kind = ? AND LOWER(entity_id) = LOWER(?);")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, kind)
        Self.bindText(stmt, 2, entityID.trimmingCharacters(in: .whitespacesAndNewlines))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Atomically checks for an existing `(track_id, ROUND(played_at))` play event:
    /// - If present and incoming has greater `durationSeconds` or upgrades `completed` (`0 -> 1`), updates the row and returns `true`.
    /// - If present and already equal/newer, returns `false`.
    /// - If absent, inserts cleanly and returns `true`.
    @discardableResult
    public func insertPlayEventIfAbsent(_ event: PlayEventRecord) throws -> Bool {
        let handle = try requireHandle()
        let rawPlayedAtSec = event.playedAt.timeIntervalSince1970
        let playedAtSec = rawPlayedAtSec.isFinite ? rawPlayedAtSec : 0.0
        let targetEpoch = SidecarMergeEngine.safeInt64(playedAtSec)
        let durationSec = event.durationSeconds.isFinite ? max(0.0, event.durationSeconds) : 0.0
        let minEpoch = Double(targetEpoch) - 1.0
        let maxEpoch = Double(targetEpoch) + 1.0

        return try withTransaction {
            let checkStmt = try prepare("""
            SELECT id, played_at, duration_seconds, completed
            FROM play_events
            WHERE LOWER(track_id) = LOWER(?) AND played_at >= ? AND played_at <= ?;
            """)
            defer { sqlite3_finalize(checkStmt) }
            Self.bindText(checkStmt, 1, event.trackID.uuidString)
            sqlite3_bind_double(checkStmt, 2, minEpoch)
            sqlite3_bind_double(checkStmt, 3, maxEpoch)

            while sqlite3_step(checkStmt) == SQLITE_ROW {
                let rowEpoch = SidecarMergeEngine.safeInt64(Self.columnDouble(checkStmt, 1))
                if rowEpoch == targetEpoch {
                    let existingID = Self.columnInt64(checkStmt, 0)
                    let rawExistingDur = Self.columnDouble(checkStmt, 2)
                    let existingDur = rawExistingDur.isFinite ? max(0.0, rawExistingDur) : 0.0
                    let existingCompleted = Self.columnInt(checkStmt, 3) != 0
                    if durationSec > existingDur + 1e-9 || (!existingCompleted && event.completed) {
                        let updateStmt = try prepare("""
                        UPDATE play_events
                        SET duration_seconds = MAX(duration_seconds, ?),
                            completed = MAX(completed, ?)
                        WHERE id = ?;
                        """)
                        defer { sqlite3_finalize(updateStmt) }
                        sqlite3_bind_double(updateStmt, 1, durationSec)
                        sqlite3_bind_int(updateStmt, 2, event.completed ? 1 : 0)
                        sqlite3_bind_int64(updateStmt, 3, existingID)
                        guard sqlite3_step(updateStmt) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(Self.errorMessage(handle))
                        }
                        return true
                    }
                    return false
                }
            }

            let insertStmt = try prepare("""
            INSERT INTO play_events (track_id, played_at, duration_seconds, completed)
            VALUES (?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(insertStmt) }
            Self.bindText(insertStmt, 1, event.trackID.uuidString)
            sqlite3_bind_double(insertStmt, 2, playedAtSec)
            sqlite3_bind_double(insertStmt, 3, durationSec)
            sqlite3_bind_int(insertStmt, 4, event.completed ? 1 : 0)
            guard sqlite3_step(insertStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
            return true
        }
    }

    /// Exports the local SQLite sidecar state (including tombstones and all play events) as an `SKS3SidecarBundle`.
    /// - Parameter last: from `lastPlay(ofMark:)`, for the plays that were added after it only.
    public func fetchLocalSidecarBundle(
        originDeviceID: String = "",
        albumNotes: [AlbumNoteRecord] = [],
        playsAfter last: Int64? = nil
    ) throws -> SKS3SidecarBundle {
        let playEvents = try fetchPlayEvents(after: last)
        let marginalia = try fetchAllTrackMarginalia()
        let dose = try fetchHearingDoseDailyHistory(limit: 3_650)
        let editions = try fetchAllPhysicalEditions()
        var links: [PhysicalEditionLink] = []
        for edition in editions {
            links.append(contentsOf: try fetchPhysicalEditionLinks(editionID: edition.id))
        }
        let bookmarks = try fetchAllBookmarks()
        let loops = try fetchAllPracticeLoops()
        let savedQueues = try fetchSavedQueues()
        let tombstones = try fetchSidecarTombstones()
        return SKS3SidecarBundle(
            originDeviceID: originDeviceID,
            playEvents: playEvents,
            albumNotes: albumNotes,
            physicalEditions: editions,
            physicalEditionLinks: links,
            bookmarks: bookmarks,
            practiceLoops: loops,
            marginalia: marginalia,
            savedQueues: savedQueues,
            hearingDoseRecords: dose,
            tombstones: tombstones
        )
    }

    /// Stands for everything `fetchLocalSidecarBundle` returns. When it is the same as before, nothing has changed, and two
    /// devices need not send each other the whole listening history to find that out. The plays are only added up.
    /// - Parameters:
    ///   - trackIDs: the songs chosen for the other device, `nil` for all.
    ///   - albumKeys: their albums. After a new album name other notes belong to them.
    public func sidecarMark(albumNotes: [AlbumNoteRecord], trackIDs: Set<UUID>? = nil, albumKeys: Set<String>? = nil) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let rest = try encoder.encode(fetchLocalSidecarBundle(
            albumNotes: albumNotes.sorted { $0.albumKey < $1.albumKey }, playsAfter: .max
        ))
        let albums = Data((albumKeys ?? []).sorted().joined(separator: "\n").utf8)
        return [try sumOfPlays(upTo: .max), Self.markOfSongs(trackIDs), Self.stableHash(rest + albums)].joined(separator: "|")
    }

    /// The last play that `mark` knew. What is later is all that is new, because the plays up to it and the choice of songs
    /// are still the same. Otherwise `nil`.
    public func lastPlay(ofMark mark: String?, trackIDs: Set<UUID>? = nil) throws -> Int64? {
        let parts = (mark ?? "").split(separator: "|").map(String.init)
        guard parts.count == 3, parts[1] == Self.markOfSongs(trackIDs),
              let last = parts[0].split(separator: ".").dropFirst().first.flatMap({ Int64($0) }),
              try sumOfPlays(upTo: last) == parts[0] else { return nil }
        return last
    }

    private func sumOfPlays(upTo last: Int64) throws -> String {
        // A play can go to another song, when a song that was there twice becomes one.
        let song = (0..<6).reduce("0") { "(\($0) * 31 + unicode(substr(track_id, \($1 + 1), 1)))" }
        let stmt = try prepare("""
        SELECT COUNT(*), COALESCE(MAX(id), 0), TOTAL(played_at), TOTAL(duration_seconds), TOTAL(completed), TOTAL(id * \(song) % 2147483647)
        FROM play_events WHERE id <= ?;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, last)
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw SonoKeepError.databaseError("Could not add up the plays.") }
        let sums = (2...5).map { String(Self.columnDouble(stmt, Int32($0)).bitPattern, radix: 16) }
        return (["\(Self.columnInt64(stmt, 0))", "\(Self.columnInt64(stmt, 1))"] + sums).joined(separator: ".")
    }

    private static func markOfSongs(_ trackIDs: Set<UUID>?) -> String {
        guard let trackIDs else { return "all" }
        return "\(trackIDs.count).\(stableHash(trackIDs.map(\.uuidString).sorted().joined().utf8))"
    }

    /// `hashValue` differs at every start.
    private static func stableHash(_ bytes: some Sequence<UInt8>) -> String {
        String(bytes.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 16)
    }

    /// Atomically applies a merged `SKS3SidecarBundle` inside a single SQLite transaction:
    /// upserts tombstones, deletes tombstoned rows whose timestamps are `<= deleted_at`,
    /// performs timestamp-guarded upserts, union-merges edition links & bookmarks, and deduplicates play events.
    ///
    /// When `allowedTrackIDs` / `allowedAlbumKeys` are provided (or `includeLibraryWideRecords == false`),
    /// tombstone deletes and upserts are strictly enforced against the authorized scope so out-of-scope
    /// SQLite rows can NEVER be mutated or deleted.
    public func applyMergedSidecarBundle(
        _ merged: SKS3SidecarBundle,
        allowedTrackIDs: Set<UUID>? = nil,
        allowedAlbumKeys: Set<String>? = nil,
        includeLibraryWideRecords: Bool = true
    ) throws {
        let handle = try requireHandle()
        let isScoped = (allowedTrackIDs != nil || allowedAlbumKeys != nil)
        let normalizedAllowedAlbums: Set<String>? = allowedAlbumKeys.map { keys in
            Set(keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        }

        try withTransaction {
            let effectiveBundle: SKS3SidecarBundle
            if isScoped || !includeLibraryWideRecords {
                let localSnapshot = try fetchLocalSidecarBundle(originDeviceID: merged.originDeviceID)
                let localAllowedIDs = SidecarMergeEngine.allowedEntityIDsByKind(
                    from: localSnapshot,
                    allowedTrackIDs: allowedTrackIDs,
                    allowedAlbumKeys: allowedAlbumKeys
                )
                effectiveBundle = SidecarMergeEngine.filter(
                    bundle: merged,
                    allowedTrackIDs: allowedTrackIDs,
                    allowedAlbumKeys: allowedAlbumKeys,
                    includeLibraryWideRecords: includeLibraryWideRecords,
                    allowedEntityIDsByKind: localAllowedIDs
                )
            } else {
                effectiveBundle = merged
            }

            // 1. Upsert incoming tombstones and read the complete tombstone set for deletion enforcement.
            if !effectiveBundle.tombstones.isEmpty {
                try upsertSidecarTombstones(effectiveBundle.tombstones)
            }
            let allTombstones = try fetchSidecarTombstones()
            let tombstonesToDelete: [SidecarTombstone]
            if isScoped || !includeLibraryWideRecords {
                tombstonesToDelete = effectiveBundle.tombstones
            } else {
                tombstonesToDelete = allTombstones
            }

            // 2. Apply tombstone deletions guarded by each row's timestamp AND authorized scope.
            for tombstone in tombstonesToDelete {
                let kind = SidecarMergeEngine.canonicalEntityKind(tombstone.entityKind)
                let deletedSec = tombstone.deletedAt.timeIntervalSince1970
                let cleanEntityID = tombstone.entityID.trimmingCharacters(in: .whitespacesAndNewlines)
                switch kind {
                case SidecarMergeEngine.EntityKind.marginalia:
                    if let allowedTrackIDs {
                        let checkStmt = try prepare("SELECT id, track_id FROM track_marginalia WHERE LOWER(id) = LOWER(?) AND updated_at <= ?;")
                        defer { sqlite3_finalize(checkStmt) }
                        Self.bindText(checkStmt, 1, cleanEntityID)
                        sqlite3_bind_double(checkStmt, 2, deletedSec)
                        var deletableIDs: [String] = []
                        while sqlite3_step(checkStmt) == SQLITE_ROW {
                            let rowID = Self.columnString(checkStmt, 0)
                            if let tid = UUID(uuidString: Self.columnString(checkStmt, 1)), allowedTrackIDs.contains(tid) {
                                deletableIDs.append(rowID)
                            }
                        }
                        if !deletableIDs.isEmpty {
                            let delStmt = try prepare("DELETE FROM track_marginalia WHERE id = ?;")
                            defer { sqlite3_finalize(delStmt) }
                            for rowID in deletableIDs {
                                sqlite3_reset(delStmt)
                                sqlite3_clear_bindings(delStmt)
                                Self.bindText(delStmt, 1, rowID)
                                guard sqlite3_step(delStmt) == SQLITE_DONE else {
                                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                                }
                            }
                        }
                    } else if !isScoped {
                        let stmt = try prepare("DELETE FROM track_marginalia WHERE LOWER(id) = LOWER(?) AND updated_at <= ?;")
                        defer { sqlite3_finalize(stmt) }
                        Self.bindText(stmt, 1, cleanEntityID)
                        sqlite3_bind_double(stmt, 2, deletedSec)
                        guard sqlite3_step(stmt) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(Self.errorMessage(handle))
                        }
                    }

                case SidecarMergeEngine.EntityKind.physicalEdition:
                    if isScoped {
                        let checkEd = try prepare("SELECT id, album_key FROM physical_editions WHERE LOWER(id) = LOWER(?) AND updated_at <= ?;")
                        defer { sqlite3_finalize(checkEd) }
                        Self.bindText(checkEd, 1, cleanEntityID)
                        sqlite3_bind_double(checkEd, 2, deletedSec)
                        var candidateEditions: [(id: String, albumKey: String?)] = []
                        while sqlite3_step(checkEd) == SQLITE_ROW {
                            candidateEditions.append((Self.columnString(checkEd, 0), Self.columnOptionalString(checkEd, 1)))
                        }
                        for candidate in candidateEditions {
                            // Inspect all links on this edition to ensure no out-of-scope track links are destroyed.
                            let linkCheck = try prepare("SELECT track_id FROM physical_edition_links WHERE LOWER(edition_id) = LOWER(?);")
                            defer { sqlite3_finalize(linkCheck) }
                            Self.bindText(linkCheck, 1, candidate.id)
                            var linkedTrackIDs: [UUID] = []
                            var hasUnparseableOrOutOfScopeLink = false
                            while sqlite3_step(linkCheck) == SQLITE_ROW {
                                if let tid = UUID(uuidString: Self.columnString(linkCheck, 0)),
                                   (allowedTrackIDs?.contains(tid) ?? true) {
                                    linkedTrackIDs.append(tid)
                                } else {
                                    hasUnparseableOrOutOfScopeLink = true
                                }
                            }
                            let albumMatches = candidate.albumKey.map {
                                normalizedAllowedAlbums?.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? false
                            } ?? false
                            let allLinksInScope = !linkedTrackIDs.isEmpty && !hasUnparseableOrOutOfScopeLink
                            guard !hasUnparseableOrOutOfScopeLink && (albumMatches || allLinksInScope) else {
                                continue
                            }
                            let delLinks = try prepare("DELETE FROM physical_edition_links WHERE LOWER(edition_id) = LOWER(?);")
                            defer { sqlite3_finalize(delLinks) }
                            Self.bindText(delLinks, 1, candidate.id)
                            guard sqlite3_step(delLinks) == SQLITE_DONE else {
                                throw SonoKeepError.databaseError(Self.errorMessage(handle))
                            }
                            let delEd = try prepare("DELETE FROM physical_editions WHERE id = ?;")
                            defer { sqlite3_finalize(delEd) }
                            Self.bindText(delEd, 1, candidate.id)
                            guard sqlite3_step(delEd) == SQLITE_DONE else {
                                throw SonoKeepError.databaseError(Self.errorMessage(handle))
                            }
                        }
                    } else {
                        let delLinks = try prepare("""
                        DELETE FROM physical_edition_links
                        WHERE LOWER(edition_id) = LOWER(?)
                          AND EXISTS (
                              SELECT 1 FROM physical_editions
                              WHERE LOWER(id) = LOWER(?) AND updated_at <= ?
                          );
                        """)
                        defer { sqlite3_finalize(delLinks) }
                        Self.bindText(delLinks, 1, cleanEntityID)
                        Self.bindText(delLinks, 2, cleanEntityID)
                        sqlite3_bind_double(delLinks, 3, deletedSec)
                        guard sqlite3_step(delLinks) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(Self.errorMessage(handle))
                        }

                        let delEd = try prepare("DELETE FROM physical_editions WHERE LOWER(id) = LOWER(?) AND updated_at <= ?;")
                        defer { sqlite3_finalize(delEd) }
                        Self.bindText(delEd, 1, cleanEntityID)
                        sqlite3_bind_double(delEd, 2, deletedSec)
                        guard sqlite3_step(delEd) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(Self.errorMessage(handle))
                        }
                    }

                case SidecarMergeEngine.EntityKind.physicalEditionLink:
                    let parts = cleanEntityID.split(separator: "|", maxSplits: 1)
                    if parts.count == 2 {
                        let edPart = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                        let trkPart = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if isScoped {
                            guard let allowedTrackIDs,
                                  let trkUUID = UUID(uuidString: trkPart),
                                  allowedTrackIDs.contains(trkUUID) else {
                                continue
                            }
                        }
                        let stmt = try prepare("""
                        DELETE FROM physical_edition_links
                        WHERE LOWER(edition_id) = LOWER(?) AND LOWER(track_id) = LOWER(?) AND created_at <= ?;
                        """)
                        defer { sqlite3_finalize(stmt) }
                        Self.bindText(stmt, 1, edPart)
                        Self.bindText(stmt, 2, trkPart)
                        sqlite3_bind_double(stmt, 3, deletedSec)
                        guard sqlite3_step(stmt) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(Self.errorMessage(handle))
                        }
                    }

                case SidecarMergeEngine.EntityKind.bookmark:
                    if let allowedTrackIDs {
                        let checkStmt = try prepare("SELECT id, track_id FROM track_bookmarks WHERE LOWER(id) = LOWER(?) AND created_at <= ?;")
                        defer { sqlite3_finalize(checkStmt) }
                        Self.bindText(checkStmt, 1, cleanEntityID)
                        sqlite3_bind_double(checkStmt, 2, deletedSec)
                        var deletableIDs: [String] = []
                        while sqlite3_step(checkStmt) == SQLITE_ROW {
                            let rowID = Self.columnString(checkStmt, 0)
                            if let tid = UUID(uuidString: Self.columnString(checkStmt, 1)), allowedTrackIDs.contains(tid) {
                                deletableIDs.append(rowID)
                            }
                        }
                        if !deletableIDs.isEmpty {
                            let delStmt = try prepare("DELETE FROM track_bookmarks WHERE id = ?;")
                            defer { sqlite3_finalize(delStmt) }
                            for rowID in deletableIDs {
                                sqlite3_reset(delStmt)
                                sqlite3_clear_bindings(delStmt)
                                Self.bindText(delStmt, 1, rowID)
                                guard sqlite3_step(delStmt) == SQLITE_DONE else {
                                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                                }
                            }
                        }
                    } else if !isScoped {
                        let stmt = try prepare("DELETE FROM track_bookmarks WHERE LOWER(id) = LOWER(?) AND created_at <= ?;")
                        defer { sqlite3_finalize(stmt) }
                        Self.bindText(stmt, 1, cleanEntityID)
                        sqlite3_bind_double(stmt, 2, deletedSec)
                        guard sqlite3_step(stmt) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(Self.errorMessage(handle))
                        }
                    }

                case SidecarMergeEngine.EntityKind.practiceLoop:
                    if let allowedTrackIDs {
                        let checkStmt = try prepare("SELECT id, track_id FROM track_practice_loops WHERE LOWER(id) = LOWER(?) AND updated_at <= ?;")
                        defer { sqlite3_finalize(checkStmt) }
                        Self.bindText(checkStmt, 1, cleanEntityID)
                        sqlite3_bind_double(checkStmt, 2, deletedSec)
                        var deletableIDs: [String] = []
                        while sqlite3_step(checkStmt) == SQLITE_ROW {
                            let rowID = Self.columnString(checkStmt, 0)
                            if let tid = UUID(uuidString: Self.columnString(checkStmt, 1)), allowedTrackIDs.contains(tid) {
                                deletableIDs.append(rowID)
                            }
                        }
                        if !deletableIDs.isEmpty {
                            let delStmt = try prepare("DELETE FROM track_practice_loops WHERE id = ?;")
                            defer { sqlite3_finalize(delStmt) }
                            for rowID in deletableIDs {
                                sqlite3_reset(delStmt)
                                sqlite3_clear_bindings(delStmt)
                                Self.bindText(delStmt, 1, rowID)
                                guard sqlite3_step(delStmt) == SQLITE_DONE else {
                                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                                }
                            }
                        }
                    } else if !isScoped {
                        let stmt = try prepare("DELETE FROM track_practice_loops WHERE LOWER(id) = LOWER(?) AND updated_at <= ?;")
                        defer { sqlite3_finalize(stmt) }
                        Self.bindText(stmt, 1, cleanEntityID)
                        sqlite3_bind_double(stmt, 2, deletedSec)
                        guard sqlite3_step(stmt) == SQLITE_DONE else {
                            throw SonoKeepError.databaseError(Self.errorMessage(handle))
                        }
                    }

                case SidecarMergeEngine.EntityKind.savedQueue:
                    guard includeLibraryWideRecords else { continue }
                    let stmt = try prepare("DELETE FROM saved_queues WHERE LOWER(id) = LOWER(?) AND updated_at <= ?;")
                    defer { sqlite3_finalize(stmt) }
                    Self.bindText(stmt, 1, cleanEntityID)
                    sqlite3_bind_double(stmt, 2, deletedSec)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }

                case SidecarMergeEngine.EntityKind.hearingDose:
                    guard includeLibraryWideRecords else { continue }
                    let stmt = try prepare("DELETE FROM hearing_dose_daily WHERE LOWER(TRIM(day_key)) = LOWER(TRIM(?)) AND updated_at <= ?;")
                    defer { sqlite3_finalize(stmt) }
                    Self.bindText(stmt, 1, cleanEntityID)
                    sqlite3_bind_double(stmt, 2, deletedSec)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }

                default:
                    break
                }
            }

            // Build fast tombstone lookup to prevent inserting rows suppressed by any persisted tombstone.
            var tombstoneDates: [String: Date] = [:]
            for t in allTombstones {
                let k = "\(SidecarMergeEngine.canonicalEntityKind(t.entityKind))|\(t.entityID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
                if let existing = tombstoneDates[k] {
                    if t.deletedAt > existing { tombstoneDates[k] = t.deletedAt }
                } else {
                    tombstoneDates[k] = t.deletedAt
                }
            }
            func isTombstoned(_ kind: String, _ id: String, updatedAt: Date) -> Bool {
                let k = "\(kind)|\(id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
                if let del = tombstoneDates[k], del >= updatedAt { return true }
                return false
            }

            // 3. Upsert marginalia (timestamp-guarded so older rows never overwrite newer rows).
            let liveMarginalia = effectiveBundle.marginalia.filter {
                !isTombstoned(SidecarMergeEngine.EntityKind.marginalia, $0.id.uuidString, updatedAt: $0.updatedAt)
            }
            if !liveMarginalia.isEmpty {
                let stmt = try prepare("""
                INSERT INTO track_marginalia (\(Self.marginaliaColumns))
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    track_id = excluded.track_id,
                    timestamp_seconds = excluded.timestamp_seconds,
                    note = excluded.note,
                    category = excluded.category,
                    booklet_page_index = excluded.booklet_page_index,
                    updated_at = excluded.updated_at
                WHERE excluded.updated_at >= track_marginalia.updated_at;
                """)
                defer { sqlite3_finalize(stmt) }
                for item in liveMarginalia {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    Self.bindText(stmt, 1, item.id.uuidString)
                    Self.bindText(stmt, 2, item.trackID.uuidString)
                    sqlite3_bind_double(stmt, 3, item.timestampSeconds)
                    Self.bindText(stmt, 4, item.note)
                    Self.bindText(stmt, 5, item.category.rawValue)
                    Self.bindOptionalInt(stmt, 6, item.bookletPageIndex)
                    sqlite3_bind_double(stmt, 7, item.createdAt.timeIntervalSince1970)
                    sqlite3_bind_double(stmt, 8, item.updatedAt.timeIntervalSince1970)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }

            // 4. Upsert hearing dose daily records (timestamp-guarded).
            let liveDose = effectiveBundle.hearingDoseRecords.filter {
                !isTombstoned(SidecarMergeEngine.EntityKind.hearingDose, $0.dayKey, updatedAt: $0.updatedAt)
            }
            if !liveDose.isEmpty {
                let stmt = try prepare("""
                INSERT INTO hearing_dose_daily (\(Self.hearingDoseColumns))
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(day_key) DO UPDATE SET
                    listening_seconds = excluded.listening_seconds,
                    estimated_equivalent_spl_db = excluded.estimated_equivalent_spl_db,
                    niosh_dose_percent = excluded.niosh_dose_percent,
                    who_dose_percent = excluded.who_dose_percent,
                    updated_at = excluded.updated_at
                WHERE excluded.updated_at >= hearing_dose_daily.updated_at;
                """)
                defer { sqlite3_finalize(stmt) }
                for record in liveDose {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    Self.bindText(stmt, 1, record.dayKey)
                    sqlite3_bind_double(stmt, 2, record.listeningSeconds)
                    sqlite3_bind_double(stmt, 3, record.estimatedEquivalentSPLdB)
                    sqlite3_bind_double(stmt, 4, record.nioshDosePercent)
                    sqlite3_bind_double(stmt, 5, record.whoDosePercent)
                    sqlite3_bind_double(stmt, 6, record.updatedAt.timeIntervalSince1970)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }

            // 5. Upsert physical editions (timestamp-guarded).
            let liveEditions = effectiveBundle.physicalEditions.filter {
                !isTombstoned(SidecarMergeEngine.EntityKind.physicalEdition, $0.id.uuidString, updatedAt: $0.updatedAt)
            }
            if !liveEditions.isEmpty {
                let existingEditions = Dictionary(
                    (try fetchAllPhysicalEditions()).map { ($0.id, $0) },
                    uniquingKeysWith: { lhs, rhs in lhs.updatedAt >= rhs.updatedAt ? lhs : rhs }
                )
                let toUpsert = liveEditions.filter { edition in
                    guard let existing = existingEditions[edition.id] else { return true }
                    return edition.updatedAt >= existing.updatedAt
                }
                if !toUpsert.isEmpty {
                    try upsertPhysicalEditions(toUpsert)
                }
            }

            // 6. Union-upsert physical edition links (NEVER deletes existing links for untouched tracks).
            if !effectiveBundle.physicalEditionLinks.isEmpty {
                let existingEditionIDs = Set((try fetchAllPhysicalEditions()).map(\.id))
                let linkStmt = try prepare("""
                INSERT INTO physical_edition_links (edition_id, track_id, role, created_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(edition_id, track_id) DO UPDATE SET
                    role = excluded.role,
                    created_at = excluded.created_at
                WHERE excluded.created_at >= physical_edition_links.created_at;
                """)
                defer { sqlite3_finalize(linkStmt) }
                for link in effectiveBundle.physicalEditionLinks {
                    guard existingEditionIDs.contains(link.editionID) else { continue }
                    guard !isTombstoned(SidecarMergeEngine.EntityKind.physicalEditionLink, link.id, updatedAt: link.createdAt) else {
                        continue
                    }
                    sqlite3_reset(linkStmt)
                    sqlite3_clear_bindings(linkStmt)
                    Self.bindText(linkStmt, 1, link.editionID.uuidString)
                    Self.bindText(linkStmt, 2, link.trackID.uuidString)
                    Self.bindText(linkStmt, 3, link.role.rawValue)
                    sqlite3_bind_double(linkStmt, 4, link.createdAt.timeIntervalSince1970)
                    guard sqlite3_step(linkStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }

            // 7. Union-merge bookmarks preserving unversioned local bookmarks by id and tenth-second position.
            if !effectiveBundle.bookmarks.isEmpty {
                struct BookmarkPosKey: Hashable {
                    let trackID: UUID
                    let tenthSec: Int
                }
                let existingBookmarks = try fetchAllBookmarks()
                var existingDates = Dictionary(existingBookmarks.map { ($0.id, $0.createdAt) }, uniquingKeysWith: { first, _ in first })
                var existingPosKeys = Set(existingBookmarks.map {
                    BookmarkPosKey(
                        trackID: $0.trackID,
                        tenthSec: SidecarMergeEngine.safeInt(max(0.0, $0.positionSeconds.isFinite ? $0.positionSeconds : 0.0) * 10.0)
                    )
                })
                for bm in effectiveBundle.bookmarks {
                    guard !isTombstoned(SidecarMergeEngine.EntityKind.bookmark, bm.id.uuidString, updatedAt: bm.createdAt) else {
                        continue
                    }
                    let posKey = BookmarkPosKey(
                        trackID: bm.trackID,
                        tenthSec: SidecarMergeEngine.safeInt(max(0.0, bm.positionSeconds.isFinite ? bm.positionSeconds : 0.0) * 10.0)
                    )
                    if let date = existingDates[bm.id] {
                        guard bm.createdAt > date else { continue }
                    } else if existingPosKeys.contains(posKey) {
                        continue
                    }
                    try upsertBookmark(bm)
                    existingDates[bm.id] = bm.createdAt
                    existingPosKeys.insert(posKey)
                }
            }

            // 8. Upsert practice loops (timestamp-guarded).
            let liveLoops = effectiveBundle.practiceLoops.filter {
                !isTombstoned(SidecarMergeEngine.EntityKind.practiceLoop, $0.id.uuidString, updatedAt: $0.updatedAt)
            }
            if !liveLoops.isEmpty {
                let existingLoops = Dictionary(
                    (try fetchAllPracticeLoops()).map { ($0.id, $0) },
                    uniquingKeysWith: { lhs, rhs in lhs.updatedAt >= rhs.updatedAt ? lhs : rhs }
                )
                for loop in liveLoops {
                    if let existing = existingLoops[loop.id], loop.updatedAt < existing.updatedAt {
                        continue
                    }
                    try upsertPracticeLoop(loop)
                }
            }

            // 9. Upsert saved queues (timestamp-guarded).
            let liveQueues = effectiveBundle.savedQueues.filter {
                !isTombstoned(SidecarMergeEngine.EntityKind.savedQueue, $0.id.uuidString, updatedAt: $0.updatedAt)
            }
            if !liveQueues.isEmpty {
                let existingQueues = Dictionary(
                    (try fetchSavedQueues()).map { ($0.id, $0) },
                    uniquingKeysWith: { lhs, rhs in lhs.updatedAt >= rhs.updatedAt ? lhs : rhs }
                )
                for queue in liveQueues {
                    if let existing = existingQueues[queue.id], queue.updatedAt < existing.updatedAt {
                        continue
                    }
                    try upsertSavedQueue(queue)
                }
            }

            // 10. Deduplicated play event insertion.
            // Nearly all of them are here already, and looking for each one in the database took seconds at every sync.
            struct Play: Hashable { let trackID: UUID, second: Int64 }
            var here: [Play: PlayEventRecord] = [:]
            if effectiveBundle.playEvents.count > 100 {
                for event in try fetchPlayEvents() {
                    here[Play(trackID: event.trackID, second: SidecarMergeEngine.safeInt64(event.playedAt.timeIntervalSince1970))] = event
                }
            }
            for event in effectiveBundle.playEvents {
                let play = Play(trackID: event.trackID, second: SidecarMergeEngine.safeInt64(event.playedAt.timeIntervalSince1970))
                if let known = here[play], known.durationSeconds >= event.durationSeconds, known.completed || !event.completed {
                    continue
                }
                _ = try insertPlayEventIfAbsent(event)
            }
        }
    }
}

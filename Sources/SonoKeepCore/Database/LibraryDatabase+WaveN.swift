import Foundation
import SQLite3

// MARK: - Wave N Side Tables (schema stays v7; created idempotently in fast and full paths)

extension LibraryDatabase {
    /// Names of every Wave N side table, checked individually on the v7 reopen fast path.
    static let waveNTableNames: [String] = [
        "track_marginalia",
        "vault_integrity_ledger",
        "hearing_dose_daily"
    ]

    static let waveNIndexNames: [String] = [
        "idx_track_marginalia_track_ts",
        "idx_vault_ledger_track_verified",
        "idx_vault_ledger_status",
        "idx_hearing_dose_updated"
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
        """

    /// Idempotently creates any missing Wave N side tables and indexes on an open SQLite handle.
    internal static func ensureWaveNSchemaLocked(_ handle: OpaquePointer) throws {
        let missingTable = waveNTableNames.contains { !tableExists(handle, name: $0) }
        let missingIndex = waveNIndexNames.contains { !indexExists(handle, name: $0) }
        if missingTable || missingIndex {
            try executeRaw(handle, sql: waveNSchema)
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
                updated_at = excluded.updated_at;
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

    public func deleteTrackMarginalia(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM track_marginalia WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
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
}

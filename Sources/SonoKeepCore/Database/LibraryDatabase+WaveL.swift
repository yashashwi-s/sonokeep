import Foundation
import SQLite3

// MARK: - Wave L Side Tables (schema stays v7; created idempotently in fast and full paths)

extension LibraryDatabase {
    /// Names of every Wave L side table, checked one by one on the v7 fast path.
    static let waveLTableNames: [String] = [
        "track_harmonic_analysis",
        "album_sessions",
        "physical_editions",
        "physical_edition_links"
    ]

    static let waveLSchema = """
        CREATE TABLE IF NOT EXISTS track_harmonic_analysis (
            track_id TEXT PRIMARY KEY,
            file_size INTEGER NOT NULL DEFAULT 0,
            mtime REAL NOT NULL DEFAULT 0,
            key_index INTEGER,
            confidence REAL NOT NULL DEFAULT 0,
            second_key_index INTEGER,
            tuning_cents REAL NOT NULL DEFAULT 0,
            bpm REAL,
            bpm_confidence REAL NOT NULL DEFAULT 0,
            analyzer_version INTEGER NOT NULL DEFAULT 1,
            analyzed_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_track_harmonic_analysis_key ON track_harmonic_analysis(key_index);

        CREATE TABLE IF NOT EXISTS album_sessions (
            id TEXT PRIMARY KEY,
            album_key TEXT NOT NULL,
            album_title TEXT NOT NULL DEFAULT '',
            album_artist TEXT NOT NULL DEFAULT '',
            medium TEXT NOT NULL DEFAULT 'vinylLP12',
            started_at REAL NOT NULL,
            ended_at REAL NOT NULL,
            tracks_heard INTEGER NOT NULL DEFAULT 0,
            tracks_total INTEGER NOT NULL DEFAULT 0,
            skipped INTEGER NOT NULL DEFAULT 0,
            side_breaks INTEGER NOT NULL DEFAULT 0,
            heard_in_full INTEGER NOT NULL DEFAULT 0,
            listened_seconds REAL NOT NULL DEFAULT 0,
            longest_pause_seconds REAL NOT NULL DEFAULT 0,
            signal_path_summary TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_album_sessions_started ON album_sessions(started_at DESC);
        CREATE INDEX IF NOT EXISTS idx_album_sessions_album ON album_sessions(album_key);
        CREATE INDEX IF NOT EXISTS idx_album_sessions_full_started ON album_sessions(heard_in_full, started_at);

        CREATE TABLE IF NOT EXISTS physical_editions (
            id TEXT PRIMARY KEY,
            album_key TEXT,
            musicbrainz_release_id TEXT,
            discogs_release_id TEXT,
            artist TEXT NOT NULL DEFAULT '',
            title TEXT NOT NULL DEFAULT '',
            format TEXT NOT NULL,
            format_description TEXT,
            label TEXT,
            catalog_number TEXT,
            barcode TEXT,
            country TEXT,
            release_year INTEGER,
            matrix_runout_json TEXT NOT NULL DEFAULT '[]',
            media_grade TEXT,
            sleeve_grade TEXT,
            acquired_on REAL,
            acquired_from TEXT,
            storage_location TEXT,
            notes TEXT,
            rating INTEGER,
            collection_folder TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_physical_editions_album_key ON physical_editions(album_key);
        CREATE INDEX IF NOT EXISTS idx_physical_editions_barcode ON physical_editions(barcode);
        CREATE INDEX IF NOT EXISTS idx_physical_editions_catalog ON physical_editions(catalog_number);
        CREATE INDEX IF NOT EXISTS idx_physical_editions_discogs ON physical_editions(discogs_release_id);

        CREATE TABLE IF NOT EXISTS physical_edition_links (
            edition_id TEXT NOT NULL REFERENCES physical_editions(id) ON DELETE CASCADE,
            track_id TEXT NOT NULL,
            role TEXT NOT NULL DEFAULT 'matchedRelease',
            created_at REAL NOT NULL,
            PRIMARY KEY (edition_id, track_id)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS idx_physical_edition_links_track ON physical_edition_links(track_id);
        """

    // MARK: - Harmonic Analysis

    private static let harmonicColumns = """
        track_id, file_size, mtime, key_index, confidence, second_key_index, tuning_cents, bpm, bpm_confidence, analyzer_version, analyzed_at
        """

    public func upsertHarmonicAnalysis(_ analysis: TrackHarmonicAnalysis) throws {
        try upsertHarmonicAnalyses([analysis])
    }

    public func upsertHarmonicAnalyses(_ analyses: [TrackHarmonicAnalysis]) throws {
        guard !analyses.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("""
            INSERT INTO track_harmonic_analysis (\(Self.harmonicColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(track_id) DO UPDATE SET
                file_size = excluded.file_size,
                mtime = excluded.mtime,
                key_index = excluded.key_index,
                confidence = excluded.confidence,
                second_key_index = excluded.second_key_index,
                tuning_cents = excluded.tuning_cents,
                bpm = excluded.bpm,
                bpm_confidence = excluded.bpm_confidence,
                analyzer_version = excluded.analyzer_version,
                analyzed_at = excluded.analyzed_at;
            """)
            defer { sqlite3_finalize(stmt) }
            for a in analyses {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, a.trackID.uuidString)
                sqlite3_bind_int64(stmt, 2, a.fileSize)
                sqlite3_bind_double(stmt, 3, a.modificationTime)
                Self.bindOptionalInt(stmt, 4, a.key?.keyIndex)
                sqlite3_bind_double(stmt, 5, a.confidence)
                Self.bindOptionalInt(stmt, 6, a.secondKey?.keyIndex)
                sqlite3_bind_double(stmt, 7, a.tuningCents)
                Self.bindOptionalDouble(stmt, 8, a.bpm)
                sqlite3_bind_double(stmt, 9, a.bpmConfidence)
                sqlite3_bind_int64(stmt, 10, Int64(a.analyzerVersion))
                sqlite3_bind_double(stmt, 11, a.analyzedAt.timeIntervalSince1970)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func fetchHarmonicAnalysis(trackID: UUID) throws -> TrackHarmonicAnalysis? {
        let stmt = try prepare("SELECT \(Self.harmonicColumns) FROM track_harmonic_analysis WHERE track_id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readHarmonicAnalysis(stmt)
    }

    /// Batch fetch keyed by track ID (chunked to stay under SQLite's variable limit).
    public func fetchHarmonicAnalyses(trackIDs: [UUID]) throws -> [UUID: TrackHarmonicAnalysis] {
        guard !trackIDs.isEmpty else { return [:] }
        var result: [UUID: TrackHarmonicAnalysis] = [:]
        let unique = Array(Set(trackIDs.map(\.uuidString))).sorted()
        var start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(unique.count, start + 500)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let stmt = try prepare("SELECT \(Self.harmonicColumns) FROM track_harmonic_analysis WHERE track_id IN (\(placeholders));")
            for (offset, id) in chunk.enumerated() {
                Self.bindText(stmt, Int32(offset + 1), id)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let analysis = Self.readHarmonicAnalysis(stmt) {
                    result[analysis.trackID] = analysis
                }
            }
            sqlite3_finalize(stmt)
            start += 500
        }
        return result
    }

    /// Batch-fetches stored `sonic_features.energy` values keyed by track ID, chunked to stay well
    /// below SQLite's bind-variable limit. Returns finite values clamped to `0...1`.
    public func fetchSonicEnergies(trackIDs: [UUID]) throws -> [UUID: Double] {
        guard !trackIDs.isEmpty else { return [:] }
        var result: [UUID: Double] = [:]
        result.reserveCapacity(trackIDs.count)
        let unique = Array(Set(trackIDs.map(\.uuidString))).sorted()
        let chunkSize = 500
        var start = 0
        while start < unique.count {
            let chunk = Array(unique[start..<min(unique.count, start + chunkSize)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let stmt = try prepare("""
            SELECT track_id, energy FROM sonic_features
            WHERE energy IS NOT NULL AND track_id IN (\(placeholders));
            """)
            defer { sqlite3_finalize(stmt) }
            for (offset, id) in chunk.enumerated() {
                Self.bindText(stmt, Int32(offset + 1), id)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let trackID = UUID(uuidString: Self.columnString(stmt, 0)),
                      let energy = Self.columnOptionalDouble(stmt, 1),
                      energy.isFinite else {
                    continue
                }
                result[trackID] = min(1.0, max(0.0, energy))
            }
            start += chunkSize
        }
        return result
    }

    /// Online, readable tracks with no analysis, an older analyzer version, or a changed file size.
    public func countTracksMissingHarmonicAnalysis(analyzerVersion: Int = TrackHarmonicAnalysis.currentAnalyzerVersion) throws -> Int {
        let stmt = try prepare("""
        SELECT COUNT(*)
        FROM tracks t
        LEFT JOIN track_harmonic_analysis h ON h.track_id = t.id
        WHERE t.is_offline = 0 AND t.is_corrupt = 0
          AND (h.track_id IS NULL OR h.analyzer_version < ? OR h.file_size != t.file_size);
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(analyzerVersion))
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Self.columnInt(stmt, 0)
    }

    /// How many songs have which key, without reading the songs themselves. A measurement below `minimumConfidence`
    /// never replaces a key from the tags.
    public func countSongsByKey(minimumConfidence: Double) throws -> [HarmonicKey: Int] {
        let stmt = try prepare("""
        SELECT t.musical_key, h.key_index, h.confidence >= ?, COUNT(*)
        FROM tracks t
        LEFT JOIN track_harmonic_analysis h ON h.track_id = t.id
        WHERE t.musical_key IS NOT NULL OR h.key_index IS NOT NULL
        GROUP BY 1, 2, 3;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, minimumConfidence)
        var counts: [HarmonicKey: Int] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let tagged = sqlite3_column_type(stmt, 0) == SQLITE_NULL ? nil : HarmonicKey.parse(Self.columnString(stmt, 0))
            let measured = sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : HarmonicKey(keyIndex: Self.columnInt(stmt, 1))
            let isSure = sqlite3_column_int(stmt, 2) != 0
            if let key = tagged == nil || isSure ? measured ?? tagged : tagged {
                counts[key, default: 0] += Self.columnInt(stmt, 3)
            }
        }
        return counts
    }

    public func deleteHarmonicAnalysis(trackID: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM track_harmonic_analysis WHERE track_id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    private static func readHarmonicAnalysis(_ stmt: OpaquePointer) -> TrackHarmonicAnalysis? {
        guard let trackID = UUID(uuidString: columnString(stmt, 0)) else { return nil }
        return TrackHarmonicAnalysis(
            trackID: trackID,
            fileSize: columnInt64(stmt, 1),
            modificationTime: columnDouble(stmt, 2),
            key: columnOptionalInt(stmt, 3).flatMap(HarmonicKey.init(keyIndex:)),
            confidence: columnDouble(stmt, 4),
            secondKey: columnOptionalInt(stmt, 5).flatMap(HarmonicKey.init(keyIndex:)),
            tuningCents: columnDouble(stmt, 6),
            bpm: columnOptionalDouble(stmt, 7),
            bpmConfidence: columnDouble(stmt, 8),
            analyzerVersion: columnInt(stmt, 9),
            analyzedAt: columnDate(stmt, 10)
        )
    }

    // MARK: - Album Sessions

    private static let albumSessionColumns = """
        id, album_key, album_title, album_artist, medium, started_at, ended_at, tracks_heard, tracks_total,
        skipped, side_breaks, heard_in_full, listened_seconds, longest_pause_seconds, signal_path_summary
        """

    public func insertAlbumSession(_ record: AlbumSessionRecord) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT OR REPLACE INTO album_sessions (\(Self.albumSessionColumns))
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, record.id.uuidString)
        Self.bindText(stmt, 2, record.albumKey)
        Self.bindText(stmt, 3, record.albumTitle)
        Self.bindText(stmt, 4, record.albumArtist)
        Self.bindText(stmt, 5, record.medium.rawValue)
        sqlite3_bind_double(stmt, 6, record.startedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 7, record.endedAt.timeIntervalSince1970)
        sqlite3_bind_int64(stmt, 8, Int64(record.tracksHeard))
        sqlite3_bind_int64(stmt, 9, Int64(record.tracksTotal))
        sqlite3_bind_int64(stmt, 10, Int64(record.skipped))
        sqlite3_bind_int64(stmt, 11, Int64(record.sideBreaks))
        sqlite3_bind_int(stmt, 12, record.heardInFull ? 1 : 0)
        sqlite3_bind_double(stmt, 13, record.listenedSeconds)
        sqlite3_bind_double(stmt, 14, record.longestPauseSeconds)
        Self.bindOptionalText(stmt, 15, record.signalPathSummary)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Sessions that started during calendar `year`, oldest first.
    public func fetchAlbumSessions(year: Int, heardInFullOnly: Bool = false, calendar: Calendar = .gregorianHere) throws -> [AlbumSessionRecord] {
        guard let range = Self.yearRange(year, calendar: calendar) else { return [] }
        let stmt = try prepare("""
        SELECT \(Self.albumSessionColumns) FROM album_sessions
        WHERE started_at >= ? AND started_at < ?\(heardInFullOnly ? " AND heard_in_full = 1" : "")
        ORDER BY started_at ASC, id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, range.start)
        sqlite3_bind_double(stmt, 2, range.end)
        return Self.readAlbumSessions(stmt)
    }

    /// The sessions heard in full of all years, oldest first.
    public func fetchSessionsHeardInFull() throws -> [AlbumSessionRecord] {
        let stmt = try prepare("SELECT \(Self.albumSessionColumns) FROM album_sessions WHERE heard_in_full = 1 ORDER BY started_at ASC, id ASC;")
        defer { sqlite3_finalize(stmt) }
        return Self.readAlbumSessions(stmt)
    }

    /// Every session for one album, newest first.
    public func fetchAlbumSessions(albumKey: String) throws -> [AlbumSessionRecord] {
        let stmt = try prepare("""
        SELECT \(Self.albumSessionColumns) FROM album_sessions
        WHERE album_key = ?
        ORDER BY started_at DESC, id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, albumKey)
        return Self.readAlbumSessions(stmt)
    }

    /// Number of sessions heard in full (optionally within calendar `year`).
    public func fetchHeardInFullCount(year: Int? = nil, calendar: Calendar = .gregorianHere) throws -> Int {
        if let year {
            guard let range = Self.yearRange(year, calendar: calendar) else { return 0 }
            let stmt = try prepare("SELECT COUNT(*) FROM album_sessions WHERE heard_in_full = 1 AND started_at >= ? AND started_at < ?;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, range.start)
            sqlite3_bind_double(stmt, 2, range.end)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Self.columnInt(stmt, 0)
        }
        let stmt = try prepare("SELECT COUNT(*) FROM album_sessions WHERE heard_in_full = 1;")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Self.columnInt(stmt, 0)
    }

    public func deleteAlbumSession(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM album_sessions WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    private static func yearRange(_ year: Int, calendar: Calendar) -> (start: Double, end: Double)? {
        guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
              let end = calendar.date(from: DateComponents(year: year + 1, month: 1, day: 1)) else { return nil }
        return (start.timeIntervalSince1970, end.timeIntervalSince1970)
    }

    private static func readAlbumSessions(_ stmt: OpaquePointer) -> [AlbumSessionRecord] {
        var result: [AlbumSessionRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: columnString(stmt, 0)) else { continue }
            result.append(AlbumSessionRecord(
                id: id,
                albumKey: columnString(stmt, 1),
                albumTitle: columnString(stmt, 2),
                albumArtist: columnString(stmt, 3),
                medium: AlbumSideMedium(rawValue: columnString(stmt, 4)) ?? .vinylLP12,
                startedAt: columnDate(stmt, 5),
                endedAt: columnDate(stmt, 6),
                tracksHeard: columnInt(stmt, 7),
                tracksTotal: columnInt(stmt, 8),
                skipped: columnInt(stmt, 9),
                sideBreaks: columnInt(stmt, 10),
                heardInFull: columnBool(stmt, 11),
                listenedSeconds: columnDouble(stmt, 12),
                longestPauseSeconds: columnDouble(stmt, 13),
                signalPathSummary: AlbumSessionRecord.withoutUnprovenClaim(columnOptionalString(stmt, 14))
            ))
        }
        return result
    }

    // MARK: - Physical Editions

    private static let physicalEditionColumns = """
        id, album_key, musicbrainz_release_id, discogs_release_id, artist, title, format, format_description,
        label, catalog_number, barcode, country, release_year, matrix_runout_json, media_grade, sleeve_grade,
        acquired_on, acquired_from, storage_location, notes, rating, collection_folder, created_at, updated_at
        """

    public func upsertPhysicalEdition(_ edition: PhysicalEdition) throws {
        try upsertPhysicalEditions([edition])
    }

    public func upsertPhysicalEditions(_ editions: [PhysicalEdition]) throws {
        guard !editions.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("""
            INSERT INTO physical_editions (\(Self.physicalEditionColumns))
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                album_key = excluded.album_key,
                musicbrainz_release_id = excluded.musicbrainz_release_id,
                discogs_release_id = excluded.discogs_release_id,
                artist = excluded.artist,
                title = excluded.title,
                format = excluded.format,
                format_description = excluded.format_description,
                label = excluded.label,
                catalog_number = excluded.catalog_number,
                barcode = excluded.barcode,
                country = excluded.country,
                release_year = excluded.release_year,
                matrix_runout_json = excluded.matrix_runout_json,
                media_grade = excluded.media_grade,
                sleeve_grade = excluded.sleeve_grade,
                acquired_on = excluded.acquired_on,
                acquired_from = excluded.acquired_from,
                storage_location = excluded.storage_location,
                notes = excluded.notes,
                rating = excluded.rating,
                collection_folder = excluded.collection_folder,
                updated_at = \(Self.laterEditTimeSQL("physical_editions.updated_at", "excluded.updated_at"));
            """)
            defer { sqlite3_finalize(stmt) }
            for e in editions {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, e.id.uuidString)
                Self.bindOptionalText(stmt, 2, e.albumKey)
                Self.bindOptionalText(stmt, 3, e.musicBrainzReleaseID)
                Self.bindOptionalText(stmt, 4, e.discogsReleaseID)
                Self.bindText(stmt, 5, e.artist)
                Self.bindText(stmt, 6, e.title)
                Self.bindText(stmt, 7, e.format.rawValue)
                Self.bindOptionalText(stmt, 8, e.formatDescription)
                Self.bindOptionalText(stmt, 9, e.label)
                Self.bindOptionalText(stmt, 10, e.catalogNumber)
                Self.bindOptionalText(stmt, 11, e.barcode)
                Self.bindOptionalText(stmt, 12, e.country)
                Self.bindOptionalInt(stmt, 13, e.releaseYear)
                Self.bindText(stmt, 14, Self.encodeWaveLStringArray(e.matrixRunout))
                Self.bindOptionalText(stmt, 15, e.mediaGrade?.rawValue)
                Self.bindOptionalText(stmt, 16, e.sleeveGrade?.rawValue)
                Self.bindOptionalDate(stmt, 17, e.acquiredOn)
                Self.bindOptionalText(stmt, 18, e.acquiredFrom)
                Self.bindOptionalText(stmt, 19, e.storageLocation)
                Self.bindOptionalText(stmt, 20, e.notes)
                Self.bindOptionalInt(stmt, 21, e.rating)
                Self.bindOptionalText(stmt, 22, e.collectionFolder)
                sqlite3_bind_double(stmt, 23, e.createdAt.timeIntervalSince1970)
                let updatedAt = try editTime(
                    afterDeletionOf: e.id.uuidString, entityKind: SidecarMergeEngine.EntityKind.physicalEdition, date: e.updatedAt
                )
                sqlite3_bind_double(stmt, 24, updatedAt.timeIntervalSince1970)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func fetchAllPhysicalEditions() throws -> [PhysicalEdition] {
        let stmt = try prepare("""
        SELECT \(Self.physicalEditionColumns) FROM physical_editions
        ORDER BY artist COLLATE NOCASE ASC, title COLLATE NOCASE ASC, created_at ASC, id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        return Self.readPhysicalEditions(stmt)
    }

    public func fetchPhysicalEditions(albumKey: String) throws -> [PhysicalEdition] {
        let stmt = try prepare("""
        SELECT \(Self.physicalEditionColumns) FROM physical_editions
        WHERE album_key = ?
        ORDER BY created_at ASC, id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, albumKey)
        return Self.readPhysicalEditions(stmt)
    }

    /// Deletes an edition; its links cascade.
    public func deletePhysicalEdition(id: UUID, now: Date = Date()) throws {
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("DELETE FROM physical_edition_links WHERE edition_id = ?;")
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
            try deleteForSync(from: "physical_editions", id: id.uuidString, kind: SidecarMergeEngine.EntityKind.physicalEdition,
                              columns: "updated_at, NULL, album_key", now: now)
        }
    }

    /// Atomically persists a `PhysicalEdition` and optionally replaces its `physical_edition_links`
    /// in a single SQLite transaction so a link-write failure never leaves partial edition edits behind.
    public func savePhysicalEdition(
        _ edition: PhysicalEdition,
        replaceLinks: Bool,
        links: [PhysicalEditionLink]
    ) throws {
        try withTransaction {
            try upsertPhysicalEdition(edition)
            if replaceLinks {
                try setPhysicalEditionLinks(editionID: edition.id, links: links)
            }
        }
    }

    /// Replaces every link of `editionID` with `links` (links for other editions are ignored).
    public func setPhysicalEditionLinks(editionID: UUID, links: [PhysicalEditionLink]) throws {
        let handle = try requireHandle()
        try withTransaction {
            let existingLinks = try fetchPhysicalEditionLinks(editionID: editionID)
            let incomingLinks = links.filter { $0.editionID == editionID }
            let incomingTrackIDs = Set(incomingLinks.map(\.trackID))
            let removedLinks = existingLinks.filter { !incomingTrackIDs.contains($0.trackID) }

            let delete = try prepare("DELETE FROM physical_edition_links WHERE edition_id = ?;")
            defer { sqlite3_finalize(delete) }
            Self.bindText(delete, 1, editionID.uuidString)
            guard sqlite3_step(delete) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            if !removedLinks.isEmpty {
                let now = Date()
                let tombstones = removedLinks.map { removed in
                    SidecarTombstone(
                        entityKind: SidecarMergeEngine.EntityKind.physicalEditionLink,
                        entityID: removed.id,
                        deletedAt: SyncMergeEngine.nextMonotonicTimestamp(after: removed.createdAt, now: now),
                        trackID: removed.trackID
                    )
                }
                try upsertSidecarTombstones(tombstones)
            }

            let insert = try prepare("""
            INSERT OR REPLACE INTO physical_edition_links (edition_id, track_id, role, created_at)
            VALUES (?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(insert) }
            for link in incomingLinks {
                let createdAt = try editTime(
                    afterDeletionOf: link.id,
                    entityKind: SidecarMergeEngine.EntityKind.physicalEditionLink,
                    date: link.createdAt
                )
                sqlite3_reset(insert)
                sqlite3_clear_bindings(insert)
                Self.bindText(insert, 1, editionID.uuidString)
                Self.bindText(insert, 2, link.trackID.uuidString)
                Self.bindText(insert, 3, link.role.rawValue)
                sqlite3_bind_double(insert, 4, createdAt.timeIntervalSince1970)
                guard sqlite3_step(insert) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    public func fetchPhysicalEditionLinks(editionID: UUID) throws -> [PhysicalEditionLink] {
        let stmt = try prepare("""
        SELECT edition_id, track_id, role, created_at FROM physical_edition_links
        WHERE edition_id = ? ORDER BY track_id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, editionID.uuidString)
        return Self.readPhysicalEditionLinks(stmt)
    }

    public func fetchPhysicalEditionLinks(trackID: UUID) throws -> [PhysicalEditionLink] {
        let stmt = try prepare("""
        SELECT edition_id, track_id, role, created_at FROM physical_edition_links
        WHERE track_id = ? ORDER BY edition_id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        return Self.readPhysicalEditionLinks(stmt)
    }

    /// Bulk-fetches every `physical_edition_links` row grouped by `editionID` in a single query.
    public func fetchAllPhysicalEditionLinks() throws -> [UUID: [PhysicalEditionLink]] {
        let stmt = try prepare("""
        SELECT edition_id, track_id, role, created_at FROM physical_edition_links
        ORDER BY edition_id ASC, track_id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        let allLinks = Self.readPhysicalEditionLinks(stmt)
        return Dictionary(grouping: allLinks, by: \.editionID)
    }

    /// Atomically upserts all provided `PhysicalEdition` records and replaces every edition's
    /// `physical_edition_links` (clearing stale links for editions whose link list is empty/absent).
    public func replacePhysicalEditionsAndLinks(
        editions: [PhysicalEdition],
        linksByEditionID: [UUID: [PhysicalEditionLink]]
    ) throws {
        guard !editions.isEmpty else { return }
        try withTransaction {
            try upsertPhysicalEditions(editions)
            var seen = Set<UUID>()
            seen.reserveCapacity(editions.count)
            for edition in editions where seen.insert(edition.id).inserted {
                try setPhysicalEditionLinks(
                    editionID: edition.id,
                    links: linksByEditionID[edition.id] ?? []
                )
            }
        }
    }

    private static func encodeWaveLStringArray(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values), let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    private static func decodeWaveLStringArray(_ raw: String) -> [String] {
        guard let data = raw.data(using: .utf8), let values = try? JSONDecoder().decodeStored([String].self, from: data) else { return [] }
        return values
    }

    private static func readPhysicalEditions(_ stmt: OpaquePointer) -> [PhysicalEdition] {
        var result: [PhysicalEdition] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: columnString(stmt, 0)) else { continue }
            result.append(PhysicalEdition(
                id: id,
                albumKey: columnOptionalString(stmt, 1),
                musicBrainzReleaseID: columnOptionalString(stmt, 2),
                discogsReleaseID: columnOptionalString(stmt, 3),
                artist: columnString(stmt, 4),
                title: columnString(stmt, 5),
                format: PhysicalMediaFormat(rawValue: columnString(stmt, 6)) ?? .other,
                formatDescription: columnOptionalString(stmt, 7),
                label: columnOptionalString(stmt, 8),
                catalogNumber: columnOptionalString(stmt, 9),
                barcode: columnOptionalString(stmt, 10),
                country: columnOptionalString(stmt, 11),
                releaseYear: columnOptionalInt(stmt, 12),
                matrixRunout: decodeWaveLStringArray(columnString(stmt, 13)),
                mediaGrade: columnOptionalString(stmt, 14).flatMap(GoldmineGrade.init(rawValue:)),
                sleeveGrade: columnOptionalString(stmt, 15).flatMap(GoldmineGrade.init(rawValue:)),
                acquiredOn: columnOptionalDate(stmt, 16),
                acquiredFrom: columnOptionalString(stmt, 17),
                storageLocation: columnOptionalString(stmt, 18),
                notes: columnOptionalString(stmt, 19),
                rating: columnOptionalInt(stmt, 20),
                collectionFolder: columnOptionalString(stmt, 21),
                createdAt: columnDate(stmt, 22),
                updatedAt: columnDate(stmt, 23)
            ))
        }
        return result
    }

    private static func readPhysicalEditionLinks(_ stmt: OpaquePointer) -> [PhysicalEditionLink] {
        var result: [PhysicalEditionLink] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let editionID = UUID(uuidString: columnString(stmt, 0)),
                  let trackID = UUID(uuidString: columnString(stmt, 1)) else { continue }
            result.append(PhysicalEditionLink(
                editionID: editionID,
                trackID: trackID,
                role: PhysicalEditionLinkRole(rawValue: columnString(stmt, 2)) ?? .matchedRelease,
                createdAt: columnDate(stmt, 3)
            ))
        }
        return result
    }

    // MARK: - Mastering Atlas (SQL aggregation)

    /// Library-wide Atlas over online tracks (`is_offline = 0`).
    ///
    /// SQLite computes per-album medians with window functions (partitioned with `COLLATE BINARY`
    /// so the `MAC_LOCALIZED` collation callback is never invoked), so only one row per album
    /// crosses into Swift. Album keys follow `AlbumGrouper` normalization; groups that collapse into
    /// one canonical key (case or disc-suffix variants) are merged with track-count weights.
    public func fetchMasteringAtlasSummary() throws -> MasteringAtlasSummary {
        let measuredStmt = try prepare("""
        WITH base AS (
            SELECT album_artist_display AS artist, album AS album,
                   COALESCE(NULLIF(original_year, 0), NULLIF(year, 0)) AS yr,
                   dynamic_range_dr AS dr,
                   CASE WHEN replaygain_track_db IS NULL THEN NULL ELSE -18.0 - replaygain_track_db END AS lufs
            FROM tracks
            WHERE is_offline = 0 AND dynamic_range_dr IS NOT NULL AND dynamic_range_dr > 0
        ),
        ranked AS (
            SELECT artist, album, dr, lufs,
                   ROW_NUMBER() OVER (PARTITION BY artist COLLATE BINARY, album COLLATE BINARY ORDER BY dr) AS dr_rn,
                   COUNT(*) OVER (PARTITION BY artist COLLATE BINARY, album COLLATE BINARY) AS dr_cnt,
                   ROW_NUMBER() OVER (PARTITION BY artist COLLATE BINARY, album COLLATE BINARY ORDER BY (lufs IS NULL), lufs) AS lufs_rn,
                   COUNT(lufs) OVER (PARTITION BY artist COLLATE BINARY, album COLLATE BINARY) AS lufs_cnt,
                   MIN(yr) OVER (PARTITION BY artist COLLATE BINARY, album COLLATE BINARY) AS album_year
            FROM base
        )
        SELECT artist, album, MAX(album_year), MAX(dr_cnt),
               AVG(CASE WHEN dr_rn IN ((dr_cnt + 1) / 2, (dr_cnt + 2) / 2) THEN dr END),
               AVG(CASE WHEN lufs_cnt > 0 AND lufs_rn IN ((lufs_cnt + 1) / 2, (lufs_cnt + 2) / 2) THEN lufs END)
        FROM ranked
        GROUP BY artist COLLATE BINARY, album COLLATE BINARY;
        """)
        defer { sqlite3_finalize(measuredStmt) }

        struct Accumulator {
            var title: String
            var artist: String
            var year: Int?
            var trackCount: Int
            var drWeighted: Double
            var lufsWeighted: Double
            var lufsWeight: Int
        }
        var merged: [String: Accumulator] = [:]
        while sqlite3_step(measuredStmt) == SQLITE_ROW {
            let artist = Self.columnString(measuredStmt, 0)
            let album = Self.columnString(measuredStmt, 1)
            let year = Self.columnOptionalInt(measuredStmt, 2)
            let count = max(1, Self.columnInt(measuredStmt, 3))
            guard let medianDR = Self.columnOptionalDouble(measuredStmt, 4) else { continue }
            let medianLUFS = Self.columnOptionalDouble(measuredStmt, 5)
            let key = Self.atlasAlbumKey(artist: artist, album: album)
            var acc = merged[key] ?? Accumulator(
                title: AlbumGrouper.stripDiscSuffix(from: album).baseTitle,
                artist: artist,
                year: nil,
                trackCount: 0,
                drWeighted: 0,
                lufsWeighted: 0,
                lufsWeight: 0
            )
            if let year, year > 0 { acc.year = min(acc.year ?? year, year) }
            acc.trackCount += count
            acc.drWeighted += medianDR * Double(count)
            if let medianLUFS {
                acc.lufsWeighted += medianLUFS * Double(count)
                acc.lufsWeight += count
            }
            merged[key] = acc
        }

        let totalsStmt = try prepare("""
        SELECT album_artist_display, album,
               SUM(CASE WHEN dynamic_range_dr IS NULL OR dynamic_range_dr <= 0 THEN 1 ELSE 0 END)
        FROM tracks
        WHERE is_offline = 0
        GROUP BY album_artist_display COLLATE BINARY, album COLLATE BINARY;
        """)
        defer { sqlite3_finalize(totalsStmt) }
        var allKeys = Set<String>()
        var missingTracks = 0
        while sqlite3_step(totalsStmt) == SQLITE_ROW {
            allKeys.insert(Self.atlasAlbumKey(artist: Self.columnString(totalsStmt, 0), album: Self.columnString(totalsStmt, 1)))
            missingTracks += Self.columnInt(totalsStmt, 2)
        }

        let points = merged.map { key, acc in
            MasteringAtlasAlbumPoint(
                albumKey: key,
                title: acc.title,
                artist: acc.artist,
                year: acc.year,
                medianDR: acc.drWeighted / Double(max(1, acc.trackCount)),
                medianLUFS: acc.lufsWeight > 0 ? acc.lufsWeighted / Double(acc.lufsWeight) : nil,
                trackCount: acc.trackCount
            )
        }
        return MasteringAtlasBuilder.build(points: points, totalAlbumCount: allKeys.count, missingTrackCount: missingTracks)
    }

    /// `AlbumGrouper`-style key (`"<artist>|<album>"`) from stored display columns.
    static func atlasAlbumKey(artist: String, album: String) -> String {
        let base = AlbumGrouper.stripDiscSuffix(from: album).baseTitle
        let albumKey = AlbumGrouper.normalizeGroupingToken(base.isEmpty ? "Unknown Album" : base)
        let artistKey = AlbumGrouper.normalizeGroupingToken(artist.isEmpty ? "Unknown Artist" : artist)
        return "\(artistKey)|\(albumKey)"
    }
}

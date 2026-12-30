import Foundation
import SQLite3

// MARK: - Wave M Listening Flight Transactional Keep Receipt Contract (V2.0)

/// One recorded sample item inside a committed `FlightReceipt`.
public struct FlightReceiptEntry: Codable, Sendable, Equatable, Hashable {
    /// Stable pack catalogue key, e.g. `"qh.01"`, `"qh.rm.01"`, `"np.01"`.
    public let catalogueKey: String
    public let trackID: UUID
    public let filePath: String
    /// SHA-256 content digest verified before commit and before any future Remove Samples cleanup.
    public let contentDigest: String
    /// `true` when SonoKeep staged an owned copy; `false` when linking an existing identical user-owned file
    /// without acquiring deletion rights.
    public let isOwnedCopy: Bool
    public let artworkHash: String?

    public init(
        catalogueKey: String,
        trackID: UUID,
        filePath: String,
        contentDigest: String,
        isOwnedCopy: Bool = true,
        artworkHash: String? = nil
    ) {
        self.catalogueKey = catalogueKey
        self.trackID = trackID
        self.filePath = filePath
        self.contentDigest = contentDigest
        self.isOwnedCopy = isOwnedCopy
        self.artworkHash = artworkHash
    }
}

/// Persisted receipt proving which sample pack items were kept, which paths SonoKeep owns,
/// and which digests must still match before removing samples.
public struct FlightReceipt: Codable, Sendable, Equatable, Hashable {
    public let packID: String
    public let packRevision: Int
    public let sourceID: UUID
    public let rootPath: String
    public let entries: [FlightReceiptEntry]
    public let committedAt: Date

    public var trackIDs: [UUID] { entries.map(\.trackID) }
    public var ownedFilePaths: [String] { entries.filter(\.isOwnedCopy).map(\.filePath) }

    public init(
        packID: String,
        packRevision: Int,
        sourceID: UUID,
        rootPath: String,
        entries: [FlightReceiptEntry],
        committedAt: Date = Date()
    ) {
        self.packID = packID
        self.packRevision = packRevision
        self.sourceID = sourceID
        self.rootPath = rootPath
        self.entries = entries
        self.committedAt = committedAt
    }
}

/// Core-only validated payload handed by platform adapters to `LibraryDatabase.commitFlight(_:)`.
public struct PreparedFlightImport: Sendable, Equatable {
    public let packID: String
    public let packRevision: Int
    public let source: LibrarySource
    public let tracks: [Track]
    public let artworkRecords: [CachedArtwork]
    public let entries: [FlightReceiptEntry]
    public let harmonicAnalyses: [TrackHarmonicAnalysis]
    public let mapMeasurements: [MapMeasurementRecord]
    public let sonicFeatures: [SonicFeaturesRecord]

    public init(
        packID: String,
        packRevision: Int,
        source: LibrarySource,
        tracks: [Track],
        artworkRecords: [CachedArtwork] = [],
        entries: [FlightReceiptEntry],
        harmonicAnalyses: [TrackHarmonicAnalysis] = [],
        mapMeasurements: [MapMeasurementRecord] = [],
        sonicFeatures: [SonicFeaturesRecord] = []
    ) {
        self.packID = packID
        self.packRevision = packRevision
        self.source = source
        self.tracks = tracks
        self.artworkRecords = artworkRecords
        self.entries = entries
        self.harmonicAnalyses = harmonicAnalyses
        self.mapMeasurements = mapMeasurements
        self.sonicFeatures = sonicFeatures
    }
}

/// Typed validation and safety errors thrown by `LibraryDatabase.commitFlight(_:)`.
public enum ListeningFlightImportError: Error, LocalizedError, Sendable, Equatable {
    case emptyPackID
    case emptyEntries
    case duplicateCatalogueKey(String)
    case mismatchedTrackEntries
    case invalidContentDigest(String)
    case filePathCollision(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPackID:
            return String(localized: "Listening Flight pack identifier must not be empty.")
        case .emptyEntries:
            return String(localized: "Listening Flight import must contain at least one catalogue entry.")
        case .duplicateCatalogueKey(let key):
            return String(localized: "Duplicate catalogue key '\(key)' in Listening Flight import.")
        case .mismatchedTrackEntries:
            return String(localized: "Every Listening Flight receipt entry must match a prepared track.")
        case .invalidContentDigest(let key):
            return String(localized: "Missing content digest for Listening Flight entry '\(key)'.")
        case .filePathCollision(let path):
            return String(localized: "Existing user file at '\(path)' has different audio content and will not be overwritten.")
        }
    }
}

extension LibraryDatabase {
    static let listeningFlightSchema = """
        CREATE TABLE IF NOT EXISTS listening_flight_receipts (
            pack_id TEXT PRIMARY KEY,
            pack_revision INTEGER NOT NULL,
            source_id TEXT NOT NULL,
            root_path TEXT NOT NULL,
            entries_json TEXT NOT NULL,
            committed_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_listening_flight_receipts_source
            ON listening_flight_receipts(source_id);
        """

    /// Atomically commits a validated Listening Flight import (source, tracks, artwork, measured sidecars,
    /// and receipt) inside a single SQLite transaction.
    ///
    /// - Re-running Keep for an already-committed pack adds zero duplicate rows.
    /// - Re-running Keep after a partial deletion repairs only missing catalogue keys.
    /// - Linking an existing identical user-owned file preserves user metadata and sets `isOwnedCopy = false`.
    /// - Colliding on a same-named file with different content throws `.filePathCollision` and rolls back cleanly.
    /// - Never seeds listening history (`play_history` / `play_events`).
    public func commitFlight(_ prepared: PreparedFlightImport) throws -> FlightReceipt {
        let packID = prepared.packID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !packID.isEmpty else {
            throw ListeningFlightImportError.emptyPackID
        }
        guard !prepared.entries.isEmpty else {
            throw ListeningFlightImportError.emptyEntries
        }

        var seenKeys = Set<String>()
        var trackByID: [UUID: Track] = [:]
        trackByID.reserveCapacity(prepared.tracks.count)
        for track in prepared.tracks {
            trackByID[track.id] = track
        }

        for entry in prepared.entries {
            guard seenKeys.insert(entry.catalogueKey).inserted else {
                throw ListeningFlightImportError.duplicateCatalogueKey(entry.catalogueKey)
            }
            guard !entry.contentDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ListeningFlightImportError.invalidContentDigest(entry.catalogueKey)
            }
            guard trackByID[entry.trackID] != nil else {
                throw ListeningFlightImportError.mismatchedTrackEntries
            }
        }

        let handle = try requireHandle()
        let now = Date()

        return try withTransaction {
            let existingReceipt = try fetchFlightReceipt(packID: packID)
            var existingEntriesByKey: [String: FlightReceiptEntry] = [:]
            if let existingReceipt {
                for e in existingReceipt.entries {
                    existingEntriesByKey[e.catalogueKey] = e
                }
            }

            // Reuse any existing source owning the same `root_path` so retries never collide on UNIQUE(root_path).
            let resolvedSourceID: UUID
            var sourceToSave = prepared.source
            if let existingSourceID = try fetchSourceID(forRootPath: prepared.source.rootPath) {
                resolvedSourceID = existingSourceID
                sourceToSave.id = existingSourceID
            } else {
                resolvedSourceID = prepared.source.id
            }
            try upsertSource(sourceToSave)

            var finalEntries: [FlightReceiptEntry] = []
            finalEntries.reserveCapacity(prepared.entries.count)
            var tracksToUpsert: [Track] = []
            var remappedTrackID: [UUID: UUID] = [:]

            for entry in prepared.entries {
                guard var track = trackByID[entry.trackID] else {
                    throw ListeningFlightImportError.mismatchedTrackEntries
                }

                // 1. If a prior receipt entry for this catalogue key still points to a live track with matching digest, reuse it.
                if let prior = existingEntriesByKey[entry.catalogueKey],
                   prior.contentDigest == entry.contentDigest,
                   try trackRowExists(id: prior.trackID) {
                    remappedTrackID[entry.trackID] = prior.trackID
                    finalEntries.append(prior)
                    continue
                }

                // 2. Check for an existing track at the exact file path to avoid overwriting user-owned media.
                if let existingAtPath = try fetchTrackDigest(forFilePath: entry.filePath) {
                    if let existingDigest = existingAtPath.digest,
                       existingDigest == entry.contentDigest {
                        // Link identical existing file without taking deletion ownership or altering user tags.
                        remappedTrackID[entry.trackID] = existingAtPath.id
                        finalEntries.append(
                            FlightReceiptEntry(
                                catalogueKey: entry.catalogueKey,
                                trackID: existingAtPath.id,
                                filePath: entry.filePath,
                                contentDigest: entry.contentDigest,
                                isOwnedCopy: false,
                                artworkHash: entry.artworkHash
                            )
                        )
                        continue
                    } else if existingAtPath.id != entry.trackID {
                        throw ListeningFlightImportError.filePathCollision(entry.filePath)
                    }
                }

                // 3. Stage fresh/repaired owned track under the resolved source ID with verified digest.
                track.sourceID = resolvedSourceID
                track.filePath = entry.filePath
                track.contentSHA256 = entry.contentDigest
                tracksToUpsert.append(track)
                remappedTrackID[entry.trackID] = track.id
                finalEntries.append(entry)
            }

            if !tracksToUpsert.isEmpty {
                try upsertTracks(tracksToUpsert)
            }

            for art in prepared.artworkRecords {
                try saveArtwork(
                    hash: art.hash,
                    mimeType: art.mimeType,
                    width: art.width,
                    height: art.height,
                    data: art.data
                )
            }

            if !prepared.harmonicAnalyses.isEmpty {
                let remappedAnalyses = prepared.harmonicAnalyses.map { a -> TrackHarmonicAnalysis in
                    var copy = a
                    if let mapped = remappedTrackID[a.trackID] { copy.trackID = mapped }
                    return copy
                }
                try upsertHarmonicAnalyses(remappedAnalyses)
            }

            if !prepared.mapMeasurements.isEmpty {
                let remappedMeasurements = prepared.mapMeasurements.map { m -> MapMeasurementRecord in
                    guard let mapped = remappedTrackID[m.trackID], mapped != m.trackID else { return m }
                    return MapMeasurementRecord(
                        trackID: mapped,
                        fileSize: m.fileSize,
                        modificationTime: m.modificationTime,
                        cueStartSeconds: m.cueStartSeconds,
                        cueEndSeconds: m.cueEndSeconds,
                        analyzerVersion: m.analyzerVersion,
                        centroidHz: m.centroidHz,
                        tiltDBPerOctave: m.tiltDBPerOctave,
                        measuredDR: m.measuredDR,
                        fingerprintVersion: m.fingerprintVersion
                    )
                }
                try upsertMapMeasurements(remappedMeasurements)
            }

            for sf in prepared.sonicFeatures {
                let targetID = remappedTrackID[sf.trackID] ?? sf.trackID
                let record = SonicFeaturesRecord(
                    trackID: targetID,
                    vector: sf.vector,
                    bpm: sf.bpm,
                    energy: sf.energy,
                    brightness: sf.brightness,
                    analyzedAt: sf.analyzedAt
                )
                try upsertSonicFeatures(record)
            }

            let receipt = FlightReceipt(
                packID: packID,
                packRevision: prepared.packRevision,
                sourceID: resolvedSourceID,
                rootPath: sourceToSave.rootPath,
                entries: finalEntries,
                committedAt: now
            )

            let entriesData = try JSONEncoder().encode(finalEntries)
            let entriesJSON = String(data: entriesData, encoding: .utf8) ?? "[]"

            let stmt = try prepare("""
            INSERT INTO listening_flight_receipts (
                pack_id, pack_revision, source_id, root_path, entries_json, committed_at
            ) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(pack_id) DO UPDATE SET
                pack_revision = excluded.pack_revision,
                source_id = excluded.source_id,
                root_path = excluded.root_path,
                entries_json = excluded.entries_json,
                committed_at = excluded.committed_at;
            """)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, receipt.packID)
            sqlite3_bind_int64(stmt, 2, Int64(receipt.packRevision))
            Self.bindText(stmt, 3, receipt.sourceID.uuidString)
            Self.bindText(stmt, 4, receipt.rootPath)
            Self.bindText(stmt, 5, entriesJSON)
            sqlite3_bind_double(stmt, 6, receipt.committedAt.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            return receipt
        }
    }

    public func fetchFlightReceipt(packID: String) throws -> FlightReceipt? {
        let stmt = try prepare("""
        SELECT pack_id, pack_revision, source_id, root_path, entries_json, committed_at
        FROM listening_flight_receipts
        WHERE pack_id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, packID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readFlightReceipt(stmt)
    }

    public func fetchAllFlightReceipts() throws -> [FlightReceipt] {
        let stmt = try prepare("""
        SELECT pack_id, pack_revision, source_id, root_path, entries_json, committed_at
        FROM listening_flight_receipts
        ORDER BY committed_at DESC, pack_id ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        var out: [FlightReceipt] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let receipt = Self.readFlightReceipt(stmt) {
                out.append(receipt)
            }
        }
        return out
    }

    /// Removes the persisted receipt for `packID`. When `deleteOwnedTracks` is `true`, also removes
    /// owned tracks whose stored `content_sha256` still matches the receipt digest, while leaving
    /// linked user-owned files (`isOwnedCopy == false`) and modified tracks untouched.
    @discardableResult
    public func removeFlightReceipt(packID: String, deleteOwnedTracks: Bool = false) throws -> FlightReceipt? {
        let handle = try requireHandle()
        return try withTransaction {
            let existing = try fetchFlightReceipt(packID: packID)
            if deleteOwnedTracks, let receipt = existing {
                var ownedIDsToDelete: [UUID] = []
                for entry in receipt.entries where entry.isOwnedCopy {
                    if let current = try fetchTrackDigest(forTrackID: entry.trackID),
                       current == entry.contentDigest {
                        ownedIDsToDelete.append(entry.trackID)
                    }
                }
                if !ownedIDsToDelete.isEmpty {
                    try deleteTracks(ids: ownedIDsToDelete)
                }
            }

            let stmt = try prepare("DELETE FROM listening_flight_receipts WHERE pack_id = ?;")
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, packID)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
            return existing
        }
    }

    // MARK: - Private Receipt Helpers

    private func fetchSourceID(forRootPath rootPath: String) throws -> UUID? {
        let stmt = try prepare("SELECT id FROM sources WHERE root_path = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, rootPath)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return UUID(uuidString: Self.columnString(stmt, 0))
    }

    private func trackRowExists(id: UUID) throws -> Bool {
        let stmt = try prepare("SELECT 1 FROM tracks WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func fetchTrackDigest(forFilePath filePath: String) throws -> (id: UUID, digest: String?)? {
        let stmt = try prepare("SELECT id, content_sha256 FROM tracks WHERE file_path = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, filePath)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let id = UUID(uuidString: Self.columnString(stmt, 0)) else {
            return nil
        }
        return (id, Self.columnOptionalString(stmt, 1))
    }

    private func fetchTrackDigest(forTrackID trackID: UUID) throws -> String? {
        let stmt = try prepare("SELECT content_sha256 FROM tracks WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.columnOptionalString(stmt, 0)
    }

    private static func readFlightReceipt(_ stmt: OpaquePointer) -> FlightReceipt? {
        let packID = columnString(stmt, 0)
        let packRevision = columnInt(stmt, 1)
        guard let sourceID = UUID(uuidString: columnString(stmt, 2)) else { return nil }
        let rootPath = columnString(stmt, 3)
        let entriesJSON = columnString(stmt, 4)
        let committedAt = columnDate(stmt, 5)
        let entries: [FlightReceiptEntry]
        if let data = entriesJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decodeStored([FlightReceiptEntry].self, from: data) {
            entries = decoded
        } else {
            entries = []
        }
        return FlightReceipt(
            packID: packID,
            packRevision: packRevision,
            sourceID: sourceID,
            rootPath: rootPath,
            entries: entries,
            committedAt: committedAt
        )
    }
}

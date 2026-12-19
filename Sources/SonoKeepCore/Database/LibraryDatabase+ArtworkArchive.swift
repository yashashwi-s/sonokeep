import Foundation
import SQLite3

extension LibraryDatabase {
    static let artworkArchiveSchema = """
        CREATE TABLE IF NOT EXISTS artwork_archive_signatures (
            artwork_hash TEXT NOT NULL,
            schema_version INTEGER NOT NULL,
            classification TEXT NOT NULL,
            dominant_l REAL NOT NULL, dominant_c REAL NOT NULL, dominant_h REAL NOT NULL,
            average_lightness REAL NOT NULL, chromatic_coverage REAL NOT NULL,
            primary_hex TEXT, updated_at REAL NOT NULL,
            PRIMARY KEY (artwork_hash, schema_version)
        ) WITHOUT ROWID;
        """

    public func upsertArtworkArchiveSignatures(_ signatures: [ArtworkArchiveSignature]) throws {
        guard !signatures.isEmpty else { return }
        try withTransaction {
            let statement = try prepare("""
                INSERT INTO artwork_archive_signatures
                    (artwork_hash, schema_version, classification, dominant_l, dominant_c, dominant_h,
                     average_lightness, chromatic_coverage, primary_hex, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(artwork_hash, schema_version) DO UPDATE SET
                    classification = excluded.classification, dominant_l = excluded.dominant_l,
                    dominant_c = excluded.dominant_c, dominant_h = excluded.dominant_h,
                    average_lightness = excluded.average_lightness, chromatic_coverage = excluded.chromatic_coverage,
                    primary_hex = excluded.primary_hex, updated_at = excluded.updated_at
                """)
            defer { sqlite3_finalize(statement) }
            for entry in signatures where !entry.artworkHash.isEmpty {
                sqlite3_reset(statement)
                Self.bindText(statement, 1, entry.artworkHash)
                Self.bindOptionalInt(statement, 2, entry.schemaVersion)
                Self.bindText(statement, 3, entry.classification.rawValue)
                sqlite3_bind_double(statement, 4, entry.dominantOKLCH.l)
                sqlite3_bind_double(statement, 5, entry.dominantOKLCH.c)
                sqlite3_bind_double(statement, 6, entry.dominantOKLCH.h)
                sqlite3_bind_double(statement, 7, entry.averageLightness)
                sqlite3_bind_double(statement, 8, entry.chromaticCoverage)
                Self.bindOptionalText(statement, 9, entry.primaryHex)
                Self.bindOptionalDate(statement, 10, entry.updatedAt)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw SonoKeepError.databaseError(errorMessage()) }
            }
        }
    }

    public func fetchArtworkArchiveSignatures(hashes: [String]) throws -> [String: ArtworkArchiveSignature] {
        var result: [String: ArtworkArchiveSignature] = [:]
        for start in stride(from: 0, to: hashes.count, by: 900) {
            let batch = hashes[start..<min(start + 900, hashes.count)]
            try readArtworkArchive(batch, into: &result)
        }
        return result
    }

    public func fetchAllArtworkArchiveSignatures() throws -> [String: ArtworkArchiveSignature] {
        var result: [String: ArtworkArchiveSignature] = [:]
        try readArtworkArchive([], into: &result)
        return result
    }

    private func readArtworkArchive(_ batch: ArraySlice<String>, into result: inout [String: ArtworkArchiveSignature]) throws {
        let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
        let filter = batch.isEmpty ? "" : " AND artwork_hash IN (\(placeholders))"
        let statement = try prepare("""
            SELECT artwork_hash, classification, dominant_l, dominant_c, dominant_h,
                   average_lightness, chromatic_coverage, primary_hex, updated_at
            FROM artwork_archive_signatures WHERE schema_version = ?\(filter)
            """)
        defer { sqlite3_finalize(statement) }
        Self.bindOptionalInt(statement, 1, ArtworkArchiveSignature.currentSchemaVersion)
        for (index, hash) in batch.enumerated() {
            Self.bindText(statement, Int32(index + 2), hash)
        }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW else { throw SonoKeepError.databaseError(errorMessage()) }
            guard let classification = ArtworkArchiveClass(rawValue: Self.columnString(statement, 1)) else { continue }
            let hash = Self.columnString(statement, 0)
            result[hash] = ArtworkArchiveSignature(
                artworkHash: hash, classification: classification,
                dominantOKLCH: .init(l: Self.columnDouble(statement, 2), c: Self.columnDouble(statement, 3),
                                     h: Self.columnDouble(statement, 4)),
                averageLightness: Self.columnDouble(statement, 5), chromaticCoverage: Self.columnDouble(statement, 6),
                primaryHex: Self.columnOptionalString(statement, 7), updatedAt: Self.columnDate(statement, 8)
            )
        }
    }
}

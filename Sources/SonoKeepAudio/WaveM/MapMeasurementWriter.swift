import Foundation
import SonoKeepCore

/// Non-blocking scalar extractor and revision-safe persistence helper for Wave M `map_measurements`
/// (Section 3.I.2).
///
/// Extracts calibrated least-squares spectral tilt (`tilt_db_oct`) across 125 Hz – 8 kHz valid ISO
/// 1/3-octave bands (`>= 6` distinct bands strictly below Nyquist, excluding floor), measured
/// `centroid_hz` when available from fresh sonic analysis, and `measured_dr` from `MasterFingerprint`.
/// Nullable fields are merged independently ONLY when the file revision and CUE bounds match.
public enum MapMeasurementWriter: Sendable {
    /// Minimum distinct valid ISO 1/3-octave bands required for a calibrated tilt slope (Section 3.I.2).
    public static let minimumTiltBandCount: Int = 6
    public static let tiltLowerFrequencyHz: Double = 125.0
    public static let tiltUpperFrequencyHz: Double = 8_000.0

    /// File revision metadata resolved from disk (when accessible) with fallback to `Track` fields.
    public struct TrackRevision: Sendable, Equatable, Hashable {
        public let fileSize: Int64
        public let modificationTime: Double
        public let cueStartSeconds: Double?
        public let cueEndSeconds: Double?

        public init(
            fileSize: Int64,
            modificationTime: Double,
            cueStartSeconds: Double? = nil,
            cueEndSeconds: Double? = nil
        ) {
            self.fileSize = fileSize
            self.modificationTime = modificationTime.isFinite ? modificationTime : 0.0
            self.cueStartSeconds = cueStartSeconds.flatMap { $0.isFinite ? $0 : nil }
            self.cueEndSeconds = cueEndSeconds.flatMap { $0.isFinite ? $0 : nil }
        }

        public static func resolve(for track: Track, inspectDisk: Bool = true) -> TrackRevision {
            var size = track.fileSize
            var mtime = track.dateModified.timeIntervalSince1970
            if inspectDisk, !track.filePath.isEmpty,
               let attrs = try? FileManager.default.attributesOfItem(atPath: track.filePath) {
                if let diskSize = (attrs[.size] as? NSNumber)?.int64Value {
                    size = diskSize
                }
                if let diskDate = attrs[.modificationDate] as? Date {
                    mtime = diskDate.timeIntervalSince1970
                }
            }
            return TrackRevision(
                fileSize: size,
                modificationTime: mtime,
                cueStartSeconds: track.cueStartSeconds,
                cueEndSeconds: track.cueEndSeconds
            )
        }
    }

    /// Computes least-squares spectral tilt (dB/octave) over 125 Hz – 8 kHz strictly below Nyquist,
    /// excluding floor values and requiring at least 6 distinct valid bands.
    public static func computeSpectralTilt(
        ltasThirdOctaveDB: [Double],
        sampleRate: Double,
        floorDB: Double = MasterFingerprint.levelFloorDB
    ) -> Double? {
        MapMeasurementRecord.computeSpectralTilt(
            ltasThirdOctaveDB: ltasThirdOctaveDB,
            sampleRate: sampleRate,
            floorDB: floorDB
        )
    }

    /// Extracts calibrated spectral tilt (dB/octave) directly from a `MasterFingerprint`.
    public static func spectralTilt(from fingerprint: MasterFingerprint) -> Double? {
        computeSpectralTilt(
            ltasThirdOctaveDB: fingerprint.ltasThirdOctaveDB,
            sampleRate: fingerprint.sampleRate,
            floorDB: MasterFingerprint.levelFloorDB
        )
    }

    /// Extracts `tilt_db_oct` and `measured_dr` from a `MasterFingerprint` keyed by a `Track`,
    /// preserving independent nullable fields from `existing` only on a matching revision.
    public static func record(
        from fingerprint: MasterFingerprint,
        for track: Track,
        existing: MapMeasurementRecord? = nil,
        inspectDisk: Bool = true
    ) -> MapMeasurementRecord {
        let rev = TrackRevision.resolve(for: track, inspectDisk: inspectDisk)
        let tilt = spectralTilt(from: fingerprint)
        let measuredDR: Double? = (fingerprint.dynamicRangeDR.isFinite && fingerprint.dynamicRangeDR > 0.0)
            ? fingerprint.dynamicRangeDR
            : nil
        let incoming = MapMeasurementRecord(
            trackID: track.id,
            fileSize: rev.fileSize,
            modificationTime: rev.modificationTime,
            cueStartSeconds: rev.cueStartSeconds,
            cueEndSeconds: rev.cueEndSeconds,
            analyzerVersion: MapMeasurementRecord.currentAnalyzerVersion,
            centroidHz: nil,
            tiltDBPerOctave: tilt,
            measuredDR: measuredDR,
            fingerprintVersion: fingerprint.schemaVersion
        )
        return merge(existing: existing, incoming: incoming)
    }

    /// Extracts `tilt_db_oct` and `measured_dr` from a `MasterFingerprint` and SKMF `CacheKey`
    /// with zero extra filesystem lookups (used on SKMF cache load/store).
    public static func record(
        from fingerprint: MasterFingerprint,
        for key: MasterFingerprintCache.CacheKey,
        existing: MapMeasurementRecord? = nil
    ) -> MapMeasurementRecord {
        let tilt = spectralTilt(from: fingerprint)
        let measuredDR: Double? = (fingerprint.dynamicRangeDR.isFinite && fingerprint.dynamicRangeDR > 0.0)
            ? fingerprint.dynamicRangeDR
            : nil
        let cueStart: Double? = key.cueStartMillis >= 0 ? Double(key.cueStartMillis) / 1000.0 : nil
        let cueEnd: Double? = key.cueEndMillis >= 0 ? Double(key.cueEndMillis) / 1000.0 : nil
        let incoming = MapMeasurementRecord(
            trackID: key.trackID,
            fileSize: key.fileSize,
            modificationTime: Double(key.fileMtimeMillis) / 1000.0,
            cueStartSeconds: cueStart,
            cueEndSeconds: cueEnd,
            analyzerVersion: MapMeasurementRecord.currentAnalyzerVersion,
            centroidHz: nil,
            tiltDBPerOctave: tilt,
            measuredDR: measuredDR,
            fingerprintVersion: fingerprint.schemaVersion
        )
        return merge(existing: existing, incoming: incoming)
    }

    /// Extracts measured `centroid_hz` from a fresh `SonicAnalysisResult` (only when valid frames were
    /// analyzed and centroid > 0 Hz), preserving fingerprint scalars from `existing` on matching revision.
    public static func record(
        from sonicResult: SonicAnalysisResult,
        for track: Track,
        existing: MapMeasurementRecord? = nil,
        inspectDisk: Bool = true
    ) -> MapMeasurementRecord {
        let rev = TrackRevision.resolve(for: track, inspectDisk: inspectDisk)
        let centroid: Double? = (sonicResult.framesAnalyzed > 0
                                 && sonicResult.spectralCentroidHz.isFinite
                                 && sonicResult.spectralCentroidHz > 0.0)
            ? sonicResult.spectralCentroidHz
            : nil
        let incoming = MapMeasurementRecord(
            trackID: track.id,
            fileSize: rev.fileSize,
            modificationTime: rev.modificationTime,
            cueStartSeconds: rev.cueStartSeconds,
            cueEndSeconds: rev.cueEndSeconds,
            analyzerVersion: MapMeasurementRecord.currentAnalyzerVersion,
            centroidHz: centroid,
            tiltDBPerOctave: nil,
            measuredDR: nil,
            fingerprintVersion: nil
        )
        return merge(existing: existing, incoming: incoming)
    }

    /// Merges independent nullable measurement fields when `existing` matches `incoming`'s track ID,
    /// file revision, CUE bounds, and minimum analyzer version; otherwise discards stale `existing` values.
    public static func merge(
        existing: MapMeasurementRecord?,
        incoming: MapMeasurementRecord
    ) -> MapMeasurementRecord {
        guard let existing,
              existing.trackID == incoming.trackID,
              existing.matchesRevision(
                  fileSize: incoming.fileSize,
                  modificationTime: incoming.modificationTime,
                  cueStartSeconds: incoming.cueStartSeconds,
                  cueEndSeconds: incoming.cueEndSeconds,
                  minimumAnalyzerVersion: MapMeasurementRecord.currentAnalyzerVersion
              ) else {
            return incoming
        }
        return MapMeasurementRecord(
            trackID: incoming.trackID,
            fileSize: incoming.fileSize,
            modificationTime: incoming.modificationTime,
            cueStartSeconds: incoming.cueStartSeconds,
            cueEndSeconds: incoming.cueEndSeconds,
            analyzerVersion: max(existing.analyzerVersion, incoming.analyzerVersion),
            centroidHz: incoming.centroidHz ?? existing.centroidHz,
            tiltDBPerOctave: incoming.tiltDBPerOctave ?? existing.tiltDBPerOctave,
            measuredDR: incoming.measuredDR ?? existing.measuredDR,
            fingerprintVersion: incoming.fingerprintVersion ?? existing.fingerprintVersion
        )
    }

    /// Merges `record` with any matching-revision row in `database` and persists it.
    @discardableResult
    public static func persist(
        _ record: MapMeasurementRecord,
        to database: LibraryDatabase
    ) async throws -> MapMeasurementRecord {
        let existing = try await database.fetchMapMeasurement(trackID: record.trackID)
        let merged = merge(existing: existing, incoming: record)
        try await database.upsertMapMeasurement(merged)
        return merged
    }

    /// Persists `record` only when its revision still matches `track` (Section 3.I.2).
    /// Returns the persisted record, or `nil` if the track's file revision or CUE bounds changed.
    @discardableResult
    public static func persistIfRevisionMatches(
        _ record: MapMeasurementRecord,
        for track: Track,
        to database: LibraryDatabase,
        inspectDisk: Bool = true
    ) async throws -> MapMeasurementRecord? {
        guard record.trackID == track.id else { return nil }
        let rev = TrackRevision.resolve(for: track, inspectDisk: inspectDisk)
        guard record.matchesRevision(
            fileSize: rev.fileSize,
            modificationTime: rev.modificationTime,
            cueStartSeconds: rev.cueStartSeconds,
            cueEndSeconds: rev.cueEndSeconds,
            minimumAnalyzerVersion: MapMeasurementRecord.currentAnalyzerVersion
        ) else {
            return nil
        }
        return try await persist(record, to: database)
    }
}

import CryptoKit
import Foundation
import SonoKeepCore

// MARK: - L1 Disposable Versioned Binary Master Fingerprint Cache

/// Bounded, disposable, versioned binary disk cache for `MasterFingerprint`.
///
/// Keyed by track identity, file fingerprint (size + mtime), CUE boundaries, and schema version.
/// Lives strictly inside Caches with `"SKMF"` magic and SHA-256 payload integrity validation so
/// corrupt or truncated entries are silently discarded and return `nil`.
public final class MasterFingerprintCache: @unchecked Sendable {
    #if os(macOS)
    public static let defaultMaxBytes: Int64 = 64 * 1024 * 1024 // 64 MB on macOS
    #else
    public static let defaultMaxBytes: Int64 = 32 * 1024 * 1024 // 32 MB on iOS / iPadOS
    #endif

    private static let magic: [UInt8] = [0x53, 0x4B, 0x4D, 0x46] // "SKMF"
    private static let binaryFormatVersion: UInt32 = 1
    private static let headerBytes: Int = 136
    private static let checksumBytes: Int = 8
    private static let maxTimelineSamples: Int = 86_400     // 24 hours at 1 Hz
    private static let maxEnvelopeSamples: Int = 8_640_000  // 24 hours at 100 Hz

    public let directoryURL: URL
    public let maxBytes: Int64
    private let lock = NSLock()
    private var _onMapMeasurementExtracted: (@Sendable (MapMeasurementRecord) -> Void)?

    /// Optional non-blocking hook invoked whenever a valid SKMF entry is loaded or stored,
    /// allowing callers to persist calibrated Sound Map scalars (`tilt_db_oct`, `measured_dr`)
    /// without ever re-opening cached files synchronously.
    public var onMapMeasurementExtracted: (@Sendable (MapMeasurementRecord) -> Void)? {
        get { lock.withLock { _onMapMeasurementExtracted } }
        set { lock.withLock { _onMapMeasurementExtracted = newValue } }
    }

    public init(directoryURL: URL? = nil, maxBytes: Int64 = MasterFingerprintCache.defaultMaxBytes) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directoryURL = base.appendingPathComponent("SonoKeepMasterFingerprints", isDirectory: true)
        }
        self.maxBytes = max(256 * 1024, maxBytes)
    }

    public struct CacheKey: Sendable, Hashable {
        public let trackID: UUID
        public let fileSize: Int64
        public let fileMtimeMillis: Int64
        public let cueStartMillis: Int64
        public let cueEndMillis: Int64
        public let schemaVersion: Int

        public init(
            trackID: UUID,
            fileSize: Int64,
            fileMtimeMillis: Int64,
            cueStartSeconds: Double?,
            cueEndSeconds: Double?,
            schemaVersion: Int = MasterFingerprint.currentSchemaVersion
        ) {
            self.trackID = trackID
            self.fileSize = fileSize
            self.fileMtimeMillis = fileMtimeMillis
            self.cueStartMillis = cueStartSeconds.map { Int64(clamped: ($0 * 1000.0).rounded()) } ?? -1
            self.cueEndMillis = cueEndSeconds.map { Int64(clamped: ($0 * 1000.0).rounded()) } ?? -1
            self.schemaVersion = schemaVersion
        }

        public static func forTrack(
            _ track: Track,
            schemaVersion: Int = MasterFingerprint.currentSchemaVersion
        ) -> CacheKey {
            let url = URL(fileURLWithPath: track.filePath)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? track.fileSize
            let mtime = Int64(clamped: (((attrs?[.modificationDate] as? Date) ?? track.dateModified).timeIntervalSince1970 * 1000.0).rounded())
            return CacheKey(
                trackID: track.id,
                fileSize: size,
                fileMtimeMillis: mtime,
                cueStartSeconds: track.cueStartSeconds,
                cueEndSeconds: track.cueEndSeconds,
                schemaVersion: schemaVersion
            )
        }

        internal var filename: String {
            let raw = "\(trackID.uuidString)|\(fileSize)|\(fileMtimeMillis)|\(cueStartMillis)|\(cueEndMillis)|\(schemaVersion)"
            let digest = SHA256.hash(data: Data(raw.utf8))
            let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
            return "\(hex).skmf"
        }
    }

    /// Non-blocking extraction of calibrated Sound Map scalars (`tilt_db_oct`, `measured_dr`)
    /// from an in-memory `MasterFingerprint` and cache key.
    public func extractMapMeasurement(
        from fingerprint: MasterFingerprint,
        for key: CacheKey
    ) -> MapMeasurementRecord {
        MapMeasurementWriter.record(from: fingerprint, for: key)
    }

    /// Loads a cached `MasterFingerprint` if present and valid; silently discards corrupt cache files.
    public func load(for key: CacheKey) -> MasterFingerprint? {
        let fileURL = directoryURL.appendingPathComponent(key.filename)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let fingerprint = Self.decodeBinary(data),
              fingerprint.schemaVersion == key.schemaVersion else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        // Best-effort LRU touch
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        if let sink = onMapMeasurementExtracted {
            sink(extractMapMeasurement(from: fingerprint, for: key))
        }
        return fingerprint
    }

    /// Stores `fingerprint` atomically and evicts oldest cache entries if total cache size exceeds `maxBytes`.
    public func store(_ fingerprint: MasterFingerprint, for key: CacheKey) {
        guard fingerprint.schemaVersion == key.schemaVersion else { return }
        guard let encoded = Self.encodeBinary(fingerprint) else { return }

        let sink: (@Sendable (MapMeasurementRecord) -> Void)? = lock.withLock {
            let fm = FileManager.default
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let fileURL = directoryURL.appendingPathComponent(key.filename)
            try? encoded.write(to: fileURL, options: .atomic)
            evictIfNeededLocked(fileManager: fm)
            return _onMapMeasurementExtracted
        }
        if let sink {
            sink(extractMapMeasurement(from: fingerprint, for: key))
        }
    }

    public func clearAll() {
        lock.withLock {
            try? FileManager.default.removeItem(at: directoryURL)
        }
    }

    private func evictIfNeededLocked(fileManager fm: FileManager) {
        guard let entries = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var files: [(url: URL, size: Int64, mtime: Date)] = []
        var totalSize: Int64 = 0
        for url in entries where url.pathExtension == "skmf" {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sz = Int64(vals?.fileSize ?? 0)
            let dt = vals?.contentModificationDate ?? .distantPast
            files.append((url, sz, dt))
            totalSize += sz
        }

        guard totalSize > maxBytes else { return }
        files.sort { $0.mtime < $1.mtime }
        let targetBytes = (maxBytes * 4) / 5
        for file in files where totalSize > targetBytes {
            try? fm.removeItem(at: file.url)
            totalSize -= file.size
        }
    }

    // MARK: - Compact Little-Endian Binary Serialization

    /// Header (136 bytes):
    /// - 4B magic ("SKMF")
    /// - 4B binaryFormatVersion (UInt32 = 1)
    /// - 4B schemaVersion (UInt32)
    /// - 4B channels (UInt32)
    /// - 8B clippedRunCount (UInt64)
    /// - 12 × 8B Double scalars (integratedLUFS, loudnessRangeLU, truePeakDBTP, samplePeakDBFS,
    ///   dynamicRangeDR, crestFactorDB, peakToLoudnessRatioDB, dcOffset, stereoCorrelation,
    ///   sideMidRatioDB, durationSeconds, sampleRate)
    /// - 4 × 4B array counts (histCount, ltasCount, timelineCount, envelopeCount)
    /// Payload:
    /// - histCount × Float32 (amplitudeHistogramBins)
    /// - ltasCount × Float64 (ltasThirdOctaveDB)
    /// - timelineCount × Float32 (shortTermLUFSTimeline)
    /// - envelopeCount × Float32 (alignmentEnvelope100Hz)
    /// Trailer:
    /// - 8B truncated SHA-256 checksum over header + payload
    internal static func encodeBinary(_ fp: MasterFingerprint) -> Data? {
        let histCount = fp.amplitudeHistogramBins.count
        let ltasCount = fp.ltasThirdOctaveDB.count
        let timelineCount = fp.shortTermLUFSTimeline.count
        let envelopeCount = fp.alignmentEnvelope100Hz.count

        guard histCount == MasterFingerprint.histogramBinCount,
              ltasCount == ThirdOctaveBands.count,
              timelineCount <= maxTimelineSamples,
              envelopeCount <= maxEnvelopeSamples,
              fp.schemaVersion >= 0,
              fp.channels >= 0,
              fp.clippedRunCount >= 0 else {
            return nil
        }

        let totalCapacity = headerBytes
            + histCount * 4
            + ltasCount * 8
            + timelineCount * 4
            + envelopeCount * 4
            + checksumBytes

        var data = Data(capacity: totalCapacity)
        data.append(contentsOf: magic)
        appendUInt32(&data, binaryFormatVersion)
        appendUInt32(&data, UInt32(fp.schemaVersion))
        appendUInt32(&data, UInt32(fp.channels))
        appendUInt64(&data, UInt64(fp.clippedRunCount))

        appendDouble(&data, fp.integratedLUFS)
        appendDouble(&data, fp.loudnessRangeLU)
        appendDouble(&data, fp.truePeakDBTP)
        appendDouble(&data, fp.samplePeakDBFS)
        appendDouble(&data, fp.dynamicRangeDR)
        appendDouble(&data, fp.crestFactorDB)
        appendDouble(&data, fp.peakToLoudnessRatioDB)
        appendDouble(&data, fp.dcOffset)
        appendDouble(&data, fp.stereoCorrelation)
        appendDouble(&data, fp.sideMidRatioDB)
        appendDouble(&data, fp.durationSeconds)
        appendDouble(&data, fp.sampleRate)

        appendUInt32(&data, UInt32(histCount))
        appendUInt32(&data, UInt32(ltasCount))
        appendUInt32(&data, UInt32(timelineCount))
        appendUInt32(&data, UInt32(envelopeCount))

        for v in fp.amplitudeHistogramBins { appendFloat(&data, v) }
        for v in fp.ltasThirdOctaveDB { appendDouble(&data, v) }
        for v in fp.shortTermLUFSTimeline { appendFloat(&data, v) }
        for v in fp.alignmentEnvelope100Hz { appendFloat(&data, v) }

        let digest = SHA256.hash(data: data)
        data.append(contentsOf: digest.prefix(checksumBytes))
        return data
    }

    internal static func decodeBinary(_ data: Data) -> MasterFingerprint? {
        guard data.count >= headerBytes + checksumBytes else { return nil }
        let base = data.startIndex
        guard data[base] == magic[0],
              data[base + 1] == magic[1],
              data[base + 2] == magic[2],
              data[base + 3] == magic[3] else {
            return nil
        }

        let formatVersion = readUInt32(data, offset: 4)
        guard formatVersion == binaryFormatVersion else { return nil }

        let schemaVersion = Int(readUInt32(data, offset: 8))
        let channels = Int(readUInt32(data, offset: 12))
        let clippedRaw = readUInt64(data, offset: 16)
        guard clippedRaw <= UInt64(Int.max) else { return nil }
        let clippedRunCount = Int(clippedRaw)

        let integratedLUFS = readDouble(data, offset: 24)
        let loudnessRangeLU = readDouble(data, offset: 32)
        let truePeakDBTP = readDouble(data, offset: 40)
        let samplePeakDBFS = readDouble(data, offset: 48)
        let dynamicRangeDR = readDouble(data, offset: 56)
        let crestFactorDB = readDouble(data, offset: 64)
        let peakToLoudnessRatioDB = readDouble(data, offset: 72)
        let dcOffset = readDouble(data, offset: 80)
        let stereoCorrelation = readDouble(data, offset: 88)
        let sideMidRatioDB = readDouble(data, offset: 96)
        let durationSeconds = readDouble(data, offset: 104)
        let sampleRate = readDouble(data, offset: 112)

        let histCount = Int(readUInt32(data, offset: 120))
        let ltasCount = Int(readUInt32(data, offset: 124))
        let timelineCount = Int(readUInt32(data, offset: 128))
        let envelopeCount = Int(readUInt32(data, offset: 132))

        guard histCount == MasterFingerprint.histogramBinCount,
              ltasCount == ThirdOctaveBands.count,
              timelineCount >= 0, timelineCount <= maxTimelineSamples,
              envelopeCount >= 0, envelopeCount <= maxEnvelopeSamples else {
            return nil
        }

        // Overflow-safe exact length validation
        let expectedBytes64 = Int64(headerBytes)
            + Int64(histCount) * 4
            + Int64(ltasCount) * 8
            + Int64(timelineCount) * 4
            + Int64(envelopeCount) * 4
            + Int64(checksumBytes)
        guard expectedBytes64 == Int64(data.count) else { return nil }

        // Verify SHA-256 trailer over header + payload
        let payloadEnd = data.count - checksumBytes
        let expectedDigest = SHA256.hash(data: data.prefix(payloadEnd))
        var digestOffset = base + payloadEnd
        for byte in expectedDigest.prefix(checksumBytes) {
            guard data[digestOffset] == byte else { return nil }
            digestOffset += 1
        }

        guard integratedLUFS.isFinite,
              loudnessRangeLU.isFinite, loudnessRangeLU >= 0,
              truePeakDBTP.isFinite,
              samplePeakDBFS.isFinite,
              dynamicRangeDR.isFinite, dynamicRangeDR >= 0,
              crestFactorDB.isFinite, crestFactorDB >= 0,
              peakToLoudnessRatioDB.isFinite,
              dcOffset.isFinite,
              stereoCorrelation.isFinite,
              sideMidRatioDB.isFinite,
              durationSeconds.isFinite, durationSeconds >= 0,
              sampleRate.isFinite, sampleRate >= 0 else {
            return nil
        }

        var offset = headerBytes

        var histBins: [Float] = []
        histBins.reserveCapacity(histCount)
        for _ in 0..<histCount {
            let v = readFloat(data, offset: offset)
            guard v.isFinite, v >= 0 else { return nil }
            histBins.append(v)
            offset += 4
        }

        var ltas: [Double] = []
        ltas.reserveCapacity(ltasCount)
        for _ in 0..<ltasCount {
            let v = readDouble(data, offset: offset)
            guard v.isFinite else { return nil }
            ltas.append(v)
            offset += 8
        }

        var timeline: [Float] = []
        timeline.reserveCapacity(timelineCount)
        for _ in 0..<timelineCount {
            let v = readFloat(data, offset: offset)
            guard v.isFinite else { return nil }
            timeline.append(v)
            offset += 4
        }

        var envelope: [Float] = []
        envelope.reserveCapacity(envelopeCount)
        for _ in 0..<envelopeCount {
            let v = readFloat(data, offset: offset)
            guard v.isFinite else { return nil }
            envelope.append(v)
            offset += 4
        }

        return MasterFingerprint(
            schemaVersion: schemaVersion,
            integratedLUFS: integratedLUFS,
            loudnessRangeLU: loudnessRangeLU,
            truePeakDBTP: truePeakDBTP,
            samplePeakDBFS: samplePeakDBFS,
            dynamicRangeDR: dynamicRangeDR,
            crestFactorDB: crestFactorDB,
            peakToLoudnessRatioDB: peakToLoudnessRatioDB,
            clippedRunCount: clippedRunCount,
            dcOffset: dcOffset,
            stereoCorrelation: stereoCorrelation,
            sideMidRatioDB: sideMidRatioDB,
            amplitudeHistogramBins: histBins,
            ltasThirdOctaveDB: ltas,
            shortTermLUFSTimeline: timeline,
            alignmentEnvelope100Hz: envelope,
            durationSeconds: durationSeconds,
            sampleRate: sampleRate,
            channels: channels
        )
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt64(_ data: inout Data, _ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendFloat(_ data: inout Data, _ value: Float) {
        appendUInt32(&data, value.bitPattern)
    }

    private static func appendDouble(_ data: inout Data, _ value: Double) {
        appendUInt64(&data, value.bitPattern)
    }

    private static func readUInt32(_ data: Data, offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        let b0 = UInt32(data[i])
        let b1 = UInt32(data[i + 1]) << 8
        let b2 = UInt32(data[i + 2]) << 16
        let b3 = UInt32(data[i + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private static func readUInt64(_ data: Data, offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32(data, offset: offset))
        let hi = UInt64(readUInt32(data, offset: offset + 4)) << 32
        return lo | hi
    }

    private static func readFloat(_ data: Data, offset: Int) -> Float {
        Float(bitPattern: readUInt32(data, offset: offset))
    }

    private static func readDouble(_ data: Data, offset: Int) -> Double {
        Double(bitPattern: readUInt64(data, offset: offset))
    }
}

import CryptoKit
import Foundation
import SonoKeepCore

// MARK: - K1 Disposable Versioned Binary Spectral Waveform Cache

/// Bounded, disposable, versioned binary disk cache for `WaveformEnvelope` with 3-band spectral bins.
///
/// Keyed by track identity, file fingerprint (size + mtime), CUE boundaries, bucket count, and spectral algorithm version.
/// Lives strictly inside Caches and never alters SQLite's `waveform_blob` column.
public final class SpectralWaveformCache: @unchecked Sendable {
    #if os(macOS)
    public static let defaultMaxBytes: Int64 = 64 * 1024 * 1024 // 64 MB on macOS
    #else
    public static let defaultMaxBytes: Int64 = 32 * 1024 * 1024 // 32 MB on iOS / iPadOS
    #endif

    private static let magic: [UInt8] = [0x53, 0x4B, 0x53, 0x57] // "SKSW"
    private static let binaryFormatVersion: UInt32 = 2

    public let directoryURL: URL
    public let maxBytes: Int64
    private let lock = NSLock()

    public init(directoryURL: URL? = nil, maxBytes: Int64 = SpectralWaveformCache.defaultMaxBytes) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directoryURL = base.appendingPathComponent("SonoKeepSpectralWaveforms", isDirectory: true)
        }
        self.maxBytes = max(256 * 1024, maxBytes)
    }

    public struct CacheKey: Sendable, Hashable {
        public let trackID: UUID
        public let fileSize: Int64
        public let fileMtimeMillis: Int64
        public let cueStartMillis: Int64
        public let cueEndMillis: Int64
        public let bucketCount: Int
        public let legacyPeakCount: Int
        public let spectralVersion: Int

        public init(
            trackID: UUID,
            fileSize: Int64,
            fileMtimeMillis: Int64,
            cueStartSeconds: Double?,
            cueEndSeconds: Double?,
            bucketCount: Int = SpectralWaveformLayout.canonicalAnalysisBuckets,
            legacyPeakCount: Int = 360,
            spectralVersion: Int = SpectralWaveformLayout.currentSpectralVersion
        ) {
            self.trackID = trackID
            self.fileSize = fileSize
            self.fileMtimeMillis = fileMtimeMillis
            self.cueStartMillis = cueStartSeconds.map { Int64(clamped: ($0 * 1000.0).rounded()) } ?? -1
            self.cueEndMillis = cueEndSeconds.map { Int64(clamped: ($0 * 1000.0).rounded()) } ?? -1
            self.bucketCount = bucketCount
            self.legacyPeakCount = max(0, legacyPeakCount)
            self.spectralVersion = spectralVersion
        }

        public static func forTrack(
            _ track: Track,
            bucketCount: Int = SpectralWaveformLayout.canonicalAnalysisBuckets,
            legacyPeakCount: Int = 360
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
                bucketCount: bucketCount,
                legacyPeakCount: legacyPeakCount
            )
        }

        internal var filename: String {
            let raw = "\(trackID.uuidString)|\(fileSize)|\(fileMtimeMillis)|\(cueStartMillis)|\(cueEndMillis)|\(bucketCount)|\(legacyPeakCount)|\(spectralVersion)"
            let digest = SHA256.hash(data: Data(raw.utf8))
            let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
            return "\(hex).sksw"
        }
    }

    /// Loads a cached `WaveformEnvelope` if present and valid; silently discards corrupt cache files.
    public func load(for key: CacheKey) -> WaveformEnvelope? {
        let fileURL = directoryURL.appendingPathComponent(key.filename)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let envelope = Self.decodeBinary(data),
              envelope.peaks.count == key.bucketCount,
              envelope.spectralBins?.count == key.bucketCount,
              envelope.spectralVersion == key.spectralVersion else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        // Touch access/modification date best-effort for LRU eviction
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        return envelope
    }

    /// Stores `envelope` atomically and evicts oldest cache entries if total cache size exceeds `maxBytes`.
    public func store(_ envelope: WaveformEnvelope, for key: CacheKey) {
        guard let bins = envelope.spectralBins,
              bins.count == envelope.peaks.count,
              envelope.peaks.count == key.bucketCount else {
            return
        }
        guard let encoded = Self.encodeBinary(envelope, spectralVersion: key.spectralVersion) else { return }

        lock.withLock {
            let fm = FileManager.default
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let fileURL = directoryURL.appendingPathComponent(key.filename)
            try? encoded.write(to: fileURL, options: .atomic)
            evictIfNeededLocked(fileManager: fm)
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
        for url in entries where url.pathExtension == "sksw" {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let sz = Int64(vals?.fileSize ?? 0)
            let dt = vals?.contentModificationDate ?? .distantPast
            files.append((url, sz, dt))
            totalSize += sz
        }

        guard totalSize > maxBytes else { return }
        files.sort { $0.mtime < $1.mtime } // Oldest first
        let targetBytes = (maxBytes * 4) / 5
        for file in files where totalSize > targetBytes {
            try? fm.removeItem(at: file.url)
            totalSize -= file.size
        }
    }

    // MARK: - Compact Little-Endian Binary Serialization

    /// Header (36 bytes):
    /// - 4B magic ("SKSW")
    /// - 4B binaryFormatVersion (UInt32 = 2)
    /// - 4B spectralVersion (UInt32)
    /// - 4B bucketCount (UInt32)
    /// - 4B legacyPeakCount (UInt32)
    /// - 8B sampleRate (Double bitPattern)
    /// - 8B durationSeconds (Double bitPattern)
    /// Body (`bucketCount` × 20 bytes = 5 Float32s per bucket: peak, rms, lowPower, midPower, highPower)
    /// Tail (`legacyPeakCount` × 4 bytes = exact legacy SQLite peaks for bit-identical cache hits)
    internal static func encodeBinary(_ envelope: WaveformEnvelope, spectralVersion: Int) -> Data? {
        guard let bins = envelope.spectralBins,
              bins.count == envelope.peaks.count,
              envelope.rms.count == envelope.peaks.count else {
            return nil
        }
        let count = envelope.peaks.count
        let legacy = envelope.legacyPeaks ?? []
        guard count > 0, count <= 65_536, legacy.count <= 65_536 else { return nil }

        var data = Data(capacity: 36 + count * 20 + legacy.count * 4)
        data.append(contentsOf: magic)
        appendUInt32(&data, binaryFormatVersion)
        appendUInt32(&data, UInt32(max(0, spectralVersion)))
        appendUInt32(&data, UInt32(count))
        appendUInt32(&data, UInt32(legacy.count))
        appendUInt64(&data, envelope.sampleRate.bitPattern)
        appendUInt64(&data, envelope.durationSeconds.bitPattern)

        for i in 0..<count {
            appendFloat(&data, envelope.peaks[i])
            appendFloat(&data, envelope.rms[i])
            appendFloat(&data, bins[i].lowPower)
            appendFloat(&data, bins[i].midPower)
            appendFloat(&data, bins[i].highPower)
        }
        for p in legacy {
            appendFloat(&data, p)
        }
        return data
    }

    internal static func decodeBinary(_ data: Data) -> WaveformEnvelope? {
        guard data.count >= 36 else { return nil }
        guard data[0] == magic[0], data[1] == magic[1], data[2] == magic[2], data[3] == magic[3] else {
            return nil
        }
        let formatVersion = readUInt32(data, offset: 4)
        guard formatVersion == binaryFormatVersion else { return nil }
        let spectralVersion = Int(readUInt32(data, offset: 8))
        let count = Int(readUInt32(data, offset: 12))
        let legacyCount = Int(readUInt32(data, offset: 16))
        guard count > 0, count <= 65_536, legacyCount >= 0, legacyCount <= 65_536,
              data.count == 36 + count * 20 + legacyCount * 4 else {
            return nil
        }
        let sampleRate = Double(bitPattern: readUInt64(data, offset: 20))
        let durationSeconds = Double(bitPattern: readUInt64(data, offset: 28))
        guard sampleRate.isFinite, sampleRate > 0, durationSeconds.isFinite, durationSeconds >= 0 else {
            return nil
        }

        var peaks: [Float] = []
        var rms: [Float] = []
        var bins: [SpectralWaveformBin] = []
        peaks.reserveCapacity(count)
        rms.reserveCapacity(count)
        bins.reserveCapacity(count)

        var offset = 36
        for _ in 0..<count {
            let p = readFloat(data, offset: offset)
            let r = readFloat(data, offset: offset + 4)
            let lo = readFloat(data, offset: offset + 8)
            let mi = readFloat(data, offset: offset + 12)
            let hi = readFloat(data, offset: offset + 16)
            guard p.isFinite, r.isFinite, lo.isFinite, mi.isFinite, hi.isFinite else { return nil }
            peaks.append(p)
            rms.append(r)
            bins.append(SpectralWaveformBin(lowPower: lo, midPower: mi, highPower: hi))
            offset += 20
        }

        var legacyPeaks: [Float]? = nil
        if legacyCount > 0 {
            var lp: [Float] = []
            lp.reserveCapacity(legacyCount)
            for _ in 0..<legacyCount {
                let v = readFloat(data, offset: offset)
                guard v.isFinite else { return nil }
                lp.append(v)
                offset += 4
            }
            legacyPeaks = lp
        }

        return WaveformEnvelope(
            peaks: peaks,
            rms: rms,
            sampleRate: sampleRate,
            durationSeconds: durationSeconds,
            spectralBins: bins,
            spectralVersion: spectralVersion,
            legacyPeaks: legacyPeaks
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

    private static func readUInt32(_ data: Data, offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset])
        let b1 = UInt32(data[offset + 1]) << 8
        let b2 = UInt32(data[offset + 2]) << 16
        let b3 = UInt32(data[offset + 3]) << 24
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
}

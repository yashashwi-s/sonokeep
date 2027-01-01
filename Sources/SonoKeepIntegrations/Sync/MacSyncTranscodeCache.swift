#if os(macOS)
import Foundation
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepSync

/// Resolved audio file ready for byte-range streaming to an iPhone or iPad over Wi-Fi Sync.
public struct PreparedSyncAudioFile: Codable, Sendable, Hashable {
    /// SHA-256 of the original source track on Mac (used as the protocol's `contentSHA256`).
    public let sourceContentSHA256: String
    /// Local path on Mac that will be read for byte-range chunks (either original or cached AAC 256 `.m4a`).
    public let servedFilePath: String
    /// SHA-256 of the exact bytes being served (`sourceContentSHA256` for originals, or transcoded `.m4a` SHA-256).
    public let exportedContentSHA256: String
    /// Exact byte size of `servedFilePath` on disk.
    public let byteSize: Int64
    /// `true` when this file is a cached AAC 256 kbps transcode of a lossless source.
    public let isTranscodedAAC256: Bool

    public var servedFileURL: URL {
        URL(fileURLWithPath: servedFilePath)
    }

    public init(
        sourceContentSHA256: String,
        servedFilePath: String,
        exportedContentSHA256: String,
        byteSize: Int64,
        isTranscodedAAC256: Bool
    ) {
        self.sourceContentSHA256 = sourceContentSHA256
        self.servedFilePath = servedFilePath
        self.exportedContentSHA256 = exportedContentSHA256
        self.byteSize = byteSize
        self.isTranscodedAAC256 = isTranscodedAAC256
    }
}

/// Sandbox-safe, zero-FFmpeg lossless-to-AAC-256 transcode cache for Mac <-> iPhone/iPad Wi-Fi Sync.
///
/// - Converts supported lossless formats (FLAC, ALAC, WAV, AIFF, WavPack, APE) to AAC 256 kbps (`.m4a`)
///   using native Apple CoreAudio `ExtAudioFile` / `AudioConverter` + in-process sandbox decoders via `FormatConverter`.
/// - Caches transcoded files at `<cacheDirectory>/<sourceContentSHA256>.m4a` alongside cached SHA-256 & byte size metadata.
/// - Preserves metadata tags and embedded artwork while NEVER modifying original audio files.
/// - Passes already-lossy tracks (AAC, MP3, Opus, Ogg Vorbis) through directly without re-encoding.
public actor MacSyncTranscodeCache {
    /// Lossless formats eligible for optional "Save space" AAC 256 kbps transcoding.
    public static let losslessTranscodeFormats: Set<AudioFormat> = Set(
        AudioFormat.allCases.filter(\.isEligibleForAAC256SyncTranscode)
    )

    /// Already-lossy mobile-supported formats that always pass through untouched without re-encoding.
    public static let lossyPassthroughFormats: Set<AudioFormat> = [
        .aac, .mp3, .opus, .ogg
    ]

    /// Native CoreAudio AAC 256 kbps conversion preset preserving all metadata tags and embedded artwork.
    public static let aac256Preset = ConversionPreset(
        id: "sonokeep-sync-aac-256",
        name: "AAC 256 kbps (M4A)",
        targetFormat: .aac,
        bitrateKbps: 256,
        preserveTags: true,
        preserveArtwork: true
    )

    public nonisolated let cacheDirectory: URL

    private struct CacheSidecarMetadata: Codable, Sendable {
        let sourceContentSHA256: String
        let exportedContentSHA256: String
        let byteSize: Int64
    }

    private var memoryEntries: [String: PreparedSyncAudioFile] = [:]
    private var inFlightTasks: [String: Task<PreparedSyncAudioFile, Error>] = [:]

    public init(cacheDirectory: URL? = nil) {
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory.standardizedFileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = appSupport
                .appendingPathComponent("SonoKeep", isDirectory: true)
                .appendingPathComponent("SyncTranscodeCache", isDirectory: true)
                .standardizedFileURL
        }
    }

    // MARK: - Policy & Estimation Helpers

    /// Returns `true` when `track` should be transcoded to AAC 256 kbps given `preferAAC256`.
    /// Lossy formats (AAC, MP3, Opus, Ogg Vorbis) always return `false`.
    public static func shouldTranscode(track: Track, preferAAC256: Bool) -> Bool {
        guard preferAAC256 else { return false }
        let format = resolvedFormat(for: track)
        return format.isEligibleForAAC256SyncTranscode
    }

    /// Returns `true` when `format` should be transcoded to AAC 256 kbps given `preferAAC256`.
    public static func shouldTranscode(format: AudioFormat, preferAAC256: Bool) -> Bool {
        guard preferAAC256 else { return false }
        return format.isEligibleForAAC256SyncTranscode
    }

    /// Estimates transfer bytes for `track` under either original or AAC 256 transcode mode.
    public static func estimateTransferBytes(for track: Track, saveSpaceAAC256: Bool) -> Int64 {
        let originalSize = max(0, track.fileSize)
        guard shouldTranscode(track: track, preferAAC256: saveSpaceAAC256) else {
            return originalSize
        }
        let duration = track.effectiveDurationSeconds
        if duration > 0 {
            // 256 kbps = 32,000 bytes/sec + ~96 KiB MP4 container & artwork overhead
            let estimated = Int64(clamped: (duration * 32_000.0 + 96_000).rounded())
            if originalSize > 0 {
                return min(originalSize, max(16_384, estimated))
            }
            return max(16_384, estimated)
        }
        // Fallback ratio (~35% of lossless size) when duration is unknown
        return originalSize > 0 ? max(16_384, Int64(Double(originalSize) * 0.35)) : 0
    }

    public static func resolvedFormat(for track: Track) -> AudioFormat {
        if track.format != .unknown {
            return track.format
        }
        let ext = URL(fileURLWithPath: track.filePath).pathExtension
        return AudioFormat.from(fileExtension: ext)
    }

    /// Canonical cached `.m4a` file URL for a given `sourceContentSHA256`.
    public nonisolated func cachedFileURL(forSourceSHA256 sourceContentSHA256: String) -> URL {
        let key = Self.sanitizedCacheKey(sourceContentSHA256)
        return cacheDirectory.appendingPathComponent("\(key).m4a")
    }

    private nonisolated func sidecarURL(forSourceSHA256 sourceContentSHA256: String) -> URL {
        let key = Self.sanitizedCacheKey(sourceContentSHA256)
        return cacheDirectory.appendingPathComponent("\(key).meta.json")
    }

    // MARK: - Prepare / Transcode with Concurrent Coalescing

    /// Prepares a track for byte-range sync streaming, either passing through the original file
    /// or returning a cached AAC 256 kbps `.m4a` transcode for lossless tracks when `preferAAC256 == true`.
    /// Original source audio files are never modified.
    public func prepareFile(
        for track: Track,
        sourceContentSHA256: String,
        preferAAC256: Bool,
        artworksOverride: [EmbeddedArtwork]? = nil
    ) async throws -> PreparedSyncAudioFile {
        let sourceURL = URL(fileURLWithPath: track.filePath).standardizedFileURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw SyncTransferError.fileNotFound(sourceURL.path)
        }

        let format = Self.resolvedFormat(for: track)
        guard SupportedMobileFormats.isSupported(format: format) else {
            let reason = SupportedMobileFormats.evaluate(format: format).refusalReason
                ?? SupportedMobileFormats.unknownRefusalReason
            throw SyncErrorMessage(code: .unsupportedFormat, message: reason)
        }

        // Lossy pass-through or original-quality request: never re-encode.
        guard Self.shouldTranscode(format: format, preferAAC256: preferAAC256) else {
            let attrs = try fm.attributesOfItem(atPath: sourceURL.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            return PreparedSyncAudioFile(
                sourceContentSHA256: sourceContentSHA256,
                servedFilePath: sourceURL.path,
                exportedContentSHA256: sourceContentSHA256,
                byteSize: size,
                isTranscodedAAC256: false
            )
        }

        let cacheKey = Self.sanitizedCacheKey(sourceContentSHA256)
        if let existing = cachedEntry(forKey: cacheKey, sourceContentSHA256: sourceContentSHA256) {
            return existing
        }

        if let running = inFlightTasks[cacheKey] {
            return try await running.value
        }

        let targetURL = cachedFileURL(forSourceSHA256: sourceContentSHA256)
        let metaURL = sidecarURL(forSourceSHA256: sourceContentSHA256)
        let cacheRoot = cacheDirectory

        let task = Task<PreparedSyncAudioFile, Error> {
            try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)

            // Guard against ever overwriting the original file
            guard sourceURL.standardizedFileURL.path != targetURL.standardizedFileURL.path else {
                throw SyncErrorMessage(code: .internalError, message: String(localized: "Transcode target collided with source path."))
            }

            let stagingURL = cacheRoot.appendingPathComponent(".transcode-\(UUID().uuidString).m4a")
            defer {
                if FileManager.default.fileExists(atPath: stagingURL.path) {
                    try? FileManager.default.removeItem(at: stagingURL)
                }
            }

            // The phone keeps one file per content hash and plays CUE tracks by their offsets, so a single-file
            // album is converted whole. `convert` would trim it to whichever track asked first.
            var wholeFile = track
            wholeFile.cueSheetPath = nil
            wholeFile.cueTrackNumber = nil
            wholeFile.cueStartSeconds = nil
            wholeFile.cueEndSeconds = nil

            _ = try await FormatConverter.convert(
                track: wholeFile,
                outputURL: stagingURL,
                preset: Self.aac256Preset,
                artworksOverride: artworksOverride
            )

            let exportedSHA = try SyncSHA256.hashFile(at: stagingURL)
            let attrs = try FileManager.default.attributesOfItem(atPath: stagingURL.path)
            let byteSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0

            let fmLocal = FileManager.default
            if fmLocal.fileExists(atPath: targetURL.path) {
                _ = try fmLocal.replaceItemAt(targetURL, withItemAt: stagingURL)
            } else {
                try fmLocal.moveItem(at: stagingURL, to: targetURL)
            }

            let sidecar = CacheSidecarMetadata(
                sourceContentSHA256: sourceContentSHA256,
                exportedContentSHA256: exportedSHA,
                byteSize: byteSize
            )
            if let sidecarData = try? JSONEncoder().encode(sidecar) {
                try? sidecarData.write(to: metaURL, options: [.atomic])
            }

            return PreparedSyncAudioFile(
                sourceContentSHA256: sourceContentSHA256,
                servedFilePath: targetURL.path,
                exportedContentSHA256: exportedSHA,
                byteSize: byteSize,
                isTranscodedAAC256: true
            )
        }

        inFlightTasks[cacheKey] = task
        do {
            let prepared = try await task.value
            inFlightTasks.removeValue(forKey: cacheKey)
            memoryEntries[cacheKey] = prepared
            return prepared
        } catch {
            inFlightTasks.removeValue(forKey: cacheKey)
            throw error
        }
    }

    /// Returns a verified cached AAC 256 entry if already present on disk.
    public func cachedEntry(forSourceSHA256 sourceContentSHA256: String) -> PreparedSyncAudioFile? {
        cachedEntry(forKey: Self.sanitizedCacheKey(sourceContentSHA256), sourceContentSHA256: sourceContentSHA256)
    }

    private func cachedEntry(forKey cacheKey: String, sourceContentSHA256: String) -> PreparedSyncAudioFile? {
        let fm = FileManager.default
        if let hit = memoryEntries[cacheKey],
           fm.fileExists(atPath: hit.servedFilePath),
           let attrs = try? fm.attributesOfItem(atPath: hit.servedFilePath),
           let diskSize = (attrs[.size] as? NSNumber)?.int64Value,
           diskSize == hit.byteSize,
           diskSize > 0 {
            return hit
        }

        let targetURL = cachedFileURL(forSourceSHA256: sourceContentSHA256)
        guard fm.fileExists(atPath: targetURL.path),
              let attrs = try? fm.attributesOfItem(atPath: targetURL.path),
              let diskSize = (attrs[.size] as? NSNumber)?.int64Value,
              diskSize > 0 else {
            return nil
        }

        let metaURL = sidecarURL(forSourceSHA256: sourceContentSHA256)
        let exportedHash: String
        if let metaData = try? Data(contentsOf: metaURL),
           let sidecar = try? JSONDecoder().decodeStored(CacheSidecarMetadata.self, from: metaData),
           sidecar.byteSize == diskSize,
           !sidecar.exportedContentSHA256.isEmpty {
            exportedHash = sidecar.exportedContentSHA256
        } else if let computed = try? SyncSHA256.hashFile(at: targetURL) {
            exportedHash = computed
            let sidecar = CacheSidecarMetadata(
                sourceContentSHA256: sourceContentSHA256,
                exportedContentSHA256: computed,
                byteSize: diskSize
            )
            if let encoded = try? JSONEncoder().encode(sidecar) {
                try? encoded.write(to: metaURL, options: [.atomic])
            }
        } else {
            return nil
        }

        let entry = PreparedSyncAudioFile(
            sourceContentSHA256: sourceContentSHA256,
            servedFilePath: targetURL.path,
            exportedContentSHA256: exportedHash,
            byteSize: diskSize,
            isTranscodedAAC256: true
        )
        memoryEntries[cacheKey] = entry
        return entry
    }

    /// Returns total disk usage in bytes of all cached `.m4a` transcode files.
    public func cacheSizeBytes() -> Int64 {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for url in urls where url.pathExtension.lowercased() == "m4a" {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(max(0, size))
            }
        }
        return total
    }

    /// Clears all cached `.m4a` transcodes and sidecar metadata files without ever touching original library files.
    public func clearCache() throws {
        memoryEntries.removeAll()
        let fm = FileManager.default
        guard fm.fileExists(atPath: cacheDirectory.path) else { return }
        let items = try fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
        for item in items {
            try? fm.removeItem(at: item)
        }
    }

    private static func sanitizedCacheKey(_ raw: String) -> String {
        let filtered = raw.lowercased().filter { $0.isHexDigit || $0 == "-" || $0 == "_" }
        return filtered.isEmpty ? SyncSHA256.hashData(Data(raw.utf8)) : filtered
    }
}
#endif

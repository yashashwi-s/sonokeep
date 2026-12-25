import Foundation
import SonoKeepCore
import SonoKeepSync
func labsys(_ n: String, _ b: UnsafeMutablePointer<CChar>?, _ s: UnsafeMutablePointer<Int>, _ x: Int?, _ y: Int) -> Int32 { s.pointee = 0; return -1 }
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
public actor MacSyncTranscodeCache {
 public init(cacheDirectory: URL? = nil) {}
 public static let losslessTranscodeFormats: Set<AudioFormat> = [.flac, .alac, .wav, .aiff, .wavpack, .ape]
    // MARK: - Policy & Estimation Helpers

    /// Returns `true` when `track` should be transcoded to AAC 256 kbps given `preferAAC256`.
    /// Lossy formats (AAC, MP3, Opus, Ogg Vorbis) always return `false`.
    public static func shouldTranscode(track: Track, preferAAC256: Bool) -> Bool {
        guard preferAAC256 else { return false }
        let format = resolvedFormat(for: track)
        return losslessTranscodeFormats.contains(format)
    }

    /// Returns `true` when `format` should be transcoded to AAC 256 kbps given `preferAAC256`.
    public static func shouldTranscode(format: AudioFormat, preferAAC256: Bool) -> Bool {
        guard preferAAC256 else { return false }
        return losslessTranscodeFormats.contains(format)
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

 public func prepareFile(for track: Track, sourceContentSHA256: String, preferAAC256: Bool, artworksOverride: Any? = nil) async throws -> PreparedSyncAudioFile {
  let size = (try FileManager.default.attributesOfItem(atPath: track.filePath)[.size] as? NSNumber)?.int64Value ?? 0
  return PreparedSyncAudioFile(sourceContentSHA256: sourceContentSHA256, servedFilePath: track.filePath, exportedContentSHA256: sourceContentSHA256, byteSize: size, isTranscodedAAC256: false)
 }
}
func CFAbsoluteTimeGetCurrent() -> Double { Date().timeIntervalSinceReferenceDate }

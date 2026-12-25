import Foundation
import SonoKeepCore
public struct LabImage: Sendable { public let data: Data; public let mimeType: String; public let width: Int; public let height: Int }
public struct LabImageInfo: Sendable { public let sha256: String; public let mimeType: String; public let width: Int; public let height: Int }
public enum MetadataIO { public static func extractArtworks(from: URL) throws -> [LabImage] { [] } }
public enum ArtworkManager { public static func inspectImage(_ d: Data) -> LabImageInfo? { nil } }
public struct SafeTagWriter: Sendable {
    public init(snapshotDirectory: URL, backupRawFiles: Bool) {}
    public func writeTracks(_ t: [Track], baseTracksByID: [UUID: Track], policy: TagWritePolicy, operationName: String) throws -> Int { 0 }
}

public enum FormatConverter {
    /// A different file, about as big as AAC 256 is, always the same for the same song.
    public static func convert(track: Track, outputURL: URL, preset: ConversionPreset, artworksOverride: [EmbeddedArtwork]? = nil) async throws -> Int {
        let source = try Data(contentsOf: URL(fileURLWithPath: track.filePath))
        try (Data("AAC".utf8) + Data(source.prefix(source.count / 3).map { $0 ^ 0x55 })).write(to: outputURL)
        return 0
    }
}

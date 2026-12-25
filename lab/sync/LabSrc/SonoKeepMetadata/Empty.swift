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

import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// One change to the pictures inside an audio file.
///
/// `SafeTagWriter` replaces every picture in a file with the list it is given. An edit is therefore
/// described as a single change and applied to that file's own current pictures, so the pictures it
/// does not name always survive and one file's pictures can never reach another file.
public enum EmbeddedArtworkEdit: Sendable, Equatable {
    /// Replaces picture `page` (0-based) of the same kind, or adds it when the file has no such picture.
    case replace(EmbeddedArtwork, page: Int = 0)
    /// Adds another picture, keeping every existing one.
    case add(EmbeddedArtwork)
    /// Removes picture `page` (0-based) of `kind`, or every picture of that kind when `page` is nil.
    case remove(ArtworkKind, page: Int? = nil)

    public var kind: ArtworkKind {
        switch self {
        case .replace(let art, _), .add(let art): return art.kind
        case .remove(let kind, _): return kind
        }
    }

    /// The new picture, or nil for a removal.
    public var picture: EmbeddedArtwork? {
        switch self {
        case .replace(let art, _), .add(let art): return art
        case .remove: return nil
        }
    }

    /// Returns `pictures` with only this change made.
    public func applied(to pictures: [EmbeddedArtwork]) -> [EmbeddedArtwork] {
        var result = pictures
        let matches = pictures.indices.filter { pictures[$0].kind == kind }
        switch self {
        case .replace(let art, let page):
            if matches.indices.contains(page) {
                result[matches[page]] = art
            } else {
                Self.insert(art, into: &result)
            }
        case .add(let art):
            Self.insert(art, into: &result)
        case .remove(let kind, let page):
            if matches.isEmpty {
                // A file whose only picture is untyped shows it as the front cover, so removing
                // the front cover means that picture.
                if kind == .frontCover, pictures.count == 1, pictures[0].kind == .other {
                    result.removeAll()
                }
            } else if let page {
                if matches.indices.contains(page) {
                    result.remove(at: matches[page])
                }
            } else {
                result.removeAll { $0.kind == kind }
            }
        }
        return result
    }

    private static func insert(_ art: EmbeddedArtwork, into pictures: inout [EmbeddedArtwork]) {
        if art.kind == .frontCover, !pictures.contains(where: { $0.kind == .frontCover }) {
            // Some players only look at the first picture.
            pictures.insert(art, at: 0)
        } else {
            pictures.append(art)
        }
    }

    /// Reads each track's file and applies its edit to that file's own pictures. Also returns the
    /// tracks with their cover details taken from the resulting pictures. Call off the main thread.
    /// Throws when a file cannot be read, so a failed read is never mistaken for "no pictures".
    static func resolve(
        _ edits: [UUID: EmbeddedArtworkEdit],
        for tracks: [Track]
    ) throws -> (pictures: [UUID: [EmbeddedArtwork]], tracks: [UUID: Track]) {
        var picturesByTrackID: [UUID: [EmbeddedArtwork]] = [:]
        var tracksByID: [UUID: Track] = [:]
        // Tracks of one album usually carry identical pictures; keep one copy of each in memory.
        var shared: Set<EmbeddedArtwork> = []
        var inspected: [EmbeddedArtwork: ArtworkDimensions] = [:]

        for track in tracks {
            guard let edit = edits[track.id] else { continue }
            let current = try MetadataIO.extractArtworks(from: URL(fileURLWithPath: track.filePath))
            let updated = edit.applied(to: current).map { shared.insert($0).memberAfterInsert }
            picturesByTrackID[track.id] = updated

            var refreshed = track
            refreshed.hasBackCover = updated.contains { $0.kind == .backCover }
            refreshed.hasBooklet = updated.contains { $0.kind == .booklet }
            if edit.kind == .frontCover {
                if let cover = updated.first(where: { $0.kind == .frontCover }) ?? updated.first {
                    let info = inspected[cover] ?? ArtworkManager.inspectImage(cover.data)
                    inspected[cover] = info
                    refreshed.artworkHash = info?.sha256
                    refreshed.artworkWidth = info?.width ?? 0
                    refreshed.artworkHeight = info?.height ?? 0
                    refreshed.hasFrontCover = cover.kind == .frontCover
                        || (updated.count == 1 && cover.kind == .other)
                } else {
                    refreshed.artworkHash = nil
                    refreshed.artworkWidth = 0
                    refreshed.artworkHeight = 0
                    refreshed.hasFrontCover = false
                }
            }
            tracksByID[track.id] = refreshed
        }
        return (picturesByTrackID, tracksByID)
    }
}

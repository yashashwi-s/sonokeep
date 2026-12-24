import Foundation
import SonoKeepCore

/// Things the user deletes for good. The deletion is noted too, otherwise the next sync with the Mac brings them back.
extension LibraryDatabase {
    func deleteBookmarkForGood(_ bookmark: TrackBookmark) throws {
        try deleteBookmark(id: bookmark.id)
        try upsertSidecarTombstone(SidecarTombstone(
            entityKind: SidecarMergeEngine.EntityKind.bookmark,
            entityID: bookmark.id.uuidString,
            deletedAt: Date(),
            trackID: bookmark.trackID
        ))
    }

    func deletePhysicalEditionForGood(_ edition: PhysicalEdition) throws {
        try deletePhysicalEdition(id: edition.id)
        try upsertSidecarTombstone(SidecarTombstone(
            entityKind: SidecarMergeEngine.EntityKind.physicalEdition,
            entityID: edition.id.uuidString,
            deletedAt: Date(),
            albumKey: edition.albumKey
        ))
    }
}

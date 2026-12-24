import Foundation
import SonoKeepCore

extension LibraryDatabase {
    /// Reads songs, changes them and saves them in one step on the database. A heart, a rating or a play that arrives
    /// between a separate read and save would be overwritten with the old value.
    /// - Parameter change: returns false for a song that stays as it is.
    /// - Returns: the changed songs.
    @discardableResult
    func changeMobileTracks(
        _ ids: [UUID], includeBlobs: Bool = false, _ change: @Sendable (inout Track) -> Bool
    ) throws -> [Track] {
        var changed: [Track] = []
        for var track in try fetchTracks(ids: ids, includeBlobs: includeBlobs) {
            if change(&track) { changed.append(track) }
        }
        try upsertTracks(changed)
        return changed
    }
}

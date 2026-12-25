import Foundation
import SQLite3

/// For work that reads many songs, takes a while and then saves them: it notices when anything was saved in between.
extension LibraryDatabase {
    /// How many rows were written since the library was opened. The same number twice means that nothing changed.
    public func writeCount() throws -> Int {
        Int(sqlite3_total_changes(try requireHandle()))
    }

    /// The songs, and the `writeCount` they belong to.
    public func fetchTracksAndWriteCount(ids: [UUID], includeBlobs: Bool) throws -> (tracks: [Track], writes: Int) {
        (try fetchTracks(ids: ids, includeBlobs: includeBlobs), try writeCount())
    }

    /// Saves the songs only if nothing was written since `writes`. False when it was, and then nothing is saved.
    public func upsertTracks(_ tracks: [Track], ifWriteCountIs writes: Int) throws -> Bool {
        guard try writeCount() == writes else { return false }
        try upsertTracks(tracks)
        return true
    }
}

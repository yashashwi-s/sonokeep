import Foundation
import SQLite3

extension LibraryDatabase {
    /// The IDs of `AlbumSummaryRow` for the albums these songs are on, without reading whole songs.
    public func albumIDs(ofTracks ids: Set<UUID>) throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        var found = Set<String>()
        func add(_ stmt: OpaquePointer, artist: Int32, album: Int32) {
            let artistName = Self.columnString(stmt, artist).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let albumName = Self.columnString(stmt, album).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            found.insert("\(artistName)|\(albumName)")
        }
        // Looking up very many songs one by one takes longer than going through all of them.
        if ids.count > 5_000 {
            let stmt = try prepare("SELECT id, album_artist_display, album FROM tracks WHERE album != '';")
            defer { sqlite3_finalize(stmt) }
            var steps = 0
            while sqlite3_step(stmt) == SQLITE_ROW {
                if steps & 0x7FF == 0 { try Task.checkCancellation() }
                steps += 1
                if let id = UUID(uuidString: Self.columnString(stmt, 0)), ids.contains(id) { add(stmt, artist: 1, album: 2) }
            }
            return found
        }
        let all = Array(ids)
        for start in stride(from: 0, to: all.count, by: 500) {
            try Task.checkCancellation()
            let some = all[start..<min(start + 500, all.count)]
            let places = Array(repeating: "?", count: some.count).joined(separator: ", ")
            let stmt = try prepare("SELECT DISTINCT album_artist_display, album FROM tracks WHERE id IN (\(places)) AND album != '';")
            defer { sqlite3_finalize(stmt) }
            for (index, id) in some.enumerated() { Self.bindText(stmt, Int32(index + 1), id.uuidString) }
            while sqlite3_step(stmt) == SQLITE_ROW { add(stmt, artist: 0, album: 1) }
        }
        return found
    }
}

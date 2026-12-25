import Foundation
import SQLite3

extension LibraryDatabase {
    /// Fetches lightweight album-shuffle metadata (`albumKey`, `discNumber`, `trackNumber`) for the given track IDs.
    /// Reads only 5 scalar columns from `tracks`, avoiding full `Track` hydration.
    /// Uses chunked primary-key `IN` lookups for `<= 2_000` unique IDs and a single table scan for larger queues.
    public func fetchQueueAlbumMeta(ids: [UUID]) throws -> [UUID: PlayQueueManager.TrackAlbumMeta] {
        guard !ids.isEmpty else { return [:] }

        var idByString: [String: UUID] = [:]
        idByString.reserveCapacity(ids.count)
        for id in ids {
            let key = id.uuidString
            if idByString[key] == nil {
                idByString[key] = id
            }
        }
        guard !idByString.isEmpty else { return [:] }

        var result: [UUID: PlayQueueManager.TrackAlbumMeta] = [:]
        result.reserveCapacity(idByString.count)
        var internedKeys: [String: String] = [:]
        var lastRawAlbum = ""
        var lastRawArtist = ""
        var lastSharedKey = ""
        var hasLastKey = false

        @inline(__always)
        func recordRow(id: UUID, stmt: OpaquePointer) {
            let album = Self.columnString(stmt, 1)
            let albumArtistDisplay = Self.columnString(stmt, 2)
            let discNumber = Self.columnOptionalInt(stmt, 3)
            let trackNumber = Self.columnOptionalInt(stmt, 4)

            let sharedKey: String
            if hasLastKey && !album.isEmpty && album == lastRawAlbum && albumArtistDisplay == lastRawArtist {
                sharedKey = lastSharedKey
            } else {
                let rawMeta = PlayQueueManager.TrackAlbumMeta.make(
                    id: id,
                    album: album,
                    albumArtistDisplay: albumArtistDisplay,
                    discNumber: discNumber,
                    trackNumber: trackNumber
                )
                if let existing = internedKeys[rawMeta.albumKey] {
                    sharedKey = existing
                } else {
                    internedKeys[rawMeta.albumKey] = rawMeta.albumKey
                    sharedKey = rawMeta.albumKey
                }
                if album.contains(where: { !$0.isWhitespace && !$0.isNewline }) {
                    lastRawAlbum = album
                    lastRawArtist = albumArtistDisplay
                    lastSharedKey = sharedKey
                    hasLastKey = true
                }
            }
            result[id] = PlayQueueManager.TrackAlbumMeta(
                albumKey: sharedKey,
                discNumber: discNumber ?? 1,
                trackNumber: trackNumber ?? Int.max
            )
        }

        if idByString.count <= 2_000 {
            let uniqueKeys = Array(idByString.keys)
            let chunkSize = 500
            var idx = 0
            while idx < uniqueKeys.count {
                try Task.checkCancellation()
                let end = min(idx + chunkSize, uniqueKeys.count)
                let count = end - idx
                let placeholders = Array(repeating: "?", count: count).joined(separator: ", ")
                let stmt = try prepare(
                    "SELECT id, album, album_artist_display, disc_number, track_number FROM tracks WHERE id IN (\(placeholders));"
                )
                defer { sqlite3_finalize(stmt) }
                for offset in 0..<count {
                    Self.bindText(stmt, Int32(offset + 1), uniqueKeys[idx + offset])
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let idStr = Self.columnString(stmt, 0)
                    guard let id = idByString[idStr] else { continue }
                    recordRow(id: id, stmt: stmt)
                }
                idx = end
            }
        } else {
            let stmt = try prepare(
                "SELECT id, album, album_artist_display, disc_number, track_number FROM tracks;"
            )
            defer { sqlite3_finalize(stmt) }
            let targetCount = idByString.count
            var scanned = 0
            while sqlite3_step(stmt) == SQLITE_ROW {
                scanned += 1
                if (scanned & 4_095) == 0 {
                    try Task.checkCancellation()
                }
                let idStr = Self.columnString(stmt, 0)
                guard let id = idByString[idStr] else { continue }
                recordRow(id: id, stmt: stmt)
                if result.count == targetCount {
                    break
                }
            }
        }

        return result
    }
}

import Foundation
import SQLite3

/// A song that was on the phone before pairing. When the Mac has the very same file, its row is saved beside the phone's own
/// one, with the same file, and the song shows twice.
extension LibraryDatabase {
    /// Songs of this device (key) that the Mac `peerID` has too (value). Only what is certain: both rows are for one file with
    /// one content, no third row is, one was made here, and the other one came from this Mac. Everything else stays as it is.
    public func ownCopiesOfMacSongs(from peerID: String) throws -> [UUID: UUID] {
        // With a second Mac, each has its own number of plays of a song.
        guard try fetchSyncPeers().map(\.peerID) == [peerID] else { return [:] }
        let stmt = try prepare("""
        SELECT a.id, b.id FROM tracks a JOIN tracks b ON b.file_path = a.file_path AND b.id > a.id
        WHERE a.file_path IN (SELECT file_path FROM tracks GROUP BY file_path HAVING COUNT(*) = 2)
          AND a.content_sha256 != '' AND b.content_sha256 = a.content_sha256
          AND a.cue_sheet_path IS NULL AND b.cue_sheet_path IS NULL
          AND a.cue_track_number IS NULL AND b.cue_track_number IS NULL
          AND a.source_id IS NULL AND b.source_id IS NULL;
        """)
        defer { sqlite3_finalize(stmt) }
        var rows: [(UUID, UUID)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let first = UUID(uuidString: Self.columnString(stmt, 0)),
                  let second = UUID(uuidString: Self.columnString(stmt, 1)) else { continue }
            rows.append((first, second))
        }
        var pairs: [UUID: UUID] = [:]
        for (first, second) in rows {
            let firstOrigins = try origins(ofTrack: first), secondOrigins = try origins(ofTrack: second)
            let own: UUID, macs: UUID
            if firstOrigins.allSatisfy({ $0 == "local" }), secondOrigins.first == peerID {
                (own, macs) = (first, second)
            } else if secondOrigins.allSatisfy({ $0 == "local" }), firstOrigins.first == peerID {
                (own, macs) = (second, first)
            } else { continue }
            guard !firstOrigins.isEmpty, !secondOrigins.isEmpty,
                  let mine = try fetchTrack(id: own), let theirs = try fetchTrack(id: macs),
                  Self.mayJoin(mine, into: theirs) else { continue }
            pairs[own] = macs
        }
        return pairs
    }

    /// Who wrote this row, the first one first. Empty for a song from before the change log.
    private func origins(ofTrack id: UUID) throws -> [String] {
        let stmt = try prepare("""
        SELECT origin_device_id FROM change_log WHERE entity_type = 'track' AND entity_id = ? ORDER BY seq;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        var origins: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW { origins.append(Self.columnString(stmt, 0)) }
        return origins
    }

    /// False when something of the phone's own song would be lost: tags typed here, words or a cover the Mac does not have, or
    /// a star or heart without a date, which the Mac could not compare with its own.
    private static func mayJoin(_ mine: Track, into theirs: Track) -> Bool {
        guard mine.userEditedFields.isEmpty, !mine.hasLegacyMetadataGuard else { return false }
        if mine.hasLyrics, !theirs.hasLyrics { return false }
        if mine.hasFrontCover, !theirs.hasFrontCover { return false }
        if mine.ratingUpdatedAt == nil, mine.rating > 0, mine.rating != theirs.rating { return false }
        if mine.lovedUpdatedAt == nil, mine.isLoved, !theirs.isLoved { return false }
        return true
    }

    /// Makes one song of each of `pairs`, as `ownCopiesOfMacSongs` found them: the Mac's row stays and takes over what was done with
    /// the other one. No file is touched. Returns the rows that are gone.
    @discardableResult
    public func joinOwnCopies(_ pairs: [UUID: UUID], from peerID: String) throws -> Set<UUID> {
        guard !pairs.isEmpty else { return [] }
        return try withTransaction { () -> Set<UUID> in
            let certain = try ownCopiesOfMacSongs(from: peerID).filter { pairs[$0.key] == $0.value }
            guard !certain.isEmpty else { return [] }
            var joined: [Track] = [], skips: [PlayStatChangeEvent] = []
            var news: [(id: UUID, op: ChangeLogOperation, json: String, at: Date)] = []
            for (own, macs) in certain {
                guard let mine = try fetchTrack(id: own), var track = try fetchTrack(id: macs) else { continue }
                // The Mac has never counted these plays. When the phone sent them under the ID of its own row, the Mac did not know that
                // song, and the phone took them for counted. So they are all new, and the number the Mac knows stays.
                track.playCount += mine.playCount
                track.skipCount += mine.skipCount
                track.lastPlayed = [track.lastPlayed, mine.lastPlayed].compactMap { $0 }.max()
                track.dateAdded = min(track.dateAdded, mine.dateAdded)
                track.resumePositionSeconds = track.resumePositionSeconds ?? mine.resumePositionSeconds
                track.isSkippedInAutomation = track.isSkippedInAutomation || mine.isSkippedInAutomation
                if let date = mine.ratingUpdatedAt, date > track.ratingUpdatedAt ?? .distantPast {
                    track.rating = mine.rating
                    track.ratingUpdatedAt = date
                    let json = "{\"rating\":\(mine.rating),\"updatedAt\":\(date.timeIntervalSince1970)}"
                    news.append((id: macs, op: .rating, json: json, at: date))
                }
                if let date = mine.lovedUpdatedAt, date > track.lovedUpdatedAt ?? .distantPast {
                    track.isLoved = mine.isLoved
                    track.lovedUpdatedAt = date
                    let json = "{\"isLoved\":\(mine.isLoved),\"updatedAt\":\(date.timeIntervalSince1970)}"
                    news.append((id: macs, op: .loved, json: json, at: date))
                }
                if mine.skipCount > 0 {
                    skips.append(PlayStatChangeEvent(
                        trackID: macs, fileHash: track.fileHash, rating: track.rating, skipCountDelta: mine.skipCount,
                        lastPlayed: mine.lastPlayed
                    ))
                }
                joined.append(track)
            }
            // As a change of the Mac, so that nothing but the entries below goes to it.
            try upsertTracks(joined, originDeviceID: peerID, joinsTransaction: true)
            for new in news {
                try appendChangeLog(
                    entityType: .track, entityID: new.id.uuidString, op: new.op, payloadJSON: new.json, updatedAt: new.at
                )
            }
            try moveStatChanges(from: Array(certain.keys), adding: skips)
            // Playlists, history, notes, bookmarks and saved queues. The changed playlists go to the Mac with the next sync.
            try replaceTracks(certain)
            return Set(certain.keys)
        }
    }

    /// Skips wait here for the Mac. Those under the old IDs would be sent for songs it does not know.
    private func moveStatChanges(from old: [UUID], adding new: [PlayStatChangeEvent]) throws {
        let handle = try requireHandle()
        let remove = try prepare("DELETE FROM play_stat_changes WHERE track_id = ?;")
        defer { sqlite3_finalize(remove) }
        for id in old {
            sqlite3_reset(remove)
            Self.bindText(remove, 1, id.uuidString)
            guard sqlite3_step(remove) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }
        }
        let insert = try prepare("""
        INSERT INTO play_stat_changes (id, track_id, file_hash, rating, play_count_delta, skip_count_delta, last_played, recorded_at)
        VALUES (?, ?, ?, ?, 0, ?, ?, ?);
        """)
        defer { sqlite3_finalize(insert) }
        for event in new {
            sqlite3_reset(insert)
            sqlite3_clear_bindings(insert)
            Self.bindText(insert, 1, event.id.uuidString)
            Self.bindText(insert, 2, event.trackID.uuidString)
            Self.bindOptionalText(insert, 3, event.fileHash)
            sqlite3_bind_int(insert, 4, Int32(clamping: event.rating))
            sqlite3_bind_int64(insert, 5, Int64(event.skipCountDelta))
            Self.bindOptionalDate(insert, 6, event.lastPlayed)
            sqlite3_bind_double(insert, 7, event.recordedAt.timeIntervalSince1970)
            guard sqlite3_step(insert) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }
        }
    }
}

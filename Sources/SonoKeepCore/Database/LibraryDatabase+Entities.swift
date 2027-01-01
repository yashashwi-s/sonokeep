import Foundation
import SQLite3

extension LibraryDatabase {

    // MARK: - Library Sources & Offline Handling

    public func upsertSource(_ source: LibrarySource) throws {
        let handle = try requireHandle()
        let filterData = try JSONEncoder().encode(source.filter)
        let filterJSON = String(data: filterData, encoding: .utf8) ?? "{}"

        let stmt = try prepare("""
        INSERT INTO sources (
            id, name, root_path, volume_uuid, volume_name, is_external, is_network,
            is_online, management_mode, managed_pattern, filter_json, watch_enabled, is_inbox, last_scan_date, bookmark_data
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            root_path = excluded.root_path,
            volume_uuid = excluded.volume_uuid,
            volume_name = excluded.volume_name,
            is_external = excluded.is_external,
            is_network = excluded.is_network,
            is_online = excluded.is_online,
            management_mode = excluded.management_mode,
            managed_pattern = excluded.managed_pattern,
            filter_json = excluded.filter_json,
            watch_enabled = excluded.watch_enabled,
            is_inbox = excluded.is_inbox,
            last_scan_date = excluded.last_scan_date,
            bookmark_data = excluded.bookmark_data;
        """)
        defer { sqlite3_finalize(stmt) }

        Self.bindText(stmt, 1, source.id.uuidString)
        Self.bindText(stmt, 2, source.name)
        Self.bindText(stmt, 3, source.rootPath)
        Self.bindOptionalText(stmt, 4, source.volumeUUID)
        Self.bindOptionalText(stmt, 5, source.volumeName)
        sqlite3_bind_int(stmt, 6, source.isExternal ? 1 : 0)
        sqlite3_bind_int(stmt, 7, source.isNetwork ? 1 : 0)
        sqlite3_bind_int(stmt, 8, source.isOnline ? 1 : 0)
        Self.bindText(stmt, 9, source.managementMode.rawValue)
        Self.bindText(stmt, 10, source.managedPattern)
        Self.bindText(stmt, 11, filterJSON)
        sqlite3_bind_int(stmt, 12, source.watchEnabled ? 1 : 0)
        sqlite3_bind_int(stmt, 13, source.isInbox ? 1 : 0)
        Self.bindOptionalDate(stmt, 14, source.lastScanDate)
        Self.bindBlob(stmt, 15, source.bookmarkData)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Saves `source` at its new root and moves its tracks' paths along, so a source can never point to one
    /// folder and its tracks to another. Returns the number of updated tracks.
    ///
    /// Fails while another source has the same path. That one may have been renamed as well and be told of next: "Music new"
    /// can be "Music" now because "Music" became "Music old". Only when the user connects the folder is it
    /// `takingOverSameFolder`: it was then added a second time at its new place before.
    @discardableResult
    public func relocateSource(
        _ source: LibrarySource, from oldRootPath: String, takingOverSameFolder: Bool = false
    ) throws -> Int {
        try withTransaction {
            if takingOverSameFolder {
                for other in try fetchSources() where other.id != source.id && other.rootPath == source.rootPath {
                    let move = try prepare("UPDATE tracks SET source_id = ? WHERE source_id = ?;")
                    defer { sqlite3_finalize(move) }
                    Self.bindText(move, 1, source.id.uuidString)
                    Self.bindText(move, 2, other.id.uuidString)
                    guard sqlite3_step(move) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(try requireHandle())) }
                    try deleteSource(id: other.id)
                }
            }
            try upsertSource(source)
            let count = try updateTrackPathsForDirectoryRename(
                sourceID: source.id,
                oldPrefix: oldRootPath,
                newPrefix: source.rootPath
            )
            if takingOverSameFolder, count > 0 {
                try mergeRowsOfSameSongs(in: source.rootPath, sourceID: source.id, keepingOldest: true)
            }
            return count
        }
    }

    public func deleteSource(id: UUID, deleteTracks: Bool = false) throws {
        let handle = try requireHandle()
        try withTransaction {
            if deleteTracks {
                try handOverSongs(of: id)
                // The same way as single songs, so that the phone hears of it.
                let songs = try prepare("SELECT id FROM tracks WHERE source_id = ?;")
                defer { sqlite3_finalize(songs) }
                Self.bindText(songs, 1, id.uuidString)
                var trackIDs: [UUID] = []
                while sqlite3_step(songs) == SQLITE_ROW {
                    if let trackID = UUID(uuidString: Self.columnString(songs, 0)) { trackIDs.append(trackID) }
                }
                let playlists = try prepare("""
                SELECT DISTINCT playlist_id FROM manual_playlist_tracks
                WHERE track_id IN (SELECT id FROM tracks WHERE source_id = ?);
                """)
                defer { sqlite3_finalize(playlists) }
                Self.bindText(playlists, 1, id.uuidString)
                var playlistIDs: [String] = []
                while sqlite3_step(playlists) == SQLITE_ROW { playlistIDs.append(Self.columnString(playlists, 0)) }
                try self.deleteTracks(ids: trackIDs)
                for playlistID in playlistIDs {
                    try Self.insertChangeLogRow(handle: handle, entityType: .manualPlaylist, entityID: playlistID, op: .upsert)
                }
            }
            let stmt = try prepare("DELETE FROM sources WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
        }
    }

    /// Songs in a folder that lies in another folder of the library, or around one, are still found there. They go over to it
    /// with everything the user gave them instead of being deleted and scanned in as new songs.
    private func handOverSongs(of sourceID: UUID) throws {
        func key(_ path: String) -> String {
            let key = CanonicalPath.key(path)
            return key.hasSuffix("/") ? key : key + "/"
        }
        let all = try fetchSources()
        guard let own = all.first(where: { $0.id == sourceID }).map({ key($0.rootPath) }) else { return }
        // The innermost folder first.
        let others = all.filter { $0.id != sourceID }.map { (source: $0, key: key($0.rootPath)) }
            .filter { $0.key.hasPrefix(own) || own.hasPrefix($0.key) }
            .sorted { $0.key.utf8.count > $1.key.utf8.count }
        guard !others.isEmpty else { return }

        let songs = try prepare("SELECT id, file_path FROM tracks WHERE source_id = ?;")
        defer { sqlite3_finalize(songs) }
        Self.bindText(songs, 1, sourceID.uuidString)
        var owners: [(track: String, source: UUID)] = []
        while sqlite3_step(songs) == SQLITE_ROW {
            let path = Self.columnString(songs, 1), pathKey = CanonicalPath.key(path)
            if let other = others.first(where: { pathKey.hasPrefix($0.key) && $0.source.filter.matchesPath(path) }) {
                owners.append((Self.columnString(songs, 0), other.source.id))
            }
        }
        let update = try prepare("UPDATE tracks SET source_id = ? WHERE id = ?;")
        defer { sqlite3_finalize(update) }
        for owner in owners {
            sqlite3_reset(update)
            Self.bindText(update, 1, owner.source.uuidString)
            Self.bindText(update, 2, owner.track)
            guard sqlite3_step(update) == SQLITE_DONE else { throw SonoKeepError.databaseError(Self.errorMessage(try requireHandle())) }
        }
    }

    public func fetchSources() throws -> [LibrarySource] {
        let stmt = try prepare("""
        SELECT id, name, root_path, volume_uuid, volume_name, is_external, is_network,
               is_online, management_mode, managed_pattern, filter_json, watch_enabled, is_inbox, last_scan_date, bookmark_data
        FROM sources
        ORDER BY name COLLATE MAC_LOCALIZED ASC;
        """)
        defer { sqlite3_finalize(stmt) }

        var results: [LibrarySource] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(Self.readSource(from: stmt))
        }
        return results
    }

    public func fetchSource(id: UUID) throws -> LibrarySource? {
        let stmt = try prepare("""
        SELECT id, name, root_path, volume_uuid, volume_name, is_external, is_network,
               is_online, management_mode, managed_pattern, filter_json, watch_enabled, is_inbox, last_scan_date, bookmark_data
        FROM sources WHERE id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readSource(from: stmt)
    }

    /// Marks an external/network source and all its tracks as offline (or back online) without deleting any tracks or metadata.
    public func markSourceOffline(sourceID: UUID, isOffline: Bool) throws {
        let handle = try requireHandle()
        try withTransaction {
            let srcStmt = try prepare("UPDATE sources SET is_online = ? WHERE id = ?;")
            defer { sqlite3_finalize(srcStmt) }
            sqlite3_bind_int(srcStmt, 1, isOffline ? 0 : 1)
            Self.bindText(srcStmt, 2, sourceID.uuidString)
            guard sqlite3_step(srcStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            let countStmt = try prepare("SELECT COUNT(*) FROM tracks WHERE source_id = ? AND is_offline = ?;")
            defer { sqlite3_finalize(countStmt) }
            Self.bindText(countStmt, 1, sourceID.uuidString)
            sqlite3_bind_int(countStmt, 2, isOffline ? 0 : 1)
            let changingCount = (sqlite3_step(countStmt) == SQLITE_ROW) ? Self.columnInt(countStmt, 0) : 0

            if !isOffline, changingCount > 0 {
                // Songs that are away are left out of a sync, so the phone has to hear that they are back. An older entry
                // of the same song says no more than the new one; without it the log does not grow with every visit of a drive.
                let back = "SELECT id FROM tracks WHERE source_id = ? AND is_offline = 1"
                for sql in [
                    "DELETE FROM change_log WHERE entity_type = 'track' AND op = 'upsert' AND entity_id IN (\(back));",
                    """
                    INSERT INTO change_log (entity_type, entity_id, op, payload_json, origin_device_id, updated_at)
                    SELECT 'track', id, 'upsert', '{}', 'local', \(Date().timeIntervalSince1970) FROM tracks WHERE id IN (\(back));
                    """,
                ] {
                    let log = try prepare(sql)
                    defer { sqlite3_finalize(log) }
                    Self.bindText(log, 1, sourceID.uuidString)
                    guard sqlite3_step(log) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }

            let trkStmt = try prepare("UPDATE tracks SET is_offline = ?1 WHERE source_id = ?2 AND is_offline != ?1;")
            defer { sqlite3_finalize(trkStmt) }
            sqlite3_bind_int(trkStmt, 1, isOffline ? 1 : 0)
            Self.bindText(trkStmt, 2, sourceID.uuidString)
            guard sqlite3_step(trkStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            if changingCount > 0 {
                var statsDelta = LibraryStatsDelta()
                statsDelta.offline = isOffline ? changingCount : -changingCount
                try Self.applyLibraryStatsDelta(statsDelta, handle: handle)
            }
        }
    }

    /// Merge only fields edited in Settings. A delayed text-field save must never
    /// restore a removed source or overwrite a new bookmark, mount or scan date.
    @discardableResult
    public func saveSourceSettings(_ draft: LibrarySource) throws -> LibrarySource? {
        guard var source = try fetchSource(id: draft.id) else { return nil }
        source.filter = draft.filter
        source.managementMode = draft.managementMode
        source.managedPattern = draft.managedPattern
        source.watchEnabled = draft.watchEnabled
        source.isInbox = draft.isInbox
        try upsertSource(source)
        return source
    }

    /// Includes offline tracks. Group in SQLite so Sources never has to materialize a large library.
    public func fetchTrackCountsBySource() throws -> [UUID: Int] {
        let handle = try requireHandle()
        let statement = try prepare("SELECT source_id, COUNT(*) FROM tracks WHERE source_id IS NOT NULL GROUP BY source_id;")
        defer { sqlite3_finalize(statement) }
        var counts: [UUID: Int] = [:]
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                if let id = UUID(uuidString: Self.columnString(statement, 0)) {
                    counts[id] = Self.columnInt(statement, 1)
                }
            case SQLITE_DONE: return counts
            default: throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
        }
    }

    internal func fetchSourceNameMap() throws -> [UUID: String] {
        let stmt = try prepare("SELECT id, name FROM sources;")
        defer { sqlite3_finalize(stmt) }
        var map: [UUID: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let uuid = UUID(uuidString: Self.columnString(stmt, 0)) {
                map[uuid] = Self.columnString(stmt, 1)
            }
        }
        return map
    }

    private static func readSource(from stmt: OpaquePointer) -> LibrarySource {
        let id = UUID(uuidString: columnString(stmt, 0)) ?? UUID()
        let mode = SourceManagementMode(rawValue: columnString(stmt, 8)) ?? .nonDestructive
        let filterJSON = columnString(stmt, 10)
        let filter: SourceFilter
        if let data = filterJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decodeStored(SourceFilter.self, from: data) {
            filter = decoded
        } else {
            filter = SourceFilter()
        }
        return LibrarySource(
            id: id,
            name: columnString(stmt, 1),
            rootPath: columnString(stmt, 2),
            volumeUUID: columnOptionalString(stmt, 3),
            volumeName: columnOptionalString(stmt, 4),
            isExternal: columnBool(stmt, 5),
            isNetwork: columnBool(stmt, 6),
            isOnline: columnBool(stmt, 7),
            managementMode: mode,
            managedPattern: columnString(stmt, 9),
            filter: filter,
            watchEnabled: columnBool(stmt, 11),
            isInbox: columnBool(stmt, 12),
            lastScanDate: columnOptionalDate(stmt, 13),
            bookmarkData: columnData(stmt, 14)
        )
    }

    // MARK: - Playlist Folders

    public func upsertPlaylistFolder(_ folder: PlaylistFolder) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO playlist_folders (id, name, parent_folder_id, sort_order)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            parent_folder_id = excluded.parent_folder_id,
            sort_order = excluded.sort_order;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, folder.id.uuidString)
        Self.bindText(stmt, 2, folder.name)
        Self.bindOptionalText(stmt, 3, folder.parentFolderID?.uuidString)
        sqlite3_bind_int(stmt, 4, Int32(clamping: folder.sortOrder))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func deletePlaylistFolder(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM playlist_folders WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchPlaylistFolders() throws -> [PlaylistFolder] {
        let stmt = try prepare("""
        SELECT id, name, parent_folder_id, sort_order
        FROM playlist_folders
        ORDER BY sort_order ASC, name COLLATE MAC_LOCALIZED ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        var folders: [PlaylistFolder] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            folders.append(PlaylistFolder(
                id: UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID(),
                name: Self.columnString(stmt, 1),
                parentFolderID: Self.columnOptionalString(stmt, 2).flatMap(UUID.init(uuidString:)),
                sortOrder: Self.columnInt(stmt, 3)
            ))
        }
        return folders
    }

    // MARK: - Manual Playlists

    public func upsertManualPlaylist(_ playlist: ManualPlaylist, originDeviceID: String = "local") throws {
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("""
            INSERT INTO manual_playlists (id, name, folder_id, date_created, date_modified, description)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                folder_id = excluded.folder_id,
                date_created = excluded.date_created,
                date_modified = excluded.date_modified,
                description = excluded.description;
            """)
            defer { sqlite3_finalize(stmt) }
            let idStr = playlist.id.uuidString
            Self.bindText(stmt, 1, idStr)
            Self.bindText(stmt, 2, playlist.name)
            Self.bindOptionalText(stmt, 3, playlist.folderID?.uuidString)
            sqlite3_bind_double(stmt, 4, playlist.dateCreated.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, playlist.dateModified.timeIntervalSince1970)
            Self.bindText(stmt, 6, playlist.description)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            let delStmt = try prepare("DELETE FROM manual_playlist_tracks WHERE playlist_id = ?;")
            defer { sqlite3_finalize(delStmt) }
            Self.bindText(delStmt, 1, idStr)
            guard sqlite3_step(delStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            if !playlist.trackIDs.isEmpty {
                let insStmt = try prepare("INSERT INTO manual_playlist_tracks (playlist_id, position, track_id) VALUES (?, ?, ?);")
                defer { sqlite3_finalize(insStmt) }
                for (pos, trackID) in playlist.trackIDs.enumerated() {
                    sqlite3_reset(insStmt)
                    sqlite3_clear_bindings(insStmt)
                    Self.bindText(insStmt, 1, idStr)
                    sqlite3_bind_int(insStmt, 2, Int32(clamping: pos))
                    Self.bindText(insStmt, 3, trackID.uuidString)
                    guard sqlite3_step(insStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }

            try Self.insertChangeLogRow(
                handle: handle,
                entityType: .manualPlaylist,
                entityID: idStr,
                op: .playlistMutation,
                payloadJSON: "{\"trackCount\":\(playlist.trackIDs.count)}",
                originDeviceID: originDeviceID,
                updatedAt: playlist.dateModified
            )
        }
    }

    public func deleteManualPlaylist(id: UUID, originDeviceID: String = "local") throws {
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("DELETE FROM manual_playlists WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
            try Self.insertChangeLogRow(
                handle: handle,
                entityType: .manualPlaylist,
                entityID: id.uuidString,
                op: .delete,
                payloadJSON: "{}",
                originDeviceID: originDeviceID,
                updatedAt: Date()
            )
        }
    }

    public func fetchManualPlaylists() throws -> [ManualPlaylist] {
        let stmt = try prepare("""
        SELECT id, name, folder_id, date_created, date_modified, description
        FROM manual_playlists
        ORDER BY name COLLATE MAC_LOCALIZED ASC;
        """)
        defer { sqlite3_finalize(stmt) }

        var playlists: [ManualPlaylist] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID()
            playlists.append(ManualPlaylist(
                id: id,
                name: Self.columnString(stmt, 1),
                folderID: Self.columnOptionalString(stmt, 2).flatMap(UUID.init(uuidString:)),
                trackIDs: [],
                dateCreated: Self.columnDate(stmt, 3),
                dateModified: Self.columnDate(stmt, 4),
                description: Self.columnString(stmt, 5)
            ))
        }

        let trackStmt = try prepare("""
        SELECT playlist_id, track_id
        FROM manual_playlist_tracks
        ORDER BY playlist_id, position ASC;
        """)
        defer { sqlite3_finalize(trackStmt) }

        var tracksByPlaylist: [UUID: [UUID]] = [:]
        while sqlite3_step(trackStmt) == SQLITE_ROW {
            if let pid = UUID(uuidString: Self.columnString(trackStmt, 0)),
               let tid = UUID(uuidString: Self.columnString(trackStmt, 1)) {
                tracksByPlaylist[pid, default: []].append(tid)
            }
        }

        for i in 0..<playlists.count {
            playlists[i].trackIDs = tracksByPlaylist[playlists[i].id] ?? []
        }
        return playlists
    }

    public func fetchManualPlaylist(id: UUID) throws -> ManualPlaylist? {
        let stmt = try prepare("""
        SELECT id, name, folder_id, date_created, date_modified, description
        FROM manual_playlists WHERE id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        let trackStmt = try prepare("SELECT track_id FROM manual_playlist_tracks WHERE playlist_id = ? ORDER BY position ASC;")
        defer { sqlite3_finalize(trackStmt) }
        Self.bindText(trackStmt, 1, id.uuidString)
        var trackIDs: [UUID] = []
        while sqlite3_step(trackStmt) == SQLITE_ROW {
            if let tid = UUID(uuidString: Self.columnString(trackStmt, 0)) {
                trackIDs.append(tid)
            }
        }

        return ManualPlaylist(
            id: id,
            name: Self.columnString(stmt, 1),
            folderID: Self.columnOptionalString(stmt, 2).flatMap(UUID.init(uuidString:)),
            trackIDs: trackIDs,
            dateCreated: Self.columnDate(stmt, 3),
            dateModified: Self.columnDate(stmt, 4),
            description: Self.columnString(stmt, 5)
        )
    }

    // MARK: - Smart Playlists

    public func upsertSmartPlaylist(_ playlist: SmartPlaylist, originDeviceID: String = "local") throws {
        let handle = try requireHandle()
        var playlist = playlist
        // An edit to a playlist from a device whose clock runs ahead still has to count as the later one.
        let stored = try fetchSmartPlaylist(id: playlist.id)
        if let stored, playlist.dateModified < stored.dateModified {
            playlist.dateModified = SyncMergeEngine.nextMonotonicTimestamp(
                after: stored.dateModified, now: playlist.dateModified
            )
        }
        // A folder of another library, or one that was deleted meanwhile. The table refuses the whole playlist with it.
        // One that is here already stays where it is.
        if let folderID = playlist.folderID, try !playlistFolderExists(folderID) { playlist.folderID = stored?.folderID }
        let jsonData = try JSONEncoder().encode(playlist)
        let json = String(data: jsonData, encoding: .utf8) ?? "{}"

        // With its entry for the sync, or not at all: a list that is saved is not called failed, and the phone hears of it.
        try withTransaction {
            let stmt = try prepare("""
            INSERT INTO smart_playlists (id, name, folder_id, definition_json, date_created, date_modified)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                folder_id = excluded.folder_id,
                definition_json = excluded.definition_json,
                date_created = excluded.date_created,
                date_modified = excluded.date_modified;
            """)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, playlist.id.uuidString)
            Self.bindText(stmt, 2, playlist.name)
            Self.bindOptionalText(stmt, 3, playlist.folderID?.uuidString)
            Self.bindText(stmt, 4, json)
            sqlite3_bind_double(stmt, 5, playlist.dateCreated.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 6, playlist.dateModified.timeIntervalSince1970)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
            try Self.insertChangeLogRow(
                handle: handle,
                entityType: .smartPlaylist,
                entityID: playlist.id.uuidString,
                op: .playlistMutation,
                payloadJSON: "{}",
                originDeviceID: originDeviceID,
                updatedAt: playlist.dateModified
            )
        }
    }

    private func playlistFolderExists(_ id: UUID) throws -> Bool {
        let stmt = try prepare("SELECT 1 FROM playlist_folders WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    public func deleteSmartPlaylist(id: UUID, originDeviceID: String = "local") throws {
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("DELETE FROM smart_playlists WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
            try Self.insertChangeLogRow(
                handle: handle,
                entityType: .smartPlaylist,
                entityID: id.uuidString,
                op: .delete,
                payloadJSON: "{}",
                originDeviceID: originDeviceID,
                updatedAt: Date()
            )
        }
    }

    public func fetchSmartPlaylists() throws -> [SmartPlaylist] {
        let stmt = try prepare("SELECT definition_json, folder_id FROM smart_playlists ORDER BY name COLLATE MAC_LOCALIZED ASC;")
        defer { sqlite3_finalize(stmt) }
        let decoder = JSONDecoder()
        var results: [SmartPlaylist] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let data = Self.columnString(stmt, 0).data(using: .utf8),
               var decoded = try? decoder.decodeStored(SmartPlaylist.self, from: data) {
                // The definition still names a folder after it was deleted.
                decoded.folderID = Self.columnOptionalString(stmt, 1).flatMap(UUID.init(uuidString:))
                results.append(decoded)
            }
        }
        return results
    }

    public func fetchSmartPlaylist(id: UUID) throws -> SmartPlaylist? {
        let stmt = try prepare("SELECT definition_json, folder_id FROM smart_playlists WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let data = Self.columnString(stmt, 0).data(using: .utf8) else { return nil }
        var playlist = try JSONDecoder().decodeStored(SmartPlaylist.self, from: data)
        playlist.folderID = Self.columnOptionalString(stmt, 1).flatMap(UUID.init(uuidString:))
        return playlist
    }

    // MARK: - Virtual Tags

    public func upsertVirtualTag(_ tag: VirtualTagDefinition) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT OR REPLACE INTO virtual_tags (id, key, display_name, expression, is_built_in, description)
        VALUES (?, ?, ?, ?, ?, ?);
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, tag.id.uuidString)
        Self.bindText(stmt, 2, tag.key)
        Self.bindText(stmt, 3, tag.displayName)
        Self.bindText(stmt, 4, tag.expression)
        sqlite3_bind_int(stmt, 5, tag.isBuiltIn ? 1 : 0)
        Self.bindText(stmt, 6, tag.description)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func deleteVirtualTag(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM virtual_tags WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchVirtualTags() throws -> [VirtualTagDefinition] {
        let stmt = try prepare("""
        SELECT id, key, display_name, expression, is_built_in, description
        FROM virtual_tags
        ORDER BY is_built_in DESC, display_name COLLATE MAC_LOCALIZED ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        var tags: [VirtualTagDefinition] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            tags.append(VirtualTagDefinition(
                id: UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID(),
                key: Self.columnString(stmt, 1),
                displayName: Self.columnString(stmt, 2),
                expression: Self.columnString(stmt, 3),
                isBuiltIn: Self.columnBool(stmt, 4),
                description: Self.columnString(stmt, 5)
            ))
        }
        return tags
    }

    // MARK: - Tag Edit Transactions & Snapshots

    public func saveTagTransaction(
        _ transaction: TagEditTransaction,
        updatedTracksByID: [UUID: Track] = [:]
    ) throws {
        let handle = try requireHandle()
        let encoder = JSONEncoder()
        let movesJSON = String(data: try encoder.encode(transaction.fileMoves), encoding: .utf8) ?? "[]"

        try withTransaction {
            let txStmt = try prepare("""
            INSERT INTO tag_transactions (
                id, operation_name, created_at, file_moves_json, is_restored,
                write_policy_at_commit, modified_files_on_disk
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                operation_name = excluded.operation_name,
                created_at = excluded.created_at,
                file_moves_json = excluded.file_moves_json,
                is_restored = excluded.is_restored,
                write_policy_at_commit = excluded.write_policy_at_commit,
                modified_files_on_disk = excluded.modified_files_on_disk;
            """)
            defer { sqlite3_finalize(txStmt) }
            Self.bindText(txStmt, 1, transaction.id.uuidString)
            Self.bindText(txStmt, 2, transaction.operationName)
            sqlite3_bind_double(txStmt, 3, transaction.createdAt.timeIntervalSince1970)
            Self.bindText(txStmt, 4, movesJSON)
            sqlite3_bind_int(txStmt, 5, transaction.isRestored ? 1 : 0)
            Self.bindText(txStmt, 6, transaction.writePolicyAtCommit.rawValue)
            sqlite3_bind_int(txStmt, 7, transaction.modifiedFilesOnDisk ? 1 : 0)
            guard sqlite3_step(txStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            let delSnap = try prepare("DELETE FROM tag_snapshots WHERE transaction_id = ?;")
            defer { sqlite3_finalize(delSnap) }
            Self.bindText(delSnap, 1, transaction.id.uuidString)
            guard sqlite3_step(delSnap) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }

            if !transaction.snapshots.isEmpty {
                let snapStmt = try prepare("""
                INSERT INTO tag_snapshots (
                    id, transaction_id, track_id, file_path, created_at,
                    operation_name, previous_track_json, raw_tag_backup_path, updated_track_json
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """)
                defer { sqlite3_finalize(snapStmt) }
                for snap in transaction.snapshots {
                    let prevJSON = String(data: try encoder.encode(snap.previousTrack), encoding: .utf8) ?? "{}"
                    let updatedJSON: String?
                    if let updated = updatedTracksByID[snap.trackID] {
                        updatedJSON = String(data: try encoder.encode(updated), encoding: .utf8)
                    } else {
                        updatedJSON = nil
                    }
                    sqlite3_reset(snapStmt)
                    sqlite3_clear_bindings(snapStmt)
                    Self.bindText(snapStmt, 1, snap.id.uuidString)
                    Self.bindText(snapStmt, 2, transaction.id.uuidString)
                    Self.bindText(snapStmt, 3, snap.trackID.uuidString)
                    Self.bindText(snapStmt, 4, snap.filePath)
                    sqlite3_bind_double(snapStmt, 5, snap.createdAt.timeIntervalSince1970)
                    Self.bindText(snapStmt, 6, snap.operationName)
                    Self.bindText(snapStmt, 7, prevJSON)
                    Self.bindOptionalText(snapStmt, 8, snap.rawTagBackupPath)
                    Self.bindOptionalText(snapStmt, 9, updatedJSON)
                    guard sqlite3_step(snapStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }
        }
    }

    /// Fetches lightweight tag transaction headers (without decoding snapshot blobs).
    /// Use `fetchTagTransaction(id:)` to load full snapshots for a specific transaction.
    public func fetchTagTransactionSummaries(limit: Int = 50) throws -> [TagEditTransaction] {
        let stmt = try prepare("""
        SELECT id, operation_name, created_at, file_moves_json, is_restored,
               write_policy_at_commit, modified_files_on_disk
        FROM tag_transactions
        ORDER BY created_at DESC
        LIMIT ?;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(clamping: max(1, limit)))

        let decoder = JSONDecoder()
        var transactions: [TagEditTransaction] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID()
            let movesJSON = Self.columnString(stmt, 3)
            let moves = (movesJSON.data(using: .utf8).flatMap { try? decoder.decodeStored([FileMoveRecord].self, from: $0) }) ?? []
            let policy = TagWritePolicy(rawValue: Self.columnString(stmt, 5)) ?? .canWriteTags
            let modifiedFiles = Self.columnBool(stmt, 6)
            transactions.append(TagEditTransaction(
                id: id,
                operationName: Self.columnString(stmt, 1),
                createdAt: Self.columnDate(stmt, 2),
                snapshots: [],
                fileMoves: moves,
                isRestored: Self.columnBool(stmt, 4),
                writePolicyAtCommit: policy,
                modifiedFilesOnDisk: modifiedFiles
            ))
        }
        return transactions
    }

    public func fetchTagTransactions(limit: Int = 50) throws -> [TagEditTransaction] {
        var transactions = try fetchTagTransactionSummaries(limit: limit)
        for i in 0..<transactions.count {
            transactions[i].snapshots = try fetchSnapshots(forTransactionID: transactions[i].id)
        }
        return transactions
    }

    public func fetchTagTransaction(id: UUID) throws -> TagEditTransaction? {
        let stmt = try prepare("""
        SELECT id, operation_name, created_at, file_moves_json, is_restored,
               write_policy_at_commit, modified_files_on_disk
        FROM tag_transactions WHERE id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let decoder = JSONDecoder()
        let movesJSON = Self.columnString(stmt, 3)
        let moves = (movesJSON.data(using: .utf8).flatMap { try? decoder.decodeStored([FileMoveRecord].self, from: $0) }) ?? []
        let snapshots = try fetchSnapshots(forTransactionID: id)
        let policy = TagWritePolicy(rawValue: Self.columnString(stmt, 5)) ?? .canWriteTags
        let modifiedFiles = Self.columnBool(stmt, 6)
        return TagEditTransaction(
            id: id,
            operationName: Self.columnString(stmt, 1),
            createdAt: Self.columnDate(stmt, 2),
            snapshots: snapshots,
            fileMoves: moves,
            isRestored: Self.columnBool(stmt, 4),
            writePolicyAtCommit: policy,
            modifiedFilesOnDisk: modifiedFiles
        )
    }

    public func markTagTransactionRestored(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("UPDATE tag_transactions SET is_restored = 1 WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Returns any stored post-edit `updated_track_json` rows for `transactionID` so undo can compute
    /// exact reverted fields without clobbering earlier edits on the same track (M3).
    public func fetchSnapshotUpdatedTracks(transactionID: UUID) throws -> [UUID: Track] {
        let stmt = try prepare("""
        SELECT track_id, updated_track_json
        FROM tag_snapshots
        WHERE transaction_id = ? AND updated_track_json IS NOT NULL AND updated_track_json != '';
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, transactionID.uuidString)

        let decoder = JSONDecoder()
        var out: [UUID: Track] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let trackID = UUID(uuidString: Self.columnString(stmt, 0)),
                  let json = Self.columnOptionalString(stmt, 1),
                  let data = json.data(using: .utf8),
                  let decoded = try? decoder.decodeStored(Track.self, from: data) else {
                continue
            }
            out[trackID] = decoded
        }
        return out
    }

    /// When each field of a song was last changed by a tag edit that still stands, from the stored edits.
    public func fetchTagEditTimes(trackID: UUID) throws -> [String: Date] {
        let stmt = try prepare("""
        SELECT s.created_at, s.previous_track_json, s.updated_track_json
        FROM tag_snapshots s JOIN tag_transactions t ON t.id = s.transaction_id
        WHERE s.track_id = ? AND t.is_restored = 0 AND s.updated_track_json IS NOT NULL AND s.updated_track_json != '';
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)

        let decoder = JSONDecoder()
        let notes = try fieldDateNotes(trackID: trackID)
        var lastSaved: Date?
        var times: [String: Date] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let previous = try? decoder.decodeStored(Track.self, from: Data(Self.columnString(stmt, 1).utf8)),
                  let updated = try? decoder.decodeStored(Track.self, from: Data(Self.columnString(stmt, 2).utf8)) else { continue }
            var changed = Track.diffEditableFields(from: previous, to: updated)
            // Rows in memory only say that there are lyrics. That is no change of them.
            if updated.hasLyricsFlag == true, updated.lyricsPlain == nil, updated.lyricsSyncedLRC == nil {
                changed.remove(TrackMetadataField.lyrics.rawValue)
            }
            let date = updated.tagsUpdatedAt ?? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            for field in changed {
                let note = notes.first { abs($0.savedAt.timeIntervalSince(date)) < 0.001 && $0.fields.contains(field) }
                if note != nil { lastSaved = max(date, lastSaved ?? date) }
                let edited = note?.editedAt ?? date
                times[field] = max(edited, times[field] ?? edited)
            }
        }
        // No field, but the date of the last edit: by it `mergeTagEdit` sees that no edit of this song is missing here.
        if let lastSaved { times[""] = lastSaved }
        return times
    }

    private struct FieldDateNote: Codable {
        let userEditedFields: Set<String>
        /// The date of the stored tag edit these fields are a part of, in seconds since 1970.
        let savedAt: Double
    }

    private func fieldDateNotes(trackID: UUID) throws -> [(fields: Set<String>, savedAt: Date, editedAt: Date)] {
        let stmt = try prepare("""
        SELECT payload_json, updated_at FROM change_log
        WHERE entity_type = 'track' AND entity_id = ? AND op = 'tagEdit';
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        var notes: [(fields: Set<String>, savedAt: Date, editedAt: Date)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let payload = Data(Self.columnString(stmt, 0).utf8)
            guard let note = try? JSONDecoder().decode(FieldDateNote.self, from: payload) else { continue }
            let savedAt = Date(timeIntervalSince1970: note.savedAt)
            notes.append((fields: note.userEditedFields, savedAt: savedAt, editedAt: Self.columnDate(stmt, 1)))
        }
        return notes
    }

    /// A stored tag edit has one date. When a phone sends a title of 10:00 with words of 12:00, the title would count as typed at
    /// 12:00, and the title typed on another phone at 11:00 would be refused. So the fields that are older than the edit
    /// just saved get a note with their own date. `merged` is the song as it was to be saved.
    public func noteFieldDates(of edit: SyncTrackTagEdit, fields: Set<String>, merged: Track, peerID: String) throws {
        try withTransaction {
            let stmt = try prepare("""
            SELECT created_at, updated_track_json FROM tag_snapshots
            WHERE track_id = ? AND updated_track_json IS NOT NULL AND updated_track_json != ''
            ORDER BY rowid DESC LIMIT 1;
            """)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, merged.id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_ROW,
                  let saved = try? JSONDecoder().decodeStored(Track.self, from: Data(Self.columnString(stmt, 1).utf8)) else { return }
            let savedAt = saved.tagsUpdatedAt ?? Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
            // Another edit of the same field on this Mac can be the last one by now. It keeps its date.
            let others = Track.diffEditableFields(from: merged, to: saved)
            var fieldsByDate: [Date: Set<String>] = [:]
            for field in fields.subtracting(others) {
                let editedAt = edit.earlierFieldDates?[field] ?? edit.updatedAt
                if editedAt.addingTimeInterval(0.001) < savedAt { fieldsByDate[editedAt, default: []].insert(field) }
            }
            for (date, names) in fieldsByDate {
                let note = FieldDateNote(userEditedFields: names, savedAt: savedAt.timeIntervalSince1970)
                try appendChangeLog(
                    entityType: .track, entityID: merged.id.uuidString, op: .tagEdit,
                    payloadJSON: String(decoding: try JSONEncoder().encode(note), as: UTF8.self),
                    originDeviceID: peerID, updatedAt: date
                )
            }
        }
    }

    private func fetchSnapshots(forTransactionID txID: UUID) throws -> [TagSnapshot] {
        let stmt = try prepare("""
        SELECT id, transaction_id, track_id, file_path, created_at,
               operation_name, previous_track_json, raw_tag_backup_path
        FROM tag_snapshots
        WHERE transaction_id = ?
        ORDER BY created_at ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, txID.uuidString)

        let decoder = JSONDecoder()
        var snapshots: [TagSnapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let prevData = Self.columnString(stmt, 6).data(using: .utf8),
                  let prevTrack = try? decoder.decodeStored(Track.self, from: prevData) else {
                continue
            }
            snapshots.append(TagSnapshot(
                id: UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID(),
                transactionID: UUID(uuidString: Self.columnString(stmt, 1)) ?? txID,
                trackID: UUID(uuidString: Self.columnString(stmt, 2)) ?? prevTrack.id,
                filePath: Self.columnString(stmt, 3),
                createdAt: Self.columnDate(stmt, 4),
                operationName: Self.columnString(stmt, 5),
                previousTrack: prevTrack,
                rawTagBackupPath: Self.columnOptionalString(stmt, 7)
            ))
        }
        return snapshots
    }

    // MARK: - Scrobble Queue

    public func enqueueScrobble(_ item: ScrobbleQueueItem) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO scrobble_queue (
            id, service, track_id, artist, title, album, album_artist,
            duration_seconds, played_at, musicbrainz_recording_id, retry_count, last_error
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            retry_count = excluded.retry_count,
            last_error = excluded.last_error;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, item.id.uuidString)
        Self.bindText(stmt, 2, item.service.rawValue)
        Self.bindOptionalText(stmt, 3, item.trackID?.uuidString)
        Self.bindText(stmt, 4, item.artist)
        Self.bindText(stmt, 5, item.title)
        Self.bindOptionalText(stmt, 6, item.album)
        Self.bindOptionalText(stmt, 7, item.albumArtist)
        sqlite3_bind_double(stmt, 8, item.durationSeconds)
        sqlite3_bind_double(stmt, 9, item.playedAt.timeIntervalSince1970)
        Self.bindOptionalText(stmt, 10, item.musicBrainzRecordingID)
        sqlite3_bind_int(stmt, 11, Int32(clamping: item.retryCount))
        Self.bindOptionalText(stmt, 12, item.lastError)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchScrobbleQueue(service: ScrobbleServiceKind? = nil) throws -> [ScrobbleQueueItem] {
        let sql: String
        if service != nil {
            sql = """
            SELECT id, service, track_id, artist, title, album, album_artist,
                   duration_seconds, played_at, musicbrainz_recording_id, retry_count, last_error
            FROM scrobble_queue WHERE service = ? ORDER BY played_at ASC;
            """
        } else {
            sql = """
            SELECT id, service, track_id, artist, title, album, album_artist,
                   duration_seconds, played_at, musicbrainz_recording_id, retry_count, last_error
            FROM scrobble_queue ORDER BY played_at ASC;
            """
        }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        if let service {
            Self.bindText(stmt, 1, service.rawValue)
        }

        var items: [ScrobbleQueueItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let svc = ScrobbleServiceKind(rawValue: Self.columnString(stmt, 1)) ?? .lastFM
            items.append(ScrobbleQueueItem(
                id: UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID(),
                service: svc,
                trackID: Self.columnOptionalString(stmt, 2).flatMap(UUID.init(uuidString:)),
                artist: Self.columnString(stmt, 3),
                title: Self.columnString(stmt, 4),
                album: Self.columnOptionalString(stmt, 5),
                albumArtist: Self.columnOptionalString(stmt, 6),
                durationSeconds: Self.columnDouble(stmt, 7),
                playedAt: Self.columnDate(stmt, 8),
                musicBrainzRecordingID: Self.columnOptionalString(stmt, 9),
                retryCount: Self.columnInt(stmt, 10),
                lastError: Self.columnOptionalString(stmt, 11)
            ))
        }
        return items
    }

    public func updateScrobbleItem(_ item: ScrobbleQueueItem) throws {
        try enqueueScrobble(item)
    }

    public func deleteScrobbleItem(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM scrobble_queue WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    // MARK: - Play History & Play Stat Changes (Device Sync Hook)

    public func fetchPlayHistory(limit: Int = 100) throws -> [PlayHistoryEntry] {
        let stmt = try prepare("""
        SELECT id, track_id, track_title, artist_display, album, played_at, duration_played_seconds, completed
        FROM play_history
        ORDER BY played_at DESC
        LIMIT ?;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(clamping: max(1, limit)))

        var entries: [PlayHistoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            entries.append(PlayHistoryEntry(
                id: UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID(),
                trackID: UUID(uuidString: Self.columnString(stmt, 1)) ?? UUID(),
                trackTitle: Self.columnString(stmt, 2),
                artistDisplay: Self.columnString(stmt, 3),
                album: Self.columnString(stmt, 4),
                playedAt: Self.columnDate(stmt, 5),
                durationPlayedSeconds: Self.columnDouble(stmt, 6),
                completed: Self.columnBool(stmt, 7)
            ))
        }
        return entries
    }

    /// Fetches the complete play history ordered newest first without an artificial row cap.
    public func fetchAllPlayHistory() throws -> [PlayHistoryEntry] {
        let stmt = try prepare("""
        SELECT id, track_id, track_title, artist_display, album, played_at, duration_played_seconds, completed
        FROM play_history
        ORDER BY played_at DESC;
        """)
        defer { sqlite3_finalize(stmt) }

        var entries: [PlayHistoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            entries.append(PlayHistoryEntry(
                id: UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID(),
                trackID: UUID(uuidString: Self.columnString(stmt, 1)) ?? UUID(),
                trackTitle: Self.columnString(stmt, 2),
                artistDisplay: Self.columnString(stmt, 3),
                album: Self.columnString(stmt, 4),
                playedAt: Self.columnDate(stmt, 5),
                durationPlayedSeconds: Self.columnDouble(stmt, 6),
                completed: Self.columnBool(stmt, 7)
            ))
        }
        return entries
    }

    public func clearPlayHistory() throws {
        try execute("DELETE FROM play_history;")
    }

    /// Forgets that these songs were ever played. The songs themselves may be gone already.
    public func deleteListening(ofTracks ids: [UUID]) throws {
        let handle = try requireHandle()
        try withTransaction {
            for table in ["play_history", "play_events", "play_stat_changes"] {
                let stmt = try prepare("DELETE FROM \(table) WHERE track_id = ?;")
                defer { sqlite3_finalize(stmt) }
                for id in ids {
                    sqlite3_reset(stmt)
                    Self.bindText(stmt, 1, id.uuidString)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                }
            }
        }
    }

    public func fetchPlayStatChanges(since: Date? = nil) throws -> [PlayStatChangeEvent] {
        let sql: String
        if since != nil {
            sql = """
            SELECT id, track_id, file_hash, rating, play_count_delta, skip_count_delta, last_played, recorded_at
            FROM play_stat_changes WHERE recorded_at >= ? ORDER BY recorded_at ASC;
            """
        } else {
            sql = """
            SELECT id, track_id, file_hash, rating, play_count_delta, skip_count_delta, last_played, recorded_at
            FROM play_stat_changes ORDER BY recorded_at ASC;
            """
        }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        if let since {
            sqlite3_bind_double(stmt, 1, since.timeIntervalSince1970)
        }

        var events: [PlayStatChangeEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            events.append(PlayStatChangeEvent(
                id: UUID(uuidString: Self.columnString(stmt, 0)) ?? UUID(),
                trackID: UUID(uuidString: Self.columnString(stmt, 1)) ?? UUID(),
                fileHash: Self.columnOptionalString(stmt, 2),
                rating: Self.columnInt(stmt, 3),
                playCountDelta: Self.columnInt(stmt, 4),
                skipCountDelta: Self.columnInt(stmt, 5),
                lastPlayed: Self.columnOptionalDate(stmt, 6),
                recordedAt: Self.columnDate(stmt, 7)
            ))
        }
        return events
    }

    public func clearPlayStatChanges(ids: [UUID]) throws {
        guard !ids.isEmpty else { return }
        let handle = try requireHandle()
        try withTransaction {
            let stmt = try prepare("DELETE FROM play_stat_changes WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            for id in ids {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                Self.bindText(stmt, 1, id.uuidString)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
        }
    }

    // MARK: - Artwork Cache

    public func saveArtwork(hash: String, mimeType: String, width: Int, height: Int, data: Data) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO artwork_cache (hash, mime_type, width, height, data, cached_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(hash) DO UPDATE SET
            mime_type = excluded.mime_type,
            width = excluded.width,
            height = excluded.height,
            data = excluded.data,
            cached_at = excluded.cached_at;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, hash)
        Self.bindText(stmt, 2, mimeType)
        sqlite3_bind_int(stmt, 3, Int32(clamping: width))
        sqlite3_bind_int(stmt, 4, Int32(clamping: height))
        Self.bindBlob(stmt, 5, data)
        sqlite3_bind_double(stmt, 6, Date().timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Whether the cover is stored, without reading the picture.
    public func hasArtwork(hash: String) throws -> Bool {
        let stmt = try prepare("SELECT 1 FROM artwork_cache WHERE hash = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, hash)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    public func fetchArtwork(hash: String) throws -> CachedArtwork? {
        let stmt = try prepare("SELECT hash, mime_type, width, height, data FROM artwork_cache WHERE hash = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, hash)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let data = Self.columnData(stmt, 4) else { return nil }
        return CachedArtwork(
            hash: Self.columnString(stmt, 0),
            mimeType: Self.columnString(stmt, 1),
            width: Self.columnInt(stmt, 2),
            height: Self.columnInt(stmt, 3),
            data: data
        )
    }

    public func deleteArtwork(hash: String) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM artwork_cache WHERE hash = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, hash)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func artworkCacheSizeBytes() throws -> Int64 {
        let stmt = try prepare("SELECT COALESCE(SUM(LENGTH(data)), 0) FROM artwork_cache;")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Self.columnInt64(stmt, 0)
    }

    /// Removes cached artwork entries that are referenced by neither any track NOR any non-purged `tag_snapshots`
    /// (`previous_track_json` / `updated_track_json`), ensuring undoable and redoable user covers are never deleted.
    /// Returns the number of pruned artwork rows.
    @discardableResult
    public func pruneOrphanedArtwork() throws -> Int {
        let handle = try requireHandle()
        return try withTransaction {
            var referencedHashes = Set<String>()

            // 1. Hashes referenced by active tracks
            let trackStmt = try prepare("SELECT DISTINCT artwork_hash FROM tracks WHERE artwork_hash IS NOT NULL AND artwork_hash != '';")
            defer { sqlite3_finalize(trackStmt) }
            while sqlite3_step(trackStmt) == SQLITE_ROW {
                let h = Self.columnString(trackStmt, 0)
                if !h.isEmpty { referencedHashes.insert(h) }
            }

            // 2. Hashes referenced by non-purged tag_snapshots (both previous and updated track JSON)
            let snapStmt = try prepare("""
            SELECT s.previous_track_json, s.updated_track_json
            FROM tag_snapshots s
            INNER JOIN tag_transactions tx ON tx.id = s.transaction_id;
            """)
            defer { sqlite3_finalize(snapStmt) }

            func extractArtworkHash(from json: String?) {
                guard let json, !json.isEmpty, json.contains("artworkHash"),
                      let data = json.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let hash = obj["artworkHash"] as? String,
                      !hash.isEmpty else {
                    return
                }
                referencedHashes.insert(hash)
            }

            while sqlite3_step(snapStmt) == SQLITE_ROW {
                extractArtworkHash(from: Self.columnOptionalString(snapStmt, 0))
                extractArtworkHash(from: Self.columnOptionalString(snapStmt, 1))
            }

            // 3. Identify cached artwork rows not referenced anywhere
            let cacheStmt = try prepare("SELECT hash FROM artwork_cache;")
            defer { sqlite3_finalize(cacheStmt) }
            var orphanedHashes: [String] = []
            while sqlite3_step(cacheStmt) == SQLITE_ROW {
                let h = Self.columnString(cacheStmt, 0)
                if !referencedHashes.contains(h) {
                    orphanedHashes.append(h)
                }
            }

            guard !orphanedHashes.isEmpty else { return 0 }

            let delStmt = try prepare("DELETE FROM artwork_cache WHERE hash = ?;")
            defer { sqlite3_finalize(delStmt) }
            var deleted = 0
            for h in orphanedHashes {
                sqlite3_reset(delStmt)
                sqlite3_clear_bindings(delStmt)
                Self.bindText(delStmt, 1, h)
                guard sqlite3_step(delStmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
                deleted += Int(sqlite3_changes(handle))
            }
            return deleted
        }
    }

    // MARK: - Saved Layouts & App Preferences

    public func upsertSavedLayout(_ layout: WorkspaceLayout) throws {
        let handle = try requireHandle()
        let jsonData = try JSONEncoder().encode(layout)
        let json = String(data: jsonData, encoding: .utf8) ?? "{}"
        let stmt = try prepare("""
        INSERT INTO saved_layouts (id, name, layout_json, is_built_in, sort_order, built_in_kind)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            layout_json = excluded.layout_json,
            is_built_in = excluded.is_built_in,
            sort_order = excluded.sort_order,
            built_in_kind = excluded.built_in_kind;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, layout.id.uuidString)
        Self.bindText(stmt, 2, layout.name)
        Self.bindText(stmt, 3, json)
        sqlite3_bind_int(stmt, 4, layout.isBuiltIn ? 1 : 0)
        sqlite3_bind_int(stmt, 5, Int32(clamping: layout.sortOrder))
        Self.bindOptionalText(stmt, 6, layout.builtInKind?.rawValue)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func deleteSavedLayout(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM saved_layouts WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchSavedLayouts() throws -> [WorkspaceLayout] {
        let stmt = try prepare("""
        SELECT layout_json FROM saved_layouts
        ORDER BY is_built_in DESC, sort_order ASC, name COLLATE MAC_LOCALIZED ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        let decoder = JSONDecoder()
        var layouts: [WorkspaceLayout] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let data = Self.columnString(stmt, 0).data(using: .utf8),
               let decoded = try? decoder.decodeStored(WorkspaceLayout.self, from: data) {
                layouts.append(decoded)
            }
        }
        return layouts
    }

    public func savePreferences(_ preferences: AppPreferences) throws {
        let handle = try requireHandle()
        let jsonData = try JSONEncoder().encode(preferences)
        let json = String(data: jsonData, encoding: .utf8) ?? "{}"
        let stmt = try prepare("""
        INSERT INTO app_preferences (key, value_json, updated_at)
        VALUES ('app_preferences', ?, ?)
        ON CONFLICT(key) DO UPDATE SET
            value_json = excluded.value_json,
            updated_at = excluded.updated_at;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, json)
        sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchPreferences() throws -> AppPreferences {
        let stmt = try prepare("SELECT value_json FROM app_preferences WHERE key = 'app_preferences' LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let data = Self.columnString(stmt, 0).data(using: .utf8) else {
            return AppPreferences()
        }
        return Self.decodePreferencesResiliently(from: data)
    }

    static func decodePreferencesResiliently(from data: Data) -> AppPreferences {
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decodeStored(AppPreferences.self, from: data) {
            return decoded
        }

        let defaults = AppPreferences()
        let encoder = JSONEncoder()
        guard var storedObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaultData = try? encoder.encode(defaults),
              let allDefaults = try? JSONSerialization.jsonObject(with: defaultData) as? [String: Any] else {
            return defaults
        }
        // What is not stored stays out: for the settings version 1.0 did not have, the decoder follows the ones it had.
        var defaultObj = allDefaults.filter { storedObj[$0.key] != nil }
        // A shortcut that was taken away has no keys. Mixed with the defaults it would come back, so each one counts as stored.
        defaultObj["shortcutAssignments"] = nil
        if let shortcuts = storedObj["shortcutAssignments"] as? [String: Any] {
            storedObj["shortcutAssignments"] = shortcuts.filter { _, stored in
                guard let entry = stored as? [String: Any], let entryData = try? JSONSerialization.data(withJSONObject: entry) else { return false }
                return (try? decoder.decodeStored(ShortcutAssignment.self, from: entryData)) != nil
            }
        }

        var merged = deepMergeJSON(base: defaultObj, overlay: storedObj)

        // Ensure nested per-device entries also receive defaults for any newly added fields
        if var deviceMap = merged["perDeviceAudioSettings"] as? [String: Any],
           let defaultDeviceData = try? encoder.encode(PerDeviceAudioSettings(deviceUID: "")),
           let defaultDeviceObj = try? JSONSerialization.jsonObject(with: defaultDeviceData) as? [String: Any] {
            for (uid, rawEntry) in deviceMap {
                if let entryDict = rawEntry as? [String: Any] {
                    var deviceBase = defaultDeviceObj
                    deviceBase["deviceUID"] = uid
                    deviceMap[uid] = deepMergeJSON(base: deviceBase, overlay: entryDict)
                }
            }
            merged["perDeviceAudioSettings"] = deviceMap
        }

        if let mergedData = try? JSONSerialization.data(withJSONObject: merged),
           let decoded = try? decoder.decodeStored(AppPreferences.self, from: mergedData) {
            return decoded
        }

        // Per-key resilient fallback: preserve every valid key even if one stored key has an incompatible type/value
        var safeDict = defaultObj
        for (key, value) in storedObj {
            var candidate = safeDict
            if let baseNested = safeDict[key] as? [String: Any],
               let overlayNested = value as? [String: Any] {
                candidate[key] = deepMergeJSON(base: baseNested, overlay: overlayNested)
            } else {
                candidate[key] = value
            }
            if let candidateData = try? JSONSerialization.data(withJSONObject: candidate),
               (try? decoder.decodeStored(AppPreferences.self, from: candidateData)) != nil {
                safeDict = candidate
            }
        }

        if let finalData = try? JSONSerialization.data(withJSONObject: safeDict),
           let decoded = try? decoder.decodeStored(AppPreferences.self, from: finalData) {
            return decoded
        }
        return defaults
    }

    private static func deepMergeJSON(base: [String: Any], overlay: [String: Any]) -> [String: Any] {
        var result = base
        for (key, value) in overlay {
            if let baseDict = base[key] as? [String: Any],
               let overlayDict = value as? [String: Any] {
                result[key] = deepMergeJSON(base: baseDict, overlay: overlayDict)
            } else {
                result[key] = value
            }
        }
        return result
    }

    // MARK: - Tag Action Groups (Saved Multi-Step Pipelines)

    public func upsertTagActionGroup(_ group: TagActionGroup) throws {
        let handle = try requireHandle()
        let jsonData = try JSONEncoder().encode(group)
        let json = String(data: jsonData, encoding: .utf8) ?? "{}"
        let stmt = try prepare("""
        INSERT INTO tag_action_groups (id, name, payload_json)
        VALUES (?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            payload_json = excluded.payload_json;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, group.id.uuidString)
        Self.bindText(stmt, 2, group.name)
        Self.bindText(stmt, 3, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchTagActionGroups() throws -> [TagActionGroup] {
        let handle = try requireHandle()
        try Self.seedTagActionGroupsIfEmpty(handle)

        let stmt = try prepare("""
        SELECT payload_json FROM tag_action_groups
        ORDER BY name COLLATE MAC_LOCALIZED ASC;
        """)
        defer { sqlite3_finalize(stmt) }

        let decoder = JSONDecoder()
        var groups: [TagActionGroup] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let data = Self.columnString(stmt, 0).data(using: .utf8),
               let decoded = try? decoder.decodeStored(TagActionGroup.self, from: data) {
                groups.append(decoded)
            }
        }
        return groups.sorted { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn {
                return lhs.isBuiltIn && !rhs.isBuiltIn
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    public func fetchTagActionGroup(id: UUID) throws -> TagActionGroup? {
        let stmt = try prepare("SELECT payload_json FROM tag_action_groups WHERE id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let data = Self.columnString(stmt, 0).data(using: .utf8) else {
            return nil
        }
        return try JSONDecoder().decodeStored(TagActionGroup.self, from: data)
    }

    public func deleteTagActionGroup(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM tag_action_groups WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    // MARK: - Schema v4: Play Events, Sonic Features & Inbox Items

    @discardableResult
    public func insertPlayEvent(
        trackID: UUID,
        playedAt: Date = Date(),
        durationSeconds: Double,
        completed: Bool = true
    ) throws -> Int64 {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO play_events (track_id, played_at, duration_seconds, completed)
        VALUES (?, ?, ?, ?);
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        sqlite3_bind_double(stmt, 2, playedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 3, durationSeconds)
        sqlite3_bind_int(stmt, 4, completed ? 1 : 0)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
        return sqlite3_last_insert_rowid(handle)
    }

    public func fetchPlayEvents(
        from startDate: Date? = nil,
        to endDate: Date? = nil,
        after lastID: Int64? = nil,
        limit: Int? = nil
    ) throws -> [PlayEventRecord] {
        var clauses: [String] = []
        var binds: [(OpaquePointer, Int32) -> Void] = []
        if let lastID {
            clauses.append("id > ?")
            binds.append { sqlite3_bind_int64($0, $1, lastID) }
        }
        if let startDate {
            clauses.append("played_at >= ?")
            let ts = startDate.timeIntervalSince1970
            binds.append { sqlite3_bind_double($0, $1, ts) }
        }
        if let endDate {
            clauses.append("played_at <= ?")
            let ts = endDate.timeIntervalSince1970
            binds.append { sqlite3_bind_double($0, $1, ts) }
        }
        var sql = "SELECT id, track_id, played_at, duration_seconds, completed FROM play_events"
        if !clauses.isEmpty {
            sql += " WHERE " + clauses.joined(separator: " AND ")
        }
        sql += " ORDER BY played_at DESC"
        if let limit {
            sql += " LIMIT \(max(0, limit))"
        }
        sql += ";"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        for (idx, bind) in binds.enumerated() {
            bind(stmt, Int32(idx + 1))
        }
        var results: [PlayEventRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let trackID = UUID(uuidString: Self.columnString(stmt, 1)) else { continue }
            results.append(PlayEventRecord(
                id: Self.columnInt64(stmt, 0),
                trackID: trackID,
                playedAt: Self.columnDate(stmt, 2),
                durationSeconds: Self.columnDouble(stmt, 3),
                completed: Self.columnBool(stmt, 4)
            ))
        }
        return results
    }

    public func upsertSonicFeatures(_ record: SonicFeaturesRecord) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO sonic_features (track_id, vector, bpm, energy, brightness, analyzed_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(track_id) DO UPDATE SET
            vector = excluded.vector,
            bpm = excluded.bpm,
            energy = excluded.energy,
            brightness = excluded.brightness,
            analyzed_at = excluded.analyzed_at;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, record.trackID.uuidString)
        if record.vector.isEmpty {
            let empty: UInt8 = 0
            _ = withUnsafeBytes(of: empty) { raw in
                sqlite3_bind_blob(stmt, 2, raw.baseAddress, 0, SQLITE_TRANSIENT_DESTRUCTOR)
            }
        } else {
            Self.bindBlob(stmt, 2, record.vector)
        }
        Self.bindOptionalDouble(stmt, 3, record.bpm)
        Self.bindOptionalDouble(stmt, 4, record.energy)
        Self.bindOptionalDouble(stmt, 5, record.brightness)
        sqlite3_bind_double(stmt, 6, record.analyzedAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchSonicFeatures(trackID: UUID) throws -> SonicFeaturesRecord? {
        let stmt = try prepare("""
        SELECT track_id, vector, bpm, energy, brightness, analyzed_at
        FROM sonic_features WHERE track_id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let tid = UUID(uuidString: Self.columnString(stmt, 0)) else {
            return nil
        }
        return SonicFeaturesRecord(
            trackID: tid,
            vector: Self.columnData(stmt, 1) ?? Data(),
            bpm: Self.columnOptionalDouble(stmt, 2),
            energy: Self.columnOptionalDouble(stmt, 3),
            brightness: Self.columnOptionalDouble(stmt, 4),
            analyzedAt: Self.columnDate(stmt, 5)
        )
    }

    /// Bulk-fetches all `sonic_features` rows in a single SQLite SELECT keyed by `trackID`.
    public func fetchAllSonicFeatures() throws -> [UUID: SonicFeaturesRecord] {
        let stmt = try prepare("""
        SELECT track_id, vector, bpm, energy, brightness, analyzed_at
        FROM sonic_features;
        """)
        defer { sqlite3_finalize(stmt) }
        var result: [UUID: SonicFeaturesRecord] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let tid = UUID(uuidString: Self.columnString(stmt, 0)) else { continue }
            result[tid] = SonicFeaturesRecord(
                trackID: tid,
                vector: Self.columnData(stmt, 1) ?? Data(),
                bpm: Self.columnOptionalDouble(stmt, 2),
                energy: Self.columnOptionalDouble(stmt, 3),
                brightness: Self.columnOptionalDouble(stmt, 4),
                analyzedAt: Self.columnDate(stmt, 5)
            )
        }
        return result
    }

    /// Queries SQLite FTS5 `tracks_lyrics_fts` on demand and ranks matching lyric snippets
    /// without pinning full lyrics blobs permanently in RAM.
    public func searchLyricsMatches(
        query: String,
        limit: Int = 25,
        trackFilter: (@Sendable (UUID) -> Bool)? = nil
    ) throws -> [FuzzyTrackMatch] {
        let normQuery = FuzzySearchMatcher.normalize(query, stripLeadingThe: true)
        let tokens = FuzzySearchMatcher.tokenize(normQuery)
        guard !tokens.isEmpty else { return [] }

        var prefixTerms: [String] = []
        for tok in tokens {
            let safe = tok.filter { $0.isLetter || $0.isNumber }
            guard !safe.isEmpty else { continue }
            if safe.count >= 2 {
                let firstTwo = String(safe.prefix(2))
                prefixTerms.append("\"\(firstTwo)\"*")
                if safe.count >= 4 {
                    let shifted = String(safe.dropFirst().prefix(2))
                    if shifted.count == 2 && shifted != firstTwo {
                        prefixTerms.append("\"\(shifted)\"*")
                    }
                }
            } else {
                prefixTerms.append("\"\(safe)\"*")
            }
        }
        guard !prefixTerms.isEmpty else { return [] }

        let ftsMatchExpr = Array(Set(prefixTerms)).joined(separator: " OR ")
        let cap = max(1, limit)
        let candidateCap = max(300, cap * 4)
        let sqlLimit = trackFilter == nil ? candidateCap : max(2_000, candidateCap * 4)

        var candidates: [FuzzyTrackRecord] = []
        var seen = Set<UUID>()
        func collect(where condition: String, values: [String]) throws {
            let stmt = try prepare("""
            SELECT t.id, t.title, t.artist_display, t.album, t.album_artist_display, t.artwork_hash, lf.lyrics_text, t.file_path
            FROM tracks_lyrics_fts lf
            JOIN tracks t ON t.rowid = lf.rowid
            WHERE \(condition)
            LIMIT ?;
            """)
            defer { sqlite3_finalize(stmt) }
            for (index, value) in values.enumerated() { Self.bindText(stmt, Int32(index + 1), value) }
            sqlite3_bind_int(stmt, Int32(values.count + 1), Int32(clamping: sqlLimit))

            while candidates.count < candidateCap, sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = UUID(uuidString: Self.columnString(stmt, 0)),
                      seen.insert(id).inserted else { continue }
                if let trackFilter, !trackFilter(id) { continue }
                let rawTitle = Self.columnString(stmt, 1)
                let filePath = Self.columnString(stmt, 7)
                let resolvedTitle = rawTitle.isEmpty
                    ? URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
                    : rawTitle
                candidates.append(FuzzyTrackRecord(
                    id: id,
                    title: resolvedTitle,
                    artist: Self.columnString(stmt, 2),
                    album: Self.columnString(stmt, 3),
                    albumArtist: Self.columnString(stmt, 4),
                    composers: [],
                    artworkHash: Self.columnOptionalString(stmt, 5),
                    lyricsText: Self.columnOptionalString(stmt, 6)
                ))
            }
        }

        // Japanese, Chinese and Thai have no spaces: the index takes a whole phrase for one word and finds only its beginning.
        if query.unicodeScalars.contains(where: Self.isWrittenWithoutSpaces) {
            let patterns = query.split(whereSeparator: \.isWhitespace).map { word in
                let literal = word.reduce(into: "") { text, character in
                    if "%_\\".contains(character) { text.append("\\") }
                    text.append(character)
                }
                return "%\(literal)%"
            }
            let condition = Array(repeating: "lf.lyrics_text LIKE ? ESCAPE '\\'", count: patterns.count).joined(separator: " AND ")
            try collect(where: condition, values: patterns)
        }
        try collect(where: "tracks_lyrics_fts MATCH ?", values: [ftsMatchExpr])

        guard !candidates.isEmpty else { return [] }
        let miniIndex = FuzzyLibrarySearchIndex(tracks: candidates, playlists: [])
        return miniIndex.search(query: query, limitPerCategory: cap).lyricsMatches
    }

    private static func isWrittenWithoutSpaces(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0E7F, 0x3040...0x30FF, 0x3400...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: return true
        default: return false
        }
    }

    public func upsertInboxItem(_ item: InboxItemRecord) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO inbox_items (id, file_path, folder_path, detected_at, status, suggested_json)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(file_path) DO UPDATE SET
            folder_path = excluded.folder_path,
            detected_at = excluded.detected_at,
            status = excluded.status,
            suggested_json = excluded.suggested_json;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, item.id.uuidString)
        Self.bindText(stmt, 2, item.filePath)
        Self.bindText(stmt, 3, item.folderPath)
        sqlite3_bind_double(stmt, 4, item.detectedAt.timeIntervalSince1970)
        Self.bindText(stmt, 5, item.status)
        Self.bindOptionalText(stmt, 6, item.suggestedJSON)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchInboxItems(status: String? = nil) throws -> [InboxItemRecord] {
        let sql: String
        if status != nil {
            sql = """
            SELECT id, file_path, folder_path, detected_at, status, suggested_json
            FROM inbox_items WHERE status = ? ORDER BY detected_at DESC;
            """
        } else {
            sql = """
            SELECT id, file_path, folder_path, detected_at, status, suggested_json
            FROM inbox_items ORDER BY detected_at DESC;
            """
        }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        if let status {
            Self.bindText(stmt, 1, status)
        }
        var items: [InboxItemRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: Self.columnString(stmt, 0)) else { continue }
            items.append(InboxItemRecord(
                id: id,
                filePath: Self.columnString(stmt, 1),
                folderPath: Self.columnString(stmt, 2),
                detectedAt: Self.columnDate(stmt, 3),
                status: Self.columnString(stmt, 4),
                suggestedJSON: Self.columnOptionalString(stmt, 5)
            ))
        }
        return items
    }

    public func deleteInboxItem(id: UUID) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM inbox_items WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    // MARK: - Wave 2: Skip in Automation & Track Bookmarks (Schema v7)

    public func updateTrackSkipInAutomation(trackIDs: [UUID], isSkipped: Bool) throws {
        guard !trackIDs.isEmpty else { return }
        let handle = try requireHandle()
        try Self.executeRaw(handle, sql: "BEGIN IMMEDIATE;")
        do {
            let stmt = try prepare("UPDATE tracks SET is_skipped_in_automation = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            let val: Int32 = isSkipped ? 1 : 0
            for id in trackIDs {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                sqlite3_bind_int(stmt, 1, val)
                Self.bindText(stmt, 2, id.uuidString)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SonoKeepError.databaseError(Self.errorMessage(handle))
                }
            }
            try Self.executeRaw(handle, sql: "COMMIT;")
        } catch {
            try? Self.executeRaw(handle, sql: "ROLLBACK;")
            throw error
        }
    }

    public func fetchSkippedInAutomationTrackIDs() throws -> Set<UUID> {
        let stmt = try prepare("SELECT id FROM tracks WHERE is_skipped_in_automation = 1;")
        defer { sqlite3_finalize(stmt) }
        var ids = Set<UUID>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let uuid = UUID(uuidString: Self.columnString(stmt, 0)) {
                ids.insert(uuid)
            }
        }
        return ids
    }

    /// A bookmark has no date of change of its own, so a new name makes `createdAt` new: the other device then takes the name.
    public func upsertBookmark(_ bookmark: TrackBookmark, now: Date = Date()) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO track_bookmarks (
            id, track_id, track_path, cue_sheet_path, cue_track_number, position_seconds, name, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            track_id = excluded.track_id,
            track_path = excluded.track_path,
            cue_sheet_path = excluded.cue_sheet_path,
            cue_track_number = excluded.cue_track_number,
            position_seconds = excluded.position_seconds,
            name = excluded.name,
            created_at = CASE
                WHEN excluded.name <> track_bookmarks.name AND excluded.created_at <= track_bookmarks.created_at
                THEN MAX(?, track_bookmarks.created_at + 0.001)
                ELSE excluded.created_at END;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, bookmark.id.uuidString)
        Self.bindText(stmt, 2, bookmark.trackID.uuidString)
        Self.bindText(stmt, 3, bookmark.trackPath)
        Self.bindOptionalText(stmt, 4, bookmark.cueSheetPath)
        Self.bindOptionalInt(stmt, 5, bookmark.cueTrackNumber)
        sqlite3_bind_double(stmt, 6, bookmark.positionSeconds)
        Self.bindText(stmt, 7, bookmark.name)
        sqlite3_bind_double(stmt, 8, bookmark.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 9, now.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func deleteBookmark(id: UUID, now: Date = Date()) throws {
        try deleteForSync(from: "track_bookmarks", id: id.uuidString, kind: SidecarMergeEngine.EntityKind.bookmark,
                          columns: "created_at, track_id, NULL", now: now)
    }

    public func fetchBookmarks(
        forTrackID trackID: UUID,
        trackPath: String? = nil,
        cueSheetPath: String? = nil,
        cueTrackNumber: Int? = nil
    ) throws -> [TrackBookmark] {
        let sql: String
        if let trackPath, !trackPath.isEmpty {
            if let cueSheetPath, !cueSheetPath.isEmpty, cueTrackNumber != nil {
                sql = """
                SELECT id, track_id, track_path, cue_sheet_path, cue_track_number, position_seconds, name, created_at
                FROM track_bookmarks
                WHERE track_id = ? OR (track_path = ? AND cue_sheet_path = ? AND cue_track_number = ?)
                ORDER BY position_seconds ASC, created_at ASC;
                """
            } else {
                sql = """
                SELECT id, track_id, track_path, cue_sheet_path, cue_track_number, position_seconds, name, created_at
                FROM track_bookmarks
                WHERE track_id = ? OR (track_path = ? AND cue_sheet_path IS NULL)
                ORDER BY position_seconds ASC, created_at ASC;
                """
            }
        } else {
            sql = """
            SELECT id, track_id, track_path, cue_sheet_path, cue_track_number, position_seconds, name, created_at
            FROM track_bookmarks
            WHERE track_id = ?
            ORDER BY position_seconds ASC, created_at ASC;
            """
        }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        if let trackPath, !trackPath.isEmpty {
            Self.bindText(stmt, 2, trackPath)
            if let cueSheetPath, !cueSheetPath.isEmpty, let cueNum = cueTrackNumber {
                Self.bindText(stmt, 3, cueSheetPath)
                sqlite3_bind_int(stmt, 4, Int32(clamping: cueNum))
            }
        }
        return readBookmarks(from: stmt)
    }

    public func fetchAllBookmarks() throws -> [TrackBookmark] {
        let stmt = try prepare("""
        SELECT id, track_id, track_path, cue_sheet_path, cue_track_number, position_seconds, name, created_at
        FROM track_bookmarks
        ORDER BY created_at DESC;
        """)
        defer { sqlite3_finalize(stmt) }
        return readBookmarks(from: stmt)
    }

    private func readBookmarks(from stmt: OpaquePointer) -> [TrackBookmark] {
        var result: [TrackBookmark] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: Self.columnString(stmt, 0)),
                  let trackID = UUID(uuidString: Self.columnString(stmt, 1)) else { continue }
            result.append(TrackBookmark(
                id: id,
                trackID: trackID,
                trackPath: Self.columnString(stmt, 2),
                cueSheetPath: Self.columnOptionalString(stmt, 3),
                cueTrackNumber: Self.columnOptionalInt(stmt, 4),
                positionSeconds: Self.columnDouble(stmt, 5),
                name: Self.columnString(stmt, 6),
                createdAt: Self.columnDate(stmt, 7)
            ))
        }
        return result
    }

    // MARK: - Named Track Practice Loops (Free)

    public func upsertPracticeLoop(_ loop: TrackPracticeLoop) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO track_practice_loops (
            id, track_id, track_path, cue_sheet_path, cue_track_number, name, start_seconds, end_seconds, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            track_id = excluded.track_id,
            track_path = excluded.track_path,
            cue_sheet_path = excluded.cue_sheet_path,
            cue_track_number = excluded.cue_track_number,
            name = excluded.name,
            start_seconds = excluded.start_seconds,
            end_seconds = excluded.end_seconds,
            updated_at = \(Self.laterEditTimeSQL("track_practice_loops.updated_at", "excluded.updated_at"));
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, loop.id.uuidString)
        Self.bindText(stmt, 2, loop.trackID.uuidString)
        Self.bindText(stmt, 3, loop.trackPath)
        Self.bindOptionalText(stmt, 4, loop.cueSheetPath)
        Self.bindOptionalInt(stmt, 5, loop.cueTrackNumber)
        Self.bindText(stmt, 6, loop.name)
        sqlite3_bind_double(stmt, 7, loop.startSeconds)
        sqlite3_bind_double(stmt, 8, loop.endSeconds)
        sqlite3_bind_double(stmt, 9, loop.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 10, loop.updatedAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func deletePracticeLoop(id: UUID, now: Date = Date()) throws {
        try deleteForSync(from: "track_practice_loops", id: id.uuidString, kind: SidecarMergeEngine.EntityKind.practiceLoop,
                          columns: "updated_at, track_id, NULL", now: now)
    }

    public func fetchPracticeLoops(
        forTrackID trackID: UUID,
        trackPath: String? = nil,
        cueSheetPath: String? = nil,
        cueTrackNumber: Int? = nil
    ) throws -> [TrackPracticeLoop] {
        let sql: String
        if let trackPath, !trackPath.isEmpty {
            if let cueSheetPath, !cueSheetPath.isEmpty, cueTrackNumber != nil {
                sql = """
                SELECT id, track_id, track_path, cue_sheet_path, cue_track_number, name, start_seconds, end_seconds, created_at, updated_at
                FROM track_practice_loops
                WHERE track_id = ? OR (track_path = ? AND cue_sheet_path = ? AND cue_track_number = ?)
                ORDER BY start_seconds ASC, created_at ASC;
                """
            } else {
                sql = """
                SELECT id, track_id, track_path, cue_sheet_path, cue_track_number, name, start_seconds, end_seconds, created_at, updated_at
                FROM track_practice_loops
                WHERE track_id = ? OR (track_path = ? AND cue_sheet_path IS NULL)
                ORDER BY start_seconds ASC, created_at ASC;
                """
            }
        } else {
            sql = """
            SELECT id, track_id, track_path, cue_sheet_path, cue_track_number, name, start_seconds, end_seconds, created_at, updated_at
            FROM track_practice_loops
            WHERE track_id = ?
            ORDER BY start_seconds ASC, created_at ASC;
            """
        }
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, trackID.uuidString)
        if let trackPath, !trackPath.isEmpty {
            Self.bindText(stmt, 2, trackPath)
            if let cueSheetPath, !cueSheetPath.isEmpty, let cueNum = cueTrackNumber {
                Self.bindText(stmt, 3, cueSheetPath)
                sqlite3_bind_int(stmt, 4, Int32(clamping: cueNum))
            }
        }
        return readPracticeLoops(from: stmt)
    }

    public func fetchAllPracticeLoops() throws -> [TrackPracticeLoop] {
        let stmt = try prepare("""
        SELECT id, track_id, track_path, cue_sheet_path, cue_track_number, name, start_seconds, end_seconds, created_at, updated_at
        FROM track_practice_loops
        ORDER BY updated_at DESC;
        """)
        defer { sqlite3_finalize(stmt) }
        return readPracticeLoops(from: stmt)
    }

    private func readPracticeLoops(from stmt: OpaquePointer) -> [TrackPracticeLoop] {
        var result: [TrackPracticeLoop] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: Self.columnString(stmt, 0)),
                  let trackID = UUID(uuidString: Self.columnString(stmt, 1)) else { continue }
            result.append(TrackPracticeLoop(
                id: id,
                trackID: trackID,
                trackPath: Self.columnString(stmt, 2),
                cueSheetPath: Self.columnOptionalString(stmt, 3),
                cueTrackNumber: Self.columnOptionalInt(stmt, 4),
                name: Self.columnString(stmt, 5),
                startSeconds: sqlite3_column_double(stmt, 6),
                endSeconds: sqlite3_column_double(stmt, 7),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
            ))
        }
        return result
    }
}

public extension Track {
    /// Returns `filePath` for embedded cover fallback unless the user explicitly removed artwork
    /// (`!hasFrontCover && userEditedFields.contains(TrackMetadataField.artwork.rawValue)`).
    var artworkFallbackFilePath: String? {
        if !hasFrontCover && userEditedFields.contains(TrackMetadataField.artwork.rawValue) {
            return nil
        }
        #if os(iOS)
        // Taken away on the Mac: see `SyncMergeEngine.isClearedByHand`.
        if !hasFrontCover && hasLegacyMetadataGuard { return nil }
        #endif
        return filePath
    }
}

public extension GroupedAlbum {
    /// Returns the first track's embedded cover fallback path that has not had artwork explicitly removed.
    var artworkFallbackFilePath: String? {
        tracks.first(where: { $0.artworkFallbackFilePath != nil })?.artworkFallbackFilePath
    }
}

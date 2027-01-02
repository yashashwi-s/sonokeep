import Foundation
import SQLite3

extension LibraryDatabase {

    /// Called only for explicitly confirmed removals. Keep reference checks and deletion on
    /// the same actor. A failed database operation must leave every audio file untouched.
    /// Returns the number of managed files that could not be removed after a successful commit.
    public func deleteMobileTracks(ids: [UUID], managedDirectory: URL?) throws -> Int {
        let targets = Set(ids)
        guard !targets.isEmpty else { return 0 }
        guard let root = managedDirectory?.standardizedFileURL, root.isFileURL, root.path != "/" else {
            try deleteTracks(ids: Array(targets))
            return 0
        }

        let handle = try requireHandle()
        let resolvedRoot = root.resolvingSymlinksInPath()
        let lookup = try prepare("SELECT file_path FROM tracks WHERE id = ?;")
        defer { sqlite3_finalize(lookup) }
        var candidates: [String: URL] = [:]
        for id in targets {
            sqlite3_reset(lookup)
            Self.bindText(lookup, 1, id.uuidString)
            let result = sqlite3_step(lookup)
            if result == SQLITE_DONE { continue }
            guard result == SQLITE_ROW else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }
            let path = Self.columnString(lookup, 0)
            guard path.hasPrefix("/"), !path.utf8.contains(0), !path.split(separator: "/").contains("..") else { continue }
            let file = URL(fileURLWithPath: path, isDirectory: false).standardizedFileURL
            guard file.path.hasPrefix(root.path + "/") else { continue }
            candidates[CanonicalPath.key(file.path)] = file
        }
        sqlite3_reset(lookup)

        // CUE songs and imported aliases can share one file. Read paths only, never artwork,
        // lyrics or an entire second copy of the library. Fail closed on an interrupted read.
        if !candidates.isEmpty {
            let remaining = try prepare("SELECT id, file_path FROM tracks;")
            defer { sqlite3_finalize(remaining) }
            let targetIDs = Set(targets.map(\.uuidString))
            while !candidates.isEmpty {
                let result = sqlite3_step(remaining)
                if result == SQLITE_DONE { break }
                guard result == SQLITE_ROW else { throw SonoKeepError.databaseError(Self.errorMessage(handle)) }
                guard !targetIDs.contains(Self.columnString(remaining, 0)) else { continue }
                let path = Self.columnString(remaining, 1)
                guard !path.isEmpty else { continue }
                candidates.removeValue(forKey: CanonicalPath.key(path))
            }
        }

        try deleteTracks(ids: Array(targets))
        var failed = 0
        for file in candidates.values {
            // A sibling named "MusicBackup", a directory, or a link through another
            // directory must never be treated as one of the managed audio files.
            let relative = file.path.dropFirst(root.path.count + 1)
            let expected = resolvedRoot.appendingPathComponent(String(relative), isDirectory: false)
            guard file.resolvingSymlinksInPath().path == expected.path else { continue }
            do {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                try FileManager.default.removeItem(at: file)
                Self.removeLyricsFile(of: file)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                continue
            } catch {
                failed += 1
            }
        }
        return failed
    }

    /// The covers of removed songs stay in the library, because other songs, an undo or a sync may still need them. When not
    /// a single song is left, nothing does. The file of the library also keeps its size until it is written anew.
    /// Returns false, and changes nothing, while there are songs.
    @discardableResult
    public func giveBackRoomOfEmptyLibrary() throws -> Bool {
        guard try fetchTrackCount() == 0 else { return false }
        try pruneOrphanedArtwork()
        try vacuum()
        try checkpointWAL()
        return true
    }

    /// The words beside a song that is gone. The next song with this file name would show them as its own.
    private static func removeLyricsFile(of song: URL) {
        let stem = song.deletingPathExtension()
        let lyrics = stem.appendingPathExtension("lrc")
        let files = FileManager.default
        guard files.fileExists(atPath: lyrics.path) else { return }
        // They can belong to the same song in another format.
        let isShared = SupportedMobileFormats.supportedExtensions.contains { ending in
            [ending, ending.uppercased()].contains { files.fileExists(atPath: stem.appendingPathExtension($0).path) }
        }
        if !isShared { try? files.removeItem(at: lyrics) }
    }

    // MARK: - Schema v6 Change Log (Fast Delta Sync)

    @discardableResult
    internal static func insertChangeLogRow(
        handle: OpaquePointer,
        entityType: ChangeLogEntityType,
        entityID: String,
        op: ChangeLogOperation,
        payloadJSON: String = "{}",
        originDeviceID: String = "local",
        updatedAt: Date = Date()
    ) throws -> Int64 {
        var stmt: OpaquePointer?
        let sql = """
        INSERT INTO change_log (entity_type, entity_id, op, payload_json, origin_device_id, updated_at)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK,
              let prepared = stmt else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        defer { sqlite3_finalize(prepared) }
        bindText(prepared, 1, entityType.rawValue)
        bindText(prepared, 2, entityID)
        bindText(prepared, 3, op.rawValue)
        bindText(prepared, 4, payloadJSON)
        bindText(prepared, 5, originDeviceID)
        sqlite3_bind_double(prepared, 6, updatedAt.timeIntervalSince1970)
        guard sqlite3_step(prepared) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(errorMessage(handle))
        }
        return sqlite3_last_insert_rowid(handle)
    }

    /// Appends a single change log row and returns its monotonic sequence number.
    @discardableResult
    public func appendChangeLog(
        entityType: ChangeLogEntityType,
        entityID: String,
        op: ChangeLogOperation,
        payloadJSON: String = "{}",
        originDeviceID: String = "local",
        updatedAt: Date = Date()
    ) throws -> Int64 {
        let handle = try requireHandle()
        return try Self.insertChangeLogRow(
            handle: handle,
            entityType: entityType,
            entityID: entityID,
            op: op,
            payloadJSON: payloadJSON,
            originDeviceID: originDeviceID,
            updatedAt: updatedAt
        )
    }

    /// Pending change log entry batched into an atomic tag-edit transaction.
    public struct AtomicChangeLogRecord: Sendable, Hashable {
        public let entityType: ChangeLogEntityType
        public let entityID: String
        public let op: ChangeLogOperation
        public let payloadJSON: String
        public let originDeviceID: String
        public let updatedAt: Date

        public init(
            entityType: ChangeLogEntityType,
            entityID: String,
            op: ChangeLogOperation,
            payloadJSON: String = "{}",
            originDeviceID: String = "local",
            updatedAt: Date = Date()
        ) {
            self.entityType = entityType
            self.entityID = entityID
            self.op = op
            self.payloadJSON = payloadJSON
            self.originDeviceID = originDeviceID
            self.updatedAt = updatedAt
        }
    }

    /// Inside a transaction: writes the tracks a hundred at a time when somebody wants to know how far it is.
    internal func upsertTracks(_ tracks: [Track], onProgress: (@Sendable (Int) throws -> Void)?) throws {
        guard let onProgress else {
            return try upsertTracks(tracks, originDeviceID: "local", joinsTransaction: true)
        }
        let step = 100
        for start in stride(from: 0, to: tracks.count, by: step) {
            try onProgress(start)
            try upsertTracks(Array(tracks[start..<min(start + step, tracks.count)]), originDeviceID: "local", joinsTransaction: true)
        }
        // `upsertTracks` tidies the search index only for 500 tracks or more in one go.
        if tracks.count >= 500 {
            try execute("INSERT INTO tracks_fts(tracks_fts, rank) VALUES('merge', 1000);")
        }
        try onProgress(tracks.count)
    }

    /// Persists optional artwork, updated tracks, and sync change_log rows inside a single SQLite transaction.
    /// `onProgress` hears how many tracks are written. When it throws, nothing at all is changed.
    public func commitAtomicTagEdits(
        artwork: CachedArtwork?,
        tracks: [Track],
        changeLogs: [AtomicChangeLogRecord],
        onProgress: (@Sendable (Int) throws -> Void)? = nil
    ) throws {
        try withTransaction {
            if let artwork {
                try saveArtwork(
                    hash: artwork.hash,
                    mimeType: artwork.mimeType,
                    width: artwork.width,
                    height: artwork.height,
                    data: artwork.data
                )
            }
            try upsertTracks(tracks, onProgress: onProgress)
            for entry in changeLogs {
                try appendChangeLog(
                    entityType: entry.entityType,
                    entityID: entry.entityID,
                    op: entry.op,
                    payloadJSON: entry.payloadJSON,
                    originDeviceID: entry.originDeviceID,
                    updatedAt: entry.updatedAt
                )
            }
        }
    }

    /// Queries incremental change log entries with `seq > afterSeq`, ordered ascending by `seq`.
    public func fetchChangeLog(afterSeq: Int64, limit: Int = 2000) throws -> [ChangeLogEntry] {
        let stmt = try prepare("""
        SELECT seq, entity_type, entity_id, op, payload_json, origin_device_id, updated_at
        FROM change_log
        WHERE seq > ?
        ORDER BY seq ASC
        LIMIT ?;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, afterSeq)
        sqlite3_bind_int64(stmt, 2, Int64(max(1, limit)))

        var entries: [ChangeLogEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let entityType = ChangeLogEntityType(rawValue: Self.columnString(stmt, 1)) ?? .track
            let op = ChangeLogOperation(rawValue: Self.columnString(stmt, 3)) ?? .upsert
            entries.append(ChangeLogEntry(
                seq: Self.columnInt64(stmt, 0),
                entityType: entityType,
                entityID: Self.columnString(stmt, 2),
                op: op,
                payloadJSON: Self.columnString(stmt, 4),
                originDeviceID: Self.columnString(stmt, 5),
                updatedAt: Self.columnDate(stmt, 6)
            ))
        }
        return entries
    }

    /// The fields of a song that were edited on this device before its last edit, with their own dates, from the change log.
    /// `nil` when there are none.
    public func fetchEarlierTagEditDates(of song: Track, originDeviceID: String) throws -> [String: Date]? {
        guard song.userEditedFields.count > 1, let last = song.tagsUpdatedAt else { return nil }
        struct Edited: Decodable {
            let userEditedFields: Set<String>
        }
        let stmt = try prepare("""
        SELECT payload_json, updated_at FROM change_log
        WHERE entity_type = 'track' AND entity_id = ? AND op = 'tagEdit' AND origin_device_id IN ('local', ?)
        ORDER BY seq DESC;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, song.id.uuidString)
        Self.bindText(stmt, 2, originDeviceID)
        let decoder = JSONDecoder()
        var open = song.userEditedFields, dates: [String: Date] = [:]
        while !open.isEmpty, sqlite3_step(stmt) == SQLITE_ROW {
            guard let edited = try? decoder.decodeStored(Edited.self, from: Data(Self.columnString(stmt, 0).utf8)) else { continue }
            let date = Self.columnDate(stmt, 1)
            for raw in edited.userEditedFields {
                for name in TrackMetadataField(rawValue: raw).map(SyncMergeEngine.fieldKeyVariants) ?? [raw]
                where open.remove(name) != nil && date.addingTimeInterval(0.000_5) < last {
                    dates[name] = date
                }
            }
        }
        return dates.isEmpty ? nil : dates
    }

    /// Returns the highest sequence number currently stored in `change_log` (0 if empty).
    public func latestChangeLogSeq() throws -> Int64 {
        let stmt = try prepare("SELECT COALESCE(MAX(seq), 0) FROM change_log;")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Self.columnInt64(stmt, 0)
    }

    /// Removes acknowledged change log entries with `seq <= upToSeq`.
    public func pruneChangeLog(upToSeq: Int64) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM change_log WHERE seq <= ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, upToSeq)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    // MARK: - Schema v6 Sync Peers

    public func upsertSyncPeer(_ peer: SyncPeerRecord) throws {
        let handle = try requireHandle()
        let encoder = JSONEncoder()
        let batchJSON = String(data: try encoder.encode(peer.appliedBatchIDs.map(\.uuidString)), encoding: .utf8) ?? "[]"
        let scopeJSON = String(data: try encoder.encode(peer.scope), encoding: .utf8) ?? "{}"

        let stmt = try prepare("""
        INSERT INTO sync_peers (
            peer_id, display_name, device_model, last_in_seq, last_out_seq,
            applied_batch_ids_json, scope_json, paired_at, last_sync_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(peer_id) DO UPDATE SET
            display_name = excluded.display_name,
            device_model = excluded.device_model,
            last_in_seq = excluded.last_in_seq,
            last_out_seq = excluded.last_out_seq,
            applied_batch_ids_json = excluded.applied_batch_ids_json,
            scope_json = excluded.scope_json,
            paired_at = excluded.paired_at,
            last_sync_at = excluded.last_sync_at;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, peer.peerID)
        Self.bindText(stmt, 2, peer.displayName)
        Self.bindText(stmt, 3, peer.deviceModel)
        sqlite3_bind_int64(stmt, 4, peer.lastInSeq)
        sqlite3_bind_int64(stmt, 5, peer.lastOutSeq)
        Self.bindText(stmt, 6, batchJSON)
        Self.bindText(stmt, 7, scopeJSON)
        sqlite3_bind_double(stmt, 8, peer.pairedAt.timeIntervalSince1970)
        Self.bindOptionalDate(stmt, 9, peer.lastSyncAt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchSyncPeer(peerID: String) throws -> SyncPeerRecord? {
        let stmt = try prepare("""
        SELECT peer_id, display_name, device_model, last_in_seq, last_out_seq,
               applied_batch_ids_json, scope_json, paired_at, last_sync_at
        FROM sync_peers WHERE peer_id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, peerID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readSyncPeer(from: stmt)
    }

    public func fetchSyncPeers() throws -> [SyncPeerRecord] {
        let stmt = try prepare("""
        SELECT peer_id, display_name, device_model, last_in_seq, last_out_seq,
               applied_batch_ids_json, scope_json, paired_at, last_sync_at
        FROM sync_peers
        ORDER BY paired_at DESC;
        """)
        defer { sqlite3_finalize(stmt) }
        var peers: [SyncPeerRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            peers.append(Self.readSyncPeer(from: stmt))
        }
        return peers
    }

    public func deleteSyncPeer(peerID: String) throws {
        let handle = try requireHandle()
        let stmt = try prepare("DELETE FROM sync_peers WHERE peer_id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, peerID)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Atomically records an applied mutation `batchID` on a sync peer (bounding history to 10,000 recent batches).
    /// Returns `true` if the batch was newly recorded, or `false` if it had already been applied.
    @discardableResult
    public func recordAppliedSyncBatch(peerID: String, batchID: UUID) throws -> Bool {
        guard var peer = try fetchSyncPeer(peerID: peerID) else {
            return false
        }
        if peer.appliedBatchIDs.contains(batchID) {
            return false
        }
        peer.appliedBatchIDs.append(batchID)
        if peer.appliedBatchIDs.count > 10_000 {
            peer.appliedBatchIDs.removeFirst(peer.appliedBatchIDs.count - 10_000)
        }
        peer.lastSyncAt = Date()
        try upsertSyncPeer(peer)
        return true
    }

    /// Changes a paired device in one step, so that what another request saves at the same time (the applied batches, the
    /// chosen music) is kept. A device that is not there is only added when `newPeer` is given.
    @discardableResult
    public func updateSyncPeer(
        peerID: String, orInsert newPeer: SyncPeerRecord? = nil, _ change: @Sendable (inout SyncPeerRecord) -> Void
    ) throws -> SyncPeerRecord? {
        try withTransaction {
            guard var peer = try fetchSyncPeer(peerID: peerID) ?? newPeer else { return nil }
            change(&peer)
            try upsertSyncPeer(peer)
            return peer
        }
    }

    // MARK: - Changes Sent by a Phone

    /// What `applyPushedStats` changed.
    public struct PushedStatsOutcome: Sendable, Hashable {
        public var playedTracks = 0
        public var playsAdded = 0
        public var skipsAdded = 0
        public var ratingsUpdated = 0
        public var lovedUpdated = 0
        public var changedCount: Int { playedTracks + ratingsUpdated + lovedUpdated }
    }

    /// Adds a phone's plays and takes its newer ratings and hearts. Reading, merging and saving are one transaction, so
    /// nothing done on this Mac meanwhile is overwritten, and `playsMarkerID` is saved together with the plays, so the same
    /// plays never count twice.
    public func applyPushedStats(
        peerID: String,
        localOriginDeviceID: String,
        plays: SyncPlayDeltaBatch?,
        playsMarkerID: UUID,
        ratingUpdates: [SyncRatingUpdate],
        lovedUpdates: [SyncLovedUpdate]
    ) throws -> PushedStatsOutcome {
        try withTransaction {
            var outcome = PushedStatsOutcome()
            var ids = Set(ratingUpdates.map(\.trackID))
            ids.formUnion(lovedUpdates.map(\.trackID))
            ids.formUnion(plays?.entries.map(\.trackID) ?? [])
            var tracks = Dictionary(
                try fetchTracks(ids: Array(ids), includeBlobs: true).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            )
            var changedIDs = Set<UUID>()

            if let plays {
                let applied = Set(try fetchSyncPeer(peerID: peerID)?.appliedBatchIDs ?? [])
                if !applied.contains(playsMarkerID) {
                    let merged = SyncMergeEngine.mergePlayDeltas(tracks: tracks, batch: plays, appliedBatchIDs: applied)
                    for (id, track) in merged.updatedTracks {
                        tracks[id] = track
                        changedIDs.insert(id)
                    }
                    outcome.playedTracks = merged.updatedTracks.count
                    outcome.playsAdded = merged.totalPlaysAdded
                    outcome.skipsAdded = merged.totalSkipsAdded
                    try recordAppliedSyncBatch(peerID: peerID, batchID: playsMarkerID)
                }
            }
            for update in ratingUpdates {
                guard var track = tracks[update.trackID] else { continue }
                let merged = SyncMergeEngine.mergeRating(
                    localRating: track.rating, localUpdatedAt: track.ratingUpdatedAt,
                    localOriginDeviceID: localOriginDeviceID, incoming: update
                )
                guard merged.didChange else { continue }
                track.rating = merged.rating
                track.ratingUpdatedAt = merged.updatedAt
                tracks[track.id] = track
                changedIDs.insert(track.id)
                outcome.ratingsUpdated += 1
            }
            for update in lovedUpdates {
                guard var track = tracks[update.trackID] else { continue }
                let merged = SyncMergeEngine.mergeLoved(
                    localIsLoved: track.isLoved, localUpdatedAt: track.lovedUpdatedAt,
                    localOriginDeviceID: localOriginDeviceID, incoming: update
                )
                guard merged.didChange else { continue }
                track.isLoved = merged.isLoved
                track.lovedUpdatedAt = merged.updatedAt
                tracks[track.id] = track
                changedIDs.insert(track.id)
                outcome.lovedUpdated += 1
            }
            try upsertTracks(changedIDs.compactMap { tracks[$0] }, originDeviceID: peerID, joinsTransaction: true)
            return outcome
        }
    }

    /// Merges a phone's tag edits into the songs as they are stored now and saves them in the same transaction.
    /// `contentSHA256ByID` holds the new hashes of files that were just written.
    public func applyPushedTagEdits(
        _ edits: [SyncTrackTagEdit],
        peerID: String,
        localOriginDeviceID: String,
        writePolicy: TagWritePolicy,
        contentSHA256ByID: [UUID: String] = [:]
    ) throws {
        try withTransaction {
            var tracks = Dictionary(
                try fetchTracks(ids: Array(Set(edits.map(\.trackID))), includeBlobs: true).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var historyByTrackID: [UUID: [String: Date]] = [:]
            var changedIDs = Set<UUID>()
            var recordedOrder: [UUID] = []
            var recordedInitialByID: [UUID: Track] = [:]
            var recordedUpdatedByID: [UUID: Track] = [:]
            var recordedTimestampByID: [UUID: Date] = [:]
            for edit in edits {
                guard let track = tracks[edit.trackID] else { continue }
                var history: [String: Date]
                if let cached = historyByTrackID[track.id] {
                    history = cached
                } else {
                    let loaded = (try? fetchTagEditTimes(trackID: track.id)) ?? [:]
                    historyByTrackID[track.id] = loaded
                    history = loaded
                }
                let outcome = SyncMergeEngine.mergeTagEdit(
                    local: track,
                    localOriginDeviceID: localOriginDeviceID,
                    history: history,
                    incoming: edit,
                    writePolicy: writePolicy
                )
                guard outcome.didChange else { continue }
                tracks[track.id] = outcome.mergedTrack
                changedIDs.insert(track.id)

                if recordedInitialByID[track.id] == nil {
                    recordedInitialByID[track.id] = track
                    recordedOrder.append(track.id)
                }
                let latestTimestamp = max(edit.updatedAt, recordedTimestampByID[track.id] ?? edit.updatedAt)
                recordedTimestampByID[track.id] = latestTimestamp
                var snapshotUpdated = outcome.mergedTrack
                snapshotUpdated.tagsUpdatedAt = latestTimestamp
                recordedUpdatedByID[track.id] = snapshotUpdated

                for field in outcome.appliedFields {
                    history[field] = max(edit.updatedAt, history[field] ?? edit.updatedAt)
                }
                historyByTrackID[track.id] = history
            }
            for (id, hash) in contentSHA256ByID where tracks[id] != nil {
                tracks[id]?.contentSHA256 = hash
                changedIDs.insert(id)
            }
            try upsertTracks(changedIDs.compactMap { tracks[$0] }, originDeviceID: peerID, joinsTransaction: true)
            if !recordedOrder.isEmpty {
                let txID = UUID()
                let operationName = String(localized: "iPhone Sync Tag Edit")
                var snapshots: [TagSnapshot] = []
                snapshots.reserveCapacity(recordedOrder.count)
                var latestBatchTimestamp: Date = .distantPast
                for trackID in recordedOrder {
                    guard let previous = recordedInitialByID[trackID],
                          let timestamp = recordedTimestampByID[trackID] else { continue }
                    if timestamp > latestBatchTimestamp {
                        latestBatchTimestamp = timestamp
                    }
                    snapshots.append(
                        TagSnapshot(
                            transactionID: txID,
                            trackID: previous.id,
                            filePath: previous.filePath,
                            createdAt: timestamp,
                            operationName: operationName,
                            previousTrack: previous
                        )
                    )
                }
                let tx = TagEditTransaction(
                    id: txID,
                    operationName: operationName,
                    createdAt: latestBatchTimestamp == .distantPast ? Date() : latestBatchTimestamp,
                    snapshots: snapshots,
                    writePolicyAtCommit: writePolicy,
                    modifiedFilesOnDisk: false
                )
                try saveTagTransaction(tx, updatedTracksByID: recordedUpdatedByID)
            }
        }
    }

    /// Saves songs as merged from what another device sent. `before` holds the rows they were merged with: what was played,
    /// rated or edited here since those were read is carried over, instead of being overwritten. A song that was deleted
    /// here since then stays deleted.
    public func upsertPulledTracks(_ merged: [Track], readAs before: [Track], originDeviceID: String) throws {
        try withTransaction {
            let readBefore = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let stored = Dictionary(
                try fetchTracks(ids: merged.map(\.id)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            )
            func isNewer(_ date: Date?, than others: Date?...) -> Bool {
                guard let date else { return false }
                return others.allSatisfy { date > $0 ?? .distantPast }
            }
            try upsertTracks(try merged.compactMap { incoming -> Track? in
                guard let old = readBefore[incoming.id] else { return incoming }
                guard let now = stored[incoming.id] else { return nil }
                var track = incoming
                track.playCount += max(0, now.playCount - old.playCount)
                track.skipCount += max(0, now.skipCount - old.skipCount)
                if let played = now.lastPlayed { track.lastPlayed = max(played, track.lastPlayed ?? played) }
                if now.resumePositionSeconds != old.resumePositionSeconds { track.resumePositionSeconds = now.resumePositionSeconds }
                if now.isSkippedInAutomation != old.isSkippedInAutomation { track.isSkippedInAutomation = now.isSkippedInAutomation }
                if isNewer(now.ratingUpdatedAt, than: old.ratingUpdatedAt, track.ratingUpdatedAt) {
                    track.rating = now.rating
                    track.ratingUpdatedAt = now.ratingUpdatedAt
                }
                if isNewer(now.lovedUpdatedAt, than: old.lovedUpdatedAt, track.lovedUpdatedAt) {
                    track.isLoved = now.isLoved
                    track.lovedUpdatedAt = now.lovedUpdatedAt
                }
                let localTagEditedDuringPull = now.tagsUpdatedAt != old.tagsUpdatedAt
                    && (now.tagsUpdatedAt ?? .distantPast) > (old.tagsUpdatedAt ?? .distantPast)
                if (isNewer(now.tagsUpdatedAt, than: old.tagsUpdatedAt, track.tagsUpdatedAt)
                    || (localTagEditedDuringPull && !now.userEditedFields.isEmpty)),
                   let edited = try fetchTrack(id: now.id) {
                    if !edited.userEditedFields.isEmpty {
                        track.copyUserEdits(from: edited)
                        track.userEditedFields.formUnion(edited.userEditedFields)
                    } else {
                        track.copyDescriptiveTags(from: edited)
                        track.userEditedFields = edited.userEditedFields
                    }
                    if let editedAt = edited.tagsUpdatedAt {
                        track.tagsUpdatedAt = max(editedAt, track.tagsUpdatedAt ?? editedAt)
                    }
                }
                return track
            }, originDeviceID: originDeviceID, joinsTransaction: true)
        }
    }

    /// Replaces a playlist by what `merge` makes of its stored state, in one transaction.
    public func mergeManualPlaylist<Value: Sendable>(
        id: UUID, originDeviceID: String, _ merge: @Sendable (ManualPlaylist?) throws -> (playlist: ManualPlaylist, result: Value)
    ) throws -> Value {
        try withTransaction {
            let merged = try merge(try fetchManualPlaylist(id: id))
            try upsertManualPlaylist(merged.playlist, originDeviceID: originDeviceID)
            return merged.result
        }
    }

    public func fetchManualPlaylists(ids: [UUID]) throws -> [ManualPlaylist] {
        try ids.compactMap { try fetchManualPlaylist(id: $0) }
    }

    /// Saves another device's smart playlist unless the one here is newer. Returns whether it was saved.
    /// One that was deleted here comes back with its edit. It then has to be newer than every version there was, or
    /// another phone that has a later one keeps that for good.
    public func upsertSmartPlaylistUnlessOlder(_ playlist: SmartPlaylist, originDeviceID: String) throws -> Bool {
        try withTransaction {
            var playlist = playlist
            if let stored = try fetchSmartPlaylist(id: playlist.id) {
                if playlist.dateModified < stored.dateModified { return false }
                playlist.folderID = stored.folderID // The other device does not know the folders here.
            } else {
                let stmt = try prepare("SELECT MAX(updated_at) FROM change_log WHERE entity_type = ? AND entity_id = ?;")
                defer { sqlite3_finalize(stmt) }
                Self.bindText(stmt, 1, ChangeLogEntityType.smartPlaylist.rawValue)
                Self.bindText(stmt, 2, playlist.id.uuidString)
                if sqlite3_step(stmt) == SQLITE_ROW, let last = Self.columnOptionalDate(stmt, 0) {
                    playlist.dateModified = SyncMergeEngine.nextMonotonicTimestamp(after: last, now: playlist.dateModified)
                }
            }
            try upsertSmartPlaylist(playlist, originDeviceID: originDeviceID)
            return true
        }
    }

    /// Deletes a manual playlist only if no unpushed local edit exists in `change_log` after `afterChangeLogSeq`.
    /// Immune to clock skew between Mac and iPhone because it checks local monotonic `change_log` sequence numbers.
    @discardableResult
    public func deleteManualPlaylistIfNoLocalEdits(
        id: UUID,
        afterChangeLogSeq: Int64,
        localPeerID: String = "local",
        originDeviceID: String
    ) throws -> Bool {
        try withTransaction {
            guard try !hasLocalPlaylistEdit(
                entityType: .manualPlaylist,
                id: id,
                afterChangeLogSeq: afterChangeLogSeq,
                localPeerID: localPeerID
            ) else {
                return false
            }
            try deleteManualPlaylist(id: id, originDeviceID: originDeviceID)
            return true
        }
    }

    /// Deletes a smart playlist only if no unpushed local edit exists in `change_log` after `afterChangeLogSeq`.
    @discardableResult
    public func deleteSmartPlaylistIfNoLocalEdits(
        id: UUID,
        afterChangeLogSeq: Int64,
        localPeerID: String = "local",
        originDeviceID: String
    ) throws -> Bool {
        try withTransaction {
            guard try !hasLocalPlaylistEdit(
                entityType: .smartPlaylist,
                id: id,
                afterChangeLogSeq: afterChangeLogSeq,
                localPeerID: localPeerID
            ) else {
                return false
            }
            try deleteSmartPlaylist(id: id, originDeviceID: originDeviceID)
            return true
        }
    }

    private func hasLocalPlaylistEdit(
        entityType: ChangeLogEntityType,
        id: UUID,
        afterChangeLogSeq: Int64,
        localPeerID: String
    ) throws -> Bool {
        let stmt = try prepare("""
        SELECT 1 FROM change_log
        WHERE seq > ?
          AND entity_type = ?
          AND LOWER(entity_id) = LOWER(?)
          AND origin_device_id IN ('local', ?)
          AND op != ?
        LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, afterChangeLogSeq)
        Self.bindText(stmt, 2, entityType.rawValue)
        Self.bindText(stmt, 3, id.uuidString)
        Self.bindText(stmt, 4, localPeerID)
        Self.bindText(stmt, 5, ChangeLogOperation.delete.rawValue)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private static func readSyncPeer(from stmt: OpaquePointer) -> SyncPeerRecord {
        let decoder = JSONDecoder()
        let rawBatchStrings = decodeStringArray(columnString(stmt, 5))
        let batchUUIDs = rawBatchStrings.compactMap(UUID.init(uuidString:))
        let scopeJSON = columnString(stmt, 6)
        let scope: SyncScopeConfiguration
        if let data = scopeJSON.data(using: .utf8),
           let decoded = try? decoder.decodeStored(SyncScopeConfiguration.self, from: data) {
            scope = decoded
        } else {
            scope = SyncScopeConfiguration()
        }
        return SyncPeerRecord(
            peerID: columnString(stmt, 0),
            displayName: columnString(stmt, 1),
            deviceModel: columnString(stmt, 2),
            lastInSeq: columnInt64(stmt, 3),
            lastOutSeq: columnInt64(stmt, 4),
            appliedBatchIDs: batchUUIDs,
            scope: scope,
            pairedAt: columnDate(stmt, 7),
            lastSyncAt: columnOptionalDate(stmt, 8)
        )
    }

    // MARK: - Schema v6 Saved Queues (Musicolet-Style Multi-Queue)

    public func upsertSavedQueue(_ queue: SavedQueue) throws {
        let handle = try requireHandle()
        let idsJSON = Self.encodeStringArray(queue.trackIDs.map(\.uuidString))
        let stmt = try prepare("""
        INSERT INTO saved_queues (id, name, track_ids_json, current_index, current_position_seconds, updated_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name = excluded.name,
            track_ids_json = excluded.track_ids_json,
            current_index = excluded.current_index,
            current_position_seconds = excluded.current_position_seconds,
            updated_at = \(Self.laterEditTimeSQL("saved_queues.updated_at", "excluded.updated_at"));
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, queue.id.uuidString)
        Self.bindText(stmt, 2, queue.name)
        Self.bindText(stmt, 3, idsJSON)
        sqlite3_bind_int(stmt, 4, Int32(clamping: max(0, queue.currentIndex)))
        sqlite3_bind_double(stmt, 5, max(0, queue.currentPositionSeconds))
        sqlite3_bind_double(stmt, 6, queue.updatedAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Changing a queue name must not roll back playback progress from another window.
    @discardableResult
    public func renameSavedQueue(id: UUID, to name: String) throws -> Bool {
        guard var current = try fetchSavedQueue(id: id) else { return false }
        current.name = name
        current.updatedAt = Date()
        try upsertSavedQueue(current)
        return true
    }

    /// A late playback tick may arrive after the listener has renamed or deleted a queue.
    @discardableResult
    public func updateSavedQueuePlayback(_ snapshot: SavedQueue) throws -> Bool {
        guard var current = try fetchSavedQueue(id: snapshot.id) else { return false }
        current.trackIDs = snapshot.trackIDs
        current.currentIndex = snapshot.currentIndex
        current.currentPositionSeconds = snapshot.currentPositionSeconds
        current.updatedAt = snapshot.updatedAt
        try upsertSavedQueue(current)
        return true
    }

    public func fetchSavedQueues() throws -> [SavedQueue] {
        let stmt = try prepare("""
        SELECT id, name, track_ids_json, current_index, current_position_seconds, updated_at
        FROM saved_queues
        ORDER BY updated_at DESC, name COLLATE MAC_LOCALIZED ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        var queues: [SavedQueue] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            queues.append(Self.readSavedQueue(from: stmt))
        }
        return queues
    }

    public func fetchSavedQueue(id: UUID) throws -> SavedQueue? {
        let stmt = try prepare("""
        SELECT id, name, track_ids_json, current_index, current_position_seconds, updated_at
        FROM saved_queues WHERE id = ? LIMIT 1;
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, id.uuidString)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readSavedQueue(from: stmt)
    }

    public func deleteSavedQueue(id: UUID, now: Date = Date()) throws {
        try deleteForSync(from: "saved_queues", id: id.uuidString, kind: SidecarMergeEngine.EntityKind.savedQueue,
                          columns: "updated_at, NULL, NULL", now: now)
    }

    private static func readSavedQueue(from stmt: OpaquePointer) -> SavedQueue {
        let trackIDs = decodeStringArray(columnString(stmt, 2)).compactMap(UUID.init(uuidString:))
        return SavedQueue(
            id: UUID(uuidString: columnString(stmt, 0)) ?? UUID(),
            name: columnString(stmt, 1),
            trackIDs: trackIDs,
            currentIndex: columnInt(stmt, 3),
            currentPositionSeconds: columnDouble(stmt, 4),
            updatedAt: columnDate(stmt, 5)
        )
    }

    // MARK: - On-Device Listening History & Stats

    public func insertPlayHistoryEntry(_ entry: PlayHistoryEntry) throws {
        let handle = try requireHandle()
        let stmt = try prepare("""
        INSERT INTO play_history (id, track_id, track_title, artist_display, album, played_at, duration_played_seconds, completed)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """)
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, entry.id.uuidString)
        Self.bindText(stmt, 2, entry.trackID.uuidString)
        Self.bindText(stmt, 3, entry.trackTitle)
        Self.bindText(stmt, 4, entry.artistDisplay)
        Self.bindText(stmt, 5, entry.album)
        sqlite3_bind_double(stmt, 6, entry.playedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 7, entry.durationPlayedSeconds)
        sqlite3_bind_int(stmt, 8, entry.completed ? 1 : 0)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Notes plays that came from another device in the history, for songs that exist here.
    public func insertPlayHistory(of plays: [PlayEventRecord]) throws {
        guard !plays.isEmpty else { return }
        let songs = Dictionary(try fetchTracks(ids: Array(Set(plays.map(\.trackID)))).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        try withTransaction {
            for play in plays {
                guard let song = songs[play.trackID] else { continue }
                try insertPlayHistoryEntryIfAbsent(PlayHistoryEntry(
                    trackID: song.id, trackTitle: song.displayTitle, artistDisplay: song.artistDisplay, album: song.album,
                    playedAt: play.playedAt, durationPlayedSeconds: play.durationSeconds, completed: play.completed
                ))
            }
        }
    }

    /// Atomically deduplicates a play-history entry on `(LOWER(track_id), ABS(played_at - ?) < 1.0)`:
    /// upgrades `duration_played_seconds` / `completed` if a matching row exists and incoming is higher/newly completed,
    /// returns `false` if an equal or newer duplicate already exists, or inserts cleanly and returns `true`.
    @discardableResult
    public func insertPlayHistoryEntryIfAbsent(_ entry: PlayHistoryEntry) throws -> Bool {
        let handle = try requireHandle()
        let rawPlayedAt = entry.playedAt.timeIntervalSince1970
        let playedAtSec = rawPlayedAt.isFinite ? rawPlayedAt : 0.0
        let durSec = entry.durationPlayedSeconds.isFinite ? max(0.0, entry.durationPlayedSeconds) : 0.0

        return try withTransaction {
            let checkStmt = try prepare("""
            SELECT id, duration_played_seconds, completed
            FROM play_history
            WHERE LOWER(track_id) = LOWER(?1) AND played_at > ?2 - 1.0 AND played_at < ?2 + 1.0
            LIMIT 1;
            """)
            defer { sqlite3_finalize(checkStmt) }
            Self.bindText(checkStmt, 1, entry.trackID.uuidString)
            sqlite3_bind_double(checkStmt, 2, playedAtSec)

            if sqlite3_step(checkStmt) == SQLITE_ROW {
                let existingID = Self.columnString(checkStmt, 0)
                let rawExistingDur = Self.columnDouble(checkStmt, 1)
                let existingDur = rawExistingDur.isFinite ? max(0.0, rawExistingDur) : 0.0
                let existingCompleted = Self.columnBool(checkStmt, 2)

                if durSec > existingDur + 1e-9 || (!existingCompleted && entry.completed) {
                    let updateStmt = try prepare("""
                    UPDATE play_history
                    SET duration_played_seconds = MAX(duration_played_seconds, ?),
                        completed = MAX(completed, ?)
                    WHERE id = ?;
                    """)
                    defer { sqlite3_finalize(updateStmt) }
                    sqlite3_bind_double(updateStmt, 1, durSec)
                    sqlite3_bind_int(updateStmt, 2, entry.completed ? 1 : 0)
                    Self.bindText(updateStmt, 3, existingID)
                    guard sqlite3_step(updateStmt) == SQLITE_DONE else {
                        throw SonoKeepError.databaseError(Self.errorMessage(handle))
                    }
                    return true
                }
                return false
            }

            let insertStmt = try prepare("""
            INSERT INTO play_history (id, track_id, track_title, artist_display, album, played_at, duration_played_seconds, completed)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(insertStmt) }
            Self.bindText(insertStmt, 1, entry.id.uuidString)
            Self.bindText(insertStmt, 2, entry.trackID.uuidString)
            Self.bindText(insertStmt, 3, entry.trackTitle)
            Self.bindText(insertStmt, 4, entry.artistDisplay)
            Self.bindText(insertStmt, 5, entry.album)
            sqlite3_bind_double(insertStmt, 6, playedAtSec)
            sqlite3_bind_double(insertStmt, 7, durSec)
            sqlite3_bind_int(insertStmt, 8, entry.completed ? 1 : 0)
            guard sqlite3_step(insertStmt) == SQLITE_DONE else {
                throw SonoKeepError.databaseError(Self.errorMessage(handle))
            }
            return true
        }
    }

    public func fetchPlayHistory(from startDate: Date?, to endDate: Date?, limit: Int = 500) throws -> [PlayHistoryEntry] {
        var clauses: [String] = []
        var binds: [(OpaquePointer, Int32) -> Void] = []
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
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let stmt = try prepare("""
        SELECT id, track_id, track_title, artist_display, album, played_at, duration_played_seconds, completed
        FROM play_history
        \(whereSQL)
        ORDER BY played_at DESC
        LIMIT ?;
        """)
        defer { sqlite3_finalize(stmt) }
        var idx: Int32 = 1
        for bind in binds {
            bind(stmt, idx)
            idx += 1
        }
        sqlite3_bind_int(stmt, idx, Int32(clamping: max(1, limit)))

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

    public func fetchListeningStats(from startDate: Date? = nil, to endDate: Date? = nil, topLimit: Int = 10) throws -> ListeningStatsSummary {
        var clauses = ["completed = 1"]
        var binds: [(OpaquePointer, Int32) -> Void] = []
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
        let whereSQL = "WHERE " + clauses.joined(separator: " AND ")

        // 1. Totals
        var totalPlays = 0
        var totalDuration = 0.0
        var uniqueTracks = 0
        do {
            let stmt = try prepare("""
            SELECT COUNT(*), COALESCE(SUM(duration_played_seconds), 0), COUNT(DISTINCT track_id)
            FROM play_history \(whereSQL);
            """)
            defer { sqlite3_finalize(stmt) }
            for (i, bind) in binds.enumerated() { bind(stmt, Int32(i + 1)) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                totalPlays = Self.columnInt(stmt, 0)
                totalDuration = Self.columnDouble(stmt, 1)
                uniqueTracks = Self.columnInt(stmt, 2)
            }
        }

        // 2. Top Tracks
        var topTracks: [ListeningStatsSummary.TrackPlayRank] = []
        do {
            let stmt = try prepare("""
            SELECT track_id, MAX(track_title), MAX(artist_display), COUNT(*) AS c, COALESCE(SUM(duration_played_seconds), 0)
            FROM play_history \(whereSQL)
            GROUP BY track_id
            ORDER BY c DESC, MAX(played_at) DESC
            LIMIT ?;
            """)
            defer { sqlite3_finalize(stmt) }
            for (i, bind) in binds.enumerated() { bind(stmt, Int32(i + 1)) }
            sqlite3_bind_int(stmt, Int32(binds.count + 1), Int32(clamping: max(1, topLimit)))
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let tid = UUID(uuidString: Self.columnString(stmt, 0)) else { continue }
                topTracks.append(ListeningStatsSummary.TrackPlayRank(
                    trackID: tid,
                    title: Self.columnString(stmt, 1),
                    artist: Self.columnString(stmt, 2),
                    playCount: Self.columnInt(stmt, 3),
                    totalDurationSeconds: Self.columnDouble(stmt, 4)
                ))
            }
        }

        // 3. Top Artists
        var topArtists: [ListeningStatsSummary.ArtistPlayRank] = []
        do {
            let stmt = try prepare("""
            SELECT artist_display, COUNT(*) AS c, COALESCE(SUM(duration_played_seconds), 0)
            FROM play_history \(whereSQL)
            GROUP BY artist_display
            ORDER BY c DESC, SUM(duration_played_seconds) DESC
            LIMIT ?;
            """)
            defer { sqlite3_finalize(stmt) }
            for (i, bind) in binds.enumerated() { bind(stmt, Int32(i + 1)) }
            sqlite3_bind_int(stmt, Int32(binds.count + 1), Int32(clamping: max(1, topLimit)))
            while sqlite3_step(stmt) == SQLITE_ROW {
                let artist = Self.columnString(stmt, 0)
                guard !artist.isEmpty else { continue }
                topArtists.append(ListeningStatsSummary.ArtistPlayRank(
                    artist: artist,
                    playCount: Self.columnInt(stmt, 1),
                    totalDurationSeconds: Self.columnDouble(stmt, 2)
                ))
            }
        }

        return ListeningStatsSummary(
            totalPlays: totalPlays,
            totalDurationSeconds: totalDuration,
            uniqueTrackCount: uniqueTracks,
            topTracks: topTracks,
            topArtists: topArtists
        )
    }

    // MARK: - Content SHA-256 & Sync Baseline Helpers

    public func updateTrackContentSHA256(trackID: UUID, sha256: String?) throws {
        let handle = try requireHandle()
        let stmt = try prepare("UPDATE tracks SET content_sha256 = ? WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        Self.bindOptionalText(stmt, 1, sha256)
        Self.bindText(stmt, 2, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    /// Of several copies one that is there, not one on a drive that is away. The plus keeps SQLite on the index of the hashes.
    public func fetchTrack(contentSHA256: String) throws -> Track? {
        let stmt = try prepare(
            "SELECT \(Self.trackSelectColumnsSQL) FROM tracks t WHERE t.content_sha256 = ? ORDER BY +t.is_offline LIMIT 1;"
        )
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, contentSHA256)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return Self.readTrack(from: stmt)
    }

    /// Some songs with this cover, those that are there first.
    public func fetchTracks(artworkHash: String, limit: Int) throws -> [Track] {
        let stmt = try prepare(
            "SELECT \(Self.trackSelectColumnsSQL) FROM tracks t WHERE t.artwork_hash = ? ORDER BY +t.is_offline LIMIT ?;"
        )
        defer { sqlite3_finalize(stmt) }
        Self.bindText(stmt, 1, artworkHash)
        sqlite3_bind_int64(stmt, 2, Int64(max(1, limit)))
        var tracks: [Track] = []
        while sqlite3_step(stmt) == SQLITE_ROW { tracks.append(Self.readTrack(from: stmt)) }
        return tracks
    }

    public func updatePlayCountSyncedBaseline(trackID: UUID, baseline: Int) throws {
        let handle = try requireHandle()
        let stmt = try prepare("UPDATE tracks SET play_count_synced_baseline = MAX(COALESCE(play_count_synced_baseline, 0), ?) WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(clamping: max(0, baseline)))
        Self.bindText(stmt, 2, trackID.uuidString)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SonoKeepError.databaseError(Self.errorMessage(handle))
        }
    }

    public func fetchGroupedAlbums(includeOffline: Bool = true) throws -> [GroupedAlbum] {
        let tracks = try fetchAllTracks()
        let filtered = includeOffline ? tracks : tracks.filter { !$0.isOffline }
        return AlbumGrouper.group(tracks: filtered)
    }

    /// The album that `fetchGroupedAlbums(includeOffline: false)` has under this key, or else the first one with this title.
    /// It reads only the songs of albums with such a name: the songs of one album never depend on those of another.
    public func fetchPlayableAlbum(matching albumKey: String) throws -> GroupedAlbum? {
        let title = AlbumGrouper.normalizeGroupingToken(albumKey)
        var wanted: Set<String> = [title]
        // A key is "artist|album", and both can have such a line in their names.
        let scalars = albumKey.unicodeScalars
        for index in scalars.indices where scalars[index] == "|" {
            wanted.insert(String(albumKey[scalars.index(after: index)...]))
        }

        let names = try prepare("SELECT DISTINCT album COLLATE BINARY FROM tracks WHERE is_offline = 0;")
        defer { sqlite3_finalize(names) }
        var matching: [String] = []
        while sqlite3_step(names) == SQLITE_ROW {
            let name = Self.columnString(names, 0)
            let base = AlbumGrouper.stripDiscSuffix(from: name).baseTitle
            if wanted.contains(base.isEmpty ? "unknown album" : AlbumGrouper.normalizeGroupingToken(base)) { matching.append(name) }
        }
        guard !matching.isEmpty else { return nil }

        let places = Array(repeating: "?", count: matching.count).joined(separator: ",")
        let stmt = try prepare("""
        SELECT \(Self.trackListSelectColumnsSQL) FROM tracks t
        WHERE t.is_offline = 0 AND t.album COLLATE NOCASE IN (\(places))
        ORDER BY \(Self.orderByClause(for: TrackSortSpec()));
        """)
        defer { sqlite3_finalize(stmt) }
        for (index, name) in matching.enumerated() { Self.bindText(stmt, Int32(index + 1), name) }
        var songs: [Track] = []
        while sqlite3_step(stmt) == SQLITE_ROW { songs.append(Self.readTrack(from: stmt, hasOmittedBlobs: true)) }
        let albums = AlbumGrouper.group(tracks: songs)
        return albums.first { $0.id == albumKey }
            ?? albums.first { AlbumGrouper.normalizeGroupingToken($0.title) == title }
    }

    // MARK: - SQLite-Backed Fuzzy Mobile Search (<16 ms target)

    /// Builds an in-memory `FuzzyLibrarySearchIndex` snapshot from SQLite in a single lean projection.
    public func buildFuzzySearchIndex(groupedAlbums: [GroupedAlbum]? = nil) throws -> FuzzyLibrarySearchIndex {
        let trackStmt = try prepare("""
        SELECT id, title, artist_display, album, album_artist_display, composers_json, artwork_hash, lyrics_plain, lyrics_synced_lrc
        FROM tracks;
        """)
        defer { sqlite3_finalize(trackStmt) }

        var records: [FuzzyTrackRecord] = []
        while sqlite3_step(trackStmt) == SQLITE_ROW {
            guard let id = UUID(uuidString: Self.columnString(trackStmt, 0)) else { continue }
            let plain = Self.columnOptionalString(trackStmt, 7)
            let synced = Self.columnOptionalString(trackStmt, 8)
            let lyrics = (plain?.isEmpty == false) ? plain : ((synced?.isEmpty == false) ? synced : nil)
            records.append(FuzzyTrackRecord(
                id: id,
                title: Self.columnString(trackStmt, 1),
                artist: Self.columnString(trackStmt, 2),
                album: Self.columnString(trackStmt, 3),
                albumArtist: Self.columnString(trackStmt, 4),
                composers: Self.decodeStringArray(Self.columnString(trackStmt, 5)),
                artworkHash: Self.columnOptionalString(trackStmt, 6),
                lyricsText: lyrics
            ))
        }

        var playlists: [FuzzyPlaylistRecord] = []
        let mpStmt = try prepare("SELECT id, name FROM manual_playlists;")
        defer { sqlite3_finalize(mpStmt) }
        while sqlite3_step(mpStmt) == SQLITE_ROW {
            if let id = UUID(uuidString: Self.columnString(mpStmt, 0)) {
                playlists.append(FuzzyPlaylistRecord(id: id, name: Self.columnString(mpStmt, 1), isSmart: false))
            }
        }
        let spStmt = try prepare("SELECT id, name FROM smart_playlists;")
        defer { sqlite3_finalize(spStmt) }
        while sqlite3_step(spStmt) == SQLITE_ROW {
            if let id = UUID(uuidString: Self.columnString(spStmt, 0)) {
                playlists.append(FuzzyPlaylistRecord(id: id, name: Self.columnString(spStmt, 1), isSmart: true))
            }
        }

        return FuzzyLibrarySearchIndex(tracks: records, playlists: playlists, groupedAlbums: groupedAlbums)
    }

    /// Executes a SQLite FTS5 prefix + fuzzy candidate re-ranking search across songs, albums,
    /// artists, composers, playlists, and lyrics directly against SQLite.
    public func fuzzySearch(query: String, limitPerCategory: Int = 25) throws -> FuzzyLibrarySearchResults {
        let start = CFAbsoluteTimeGetCurrent()
        let normQuery = FuzzySearchMatcher.normalize(query, stripLeadingThe: true)
        let tokens = FuzzySearchMatcher.tokenize(normQuery)
        guard !tokens.isEmpty else {
            return FuzzyLibrarySearchResults(query: query, elapsedMilliseconds: 0)
        }

        // Build broad FTS5 prefix OR match using 2-char prefixes of each query token so even 1-2 char
        // typos after the prefix recall candidates via SQLite FTS5 prefix='2 3' B-tree index in <5 ms.
        var prefixTerms: [String] = []
        for tok in tokens {
            let safe = tok.filter { $0.isLetter || $0.isNumber }
            guard !safe.isEmpty else { continue }
            if safe.count >= 2 {
                prefixTerms.append("\"\(String(safe.prefix(2)))\"*")
                if safe.count >= 4 {
                    // Also include a shifted 2-char slice if first char was mistyped (e.g. "xind" -> "in"*)
                    let shifted = String(safe.dropFirst().prefix(2))
                    if shifted.count == 2 && shifted != String(safe.prefix(2)) {
                        prefixTerms.append("\"\(shifted)\"*")
                    }
                }
            } else {
                prefixTerms.append("\"\(safe)\"*")
            }
        }
        guard !prefixTerms.isEmpty else {
            return FuzzyLibrarySearchResults(query: query, elapsedMilliseconds: 0)
        }

        let ftsMatchExpr = Array(Set(prefixTerms)).joined(separator: " OR ")

        var candidateRecords: [FuzzyTrackRecord] = []
        var seenTrackIDs = Set<UUID>()

        // 1. Metadata FTS5 candidates (capped to keep latency <16 ms at 50k tracks)
        do {
            let stmt = try prepare("""
            SELECT t.id, t.title, t.artist_display, t.album, t.album_artist_display, t.composers_json, t.artwork_hash
            FROM tracks_fts f
            JOIN tracks t ON t.rowid = f.rowid
            WHERE tracks_fts MATCH ?
            LIMIT 1200;
            """)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, ftsMatchExpr)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = UUID(uuidString: Self.columnString(stmt, 0)),
                      seenTrackIDs.insert(id).inserted else { continue }
                candidateRecords.append(FuzzyTrackRecord(
                    id: id,
                    title: Self.columnString(stmt, 1),
                    artist: Self.columnString(stmt, 2),
                    album: Self.columnString(stmt, 3),
                    albumArtist: Self.columnString(stmt, 4),
                    composers: Self.decodeStringArray(Self.columnString(stmt, 5)),
                    artworkHash: Self.columnOptionalString(stmt, 6),
                    lyricsText: nil
                ))
            }
        }

        // 2. Lyrics FTS5 candidates
        do {
            let stmt = try prepare("""
            SELECT t.id, t.title, t.artist_display, t.album, t.album_artist_display, t.composers_json, t.artwork_hash, lf.lyrics_text
            FROM tracks_lyrics_fts lf
            JOIN tracks t ON t.rowid = lf.rowid
            WHERE tracks_lyrics_fts MATCH ?
            LIMIT 300;
            """)
            defer { sqlite3_finalize(stmt) }
            Self.bindText(stmt, 1, ftsMatchExpr)
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let id = UUID(uuidString: Self.columnString(stmt, 0)) else { continue }
                let lyricText = Self.columnOptionalString(stmt, 7)
                if seenTrackIDs.insert(id).inserted {
                    candidateRecords.append(FuzzyTrackRecord(
                        id: id,
                        title: Self.columnString(stmt, 1),
                        artist: Self.columnString(stmt, 2),
                        album: Self.columnString(stmt, 3),
                        albumArtist: Self.columnString(stmt, 4),
                        composers: Self.decodeStringArray(Self.columnString(stmt, 5)),
                        artworkHash: Self.columnOptionalString(stmt, 6),
                        lyricsText: lyricText
                    ))
                } else if let idx = candidateRecords.firstIndex(where: { $0.id == id }) {
                    let prev = candidateRecords[idx]
                    candidateRecords[idx] = FuzzyTrackRecord(
                        id: prev.id,
                        title: prev.title,
                        artist: prev.artist,
                        album: prev.album,
                        albumArtist: prev.albumArtist,
                        composers: prev.composers,
                        artworkHash: prev.artworkHash,
                        lyricsText: lyricText
                    )
                }
            }
        }

        // 3. Playlists (typically small set; fetch directly)
        var playlists: [FuzzyPlaylistRecord] = []
        do {
            let mpStmt = try prepare("SELECT id, name FROM manual_playlists;")
            defer { sqlite3_finalize(mpStmt) }
            while sqlite3_step(mpStmt) == SQLITE_ROW {
                if let id = UUID(uuidString: Self.columnString(mpStmt, 0)) {
                    playlists.append(FuzzyPlaylistRecord(id: id, name: Self.columnString(mpStmt, 1), isSmart: false))
                }
            }
            let spStmt = try prepare("SELECT id, name FROM smart_playlists;")
            defer { sqlite3_finalize(spStmt) }
            while sqlite3_step(spStmt) == SQLITE_ROW {
                if let id = UUID(uuidString: Self.columnString(spStmt, 0)) {
                    playlists.append(FuzzyPlaylistRecord(id: id, name: Self.columnString(spStmt, 1), isSmart: true))
                }
            }
        }

        let miniIndex = FuzzyLibrarySearchIndex(tracks: candidateRecords, playlists: playlists)
        let ranked = miniIndex.search(query: query, limitPerCategory: limitPerCategory)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return FuzzyLibrarySearchResults(
            query: query,
            songs: ranked.songs,
            albums: ranked.albums,
            artists: ranked.artists,
            composers: ranked.composers,
            playlists: ranked.playlists,
            lyricsMatches: ranked.lyricsMatches,
            elapsedMilliseconds: elapsedMs
        )
    }
}

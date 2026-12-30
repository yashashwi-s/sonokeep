import Foundation

// MARK: - Sync Mutation Payloads

/// Idempotent play/skip count delta emitted since the peer's last synced baseline.
public struct SyncPlayCountDelta: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { trackID }
    public let trackID: UUID
    public let playCountDelta: Int
    public let skipCountDelta: Int
    public let lastPlayed: Date?

    public init(
        trackID: UUID,
        playCountDelta: Int,
        skipCountDelta: Int = 0,
        lastPlayed: Date? = nil
    ) {
        self.trackID = trackID
        self.playCountDelta = max(0, playCountDelta)
        self.skipCountDelta = max(0, skipCountDelta)
        self.lastPlayed = lastPlayed
    }
}

/// Batch of play/skip deltas keyed by a unique `batchID` so retries never double-count.
public struct SyncPlayDeltaBatch: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { batchID }
    public let batchID: UUID
    public let originDeviceID: String
    public let createdAt: Date
    public let entries: [SyncPlayCountDelta]

    public init(
        batchID: UUID = UUID(),
        originDeviceID: String,
        createdAt: Date = Date(),
        entries: [SyncPlayCountDelta]
    ) {
        self.batchID = batchID
        self.originDeviceID = originDeviceID
        self.createdAt = createdAt
        self.entries = entries
    }
}

/// Outcome of applying a `SyncPlayDeltaBatch`.
public struct PlayDeltaMergeOutcome: Sendable, Hashable {
    public let updatedTracks: [UUID: Track]
    public let appliedBatchIDs: Set<UUID>
    public let wasDuplicateBatch: Bool
    public let totalPlaysAdded: Int
    public let totalSkipsAdded: Int

    public init(
        updatedTracks: [UUID: Track],
        appliedBatchIDs: Set<UUID>,
        wasDuplicateBatch: Bool,
        totalPlaysAdded: Int,
        totalSkipsAdded: Int
    ) {
        self.updatedTracks = updatedTracks
        self.appliedBatchIDs = appliedBatchIDs
        self.wasDuplicateBatch = wasDuplicateBatch
        self.totalPlaysAdded = totalPlaysAdded
        self.totalSkipsAdded = totalSkipsAdded
    }
}

/// Last-Write-Wins rating mutation carrying a monotonic wall/HLC timestamp.
public struct SyncRatingUpdate: Codable, Sendable, Hashable {
    public let trackID: UUID
    public let rating: Int
    public let updatedAt: Date
    public let originDeviceID: String

    public init(trackID: UUID, rating: Int, updatedAt: Date, originDeviceID: String) {
        self.trackID = trackID
        self.rating = max(0, min(100, rating))
        self.updatedAt = updatedAt
        self.originDeviceID = originDeviceID
    }
}

/// Last-Write-Wins loved mutation carrying a monotonic wall/HLC timestamp.
public struct SyncLovedUpdate: Codable, Sendable, Hashable {
    public let trackID: UUID
    public let isLoved: Bool
    public let updatedAt: Date
    public let originDeviceID: String

    public init(trackID: UUID, isLoved: Bool, updatedAt: Date, originDeviceID: String) {
        self.trackID = trackID
        self.isLoved = isLoved
        self.updatedAt = updatedAt
        self.originDeviceID = originDeviceID
    }
}

/// Single playlist item entry with per-entry timestamps and deletion tombstone for conflict-free merging.
public struct SyncPlaylistEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { entryID }
    public var entryID: UUID
    public var trackID: UUID
    public var orderKey: Double
    public var addedAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public var originDeviceID: String

    public var isDeleted: Bool {
        guard let deletedAt else { return false }
        return deletedAt >= updatedAt
    }

    public var effectiveTimestamp: Date {
        if let deletedAt, deletedAt > updatedAt {
            return deletedAt
        }
        return updatedAt
    }

    public init(
        entryID: UUID = UUID(),
        trackID: UUID,
        orderKey: Double,
        addedAt: Date = Date(),
        updatedAt: Date? = nil,
        deletedAt: Date? = nil,
        originDeviceID: String = "local"
    ) {
        self.entryID = entryID
        self.trackID = trackID
        self.orderKey = orderKey
        self.addedAt = addedAt
        self.updatedAt = updatedAt ?? addedAt
        self.deletedAt = deletedAt
        self.originDeviceID = originDeviceID
    }
}

/// Mergeable playlist representation carrying entry-level timestamps and tombstones.
public struct SyncPlaylistSnapshot: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { playlistID }
    public var playlistID: UUID
    public var name: String
    public var description: String
    public var metadataUpdatedAt: Date
    public var originDeviceID: String
    public var entries: [SyncPlaylistEntry]

    public init(
        playlistID: UUID,
        name: String,
        description: String = "",
        metadataUpdatedAt: Date = Date(),
        originDeviceID: String = "local",
        entries: [SyncPlaylistEntry] = []
    ) {
        self.playlistID = playlistID
        self.name = name
        self.description = description
        self.metadataUpdatedAt = metadataUpdatedAt
        self.originDeviceID = originDeviceID
        self.entries = entries
    }

    /// Materializes live (non-tombstoned) track IDs in deterministic merged order.
    public var liveTrackIDs: [UUID] {
        entries
            .filter { !$0.isDeleted }
            .sorted { lhs, rhs in
                if lhs.orderKey != rhs.orderKey { return lhs.orderKey < rhs.orderKey }
                if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
                return lhs.entryID.uuidString < rhs.entryID.uuidString
            }
            .map(\.trackID)
    }

    /// Converts back to a standard `ManualPlaylist`.
    public func toManualPlaylist(dateCreated: Date = Date()) -> ManualPlaylist {
        ManualPlaylist(
            id: playlistID,
            name: name,
            trackIDs: liveTrackIDs,
            dateCreated: dateCreated,
            dateModified: entries.map(\.effectiveTimestamp).max().map { max($0, metadataUpdatedAt) } ?? metadataUpdatedAt,
            description: description
        )
    }
}

/// Mobile or desktop track metadata edit payload carrying `userEditedFields` and LWW timestamp.
public struct SyncTrackTagEdit: Codable, Sendable, Hashable {
    public let trackID: UUID
    public private(set) var userEditedFields: Set<String>
    public let updatedAt: Date
    public let originDeviceID: String
    /// When those of the fields were edited that are older than `updatedAt`. Without it a comment typed at 10:00 would count
    /// as typed at 12:00, only because the words were changed then. Older versions do not send it, and leave it unread.
    public var earlierFieldDates: [String: Date]?

    public var title: String?
    public var artists: [String]?
    public var album: String?
    public var albumArtists: [String]?
    public var genres: [String]?
    public var composers: [String]?
    public var year: Int?
    public var trackNumber: Int?
    public var trackTotal: Int?
    public var discNumber: Int?
    public var discTotal: Int?
    public var comment: String?
    public var grouping: String?
    public var lyricsPlain: String?
    public var lyricsSyncedLRC: String?
    public var isCompilation: Bool?
    public var customFields: [String: [String]]?
    public var work: String?
    public var movement: String?
    public var movementNumber: Int?
    public var movementTotal: Int?
    public var conductors: [String]?
    public var orchestra: String?
    public var artworkHash: String?
    public var artworkRemoved: Bool?
    public var artworkData: Data?
    public var artworkMimeType: String?
    public var artworkWidth: Int?
    public var artworkHeight: Int?

    public init(
        trackID: UUID,
        userEditedFields: Set<String>,
        updatedAt: Date,
        originDeviceID: String,
        title: String? = nil,
        artists: [String]? = nil,
        album: String? = nil,
        albumArtists: [String]? = nil,
        genres: [String]? = nil,
        composers: [String]? = nil,
        year: Int? = nil,
        trackNumber: Int? = nil,
        trackTotal: Int? = nil,
        discNumber: Int? = nil,
        discTotal: Int? = nil,
        comment: String? = nil,
        grouping: String? = nil,
        lyricsPlain: String? = nil,
        lyricsSyncedLRC: String? = nil,
        isCompilation: Bool? = nil,
        customFields: [String: [String]]? = nil,
        work: String? = nil,
        movement: String? = nil,
        movementNumber: Int? = nil,
        movementTotal: Int? = nil,
        conductors: [String]? = nil,
        orchestra: String? = nil,
        artworkHash: String? = nil,
        artworkRemoved: Bool? = nil,
        artworkData: Data? = nil,
        artworkMimeType: String? = nil,
        artworkWidth: Int? = nil,
        artworkHeight: Int? = nil
    ) {
        self.trackID = trackID
        self.userEditedFields = userEditedFields
        self.updatedAt = updatedAt
        self.originDeviceID = originDeviceID
        self.title = title
        self.artists = artists
        self.album = album
        self.albumArtists = albumArtists
        self.genres = genres
        self.composers = composers
        self.year = year
        self.trackNumber = trackNumber
        self.trackTotal = trackTotal
        self.discNumber = discNumber
        self.discTotal = discTotal
        self.comment = comment
        self.grouping = grouping
        self.lyricsPlain = lyricsPlain
        self.lyricsSyncedLRC = lyricsSyncedLRC
        self.isCompilation = isCompilation
        self.customFields = customFields
        self.work = work
        self.movement = movement
        self.movementNumber = movementNumber
        self.movementTotal = movementTotal
        self.conductors = conductors
        self.orchestra = orchestra
        self.artworkHash = artworkHash
        self.artworkRemoved = artworkRemoved
        self.artworkData = artworkData
        self.artworkMimeType = artworkMimeType
        self.artworkWidth = artworkWidth
        self.artworkHeight = artworkHeight
    }

    /// The same edit without the picture bytes. The picture's hash stays, so the Mac still knows which one is meant.
    public func removingInlineArtwork() -> SyncTrackTagEdit {
        var copy = self
        copy.artworkData = nil
        return copy
    }

    /// The same edit without its lyrics, which are then left as they are on the Mac.
    public func removingLyrics() -> SyncTrackTagEdit {
        var copy = self
        copy.userEditedFields.remove(TrackMetadataField.lyrics.rawValue)
        copy.lyricsPlain = nil
        copy.lyricsSyncedLRC = nil
        return copy
    }
}

/// Result of applying a mobile tag edit on Mac under its active `TagWritePolicy`.
public struct TagEditMergeOutcome: Sendable, Hashable {
    public let mergedTrack: Track
    public let appliedFields: Set<String>
    public let didChange: Bool
    /// `true` ONLY when `didChange == true` AND Mac's `TagWritePolicy == .canWriteTags`.
    /// Under `.neverModifyFiles` (Read-Only mode), this is always `false`.
    public let shouldWriteToAudioFile: Bool

    public init(
        mergedTrack: Track,
        appliedFields: Set<String>,
        didChange: Bool,
        shouldWriteToAudioFile: Bool
    ) {
        self.mergedTrack = mergedTrack
        self.appliedFields = appliedFields
        self.didChange = didChange
        self.shouldWriteToAudioFile = shouldWriteToAudioFile
    }
}

/// Explicit-consent deletion evaluation result.
public struct SyncDeletionDecision: Sendable, Hashable {
    /// Track IDs confirmed by explicit user consent and safe to remove.
    public let allowedToDelete: [UUID]
    /// Track IDs missing on remote that MUST NOT be deleted because user consent was not granted.
    public let protectedFromSilentDelete: [UUID]

    public init(allowedToDelete: [UUID], protectedFromSilentDelete: [UUID]) {
        self.allowedToDelete = allowedToDelete
        self.protectedFromSilentDelete = protectedFromSilentDelete
    }
}

// MARK: - Pure Deterministic Two-Way Sync Merge Engine

/// Pure, deterministic, `Sendable` two-way merge functions shared by macOS and iOS/iPadOS.
public enum SyncMergeEngine {

    /// Produces a strictly monotonic wall/HLC timestamp relative to a previous mutation timestamp.
    public static func nextMonotonicTimestamp(after previous: Date?, now: Date = Date()) -> Date {
        guard let previous else { return now }
        if now.timeIntervalSince1970 > previous.timeIntervalSince1970 {
            return now
        }
        return Date(timeIntervalSince1970: previous.timeIntervalSince1970 + 0.001)
    }

    // MARK: 1. Idempotent Play Count Delta Merge

    /// Merges a play/skip delta batch into `tracks` with strict `batchID` idempotency.
    /// Re-applying the same `batchID` is always a no-op and never double-counts plays.
    public static func mergePlayDeltas(
        tracks: [UUID: Track],
        batch: SyncPlayDeltaBatch,
        appliedBatchIDs: Set<UUID>
    ) -> PlayDeltaMergeOutcome {
        if appliedBatchIDs.contains(batch.batchID) {
            return PlayDeltaMergeOutcome(
                updatedTracks: [:],
                appliedBatchIDs: appliedBatchIDs,
                wasDuplicateBatch: true,
                totalPlaysAdded: 0,
                totalSkipsAdded: 0
            )
        }

        var updated: [UUID: Track] = [:]
        var playsAdded = 0
        var skipsAdded = 0

        for entry in batch.entries {
            guard var track = updated[entry.trackID] ?? tracks[entry.trackID] else { continue }
            let pDelta = max(0, entry.playCountDelta)
            let sDelta = max(0, entry.skipCountDelta)
            var changed = false

            if pDelta > 0 {
                track.playCount += pDelta
                playsAdded += pDelta
                changed = true
            }
            if sDelta > 0 {
                track.skipCount += sDelta
                skipsAdded += sDelta
                changed = true
            }
            if let incomingLast = entry.lastPlayed {
                if let currentLast = track.lastPlayed {
                    if incomingLast > currentLast {
                        track.lastPlayed = incomingLast
                        changed = true
                    }
                } else {
                    track.lastPlayed = incomingLast
                    changed = true
                }
            }
            if changed {
                updated[entry.trackID] = track
            }
        }

        var nextApplied = appliedBatchIDs
        nextApplied.insert(batch.batchID)

        return PlayDeltaMergeOutcome(
            updatedTracks: updated,
            appliedBatchIDs: nextApplied,
            wasDuplicateBatch: false,
            totalPlaysAdded: playsAdded,
            totalSkipsAdded: skipsAdded
        )
    }

    /// Computes pending play-count delta for a track relative to its synced baseline.
    public static func pendingPlayCountDelta(for track: Track) -> Int {
        max(0, track.playCount - track.playCountSyncedBaseline)
    }

    /// Plays, skips and ratings that were not sent yet, of songs that have been deleted on this device since. The songs are
    /// gone, but what was recorded about them is still there. `songs` are those that exist.
    public static func unsentChanges(
        ofDeletedSongsIn events: [PlayStatChangeEvent], besides songs: Set<UUID>, originDeviceID: String
    ) -> (plays: [SyncPlayCountDelta], ratings: [SyncRatingUpdate]) {
        var plays: [SyncPlayCountDelta] = [], ratings: [SyncRatingUpdate] = []
        for (id, changes) in Dictionary(grouping: events.filter { !songs.contains($0.trackID) }, by: \.trackID) {
            let played = changes.reduce(0) { $0 + max(0, $1.playCountDelta) }
            let skipped = changes.reduce(0) { $0 + max(0, $1.skipCountDelta) }
            if played + skipped > 0 {
                plays.append(SyncPlayCountDelta(
                    trackID: id, playCountDelta: played, skipCountDelta: skipped, lastPlayed: changes.compactMap(\.lastPlayed).max()
                ))
            }
            // A new rating is recorded with neither a play nor a skip.
            if let rating = changes.filter({ $0.playCountDelta == 0 && $0.skipCountDelta == 0 }).max(by: { $0.recordedAt < $1.recordedAt }) {
                ratings.append(SyncRatingUpdate(trackID: id, rating: rating.rating, updatedAt: rating.recordedAt, originDeviceID: originDeviceID))
            }
        }
        return (plays, ratings)
    }

    /// The play count and baseline of a song whose file has arrived on this device. `planned` is the row the transfer was
    /// planned with: the Mac's own when the song was not here, otherwise the outcome of `mergePulledTrack`, which already
    /// holds the plays the Mac has not heard of. `existing` is the row as it is now, with every play since.
    public static func playCounts(ofArrived planned: Track, onto existing: Track) -> (count: Int, baseline: Int) {
        // Without a baseline the count is the Mac's own, unless it is what this device has played by itself.
        let isOwnCount = planned.playCountSyncedBaseline == 0 && existing.playCountSyncedBaseline == 0
            && existing.playCount >= planned.playCount
        let macCount = planned.playCountSyncedBaseline > 0 || isOwnCount ? planned.playCountSyncedBaseline : planned.playCount
        let baseline = max(existing.playCountSyncedBaseline, macCount)
        return (baseline + pendingPlayCountDelta(for: existing), baseline)
    }

    // MARK: 2. LWW Ratings & Loved Merge

    /// Last-Write-Wins rating merge using monotonic timestamps and deterministic `originDeviceID` tie-breaking.
    public static func mergeRating(
        localRating: Int,
        localUpdatedAt: Date?,
        localOriginDeviceID: String,
        incoming: SyncRatingUpdate
    ) -> (rating: Int, updatedAt: Date, didChange: Bool) {
        let incomingClamped = max(0, min(100, incoming.rating))
        if shouldIncomingWin(
            localTimestamp: localUpdatedAt,
            localOrigin: localOriginDeviceID,
            incomingTimestamp: incoming.updatedAt,
            incomingOrigin: incoming.originDeviceID
        ) {
            let changed = (incomingClamped != localRating) || (localUpdatedAt != incoming.updatedAt)
            return (incomingClamped, incoming.updatedAt, changed)
        }
        return (localRating, localUpdatedAt ?? Date.distantPast, false)
    }

    /// Last-Write-Wins loved flag merge using monotonic timestamps and deterministic `originDeviceID` tie-breaking.
    public static func mergeLoved(
        localIsLoved: Bool,
        localUpdatedAt: Date?,
        localOriginDeviceID: String,
        incoming: SyncLovedUpdate
    ) -> (isLoved: Bool, updatedAt: Date, didChange: Bool) {
        if shouldIncomingWin(
            localTimestamp: localUpdatedAt,
            localOrigin: localOriginDeviceID,
            incomingTimestamp: incoming.updatedAt,
            incomingOrigin: incoming.originDeviceID
        ) {
            let changed = (incoming.isLoved != localIsLoved) || (localUpdatedAt != incoming.updatedAt)
            return (incoming.isLoved, incoming.updatedAt, changed)
        }
        return (localIsLoved, localUpdatedAt ?? Date.distantPast, false)
    }

    // MARK: 3. Operation/Entry-Level Playlist Merge (with Tombstones)

    /// Merges concurrent playlist edits (add, remove, reorder, rename) cleanly without silent wipes.
    ///
    /// - Entries added independently on each side both survive, unless both added the same song.
    /// - Entry updates resolve per `entryID` by latest timestamp. A removed entry stays removed: adding a song again
    ///   makes a new entry, so a later time on the other side only means that the song was moved, which already
    ///   happens when another song is put in front of it.
    /// - Reordering updates `orderKey` + `updatedAt`, preserving the latest move.
    public static func mergePlaylist(
        local: SyncPlaylistSnapshot,
        remote: SyncPlaylistSnapshot
    ) -> SyncPlaylistSnapshot {
        let incomingMetaWins = shouldIncomingWin(
            localTimestamp: local.metadataUpdatedAt,
            localOrigin: local.originDeviceID,
            incomingTimestamp: remote.metadataUpdatedAt,
            incomingOrigin: remote.originDeviceID
        )

        let mergedName = incomingMetaWins ? remote.name : local.name
        let mergedDescription = incomingMetaWins ? remote.description : local.description
        let mergedMetaUpdatedAt = incomingMetaWins ? remote.metadataUpdatedAt : local.metadataUpdatedAt
        let mergedOrigin = incomingMetaWins ? remote.originDeviceID : local.originDeviceID

        var byEntryID: [UUID: SyncPlaylistEntry] = [:]
        byEntryID.reserveCapacity(local.entries.count + remote.entries.count)

        for entry in local.entries {
            byEntryID[entry.entryID] = entry
        }
        // A song that both sides have, each with an entry the other has never seen, is the same song: added on both, or
        // taken over by a device that stopped before it had saved the entries. One entry stays, or the playlist holds it
        // twice. It is the other side's, so that a later removal here is understood there. When the song has been removed
        // there since, it goes here too.
        let remoteIDs = Set(remote.entries.map(\.entryID))
        var onlyHere = Dictionary(
            grouping: local.entries.filter { !$0.isDeleted && !remoteIDs.contains($0.entryID) }, by: \.trackID
        )
        let onlyThere = remote.entries.filter { byEntryID[$0.entryID] == nil }
        for entry in onlyThere where !entry.isDeleted {
            if let double = onlyHere[entry.trackID]?.popLast() { byEntryID[double.entryID] = nil }
        }
        // Entries made up after such a stop carry the date of the playlist, which came from the other side as well.
        let theirDates = [remote.metadataUpdatedAt] + remote.entries.flatMap { [$0.updatedAt, $0.effectiveTimestamp] }
        for entry in onlyThere where entry.isDeleted {
            guard let mine = onlyHere[entry.trackID]?.last, mine.effectiveTimestamp <= entry.effectiveTimestamp
                    || theirDates.contains(where: { abs($0.timeIntervalSince(mine.updatedAt)) < 0.000_5 }) else { continue }
            byEntryID[mine.entryID] = nil
            onlyHere[entry.trackID]?.removeLast()
        }

        // Both show the same songs in the same order, so there is nothing to decide, and the other side's order keys stay.
        // A device that stopped before it had saved the entries has made up its own, and mixing the two changes the order.
        let theirsIsDeleted = Dictionary(remote.entries.map { ($0.entryID, $0.isDeleted) }, uniquingKeysWith: { $0 || $1 })
        let isSameList = local.liveTrackIDs == remote.liveTrackIDs
            && !local.entries.contains { $0.isDeleted != theirsIsDeleted[$0.entryID, default: $0.isDeleted] }

        for remoteEntry in remote.entries {
            guard let localEntry = byEntryID[remoteEntry.entryID] else {
                byEntryID[remoteEntry.entryID] = remoteEntry
                continue
            }

            if localEntry.isDeleted != remoteEntry.isDeleted {
                var removed = localEntry.isDeleted ? localEntry : remoteEntry
                let live = localEntry.isDeleted ? remoteEntry : localEntry
                if live.effectiveTimestamp >= removed.effectiveTimestamp {
                    // Later than the move, so that an older version of the app on the other side takes it too.
                    removed.deletedAt = nextMonotonicTimestamp(after: live.effectiveTimestamp, now: removed.effectiveTimestamp)
                }
                byEntryID[remoteEntry.entryID] = removed
                continue
            }

            let remoteWins = (isSameList && !remoteEntry.isDeleted) || shouldIncomingWin(
                localTimestamp: localEntry.effectiveTimestamp,
                localOrigin: localEntry.originDeviceID,
                incomingTimestamp: remoteEntry.effectiveTimestamp,
                incomingOrigin: remoteEntry.originDeviceID
            )
            if remoteWins {
                byEntryID[remoteEntry.entryID] = remoteEntry
            } else {
                // Keep local winner, but preserve the latest tombstone timestamp if newer than previous tombstone
                byEntryID[remoteEntry.entryID] = localEntry
            }
        }

        let sortedEntries = byEntryID.values.sorted { lhs, rhs in
            if lhs.orderKey != rhs.orderKey { return lhs.orderKey < rhs.orderKey }
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
            return lhs.entryID.uuidString < rhs.entryID.uuidString
        }

        return SyncPlaylistSnapshot(
            playlistID: local.playlistID,
            name: mergedName,
            description: mergedDescription,
            metadataUpdatedAt: mergedMetaUpdatedAt,
            originDeviceID: mergedOrigin,
            entries: sortedEntries
        )
    }

    // MARK: 4. Mobile Tag Edit Merge (Respecting Mac Read-Only vs Safe Tag Writing)

    /// Per-field Last-Write-Wins stamp for full delivery-order-independent multi-peer tag merges.
    public struct SyncFieldLWWStamp: Codable, Sendable, Hashable {
        public let updatedAt: Date
        public let originDeviceID: String

        public init(updatedAt: Date, originDeviceID: String) {
            self.updatedAt = updatedAt
            self.originDeviceID = originDeviceID
        }
    }

    private static func canonicalFieldKey(_ field: TrackMetadataField) -> String {
        switch field {
        case .artist, .artists: return TrackMetadataField.artists.rawValue
        case .albumArtist, .albumArtists: return TrackMetadataField.albumArtists.rawValue
        case .genre, .genres: return TrackMetadataField.genres.rawValue
        default: return field.rawValue
        }
    }

    static func fieldKeyVariants(_ field: TrackMetadataField) -> [String] {
        switch field {
        case .artist, .artists:
            return [TrackMetadataField.artist.rawValue, TrackMetadataField.artists.rawValue]
        case .albumArtist, .albumArtists:
            return [TrackMetadataField.albumArtist.rawValue, TrackMetadataField.albumArtists.rawValue]
        case .genre, .genres:
            return [TrackMetadataField.genre.rawValue, TrackMetadataField.genres.rawValue]
        default:
            return [field.rawValue]
        }
    }

    /// Applies an incoming mobile tag edit onto `local` while respecting Mac's `TagWritePolicy`.
    /// Only fields explicitly listed in `incoming.userEditedFields` are modified.
    ///
    /// Delivery-order independence:
    /// - If `local.userEditedFields` records previously edited fields, any incoming field absent from
    ///   `local.userEditedFields` (disjoint field) is preserved even when `incoming.updatedAt < local.tagsUpdatedAt`.
    /// - Overlapping fields (and legacy tracks with `tagsUpdatedAt != nil` and empty `userEditedFields`)
    ///   resolve by monotonic Last-Write-Wins timestamp with deterministic `originDeviceID` tie-break.
    /// - `merged.userEditedFields` unions applied fields under both policies (on Mac, `SafeTagWriter`
    ///   clears disk-written fields only after file commit succeeds) and `merged.tagsUpdatedAt` never moves backward.
    public static func mergeTagEdit(
        local: Track,
        localOriginDeviceID: String,
        incoming: SyncTrackTagEdit,
        writePolicy: TagWritePolicy
    ) -> TagEditMergeOutcome {
        var ignoredStamps: [String: SyncFieldLWWStamp] = [:]
        return mergeTagEditInternal(
            local: local,
            localOriginDeviceID: localOriginDeviceID,
            fieldStamps: &ignoredStamps,
            useFieldStamps: false,
            incoming: incoming,
            writePolicy: writePolicy
        )
    }

    /// Per-field LWW variant that updates `fieldStamps` in place so arbitrary multi-peer permutations
    /// of overlapping and disjoint tag edits converge identically regardless of delivery order.
    public static func mergeTagEdit(
        local: Track,
        localOriginDeviceID: String,
        fieldStamps: inout [String: SyncFieldLWWStamp],
        incoming: SyncTrackTagEdit,
        writePolicy: TagWritePolicy
    ) -> TagEditMergeOutcome {
        mergeTagEditInternal(
            local: local,
            localOriginDeviceID: localOriginDeviceID,
            fieldStamps: &fieldStamps,
            useFieldStamps: true,
            incoming: incoming,
            writePolicy: writePolicy
        )
    }

    /// Decides for each field by itself. `history` says when the Mac last changed which field of this song, from its stored tag
    /// edits. One date for the whole song cannot decide it: a genre changed at 11:00 says nothing about a title changed on
    /// the phone at 10:00.
    public static func mergeTagEdit(
        local: Track,
        localOriginDeviceID: String,
        history: [String: Date],
        incoming: SyncTrackTagEdit,
        writePolicy: TagWritePolicy
    ) -> TagEditMergeOutcome {
        var stamps: [String: SyncFieldLWWStamp] = [:]
        for (raw, date) in history {
            guard let field = TrackMetadataField(rawValue: raw) else { continue }
            let key = canonicalFieldKey(field)
            stamps[key] = SyncFieldLWWStamp(updatedAt: max(date, stamps[key]?.updatedAt ?? date), originDeviceID: localOriginDeviceID)
        }
        // The song's own date is one of the edits in the history, so all other fields are untouched since. That is true for
        // those with a mark too: the edit was made with version 1.0, or it changed nothing.
        let isComplete = (history.values.max()).map { $0.addingTimeInterval(1) >= local.tagsUpdatedAt ?? .distantPast } ?? false
        for raw in incoming.userEditedFields {
            guard let field = TrackMetadataField(rawValue: raw), stamps[canonicalFieldKey(field)] == nil else { continue }
            if isComplete {
                stamps[canonicalFieldKey(field)] = SyncFieldLWWStamp(updatedAt: .distantPast, originDeviceID: localOriginDeviceID)
            } else if fieldKeyVariants(field).contains(where: { local.userEditedFields.contains($0) }), let date = local.tagsUpdatedAt {
                stamps[canonicalFieldKey(field)] = SyncFieldLWWStamp(updatedAt: date, originDeviceID: localOriginDeviceID)
            }
        }
        return mergeTagEdit(
            local: local, localOriginDeviceID: localOriginDeviceID, fieldStamps: &stamps, incoming: incoming, writePolicy: writePolicy
        )
    }

    /// Applies a batch of tag edits using per-field LWW stamps, yielding identical results for any
    /// permutation of `edits`.
    public static func mergeTagEdits(
        base: Track,
        baseOriginDeviceID: String,
        edits: [SyncTrackTagEdit],
        writePolicy: TagWritePolicy
    ) -> TagEditMergeOutcome {
        var current = base
        var stamps: [String: SyncFieldLWWStamp] = [:]
        if let baseTS = base.tagsUpdatedAt {
            for raw in base.userEditedFields {
                if let field = TrackMetadataField(rawValue: raw) {
                    stamps[canonicalFieldKey(field)] = SyncFieldLWWStamp(
                        updatedAt: baseTS,
                        originDeviceID: baseOriginDeviceID
                    )
                }
            }
        }
        var totalApplied = Set<String>()
        for edit in edits {
            let outcome = mergeTagEdit(
                local: current,
                localOriginDeviceID: baseOriginDeviceID,
                fieldStamps: &stamps,
                incoming: edit,
                writePolicy: writePolicy
            )
            current = outcome.mergedTrack
            totalApplied.formUnion(outcome.appliedFields)
        }
        let didChange = !totalApplied.isEmpty
        return TagEditMergeOutcome(
            mergedTrack: current,
            appliedFields: totalApplied,
            didChange: didChange,
            shouldWriteToAudioFile: didChange && writePolicy == .canWriteTags
        )
    }

    private static func mergeTagEditInternal(
        local: Track,
        localOriginDeviceID: String,
        fieldStamps: inout [String: SyncFieldLWWStamp],
        useFieldStamps: Bool,
        incoming: SyncTrackTagEdit,
        writePolicy: TagWritePolicy
    ) -> TagEditMergeOutcome {
        guard !incoming.userEditedFields.isEmpty else {
            return TagEditMergeOutcome(
                mergedTrack: local,
                appliedFields: [],
                didChange: false,
                shouldWriteToAudioFile: false
            )
        }

        var merged = local
        var applied = Set<String>()
        var acceptedAnyField = false

        for rawField in incoming.userEditedFields {
            guard let field = TrackMetadataField(rawValue: rawField) else { continue }
            let canonical = canonicalFieldKey(field)
            let variants = fieldKeyVariants(field)
            let editedAt = incoming.earlierFieldDates?[rawField] ?? incoming.updatedAt
            let trackLevelIncomingWins = shouldIncomingWin(
                localTimestamp: local.tagsUpdatedAt,
                localOrigin: localOriginDeviceID,
                incomingTimestamp: editedAt,
                incomingOrigin: incoming.originDeviceID
            )

            let fieldAllowed: Bool
            if useFieldStamps {
                if let existingStamp = fieldStamps[canonical] {
                    fieldAllowed = shouldIncomingWin(
                        localTimestamp: existingStamp.updatedAt,
                        localOrigin: existingStamp.originDeviceID,
                        incomingTimestamp: editedAt,
                        incomingOrigin: incoming.originDeviceID
                    )
                } else if local.tagsUpdatedAt != nil && local.userEditedFields.isEmpty {
                    fieldAllowed = trackLevelIncomingWins
                } else {
                    fieldAllowed = true
                }
            } else {
                let locallyEditedField = variants.contains { local.userEditedFields.contains($0) }
                if locallyEditedField {
                    fieldAllowed = trackLevelIncomingWins
                } else if local.tagsUpdatedAt != nil && local.userEditedFields.isEmpty {
                    fieldAllowed = trackLevelIncomingWins
                } else {
                    // Disjoint field not edited locally: preserve regardless of delivery order.
                    fieldAllowed = true
                }
            }

            guard fieldAllowed else { continue }
            acceptedAnyField = true
            if useFieldStamps {
                fieldStamps[canonical] = SyncFieldLWWStamp(
                    updatedAt: editedAt,
                    originDeviceID: incoming.originDeviceID
                )
            }

            switch field {
            case .title:
                if let val = incoming.title {
                    if merged.title != val {
                        merged.title = val
                        applied.insert(rawField)
                    } else {
                        merged.userEditedFields.insert(rawField)
                    }
                }
            case .artist, .artists:
                if let val = incoming.artists {
                    if merged.artists != val {
                        merged.artists = val
                        applied.insert(TrackMetadataField.artist.rawValue)
                        applied.insert(TrackMetadataField.artists.rawValue)
                    } else {
                        merged.userEditedFields.insert(TrackMetadataField.artist.rawValue)
                        merged.userEditedFields.insert(TrackMetadataField.artists.rawValue)
                    }
                }
            case .album:
                if let val = incoming.album {
                    if merged.album != val {
                        merged.album = val
                        applied.insert(rawField)
                    } else {
                        merged.userEditedFields.insert(rawField)
                    }
                }
            case .albumArtist, .albumArtists:
                if let val = incoming.albumArtists {
                    if merged.albumArtists != val {
                        merged.albumArtists = val
                        applied.insert(TrackMetadataField.albumArtist.rawValue)
                        applied.insert(TrackMetadataField.albumArtists.rawValue)
                    } else {
                        merged.userEditedFields.insert(TrackMetadataField.albumArtist.rawValue)
                        merged.userEditedFields.insert(TrackMetadataField.albumArtists.rawValue)
                    }
                }
            case .genre, .genres:
                if let val = incoming.genres {
                    if merged.genres != val {
                        merged.genres = val
                        applied.insert(TrackMetadataField.genre.rawValue)
                        applied.insert(TrackMetadataField.genres.rawValue)
                    } else {
                        merged.userEditedFields.insert(TrackMetadataField.genre.rawValue)
                        merged.userEditedFields.insert(TrackMetadataField.genres.rawValue)
                    }
                }
            case .composer:
                if let val = incoming.composers {
                    if merged.composers != val {
                        merged.composers = val
                        applied.insert(rawField)
                    } else {
                        merged.userEditedFields.insert(rawField)
                    }
                }
            case .year:
                if merged.year != incoming.year {
                    merged.year = incoming.year
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .trackNumber:
                if merged.trackNumber != incoming.trackNumber {
                    merged.trackNumber = incoming.trackNumber
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .trackTotal:
                if merged.trackTotal != incoming.trackTotal {
                    merged.trackTotal = incoming.trackTotal
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .discNumber:
                if merged.discNumber != incoming.discNumber {
                    merged.discNumber = incoming.discNumber
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .discTotal:
                if merged.discTotal != incoming.discTotal {
                    merged.discTotal = incoming.discTotal
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .comment:
                if merged.comment != incoming.comment {
                    merged.comment = incoming.comment
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .grouping:
                if merged.grouping != incoming.grouping {
                    merged.grouping = incoming.grouping
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .work:
                if merged.work != incoming.work {
                    merged.work = incoming.work
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .movement:
                if merged.movement != incoming.movement {
                    merged.movement = incoming.movement
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .movementNumber:
                if merged.movementNumber != incoming.movementNumber {
                    merged.movementNumber = incoming.movementNumber
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .movementTotal:
                if merged.movementTotal != incoming.movementTotal {
                    merged.movementTotal = incoming.movementTotal
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .conductor:
                if let val = incoming.conductors {
                    if merged.conductors != val {
                        merged.conductors = val
                        applied.insert(rawField)
                    } else {
                        merged.userEditedFields.insert(rawField)
                    }
                }
            case .orchestra:
                if merged.orchestra != incoming.orchestra {
                    merged.orchestra = incoming.orchestra
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .lyrics:
                if merged.lyricsPlain != incoming.lyricsPlain || merged.lyricsSyncedLRC != incoming.lyricsSyncedLRC {
                    merged.lyricsPlain = incoming.lyricsPlain
                    merged.lyricsSyncedLRC = incoming.lyricsSyncedLRC
                    applied.insert(rawField)
                } else {
                    merged.userEditedFields.insert(rawField)
                }
            case .isCompilation:
                if let val = incoming.isCompilation {
                    if merged.isCompilation != val {
                        merged.isCompilation = val
                        applied.insert(rawField)
                    } else {
                        merged.userEditedFields.insert(rawField)
                    }
                }
            case .artwork:
                if incoming.artworkRemoved == true {
                    if merged.artworkHash != nil || merged.hasFrontCover {
                        merged.artworkHash = nil
                        merged.artworkWidth = 0
                        merged.artworkHeight = 0
                        merged.hasFrontCover = false
                        applied.insert(rawField)
                    } else {
                        merged.userEditedFields.insert(rawField)
                    }
                } else if let hash = incoming.artworkHash, !hash.isEmpty {
                    if merged.artworkHash != hash || !merged.hasFrontCover {
                        merged.artworkHash = hash
                        merged.hasFrontCover = true
                        if let w = incoming.artworkWidth, w > 0 { merged.artworkWidth = w }
                        if let h = incoming.artworkHeight, h > 0 { merged.artworkHeight = h }
                        applied.insert(rawField)
                    } else {
                        merged.userEditedFields.insert(rawField)
                    }
                }
            case .customTags:
                if let val = incoming.customFields {
                    if merged.customFields != val {
                        merged.customFields = val
                        applied.insert(rawField)
                    } else {
                        merged.userEditedFields.insert(rawField)
                    }
                }
            default:
                break
            }
        }

        let didChange = !applied.isEmpty
        if didChange {
            merged.userEditedFields.formUnion(applied)
        }
        if acceptedAnyField {
            if let existingTS = merged.tagsUpdatedAt {
                merged.tagsUpdatedAt = max(existingTS, incoming.updatedAt)
            } else {
                merged.tagsUpdatedAt = incoming.updatedAt
            }
            merged.dateModified = max(merged.dateModified, incoming.updatedAt)
        }

        return TagEditMergeOutcome(
            mergedTrack: merged,
            appliedFields: applied,
            didChange: didChange,
            shouldWriteToAudioFile: didChange && writePolicy == .canWriteTags
        )
    }

    /// The time to store with a tag edit made here. A song keeps its time when the edit came from a phone.
    /// Without a time, an older edit of the same field on the phone would win at the next sync.
    public static func tagEditTime(_ edited: Date?, previous: Date?, now: Date = Date()) -> Date {
        if let edited, edited > previous ?? .distantPast { return edited }
        return nextMonotonicTimestamp(after: previous, now: now)
    }

    /// Whether the words or the cover were taken away on the Mac while its file still has them. The phone notes that in
    /// `hasLegacyMetadataGuard`, which it has no other use for: the Mac's own marks must not stay with the song, or the next
    /// edit on the phone would send them back as its own.
    public static func isClearedByHand(_ remote: Track) -> Bool {
        (remote.userEditedFields.contains(TrackMetadataField.lyrics.rawValue) && !remote.hasLyrics)
            || (remote.userEditedFields.contains(TrackMetadataField.artwork.rawValue) && !remote.hasFrontCover)
    }

    /// Merges a song as the Mac sent it into the phone's own row, whose changes may not have been sent yet.
    /// `hasUnsentTagEdit`: the Mac has not heard of the last edit made here, so its row cannot hold it.
    /// `earlierFieldDates`: from `fetchEarlierTagEditDates`, for a song whose edits the Mac has all heard of.
    public static func mergePulledTrack(
        local: Track, localPeerID: String, remote: Track, remoteOrigin: String, hasUnsentTagEdit: Bool = false,
        earlierFieldDates: [String: Date] = [:]
    ) -> Track {
        var merged = local

        // Rating LWW
        if let remoteRatingAt = remote.ratingUpdatedAt {
            let ratingMerge = mergeRating(
                localRating: local.rating,
                localUpdatedAt: local.ratingUpdatedAt,
                localOriginDeviceID: localPeerID,
                incoming: SyncRatingUpdate(
                    trackID: remote.id,
                    rating: remote.rating,
                    updatedAt: remoteRatingAt,
                    originDeviceID: remoteOrigin
                )
            )
            merged.rating = ratingMerge.rating
            merged.ratingUpdatedAt = ratingMerge.updatedAt
        } else if local.ratingUpdatedAt == nil {
            merged.rating = remote.rating
        }

        // Loved LWW
        if let remoteLovedAt = remote.lovedUpdatedAt {
            let lovedMerge = mergeLoved(
                localIsLoved: local.isLoved,
                localUpdatedAt: local.lovedUpdatedAt,
                localOriginDeviceID: localPeerID,
                incoming: SyncLovedUpdate(
                    trackID: remote.id,
                    isLoved: remote.isLoved,
                    updatedAt: remoteLovedAt,
                    originDeviceID: remoteOrigin
                )
            )
            merged.isLoved = lovedMerge.isLoved
            merged.lovedUpdatedAt = lovedMerge.updatedAt
        } else if local.lovedUpdatedAt == nil {
            merged.isLoved = remote.isLoved
        }

        // Play count delta reconciliation (preserve any un-pushed local plays)
        let pendingLocalPlays = pendingPlayCountDelta(for: local)
        let remoteIncrease = max(0, remote.playCount - local.playCountSyncedBaseline)
        if remoteIncrease > 0 {
            merged.playCount = max(remote.playCount, local.playCountSyncedBaseline + remoteIncrease) + pendingLocalPlays
            merged.playCountSyncedBaseline = local.playCountSyncedBaseline + remoteIncrease
        }
        merged.skipCount = max(local.skipCount, remote.skipCount)
        if let remoteLast = remote.lastPlayed {
            if let localLast = local.lastPlayed {
                merged.lastPlayed = max(localLast, remoteLast)
            } else {
                merged.lastPlayed = remoteLast
            }
        }

        // Tag metadata LWW (keeping local filePath & mobile audio copy properties intact).
        // When local pending edits exist (`!userEditedFields.isEmpty`), compare explicit `tagsUpdatedAt` ONLY —
        // never let a Mac file-rescan `dateModified` bump overwrite unsynced phone tag edits (M6).
        let localTagTime = local.tagsUpdatedAt
        let shouldTakeRemoteTags: Bool
        if local.userEditedFields.isEmpty {
            shouldTakeRemoteTags = true
        } else if let remoteTagTime = remote.tagsUpdatedAt {
            // The same time means the Mac has this phone's edit already, and its row then also holds the Mac's own later
            // edits. Dates lose their last digits on the way, so the times are compared to half a millisecond.
            shouldTakeRemoteTags = localTagTime.map { remoteTagTime.timeIntervalSince($0) > -0.000_5 } ?? true
        } else {
            shouldTakeRemoteTags = false
        }

        if shouldTakeRemoteTags {
            merged.copyDescriptiveTags(from: remote)
            merged.tagsUpdatedAt = remote.tagsUpdatedAt ?? local.tagsUpdatedAt
            // Without the lost digits the same edit looks newer on the phone once the file has arrived, and the Mac's
            // tags would be put back there for good.
            if !local.userEditedFields.isEmpty, let mine = localTagTime, let theirs = remote.tagsUpdatedAt {
                merged.tagsUpdatedAt = max(mine, theirs)
            }
            merged.dateModified = max(local.dateModified, remote.dateModified)
            merged.userEditedFields = []
            if hasUnsentTagEdit {
                // The Mac's date belongs to another field. What was typed here stays and goes to the Mac with the next sync.
                var mine = local
                mine.userEditedFields.subtract(remote.userEditedFields)
                merged.copyUserEdits(from: mine)
                merged.userEditedFields = mine.userEditedFields
            }
        } else {
            // The last edit here can be of another field, or one that changed nothing on the Mac. A field the Mac has edited
            // later than this device is the Mac's.
            var mine = local
            if let remoteTagTime = remote.tagsUpdatedAt {
                mine.userEditedFields.subtract(earlierFieldDates.filter { $0.value < remoteTagTime }.keys)
            }
            merged.copyDescriptiveTags(from: remote)
            merged.copyUserEdits(from: mine)
            merged.userEditedFields = mine.userEditedFields
            merged.tagsUpdatedAt = local.tagsUpdatedAt
            merged.dateModified = max(local.dateModified, remote.dateModified)
        }
        merged.hasLegacyMetadataGuard = isClearedByHand(remote)

        // When both file hashes are known and differ, local ReplayGain measurements belong to the
        // replaced audio file and must not survive onto the new content (e.g. after Permanent Gain).
        let fileContentChanged: Bool = {
            guard let localSHA = local.contentSHA256, !localSHA.isEmpty,
                  let remoteSHA = remote.contentSHA256, !remoteSHA.isEmpty else {
                return false
            }
            return localSHA != remoteSHA
        }()
        if fileContentChanged {
            merged.replayGainTrackDb = remote.replayGainTrackDb
            merged.replayGainTrackPeak = remote.replayGainTrackPeak
            merged.replayGainAlbumDb = remote.replayGainAlbumDb
            merged.replayGainAlbumPeak = remote.replayGainAlbumPeak
        } else {
            merged.replayGainTrackDb = remote.replayGainTrackDb ?? local.replayGainTrackDb
            merged.replayGainTrackPeak = remote.replayGainTrackPeak ?? local.replayGainTrackPeak
            merged.replayGainAlbumDb = remote.replayGainAlbumDb ?? local.replayGainAlbumDb
            merged.replayGainAlbumPeak = remote.replayGainAlbumPeak ?? local.replayGainAlbumPeak
        }

        if let remoteSHA = remote.contentSHA256, !remoteSHA.isEmpty {
            merged.contentSHA256 = remoteSHA
        }

        return merged
    }

    // MARK: 5. Explicit-Consent Deletion Policy (Zero Silent Deletes)

    /// Evaluates candidate deletions strictly under explicit-consent rules:
    /// no track is ever deleted unless explicitly listed in `explicitlyConsentedDeletions`.
    public static func evaluateDeletions(
        localTrackIDs: Set<UUID>,
        remotePresentTrackIDs: Set<UUID>,
        explicitlyConsentedDeletions: Set<UUID>
    ) -> SyncDeletionDecision {
        let missingOnRemote = localTrackIDs.subtracting(remotePresentTrackIDs)
        var allowed: [UUID] = []
        var protected: [UUID] = []

        for id in missingOnRemote {
            if explicitlyConsentedDeletions.contains(id) {
                allowed.append(id)
            } else {
                protected.append(id)
            }
        }

        allowed.sort { $0.uuidString < $1.uuidString }
        protected.sort { $0.uuidString < $1.uuidString }

        return SyncDeletionDecision(
            allowedToDelete: allowed,
            protectedFromSilentDelete: protected
        )
    }

    // MARK: - Deterministic Timestamp Comparison

    internal static func shouldIncomingWin(
        localTimestamp: Date?,
        localOrigin: String,
        incomingTimestamp: Date,
        incomingOrigin: String
    ) -> Bool {
        guard let localTimestamp else { return true }
        let lhs = incomingTimestamp.timeIntervalSince1970
        let rhs = localTimestamp.timeIntervalSince1970
        if lhs > rhs { return true }
        if lhs < rhs { return false }
        return incomingOrigin > localOrigin
    }
}

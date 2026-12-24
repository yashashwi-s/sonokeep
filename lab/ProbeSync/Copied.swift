import SQLite3
import Foundation
@testable import SonoKeepCore
extension SyncPlaylistSnapshot {
    func reconciled(with playlist: ManualPlaylist, originDeviceID editorID: String) -> SyncPlaylistSnapshot {
        guard liveTrackIDs != playlist.trackIDs
                || name != playlist.name
                || description != playlist.description else {
            return self
        }
        let editedAt = playlist.dateModified
        let live = entries.filter { !$0.isDeleted }.sorted { lhs, rhs in
            if lhs.orderKey != rhs.orderKey { return lhs.orderKey < rhs.orderKey }
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
            return lhs.entryID.uuidString < rhs.entryID.uuidString
        }
        var unmatched: [UUID: [SyncPlaylistEntry]] = [:]
        for entry in live.reversed() {
            unmatched[entry.trackID, default: []].append(entry)
        }

        var next = entries.filter(\.isDeleted)
        var lastOrderKey = 0.0
        for trackID in playlist.trackIDs {
            if var entry = unmatched[trackID]?.popLast() {
                if entry.orderKey <= lastOrderKey {
                    entry.orderKey = lastOrderKey + 1000.0
                    entry.updatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: entry.effectiveTimestamp, now: editedAt)
                    entry.originDeviceID = editorID
                }
                lastOrderKey = entry.orderKey
                next.append(entry)
            } else {
                lastOrderKey += 1000.0
                next.append(SyncPlaylistEntry(
                    trackID: trackID,
                    orderKey: lastOrderKey,
                    addedAt: editedAt,
                    originDeviceID: editorID
                ))
            }
        }
        for var removed in unmatched.values.joined() {
            removed.deletedAt = SyncMergeEngine.nextMonotonicTimestamp(after: removed.effectiveTimestamp, now: editedAt)
            removed.originDeviceID = editorID
            next.append(removed)
        }

        return SyncPlaylistSnapshot(
            playlistID: playlistID,
            name: playlist.name,
            description: playlist.description,
            metadataUpdatedAt: SyncMergeEngine.nextMonotonicTimestamp(after: metadataUpdatedAt, now: editedAt),
            originDeviceID: editorID,
            entries: next
        )
    }
}
enum Phone {
    static func mergeRemoteTrackIntoLocal(
        local: Track, remote: Track, remoteOrigin: String, localPeerID: String
    ) -> Track {
        var merged = local

        // Rating LWW
        if let remoteRatingAt = remote.ratingUpdatedAt {
            let ratingMerge = SyncMergeEngine.mergeRating(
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
            let lovedMerge = SyncMergeEngine.mergeLoved(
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
        let pendingLocalPlays = SyncMergeEngine.pendingPlayCountDelta(for: local)
        let remoteIncrease = max(0, remote.playCount - local.playCountSyncedBaseline)
        if remoteIncrease > 0 {
            merged.playCount = max(remote.playCount, local.playCountSyncedBaseline + remoteIncrease) + pendingLocalPlays
            merged.playCountSyncedBaseline = local.playCountSyncedBaseline + remoteIncrease
        }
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
            shouldTakeRemoteTags = (localTagTime == nil)
                || remoteTagTime > (localTagTime ?? .distantPast)
                || (remoteTagTime == localTagTime && remoteOrigin > localPeerID)
        } else {
            shouldTakeRemoteTags = false
        }

        if shouldTakeRemoteTags {
            merged.copyDescriptiveTags(from: remote)
            merged.replayGainTrackDb = remote.replayGainTrackDb ?? local.replayGainTrackDb
            merged.replayGainTrackPeak = remote.replayGainTrackPeak ?? local.replayGainTrackPeak
            merged.replayGainAlbumDb = remote.replayGainAlbumDb ?? local.replayGainAlbumDb
            merged.replayGainAlbumPeak = remote.replayGainAlbumPeak ?? local.replayGainAlbumPeak
            merged.tagsUpdatedAt = remote.tagsUpdatedAt ?? local.tagsUpdatedAt
            merged.dateModified = max(local.dateModified, remote.dateModified)
            merged.userEditedFields = []
        }

        if let remoteSHA = remote.contentSHA256, !remoteSHA.isEmpty {
            merged.contentSHA256 = remoteSHA
        }

        return merged
    }
}
extension LibraryDatabase { func execBackup(to p: String) throws { let s = try prepare("VACUUM INTO \u{27}\(p)\u{27};"); defer { sqlite3_finalize(s) }; _ = sqlite3_step(s) } }

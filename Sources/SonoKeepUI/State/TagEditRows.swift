import Foundation
import SonoKeepCore
import SonoKeepMetadata

/// The rows to save for one tag edit and the snapshots for its undo. Pure calculation, so that an edit of very many songs
/// can be worked out away from the main thread.
struct TagEditRows: Sendable {
    let updatedTracks: [Track]
    let previousTracksByID: [UUID: Track]
    let snapshots: [TagSnapshot]
    let artworkEdits: [UUID: EmbeddedArtworkEdit]
    /// Tags each written file held before this commit.
    let fileTagsBeforeWrite: [UUID: Track]
    let fileStampsAfterWrite: [UUID: (fileSize: Int64, dateModified: Date)]

    struct Result: Sendable {
        let tracks: [Track]
        let tracksByID: [UUID: Track]
        let snapshots: [TagSnapshot]
    }

    /// The pictures this edit takes away or puts in, or nil when no song gets another cover.
    static func artworkHashes(changedFrom previous: [UUID: Track], to updated: [Track]) -> Set<String>? {
        var hashes: Set<String> = []
        var didChange = false
        for track in updated {
            let prev = previous[track.id]
            guard prev?.artworkHash != track.artworkHash || prev?.hasFrontCover != track.hasFrontCover else { continue }
            didChange = true
            for hash in [prev?.artworkHash, track.artworkHash].compactMap({ $0 }) where !hash.isEmpty { hashes.insert(hash) }
        }
        return didChange ? hashes : nil
    }

    /// The undo snapshots of an edit that only the library keeps.
    static func librarySnapshots(
        of updated: [Track], previous: [UUID: Track], transactionID: UUID, operationName: String
    ) -> [TagSnapshot] {
        let cueName = "\(operationName) (\(String(localized: "CUE Library Only")))"
        let name = "\(operationName) (\(String(localized: "Library Only")))"
        return updated.compactMap { track in
            previous[track.id].map { prev in
                TagSnapshot(
                    transactionID: transactionID,
                    trackID: track.id,
                    filePath: track.filePath,
                    operationName: track.cueSheetPath != nil || track.cueTrackNumber != nil ? cueName : name,
                    previousTrack: prev
                )
            }
        }
    }

    /// `rowsNow` are the rows as the library has them by now, or nil when nothing can have happened meanwhile.
    ///
    /// Update `userEditedFields` & `hasLegacyMetadataGuard` cleanly per track:
    /// - Tracks written to disk in Safe Tag Writing mode clear written fields and `hasLegacyMetadataGuard`
    ///   (preserving `"artwork"` unless the front cover was written, since a library-only cover is still not in the file).
    ///   Only changed fields are written, so earlier library-only values that are still not in the file stay protected.
    /// - Library-only edits (read-only mode, CUE sub-tracks, or unwritten tracks) record exact changed fields
    ///   into `userEditedFields` so rescans and folder-watcher events preserve them.
    func result(rowsNow: [Track]?) -> Result {
        var snapshots = snapshots
        let rowsNowByID = Dictionary((rowsNow ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tracks: [Track] = updatedTracks.compactMap { rawUpdated in
            var track = rawUpdated
            let prev = previousTracksByID[track.id]
            // Removed from the library meanwhile: saving it would bring it back, without its playlists.
            if rowsNow != nil, prev != nil, rowsNowByID[track.id] == nil { return nil }
            // The file gets the new year in its release date, and so does the row.
            if let prev { track = SafeTagWriter.reconcilingReleaseDateWithEditedYear(track, previous: prev) }
            // Rows in memory do not carry the time of the latest rating.
            track.ratingUpdatedAt = [track.ratingUpdatedAt, prev?.ratingUpdatedAt].compactMap { $0 }.max()
            track.lovedUpdatedAt = [track.lovedUpdatedAt, prev?.lovedUpdatedAt].compactMap { $0 }.max()
            // Without a new time, an older rating on the phone would replace this one at the next sync.
            if let prev, prev.rating != track.rating { track.ratingUpdatedAt = Date() }
            if let prev, prev.isLoved != track.isLoved { track.lovedUpdatedAt = Date() }
            if let stamp = fileStampsAfterWrite[track.id] {
                // The next scan then knows that it has already read this file.
                track.fileSize = stamp.fileSize
                track.dateModified = stamp.dateModified
            }
            if let fileTags = fileTagsBeforeWrite[track.id] {
                var remainingEdited = (prev?.userEditedFields ?? []).union(track.userEditedFields)
                var libraryOnly: Set<String> = []
                if let prev {
                    let written = SafeTagWriter.overlayDiff(base: prev, updated: track, onto: fileTags)
                    var row = track
                    if row.hasLyricsFlag == true, row.lyricsPlain == nil, row.lyricsSyncedLRC == nil {
                        row.lyricsPlain = prev.lyricsPlain
                        row.lyricsSyncedLRC = prev.lyricsSyncedLRC
                    }
                    libraryOnly = Track.diffEditableFields(from: written, to: row)
                        .intersection(TrackMetadataField.nonArtworkRawValues)
                    if prev.hasLegacyMetadataGuard {
                        // The guard protected every differing field without naming it.
                        remainingEdited.formUnion(libraryOnly.subtracting([TrackMetadataField.albumType.rawValue]))
                    }
                }
                remainingEdited.subtract(TrackMetadataField.nonArtworkRawValues.subtracting(libraryOnly))
                if artworkEdits[track.id]?.kind == .frontCover {
                    remainingEdited.remove(TrackMetadataField.artwork.rawValue)
                }
                track.userEditedFields = remainingEdited
                track.hasLegacyMetadataGuard = false
                // Invalidate cached whole-file sync hash because file bytes changed on disk
                track.contentSHA256 = nil
            } else {
                var edited = (prev?.userEditedFields ?? []).union(track.userEditedFields)
                if let prev {
                    edited.formUnion(Track.diffEditableFields(from: prev, to: track))
                    track.hasLegacyMetadataGuard = prev.hasLegacyMetadataGuard
                }
                if artworkEdits[track.id] != nil {
                    edited.insert(TrackMetadataField.artwork.rawValue)
                }
                track.userEditedFields = edited
            }
            if let prev, let now = rowsNowByID[track.id] {
                track.keepWhatHappenedMeanwhile(since: prev, now: now)
                // Another tag edit was finished while this one was still writing. It is the later one and stays.
                let others = Track.diffEditableFields(from: prev, to: now)
                if !others.isEmpty {
                    let marks = track.userEditedFields
                    track = AppState.applyingTagChange(from: prev, to: now, onto: track)
                    track.userEditedFields = marks.union(now.userEditedFields.intersection(others))
                }
            }
            if let prev, !Track.diffEditableFields(from: prev, to: track).isEmpty {
                track.tagsUpdatedAt = AppState.timeOfTagEdit(track.tagsUpdatedAt, previous: prev.tagsUpdatedAt)
            }
            return track
        }
        let tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The undo compares these with the new rows, so what happened meanwhile must not look like a part of this edit.
        for index in snapshots.indices {
            let id = snapshots[index].trackID
            if let prev = previousTracksByID[id], let now = rowsNowByID[id] {
                if !Track.diffEditableFields(from: prev, to: now).isEmpty {
                    let marks = snapshots[index].previousTrack.userEditedFields
                    snapshots[index].previousTrack = AppState.applyingTagChange(from: prev, to: now, onto: snapshots[index].previousTrack)
                    snapshots[index].previousTrack.userEditedFields = marks
                }
                snapshots[index].previousTrack.takeOverWhatHappened(since: prev, now: now)
            }
        }
        return Result(tracks: tracks, tracksByID: tracksByID, snapshots: snapshots)
    }
}

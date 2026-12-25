import Foundation

/// Shared, deterministic conflict resolver, scope filter, play-event deduplicator, and frame paginator
/// for SKS3 collector sidecar bundles exchanged between Mac and iOS/iPadOS peers.
public enum SidecarMergeEngine: Sendable {

    /// Canonical tombstone `entityKind` identifiers.
    public enum EntityKind {
        public static let marginalia = "marginalia"
        public static let albumNote = "album_note"
        public static let physicalEdition = "physical_edition"
        public static let physicalEditionLink = "physical_edition_link"
        public static let bookmark = "bookmark"
        public static let practiceLoop = "practice_loop"
        public static let savedQueue = "saved_queue"
        public static let hearingDose = "hearing_dose"
    }

    /// Normalizes equivalent entity-kind spellings across peers into one canonical kind identifier.
    public static func canonicalEntityKind(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "marginalia", "track_marginalia", "trackmarginalia":
            return EntityKind.marginalia
        case "album_note", "albumnote", "album_notes", "albumnotes":
            return EntityKind.albumNote
        case "physical_edition", "physicaledition", "physical_editions", "physicaleditions":
            return EntityKind.physicalEdition
        case "physical_edition_link", "physicaleditionlink", "physical_edition_links", "physicaleditionlinks":
            return EntityKind.physicalEditionLink
        case "bookmark", "track_bookmark", "trackbookmark", "bookmarks", "track_bookmarks", "trackbookmarks":
            return EntityKind.bookmark
        case "practice_loop", "practiceloop", "track_practice_loop", "trackpracticeloop", "practice_loops", "track_practice_loops":
            return EntityKind.practiceLoop
        case "saved_queue", "savedqueue", "saved_queues", "savedqueues":
            return EntityKind.savedQueue
        case "hearing_dose", "hearingdose", "hearing_dose_daily", "hearingdosedaily", "hearing_dose_record", "hearingdoserecord":
            return EntityKind.hearingDose
        default:
            return trimmed
        }
    }

    /// Safely converts a floating-point value to `Int64` by guarding against `NaN`/`±Inf` and clamping to `[min, max]`.
    public static func safeInt64(_ value: Double, min lower: Double = -1e15, max upper: Double = 1e15) -> Int64 {
        guard value.isFinite else {
            return Int64(Swift.min(upper, Swift.max(lower, 0.0)))
        }
        let rounded = value.rounded()
        guard rounded.isFinite else {
            return Int64(Swift.min(upper, Swift.max(lower, 0.0)))
        }
        return Int64(Swift.min(upper, Swift.max(lower, rounded)))
    }

    /// Safely converts a floating-point value to `Int` by guarding against `NaN`/`±Inf` and clamping to `[min, max]`.
    public static func safeInt(_ value: Double, min lower: Double = 0, max upper: Double = 1e14) -> Int {
        guard value.isFinite else {
            return Int(Swift.min(upper, Swift.max(lower, 0.0)))
        }
        let rounded = value.rounded()
        guard rounded.isFinite else {
            return Int(Swift.min(upper, Swift.max(lower, 0.0)))
        }
        return Int(Swift.min(upper, Swift.max(lower, rounded)))
    }

    /// Canonical deduplication key for a play event: `"trackUUID|roundedEpochSec"` (omits duration so
    /// subsequent duration updates merge into the same play event instead of creating duplicates).
    public static func playEventDeduplicationKey(for event: PlayEventRecord) -> String {
        let epochSec = safeInt64(event.playedAt.timeIntervalSince1970)
        return "\(event.trackID.uuidString.uppercased())|\(epochSec)"
    }

    /// Computes canonical lowercased entity IDs of rows in `bundle` belonging to `allowedTrackIDs` / `allowedAlbumKeys`,
    /// grouped by canonical `EntityKind` (`marginalia`, `bookmark`, `practiceLoop`, `physicalEdition`,
    /// `physicalEditionLink`, `albumNote`).
    public static func allowedEntityIDsByKind(
        from bundle: SKS3SidecarBundle,
        allowedTrackIDs: Set<UUID>?,
        allowedAlbumKeys: Set<String>?
    ) -> [String: Set<String>] {
        let normalizedAlbumKeys: Set<String>? = allowedAlbumKeys.map { keys in
            Set(keys.map { normalizeAlbumKey($0) })
        }
        let isScoped = (allowedTrackIDs != nil || normalizedAlbumKeys != nil)

        var result: [String: Set<String>] = [:]

        let allowedMarginalia = allowedTrackIDs.map { allowed in
            bundle.marginalia.filter { allowed.contains($0.trackID) }
        } ?? bundle.marginalia
        if !allowedMarginalia.isEmpty {
            result[EntityKind.marginalia] = Set(allowedMarginalia.map { normalizeEntityID($0.id.uuidString) })
        }

        let allowedBookmarks = allowedTrackIDs.map { allowed in
            bundle.bookmarks.filter { allowed.contains($0.trackID) }
        } ?? bundle.bookmarks
        if !allowedBookmarks.isEmpty {
            result[EntityKind.bookmark] = Set(allowedBookmarks.map { normalizeEntityID($0.id.uuidString) })
        }

        let allowedLoops = allowedTrackIDs.map { allowed in
            bundle.practiceLoops.filter { allowed.contains($0.trackID) }
        } ?? bundle.practiceLoops
        if !allowedLoops.isEmpty {
            result[EntityKind.practiceLoop] = Set(allowedLoops.map { normalizeEntityID($0.id.uuidString) })
        }

        let allowedLinks = allowedTrackIDs.map { allowed in
            bundle.physicalEditionLinks.filter { allowed.contains($0.trackID) }
        } ?? bundle.physicalEditionLinks
        if !allowedLinks.isEmpty {
            result[EntityKind.physicalEditionLink] = Set(allowedLinks.map { normalizeEntityID($0.id) })
        }
        let referencedEditionIDs = Set(allowedLinks.map(\.editionID))

        let allowedNotes: [AlbumNoteRecord]
        let allowedEditions: [PhysicalEdition]
        if isScoped {
            if let normalizedAlbumKeys {
                allowedNotes = bundle.albumNotes.filter {
                    normalizedAlbumKeys.contains(normalizeAlbumKey($0.albumKey))
                }
            } else {
                allowedNotes = []
            }
            allowedEditions = bundle.physicalEditions.filter { edition in
                if referencedEditionIDs.contains(edition.id) {
                    return true
                }
                if let normalizedAlbumKeys,
                   let albumKey = edition.albumKey,
                   normalizedAlbumKeys.contains(normalizeAlbumKey(albumKey)) {
                    return true
                }
                return false
            }
        } else {
            allowedNotes = bundle.albumNotes
            allowedEditions = bundle.physicalEditions
        }

        if !allowedNotes.isEmpty {
            result[EntityKind.albumNote] = Set(allowedNotes.map { normalizeEntityID($0.albumKey) })
        }
        if !allowedEditions.isEmpty {
            result[EntityKind.physicalEdition] = Set(allowedEditions.map { normalizeEntityID($0.id.uuidString) })
        }

        return result
    }

    /// Filters a sidecar bundle strictly to a peer's authorized sync scope.
    ///
    /// When `allowedTrackIDs != nil` or `allowedAlbumKeys != nil` (scoped peer):
    /// - `playEvents`, `bookmarks`, `practiceLoops`, `marginalia`, and `physicalEditionLinks` are filtered strictly to `allowedTrackIDs`.
    /// - `albumNotes` and `physicalEditions` are filtered to `allowedAlbumKeys` or editions referenced by remaining `physicalEditionLinks`.
    /// - Library-wide `savedQueues` and `hearingDoseRecords` are excluded unless `includeLibraryWideRecords == true`.
    /// - Tombstones are strictly scope-checked per entity kind (unknown or out-of-scope tombstones are NEVER allowed through).
    public static func filter(
        bundle: SKS3SidecarBundle,
        allowedTrackIDs: Set<UUID>?,
        allowedAlbumKeys: Set<String>?,
        includeLibraryWideRecords: Bool,
        allowedEntityIDsByKind: [String: Set<String>] = [:]
    ) -> SKS3SidecarBundle {
        let normalizedAlbumKeys: Set<String>? = allowedAlbumKeys.map { keys in
            Set(keys.map { normalizeAlbumKey($0) })
        }
        var normalizedAllowedIDsByKind: [String: Set<String>] = [:]
        if !allowedEntityIDsByKind.isEmpty {
            for (rawKind, ids) in allowedEntityIDsByKind {
                let kind = canonicalEntityKind(rawKind)
                normalizedAllowedIDsByKind[kind, default: []].formUnion(ids.map { normalizeEntityID($0) })
            }
        }

        let filteredPlayEvents: [PlayEventRecord]
        let filteredBookmarks: [TrackBookmark]
        let filteredLoops: [TrackPracticeLoop]
        let filteredMarginalia: [TrackMarginalia]
        let filteredLinks: [PhysicalEditionLink]

        if let allowedTrackIDs {
            filteredPlayEvents = bundle.playEvents.filter { allowedTrackIDs.contains($0.trackID) }
            filteredBookmarks = bundle.bookmarks.filter { allowedTrackIDs.contains($0.trackID) }
            filteredLoops = bundle.practiceLoops.filter { allowedTrackIDs.contains($0.trackID) }
            filteredMarginalia = bundle.marginalia.filter { allowedTrackIDs.contains($0.trackID) }
            filteredLinks = bundle.physicalEditionLinks.filter { allowedTrackIDs.contains($0.trackID) }
        } else {
            filteredPlayEvents = bundle.playEvents
            filteredBookmarks = bundle.bookmarks
            filteredLoops = bundle.practiceLoops
            filteredMarginalia = bundle.marginalia
            filteredLinks = bundle.physicalEditionLinks
        }

        let isScoped = (allowedTrackIDs != nil || normalizedAlbumKeys != nil)
        let referencedEditionIDs = Set(filteredLinks.map(\.editionID))

        let filteredAlbumNotes: [AlbumNoteRecord]
        let filteredEditions: [PhysicalEdition]
        if isScoped {
            if let normalizedAlbumKeys {
                filteredAlbumNotes = bundle.albumNotes.filter {
                    normalizedAlbumKeys.contains(normalizeAlbumKey($0.albumKey))
                }
            } else {
                filteredAlbumNotes = []
            }
            filteredEditions = bundle.physicalEditions.filter { edition in
                if referencedEditionIDs.contains(edition.id) {
                    return true
                }
                if let normalizedAlbumKeys,
                   let albumKey = edition.albumKey,
                   normalizedAlbumKeys.contains(normalizeAlbumKey(albumKey)) {
                    return true
                }
                return false
            }
        } else {
            filteredAlbumNotes = bundle.albumNotes
            filteredEditions = bundle.physicalEditions
        }

        let filteredSavedQueues = includeLibraryWideRecords ? bundle.savedQueues : []
        let filteredHearingDose = includeLibraryWideRecords ? bundle.hearingDoseRecords : []

        let filteredTombstones = bundle.tombstones.filter { tombstone in
            let kind = canonicalEntityKind(tombstone.entityKind)
            if kind == EntityKind.savedQueue || kind == EntityKind.hearingDose {
                return includeLibraryWideRecords
            }
            guard isScoped else {
                return true
            }
            let normID = normalizeEntityID(tombstone.entityID)
            switch kind {
            case EntityKind.albumNote:
                guard let normalizedAlbumKeys else { return false }
                if normalizedAlbumKeys.contains(normalizeAlbumKey(tombstone.entityID)) {
                    return true
                }
                if let albumKey = tombstone.albumKey,
                   normalizedAlbumKeys.contains(normalizeAlbumKey(albumKey)) {
                    return true
                }
                return false

            case EntityKind.physicalEditionLink:
                if let trackID = tombstone.trackID, allowedTrackIDs?.contains(trackID) == true {
                    return true
                }
                let parts = tombstone.entityID.split(separator: "|", maxSplits: 1)
                if parts.count == 2,
                   let trackUUID = UUID(uuidString: String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)),
                   allowedTrackIDs?.contains(trackUUID) == true {
                    return true
                }
                if normalizedAllowedIDsByKind[kind]?.contains(normID) == true {
                    return true
                }
                return false

            case EntityKind.marginalia, EntityKind.bookmark, EntityKind.practiceLoop:
                if let trackID = tombstone.trackID, allowedTrackIDs?.contains(trackID) == true {
                    return true
                }
                if normalizedAllowedIDsByKind[kind]?.contains(normID) == true {
                    return true
                }
                return false

            case EntityKind.physicalEdition:
                if let albumKey = tombstone.albumKey,
                   normalizedAlbumKeys?.contains(normalizeAlbumKey(albumKey)) == true {
                    return true
                }
                if let editionUUID = UUID(uuidString: tombstone.entityID.trimmingCharacters(in: .whitespacesAndNewlines)),
                   referencedEditionIDs.contains(editionUUID) {
                    return true
                }
                if normalizedAllowedIDsByKind[kind]?.contains(normID) == true {
                    return true
                }
                return false

            default:
                return false
            }
        }

        return SKS3SidecarBundle(
            originDeviceID: bundle.originDeviceID,
            playEvents: filteredPlayEvents,
            albumNotes: filteredAlbumNotes,
            physicalEditions: filteredEditions,
            physicalEditionLinks: filteredLinks,
            bookmarks: filteredBookmarks,
            practiceLoops: filteredLoops,
            marginalia: filteredMarginalia,
            savedQueues: filteredSavedQueues,
            hearingDoseRecords: filteredHearingDose,
            tombstones: filteredTombstones,
            pageIndex: bundle.pageIndex,
            totalPages: bundle.totalPages,
            requestedResponsePageIndex: bundle.requestedResponsePageIndex
        )
    }

    /// Deterministically merges `local` and `incoming` collector sidecar bundles with strict LWW timestamp
    /// precedence, tombstone suppression, union link/bookmark preservation, and durable play-event deduplication.
    public static func merge(local: SKS3SidecarBundle, incoming: SKS3SidecarBundle) -> SKS3SidecarBundle {
        // 1. Merge tombstones, keeping latest deletedAt per (canonicalKind, normalizedEntityID).
        struct TombstoneKey: Hashable {
            let kind: String
            let entityID: String
        }
        var tombstonesByKey: [TombstoneKey: SidecarTombstone] = [:]
        func ingestTombstones(_ list: [SidecarTombstone]) {
            for t in list {
                let normKind = canonicalEntityKind(t.entityKind)
                let normID = normalizeEntityID(t.entityID)
                guard !normKind.isEmpty, !normID.isEmpty else { continue }
                let key = TombstoneKey(kind: normKind, entityID: normID)
                let cleanedAlbumKey = t.albumKey?.trimmingCharacters(in: .whitespacesAndNewlines)
                let nonEmptyAlbumKey = (cleanedAlbumKey?.isEmpty == false) ? cleanedAlbumKey : nil
                if let existing = tombstonesByKey[key] {
                    if t.deletedAt > existing.deletedAt {
                        tombstonesByKey[key] = SidecarTombstone(
                            entityKind: normKind,
                            entityID: normID,
                            deletedAt: t.deletedAt,
                            trackID: t.trackID ?? existing.trackID,
                            albumKey: nonEmptyAlbumKey ?? existing.albumKey
                        )
                    } else {
                        tombstonesByKey[key] = SidecarTombstone(
                            entityKind: normKind,
                            entityID: normID,
                            deletedAt: existing.deletedAt,
                            trackID: existing.trackID ?? t.trackID,
                            albumKey: existing.albumKey ?? nonEmptyAlbumKey
                        )
                    }
                } else {
                    tombstonesByKey[key] = SidecarTombstone(
                        entityKind: normKind,
                        entityID: normID,
                        deletedAt: t.deletedAt,
                        trackID: t.trackID,
                        albumKey: nonEmptyAlbumKey
                    )
                }
            }
        }
        ingestTombstones(local.tombstones)
        ingestTombstones(incoming.tombstones)

        func isSuppressed(kind: String, id: String, updatedAt: Date) -> Bool {
            let key = TombstoneKey(kind: kind, entityID: normalizeEntityID(id))
            guard let tombstone = tombstonesByKey[key] else { return false }
            return tombstone.deletedAt >= updatedAt
        }

        // 2. Timestamp-precedence LWW merges (newer updatedAt always wins; ties keep local).
        var marginaliaByID: [UUID: TrackMarginalia] = [:]
        for item in local.marginalia {
            if let existing = marginaliaByID[item.id] {
                if item.updatedAt > existing.updatedAt { marginaliaByID[item.id] = item }
            } else {
                marginaliaByID[item.id] = item
            }
        }
        for item in incoming.marginalia {
            if let existing = marginaliaByID[item.id] {
                if item.updatedAt > existing.updatedAt { marginaliaByID[item.id] = item }
            } else {
                marginaliaByID[item.id] = item
            }
        }
        let mergedMarginalia = marginaliaByID.values
            .filter { !isSuppressed(kind: EntityKind.marginalia, id: $0.id.uuidString, updatedAt: $0.updatedAt) }
            .sorted {
                if $0.trackID != $1.trackID { return $0.trackID.uuidString < $1.trackID.uuidString }
                if $0.timestampSeconds != $1.timestampSeconds { return $0.timestampSeconds < $1.timestampSeconds }
                return $0.id.uuidString < $1.id.uuidString
            }

        var notesByKey: [String: AlbumNoteRecord] = [:]
        for note in local.albumNotes {
            let key = normalizeAlbumKey(note.albumKey)
            if let existing = notesByKey[key] {
                if note.updatedAt > existing.updatedAt { notesByKey[key] = note }
            } else {
                notesByKey[key] = note
            }
        }
        for note in incoming.albumNotes {
            let key = normalizeAlbumKey(note.albumKey)
            if let existing = notesByKey[key] {
                if note.updatedAt > existing.updatedAt { notesByKey[key] = note }
            } else {
                notesByKey[key] = note
            }
        }
        let mergedAlbumNotes = notesByKey.values
            .filter { !isSuppressed(kind: EntityKind.albumNote, id: $0.albumKey, updatedAt: $0.updatedAt) }
            .sorted { $0.albumKey < $1.albumKey }

        var editionsByID: [UUID: PhysicalEdition] = [:]
        for edition in local.physicalEditions {
            if let existing = editionsByID[edition.id] {
                if edition.updatedAt > existing.updatedAt { editionsByID[edition.id] = edition }
            } else {
                editionsByID[edition.id] = edition
            }
        }
        for edition in incoming.physicalEditions {
            if let existing = editionsByID[edition.id] {
                if edition.updatedAt > existing.updatedAt { editionsByID[edition.id] = edition }
            } else {
                editionsByID[edition.id] = edition
            }
        }
        let mergedEditions = editionsByID.values
            .filter { !isSuppressed(kind: EntityKind.physicalEdition, id: $0.id.uuidString, updatedAt: $0.updatedAt) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        let survivingEditionIDs = Set(mergedEditions.map(\.id))

        // 3. Physical edition links: union-merge by (editionID, trackID) so partial incoming subsets NEVER drop links.
        struct LinkKey: Hashable {
            let editionID: UUID
            let trackID: UUID
        }
        var linksByKey: [LinkKey: PhysicalEditionLink] = [:]
        for link in local.physicalEditionLinks {
            let key = LinkKey(editionID: link.editionID, trackID: link.trackID)
            if let existing = linksByKey[key] {
                if link.createdAt > existing.createdAt { linksByKey[key] = link }
            } else {
                linksByKey[key] = link
            }
        }
        for link in incoming.physicalEditionLinks {
            let key = LinkKey(editionID: link.editionID, trackID: link.trackID)
            if let existing = linksByKey[key] {
                if link.createdAt > existing.createdAt { linksByKey[key] = link }
            } else {
                linksByKey[key] = link
            }
        }
        let mergedLinks = linksByKey.values
            .filter { link in
                // Drop if explicitly link-tombstoned at or after link creation
                if isSuppressed(kind: EntityKind.physicalEditionLink, id: link.id, updatedAt: link.createdAt) {
                    return false
                }
                // Drop if the parent edition was tombstoned (and did not survive via a newer edit)
                if !survivingEditionIDs.contains(link.editionID),
                   isSuppressed(kind: EntityKind.physicalEdition, id: link.editionID.uuidString, updatedAt: link.createdAt) {
                    return false
                }
                return true
            }
            .sorted { $0.id < $1.id }

        // 4. Practice loops: newer updatedAt wins, suppressed by tombstones.
        var loopsByID: [UUID: TrackPracticeLoop] = [:]
        for loop in local.practiceLoops {
            if let existing = loopsByID[loop.id] {
                if loop.updatedAt > existing.updatedAt { loopsByID[loop.id] = loop }
            } else {
                loopsByID[loop.id] = loop
            }
        }
        for loop in incoming.practiceLoops {
            if let existing = loopsByID[loop.id] {
                if loop.updatedAt > existing.updatedAt { loopsByID[loop.id] = loop }
            } else {
                loopsByID[loop.id] = loop
            }
        }
        let mergedLoops = loopsByID.values
            .filter { !isSuppressed(kind: EntityKind.practiceLoop, id: $0.id.uuidString, updatedAt: $0.updatedAt) }
            .sorted {
                if $0.trackID != $1.trackID { return $0.trackID.uuidString < $1.trackID.uuidString }
                if $0.startSeconds != $1.startSeconds { return $0.startSeconds < $1.startSeconds }
                return $0.id.uuidString < $1.id.uuidString
            }

        // 5. Saved queues: newer updatedAt wins, suppressed by tombstones.
        var queuesByID: [UUID: SavedQueue] = [:]
        for queue in local.savedQueues {
            if let existing = queuesByID[queue.id] {
                if queue.updatedAt > existing.updatedAt { queuesByID[queue.id] = queue }
            } else {
                queuesByID[queue.id] = queue
            }
        }
        for queue in incoming.savedQueues {
            if let existing = queuesByID[queue.id] {
                if queue.updatedAt > existing.updatedAt { queuesByID[queue.id] = queue }
            } else {
                queuesByID[queue.id] = queue
            }
        }
        let mergedQueues = queuesByID.values
            .filter { !isSuppressed(kind: EntityKind.savedQueue, id: $0.id.uuidString, updatedAt: $0.updatedAt) }
            .sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id.uuidString < $1.id.uuidString
            }

        // 6. Hearing dose daily records: newer updatedAt wins, suppressed by tombstones.
        var doseByDay: [String: HearingDoseDailyRecord] = [:]
        for record in local.hearingDoseRecords {
            if let existing = doseByDay[record.dayKey] {
                if record.updatedAt > existing.updatedAt { doseByDay[record.dayKey] = record }
            } else {
                doseByDay[record.dayKey] = record
            }
        }
        for record in incoming.hearingDoseRecords {
            if let existing = doseByDay[record.dayKey] {
                if record.updatedAt > existing.updatedAt { doseByDay[record.dayKey] = record }
            } else {
                doseByDay[record.dayKey] = record
            }
        }
        let mergedDose = doseByDay.values
            .filter { !isSuppressed(kind: EntityKind.hearingDose, id: $0.dayKey, updatedAt: $0.updatedAt) }
            .sorted { $0.dayKey > $1.dayKey }

        // 7. Bookmarks: union-merge by id AND (trackID, Int(clamped: (positionSeconds * 10).rounded())) preserving unversioned existing bookmarks.
        // The same bookmark on both sides: the newer date wins, a new name makes it new (`upsertBookmark`).
        struct BookmarkSemanticKey: Hashable {
            let trackID: UUID
            let tenthSecondBucket: Int
        }
        var mergedBookmarks: [TrackBookmark] = []
        var placeOfBookmark: [UUID: Int] = [:]
        var seenBookmarkPositions: Set<BookmarkSemanticKey> = []

        func ingestBookmarks(_ list: [TrackBookmark]) {
            for bm in list {
                guard !isSuppressed(kind: EntityKind.bookmark, id: bm.id.uuidString, updatedAt: bm.createdAt) else {
                    continue
                }
                let posKey = BookmarkSemanticKey(
                    trackID: bm.trackID,
                    tenthSecondBucket: safeInt(max(0.0, bm.positionSeconds.isFinite ? bm.positionSeconds : 0.0) * 10.0)
                )
                if let place = placeOfBookmark[bm.id] {
                    if bm.createdAt > mergedBookmarks[place].createdAt { mergedBookmarks[place] = bm }
                    continue
                }
                guard !seenBookmarkPositions.contains(posKey) else { continue }
                placeOfBookmark[bm.id] = mergedBookmarks.count
                seenBookmarkPositions.insert(posKey)
                mergedBookmarks.append(bm)
            }
        }
        ingestBookmarks(local.bookmarks)
        ingestBookmarks(incoming.bookmarks)
        mergedBookmarks.sort {
            if $0.trackID != $1.trackID { return $0.trackID.uuidString < $1.trackID.uuidString }
            if $0.positionSeconds != $1.positionSeconds { return $0.positionSeconds < $1.positionSeconds }
            return $0.id.uuidString < $1.id.uuidString
        }

        // 8. Play events: durable deduplication across ALL events (zero 10k truncation),
        // merging duration growth and completion flags for matching (trackID, roundedEpochSec).
        var playEventsByKey: [String: PlayEventRecord] = [:]
        playEventsByKey.reserveCapacity(local.playEvents.count + incoming.playEvents.count)
        func ingestPlayEvents(_ list: [PlayEventRecord]) {
            for event in list {
                let key = playEventDeduplicationKey(for: event)
                let incomingDur = event.durationSeconds.isFinite ? max(0.0, event.durationSeconds) : 0.0
                if var existing = playEventsByKey[key] {
                    let existingDur = existing.durationSeconds.isFinite ? max(0.0, existing.durationSeconds) : 0.0
                    existing.durationSeconds = max(existingDur, incomingDur)
                    existing.completed = existing.completed || event.completed
                    playEventsByKey[key] = existing
                } else {
                    var sanitized = event
                    sanitized.durationSeconds = incomingDur
                    playEventsByKey[key] = sanitized
                }
            }
        }
        ingestPlayEvents(local.playEvents)
        ingestPlayEvents(incoming.playEvents)
        let mergedPlayEvents = playEventsByKey.values.sorted {
            if $0.playedAt != $1.playedAt { return $0.playedAt > $1.playedAt }
            return $0.trackID.uuidString < $1.trackID.uuidString
        }

        let mergedTombstones = tombstonesByKey.values.sorted {
            if $0.entityKind != $1.entityKind { return $0.entityKind < $1.entityKind }
            return $0.entityID < $1.entityID
        }

        let origin = local.originDeviceID.isEmpty ? incoming.originDeviceID : local.originDeviceID
        return SKS3SidecarBundle(
            originDeviceID: origin,
            playEvents: mergedPlayEvents,
            albumNotes: mergedAlbumNotes,
            physicalEditions: mergedEditions,
            physicalEditionLinks: mergedLinks,
            bookmarks: mergedBookmarks,
            practiceLoops: mergedLoops,
            marginalia: mergedMarginalia,
            savedQueues: mergedQueues,
            hearingDoseRecords: mergedDose,
            tombstones: mergedTombstones,
            pageIndex: 0,
            totalPages: 1
        )
    }

    /// Splits a potentially large `SKS3SidecarBundle` into sequential pages where every returned page
    /// encodes strictly under `maxEncodedBytes` (default 4 MiB, safely under SKS2's 8 MiB frame limit).
    public static func paginate(
        _ bundle: SKS3SidecarBundle,
        maxEncodedBytes: Int = 4 * 1024 * 1024
    ) -> [SKS3SidecarBundle] {
        let limit = max(256, maxEncodedBytes)

        let msEncoder = JSONEncoder()
        msEncoder.dateEncodingStrategy = .millisecondsSince1970
        let defaultEncoder = JSONEncoder()

        func worstCaseEncodedBytes(_ candidate: SKS3SidecarBundle) -> Int {
            var probe = candidate
            // Reserve 6-digit page metadata width so stamping final pageIndex/totalPages never pushes over limit.
            probe.pageIndex = max(probe.pageIndex, 999_999)
            probe.totalPages = max(probe.totalPages, 999_999)
            let msLen = (try? msEncoder.encode(probe).count) ?? Int.max
            let defLen = (try? defaultEncoder.encode(probe).count) ?? Int.max
            return max(msLen, defLen)
        }

        // Fast path: entire bundle already fits inside a single page.
        var single = bundle
        single.pageIndex = 0
        single.totalPages = 1
        if worstCaseEncodedBytes(single) <= limit {
            return [single]
        }

        func makeEmptyPage() -> SKS3SidecarBundle {
            SKS3SidecarBundle(originDeviceID: bundle.originDeviceID)
        }

        func isPageEmpty(_ page: SKS3SidecarBundle) -> Bool {
            page.tombstones.isEmpty
                && page.physicalEditions.isEmpty
                && page.physicalEditionLinks.isEmpty
                && page.albumNotes.isEmpty
                && page.marginalia.isEmpty
                && page.bookmarks.isEmpty
                && page.practiceLoops.isEmpty
                && page.savedQueues.isEmpty
                && page.hearingDoseRecords.isEmpty
                && page.playEvents.isEmpty
        }

        var pages: [SKS3SidecarBundle] = []
        var currentPage = makeEmptyPage()

        func pack<T>(_ items: [T], into keyPath: WritableKeyPath<SKS3SidecarBundle, [T]>) {
            var cursor = 0
            while cursor < items.count {
                let remaining = items.count - cursor

                // Fast check: try fitting all remaining items in the current page.
                var allCandidate = currentPage
                allCandidate[keyPath: keyPath].append(contentsOf: items[cursor..<items.count])
                if worstCaseEncodedBytes(allCandidate) <= limit {
                    currentPage = allCandidate
                    cursor = items.count
                    break
                }

                // Exponential probe to find upper bound that exceeds limit, then binary search exact fit.
                func fitsCount(_ count: Int) -> Bool {
                    var candidate = currentPage
                    candidate[keyPath: keyPath].append(contentsOf: items[cursor..<(cursor + count)])
                    return worstCaseEncodedBytes(candidate) <= limit
                }

                var low = 0
                var high = 1
                while high < remaining && fitsCount(high) {
                    low = high
                    high = min(remaining, high * 2)
                }
                if high == remaining && fitsCount(high) {
                    low = remaining
                } else {
                    var lo = low
                    var hi = high
                    while lo + 1 < hi {
                        let mid = lo + (hi - lo) / 2
                        if fitsCount(mid) {
                            lo = mid
                        } else {
                            hi = mid
                        }
                    }
                    low = lo
                }

                if low > 0 {
                    currentPage[keyPath: keyPath].append(contentsOf: items[cursor..<(cursor + low)])
                    cursor += low
                }

                if cursor < items.count {
                    if isPageEmpty(currentPage) {
                        // Single item alone exceeds limit: emit on its own page to preserve data and avoid infinite loop.
                        currentPage[keyPath: keyPath].append(items[cursor])
                        cursor += 1
                    }
                    pages.append(currentPage)
                    currentPage = makeEmptyPage()
                }
            }
        }

        // Pack tombstones & editions before links so page-by-page ingestion honors foreign keys cleanly.
        pack(bundle.tombstones, into: \.tombstones)
        pack(bundle.physicalEditions, into: \.physicalEditions)
        pack(bundle.physicalEditionLinks, into: \.physicalEditionLinks)
        pack(bundle.albumNotes, into: \.albumNotes)
        pack(bundle.marginalia, into: \.marginalia)
        pack(bundle.bookmarks, into: \.bookmarks)
        pack(bundle.practiceLoops, into: \.practiceLoops)
        pack(bundle.savedQueues, into: \.savedQueues)
        pack(bundle.hearingDoseRecords, into: \.hearingDoseRecords)
        pack(bundle.playEvents, into: \.playEvents)

        if !isPageEmpty(currentPage) || pages.isEmpty {
            pages.append(currentPage)
        }

        let total = pages.count
        for idx in pages.indices {
            pages[idx].pageIndex = idx
            pages[idx].totalPages = total
        }
        return pages
    }

    // MARK: - Normalization Helpers

    private static func normalizeAlbumKey(_ key: String) -> String {
        key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizeEntityID(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Buffers and reassembles multi-page `SKS3SidecarBundle` uploads in O(N) via array concatenation
/// before scoped filtering and single-transaction persistence, enforcing strict sequential order
/// and bounded page/byte caps.
public struct SidecarUploadPageAssembler: Sendable {
    public static let defaultMaxBufferedPages = 64
    public static let defaultMaxBufferedBytes = 64 * 1024 * 1024

    public enum StepResult: Sendable {
        case bufferedWaitingForMore
        case complete(SKS3SidecarBundle)
    }

    public enum AssemblyError: Error, Sendable, Equatable {
        case invalidPagination(String)
        case limitExceeded(String)
    }

    public let maxBufferedPages: Int
    public let maxBufferedBytes: Int

    private var buffered: SKS3SidecarBundle?
    private var expectedTotalPages: Int = 0
    private var expectedPageIndex: Int = 0
    private var bufferedBytes: Int = 0

    public init(
        maxBufferedPages: Int = defaultMaxBufferedPages,
        maxBufferedBytes: Int = defaultMaxBufferedBytes
    ) {
        self.maxBufferedPages = max(1, maxBufferedPages)
        self.maxBufferedBytes = max(1, maxBufferedBytes)
    }

    public mutating func reset() {
        buffered = nil
        expectedTotalPages = 0
        expectedPageIndex = 0
        bufferedBytes = 0
    }

    public mutating func ingest(_ page: SKS3SidecarBundle, encodedByteCount: Int) throws -> StepResult {
        guard page.totalPages >= 1, page.pageIndex >= 0, page.pageIndex < page.totalPages else {
            reset()
            throw AssemblyError.invalidPagination(
                "Invalid sidecar page bounds: pageIndex=\(page.pageIndex), totalPages=\(page.totalPages)."
            )
        }

        if page.totalPages == 1 {
            reset()
            return .complete(page)
        }

        guard page.totalPages <= maxBufferedPages else {
            reset()
            throw AssemblyError.limitExceeded(
                "Sidecar upload exceeds maximum page count (\(page.totalPages) > \(maxBufferedPages))."
            )
        }

        let safeBytes = max(0, encodedByteCount)
        if page.pageIndex == 0 {
            reset()
            guard safeBytes <= maxBufferedBytes else {
                throw AssemblyError.limitExceeded(
                    "Sidecar upload exceeds maximum buffered bytes (\(safeBytes) > \(maxBufferedBytes))."
                )
            }
            var initial = page
            initial.pageIndex = 0
            initial.totalPages = 1
            initial.requestedResponsePageIndex = nil
            buffered = initial
            expectedTotalPages = page.totalPages
            expectedPageIndex = 1
            bufferedBytes = safeBytes
            return .bufferedWaitingForMore
        }

        guard var current = buffered,
              page.totalPages == expectedTotalPages,
              page.pageIndex == expectedPageIndex else {
            reset()
            throw AssemblyError.invalidPagination(
                "Out-of-order sidecar upload page: expected \(expectedPageIndex) of \(expectedTotalPages), got \(page.pageIndex) of \(page.totalPages)."
            )
        }

        guard bufferedBytes <= maxBufferedBytes - safeBytes else {
            reset()
            throw AssemblyError.limitExceeded(
                "Sidecar upload exceeds maximum buffered bytes (limit \(maxBufferedBytes))."
            )
        }

        if current.originDeviceID.isEmpty {
            current.originDeviceID = page.originDeviceID
        }
        current.playEvents.append(contentsOf: page.playEvents)
        current.albumNotes.append(contentsOf: page.albumNotes)
        current.physicalEditions.append(contentsOf: page.physicalEditions)
        current.physicalEditionLinks.append(contentsOf: page.physicalEditionLinks)
        current.bookmarks.append(contentsOf: page.bookmarks)
        current.practiceLoops.append(contentsOf: page.practiceLoops)
        current.marginalia.append(contentsOf: page.marginalia)
        current.savedQueues.append(contentsOf: page.savedQueues)
        current.hearingDoseRecords.append(contentsOf: page.hearingDoseRecords)
        current.tombstones.append(contentsOf: page.tombstones)

        bufferedBytes += safeBytes
        expectedPageIndex += 1

        if expectedPageIndex == expectedTotalPages {
            reset()
            return .complete(current)
        }

        buffered = current
        return .bufferedWaitingForMore
    }
}

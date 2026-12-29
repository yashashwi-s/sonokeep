import Foundation
import XCTest
@testable import SonoKeepCore

final class NeonSyncCoreTests: XCTestCase {

    // MARK: - 1. Disjoint Tag Edits & Track.copyUserEdits

    func testCopyUserEditsCopiesAlbumReleaseType() {
        var target = Track(
            filePath: "/Music/Track.flac",
            format: .flac,
            title: "Original",
            albumType: "album",
            albumReleaseType: .album
        )
        var source = target
        source.albumType = "ep"
        source.albumReleaseType = .ep
        source.userEditedFields = [TrackMetadataField.albumType.rawValue]

        target.copyUserEdits(from: source)

        XCTAssertEqual(target.albumType, "ep")
        XCTAssertEqual(target.albumReleaseType, .ep)
    }

    func testMergePulledTrackPreservesDisjointRemoteTagsWhenLocalEditIsNewer() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)
        let id = UUID()

        var local = Track(
            id: id,
            filePath: "/Mobile/song.flac",
            format: .flac,
            title: "Phone Title",
            artists: ["Artist"],
            album: "Album",
            genres: ["Rock"],
            userEditedFields: [TrackMetadataField.title.rawValue],
            tagsUpdatedAt: t2
        )
        local.replayGainTrackDb = nil

        var remote = Track(
            id: id,
            filePath: "/Mac/song.flac",
            format: .flac,
            title: "Old Title",
            artists: ["Artist"],
            album: "Album",
            genres: ["Jazz"],
            tagsUpdatedAt: t1
        )
        remote.replayGainTrackDb = -6.5

        let merged = SyncMergeEngine.mergePulledTrack(
            local: local,
            localPeerID: "iphone-1",
            remote: remote,
            remoteOrigin: "mac-1"
        )

        XCTAssertEqual(merged.title, "Phone Title")
        XCTAssertEqual(merged.genres, ["Jazz"])
        XCTAssertEqual(merged.replayGainTrackDb, -6.5)
        XCTAssertEqual(merged.userEditedFields, [TrackMetadataField.title.rawValue])
        XCTAssertEqual(merged.tagsUpdatedAt, t2)
    }

    func testMergePulledTrackTakesRemoteAndClearsEditsWhenRemoteIsNewerOrEqual() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_060)
        let id = UUID()

        let local = Track(
            id: id,
            filePath: "/Mobile/song.flac",
            format: .flac,
            title: "Old Phone Title",
            artists: ["Artist"],
            album: "Album",
            genres: ["Rock"],
            userEditedFields: [TrackMetadataField.title.rawValue],
            tagsUpdatedAt: t1
        )
        let remote = Track(
            id: id,
            filePath: "/Mac/song.flac",
            format: .flac,
            title: "Mac Corrected Title",
            artists: ["Artist"],
            album: "Album",
            genres: ["Jazz"],
            tagsUpdatedAt: t2
        )

        let merged = SyncMergeEngine.mergePulledTrack(
            local: local,
            localPeerID: "iphone-1",
            remote: remote,
            remoteOrigin: "mac-1"
        )

        XCTAssertEqual(merged.title, "Mac Corrected Title")
        XCTAssertEqual(merged.genres, ["Jazz"])
        XCTAssertTrue(merged.userEditedFields.isEmpty)
        XCTAssertEqual(merged.tagsUpdatedAt, t2)
    }

    /// The title was edited on the phone while a sync ran that had already sent its changes, and the phone's clock is behind
    /// the Mac's. The Mac's later genre must not take the title back, which the Mac has never seen.
    func testMergePulledTrackKeepsAnEditTheMacHasNotHeardOf() {
        let id = UUID(), phoneTime = Date(timeIntervalSince1970: 1_700_000_000), macTime = phoneTime.addingTimeInterval(60)
        let local = Track(
            id: id, filePath: "/Mobile/song.flac", format: .flac, title: "Phone Title", genres: ["Phone Genre"],
            userEditedFields: [TrackMetadataField.title.rawValue, TrackMetadataField.genres.rawValue], tagsUpdatedAt: phoneTime
        )
        let remote = Track(
            id: id, filePath: "/Mac/song.flac", format: .flac, title: "Old Title", genres: ["Mac Genre"], comment: "From the Mac",
            userEditedFields: [TrackMetadataField.genres.rawValue], tagsUpdatedAt: macTime
        )
        let merged = SyncMergeEngine.mergePulledTrack(
            local: local, localPeerID: "phone", remote: remote, remoteOrigin: "mac", hasUnsentTagEdit: true
        )
        XCTAssertEqual(merged.title, "Phone Title")
        XCTAssertEqual(merged.genres, ["Mac Genre"], "The Mac changed the same field later.")
        XCTAssertEqual(merged.comment, "From the Mac")
        XCTAssertEqual(merged.userEditedFields, [TrackMetadataField.title.rawValue], "The next sync sends it.")
        XCTAssertEqual(merged.tagsUpdatedAt, macTime)
    }

    /// The words were taken away on the Mac, whose files are never changed. The phone may not read the old ones from the file,
    /// and may not say that they were taken away there.
    func testMergePulledTrackNotesWhatWasClearedOnTheMac() {
        let lyrics = TrackMetadataField.lyrics.rawValue, artwork = TrackMetadataField.artwork.rawValue
        let local = Track(filePath: "/Mobile/song.flac", format: .flac, title: "Song")
        func merged(_ marks: Set<String>, words: String? = nil, hasCover: Bool = false) -> Track {
            var remote = local
            remote.userEditedFields = marks
            remote.lyricsPlain = words
            remote.hasFrontCover = hasCover
            return SyncMergeEngine.mergePulledTrack(local: local, localPeerID: "phone", remote: remote, remoteOrigin: "mac")
        }
        XCTAssertTrue(merged([lyrics], hasCover: true).hasLegacyMetadataGuard)
        XCTAssertTrue(merged([artwork], words: "Words").hasLegacyMetadataGuard)
        XCTAssertTrue(merged([lyrics, artwork]).userEditedFields.isEmpty)
        XCTAssertFalse(merged([lyrics, artwork], words: "Better words", hasCover: true).hasLegacyMetadataGuard)
        XCTAssertFalse(merged([]).hasLegacyMetadataGuard)
    }

    func testUpsertPulledTracksPreservesBothRemoteAndConcurrentLocalDisjointEdits() async throws {
        let db = try LibraryDatabase.inMemory()
        let id1 = UUID()
        let id2 = UUID()
        let tMac = Date(timeIntervalSince1970: 1_700_000_100)
        let tLocalNewer = Date(timeIntervalSince1970: 1_700_000_200)
        let tLocalSkewedOlder = Date(timeIntervalSince1970: 1_700_000_095)

        let initial1 = Track(id: id1, filePath: "/Mobile/1.flac", format: .flac, title: "Orig 1", genres: ["Rock"])
        let initial2 = Track(id: id2, filePath: "/Mobile/2.flac", format: .flac, title: "Orig 2", genres: ["Rock"])
        try await db.upsertTracks([initial1, initial2])

        let before = try await db.fetchTracks(ids: [id1, id2])

        // Concurrent local edits happen while remote pull is in flight:
        // id1: local timestamp > Mac timestamp (zero skew)
        // id2: local timestamp < Mac timestamp (5s clock skew)
        var concurrent1 = initial1
        concurrent1.title = "Local Title 1"
        concurrent1.userEditedFields = [TrackMetadataField.title.rawValue]
        concurrent1.tagsUpdatedAt = tLocalNewer

        var concurrent2 = initial2
        concurrent2.title = "Local Title 2"
        concurrent2.userEditedFields = [TrackMetadataField.title.rawValue]
        concurrent2.tagsUpdatedAt = tLocalSkewedOlder
        try await db.upsertTracks([concurrent1, concurrent2])

        // Pulled rows merged from `before` + Mac's genre updates
        var pulled1 = initial1
        pulled1.genres = ["Jazz"]
        pulled1.tagsUpdatedAt = tMac

        var pulled2 = initial2
        pulled2.genres = ["Classical"]
        pulled2.tagsUpdatedAt = tMac

        try await db.upsertPulledTracks([pulled1, pulled2], readAs: before, originDeviceID: "mac-1")

        let fetched1 = try await db.fetchTrack(id: id1)
        let stored1 = try XCTUnwrap(fetched1)
        XCTAssertEqual(stored1.title, "Local Title 1")
        XCTAssertEqual(stored1.genres, ["Jazz"])
        XCTAssertEqual(stored1.userEditedFields, [TrackMetadataField.title.rawValue])
        XCTAssertEqual(stored1.tagsUpdatedAt, tLocalNewer)

        let fetched2 = try await db.fetchTrack(id: id2)
        let stored2 = try XCTUnwrap(fetched2)
        XCTAssertEqual(stored2.title, "Local Title 2")
        XCTAssertEqual(stored2.genres, ["Classical"])
        XCTAssertEqual(stored2.userEditedFields, [TrackMetadataField.title.rawValue])
        XCTAssertEqual(stored2.tagsUpdatedAt, tMac)
    }

    // MARK: - 2. Monotonic Play Count Synced Baseline

    func testUpdatePlayCountSyncedBaselineIsMonotonic() async throws {
        let db = try LibraryDatabase.inMemory()
        let id = UUID()
        let track = Track(
            id: id,
            filePath: "/Mobile/plays.flac",
            format: .flac,
            title: "Plays",
            playCount: 8,
            playCountSyncedBaseline: 8
        )
        try await db.upsertTrack(track)

        // Late/replayed ACK with older baseline must never regress baseline downward
        try await db.updatePlayCountSyncedBaseline(trackID: id, baseline: 5)
        let fetchedStale = try await db.fetchTrack(id: id)
        let afterStale = try XCTUnwrap(fetchedStale)
        XCTAssertEqual(afterStale.playCountSyncedBaseline, 8)
        XCTAssertEqual(SyncMergeEngine.pendingPlayCountDelta(for: afterStale), 0)

        // Higher baseline advances normally
        try await db.updatePlayCountSyncedBaseline(trackID: id, baseline: 10)
        let fetchedAdvance = try await db.fetchTrack(id: id)
        let afterAdvance = try XCTUnwrap(fetchedAdvance)
        XCTAssertEqual(afterAdvance.playCountSyncedBaseline, 10)
    }

    // MARK: - 3. Physical Edition Link Tombstones & Re-import Survival

    func testSetPhysicalEditionLinksRecordsRemovalTombstonesAndBumpsReimportedLinks() async throws {
        let db = try LibraryDatabase.inMemory()
        let editionID = UUID()
        let trackA = UUID()
        let trackB = UUID()
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)

        let edition = PhysicalEdition(
            id: editionID,
            artist: "Miles Davis",
            title: "Kind of Blue",
            format: .lp12,
            createdAt: t1,
            updatedAt: t1
        )
        let linkA = PhysicalEditionLink(editionID: editionID, trackID: trackA, role: .matchedRelease, createdAt: t1)
        let linkB = PhysicalEditionLink(editionID: editionID, trackID: trackB, role: .matchedRelease, createdAt: t1)

        try await db.savePhysicalEdition(edition, replaceLinks: true, links: [linkA, linkB])

        // Remove linkB -> must write a .physicalEditionLink tombstone so Mac sync does not resurrect it
        try await db.setPhysicalEditionLinks(editionID: editionID, links: [linkA])

        let tombstones = try await db.fetchSidecarTombstones()
        let linkBTombstone = tombstones.first {
            SidecarMergeEngine.canonicalEntityKind($0.entityKind) == SidecarMergeEngine.EntityKind.physicalEditionLink
                && $0.entityID.caseInsensitiveCompare(linkB.id) == .orderedSame
        }
        XCTAssertNotNil(linkBTombstone)

        // Merge against remote bundle still containing old linkB -> linkB must stay suppressed
        let localBundle = try await db.fetchLocalSidecarBundle(originDeviceID: "iphone-1")
        let remoteBundle = SKS3SidecarBundle(
            originDeviceID: "mac-1",
            physicalEditions: [edition],
            physicalEditionLinks: [linkA, linkB]
        )
        let mergedAfterRemove = SidecarMergeEngine.merge(local: localBundle, incoming: remoteBundle)
        XCTAssertFalse(mergedAfterRemove.physicalEditionLinks.contains { $0.trackID == trackB })

        // Re-importing linkB with older backup timestamp must bump createdAt past the tombstone
        try await db.setPhysicalEditionLinks(editionID: editionID, links: [linkA, linkB])
        let storedLinks = try await db.fetchPhysicalEditionLinks(editionID: editionID)
        let restoredB = try XCTUnwrap(storedLinks.first { $0.trackID == trackB })
        XCTAssertGreaterThan(restoredB.createdAt, try XCTUnwrap(linkBTombstone).deletedAt)

        // Next Mac sync merge must preserve restored linkB
        let localAfterRestore = try await db.fetchLocalSidecarBundle(originDeviceID: "iphone-1")
        let mergedAfterRestore = SidecarMergeEngine.merge(local: localAfterRestore, incoming: remoteBundle)
        XCTAssertTrue(mergedAfterRestore.physicalEditionLinks.contains { $0.trackID == trackB })
    }

    // MARK: - 4. Atomic Clock-Skew-Immune Playlist Deletions

    func testDeletePlaylistIfNoLocalEditsProtectsUnpushedEdits() async throws {
        let db = try LibraryDatabase.inMemory()
        let manualKept = ManualPlaylist(name: "Kept Manual", trackIDs: [UUID()])
        let manualDeletable = ManualPlaylist(name: "Old Manual", trackIDs: [UUID()])
        let smartKept = SmartPlaylist(name: "Kept Smart")
        let smartDeletable = SmartPlaylist(name: "Old Smart")

        try await db.upsertManualPlaylist(manualKept)
        try await db.upsertManualPlaylist(manualDeletable)
        try await db.upsertSmartPlaylist(smartKept)
        try await db.upsertSmartPlaylist(smartDeletable)

        let pushedOutSeq = try await db.latestChangeLogSeq()

        // Concurrent local edits after `pushedOutSeq`
        var editedManual = manualKept
        editedManual.name = "Kept Manual (Edited)"
        try await db.upsertManualPlaylist(editedManual)

        var editedSmart = smartKept
        editedSmart.name = "Kept Smart (Edited)"
        try await db.upsertSmartPlaylist(editedSmart)

        let deletedKeptManual = try await db.deleteManualPlaylistIfNoLocalEdits(
            id: manualKept.id, afterChangeLogSeq: pushedOutSeq, localPeerID: "iphone-1", originDeviceID: "mac-1"
        )
        let deletedOldManual = try await db.deleteManualPlaylistIfNoLocalEdits(
            id: manualDeletable.id, afterChangeLogSeq: pushedOutSeq, localPeerID: "iphone-1", originDeviceID: "mac-1"
        )
        let deletedKeptSmart = try await db.deleteSmartPlaylistIfNoLocalEdits(
            id: smartKept.id, afterChangeLogSeq: pushedOutSeq, localPeerID: "iphone-1", originDeviceID: "mac-1"
        )
        let deletedOldSmart = try await db.deleteSmartPlaylistIfNoLocalEdits(
            id: smartDeletable.id, afterChangeLogSeq: pushedOutSeq, localPeerID: "iphone-1", originDeviceID: "mac-1"
        )

        XCTAssertFalse(deletedKeptManual)
        XCTAssertTrue(deletedOldManual)
        XCTAssertFalse(deletedKeptSmart)
        XCTAssertTrue(deletedOldSmart)
        let keptManualNow = try await db.fetchManualPlaylist(id: manualKept.id)
        let deletedManualNow = try await db.fetchManualPlaylist(id: manualDeletable.id)
        let keptSmartNow = try await db.fetchSmartPlaylist(id: smartKept.id)
        let deletedSmartNow = try await db.fetchSmartPlaylist(id: smartDeletable.id)
        XCTAssertNotNil(keptManualNow)
        XCTAssertNil(deletedManualNow)
        XCTAssertNotNil(keptSmartNow)
        XCTAssertNil(deletedSmartNow)
    }

    // MARK: - 5. Paginated Scoped Sidecar Upload Reassembly

    func testSidecarUploadPageAssemblerReassemblesScopedEditionAndLinks() async throws {
        let db = try LibraryDatabase.inMemory()
        let inScopeTrackID = UUID()
        let editionID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_500)

        let edition = PhysicalEdition(
            id: editionID,
            albumKey: nil,
            artist: "Bill Evans",
            title: "Sunday at the Village Vanguard",
            format: .lp12,
            notes: "Original Riverside pressing notes.",
            createdAt: now,
            updatedAt: now
        )
        let fillerNote = String(repeating: "x", count: 20_000)
        var editions: [PhysicalEdition] = [edition]
        for i in 0..<4 {
            editions.append(PhysicalEdition(
                id: UUID(),
                albumKey: "unrelated|\(i)",
                artist: "Filler \(i)",
                title: "Album \(i)",
                format: .cd,
                notes: fillerNote,
                createdAt: now,
                updatedAt: now
            ))
        }
        let link = PhysicalEditionLink(editionID: editionID, trackID: inScopeTrackID, role: .matchedRelease, createdAt: now)
        let sourceBundle = SKS3SidecarBundle(
            originDeviceID: "iphone-1",
            physicalEditions: editions,
            physicalEditionLinks: [link]
        )

        // Force pagination so edition lands on page 0 and link lands on a subsequent page
        let pages = SidecarMergeEngine.paginate(sourceBundle, maxEncodedBytes: 64 * 1024)
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertTrue(pages[0].physicalEditions.contains { $0.id == editionID })
        XCTAssertTrue(pages[0].physicalEditionLinks.isEmpty)

        var assembler = SidecarUploadPageAssembler()
        var reassembled: SKS3SidecarBundle?
        let encoder = JSONEncoder()
        for (idx, page) in pages.enumerated() {
            let byteCount = try encoder.encode(page).count
            let step = try assembler.ingest(page, encodedByteCount: byteCount)
            if idx < pages.count - 1 {
                if case .complete = step { XCTFail("Expected bufferedWaitingForMore on page \(idx)") }
            } else {
                if case .complete(let full) = step {
                    reassembled = full
                } else {
                    XCTFail("Expected complete on final page")
                }
            }
        }

        let completeBundle = try XCTUnwrap(reassembled)
        let scoped = SidecarMergeEngine.filter(
            bundle: completeBundle,
            allowedTrackIDs: [inScopeTrackID],
            allowedAlbumKeys: [],
            includeLibraryWideRecords: false
        )
        try await db.applyMergedSidecarBundle(
            scoped,
            allowedTrackIDs: [inScopeTrackID],
            allowedAlbumKeys: [],
            includeLibraryWideRecords: false
        )

        let persistedEditions = try await db.fetchAllPhysicalEditions()
        let persistedLinks = try await db.fetchPhysicalEditionLinks(editionID: editionID)
        XCTAssertEqual(persistedEditions.map(\.id), [editionID])
        XCTAssertEqual(persistedLinks.map(\.trackID), [inScopeTrackID])
    }

    func testSidecarUploadPageAssemblerRejectsOutOfOrderAndOversizedUploads() {
        XCTAssertEqual(SidecarUploadPageAssembler.defaultMaxBufferedPages, 1_024)
        XCTAssertEqual(SidecarUploadPageAssembler.defaultMaxBufferedBytes, 512 * 1024 * 1024)

        var assembler = SidecarUploadPageAssembler(maxBufferedPages: 4, maxBufferedBytes: 1_024)

        let outOfOrder = SKS3SidecarBundle(originDeviceID: "iphone-1", pageIndex: 1, totalPages: 2)
        XCTAssertThrowsError(try assembler.ingest(outOfOrder, encodedByteCount: 64))

        let tooManyPages = SKS3SidecarBundle(originDeviceID: "iphone-1", pageIndex: 0, totalPages: 5)
        XCTAssertThrowsError(try assembler.ingest(tooManyPages, encodedByteCount: 64))

        let tooLarge = SKS3SidecarBundle(originDeviceID: "iphone-1", pageIndex: 0, totalPages: 2)
        XCTAssertThrowsError(try assembler.ingest(tooLarge, encodedByteCount: 2_048))
    }
}

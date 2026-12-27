import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// What a phone sends arrives while the Mac's library is in use, may arrive twice at once, and the Mac may quit in the middle.
final class PhonePushTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!
    private let phone = "phone-1"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PhonePushTests-\(UUID().uuidString)")
        database = try .inMemory()
        for id in [phone, "phone-2"] {
            try await database.upsertSyncPeer(SyncPeerRecord(
                peerID: id, displayName: id, scope: SyncScopeConfiguration(syncEntireLibrary: true)
            ))
        }
    }

    override func tearDown() async throws {
        database = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeServer(
        policy: @escaping @Sendable () async -> TagWritePolicy = { .neverModifyFiles },
        onTagEditsMerged: (@Sendable ([MacSyncedTagEditItem]) async throws -> Void)? = nil
    ) -> MacCompanionSyncServer {
        MacCompanionSyncServer(
            database: database, pskStore: InMemorySyncPSKStore(), stateDirectory: folder,
            serverPeerID: "mac", serverDisplayName: "Mac", serverDeviceModel: "Mac",
            tagWritePolicyProvider: policy, onTagEditsMerged: onTagEditsMerged
        )
    }

    private func addSongs(_ count: Int) async throws -> [Track] {
        let songs = (0..<count).map { index -> Track in
            var song = Track(filePath: "/music/\(index).flac", format: .flac, title: "Song \(index)")
            song.contentSHA256 = String(repeating: "\(index)", count: 64)
            return song
        }
        try await database.upsertTracks(songs)
        return songs
    }

    func testABatchThatArrivesTwiceAtOnceCountsItsPlaysOnce() async throws {
        let song = try await addSongs(1)[0]
        let server = makeServer(), phone = phone
        for _ in 0..<20 {
            let push = SyncMutationPushMessage(
                originDeviceID: phone, playDeltas: [SyncPlayCountDelta(trackID: song.id, playCountDelta: 1, skipCountDelta: 1)]
            )
            let first = Task { try await server.handleMutationPush(push, fromPeerID: phone) }
            let second = Task { try await server.handleMutationPush(push, fromPeerID: phone) }
            _ = try await (first.value, second.value)
        }
        let stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.playCount, 20)
        XCTAssertEqual(stored?.skipCount, 20)
    }

    /// The answer to a push was lost, and the phone is removed and paired again to get the sync going. It then sends the
    /// same plays once more.
    func testPlaysCountOnceWhenThePhoneIsPairedAgain() async throws {
        let song = try await addSongs(1)[0]
        let server = makeServer()
        let push = SyncMutationPushMessage(
            originDeviceID: phone, playDeltas: [SyncPlayCountDelta(trackID: song.id, playCountDelta: 3, skipCountDelta: 1)]
        )
        _ = try await server.handleMutationPush(push, fromPeerID: phone)
        for _ in 0..<2 {
            try await server.unpairPeer(peerID: phone)
            await server.didPairPeer(SyncPairingResult(
                peerID: phone, displayName: "Phone", deviceModel: "iPhone", persistentPSK: Data(repeating: 1, count: 32)
            ))
            _ = try await server.handleMutationPush(push, fromPeerID: phone)
        }
        let stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.playCount, 3)
        XCTAssertEqual(stored?.skipCount, 1)
    }

    /// Every cover that was not saved yet, as after an import, read the whole library: minutes for some thousand albums.
    func testAskingForCoversDoesNotReadTheWholeLibrary() async throws {
        var songs = (0..<3_000).map { index -> Track in
            var song = Track(filePath: "/music/\(index).flac", format: .flac, title: "Song \(index)")
            song.artworkHash = "cover \(index / 10)"
            return song
        }
        songs[0].isOffline = true
        try await database.upsertTracks(songs)
        let server = makeServer(), start = Date()
        for album in 0..<200 {
            do {
                _ = try await server.handleArtwork(SyncArtworkRequestMessage(artworkSHA256: "cover \(album)"), fromPeerID: phone)
                XCTFail("the files are not there")
            } catch let error as SyncErrorMessage {
                XCTAssertEqual(error.code, .artworkNotFound)
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        let found = try await database.fetchTracks(artworkHash: "cover 0", limit: 9)
        XCTAssertEqual(Set(found.map(\.id)), Set(songs[1..<10].map(\.id)), "those that are there first")
        let none = try await database.fetchTracks(artworkHash: "", limit: 9)
        XCTAssertEqual(none, [])
    }

    func testPlaysAndTheirMarkerAreSavedTogether() async throws {
        let song = try await addSongs(1)[0]
        let push = SyncMutationPushMessage(originDeviceID: phone, playDeltas: [SyncPlayCountDelta(trackID: song.id, playCountDelta: 3)])
        // The Mac cannot save the marker, as when it quits right after the plays.
        try await database.execute("""
        CREATE TRIGGER no_marker BEFORE UPDATE ON sync_peers WHEN NEW.applied_batch_ids_json != OLD.applied_batch_ids_json
        BEGIN SELECT RAISE(ABORT, 'quit'); END;
        """)
        _ = try? await makeServer().handleMutationPush(push, fromPeerID: phone)
        try await database.execute("DROP TRIGGER no_marker;")
        _ = try await makeServer().handleMutationPush(push, fromPeerID: phone)
        let stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.playCount, 3)
    }

    func testPlaysAndEditsOnTheMacDuringAPushAreKept() async throws {
        let song = try await addSongs(1)[0]
        let server = makeServer(), database = database!, phone = phone
        let sending = Task {
            for _ in 0..<60 {
                _ = try await server.handleMutationPush(SyncMutationPushMessage(
                    originDeviceID: phone, playDeltas: [SyncPlayCountDelta(trackID: song.id, playCountDelta: 1)]
                ), fromPeerID: phone)
            }
        }
        var lost: [String] = []
        for round in 1...60 {
            try await database.recordPlay(trackID: song.id, durationPlayed: 30)
            try await database.setRating(trackID: song.id, rating: round)
            try await database.setLoved(trackID: song.id, isLoved: round % 2 == 0)
            for _ in 0..<3 { await Task.yield() }
            let now = try await database.fetchTrack(id: song.id)
            if now?.rating != round { lost.append("rating \(round)") }
            if now?.isLoved != (round % 2 == 0) { lost.append("heart \(round)") }
        }
        try await sending.value
        XCTAssertEqual(lost, [])
        let stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.playCount, 120)
    }

    func testARatingOnTheMacWhileATagEditIsSavedIsKept() async throws {
        let song = try await addSongs(1)[0]
        let database = database!
        func edit(_ title: String) -> SyncMutationPushMessage {
            SyncMutationPushMessage(originDeviceID: phone, tagEdits: [SyncTrackTagEdit(
                trackID: song.id, userEditedFields: ["title"], updatedAt: Date(), originDeviceID: phone, title: title
            )])
        }
        _ = try await makeServer(policy: {
            try? await database.setRating(trackID: song.id, rating: 80)
            return .neverModifyFiles
        }).handleMutationPush(edit("New"), fromPeerID: phone)
        var stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.title, "New")
        XCTAssertEqual(stored?.rating, 80)

        // The files cannot be written, which takes a while to find out.
        _ = try await makeServer(policy: { .canWriteTags }, onTagEditsMerged: { items in
            XCTAssertEqual(items.first?.outcome.mergedTrack.rating, 80)
            try await database.setRating(trackID: song.id, rating: 40)
            throw SonoKeepError.tagWriteFailure("The disk is read-only")
        }).handleMutationPush(edit("Newer"), fromPeerID: phone)
        stored = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(stored?.title, "Newer")
        XCTAssertEqual(stored?.rating, 40)
    }

    func testSongsAddedByTwoPhonesAndTheMacAtOnceAllStay() async throws {
        let songs = try await addSongs(3)
        let server = makeServer(), database = database!, phone = phone
        for round in 0..<20 {
            let playlist = ManualPlaylist(name: "List \(round)", trackIDs: [])
            try await database.upsertManualPlaylist(playlist)
            let base = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0, snapshotCursor: ""), fromPeerID: phone)
                .playlistSnapshots.first { $0.playlistID == playlist.id }!
            @Sendable func push(_ index: Int, from peer: String) -> SyncMutationPushMessage {
                var mine = base
                mine.entries.append(SyncPlaylistEntry(trackID: songs[index].id, orderKey: Double(index), originDeviceID: peer))
                return SyncMutationPushMessage(originDeviceID: peer, playlistSnapshots: [mine])
            }
            let first = Task { try await server.handleMutationPush(push(0, from: phone), fromPeerID: phone) }
            let second = Task { try await server.handleMutationPush(push(1, from: "phone-2"), fromPeerID: "phone-2") }
            let asked = Task { try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0, snapshotCursor: ""), fromPeerID: phone) }
            _ = try await (first.value, second.value, asked.value)
            let stored = try await database.fetchManualPlaylist(id: playlist.id)
            XCTAssertEqual(Set(stored?.trackIDs ?? []), Set(songs.prefix(2).map(\.id)), "round \(round)")
            let served = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0, snapshotCursor: ""), fromPeerID: phone)
                .playlistSnapshots.first { $0.playlistID == playlist.id }
            XCTAssertEqual(served?.entries.filter(\.isDeleted).count, 0, "round \(round): a song counts as removed")
            XCTAssertEqual(served?.entries.count, 2, "round \(round)")
        }
    }

    /// The other phone still has the Mac's last version and takes only what is newer.
    func testASmartPlaylistThatAPhoneBringsBackIsNewerThanTheDeletedOne() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var smart = SmartPlaylist(name: "Old", dateCreated: now, dateModified: now)
        smart.dateModified = now.addingTimeInterval(20)
        try await database.upsertSmartPlaylist(smart)
        try await database.deleteSmartPlaylist(id: smart.id)
        var edited = smart
        edited.name = "Edited on the phone"
        edited.dateModified = now.addingTimeInterval(10)
        _ = try await makeServer().handleMutationPush(
            SyncMutationPushMessage(originDeviceID: phone, smartPlaylists: [edited]), fromPeerID: phone
        )
        let stored = try await database.fetchSmartPlaylist(id: smart.id)
        XCTAssertEqual(stored?.name, "Edited on the phone")
        XCTAssertGreaterThan(try XCTUnwrap(stored?.dateModified), smart.dateModified)
    }

    func testAPlaylistSentAgainAfterTheMacQuitHasNoSongTwice() async throws {
        let songs = try await addSongs(2)
        let playlist = ManualPlaylist(name: "List", trackIDs: [songs[0].id])
        try await database.upsertManualPlaylist(playlist)
        var mine = try await makeServer().handleChangeLog(
            SyncChangeLogRequestMessage(afterSeq: 0, snapshotCursor: ""), fromPeerID: phone
        ).playlistSnapshots[0]
        mine.entries.append(SyncPlaylistEntry(trackID: songs[1].id, orderKey: 5_000, originDeviceID: phone))
        let file = folder.appendingPathComponent("playlist-sync-snapshots.json")
        let before = try Data(contentsOf: file)
        _ = try await makeServer().handleMutationPush(
            SyncMutationPushMessage(originDeviceID: phone, playlistSnapshots: [mine]), fromPeerID: phone
        )
        // The Mac quit after saving the playlist and before saving the file and the marker.
        try before.write(to: file)
        _ = try await makeServer().handleMutationPush(
            SyncMutationPushMessage(originDeviceID: phone, playlistSnapshots: [mine]), fromPeerID: phone
        )
        let stored = try await database.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(stored?.trackIDs, songs.map(\.id))
    }

    /// Every song of a real library belongs to a music folder, which the phone does not have.
    func testASongFromAMusicFolderCanBeSavedOnThePhone() async throws {
        let folder = LibrarySource(name: "Music", rootPath: "/music")
        try await database.upsertSource(folder)
        var song = Track(filePath: "/music/a.flac", format: .flac, title: "Song")
        song.sourceID = folder.id
        song.contentSHA256 = String(repeating: "a", count: 64)
        try await database.upsertTracks([song])
        let server = makeServer()
        let all = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0, snapshotCursor: ""), fromPeerID: phone)
        let old = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0), fromPeerID: phone)
        song.title = "New title"
        try await database.upsertTracks([song])
        let changed = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: all.latestSeq), fromPeerID: phone)
        for answer in [all, old, changed] {
            XCTAssertEqual(answer.tracks.count, 1)
            let onPhone = try LibraryDatabase.inMemory()
            try await onPhone.upsertTracks(answer.tracks, originDeviceID: "mac")
            let saved = try await onPhone.fetchTracks(ids: [song.id])
            XCTAssertEqual(saved.count, 1)
        }
        let kept = try await database.fetchTrack(id: song.id)
        XCTAssertEqual(kept?.sourceID, folder.id)
    }

    /// The phone has no playlist folders. What it sends back must not take the playlists out of theirs.
    func testPlaylistsInFoldersCanBeSavedOnThePhoneAndStayInThem() async throws {
        let folder = PlaylistFolder(name: "Folder")
        try await database.upsertPlaylistFolder(folder)
        let manual = ManualPlaylist(name: "Manual", folderID: folder.id), smart = SmartPlaylist(name: "Smart", folderID: folder.id)
        try await database.upsertManualPlaylist(manual)
        try await database.upsertSmartPlaylist(smart)
        let server = makeServer()
        let all = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0, snapshotCursor: ""), fromPeerID: phone)
        let old = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0), fromPeerID: phone)
        try await database.upsertManualPlaylist(manual)
        try await database.upsertSmartPlaylist(smart)
        let changed = try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: all.latestSeq), fromPeerID: phone)
        for answer in [all, old, changed] {
            let onPhone = try LibraryDatabase.inMemory()
            try await onPhone.upsertManualPlaylist(try XCTUnwrap(answer.manualPlaylists.first), originDeviceID: "mac")
            try await onPhone.upsertSmartPlaylist(try XCTUnwrap(answer.smartPlaylists.first), originDeviceID: "mac")
        }
        var edited = try XCTUnwrap(all.smartPlaylists.first)
        edited.name = "Edited"
        edited.dateModified = edited.dateModified.addingTimeInterval(5)
        _ = try await server.handleMutationPush(
            SyncMutationPushMessage(originDeviceID: phone, playlistSnapshots: all.playlistSnapshots, smartPlaylists: [edited]), fromPeerID: phone
        )
        let storedSmart = try await database.fetchSmartPlaylist(id: smart.id), storedManual = try await database.fetchManualPlaylist(id: manual.id)
        XCTAssertEqual(storedSmart?.name, "Edited")
        XCTAssertEqual(storedSmart?.folderID, folder.id)
        XCTAssertEqual(storedManual?.folderID, folder.id)
    }

    func testAChoiceOfMusicMadeDuringASyncIsKept() async throws {
        _ = try await addSongs(3)
        let server = makeServer(), phone = phone
        var lost: [String] = []
        for round in 0..<30 {
            let choice = SyncScopeConfiguration(artistNames: ["Artist \(round)"])
            let push = SyncMutationPushMessage(originDeviceID: phone)
            let asked = Task { try await server.handleChangeLog(SyncChangeLogRequestMessage(afterSeq: 0), fromPeerID: phone) }
            let greeted = Task { try await server.handleHello(SyncHelloMessage(
                peerID: phone, displayName: "Phone", deviceModel: "iPhone", latestChangeSeq: 0
            ), fromPeerID: phone) }
            let pushed = Task { try await server.handleMutationPush(push, fromPeerID: phone) }
            let chosen = Task { try await server.updatePeerScope(peerID: phone, scope: choice) }
            _ = try await (asked.value, greeted.value, pushed.value, chosen.value)
            let peer = try await database.fetchSyncPeer(peerID: phone)
            if peer?.scope != choice { lost.append("choice \(round)") }
            if peer?.appliedBatchIDs.contains(push.batchID) != true { lost.append("batch \(round)") }
        }
        XCTAssertEqual(lost, [])
    }

    /// Safe Tag Writing: phone edits title at 10:00, Mac edits genre at 11:00 and writes to file (leaving `userEditedFields` empty).
    /// When the phone's push falls back to library-only persistence (`applyPushedTagEdits`), both edits must survive.
    func testPushedTagEditKeepsDisjointFieldWhenFallbackPersistsToLibrary() async throws {
        let ten = Date(timeIntervalSince1970: 1_780_000_000)
        let eleven = ten.addingTimeInterval(3600)
        let original = try await addSongs(1)[0]
        var macEdited = original
        macEdited.genres = ["Jazz"]
        macEdited.tagsUpdatedAt = eleven
        macEdited.userEditedFields = []
        try await database.upsertTracks([macEdited])
        let tx = TagEditTransaction(
            operationName: "Genre",
            createdAt: eleven,
            snapshots: [TagSnapshot(
                transactionID: UUID(), trackID: original.id, filePath: original.filePath,
                createdAt: eleven, operationName: "Genre", previousTrack: original
            )],
            writePolicyAtCommit: .canWriteTags,
            modifiedFilesOnDisk: true
        )
        try await database.saveTagTransaction(tx, updatedTracksByID: [original.id: macEdited])

        let server = makeServer(policy: { .canWriteTags }, onTagEditsMerged: { _ in
            throw SyncErrorMessage(code: .internalError, message: "File is read-only", retryable: false)
        })
        let push = SyncMutationPushMessage(
            originDeviceID: phone,
            tagEdits: [SyncTrackTagEdit(
                trackID: original.id,
                userEditedFields: [TrackMetadataField.title.rawValue],
                updatedAt: ten,
                originDeviceID: phone,
                title: "Phone Title"
            )]
        )
        _ = try await server.handleMutationPush(push, fromPeerID: phone)
        let stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Phone Title", "Disjoint phone title edit must not be dropped when falling back to library persistence")
        XCTAssertEqual(stored?.genres, ["Jazz"], "Newer Mac genre edit must be preserved")
    }

    /// Safe Tag Writing with an unrelated library-only edit: Mac writes title at 11:00 (recorded in tag history) while
    /// keeping a library-only genre edit. An older phone push modifying both title and comment at 10:00 must apply
    /// comment without overwriting the Mac's newer title when persisted via `applyPushedTagEdits`.
    func testPushedTagEditDoesNotOverwriteNewerWrittenFieldWhenFallbackPersistsToLibrary() async throws {
        let ten = Date(timeIntervalSince1970: 1_780_000_000)
        let eleven = ten.addingTimeInterval(3600)
        let original = try await addSongs(1)[0]
        var macEdited = original
        macEdited.title = "Mac Newer Title"
        macEdited.genres = ["Ambient"]
        macEdited.userEditedFields = [TrackMetadataField.genre.rawValue]
        macEdited.tagsUpdatedAt = eleven
        try await database.upsertTracks([macEdited])
        let tx = TagEditTransaction(
            operationName: "Title",
            createdAt: eleven,
            snapshots: [TagSnapshot(
                transactionID: UUID(), trackID: original.id, filePath: original.filePath,
                createdAt: eleven, operationName: "Title", previousTrack: original
            )],
            writePolicyAtCommit: .canWriteTags,
            modifiedFilesOnDisk: true
        )
        try await database.saveTagTransaction(tx, updatedTracksByID: [original.id: macEdited])

        let server = makeServer(policy: { .canWriteTags }, onTagEditsMerged: { _ in
            throw SyncErrorMessage(code: .internalError, message: "Drive offline", retryable: false)
        })
        let push = SyncMutationPushMessage(
            originDeviceID: phone,
            tagEdits: [SyncTrackTagEdit(
                trackID: original.id,
                userEditedFields: [TrackMetadataField.title.rawValue, TrackMetadataField.comment.rawValue],
                updatedAt: ten,
                originDeviceID: phone,
                title: "Stale Phone Title",
                comment: "Phone Comment"
            )]
        )
        _ = try await server.handleMutationPush(push, fromPeerID: phone)
        let stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Mac Newer Title", "Older phone title must not overwrite newer Mac title from tag history")
        XCTAssertEqual(stored?.comment, "Phone Comment", "Disjoint phone comment edit must still apply")
        XCTAssertEqual(stored?.genres, ["Ambient"], "Library-only Mac genre edit must remain intact")
    }

    /// Two devices change the same title while the Mac cannot write the file. The later change must stay,
    /// whichever device syncs last.
    func testAnOlderTitleFromAnotherDeviceDoesNotReplaceTheNewerOneKeptInTheLibrary() async throws {
        let ipad = "ipad-test"
        try await database.upsertSyncPeer(SyncPeerRecord(
            peerID: ipad, displayName: ipad, scope: SyncScopeConfiguration(syncEntireLibrary: true)
        ))
        let nine = Date(timeIntervalSince1970: 1_780_000_000)
        let ten = nine.addingTimeInterval(3600)
        let eleven = nine.addingTimeInterval(7200)

        let original = try await addSongs(1)[0]
        var corrected = original
        corrected.title = "Mac Title"
        corrected.tagsUpdatedAt = nine
        try await database.upsertTracks([corrected])
        try await database.saveTagTransaction(
            TagEditTransaction(
                operationName: "Title",
                createdAt: nine,
                snapshots: [TagSnapshot(
                    transactionID: UUID(), trackID: original.id, filePath: original.filePath,
                    createdAt: nine, operationName: "Title", previousTrack: original
                )],
                writePolicyAtCommit: .canWriteTags,
                modifiedFilesOnDisk: true
            ),
            updatedTracksByID: [original.id: corrected]
        )

        let server = makeServer(policy: { .canWriteTags }, onTagEditsMerged: { _ in
            throw SyncErrorMessage(code: .internalError, message: "File is read-only", retryable: false)
        })
        func push(_ title: String, at date: Date, from device: String) -> SyncMutationPushMessage {
            SyncMutationPushMessage(originDeviceID: device, tagEdits: [SyncTrackTagEdit(
                trackID: original.id, userEditedFields: [TrackMetadataField.title.rawValue],
                updatedAt: date, originDeviceID: device, title: title
            )])
        }

        _ = try await server.handleMutationPush(push("Newest Title", at: eleven, from: phone), fromPeerID: phone)
        var stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Newest Title")

        _ = try await server.handleMutationPush(push("Older Title", at: ten, from: ipad), fromPeerID: ipad)
        stored = try await database.fetchTrack(id: original.id)
        XCTAssertEqual(stored?.title, "Newest Title", "The older title replaced the newer one")
    }
}

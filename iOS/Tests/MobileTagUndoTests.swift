import SonoKeepCore
import UIKit
import XCTest
@testable import SonoKeep

/// Undo of tag edits, songs that are gone, songs that are in a playlist already, and saved queues deleted during a reload.
@MainActor
final class MobileTagUndoTests: XCTestCase {
    private var cacheDirectory: URL!
    private var database: LibraryDatabase!
    private var store: MobileLibraryStore!

    override func setUp() async throws {
        cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SonoKeepTagUndo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        database = try LibraryDatabase.inMemory()
        let suite = "audio.sonokeep.tests.\(UUID().uuidString)"
        store = MobileLibraryStore(
            database: database,
            artworkCache: MobileArtworkCache(cacheDirectory: cacheDirectory, database: database),
            userDefaults: UserDefaults(suiteName: suite)
        )
    }

    override func tearDown() async throws {
        store = nil
        database = nil
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    private func song(_ title: String, album: String = "Harbour", number: Int = 1, year: Int? = nil) -> Track {
        Track(
            filePath: "/Music/\(album)/\(title).flac",
            durationSeconds: 200,
            title: title,
            artists: ["Ida"],
            album: album,
            trackNumber: number,
            year: year
        )
    }

    private func load(_ songs: [Track]) async throws {
        try await database.upsertTracks(songs)
        await store.reload()
    }

    private func stored(_ id: UUID) async throws -> Track {
        let row = try await database.fetchTracks(ids: [id], includeBlobs: true).first
        return try XCTUnwrap(row)
    }

    private func newestEdit() throws -> MobileTagEditRecord {
        try XCTUnwrap(store.tagUndo.edits.last)
    }

    private func pairAMac() async throws {
        try await database.upsertSyncPeer(SyncPeerRecord(peerID: "mac", displayName: "Mac"))
    }

    private func picture() throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.brown.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        return try XCTUnwrap(image.pngData())
    }

    // MARK: - Undo

    func testUndoGivesEverySongItsOwnOldTagsBack() async throws {
        var first = song("One", number: 1, year: 1971)
        first.lyricsPlain = "Old words"
        first.artworkHash = "old-cover"
        first.artworkWidth = 600
        first.artworkHeight = 500
        first.hasFrontCover = true
        first.albumReleaseType = .ep
        first.userEditedFields = [TrackMetadataField.year.rawValue]
        let second = song("Two", number: 2)
        try await load([first, second])

        var draft = MobileTagEditDraft()
        draft.album = .set("Harbor")
        draft.year = .set(1999)
        draft.lyricsPlain = .set("New words")
        draft.conductors = .set(["Clara"])
        draft.replacementArtworkData = try picture()
        try await store.applyTagEdits(draft, to: [first.id, second.id])

        let edited = try await stored(first.id)
        XCTAssertEqual(edited.album, "Harbor")
        XCTAssertEqual(edited.lyricsPlain, "New words")
        XCTAssertNotEqual(edited.artworkHash, "old-cover")

        let count = try await store.undoTagEdit(newestEdit())
        XCTAssertEqual(count, 2)
        XCTAssertTrue(store.tagUndo.edits.isEmpty)

        let one = try await stored(first.id)
        XCTAssertEqual(one.album, "Harbour")
        XCTAssertEqual(one.year, 1971)
        XCTAssertEqual(one.lyricsPlain, "Old words")
        XCTAssertEqual(one.conductors, [])
        XCTAssertEqual(one.artworkHash, "old-cover")
        XCTAssertEqual(one.artworkWidth, 600)
        XCTAssertEqual(one.artworkHeight, 500)
        XCTAssertTrue(one.hasFrontCover)
        XCTAssertEqual(one.albumReleaseType, .ep)
        XCTAssertEqual(one.userEditedFields, [TrackMetadataField.year.rawValue])
        XCTAssertGreaterThan(try XCTUnwrap(one.tagsUpdatedAt), try XCTUnwrap(edited.tagsUpdatedAt))

        let two = try await stored(second.id)
        XCTAssertNil(two.year)
        XCTAssertNil(two.lyricsPlain)
        XCTAssertNil(two.artworkHash)
        XCTAssertFalse(two.hasFrontCover)
        XCTAssertTrue(two.userEditedFields.isEmpty)
        XCTAssertEqual(store.track(by: second.id)?.album, "Harbour", "The lists show it too")
    }

    func testUndoLeavesLaterChangesAlone() async throws {
        let track = song("One", year: 1971)
        try await load([track])
        var draft = MobileTagEditDraft()
        draft.title = .set("Uno")
        draft.year = .set(1999)
        try await store.applyTagEdits(draft, to: [track.id])
        let first = try newestEdit()

        var later = MobileTagEditDraft()
        later.genres = .set(["Folk"])
        later.year = .set(2005)
        try await store.applyTagEdits(later, to: [track.id])
        await store.setLoved(true, for: [track.id])
        try await database.recordPlay(trackID: track.id)

        try await store.undoTagEdit(first)
        let row = try await stored(track.id)
        XCTAssertEqual(row.title, "One")
        XCTAssertEqual(row.year, 2005, "This year was set after the edit that is undone")
        XCTAssertEqual(row.genres, ["Folk"])
        XCTAssertTrue(row.isLoved)
        XCTAssertEqual(row.playCount, 1)
    }

    /// Edit Tags offers the newest edit of the chosen songs, so an older edit can be undone before a newer one.
    func testAnOlderEditUndoneFirstDoesNotComeBack() async throws {
        let first = song("One", number: 1, year: 1971), second = song("Two", number: 2, year: 1972)
        try await load([first, second])
        var draft = MobileTagEditDraft()
        draft.album = .set("Pier")
        draft.year = .set(1999)
        try await store.applyTagEdits(draft, to: [first.id, second.id])
        var later = MobileTagEditDraft()
        later.year = .set(2005)
        try await store.applyTagEdits(later, to: [first.id])
        let newer = try newestEdit()

        let older = try XCTUnwrap(store.tagUndo.newestEdit(of: [second.id]))
        try await store.undoTagEdit(older)
        var one = try await stored(first.id)
        let two = try await stored(second.id)
        XCTAssertEqual(one.album, "Harbour")
        XCTAssertEqual(one.year, 2005, "Changed again later")
        XCTAssertEqual(two.album, "Harbour")
        XCTAssertEqual(two.year, 1972)

        try await store.undoTagEdit(newer)
        one = try await stored(first.id)
        XCTAssertEqual(one.year, 1999)
        let rest = try XCTUnwrap(store.tagUndo.newestEdit(of: [first.id]), "The rest of the older edit can still be undone")
        try await store.undoTagEdit(rest)
        one = try await stored(first.id)
        XCTAssertEqual(one.year, 1971)
        XCTAssertTrue(one.userEditedFields.isEmpty)
        XCTAssertTrue(store.tagUndo.edits.isEmpty)
    }

    func testUndoKeepsLyricsOfTheOtherKindThatCameLater() async throws {
        var track = song("One")
        track.lyricsPlain = "Old words"
        try await load([track])
        var draft = MobileTagEditDraft()
        draft.lyricsPlain = .set("New words")
        try await store.applyTagEdits(draft, to: [track.id])

        // As a sync or a lyrics search would do it, outside the history of edits.
        var row = try await stored(track.id)
        row.lyricsSyncedLRC = "[00:01.00]New words"
        try await database.upsertTracks([row])

        try await store.undoTagEdit(newestEdit())
        let after = try await stored(track.id)
        XCTAssertEqual(after.lyricsPlain, "Old words")
        XCTAssertEqual(after.lyricsSyncedLRC, "[00:01.00]New words")
    }

    func testDeletedSongsStayDeleted() async throws {
        let kept = song("Kept", number: 1), deleted = song("Deleted", number: 2)
        try await load([kept, deleted])
        var draft = MobileTagEditDraft()
        draft.album = .set("Pier")
        try await store.applyTagEdits(draft, to: [kept.id, deleted.id])
        try await store.deleteTracks(ids: [deleted.id])

        let count = try await store.undoTagEdit(newestEdit())
        XCTAssertEqual(count, 1)
        XCTAssertNil(store.track(by: deleted.id))
        let rows = try await database.fetchTracks(ids: [deleted.id])
        XCTAssertTrue(rows.isEmpty)
    }

    /// The Mac has the edit already. What the phone sends after the undo must win there and clear what was empty before.
    func testUndoWinsOnTheMac() async throws {
        let track = song("One")
        try await load([track])
        try await pairAMac()
        var draft = MobileTagEditDraft()
        draft.title = .set("Uno")
        draft.year = .set(1999)
        draft.work = .set("Suite")
        draft.lyricsPlain = .set("New words")
        try await store.applyTagEdits(draft, to: [track.id])
        let onMac = try await stored(track.id)
        let sequence = try await database.latestChangeLogSeq()

        try await store.undoTagEdit(newestEdit())
        let row = try await stored(track.id)
        for field in [TrackMetadataField.title, .year, .work, .lyrics] {
            XCTAssertTrue(row.userEditedFields.contains(field.rawValue), "The sync sends only marked fields: \(field.rawValue)")
        }

        let entries = try await database.fetchChangeLog(afterSeq: sequence)
        let entry = try XCTUnwrap(entries.first { $0.op == .tagEdit })
        let sent = try JSONDecoder().decode(SyncTrackTagEdit.self, from: Data(entry.payloadJSON.utf8))
        let merged = SyncMergeEngine.mergeTagEdit(
            local: onMac, localOriginDeviceID: "mac", incoming: sent, writePolicy: .neverModifyFiles
        ).mergedTrack
        XCTAssertEqual(merged.title, "One")
        XCTAssertNil(merged.year)
        XCTAssertNil(merged.work)
        XCTAssertNil(merged.lyricsPlain)
    }

    func testAnEditIsUndoneOnlyOnce() async throws {
        let track = song("One")
        try await load([track])
        var draft = MobileTagEditDraft()
        draft.title = .set("Uno")
        try await store.applyTagEdits(draft, to: [track.id])
        let edit = try newestEdit()
        try await store.undoTagEdit(edit)
        let again = try await store.undoTagEdit(edit)
        XCTAssertEqual(again, 0)
    }

    func testManySongsAreRestored() async throws {
        let songs = (1...1_200).map { song("Song \($0)", number: $0 % 90 + 1, year: 1900 + $0 % 100) }
        try await load(songs)
        var draft = MobileTagEditDraft()
        draft.year = .set(2020)
        try await store.applyTagEdits(draft, to: songs.map(\.id))
        XCTAssertTrue(store.tracks.allSatisfy { $0.year == 2020 })

        let count = try await store.undoTagEdit(newestEdit())
        XCTAssertEqual(count, songs.count)
        for old in songs { XCTAssertEqual(store.track(by: old.id)?.year, old.year) }
    }

    // MARK: - Saving

    func testEditingSongsThatAreGoneSaysSo() async throws {
        var draft = MobileTagEditDraft()
        draft.title = .set("Nobody")
        do {
            try await store.applyTagEdits(draft, to: [UUID()])
            XCTFail("Saving seemed to work")
        } catch {
            XCTAssertEqual(error as? MobileTagEditError, .songsGone)
        }
        XCTAssertTrue(store.tagUndo.edits.isEmpty)
    }

    func testStoppingWhileWritingChangesNothing() async throws {
        let songs = (1...250).map { song("Song \($0)", number: $0) }
        try await load(songs)
        let changed = songs.map { old -> Track in
            var next = old
            next.album = "Pier"
            return next
        }
        do {
            try await database.commitAtomicTagEdits(artwork: nil, tracks: changed, changeLogs: []) { written in
                if written >= 200 { throw CancellationError() }
            }
            XCTFail("Stop was ignored")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let rows = try await database.fetchTracks(ids: songs.map(\.id))
        XCTAssertEqual(rows.count, 250)
        XCTAssertTrue(rows.allSatisfy { $0.album == "Harbour" })
    }

    // MARK: - Playlists and saved queues

    func testSongsInThePlaylistCanBeLeftOut() async throws {
        let songs = (1...3).map { song("Song \($0)", number: $0) }
        try await load(songs)
        let ids = songs.map(\.id)
        let playlist = try await store.createManualPlaylist(name: "Road", trackIDs: [ids[0], ids[1]])
        XCTAssertEqual(store.songsAlready(inManualPlaylist: playlist.id, of: [ids[1], ids[2]]), 1)
        XCTAssertEqual(store.songsAlready(inManualPlaylist: playlist.id, of: [ids[2]]), 0)

        let question = try XCTUnwrap(RepeatedSongs([ids[1], ids[2]], in: playlist.id, store: store), "A drop asks as well")
        XCTAssertEqual(question.count, 1)
        XCTAssertEqual(question.trackIDs, [ids[1], ids[2]])
        XCTAssertNil(RepeatedSongs([ids[2]], in: playlist.id, store: store), "A new song is added at once")

        try await store.addTracks([ids[1], ids[2]], toManualPlaylist: playlist.id, at: .bottom, leavingOutExisting: true)
        XCTAssertEqual(store.manualPlaylist(by: playlist.id)?.trackIDs, ids)
        try await store.addTracks([ids[0]], toManualPlaylist: playlist.id, at: .top)
        XCTAssertEqual(store.manualPlaylist(by: playlist.id)?.trackIDs, [ids[0]] + ids, "Add Anyway still adds it again")
    }

    func testASavedQueueDeletedDuringAReloadStaysDeleted() async throws {
        let songs = (1...300).map { song("Song \($0)", number: $0) }
        try await load(songs)
        for round in 0..<6 {
            let queue = SavedQueue(name: "Evening", trackIDs: [songs[0].id])
            try await database.upsertSavedQueue(queue)
            await store.reload()
            XCTAssertEqual(store.savedQueues.map(\.id), [queue.id])

            let refresh = Task { await store.reload() }
            try await Task.sleep(for: .milliseconds(round * 4))
            await store.deleteSavedQueue(id: queue.id)
            await refresh.value
            XCTAssertTrue(store.savedQueues.isEmpty, "Round \(round)")
        }
    }
}

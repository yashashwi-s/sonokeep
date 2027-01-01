import Foundation
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// A song that was on the phone before pairing, and that the Mac has too, showed twice: two rows for one file.
/// The Mac is the real server. `sync` does what `MobileSyncManager` does with plays, skips, stars, hearts and playlists.
final class OwnCopyJoinTests: XCTestCase {
    private let macID = "mac", phoneID = "phone"
    private let early = Date(timeIntervalSince1970: 1_780_000_000)
    private var mac: LibraryDatabase!
    private var phone: LibraryDatabase!
    private var server: MacCompanionSyncServer!
    private var snapshots: [UUID: SyncPlaylistSnapshot] = [:]

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OwnCopy-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        mac = try LibraryDatabase.inMemory()
        phone = try LibraryDatabase.inMemory()
        snapshots = [:]
        server = MacCompanionSyncServer(
            database: mac, pskStore: InMemorySyncPSKStore(), stateDirectory: folder, serverPeerID: macID,
            serverDisplayName: "Mac", serverDeviceModel: "Mac"
        )
        let everything = SyncScopeConfiguration(syncEntireLibrary: true)
        try await mac.upsertSyncPeer(SyncPeerRecord(peerID: phoneID, displayName: "Phone", scope: everything))
        try await phone.upsertSyncPeer(SyncPeerRecord(peerID: macID, displayName: "Mac"))
    }

    private func song(_ title: String, at path: String, content: String = "a") -> Track {
        var song = Track(filePath: path, format: .flac, title: title)
        song.contentSHA256 = content
        song.dateAdded = early
        return song
    }

    private func sync() async throws {
        var peer = try await stored(phone.fetchSyncPeer(peerID: macID))
        // Push
        let entries = try await phone.fetchChangeLog(afterSeq: peer.lastOutSeq).filter { $0.originDeviceID == "local" }
        let events = try await phone.fetchPlayStatChanges(since: nil)
        let played = try await phone.fetchTracksWithPendingPlayCountDelta()
        let changed = entries.filter { $0.entityType == .track }.compactMap { UUID(uuidString: $0.entityID) }
        let songs = try await phone.fetchTracks(ids: Array(Set(changed + events.map(\.trackID) + played.map(\.id))))
        var plays: [SyncPlayCountDelta] = []
        for song in songs {
            let skips = events.filter { $0.trackID == song.id }.reduce(0) { $0 + $1.skipCountDelta }
            let count = SyncMergeEngine.pendingPlayCountDelta(for: song)
            guard count + skips > 0 else { continue }
            plays.append(SyncPlayCountDelta(
                trackID: song.id, playCountDelta: count, skipCountDelta: skips, lastPlayed: song.lastPlayed
            ))
        }
        func ids(_ op: ChangeLogOperation) -> Set<String> { Set(entries.filter { $0.op == op }.map(\.entityID)) }
        let rated = ids(.rating), loved = ids(.loved)
        let ratings = songs.filter { rated.contains($0.id.uuidString) }.compactMap { song in
            song.ratingUpdatedAt.map { SyncRatingUpdate(trackID: song.id, rating: song.rating, updatedAt: $0, originDeviceID: phoneID) }
        }
        let hearts = songs.filter { loved.contains($0.id.uuidString) }.compactMap { song in
            song.lovedUpdatedAt.map { SyncLovedUpdate(trackID: song.id, isLoved: song.isLoved, updatedAt: $0, originDeviceID: phoneID) }
        }
        var lists: [SyncPlaylistSnapshot] = []
        for id in Set(entries.filter { $0.entityType == .manualPlaylist }.compactMap { UUID(uuidString: $0.entityID) }) {
            guard let list = try await phone.fetchManualPlaylist(id: id) else { continue }
            let snapshot = try await self.snapshot(of: list)
            snapshots[id] = snapshot
            lists.append(snapshot)
        }
        let upTo = try await phone.latestChangeLogSeq()
        let push = SyncMutationPushMessage(
            originDeviceID: phoneID, playDeltas: plays, ratingUpdates: ratings, lovedUpdates: hearts, playlistSnapshots: lists
        )
        _ = try await server.handleMutationPush(push, fromPeerID: phoneID)
        for song in songs { try await phone.updatePlayCountSyncedBaseline(trackID: song.id, baseline: song.playCount) }
        try await phone.clearPlayStatChanges(ids: events.map(\.id))
        peer.lastOutSeq = upTo

        // Pull. A song that is not here takes the file with the same content, if there is one (`buildPlan`, `execute`).
        let request = SyncChangeLogRequestMessage(afterSeq: peer.lastInSeq, snapshotCursor: peer.lastInSeq == 0 ? "" : nil)
        let answer = try await server.handleChangeLog(request, fromPeerID: phoneID)
        for remote in answer.tracks {
            if let here = try await phone.fetchTrack(id: remote.id) {
                let merged = SyncMergeEngine.mergePulledTrack(
                    local: here, localPeerID: phoneID, remote: remote, remoteOrigin: macID
                )
                try await phone.upsertPulledTracks([merged], readAs: [here], originDeviceID: macID)
                continue
            }
            var new = remote
            let same = try await phone.fetchTrack(contentSHA256: remote.contentSHA256 ?? "")
            new.filePath = same?.filePath ?? "/phone/\(remote.contentSHA256 ?? "").flac"
            new.playCountSyncedBaseline = new.playCount
            try await phone.upsertTrack(new, originDeviceID: macID)
        }
        for remote in answer.playlistSnapshots {
            var merged = remote, created = Date()
            if let here = try await phone.fetchManualPlaylist(id: remote.playlistID) {
                merged = SyncMergeEngine.mergePlaylist(local: try await snapshot(of: here), remote: remote)
                created = here.dateCreated
            }
            snapshots[remote.playlistID] = merged
            try await phone.upsertManualPlaylist(merged.toManualPlaylist(dateCreated: created), originDeviceID: macID)
        }
        peer.lastInSeq = answer.latestSeq
        try await phone.upsertSyncPeer(peer)
    }

    /// `buildUpdatedPlaylistSnapshot`
    private func snapshot(of list: ManualPlaylist) async throws -> SyncPlaylistSnapshot {
        let previous = snapshots[list.id] ?? SyncPlaylistSnapshot(
            playlistID: list.id, name: "", metadataUpdatedAt: .distantPast, originDeviceID: phoneID, entries: []
        )
        var absent = Set(previous.liveTrackIDs).subtracting(list.trackIDs)
        absent.subtract(try await phone.fetchTracks(ids: Array(absent)).map(\.id))
        return previous.reconciled(with: list, originDeviceID: phoneID, absentTrackIDs: absent)
    }

    /// `MobileSyncManager.joinOwnCopies`
    @discardableResult
    private func join() async throws -> Set<UUID> {
        let pairs = try await phone.ownCopiesOfMacSongs(from: macID)
        for (id, snapshot) in snapshots { snapshots[id] = snapshot.replacingSongs(pairs, originDeviceID: phoneID) }
        return try await phone.joinOwnCopies(pairs, from: macID)
    }

    private func stored<T>(_ value: T?) throws -> T { try XCTUnwrap(value) }

    func testPlaysStarsAndPlaylistsOfBothBecomeOneSongAndReachTheMacOnce() async throws {
        let own = song("Song", at: "/phone/Imported/song.flac"), other = song("Other", at: "/phone/other.flac", content: "b")
        var onMac = song("Song", at: "/Music/song.flac")
        onMac.playCount = 7
        onMac.skipCount = 2
        try await mac.upsertTracks([onMac])
        try await phone.upsertTracks([own, other])
        for minute in 1...3 {
            try await phone.recordPlay(trackID: own.id, durationPlayed: 200, playedAt: early.addingTimeInterval(Double(minute) * 600))
        }
        try await phone.recordPlay(trackID: own.id, completed: false, durationPlayed: 2, playedAt: early.addingTimeInterval(60))
        try await phone.setRating(trackID: own.id, rating: 80, now: early.addingTimeInterval(100))
        try await phone.setLoved(trackID: own.id, isLoved: true, now: early.addingTimeInterval(100))
        let list = ManualPlaylist(name: "Mine", trackIDs: [own.id, other.id])
        try await phone.upsertManualPlaylist(list)
        try await phone.upsertSavedQueue(SavedQueue(name: "Evening", trackIDs: [other.id, own.id]))

        try await sync()
        let twice = try await phone.fetchTrackCount()
        XCTAssertEqual(twice, 3, "the song shows twice")
        let gone = try await join()
        XCTAssertEqual(gone, [own.id])
        let again = try await join()
        XCTAssertEqual(again, [])

        for round in 0..<3 {
            for (name, database) in [("phone", phone!), ("mac", mac!)] where name == "phone" || round > 0 {
                let here = try await stored(database.fetchTrack(id: onMac.id))
                XCTAssertEqual(here.playCount, 10, "\(name), sync \(round)")
                XCTAssertEqual(here.skipCount, 3, "\(name), sync \(round)")
                XCTAssertEqual(here.rating, 80, "\(name), sync \(round)")
                XCTAssertTrue(here.isLoved, "\(name), sync \(round)")
                let songs = try await database.fetchManualPlaylist(id: list.id)?.trackIDs
                XCTAssertEqual(songs, [onMac.id, other.id], "\(name), sync \(round)")
            }
            try await sync()
            try await join()
        }
        let here = try await stored(phone.fetchTrack(id: onMac.id))
        XCTAssertEqual(here.filePath, own.filePath)
        let queues = try await phone.fetchSavedQueues()
        XCTAssertEqual(queues.map(\.trackIDs), [[other.id, onMac.id]])
        let history = try await phone.fetchPlayHistory(limit: 10)
        XCTAssertEqual(history.count, 4)
        XCTAssertEqual(Set(history.map(\.trackID)), [onMac.id])
        let count = try await phone.fetchTrackCount()
        XCTAssertEqual(count, 2)
    }

    /// The app ended after the entries were saved and before the rows were joined. Two more syncs, one of them without a join,
    /// and the playlist is right on both sides, without a place for a song that nobody has.
    func testAnAppThatEndsInTheMiddleIsCorrectedByTheNextSync() async throws {
        let own = song("Song", at: "/phone/song.flac"), other = song("Other", at: "/phone/other.flac", content: "b")
        let onMac = song("Song", at: "/Music/song.flac")
        try await mac.upsertTracks([onMac])
        try await phone.upsertTracks([own, other])
        try await phone.recordPlay(trackID: own.id, durationPlayed: 200, playedAt: early)
        let list = ManualPlaylist(name: "Mine", trackIDs: [own.id, other.id])
        try await phone.upsertManualPlaylist(list)
        try await sync()
        for (id, snapshot) in snapshots { snapshots[id] = snapshot.replacingSongs([own.id: onMac.id], originDeviceID: phoneID) }
        try await sync()
        let gone = try await join()
        XCTAssertEqual(gone, [own.id])
        for _ in 0..<2 { try await sync() }
        for database in [phone!, mac!] {
            let songs = try await database.fetchManualPlaylist(id: list.id)?.trackIDs
            XCTAssertEqual(songs, [onMac.id, other.id])
            let plays = try await database.fetchTrack(id: onMac.id)?.playCount
            XCTAssertEqual(plays, 1)
        }
    }

    /// A newer star and heart of the Mac stay, and nothing goes back to it as an edit of the phone.
    func testNewerStarsOfTheMacStay() async throws {
        let own = song("Song", at: "/phone/song.flac"), onMac = song("Song", at: "/Music/song.flac")
        try await phone.upsertTracks([own])
        try await phone.setRating(trackID: own.id, rating: 20, now: early)
        try await mac.upsertTracks([onMac])
        try await mac.setRating(trackID: onMac.id, rating: 100, now: early.addingTimeInterval(60))
        try await sync()
        let before = try await phone.latestChangeLogSeq()
        let gone = try await join()
        XCTAssertEqual(gone, [own.id])
        let here = try await stored(phone.fetchTrack(id: onMac.id))
        XCTAssertEqual(here.rating, 100)
        let news = try await phone.fetchChangeLog(afterSeq: before)
        XCTAssertFalse(news.contains { $0.originDeviceID == "local" && $0.op != .delete })
    }

    func testBothStayWhenAnythingIsInDoubt() async throws {
        func pairs(_ change: (inout Track, inout Track) -> Void, macs: [String] = ["mac"], origin: String? = "mac") async throws -> Int {
            phone = try LibraryDatabase.inMemory()
            for peer in macs { try await phone.upsertSyncPeer(SyncPeerRecord(peerID: peer, displayName: peer)) }
            var own = song("Song", at: "/phone/song.flac"), other = song("Song", at: "/phone/song.flac")
            change(&own, &other)
            try await phone.upsertTracks([own])
            if let origin { try await phone.upsertTracks([other], originDeviceID: origin) } else { try await phone.upsertTracks([other]) }
            return try await phone.ownCopiesOfMacSongs(from: "mac").count
        }
        let certain = try await pairs { _, _ in }
        XCTAssertEqual(certain, 1)
        let changes: [(String, (inout Track, inout Track) -> Void)] = [
            ("another file", { own, _ in own.filePath = "/phone/else.flac" }),
            ("another content", { own, _ in own.contentSHA256 = "b" }),
            ("unknown content", { own, other in own.contentSHA256 = nil; other.contentSHA256 = nil }),
            ("a CUE sheet", { own, other in own.cueTrackNumber = 1; other.cueTrackNumber = 1 }),
            ("tags typed here", { own, _ in own.userEditedFields = ["title"] }),
            ("words only here", { own, _ in own.lyricsPlain = "la la" }),
            ("a star without a date", { own, _ in own.rating = 60 }),
            ("a heart without a date", { own, _ in own.isLoved = true })
        ]
        for (name, change) in changes {
            let count = try await pairs(change)
            XCTAssertEqual(count, 0, name)
        }
        let twoMacs = try await pairs({ _, _ in }, macs: ["mac", "another"])
        XCTAssertEqual(twoMacs, 0, "two Macs")
        let removedMac = try await pairs({ _, _ in }, origin: "removed")
        XCTAssertEqual(removedMac, 0, "a Mac that is no longer paired")
        let bothHere = try await pairs({ _, _ in }, origin: nil)
        XCTAssertEqual(bothHere, 0, "both made here")
        let logSeq = try await phone.latestChangeLogSeq()
        _ = try await pairs { _, _ in }
        try await phone.pruneChangeLog(upToSeq: logSeq + 10)
        let unknown = try await phone.ownCopiesOfMacSongs(from: "mac").count
        XCTAssertEqual(unknown, 0, "songs from before the change log")
    }
}

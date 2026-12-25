import Foundation
import SQLite3
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync

/// Two libraries, a Mac and a phone, with random edits on both sides and connections that break at every step.
/// The Mac is the real `MacCompanionSyncServer`. The phone app cannot be built here, so `Phone` repeats what
/// `MobileSyncManager.pushOutboundMutations`, `pullRemoteChanges` and `syncSidecarBundle` do, in the same order and
/// with the same calls; the rules themselves (`SyncMergeEngine`, `SidecarMergeEngine`, `reconciled`) are the real ones.
/// `SONOKEEP_SYNC_ROUNDS` sets the number of rounds, `SONOKEEP_SYNC_SEED` the first one.
final class RandomPhoneSyncTests: XCTestCase {
    func testTwoLibrariesStayEqualWhateverBreaks() async throws {
        try await play(crashes: false, rounds: 12)
    }

    /// The same, and now and then the Mac or the phone also stops for good between two steps, as when the power fails
    /// or the app is ended, and starts again with what is on its disk.
    func testTwoLibrariesStayEqualWhenEitherAppIsKilled() async throws {
        try await play(crashes: true, rounds: 6)
    }

    /// A second phone with the same Mac, now and then in the middle of the first one's sync.
    func testTwoPhonesAndTheirMacStayEqual() async throws {
        try await play(crashes: true, phones: 2, rounds: 4)
    }

    private func play(crashes: Bool, phones: Int = 1, rounds: Int) async throws {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_SYNC_ROUNDS"].flatMap(Int.init) ?? rounds
        let first = environment["SONOKEEP_SYNC_SEED"].flatMap(UInt64.init) ?? 1
        for seed in first..<(first + UInt64(rounds)) {
            let world = try await SyncWorld(seed: seed, crashes: crashes, phones: phones)
            let problems = try await world.run()
            world.cleanUp()
            XCTAssertTrue(problems.isEmpty, "seed \(seed):\n" + problems.prefix(40).joined(separator: "\n"))
        }
    }
}

// MARK: - The connection

private struct Broken: Error {}

/// Random numbers and clocks. Each device's clock is off by up to some hours.
private struct Dice {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func pick<T>(_ list: [T]) -> T? { list.isEmpty ? nil : list[below(list.count)] }
}

private final class Clock {
    var time: TimeInterval = 1_780_000_000
    let offset: TimeInterval
    var shared: Clock?
    init(offset: TimeInterval, shared: Clock? = nil) { self.offset = offset; self.shared = shared }
    var now: Date { Date(timeIntervalSince1970: (shared?.time ?? time) + offset) }
}

/// Ends an app at one of its next commits: nothing it does afterwards reaches the disk, neither the database nor its files.
private final class Power: @unchecked Sendable {
    private let lock = NSLock()
    private let folder: URL
    private var commitsLeft: Int?
    private var lastCommitCounts = false
    private var off = false
    private var isPaused = false
    private var copy: URL { folder.appendingPathExtension("copy") }

    init(folder: URL) { self.folder = folder }
    var isOff: Bool { lock.withLock { off } }

    func willFail(after commits: Int, countingTheLast: Bool) {
        lock.withLock { commitsLeft = commits; lastCommitCounts = countingTheLast }
    }

    /// Called for each commit; true refuses it.
    func refuses() -> Bool {
        lock.withLock {
            if isPaused { return false }
            if off { return true }
            guard let left = commitsLeft else { return false }
            commitsLeft = left - 1
            guard left == 0 else { return false }
            off = true
            try? FileManager.default.copyItem(at: folder, to: copy)
            return !lastCommitCounts
        }
    }

    /// Somebody uses the device; that is no part of the sync and is not cut.
    func whileOn(_ body: () async throws -> Void) async throws {
        guard lock.withLock({ if !off { isPaused = true }; return !off }) else { return }
        defer { lock.withLock { isPaused = false } }
        try await body()
    }

    func start() throws {
        try lock.withLock {
            commitsLeft = nil
            guard off else { return }
            off = false
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.moveItem(at: copy, to: folder)
        }
    }
}

private extension LibraryDatabase {
    func watch(_ power: Power) throws {
        sqlite3_commit_hook(try requireHandle(), { Unmanaged<Power>.fromOpaque($0!).takeUnretainedValue().refuses() ? 1 : 0 },
                            Unmanaged.passUnretained(power).toOpaque())
    }
    func forgetWhatIsInMemory() { rowCache = TrackRowCache() }
}

// MARK: - One device

private class Device {
    let database: LibraryDatabase
    let folder: URL
    let power: Power
    var notes: LocalAlbumNotesStore
    let clock: Clock
    init(folder: URL, clock: Clock) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try .inMemory()
        self.folder = folder
        power = Power(folder: folder)
        notes = LocalAlbumNotesStore(storageURL: folder.appendingPathComponent("notes.json"))
        self.clock = clock
    }

    func startAgain() async throws {
        try power.start()
        await database.forgetWhatIsInMemory()
        notes = LocalAlbumNotesStore(storageURL: folder.appendingPathComponent("notes.json"))
    }
}

private final class Phone: Device {
    let peerID: String
    let macID: String
    /// `MobilePersistedSyncState`
    struct State: Codable {
        struct Batch: Codable {
            var payload: SyncMutationPushMessage
            var baselines: [UUID: Int]
            var statIDs: [UUID]
            var upToSeq: Int64
        }
        var snapshots: [UUID: SyncPlaylistSnapshot] = [:]
        var queue: [Batch] = []
    }
    var state = State()
    private var stateFile: URL { folder.appendingPathComponent("state.json") }
    var snapshots: [UUID: SyncPlaylistSnapshot] {
        get { state.snapshots }
        set { state.snapshots = newValue }
    }
    var queue: [State.Batch] {
        get { state.queue }
        set { state.queue = newValue }
    }

    init(folder: URL, clock: Clock, peerID: String, macID: String) async throws {
        self.peerID = peerID
        self.macID = macID
        try await super.init(folder: folder, clock: clock)
    }

    /// `savePersistedState` and `loadPersistedState`
    func saveState() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(state).write(to: stateFile, options: .atomic)
    }

    override func startAgain() async throws {
        try await super.startAgain()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        state = try (try? Data(contentsOf: stateFile)).map { try decoder.decode(State.self, from: $0) } ?? State()
    }

    /// `buildUpdatedPlaylistSnapshot(for:)`
    func snapshot(of playlist: ManualPlaylist) async throws -> SyncPlaylistSnapshot {
        let previous = snapshots[playlist.id] ?? SyncPlaylistSnapshot(
            playlistID: playlist.id, name: "", metadataUpdatedAt: .distantPast, originDeviceID: peerID, entries: []
        )
        return previous.reconciled(with: playlist, originDeviceID: peerID)
    }

    /// `drainPendingOutboundQueue` and `commitAcknowledgedOutboundBatch`
    func drain(_ link: Link, _ peer: inout SyncPeerRecord) async throws {
        while let head = queue.first {
            _ = try await link.push(head.payload)
            for (id, count) in head.baselines { try await database.updatePlayCountSyncedBaseline(trackID: id, baseline: count) }
            try await database.clearPlayStatChanges(ids: head.statIDs)
            try link.maybeStop()
            queue.removeFirst()
            try saveState()
            peer.lastOutSeq = max(peer.lastOutSeq, head.upToSeq)
            try await database.upsertSyncPeer(peer)
        }
    }

    /// `pushOutboundMutations`
    func push(_ link: Link, _ peer: inout SyncPeerRecord) async throws {
        try await drain(link, &peer)
        let entries = try await database.fetchChangeLog(afterSeq: peer.lastOutSeq, limit: 100_000)
        let upTo = max(peer.lastOutSeq, entries.last?.seq ?? 0)
        let stats = try await database.fetchPlayStatChanges(since: nil)
        let played = try await database.fetchTracksWithPendingPlayCountDelta()
        var skips: [UUID: Int] = [:]
        for change in stats where change.skipCountDelta > 0 { skips[change.trackID, default: 0] += change.skipCountDelta }
        var wanted = Set(skips.keys)
        wanted.formUnion(entries.filter { $0.entityType == .track }.compactMap { UUID(uuidString: $0.entityID) })
        var tracks = Dictionary(played.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for track in try await database.fetchTracks(ids: wanted.filter { tracks[$0] == nil }) { tracks[track.id] = track }

        var plays: [SyncPlayCountDelta] = []
        var baselines: [UUID: Int] = [:]
        for id in Set(played.map(\.id)).union(skips.keys) {
            guard let track = tracks[id] else { continue }
            let count = SyncMergeEngine.pendingPlayCountDelta(for: track)
            guard count > 0 || skips[id, default: 0] > 0 else { continue }
            plays.append(SyncPlayCountDelta(
                trackID: id, playCountDelta: count, skipCountDelta: skips[id, default: 0], lastPlayed: track.lastPlayed
            ))
            baselines[id] = track.playCount
        }

        var rated = Set<UUID>(), loved = Set<UUID>(), edited = Set<UUID>()
        var changed = Set<UUID>(), deleted = Set<UUID>(), changedSmart = Set<UUID>(), deletedSmart = Set<UUID>()
        for entry in entries where entry.originDeviceID == "local" || entry.originDeviceID == peerID {
            guard let id = UUID(uuidString: entry.entityID) else { continue }
            switch (entry.entityType, entry.op) {
            case (.track, .rating): rated.insert(id)
            case (.track, .loved): loved.insert(id)
            case (.track, .tagEdit): edited.insert(id)
            case (.track, .upsert):
                guard let track = tracks[id] else { continue }
                if let date = track.ratingUpdatedAt, date >= peer.lastSyncAt ?? .distantPast { rated.insert(id) }
                if let date = track.lovedUpdatedAt, date >= peer.lastSyncAt ?? .distantPast { loved.insert(id) }
                if !track.userEditedFields.isEmpty, track.tagsUpdatedAt != nil { edited.insert(id) }
            case (.manualPlaylist, .delete): changed.remove(id); deleted.insert(id)
            case (.manualPlaylist, _): deleted.remove(id); changed.insert(id)
            case (.smartPlaylist, .delete): changedSmart.remove(id); deletedSmart.insert(id)
            case (.smartPlaylist, _): deletedSmart.remove(id); changedSmart.insert(id)
            default: break
            }
        }
        var tagEdits: [SyncTrackTagEdit] = []
        for id in edited {
            guard let track = tracks[id], !track.userEditedFields.isEmpty else { continue }
            let lyrics = try await database.fetchLyrics(trackID: id)
            tagEdits.append(SyncTrackTagEdit(
                trackID: id, userEditedFields: track.userEditedFields,
                updatedAt: track.tagsUpdatedAt ?? track.dateModified, originDeviceID: peerID,
                title: track.title, artists: track.artists, album: track.album, albumArtists: track.albumArtists,
                genres: track.genres, composers: track.composers, year: track.year,
                comment: track.comment, lyricsPlain: lyrics.plain, lyricsSyncedLRC: lyrics.syncedLRC
            ))
        }
        var playlists: [SyncPlaylistSnapshot] = []
        for id in changed {
            guard let playlist = try await database.fetchManualPlaylist(id: id) else { continue }
            let snapshot = try await snapshot(of: playlist)
            snapshots[id] = snapshot
            playlists.append(snapshot)
        }
        for id in deleted { snapshots.removeValue(forKey: id) }
        var smart: [SmartPlaylist] = []
        for id in changedSmart {
            if let playlist = try await database.fetchSmartPlaylist(id: id) { smart.append(playlist) }
        }
        let ratings = rated.compactMap { id in tracks[id].flatMap { track in track.ratingUpdatedAt.map {
            SyncRatingUpdate(trackID: id, rating: track.rating, updatedAt: $0, originDeviceID: peerID)
        } } }
        let loves = loved.compactMap { id in tracks[id].flatMap { track in track.lovedUpdatedAt.map {
            SyncLovedUpdate(trackID: id, isLoved: track.isLoved, updatedAt: $0, originDeviceID: peerID)
        } } }
        guard !(plays.isEmpty && ratings.isEmpty && loves.isEmpty && playlists.isEmpty && deleted.isEmpty
            && smart.isEmpty && deletedSmart.isEmpty && tagEdits.isEmpty) else {
            peer.lastOutSeq = upTo
            return
        }
        queue = [State.Batch(payload: SyncMutationPushMessage(
            originDeviceID: peerID, playDeltas: plays, ratingUpdates: ratings, lovedUpdates: loves,
            playlistSnapshots: playlists, tagEdits: tagEdits, deletedManualPlaylistIDs: Array(deleted),
            smartPlaylists: smart, deletedSmartPlaylistIDs: Array(deletedSmart)
        ), baselines: baselines, statIDs: stats.map(\.id), upToSeq: upTo)]
        try saveState()
        try link.maybeStop()
        try await drain(link, &peer)
    }

    /// `MobileSyncScheduler.execute` for songs that are on the phone with another content: the Mac has written their tags.
    /// The files themselves are in `RandomSongTransferTests`.
    func transfer(_ songs: [Track], _ link: Link, editDuringSync: () async throws -> Void) async throws {
        for song in songs.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            try await editDuringSync()
            try link.maybeStop()
            guard let existing = try await database.fetchTrack(id: song.id) else { continue }
            try await database.upsertTrack(Self.committed(song, existing: existing), originDeviceID: macID)
        }
    }

    /// `makeCommittedLocalTrack` and `keepNewerPhoneEdits`, word for word where the row is concerned
    static func committed(_ remoteTrack: Track, existing: Track) -> Track {
        var local = remoteTrack
        func isNewer(_ mine: Date?, than theirs: Date?) -> Bool {
            guard let mine else { return false }
            return mine > (theirs ?? .distantPast)
        }
        if isNewer(existing.ratingUpdatedAt, than: local.ratingUpdatedAt) {
            local.rating = existing.rating
            local.ratingUpdatedAt = existing.ratingUpdatedAt
        }
        if isNewer(existing.lovedUpdatedAt, than: local.lovedUpdatedAt) {
            local.isLoved = existing.isLoved
            local.lovedUpdatedAt = existing.lovedUpdatedAt
        }
        if !existing.userEditedFields.isEmpty, isNewer(existing.tagsUpdatedAt, than: local.tagsUpdatedAt) {
            local.copyDescriptiveTags(from: existing)
            local.userEditedFields = existing.userEditedFields
            local.tagsUpdatedAt = existing.tagsUpdatedAt
        }
        if let played = existing.lastPlayed { local.lastPlayed = max(played, local.lastPlayed ?? .distantPast) }
        local.skipCount = max(existing.skipCount, local.skipCount)
        local.resumePositionSeconds = existing.resumePositionSeconds
        local.isSkippedInAutomation = existing.isSkippedInAutomation

        let existingPending = max(0, existing.playCount - existing.playCountSyncedBaseline)
        let remotePreservedPending = remoteTrack.playCountSyncedBaseline >= existing.playCountSyncedBaseline
            && (remoteTrack.playCount - remoteTrack.playCountSyncedBaseline) >= existingPending
        if remotePreservedPending && (remoteTrack.playCountSyncedBaseline > 0 || existingPending > 0) {
            local.playCount = max(remoteTrack.playCount, existing.playCount)
            local.playCountSyncedBaseline = min(remoteTrack.playCountSyncedBaseline, local.playCount)
        } else {
            let macCount = remoteTrack.playCountSyncedBaseline > 0 ? remoteTrack.playCountSyncedBaseline : remoteTrack.playCount
            let remoteIncrease = max(0, macCount - existing.playCountSyncedBaseline)
            local.playCount = existing.playCountSyncedBaseline + remoteIncrease + existingPending
            local.playCountSyncedBaseline = existing.playCountSyncedBaseline + remoteIncrease
        }
        return local
    }

    /// `pullRemoteChanges`. Also returns the songs whose file has to come again.
    func pull(
        _ link: Link, _ peer: inout SyncPeerRecord, editDuringSync: () async throws -> Void
    ) async throws -> (latest: Int64, songs: [Track]) {
        var cursor = peer.lastInSeq
        var full = link.asksForEverything
        var highest = cursor
        var entries: [ChangeLogEntry] = []
        var remoteTracks: [UUID: Track] = [:]
        var remotePlaylists: [UUID: ManualPlaylist] = [:]
        var remoteSnapshots: [UUID: SyncPlaylistSnapshot] = [:]
        var remoteSmart: [UUID: SmartPlaylist] = [:]
        while true {
            let response = try await link.changes(afterSeq: cursor, full: full)
            full = false
            entries += response.entries
            for track in response.tracks { remoteTracks[track.id] = track }
            for playlist in response.manualPlaylists { remotePlaylists[playlist.id] = playlist }
            for snapshot in response.playlistSnapshots { remoteSnapshots[snapshot.playlistID] = snapshot }
            for playlist in response.smartPlaylists { remoteSmart[playlist.id] = playlist }
            guard response.hasMore, let last = response.entries.last?.seq, last > cursor else {
                highest = max(highest, response.entries.last?.seq ?? cursor, response.latestSeq)
                break
            }
            cursor = last
            highest = max(highest, last)
        }

        let known = try await database.fetchTracks(ids: Array(remoteTracks.keys))
        var merged: [Track] = [], songs: [Track] = []
        for local in known {
            guard let remote = remoteTracks[local.id] else { continue }
            let track = SyncMergeEngine.mergePulledTrack(local: local, localPeerID: peerID, remote: remote, remoteOrigin: macID)
            if remote.contentSHA256 == local.contentSHA256 { merged.append(track) } else { songs.append(track) }
        }
        try await editDuringSync()
        try await database.upsertPulledTracks(merged, readAs: known, originDeviceID: macID)
        try link.maybeStop()

        var deleted = Set<UUID>(), deletedSmart = Set<UUID>()
        for entry in entries {
            guard let id = UUID(uuidString: entry.entityID) else { continue }
            switch (entry.entityType, entry.op) {
            case (.manualPlaylist, .delete): deleted.insert(id)
            case (.manualPlaylist, _): deleted.remove(id)
            case (.smartPlaylist, .delete): deletedSmart.insert(id)
            case (.smartPlaylist, _): deletedSmart.remove(id)
            default: break
            }
        }
        for playlist in remotePlaylists.values {
            deleted.remove(playlist.id)
            let remote = try XCTUnwrap(remoteSnapshots[playlist.id])
            if let mine = try await database.fetchManualPlaylist(id: playlist.id) {
                let merged = SyncMergeEngine.mergePlaylist(local: try await snapshot(of: mine), remote: remote)
                snapshots[playlist.id] = merged
                try await database.upsertManualPlaylist(
                    merged.toManualPlaylist(dateCreated: mine.dateCreated), originDeviceID: macID
                )
            } else {
                snapshots[playlist.id] = remote
                try await database.upsertManualPlaylist(playlist, originDeviceID: macID)
            }
            try link.maybeStop()
        }
        for id in deleted {
            try await database.deleteManualPlaylist(id: id, originDeviceID: macID)
            snapshots.removeValue(forKey: id)
        }
        for playlist in remoteSmart.values {
            deletedSmart.remove(playlist.id)
            if let mine = try await database.fetchSmartPlaylist(id: playlist.id), playlist.dateModified < mine.dateModified { continue }
            try await database.upsertSmartPlaylist(playlist, originDeviceID: macID)
        }
        for id in deletedSmart { try await database.deleteSmartPlaylist(id: id, originDeviceID: macID) }
        return (highest, songs)
    }

    /// `syncWithPeer`
    func sync(_ link: Link, editDuringSync: () async throws -> Void) async throws {
        defer { try? saveState() }
        guard var peer = try await database.fetchSyncPeer(peerID: macID) else { throw Broken() }
        try await push(link, &peer)
        try await editDuringSync()
        try link.maybeStop()
        let pulled = try await pull(link, &peer, editDuringSync: editDuringSync)
        try await transfer(pulled.songs, link, editDuringSync: editDuringSync)
        try link.maybeStop()
        // `performSyncSidecarBundle`
        let mine = try await database.fetchLocalSidecarBundle(originDeviceID: peerID, albumNotes: await notes.allNotes())
        try await editDuringSync()
        let theirs = try await link.sidecar(mine)
        try await applySidecar(theirs, to: self, originDeviceID: peerID)
        try link.maybeStop()
        peer.lastInSeq = max(peer.lastInSeq, pulled.latest)
        peer.lastSyncAt = clock.now
        try await database.upsertSyncPeer(peer)
    }
}

/// The part that `AppState.mergeAndExportSKS3SidecarBundle` and `applyRemoteSidecarBundleReturningScoped` share.
@discardableResult
private func applySidecar(_ incoming: SKS3SidecarBundle, to device: Device, originDeviceID: String) async throws -> SKS3SidecarBundle {
    let before = await device.notes.allNotes()
    let local = try await device.database.fetchLocalSidecarBundle(originDeviceID: originDeviceID, albumNotes: before)
    let merged = SidecarMergeEngine.merge(local: local, incoming: incoming)
    try await device.database.applyMergedSidecarBundle(merged)
    let kept = Dictionary(merged.albumNotes.map { ($0.albumKey, $0) }, uniquingKeysWith: { first, _ in first })
    for note in before where kept[note.albumKey] == nil { try await device.notes.delete(forKey: note.albumKey) }
    for note in merged.albumNotes where !before.contains(note) { _ = try await device.notes.save(note) }
    return merged
}

/// Carries messages through the real encoding and loses, repeats or delays them.
private final class Link {
    let server: MacCompanionSyncServer
    let mac: Power
    let phone: Power
    let phoneID: String
    let pageSize: Int
    let trouble: Int
    /// Now and then the phone asks for everything again, as after a change of what to sync.
    let asksForEverything: Bool
    var dice: Dice
    /// Requests whose answer never came; some reach the Mac later.
    var late: [SyncMutationPushMessage] = []
    var lateNotes: [SKS3SidecarBundle] = []
    /// Playlists the Mac was asked to change.
    var listsOnTheWay = Set<UUID>()
    /// What somebody does on the Mac while it works on a push.
    var useMacDuringPush: () async throws -> Void = {}

    init(server: MacCompanionSyncServer, mac: Power, phone: Power, phoneID: String, dice: Dice, trouble: Int) {
        self.server = server
        self.mac = mac
        self.phone = phone
        self.phoneID = phoneID
        self.dice = dice
        self.trouble = trouble
        asksForEverything = self.dice.chance(trouble)
        pageSize = trouble == 0 ? 2000 : self.dice.below(3) == 0 ? 3 : 2000
    }

    /// A phone that has stopped sends nothing more, even when its last step went well.
    func maybeStop() throws { if phone.isOff || dice.chance(trouble) { throw Broken() } }

    /// Whatever a Mac that has just stopped still seems to answer never arrives.
    private func answered<T>(_ work: () async throws -> T) async throws -> T {
        do {
            let answer = try await work()
            if mac.isOff { throw Broken() }
            return answer
        } catch where mac.isOff { throw Broken() }
    }

    private func wire<T: Codable>(_ value: T) throws -> T {
        try SyncFrame.makeJSONDecoder().decode(T.self, from: SyncFrame.makeJSONEncoder().encode(value))
    }

    func push(_ message: SyncMutationPushMessage) async throws -> SyncMutationAckMessage {
        if phone.isOff { throw Broken() }
        if dice.chance(trouble) {
            if dice.chance(50) { late.append(message) }
            throw Broken()
        }
        let sent = try wire(message)
        listsOnTheWay.formUnion(message.playlistSnapshots.map(\.playlistID) + message.smartPlaylists.map(\.id))
        let server = server, phoneID = phoneID
        // Sometimes the phone gives up waiting and sends the same again while the Mac still works on the first one.
        let deliveries = (0..<(dice.chance(trouble) ? 2 : 1)).map { _ in
            Task { try await server.handleMutationPush(sent, fromPeerID: phoneID) }
        }
        // Tag edits are saved by the app itself, which this test only imitates.
        if sent.tagEdits.isEmpty, dice.chance(50) { try await useMacDuringPush() }
        var results: [Result<SyncMutationAckMessage, Error>] = []
        for delivery in deliveries { results.append(await delivery.result) }
        let ack = try await answered { try results.last!.get() }
        if dice.chance(trouble) { _ = try await answered { try await server.handleMutationPush(sent, fromPeerID: phoneID) } }
        try maybeStop()
        return try wire(ack)
    }

    /// `SyncClientSession.fetchChangeLog`
    func changes(afterSeq: Int64, full: Bool) async throws -> SyncChangeLogResponseMessage {
        func ask(_ cursor: String?) async throws -> SyncChangeLogResponseMessage {
            try maybeStop()
            let request = try wire(SyncChangeLogRequestMessage(afterSeq: afterSeq, limit: pageSize, snapshotCursor: cursor))
            let response = try await answered { try await server.handleChangeLog(request, fromPeerID: phoneID) }
            try maybeStop()
            return try wire(response)
        }
        let first = try await ask(full || afterSeq == 0 ? "" : nil)
        var page = first, tracks = first.tracks, snapshots = first.playlistSnapshots
        while let cursor = page.nextSnapshotCursor {
            page = try await ask(cursor)
            tracks += page.tracks
            snapshots += page.playlistSnapshots
        }
        return SyncChangeLogResponseMessage(
            entries: first.entries, latestSeq: first.latestSeq, hasMore: first.hasMore, tracks: tracks,
            manualPlaylists: first.manualPlaylists, smartPlaylists: first.smartPlaylists, playlistSnapshots: snapshots
        )
    }

    func sidecar(_ bundle: SKS3SidecarBundle) async throws -> SKS3SidecarBundle {
        try maybeStop()
        let sent = try wire(bundle)
        if dice.chance(trouble) {
            if dice.chance(50) { lateNotes.append(sent) }
            throw Broken()
        }
        let answer = try await answered { try await server.handleSidecarSync(sent, fromPeerID: phoneID) }
        if dice.chance(trouble) { _ = try await answered { try await server.handleSidecarSync(sent, fromPeerID: phoneID) } }
        try maybeStop()
        return try wire(answer)
    }
}

// MARK: - The world

private final class SyncWorld {
    let seed: UInt64
    var dice: Dice
    let time = Clock(offset: 0)
    let mac: Device
    let phones: [Phone]
    var server: MacCompanionSyncServer
    let folder: URL
    let crashes: Bool
    let writesTags: Bool
    var tracks: [UUID] = []
    var problems: [String] = []
    /// The last connection of each phone.
    var links: [Link] = []
    /// Values that somebody has seen and replaced. None of them may be the last one.
    var replaced: [String: Set<String>] = [:]
    var deletedOnce = Set<String>()
    var everSet = Set<String>()
    var plays: [UUID: Int] = [:]
    var skips: [UUID: Int] = [:]
    var events = 0
    var counter = 0
    var added: [UUID: Set<UUID>] = [:]
    var removed: [UUID: Set<UUID>] = [:]
    /// Songs in a playlist when a device deleted it. An edit on the other device brings the playlist back without them.
    var maybeGone: [UUID: Set<UUID>] = [:]
    /// Songs taken out of a playlist before it was deleted. The device that brings it back may not know of that yet.
    var mayReturn: [UUID: Set<UUID>] = [:]
    /// Playlists whose entries were not saved when an app stopped (MobileSyncManager saves them at the end of a sync, the
    /// Mac a moment after the playlist), or that are sent again because the Mac's answer was not saved. What is removed,
    /// renamed or deleted there before the next sync may come back.
    var unsure = Set<UUID>()
    /// The times of the tag edits that replaced a value.
    var tagTimes: [String: [String: Date]] = [:]
    /// Tags edited on a Mac that writes them into the file. Such an edit gets no time, so an older phone edit wins.
    var untimed = Set<String>()

    init(seed: UInt64, crashes: Bool, phones count: Int) async throws {
        self.seed = seed
        self.crashes = crashes
        dice = Dice(state: seed &* 7_919)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("RandomPhoneSync-\(UUID().uuidString)")
        let skewed = seed % 4 != 0
        func offset(_ dice: inout Dice) -> TimeInterval { skewed ? Double(dice.below(12 * 3600) - 6 * 3600) + 0.123_4 : 0 }
        // The order of the two IDs decides ties, so both orders have to come up.
        let phoneID = seed % 2 == 0 ? "00000000-PHONE" : "FFFFFFFF-PHONE"
        let macID = "88888888-MAC"
        mac = try await Device(folder: folder.appendingPathComponent("mac"), clock: Clock(offset: offset(&dice), shared: time))
        var phones: [Phone] = []
        for index in 0..<count {
            phones.append(try await Phone(
                folder: folder.appendingPathComponent("phone\(index)"), clock: Clock(offset: offset(&dice), shared: time),
                peerID: index == 0 ? phoneID : "\(seed % 3 == 0 ? "1" : "E")-SECOND-PHONE", macID: macID
            ))
        }
        self.phones = phones
        writesTags = seed % 3 == 0
        server = try await Self.startServer(on: mac, writesTags: writesTags, pageBytes: seed % 5 == 0 ? 6_000 : 5_500_000)
        for phone in phones {
            try await mac.database.upsertSyncPeer(SyncPeerRecord(
                peerID: phone.peerID, displayName: "Phone", scope: SyncScopeConfiguration(syncEntireLibrary: true)
            ))
            try await phone.database.upsertSyncPeer(SyncPeerRecord(peerID: macID, displayName: "Mac"))
        }
        var songs: [Track] = []
        for index in 0..<6 {
            let id = uuid()
            tracks.append(id)
            var song = Track(id: id, filePath: "/music/\(index).flac", format: .flac, title: "Song \(index)")
            song.album = "Album \(index % 2)"
            song.contentSHA256 = String(repeating: "\(index)", count: 64)
            song.playCount = index
            songs.append(song)
        }
        try await mac.database.upsertTracks(songs)
        for phone in phones { try await phone.database.upsertTracks(songs.map { var song = $0; song.playCountSyncedBaseline = song.playCount; return song }, originDeviceID: macID) }
        for (index, id) in tracks.enumerated() { plays[id] = index }
        if crashes {
            try await mac.database.watch(mac.power)
            for phone in phones { try await phone.database.watch(phone.power) }
        }
    }

    static func startServer(on mac: Device, writesTags: Bool, pageBytes: Int) async throws -> MacCompanionSyncServer {
        let server = MacCompanionSyncServer(
            database: mac.database, pskStore: InMemorySyncPSKStore(), stateDirectory: mac.folder.appendingPathComponent("state"),
            serverPeerID: "88888888-MAC", serverDisplayName: "Mac", serverDeviceModel: "Mac",
            tagWritePolicyProvider: { writesTags ? .canWriteTags : .neverModifyFiles },
            onTagEditsMerged: { items in
                try await commitOnMac(items.map(\.outcome.mergedTrack), on: mac, writesTags: writesTags)
            },
            onSidecarSync: { bundle, _, _, _, _ in try await applySidecar(bundle, to: mac, originDeviceID: "88888888-MAC") }
        )
        await server.setMaxChangeLogPageBytesForTesting(pageBytes)
        return server
    }

    /// Starts again whatever has stopped.
    func startAgain() async throws {
        if mac.power.isOff { for link in links { unsure.formUnion(link.listsOnTheWay) } }
        for (phone, link) in zip(phones, links) {
            guard phone.power.isOff else { try phone.power.start(); continue }
            unsure.formUnion(link.listsOnTheWay)
            let before = phone.snapshots
            try await phone.startAgain()
            unsure.formUnion(before.filter {
                let saved = phone.snapshots[$0.key]
                return saved?.liveTrackIDs != $0.value.liveTrackIDs || saved?.name != $0.value.name
            }.keys)
        }
        if mac.power.isOff {
            try await mac.startAgain()
            server = try await Self.startServer(on: mac, writesTags: writesTags, pageBytes: seed % 5 == 0 ? 6_000 : 5_500_000)
        } else { try mac.power.start() }
    }

    func link(_ phone: Phone, _ dice: Dice, trouble: Int) -> Link {
        Link(server: server, mac: mac.power, phone: phone.power, phoneID: phone.peerID, dice: dice, trouble: trouble)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    func uuid() -> UUID {
        let a = dice.next(), b = dice.next()
        let hex = String(format: "%016llX%016llX", a, b)
        let c = Array(hex)
        return UUID(uuidString: "\(String(c[0..<8]))-\(String(c[8..<12]))-\(String(c[12..<16]))-\(String(c[16..<20]))-\(String(c[20..<32]))")!
    }

    func text(_ word: String) -> String { counter += 1; return "\(word) \(counter)" }

    /// Notes that `key` changed from one value to another on a device; nil is "not there".
    func changed(_ key: String, from old: String?, to new: String?) {
        if let old { replaced[key, default: []].insert(old) }
        if new == nil { deletedOnce.insert(key) } else { everSet.insert(key) }
    }

    /// The database part of `AppState.commitTagEditsInternal`
    static func commitOnMac(_ updated: [Track], on mac: Device, writesTags: Bool) async throws {
        for var track in updated {
            guard let previous = try await mac.database.fetchTrack(id: track.id) else { continue }
            if writesTags {
                track.userEditedFields = []
                // The next sync finds the new one.
                track.contentSHA256 = SyncSHA256.hashData(Data("\(track.title)|\(track.genres)|\(track.comment ?? "")|\(track.lyricsPlain ?? "")".utf8))
            } else {
                track.userEditedFields = previous.userEditedFields.union(track.userEditedFields)
                    .union(Track.diffEditableFields(from: previous, to: track))
                track.tagsUpdatedAt = SyncMergeEngine.tagEditTime(
                    track.tagsUpdatedAt, previous: previous.tagsUpdatedAt, now: mac.clock.now
                )
            }
            try await mac.database.upsertTracks([track])
        }
    }

    func editTags(_ device: Device, _ id: UUID) async throws {
        guard let old = try await device.database.fetchTrack(id: id) else { return }
        var new = old
        let field: String
        switch dice.below(4) {
        case 0: field = "title"; new.title = text("Title")
        case 1: field = "genres"; new.genres = [text("Genre")]
        case 2: field = "comment"; new.comment = text("Comment")
        default: field = "lyrics"; new.lyricsPlain = text("Words"); new.hasLyricsFlag = nil
        }
        changed("\(field)|\(id)", from: Self.tag(field, old), to: Self.tag(field, new))
        tagTimes["\(field)|\(id)", default: [:]][Self.tag(field, old)] = SyncMergeEngine.nextMonotonicTimestamp(
            after: old.tagsUpdatedAt, now: device.clock.now
        )
        if device === mac {
            if writesTags { untimed.insert("\(field)|\(id)") }
            try await Self.commitOnMac([new], on: mac, writesTags: writesTags)
        } else {
            // `MobileLibraryStore.applyTagEdits`
            let date = SyncMergeEngine.nextMonotonicTimestamp(after: old.tagsUpdatedAt, now: device.clock.now)
            new.userEditedFields.formUnion(Track.diffEditableFields(from: old, to: new))
            new.tagsUpdatedAt = date
            new.dateModified = max(old.dateModified, date)
            try await device.database.upsertTracks([new])
            try await device.database.appendChangeLog(
                entityType: .track, entityID: id.uuidString, op: .tagEdit, updatedAt: date
            )
        }
    }

    static func tag(_ field: String, _ track: Track) -> String {
        switch field {
        case "title": track.title
        case "genres": track.genres.joined()
        case "comment": track.comment ?? ""
        default: track.lyricsPlain ?? ""
        }
    }

    /// Plays and rates some songs on the Mac.
    func useMac() async throws { try await mac.power.whileOn { try await self.useMacNow() } }

    private func useMacNow() async throws {
        for _ in 0..<(1 + dice.below(6)) {
            time.time += 31 // Two plays of a song in the same second count as one.
            guard let track = dice.pick(tracks) else { return }
            if dice.chance(50) {
                try await mac.database.recordPlay(trackID: track, durationPlayed: 30, playedAt: mac.clock.now)
                plays[track, default: 0] += 1
                events += 1
            } else {
                let old = try await mac.database.fetchTrack(id: track)!
                try await mac.database.setRating(trackID: track, rating: dice.below(101), now: mac.clock.now)
                let new = try await mac.database.fetchTrack(id: track)!
                changed("rating|\(track)", from: Self.rating(old), to: Self.rating(new))
            }
        }
    }

    func edit(_ device: Device) async throws { try await device.power.whileOn { try await self.editNow(device) } }

    private func editNow(_ device: Device) async throws {
        time.time += Double(dice.below(2_000_000)) / 1_000
        let database = device.database
        let now = device.clock.now
        guard let track = dice.pick(tracks) else { return }
        func tombstone(_ kind: String, _ id: String, trackID: UUID? = nil, albumKey: String? = nil) async throws {
            try await database.upsertSidecarTombstone(SidecarTombstone(
                entityKind: kind, entityID: id, deletedAt: device.clock.now, trackID: trackID, albumKey: albumKey
            ))
        }
        switch dice.below(22) {
        case 0, 1:
            let old = try await database.fetchTrack(id: track)!
            try await database.setRating(trackID: track, rating: dice.below(101), now: now)
            let new = try await database.fetchTrack(id: track)!
            changed("rating|\(track)", from: Self.rating(old), to: Self.rating(new))
        case 2:
            let old = try await database.fetchTrack(id: track)!
            try await database.setLoved(trackID: track, isLoved: dice.chance(50), now: now)
            let new = try await database.fetchTrack(id: track)!
            changed("heart|\(track)", from: Self.heart(old), to: Self.heart(new))
        case 3, 4:
            let whole = dice.chance(75)
            try await database.recordPlay(trackID: track, completed: whole, durationPlayed: 30, playedAt: now)
            if whole { plays[track, default: 0] += 1 } else { skips[track, default: 0] += 1 }
            events += 1
        case 5, 6, 7: try await editTags(device, track)
        case 8: // A new playlist
            let playlist = ManualPlaylist(id: uuid(), name: text("List"), trackIDs: Array(tracks.prefix(3)), dateCreated: now, dateModified: now)
            try await database.upsertManualPlaylist(playlist)
            added[playlist.id] = Set(playlist.trackIDs)
            changed("playlist|\(playlist.id)", from: nil, to: playlist.name)
        case 9, 10, 11, 12:
            guard var playlist = dice.pick(try await database.fetchManualPlaylists()) else { return }
            switch dice.below(5) {
            case 0:
                let old = playlist.name
                playlist.name = text("List")
                changed("playlist|\(playlist.id)", from: old, to: playlist.name)
            case 1:
                guard let gone = dice.pick(playlist.trackIDs) else { return }
                playlist.trackIDs.removeAll { $0 == gone }
                removed[playlist.id, default: []].insert(gone)
            case 2, 3:
                let new = tracks.filter { !added[playlist.id, default: []].contains($0) }
                guard let song = dice.pick(new) else { return }
                playlist.trackIDs.insert(song, at: dice.below(playlist.trackIDs.count + 1))
                added[playlist.id, default: []].insert(song)
            default:
                if dice.chance(30) {
                    try await database.deleteManualPlaylist(id: playlist.id)
                    deletedOnce.insert("playlist|\(playlist.id)")
                    maybeGone[playlist.id, default: []].formUnion(playlist.trackIDs)
                    mayReturn[playlist.id, default: []].formUnion(removed[playlist.id, default: []])
                    return
                }
                guard playlist.trackIDs.count > 1 else { return }
                playlist.trackIDs.insert(playlist.trackIDs.removeLast(), at: 0)
            }
            playlist.dateModified = now
            try await database.upsertManualPlaylist(playlist)
        case 13:
            if var smart = dice.pick(try await database.fetchSmartPlaylists()) {
                if dice.chance(20) {
                    try await database.deleteSmartPlaylist(id: smart.id)
                    changed("smart|\(smart.id)", from: smart.name, to: nil)
                } else {
                    let old = smart.name
                    smart.name = text("Smart")
                    smart.dateModified = now
                    try await database.upsertSmartPlaylist(smart)
                    changed("smart|\(smart.id)", from: old, to: smart.name)
                }
            } else {
                let smart = SmartPlaylist(id: uuid(), name: text("Smart"), dateCreated: now, dateModified: now)
                try await database.upsertSmartPlaylist(smart)
                changed("smart|\(smart.id)", from: nil, to: smart.name)
            }
        case 14, 15:
            if var loop = dice.pick(try await database.fetchAllPracticeLoops()), dice.chance(70) {
                let old = loop.name
                if dice.chance(30) {
                    try await database.deletePracticeLoop(id: loop.id, now: now)
                    try await tombstone("practice_loop", loop.id.uuidString, trackID: loop.trackID)
                    changed("loop|\(loop.id)", from: old, to: nil)
                } else {
                    loop.name = text("Loop")
                    loop.updatedAt = now
                    try await database.upsertPracticeLoop(loop)
                    changed("loop|\(loop.id)", from: old, to: loop.name)
                }
            } else {
                let loop = TrackPracticeLoop(id: uuid(), trackID: track, trackPath: "", name: text("Loop"), startSeconds: 1, endSeconds: 9, createdAt: now, updatedAt: now)
                try await database.upsertPracticeLoop(loop)
                changed("loop|\(loop.id)", from: nil, to: loop.name)
            }
        case 16, 17:
            if var note = dice.pick(try await database.fetchAllTrackMarginalia()), dice.chance(70) {
                let old = note.note
                if dice.chance(30) {
                    try await database.deleteTrackMarginalia(id: note.id, now: now)
                    try await tombstone("marginalia", note.id.uuidString, trackID: note.trackID)
                    changed("note|\(note.id)", from: old, to: nil)
                } else {
                    note.note = text("Note")
                    note.updatedAt = now
                    try await database.upsertTrackMarginalia(note)
                    changed("note|\(note.id)", from: old, to: note.note)
                }
            } else {
                let note = TrackMarginalia(id: uuid(), trackID: track, timestampSeconds: 5, note: text("Note"), createdAt: now, updatedAt: now)
                try await database.upsertTrackMarginalia(note)
                changed("note|\(note.id)", from: nil, to: note.note)
            }
        case 18:
            counter += 1
            if var mark = dice.pick(try await database.fetchAllBookmarks()), dice.chance(60) {
                if dice.chance(50) {
                    let old = mark.name
                    mark.name = text("Mark")
                    try await database.upsertBookmark(mark, now: now)
                    changed("bookmark|\(mark.id)", from: old, to: mark.name)
                    break
                }
                try await database.deleteBookmark(id: mark.id, now: now)
                try await tombstone("bookmark", mark.id.uuidString, trackID: mark.trackID)
                changed("bookmark|\(mark.id)", from: mark.name, to: nil)
            } else {
                let mark = TrackBookmark(id: uuid(), trackID: track, trackPath: "", positionSeconds: Double(counter), name: text("Mark"), createdAt: now)
                try await database.upsertBookmark(mark)
                changed("bookmark|\(mark.id)", from: nil, to: mark.name)
            }
        case 19:
            let key = "artist|album \(dice.below(2))"
            let old = await device.notes.note(forKey: key)
            let date = try await database.editTime(afterDeletionOf: key, entityKind: "album_note", date: now)
            let gone = old != nil && dice.chance(35)
            let new = try await device.notes.save(
                albumKey: key, albumTitle: "Album", albumArtist: "Artist", note: gone ? "" : text("Album note"), updatedAt: date
            )
            if gone {
                try await database.upsertSidecarTombstone(SidecarTombstone(
                    entityKind: "album_note", entityID: key,
                    deletedAt: SyncMergeEngine.nextMonotonicTimestamp(after: old?.updatedAt, now: now), albumKey: key
                ))
            } else {
                try await database.deleteSidecarTombstone(entityKind: "album_note", entityID: key)
            }
            changed("album|\(key)", from: old?.note, to: new?.note)
        case 20:
            if var edition = dice.pick(try await database.fetchAllPhysicalEditions()), dice.chance(70) {
                let old = edition.title
                if dice.chance(30) {
                    try await database.deletePhysicalEdition(id: edition.id, now: now)
                    if device === mac { try await tombstone("physical_edition", edition.id.uuidString, albumKey: edition.albumKey) }
                    changed("edition|\(edition.id)", from: old, to: nil)
                } else {
                    edition.title = text("Copy")
                    edition.updatedAt = now
                    let links = try await database.fetchPhysicalEditionLinks(editionID: edition.id)
                    try await database.savePhysicalEdition(edition, replaceLinks: true, links: links.map {
                        PhysicalEditionLink(editionID: $0.editionID, trackID: $0.trackID, role: $0.role, createdAt: now)
                    })
                    changed("edition|\(edition.id)", from: old, to: edition.title)
                }
            } else {
                let edition = PhysicalEdition(id: uuid(), albumKey: "a|b", artist: "A", title: text("Copy"), format: .cd, createdAt: now, updatedAt: now)
                try await database.savePhysicalEdition(edition, replaceLinks: true, links: [
                    PhysicalEditionLink(editionID: edition.id, trackID: track, role: .matchedRelease, createdAt: now)
                ])
                changed("edition|\(edition.id)", from: nil, to: edition.title)
            }
        default:
            if let queue = dice.pick(try await database.fetchSavedQueues()), dice.chance(70) {
                if dice.chance(30) {
                    try await database.deleteSavedQueue(id: queue.id, now: now)
                    try await tombstone("saved_queue", queue.id.uuidString)
                    changed("queue|\(queue.id)", from: Self.queue(queue), to: nil)
                } else {
                    var next = queue
                    next.currentPositionSeconds = Double(dice.below(100_000)) / 10
                    next.updatedAt = now
                    try await database.updateSavedQueuePlayback(next)
                    let stored = try await database.fetchSavedQueue(id: queue.id)!
                    changed("queue|\(queue.id)", from: Self.queue(queue), to: Self.queue(stored))
                }
            } else {
                let queue = SavedQueue(id: uuid(), name: text("Queue"), trackIDs: tracks, updatedAt: now)
                try await database.upsertSavedQueue(queue)
                changed("queue|\(queue.id)", from: nil, to: Self.queue(queue))
            }
        }
    }

    static func rating(_ t: Track) -> String { "\(t.rating)@\(stamp(t.ratingUpdatedAt))" }
    static func heart(_ t: Track) -> String { "\(t.isLoved)@\(stamp(t.lovedUpdatedAt))" }
    static func queue(_ q: SavedQueue) -> String { "\(q.name) \(q.currentPositionSeconds)@\(stamp(q.updatedAt))" }
    static func stamp(_ date: Date?) -> String { date.map { String(format: "%.3f", $0.timeIntervalSince1970) } ?? "-" }

    /// Everything the user can see on a device, one line for each thing.
    func contents(_ device: Device) async throws -> [String: String] {
        let database = device.database
        var all: [String: String] = [:]
        for track in try await database.fetchTracks(ids: tracks, includeBlobs: true) {
            all["rating|\(track.id)"] = Self.rating(track)
            all["heart|\(track.id)"] = Self.heart(track)
            all["plays|\(track.id)"] = "\(track.playCount)"
            for field in ["title", "genres", "comment", "lyrics"] { all["\(field)|\(track.id)"] = Self.tag(field, track) }
        }
        for playlist in try await database.fetchManualPlaylists() {
            all["playlist|\(playlist.id)"] = playlist.name
            all["songs|\(playlist.id)"] = playlist.trackIDs.map { "\(tracks.firstIndex(of: $0)!)" }.joined(separator: " ")
        }
        for smart in try await database.fetchSmartPlaylists() { all["smart|\(smart.id)"] = smart.name }
        let bundle = try await database.fetchLocalSidecarBundle(albumNotes: await device.notes.allNotes())
        for loop in bundle.practiceLoops { all["loop|\(loop.id)"] = loop.name }
        for note in bundle.marginalia { all["note|\(note.id)"] = note.note }
        for mark in bundle.bookmarks { all["bookmark|\(mark.id)"] = mark.name }
        for note in bundle.albumNotes { all["album|\(note.albumKey)"] = note.note }
        for edition in bundle.physicalEditions { all["edition|\(edition.id)"] = edition.title }
        for link in bundle.physicalEditionLinks { all["link|\(link.id)"] = "linked" }
        for queue in bundle.savedQueues { all["queue|\(queue.id)"] = Self.queue(queue) }
        all["events"] = "\(bundle.playEvents.count)"
        return all
    }

    var someDevice: Device { dice.chance(50) ? mac : phones.count == 1 ? phones[0] : phones[dice.below(phones.count)] }

    func sync(_ index: Int, isInner: Bool = false) async throws {
        let phone = phones[index], late = links[index].late, lateNotes = links[index].lateNotes
        let link = link(phone, Dice(state: dice.next()), trouble: dice.below(3) * 12)
        link.listsOnTheWay = isInner ? links[index].listsOnTheWay : []
        link.useMacDuringPush = { try await self.useMac() }
        links[index] = link
        if !isInner, dice.chance(50) {
            for message in late { _ = try await server.handleMutationPush(message, fromPeerID: phone.peerID) }
            for message in lateNotes { _ = try await server.handleSidecarSync(message, fromPeerID: phone.peerID) }
        } else {
            link.late = late
            link.lateNotes = lateNotes
        }
        for device in isInner ? [] : [mac, phone] where crashes && dice.chance(40) {
            device.power.willFail(after: dice.below(dice.chance(50) ? 6 : 30), countingTheLast: dice.chance(50))
        }
        do {
            try await phone.sync(link) {
                if self.dice.chance(25) { try await self.edit(self.someDevice) }
                if !isInner, self.phones.count > 1, self.dice.chance(25), !self.mac.power.isOff {
                    try await self.sync(1 - index, isInner: true)
                }
            }
        } catch is Broken {} catch where phone.power.isOff {}
    }

    func calmSync(_ phone: Phone) async throws { try await phone.sync(link(phone, Dice(state: 1), trouble: 0)) {} }

    func run() async throws -> [String] {
        for phone in phones { links.append(link(phone, Dice(state: dice.next()), trouble: 0)) }
        for _ in 0..<(4 + dice.below(10)) {
            for _ in 0..<dice.below(8) { try await edit(someDevice) }
            try await sync(phones.count == 1 ? 0 : dice.below(phones.count))
            try await startAgain()
        }
        for (phone, link) in zip(phones, links) {
            for message in link.late { _ = try await server.handleMutationPush(message, fromPeerID: phone.peerID) }
            for message in link.lateNotes { _ = try await server.handleSidecarSync(message, fromPeerID: phone.peerID) }
        }
        for _ in 0..<3 { for phone in phones { try await calmSync(phone) } }
        let onMac = try await contents(mac)
        var before: [[String: String]] = []
        for (index, phone) in phones.enumerated() {
            let onPhone = try await contents(phone)
            before.append(onPhone)
            for key in Set(onMac.keys).union(onPhone.keys).sorted() where onMac[key] != onPhone[key] {
                if key.hasPrefix("album|"), crashes { continue } // See below.
                // Rarely the order stays different when the Mac's was changed again before the phone's next sync.
                if key.hasPrefix("songs|"), unsure.contains(UUID(uuidString: String(key.suffix(36)))!),
                   onMac[key]?.split(separator: " ").sorted() == onPhone[key]?.split(separator: " ").sorted() { continue }
                problems.append("different: \(key): Mac \(onMac[key] ?? "nothing"), phone \(index) \(onPhone[key] ?? "nothing")")
            }
        }
        let sequence = try await mac.database.latestChangeLogSeq()
        for phone in phones { try await calmSync(phone) }
        let after = try await mac.database.latestChangeLogSeq()
        if try await contents(mac) != onMac { problems.append("a repeated sync changed something on the Mac") }
        for (phone, before) in zip(phones, before) where try await contents(phone) != before {
            problems.append("a repeated sync changed something on a phone")
        }
        if after != sequence { problems.append("a repeated sync wrote \(after - sequence) changes") }

        let finalTagTimes = Dictionary(uniqueKeysWithValues: try await mac.database.fetchTracks(ids: tracks).map {
            ($0.id.uuidString, $0.tagsUpdatedAt ?? .distantPast)
        })
        for (key, old) in replaced.sorted(by: { $0.key < $1.key }) {
            // An edit brings back a playlist that the other device deleted, with the name the editor knew.
            if key.hasPrefix("playlist|"), deletedOnce.contains(key) { continue }
            if key.hasPrefix("playlist|") || key.hasPrefix("smart|"), unsure.contains(UUID(uuidString: String(key.suffix(36)))!) { continue }
            // The file with the album notes keeps whole seconds, so an edit on a slower clock can lose after a restart.
            if key.hasPrefix("album|"), crashes { continue }
            if untimed.contains(key) { continue }
            // Tags have one time for the whole song: a later edit of another field on the other device wins.
            if let last = onMac[key], let edit = tagTimes[key]?[last], edit < finalTagTimes[key.suffix(36).description] ?? .distantPast {
                continue
            }
            if let last = onMac[key], old.contains(last) { problems.append("old value back: \(key): \(last)") }
        }
        for key in everSet.sorted() where onMac[key] == nil && !deletedOnce.contains(key) { problems.append("lost: \(key)") }
        for (id, count) in plays where onMac["plays|\(id)"] != "\(count)" {
            problems.append("plays: \(onMac["plays|\(id)"] ?? "-") instead of \(count)")
        }
        for track in try await mac.database.fetchTracks(ids: tracks) where track.skipCount != skips[track.id, default: 0] {
            problems.append("skips: \(track.skipCount) instead of \(skips[track.id, default: 0])")
        }
        if onMac["events"] != "\(events)" { problems.append("history: \(onMac["events"]!) instead of \(events)") }
        for (id, songs) in added {
            guard let list = try await mac.database.fetchManualPlaylist(id: id) else { continue }
            let wanted = songs.subtracting(removed[id, default: []])
            let found = Set(list.trackIDs)
            // With two phones an edit can also bring back a playlist without what a third device changed after the deletion.
            let isBack = phones.count > 1 && deletedOnce.contains("playlist|\(id)")
            if isBack || unsure.contains(id), list.trackIDs.count == found.count { continue }
            if !found.isSubset(of: wanted.union(mayReturn[id, default: []])) || !wanted.subtracting(maybeGone[id, default: []]).isSubset(of: found)
                || list.trackIDs.count != found.count {
                problems.append("songs in \(list.name): \(list.trackIDs.count) instead of \(wanted.count)")
            }
        }
        return problems
    }
}

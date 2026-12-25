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

    /// Songs are added and deleted on both sides, a drive comes and goes, a folder is removed, and the choice of music
    /// changes on the phone and on the Mac.
    func testSongsComeAndGo() async throws {
        try await play(crashes: true, songsComeAndGo: true, rounds: 6)
    }

    /// The next song gets into "most played" when the first one is deleted. It has not changed itself, so the list of
    /// changes does not name it.
    func testASongThatMovesUpInMostPlayedArrives() async throws {
        let world = try await SyncWorld(seed: 1, crashes: false, phones: 1, songsComeAndGo: true)
        defer { world.cleanUp() }
        let phone = world.phones[0]
        func add(_ title: String, plays: Int) async throws -> UUID {
            var song = Track(id: UUID(), filePath: "/drive/\(title).flac", format: .flac, title: title)
            song.contentSHA256 = SyncSHA256.hashData(Data(title.utf8))
            song.playCount = plays
            try await world.mac.database.upsertTracks([song])
            return song.id
        }
        try await world.calmSync(phone)
        try await world.mac.database.updateSyncPeer(peerID: phone.peerID) { $0.scope = SyncScopeConfiguration(includeMostPlayedCount: 1) }
        let first = try await add("First", plays: 9_000), second = try await add("Second", plays: 8_000)
        for _ in 0..<2 { try await world.calmSync(phone) }
        var there = try await phone.database.fetchTracks(ids: [first, second]).map(\.id)
        XCTAssertEqual(there, [first])

        try await world.mac.database.deleteTracks(ids: [first])
        try await world.calmSync(phone)
        there = try await phone.database.fetchTracks(ids: [second]).map(\.id)
        XCTAssertEqual(there, [second])
        XCTAssertFalse(phone.state.needsFullScopePull, "everything is asked for once, not at every sync")
        let mark = phone.state.lastSelection
        try await world.calmSync(phone)
        XCTAssertEqual(phone.state.lastSelection, mark)
    }

    /// The same with a space limit: the next song fits when a bigger one is gone.
    func testASongThatFitsAfterAnotherIsGoneArrives() async throws {
        let world = try await SyncWorld(seed: 1, crashes: false, phones: 1, songsComeAndGo: true)
        defer { world.cleanUp() }
        let phone = world.phones[0]
        func add(_ title: String, plays: Int) async throws -> UUID {
            var song = Track(id: UUID(), filePath: "/drive/\(title).flac", format: .flac, title: title)
            song.contentSHA256 = SyncSHA256.hashData(Data(title.utf8))
            song.playCount = plays
            song.fileSize = 60_000_000
            try await world.mac.database.upsertTracks([song])
            return song.id
        }
        try await world.calmSync(phone)
        try await world.mac.database.updateSyncPeer(peerID: phone.peerID) {
            $0.scope = SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: 100_000_000)
        }
        let first = try await add("First", plays: 9_000), second = try await add("Second", plays: 8_000)
        for _ in 0..<2 { try await world.calmSync(phone) }
        var there = try await phone.database.fetchTracks(ids: [first, second]).map(\.id)
        XCTAssertEqual(there, [first])

        // Played on the Mac, but there is still no room for it.
        var played = try await world.mac.database.fetchTracks(ids: [second])[0]
        played.playCount += 1
        try await world.mac.database.upsertTracks([played])
        try await world.calmSync(phone)
        there = try await phone.database.fetchTracks(ids: [first, second]).map(\.id)
        XCTAssertEqual(there, [first])

        try await world.mac.database.deleteTracks(ids: [first])
        try await world.calmSync(phone)
        there = try await phone.database.fetchTracks(ids: [second]).map(\.id)
        XCTAssertEqual(there, [second])
        XCTAssertFalse(phone.state.needsFullScopePull, "everything is asked for once, not at every sync")
    }

    /// "Two songs, chosen at random" must not send two others at every sync until the phone is full.
    func testAPlaylistOfRandomSongsSendsTheSameSongsAgain() async throws {
        let world = try await SyncWorld(seed: 1, crashes: false, phones: 1, songsComeAndGo: true)
        defer { world.cleanUp() }
        let phone = world.phones[0]
        let playlist = SmartPlaylist(name: "Surprise", sortBy: .random, limit: SmartPlaylistLimit(amount: 2, unit: .tracks))
        try await world.mac.database.upsertSmartPlaylist(playlist)
        for index in 0..<40 {
            var song = Track(id: UUID(), filePath: "/drive/more \(index).flac", format: .flac, title: "More \(index)")
            song.contentSHA256 = SyncSHA256.hashData(Data("more \(index)".utf8))
            try await world.mac.database.upsertTracks([song])
        }
        let scope = SyncScopeConfiguration(smartPlaylistIDs: [playlist.id])
        let first = Set(try await world.server.resolveScopedLibrary(scope: scope).tracks.map(\.id))
        XCTAssertEqual(first.count, 2)
        for _ in 0..<5 {
            let again = Set(try await world.server.resolveScopedLibrary(scope: scope).tracks.map(\.id))
            XCTAssertEqual(again, first)
        }
        // Another song can take the place of one, never of all.
        var new = Track(id: UUID(), filePath: "/drive/new.flac", format: .flac, title: "New")
        new.contentSHA256 = SyncSHA256.hashData(Data("new".utf8))
        try await world.mac.database.upsertTracks([new])
        let after = Set(try await world.server.resolveScopedLibrary(scope: scope).tracks.map(\.id))
        XCTAssertGreaterThanOrEqual(after.intersection(first).count, 1)
    }

    private func play(crashes: Bool, phones: Int = 1, songsComeAndGo: Bool = false, rounds: Int) async throws {
        let environment = ProcessInfo.processInfo.environment
        let rounds = environment["SONOKEEP_SYNC_ROUNDS"].flatMap(Int.init) ?? rounds
        let first = environment["SONOKEEP_SYNC_SEED"].flatMap(UInt64.init) ?? 1
        for seed in first..<(first + UInt64(rounds)) {
            let world = try await SyncWorld(seed: seed, crashes: crashes, phones: phones, songsComeAndGo: songsComeAndGo)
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
        /// `MobilePeerSyncMetadata`
        var lastSyncedScope: SyncScopeConfiguration?
        var hasUnpushedScopeChange = false
        var scopeUpdatedAt: Date?
        var needsFullScopePull = false
        var lastSelection: String?
        var removedOnDevice = Set<UUID>()
        var tracksToRetry: [Track] = []
        /// Songs the Mac no longer has. They stay until the user has answered.
        var questions = Set<UUID>()
    }
    /// The Mac's songs can change, so the choice of music is part of the sync.
    var hasChoice = false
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
        // Songs deleted from this device are gone from its playlists too. They must stay in the playlist on the Mac.
        var absent = Set(previous.liveTrackIDs).subtracting(playlist.trackIDs)
        if !absent.isEmpty { absent.subtract(try await database.fetchTracks(ids: Array(absent)).map(\.id)) }
        return previous.reconciled(with: playlist, originDeviceID: peerID, absentTrackIDs: absent)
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
        var wanted = Set(stats.map(\.trackID))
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

        let ofDeletedSongs = SyncMergeEngine.unsentChanges(ofDeletedSongsIn: stats, besides: Set(tracks.keys), originDeviceID: peerID)
        plays += ofDeletedSongs.plays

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
        } } } + ofDeletedSongs.ratings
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
    /// Returns the songs that could not come.
    func transfer(_ songs: [Track], _ link: Link, editDuringSync: () async throws -> Void) async throws -> [Track] {
        var failed: [Track] = []
        for song in songs.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            try await editDuringSync()
            try link.maybeStop()
            if state.removedOnDevice.contains(song.id) { continue }
            guard try await link.hasFile(song) else {
                failed.append(song)
                continue
            }
            var new = song
            if let existing = try await database.fetchTrack(id: song.id) {
                new = Self.committed(song, existing: existing)
            } else {
                new.playCountSyncedBaseline = new.playCount
            }
            new.filePath = "/phone/\(song.contentSHA256 ?? "")"
            try await database.upsertTrack(new, originDeviceID: macID)
        }
        return failed
    }

    /// `reconcileScope` and `applyScopeResponse`
    func reconcileChoice(_ link: Link, _ peer: inout SyncPeerRecord) async throws {
        var answer = try await link.scope(nil)
        if state.hasUnpushedScopeChange, state.lastSyncedScope == answer.scope
            || (state.scopeUpdatedAt ?? .distantPast) >= (peer.lastSyncAt ?? .distantPast) {
            answer = try await link.scope(peer.scope)
        }
        if state.lastSyncedScope != answer.scope {
            state.needsFullScopePull = true
            if !state.hasUnpushedScopeChange || answer.scope != peer.scope { state.removedOnDevice = [] }
        }
        if let selection = answer.selection, selection != state.lastSelection { state.needsFullScopePull = true }
        state.lastSelection = answer.selection
        state.hasUnpushedScopeChange = false
        state.lastSyncedScope = answer.scope
        try saveState()
        peer.scope = answer.scope
    }

    /// `updateScope`, out of reach of the Mac
    func choose(_ scope: SyncScopeConfiguration) async throws {
        guard var peer = try await database.fetchSyncPeer(peerID: macID) else { return }
        if peer.scope != scope { state.removedOnDevice = [] }
        peer.scope = scope
        try await database.upsertSyncPeer(peer)
        state.scopeUpdatedAt = SyncMergeEngine.nextMonotonicTimestamp(after: state.scopeUpdatedAt, now: clock.now)
        state.hasUnpushedScopeChange = true
        try saveState()
    }

    /// `MobileLibraryStore.deleteTracks` and `noteTracksRemovedOnDevice`
    func delete(_ id: UUID) async throws {
        _ = try await database.deleteMobileTracks(ids: [id], managedDirectory: nil)
        state.removedOnDevice.insert(id)
        state.tracksToRetry.removeAll { $0.id == id }
        try saveState()
    }

    /// `confirmPendingDeletions` and `dismissPendingDeletions`
    func answer(_ id: UUID, delete: Bool) async throws {
        if delete { _ = try await database.deleteMobileTracks(ids: [id], managedDirectory: nil) }
        state.questions.remove(id)
        try saveState()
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

        let plays = SyncMergeEngine.playCounts(ofArrived: remoteTrack, onto: existing)
        local.playCount = plays.count
        local.playCountSyncedBaseline = plays.baseline
        return local
    }

    /// The same in `MobileSyncManager`
    func putBackIntoPlaylists(_ returning: Set<UUID>) async throws {
        for snapshot in Array(snapshots.values) where !returning.isDisjoint(with: snapshot.liveTrackIDs) {
            guard var playlist = try await database.fetchManualPlaylist(id: snapshot.playlistID) else { continue }
            let whole = try await self.snapshot(of: playlist).liveTrackIDs
            guard whole != playlist.trackIDs else { continue }
            playlist.trackIDs = whole
            try await database.upsertManualPlaylist(playlist, originDeviceID: macID)
        }
    }

    /// `pullRemoteChanges`. Also returns the songs whose file has to come again.
    func pull(
        _ link: Link, _ peer: inout SyncPeerRecord, editDuringSync: () async throws -> Void
    ) async throws -> (latest: Int64, songs: [Track], mentioned: Set<UUID>, replaced: Set<UUID>) {
        var cursor = peer.lastInSeq
        let isFull = state.needsFullScopePull
        var full = isFull || link.asksForEverything
        var mayNeedMore = hasChoice && !isFull && !peer.scope.syncEntireLibrary
        var highest = cursor
        var entries: [ChangeLogEntry] = []
        var remoteTracks: [UUID: Track] = [:]
        var remotePlaylists: [UUID: ManualPlaylist] = [:]
        var remoteSnapshots: [UUID: SyncPlaylistSnapshot] = [:]
        var remoteSmart: [UUID: SmartPlaylist] = [:]
        var leftOut = Set<UUID>()
        while true {
            let response = try await link.changes(afterSeq: cursor, full: full)
            full = false
            entries += response.entries
            for track in response.tracks { remoteTracks[track.id] = track }
            leftOut.subtract(response.tracks.map(\.id))
            leftOut.formUnion(response.leftOutByLimit)
            for playlist in response.manualPlaylists { remotePlaylists[playlist.id] = playlist }
            for snapshot in response.playlistSnapshots { remoteSnapshots[snapshot.playlistID] = snapshot }
            for playlist in response.smartPlaylists { remoteSmart[playlist.id] = playlist }
            guard response.hasMore, let last = response.entries.last?.seq, last > cursor else {
                highest = max(highest, response.entries.last?.seq ?? cursor, response.latestSeq)
                // `playlistsNeedMoreSongs`
                if mayNeedMore {
                    mayNeedMore = false
                    let needed = Set(remotePlaylists.values.flatMap(\.trackIDs)).subtracting(remoteTracks.keys)
                    if try await database.fetchTracks(ids: Array(needed)).count < needed.count {
                        full = true
                        cursor = highest
                        continue
                    }
                }
                break
            }
            cursor = last
            highest = max(highest, last)
        }

        let mentioned = Set(entries.filter { $0.entityType == .track }.compactMap { UUID(uuidString: $0.entityID) }).union(remoteTracks.keys)
        let known = try await database.fetchTracks(ids: Array(mentioned))
        var here = Dictionary(uniqueKeysWithValues: known.map { ($0.id, $0) })
        if !state.questions.isDisjoint(with: remoteTracks.keys) {
            state.questions.subtract(remoteTracks.keys)
            try saveState()
        }
        var merged: [UUID: Track] = [:], songs: [Track] = [], returning = Set<UUID>()
        for remote in remoteTracks.values {
            guard let local = here[remote.id] else {
                if !state.removedOnDevice.contains(remote.id), !leftOut.contains(remote.id) {
                    songs.append(remote)
                    returning.insert(remote.id)
                }
                continue
            }
            let track = SyncMergeEngine.mergePulledTrack(local: local, localPeerID: peerID, remote: remote, remoteOrigin: macID)
            if remote.contentSHA256 == local.contentSHA256 { merged[track.id] = track } else { songs.append(track) }
        }
        try await putBackIntoPlaylists(returning)
        // Songs that are away or not chosen come only as an entry.
        struct Payload: Decodable { var rating: Int?; var isLoved: Bool?; var updatedAt: Date? }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        for entry in entries where entry.entityType == .track {
            guard let id = UUID(uuidString: entry.entityID), var local = here[id] else { continue }
            if entry.op == .delete { state.questions.insert(id) }
            guard remoteTracks[id] == nil, let payload = try? decoder.decode(Payload.self, from: Data(entry.payloadJSON.utf8)) else { continue }
            let date = payload.updatedAt ?? entry.updatedAt
            if entry.op == .rating, let rating = payload.rating {
                let new = SyncMergeEngine.mergeRating(
                    localRating: local.rating, localUpdatedAt: local.ratingUpdatedAt, localOriginDeviceID: peerID,
                    incoming: SyncRatingUpdate(trackID: id, rating: rating, updatedAt: date, originDeviceID: entry.originDeviceID)
                )
                guard new.didChange else { continue }
                local.rating = new.rating
                local.ratingUpdatedAt = new.updatedAt
            } else if entry.op == .loved, let isLoved = payload.isLoved {
                let new = SyncMergeEngine.mergeLoved(
                    localIsLoved: local.isLoved, localUpdatedAt: local.lovedUpdatedAt, localOriginDeviceID: peerID,
                    incoming: SyncLovedUpdate(trackID: id, isLoved: isLoved, updatedAt: date, originDeviceID: entry.originDeviceID)
                )
                guard new.didChange else { continue }
                local.isLoved = new.isLoved
                local.lovedUpdatedAt = new.updatedAt
            } else { continue }
            here[id] = local
            merged[id] = local
        }
        try await editDuringSync()
        try await database.upsertPulledTracks(Array(merged.values), readAs: known, originDeviceID: macID)
        if !state.questions.isEmpty { try saveState() }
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
        try saveState()
        for playlist in remoteSmart.values {
            deletedSmart.remove(playlist.id)
            if let mine = try await database.fetchSmartPlaylist(id: playlist.id), playlist.dateModified < mine.dateModified { continue }
            try await database.upsertSmartPlaylist(playlist, originDeviceID: macID)
        }
        for id in deletedSmart { try await database.deleteSmartPlaylist(id: id, originDeviceID: macID) }
        let gone = entries.filter { $0.entityType == .track && $0.op == .delete }.compactMap { UUID(uuidString: $0.entityID) }
        return (highest, songs, mentioned, Set(remoteTracks.keys).union(gone))
    }

    /// `syncWithPeer`
    func sync(_ link: Link, editDuringSync: () async throws -> Void) async throws {
        defer { try? saveState() }
        guard var peer = try await database.fetchSyncPeer(peerID: macID) else { throw Broken() }
        if hasChoice { try await reconcileChoice(link, &peer) }
        try await push(link, &peer)
        try await editDuringSync()
        try link.maybeStop()
        let isFull = state.needsFullScopePull
        let pulled = try await pull(link, &peer, editDuringSync: editDuringSync)
        let again = isFull ? [] : state.tracksToRetry.filter { !pulled.replaced.contains($0.id) }
        let failed = try await transfer(pulled.songs + again, link, editDuringSync: editDuringSync)
        try link.maybeStop()
        // `performSyncSidecarBundle`
        if !hasChoice {
            let mine = try await database.fetchLocalSidecarBundle(originDeviceID: peerID, albumNotes: await notes.allNotes())
            try await editDuringSync()
            let theirs = try await link.sidecar(mine)
            try await applySidecar(theirs, to: self, originDeviceID: peerID)
            try link.maybeStop()
        }
        peer.lastInSeq = max(peer.lastInSeq, pulled.latest)
        peer.lastSyncAt = clock.now
        try await database.upsertSyncPeer(peer)
        if !state.hasUnpushedScopeChange { state.needsFullScopePull = again.contains { pulled.mentioned.contains($0.id) } }
        state.tracksToRetry = failed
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
    let macDatabase: LibraryDatabase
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

    init(server: MacCompanionSyncServer, mac: Device, phone: Power, phoneID: String, dice: Dice, trouble: Int) {
        self.server = server
        self.mac = mac.power
        macDatabase = mac.database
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
            manualPlaylists: first.manualPlaylists, smartPlaylists: first.smartPlaylists, playlistSnapshots: snapshots,
            leftOutByLimit: first.leftOutByLimit
        )
    }

    /// `getScope`, or `updateScope` with a new choice
    func scope(_ new: SyncScopeConfiguration?) async throws -> SyncScopeResponseMessage {
        try maybeStop()
        let answer = try await answered {
            if let new { return try await server.handleScopeUpdate(wire(SyncScopeUpdateMessage(peerID: phoneID, scope: new)), fromPeerID: phoneID) }
            return try await server.handleScopeGet(SyncScopeGetMessage(peerID: phoneID), fromPeerID: phoneID)
        }
        try maybeStop()
        return try wire(answer)
    }

    /// Whether the Mac can send the file now. A drive that is away has none.
    func hasFile(_ song: Track) async throws -> Bool {
        if mac.isOff { throw Broken() }
        guard let hash = song.contentSHA256, let track = try await macDatabase.fetchTrack(contentSHA256: hash) else { return false }
        return !track.isOffline && !dice.chance(trouble)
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
    let songsComeAndGo: Bool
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
    /// Playlists on their way when an app stopped: the Mac saves their entries a moment after the playlist, or they are sent
    /// again because the Mac's answer was not saved. What is removed, renamed or deleted there before the next sync may
    /// come back.
    var unsure = Set<UUID>()
    let sources = [UUID(), UUID()]
    /// Songs on the phone, and those the user took away there. A new choice of music asks for them again.
    var onPhone = Set<UUID>(), takenAway = Set<UUID>()
    /// Songs that were deleted on either side at some time.
    var deletedOnPhone = Set<UUID>(), deletedOnMac = Set<UUID>()
    /// Songs the user wants to keep although the Mac has deleted them.
    var kept = Set<UUID>()
    /// Other music was chosen on the Mac and the phone does not know yet: what is deleted there now may still come again.
    var macChose = false
    /// The times of the tag edits that replaced a value.
    var tagTimes: [String: [String: Date]] = [:]
    /// Tags edited on a Mac that writes them into the file. Such an edit gets no time, so an older phone edit wins.
    var untimed = Set<String>()

    init(seed: UInt64, crashes: Bool, phones count: Int, songsComeAndGo: Bool) async throws {
        self.seed = seed
        self.crashes = crashes
        self.songsComeAndGo = songsComeAndGo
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
            song.fileSize = 1_000_000
            song.album = "Album \(index % 2)"
            song.contentSHA256 = String(repeating: "\(index)", count: 64)
            song.playCount = index
            songs.append(song)
        }
        try await mac.database.upsertTracks(songs)
        for phone in phones { try await phone.database.upsertTracks(songs.map { var song = $0; song.playCountSyncedBaseline = song.playCount; return song }, originDeviceID: macID) }
        for (index, id) in tracks.enumerated() { plays[id] = index }
        if songsComeAndGo {
            for (index, source) in sources.enumerated() {
                try await mac.database.upsertSource(LibrarySource(id: source, name: "Drive \(index)", rootPath: "/drive\(index)"))
            }
            for phone in phones {
                phone.hasChoice = true
                phone.state.lastSyncedScope = SyncScopeConfiguration(syncEntireLibrary: true)
                try await phone.choose(SyncScopeConfiguration(syncEntireLibrary: true))
            }
        }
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
            try await phone.startAgain()
        }
        if mac.power.isOff {
            try await mac.startAgain()
            server = try await Self.startServer(on: mac, writesTags: writesTags, pageBytes: seed % 5 == 0 ? 6_000 : 5_500_000)
        } else { try mac.power.start() }
    }

    func link(_ phone: Phone, _ dice: Dice, trouble: Int) -> Link {
        Link(server: server, mac: mac, phone: phone.power, phoneID: phone.peerID, dice: dice, trouble: trouble)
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

    func present(on device: Device) async throws -> [UUID] {
        songsComeAndGo ? try await device.database.fetchTracks(ids: tracks).map(\.id).sorted { $0.uuidString < $1.uuidString } : tracks
    }

    /// Adds, deletes or hides songs, or chooses other music.
    private func comeAndGo(_ device: Device) async throws {
        let songs = try await present(on: device)
        if let phone = device as? Phone {
            switch dice.below(5) {
            case 0, 1:
                guard let id = dice.pick(songs) else { return }
                // The Mac never hears that the song was put there when it goes before the next sync.
                for list in try await phone.database.fetchManualPlaylists()
                where list.trackIDs.contains(id) && phone.snapshots[list.id]?.liveTrackIDs.contains(id) != true {
                    removed[list.id, default: []].insert(id)
                }
                try await phone.delete(id)
                if !macChose { takenAway.insert(id) }
                deletedOnPhone.insert(id)
                onPhone.remove(id)
            case 2, 3:
                guard let id = dice.pick(phone.state.questions.sorted { $0.uuidString < $1.uuidString }) else { return }
                if try await mac.database.fetchTrack(id: id) != nil { problems.append("a question about a song the Mac still has") }
                let yes = dice.chance(50)
                try await phone.answer(id, delete: yes)
                if yes { kept.remove(id) } else { kept.insert(id) }
                if yes {
                    deletedOnPhone.insert(id)
                    onPhone.remove(id)
                }
            default:
                try await phone.choose(try await choice())
                takenAway = []
            }
            return
        }
        switch dice.below(9) {
        case 0, 1, 2:
            let id = uuid(), index = tracks.count
            tracks.append(id)
            var song = Track(id: id, filePath: "/drive/\(index).flac", format: .flac, title: "Song \(index)")
            song.fileSize = 1_000_000
            song.sourceID = dice.pick(sources)
            song.album = "Album \(index % 2)"
            song.artists = ["Artist \(index % 3)"]
            song.contentSHA256 = SyncSHA256.hashData(Data(id.uuidString.utf8))
            try await mac.database.upsertTracks([song])
            plays[id] = 0
        case 3, 4:
            guard let id = dice.pick(songs) else { return }
            try await gone([id])
            try await mac.database.deleteTracks(ids: [id])
        case 5, 6:
            guard let source = dice.pick(sources) else { return }
            let isOnline = try await mac.database.fetchSource(id: source)?.isOnline ?? false
            try await mac.database.markSourceOffline(sourceID: source, isOffline: isOnline)
        case 7:
            guard dice.chance(40), let source = dice.pick(sources), let folder = try await mac.database.fetchSource(id: source) else { return }
            try await gone(try await mac.database.fetchTracks(ids: tracks).filter { $0.sourceID == source }.map(\.id))
            try await mac.database.deleteSource(id: source, deleteTracks: true)
            try await mac.database.upsertSource(folder)
        default:
            let scope = try await choice()
            try await mac.database.updateSyncPeer(peerID: phones[0].peerID) { $0.scope = scope }
            macChose = true
            takenAway = []
        }
    }

    private func gone(_ ids: [UUID]) async throws {
        deletedOnMac.formUnion(ids)
        for list in try await mac.database.fetchManualPlaylists() {
            for id in ids where list.trackIDs.contains(id) { removed[list.id, default: []].insert(id) }
        }
    }

    private func choice() async throws -> SyncScopeConfiguration {
        switch dice.below(7) {
        case 0: SyncScopeConfiguration(syncEntireLibrary: true)
        case 6: SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: Int64(2 + dice.below(5)) * 1_000_000)
        case 4: SyncScopeConfiguration(includeMostPlayedCount: 1 + dice.below(3))
        case 5: SyncScopeConfiguration(artistNames: ["Artist 1"], includeRecentlyAddedCount: 1 + dice.below(3))
        case 1: SyncScopeConfiguration(artistNames: ["Artist \(dice.below(3))"])
        case 2: SyncScopeConfiguration(artistNames: ["Artist 0"], manualPlaylistIDs: Set(try await mac.database.fetchManualPlaylists().prefix(2).map(\.id)))
        default: SyncScopeConfiguration(syncEntireLibrary: true, keepScreenAwakeWhileSyncing: dice.chance(50))
        }
    }

    /// Nothing the phone had may be missing unless somebody there deleted it, and nothing deleted there may be back.
    private func checkPhone(_ when: String) async throws {
        let phone = phones[0], now = Set(try await present(on: phone))
        for id in onPhone.subtracting(now) { problems.append("\(when): song \(tracks.firstIndex(of: id)!) went without a question") }
        for id in now.subtracting(onPhone).intersection(takenAway) { problems.append("\(when): deleted song \(tracks.firstIndex(of: id)!) came back") }
        onPhone = now
        if phone.state.lastSyncedScope == (try await mac.database.fetchSyncPeer(peerID: phone.peerID)?.scope) { macChose = false }
        for id in phone.state.questions where try await mac.database.fetchTrack(id: id) != nil {
            problems.append("\(when): a question about song \(tracks.firstIndex(of: id)!), which the Mac has")
        }
    }

    /// Plays and rates some songs on the Mac.
    func useMac() async throws { try await mac.power.whileOn { try await self.useMacNow() } }

    private func useMacNow() async throws {
        let present = try await present(on: mac)
        for _ in 0..<(1 + dice.below(6)) {
            time.time += 31 // Two plays of a song in the same second count as one.
            guard let track = dice.pick(present) else { return }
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
        if songsComeAndGo, dice.chance(35) { return try await comeAndGo(device) }
        let present = try await present(on: device)
        guard let track = dice.pick(present) else { return }
        func tombstone(_ kind: String, _ id: String, trackID: UUID? = nil, albumKey: String? = nil) async throws {
            try await database.upsertSidecarTombstone(SidecarTombstone(
                entityKind: kind, entityID: id, deletedAt: device.clock.now, trackID: trackID, albumKey: albumKey
            ))
        }
        switch dice.below(songsComeAndGo ? 13 : 22) {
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
            let playlist = ManualPlaylist(id: uuid(), name: text("List"), trackIDs: Array(present.prefix(3)), dateCreated: now, dateModified: now)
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
                let new = present.filter { !added[playlist.id, default: []].contains($0) }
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
            all["skips|\(track.id)"] = "\(track.skipCount)"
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

    /// With nothing in the way any more, the phone has all chosen music and both sides agree about every song they share.
    private func finishSongs() async throws -> [String] {
        let phone = phones[0]
        for source in sources { try await mac.database.markSourceOffline(sourceID: source, isOffline: false) }
        for _ in 0..<3 { try await calmSync(phone) }
        try await checkPhone("chosen music")
        if let peer = try await mac.database.fetchSyncPeer(peerID: phone.peerID) {
            let chosen = Set(try await server.resolveScopedLibrary(scope: peer.scope).tracks.map(\.id))
            // A song deleted on the phone stays away, also when another choice is made there and taken back.
            for id in chosen.subtracting(onPhone).subtracting(deletedOnPhone) {
                problems.append("chosen song \(tracks.firstIndex(of: id)!) is missing")
            }
        }
        // Then everything, which also asks for the songs again that were deleted on the phone.
        try await phone.choose(SyncScopeConfiguration(syncEntireLibrary: true, albumKeys: ["everything"]))
        takenAway = []
        for _ in 0..<3 { try await calmSync(phone) }
        try await checkPhone("everything")
        let onMac = try await contents(mac), there = try await contents(phone)
        let macSongs = Set(try await present(on: mac))
        for id in macSongs.subtracting(onPhone) { problems.append("song \(tracks.firstIndex(of: id)!) never arrived") }
        for key in Set(onMac.keys).union(there.keys).sorted() where onMac[key] != there[key] {
            let id = UUID(uuidString: String(key.suffix(36)))
            if key == "events" || id.map({ deletedOnMac.contains($0) }) == true { continue }
            if key.hasPrefix("songs|") {
                // The phone keeps a playlist entry of a song that is still there but gone from the Mac.
                let ofMac = Set(macSongs.map { "\(tracks.firstIndex(of: $0)!)" })
                func shared(_ all: [String: String]) -> [String]? { all[key]?.split(separator: " ").map(String.init).filter { ofMac.contains($0) } }
                if shared(onMac) == shared(there) || unsure.contains(id!) && shared(onMac)?.sorted() == shared(there)?.sorted() { continue }
            }
            problems.append("different: \(key): Mac \(onMac[key] ?? "nothing"), phone \(there[key] ?? "nothing")")
        }
        let asked = phone.state.questions
        for id in deletedOnMac where onPhone.contains(id) && !asked.contains(id) && !kept.contains(id) {
            problems.append("no question about song \(tracks.firstIndex(of: id)!)")
        }
        for (id, count) in plays where macSongs.contains(id) {
            let found = Int(onMac["plays|\(id)"]!)!
            if found != count {
                problems.append("plays of song \(tracks.firstIndex(of: id)!): \(found) instead of \(count)")
            }
        }
        for (id, songs) in added where !unsure.contains(id) && !deletedOnce.contains("playlist|\(id)") {
            guard let list = try await mac.database.fetchManualPlaylist(id: id) else { problems.append("lost playlist"); continue }
            for song in songs.subtracting(removed[id, default: []]).intersection(macSongs) where !list.trackIDs.contains(song) {
                problems.append("song \(tracks.firstIndex(of: song)!) is gone from \(list.name)")
            }
            if Set(list.trackIDs).count != list.trackIDs.count { problems.append("a song twice in \(list.name)") }
        }
        return problems
    }

    func calmSync(_ phone: Phone) async throws { try await phone.sync(link(phone, Dice(state: 1), trouble: 0)) {} }

    func run() async throws -> [String] {
        for phone in phones { links.append(link(phone, Dice(state: dice.next()), trouble: 0)) }
        if songsComeAndGo { onPhone = Set(tracks) }
        for index in 0..<(4 + dice.below(10)) {
            for _ in 0..<dice.below(8) { try await edit(someDevice) }
            try await sync(phones.count == 1 ? 0 : dice.below(phones.count))
            try await startAgain()
            if songsComeAndGo { try await checkPhone("sync \(index)") }
        }
        if songsComeAndGo { return try await finishSongs() }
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

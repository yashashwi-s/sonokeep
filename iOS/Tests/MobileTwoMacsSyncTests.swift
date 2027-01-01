import Foundation
import Network
import SonoKeepCore
import SonoKeepSync
import XCTest
@testable import SonoKeep

/// A Mac with a few songs that counts plays the way the real one does.
private actor SmallMac: SyncServerHandler {
    let serverPeerID: String
    let serverDisplayName: String
    let serverDeviceModel = "Mac15,10"
    private let folder: URL
    private var songs: [UUID: Track] = [:]
    private var changes: [ChangeLogEntry] = []
    private var applied = Set<UUID>()
    private var losesNextAnswer = false
    private var removed: [UUID: Track] = [:]
    private var backup: (songs: [UUID: Track], changes: [ChangeLogEntry]) = ([:], [])
    private(set) var pushes = 0
    /// What the phone is to have, and the songs that belong to it. Without it, everything.
    private var choice: (scope: SyncScopeConfiguration, songs: Set<UUID>)?
    /// Plays and notes. A test puts an older backup in its place.
    private var history: LibraryDatabase?
    private(set) var playsSent: [Int] = []
    private(set) var fieldsSent: [Set<String>] = []
    private(set) var earlierDatesSent: [[String: Date]?] = []

    init(name: String, folder: URL) {
        serverPeerID = "mac-\(name)-\(UUID().uuidString)"
        serverDisplayName = name
        self.folder = folder.appendingPathComponent(name, isDirectory: true)
    }

    func plays(_ id: UUID) -> Int { songs[id]?.playCount ?? -1 }
    func loseNextAnswer() { losesNextAnswer = true }
    func choose(_ scope: SyncScopeConfiguration, songs: Set<UUID>) { choice = (scope, songs) }
    private var chosenSongs: [Track] { songs.values.filter { choice?.songs.contains($0.id) ?? true } }
    private var scopeAnswer: SyncScopeResponseMessage {
        SyncScopeResponseMessage(
            scope: choice?.scope ?? SyncScopeConfiguration(syncEntireLibrary: true), matchedTrackCount: chosenSongs.count
        )
    }
    func rating(_ id: UUID) -> Int { songs[id]?.rating ?? -1 }
    func setHistory(_ new: LibraryDatabase?) { history = new }
    /// An edit that stays in the library, because the Mac never changes files.
    func type(comment: String, for id: UUID) {
        songs[id]?.comment = comment
        songs[id]?.userEditedFields = [TrackMetadataField.comment.rawValue]
        songs[id]?.tagsUpdatedAt = Date()
    }
    func clearWordsAndCover(of id: UUID) {
        songs[id]?.lyricsPlain = nil
        songs[id]?.hasFrontCover = false
        songs[id]?.userEditedFields = [TrackMetadataField.lyrics.rawValue, TrackMetadataField.artwork.rawValue]
        songs[id]?.tagsUpdatedAt = Date()
    }
    func handleSidecarSync(_ bundle: SKS3SidecarBundle, fromPeerID: String) async throws -> SKS3SidecarBundle {
        guard let history, let known = bundle.knownMark else { return SKS3SidecarBundle(originDeviceID: serverPeerID) }
        let before = try await history.sidecarMark(albumNotes: []), last = try await history.lastPlay(ofMark: known)
        if bundle.isQuestion { return SKS3SidecarBundle(originDeviceID: serverPeerID, mark: last == nil ? "" : before) }
        playsSent.append(bundle.playEvents.count)
        var all = SidecarMergeEngine.merge(local: try await history.fetchLocalSidecarBundle(playsAfter: last), incoming: bundle)
        try await history.applyMergedSidecarBundle(all)
        let after = try await history.sidecarMark(albumNotes: [])
        all.mark = last == nil && !known.isEmpty ? "" : after == before ? after : nil
        return all
    }
    func makeBackup() { backup = (songs, changes) }
    func putBackupBack() { (songs, changes) = backup }
    /// Takes a song out of the library, and brings it back as it was, like Undo.
    func remove(_ id: UUID) {
        removed[id] = songs.removeValue(forKey: id)
        note(id, .delete)
    }
    func undoRemoval(_ id: UUID) {
        songs[id] = removed.removeValue(forKey: id)
        note(id, .upsert)
    }
    private func note(_ id: UUID, _ op: ChangeLogOperation) {
        changes.append(ChangeLogEntry(
            seq: Int64(changes.count + 1), entityType: .track, entityID: id.uuidString, op: op, updatedAt: Date()
        ))
    }

    /// Adds a song, or puts another file and more plays in its place.
    func put(_ id: UUID, file: String, plays: Int) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = Data(file.utf8), url = folder.appendingPathComponent("\(id.uuidString).flac")
        try data.write(to: url)
        songs[id] = Track(
            id: id, filePath: url.path, fileSize: Int64(data.count), format: .flac, title: "Song",
            playCount: plays, contentSHA256: SyncSHA256.hashData(data)
        )
        changes.append(ChangeLogEntry(
            seq: Int64(changes.count + 1), entityType: .track, entityID: id.uuidString, op: .upsert, updatedAt: Date()
        ))
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(
            peerID: serverPeerID, displayName: serverDisplayName, deviceModel: serverDeviceModel,
            latestChangeSeq: Int64(changes.count)
        )
    }
    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        scopeAnswer
    }
    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        scopeAnswer
    }
    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        let entries = Array(changes.filter { $0.seq > req.afterSeq }.prefix(req.limit))
        let changed = Set(entries.map(\.entityID))
        let everything = req.afterSeq == 0 || req.snapshotCursor != nil
        return SyncChangeLogResponseMessage(
            entries: entries, latestSeq: Int64(changes.count),
            tracks: chosenSongs.filter { everything || changed.contains($0.id.uuidString) }
        )
    }
    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        pushes += 1
        let isNew = applied.insert(req.batchID).inserted
        fieldsSent += req.tagEdits.map(\.userEditedFields)
        earlierDatesSent += req.tagEdits.map(\.earlierFieldDates)
        for delta in isNew ? req.playDeltas : [] {
            guard var song = songs[delta.trackID] else { continue }
            song.playCount += delta.playCountDelta
            songs[song.id] = song
            changes.append(ChangeLogEntry(
                seq: Int64(changes.count + 1), entityType: .track, entityID: song.id.uuidString, op: .upsert, updatedAt: Date()
            ))
        }
        for update in isNew ? req.ratingUpdates : [] {
            guard var song = songs[update.trackID], update.updatedAt > song.ratingUpdatedAt ?? .distantPast else { continue }
            song.rating = update.rating
            song.ratingUpdatedAt = update.updatedAt
            songs[song.id] = song
            changes.append(ChangeLogEntry(
                seq: Int64(changes.count + 1), entityType: .track, entityID: song.id.uuidString, op: .upsert, updatedAt: Date()
            ))
        }
        if losesNextAnswer {
            losesNextAnswer = false
            throw SyncErrorMessage(code: .protocolViolation, message: "The answer got lost")
        }
        return SyncMutationAckMessage(
            batchID: req.batchID, alreadyApplied: !isNew, appliedCount: isNew ? req.playDeltas.count : 0,
            serverLatestSeq: Int64(changes.count)
        )
    }
    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        guard let song = songs.values.first(where: { $0.contentSHA256 == req.contentSHA256 }) else {
            throw SyncErrorMessage(code: .fileNotFound, message: "No such file")
        }
        return try FileChunkReader(fileURL: URL(fileURLWithPath: song.filePath), contentSHA256: req.contentSHA256)
            .readChunk(byteOffset: req.byteOffset, maxLength: req.maxLength)
    }
    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "No cover")
    }
}

/// One phone with two Macs. What is played on the phone belongs to each Mac that has the song, once.
@MainActor
final class MobileTwoMacsSyncTests: XCTestCase {
    private var folder: URL!
    private var database: LibraryDatabase!
    private var manager: MobileSyncManager!
    private var listeners: [SyncServerListener] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MobileTwoMacs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = try LibraryDatabase(url: folder.appendingPathComponent("phone.sqlite"))
        let center = NotificationCenter()
        manager = MobileSyncManager(
            database: database, pskStore: InMemorySyncPSKStore(),
            scheduler: MobileSyncScheduler(
                database: database, musicDirectoryURL: folder.appendingPathComponent("Music"),
                stagingDirectoryURL: folder.appendingPathComponent("Staging"),
                artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork"), transportMode: .tcpPool(lanes: 1),
                safetyReserveBytes: 0, availableBytesProvider: { 1 << 40 }, notificationCenter: center
            ),
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json"))
            ),
            stateDirectoryURL: folder, localPeerID: "phone", localDisplayName: "Phone", localDeviceModel: "iPhone17,1",
            notificationCenter: center, observeAppLifecycle: false,
            // A look of the player that another test has saved would be sent to each Mac once.
            studioDefaults: try XCTUnwrap(UserDefaults(suiteName: folder.lastPathComponent))
        )
        manager.autoSyncEnabled = false
    }

    override func tearDown() async throws {
        for listener in listeners { await listener.stopAll() }
        listeners = []
        manager = nil
        await database.close()
        UserDefaults.standard.removePersistentDomain(forName: folder.lastPathComponent)
        try? FileManager.default.removeItem(at: folder)
    }

    private func start(_ mac: SmallMac) async throws -> SyncServerListener {
        let listener = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        _ = try await listener.startSyncListener(advertiseBonjour: false)
        listeners.append(listener)
        return listener
    }

    private func pair(_ mac: SmallMac, _ listener: SyncServerListener) async throws {
        let window = try await listener.startPairingWindow()
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: window.pairingPort))
        try await manager.pair(with: SyncDiscoveredMac(
            peerID: mac.serverPeerID, displayName: mac.serverDisplayName, endpoint: .hostPort(host: "127.0.0.1", port: port),
            txtRecords: ["pairPort": "\(window.pairingPort)"]
        ), sixDigitCode: window.session.code)
    }

    private func sync(_ mac: SmallMac, _ listener: SyncServerListener) async throws {
        let number = await listener.syncPort
        let port = try XCTUnwrap(number.flatMap(NWEndpoint.Port.init(rawValue:)))
        try await manager.syncWithPeer(peerID: mac.serverPeerID, endpoint: .hostPort(host: "127.0.0.1", port: port))
    }

    func testPlaysReachTheMacThatHasTheSong() async throws {
        let home = SmallMac(name: "Home", folder: folder), office = SmallMac(name: "Office", folder: folder)
        let atHome = UUID(), atOffice = UUID(), onBoth = UUID()
        try await home.put(atHome, file: "a", plays: 3)
        try await office.put(atOffice, file: "b", plays: 5)
        for mac in [home, office] { try await mac.put(onBoth, file: "c", plays: 10) }
        let first = try await start(home), second = try await start(office)
        try await pair(home, first)
        try await pair(office, second)
        try await sync(home, first)
        try await sync(office, second)

        for id in [atHome, atOffice, onBoth] { try await database.recordPlay(trackID: id, durationPlayed: 30) }
        for _ in 0..<2 {
            try await sync(home, first)
            try await sync(office, second)
        }
        let counts = [await home.plays(atHome), await office.plays(atOffice), await home.plays(onBoth), await office.plays(onBoth)]
        XCTAssertEqual(counts, [4, 6, 11, 11])
        let pushes = [await home.pushes, await office.pushes]
        XCTAssertEqual(pushes, [1, 1], "What has arrived is not sent again")
        try await sync(home, first)
        let afterAQuietSync = await home.pushes
        XCTAssertEqual(afterAQuietSync, 1, "A sync without news sends nothing")
    }

    /// A song that was on the phone before pairing showed twice. It becomes one song, except while the player has it, and its file stays.
    func testASongFromBeforePairingBecomesOneWithTheSameSongOfTheMac() async throws {
        let home = SmallMac(name: "Home", folder: folder), onMac = UUID()
        try await home.put(onMac, file: "a", plays: 7)
        let file = folder.appendingPathComponent("Imported.flac"), data = Data("a".utf8)
        try data.write(to: file)
        let own = Track(
            filePath: file.path, fileSize: Int64(data.count), format: .flac, title: "Song", contentSHA256: SyncSHA256.hashData(data)
        )
        try await database.upsertTracks([own])
        for minute in 0..<3 {
            let time = Date(timeIntervalSinceNow: Double(minute - 10) * 60)
            try await database.recordPlay(trackID: own.id, durationPlayed: 30, playedAt: time)
        }
        let listener = try await start(home)
        try await pair(home, listener)

        manager.songsOfPlayer = { [own.id] }
        try await sync(home, listener)
        var here = try await database.fetchTracks(ids: [own.id, onMac])
        XCTAssertEqual(here.count, 2, "The player still has the song")

        manager.songsOfPlayer = { [] }
        for _ in 0..<3 { try await sync(home, listener) }
        here = try await database.fetchTracks(ids: [own.id, onMac])
        XCTAssertEqual(here.map(\.id), [onMac])
        XCTAssertEqual(here.first?.filePath, file.path)
        XCTAssertEqual(here.first?.playCount, 10)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let counted = await home.plays(onMac)
        XCTAssertEqual(counted, 10)

        // Removed on the Mac: the only row with the listener's own file is not offered for removal.
        await home.remove(onMac)
        try await sync(home, listener)
        XCTAssertEqual(manager.pendingDeletions.map(\.trackID), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    /// Removed on the Mac while both rows are here. They are not joined as long as the question is open, so Remove takes the
    /// row of the Mac only.
    func testTheAnswerToARemovalOnTheMacDoesNotTakeTheOwnFile() async throws {
        let home = SmallMac(name: "Home", folder: folder), onMac = UUID()
        try await home.put(onMac, file: "a", plays: 0)
        let music = folder.appendingPathComponent("Music"), file = music.appendingPathComponent("Imported.flac"), data = Data("a".utf8)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        try data.write(to: file)
        let own = Track(
            filePath: file.path, fileSize: Int64(data.count), format: .flac, title: "Song", contentSHA256: SyncSHA256.hashData(data)
        )
        try await database.upsertTracks([own])
        let listener = try await start(home)
        try await pair(home, listener)
        manager.songsOfPlayer = { [own.id] }
        try await sync(home, listener)
        manager.songsOfPlayer = { [] }
        await home.remove(onMac)
        for _ in 0..<2 { try await sync(home, listener) }
        XCTAssertEqual(manager.pendingDeletions.map(\.trackID), [onMac])
        _ = try await manager.confirmPendingDeletions([onMac])
        let here = try await database.fetchTracks(ids: [own.id, onMac])
        XCTAssertEqual(here.map(\.id), [own.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    /// Tags written into the files on the Mac, or a better master: each time the old file stayed on the phone for good, where
    /// nobody could see or delete it.
    func testAReplacedFileLeavesThePhoneUnlessAnotherSongNeedsIt() async throws {
        let home = SmallMac(name: "Home", folder: folder), song = UUID(), twin = UUID()
        for id in [song, twin] { try await home.put(id, file: "old", plays: 0) }
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)
        func files() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Music").path))
        }
        func name(_ text: String) -> String { SyncSHA256.hashData(Data(text.utf8)) + ".flac" }
        XCTAssertEqual(try files(), [name("old")])

        try await home.put(song, file: "new", plays: 0)
        try await sync(home, listener)
        XCTAssertEqual(try files(), [name("old"), name("new")], "The other song still plays from the old file")
        try await home.put(twin, file: "new", plays: 0)
        try await sync(home, listener)
        XCTAssertEqual(try files(), [name("new")])
    }

    /// The new file of a song takes its own way into the library, and the plays that came with it got lost or counted twice.
    func testPlaysCountOnceWhenTheFileOfASongOnBothMacsIsReplaced() async throws {
        let home = SmallMac(name: "Home", folder: folder), office = SmallMac(name: "Office", folder: folder)
        let song = UUID()
        for mac in [home, office] { try await mac.put(song, file: "old", plays: 10) }
        let first = try await start(home), second = try await start(office)
        try await pair(home, first)
        try await pair(office, second)
        try await sync(home, first)
        try await sync(office, second)

        try await office.put(song, file: "a better master", plays: 12)
        try await database.recordPlay(trackID: song, durationPlayed: 30)
        for _ in 0..<2 {
            try await sync(office, second)
            try await sync(home, first)
        }
        let row = try await database.fetchTrack(id: song)
        let counts = [row?.playCount ?? -1, await home.plays(song), await office.plays(song)]
        XCTAssertEqual(counts, [13, 13, 13])
    }

    func testPlaysCountOnceWhenAMacIsRemovedAndPairedAgain() async throws {
        let home = SmallMac(name: "Home", folder: folder)
        let song = UUID()
        try await home.put(song, file: "a", plays: 3)
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)
        try await database.recordPlay(trackID: song, durationPlayed: 30)
        await home.loseNextAnswer()
        do {
            try await sync(home, listener)
            XCTFail("The answer was lost")
        } catch {}

        await manager.unpair(peerIDString: home.serverPeerID)
        try await pair(home, listener)
        try await sync(home, listener)
        let row = try await database.fetchTrack(id: song)
        let counts = [row?.playCount ?? -1, await home.plays(song)]
        XCTAssertEqual(counts, [4, 4])
    }

    /// The other Mac was told of the plays in the meantime, and then they counted as told to the one that has the song.
    func testPlaysWaitForAMacThatIsRemovedAndPairedAgain() async throws {
        let home = SmallMac(name: "Home", folder: folder), office = SmallMac(name: "Office", folder: folder)
        let song = UUID(), other = UUID()
        try await home.put(song, file: "a", plays: 3)
        try await office.put(other, file: "b", plays: 5)
        let first = try await start(home), second = try await start(office)
        try await pair(home, first)
        try await pair(office, second)
        try await sync(home, first)
        try await sync(office, second)

        try await database.recordPlay(trackID: song, durationPlayed: 30)
        await manager.unpair(peerIDString: home.serverPeerID)
        try await database.recordPlay(trackID: other, durationPlayed: 30)
        for _ in 0..<2 { try await sync(office, second) }
        try await pair(home, first)
        for _ in 0..<2 {
            try await sync(home, first)
            try await sync(office, second)
        }
        let counts = [await home.plays(song), await office.plays(other)]
        XCTAssertEqual(counts, [4, 6])
    }

    /// The phone asked such a Mac for everything again, but never told it once more what had been changed on the phone.
    func testARatingReachesTheMacAgainAfterAnOlderBackupWasPutBackThere() async throws {
        let home = SmallMac(name: "Home", folder: folder)
        let song = UUID(), another = UUID()
        try await home.put(song, file: "a", plays: 0)
        try await home.put(another, file: "b", plays: 0)
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)
        await home.makeBackup()
        try await database.setRating(trackID: song, rating: 80)
        for _ in 0..<2 { try await sync(home, listener) }
        let before = await home.rating(song)
        XCTAssertEqual(before, 80)

        await home.putBackupBack()
        for _ in 0..<2 { try await sync(home, listener) }
        let ratings = [await home.rating(song), try await database.fetchTrack(id: song)?.rating ?? -1]
        XCTAssertEqual(ratings, [80, 80])
        let pushes = await home.pushes
        try await sync(home, listener)
        let after = await home.pushes
        XCTAssertEqual(after, pushes, "It is sent once more, not at every sync")
    }

    /// The Mac counted from its old number on, and what the phone had told it since the backup was lost for good.
    func testPlaysReachTheMacAgainAfterAnOlderBackupWasPutBackThere() async throws {
        let home = SmallMac(name: "Home", folder: folder), work = SmallMac(name: "Work", folder: folder)
        let song = UUID(), another = UUID()
        var listenerOf: [String: SyncServerListener] = [:]
        for mac in [home, work] {
            try await mac.put(song, file: "a", plays: 3)
            try await mac.put(another, file: "b", plays: 0)
            let listener = try await start(mac)
            listenerOf[mac.serverPeerID] = listener
            try await pair(mac, listener)
            try await sync(mac, listener)
        }
        await home.makeBackup()
        for _ in 0..<2 { try await database.recordPlay(trackID: song, durationPlayed: 30, playedAt: Date()) }
        for mac in [home, work] { try await sync(mac, listenerOf[mac.serverPeerID]!) }
        let before = [await home.plays(song), await work.plays(song)]
        XCTAssertEqual(before, [5, 5])

        await home.putBackupBack()
        try await database.recordPlay(trackID: song, durationPlayed: 30, playedAt: Date())
        for _ in 0..<2 { for mac in [home, work] { try await sync(mac, listenerOf[mac.serverPeerID]!) } }
        let counts = [await home.plays(song), await work.plays(song), try await database.fetchTrack(id: song)?.playCount ?? -1]
        XCTAssertEqual(counts, [6, 6, 6])
    }

    /// Only new plays are sent. The phone believed that the Mac still had the others, when it had nothing else to send.
    func testTheListeningHistoryReachesTheMacAgainAfterAnOlderBackupWasPutBackThere() async throws {
        let home = SmallMac(name: "Home", folder: folder), song = UUID()
        try await home.put(song, file: "a", plays: 0)
        let newer = try LibraryDatabase.inMemory(), older = try LibraryDatabase.inMemory()
        await home.setHistory(newer)
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        for number in 0..<3 {
            try await database.recordPlay(trackID: song, durationPlayed: 30, playedAt: start.addingTimeInterval(Double(number) * 500))
        }
        for _ in 0..<3 { try await sync(home, listener) }
        try await database.recordPlay(trackID: song, durationPlayed: 30, playedAt: start.addingTimeInterval(9_000))
        for _ in 0..<3 { try await sync(home, listener) }
        let sent = await home.playsSent
        XCTAssertEqual(sent.last, 1, "Only the new play is sent")

        await home.setHistory(older)
        for _ in 0..<2 { try await sync(home, listener) }
        let there = try await older.fetchPlayEvents().map(\.playedAt)
        let here = try await database.fetchPlayEvents().map(\.playedAt)
        XCTAssertEqual(there, here)
        XCTAssertEqual(there.count, 4)
        await newer.close()
        await older.close()
    }

    /// A Mac does not take changes to a song that it has just removed. After Undo there, the phone had told it already.
    func testChangesToASongReachTheMacAfterItsRemovalWasUndoneThere() async throws {
        let home = SmallMac(name: "Home", folder: folder)
        let song = UUID(), another = UUID()
        try await home.put(song, file: "a", plays: 2)
        try await home.put(another, file: "b", plays: 0)
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)
        await home.remove(song)
        try await sync(home, listener)
        XCTAssertEqual(manager.pendingDeletions.map(\.trackID), [song])

        try await database.recordPlay(trackID: song, durationPlayed: 30)
        try await database.setRating(trackID: song, rating: 80)
        try await sync(home, listener)
        await home.undoRemoval(song)
        for _ in 0..<2 { try await sync(home, listener) }
        let onMac = [await home.plays(song), await home.rating(song)]
        XCTAssertEqual(onMac, [3, 80])
        let row = try await database.fetchTrack(id: song)
        XCTAssertEqual([row?.playCount, row?.rating], [3, 80])
        XCTAssertEqual(manager.pendingDeletions.map(\.trackID), [])
        let pushes = await home.pushes
        try await sync(home, listener)
        let after = await home.pushes
        XCTAssertEqual(after, pushes, "They are sent once more, not at every sync")
    }

    /// The phone kept everything for ever when less music was chosen. It offers to remove the rest, once, and never the
    /// files that were on the phone before.
    func testSongsThatAreNoLongerChosenAreOfferedForRemoval() async throws {
        let home = SmallMac(name: "Home", folder: folder)
        let chosen = UUID(), other = UUID(), third = UUID(), sameAsOwn = UUID()
        try await home.put(chosen, file: "a", plays: 0)
        try await home.put(other, file: "other", plays: 0)
        try await home.put(third, file: "third", plays: 0)
        try await home.put(sameAsOwn, file: "own", plays: 0)
        let ownFile = folder.appendingPathComponent("Own.flac"), ownData = Data("own".utf8)
        try ownData.write(to: ownFile)
        let own = Track(
            id: UUID(), filePath: ownFile.path, fileSize: Int64(ownData.count), format: .flac, title: "Own",
            contentSHA256: SyncSHA256.hashData(ownData)
        )
        try await database.upsertTrack(own)
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)
        XCTAssertEqual(manager.pendingDeletions.count, 0)

        await home.choose(SyncScopeConfiguration(albumKeys: ["another album"]), songs: [chosen])
        try await sync(home, listener)
        XCTAssertEqual(Set(manager.pendingDeletions.map(\.trackID)), [other, third])
        XCTAssertEqual(manager.pendingDeletions.reduce(0) { $0 + $1.fileSizeBytes }, 10)
        let before = try await database.fetchOrderedTrackIDs(onlineOnly: false)
        XCTAssertTrue(Set(before).isSuperset(of: [other, third, own.id]), "Nothing goes by itself")

        manager.dismissPendingDeletions([third])
        try await sync(home, listener)
        XCTAssertEqual(manager.pendingDeletions.map(\.trackID), [other], "A song that is kept is not asked about again")
        _ = try await manager.confirmPendingDeletions([other])
        let after = Set(try await database.fetchOrderedTrackIDs(onlineOnly: false))
        XCTAssertEqual(after, Set(before).subtracting([other]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ownFile.path))
        let plays = await home.plays(other)
        XCTAssertEqual(plays, 0, "The Mac still has it")
    }

    /// A drive that is not connected to the Mac takes its songs off the list, but they are still chosen.
    func testASongThatIsStillChosenIsNeverOfferedForRemoval() {
        let music = folder.appendingPathComponent("Music")
        func song(_ artist: String) -> Track {
            Track(filePath: music.appendingPathComponent("\(artist).flac").path, format: .flac, title: "Song", artists: [artist],
                  album: "Album", contentSHA256: artist)
        }
        let songs = [song("Abba"), song("Blur"), song("Cure")]
        func offered(_ scope: SyncScopeConfiguration) -> [String?] {
            MobileSyncManager.unchosenSongs(
                in: songs, scope: scope, inChosenPlaylists: [songs[2].id], musicFolder: music
            ).map(\.contentSHA256)
        }
        XCTAssertEqual(offered(SyncScopeConfiguration(artistNames: ["Abba"])), ["Blur"])
        XCTAssertEqual(offered(SyncScopeConfiguration(syncEntireLibrary: true)), [])
        XCTAssertEqual(offered(SyncScopeConfiguration(artistNames: ["Abba"], includeMostPlayedCount: 25)), [])
        XCTAssertEqual(offered(SyncScopeConfiguration()), ["Abba", "Blur"])
    }

    /// A song brings the comment along that was typed on the Mac. The phone's first own edit does not send it back as a new one:
    /// in the meantime the Mac may have a later comment.
    func testAnEditHereSendsOnlyWhatWasEditedHere() async throws {
        let home = SmallMac(name: "Home", folder: folder), song = UUID()
        try await home.put(song, file: "a", plays: 0)
        await home.type(comment: "From the Mac", for: song)
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)

        let arrived = try await database.fetchTrack(id: song)
        var edited = try XCTUnwrap(arrived)
        XCTAssertEqual(edited.comment, "From the Mac")
        let time = Date()
        edited.genres = ["Jazz"]
        edited.userEditedFields.insert(TrackMetadataField.genres.rawValue)
        edited.tagsUpdatedAt = time
        try await database.upsertTracks([edited])
        try await database.appendChangeLog(entityType: .track, entityID: song.uuidString, op: .tagEdit, updatedAt: time)
        try await sync(home, listener)
        let sent = await home.fieldsSent
        XCTAssertEqual(sent, [[TrackMetadataField.genres.rawValue]])
    }

    /// The title was edited first and the words later. The Mac hears when, because it may have a title from in between.
    func testEachEditedFieldIsSentWithItsOwnDate() async throws {
        let home = SmallMac(name: "Home", folder: folder), song = UUID()
        try await home.put(song, file: "a", plays: 0)
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)

        var title = MobileTagEditDraft(), words = MobileTagEditDraft()
        title.title = .set("New")
        words.lyricsPlain = .set("Words")
        var times: [Date] = []
        for draft in [title, words] {
            let edited = try await database.commitMobileTagEdit(
                draft, cover: nil, releaseTypes: [:], to: [song], originDeviceID: "local", onProgress: { _ in }
            )
            times.append(try XCTUnwrap(edited.tracks.first?.tagsUpdatedAt))
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await sync(home, listener)
        let fields = await home.fieldsSent, dates = await home.earlierDatesSent
        XCTAssertEqual(fields, [[TrackMetadataField.title.rawValue, TrackMetadataField.lyrics.rawValue]])
        let first = try XCTUnwrap(dates.first), sent = try XCTUnwrap(first)
        XCTAssertEqual(Array(sent.keys), [TrackMetadataField.title.rawValue])
        XCTAssertEqual(try XCTUnwrap(sent.values.first).timeIntervalSince(times[0]), 0, accuracy: 0.001)
    }

    /// Words and cover were taken away on the Mac, and the file still has them. They came back on the phone.
    func testWhatWasClearedOnTheMacIsNotReadFromTheFile() async throws {
        let home = SmallMac(name: "Home", folder: folder), song = UUID()
        try await home.put(song, file: "a", plays: 0)
        await home.clearWordsAndCover(of: song)
        let listener = try await start(home)
        try await pair(home, listener)
        try await sync(home, listener)

        let found = try await database.fetchTrack(id: song)
        let arrived = try XCTUnwrap(found)
        XCTAssertNil(arrived.artworkFallbackFilePath)
        XCTAssertTrue(arrived.hasLegacyMetadataGuard, "The player asks this for the words")
        XCTAssertTrue(arrived.userEditedFields.isEmpty, "Nothing was edited here")
    }
}

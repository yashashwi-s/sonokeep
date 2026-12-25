import BackgroundTasks
import Network
import SQLite3
import XCTest
@testable import SonoKeepAudio
import SonoKeepCore
import SonoKeepIntegrations
import SonoKeepSync
@testable import SonoKeep

private struct NoTasks: MobileBGTaskSubmitting {
    func submit(_ request: BGTaskRequest) async throws {}
    func cancel(identifier: String) {}
}

/// A Mac on this machine that holds its song back until it is told to send it.
private actor HoldingMac: SyncServerHandler {
    let serverPeerID = "mac-outside-01"
    let serverDisplayName = "Holding Mac"
    let serverDeviceModel = "Mac15,10"
    private let song: Track
    private let file: URL
    private var isHolding = true
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var chunkRequests = 0

    init(song: Track, file: URL) {
        self.song = song
        self.file = file
    }

    func letSongsGo() {
        isHolding = false
        for waiter in held { waiter.resume() }
        held.removeAll()
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(peerID: serverPeerID, displayName: serverDisplayName, deviceModel: serverDeviceModel)
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(
            scope: SyncScopeConfiguration(syncEntireLibrary: true), matchedTrackCount: 1, estimatedTransferBytes: 0
        )
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: req.scope, matchedTrackCount: 1, estimatedTransferBytes: 0)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        SyncChangeLogResponseMessage(
            entries: [], latestSeq: 1, hasMore: false, tracks: [song], manualPlaylists: [], smartPlaylists: []
        )
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        SyncMutationAckMessage(batchID: req.batchID, alreadyApplied: false, appliedCount: 0, serverLatestSeq: 1)
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        chunkRequests += 1
        if isHolding {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in held.append(waiter) }
        }
        let reader = try FileChunkReader(
            fileURL: file, contentSHA256: req.contentSHA256, isTranscodedAAC256: req.preferAAC256
        )
        return try reader.readChunk(byteOffset: req.byteOffset, maxLength: req.maxLength)
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "None")
    }
}

/// The app from outside: Siri, Shortcuts, Control Center and the Mac.
@MainActor
final class MobileRound9OutsideTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileRound9Outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func newDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "audio.sonokeep.tests.outside.\(UUID().uuidString)"))
    }

    private func makePlayer(_ database: LibraryDatabase) throws -> MobilePlaybackController {
        MobilePlaybackController(
            database: database, engine: MobileAudioEngine(enableAudioSession: false),
            musicDirectoryURL: folder, userDefaults: try newDefaults(), enableSystemIntegration: false
        )
    }

    private func makeRouter(_ player: MobilePlaybackController, _ database: LibraryDatabase) -> MobileIntentRouter {
        let router = MobileIntentRouter(database: database, registerSystemObservers: false)
        router.attach(playbackController: player, database: database)
        return router
    }

    private func song(_ title: String) -> Track {
        Track(
            filePath: folder.appendingPathComponent("\(title).wav").path, format: .wav, durationSeconds: 60,
            isLossless: true, title: title, artists: ["Artist"], album: "Album", albumArtists: ["Artist"]
        )
    }

    // MARK: - Siri and Shortcuts

    /// Siri said "Removed current song from Loved" for a heart, and "Nothing is currently playing" for a bookmark.
    func testAHeartOrBookmarkThatCannotBeSavedGivesTheReason() async throws {
        let url = folder.appendingPathComponent("library.sqlite")
        let database = try LibraryDatabase(url: url)
        let track = song("Kept")
        try await database.upsertTrack(track)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        let player = try makePlayer(database)
        defer { player.stopPlayback() }
        let router = makeRouter(player, database)
        player.enqueueLast([track])
        let before = await router.toggleLoveCurrentTrack()
        XCTAssertTrue(before)
        XCTAssertNil(router.lastCommandError)
        XCTAssertTrue(player.isCurrentTrackLoved)

        let refuse = """
        CREATE TRIGGER no_heart BEFORE UPDATE ON tracks BEGIN SELECT RAISE(ABORT,'full'); END;
        CREATE TRIGGER no_mark BEFORE INSERT ON track_bookmarks BEGIN SELECT RAISE(ABORT,'full'); END;
        """
        XCTAssertEqual(sqlite3_exec(connection, refuse, nil, nil, nil), SQLITE_OK)
        let changed = await router.toggleLoveCurrentTrack()
        XCTAssertFalse(changed)
        XCTAssertNotNil(router.lastCommandError)
        XCTAssertTrue(player.isCurrentTrackLoved, "The heart stays as it was")
        let marked = await router.bookmarkCurrentTrack()
        XCTAssertFalse(marked)
        XCTAssertEqual(router.lastCommandError, player.markProblem)
        XCTAssertNotNil(router.lastCommandError)
    }

    /// Only a station that plays was noticed. A paused one took the heart, and Siri spoke about the song before it.
    func testAPausedStationIsNoticed() async throws {
        let database = try LibraryDatabase.inMemory()
        let player = try makePlayer(database)
        defer { player.stopPlayback() }
        let router = makeRouter(player, database)
        let radio = MobileRadioStore(userDefaults: try newDefaults())
        radio.attach(playback: player)
        XCTAssertFalse(router.isRadioPaused)
        radio.player.play(station: InternetRadioStation(name: "Night Radio", streamURL: "https://radio.invalid/live.mp3"))
        XCTAssertTrue(router.isRadioOnAir)
        XCTAssertFalse(router.isRadioPaused)
        await router.togglePlayPause()
        XCTAssertFalse(router.isRadioOnAir)
        XCTAssertTrue(router.isRadioPaused)
        radio.stop()
        XCTAssertFalse(router.isRadioPaused)
    }

    func testResumeWithNothingToResumeSaysWhatToDo() async throws {
        let database = try LibraryDatabase.inMemory()
        let player = try makePlayer(database)
        let router = makeRouter(player, database)
        let plays = await router.togglePlayPauseAndWait()
        XCTAssertNil(plays)
        XCTAssertNotNil(router.lastCommandError)
    }

    /// The button in Control Center did nothing without a word.
    func testAControlForADeletedPlaylistLeavesAMessage() async throws {
        let database = try LibraryDatabase.inMemory()
        let empty = ManualPlaylist(name: "Empty")
        try await database.upsertManualPlaylist(empty)
        let player = try makePlayer(database)
        let router = makeRouter(player, database)

        let playedEmpty = await router.playConfiguredTarget(kind: "manualPlaylist", id: empty.id)
        XCTAssertFalse(playedEmpty)
        let aboutEmpty = try XCTUnwrap(router.takeWindowMessage())
        XCTAssertEqual(aboutEmpty.kind, .playlist)
        XCTAssertFalse(router.hasWindowMessage)

        for kind in ["manualPlaylist", "smartPlaylist"] {
            let played = await router.playConfiguredTarget(kind: kind, id: UUID())
            XCTAssertFalse(played)
            let aboutDeleted = try XCTUnwrap(router.takeWindowMessage())
            XCTAssertEqual(aboutDeleted.kind, .playlist)
            XCTAssertNotEqual(aboutDeleted.text, aboutEmpty.text, "A deleted playlist is not an empty one")
        }
    }

    // MARK: - The Mac

    private func makeManager(_ database: LibraryDatabase) -> MobileSyncManager {
        let scheduler = MobileSyncScheduler(
            database: database,
            musicDirectoryURL: folder.appendingPathComponent("Music", isDirectory: true),
            stagingDirectoryURL: folder.appendingPathComponent("Staging", isDirectory: true),
            artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
            transportMode: .tcpPool(lanes: 1),
            chunkSize: 32 * 1024,
            safetyReserveBytes: 0,
            availableBytesProvider: { 10 * 1024 * 1024 * 1024 },
            notificationCenter: NotificationCenter()
        )
        return MobileSyncManager(
            database: database,
            pskStore: InMemorySyncPSKStore(),
            scheduler: scheduler,
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json")),
                taskSubmitter: NoTasks()
            ),
            stateDirectoryURL: folder,
            localPeerID: "iphone-outside",
            localDisplayName: "Test iPhone",
            localDeviceModel: "iPhone17,1",
            notificationCenter: NotificationCenter(),
            observeAppLifecycle: false,
            autoSyncDebounceSeconds: 0.05
        )
    }

    /// "Try Again" under a message about one Mac started a sync with the other one.
    func testTryAgainMeansTheMacOfTheMessage() async throws {
        let database = try LibraryDatabase.inMemory()
        try await database.upsertSyncPeer(SyncPeerRecord(peerID: "mac-a", displayName: "Desk Mac"))
        try await database.upsertSyncPeer(SyncPeerRecord(peerID: "mac-b", displayName: "Kitchen Mac"))
        let manager = makeManager(database)
        manager.autoSyncEnabled = false
        for (peerID, name) in [("mac-b", "Kitchen Mac"), ("mac-a", "Desk Mac")] {
            await manager.syncNow(preferredPeerIDString: peerID)
            XCTAssertEqual(manager.lastTriedPeerID, peerID)
            await manager.syncNow(preferredPeerIDString: manager.lastTriedPeerID)
            guard case .error(let text) = manager.phase else { return XCTFail("\(manager.phase)") }
            XCTAssertTrue(text.contains(name), text)
        }
    }

    /// A sync that iOS paused before its first song went on with the other Mac when the app was opened again.
    func testAPausedSyncGoesOnWithItsOwnMac() async throws {
        for paused in ["mac-b", "mac-a"] {
            let database = try LibraryDatabase.inMemory()
            try await database.upsertSyncPeer(SyncPeerRecord(peerID: "mac-a", displayName: "Desk Mac"))
            try await database.upsertSyncPeer(SyncPeerRecord(peerID: "mac-b", displayName: "Kitchen Mac"))
            let manager = makeManager(database)
            manager.autoSyncEnabled = false
            await manager.syncNow(preferredPeerIDString: paused)
            for peerID in ["mac-a", "mac-b"] {
                manager.setDirectEndpoint(.hostPort(host: .ipv4(.loopback), port: 9), forPeerID: peerID)
            }
            manager.handleBackgroundTaskExpiration()
            guard case .pausedBackground = manager.phase else { return XCTFail("\(manager.phase)") }

            manager.handleAppDidBecomeActive()
            for _ in 0..<500 {
                guard case .pausedBackground = manager.phase else { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            if case .pausedBackground = manager.phase { XCTFail("The sync did not go on") }
            XCTAssertEqual(manager.lastTriedPeerID, paused)
            manager.cancelSync()
        }
    }

    /// Unpair is no longer grey during a sync. The end of that sync must not bring the Mac back.
    func testAMacUnpairedDuringItsSyncStaysAway() async throws {
        let data = Data((0..<100_000).map { UInt8($0 % 251) })
        let file = folder.appendingPathComponent("Song.flac")
        try data.write(to: file)
        let track = Track(
            filePath: "/mac/Song.flac", fileSize: Int64(data.count), format: .flac, codecName: "FLAC", sampleRate: 44_100,
            bitDepth: 16, durationSeconds: 60, isLossless: true, title: "Song", artists: ["Artist"], album: "Album",
            albumArtists: ["Artist"], contentSHA256: SyncSHA256.hashData(data)
        )
        let mac = HoldingMac(song: track, file: file)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()
        let database = try LibraryDatabase.inMemory()
        let manager = makeManager(database)
        manager.autoSyncEnabled = false
        let pairingEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback), port: try XCTUnwrap(NWEndpoint.Port(rawValue: pairingPort))
        )
        let found = SyncDiscoveredMac(
            peerID: mac.serverPeerID, displayName: mac.serverDisplayName, endpoint: pairingEndpoint, txtRecords: ["pair": "1"]
        )
        try await manager.pair(with: found, sixDigitCode: code.code)
        let openPort = await server.syncPort
        let syncPort = try XCTUnwrap(NWEndpoint.Port(rawValue: try XCTUnwrap(openPort)))
        manager.setDirectEndpoint(.hostPort(host: .ipv4(.loopback), port: syncPort), forPeerID: mac.serverPeerID)

        let sync = Task { await manager.syncNow() }
        var isTransferring = false
        for _ in 0..<500 where !isTransferring {
            isTransferring = await mac.chunkRequests > 0
            if !isTransferring { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertTrue(isTransferring)
        let unpairing = Task { await manager.unpair(peerIDString: mac.serverPeerID) }
        // Unpairing stops the sync first. Only then the Mac goes on.
        for _ in 0..<500 where manager.phase != .idle { try await Task.sleep(for: .milliseconds(10)) }
        await mac.letSongsGo()
        await unpairing.value
        await sync.value

        XCTAssertTrue(manager.pairedPeers.isEmpty)
        XCTAssertEqual(manager.phase, .idle)
        let stored = try await database.fetchSyncPeers()
        XCTAssertTrue(stored.isEmpty)
    }
}

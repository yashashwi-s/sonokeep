import BackgroundTasks
import Network
import SonoKeepCore
import SonoKeepSync
import XCTest
@testable import SonoKeep

/// iOS refuses to plan a task in a test, because the app registers them only when it is really launched.
private final class NoTaskSubmitter: MobileBGTaskSubmitting {
    func submit(_ request: BGTaskRequest) async throws {}
    func cancel(identifier: String) {}
}

/// A Mac on this machine that holds its songs back until it is told to send them.
private actor SlowMac: SyncServerHandler {
    let serverPeerID = "mac-reviewed-01"
    let serverDisplayName = "Slow Mac"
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

/// What a sync must not offer to delete, and what one that iOS cut short must not hold up.
final class MobileReviewedSyncTests: XCTestCase {
    func testASongThatCameBackOnTheMacIsNotOfferedForDeletion() {
        let back = UUID(), gone = UUID(), goneAgain = UUID()
        func entry(_ id: UUID, _ op: ChangeLogOperation) -> ChangeLogEntry {
            ChangeLogEntry(entityType: .track, entityID: id.uuidString, op: op)
        }
        let entries = [
            entry(back, .delete), entry(gone, .delete), entry(back, .upsert),
            entry(goneAgain, .upsert), entry(goneAgain, .delete)
        ]
        XCTAssertEqual(MobileSyncManager.removedSongs(in: entries, listedByMac: [back]), [gone, goneAgain])
        // Changed after it was removed, but the Mac no longer lists it.
        XCTAssertEqual(MobileSyncManager.removedSongs(in: entries, listedByMac: []), [back, gone, goneAgain])
    }

    /// The merge took the Mac's correction, and the step after it put the phone's old title back.
    func testACorrectionOnTheMacSurvivesTheWholePull() {
        let time = Date(timeIntervalSince1970: 1_798_000_000.123_456)
        let title = TrackMetadataField.title.rawValue
        let local = Track(filePath: "/a.flac", title: "Low Tyde", userEditedFields: [title], tagsUpdatedAt: time)
        var remote = local
        remote.title = "Low Tide"
        remote.tagsUpdatedAt = time.addingTimeInterval(-0.000_2)
        var pulled = SyncMergeEngine.mergePulledTrack(
            local: local, localPeerID: "phone", remote: remote, remoteOrigin: "mac"
        )
        MobileSyncScheduler.keepNewerPhoneEdits(from: local, in: &pulled)
        XCTAssertEqual(pulled.title, "Low Tide")
        XCTAssertTrue(pulled.userEditedFields.isEmpty)

        // An edit made on the phone during the pull stays.
        var editedAgain = local
        editedAgain.title = "Low Tides"
        editedAgain.tagsUpdatedAt = time.addingTimeInterval(1)
        MobileSyncScheduler.keepNewerPhoneEdits(from: editedAgain, in: &pulled)
        XCTAssertEqual(pulled.title, "Low Tides")
    }

    /// iOS keeps a suspended app for days, so the night task often runs in the app whose last sync was cut short.
    @MainActor
    func testTheNightTaskRunsAfterASyncThatWasCutShort() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReviewedSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try LibraryDatabase(inMemory: true)
        var scope = SyncScopeConfiguration()
        scope.allowOvernightChargingTopUp = true
        try await database.upsertSyncPeer(SyncPeerRecord(peerID: "mac-at-night", displayName: "Studio Mac", scope: scope))
        let manager = MobileSyncManager(
            database: database, pskStore: InMemorySyncPSKStore(),
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json")),
                taskSubmitter: NoTaskSubmitter()
            ),
            stateDirectoryURL: folder, localPeerID: "iphone-night", notificationCenter: NotificationCenter(),
            observeAppLifecycle: false
        )
        manager.handleBackgroundTaskExpiration()
        let ran = await manager.runOvernightTopUp()
        XCTAssertTrue(ran, "The Mac is not in reach, so there is nothing to do. Before, it gave up without looking")
    }

    /// After the choice of lossless files every song comes again, which takes long enough to delete one meanwhile.
    @MainActor
    func testASongDeletedWhileItsNewFileArrivesStaysDeleted() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReviewedSync-\(UUID().uuidString)", isDirectory: true)
        let music = folder.appendingPathComponent("Music", isDirectory: true)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data((0..<100_000).map { UInt8($0 % 251) })
        let source = folder.appendingPathComponent("Song.flac")
        try data.write(to: source)
        let onMac = Track(
            filePath: "/mac/Song.flac", fileSize: Int64(data.count), format: .flac, codecName: "FLAC", sampleRate: 44_100,
            bitDepth: 16, durationSeconds: 60, isLossless: true, title: "Song", artists: ["Artist"], album: "Album",
            albumArtists: ["Artist"], contentSHA256: SyncSHA256.hashData(data)
        )
        let mac = SlowMac(song: onMac, file: source)
        let server = SyncServerListener(handler: mac, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (code, pairingPort) = try await server.startPairingWindow()

        let database = try LibraryDatabase(inMemory: true)
        var here = onMac
        here.filePath = music.appendingPathComponent("Old.flac").path
        here.contentSHA256 = "older-file"
        try Data([1]).write(to: URL(fileURLWithPath: here.filePath))
        try await database.upsertTrack(here)
        let manager = MobileSyncManager(
            database: database, pskStore: InMemorySyncPSKStore(),
            scheduler: MobileSyncScheduler(
                database: database, musicDirectoryURL: music,
                stagingDirectoryURL: folder.appendingPathComponent("Staging", isDirectory: true),
                artworkCacheDirectoryURL: folder.appendingPathComponent("Artwork", isDirectory: true),
                transportMode: .tcpPool(lanes: 1), chunkSize: 32 * 1024, safetyReserveBytes: 0,
                availableBytesProvider: { 10 * 1024 * 1024 * 1024 }, notificationCenter: NotificationCenter()
            ),
            backgroundTasks: MobileSyncBackgroundTasks(
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json")),
                taskSubmitter: NoTaskSubmitter()
            ),
            stateDirectoryURL: folder, localPeerID: "iphone-reviewed", notificationCenter: NotificationCenter(),
            observeAppLifecycle: false
        )
        func loopback(_ port: UInt16) throws -> NWEndpoint {
            .hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)))
        }
        let found = SyncDiscoveredMac(
            peerID: mac.serverPeerID, displayName: mac.serverDisplayName, endpoint: try loopback(pairingPort),
            txtRecords: ["pair": "1"]
        )
        try await manager.pair(with: found, sixDigitCode: code.code)
        let port = await server.syncPort
        manager.setDirectEndpoint(try loopback(try XCTUnwrap(port)), forPeerID: mac.serverPeerID)

        let sync = Task { await manager.syncNow() }
        var requests = 0
        for _ in 0..<500 where requests == 0 {
            try await Task.sleep(for: .milliseconds(20))
            requests = await mac.chunkRequests
        }
        XCTAssertGreaterThan(requests, 0)
        _ = try await database.deleteMobileTracks(ids: [here.id], managedDirectory: music)
        manager.noteTracksRemovedOnDevice([here.id])
        await mac.letSongsGo()
        await sync.value

        let row = try await database.fetchTrack(id: here.id)
        XCTAssertNil(row)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: music.path), [])
    }
}

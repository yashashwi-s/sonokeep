import BackgroundTasks
import Foundation
import Network
import XCTest
import SonoKeepCore
import SonoKeepSync
@testable import SonoKeep

// MARK: - Test Doubles (Idle Timer, Continued Task, BG Submitter, Loopback Mac Server)

@MainActor
private final class RecordingIdleTimer: MobileIdleTimerControlling {
    var states: [Bool] = []
    var isIdleTimerDisabled: Bool = false {
        didSet {
            states.append(isIdleTimerDisabled)
        }
    }
}

private final class MockContinuedTaskHandle: MobileContinuedTaskHandle, @unchecked Sendable {
    let identifier: String
    let progress = Progress(totalUnitCount: 1)

    private let lock = NSLock()
    private var _titles: [(String, String)] = []
    private var _expirationHandler: (@Sendable () -> Void)?
    private var _finishedSuccess: Bool?

    var titles: [(String, String)] { lock.withLock { _titles } }
    var finishedSuccess: Bool? { lock.withLock { _finishedSuccess } }

    init(identifier: String = MobileSyncBackgroundTasks.continuedSyncIdentifier) {
        self.identifier = identifier
    }

    func updateTitle(_ title: String, subtitle: String) {
        lock.withLock { _titles.append((title, subtitle)) }
    }

    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { _expirationHandler = handler }
    }

    func finish(success: Bool) {
        lock.withLock {
            if _finishedSuccess == nil {
                _finishedSuccess = success
            }
        }
    }

    func simulateExpiration() {
        let handler = lock.withLock { _expirationHandler }
        handler?()
    }
}

private final class RecordingBGTaskSubmitter: MobileBGTaskSubmitting, @unchecked Sendable {
    private let lock = NSLock()
    private var _submitted: [BGTaskRequest] = []
    private var _cancelledIdentifiers: [String] = []

    var submitted: [BGTaskRequest] { lock.withLock { _submitted } }
    var cancelledIdentifiers: [String] { lock.withLock { _cancelledIdentifiers } }

    func submit(_ request: BGTaskRequest) async throws {
        lock.withLock { _submitted.append(request) }
    }

    func cancel(identifier: String) {
        lock.withLock { _cancelledIdentifiers.append(identifier) }
    }
}

// MARK: - Loopback Mac Server Handler for End-to-End Tests

private actor LoopbackMacServerHandler: SyncServerHandler {
    let serverPeerID = "mac-studio-e2e-01"
    let serverDisplayName = "Studio MacBook Pro"
    let serverDeviceModel = "Mac15,10"

    var currentScope = SyncScopeConfiguration(syncEntireLibrary: true)
    var changeLogEntries: [ChangeLogEntry] = []
    var tracksBySeq: [Track] = []
    var manualPlaylists: [ManualPlaylist] = []
    var smartPlaylists: [SmartPlaylist] = []
    var fileURLsBySHA256: [String: URL] = [:]
    var artworksBySHA256: [String: (mime: String, w: Int, h: Int, data: Data)] = [:]

    var requestedFileChunks: [(sha: String, offset: Int64, preferAAC: Bool)] = []
    var requestedArtworkSHAs: [String] = []
    var receivedMutations: [SyncMutationPushMessage] = []
    var appliedBatchIDs = Set<UUID>()
    var recordedStorageFullNotices: [SyncStorageFullMessage] = []
    var pairedResults: [SyncPairingResult] = []

    // Fault injection hooks for tests
    var abortAfterChunkCountForSHA: [String: Int] = [:]
    private var servedChunkCountForSHA: [String: Int] = [:]
    var delayNanosecondsBySHA: [String: UInt64] = [:]
    private var armedGates: Set<String> = []
    private var gateWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func configure(
        scope: SyncScopeConfiguration? = nil,
        entries: [ChangeLogEntry]? = nil,
        tracks: [Track]? = nil,
        manualPlaylists: [ManualPlaylist]? = nil,
        smartPlaylists: [SmartPlaylist]? = nil
    ) {
        if let scope { currentScope = scope }
        if let entries { changeLogEntries = entries }
        if let tracks { tracksBySeq = tracks }
        if let manualPlaylists { self.manualPlaylists = manualPlaylists }
        if let smartPlaylists { self.smartPlaylists = smartPlaylists }
    }

    func setFile(sha256: String, url: URL) {
        fileURLsBySHA256[sha256] = url
    }

    func setArtwork(sha256: String, mime: String = "image/jpeg", w: Int = 1200, h: Int = 1200, data: Data) {
        artworksBySHA256[sha256] = (mime, w, h, data)
    }

    func setAbortAfterChunks(sha256: String, count: Int?) {
        if let count {
            abortAfterChunkCountForSHA[sha256] = count
        } else {
            abortAfterChunkCountForSHA.removeValue(forKey: sha256)
        }
        servedChunkCountForSHA[sha256] = 0
    }

    func setDelay(sha256: String, nanoseconds: UInt64) {
        delayNanosecondsBySHA[sha256] = nanoseconds
    }

    func armGate(sha256: String) {
        armedGates.insert(sha256)
    }

    private func waitAtGate(_ gate: String) async {
        guard armedGates.contains(gate) else { return }
        await withCheckedContinuation { gateWaiters[gate, default: []].append($0) }
    }

    func isSomeoneWaiting(at gate: String) -> Bool { gateWaiters[gate] != nil }

    func releaseGate(sha256: String) {
        armedGates.remove(sha256)
        if let waiters = gateWaiters.removeValue(forKey: sha256) {
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    func releaseAllGates() {
        armedGates.removeAll()
        let allWaiters = gateWaiters.values.flatMap { $0 }
        gateWaiters.removeAll()
        for waiter in allWaiters {
            waiter.resume()
        }
    }

    func clearChunkLog() {
        requestedFileChunks.removeAll()
    }

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        await waitAtGate("hello")
        return SyncHelloMessage(
            peerID: serverPeerID,
            displayName: serverDisplayName,
            deviceModel: serverDeviceModel,
            latestChangeSeq: changeLogEntries.last?.seq ?? 0
        )
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        await waitAtGate("scope")
        return SyncScopeResponseMessage(
            scope: currentScope,
            matchedTrackCount: tracksBySeq.count,
            estimatedTransferBytes: tracksBySeq.reduce(0) { $0 + $1.fileSize }
        )
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        currentScope = req.scope
        return SyncScopeResponseMessage(
            scope: currentScope,
            matchedTrackCount: tracksBySeq.count,
            estimatedTransferBytes: tracksBySeq.reduce(0) { $0 + $1.fileSize }
        )
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        let filteredEntries = changeLogEntries.filter { $0.seq > req.afterSeq }
        let slice = Array(filteredEntries.prefix(req.limit))
        let hasMore = filteredEntries.count > slice.count
        let latestSeq = changeLogEntries.last?.seq ?? req.afterSeq

        let relevantTrackIDs = Set(slice.filter { $0.entityType == .track && $0.op != .delete }.compactMap { UUID(uuidString: $0.entityID) })
        let changedPlaylistIDs = Set(slice.filter { $0.entityType == .manualPlaylist }.compactMap { UUID(uuidString: $0.entityID) })
        let returnedTracks: [Track]
        let sendsEverything = req.afterSeq == 0 || req.snapshotCursor != nil
        if sendsEverything {
            returnedTracks = tracksBySeq
        } else {
            returnedTracks = tracksBySeq.filter { relevantTrackIDs.contains($0.id) }
        }

        return SyncChangeLogResponseMessage(
            entries: slice,
            latestSeq: latestSeq,
            hasMore: hasMore,
            tracks: returnedTracks,
            manualPlaylists: sendsEverything ? manualPlaylists : manualPlaylists.filter { changedPlaylistIDs.contains($0.id) },
            smartPlaylists: sendsEverything ? smartPlaylists : []
        )
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        receivedMutations.append(req)
        await waitAtGate("push")
        if appliedBatchIDs.contains(req.batchID) {
            return SyncMutationAckMessage(
                batchID: req.batchID,
                alreadyApplied: true,
                appliedCount: 0,
                serverLatestSeq: changeLogEntries.last?.seq ?? 0
            )
        }
        appliedBatchIDs.insert(req.batchID)
        let count = req.playDeltas.count + req.ratingUpdates.count + req.lovedUpdates.count + req.playlistSnapshots.count + req.tagEdits.count
        return SyncMutationAckMessage(
            batchID: req.batchID,
            alreadyApplied: false,
            appliedCount: count,
            serverLatestSeq: changeLogEntries.last?.seq ?? 0
        )
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        requestedFileChunks.append((req.contentSHA256, req.byteOffset, req.preferAAC256))

        await waitAtGate(req.contentSHA256)

        if let delay = delayNanosecondsBySHA[req.contentSHA256], delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }

        if let limit = abortAfterChunkCountForSHA[req.contentSHA256] {
            let served = servedChunkCountForSHA[req.contentSHA256] ?? 0
            if served >= limit {
                // Not a problem with this one file, so the client stops as it does when the Wi-Fi drops.
                throw SyncErrorMessage(code: .protocolViolation, message: "Simulated mid-file Wi-Fi drop", retryable: true)
            }
            servedChunkCountForSHA[req.contentSHA256] = served + 1
        }

        guard let url = fileURLsBySHA256[req.contentSHA256] else {
            throw SyncErrorMessage(code: .fileNotFound, message: "Missing file \(req.contentSHA256)")
        }
        let reader = try FileChunkReader(
            fileURL: url,
            contentSHA256: req.contentSHA256,
            isTranscodedAAC256: req.preferAAC256
        )
        return try reader.readChunk(byteOffset: req.byteOffset, maxLength: req.maxLength)
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        requestedArtworkSHAs.append(req.artworkSHA256)
        guard let art = artworksBySHA256[req.artworkSHA256] else {
            throw SyncErrorMessage(code: .artworkNotFound, message: "Artwork missing")
        }
        let meta = SyncArtworkMeta(
            artworkSHA256: req.artworkSHA256,
            mimeType: art.mime,
            width: art.w,
            height: art.h,
            byteCount: art.data.count
        )
        return SyncArtworkResponseMessage(meta: meta, imageData: art.data)
    }

    func handleStorageFull(_ notice: SyncStorageFullMessage, fromPeerID: String) async {
        recordedStorageFullNotices.append(notice)
    }

    func didPairPeer(_ result: SyncPairingResult) async {
        pairedResults.append(result)
    }
}

// MARK: - End-to-End Mobile Sync Client Test Suite

@MainActor
final class MobileSyncClientTests: XCTestCase {
    private var tempDir: URL!
    private var musicDir: URL!
    private var stagingDir: URL!
    private var artworkDir: URL!
    private var stateDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileSyncClientTests-\(UUID().uuidString)", isDirectory: true)
        musicDir = tempDir.appendingPathComponent("Music", isDirectory: true)
        stagingDir = tempDir.appendingPathComponent("Staging", isDirectory: true)
        artworkDir = tempDir.appendingPathComponent("Artwork", isDirectory: true)
        stateDir = tempDir.appendingPathComponent("State", isDirectory: true)
        for dir in [tempDir!, musicDir!, stagingDir!, artworkDir!, stateDir!] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeFixtureBytes(count: Int, seed: UInt8) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            bytes[i] = UInt8((Int(seed) &+ i &* 31) & 0xFF)
        }
        return Data(bytes)
    }

    private func writeFixtureAudio(name: String, byteCount: Int, seed: UInt8) throws -> (url: URL, data: Data, sha256: String) {
        let dir = tempDir.appendingPathComponent("MacLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let data = makeFixtureBytes(count: byteCount, seed: seed)
        try data.write(to: url)
        return (url, data, SyncSHA256.hashData(data))
    }

    private func makeTrack(
        id: UUID = UUID(),
        title: String,
        artist: String = "Miles Davis",
        album: String = "Kind of Blue",
        trackNumber: Int? = 1,
        discNumber: Int? = 1,
        year: Int? = 1959,
        format: AudioFormat = .flac,
        filePath: String = "/mac/music/track.flac",
        fileSize: Int64 = 128_000,
        contentSHA256: String? = nil,
        artworkHash: String? = nil,
        isLoved: Bool = false,
        playCount: Int = 0,
        rating: Int = 0,
        dateAdded: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> Track {
        Track(
            id: id,
            filePath: filePath,
            fileSize: fileSize,
            dateAdded: dateAdded,
            format: format,
            codecName: format.displayName,
            sampleRate: 44_100,
            bitDepth: 16,
            durationSeconds: 240,
            isLossless: format.isLossless,
            artworkHash: artworkHash,
            title: title,
            artists: [artist],
            album: album,
            albumArtists: [artist],
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            rating: rating,
            playCount: playCount,
            isLoved: isLoved,
            contentSHA256: contentSHA256
        )
    }

    private func makeManager(
        database: LibraryDatabase,
        pskStore: any SyncPSKStore,
        idleTimer: (any MobileIdleTimerControlling)? = nil,
        submitter: any MobileBGTaskSubmitting = RecordingBGTaskSubmitter(),
        chunkSize: Int = 32 * 1024,
        safetyReserveBytes: Int64 = 0,
        availableBytesProvider: (@Sendable () -> Int64?)? = { 10 * 1024 * 1024 * 1024 },
        laneCount: Int = 2,
        notificationCenter: NotificationCenter = NotificationCenter()
    ) -> MobileSyncManager {
        let scheduler = MobileSyncScheduler(
            database: database,
            musicDirectoryURL: musicDir,
            stagingDirectoryURL: stagingDir,
            artworkCacheDirectoryURL: artworkDir,
            transportMode: .tcpPool(lanes: laneCount),
            chunkSize: chunkSize,
            safetyReserveBytes: safetyReserveBytes,
            availableBytesProvider: availableBytesProvider,
            notificationCenter: notificationCenter
        )
        let bgTasks = MobileSyncBackgroundTasks(
            idleTimer: idleTimer ?? RecordingIdleTimer(),
            checkpointStore: MobileSyncCheckpointStore(checkpointURL: stateDir.appendingPathComponent("checkpoint.json")),
            taskSubmitter: submitter
        )
        return MobileSyncManager(
            database: database,
            pskStore: pskStore,
            scheduler: scheduler,
            backgroundTasks: bgTasks,
            stateDirectoryURL: stateDir,
            localPeerID: "iphone-test-01",
            localDisplayName: "Test iPhone",
            localDeviceModel: "iPhone17,1",
            notificationCenter: notificationCenter,
            observeAppLifecycle: false
        )
    }

    // MARK: - 1. End-to-End Loopback Pairing & Single-Use 6-Digit Code Invalidation

    func testLoopbackSixDigitPairingStoresPersistentPSKAndPersistsPeerRecord() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairingSession, pairingPort) = try await server.startPairingWindow()

        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: phoneStore)

        let pairingEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: NWEndpoint.Port(rawValue: pairingPort)!
        )
        let discoveredMac = SyncDiscoveredMac(
            peerID: handler.serverPeerID,
            displayName: handler.serverDisplayName,
            endpoint: pairingEndpoint,
            txtRecords: ["ver": "2", "id": handler.serverPeerID, "name": handler.serverDisplayName, "pair": "1"]
        )

        // Invalid code length fails before hitting network
        do {
            try await manager.pair(with: discoveredMac, sixDigitCode: "123")
            XCTFail("Expected invalidSixDigitCode")
        } catch let err as MobileSyncClientError {
            XCTAssertEqual(err, .invalidSixDigitCode)
        }

        // Valid one-time 6-digit pairing succeeds over ephemeral TLS 1.2 PSK + X25519
        try await manager.pair(with: discoveredMac, sixDigitCode: pairingSession.code)

        XCTAssertEqual(manager.pairedPeers.count, 1)
        XCTAssertEqual(manager.pairedPeers.first?.peerID, handler.serverPeerID)
        XCTAssertEqual(manager.pairedPeers.first?.displayName, handler.serverDisplayName)
        XCTAssertEqual(manager.phase, .idle)

        // Persistent 256-bit PSK stored on both Mac and Phone, distinct from 6-digit ephemeral PSK
        let phonePSK = try XCTUnwrap(try phoneStore.loadPSK(forPeerID: handler.serverPeerID))
        let macPSK = try XCTUnwrap(try macStore.loadPSK(forPeerID: "iphone-test-01"))
        XCTAssertEqual(phonePSK.count, 32)
        XCTAssertEqual(phonePSK, macPSK)
        XCTAssertNotEqual(phonePSK, SyncPairingManager.deriveEphemeralPairingPSK(fromSixDigitCode: pairingSession.code))

        // Peer record persisted in SQLite LibraryDatabase
        let storedPeer = try await db.fetchSyncPeer(peerID: handler.serverPeerID)
        XCTAssertEqual(storedPeer?.peerID, handler.serverPeerID)

        // Reusing the exact same 6-digit code MUST fail because the single-use code was invalidated
        let secondPhoneStore = InMemorySyncPSKStore()
        let secondManager = makeManager(database: try LibraryDatabase.inMemory(), pskStore: secondPhoneStore)
        do {
            try await secondManager.pair(with: discoveredMac, sixDigitCode: pairingSession.code)
            XCTFail("Reusing single-use 6-digit pairing code must fail")
        } catch {
            // Expected failure because pairing listener and code were invalidated on first pairing
        }
    }

    // MARK: - 2. Strict Priority Ordering (Queued -> Loved & Most Played -> Recently Added -> Album/Track Order)

    func testPrioritySchedulerOrdersQueuedLovedRecentAndWholeAlbumsDeterministically() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldDate = now.addingTimeInterval(-120 * 24 * 60 * 60)
        let recentDate = now.addingTimeInterval(-3 * 24 * 60 * 60)

        let queuedSecond = makeTrack(title: "Queued #2", album: "Z Album", trackNumber: 9, dateAdded: oldDate)
        let queuedFirst = makeTrack(title: "Queued #1", album: "Y Album", trackNumber: 4, dateAdded: oldDate)
        let lovedTrack = makeTrack(title: "Loved Classic", album: "M Album", trackNumber: 2, isLoved: true, playCount: 3, dateAdded: oldDate)
        let mostPlayedTrack = makeTrack(title: "Heavy Rotation", album: "N Album", trackNumber: 5, isLoved: false, playCount: 42, dateAdded: oldDate)
        let recentTrack2 = makeTrack(title: "Recent Track 2", artist: "Bill Evans", album: "New Arrival", trackNumber: 2, dateAdded: recentDate)
        let recentTrack1 = makeTrack(title: "Recent Track 1", artist: "Bill Evans", album: "New Arrival", trackNumber: 1, dateAdded: recentDate)
        let albumATrack2 = makeTrack(title: "Album A Track 2", artist: "A Artist", album: "First Album", trackNumber: 2, year: 1960, dateAdded: oldDate)
        let albumATrack1 = makeTrack(title: "Album A Track 1", artist: "A Artist", album: "First Album", trackNumber: 1, year: 1960, dateAdded: oldDate)
        let albumBTrack1 = makeTrack(title: "Album B Track 1", artist: "B Artist", album: "Second Album", trackNumber: 1, year: 1965, dateAdded: oldDate)

        // Deliberately pass tracks in scrambled order
        let scrambled = [
            albumBTrack1,
            recentTrack2,
            albumATrack2,
            mostPlayedTrack,
            queuedSecond,
            lovedTrack,
            albumATrack1,
            recentTrack1,
            queuedFirst
        ]

        let ordered = MobileSyncScheduler.prioritizeTracks(
            scrambled,
            prioritizedTrackIDs: [queuedFirst.id, queuedSecond.id],
            referenceDate: now
        )

        XCTAssertEqual(ordered.map(\.track.title), [
            "Queued #1",
            "Queued #2",
            "Loved Classic",
            "Heavy Rotation",
            "Recent Track 1",
            "Recent Track 2",
            "Album A Track 1",
            "Album A Track 2",
            "Album B Track 1"
        ])

        XCTAssertEqual(ordered.map(\.tier), [
            .selectedOrQueued,
            .selectedOrQueued,
            .lovedAndMostPlayed,
            .lovedAndMostPlayed,
            .recentlyAdded,
            .recentlyAdded,
            .albumOrder,
            .albumOrder,
            .albumOrder
        ])
    }

    // MARK: - 3. Immediate Playability After First Track Commit, Artwork Dedup & Tag-Only Zero Redownload

    func testFirstTrackIsImmediatelyPlayableWhileRemainingTracksTransferAndArtworkAndTagsDeduplicate() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let f1 = try writeFixtureAudio(name: "01_SoWhat.flac", byteCount: 64 * 1024, seed: 11)
        let f2 = try writeFixtureAudio(name: "02_Freddie.flac", byteCount: 64 * 1024, seed: 22)
        let f3 = try writeFixtureAudio(name: "03_BlueInGreen.flac", byteCount: 64 * 1024, seed: 33)

        let sharedAlbumArt = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22, 0x33, 0x44, 0x55])
        let artSHA = SyncSHA256.hashData(sharedAlbumArt)

        let t1 = makeTrack(title: "So What", trackNumber: 1, fileSize: Int64(f1.data.count), contentSHA256: f1.sha256, artworkHash: artSHA, isLoved: true)
        let t2 = makeTrack(title: "Freddie Freeloader", trackNumber: 2, fileSize: Int64(f2.data.count), contentSHA256: f2.sha256, artworkHash: artSHA)
        let t3 = makeTrack(title: "Blue in Green", trackNumber: 3, fileSize: Int64(f3.data.count), contentSHA256: f3.sha256, artworkHash: artSHA)
        let unsupportedWMA = makeTrack(title: "WMA Bonus", trackNumber: 4, format: .wma, fileSize: 100_000, contentSHA256: "deadbeef")

        await handler.setFile(sha256: f1.sha256, url: f1.url)
        await handler.setFile(sha256: f2.sha256, url: f2.url)
        await handler.setFile(sha256: f3.sha256, url: f3.url)
        await handler.setArtwork(sha256: artSHA, data: sharedAlbumArt)
        // Gate track 2 deterministically so track 1 can be inspected while track 2 is still in flight
        await handler.armGate(sha256: f2.sha256)
        defer { Task { await handler.releaseAllGates() } }
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: t1.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .track, entityID: t2.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 3, entityType: .track, entityID: t3.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 4, entityType: .track, entityID: unsupportedWMA.id.uuidString, op: .upsert)
            ],
            tracks: [t3, t2, t1, unsupportedWMA]
        )

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()

        let db = try LibraryDatabase.inMemory()
        let nc = NotificationCenter()
        let idleTimer = RecordingIdleTimer()
        let submitter = RecordingBGTaskSubmitter()
        let manager = makeManager(
            database: db,
            pskStore: phoneStore,
            idleTimer: idleTimer,
            submitter: submitter,
            chunkSize: 32 * 1024,
            notificationCenter: nc
        )

        let pairingEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!)
        let discovered = SyncDiscoveredMac(peerID: handler.serverPeerID, displayName: handler.serverDisplayName, endpoint: pairingEndpoint, txtRecords: ["pair": "1"])
        try await manager.pair(with: discovered, sixDigitCode: pairSession.code)

        let syncPortVal = await server.syncPort
        let syncPort = try XCTUnwrap(syncPortVal)
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: syncPort)!)

        // Observe `.sonoKeepMobileLibraryDidChange` to verify track 1 is already committed and playable
        // BEFORE track 2 and track 3 finish!
        @MainActor final class SyncCompletionFlag { var finished = false }
        var firstCommitObservedWhileSyncing = false
        var firstCommittedTrackID: UUID?
        let syncState = SyncCompletionFlag()
        let observer = nc.addObserver(forName: .sonoKeepMobileLibraryDidChange, object: nil, queue: nil) { note in
            guard let tid = note.userInfo?["trackID"] as? UUID else { return }
            MainActor.assumeIsolated {
                guard firstCommittedTrackID == nil else { return }
                firstCommittedTrackID = tid
                if case .syncing(let completed, let total, _, _) = manager.phase, completed < total {
                    firstCommitObservedWhileSyncing = true
                }
            }
        }
        defer { nc.removeObserver(observer) }

        let syncTask = Task {
            defer { syncState.finished = true }
            return try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        }

        let track1CommittedMidSync = await eventually {
            firstCommittedTrackID != nil || syncState.finished
        }
        XCTAssertTrue(track1CommittedMidSync, "Timed out waiting for first track commit notification")
        if let committedID = firstCommittedTrackID {
            let midSyncTrack = try await db.fetchTrack(id: committedID)
            XCTAssertNotNil(midSyncTrack, "Track 1 must be persisted and playable while track 2 is still gated")
        }
        // iOS only carries a sync on in the background when it is asked while the app is still in front.
        manager.handleAppWillResignActive()
        manager.handleAppWillResignActive()
        if #available(iOS 26.0, *) {
            let asked = await eventually { !submitter.submitted.isEmpty }
            XCTAssertTrue(asked)
        }
        await handler.releaseGate(sha256: f2.sha256)
        let summary = try await syncTask.value
        if #available(iOS 26.0, *) {
            let asks = submitter.submitted.filter { $0.identifier == MobileSyncBackgroundTasks.continuedSyncIdentifier }
            XCTAssertEqual(asks.count, 1, "Asked once, however often the app loses the focus")
            XCTAssertEqual(
                submitter.cancelledIdentifiers.filter { $0 == MobileSyncBackgroundTasks.continuedSyncIdentifier }.count, 1,
                "A sync that is finished leaves no task behind"
            )
        }

        XCTAssertEqual(summary.downloadedAudioCount, 3)
        XCTAssertEqual(summary.downloadedArtworkCount, 1)
        XCTAssertEqual(summary.skippedUnsupportedCount, 1)
        XCTAssertNotNil(manager.skippedUnsupportedSummary)

        // Track 1 (Loved) arrived first and triggered `.sonoKeepMobileLibraryDidChange` before tracks 2 & 3 finished
        XCTAssertEqual(firstCommittedTrackID, t1.id)
        XCTAssertTrue(firstCommitObservedWhileSyncing, "First track must be committed and playable while remaining tracks transfer")

        // Artwork was downloaded ONCE for all 3 tracks on the album (never 3 times!)
        let artRequests = await handler.requestedArtworkSHAs
        XCTAssertEqual(artRequests, [artSHA])

        // All 3 committed tracks exist in LibraryDatabase with bit-exact audio bytes on disk
        let fetched1 = try await db.fetchTrack(id: t1.id)
        let committed1 = try XCTUnwrap(fetched1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: committed1.filePath)), f1.data)
        XCTAssertFalse(committed1.isOffline)
        let fetchedUnsupported = try await db.fetchTrack(id: unsupportedWMA.id)
        XCTAssertNil(fetchedUnsupported)

        // Idle timer was enabled during foreground sync and restored to false upon completion
        XCTAssertTrue(idleTimer.states.contains(true))
        XCTAssertFalse(idleTimer.isIdleTimerDisabled)

        // Now verify tag-only change on Mac NEVER re-downloads audio!
        await handler.clearChunkLog()
        var renamedT1 = t1
        renamedT1.title = "So What (Remastered)"
        renamedT1.tagsUpdatedAt = Date().addingTimeInterval(60)
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 5, entityType: .track, entityID: renamedT1.id.uuidString, op: .tagEdit, originDeviceID: handler.serverPeerID)
            ],
            tracks: [renamedT1]
        )

        let deltaSummary = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        XCTAssertEqual(deltaSummary.metadataUpdatedTrackCount, 1)
        XCTAssertEqual(deltaSummary.downloadedAudioCount, 0)
        let chunksDuringTagEdit = await handler.requestedFileChunks
        XCTAssertTrue(chunksDuringTagEdit.isEmpty, "Tag-only change must never re-download audio bytes")
        let fetchedUpdated = try await db.fetchTrack(id: t1.id)
        let updatedLocal = try XCTUnwrap(fetchedUpdated)
        XCTAssertEqual(updatedLocal.title, "So What (Remastered)")
    }

    // MARK: - 4. Byte-Exact `.skpart` Resume After Mid-File Abort

    func testByteExactSkpartResumeAfterMidFileAbort() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        // 160 KiB file with 32 KiB chunks -> 5 chunks total
        let fixture = try writeFixtureAudio(name: "LongTrack.flac", byteCount: 160 * 1024 + 777, seed: 42)
        let track = makeTrack(title: "A Love Supreme", fileSize: Int64(fixture.data.count), contentSHA256: fixture.sha256)

        await handler.setFile(sha256: fixture.sha256, url: fixture.url)
        await handler.configure(
            entries: [ChangeLogEntry(seq: 1, entityType: .track, entityID: track.id.uuidString, op: .upsert)],
            tracks: [track]
        )
        // Abort after serving exactly 2 chunks (64 KiB) using 1 data lane for deterministic chunk count
        await handler.setAbortAfterChunks(sha256: fixture.sha256, count: 2)

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()

        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(
            database: db,
            pskStore: phoneStore,
            chunkSize: 32 * 1024,
            laneCount: 1
        )

        let pairingEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!)
        try await manager.pair(
            with: SyncDiscoveredMac(peerID: handler.serverPeerID, displayName: handler.serverDisplayName, endpoint: pairingEndpoint, txtRecords: ["pair": "1"]),
            sixDigitCode: pairSession.code
        )

        let syncPortVal = await server.syncPort
        let syncPort = try XCTUnwrap(syncPortVal)
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: syncPort)!)

        // First sync aborts mid-file after 2 chunks (64 KiB)
        do {
            _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
            XCTFail("Expected simulated mid-file abort")
        } catch {
            // Expected failure
        }

        // Verify `.skpart` is preserved at exact 64 KiB byte offset and checkpoint saved
        let resumedOffset = manager.scheduler.partialFileByteOffset(forContentSHA256: fixture.sha256)
        XCTAssertEqual(resumedOffset, 64 * 1024)
        XCTAssertEqual(manager.activeCheckpoint?.activePartByteOffset, 64 * 1024)

        // Clear fault injection and chunk log, then resume sync
        await handler.setAbortAfterChunks(sha256: fixture.sha256, count: nil)
        await handler.clearChunkLog()

        let resumeSummary = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        XCTAssertEqual(resumeSummary.downloadedAudioCount, 1)

        // First chunk requested on resume MUST start at exact 64 KiB offset, never byte 0!
        let resumeChunks = await handler.requestedFileChunks
        XCTAssertEqual(resumeChunks.first?.offset, 64 * 1024)
        XCTAssertFalse(resumeChunks.contains(where: { $0.offset == 0 }), "Resume must never re-download bytes already in .skpart")

        // Final committed file passes full SHA-256 and matches original byte-for-byte
        let fetchedSaved = try await db.fetchTrack(id: track.id)
        let savedTrack = try XCTUnwrap(fetchedSaved)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: savedTrack.filePath)), fixture.data)
        XCTAssertEqual(manager.scheduler.partialFileByteOffset(forContentSHA256: fixture.sha256), 0)
    }

    /// One song that the Mac cannot send used to stop every sync at the same place, so nothing after it ever arrived.
    func testOneSongTheMacCannotSendDoesNotBlockTheOthersAndIsRetried() async throws {
        let macStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        var tracks: [Track] = []
        var fixtures: [(url: URL, data: Data, sha256: String)] = []
        for index in 1...4 {
            let fixture = try writeFixtureAudio(name: "Song\(index).flac", byteCount: 40 * 1024 + index, seed: UInt8(index))
            fixtures.append(fixture)
            tracks.append(makeTrack(title: "Song \(index)", trackNumber: index, contentSHA256: fixture.sha256))
            // The second song's file is missing on the Mac.
            if index != 2 { await handler.setFile(sha256: fixture.sha256, url: fixture.url) }
        }
        await handler.configure(
            entries: tracks.enumerated().map {
                ChangeLogEntry(seq: Int64($0.offset + 1), entityType: .track, entityID: $0.element.id.uuidString, op: .upsert)
            },
            tracks: tracks
        )
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)

        let first = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        XCTAssertEqual(first.downloadedAudioCount, 3)
        XCTAssertEqual(first.failedTrackCount, 1)
        XCTAssertEqual(first.latestInSeq, 4)
        XCTAssertTrue(manager.failedTransferSummary?.contains("Song 2") == true)
        var saved = try await db.fetchTracks(ids: tracks.map(\.id))
        XCTAssertEqual(Set(saved.map(\.title)), ["Song 1", "Song 3", "Song 4"])

        // Still missing: the next sync tries only that song and stays usable.
        await handler.clearChunkLog()
        let second = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        XCTAssertEqual(second.downloadedAudioCount, 0)
        XCTAssertEqual(second.failedTrackCount, 1)
        let requested = await handler.requestedFileChunks
        XCTAssertEqual(Set(requested.map(\.sha)), [fixtures[1].sha256])

        // Back in place: it arrives although the change log has nothing new.
        await handler.setFile(sha256: fixtures[1].sha256, url: fixtures[1].url)
        let third = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        XCTAssertEqual(third.downloadedAudioCount, 1)
        XCTAssertEqual(third.failedTrackCount, 0)
        XCTAssertNil(manager.failedTransferSummary)
        saved = try await db.fetchTracks(ids: tracks.map(\.id))
        XCTAssertEqual(saved.count, 4)
        let recovered = try XCTUnwrap(saved.first { $0.title == "Song 2" })
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: recovered.filePath)), fixtures[1].data)
    }

    /// The library here refuses a song or a playlist in a folder it does not know, and nearly every song of a Mac is in one.
    func testSongsAndPlaylistsInFoldersOfTheMacArrive() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        let audio = try writeFixtureAudio(name: "Folder.flac", byteCount: 50_000, seed: 72)
        var song = makeTrack(title: "In a folder", fileSize: 50_000, contentSHA256: audio.sha256)
        song.sourceID = UUID()
        var playlist = ManualPlaylist(name: "In a folder", trackIDs: [song.id])
        playlist.folderID = UUID()
        await handler.setFile(sha256: audio.sha256, url: audio.url)
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: song.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .manualPlaylist, entityID: playlist.id.uuidString, op: .upsert)
            ],
            tracks: [song], manualPlaylists: [playlist]
        )
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)
        let report = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        XCTAssertEqual(report.downloadedAudioCount, 1)
        let saved = try await db.fetchTrack(id: song.id)
        XCTAssertEqual(saved?.title, "In a folder")
        XCTAssertNil(saved?.sourceID)
        let list = try await db.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(list?.trackIDs, [song.id])
    }

    /// Choosing other music and deleting a song while a sync runs: both were forgotten when it ended.
    func testWhatTheUserDoesDuringASyncIsNotForgotten() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        let audio = try writeFixtureAudio(name: "Slow.flac", byteCount: 50_000, seed: 74)
        let song = makeTrack(title: "Slow", fileSize: 50_000, contentSHA256: audio.sha256)
        await handler.setFile(sha256: audio.sha256, url: audio.url)
        await handler.configure(
            entries: [ChangeLogEntry(seq: 1, entityType: .track, entityID: song.id.uuidString, op: .upsert)], tracks: [song]
        )
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)

        await handler.armGate(sha256: audio.sha256)
        let sync = Task { try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint) }
        let asked = await eventually { await !handler.requestedFileChunks.isEmpty }
        XCTAssertTrue(asked)
        let chosen = SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: 5_000_000)
        await manager.updateScope(chosen, forPeerID: handler.serverPeerID)
        await handler.releaseAllGates()
        _ = try await sync.value
        XCTAssertEqual(manager.scope(forPeerID: handler.serverPeerID).spaceLimitBytes, 5_000_000)
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        let onTheMac = await handler.currentScope
        XCTAssertEqual(onTheMac.spaceLimitBytes, 5_000_000, "the next sync tells the Mac")

        // The same while the phone sends its changes.
        try await db.upsertManualPlaylist(ManualPlaylist(name: "Mine", trackIDs: [song.id]))
        await handler.armGate(sha256: "push")
        let second = Task { try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint) }
        let sent = await eventually { await !handler.receivedMutations.isEmpty }
        XCTAssertTrue(sent)
        await manager.updateScope(
            SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: 6_000_000), forPeerID: handler.serverPeerID
        )
        _ = try await db.deleteMobileTracks(ids: [song.id], managedDirectory: musicDir)
        manager.noteTracksRemovedOnDevice([song.id])
        await handler.releaseAllGates()
        _ = try await second.value
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        let after = await handler.currentScope
        XCTAssertEqual(after.spaceLimitBytes, 6_000_000)
        let deleted = try await db.fetchTrack(id: song.id)
        XCTAssertNil(deleted, "The user removed this song from the phone")

        // And while the Mac says hello, or works out what the old choice means, which takes seconds in a big library.
        for (gate, limit) in [("hello", Int64(7_000_000)), ("scope", 8_000_000)] {
            await handler.armGate(sha256: gate)
            let third = Task { try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint) }
            let waits = await eventually { await handler.isSomeoneWaiting(at: gate) }
            XCTAssertTrue(waits)
            await manager.updateScope(
                SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: limit), forPeerID: handler.serverPeerID
            )
            await handler.releaseAllGates()
            _ = try await third.value
            XCTAssertEqual(manager.scope(forPeerID: handler.serverPeerID).spaceLimitBytes, limit)
            _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
            let last = await handler.currentScope
            XCTAssertEqual(last.spaceLimitBytes, limit)
        }
    }

    /// After pairing again the phone goes through its whole change log. A playlist it had deleted once, and that has come
    /// back from the Mac since, was then deleted on the Mac and here.
    func testAPlaylistThatCameBackIsNotDeletedAfterPairingAgain() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let gone = ManualPlaylist(name: "Gone"), back = ManualPlaylist(name: "Back"), smart = SmartPlaylist(name: "Back, too")
        for playlist in [gone, back] {
            try await db.upsertManualPlaylist(playlist)
            try await db.deleteManualPlaylist(id: playlist.id)
        }
        try await db.upsertSmartPlaylist(smart)
        try await db.deleteSmartPlaylist(id: smart.id)
        try await db.upsertManualPlaylist(back, originDeviceID: handler.serverPeerID)
        try await db.upsertSmartPlaylist(smart, originDeviceID: handler.serverPeerID)
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        let sent = await handler.receivedMutations
        XCTAssertEqual(sent.flatMap(\.deletedManualPlaylistIDs), [gone.id])
        XCTAssertEqual(sent.flatMap(\.deletedSmartPlaylistIDs), [])
    }

    func testANewCoverFromTheMacsLibraryArrives() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        let audio = try writeFixtureAudio(name: "Cover.flac", byteCount: 50_000, seed: 73)
        var song = makeTrack(title: "Cover", fileSize: 50_000, contentSHA256: audio.sha256)
        await handler.setFile(sha256: audio.sha256, url: audio.url)
        await handler.configure(
            entries: [ChangeLogEntry(seq: 1, entityType: .track, entityID: song.id.uuidString, op: .upsert)], tracks: [song]
        )
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)

        let cover = Data([1, 2, 3, 4]), hash = SyncSHA256.hashData(cover)
        await handler.setArtwork(sha256: hash, data: cover)
        song.artworkHash = hash
        song.hasFrontCover = true
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: song.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .track, entityID: song.id.uuidString, op: .upsert)
            ],
            tracks: [song]
        )
        let second = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        XCTAssertEqual(second.downloadedAudioCount, 0)
        let saved = try await db.fetchTrack(id: song.id)
        XCTAssertEqual(saved?.artworkHash, hash)
        let picture = try await db.fetchArtwork(hash: hash)
        XCTAssertEqual(picture?.data, cover)
    }

    func testASongDeletedOnThePhoneStaysDeletedWhenTheMacPlaysIt() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        let audio = try writeFixtureAudio(name: "Gone.flac", byteCount: 60_000, seed: 71)
        var song = makeTrack(title: "Gone", fileSize: 60_000, contentSHA256: audio.sha256)
        await handler.setFile(sha256: audio.sha256, url: audio.url)
        await handler.configure(
            entries: [ChangeLogEntry(seq: 1, entityType: .track, entityID: song.id.uuidString, op: .upsert)], tracks: [song]
        )
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        let arrived = try await db.fetchTrack(id: song.id)
        XCTAssertNotNil(arrived)

        _ = try await db.deleteMobileTracks(ids: [song.id], managedDirectory: musicDir)
        manager.noteTracksRemovedOnDevice([song.id])
        song.playCount = 1
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: song.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .track, entityID: song.id.uuidString, op: .upsert)
            ],
            tracks: [song]
        )
        let second = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        XCTAssertEqual(second.downloadedAudioCount, 0)
        let after = try await db.fetchTrack(id: song.id)
        XCTAssertNil(after, "The user removed this song from the phone")
    }

    /// A first sync that was stopped starts with everything again. Songs deleted in between came back with it.
    func testASongDeletedAfterAnInterruptedSyncStaysDeleted() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        let first = try writeFixtureAudio(name: "Early.flac", byteCount: 40_000, seed: 91)
        let second = try writeFixtureAudio(name: "Late.flac", byteCount: 40_000, seed: 92)
        let early = makeTrack(title: "Early", trackNumber: 1, fileSize: 40_000, contentSHA256: first.sha256)
        let late = makeTrack(title: "Late", trackNumber: 2, fileSize: 40_000, contentSHA256: second.sha256)
        await handler.setFile(sha256: first.sha256, url: first.url)
        await handler.setFile(sha256: second.sha256, url: second.url)
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: early.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .track, entityID: late.id.uuidString, op: .upsert)
            ],
            tracks: [early, late]
        )
        await handler.armGate(sha256: second.sha256)
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)
        let peerID = handler.serverPeerID
        let interrupted = Task { _ = try? await manager.syncWithPeer(peerID: peerID, endpoint: endpoint) }
        let arrived = await eventually { ((try? await db.fetchTrack(id: early.id)) ?? nil) != nil }
        XCTAssertTrue(arrived)
        interrupted.cancel()
        await handler.releaseAllGates()
        await interrupted.value

        _ = try await db.deleteMobileTracks(ids: [early.id], managedDirectory: musicDir)
        manager.noteTracksRemovedOnDevice([early.id])
        _ = try await manager.syncWithPeer(peerID: peerID, endpoint: endpoint)
        let deleted = try await db.fetchTrack(id: early.id)
        XCTAssertNil(deleted, "The user removed this song from the phone")
        let finished = try await db.fetchTrack(id: late.id)
        XCTAssertNotNil(finished)
    }

    /// Deleting a song to free space on the phone and then renaming a playlist took the song out of the Mac's playlist.
    func testASongDeletedOnThePhoneStaysInTheMacsPlaylist() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        var songs: [Track] = []
        for number in 1...3 {
            let audio = try writeFixtureAudio(name: "List\(number).flac", byteCount: 40_000, seed: UInt8(80 + number))
            await handler.setFile(sha256: audio.sha256, url: audio.url)
            songs.append(makeTrack(title: "List \(number)", fileSize: 40_000, contentSHA256: audio.sha256))
        }
        let ids = songs.map(\.id)
        let playlist = ManualPlaylist(name: "Evening", trackIDs: ids)
        let entries = songs.enumerated().map { index, song in
            ChangeLogEntry(seq: Int64(index + 1), entityType: .track, entityID: song.id.uuidString, op: .upsert)
        }
        await handler.configure(entries: entries, tracks: songs, manualPlaylists: [playlist])
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)

        _ = try await db.deleteMobileTracks(ids: [ids[1]], managedDirectory: musicDir)
        manager.noteTracksRemovedOnDevice([ids[1]])
        let fetched = try await db.fetchManualPlaylist(id: playlist.id)
        var edited = try XCTUnwrap(fetched)
        XCTAssertEqual(edited.trackIDs, [ids[0], ids[2]])
        edited.name = "Late Evening"
        // The third song is taken out by hand: that is an edit and belongs on the Mac too.
        edited.trackIDs = [ids[0]]
        edited.dateModified = Date().addingTimeInterval(5)
        try await db.upsertManualPlaylist(edited)
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)

        let pushed = await handler.receivedMutations.flatMap(\.playlistSnapshots).last { $0.playlistID == playlist.id }
        XCTAssertEqual(pushed?.name, "Late Evening")
        XCTAssertEqual(pushed?.liveTrackIDs, [ids[0], ids[1]])
    }

    /// Taken out of the playlist by hand first: deleting the song afterwards does not undo that.
    func testASongTakenOutOfAPlaylistAndThenDeletedLeavesTheMacsPlaylist() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        var songs: [Track] = []
        for number in 1...3 {
            let audio = try writeFixtureAudio(name: "List\(number).flac", byteCount: 40_000, seed: UInt8(80 + number))
            await handler.setFile(sha256: audio.sha256, url: audio.url)
            songs.append(makeTrack(title: "List \(number)", fileSize: 40_000, contentSHA256: audio.sha256))
        }
        let ids = songs.map(\.id)
        let playlist = ManualPlaylist(name: "Evening", trackIDs: ids)
        let entries = songs.enumerated().map { index, song in
            ChangeLogEntry(seq: Int64(index + 1), entityType: .track, entityID: song.id.uuidString, op: .upsert)
        }
        await handler.configure(entries: entries, tracks: songs, manualPlaylists: [playlist])
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!), txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!)
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)

        let fetched = try await db.fetchManualPlaylist(id: playlist.id)
        var edited = try XCTUnwrap(fetched)
        edited.trackIDs = [ids[0], ids[2]]
        edited.dateModified = Date().addingTimeInterval(5)
        try await db.upsertManualPlaylist(edited)
        await manager.settlePlaylists(beforeRemoving: [ids[1]])
        _ = try await db.deleteMobileTracks(ids: [ids[1]], managedDirectory: musicDir)
        manager.noteTracksRemovedOnDevice([ids[1]])
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)

        let pushed = await handler.receivedMutations.flatMap(\.playlistSnapshots).last { $0.playlistID == playlist.id }
        XCTAssertEqual(pushed?.liveTrackIDs, [ids[0], ids[2]])
    }

    func testSongsNotOnThePhoneKeepTheirPlace() {
        let ids = (0..<5).map { _ in UUID() }
        let start = Date(timeIntervalSince1970: 1_000)
        let known = SyncPlaylistSnapshot(
            playlistID: UUID(), name: "Evening", metadataUpdatedAt: start, originDeviceID: "mac",
            entries: ids.enumerated().map { index, id in
                SyncPlaylistEntry(trackID: id, orderKey: Double(index + 1) * 1000, addedAt: start, originDeviceID: "mac")
            }
        )
        func live(_ onPhone: [UUID], without absent: Set<UUID>) -> [UUID] {
            var edit = ManualPlaylist(id: known.playlistID, name: "Late Evening", trackIDs: onPhone)
            edit.dateModified = start.addingTimeInterval(10)
            return known.reconciled(with: edit, originDeviceID: "phone", absentTrackIDs: absent).liveTrackIDs
        }
        XCTAssertEqual(live([ids[1], ids[2], ids[4]], without: [ids[0], ids[3]]), ids)
        XCTAssertEqual(live([], without: [ids[2]]), [ids[2]])
        XCTAssertEqual(live([ids[4]], without: []), [ids[4]])
    }

    // MARK: - 5. Disk-Full Clean Stop With Exact Shortfall Bytes & Mac Notification

    func testASongAddedToASyncedPlaylistArrives() async throws {
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        let first = try writeFixtureAudio(name: "First.flac", byteCount: 60_000, seed: 61)
        let second = try writeFixtureAudio(name: "Second.flac", byteCount: 60_000, seed: 62)
        let firstSong = makeTrack(title: "First Song", fileSize: 60_000, contentSHA256: first.sha256)
        let secondSong = makeTrack(title: "Second Song", fileSize: 60_000, contentSHA256: second.sha256)
        var playlist = ManualPlaylist(name: "Evening", trackIDs: [firstSong.id])
        let scope = SyncScopeConfiguration(syncEntireLibrary: false, manualPlaylistIDs: [playlist.id])
        await handler.setFile(sha256: first.sha256, url: first.url)
        await handler.setFile(sha256: second.sha256, url: second.url)
        await handler.configure(
            scope: scope,
            entries: [ChangeLogEntry(seq: 1, entityType: .track, entityID: firstSong.id.uuidString, op: .upsert)],
            tracks: [firstSong], manualPlaylists: [playlist]
        )
        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()
        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: InMemorySyncPSKStore())
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!),
                txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let endpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort))!
        )
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        let early = try await db.fetchTrack(id: secondSong.id)
        XCTAssertNil(early)

        // On the Mac only the playlist changes. The song itself has been there all along.
        playlist.trackIDs.append(secondSong.id)
        playlist.dateModified = Date().addingTimeInterval(5)
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: firstSong.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .manualPlaylist, entityID: playlist.id.uuidString, op: .upsert)
            ],
            tracks: [firstSong, secondSong], manualPlaylists: [playlist]
        )
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: endpoint)
        let arrived = try await db.fetchTrack(id: secondSong.id)
        XCTAssertNotNil(arrived, "A song added to a synced playlist belongs on the phone")
        let synced = try await db.fetchManualPlaylist(id: playlist.id)
        XCTAssertEqual(synced?.trackIDs, [firstSong.id, secondSong.id])
    }

    func testDiskFullStopsCleanlySendsNoticeAndReportsExactNeededBytes() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let fileSize = 5 * 1024 * 1024 // 5 MiB
        let fixture = try writeFixtureAudio(name: "LargeMaster.flac", byteCount: fileSize, seed: 7)
        let track = makeTrack(title: "Symphony No. 9", fileSize: Int64(fileSize), contentSHA256: fixture.sha256)

        let playlist = ManualPlaylist(name: "Evening", trackIDs: [track.id])

        await handler.setFile(sha256: fixture.sha256, url: fixture.url)
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: track.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .manualPlaylist, entityID: playlist.id.uuidString, op: .upsert)
            ],
            tracks: [track], manualPlaylists: [playlist]
        )

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()

        let db = try LibraryDatabase.inMemory()
        let idleTimer = RecordingIdleTimer()
        let availableBytes: Int64 = 2 * 1024 * 1024 // 2 MiB available
        let safetyReserve: Int64 = 1 * 1024 * 1024  // 1 MiB safety reserve -> required = 6 MiB, shortfall = 4 MiB
        let expectedShortfall: Int64 = Int64(fileSize) + safetyReserve - availableBytes

        let center = NotificationCenter()
        let manager = makeManager(
            database: db,
            pskStore: phoneStore,
            idleTimer: idleTimer,
            chunkSize: 256 * 1024,
            safetyReserveBytes: safetyReserve,
            availableBytesProvider: { availableBytes },
            notificationCenter: center
        )

        let pairingEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!)
        try await manager.pair(
            with: SyncDiscoveredMac(peerID: handler.serverPeerID, displayName: handler.serverDisplayName, endpoint: pairingEndpoint, txtRecords: ["pair": "1"]),
            sixDigitCode: pairSession.code
        )

        let syncPortVal = await server.syncPort
        let syncPort = try XCTUnwrap(syncPortVal)
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: syncPort)!)

        // The playlist is saved before the first song. It must not stay hidden until the app is started again.
        let libraryIsTold = expectation(
            forNotification: .sonoKeepMobileLibraryDidChange, object: nil, notificationCenter: center
        )
        do {
            _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
            XCTFail("Expected storageFull error")
        } catch SyncTransferError.storageFull(_, let avail, let shortfall) {
            XCTAssertEqual(avail, availableBytes)
            XCTAssertEqual(shortfall, expectedShortfall)
        }

        await fulfillment(of: [libraryIsTold], timeout: 30)
        let savedPlaylist = try await db.fetchManualPlaylist(id: playlist.id)
        XCTAssertNotNil(savedPlaylist)

        XCTAssertEqual(manager.phase, .storageFull(neededBytes: expectedShortfall, availableBytes: availableBytes))
        XCTAssertEqual(manager.phase.statusLine, "Not enough space. Free up 5 MB to continue")
        XCTAssertFalse(idleTimer.isIdleTimerDisabled, "Idle timer must always reset to false on storage full")

        // Wait deterministically for the server actor to record the storageFull frame
        let recordedNotice = await eventually {
            await !handler.recordedStorageFullNotices.isEmpty
        }
        XCTAssertTrue(recordedNotice, "Timed out waiting for Mac server to record storageFull notice")
        let notices = await handler.recordedStorageFullNotices
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.pausedContentSHA256, fixture.sha256)
        XCTAssertEqual(notices.first?.shortfallBytes, expectedShortfall)
    }

    // MARK: - 6. Zero Silent Deletion Without Explicit User Consent

    func testZeroSilentDeletionRequiresExplicitUserConsent() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let f1 = try writeFixtureAudio(name: "KeepMe.flac", byteCount: 32 * 1024, seed: 1)
        let f2 = try writeFixtureAudio(name: "RemoveMe.flac", byteCount: 32 * 1024, seed: 2)
        let t1 = makeTrack(title: "Keep Me", trackNumber: 1, fileSize: Int64(f1.data.count), contentSHA256: f1.sha256)
        let t2 = makeTrack(title: "Remove Me", trackNumber: 2, fileSize: Int64(f2.data.count), contentSHA256: f2.sha256)

        await handler.setFile(sha256: f1.sha256, url: f1.url)
        await handler.setFile(sha256: f2.sha256, url: f2.url)
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: t1.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .track, entityID: t2.id.uuidString, op: .upsert)
            ],
            tracks: [t1, t2]
        )

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()

        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: phoneStore)
        let pairingEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!)
        try await manager.pair(
            with: SyncDiscoveredMac(peerID: handler.serverPeerID, displayName: handler.serverDisplayName, endpoint: pairingEndpoint, txtRecords: ["pair": "1"]),
            sixDigitCode: pairSession.code
        )

        let syncPortVal = await server.syncPort
        let syncPort = try XCTUnwrap(syncPortVal)
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: syncPort)!)

        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        let fetchedLocal1 = try await db.fetchTrack(id: t1.id)
        let fetchedLocal2 = try await db.fetchTrack(id: t2.id)
        let local1 = try XCTUnwrap(fetchedLocal1)
        let local2 = try XCTUnwrap(fetchedLocal2)

        // Both tracks leave Mac sync scope -> Mac emits `.delete` change_log entries
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 3, entityType: .track, entityID: t1.id.uuidString, op: .delete),
                ChangeLogEntry(seq: 4, entityType: .track, entityID: t2.id.uuidString, op: .delete)
            ],
            tracks: []
        )

        let removalSync = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        XCTAssertEqual(removalSync.queuedPendingDeletionCount, 2)

        // ZERO silent deletions: both tracks and audio files MUST still exist on device!
        let stillThere1 = try await db.fetchTrack(id: t1.id)
        let stillThere2 = try await db.fetchTrack(id: t2.id)
        XCTAssertNotNil(stillThere1)
        XCTAssertNotNil(stillThere2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: local1.filePath))
        XCTAssertTrue(FileManager.default.fileExists(atPath: local2.filePath))
        XCTAssertEqual(Set(manager.pendingDeletions.map(\.trackID)), [t1.id, t2.id])

        // User consents to remove ONLY t2, leaving t1 protected
        let decision = try await manager.confirmPendingDeletions([t2.id])
        XCTAssertEqual(decision.allowedToDelete, [t2.id])
        XCTAssertEqual(decision.protectedFromSilentDelete, [t1.id])

        let afterConfirm2 = try await db.fetchTrack(id: t2.id)
        let afterConfirm1 = try await db.fetchTrack(id: t1.id)
        XCTAssertNil(afterConfirm2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: local2.filePath))
        XCTAssertNotNil(afterConfirm1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: local1.filePath))
        XCTAssertEqual(manager.pendingDeletions.map(\.trackID), [t1.id])
    }

    // MARK: - 7. Two-Way Sync Mutations, Bidirectional Scope & iOS 26 Background Continued Processing

    func testTwoWayMutationsBidirectionalScopeAndBackgroundContinuedTaskRecovery() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let fixture = try writeFixtureAudio(name: "TrackA.flac", byteCount: 32 * 1024, seed: 9)
        let track = makeTrack(title: "Naima", fileSize: Int64(fixture.data.count), contentSHA256: fixture.sha256)
        await handler.setFile(sha256: fixture.sha256, url: fixture.url)
        await handler.configure(
            entries: [ChangeLogEntry(seq: 1, entityType: .track, entityID: track.id.uuidString, op: .upsert)],
            tracks: [track]
        )

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()

        let db = try LibraryDatabase.inMemory()
        let idleTimer = RecordingIdleTimer()
        let bgSubmitter = RecordingBGTaskSubmitter()
        let manager = makeManager(
            database: db,
            pskStore: phoneStore,
            idleTimer: idleTimer,
            submitter: bgSubmitter
        )

        let pairingEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!)
        try await manager.pair(
            with: SyncDiscoveredMac(peerID: handler.serverPeerID, displayName: handler.serverDisplayName, endpoint: pairingEndpoint, txtRecords: ["pair": "1"]),
            sixDigitCode: pairSession.code
        )

        let syncPortVal = await server.syncPort
        let syncPort = try XCTUnwrap(syncPortVal)
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: syncPort)!)
        manager.setDirectEndpoint(syncEndpoint, forPeerID: handler.serverPeerID)

        // Initial pull
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)

        // Make mobile edits: play 2 times, rate 5 stars (100), love, edit title tag, and edit bidirectional scope
        try await db.recordPlay(trackID: track.id, completed: true, durationPlayed: 200)
        try await db.recordPlay(trackID: track.id, completed: true, durationPlayed: 210)
        try await db.setRating(trackID: track.id, rating: 100)
        try await db.setLoved(trackID: track.id, isLoved: true)
        let fetchedTagEdited = try await db.fetchTrack(id: track.id)
        var tagEdited = try XCTUnwrap(fetchedTagEdited)
        tagEdited.title = "Naima (Alternate Take)"
        tagEdited.userEditedFields.insert(TrackMetadataField.title.rawValue)
        tagEdited.tagsUpdatedAt = Date()
        try await db.upsertTrack(tagEdited)

        // Update scope on phone (including Save space AAC 256 + overnight charging top-up)
        let updatedScope = SyncScopeConfiguration(
            syncEntireLibrary: false,
            artistNames: ["John Coltrane"],
            includeMostPlayedCount: 100,
            spaceLimitBytes: 32 * 1_000_000_000,
            saveSpaceTranscodeAAC256: true,
            keepScreenAwakeWhileSyncing: true,
            allowOvernightChargingTopUp: true
        )
        await manager.updateScope(updatedScope)

        // Verify overnight charging BGProcessingTaskRequest was submitted with external power & network required
        let overnightReq = bgSubmitter.submitted.compactMap { $0 as? BGProcessingTaskRequest }.last
        XCTAssertEqual(overnightReq?.identifier, MobileSyncBackgroundTasks.overnightTopUpIdentifier)
        XCTAssertEqual(overnightReq?.requiresExternalPower, true)
        XCTAssertEqual(overnightReq?.requiresNetworkConnectivity, true)

        // Verify scope was pushed to Mac
        let serverScope = await handler.currentScope
        XCTAssertEqual(serverScope.artistNames, ["John Coltrane"])
        XCTAssertTrue(serverScope.saveSpaceTranscodeAAC256)

        // Sync pushes mobile play deltas, rating, loved, and tag edits to Mac
        let pushSummary = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        XCTAssertGreaterThanOrEqual(pushSummary.pushedMutationsCount, 4)
        let pushes = await handler.receivedMutations
        let push = try XCTUnwrap(pushes.last)
        XCTAssertEqual(push.playDeltas.first?.playCountDelta, 2)
        XCTAssertEqual(push.ratingUpdates.first?.rating, 100)
        XCTAssertEqual(push.lovedUpdates.first?.isLoved, true)
        XCTAssertEqual(push.tagEdits.first?.title, "Naima (Alternate Take)")
        XCTAssertTrue(push.tagEdits.first?.userEditedFields.contains(TrackMetadataField.title.rawValue) == true)

        // Second sync immediately after pushes ZERO duplicate play deltas (baseline advanced!)
        let secondPushSummary = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        XCTAssertEqual(secondPushSummary.pushedMutationsCount, 0)

        #if compiler(>=6.2)
        // Verify iOS 26 BGContinuedProcessingTaskRequest creation, Progress update, and expiration recovery
        if #available(iOS 26.0, *) {
            let continuedReq = MobileSyncBackgroundTasks.makeContinuedProcessingRequest(
                completed: 3,
                total: 10,
                currentTrackTitle: "Naima"
            )
            XCTAssertEqual(continuedReq.identifier, MobileSyncBackgroundTasks.continuedSyncIdentifier)
            XCTAssertEqual(continuedReq.title, "Syncing with Mac")
            XCTAssertEqual(continuedReq.subtitle, "3 of 10 · Naima")
        }
        #endif

        let mockContinued = MockContinuedTaskHandle()
        manager.backgroundTasks.checkpointStore.save(MobileSyncCheckpoint(
            peerID: handler.serverPeerID,
            completedTracks: 3,
            totalTracks: 10,
            remainingTrackIDs: (0..<7).map { _ in UUID() },
            activeContentSHA256: fixture.sha256,
            activePartByteOffset: 16_384
        ))
        manager.handleContinuedTaskLaunched(mockContinued)
        manager.backgroundTasks.updateContinuedTaskProgress(completed: 4, total: 10, currentTrackTitle: "Giant Steps")
        XCTAssertEqual(mockContinued.progress.completedUnitCount, 4)
        XCTAssertEqual(mockContinued.progress.totalUnitCount, 10)
        XCTAssertEqual(mockContinued.titles.last?.1, "4 of 10 · Giant Steps")

        // Simulate iOS background expiration -> must pause cleanly with exact status copy and restore idle timer
        mockContinued.simulateExpiration()
        let pausedForBackground = await eventually {
            guard mockContinued.finishedSuccess != nil else { return false }
            if case .pausedBackground = manager.phase {
                return true
            }
            return false
        }
        XCTAssertTrue(pausedForBackground, "Timed out waiting for background expiration to pause sync")

        XCTAssertEqual(mockContinued.finishedSuccess, false)
        XCTAssertFalse(idleTimer.isIdleTimerDisabled)
        if case .pausedBackground(let remaining) = manager.phase {
            XCTAssertEqual(remaining, 7)
            XCTAssertTrue(manager.phase.statusLine.hasPrefix("Paused, open SonoKeep to finish"))
        } else {
            XCTFail("Expected pausedBackground phase after expiration, got \(manager.phase)")
        }

        // Turning off overnight charging top-up cancels the BGProcessingTaskRequest
        var disabledOvernight = updatedScope
        disabledOvernight.allowOvernightChargingTopUp = false
        await manager.updateScope(disabledOvernight)
        XCTAssertTrue(bgSubmitter.cancelledIdentifiers.contains(MobileSyncBackgroundTasks.overnightTopUpIdentifier))
    }

    // MARK: - 8. Space Limit Bytes Enforcement & Debounced Auto-Sync

    func testSpaceLimitBytesStopsCleanlyAndAutoSyncDebouncesPairedMacDiscovery() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        // 2 MiB file while device has 10 GiB free, but user set spaceLimitBytes = 512 KiB
        let fileSize = 2 * 1024 * 1024
        let fixture = try writeFixtureAudio(name: "SpaceLimited.flac", byteCount: fileSize, seed: 55)
        let track = makeTrack(title: "Space Limited Master", fileSize: Int64(fileSize), contentSHA256: fixture.sha256)

        let spaceCap: Int64 = 512 * 1024
        let smallFixture = try writeFixtureAudio(name: "Short.flac", byteCount: 100 * 1024, seed: 56)
        let smallTrack = makeTrack(title: "Short Song", fileSize: 100 * 1024, contentSHA256: smallFixture.sha256)
        await handler.setFile(sha256: fixture.sha256, url: fixture.url)
        await handler.setFile(sha256: smallFixture.sha256, url: smallFixture.url)
        await handler.configure(
            scope: SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: spaceCap),
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: track.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .track, entityID: smallTrack.id.uuidString, op: .upsert)
            ],
            tracks: [track, smallTrack]
        )

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()

        let db = try LibraryDatabase.inMemory()
        let scheduler = MobileSyncScheduler(
            database: db,
            musicDirectoryURL: musicDir,
            stagingDirectoryURL: stagingDir,
            artworkCacheDirectoryURL: artworkDir,
            transportMode: .tcpPool(lanes: 2),
            chunkSize: 64 * 1024,
            safetyReserveBytes: 0,
            availableBytesProvider: { 10 * 1024 * 1024 * 1024 }
        )
        let manager = MobileSyncManager(
            database: db,
            pskStore: phoneStore,
            scheduler: scheduler,
            backgroundTasks: MobileSyncBackgroundTasks(
                idleTimer: RecordingIdleTimer(),
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: stateDir.appendingPathComponent("cp2.json")),
                taskSubmitter: RecordingBGTaskSubmitter()
            ),
            stateDirectoryURL: stateDir,
            localPeerID: "iphone-test-01",
            localDisplayName: "Test iPhone",
            localDeviceModel: "iPhone17,1",
            observeAppLifecycle: false,
            autoSyncDebounceSeconds: 0.1,
            autoSyncCooldownSeconds: 10.0
        )

        let pairingEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!)
        try await manager.pair(
            with: SyncDiscoveredMac(peerID: handler.serverPeerID, displayName: handler.serverDisplayName, endpoint: pairingEndpoint, txtRecords: ["pair": "1"]),
            sixDigitCode: pairSession.code
        )

        let syncPortVal = await server.syncPort
        let syncPort = try XCTUnwrap(syncPortVal)
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: syncPort)!)

        // The song over the user's limit is left out and named. Everything else still arrives.
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        XCTAssertEqual(manager.phase, .idle)
        let arrived = try await db.fetchTrack(id: smallTrack.id)
        XCTAssertNotNil(arrived)
        let leftOut = try await db.fetchTrack(id: track.id)
        XCTAssertNil(leftOut)
        XCTAssertTrue(manager.failedTransferSummary?.contains("Space Limited Master") == true)
        let notices = await handler.recordedStorageFullNotices
        XCTAssertTrue(notices.isEmpty, "The phone is not full")

        // Lift space limit on Mac, reset manager phase, and verify debounced auto-sync triggers cleanly on discovery
        await handler.configure(
            scope: SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: nil)
        )
        manager.cancelSync()

        let discoveredForSync = SyncDiscoveredMac(
            peerID: handler.serverPeerID,
            displayName: handler.serverDisplayName,
            endpoint: syncEndpoint,
            txtRecords: ["ver": "2", "id": handler.serverPeerID, "name": handler.serverDisplayName, "pair": "0"]
        )
        // The Mac is in range the whole time, so nothing new is discovered after the choice changes.
        // Raising the limit must fetch the missing song by itself.
        manager.handleDiscoveredMacsUpdate([discoveredForSync])
        manager.handleDiscoveredMacsUpdate([discoveredForSync])
        await manager.updateScope(SyncScopeConfiguration(syncEntireLibrary: true, spaceLimitBytes: nil))

        // Wait deterministically for debounced auto-sync to complete
        let autoSyncCompleted = await eventually {
            let fetched = try? await db.fetchTrack(id: track.id)
            return fetched != nil && manager.phase == .idle
        }
        XCTAssertTrue(autoSyncCompleted, "Timed out waiting for debounced auto-sync to complete")

        let autoSyncedTrack = try await db.fetchTrack(id: track.id)
        let unwrapped = try XCTUnwrap(autoSyncedTrack)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: unwrapped.filePath)), fixture.data)
    }

    @MainActor
    func testWaveM5StudioProfileSyncPreservesLocalOLEDAccessibilityAndCosmeticsBoundaries() throws {
        // Verify free accessibility controls and local preview drafts stay isolated from paid cosmetics
        let coordinator = MobileAppearanceCoordinator()
        coordinator.edit {
            $0.oledPureBlackAccessibility = true
            $0.playerSkin = .oledPureBlack
            $0.widgetSkin = .highContrastOLED
            $0.artworkFrame = .clean
        }
        // Free settings commit immediately with zero preview paywall
        XCTAssertNil(coordinator.preview)
        XCTAssertTrue(coordinator.saved.oledPureBlackAccessibility)
        XCTAssertEqual(coordinator.saved.playerSkin, .oledPureBlack)
        XCTAssertEqual(coordinator.saved.widgetSkin, .highContrastOLED)

        let savedProfile = coordinator.saveCurrentAsProfile(named: "Night Bus", originDeviceID: "iphone-m5")
        XCTAssertEqual(coordinator.saved.savedProfiles.count, 1)
        XCTAssertEqual(coordinator.saved.activeProfileID, savedProfile.id)

        // Selecting a Studio Pass skin while unentitled enters reversible preview without touching saved free settings
        coordinator.edit {
            $0.playerSkin = .vinylTurntable
            $0.artworkFrame = .sleeve
        }
        XCTAssertNotNil(coordinator.preview)
        XCTAssertTrue(coordinator.isLockedPreview)
        XCTAssertFalse(coordinator.hasFreeChanges, "Pure paid preview must not report spurious free changes when an active profile is set")
        XCTAssertEqual(coordinator.saved.playerSkin, .oledPureBlack)
        XCTAssertTrue(coordinator.saved.oledPureBlackAccessibility)

        coordinator.revert()
        XCTAssertNil(coordinator.preview)
        XCTAssertEqual(coordinator.value.playerSkin, .oledPureBlack)
        XCTAssertTrue(coordinator.value.oledPureBlackAccessibility)

        // Cross-device profile merge keeps both local and remote profiles
        let remoteProfile = StudioProfileDocument(
            name: "Mac Daylight",
            sharedAppearance: StudioAppearancePreferences(skin: .paper, scheme: .light, accentSource: .preset(.vermilion)),
            artworkFrame: .floatingPrint,
            widgetSkin: .editorialCard,
            iPhoneOverride: StudioDeviceOverride(mobilePlayerSkin: .daylightPaper),
            updatedAt: savedProfile.updatedAt.addingTimeInterval(60),
            originDeviceID: "mac-m5"
        )
        let merged = StudioProfileDocument.mergeProfiles(local: coordinator.saved.savedProfiles, incoming: [remoteProfile])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first?.name, "Mac Daylight")

        // Dormant premium skins & decorative timeline survive entitlement loss while still letting the user switch free options!
        var dormant = MobileStudioSettings()
        dormant.playerSkin = .vinylTurntable
        dormant.widgetSkin = .vinylSleeve
        dormant.timeline = .minimalLine
        let lostEntitlement = MobileAppearanceCoordinator(dormant)
        XCTAssertEqual(lostEntitlement.value.playerSkin, .editorial)
        XCTAssertEqual(lostEntitlement.value.widgetSkin, .standard)
        XCTAssertEqual(lostEntitlement.value.timeline, .classicBar)

        lostEntitlement.edit {
            $0.playerSkin = .oledPureBlack
            $0.widgetSkin = .highContrastOLED
            $0.timeline = .miniSpectrum
        }
        XCTAssertNil(lostEntitlement.preview)
        XCTAssertEqual(lostEntitlement.value.playerSkin, .oledPureBlack)
        XCTAssertEqual(lostEntitlement.value.widgetSkin, .highContrastOLED)
        XCTAssertEqual(lostEntitlement.value.timeline, .miniSpectrum)
        XCTAssertEqual(lostEntitlement.saved.lastFreeTimeline, .miniSpectrum)
        XCTAssertEqual(lostEntitlement.saved.playerSkin, .vinylTurntable, "Dormant Studio Pass player skin must survive entitlement loss")
        XCTAssertEqual(lostEntitlement.saved.widgetSkin, .vinylSleeve, "Dormant Studio Pass widget skin must survive entitlement loss")
        XCTAssertEqual(lostEntitlement.saved.timeline, .minimalLine, "Dormant Studio Pass minimal-line timeline must survive entitlement loss")
        lostEntitlement.reconcile(true)
        XCTAssertEqual(lostEntitlement.value.playerSkin, .vinylTurntable, "Restoring Studio Pass restores dormant player skin")
        XCTAssertEqual(lostEntitlement.value.widgetSkin, .vinylSleeve, "Restoring Studio Pass restores dormant widget skin")
        XCTAssertEqual(lostEntitlement.value.timeline, .minimalLine, "Restoring Studio Pass restores dormant minimal-line timeline")

        // Deleting a profile records a tombstone so incoming stale remote sync never resurrects it
        coordinator.deleteProfile(savedProfile.id)
        XCTAssertTrue(coordinator.saved.savedProfiles.isEmpty)
        XCTAssertNil(coordinator.saved.activeProfileID)
        XCTAssertNotNil(coordinator.saved.deletedProfileTombstones[savedProfile.id])
        let afterStaleSync = StudioProfileDocument.mergeProfiles(
            local: coordinator.saved.savedProfiles,
            incoming: [savedProfile, remoteProfile],
            localTombstones: coordinator.saved.deletedProfileTombstones,
            incomingTombstones: [:]
        )
        XCTAssertEqual(afterStaleSync.profiles.map(\.id), [remoteProfile.id])

        // Round 2 Regression 1: Undo after deleting a profile MUST NOT resurrect the profile or drop its tombstone (entitled & free)
        let entitledCoord = MobileAppearanceCoordinator()
        entitledCoord.reconcile(true)
        entitledCoord.edit { $0.widgetSkin = .standard }
        let doomedProfile = entitledCoord.saveCurrentAsProfile(named: "Temp Profile", originDeviceID: "iphone-m5")
        entitledCoord.edit { $0.widgetSkin = .highContrastOLED }
        // Round 2 Regression 2: Diverging a cosmetic clears activeProfileID so Mac tie-break sync never reverts to stale override!
        XCTAssertNil(entitledCoord.saved.activeProfileID, "Editing cosmetics after saving a profile must clear activeProfileID")
        XCTAssertEqual(entitledCoord.saved.widgetSkin, .highContrastOLED)

        entitledCoord.deleteProfile(doomedProfile.id)
        XCTAssertTrue(entitledCoord.saved.savedProfiles.isEmpty)
        XCTAssertNotNil(entitledCoord.saved.deletedProfileTombstones[doomedProfile.id])

        entitledCoord.undo()
        XCTAssertEqual(entitledCoord.saved.widgetSkin, .standard, "Undo must still restore the previous cosmetic value")
        XCTAssertTrue(entitledCoord.saved.savedProfiles.isEmpty, "Undo must not resurrect deleted profiles")
        XCTAssertNotNil(entitledCoord.saved.deletedProfileTombstones[doomedProfile.id], "Undo must preserve deletion tombstone")
        XCTAssertNil(entitledCoord.saved.activeProfileID, "Undo must not re-select a deleted profile")

        // Also verify unentitled undo-after-delete preserves deletion + tombstone, renameProfile works, and keepFree preserves activeProfileID on functional-only edits
        let freeCoord = MobileAppearanceCoordinator()
        let freeProfile = freeCoord.saveCurrentAsProfile(named: "Free Base", originDeviceID: "iphone-m5")
        XCTAssertTrue(freeCoord.renameProfile(freeProfile.id, to: "Free Renamed", originDeviceID: "iphone-m5"))
        XCTAssertEqual(freeCoord.saved.savedProfiles.first?.name, "Free Renamed")
        XCTAssertFalse(freeCoord.renameProfile(freeProfile.id, to: "   ", originDeviceID: "iphone-m5"))
        freeCoord.edit {
            $0.playerSkin = .vinylTurntable
            $0.meters = true
        }
        XCTAssertTrue(freeCoord.hasFreeChanges)
        freeCoord.keepFree()
        XCTAssertTrue(freeCoord.saved.meters)
        XCTAssertEqual(freeCoord.saved.activeProfileID, freeProfile.id, "Keeping only a functional edit must not clear the active profile")

        freeCoord.edit { $0.widgetSkin = .highContrastOLED }
        XCTAssertNil(freeCoord.saved.activeProfileID)
        freeCoord.deleteProfile(freeProfile.id)
        freeCoord.undo()
        XCTAssertEqual(freeCoord.saved.widgetSkin, .standard)
        XCTAssertTrue(freeCoord.saved.savedProfiles.isEmpty, "Free-tier undo must not resurrect deleted profiles")
        XCTAssertNotNil(freeCoord.saved.deletedProfileTombstones[freeProfile.id], "Free-tier undo must preserve deletion tombstone")
        XCTAssertNil(freeCoord.saved.activeProfileID, "Free-tier undo must not re-select a deleted profile")
    }

    // MARK: - 10. Wave F1: Lyrics & Artwork Hydrated Push, Watermark Isolation, Smart Playlists & Playlist Deletes

    func testWaveF1SyncIntegrityLyricsArtworkWatermarksAndPlaylists() async throws {
        let macStore = InMemorySyncPSKStore()
        let phoneStore = InMemorySyncPSKStore()
        let handler = LoopbackMacServerHandler()
        let server = SyncServerListener(handler: handler, pskStore: macStore)
        defer { Task { await server.stopAll() } }

        let fixture = try writeFixtureAudio(name: "WaveF1.flac", byteCount: 32 * 1024, seed: 21)
        var initialTrack = makeTrack(title: "Blue in Green", fileSize: Int64(fixture.data.count), contentSHA256: fixture.sha256)
        initialTrack.lyricsPlain = "Original Mac lyrics"
        initialTrack.lyricsSyncedLRC = "[00:05.00]Original Mac"

        let macPlaylistToDelete = ManualPlaylist(name: "Mac Old Mix", trackIDs: [initialTrack.id])
        let macSmartToDelete = SmartPlaylist(name: "Mac Old Smart")

        await handler.setFile(sha256: fixture.sha256, url: fixture.url)
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 1, entityType: .track, entityID: initialTrack.id.uuidString, op: .upsert),
                ChangeLogEntry(seq: 2, entityType: .manualPlaylist, entityID: macPlaylistToDelete.id.uuidString, op: .playlistMutation),
                ChangeLogEntry(seq: 3, entityType: .smartPlaylist, entityID: macSmartToDelete.id.uuidString, op: .playlistMutation)
            ],
            tracks: [initialTrack],
            manualPlaylists: [macPlaylistToDelete],
            smartPlaylists: [macSmartToDelete]
        )

        _ = try await server.startSyncListener(advertiseBonjour: false)
        let (pairSession, pairPort) = try await server.startPairingWindow()

        let db = try LibraryDatabase.inMemory()
        let manager = makeManager(database: db, pskStore: phoneStore)

        let pairingEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: pairPort)!)
        try await manager.pair(
            with: SyncDiscoveredMac(peerID: handler.serverPeerID, displayName: handler.serverDisplayName, endpoint: pairingEndpoint, txtRecords: ["pair": "1"]),
            sixDigitCode: pairSession.code
        )
        let rawSyncPort = await server.syncPort
        let syncPort = try XCTUnwrap(rawSyncPort)
        let syncEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: syncPort)!)

        // Initial pull brings track + both Mac playlists onto phone (tagged with remote origin, NOT "local")
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        let pulledManualBefore = try await db.fetchManualPlaylist(id: macPlaylistToDelete.id)
        let pulledSmartBefore = try await db.fetchSmartPlaylist(id: macSmartToDelete.id)
        XCTAssertNotNil(pulledManualBefore)
        XCTAssertNotNil(pulledSmartBefore)

        // Phone edits lyrics & cover art locally, creates a phone smart playlist, and deletes a local playlist
        let fetchedEditedTrack = try await db.fetchTrack(id: initialTrack.id)
        var editedTrack = try XCTUnwrap(fetchedEditedTrack)
        let newArtBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01])
        let newArtHash = SyncSHA256.hashData(newArtBytes)
        try await db.saveArtwork(hash: newArtHash, mimeType: "image/jpeg", width: 320, height: 320, data: newArtBytes)
        editedTrack.lyricsPlain = "Phone edited plain lyrics"
        editedTrack.lyricsSyncedLRC = "[00:02.50]Phone edited synced"
        editedTrack.artworkHash = newArtHash
        editedTrack.hasFrontCover = true
        editedTrack.tagsUpdatedAt = Date().addingTimeInterval(30)
        editedTrack.userEditedFields = [TrackMetadataField.lyrics.rawValue, TrackMetadataField.artwork.rawValue]
        try await db.upsertTrack(editedTrack)
        _ = try await db.appendChangeLog(entityType: .track, entityID: editedTrack.id.uuidString, op: .tagEdit)

        let phoneSmart = SmartPlaylist(name: "Phone Jazz Favorites")
        try await db.upsertSmartPlaylist(phoneSmart)

        // Mac deletes both old playlists
        await handler.configure(
            entries: [
                ChangeLogEntry(seq: 4, entityType: .manualPlaylist, entityID: macPlaylistToDelete.id.uuidString, op: .delete),
                ChangeLogEntry(seq: 5, entityType: .smartPlaylist, entityID: macSmartToDelete.id.uuidString, op: .delete)
            ],
            tracks: [],
            manualPlaylists: [],
            smartPlaylists: []
        )

        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)

        let pushed = await handler.receivedMutations
        let lastPush = try XCTUnwrap(pushed.last)
        let pushedEdit = try XCTUnwrap(lastPush.tagEdits.first(where: { $0.trackID == initialTrack.id }))
        XCTAssertEqual(pushedEdit.lyricsPlain, "Phone edited plain lyrics", "Lightweight track rows must be hydrated before pushing lyrics edits")
        XCTAssertEqual(pushedEdit.lyricsSyncedLRC, "[00:02.50]Phone edited synced")
        XCTAssertEqual(pushedEdit.artworkHash, newArtHash, "Artwork hash edit must reach Mac")
        XCTAssertEqual(pushedEdit.artworkData, newArtBytes, "Artwork bytes must reach Mac")
        XCTAssertEqual(lastPush.smartPlaylists.map(\.id), [phoneSmart.id], "iPhone smart playlist must push to Mac")

        // Remote Mac playlist deletes were honored on iPhone
        let pulledManualAfter = try await db.fetchManualPlaylist(id: macPlaylistToDelete.id)
        let pulledSmartAfter = try await db.fetchSmartPlaylist(id: macSmartToDelete.id)
        XCTAssertNil(pulledManualAfter)
        XCTAssertNil(pulledSmartAfter)

        // Last sync receipt populated cleanly
        let receipt = try XCTUnwrap(manager.lastSyncReceipt)
        XCTAssertEqual(receipt.pushedTagEdits, 1)
        XCTAssertEqual(receipt.pushedPlaylists, 1)
        XCTAssertGreaterThanOrEqual(receipt.pulledPlaylists, 2)

        // M6 Regression: Mac file-rescan `dateModified` bump (without `tagsUpdatedAt`) must NOT clobber unsynced local tag edits
        let fetchedDraft = try await db.fetchTrack(id: initialTrack.id)
        var localDraft = try XCTUnwrap(fetchedDraft)
        localDraft.title = "Unsynced Phone Title"
        localDraft.tagsUpdatedAt = Date().addingTimeInterval(60)
        localDraft.userEditedFields = [TrackMetadataField.title.rawValue]
        try await db.upsertTrack(localDraft)

        var rescannedMacTrack = initialTrack
        rescannedMacTrack.title = "Old Rescanned Mac Title"
        rescannedMacTrack.tagsUpdatedAt = nil
        rescannedMacTrack.dateModified = Date().addingTimeInterval(3600)
        await handler.configure(
            entries: [ChangeLogEntry(seq: 6, entityType: .track, entityID: rescannedMacTrack.id.uuidString, op: .upsert)],
            tracks: [rescannedMacTrack],
            manualPlaylists: [],
            smartPlaylists: []
        )
        _ = try await manager.syncWithPeer(peerID: handler.serverPeerID, endpoint: syncEndpoint)
        let fetchedAfterRescan = try await db.fetchTrack(id: initialTrack.id)
        let afterRescan = try XCTUnwrap(fetchedAfterRescan)
        XCTAssertEqual(afterRescan.title, "Unsynced Phone Title", "Mac rescan without tagsUpdatedAt must never overwrite pending phone tag edits")
    }

    func testWaveF5OutboundBatchDeduplicatesSharedArtworkAndSplitsOversizedPayloadsUnder8MiB() throws {
        // 1. 12-track album sharing the same 700 KB cover must deduplicate inline artworkData to 1 copy (~0.93 MB) instead of ~11 MB
        let sharedCover = Data(repeating: 0xAB, count: 700_000)
        let sharedHash = SyncSHA256.hashData(sharedCover)
        let albumEdits: [SyncTrackTagEdit] = (0..<12).map { idx in
            SyncTrackTagEdit(
                trackID: UUID(),
                userEditedFields: [TrackMetadataField.artwork.rawValue],
                updatedAt: Date(),
                originDeviceID: "iphone-f5",
                title: "Album Track \(idx + 1)",
                artworkHash: sharedHash,
                artworkRemoved: false,
                artworkData: sharedCover,
                artworkMimeType: "image/jpeg",
                artworkWidth: 1200,
                artworkHeight: 1200
            )
        }
        let albumBatch = MobilePendingOutboundBatch(
            payload: SyncMutationPushMessage(batchID: UUID(), originDeviceID: "iphone-f5", tagEdits: albumEdits),
            pushedBaselineByTrackID: [:],
            statChangeIDs: [],
            upToOutSeq: 42,
            studioUpdatedAt: nil
        )
        let albumChunks = MobileSyncManager.splitOutboundBatch(albumBatch)
        XCTAssertEqual(albumChunks.count, 1, "12-track album with one shared 700 KB cover must deduplicate into a single sub-batch")
        let attachedCount = albumChunks[0].payload.tagEdits.filter { $0.artworkData != nil }.count
        XCTAssertEqual(attachedCount, 1, "Artwork bytes must only be attached once per unique hash")
        XCTAssertTrue(albumChunks[0].payload.tagEdits.allSatisfy { $0.artworkHash == sharedHash })
        XCTAssertNoThrow(try SyncFrame.json(msgType: .mutationPush, body: albumChunks[0].payload))

        // 2. Three distinct 2.2 MB covers (~8.8 MB JSON total > 8 MiB SKS2 limit) must split into sequential sub-batches <= 5.5 MB each
        let distinctEdits: [SyncTrackTagEdit] = (0..<3).map { idx in
            let bytes = Data(repeating: UInt8(0x20 + idx), count: 2_200_000)
            return SyncTrackTagEdit(
                trackID: UUID(),
                userEditedFields: [TrackMetadataField.artwork.rawValue],
                updatedAt: Date(),
                originDeviceID: "iphone-f5",
                title: "Distinct Cover \(idx + 1)",
                artworkHash: SyncSHA256.hashData(bytes),
                artworkRemoved: false,
                artworkData: bytes,
                artworkMimeType: "image/jpeg",
                artworkWidth: 2000,
                artworkHeight: 2000
            )
        }
        let oversizedBatch = MobilePendingOutboundBatch(
            payload: SyncMutationPushMessage(batchID: UUID(), originDeviceID: "iphone-f5", tagEdits: distinctEdits),
            pushedBaselineByTrackID: [:],
            statChangeIDs: [UUID()],
            upToOutSeq: 99,
            studioUpdatedAt: nil
        )
        let splitChunks = MobileSyncManager.splitOutboundBatch(oversizedBatch)
        XCTAssertEqual(splitChunks.count, 3, "Three distinct 2.2 MB covers (~2.93 MB JSON each) must split into 3 byte-bounded sub-batches")
        for (i, chunk) in splitChunks.enumerated() {
            let frame = try SyncFrame.json(msgType: .mutationPush, body: chunk.payload)
            XCTAssertLessThanOrEqual(frame.payload.count, MobileSyncManager.maxOutboundBatchJSONBytes)
            if i < splitChunks.count - 1 {
                XCTAssertEqual(chunk.upToOutSeq, 0, "Intermediate sub-batches must not advance peer.lastOutSeq prematurely")
            } else {
                XCTAssertEqual(chunk.upToOutSeq, 99, "Final sub-batch must carry the full upToOutSeq watermark")
                XCTAssertEqual(chunk.statChangeIDs.count, 1)
            }
        }
    }

    @MainActor
    func testWaveHReferenceLabEntitlementAndFallbackParity() throws {
        var look = StudioAppearancePreferences.default
        look.stageStyle = .cassetteDeck
        look.meterFace = .sapphireGlass

        var settings = MobileStudioSettings(
            look: look,
            meters: true,
            spectrogramPalette: .thermalMastering
        )

        XCTAssertTrue(settings.requiresPass(for: .iOS))
        XCTAssertTrue(settings.requiresPass(for: .iPadOS))

        let freeResolved = settings.free
        XCTAssertEqual(freeResolved.look.stageStyle, .standard)
        XCTAssertEqual(freeResolved.look.meterFace, .standard)
        XCTAssertEqual(freeResolved.spectrogramPalette, .analyticalMonochrome)
        XCTAssertTrue(freeResolved.meters, "Analytical meters remain 100% free after Studio Pass fallback")

        settings.look.meterFace = .phosphorScope
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(MobileStudioSettings.self, from: encoded)
        XCTAssertEqual(decoded.look.stageStyle, .cassetteDeck)
        XCTAssertEqual(decoded.look.meterFace, .phosphorScope)
        XCTAssertEqual(decoded.spectrogramPalette, .thermalMastering)
        XCTAssertEqual(LiveSpectrogramPalette.analyticalMonochrome.resolved(hasStudioPass: false), .analyticalMonochrome)
        XCTAssertEqual(LiveSpectrogramPalette.cobaltLaboratory.resolved(hasStudioPass: false), .analyticalMonochrome)
        XCTAssertEqual(LiveSpectrogramPalette.cobaltLaboratory.resolved(hasStudioPass: true), .cobaltLaboratory)
    }

    @MainActor
    func testWaveIJogDiscAndNagraSilverEntitlementAndFallbackParity() throws {
        var look = StudioAppearancePreferences.default
        look.stageStyle = .jogDisc
        look.meterFace = .nagraSilver

        let settings = MobileStudioSettings(
            look: look,
            meters: true,
            spectrogramPalette: .analyticalMonochrome
        )

        XCTAssertTrue(StudioStageStyle.jogDisc.isStudioPass)
        XCTAssertTrue(StudioMeterFace.nagraSilver.isStudioPass)
        XCTAssertTrue(settings.requiresPass(for: .iOS))
        XCTAssertTrue(settings.requiresPass(for: .iPadOS))

        let freeResolved = settings.free
        XCTAssertEqual(freeResolved.look.stageStyle, .standard)
        XCTAssertEqual(freeResolved.look.meterFace, .standard)
        XCTAssertTrue(freeResolved.meters, "Broadcast loudness & analytical meters remain 100% free after Studio Pass fallback")

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(MobileStudioSettings.self, from: encoded)
        XCTAssertEqual(decoded.look.stageStyle, .jogDisc)
        XCTAssertEqual(decoded.look.meterFace, .nagraSilver)
    }
}

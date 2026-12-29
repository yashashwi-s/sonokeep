import Foundation
import Network
import XCTest
import SonoKeepCore
import SonoKeepSync
@testable import SonoKeep

@MainActor
final class MobileNeonSyncTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileNeonSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testKeepNewerPhoneEditsPreservesDisjointMacTags() {
        let tMac = Date(timeIntervalSince1970: 1_700_000_000)
        let tPhone = Date(timeIntervalSince1970: 1_700_000_060)
        let id = UUID()

        var existing = Track(
            id: id,
            filePath: "/Mobile/song.flac",
            format: .flac,
            title: "Phone Title",
            genres: ["Rock"],
            userEditedFields: [TrackMetadataField.title.rawValue],
            tagsUpdatedAt: tPhone
        )
        existing.resumePositionSeconds = 42.0

        var incoming = Track(
            id: id,
            filePath: "/Mac/song.flac",
            format: .flac,
            title: "Old Title",
            genres: ["Jazz"],
            tagsUpdatedAt: tMac
        )

        MobileSyncScheduler.keepNewerPhoneEdits(from: existing, in: &incoming)

        XCTAssertEqual(incoming.title, "Phone Title")
        XCTAssertEqual(incoming.genres, ["Jazz"])
        XCTAssertEqual(incoming.userEditedFields, [TrackMetadataField.title.rawValue])
        XCTAssertEqual(incoming.tagsUpdatedAt, tPhone)
        XCTAssertEqual(incoming.resumePositionSeconds, 42.0)
    }

    func testBuildPlanSurfacesMissingHashTracksInsteadOfDroppingThem() async throws {
        let db = try LibraryDatabase.inMemory()
        let scheduler = MobileSyncScheduler(
            database: db,
            musicDirectoryURL: tempDir.appendingPathComponent("Music", isDirectory: true),
            stagingDirectoryURL: tempDir.appendingPathComponent("Staging", isDirectory: true),
            artworkCacheDirectoryURL: tempDir.appendingPathComponent("Artwork", isDirectory: true)
        )

        let unhashable = Track(
            filePath: "/Mac/OfflineDrive/Song.flac",
            fileHash: nil,
            format: .flac,
            title: "Transiently Unreadable",
            contentSHA256: nil
        )
        let hashable = Track(
            filePath: "/Mac/Local/Song2.flac",
            format: .flac,
            title: "Readable Song",
            contentSHA256: "abcdef0123456789"
        )

        let plan = try await scheduler.buildPlan(
            incomingTracks: [unhashable, hashable],
            preferAAC256: false
        )

        XCTAssertEqual(plan.tracks.map(\.id), [hashable.id])
        XCTAssertEqual(plan.missingHashTracks.map(\.id), [unhashable.id])
    }

    private func makeIsolatedManager(
        database: LibraryDatabase,
        staleDiscoveryGraceSeconds: TimeInterval = 3.0
    ) -> MobileSyncManager {
        let scheduler = MobileSyncScheduler(
            database: database,
            musicDirectoryURL: tempDir.appendingPathComponent("Music", isDirectory: true),
            stagingDirectoryURL: tempDir.appendingPathComponent("Staging", isDirectory: true),
            artworkCacheDirectoryURL: tempDir.appendingPathComponent("Artwork", isDirectory: true)
        )
        return MobileSyncManager(
            database: database,
            pskStore: InMemorySyncPSKStore(),
            scheduler: scheduler,
            stateDirectoryURL: tempDir,
            observeAppLifecycle: false,
            staleDiscoveryGraceSeconds: staleDiscoveryGraceSeconds
        )
    }

    func testBackgroundDiscoverySuspensionPreservesCachedEndpointAndResumesOnForeground() async throws {
        let db = try LibraryDatabase.inMemory()
        let manager = makeIsolatedManager(database: db)
        defer { manager.stopDiscovery() }

        let peerID = "mac-peer-bg"
        let endpoint = NWEndpoint.hostPort(host: "192.168.1.50", port: 54321)
        try await db.upsertSyncPeer(SyncPeerRecord(peerID: peerID, displayName: "Studio Mac"))
        try await manager.reloadPairedPeers()
        manager.setDirectEndpoint(endpoint, forPeerID: peerID)
        manager.startDiscovery()

        manager.handleAppDidEnterBackground()
        // Cached endpoint must remain resolvable for iOS 26 BGContinuedProcessingTask
        XCTAssertNotNil(manager.makeStudioLinkSession(forPeerID: peerID))

        manager.handleAppDidBecomeActive()
        XCTAssertNotNil(manager.makeStudioLinkSession(forPeerID: peerID))
    }

    func testBackgroundDiscoveryDefersUntilForegroundAndResumesOnActivate() async throws {
        let db = try LibraryDatabase.inMemory()
        let manager = makeIsolatedManager(database: db)
        defer { manager.stopDiscovery() }

        manager.handleAppDidEnterBackground()
        manager.startDiscovery()
        // While in background, startDiscovery defers browsing until foreground activation
        if case .searching = manager.phase {
            XCTFail("Discovery must not enter .searching while the app is in background")
        }

        manager.handleAppDidBecomeActive()
        XCTAssertEqual(manager.phase, .searching)
    }

    func testRePairResetsLastOutSeqWhilePreservingPendingOutboundQueueAndClearingLastChange() async throws {
        struct PersistedPeerMetaMirror: Codable {
            var hasUnpushedScopeChange: Bool?
            var pendingOutboundQueue: [MobilePendingOutboundBatch]?
            var lastChange: MacChange?
        }
        struct PersistedStateMirror: Codable {
            var localPeerID: String
            var autoSyncEnabled: Bool
            var peerMetadata: [String: PersistedPeerMetaMirror]
            var pendingDeletions: [MobilePendingDeletion]
            var playlistSnapshots: [UUID: SyncPlaylistSnapshot]
            var lastSyncReceipt: MobileLastSyncReceipt?
        }

        let handler = MinimalPairingMacHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)

        let pendingBatchID = UUID()
        let pendingBatch = MobilePendingOutboundBatch(
            payload: SyncMutationPushMessage(batchID: pendingBatchID, originDeviceID: "iphone-repair"),
            pushedBaselineByTrackID: [:],
            statChangeIDs: [],
            upToOutSeq: 42,
            studioUpdatedAt: nil
        )
        let priorChange = MacChange(ChangeLogEntry(
            seq: 17,
            entityType: .track,
            entityID: UUID().uuidString,
            op: .upsert,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        let seededState = PersistedStateMirror(
            localPeerID: "iphone-repair",
            autoSyncEnabled: true,
            peerMetadata: [
                handler.serverPeerID: PersistedPeerMetaMirror(
                    hasUnpushedScopeChange: false,
                    pendingOutboundQueue: [pendingBatch],
                    lastChange: priorChange
                )
            ],
            pendingDeletions: [],
            playlistSnapshots: [:],
            lastSyncReceipt: nil
        )
        let stateFileURL = tempDir.appendingPathComponent("mobile-sync-state.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(seededState).write(to: stateFileURL, options: .atomic)

        let db = try LibraryDatabase.inMemory()
        var chosenScope = SyncScopeConfiguration()
        chosenScope.artistNames = ["Miles Davis"]
        try await db.upsertSyncPeer(SyncPeerRecord(
            peerID: handler.serverPeerID,
            displayName: handler.serverDisplayName,
            deviceModel: handler.serverDeviceModel,
            lastInSeq: 17,
            lastOutSeq: 42,
            scope: chosenScope
        ))

        let manager = makeIsolatedManager(database: db)
        try await manager.reloadPairedPeers()
        XCTAssertEqual(manager.pairedPeers.first?.lastOutSeq, 42)

        let (pairSession, pairPort) = try await server.startPairingWindow()
        let nwPort = try XCTUnwrap(NWEndpoint.Port(rawValue: pairPort))
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID,
                displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: nwPort),
                txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )

        let updatedPeer = try XCTUnwrap(manager.pairedPeers.first(where: { $0.peerID == handler.serverPeerID }))
        XCTAssertEqual(updatedPeer.lastOutSeq, 0, "Re-pair must reset lastOutSeq to 0 so edits since an older Mac backup still sync")
        XCTAssertEqual(updatedPeer.lastInSeq, 0)
        XCTAssertEqual(updatedPeer.scope.artistNames, ["Miles Davis"])

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let savedState = try decoder.decode(PersistedStateMirror.self, from: Data(contentsOf: stateFileURL))
        let savedMeta = try XCTUnwrap(savedState.peerMetadata[handler.serverPeerID])
        XCTAssertNil(savedMeta.lastChange, "Re-pair must clear lastChange so a restored Mac timeline is not falsely contradicted")
        XCTAssertEqual(savedMeta.pendingOutboundQueue?.map(\.payload.batchID), [pendingBatchID])
        XCTAssertEqual(savedMeta.hasUnpushedScopeChange, true)
    }

    func testMissingHashRetryIsBoundedToChangeOrDailyAndPreservesAutoSyncCooldown() {
        let trackA = UUID()
        let trackB = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Sync 1 discovers unreadable track A (incremental pull): schedules one retry pull (`lastRetryAt == nil`).
        let s1 = MobileSyncManager.updatedMissingHashRetryState(
            previousIDs: [],
            previousRetryAt: nil,
            currentIDs: [trackA],
            didPerformFullPull: false,
            now: t0
        )
        XCTAssertEqual(s1.ids, [trackA])
        XCTAssertNil(s1.lastRetryAt)
        XCTAssertTrue(
            MobileSyncManager.shouldRetryMissingHashPull(missingHashIDs: s1.ids, lastRetryAt: s1.lastRetryAt, now: t0.addingTimeInterval(20)),
            "First sync after discovering a missing-hash track must retry with a full pull"
        )

        // Sync 2 performs the full retry pull and track A is STILL unreadable on Mac -> stamps lastRetryAt.
        let t1 = t0.addingTimeInterval(30)
        let s2 = MobileSyncManager.updatedMissingHashRetryState(
            previousIDs: s1.ids,
            previousRetryAt: s1.lastRetryAt,
            currentIDs: [trackA],
            didPerformFullPull: true,
            now: t1
        )
        XCTAssertEqual(s2.ids, [trackA])
        XCTAssertEqual(s2.lastRetryAt, t1)

        // Sync 3 (1 minute later): must NOT trigger another full pull.
        XCTAssertFalse(
            MobileSyncManager.shouldRetryMissingHashPull(missingHashIDs: s2.ids, lastRetryAt: s2.lastRetryAt, now: t1.addingTimeInterval(60)),
            "Same permanently unreadable track must not trigger repeated full pulls within 24 hours"
        )

        // Sync 4 (24 hours later): allowed one daily retry.
        XCTAssertTrue(
            MobileSyncManager.shouldRetryMissingHashPull(missingHashIDs: s2.ids, lastRetryAt: s2.lastRetryAt, now: t1.addingTimeInterval(86_400)),
            "Daily retry after 24 hours must be allowed"
        )

        // A newly unreadable track B changes the set -> schedules one retry immediately.
        let t2 = t1.addingTimeInterval(120)
        let s3 = MobileSyncManager.updatedMissingHashRetryState(
            previousIDs: s2.ids,
            previousRetryAt: s2.lastRetryAt,
            currentIDs: [trackA, trackB],
            didPerformFullPull: false,
            now: t2
        )
        XCTAssertEqual(s3.ids, [trackA, trackB])
        XCTAssertNil(s3.lastRetryAt)
        XCTAssertTrue(
            MobileSyncManager.shouldRetryMissingHashPull(missingHashIDs: s3.ids, lastRetryAt: s3.lastRetryAt, now: t2.addingTimeInterval(20))
        )

        // Once all tracks are hashed and arrive, missing-hash state clears completely.
        let s4 = MobileSyncManager.updatedMissingHashRetryState(
            previousIDs: s3.ids,
            previousRetryAt: s3.lastRetryAt,
            currentIDs: [],
            didPerformFullPull: true,
            now: t2.addingTimeInterval(40)
        )
        XCTAssertTrue(s4.ids.isEmpty)
        XCTAssertNil(s4.lastRetryAt)
        XCTAssertFalse(
            MobileSyncManager.shouldRetryMissingHashPull(missingHashIDs: s4.ids, lastRetryAt: s4.lastRetryAt, now: t2.addingTimeInterval(40))
        )
    }

    func testStaleDiscoveredMacsClearedAfterForegroundGraceUnlessRediscovered() async throws {
        let db = try LibraryDatabase.inMemory()
        let manager = makeIsolatedManager(database: db, staleDiscoveryGraceSeconds: 0.2)
        defer { manager.stopDiscovery() }

        let homeMac = SyncDiscoveredMac(
            peerID: "mac-home-57",
            displayName: "Home Mac",
            endpoint: .hostPort(host: "192.168.1.42", port: 54321),
            txtRecords: [:]
        )

        // (a) Returning to foreground away from home: no Mac re-advertises -> stale list clears after grace period.
        manager.startDiscovery()
        manager.handleDiscoveredMacsUpdate([homeMac])
        XCTAssertEqual(manager.discoveredMacs.map(\.peerID), [homeMac.peerID])

        manager.handleAppDidEnterBackground()
        manager.handleAppDidBecomeActive()
        // An immediate empty browser callback during the grace period must not flicker the list empty.
        manager.handleDiscoveredMacsUpdate([])
        XCTAssertEqual(
            manager.discoveredMacs.map(\.peerID),
            [homeMac.peerID],
            "Discovered Macs must not immediately flicker empty on foreground resume"
        )

        await eventually { manager.discoveredMacs.isEmpty }
        XCTAssertTrue(
            manager.discoveredMacs.isEmpty,
            "Stale discoveredMacs must clear once the foreground grace period elapses with no fresh update"
        )

        // (b) Returning to foreground at home: Mac answers within grace period -> task is cancelled, list stays intact.
        manager.handleDiscoveredMacsUpdate([homeMac])
        manager.handleAppDidEnterBackground()
        manager.handleAppDidBecomeActive()
        try await Task.sleep(nanoseconds: 30_000_000)
        manager.handleDiscoveredMacsUpdate([homeMac])
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(
            manager.discoveredMacs.map(\.peerID),
            [homeMac.peerID],
            "A fresh discovery update within the grace period must cancel the stale clear without flicker"
        )
    }
}

private actor MinimalPairingMacHandler: SyncServerHandler {
    let serverPeerID = "mac-repair-01"
    let serverDisplayName = "Studio Mac"
    let serverDeviceModel = "Mac15,10"

    func handleHello(_ hello: SyncHelloMessage, fromPeerID: String) async throws -> SyncHelloMessage {
        SyncHelloMessage(peerID: serverPeerID, displayName: serverDisplayName, deviceModel: serverDeviceModel)
    }

    func handleScopeGet(_ req: SyncScopeGetMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: SyncScopeConfiguration(), matchedTrackCount: 0, estimatedTransferBytes: 0)
    }

    func handleScopeUpdate(_ req: SyncScopeUpdateMessage, fromPeerID: String) async throws -> SyncScopeResponseMessage {
        SyncScopeResponseMessage(scope: req.scope, matchedTrackCount: 0, estimatedTransferBytes: 0)
    }

    func handleChangeLog(_ req: SyncChangeLogRequestMessage, fromPeerID: String) async throws -> SyncChangeLogResponseMessage {
        SyncChangeLogResponseMessage(
            entries: [], latestSeq: 0, hasMore: false, tracks: [], manualPlaylists: [], smartPlaylists: []
        )
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        SyncMutationAckMessage(batchID: req.batchID, alreadyApplied: false, appliedCount: 0, serverLatestSeq: 0)
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        throw SyncErrorMessage(code: .fileNotFound, message: "Missing")
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "None")
    }
}

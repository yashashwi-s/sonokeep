import Foundation
import Network
import XCTest
import SonoKeepCore
import SonoKeepSync
@testable import SonoKeep

/// What the check of the Neon branches found in the sync of the iPhone. Target: `SonoKeepMobileTests` (`iOS/Tests`).
@MainActor
final class MobileNeonCheckSyncTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MobileNeonCheckSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        try super.tearDownWithError()
    }

    /// An ordinary sync brings only what changed. A song the Mac could not read is not part of it, and was forgotten.
    func testAnOrdinarySyncDoesNotForgetASongTheMacCouldNotRead() {
        let song = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        // Everything was asked for, and the Mac still cannot read the song.
        let afterFullSync = MobileSyncManager.updatedMissingHashRetryState(
            previousIDs: [song], previousRetryAt: nil, currentIDs: [song], didPerformFullPull: true, now: start
        )
        XCTAssertEqual(afterFullSync.lastRetryAt, start)

        // A minute later only changes are asked for. The song is not among them.
        let afterOrdinarySync = MobileSyncManager.updatedMissingHashRetryState(
            previousIDs: afterFullSync.ids, previousRetryAt: afterFullSync.lastRetryAt,
            currentIDs: [], didPerformFullPull: false, now: start.addingTimeInterval(60)
        )
        XCTAssertEqual(afterOrdinarySync.ids, [song], "Only a sync that asks for everything can tell that the song has arrived")
        XCTAssertFalse(MobileSyncManager.shouldRetryMissingHashPull(
            missingHashIDs: afterOrdinarySync.ids, lastRetryAt: afterOrdinarySync.lastRetryAt, now: start.addingTimeInterval(120)
        ))
        XCTAssertTrue(MobileSyncManager.shouldRetryMissingHashPull(
            missingHashIDs: afterOrdinarySync.ids, lastRetryAt: afterOrdinarySync.lastRetryAt, now: start.addingTimeInterval(86_400)
        ), "The song is tried again once a day")
    }

    /// Pairing again starts at change 0, so that a Mac with an older backup gets everything. A batch left over from a sync
    /// that was cut put the phone back at its old number, and what came before it was never sent.
    func testAfterPairingAgainARatingReachesTheMacAlthoughABatchWasWaiting() async throws {
        struct PeerMirror: Codable {
            var hasUnpushedScopeChange: Bool?
            var pendingOutboundQueue: [MobilePendingOutboundBatch]?
        }
        struct StateMirror: Codable {
            var localPeerID: String
            var autoSyncEnabled: Bool
            var peerMetadata: [String: PeerMirror]
            var pendingDeletions: [MobilePendingDeletion]
            var playlistSnapshots: [UUID: SyncPlaylistSnapshot]
        }

        let handler = RestoredMacHandler()
        let server = SyncServerListener(handler: handler, pskStore: InMemorySyncPSKStore())
        defer { Task { await server.stopAll() } }
        _ = try await server.startSyncListener(advertiseBonjour: false)

        // A rating the Mac had before its older backup was restored.
        let db = try LibraryDatabase.inMemory()
        let song = Track(filePath: "/Music/song.flac", format: .flac, title: "Song", artists: ["Artist"], album: "Album")
        try await db.upsertTrack(song)
        try await db.setRating(trackID: song.id, rating: 80)
        let sentUpTo = try await db.latestChangeLogSeq()
        try await db.upsertSyncPeer(SyncPeerRecord(
            peerID: handler.serverPeerID, displayName: handler.serverDisplayName, lastInSeq: 5, lastOutSeq: sentUpTo
        ))

        // The last sync was cut before the Mac confirmed this batch.
        let waiting = MobilePendingOutboundBatch(
            payload: SyncMutationPushMessage(batchID: UUID(), originDeviceID: "iphone-check"),
            pushedBaselineByTrackID: [:], statChangeIDs: [], upToOutSeq: sentUpTo, studioUpdatedAt: nil
        )
        let state = StateMirror(
            localPeerID: "iphone-check", autoSyncEnabled: false,
            peerMetadata: [handler.serverPeerID: PeerMirror(hasUnpushedScopeChange: false, pendingOutboundQueue: [waiting])],
            pendingDeletions: [], playlistSnapshots: [:]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(state).write(to: tempDir.appendingPathComponent("mobile-sync-state.json"), options: .atomic)

        let scheduler = MobileSyncScheduler(
            database: db,
            musicDirectoryURL: tempDir.appendingPathComponent("Music", isDirectory: true),
            stagingDirectoryURL: tempDir.appendingPathComponent("Staging", isDirectory: true),
            artworkCacheDirectoryURL: tempDir.appendingPathComponent("Artwork", isDirectory: true)
        )
        let manager = MobileSyncManager(
            database: db, pskStore: InMemorySyncPSKStore(), scheduler: scheduler,
            stateDirectoryURL: tempDir, observeAppLifecycle: false
        )
        try await manager.reloadPairedPeers()

        let (pairSession, pairPort) = try await server.startPairingWindow()
        try await manager.pair(
            with: SyncDiscoveredMac(
                peerID: handler.serverPeerID, displayName: handler.serverDisplayName,
                endpoint: .hostPort(host: .ipv4(.loopback), port: try XCTUnwrap(NWEndpoint.Port(rawValue: pairPort))),
                txtRecords: ["pair": "1"]
            ),
            sixDigitCode: pairSession.code
        )
        let syncPort = await server.syncPort
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: try XCTUnwrap(syncPort)))
        _ = try await manager.syncWithPeer(
            peerID: handler.serverPeerID, endpoint: .hostPort(host: .ipv4(.loopback), port: port)
        )

        let pushes = await handler.pushes
        XCTAssertTrue(pushes.contains { $0.batchID == waiting.payload.batchID }, "The waiting batch keeps its number")
        XCTAssertEqual(pushes.flatMap(\.ratingUpdates).filter { $0.trackID == song.id }.map(\.rating), [80])
    }
}

private actor RestoredMacHandler: SyncServerHandler {
    let serverPeerID = "mac-check-01"
    let serverDisplayName = "Restored Mac"
    let serverDeviceModel = "Mac15,10"
    private(set) var pushes: [SyncMutationPushMessage] = []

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
        SyncChangeLogResponseMessage(entries: [], latestSeq: 0)
    }

    func handleMutationPush(_ req: SyncMutationPushMessage, fromPeerID: String) async throws -> SyncMutationAckMessage {
        pushes.append(req)
        return SyncMutationAckMessage(batchID: req.batchID, alreadyApplied: false, appliedCount: 0, serverLatestSeq: 0)
    }

    func handleFileChunk(_ req: SyncFileChunkRequestMessage, fromPeerID: String) async throws -> SyncFileChunkResponseMessage {
        throw SyncErrorMessage(code: .fileNotFound, message: "Missing")
    }

    func handleArtwork(_ req: SyncArtworkRequestMessage, fromPeerID: String) async throws -> SyncArtworkResponseMessage {
        throw SyncErrorMessage(code: .artworkNotFound, message: "None")
    }
}

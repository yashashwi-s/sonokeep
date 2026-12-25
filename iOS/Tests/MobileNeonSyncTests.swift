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

    private func makeIsolatedManager(database: LibraryDatabase) -> MobileSyncManager {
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
            observeAppLifecycle: false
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
}

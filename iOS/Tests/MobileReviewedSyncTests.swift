import SonoKeepCore
import SonoKeepSync
import XCTest
@testable import SonoKeep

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
                checkpointStore: MobileSyncCheckpointStore(checkpointURL: folder.appendingPathComponent("checkpoint.json"))
            ),
            stateDirectoryURL: folder, localPeerID: "iphone-night", notificationCenter: NotificationCenter(),
            observeAppLifecycle: false
        )
        manager.handleBackgroundTaskExpiration()
        let ran = await manager.runOvernightTopUp()
        XCTAssertTrue(ran, "The Mac is not in reach, so there is nothing to do. Before, it gave up without looking")
    }
}

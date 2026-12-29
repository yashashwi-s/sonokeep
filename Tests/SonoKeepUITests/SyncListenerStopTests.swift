import Network
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync
@testable import SonoKeepUI

/// macOS can end the sync listener long after a good start. The Sync page then has to say so (R-91).
@MainActor
final class SyncListenerStopTests: XCTestCase {
    func testAStoppedListenerStartsAgainOnceAndSaysWhenItStaysOff() async throws {
        AppState.setIPhoneSyncPSKStoreForTesting(InMemorySyncPSKStore())
        defer { AppState.setIPhoneSyncPSKStoreForTesting(nil) }
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let sync = state.iPhoneSyncController
        await sync.startServerIfNeeded(advertiseBonjour: false)
        XCTAssertTrue(sync.isServerRunning, sync.statusError ?? "")

        let networkGone = NWError.posix(.ENETDOWN)
        await sync.server.endListenerForTesting(networkGone)
        try await wait("The page still says that sync is on") { !sync.isServerRunning && sync.syncPort == nil }
        let off = await sync.server.isRunning
        XCTAssertFalse(off)
        try await wait("Sync did not start again by itself") { sync.isServerRunning && (sync.syncPort ?? 0) > 0 }
        XCTAssertNil(sync.statusError)
        XCTAssertNil(state.toast)

        // Right after that it must not try for ever.
        await sync.server.endListenerForTesting(networkGone)
        try await wait("Nothing says that sync stays off") { sync.statusError != nil }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(sync.isServerRunning)
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertEqual(sync.activityLog.first?.isError, true)

        // By hand it goes on again.
        await sync.startServerIfNeeded(advertiseBonjour: false)
        XCTAssertTrue(sync.isServerRunning)
        XCTAssertNil(sync.statusError)

        // Turned off by the user, nothing starts it again.
        await sync.stopServer()
        await sync.server.endListenerForTesting(networkGone)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(sync.isServerRunning)
    }

    /// A stand-in for the phone: the app is opened, nobody visits the Devices page, and the paired device can connect.
    func testAPairedDeviceFindsTheMacRightAfterLaunch() async throws {
        let store = InMemorySyncPSKStore()
        AppState.setIPhoneSyncPSKStoreForTesting(store)
        defer { AppState.setIPhoneSyncPSKStoreForTesting(nil) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepPairedLaunch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let first = AppState(appDataDirectory: folder, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await first.ensureBootstrapped()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertFalse(first.iPhoneSyncController.isServerRunning, "Without a paired device nothing goes on the network")
        try await first.database.upsertSyncPeer(SyncPeerRecord(peerID: "stand-in", displayName: "Stand-in"))
        try store.savePSK(Data(repeating: 7, count: 32), forPeerID: "stand-in")
        await first.teardownIPhoneSyncServer(for: first.database)

        let second = AppState(appDataDirectory: folder, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await second.ensureBootstrapped()
        // Only asked here: `iPhoneSyncController` itself would start the service.
        try await wait("Nothing started the service at launch") { second.hasRetainedIPhoneSyncController(for: second.database) }
        let sync = second.iPhoneSyncController
        try await wait("The service does not run") { sync.isServerRunning && (sync.syncPort ?? 0) > 0 }
        let port = try XCTUnwrap(sync.syncPort.flatMap(NWEndpoint.Port.init(rawValue:)))
        let connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
        connection.start(queue: .global())
        try await wait("Nobody answers at the port") { connection.state == .ready }
        connection.cancel()
        await second.teardownIPhoneSyncServer(for: second.database)
    }

    private func wait(_ message: String, until condition: () -> Bool) async throws {
        for _ in 0..<3_000 { // A busy Mac takes its time to answer, even to itself.
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail(message)
    }
}

import Network
import XCTest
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

    private func wait(_ message: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail(message)
    }
}

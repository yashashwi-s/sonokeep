import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync
@testable import SonoKeepUI

/// What the page of a phone shows while, and after, it syncs.
@MainActor
final class DevicePageFaultTests: XCTestCase {
    private func makeSync() async throws -> (AppState, MacIPhoneSyncController) {
        AppState.setIPhoneSyncPSKStoreForTesting(InMemorySyncPSKStore())
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        for id in ["phone", "tablet"] {
            try await state.database.upsertSyncPeer(SyncPeerRecord(peerID: id, displayName: id, scope: SyncScopeConfiguration(syncEntireLibrary: false)))
        }
        let sync = state.iPhoneSyncController
        await sync.refreshPeers()
        XCTAssertEqual(sync.pairedPeers.count, 2)
        return (state, sync)
    }

    private func scope(_ albums: Set<String>) -> SyncScopeConfiguration {
        var scope = SyncScopeConfiguration(syncEntireLibrary: false)
        scope.albumKeys = albums
        return scope
    }

    private func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        for _ in 0..<500 {
            if try await condition() { return true }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    /// The answer to the first tick took the second one back.
    func testAlbumsTickedQuicklyAllStayTicked() async throws {
        let (state, sync) = try await makeSync()
        defer { AppState.setIPhoneSyncPSKStoreForTesting(nil) }
        let first = scope(["a"]), both = scope(["a", "b"])
        sync.updateScope(both, forPeerID: "phone")
        await sync.commitScopeUpdate(first, forPeerID: "phone")
        XCTAssertEqual(sync.pairedPeers.first { $0.peerID == "phone" }?.scope.albumKeys, ["a", "b"])
        await sync.refreshPeers()
        XCTAssertEqual(sync.pairedPeers.first { $0.peerID == "phone" }?.scope.albumKeys, ["a", "b"], "Not saved yet, but chosen")

        // A choice for the other device right after it must not cancel this one.
        sync.updateScope(first, forPeerID: "tablet")
        let isSaved = try await eventually {
            let phone = try await state.database.fetchSyncPeer(peerID: "phone")?.scope.albumKeys
            let tablet = try await state.database.fetchSyncPeer(peerID: "tablet")?.scope.albumKeys
            return phone == ["a", "b"] && tablet == ["a"]
        }
        XCTAssertTrue(isSaved)
        await state.teardownIPhoneSyncServer(for: state.database)
    }

    /// The page said "Not synced yet" after the first sync, and did not know what was chosen on the phone meanwhile.
    func testTheRowKnowsThatThePhoneHasSynced() async throws {
        let (state, sync) = try await makeSync()
        defer { AppState.setIPhoneSyncPSKStoreForTesting(nil) }
        XCTAssertNil(sync.pairedPeers.first { $0.peerID == "phone" }?.lastSyncAt)
        XCTAssertEqual(sync.peersInRange, [])
        _ = try await sync.server.handleHello(
            SyncHelloMessage(peerID: "phone", displayName: "phone", deviceModel: "iPhone"), fromPeerID: "phone"
        )
        _ = try await sync.server.handleScopeUpdate(SyncScopeUpdateMessage(peerID: "phone", scope: scope(["c"])), fromPeerID: "phone")
        XCTAssertEqual(sync.peersInRange, ["phone"])
        let isKnown = try await eventually {
            let phone = sync.pairedPeers.first { $0.peerID == "phone" }
            return phone?.lastSyncAt != nil && phone?.scope.albumKeys == ["c"]
        }
        XCTAssertTrue(isKnown)
        await state.teardownIPhoneSyncServer(for: state.database)
        XCTAssertEqual(sync.peersInRange, [])
    }

    /// The size of the choice is worked out right after that, and its success wiped the reason away.
    func testTheReasonWhySyncIsOffStays() async throws {
        let (state, sync) = try await makeSync()
        defer { AppState.setIPhoneSyncPSKStoreForTesting(nil) }
        await sync.startServerIfNeeded(advertiseBonjour: false)
        for _ in 0..<2 {
            let isOn = try await eventually { sync.isServerRunning }
            XCTAssertTrue(isOn)
            await sync.server.endListenerForTesting(CocoaError(.featureUnsupported))
            let isOff = try await eventually { !sync.isServerRunning }
            XCTAssertTrue(isOff)
        }
        let isSaid = try await eventually { sync.statusError != nil }
        XCTAssertTrue(isSaid)
        let phone = try XCTUnwrap(sync.pairedPeers.first)
        await sync.refreshScopeSummary(for: phone)
        XCTAssertNotNil(sync.scopeSummaryByPeerID[phone.peerID])
        XCTAssertNotNil(sync.statusError)
        await state.teardownIPhoneSyncServer(for: state.database)
    }
}

import XCTest
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepSync
@testable import SonoKeepUI

/// A phone keeps its place, its plays and its edits for each Mac. A second library with the identity of the first took them.
@MainActor
final class PhoneSyncLibraryTests: XCTestCase {
    func testEveryLibraryIsAMacOfItsOwnForThePhone() async throws {
        AppState.setIPhoneSyncPSKStoreForTesting(InMemorySyncPSKStore())
        defer { AppState.setIPhoneSyncPSKStoreForTesting(nil) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepPhoneLibraries-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()

        let main = try XCTUnwrap(state.activeLibraryEntry)
        let ofMain = state.phoneSyncIdentity
        XCTAssertEqual(ofMain.keychainService, SyncKeychainStore.defaultService, "Phones paired so far stay paired")
        XCTAssertEqual(ofMain.stateDirectory.lastPathComponent, "SyncState")
        let macOfMain = state.iPhoneSyncController.server.serverPeerID
        try await state.database.upsertSyncPeer(SyncPeerRecord(peerID: "phone", displayName: "Phone"))

        let other = try state.createNewLibrary(name: "Vinyl")
        let there = await state.switchLibrary(to: other)
        XCTAssertTrue(there.succeeded, there.errorMessage ?? "")
        let ofOther = state.phoneSyncIdentity
        XCTAssertNotEqual(ofOther.keychainService, ofMain.keychainService)
        XCTAssertNotEqual(state.iPhoneSyncController.server.serverPeerID, macOfMain)
        let shown = state.iPhoneSyncController.server.serverDisplayName
        XCTAssertTrue(shown.contains("(Vinyl)"), shown)
        XCTAssertTrue(state.renameLibrary(other, to: String(repeating: "é", count: 200)))
        XCTAssertLessThanOrEqual(state.phoneSyncIdentity.displayName?.utf8.count ?? 0, 63)
        XCTAssertEqual(state.phoneSyncIdentity.stateDirectory, ofOther.stateDirectory)

        // A copy of a library has no keys, so it must not list the devices of the first.
        let copy = try await state.duplicateLibrary(entry: main, newName: "Copy")
        let opened = try LibraryDatabase(url: copy.databaseFileURL)
        let peers = try await opened.fetchSyncPeers()
        await opened.close()
        XCTAssertEqual(peers, [])

        let back = await state.switchLibrary(to: main)
        XCTAssertTrue(back.succeeded, back.errorMessage ?? "")
        XCTAssertEqual(state.phoneSyncIdentity, ofMain)
        XCTAssertEqual(state.iPhoneSyncController.server.serverPeerID, macOfMain)
        let kept = try await state.database.fetchSyncPeers().map(\.peerID)
        XCTAssertEqual(kept, ["phone"])
        await state.teardownIPhoneSyncServer(for: state.database)
    }

    /// Beside a Mac with a long name the library was cut away, and all libraries had one name on the phone.
    func testTheLibraryIsReadableBesideAMacWithALongName() {
        let long = String(repeating: "Mac", count: 30)
        XCTAssertEqual(PhoneSyncIdentity.displayName(mac: "Mac mini", library: "Vinyl"), "Mac mini (Vinyl)")
        XCTAssertEqual(PhoneSyncIdentity.displayName(mac: long, library: "Vinyl"), "\(long.prefix(55)) (Vinyl)")
        XCTAssertEqual(PhoneSyncIdentity.displayName(mac: "Mac mini", library: long), "Mac mini (\(long.prefix(52)))")
        XCTAssertEqual(PhoneSyncIdentity.displayName(mac: long, library: long), "\(long.prefix(30)) (\(long.prefix(30)))")
        XCTAssertNil(PhoneSyncIdentity.displayName(mac: long, library: ""))
    }
}

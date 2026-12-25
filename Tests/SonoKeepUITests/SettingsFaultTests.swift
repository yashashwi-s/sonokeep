import AppKit
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepCore
@testable import SonoKeepIntegrations
@testable import SonoKeepUI

/// What Settings switches on, and what happens to it later.
@MainActor
final class SettingsFaultTests: XCTestCase {
    private var folder: URL!
    private var state: AppState!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepSettings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state = AppState(
            appDataDirectory: folder.appendingPathComponent("Data"), inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.ensureBootstrapped()
    }

    override func tearDown() async throws {
        OpenSubsonicBridgeCoordinator.shared.stopServer()
        state = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The server kept the closed library: apps on the network saw no songs any more, while Settings said "Running".
    func testTheNetworkServerFollowsToAnotherLibrary() async throws {
        try await state.database.upsertTracks([
            Track(filePath: "/Records/a.flac", format: .flac, title: "One", artists: ["Before"], album: "A")
        ])
        await state.startOpenSubsonicLANServer(port: 0, username: "me", password: "secret")
        let bridge = OpenSubsonicBridgeCoordinator.shared
        XCTAssertTrue(bridge.isServerRunning)
        let address = try XCTUnwrap(URL(string: "http://127.0.0.1:\(bridge.activeServerPort)"))
        let client = OpenSubsonicClient(baseURL: address, username: "me", password: "secret")
        let before = try await client.getArtists()
        XCTAssertEqual(before.map(\.name), ["Before"])

        let other = try state.createNewLibrary(name: "Other")
        let opened = await state.switchLibrary(to: other)
        XCTAssertTrue(opened.succeeded)
        try await state.database.upsertTracks([
            Track(filePath: "/Records/b.flac", format: .flac, title: "Two", artists: ["After"], album: "B")
        ])
        XCTAssertTrue(bridge.isServerRunning)
        let after = try await client.getArtists()
        XCTAssertEqual(after.map(\.name), ["After"])
    }
}

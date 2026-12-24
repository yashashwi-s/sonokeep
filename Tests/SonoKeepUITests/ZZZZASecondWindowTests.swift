import AppKit
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Two windows at once. A mistake here ends the app, and with it the test run, so this runs late.
@MainActor
final class ZZZZASecondWindowTests: XCTestCase {
    func testToolbarButtonsComeAndGoInTwoWindows() async throws {
        let first = try await MacRobot(tracks: MacRobot.songs(60)) { state in
            state.hasStudioPassEntitlement = true
            state.destination = .allTracks
        }
        let second = await MacRobot(besides: first)
        XCTAssertNotEqual(first.state.toolbarID, second.state.toolbarID)
        await first.show()
        await second.show()
        let before = first.window.toolbar?.items.count ?? 0
        XCTAssertGreaterThan(before, 0)
        for state in [first.state, second.state] {
            state.editWorkspace { $0.pinnedToolbarCommands = [.openEqualizer, .goToInbox] }
            await first.settle(0.4)
            await second.settle(0.2)
        }
        XCTAssertEqual(first.window.toolbar?.items.count, before + 2)
        for state in [first.state, second.state] {
            state.editWorkspace { $0.pinnedToolbarCommands = [] }
            await first.settle(0.4)
            await second.settle(0.2)
        }
        first.state.isScanning = true
        await first.settle(0.4)
        await second.settle(0.2)
        first.state.isScanning = false
        await first.settle(0.4)
        await second.settle(0.2)
        XCTAssertEqual(first.window.toolbar?.items.count, before)
        second.close()
        first.close()
    }

    func testMessagesAppearInTheWindowInFront() async throws {
        let first = try await MacRobot(tracks: MacRobot.songs(3))
        let second = await MacRobot(besides: first)
        var gone = try XCTUnwrap(first.state.allTracks.first)
        gone.isOffline = true
        await second.state.playTrack(gone)
        XCTAssertEqual(second.state.toast?.isError, true)
        XCTAssertNil(first.state.toast)
        first.window.takeKeyboard()
        second.state.toast = nil
        await first.state.playTrack(gone)
        XCTAssertEqual(first.state.toast?.isError, true)
        XCTAssertNil(second.state.toast)
        second.close()
        first.close()
    }

    func testANewWindowTakesOverTheArrangementOfTheToolbar() throws {
        let name = "SonoKeepToolbarTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["TB Display Mode": 2], forKey: "NSToolbar Configuration sonokeep-main")
        AppState.copyToolbarArrangement(to: "sonokeep-main-2", in: defaults)
        XCTAssertEqual(defaults.dictionary(forKey: "NSToolbar Configuration sonokeep-main-2")?["TB Display Mode"] as? Int, 2)
    }
}

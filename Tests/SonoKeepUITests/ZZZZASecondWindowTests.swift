import AppKit
import XCTest
import SonoKeepTestSupport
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
        defer { first.close() }
        let second = await MacRobot(besides: first)
        defer { second.close() }
        await first.show()
        await second.show()
        let before = first.window.toolbar?.items.count ?? 0
        XCTAssertGreaterThan(before, 0)
        for state in [first.state, second.state] {
            state.editWorkspace { $0.pinnedToolbarCommands = [.openEqualizer, .goToInbox] }
            await first.settle(0.4)
            await second.settle(0.2)
        }
        // The buttons live inside an item. Items that come and go ended the app.
        XCTAssertEqual(first.window.toolbar?.items.count, before)
        XCTAssertEqual(second.window.toolbar?.items.count, before)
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
    }

    /// Opening the right panel adds an item to the toolbar. With one name for both windows that ended the app.
    func testTheRightPanelOpensAndClosesInTwoWindows() async throws {
        let first = try await MacRobot(tracks: MacRobot.songs(60)) { $0.destination = .allTracks }
        defer { first.close() }
        let second = await MacRobot(besides: first)
        var secondClosed = false
        defer {
            if !secondClosed { second.close() }
        }
        await first.show()
        await second.show()
        XCTAssertNotNil(first.window.toolbar)
        XCTAssertNotEqual(first.window.toolbar?.identifier, second.window.toolbar?.identifier)
        for robot in [first, second, first] {
            for panel in [RightPanelMode.queue, .none] {
                robot.state.setStudioRightPanel(panel)
                await first.settle(0.4)
                await second.settle(0.3)
            }
        }
        second.close()
        secondClosed = true
        first.state.setStudioRightPanel(.queue)
        await first.settle(0.4)
    }

    func testAWindowTakesOverTheArrangementOfTheToolbarAndHandsItOn() throws {
        let suite = "SonoKeepToolbarTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "NSToolbar Configuration "
        defaults.set(["TB Display Mode": 2], forKey: key + ToolbarName.main)
        _ = ToolbarName(defaults: defaults)
        let name = ToolbarName(defaults: defaults)
        XCTAssertNotEqual(name.value, ToolbarName.main)
        XCTAssertEqual(defaults.dictionary(forKey: key + name.value)?["TB Display Mode"] as? Int, 2)
        defaults.set(["TB Display Mode": 1], forKey: key + name.value)
        name.handOn()
        XCTAssertEqual(defaults.dictionary(forKey: key + ToolbarName.main)?["TB Display Mode"] as? Int, 1)
    }

    func testMessagesAppearInTheWindowInFront() async throws {
        let first = try await MacRobot(tracks: MacRobot.songs(3))
        defer { first.close() }
        let second = await MacRobot(besides: first)
        defer { second.close() }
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
    }

    func testCommandZUndoesAQueueEditOfTheSecondWindow() async throws {
        let first = try await MacRobot(tracks: MacRobot.songs(6))
        defer { first.close() }
        let second = await MacRobot(besides: first)
        defer { second.close() }
        let undo = UndoManager(), firstUndo = UndoManager()
        for manager in [undo, firstUndo] { manager.groupsByEvent = false }
        second.state.undoManager = undo
        first.state.undoManager = firstUndo
        let state = first.state
        state.queueManager.replaceQueue(state.allTracks.map(\.id), startAt: 0, tracksByID: state.tracksByID)
        state.syncQueueSnapshot()
        let before = state.queueTrackIDs
        undo.beginUndoGrouping()
        second.state.playNext([state.allTracks[5]])
        undo.endUndoGrouping()
        XCTAssertNotEqual(state.queueTrackIDs, before)
        XCTAssertTrue(undo.canUndo)
        XCTAssertFalse(firstUndo.canUndo)
        undo.undo()
        let back = await eventually { state.queueTrackIDs == before }
        XCTAssertTrue(back)
    }
}

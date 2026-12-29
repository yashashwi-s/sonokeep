import AppKit
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Several windows, and shortcuts pressed in another app.
@MainActor
final class WindowsRepairTests: XCTestCase {
    private func makeState() async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepWindows-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        return state
    }

    /// There is one equalizer. Closing its page in one window ended the comparison, and the other window still showed it on.
    func testCompareIsTheSameInEveryWindow() async throws {
        let first = try await makeState()
        let second = first.makeSecondaryBrowserState()
        second.setEQComparing(true)
        XCTAssertTrue(first.playbackEngine.equalizer.isComparing)
        XCTAssertTrue(first.isEQComparing)
        XCTAssertTrue(second.isEQComparing)
        XCTAssertTrue(first.makeSecondaryBrowserState().isEQComparing, "A window opened later shows it too")
        first.setEQComparing(false)
        XCTAssertFalse(first.playbackEngine.equalizer.isComparing)
        XCTAssertFalse(second.isEQComparing)
    }

    /// Control-Option-K in another app opened the palette behind that app's window.
    func testThePaletteFromAnotherAppBringsTheWindowWithIt() async throws {
        let state = try await makeState()
        var broughtToFront = 0
        state.onOpenBrowserWindowRequested = { broughtToFront += 1 }
        state.performGlobalCommand(.openCommandPalette, isAppInFront: false)
        XCTAssertEqual(broughtToFront, 1)
        XCTAssertTrue(state.isCommandPalettePresented)
        state.performGlobalCommand(.openCommandPalette, isAppInFront: false)
        XCTAssertTrue(state.isCommandPalettePresented, "It was still open behind the other app and must not close now")
        state.performGlobalCommand(.openCommandPalette, isAppInFront: true)
        XCTAssertFalse(state.isCommandPalettePresented)
        state.performGlobalCommand(.toggleMute, isAppInFront: false)
        XCTAssertEqual(broughtToFront, 3, "Commands for the sound leave the windows alone")
    }

    /// Libraries are switched in the first window. After it was closed, "Switch Library…" in the second one did nothing.
    func testTheLibraryManagerOpensTheFirstWindowAgain() async throws {
        let first = try await makeState()
        let second = first.makeSecondaryBrowserState()
        var opened = 0
        first.onOpenFirstWindowRequested = { opened += 1 }
        second.openLibraryManager()
        XCTAssertEqual(opened, 1)
        XCTAssertTrue(first.showLibraryManagerSheet)
        XCTAssertFalse(second.showLibraryManagerSheet)
    }

    /// Right after Select All in a large library the selected songs are still being read. A command must wait for them.
    func testCommandsWaitForTheSongsOfANewSelection() async throws {
        let state = try await makeState()
        state.virtualizationThreshold = 10
        let songs = (0..<60).map { Track(filePath: "/music/s\($0).flac", format: .flac, title: String(format: "Song %03d", $0), album: "Album") }
        try await state.database.upsertTracks(songs)
        await state.reloadTracksFromDatabase()
        state.destination = .allTracks
        await state.filterTask?.value
        XCTAssertTrue(state.isVirtualizedLibraryMode)

        state.selectedTrackIDs = Set(songs.map(\.id))
        let complete = await state.completeSelectedTracks()
        XCTAssertEqual(complete.count, 60)
        XCTAssertEqual(Set(complete.map(\.id)), state.selectedTrackIDs)

        state.selectedTrackIDs = Set(songs.prefix(40).map(\.id))
        state.performCommand(.playLastSelection)
        await eventually { state.queueTrackIDs.count == 40 }
        XCTAssertEqual(state.queueTrackIDs.count, 40)
    }

    /// The palette can open another window. The keyboard goes back to the songs of the window the palette was in.
    func testTheKeyboardGoesBackToTheWindowItCameFrom() async throws {
        let one = try await MacRobot(tracks: MacRobot.songs(60)) { $0.destination = .allTracks }
        defer { one.close() }
        let two = await MacRobot(besides: one)
        defer { two.close() }
        two.state.destination = .allTracks
        await two.settle(0.5)
        one.window.makeFirstResponder(nil)
        two.window.makeFirstResponder(nil)
        two.window.takeKeyboard()
        PageKeyboard.giveBack(to: one.state)
        await eventually { await one.settle(0.05); return one.window.firstResponder is SonoKeepNSTableView }
        XCTAssertTrue(one.window.firstResponder is SonoKeepNSTableView, one.focus)
    }
}

import AppKit
import SonoKeepTestSupport
import SwiftUI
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

    /// Settings stay open beside a sheet: "Open Setup Assistant…" replaced it, and the rules typed for a smart playlist were gone.
    func testTheSetupAssistantDoesNotReplaceAnOpenSheet() async throws {
        let state = try await makeState()
        state.activeSheet = .smartPlaylistEditor(nil)
        state.openSetupAssistant()
        XCTAssertEqual(state.activeSheet, .smartPlaylistEditor(nil))
        state.activeSheet = nil
        state.openSetupAssistant()
        XCTAssertEqual(state.activeSheet, .onboarding)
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

    /// The stars, the Inbox and the duplicates listen for the key above Return, which is not SwiftUI's `.delete`.
    func testTheDeleteKeyOfAMacIsHeard() async throws {
        let heard = DeleteKeyHeard()
        let window = RobotWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DeleteKeyListener(heard: heard))
        defer { window.contentView = nil; window.close() }
        window.takeKeyboard()
        await eventually {
            heard.asks += 1
            try? await Task.sleep(for: .milliseconds(100))
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
                    isARepeat: false, keyCode: 51
                ) else { continue }
                window.sendEvent(event)
            }
            try? await Task.sleep(for: .milliseconds(100))
            return heard.count > 0
        }
        XCTAssertGreaterThan(heard.count, 0)
    }

    /// Shift-Command-F and Shift-Command-B on the radio changed only the next page with songs, without a sign of it.
    func testTheBarsOfTheSongsAreOnlyOfferedThere() async throws {
        let state = try await makeState()
        state.destination = .radio
        XCTAssertFalse(state.canToggleFilterBar)
        XCTAssertFalse(state.canToggleColumnBrowser)
        let before = state.studioFilters
        state.performCommand(.toggleColumnBrowser)
        XCTAssertEqual(state.studioFilters, before)

        // At the first start only the name of the command changed.
        state.destination = .allTracks
        XCTAssertFalse(state.canToggleColumnBrowser, "There are no columns without music")
        try await state.database.upsertTracks(MacRobot.songs(2))
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.canToggleFilterBar)
        XCTAssertTrue(state.canToggleColumnBrowser)
        state.performCommand(.toggleColumnBrowser)
        XCTAssertNotEqual(state.studioFilters, before)

        state.focusFilter.minRatingStars = 3
        XCTAssertTrue(state.isFilterBarShown, "It holds a filter")
        XCTAssertFalse(state.canToggleFilterBar, "and cannot be hidden")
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

    /// macOS opens the windows of the last time before the library is read. The second one kept the built-in columns, and the
    /// first change there wrote them over the saved layout.
    func testAWindowOpenedAgainAtLaunchHasTheSavedLayout() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepWindows-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let before = AppState(appDataDirectory: folder, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await before.ensureBootstrapped()
        var layout = before.activeLayout
        layout.columns = Array(layout.columns.prefix(3))
        layout.showColumnBrowser.toggle()
        try await before.database.upsertSavedLayout(layout)
        before.database.closeSynchronously()

        let first = AppState(appDataDirectory: folder, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let second = first.makeSecondaryBrowserState()
        XCTAssertFalse(first.hasCompletedBootstrap)
        await first.ensureBootstrapped()
        defer {
            first.database.closeSynchronously()
            try? FileManager.default.removeItem(at: folder)
        }
        XCTAssertEqual(first.activeLayout.id, layout.id)
        XCTAssertNotEqual(first.activeLayout.columns, before.activeLayout.columns)
        XCTAssertEqual(second.activeLayout, first.activeLayout)
        XCTAssertEqual(second.showColumnBrowser, first.showColumnBrowser)
        XCTAssertEqual(second.sortSpec, first.sortSpec)
    }

    /// Leaving the page of the blind test in one window ended the test that ran in the other.
    func testLeavingTheBlindTestPageLeavesTheTestOfAnotherWindowAlone() async throws {
        let first = try await makeState()
        let second = first.makeSecondaryBrowserState()
        let page = BlindTestPage()
        let window = RobotWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BlindTestPageHost(page: page).environmentObject(second))
        defer { window.contentView = nil; window.close() }
        await eventually { window.layoutIfNeeded(); window.displayIfNeeded(); return page.appeared }
        XCTAssertTrue(page.appeared)
        first.startABXBlindSession()
        page.isShown = false
        await eventually { window.layoutIfNeeded(); window.displayIfNeeded(); return page.disappeared }
        XCTAssertTrue(page.disappeared)
        XCTAssertTrue(first.isABXBlindSessionActive)
        first.endABXBlindSession()
    }
}

@MainActor
private final class BlindTestPage: ObservableObject {
    @Published var isShown = true
    var appeared = false
    var disappeared = false
}

private struct BlindTestPageHost: View {
    @ObservedObject var page: BlindTestPage

    var body: some View {
        VStack {
            if page.isShown {
                ABXComparatorView()
                    .onAppear { page.appeared = true }
                    .onDisappear { page.disappeared = true }
            }
        }
        .frame(width: 700, height: 500)
    }
}

@MainActor
private final class DeleteKeyHeard: ObservableObject {
    @Published var asks = 0
    var count = 0
}

private struct DeleteKeyListener: View {
    @ObservedObject var heard: DeleteKeyHeard
    @FocusState private var isFocused: Bool

    var body: some View {
        Color.gray
            .focusable()
            .focused($isFocused)
            .onKeyPress(keys: KeyEquivalent.backspaces) { _ in
                heard.count += 1
                return .handled
            }
            .onChange(of: heard.asks) { _, _ in
                isFocused = false
                Task { isFocused = true }
            }
    }
}

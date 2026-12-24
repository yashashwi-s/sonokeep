import SonoKeepCore
import SwiftUI
import UIKit
import XCTest
@testable import SonoKeep

/// The iPad window, its keyboard, and what Settings says.
@MainActor
final class MobileIPadAndSettingsTests: XCTestCase {
    private func makeWorkspace() throws -> IPadWorkspacePresentation {
        let name = "MobileIPadAndSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return IPadWorkspacePresentation(preferences: MobileInspectorPreferences(defaults: defaults))
    }

    // MARK: - Resizing the window

    func testAWindowChangesItsLayoutOnlyWhenNoSheetIsOpen() throws {
        let workspace = try makeWorkspace()
        XCTAssertEqual(workspace.tier(measured: .workstation), .workstation, "Nothing is shown yet")

        workspace.shownTier = .workstation
        let tagEditor = UUID()
        let nested = UUID()
        workspace.sheetOpened(tagEditor)
        workspace.sheetOpened(nested)
        XCTAssertEqual(workspace.tier(measured: .compact), .split, "The wide pages stay while the tag editor is open")
        XCTAssertEqual(workspace.tier(measured: .dualPane), .dualPane, "These use the same pages")

        workspace.sheetClosed(nested)
        XCTAssertEqual(workspace.tier(measured: .compact), .split)
        workspace.sheetClosed(tagEditor)
        XCTAssertEqual(workspace.tier(measured: .compact), .compact)

        workspace.shownTier = .compact
        workspace.sheetOpened(tagEditor)
        XCTAssertEqual(workspace.tier(measured: .workstation), .compact)
        workspace.sheetClosed(tagEditor)
        XCTAssertEqual(workspace.tier(measured: .workstation), .workstation)
    }

    func testASheetThatClosedUnnoticedDoesNotHoldTheWindow() throws {
        final class Sheet {
            var isOpen = true
        }
        let workspace = try makeWorkspace()
        let sheet = Sheet()
        let id = UUID()
        workspace.shownTier = .workstation
        workspace.sheetOpened(id) { sheet.isOpen }
        workspace.sheetOpened(id) { sheet.isOpen }
        workspace.forgetClosedSheets()
        XCTAssertTrue(workspace.hasOpenSheet)
        XCTAssertEqual(workspace.tier(measured: .compact), .split)

        sheet.isOpen = false // nobody calls sheetClosed
        XCTAssertFalse(workspace.hasOpenSheet)
        XCTAssertEqual(workspace.tier(measured: .compact), .compact)
        workspace.forgetClosedSheets()
        sheet.isOpen = true
        XCTAssertFalse(workspace.hasOpenSheet, "A forgotten sheet does not come back")
    }

    func testASheetIsOpenOnlyWhileItIsPresented() {
        let place = SheetPlace()
        XCTAssertTrue(place.isOpen, "Just opening")
        XCTAssertFalse(place.isCovered)
        let page = UIViewController()
        place.put(on: page)
        XCTAssertFalse(place.isOpen, "Nothing presents this page")
        XCTAssertFalse(place.isCovered)
    }

    func testALinkWaitsUntilTheTagEditorIsClosed() async throws {
        let workspace = try makeWorkspace()
        XCTAssertTrue(workspace.canOpen(.link(.loved)), "Nothing is open")
        XCTAssertNil(workspace.waitingRequest)

        let tagEditor = UUID()
        workspace.sheetOpened(tagEditor)
        XCTAssertFalse(workspace.canOpen(.link(.loved)), "The page below the editor has to stay")
        XCTAssertFalse(workspace.canOpen(.link(.recentlyAdded)))

        let opened = Task { @MainActor in await workspace.requestAfterSheets() }
        await Task.yield()
        XCTAssertEqual(workspace.waitingRequest, .link(.recentlyAdded), "Still kept while the editor is open")
        workspace.sheetClosed(tagEditor)
        let request = await opened.value
        XCTAssertEqual(request, .link(.recentlyAdded), "The last wish counts")
        XCTAssertNil(workspace.waitingRequest, "It is carried out once")
    }

    // MARK: - Several windows

    func testARequestFromThePlayerWindowWaitsForALibraryWindow() {
        let registry = MobileDeepLinkSceneRegistry()
        XCTAssertNil(registry.takeWaitingRequest())
        registry.send(.page(.radio))
        registry.send(.album("kind of blue"))
        XCTAssertEqual(registry.takeWaitingRequest(), .album("kind of blue"), "The last wish counts")
        XCTAssertNil(registry.takeWaitingRequest(), "It is carried out once")
    }

    // MARK: - Settings

    func testTheSleepTimerRowNamesTimersThatHaveNoClock() {
        let clock = MobilePlaybackClock()
        func text(endOfSong: Bool = false, other: String) -> String {
            PlaybackSettingsSleepTimerRow(clock: clock, sleepTimerEndOfSong: endOfSong, otherStatus: other, onTap: {}).statusText
        }
        XCTAssertEqual(text(other: "End of this album"), "End of this album")
        clock.sleepTimerRemainingSeconds = 90
        XCTAssertEqual(text(other: "Timer active"), "1:30")
        XCTAssertNotEqual(text(endOfSong: true, other: "Off"), "Off")
    }

    func testARescanWithoutNewSongsSaysSo() throws {
        XCTAssertNil(MobileSettingsState.rescanNote(saidSomething: true, unreachableFolders: []))
        let nothingNew = try XCTUnwrap(MobileSettingsState.rescanNote(saidSomething: false, unreachableFolders: []))
        let unplugged = try XCTUnwrap(MobileSettingsState.rescanNote(saidSomething: false, unreachableFolders: ["Archive SSD"]))
        XCTAssertNotEqual(nothingNew, unplugged)
        XCTAssertTrue(unplugged.contains("Archive SSD"))
        XCTAssertNotNil(MobileSettingsState.rescanNote(saidSomething: true, unreachableFolders: ["Archive SSD"]))
    }

    func testTheLoudnessScanShowsHowFarItIs() {
        XCTAssertNil(MobileLoudnessScanStatus.idle.fraction)
        XCTAssertNil(MobileLoudnessScanStatus(isScanning: true).fraction, "The number of songs is not known yet")
        XCTAssertEqual(MobileLoudnessScanStatus(isScanning: true, scannedCount: 5, totalNeedingScan: 20).fraction, 0.25)
        XCTAssertEqual(MobileLoudnessScanStatus(isScanning: true, scannedCount: 30, totalNeedingScan: 20).fraction, 1)
        XCTAssertNil(MobileLoudnessScanStatus(isScanning: false, scannedCount: 5, totalNeedingScan: 20).fraction)
    }

    func testTheCrossfadeSummaryKeepsHalfSeconds() {
        XCTAssertEqual(MobileSettingsView.crossfadeSeconds(3), 3.formatted())
        XCTAssertEqual(MobileSettingsView.crossfadeSeconds(3.5), 3.5.formatted())
    }
}

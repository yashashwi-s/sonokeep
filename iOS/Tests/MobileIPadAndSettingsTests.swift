import SonoKeepCore
import SwiftUI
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

    // MARK: - Several windows

    func testARequestFromThePlayerWindowWaitsForALibraryWindow() {
        let registry = MobileDeepLinkSceneRegistry()
        XCTAssertNil(registry.takeWaitingRequest())
        registry.send(.page(.radio))
        registry.send(.album("kind of blue"))
        XCTAssertEqual(registry.takeWaitingRequest(), .album("kind of blue"), "The last wish counts")
        XCTAssertNil(registry.takeWaitingRequest(), "It is carried out once")
    }
}

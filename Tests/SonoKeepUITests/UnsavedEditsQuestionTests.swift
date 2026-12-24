import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

/// Quit, a library switch and closing a window ask before they throw away what was typed.
@MainActor
final class UnsavedEditsQuestionTests: XCTestCase {
    private func makeState() async throws -> AppState {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SonoKeepUnsaved-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(appDataDirectory: folder, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        return state
    }

    private func draft(_ state: AppState, generation: UInt64? = nil) -> InspectorLyricsDraft {
        InspectorLyricsDraft(
            track: MacRobot.songs(1)[0], syncedLRC: "", plainText: "First line",
            libraryGeneration: generation ?? state.activeLibraryGeneration
        )
    }

    func testTypedLyricsCountInEveryWindow() async throws {
        let state = try await makeState()
        let second = state.makeSecondaryBrowserState()
        XCTAssertFalse(state.hasAnyWindowUnsavedEdits)
        second.inspectorLyricsDraft = draft(second)
        XCTAssertTrue(state.hasAnyWindowUnsavedEdits)
        second.inspectorLyricsDraft = nil
        state.inspectorLyricsDraft = draft(state)
        XCTAssertTrue(second.hasAnyWindowUnsavedEdits)
        state.inspectorLyricsDraft = draft(state, generation: state.activeLibraryGeneration &+ 1)
        XCTAssertFalse(state.hasAnyWindowUnsavedEdits, "Lyrics of a library that is no longer open can't be saved")
    }

    func testClosingAWindowAsksOnlyWhenSomethingIsLost() async throws {
        let state = try await makeState()
        let second = state.makeSecondaryBrowserState()
        XCTAssertFalse(second.losesEditsWhenClosed)
        second.hasUnsavedInspectorChanges = true
        XCTAssertTrue(second.losesEditsWhenClosed)
        second.discardEditsOfClosingWindow()
        XCTAssertFalse(second.losesEditsWhenClosed)
        second.inspectorLyricsDraft = draft(second)
        XCTAssertTrue(second.losesEditsWhenClosed)

        // The first window's state lives as long as the app, and shows the same text when it opens again.
        state.hasUnsavedInspectorChanges = true
        XCTAssertFalse(state.losesEditsWhenClosed)
    }
}

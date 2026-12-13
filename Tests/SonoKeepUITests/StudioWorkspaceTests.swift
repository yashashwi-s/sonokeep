import AppKit
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class StudioWorkspaceTests: XCTestCase {
    func testTheaterAndMiniAreReversibleWithoutLayoutChanges() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        let layout = state.activeLayout
        let saved = state.preferences.studioListening
        state.toggleTheater(.lyricsCinema)
        XCTAssertTrue(state.studioLocked)
        XCTAssertTrue(state.theaterPresented)
        XCTAssertEqual(state.studioListening.theaterStage, .lyricsCinema)
        state.listeningBinding(\.miniPlayerStyle).wrappedValue = .compactDeck
        XCTAssertEqual(state.studioListening.miniPlayerStyle, .compactDeck)
        state.revertStudioPreview()
        XCTAssertFalse(state.theaterPresented)
        XCTAssertEqual(state.preferences.studioListening, saved)
        XCTAssertEqual(state.activeLayout, layout)
    }

    func testPreviewNeverReachesLayoutOrPreferences() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        let old = state.activeLayout
        let look = state.preferences.effectiveStudioAppearance
        state.trySetup(.musicBeePowerDesk, accent: false, size: false)
        XCTAssertTrue(state.studioLocked)
        XCTAssertEqual(state.studioWorkspace.viewMode, .albumTracks)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots.count, 2)
        XCTAssertEqual(state.activeLayout, old)
        XCTAssertEqual(state.preferences.effectiveStudioAppearance, look)
        state.commitStudioPreview()
        XCTAssertTrue(state.studioLocked)
        state.editLook { $0.skin = .vinyl }
        state.undoStudio()
        XCTAssertEqual(state.studioAppearance.skin, .graphite)
        state.revertStudioPreview()
        XCTAssertNil(state.studioPreviewPatch)
        XCTAssertEqual(state.activeLayout, old)
        XCTAssertEqual(state.studioAppearance, look)
    }

    func testKeepFreeChangesAndUndo() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        let original = state.studioAppearance
        state.editLook { $0.accentSource = .custom(hex: "#61D59B") }
        state.editLook { $0.zebraStyle = .strong }
        state.editWorkspace { $0.transportHeight = .studio }
        XCTAssertTrue(state.studioLocked)
        XCTAssertNil(state.preferences.studioAppearance)
        state.keepFreeStudioChanges()
        XCTAssertNil(state.studioPreviewPatch)
        XCTAssertEqual(state.studioAppearance.zebraStyle, .strong)
        XCTAssertEqual(state.studioAppearance.accentSource, original.accentSource)
        XCTAssertEqual(state.studioWorkspace.transportHeight, .compact)
        undo.undo()
        XCTAssertEqual(state.studioAppearance, original)
    }

    func testBrightFillsAndArtworkRoles() async throws {
        for hex in ["#61D59B", "#FFC258"] {
            let look = StudioAppearancePreferences(skin: .graphite, scheme: .dark, accentSource: .custom(hex: hex))
            let palette = SKTokens.palette(appearance: look, dark: false)
            let resolved = try XCTUnwrap(palette.resolved)
            XCTAssertTrue(resolved.isDark)
            XCTAssertEqual(resolved.accent.swatch, resolved.accent.fill)
            XCTAssertEqual(resolved.accent.fill.hexString, hex)
            XCTAssertEqual(resolved.accent.onFill, .black)
            XCTAssertEqual(StudioSRGB(ns: palette.buttonFillNSColor), resolved.accent.fill)
            XCTAssertEqual(StudioSRGB(ns: palette.selectionUnfocusedBackgroundNSColor), resolved.inactiveSelection)
        }
    }
}

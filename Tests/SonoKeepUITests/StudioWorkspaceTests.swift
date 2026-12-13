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

    func testHideAndReopenRightPanelPreservesCustomSplitArrangementAndUndo() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        state.hasStudioPassEntitlement = true

        let customSlots: [StudioRightPanelSlot] = [
            .init(content: .trackInfo, source: .selection),
            .init(content: .upNext, source: .playing)
        ]
        state.editWorkspace {
            $0.rightPanelSlots = customSlots
            $0.rightPanelSplitFraction = 0.62
        }
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots, customSlots)
        XCTAssertEqual(state.studioWorkspace.rightPanelSplitFraction, 0.62, accuracy: 0.001)

        // Hide and reopen via unified toggle (same path as toolbar and ⌥⌘I)
        state.setRightPanelVisible(false)
        XCTAssertTrue(state.studioWorkspace.rightPanelSlots.isEmpty)
        state.setRightPanelVisible(true)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots, customSlots)
        XCTAssertEqual(state.studioWorkspace.rightPanelSplitFraction, 0.62, accuracy: 0.001)

        // Hide and undo must also restore the exact dual-pane arrangement
        state.setRightPanelVisible(false)
        XCTAssertTrue(state.studioWorkspace.rightPanelSlots.isEmpty)
        undo.undo()
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots, customSlots)
        XCTAssertEqual(state.studioWorkspace.rightPanelSplitFraction, 0.62, accuracy: 0.001)

        // Draft mode hide and reopen must also preserve custom panes
        state.hasStudioPassEntitlement = false
        state.trySetup(.musicBeePowerDesk, accent: false, size: false)
        let draftSlots = state.studioWorkspace.rightPanelSlots
        XCTAssertEqual(draftSlots.count, 2)
        state.setRightPanelVisible(false)
        XCTAssertTrue(state.studioWorkspace.rightPanelSlots.isEmpty)
        state.setRightPanelVisible(true)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots, draftSlots)
    }

    func testStudioUndoNeverUndoesUnrelatedLibraryActions() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        let undo = UndoManager()
        undo.groupsByEvent = false
        defer { undo.removeAllActions() }
        state.undoManager = undo

        final class FlagBox { var undone = false }
        let flag = FlagBox()
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: flag) { box in
            box.undone = true
        }
        undo.setActionName("Rate Track")
        undo.endUndoGrouping()
        XCTAssertTrue(undo.canUndo)
        XCTAssertFalse(state.canUndoStudio)

        state.undoStudio()
        XCTAssertFalse(flag.undone, "Studio Undo must not undo unrelated library actions")

        // A real Studio edit enables Studio Undo and undoes only the Studio edit
        state.editLook { $0.zebraStyle = .subtle }
        XCTAssertTrue(state.canUndoStudio)
        XCTAssertEqual(state.studioAppearance.zebraStyle, .subtle)
        state.undoStudio()
        XCTAssertEqual(state.studioAppearance.zebraStyle, .off)
        XCTAssertFalse(flag.undone)
    }

    func testKeepFreeChangesPreservesFreeListeningStarterCopyAndPlatformAdditions() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        let originalLayoutID = state.activeLayout.id

        // Pure single paid skin preview has zero free changes -> freeStudioChangesSummary is empty
        state.editLook { $0.skin = .obsidian }
        XCTAssertTrue(state.studioLocked)
        XCTAssertTrue(state.freeStudioChangesSummary.isEmpty)
        state.revertStudioPreview()

        // Power Desk on macOS must not count mobile player stage in Mac additions
        state.trySetup(.musicBeePowerDesk, accent: false, size: false)
        let additions = state.studioDraft?.additions ?? []
        XCTAssertFalse(additions.contains("Studio Now Playing Stages"))
        // Add an independent free listening change (Always on Top)
        state.togglePin()
        XCTAssertTrue(state.studioListening.miniPlayerAlwaysOnTop)
        XCTAssertFalse(state.freeStudioChangesSummary.isEmpty)

        state.keepFreeStudioChanges()
        XCTAssertNil(state.studioPreviewPatch)
        XCTAssertTrue(state.studioListening.miniPlayerAlwaysOnTop, "Independent free listening change must survive Keep Free Changes")
        XCTAssertNotEqual(state.activeLayout.id, originalLayoutID, "Starter copy semantics must be preserved rather than overwriting Songs")
    }
}

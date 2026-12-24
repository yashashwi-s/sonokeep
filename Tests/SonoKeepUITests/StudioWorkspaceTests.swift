import AppKit
import SwiftUI
import XCTest
import SonoKeepTestSupport
@testable import SonoKeepAudio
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
        state.editWorkspace {
            $0.transportHeight = .studio
            $0.sidebarArtworkMode = .sleeve
        }
        XCTAssertTrue(state.studioLocked)
        XCTAssertNil(state.preferences.studioAppearance)
        state.keepFreeStudioChanges()
        XCTAssertNil(state.studioPreviewPatch)
        XCTAssertEqual(state.studioAppearance.zebraStyle, .strong)
        XCTAssertEqual(state.studioAppearance.accentSource, original.accentSource)
        // Functional transportHeight is now 100% free and survives Keep Free Changes; decorative sidebarArtworkMode falls back!
        XCTAssertEqual(state.studioWorkspace.transportHeight, .studio)
        XCTAssertEqual(state.studioWorkspace.sidebarArtworkMode, .off)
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

    func testWave1TabbedRightPanelLifecycleAndSingleInspectorInvariant() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = true

        state.editWorkspace {
            $0.rightPanelSlots = [
                StudioRightPanelSlot(content: .inspector, source: .selection),
                StudioRightPanelSlot(content: .upNext, source: .playing)
            ]
        }
        // Adding a second Inspector into slot 1 must be blocked by the single-Inspector invariant
        state.addRightPanelTab(slotIndex: 1, module: .inspector, source: .selection)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[1].tabs.count, 1)

        // Adding Live Lyrics to slot 1 succeeds and becomes active tab
        state.addRightPanelTab(slotIndex: 1, module: .liveLyrics, source: .playing)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[1].tabs.count, 2)
        XCTAssertTrue(state.studioWorkspace.rightPanelSlots[1].isTabbed)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[1].content, .liveLyrics)

        // Cycling tabs switches back to Up Next
        state.cycleRightPanelTab(step: 1)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[1].content, .upNext)

        // Cross-slot drag/move moves Live Lyrics from slot 1 to slot 0
        let lyricsTabID = try! XCTUnwrap(state.studioWorkspace.rightPanelSlots[1].tabs.first(where: { $0.content == .liveLyrics })?.id)
        state.moveRightPanelTab(fromSlot: 1, tabID: lyricsTabID, toSlot: 0)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[0].tabs.count, 2)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[1].tabs.count, 1)

        // Hide and reopen preserves multi-tab slots
        let snapshot = state.studioWorkspace.rightPanelSlots
        state.setRightPanelVisible(false)
        XCTAssertTrue(state.studioWorkspace.rightPanelSlots.isEmpty)
        state.setRightPanelVisible(true)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots, snapshot)
    }

    func testWave1EmbeddedTheaterTabLifecycleAndRevert() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = true
        let originTabID = state.activeTabID

        state.listeningBinding(\.theaterPresentation).wrappedValue = .workspaceTab
        state.toggleTheater()
        XCTAssertFalse(state.theaterPresented)
        XCTAssertEqual(state.destination, .theater)
        XCTAssertEqual(state.tabs.count, 2)

        // Closing embedded theater returns cleanly to the originating tab
        state.closeEmbeddedTheater()
        XCTAssertEqual(state.tabs.count, 1)
        XCTAssertEqual(state.activeTabID, originTabID)
        XCTAssertNotEqual(state.destination, .theater)

        // Free user previewing workspaceTab Theater must stay in preview and close cleanly on revert
        state.hasStudioPassEntitlement = false
        state.listeningBinding(\.theaterPresentation).wrappedValue = .workspaceTab
        XCTAssertTrue(state.studioLocked)
        state.openEmbeddedTheaterTab()
        XCTAssertEqual(state.destination, .theater)
        state.revertStudioPreview()
        XCTAssertNotEqual(state.destination, .theater)
        XCTAssertNil(state.studioPreviewPatch)
    }

    func testWave1LockedPreviewRevertRestoresAllWave1Fields() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = false

        let origWorkspace = state.studioWorkspace
        let origAppearance = state.studioAppearance
        let origListening = state.studioListening

        state.editWorkspace {
            $0.sidebarArtworkMode = .sleeve
            $0.seekbarStyle = .minimalLine
            $0.transportPlacement = .top
            $0.showStatusBar = true
            $0.browserPresentation = .thumbnails
            $0.showAlphabetIndex = true
            $0.pinnedToolbarCommands = [.toggleEqualizer, .toggleAutoDJ]
        }
        state.editLook {
            $0.customFonts.headings.familyName = "Georgia"
            $0.themeOverrides.light.canvasHex = "#F7EFE1"
        }
        state.listeningBinding(\.miniPlayerDock).wrappedValue = .topEdge

        XCTAssertTrue(state.studioLocked)
        XCTAssertEqual(state.studioWorkspace.sidebarArtworkMode, .sleeve)
        XCTAssertEqual(state.studioWorkspace.transportPlacement, .top)
        XCTAssertTrue(state.studioWorkspace.showStatusBar)

        state.revertStudioPreview()
        XCTAssertNil(state.studioPreviewPatch)
        XCTAssertEqual(state.studioWorkspace, origWorkspace)
        XCTAssertEqual(state.studioAppearance, origAppearance)
        XCTAssertEqual(state.studioListening, origListening)
    }

    // MARK: - Wave 1 Remediation Evidence Tests (H1, H2, H3, H4, H6, H9, M8, M9)

    func testWave1BackgroundTheaterPreviewCannotEscapeRevertUndoOrEntitlementLoss() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = false

        // H1 sequence 1: Open locked Theater preview -> switch back to All Tracks -> Revert -> Theater tab MUST be gone!
        state.listeningBinding(\.theaterPresentation).wrappedValue = .workspaceTab
        state.openEmbeddedTheaterTab()
        XCTAssertEqual(state.destination, .theater)
        XCTAssertEqual(state.tabs.filter { $0.destination == .theater }.count, 1)

        // Switch away to original All Tracks tab so Theater becomes a BACKGROUND tab
        if let firstTab = state.tabs.first(where: { $0.destination != .theater }) {
            state.selectTab(id: firstTab.id)
        }
        XCTAssertNotEqual(state.destination, .theater)

        // Revert must clean up the background Theater tab too!
        state.revertStudioPreview()
        XCTAssertTrue(state.tabs.allSatisfy { $0.destination != .theater }, "Background preview Theater tab must be removed on Revert")
        XCTAssertFalse(state.canAccessTheater)

        // H1 sequence 2: Undo removes preview-created Theater tab
        state.listeningBinding(\.theaterPresentation).wrappedValue = .workspaceTab
        state.openEmbeddedTheaterTab()
        XCTAssertEqual(state.tabs.filter { $0.destination == .theater }.count, 1)
        state.undoStudio()
        XCTAssertTrue(state.tabs.allSatisfy { $0.destination != .theater }, "Undo must remove preview-created Theater tab")

        // H1 sequence 3: Entitlement loss revokes licensed embedded Theater tab immediately
        state.hasStudioPassEntitlement = true
        state.listeningBinding(\.theaterPresentation).wrappedValue = .workspaceTab
        state.openEmbeddedTheaterTab()
        XCTAssertEqual(state.destination, .theater)
        state.hasStudioPassEntitlement = false
        XCTAssertNotEqual(state.destination, .theater)
        XCTAssertTrue(state.tabs.allSatisfy { $0.destination != .theater }, "Entitlement loss must close embedded Theater tabs")
    }

    func testWave1EntitlementLossFreeEditRestorationPreservesDormantPremium() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = true

        // Configure premium settings across Look, Workspace, and Listening
        state.editLook {
            $0.skin = .obsidian
            $0.scheme = .dark
            $0.accentSource = .preset(.amber)
            $0.customFonts = StudioCustomFonts(
                headings: StudioFontRoleSpec(familyName: "Georgia", weight: .semibold),
                body: StudioFontRoleSpec(familyName: "Helvetica Neue", weight: .regular),
                technical: StudioFontRoleSpec(familyName: "Menlo", weight: .regular)
            )
            $0.themeOverrides = StudioThemeInheritanceOverrides(
                dark: StudioThemeColorOverrideSet(canvasHex: "#101215")
            )
        }
        state.editWorkspace {
            $0.sidebarArtworkMode = .sleeve
            $0.seekbarStyle = .minimalLine
            $0.transportPlacement = .top
            $0.showStatusBar = true
            $0.showAlphabetIndex = true
            $0.rightPanelSlots = [
                StudioRightPanelSlot(tabs: [
                    StudioRightPanelTab(content: .trackInfo, source: .selection),
                    StudioRightPanelTab(content: .liveLyrics, source: .playing)
                ]),
                StudioRightPanelSlot(content: .upNext, source: .playing)
            ]
        }
        state.listeningBinding(\.theaterPresentation).wrappedValue = .workspaceTab
        state.listeningBinding(\.miniPlayerDock).wrappedValue = .topEdge

        // Lose entitlement -> decorative cosmetics fall back to free, while ALL functional workspace tools stay enabled!
        state.hasStudioPassEntitlement = false
        XCTAssertEqual(state.studioAppearance.skin, .studio)
        XCTAssertEqual(state.studioWorkspace.sidebarArtworkMode, .off)
        XCTAssertEqual(state.studioWorkspace.seekbarStyle, .waveformBar)
        XCTAssertEqual(state.studioWorkspace.transportPlacement, .top)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots.count, 2)
        XCTAssertTrue(state.studioWorkspace.showStatusBar)
        XCTAssertTrue(state.studioWorkspace.showAlphabetIndex)
        XCTAssertEqual(state.studioListening.miniPlayerDock, .topEdge, "Screen-edge mini player docking is functional and stays free")

        // Make free edits while unentitled (including switching free seekbar & free docking!)
        state.editLook { $0.accentSource = .preset(.vermilion) }
        state.editWorkspace { $0.seekbarStyle = .miniSpectrum }
        XCTAssertNil(state.studioPreviewPatch, "Switching between free seekbar styles must commit immediately without locking")
        XCTAssertEqual(state.studioWorkspace.seekbarStyle, .miniSpectrum)
        state.listeningBinding(\.miniPlayerDock).wrappedValue = .bottomEdge
        XCTAssertNil(state.studioPreviewPatch, "Changing screen-edge docking must commit immediately without locking")
        XCTAssertEqual(state.studioListening.miniPlayerDock, .bottomEdge)
        state.listeningBinding(\.miniPlayerDock).wrappedValue = .topEdge
        state.togglePin() // Free listening setting

        // Restore entitlement -> ALL dormant decorative Studio Pass settings MUST return intact alongside the free edits!
        state.hasStudioPassEntitlement = true
        XCTAssertEqual(state.studioAppearance.skin, .obsidian)
        XCTAssertEqual(state.studioAppearance.customFonts.headings.familyName, "Georgia")
        XCTAssertEqual(state.studioAppearance.themeOverrides.dark.canvasHex, "#101215")
        XCTAssertEqual(state.studioWorkspace.sidebarArtworkMode, .sleeve)
        XCTAssertEqual(state.studioWorkspace.seekbarStyle, .minimalLine)
        XCTAssertEqual(state.studioWorkspace.transportPlacement, .top)
        XCTAssertTrue(state.studioWorkspace.showStatusBar)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots.count, 2)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[0].tabs.count, 2)
        XCTAssertEqual(state.studioListening.theaterPresentation, .workspaceTab)
        XCTAssertEqual(state.studioListening.miniPlayerDock, .topEdge)
        XCTAssertTrue(state.studioListening.miniPlayerAlwaysOnTop)
    }

    func testWave1EntitlementRevocationClearsHybridCenterAndPreservesDormantSlotsOnHideReopen() {
        // Wave G1 D1/D2: Functional layout (.albumTracks, stacked/tabbed right panels, analytical meters)
        // is 100% free and survives without Studio Pass, while dormant decorative ornaments survive hide/reopen.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = true

        state.editWorkspace {
            $0.viewMode = .albumTracks
            $0.sidebarArtworkMode = .sleeve
            $0.seekbarStyle = .minimalLine
            $0.rightPanelSlots = [
                StudioRightPanelSlot(tabs: [
                    StudioRightPanelTab(content: .trackInfo, source: .selection),
                    StudioRightPanelTab(content: .liveLyrics, source: .playing)
                ]),
                StudioRightPanelSlot(tabs: [
                    StudioRightPanelTab(content: .upNext, source: .playing),
                    StudioRightPanelTab(content: .inspector, source: .selection)
                ])
            ]
        }
        state.studioCenterOverride = .albumTracks
        XCTAssertEqual(state.studioCenterMode, .albumTracks)

        // Revoke entitlement -> decorative ornaments fall back, while functional layout stays 100% intact!
        state.hasStudioPassEntitlement = false
        state.reconcileEntitlementTheaterAccess()
        XCTAssertEqual(state.studioCenterMode, .albumTracks, "Functional Album & Tracks view is 100% free")
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots.count, 2, "Functional split/tabbed right panels are 100% free")
        XCTAssertEqual(state.studioWorkspace.sidebarArtworkMode, .off)
        XCTAssertEqual(state.studioWorkspace.seekbarStyle, .waveformBar)

        // Analytical meters open 100% free via Command Palette / Signal Path helper
        state.openAnalyticalMeters()
        XCTAssertFalse(state.studioLocked)
        XCTAssertTrue(state.studioWorkspace.rightPanelSlots[0].tabs.contains(where: { $0.content == .meters }))

        // Hide right panel & reopen preserves free stacked/tabbed slots AND dormant decorative ornaments
        state.setRightPanelVisible(false)
        XCTAssertTrue(state.studioWorkspace.rightPanelSlots.isEmpty)
        state.setRightPanelVisible(true)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots.count, 2)

        // Restore entitlement -> dormant decorative ornaments return cleanly
        state.hasStudioPassEntitlement = true
        XCTAssertEqual(state.studioWorkspace.sidebarArtworkMode, .sleeve)
        XCTAssertEqual(state.studioWorkspace.seekbarStyle, .minimalLine)
    }

    func testWave1TabbedLayoutExportImportPreviewSaveAsCopyReloadRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = true

        let slot0Tabs = [
            StudioRightPanelTab(content: .trackInfo, source: .selection),
            StudioRightPanelTab(content: .artwork, source: .playing),
            StudioRightPanelTab(content: .liveLyrics, source: .playing)
        ]
        let slot1Tabs = [
            StudioRightPanelTab(content: .upNext, source: .playing),
            StudioRightPanelTab(content: .inspector, source: .selection)
        ]
        let ext = StudioWorkspaceExtensions(
            rightPanelSlots: [
                StudioRightPanelSlot(tabs: slot0Tabs, activeTabID: slot0Tabs[1].id),
                StudioRightPanelSlot(tabs: slot1Tabs, activeTabID: slot1Tabs[1].id)
            ],
            transportPlacement: .top,
            showStatusBar: true
        )
        let exported = try StudioLayoutDocument(
            name: "Imported Five Tabs",
            layout: WorkspaceLayout(name: "Imported Five Tabs", studioExtensions: ext)
        ).encodeValidated()

        // Import into draft -> preview -> Save as Copy -> verify all 5 tabs survive intact!
        let draft = try CustomisationStudioView.makeImportedLayoutDraft(from: exported, currentState: state)
        state.editStudio(draft, preview: true)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots.count, 2)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[0].tabs.count, 3)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[1].tabs.count, 2)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[0].activeTabID, slot0Tabs[1].id)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[1].activeTabID, slot1Tabs[1].id)

        state.commitStudioPreview()
        let reloaded = state.activeLayout.effectiveStudioExtensions.rightPanelSlots
        XCTAssertEqual(reloaded.count, 2)
        XCTAssertEqual(reloaded[0].tabs.count, 3)
        XCTAssertEqual(reloaded[1].tabs.count, 2)
        XCTAssertEqual(reloaded[0].activeTabID, slot0Tabs[1].id)
        XCTAssertEqual(reloaded[1].activeTabID, slot1Tabs[1].id)
    }

    func testWave1SingleInspectorInvariantAndDirtyDraftSurvivalAcrossRelocationAndSwap() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = true

        let track = Track(filePath: "/draft/song.flac", format: .flac, durationSeconds: 200, title: "Original Title", artists: ["Original Artist"], album: "Original Album")
        state.allTracks = [track]
        state.tracksByID = [track.id: track]
        state.selectedTrackIDs = [track.id]

        // Slot 0 has Inspector as an INACTIVE second tab; Slot 1 trying to add Inspector MUST still be blocked!
        let infoTab = StudioRightPanelTab(content: .trackInfo, source: .selection)
        let inspectorTab = StudioRightPanelTab(content: .inspector, source: .selection)
        state.editWorkspace {
            $0.rightPanelSlots = [
                StudioRightPanelSlot(tabs: [infoTab, inspectorTab], activeTabID: infoTab.id),
                StudioRightPanelSlot(content: .upNext, source: .playing)
            ]
        }
        state.addRightPanelTab(slotIndex: 1, module: .inspector, source: .selection)
        let totalInspectors = state.studioWorkspace.rightPanelSlots
            .flatMap(\.tabs)
            .filter { $0.content == .inspector }
            .count
        XCTAssertEqual(totalInspectors, 1, "Single-Inspector invariant must hold even when existing Inspector is an inactive tab")

        // H4: Populate a REAL dirty Inspector draft snapshot in the shared coordinator,
        // switch tabs, move Inspector from Slot 0 -> Slot 1, and swap panes -> edited value MUST survive intact!
        let snapshot = InspectorTagsDraftSnapshot(
            heldTracks: [track],
            dirtyFields: ["title"],
            mixedFields: [],
            addedMultiValues: [:],
            removedMultiValues: [:],
            replacedMultiFields: [],
            title: "Relocated Symphony",
            album: track.album,
            trackNumber: "",
            trackTotal: "",
            discNumber: "",
            discTotal: "",
            year: "",
            originalYear: "",
            releaseDate: "",
            grouping: "",
            comment: "",
            recordLabel: "",
            catalogNumber: "",
            bpm: "",
            musicalKey: "",
            isCompilation: false,
            isGapless: false,
            artists: track.artists,
            albumArtists: track.albumArtists,
            genres: track.genres,
            composers: [],
            conductors: [],
            performers: [],
            moods: [],
            work: "",
            movement: "",
            movementNumber: "",
            movementTotal: "",
            orchestra: "",
            sortTitle: "",
            sortArtist: "",
            sortAlbum: "",
            sortAlbumArtist: "",
            sortComposer: "",
            rating: 0,
            isLoved: false,
            customRows: [],
            removedCustomKeys: []
        )
        state.inspectorTagsDraftCoordinator.savedSnapshot = snapshot
        state.hasUnsavedInspectorChanges = true

        var discardPrompted = false
        state.inspectorUnsavedTransitionHandler = { action in
            discardPrompted = true
            action()
        }
        state.selectRightPanelTab(slotIndex: 0, tabID: inspectorTab.id)
        XCTAssertFalse(discardPrompted, "Switching to Inspector tab must not trigger unsaved-changes guard")
        state.selectRightPanelTab(slotIndex: 0, tabID: infoTab.id)
        XCTAssertFalse(discardPrompted, "Switching away from Inspector tab while Inspector stays mounted must not trigger discard prompt")

        // Move Inspector across panes from Slot 0 -> Slot 1, then swap panes!
        state.moveRightPanelTab(fromSlot: 0, tabID: inspectorTab.id, toSlot: 1, insertIndex: 1)
        XCTAssertFalse(discardPrompted, "Moving Inspector across panes must preserve draft without discard prompt")
        XCTAssertEqual(state.inspectorTagsDraftCoordinator.savedSnapshot?.title, "Relocated Symphony")
        XCTAssertEqual(state.inspectorTagsDraftCoordinator.savedSnapshot?.dirtyFields, ["title"])

        state.editWorkspace { $0.rightPanelSlots.swapAt(0, 1) }
        XCTAssertFalse(discardPrompted, "Swapping panes must preserve Inspector draft without discard prompt")
        XCTAssertEqual(state.inspectorTagsDraftCoordinator.savedSnapshot?.title, "Relocated Symphony")

        // Verify the preserved draft commits the exact edited title ("Relocated Symphony")
        let payload = try XCTUnwrap(state.inspectorTagsDraftCoordinator.savedSnapshot?.buildCommitPayload(tracksByID: state.tracksByID))
        XCTAssertEqual(payload.tracks.first?.title, "Relocated Symphony")

        // Removing Inspector completely from all slots MUST trigger the unsaved-changes guard!
        let inspectorSlot = try XCTUnwrap(state.studioWorkspace.rightPanelSlots.firstIndex { $0.tabs.contains { $0.id == inspectorTab.id } })
        state.removeRightPanelTab(slotIndex: inspectorSlot, tabID: inspectorTab.id)
        XCTAssertTrue(discardPrompted, "Removing the last Inspector tab must invoke the unsaved-changes guard")
    }

    func testWave1RightPanelTabForwardAndBackwardDragInsertionIndex() {
        // M2: Dragging tab 0 forward onto leading insertion indicator of tab 2 MUST land BEFORE tab 2 ([B, A, C]),
        // matching the rendered leading insertion line!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = true

        let tabA = StudioRightPanelTab(content: .trackInfo, source: .selection)
        let tabB = StudioRightPanelTab(content: .artwork, source: .playing)
        let tabC = StudioRightPanelTab(content: .liveLyrics, source: .playing)
        state.editWorkspace {
            $0.rightPanelSlots = [StudioRightPanelSlot(tabs: [tabA, tabB, tabC], activeTabID: tabA.id)]
        }

        // Forward move: drag A (index 0) onto leading edge of C (index 2) -> [B, A, C]
        state.moveRightPanelTab(fromSlot: 0, tabID: tabA.id, toSlot: 0, insertIndex: 2)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[0].tabs.map(\.id), [tabB.id, tabA.id, tabC.id])

        // Backward move: drag C (index 2) onto leading edge of B (index 0) -> [C, B, A]
        state.moveRightPanelTab(fromSlot: 0, tabID: tabC.id, toSlot: 0, insertIndex: 0)
        XCTAssertEqual(state.studioWorkspace.rightPanelSlots[0].tabs.map(\.id), [tabC.id, tabB.id, tabA.id])
    }

    func testWave1StatusBarStatsRespectsEveryScopeInRegularAndVirtualizedModes() async throws {
        // H7: Status Bar statistics MUST reflect the exact active scope (selection, source, manual playlist,
        // Column Browser facet, Focus Bar filter, combined search) and NEVER fall back to whole-library totals.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.bootstrap()
        state.hasStudioPassEntitlement = true
        state.editWorkspace { $0.showStatusBar = true }

        let srcA = LibrarySource(name: "Source A", rootPath: "/srcA", isOnline: true, managementMode: .nonDestructive)
        let srcB = LibrarySource(name: "Source B", rootPath: "/srcB", isOnline: true, managementMode: .nonDestructive)
        try await state.database.upsertSource(srcA)
        try await state.database.upsertSource(srcB)
        state.sources = [srcA, srcB]

        let t1 = Track(sourceID: srcA.id, filePath: "/srcA/1.flac", fileSize: 10_000_000, format: .flac, durationSeconds: 100, title: "Alpha Jazz", artists: ["Miles"], album: "Blue", genres: ["Jazz"])
        let t2 = Track(sourceID: srcA.id, filePath: "/srcA/2.mp3", fileSize: 4_000_000, format: .mp3, durationSeconds: 200, title: "Beta Jazz", artists: ["Miles"], album: "Blue", genres: ["Jazz"])
        let t3 = Track(sourceID: srcB.id, filePath: "/srcB/3.flac", fileSize: 15_000_000, format: .flac, durationSeconds: 300, title: "Gamma Classical", artists: ["Bach"], album: "Goldberg", genres: ["Classical"])
        let t4 = Track(sourceID: srcB.id, filePath: "/srcB/4.flac", fileSize: 20_000_000, format: .flac, durationSeconds: 400, title: "Delta Rock", artists: ["Queen"], album: "Night", genres: ["Rock"])
        try await state.database.upsertTracks([t1, t2, t3, t4])

        let playlist = ManualPlaylist(name: "Two Picks", trackIDs: [t1.id, t3.id])
        try await state.database.upsertManualPlaylist(playlist)
        state.manualPlaylists = [playlist]

        // Force virtualized mode with low threshold (2) so virtualized branches & non-virtualized fallbacks BOTH execute!
        state.virtualizationThreshold = 2
        await state.reloadTracksFromDatabase()
        func waitStats(expectedCount: Int, expectedBytes: Int64) async {
            await eventually { state.statusBarStats.count == expectedCount && state.statusBarStats.totalBytes == expectedBytes }
        }

        // 1. Whole library scope (4 tracks)
        state.destination = .allTracks
        state.selectedTrackIDs = []
        state.refreshStatusBarStats()
        await waitStats(expectedCount: 4, expectedBytes: 49_000_000)
        XCTAssertEqual(state.statusBarStats.count, 4)
        XCTAssertEqual(state.statusBarStats.totalBytes, 49_000_000)

        // 2. Selection scope (2 selected tracks -> 14 MB, 300s)
        state.selectedTrackIDs = [t1.id, t2.id]
        state.refreshStatusBarStats()
        await waitStats(expectedCount: 2, expectedBytes: 14_000_000)
        XCTAssertEqual(state.statusBarStats.count, 2)
        XCTAssertEqual(state.statusBarStats.scope, .selection)
        XCTAssertEqual(state.statusBarStats.durationSeconds, 300, accuracy: 0.1)
        XCTAssertEqual(state.statusBarStats.totalBytes, 14_000_000)
        state.selectedTrackIDs = []

        // 3. Source scope (srcB -> 2 tracks: t3 + t4 = 35 MB)
        state.destination = .source(srcB.id)
        state.refreshStatusBarStats()
        await waitStats(expectedCount: 2, expectedBytes: 35_000_000)
        XCTAssertEqual(state.statusBarStats.count, 2)
        XCTAssertEqual(state.statusBarStats.totalBytes, 35_000_000)
        await eventually { state.effectiveDisplayedTrackCount == 2 }
        var title = await state.shownTotals()
        XCTAssertEqual(title, AppState.ShownTotals(count: 2, seconds: 700, bytes: 35_000_000))

        // 4. Manual playlist scope (t1 + t3 -> 2 tracks, 25 MB)
        state.destination = .manualPlaylist(playlist.id)
        try? await Task.sleep(for: .milliseconds(80))
        state.refreshStatusBarStats()
        await waitStats(expectedCount: 2, expectedBytes: 25_000_000)
        XCTAssertEqual(state.statusBarStats.count, 2)
        XCTAssertEqual(state.statusBarStats.totalBytes, 25_000_000)
        // The window's title once showed the whole library's length and size above a playlist.
        title = await state.shownTotals()
        XCTAssertEqual(title, AppState.ShownTotals(count: 2, seconds: 400, bytes: 25_000_000))
        XCTAssertEqual(state.currentDestinationUnfilteredCount, 2)

        // 5. Column Browser facet filter in virtualized mode (genre = Jazz -> 2 tracks, 14 MB, NOT 4!)
        state.destination = .allTracks
        state.showColumnBrowser = true
        state.columnBrowserSelections = [.genre: ["Jazz"]]
        try? await Task.sleep(for: .milliseconds(120))
        state.refreshStatusBarStats()
        await waitStats(expectedCount: 2, expectedBytes: 14_000_000)
        XCTAssertEqual(state.statusBarStats.count, 2)
        XCTAssertEqual(state.statusBarStats.totalBytes, 14_000_000)

        // 6. Focus Bar lossless filter combined with Jazz facet -> ONLY t1 (1 track, 10 MB!)
        state.focusFilter.onlyLossless = true
        try? await Task.sleep(for: .milliseconds(120))
        state.refreshStatusBarStats()
        await waitStats(expectedCount: 1, expectedBytes: 10_000_000)
        XCTAssertEqual(state.statusBarStats.count, 1)
        XCTAssertEqual(state.statusBarStats.totalBytes, 10_000_000)

        // 7. Combined search query ("Alpha") + facet -> still 1 track (t1)
        state.searchQuery = "Alpha"
        try? await Task.sleep(for: .milliseconds(120))
        state.refreshStatusBarStats()
        await waitStats(expectedCount: 1, expectedBytes: 10_000_000)
        XCTAssertEqual(state.statusBarStats.count, 1)
        XCTAssertEqual(state.statusBarStats.totalBytes, 10_000_000)
    }

    func testWave1ColdGroupedLibraryDisablesVirtualizationAndAlignsAnchors() async throws {
        // M8: Cold virtualized library with groupByField set MUST disable supportsVirtualizedTableForCurrentDestination
        // so AppState and TrackTableView agree and hydrate tracks instead of showing an empty grouped table.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: false, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.bootstrap()
        state.virtualizationThreshold = 3
        let tracks = [
            Track(filePath: "/grp/1.flac", format: .flac, durationSeconds: 120, title: "One", artists: ["A"], album: "Alpha"),
            Track(filePath: "/grp/2.flac", format: .flac, durationSeconds: 120, title: "Two", artists: ["A"], album: "Alpha"),
            Track(filePath: "/grp/3.flac", format: .flac, durationSeconds: 120, title: "Three", artists: ["Z"], album: "Zulu"),
            Track(filePath: "/grp/4.flac", format: .flac, durationSeconds: 120, title: "Four", artists: ["Z"], album: "Zulu")
        ]
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.supportsVirtualizedTableForCurrentDestination)

        state.setGroupByField("album")
        XCTAssertFalse(state.supportsVirtualizedTableForCurrentDestination, "Grouping must disable virtualized table path in AppState to match TrackTableView")
        await eventually { state.displayedTracks.count == 4 }
        XCTAssertEqual(state.displayedTracks.count, 4, "Cold grouped library must hydrate displayedTracks")
        let anchors = TrackTableView.inMemoryAlphabetAnchors(tracks: state.displayedTracks, sortField: "album", groupByField: "album")
        XCTAssertEqual(anchors.map(\.letter), ["A", "Z"])
        XCTAssertEqual(anchors.map(\.firstRowIndex), [0, 3])
    }

    func testWave1MiniPlayerDockUndockPreservesFloatingFrameWithRealTitledPanel() {
        // M10: Real titled NSPanel dock/undock cycle MUST convert through contentRect/frameRect consistently
        // with zero titlebar height drift across repeated cycles.
        let panel = NSPanel(
            contentRect: NSRect(x: 200, y: 300, width: 320, height: 224),
            styleMask: [.titled, .closable, .utilityWindow, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Mini Player"
        let minContent = NSSize(width: 320, height: 224)
        let maxContent = NSSize(width: 320, height: 544)
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)

        let initialOuter = panel.frame
        let initialContent = panel.contentRect(forFrameRect: initialOuter)
        XCTAssertGreaterThan(initialOuter.height, initialContent.height, "Titled panel must include nonzero titlebar chrome")

        var currentOuter = initialOuter
        for cycle in 1...3 {
            let restored = FloatingMiniPlayerController.restoredFloatingFrame(
                savedOuterFrame: currentOuter,
                for: panel,
                minContentSize: minContent,
                maxContentSize: maxContent,
                visibleScreenFrame: visible
            )
            XCTAssertEqual(restored.origin.x, initialOuter.origin.x, accuracy: 0.5, "X drifted on cycle \(cycle)")
            XCTAssertEqual(restored.origin.y, initialOuter.origin.y, accuracy: 0.5, "Y drifted on cycle \(cycle)")
            XCTAssertEqual(restored.width, initialOuter.width, accuracy: 0.5, "Width drifted on cycle \(cycle)")
            XCTAssertEqual(restored.height, initialOuter.height, accuracy: 0.5, "Titlebar height drifted on cycle \(cycle)")
            let restoredContent = panel.contentRect(forFrameRect: restored)
            XCTAssertEqual(restoredContent.height, initialContent.height, accuracy: 0.5, "Content height drifted on cycle \(cycle)")
            currentOuter = restored
        }
    }

    func testWave1NativeToolbarAllowsCustomizationAndOverflowsWhenNarrow() async throws {
        // Native NSToolbar evidence: allowsUserCustomization == true and narrow width with .iconAndLabel overflows cleanly.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        StudioPassManager.shared.setOwnedForTesting(true)
        defer { StudioPassManager.shared.setOwnedForTesting(false) }

        let state = AppState(appDataDirectory: dir, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        state.preferences.hasCompletedOnboarding = true
        state.hasStudioPassEntitlement = true
        state.editWorkspace {
            $0 = StudioWorkspaceExtensions(
                pinnedToolbarCommands: [.toggleAutoDJ, .toggleEqualizer, .cycleReplayGain, .toggleTheaterMode]
            )
        }
        let root = MainWindowView()
            .environmentObject(state)
            .environment(\.skPalette, SKTokens.palette(for: .studio, accent: .system))
            .frame(width: 720, height: 600)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: NSSize(width: 720, height: 600))
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        let toolbar = try XCTUnwrap(window.toolbar, "MainWindowView must attach a native NSToolbar")
        XCTAssertTrue(toolbar.allowsUserCustomization, "Main NSToolbar must support native macOS toolbar customization")
        toolbar.displayMode = .iconAndLabel
        window.setContentSize(NSSize(width: 640, height: 600))
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let totalItems = toolbar.items.count
        let visibleItems = toolbar.visibleItems?.count ?? totalItems
        XCTAssertGreaterThanOrEqual(totalItems, 4, "Toolbar must register customizable and pinned items")
        XCTAssertLessThan(visibleItems, totalItems, "Narrow toolbar with icon+label mode must overflow trailing items into macOS overflow menu")
    }

    func testWave1TheaterDoesNotHydrateVirtualizedLibrary() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(
            appDataDirectory: dir,
            inMemory: false,
            launchOverrides: LaunchOverrides(suppressOnboarding: true)
        )
        await state.bootstrap()
        state.virtualizationThreshold = 100
        var tracks: [Track] = []
        tracks.reserveCapacity(250)
        for i in 0..<250 {
            tracks.append(Track(filePath: "/virt/\(i).flac", format: .flac, durationSeconds: 180, title: "Track \(i)", artists: ["Artist \(i % 10)"], album: "Album \(i % 5)"))
        }
        try await state.database.upsertTracks(tracks)
        await state.reloadTracksFromDatabase()
        await eventually { state.virtualizedRowCount == 250 }
        XCTAssertTrue(state.isVirtualizedLibraryMode)
        XCTAssertTrue(state.allTracks.isEmpty)

        state.hasStudioPassEntitlement = true
        state.listeningBinding(\.theaterPresentation).wrappedValue = .workspaceTab
        state.openEmbeddedTheaterTab()
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(state.destination, .theater)
        XCTAssertTrue(state.allTracks.isEmpty, "Opening Theater from a cold virtualized library must never trigger full-library hydration")
        XCTAssertTrue(state.tracksByID.isEmpty, "Opening Theater from a cold virtualized library must never build tracksByID")
    }

    func testWave1AlphabetRailExactHitTestingAndGroupedTableAnchors() {
        // Sparse 3-letter index on a 600 pt tall rail must map each rendered slot's center 1:1
        let geom = AlphabetIndexRail.slotGeometry(railHeight: 600, displayedSlotCount: 3)
        for idx in 0..<3 {
            let centerY = geom.stackTopY + (CGFloat(idx) + 0.5) * geom.slotHeight
            let resolved = AlphabetIndexRail.resolvedAnchorIndex(
                forLocationY: centerY,
                railHeight: 600,
                anchorCount: 3,
                displayedSlotCount: 3
            )
            XCTAssertEqual(resolved, idx, "Sparse slot \(idx) at Y=\(centerY) must hit index \(idx)")
        }

        // H9: Condensed 27-letter index in 200 pt height must:
        // 1. Expose all 27 letters with zero drops
        // 2. Map EVERY visible .anchor slot's exact rendered center Y 1:1 to that exact anchor (# -> 0, Z -> 26, zero drift!)
        // 3. Interpolate within every .dot slot so EVERY hidden letter inside that dot is reachable by scrubbing!
        let letters = ["#"] + (65...90).map { String(UnicodeScalar($0)!) }
        let anchors = letters.enumerated().map { AlphabetIndexAnchor(letter: $1, firstRowIndex: $0 * 10) }
        let slots = AlphabetIndexRail.displaySlots(for: anchors, maxVisible: 14)
        let condensedGeom = AlphabetIndexRail.slotGeometry(railHeight: 200, displayedSlotCount: slots.count)
        var coveredCount = 0
        for (slotIdx, slot) in slots.enumerated() {
            let slotTopY = condensedGeom.stackTopY + CGFloat(slotIdx) * condensedGeom.slotHeight
            let centerY = slotTopY + condensedGeom.slotHeight * 0.5
            switch slot {
            case .anchor(let anchor):
                coveredCount += 1
                let resolved = AlphabetIndexRail.resolvedAnchorIndex(
                    forLocationY: centerY,
                    railHeight: 200,
                    anchors: anchors,
                    slots: slots
                )
                XCTAssertEqual(
                    anchors[resolved].letter,
                    anchor.letter,
                    "Visible anchor slot '\(anchor.letter)' center Y=\(centerY) must hit '\(anchor.letter)' (got '\(anchors[resolved].letter)')"
                )
            case .dot(_, let hidden):
                coveredCount += hidden.count
                var hitHidden = Set<String>()
                for step in 0..<(hidden.count * 4) {
                    let frac = (CGFloat(step) + 0.5) / CGFloat(hidden.count * 4)
                    let y = slotTopY + frac * condensedGeom.slotHeight
                    let resolved = AlphabetIndexRail.resolvedAnchorIndex(
                        forLocationY: y,
                        railHeight: 200,
                        anchors: anchors,
                        slots: slots
                    )
                    hitHidden.insert(anchors[resolved].letter)
                }
                for h in hidden {
                    XCTAssertTrue(hitHidden.contains(h.letter), "Scrubbing dot slot must reach hidden letter '\(h.letter)'")
                }
            }
        }
        XCTAssertEqual(coveredCount, anchors.count, "Condensed rail must preserve access to every single anchor with zero drops")

        // Grouped TrackTableView anchors + effective sort values
        let t1 = Track(filePath: "/g/1.flac", title: "The Beatles Song", artists: ["Alpha"], album: "Alpha Album", sortTitle: "Beatles Song")
        let t2 = Track(filePath: "/g/2.flac", title: "Second Song", artists: ["Alpha"], album: "Alpha Album")
        let t3 = Track(filePath: "/g/3.flac", title: "Zulu Song", artists: ["Zulu"], album: "Zulu Album")
        let flatTitleAnchors = TrackTableView.inMemoryAlphabetAnchors(tracks: [t1, t2, t3], sortField: "title")
        XCTAssertEqual(flatTitleAnchors.first?.letter, "B", "Effective sortTitle ('Beatles Song') must be used instead of displayTitle ('The Beatles Song')")

        let groupedAlbumAnchors = TrackTableView.inMemoryAlphabetAnchors(tracks: [t1, t2, t3], sortField: "album", groupByField: "album")
        XCTAssertEqual(groupedAlbumAnchors.map { $0.letter }, ["A", "Z"])
        XCTAssertEqual(groupedAlbumAnchors[0].firstRowIndex, 0, "First group header sits at row 0")
        XCTAssertEqual(groupedAlbumAnchors[1].firstRowIndex, 3, "Second group header sits after header 0 + 2 tracks = row 3")
    }

    func testWave1FontGuardrailsRejectProportionalTechnicalAndSizeRowHeight() {
        let appearance = StudioAppearancePreferences(
            skin: .paper,
            scheme: .light,
            accentSource: .preset(.vermilion),
            customFonts: StudioCustomFonts(
                headings: StudioFontRoleSpec(familyName: "Georgia", weight: .semibold),
                body: StudioFontRoleSpec(familyName: "Helvetica Neue", weight: .regular),
                technical: StudioFontRoleSpec(familyName: "Georgia", weight: .regular) // Deliberately proportional imported technical font
            )
        )
        let palette = SKTokens.palette(appearance: appearance, dark: false)
        let techNS = palette.technicalNSFont(size: 12)
        XCTAssertNotEqual(techNS.familyName, "Georgia", "Proportional font must be rejected for technical readouts")
        let rowHeight = palette.effectiveTableRowHeight(density: .compact, textSize: .large)
        XCTAssertGreaterThanOrEqual(rowHeight, CGFloat(SKRowDensity.compact.tableRowHeight(for: .large)))
    }

    func testQueueReplacementUndoRestoresPreviousQueue() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Write a tiny valid 44.1 kHz stereo PCM WAV so playback startup succeeds without overwriting the Undo toast.
        func writeTinyWAV(_ url: URL) throws {
            let sampleRate: UInt32 = 44100
            let channels: UInt16 = 2
            let bitsPerSample: UInt16 = 16
            let numFrames: UInt32 = 4410
            let dataSize = numFrames * UInt32(channels) * UInt32(bitsPerSample / 8)
            var d = Data()
            func appendU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
            func appendU16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { d.append(contentsOf: $0) } }
            d.append(contentsOf: "RIFF".utf8); appendU32(36 + dataSize)
            d.append(contentsOf: "WAVE".utf8); d.append(contentsOf: "fmt ".utf8); appendU32(16)
            appendU16(1); appendU16(channels); appendU32(sampleRate)
            appendU32(sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8))
            appendU16(channels * (bitsPerSample / 8)); appendU16(bitsPerSample)
            d.append(contentsOf: "data".utf8); appendU32(dataSize)
            d.append(Data(count: Int(dataSize)))
            try d.write(to: url)
        }

        let f1 = dir.appendingPathComponent("01.wav")
        let f2 = dir.appendingPathComponent("02.wav")
        let f3 = dir.appendingPathComponent("03.wav")
        try writeTinyWAV(f1); try writeTinyWAV(f2); try writeTinyWAV(f3)

        let state = AppState(appDataDirectory: dir, inMemory: true)
        let t1 = Track(filePath: f1.path, format: .wav, title: "Track One", artists: ["Artist A"], album: "Album A")
        let t2 = Track(filePath: f2.path, format: .wav, title: "Track Two", artists: ["Artist A"], album: "Album A")
        let t3 = Track(filePath: f3.path, format: .wav, title: "Track Three", artists: ["Artist B"], album: "Album B")
        try await state.database.upsertTracks([t1, t2, t3])
        await state.reloadTracksFromDatabase()

        // Load initial 2-track queue
        await state.playTracks([t1, t2], startAt: 0)
        XCTAssertEqual(state.queueManager.queue, [t1.id, t2.id])

        // Accidentally replace queue with a single track -> must capture undo snapshot and offer Undo toast
        await state.playTracks([t3], startAt: 0)
        XCTAssertEqual(state.queueManager.queue, [t3.id])
        XCTAssertNotNil(state.lastReplacedQueueSnapshot)
        XCTAssertEqual(state.toast?.actionTitle, "Undo")

        // Undo restores original 2-track queue cleanly
        let restored = await state.undoLastQueueReplacement()
        XCTAssertTrue(restored)
        XCTAssertEqual(state.queueManager.queue, [t1.id, t2.id])
        XCTAssertNil(state.lastReplacedQueueSnapshot)
        state.playbackEngine.stop()
    }

    func testWaveG2MacQueueMutationUndoRedoAndSavedListeningSessions() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("QueueSessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        let t1 = Track(filePath: dir.appendingPathComponent("01.flac").path, format: .flac, durationSeconds: 210, title: "Opener", artists: ["Artist A"], album: "Record One")
        let t2 = Track(filePath: dir.appendingPathComponent("02.flac").path, format: .flac, durationSeconds: 180, title: "Middle", artists: ["Artist A"], album: "Record One")
        let t3 = Track(filePath: dir.appendingPathComponent("03.flac").path, format: .flac, durationSeconds: 240, title: "Closer", artists: ["Artist B"], album: "Record Two")
        try await state.database.upsertTracks([t1, t2, t3])
        await state.reloadTracksFromDatabase()

        // 1. Multi-step queue mutation undo & redo
        state.appendToQueue([t1, t2])
        XCTAssertEqual(state.queueTrackIDs, [t1.id, t2.id])
        XCTAssertTrue(state.canUndoQueueMutation)

        state.appendToQueue([t3])
        XCTAssertEqual(state.queueTrackIDs, [t1.id, t2.id, t3.id])

        state.removeQueueItem(at: 1)
        XCTAssertEqual(state.queueTrackIDs, [t1.id, t3.id])

        let undidRemove = await state.undoQueueMutation()
        XCTAssertTrue(undidRemove)
        XCTAssertEqual(state.queueTrackIDs, [t1.id, t2.id, t3.id])
        XCTAssertTrue(state.canRedoQueueMutation)

        let redidRemove = await state.redoQueueMutation()
        XCTAssertTrue(redidRemove)
        XCTAssertEqual(state.queueTrackIDs, [t1.id, t3.id])

        // 2. Named Listening Session save, clear, restore (paused at exact playhead), and delete
        state.playbackProgress.currentTimeSeconds = 73.5
        let savedOpt = await state.saveCurrentQueueAsSession(name: "Late Study")
        let saved = try XCTUnwrap(savedOpt)
        XCTAssertEqual(saved.name, "Late Study")
        XCTAssertEqual(saved.trackIDs, [t1.id, t3.id])
        XCTAssertEqual(state.savedListeningSessions.count, 1)

        state.clearQueue()
        XCTAssertTrue(state.queueTrackIDs.isEmpty)

        let restored = await state.restoreListeningSession(id: saved.id, autoPlay: false)
        XCTAssertTrue(restored)
        XCTAssertEqual(state.queueTrackIDs, [t1.id, t3.id])
        XCTAssertEqual(state.currentTrack?.id, t1.id)
        XCTAssertEqual(state.playbackProgress.currentTimeSeconds, 73.5, accuracy: 0.1)

        await state.deleteListeningSession(id: saved.id)
        XCTAssertTrue(state.savedListeningSessions.isEmpty)
        XCTAssertNil(state.activeListeningSessionID)
    }

    func testWaveG5ListeningRoomStagesFacesAndPreviewEntitlements() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = AppState(appDataDirectory: dir, inMemory: true)
        state.hasStudioPassEntitlement = false
        let workspace = state.studioWorkspace
        let listening = state.studioListening
        let baseline = state.preferences.effectiveStudioAppearance

        func checkPreview<T: StudioListeningRoomStyle>(
            _ key: WritableKeyPath<StudioAppearancePreferences, T>, _ value: T
        ) {
            state.listeningRoomBinding(key).wrappedValue = value
            XCTAssertEqual(state.studioAppearance[keyPath: key], value)
            XCTAssertEqual(state.studioLocked, value.isStudioPass)
            XCTAssertEqual(state.preferences.effectiveStudioAppearance[keyPath: key], baseline[keyPath: key])
            XCTAssertEqual(state.studioWorkspace, workspace)
            XCTAssertEqual(state.studioListening, listening)
            state.revertStudioPreview()
            XCTAssertEqual(state.studioAppearance, baseline)
        }

        checkPreview(\.stageStyle, .reelToReel)
        for face in StudioMeterFace.allCases { checkPreview(\.meterFace, face) }
        for printStyle in StudioLinerTreatment.allCases { checkPreview(\.linerTreatment, printStyle) }
        for typography in StudioLyricsTreatment.allCases { checkPreview(\.lyricsTreatment, typography) }

        state.hasStudioPassEntitlement = true
        state.listeningRoomBinding(\.stageStyle).wrappedValue = .reelToReel
        state.listeningRoomBinding(\.meterFace).wrappedValue = .precisionIvory
        state.listeningRoomBinding(\.linerTreatment).wrappedValue = .swissCatalogue
        state.listeningRoomBinding(\.lyricsTreatment).wrappedValue = .libretto
        XCTAssertNil(state.studioDraft)
        let saved = state.preferences.effectiveStudioAppearance
        XCTAssertEqual(saved.stageStyle, .reelToReel)
        XCTAssertEqual(saved.meterFace, .precisionIvory)
        XCTAssertEqual(saved.linerTreatment, .swissCatalogue)
        XCTAssertEqual(saved.lyricsTreatment, .libretto)

        state.hasStudioPassEntitlement = false
        XCTAssertEqual(state.studioAppearance.stageStyle, .standard)
        XCTAssertEqual(state.studioAppearance.meterFace, .standard)
        XCTAssertEqual(state.studioAppearance.linerTreatment, .standard)
        XCTAssertEqual(state.studioAppearance.lyricsTreatment, .standard)
        state.editLook { $0.artworkMatching = .subtleChromeWash }
        XCTAssertFalse(state.studioLocked)
        state.hasStudioPassEntitlement = true
        XCTAssertEqual(state.studioAppearance.meterFace, saved.meterFace)
        XCTAssertEqual(state.studioAppearance.linerTreatment, saved.linerTreatment)
        XCTAssertEqual(state.studioAppearance.lyricsTreatment, saved.lyricsTreatment)
        XCTAssertEqual(state.studioAppearance.stageStyle, saved.stageStyle)
        XCTAssertEqual(state.studioListening, listening)
        XCTAssertEqual(state.studioWorkspace, workspace)
    }

    func testWaveG4MacCollectionsFramesProfileDuplicationAndPracticeLoops() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("WaveG4Mac-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState(appDataDirectory: dir, inMemory: true)
        let baselineWorkspace = state.studioWorkspace
        let baselineLayout = state.activeLayout
        let baselineAppearance = state.studioAppearance

        // 1. Living Lookbook collection audition & revert (unentitled user -> live in-memory preview only)
        state.hasStudioPassEntitlement = false
        state.applyCollection(.afterHoursVinyl)
        XCTAssertTrue(state.studioLocked)
        XCTAssertEqual(state.studioAppearance.skin, .obsidian)
        XCTAssertEqual(state.studioAppearance.stageStyle, .vinylStage)
        XCTAssertEqual(state.studioArtworkFrame, .recordSleeve)
        XCTAssertEqual(state.studioDraft?.previewLabel, "After Hours Vinyl")
        XCTAssertNil(state.studioDraft?.name, "Collection audition must never overload imported layout Save-as-Copy name")
        XCTAssertEqual(state.studioWorkspace, baselineWorkspace, "Collection must not mutate functional workspace settings")
        XCTAssertEqual(state.activeLayout, baselineLayout)
        XCTAssertEqual(state.preferences.syncedStudioArtworkFrame, .clean, "Preview must stay strictly in memory")

        state.revertStudioPreview()
        XCTAssertNil(state.studioDraft)
        XCTAssertFalse(state.studioLocked)
        XCTAssertEqual(state.studioAppearance, baselineAppearance)
        XCTAssertEqual(state.studioArtworkFrame, .clean)

        // 2. Subtle Tint is 100% Free on Mac (never triggers Studio Pass lock)
        state.editLook { $0.artworkMatching = .subtleChromeWash }
        XCTAssertFalse(state.studioLocked)
        XCTAssertEqual(state.studioAppearance.artworkMatching, .subtleChromeWash)
        XCTAssertEqual(state.preferences.effectiveStudioAppearance.artworkMatching, .subtleChromeWash)

        // 3. Frame-only persistence & Undo works even when appearance did not change
        state.hasStudioPassEntitlement = true
        XCTAssertEqual(state.preferences.syncedStudioArtworkFrame, .clean)
        state.editArtworkFrame(.jewelCase)
        XCTAssertEqual(state.preferences.syncedStudioArtworkFrame, .jewelCase)
        XCTAssertEqual(state.studioArtworkFrame, .jewelCase)
        XCTAssertTrue(state.canUndoStudio)
        state.undoStudio()
        XCTAssertEqual(state.preferences.syncedStudioArtworkFrame, .clean)
        XCTAssertEqual(state.studioArtworkFrame, .clean)

        // Entitled collection commit persists appearance, stageStyle, and artworkFrame cleanly
        state.applyCollection(.braunArchive)
        XCTAssertNil(state.studioDraft)
        XCTAssertEqual(state.preferences.effectiveStudioAppearance.skin, .paper)
        XCTAssertEqual(state.preferences.effectiveStudioAppearance.stageStyle, .editorialSplit)
        XCTAssertEqual(state.preferences.syncedStudioArtworkFrame, .galleryKeyline)

        // 4. Platform-accurate paidFeatures(for: .macOS) & 100% Free Profile Duplication
        state.hasStudioPassEntitlement = false
        let iPhoneOnlyPaidProfile = StudioProfileDocument(
            name: "Desk Setup",
            sharedAppearance: .default,
            artworkFrame: .clean,
            widgetSkin: .standard,
            iPhoneOverride: StudioDeviceOverride(mobilePlayerSkin: .vinylTurntable)
        )
        let frameOnlyPaidProfile = StudioProfileDocument(
            name: "Silver Jewel",
            sharedAppearance: .default,
            artworkFrame: .jewelCase,
            widgetSkin: .standard
        )
        state.preferences.syncedStudioProfiles = [frameOnlyPaidProfile, iPhoneOnlyPaidProfile]

        XCTAssertTrue(iPhoneOnlyPaidProfile.paidFeatures(for: .macOS).isEmpty)
        XCTAssertTrue(frameOnlyPaidProfile.paidFeatures(for: .macOS).contains(.artworkFrame))

        // Applying profile with only a paid iPhone override commits FREE on Mac
        state.applySyncedStudioProfile(iPhoneOnlyPaidProfile)
        XCTAssertFalse(state.studioLocked)
        XCTAssertEqual(state.activeStudioProfileID, iPhoneOnlyPaidProfile.id)

        // Duplicating a paid profile is 100% FREE, preserves active selection, and does NOT activate paid cosmetics
        let dup1 = try XCTUnwrap(state.duplicateSyncedStudioProfile(id: frameOnlyPaidProfile.id))
        XCTAssertEqual(dup1.name, "Silver Jewel Copy")
        XCTAssertNotEqual(dup1.id, frameOnlyPaidProfile.id)
        XCTAssertEqual(dup1.artworkFrame, .jewelCase)
        XCTAssertEqual(state.preferences.syncedStudioProfiles.first?.id, dup1.id)
        XCTAssertEqual(state.activeStudioProfileID, iPhoneOnlyPaidProfile.id)
        XCTAssertFalse(state.studioLocked)

        let dup2 = try XCTUnwrap(state.duplicateSyncedStudioProfile(id: frameOnlyPaidProfile.id))
        XCTAssertEqual(dup2.name, "Silver Jewel Copy 2")

        // Applying frame-only paid profile while unentitled enters Live Preview and reverts cleanly
        state.applySyncedStudioProfile(frameOnlyPaidProfile)
        XCTAssertTrue(state.studioLocked)
        XCTAssertEqual(state.studioArtworkFrame, .jewelCase)
        XCTAssertEqual(state.studioDraft?.previewLabel, "Silver Jewel")
        state.revertStudioPreview()
        XCTAssertFalse(state.studioLocked)
        XCTAssertEqual(state.studioArtworkFrame, .clean)

        // 5. Named Practice Loops (100% Free): CRUD, ±0.25s nudging, invalid guard, and atomic apply
        let track = Track(
            filePath: dir.appendingPathComponent("solo.flac").path,
            format: .flac,
            durationSeconds: 180,
            title: "Archival Solo",
            artists: ["Test Quartet"],
            album: "Studio Sessions"
        )
        try await state.database.upsertTracks([track])
        state.currentTrack = track

        state.setLoopPointA(30.0)
        state.setLoopPointB(45.0)
        XCTAssertEqual(state.abLoop.pointASeconds ?? -1, 30.0, accuracy: 0.001)
        XCTAssertEqual(state.abLoop.pointBSeconds ?? -1, 45.0, accuracy: 0.001)

        XCTAssertEqual(state.nudgeLoopA(by: 0.25) ?? -1, 30.25, accuracy: 0.001)
        XCTAssertEqual(state.nudgeLoopB(by: -0.25) ?? -1, 44.75, accuracy: 0.001)

        let savedOpt = await state.saveCurrentPracticeLoop(name: nil)
        let saved = try XCTUnwrap(savedOpt)
        XCTAssertEqual(saved.name, "Loop 01")
        XCTAssertEqual(saved.startSeconds, 30.25, accuracy: 0.001)
        XCTAssertEqual(saved.endSeconds, 44.75, accuracy: 0.001)
        XCTAssertEqual(state.currentTrackPracticeLoops.count, 1)

        await state.renamePracticeLoop(id: saved.id, name: "Second chorus")
        XCTAssertEqual(state.currentTrackPracticeLoops.first?.name, "Second chorus")

        // Clear Loop removes active range while retaining saved entries
        state.clearABLoop()
        XCTAssertNil(state.abLoop.pointASeconds)
        XCTAssertNil(state.abLoop.pointBSeconds)
        XCTAssertEqual(state.currentTrackPracticeLoops.count, 1)

        // Apply saved loop atomically restores both endpoints
        let renamedLoop = try XCTUnwrap(state.currentTrackPracticeLoops.first)
        state.applyPracticeLoop(renamedLoop)
        XCTAssertEqual(state.abLoop.pointASeconds ?? -1, 30.25, accuracy: 0.001)
        XCTAssertEqual(state.abLoop.pointBSeconds ?? -1, 44.75, accuracy: 0.001)

        // Invalid nudge must never swap or violate > 0.25s threshold
        state.setLoopPointA(14.5)
        state.setLoopPointB(14.8)
        XCTAssertNil(state.nudgeLoopA(by: 0.25))
        XCTAssertNil(state.nudgeLoopB(by: -0.25))
        XCTAssertEqual(state.abLoop.pointASeconds ?? -1, 14.5, accuracy: 0.001)
        XCTAssertEqual(state.abLoop.pointBSeconds ?? -1, 14.8, accuracy: 0.001)

        await state.deletePracticeLoop(id: saved.id)
        XCTAssertTrue(state.currentTrackPracticeLoops.isEmpty)
    }

    func testSignOffBlockers2And3ScrobbleKeyScrubAndFreeDualRightPanelRestoreInBothOrders() throws {
        // Blocker 2: makeDiskSafePreferences scrubs ALL scrobble/integration secrets including lastFMAPIKey on disk DBs
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("signoff_prefs_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let diskState = AppState(appDataDirectory: tmpDir, inMemory: false)
        var secretPrefs = diskState.preferences
        secretPrefs.lastFMAPIKey = "test-api-key-123"
        secretPrefs.lastFMAPISecret = "test-api-secret-456"
        secretPrefs.lastFMSessionKey = "test-session-789"
        secretPrefs.listenBrainzToken = "lb-token-abc"
        let scrubbed = diskState.makeDiskSafePreferences(secretPrefs)
        XCTAssertTrue(scrubbed.lastFMAPIKey.isEmpty)
        XCTAssertTrue(scrubbed.lastFMAPISecret.isEmpty)
        XCTAssertTrue(scrubbed.lastFMSessionKey.isEmpty)
        XCTAssertTrue(scrubbed.listenBrainzToken.isEmpty)

        // Blocker 3: Free user hiding and reopening dual right panels restores BOTH slots in BOTH orders
        let state = AppState(appDataDirectory: tmpDir, inMemory: true)
        state.hasStudioPassEntitlement = false

        let queueFirst: [StudioRightPanelSlot] = [
            StudioRightPanelSlot(content: .upNext),
            StudioRightPanelSlot(content: .inspector)
        ]
        state.applyRightPanelSnapshot(
            mode: .queue,
            slots: queueFirst,
            splitFraction: 0.45,
            hadExplicitExtensions: true,
            previousMode: .none,
            previousSlots: [],
            previousSplit: 0.44,
            previousHadExplicitExtensions: false,
            actionName: "Queue First Dual",
            recordUndo: false
        )
        state.setRightPanelVisible(false, recordUndo: false)
        XCTAssertEqual(state.rightPanel, .none)
        state.setRightPanelVisible(true, recordUndo: false)
        XCTAssertEqual(state.activeLayout.effectiveStudioExtensions.rightPanelSlots.map(\.content), [.upNext, .inspector])

        let inspectorFirst: [StudioRightPanelSlot] = [
            StudioRightPanelSlot(content: .inspector),
            StudioRightPanelSlot(content: .meters)
        ]
        state.applyRightPanelSnapshot(
            mode: .artworkInspector,
            slots: inspectorFirst,
            splitFraction: 0.50,
            hadExplicitExtensions: true,
            previousMode: .queue,
            previousSlots: queueFirst,
            previousSplit: 0.45,
            previousHadExplicitExtensions: true,
            actionName: "Inspector First Dual",
            recordUndo: false
        )
        state.setRightPanelVisible(false, recordUndo: false)
        state.setRightPanelVisible(true, recordUndo: false)
        XCTAssertEqual(state.activeLayout.effectiveStudioExtensions.rightPanelSlots.map(\.content), [.inspector, .meters])

        // Round 2 Blocker 5: Docking-only free change during a Studio Pass preview appears in summary & survives Keep Free Changes
        state.editLook { $0.skin = .obsidian } // Paid preview
        XCTAssertTrue(state.studioLocked)
        XCTAssertTrue(state.freeStudioChangesSummary.isEmpty)
        state.listeningBinding(\.miniPlayerDock).wrappedValue = .topEdge
        XCTAssertTrue(state.studioLocked)
        XCTAssertTrue(state.freeStudioChangesSummary.contains { $0.contains("Top Edge") }, "Docking edit must appear in Keep Free Changes summary")
        state.keepFreeStudioChanges()
        XCTAssertNil(state.studioPreviewPatch)
        XCTAssertEqual(state.studioAppearance.skin, .studio, "Paid preview skin must be discarded")
        XCTAssertEqual(state.studioListening.miniPlayerDock, .topEdge, "Free docking edit must be committed by Keep Free Changes")
    }

    func testSignOffRound2BootstrapCredentialMigrationFailureAndInMemorySwitchScrubbing() async throws {
        // 1. Bootstrap when Keychain ALREADY holds credentials still scrubs legacy SQLite plaintext
        let dirExistingKC = FileManager.default.temporaryDirectory.appendingPathComponent("sk-kc-existing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dirExistingKC, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dirExistingKC) }

        let seedDB1 = try LibraryDatabase(url: dirExistingKC.appendingPathComponent("library.sqlite"))
        var legacyPrefs1 = AppPreferences()
        legacyPrefs1.hasMigratedBuiltInInspectorDefaults = false
        legacyPrefs1.lastFMAPIKey = "stale-sqlite-api"
        legacyPrefs1.lastFMSessionKey = "stale-sqlite-session"
        legacyPrefs1.listenBrainzToken = "stale-sqlite-lb"
        try await seedDB1.savePreferences(legacyPrefs1)
        await seedDB1.close()

        var mockKC1: [String: String] = [
            AppState.CredentialKey.lastFMAPIKey: "kc-api",
            AppState.CredentialKey.lastFMSessionKey: "kc-session",
            AppState.CredentialKey.listenBrainzToken: "kc-lb"
        ]
        let state1 = AppState(appDataDirectory: dirExistingKC, inMemory: false)
        state1.credentialStore = .init(
            load: { mockKC1[$0] },
            save: { mockKC1[$0] = $1 },
            delete: { mockKC1.removeValue(forKey: $0) }
        )
        await state1.bootstrap()
        XCTAssertEqual(state1.preferences.lastFMAPIKey, "kc-api")
        XCTAssertEqual(state1.preferences.lastFMSessionKey, "kc-session")
        XCTAssertEqual(state1.preferences.listenBrainzToken, "kc-lb")
        let persisted1 = try await state1.database.fetchPreferences()
        XCTAssertTrue(persisted1.lastFMAPIKey.isEmpty, "Plaintext lastFMAPIKey must be scrubbed even when Keychain already held it")
        XCTAssertTrue(persisted1.lastFMSessionKey.isEmpty)
        XCTAssertTrue(persisted1.listenBrainzToken.isEmpty)
        await state1.database.close()

        // 2. Bootstrap when Keychain save fails preserves unmigrated secret in SQLite while scrubbing succeeded keys
        let dirFailedKC = FileManager.default.temporaryDirectory.appendingPathComponent("sk-kc-fail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dirFailedKC, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dirFailedKC) }

        let seedDB2 = try LibraryDatabase(url: dirFailedKC.appendingPathComponent("library.sqlite"))
        var legacyPrefs2 = AppPreferences()
        legacyPrefs2.hasMigratedBuiltInInspectorDefaults = false
        legacyPrefs2.lastFMAPIKey = "must-not-lose-api"
        legacyPrefs2.listenBrainzToken = "migrates-ok-lb"
        try await seedDB2.savePreferences(legacyPrefs2)
        await seedDB2.close()

        struct MockKCError: Error {}
        var mockKC2: [String: String] = [:]
        let state2 = AppState(appDataDirectory: dirFailedKC, inMemory: false)
        state2.credentialStore = .init(
            load: { mockKC2[$0] },
            save: { key, val in
                if key == AppState.CredentialKey.lastFMAPIKey { throw MockKCError() }
                mockKC2[key] = val
            },
            delete: { mockKC2.removeValue(forKey: $0) }
        )
        await state2.bootstrap()
        let persisted2 = try await state2.database.fetchPreferences()
        XCTAssertEqual(persisted2.lastFMAPIKey, "must-not-lose-api", "Failed Keychain migration must NOT wipe the only copy in SQLite")
        XCTAssertTrue(persisted2.listenBrainzToken.isEmpty, "Successfully migrated token must be scrubbed from SQLite")
        XCTAssertEqual(mockKC2[AppState.CredentialKey.listenBrainzToken], "migrates-ok-lb")

        // Round 3 Regression A: Newly entered credential whose Keychain save fails MUST NOT be written in plaintext to SQLite
        state2.credentialStore = .init(
            load: { mockKC2[$0] },
            save: { _, _ in throw MockKCError() },
            delete: { mockKC2.removeValue(forKey: $0) }
        )
        state2.preferences.lastFMSessionKey = "brand-new-secret-must-not-hit-sqlite"
        state2.preferences.lastFMAPIKey = "rotated-new-api-must-not-hit-sqlite"
        state2.savePreferences()
        await state2.waitForPendingSavesForTesting()
        let afterNewSaveFailure = try await state2.database.fetchPreferences()
        XCTAssertTrue(afterNewSaveFailure.lastFMSessionKey.isEmpty, "Failed Keychain save for new credential must NEVER persist plaintext to SQLite")
        XCTAssertEqual(afterNewSaveFailure.lastFMAPIKey, "must-not-lose-api", "Only the original legacy SQLite value may remain preserved, never a newly edited value")

        // Round 3 Regression B: Switching from a library with failed legacy migration clears unmigrated state so post-switch saves on destination DB stay scrubbed
        let destAfterFailDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-dest-after-fail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: destAfterFailDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: destAfterFailDir) }
        let destAfterFailSeed = try LibraryDatabase(url: destAfterFailDir.appendingPathComponent("library.sqlite"))
        await destAfterFailSeed.close()

        let switchAfterFail = await state2.switchLibrary(
            to: LibraryCatalogEntry(name: "Clean Dest", directoryPath: destAfterFailDir.path),
            stopActivePlayback: true,
            discardUnsavedEdits: true
        )
        XCTAssertTrue(switchAfterFail.succeeded, switchAfterFail.errorMessage ?? "switch after failed migration failed")
        XCTAssertTrue(state2.unmigratedLegacyCredentials.isEmpty, "Switching libraries must clear unmigrated legacy credential state")
        state2.savePreferences()
        await state2.waitForPendingSavesForTesting()
        let destPostSave = try await state2.database.fetchPreferences()
        XCTAssertTrue(destPostSave.lastFMAPIKey.isEmpty, "Post-switch save on destination library must NEVER reintroduce plaintext secrets")
        XCTAssertTrue(destPostSave.lastFMSessionKey.isEmpty)
        XCTAssertTrue(destPostSave.listenBrainzToken.isEmpty)

        // Verify source library A STILL retains its unmigrated legacy secret on disk after switching away to B
        let sourceCheckDB = try LibraryDatabase(url: dirFailedKC.appendingPathComponent("library.sqlite"))
        let sourcePreservedAfterSwitchOut = try await sourceCheckDB.fetchPreferences()
        await sourceCheckDB.close()
        XCTAssertEqual(sourcePreservedAfterSwitchOut.lastFMAPIKey, "must-not-lose-api", "Source library A must retain its unmigrated secret after switching away")

        // Round-trip B -> A while Keychain still fails MUST preserve A's unmigrated legacy value on disk & in state
        let switchBackToA = await state2.switchLibrary(
            to: LibraryCatalogEntry(name: "Source A", directoryPath: dirFailedKC.path),
            stopActivePlayback: true,
            discardUnsavedEdits: true
        )
        XCTAssertTrue(switchBackToA.succeeded, switchBackToA.errorMessage ?? "switch back to A failed")
        XCTAssertEqual(state2.unmigratedLegacyCredentials[AppState.CredentialKey.lastFMAPIKey], "must-not-lose-api")
        let roundTripAPrefs = try await state2.database.fetchPreferences()
        XCTAssertEqual(roundTripAPrefs.lastFMAPIKey, "must-not-lose-api", "A -> B -> A round trip must not wipe A's preserved legacy credential")
        await state2.database.close()

        // Fresh relaunch on clean library B, then switch into A while Keychain still fails -> loads A's legacy credential into RAM & keeps it intact
        let freshOnB = AppState(appDataDirectory: destAfterFailDir, inMemory: false)
        freshOnB.credentialStore = .init(
            load: { mockKC2[$0] },
            save: { _, _ in throw MockKCError() },
            delete: { mockKC2.removeValue(forKey: $0) }
        )
        await freshOnB.bootstrap()
        XCTAssertTrue(freshOnB.preferences.lastFMAPIKey.isEmpty)
        let relaunchSwitchToA = await freshOnB.switchLibrary(
            to: LibraryCatalogEntry(name: "Source A", directoryPath: dirFailedKC.path),
            stopActivePlayback: true,
            discardUnsavedEdits: true
        )
        XCTAssertTrue(relaunchSwitchToA.succeeded, relaunchSwitchToA.errorMessage ?? "relaunch switch B -> A failed")
        XCTAssertEqual(freshOnB.preferences.lastFMAPIKey, "must-not-lose-api", "Switching from clean B into legacy A must load A's unmigrated secret into RAM")
        XCTAssertEqual(freshOnB.unmigratedLegacyCredentials[AppState.CredentialKey.lastFMAPIKey], "must-not-lose-api")
        let persistedAfterRelaunchSwitch = try await freshOnB.database.fetchPreferences()
        XCTAssertEqual(persistedAfterRelaunchSwitch.lastFMAPIKey, "must-not-lose-api")
        await freshOnB.database.close()

        // 3. Switching from an in-memory library with credentials to an on-disk library never writes plaintext secrets to disk
        let memDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-mem-src-\(UUID().uuidString)")
        let diskDestDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-disk-dest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: memDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: diskDestDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: memDir)
            try? FileManager.default.removeItem(at: diskDestDir)
        }

        let destSeedDB = try LibraryDatabase(url: diskDestDir.appendingPathComponent("library.sqlite"))
        await destSeedDB.close()

        let memState = AppState(appDataDirectory: memDir, inMemory: true)
        memState.credentialStore = .init(load: { _ in nil }, save: { _, _ in }, delete: { _ in })
        memState.preferences.lastFMAPIKey = "mem-secret-api"
        memState.preferences.lastFMSessionKey = "mem-secret-session"
        memState.preferences.listenBrainzToken = "mem-secret-lb"
        let destEntry = LibraryCatalogEntry(name: "On-Disk Dest", directoryPath: diskDestDir.path)
        let outcome = await memState.switchLibrary(to: destEntry, stopActivePlayback: true, discardUnsavedEdits: true)
        XCTAssertTrue(outcome.succeeded, outcome.errorMessage ?? "switchLibrary failed")
        let diskPersisted = try await memState.database.fetchPreferences()
        XCTAssertTrue(diskPersisted.lastFMAPIKey.isEmpty, "In-memory to disk switch must scrub lastFMAPIKey before writing SQLite")
        XCTAssertTrue(diskPersisted.lastFMSessionKey.isEmpty)
        XCTAssertTrue(diskPersisted.listenBrainzToken.isEmpty)

        // 4. Astra Minor 1 regression: Failed switch to a destination DB containing legacy credentials MUST NOT write to Keychain
        let failedSwitchDestDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-failed-switch-dest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: failedSwitchDestDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: failedSwitchDestDir) }
        let seededFailDB = try LibraryDatabase(url: failedSwitchDestDir.appendingPathComponent("library.sqlite"))
        var seededFailPrefs = AppPreferences()
        seededFailPrefs.lastFMAPIKey = "dest-only-legacy-secret"
        try await seededFailDB.savePreferences(seededFailPrefs)
        await seededFailDB.close()

        var failedSwitchKC: [String: String] = [:]
        memState.credentialStore = .init(
            load: { failedSwitchKC[$0] },
            save: { failedSwitchKC[$0] = $1 },
            delete: { failedSwitchKC.removeValue(forKey: $0) }
        )
        memState.onBeforeSwitchTeardownForTesting = { [weak memState] in
            memState?.isScanning = true // triggers postTeardownActiveOps guard -> switch rolls back!
        }
        let failedOutcome = await memState.switchLibrary(
            to: LibraryCatalogEntry(name: "Aborted Dest", directoryPath: failedSwitchDestDir.path),
            stopActivePlayback: true,
            discardUnsavedEdits: true
        )
        memState.onBeforeSwitchTeardownForTesting = nil
        memState.isScanning = false
        XCTAssertFalse(failedOutcome.succeeded, "Switch should abort when an active operation starts before commit")
        XCTAssertTrue(failedSwitchKC.isEmpty, "Failed library switch must NEVER write destination legacy credentials into global Keychain")

        // 4b. Astra Round 2 Blocker 1 regression: Successful switch with conflicting stale destination SQLite & newer Keychain
        // MUST preserve Keychain precedence, scrub SQLite, and keep newer Keychain intact across subsequent savePreferences().
        var conflictKC: [String: String] = [
            AppState.CredentialKey.lastFMAPIKey: "newer-keychain-api"
        ]
        memState.credentialStore = .init(
            load: { conflictKC[$0] },
            save: { conflictKC[$0] = $1 },
            delete: { conflictKC.removeValue(forKey: $0) }
        )
        memState.preferences.lastFMAPIKey = "" // Simulate clean RAM before switch so premature SQLite merge would have won
        let conflictOutcome = await memState.switchLibrary(
            to: LibraryCatalogEntry(name: "Conflict Dest", directoryPath: failedSwitchDestDir.path),
            stopActivePlayback: true,
            discardUnsavedEdits: true
        )
        XCTAssertTrue(conflictOutcome.succeeded, conflictOutcome.errorMessage ?? "conflict switch failed")
        XCTAssertEqual(memState.preferences.lastFMAPIKey, "newer-keychain-api", "Authoritative Keychain credential must beat stale destination SQLite value")
        let scrubbedConflictDB = try await memState.database.fetchPreferences()
        XCTAssertTrue(scrubbedConflictDB.lastFMAPIKey.isEmpty, "Stale destination SQLite credential must be scrubbed after successful switch")
        memState.savePreferences()
        await memState.waitForPendingSavesForTesting()
        XCTAssertEqual(conflictKC[AppState.CredentialKey.lastFMAPIKey], "newer-keychain-api", "Post-switch savePreferences() must never overwrite newer Keychain with stale SQLite value")

        // 5. Astra M4, H1 upgrade rotation & H3 shutdown/timeout regressions
        memState.hasStudioPassEntitlement = false
        memState.editLook(previewLabel: LiveSpectrogramPalette.thermalMastering.displayName) {
            $0.spectrogramPalette = .thermalMastering
        }
        XCTAssertTrue(memState.studioLocked, "Selecting Thermal Mastering while unentitled must enter Studio Pass live preview")
        XCTAssertEqual(memState.studioAppearance.spectrogramPalette, .thermalMastering)
        memState.revertStudioPreview()
        XCTAssertEqual(memState.studioAppearance.spectrogramPalette, .analyticalMonochrome)

        // Blocker 2: Legacy single-token installation (control token present, display token absent) rotates BOTH credentials once.
        let suiteName = "audio.sonokeep.tests.remote-upgrade"
        let isolatedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }
        isolatedDefaults.set("LEGC-CONT-ROL1", forKey: MacRemoteControlCoordinator.tokenDefaultsKey)
        var remoteTokenKC: [String: String] = [:]
        let remoteTokenStore = AppState.CredentialStoreBridge(
            load: { remoteTokenKC[$0] },
            save: { remoteTokenKC[$0] = $1 },
            delete: { remoteTokenKC.removeValue(forKey: $0) }
        )
        let upgradedCoord = MacRemoteControlCoordinator(userDefaults: isolatedDefaults, credentialStore: remoteTokenStore)
        upgradedCoord.loadTokensIfNeeded()
        XCTAssertNil(isolatedDefaults.string(forKey: MacRemoteControlCoordinator.tokenDefaultsKey), "The plaintext copy must be removed once the Keychain has the token")
        XCTAssertEqual(remoteTokenKC[MacRemoteControlCoordinator.tokenDefaultsKey], upgradedCoord.activeToken)
        XCTAssertNotEqual(upgradedCoord.activeToken, "LEGC-CONT-ROL1", "Upgrading from legacy single-token mode must rotate control token to revoke old display URLs")
        XCTAssertFalse(upgradedCoord.activeDisplayToken.isEmpty)
        XCTAssertNotEqual(upgradedCoord.activeDisplayToken, upgradedCoord.activeToken)
        XCTAssertNotEqual(upgradedCoord.activeDisplayToken, "LEGC-CONT-ROL1")
        // Second launch with both tokens persisted must preserve both without re-rotating.
        let relaunchedCoord = MacRemoteControlCoordinator(userDefaults: isolatedDefaults, credentialStore: remoteTokenStore)
        relaunchedCoord.loadTokensIfNeeded()
        XCTAssertEqual(relaunchedCoord.activeToken, upgradedCoord.activeToken)
        XCTAssertEqual(relaunchedCoord.activeDisplayToken, upgradedCoord.activeDisplayToken)

        // Blocker 4: Real inactivity expiration, stop() cleanup, and stale-generation callback rejection
        _ = try await upgradedCoord.start(appState: memState, port: 0)
        let gen1 = upgradedCoord.currentServerGeneration
        XCTAssertFalse(memState.playbackEngine.telemetryTap.distributor.isRunning)
        upgradedCoord.noteDisplayActivity(for: memState, generation: gen1, idleTimeoutNanoseconds: 60_000_000)
        XCTAssertTrue(memState.playbackEngine.telemetryTap.distributor.isRunning, "Authenticated display activity must start standalone telemetry observer")
        await eventually { !memState.playbackEngine.telemetryTap.distributor.isRunning }
        XCTAssertFalse(memState.playbackEngine.telemetryTap.distributor.isRunning, "Inactivity timer expiration must automatically stop telemetry observer")

        upgradedCoord.noteDisplayActivity(for: memState, generation: gen1, idleTimeoutNanoseconds: 60_000_000_000)
        XCTAssertTrue(memState.playbackEngine.telemetryTap.distributor.isRunning)
        upgradedCoord.stop()
        XCTAssertFalse(memState.playbackEngine.telemetryTap.distributor.isRunning, "stop() must release standalone telemetry observer immediately")

        // Late callback from stopped server generation must NEVER reactivate telemetry
        upgradedCoord.noteDisplayActivity(for: memState, generation: gen1, idleTimeoutNanoseconds: 60_000_000_000)
        XCTAssertFalse(memState.playbackEngine.telemetryTap.distributor.isRunning, "Stale callback after stop() must not reactivate telemetry")

        // Even after restarting on a new generation, a late callback carrying gen1 must still be rejected
        _ = try await upgradedCoord.start(appState: memState, port: 0)
        XCTAssertNotEqual(upgradedCoord.currentServerGeneration, gen1)
        upgradedCoord.noteDisplayActivity(for: memState, generation: gen1, idleTimeoutNanoseconds: 60_000_000_000)
        XCTAssertFalse(memState.playbackEngine.telemetryTap.distributor.isRunning, "Stale callback from previous generation must be rejected after restart")
        upgradedCoord.stop()

        // Round 3 Blocker 1: Calling stop() while start() is suspended awaiting listener binding must stop the superseded listener and never publish running state
        upgradedCoord.onAfterServerStartAwaitForTesting = { [weak upgradedCoord] in
            upgradedCoord?.stop()
        }
        do {
            _ = try await upgradedCoord.start(appState: memState, port: 0)
            XCTFail("start() superseded by stop() during bind await must throw CancellationError")
        } catch is CancellationError {
            // Expected cancellation when stop() superseded startup
        }
        upgradedCoord.onAfterServerStartAwaitForTesting = nil

        // A taken port is explained instead of leaving the switch off without a word.
        let takenPort = try await upgradedCoord.start(appState: memState, port: 0)
        let second = MacRemoteControlCoordinator(userDefaults: isolatedDefaults, credentialStore: remoteTokenStore)
        do {
            _ = try await second.start(appState: memState, port: takenPort)
            XCTFail("Two servers cannot share a port")
        } catch {}
        XCTAssertFalse(second.isRunning)
        XCTAssertEqual(second.lastError?.contains("already used by another app"), true, second.lastError ?? "no message")
        upgradedCoord.stop()

        // The phone finds songs even when a large library stays in the database.
        try await memState.database.upsertTracks([Track(filePath: "/Music/blue.flac", title: "Blue in Green", artists: ["Miles Davis"])])
        let found = await MacRemoteControlCoordinator.searchResults(for: "blue", in: [], database: memState.database)
        XCTAssertEqual(found.map(\.title), ["Blue in Green"])
        XCTAssertFalse(upgradedCoord.isRunning, "Superseded startup must never publish isRunning = true after stop()")
        XCTAssertEqual(upgradedCoord.activePort, 0)
        XCTAssertFalse(memState.playbackEngine.telemetryTap.distributor.isRunning)
        await memState.database.close()
    }

    @MainActor
    func testMacAppIconRendererAndStudioPreviewFlow() async throws {
        // Every bespoke macOS squircle icon renders valid Retina images at Dock and thumbnail sizes
        for icon in AlternateAppIcon.allCases {
            let thumb = MacAppIconRenderer.thumbnail(for: icon)
            XCTAssertGreaterThan(thumb.size.width, 0)
            XCTAssertGreaterThan(thumb.size.height, 0)
            let full = MacAppIconRenderer.renderMacSquircleIcon(for: icon, pixelSize: 256)
            XCTAssertNotNil(full.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }

        // Unentitled Studio preview of an alternate Mac app icon enters preview mode and reverts cleanly
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-mac-icon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let memState = AppState(appDataDirectory: tmpDir, inMemory: true)
        memState.hasStudioPassEntitlement = false
        XCTAssertEqual(memState.studioAppearance.appIcon, .standard)

        memState.editLook(previewLabel: AlternateAppIcon.reelToReel.displayName) {
            $0.appIcon = .reelToReel
        }
        XCTAssertTrue(memState.studioLocked)
        XCTAssertEqual(memState.studioAppearance.appIcon, .reelToReel)

        memState.revertStudioPreview()
        XCTAssertFalse(memState.studioLocked)
        XCTAssertEqual(memState.studioAppearance.appIcon, .standard)

        // Entitled users commit alternate icons directly
        memState.hasStudioPassEntitlement = true
        memState.editLook(previewLabel: AlternateAppIcon.braunDial.displayName) {
            $0.appIcon = .braunDial
        }
        XCTAssertFalse(memState.studioLocked)
        XCTAssertEqual(memState.studioAppearance.appIcon, .braunDial)
        XCTAssertEqual(memState.preferences.effectiveStudioAppearance.appIcon, .braunDial)
        await memState.database.close()
    }

    @MainActor
    func testEqualizerMasterToggleLatencyAndMiniPlayerWindowBoundsClamping() async throws {
        // 1. Equalizer master toggle must be instant (<50ms for 20 flips, zero synchronous CoreAudio/Carbon stalls)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-eq-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let state = AppState(appDataDirectory: tmpDir, inMemory: true)

        // Seed lastAppliedEnginePreferences once so toggles measure steady-state interactive responsiveness
        await state.applyPreferencesToEngines()

        var configChangeCount = 0
        let priorCallback = state.playbackEngine.equalizer.onConfigurationChanged
        state.playbackEngine.equalizer.onConfigurationChanged = {
            configChangeCount += 1
            priorCallback?()
        }

        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<20 {
            let target = (i % 2 == 0)
            state.setEqualizerMasterEnabled(target)
            XCTAssertEqual(state.isEQEnabled, target)
            XCTAssertEqual(state.playbackEngine.equalizer.isEnabled, target)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        XCTAssertLessThan(elapsedMs, timeLimit(150), "20 Equalizer master toggles took \(elapsedMs) ms (expected instant main-thread path)")
        XCTAssertLessThanOrEqual(configChangeCount, 20, "Each Equalizer master toggle must emit at most 1 EqualizerDSP rebuild (got \(configChangeCount))")

        // 2. Mini Player controller must strictly clamp tiny crushed & oversized drag resizes
        let controller = FloatingMiniPlayerController(appState: state)
        let panel = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 280, height: 304),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let minFrame = panel.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: 280, height: 304))).size
        let crushed = controller.windowWillResize(panel, to: NSSize(width: 70, height: 40))
        XCTAssertEqual(crushed.width, minFrame.width, accuracy: 0.5)
        XCTAssertEqual(crushed.height, minFrame.height, accuracy: 0.5)
        let stretched = controller.windowWillResize(panel, to: NSSize(width: 600, height: 700))
        XCTAssertEqual(stretched.width, minFrame.width, accuracy: 0.5)
        XCTAssertEqual(stretched.height, minFrame.height, accuracy: 0.5)

        await state.database.close()
    }

    @MainActor
    func testRatingCellDeselectionClearsHollowStarsAndProtectedOutputBypassesHeadphoneAndCrossfeed() async throws {
        // 1. StarRatingCellView must clear hollow stars immediately on deselection & never leave ghost stars
        let rowView = NSTableRowView(frame: NSRect(x: 0, y: 0, width: 400, height: 24))
        let cell = StarRatingCellView(frame: NSRect(x: 0, y: 0, width: 90, height: 24))
        rowView.addSubview(cell)
        rowView.isSelected = true
        cell.configure(rating: 0, isOffline: false, palette: SKTokens.palette(for: .braunGraphite))
        XCTAssertTrue(cell.starButtons.allSatisfy { !$0.isHidden }, "Single selected unrated row shows hollow star affordance")

        // Simulate deselecting under a Studio skin where interiorBackgroundStyle stays .normal
        rowView.isSelected = false
        cell.refreshSelectionAppearance()
        XCTAssertTrue(cell.starButtons.allSatisfy { $0.isHidden }, "Deselected unrated row must immediately hide all hollow stars")

        // Verify empty stars stay attached to stackView so hover-to-rate hit testing works on unselected rows
        if let stack = cell.starButtons.first?.superview as? NSStackView {
            XCTAssertFalse(stack.detachesHiddenViews, "StarRatingCellView stackView must not detach hidden star buttons")
        }

        // 2. Protected Output bypass must silence EqualizerDSP (including HeadphoneProfile) and CrossfeedDSP
        let eq = EqualizerDSP(sampleRate: 48_000)
        eq.isEnabled = true
        eq.preampDb = 3.0
        eq.headphoneProfile = HeadphoneProfile.builtIns.first
        XCTAssertTrue(eq.isEffectivelyActive)
        eq.setProtectedOutputBypass(true)
        XCTAssertFalse(eq.isEffectivelyActive, "Protected Output bypass must disable EQ and Headphone Profile processing")
        eq.setProtectedOutputBypass(false)
        XCTAssertTrue(eq.isEffectivelyActive, "Clearing Protected Output bypass must restore saved EQ and Headphone Profile")

        let cf = CrossfeedDSP(preset: .default, sampleRate: 48_000)
        XCTAssertTrue(cf.isActive)
        cf.setProtectedOutputBypass(true)
        XCTAssertFalse(cf.isActive, "Protected Output bypass must silence BS2B Crossfeed")
        cf.setProtectedOutputBypass(false)
        XCTAssertTrue(cf.isActive)

        // 3. Unrelated preference saves must not overwrite active Auto-EQ / custom EQ state
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sk-dsp-audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let state = AppState(appDataDirectory: tmpDir, inMemory: true)
        await state.applyPreferencesToEngines()
        state.setEqualizerMasterEnabled(true)
        let customPreset = EQPreset(
            id: "custom-audit-test",
            name: "Audit Warmth",
            preampDb: -1.5,
            graphicGainsDb: [3, 2, 1, 0, 0, 0, 0, 0, 1, 2],
            parametricBands: [],
            isBuiltIn: false
        )
        state.saveEQPreset(customPreset)
        XCTAssertTrue(state.playbackEngine.equalizer.isEnabled)
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb.first, 3.0)

        // Change unrelated preference (Crossfeed) and re-run applyPreferencesToEngines()
        state.preferences.crossfeedPreset = .cmoy
        await state.applyPreferencesToEngines()
        XCTAssertTrue(state.playbackEngine.equalizer.isEnabled, "Unrelated Crossfeed change must not turn off EQ")
        XCTAssertEqual(state.playbackEngine.equalizer.graphicGainsDb.first, 3.0, "Unrelated Crossfeed change must not overwrite custom EQ gains")

        // 4. 48k-family DSD rate labels must report DSD64 / DSD128 rather than DSD69 / DSD139
        var dsdTrack = Track(
            id: UUID(),
            filePath: "/tmp/test-48k.dsf",
            format: .dsf,
            sampleRate: 3_072_000,
            bitDepth: 1,
            channels: 2,
            isLossless: true,
            title: "48k DSD"
        )
        let dsdPath = SignalPathBuilder.build(context: SignalPathContext(track: dsdTrack, outputSampleRate: 176_400))
        XCTAssertTrue(dsdPath.sourceSummary.hasPrefix("DSD64 "), "Expected DSD64 for 3.072 MHz 48k-family DSD, got \(dsdPath.sourceSummary)")
        dsdTrack.sampleRate = 6_144_000
        let dsd128Path = SignalPathBuilder.build(context: SignalPathContext(track: dsdTrack, outputSampleRate: 176_400))
        XCTAssertTrue(dsd128Path.sourceSummary.hasPrefix("DSD128 "), "Expected DSD128 for 6.144 MHz 48k-family DSD, got \(dsd128Path.sourceSummary)")

        await state.database.close()
    }
}

import AppKit
import SonoKeepTestSupport
import XCTest
@testable import SonoKeepCore
@testable import SonoKeepUI

@MainActor
final class NativeCraftAndPortableSetupTests: XCTestCase {

    func testDockIconRendererDrawsCrispPlayingAndPausedBadges() {
        let base = NSImage(size: NSSize(width: 128, height: 128))
        base.lockFocus()
        NSColor.darkGray.setFill()
        NSRect(origin: .zero, size: base.size).fill()
        base.unlockFocus()

        let playing = DockTileProgressController.renderBadgedIcon(
            baseIcon: base,
            progress: 0.62,
            isPlaying: true,
            accentNSColor: .systemBlue
        )
        XCTAssertEqual(playing.size.width, 256)
        XCTAssertEqual(playing.size.height, 256)
        XCTAssertNotNil(playing.tiffRepresentation)

        let paused = DockTileProgressController.renderBadgedIcon(
            baseIcon: base,
            progress: 0.25,
            isPlaying: false,
            accentNSColor: .systemOrange
        )
        XCTAssertEqual(paused.size.width, 256)
        XCTAssertNotNil(paused.tiffRepresentation)
    }

    func testQuickPeekHUDClampsToScreenEdges() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = QuickPeekHUDController.panelSize

        // Top-right corner must stay inside screen bounds
        let topRight = QuickPeekHUDController.clampedOrigin(near: NSPoint(x: 1438, y: 895), panelSize: size, in: screen)
        XCTAssertLessThanOrEqual(topRight.x + size.width, screen.maxX - 14 + 1)
        XCTAssertLessThanOrEqual(topRight.y + size.height, screen.maxY - 14 + 1)
        XCTAssertGreaterThanOrEqual(topRight.x, screen.minX + 14)

        // Bottom-left corner must stay inside screen bounds
        let bottomLeft = QuickPeekHUDController.clampedOrigin(near: NSPoint(x: 2, y: 2), panelSize: size, in: screen)
        XCTAssertGreaterThanOrEqual(bottomLeft.x, screen.minX + 14)
        XCTAssertGreaterThanOrEqual(bottomLeft.y, screen.minY + 14)
    }

    func testCalmStandardVsStudioPowerWorkspaceToggle() {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        XCTAssertEqual(state.preferences.workspaceComplexityMode, .studio)

        state.applyWorkspaceComplexityMode(.standard)
        XCTAssertEqual(state.preferences.workspaceComplexityMode, .standard)
        XCTAssertTrue(state.preferences.sidebarConfig.hiddenSections.contains(.tools))
        XCTAssertTrue(state.preferences.sidebarConfig.hiddenSections.contains(.browse))
        XCTAssertTrue(state.preferences.sidebarConfig.hiddenSections.contains(.smartPlaylists))
        XCTAssertFalse(state.showColumnBrowser)
        XCTAssertFalse(state.showInspector)

        state.toggleWorkspaceComplexityMode()
        XCTAssertEqual(state.preferences.workspaceComplexityMode, .studio)
        XCTAssertFalse(state.preferences.sidebarConfig.hiddenSections.contains(.tools))
        XCTAssertFalse(state.preferences.sidebarConfig.hiddenSections.contains(.browse))
        XCTAssertFalse(state.preferences.sidebarConfig.hiddenSections.contains(.smartPlaylists))
    }

    func testPortableSetupRoundTripExcludesSecretsAndRestoresWorkstation() async throws {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent("sk-setup-a-\(UUID().uuidString)")
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent("sk-setup-b-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }
        let source = AppState(appDataDirectory: dirA, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await source.ensureBootstrapped()
        source.preferences.lastFMAPIKey = "SECRET-API-KEY-DO-NOT-EXPORT"
        source.preferences.listenBrainzToken = "SECRET-LB-TOKEN-DO-NOT-EXPORT"
        source.preferences.discogsPersonalToken = "SECRET-DISCOGS-TOKEN"
        source.preferences.workspaceComplexityMode = .standard
        source.preferences.dockProgressBadgeEnabled = false
        source.preferences.quickPeekHUDEnabled = false
        source.preferences.pauseOnOutputDeviceDisconnect = false

        let customSP = SmartPlaylist(name: "Late Night Hi-Res")
        try await source.database.upsertSmartPlaylist(customSP)
        source.smartPlaylists = try await source.database.fetchSmartPlaylists()

        let exportedData = try source.exportPortableSetupData(themeName: "Midnight Desk")
        let exportedText = String(decoding: exportedData, as: UTF8.self)
        XCTAssertFalse(exportedText.contains("SECRET-API-KEY"))
        XCTAssertFalse(exportedText.contains("SECRET-LB-TOKEN"))
        XCTAssertFalse(exportedText.contains("SECRET-DISCOGS-TOKEN"))

        let target = AppState(appDataDirectory: dirB, inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await target.ensureBootstrapped()
        let summary = try await target.importPortableSetupData(exportedData)
        XCTAssertGreaterThanOrEqual(summary.layoutsImported, 1)
        XCTAssertTrue(target.smartPlaylists.contains(where: { $0.name == "Late Night Hi-Res" }))
        XCTAssertEqual(target.preferences.workspaceComplexityMode, .standard)
        XCTAssertFalse(target.preferences.dockProgressBadgeEnabled)
        XCTAssertFalse(target.preferences.quickPeekHUDEnabled)
        XCTAssertFalse(target.preferences.pauseOnOutputDeviceDisconnect)
    }

    func testShareableSkinBundleRoundTripAndSizeLimitRejection() throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        let data = try state.exportShareableSkinData(
            name: "Warm Vinyl Desk",
            author: "SonoKeep Community",
            description: "High-contrast warm paper theme for late-night listening."
        )
        let imported = try state.importShareableSkinData(data)
        XCTAssertEqual(imported.theme.name, "Warm Vinyl Desk")
        XCTAssertEqual(imported.author, "SonoKeep Community")

        // Oversized untrusted payload must be rejected before JSON decoding
        let oversized = Data(repeating: 0x20, count: ShareableSkinBundle.maxBytes + 64)
        XCTAssertThrowsError(try ShareableSkinBundle.decodeJSON(oversized))
    }

    /// The folders of playlists are not in the file. The database refused such a playlist, and with it the rest of the setup.
    func testASetupWithASmartPlaylistInAFolderOpensOnAnotherMac() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        var setup = state.exportPortableSetupBundle()
        setup.smartPlaylists = [SmartPlaylist(name: "From a folder", folderID: UUID(), rootGroup: SmartRuleGroup(children: [
            .predicate(SmartRulePredicate(field: .isLoved, op: .isTrue))
        ]))]
        setup.dockProgressBadgeEnabled.toggle()
        let summary = try await state.importPortableSetupData(setup.encodeJSON())
        XCTAssertEqual(summary.smartPlaylistsImported, 1)
        XCTAssertEqual(state.smartPlaylists.first { $0.name == "From a folder" }?.rootGroup, setup.smartPlaylists[0].rootGroup)
        XCTAssertEqual(state.preferences.dockProgressBadgeEnabled, setup.dockProgressBadgeEnabled)
    }

    func testASmartPlaylistGoesBackIntoItsFolderWithUndo() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()
        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        let folder = PlaylistFolder(name: "Mixes")
        try await state.database.upsertPlaylistFolder(folder)
        try await state.database.upsertSmartPlaylist(SmartPlaylist(name: "Best", folderID: folder.id))
        state.playlistFolders = [folder]
        state.smartPlaylists = try await state.database.fetchSmartPlaylists()
        await state.deletePlaylistFolder(id: folder.id)
        XCTAssertNil(state.smartPlaylists.first { $0.name == "Best" }?.folderID)
        undo.undo()
        let isBack = await eventually { state.smartPlaylists.first { $0.name == "Best" }?.folderID == folder.id }
        XCTAssertTrue(isBack)
    }

    func testPortableSetupImportAndUndoWithDuplicateVirtualTagKey() async throws {
        let state = AppState(inMemory: true, launchOverrides: LaunchOverrides(suppressOnboarding: true))
        await state.ensureBootstrapped()

        let own = VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: "genre")
        await state.upsertVirtualTag(own)
        XCTAssertTrue(state.virtualTags.contains(own))

        let undo = UndoManager()
        undo.groupsByEvent = false
        state.undoManager = undo
        let originalShortcuts = state.preferences.shortcutAssignments
        let mix = WeightedMixPreset(name: "From the other Mac", sources: WeightedMixPreset.defaultStarter().sources)

        var setup = state.exportPortableSetupBundle()
        setup.virtualTags = VirtualTagDefinition.builtIns + [
            VirtualTagDefinition(key: "shelf", displayName: "Shelf", expression: "album"),
            VirtualTagDefinition(key: "after_shelf", displayName: "After", expression: "title")
        ]
        setup.shortcutAssignments = [:]
        setup.weightedMixPresets = [mix]
        let backupData = try setup.encodeJSON()

        _ = try await state.importPortableSetupData(backupData)
        XCTAssertTrue(state.preferences.shortcutAssignments.isEmpty)
        XCTAssertEqual(state.preferences.weightedMixPresets.map(\.id), [mix.id])
        XCTAssertTrue(state.virtualTags.contains { $0.key == "shelf" && $0.expression == "album" })
        XCTAssertTrue(state.virtualTags.contains { $0.key == "after_shelf" })
        let stored = try await state.database.fetchVirtualTags()
        XCTAssertEqual(Set(stored), Set(state.virtualTags))

        undo.undo()
        let restored = await eventually {
            state.preferences.shortcutAssignments == originalShortcuts
                && !state.virtualTags.contains { $0.key == "after_shelf" }
        }
        XCTAssertTrue(restored)
        XCTAssertEqual(state.virtualTags.filter { $0.key == "shelf" }.map(\.expression), [own.expression])
    }
}

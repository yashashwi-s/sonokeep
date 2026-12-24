import AppKit
import Foundation
import UniformTypeIdentifiers
import SonoKeepCore

/// Portable `.sksetup` workstation backup/restore and community-shareable `.sktheme` skin import/export.
@MainActor
public extension AppState {

    /// Builds a clean, credential-free `PortableSetupBundle` capturing layouts, Studio appearance,
    /// smart playlists, virtual tags, shortcuts, Auto-DJ rules, and workspace ergonomics.
    func exportPortableSetupBundle(themeName: String? = nil) -> PortableSetupBundle {
        let appearance = preferences.effectiveStudioAppearance
        let name = themeName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (name?.isEmpty == false) ? name! : appearance.skin.displayName
        let themeDoc = StudioThemeDocument(name: resolvedName, appearance: appearance, artworkFrame: preferences.syncedStudioArtworkFrame)
        return PortableSetupBundle(
            appVersion: SonoKeepUIModule.version,
            exportedAt: Date(),
            themeDocument: themeDoc,
            studioAppearance: appearance,
            savedLayouts: savedLayouts,
            smartPlaylists: smartPlaylists,
            virtualTags: virtualTags,
            shortcutAssignments: preferences.shortcutAssignments,
            autoDJRules: preferences.autoDJRules,
            weightedMixPresets: preferences.weightedMixPresets,
            sidebarConfig: preferences.sidebarConfig,
            workspaceComplexityMode: preferences.workspaceComplexityMode,
            dockProgressBadgeEnabled: preferences.dockProgressBadgeEnabled,
            quickPeekHUDEnabled: preferences.quickPeekHUDEnabled,
            pauseOnOutputDeviceDisconnect: preferences.pauseOnOutputDeviceDisconnect,
            textSize: preferences.textSize,
            rowDensity: preferences.rowDensity,
            artworkFrame: preferences.syncedStudioArtworkFrame,
            studioListening: preferences.effectiveStudioListening
        )
    }

    func exportPortableSetupData(themeName: String? = nil) throws -> Data {
        try exportPortableSetupBundle(themeName: themeName).encodeJSON()
    }

    /// Imports a validated `.sksetup` bundle into the active library and preferences.
    @discardableResult
    func importPortableSetupData(_ data: Data) async throws -> PortableSetupImportSummary {
        if let primaryState { return try await primaryState.importPortableSetupData(data) }
        var bundle = try PortableSetupBundle.decodeJSON(data)
        bundle.studioAppearance = bundle.studioAppearance.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
        if bundle.weightedMixPresets.isEmpty { bundle.weightedMixPresets = preferences.weightedMixPresets }
        let before = exportPortableSetupBundle()
        let known = Set(before.entryIDs)
        let summary = try await applySetup(bundle, removing: [])
        registerSetupUndo(before, removing: Set(bundle.entryIDs).subtracting(known), other: bundle, removingForOther: [])
        return summary
    }

    /// Undoing an import brings back what it replaced and takes away what it added.
    private func registerSetupUndo(_ setup: PortableSetupBundle, removing: Set<UUID>, other: PortableSetupBundle, removingForOther: Set<UUID>) {
        registerCustomisationUndo(actionName: String(localized: "Import Portable Setup")) { state in
            state.registerSetupUndo(other, removing: removingForOther, other: setup, removingForOther: removing)
            Task { _ = try? await state.applySetup(setup, removing: removing) }
        }
    }

    private func applySetup(_ bundle: PortableSetupBundle, removing: Set<UUID>) async throws -> PortableSetupImportSummary {
        // 1. Persist database-backed entities first so no concurrent startup load can overwrite preferences afterward
        var layoutsCount = 0
        for layout in bundle.savedLayouts {
            try await database.upsertSavedLayout(layout)
            layoutsCount += 1
        }
        for layout in savedLayouts where removing.contains(layout.id) { try await database.deleteSavedLayout(id: layout.id) }
        if layoutsCount > 0 {
            savedLayouts = try await database.fetchSavedLayouts()
        }

        var smartCount = 0
        for sp in bundle.smartPlaylists {
            try await database.upsertSmartPlaylist(sp)
            smartCount += 1
        }
        for playlist in smartPlaylists where removing.contains(playlist.id) { try await database.deleteSmartPlaylist(id: playlist.id) }
        if smartCount > 0 || !removing.isEmpty {
            smartPlaylists = try await database.fetchSmartPlaylists()
        }

        var vtCount = 0
        for tag in bundle.virtualTags {
            try await database.upsertVirtualTag(tag)
            vtCount += 1
        }
        for tag in virtualTags where removing.contains(tag.id) { try await database.deleteVirtualTag(id: tag.id) }
        if vtCount > 0 || !removing.isEmpty {
            virtualTags = try await database.fetchVirtualTags()
        }

        updateTabsAfterListsChanged()
        recomputeDisplayedTracks()

        // Windows take over the new version of the layout they show. The next change would write the old one back.
        for window in [self] + otherWindows {
            let shown = window.activeLayout.id
            if let layout = bundle.savedLayouts.first(where: { $0.id == shown }) {
                if layout != window.activeLayout { window.applyLayout(layout, persist: !window.isSecondaryWindow, recordUndo: false) }
            } else if removing.contains(shown) {
                window.applyBuiltInLayout(.songs, persist: !window.isSecondaryWindow, recordUndo: false)
            }
        }

        // 2. Apply Studio appearance and ergonomics synchronously right before saving preferences
        preferences.studioAppearance = bundle.studioAppearance
        preferences.activeSyncedStudioProfileID = nil
        preferences.studioAppearanceUpdatedAt = Date()
        preferences.themePreset = bundle.studioAppearance.skin.legacyFreeTheme
        if case .preset(let accent) = bundle.studioAppearance.accentSource { preferences.accentColor = accent.legacyFreeAccent }
        else { preferences.accentColor = .system }
        if let textSize = bundle.textSize { preferences.textSize = textSize }
        if let rowDensity = bundle.rowDensity { preferences.rowDensity = rowDensity }
        if let frame = bundle.artworkFrame { preferences.syncedStudioArtworkFrame = frame }
        if let listening = bundle.studioListening { preferences.studioListening = listening }
        preferences.sidebarConfig = bundle.sidebarConfig
        preferences.sidebarConfig.normalize()
        preferences.workspaceComplexityMode = bundle.workspaceComplexityMode
        preferences.dockProgressBadgeEnabled = bundle.dockProgressBadgeEnabled
        preferences.quickPeekHUDEnabled = bundle.quickPeekHUDEnabled
        preferences.pauseOnOutputDeviceDisconnect = bundle.pauseOnOutputDeviceDisconnect
        playbackEngine.pauseOnOutputDeviceDisconnect = bundle.pauseOnOutputDeviceDisconnect
        preferences.shortcutAssignments = bundle.shortcutAssignments
        preferences.autoDJRules = bundle.autoDJRules
        preferences.weightedMixPresets = bundle.weightedMixPresets

        syncGlobalShortcutsWithSystem()
        savePreferences()
        updateDockProgressBadgeIfNeeded()

        return PortableSetupImportSummary(
            layoutsImported: layoutsCount,
            smartPlaylistsImported: smartCount,
            virtualTagsImported: vtCount,
            shortcutsRestored: bundle.shortcutAssignments.count,
            appliedStudioAppearance: true
        )
    }

    /// Exports the active Studio appearance as a community-shareable `.sktheme` bundle.
    func exportShareableSkinData(
        name: String? = nil,
        author: String? = nil,
        description: String? = nil
    ) throws -> Data {
        let appearance = preferences.effectiveStudioAppearance
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = trimmed.isEmpty ? String(localized: "\(appearance.skin.displayName) Custom") : trimmed
        let doc = StudioThemeDocument(name: resolvedName, appearance: appearance, artworkFrame: preferences.syncedStudioArtworkFrame)
        let bundle = ShareableSkinBundle(theme: doc, author: author, description: description)
        return try bundle.encodeJSON()
    }

    /// Validates and applies a community `.sktheme` skin bundle (free or Studio Pass preview-aware).
    @discardableResult
    func importShareableSkinData(_ data: Data) throws -> ShareableSkinBundle {
        let bundle = try ShareableSkinBundle.decodeJSON(data)
        var draft = lookDraft(from: bundle.theme)
        draft.previewLabel = bundle.theme.name
        // Without the Studio Pass a look that needs it is a preview, with the bar to keep or drop it.
        editStudio(draft, preview: !hasStudioPassEntitlement && !draft.additions.isEmpty)
        return bundle
    }

    // MARK: - Native Save / Open Panels

    func presentExportPortableSetupPanel() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Portable Setup")
        panel.message = String(localized: "Saves layouts, Studio theme, smart playlists, virtual tags, and shortcuts without any credentials.")
        panel.nameFieldStringValue = "SonoKeep-Setup.sksetup"
        panel.allowedContentTypes = [UTType(filenameExtension: "sksetup") ?? .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try exportPortableSetupData()
            try data.write(to: url, options: .atomic)
            showToast(String(localized: "Setup Exported"), detail: url.lastPathComponent)
        } catch {
            showToast(String(localized: "Setup Export Failed"), detail: error.plainText, isError: true)
        }
    }

    func presentImportPortableSetupPanel() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Portable Setup")
        panel.message = String(localized: "Choose a .sksetup file to restore layouts, themes, smart playlists, virtual tags, and shortcuts.")
        panel.allowedContentTypes = [UTType(filenameExtension: "sksetup") ?? .json, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do {
                let data = try Data(contentsOf: url)
                let summary = try await importPortableSetupData(data)
                showToast(
                    String(localized: "Setup Imported"),
                    detail: String(localized: "\(summary.layoutsImported) layouts · \(summary.smartPlaylistsImported) smart playlists · \(summary.virtualTagsImported) virtual tags")
                )
            } catch {
                showToast(String(localized: "Setup Import Failed"), detail: error.plainText, isError: true)
            }
        }
    }

    func presentExportShareableSkinPanel() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Shareable Skin")
        panel.message = String(localized: "Creates a community-shareable .sktheme skin bundle.")
        let baseName = preferences.effectiveStudioAppearance.skin.displayName.replacingOccurrences(of: " ", with: "-")
        panel.nameFieldStringValue = "\(baseName).sktheme"
        panel.allowedContentTypes = [UTType(filenameExtension: "sktheme") ?? .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try exportShareableSkinData(name: url.deletingPathExtension().lastPathComponent)
            try data.write(to: url, options: .atomic)
            showToast(String(localized: "Skin Exported"), detail: url.lastPathComponent)
        } catch {
            showToast(String(localized: "Skin Export Failed"), detail: error.plainText, isError: true)
        }
    }

    func presentImportShareableSkinPanel() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Shareable Skin")
        panel.message = String(localized: "Choose a .sktheme skin file to apply or preview.")
        panel.allowedContentTypes = [UTType(filenameExtension: "sktheme") ?? .json, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let bundle = try importShareableSkinData(data)
            showToast(String(localized: "Skin Loaded"), detail: bundle.theme.name)
        } catch {
            showToast(String(localized: "Skin Import Failed"), detail: error.plainText, isError: true)
        }
    }
}

extension AppState {
    /// What the window shows now, with the look of a file.
    func lookDraft(from theme: StudioThemeDocument) -> StudioDraft {
        var draft = currentDraft
        draft.patch.appearance = theme.toAppearancePreferences(keeping: studioAppearance)
        if let frame = theme.artworkFrame { draft.syncedArtworkFrame = frame }
        draft.preservesActiveProfile = false
        draft.activeProfileID = nil
        return draft
    }
}

private extension PortableSetupBundle {
    var entryIDs: [UUID] { savedLayouts.map(\.id) + smartPlaylists.map(\.id) + virtualTags.map(\.id) }
}

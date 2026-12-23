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
        let themeDoc = StudioThemeDocument(name: resolvedName, appearance: appearance)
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
            pauseOnOutputDeviceDisconnect: preferences.pauseOnOutputDeviceDisconnect
        )
    }

    func exportPortableSetupData(themeName: String? = nil) throws -> Data {
        try exportPortableSetupBundle(themeName: themeName).encodeJSON()
    }

    /// Imports a validated `.sksetup` bundle into the active library and preferences.
    @discardableResult
    func importPortableSetupData(_ data: Data) async throws -> PortableSetupImportSummary {
        let bundle = try PortableSetupBundle.decodeJSON(data)

        // 1. Persist database-backed entities first so no concurrent startup load can overwrite preferences afterward
        var layoutsCount = 0
        for layout in bundle.savedLayouts {
            try await database.upsertSavedLayout(layout)
            layoutsCount += 1
        }
        if layoutsCount > 0 {
            savedLayouts = try await database.fetchSavedLayouts()
        }

        var smartCount = 0
        for sp in bundle.smartPlaylists {
            try await database.upsertSmartPlaylist(sp)
            smartCount += 1
        }
        if smartCount > 0 {
            smartPlaylists = try await database.fetchSmartPlaylists()
        }

        var vtCount = 0
        for tag in bundle.virtualTags {
            try await database.upsertVirtualTag(tag)
            vtCount += 1
        }
        if vtCount > 0 {
            virtualTags = try await database.fetchVirtualTags()
        }

        // 2. Apply Studio appearance and ergonomics synchronously right before saving preferences
        let sanitized = bundle.studioAppearance.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
        preferences.studioAppearance = sanitized
        preferences.studioAppearanceUpdatedAt = Date()
        preferences.sidebarConfig = bundle.sidebarConfig
        preferences.sidebarConfig.normalize()
        preferences.workspaceComplexityMode = bundle.workspaceComplexityMode
        preferences.dockProgressBadgeEnabled = bundle.dockProgressBadgeEnabled
        preferences.quickPeekHUDEnabled = bundle.quickPeekHUDEnabled
        preferences.pauseOnOutputDeviceDisconnect = bundle.pauseOnOutputDeviceDisconnect
        playbackEngine.pauseOnOutputDeviceDisconnect = bundle.pauseOnOutputDeviceDisconnect
        preferences.shortcutAssignments = bundle.shortcutAssignments
        preferences.autoDJRules = bundle.autoDJRules
        if !bundle.weightedMixPresets.isEmpty {
            preferences.weightedMixPresets = bundle.weightedMixPresets
        }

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
        let resolvedName = trimmed.isEmpty ? "\(appearance.skin.displayName) Custom" : trimmed
        let doc = StudioThemeDocument(name: resolvedName, appearance: appearance)
        let bundle = ShareableSkinBundle(theme: doc, author: author, description: description)
        return try bundle.encodeJSON()
    }

    /// Validates and applies a community `.sktheme` skin bundle (free or Studio Pass preview-aware).
    @discardableResult
    func importShareableSkinData(_ data: Data) throws -> ShareableSkinBundle {
        let bundle = try ShareableSkinBundle.decodeJSON(data)
        let importedAppearance = bundle.theme.toAppearancePreferences()
        if hasStudioPassEntitlement || importedAppearance.usedStudioPassFeatures.isEmpty {
            preferences.studioAppearance = importedAppearance
            preferences.studioAppearanceUpdatedAt = Date()
            savePreferences()
        } else {
            // Free users get an instant live preview with Studio Pass preview bar
            let patch = StudioPreviewPatch(appearance: importedAppearance)
            studioPreviewPatch = patch
        }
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
            showToast(String(localized: "Setup Export Failed"), detail: error.localizedDescription, isError: true)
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
                showToast(String(localized: "Setup Import Failed"), detail: error.localizedDescription, isError: true)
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
            showToast(String(localized: "Skin Export Failed"), detail: error.localizedDescription, isError: true)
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
            showToast(String(localized: "Skin Import Failed"), detail: error.localizedDescription, isError: true)
        }
    }
}

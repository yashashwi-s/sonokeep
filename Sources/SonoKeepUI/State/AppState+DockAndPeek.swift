import AppKit
import Foundation
import SonoKeepCore

/// Native macOS Dock progress ring, Calm Standard vs Studio/Power workspace switching,
/// and Quick Peek cursor HUD coordination extracted out of `AppState.swift`.
@MainActor
public extension AppState {

    /// Synchronizes the macOS Dock icon progress badge with current playback status, elapsed progress, and accent.
    func updateDockProgressBadgeIfNeeded() {
        DockTileProgressController.shared.update(
            enabled: preferences.dockProgressBadgeEnabled,
            // The song that was paused for the radio is not what is heard.
            status: isRadioPlayingInMenuBar ? .stopped : playbackStatus,
            elapsedSeconds: playbackProgress.currentTimeSeconds,
            durationSeconds: playbackProgress.durationSeconds,
            accent: preferences.accentColor
        )
    }

    /// Applies the active macOS Dock / App icon (`AlternateAppIcon`) and synchronizes the Dock progress controller.
    func applyMacAppIcon(_ icon: AlternateAppIcon) {
        let rendered = MacAppIconRenderer.dockIcon(for: icon)
        if let app = NSApp {
            app.applicationIconImage = rendered
            app.dockTile.display()
        }
        DockTileProgressController.shared.setBaseAppIcon(rendered)
    }

    /// Switches between Calm (Standard) and Studio & Power workspace complexity in one click.
    /// Calm mode hides Workbench/Browse/Smart Playlists clutter from the sidebar while keeping every tool
    /// reachable via Command Palette (`⌘K`) and the menu bar.
    func applyWorkspaceComplexityMode(_ mode: WorkspaceComplexityPreset) {
        registerComplexityUndo()
        preferences.workspaceComplexityMode = mode
        let advancedSections: Set<SidebarSectionID> = [.tools, .browse, .smartPlaylists]
        switch mode {
        case .standard:
            preferences.sidebarConfig.hiddenSections.formUnion(advancedSections)
            showColumnBrowser = false
            showInspector = false
        case .studio:
            preferences.sidebarConfig.hiddenSections.subtract(advancedSections)
        }
        preferences.sidebarConfig.normalize()
        savePreferences()
        showToast(
            mode == .standard ? String(localized: "Calm Mode Enabled") : String(localized: "Studio & Power Mode Enabled"),
            detail: mode == .standard
                ? String(localized: "Simplified sidebar active. Press ⌘K anytime for Workbench and tools.")
                : String(localized: "Full Workbench, Browse facets, and Studio controls restored.")
        )
    }

    /// The switch hides or shows whole parts of the sidebar, also those the user arranged one by one.
    private func registerComplexityUndo() {
        let mode = preferences.workspaceComplexityMode, sidebar = preferences.sidebarConfig
        let filters = showColumnBrowser, inspector = showInspector
        registerCustomisationUndo(actionName: String(localized: "Workspace Complexity")) { state in
            state.registerComplexityUndo()
            state.preferences.workspaceComplexityMode = mode
            state.preferences.sidebarConfig = sidebar
            state.showColumnBrowser = filters
            state.showInspector = inspector
            state.savePreferences()
        }
    }

    /// Toggles between Calm (Standard) and Studio & Power mode.
    func toggleWorkspaceComplexityMode() {
        let next: WorkspaceComplexityPreset = preferences.workspaceComplexityMode == .standard ? .studio : .standard
        applyWorkspaceComplexityMode(next)
    }

    /// Displays the non-activating cursor-anchored Quick Peek HUD.
    func triggerQuickPeekHUD(autoHideAfter: TimeInterval = 3.5) {
        QuickPeekHUDController.shared.showPeek(state: self, autoHideAfter: autoHideAfter)
    }

    /// Begins a hold-key Quick Peek HUD that remains visible until `endHoldQuickPeekHUD()` is called.
    func beginHoldQuickPeekHUD() {
        QuickPeekHUDController.shared.beginHoldPeek(state: self)
    }

    /// Ends a hold-key Quick Peek HUD immediately.
    func endHoldQuickPeekHUD() {
        QuickPeekHUDController.shared.endHoldPeek()
    }
}

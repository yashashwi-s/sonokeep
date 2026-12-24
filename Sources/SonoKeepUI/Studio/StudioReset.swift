import Foundation
import SonoKeepCore

/// The ways back in Customize: one for the look, one for every area of a layout, one for the modes.
extension AppState {

    // MARK: Look

    private var lookReset: StudioDraft {
        var draft = currentDraft
        var look = StudioAppearancePreferences.default
        // Colors the user saved are a collection, not a setting.
        look.recentCustomHexes = studioAppearance.recentCustomHexes
        draft.patch.appearance = look
        draft.patch.activeStarterID = nil
        draft.syncedArtworkFrame = .clean
        draft.previewLabel = nil
        draft.text = .standard
        draft.density = .standard
        draft.preservesActiveProfile = false
        draft.activeProfileID = nil
        return draft
    }

    var canResetLook: Bool {
        var look = studioAppearance
        look.recentCustomHexes = []
        look.schemaVersion = StudioAppearancePreferences.default.schemaVersion
        look.lastFreeSkin = StudioAppearancePreferences.default.lastFreeSkin
        look.lastFreeAccent = StudioAppearancePreferences.default.lastFreeAccent
        return look != .default || studioArtworkFrame != .clean || studioText != .standard || studioDensity != .standard
    }

    func resetLook() {
        editStudio(lookReset)
    }

    // MARK: Areas of a layout

    private func zoneReset(_ zone: StudioZone) -> StudioDraft {
        let layout = WorkspaceLayout.canonicalBuiltIn(for: activeLayout.builtInKind ?? .songs)
        let base = layout.effectiveStudioExtensions
        var draft = currentDraft
        var value = studioWorkspace
        value.viewMode = studioCenterMode
        switch zone {
        case .sidebar:
            draft.sidebar = layout.showSidebar
            value.sidebarArtworkMode = base.sidebarArtworkMode
            value.hideEmptySidebarSections = base.hideEmptySidebarSections
        case .filters:
            draft.filters = layout.showColumnBrowser
            value.browserPlacement = base.browserPlacement
            value.browserPresentation = base.browserPresentation
            value.thumbnailSize = base.thumbnailSize
            value.browserFacetKeys = base.browserFacetKeys
        case .center:
            value.viewMode = base.viewMode
            value.showAlphabetIndex = base.showAlphabetIndex
            value.albumCaptionTemplate = base.albumCaptionTemplate
            value.albumCoverZoomPoints = base.albumCoverZoomPoints
            draft.hasExplicitViewMode = true
        case .right:
            value.rightPanelSlots = base.rightPanelSlots
            value.rightPanelSplitFraction = base.rightPanelSplitFraction
        case .player:
            value.transportHeight = base.transportHeight
            value.transportPlacement = base.transportPlacement
            value.transportMetadata = base.transportMetadata
            value.pinnedToolbarCommands = base.pinnedToolbarCommands
            value.seekbarStyle = base.seekbarStyle
            value.lastFreeSeekbarStyle = base.lastFreeSeekbarStyle
            value.transportExtras = base.transportExtras
            var look = studioAppearance
            look.waveformPresentation = StudioAppearancePreferences.default.waveformPresentation
            if look != studioAppearance { draft.patch.appearance = look }
        case .statusBar:
            value.showStatusBar = base.showStatusBar
        }
        draft.patch.workspace = value
        return draft
    }

    func canResetStudioZone(_ zone: StudioZone) -> Bool {
        let reset = zoneReset(zone)
        var shown = studioWorkspace
        shown.viewMode = studioCenterMode
        shown.lastFreeSeekbarStyle = reset.patch.workspace?.lastFreeSeekbarStyle ?? shown.lastFreeSeekbarStyle
        return reset.patch.workspace != shown || reset.sidebar != studioSidebar || reset.filters != studioFilters
            || (reset.patch.appearance ?? studioAppearance) != studioAppearance
    }

    func resetStudioZone(_ zone: StudioZone) {
        editStudio(zoneReset(zone))
    }

    // MARK: Theater and mini player

    private var modesReset: StudioListeningPreferences {
        let base = StudioListeningPreferences.default
        // The rest of these settings belongs to the iPhone and the iPad.
        var next = studioListening
        next.theaterStage = base.theaterStage
        next.theaterBackdrop = base.theaterBackdrop
        next.theaterPresentation = base.theaterPresentation
        next.theaterUseNativeFullScreen = base.theaterUseNativeFullScreen
        next.miniPlayerStyle = base.miniPlayerStyle
        next.miniPlayerDock = base.miniPlayerDock
        next.miniPlayerAlwaysOnTop = base.miniPlayerAlwaysOnTop
        next.miniPlayerShowQueue = base.miniPlayerShowQueue
        return next
    }

    var canResetModes: Bool { modesReset != studioListening }

    func resetModes() {
        let next = modesReset
        editDetails { $0.patch.listening = next }
    }
}

import SwiftUI
import SonoKeepCore

enum StudioTab: String, CaseIterable { case look = "Look", layout = "Layout", modes = "Modes", starters = "Starters" }
enum StudioZone: String, CaseIterable { case sidebar = "Sidebar", filters = "Filters", center = "Center View", right = "Right Side", player = "Transport" }

struct StudioDraft: Equatable {
    var patch: StudioPreviewPatch
    var sidebar: Bool
    var filters: Bool
    var text: SKTextSize
    var density: SKRowDensity
    var columns: [TableColumnConfig]?
    var name: String?
    var theater = false
    var additions: [String] {
        var result = patch.paidFeaturesInPreview.map(\.displayName)
        if theater { result.append("Theater Mode") }
        if patch.appearance?.artworkMatching == .subtleChromeWash { result.append("Artwork matching") }
        if patch.appearance?.accentScope == .fullAtmosphere { result.append("Full Atmosphere scope") }
        if let starter = patch.activeStarterID, starter.isStudioPass { result.append(starter.displayName) }
        return result
    }
}

extension AppState {
    var studioAppearance: StudioAppearancePreferences {
        studioPreviewPatch?.appearance ?? preferences.effectiveStudioAppearance.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
    }

    var studioWorkspace: StudioWorkspaceExtensions {
        if let w = studioPreviewPatch?.workspace { return w }
        var layout = activeLayout
        layout.rightPanel = rightPanel
        var value = layout.effectiveStudioExtensions.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
        if isInNowPlaying || rightPanel != activeLayout.rightPanel {
            layout.studioExtensions = nil
            value.rightPanelSlots = layout.effectiveStudioExtensions.rightPanelSlots
        }
        return value
    }
    var studioCenterMode: StudioLibraryViewMode {
        if let mode = studioPreviewPatch?.workspace?.viewMode { return mode }
        if let override = studioCenterOverride { return override }
        if destination == .albums { return .albums }
        let mode = studioWorkspace.viewMode
        if activeLayout.primaryDestination == .albums && mode == .albums { return .tracks }
        return mode
    }

    var studioPagesAlbums: Bool {
        guard isVirtualizedLibraryMode, studioCenterMode == .albumTracks else { return false }
        switch destination {
        case .albums, .allTracks, .source, .recentlyAdded: return true
        default: return false
        }
    }

    var studioSidebar: Bool { studioDraft?.sidebar ?? activeLayout.showSidebar }
    var studioFilters: Bool { studioDraft?.filters ?? showColumnBrowser }
    var studioText: SKTextSize { studioDraft?.text ?? preferences.textSize }
    var studioDensity: SKRowDensity { studioDraft?.density ?? preferences.rowDensity }
    var studioLocked: Bool { !hasStudioPassEntitlement && !(studioDraft?.additions.isEmpty ?? true) }

    private var currentDraft: StudioDraft {
        studioDraft ?? StudioDraft(patch: .init(), sidebar: activeLayout.showSidebar, filters: showColumnBrowser,
                                   text: preferences.textSize, density: preferences.rowDensity)
    }

    func refreshStudioArtwork() {
        artworkSeedTask?.cancel()
        activeArtworkSeed = nil
        guard let track = currentTrack, let hash = track.artworkHash else { return }
        artworkSeedTask = Task { [weak self, database, artworkCache] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            var bytes = artworkCache.cachedRawData(hash: hash)
            if bytes == nil { bytes = try? await database.fetchArtwork(hash: hash)?.data }
            if bytes == nil && !Task.isCancelled {
                _ = await artworkCache.loadThumbnail(hash: hash, maxPixelSize: 96, database: database,
                                                      fallbackFilePath: track.filePath, cacheRawData: true)
                bytes = artworkCache.cachedRawData(hash: hash)
            }
            guard let bytes, !Task.isCancelled else { return }
            let seed = await ArtworkPaletteExtractor.shared.extractPalette(artworkHash: hash, imageData: bytes, trackTitleHint: track.displayTitle)
            guard !Task.isCancelled, self?.currentTrack?.id == track.id else { return }
            self?.activeArtworkSeed = seed
        }
    }

    public var studioListening: StudioListeningPreferences {
        if let preview = studioPreviewPatch?.listening { return preview }
        var saved = preferences.effectiveStudioListening
        if !hasStudioPassEntitlement { saved.miniPlayerStyle = .standard }
        return saved
    }

    func listeningBinding<T>(_ key: WritableKeyPath<StudioListeningPreferences, T>, theater: Bool = false) -> Binding<T> {
        Binding(get: { self.studioListening[keyPath: key] }, set: { value in
            var next = self.studioListening
            next[keyPath: key] = value
            self.editDetails {
                $0.patch.listening = next
                if theater { $0.theater = true }
            }
        })
    }

    public func togglePin() {
        listeningBinding(\.miniPlayerAlwaysOnTop).wrappedValue = !studioListening.miniPlayerAlwaysOnTop
    }

    public func toggleTheater(_ stage: StudioTheaterStage? = nil) {
        if theaterPresented { theaterPresented = false; return }
        studioPresented = false
        if !hasStudioPassEntitlement || stage != nil {
            listeningBinding(\.theaterStage, theater: true).wrappedValue = stage ?? studioListening.theaterStage
        }
        theaterPresented = true
    }

    func editLook(_ change: (inout StudioAppearancePreferences) -> Void) {
        var next = studioAppearance
        change(&next)
        if !next.skin.isStudioPass { next.lastFreeSkin = next.skin }
        if !next.accentSource.isStudioPass { next.lastFreeAccent = next.accentSource }
        var draft = currentDraft
        draft.patch.appearance = next
        editStudio(draft)
    }

    func editWorkspace(_ change: (inout StudioWorkspaceExtensions) -> Void) {
        var next = studioWorkspace
        next.viewMode = studioCenterMode
        change(&next)
        var draft = currentDraft
        draft.patch.workspace = next
        editStudio(draft)
    }

    func editDetails(_ change: (inout StudioDraft) -> Void) {
        var draft = currentDraft
        change(&draft)
        editStudio(draft)
    }

    public func beginStudioPreview(_ patch: StudioPreviewPatch) {
        var draft = currentDraft
        if let a = patch.appearance { draft.patch.appearance = a }
        if let w = patch.workspace { draft.patch.workspace = w }
        if let l = patch.listening { draft.patch.listening = l }
        draft.patch.activeStarterID = patch.activeStarterID
        editStudio(draft, preview: true)
    }

    func trySetup(_ setup: StudioStarterSetupID, accent: Bool, size: Bool) {
        var a = setup.appearance
        if accent { a.accentSource = studioAppearance.accentSource }
        a.lastFreeAccent = studioAppearance.lastFreeAccent
        a.lastFreeSkin = studioAppearance.lastFreeSkin
        var draft = currentDraft
        draft.patch = .init(appearance: a, workspace: setup.workspace, listening: setup.listening, activeStarterID: setup)
        draft.name = setup.displayName
        draft.filters = [.musicBeePowerDesk, .classicalArchive].contains(setup)
        draft.sidebar = setup != .minimalHiFiDeck
        if !size { draft.text = .standard }
        editStudio(draft, preview: true)
    }

    func editStudio(_ next: StudioDraft, preview: Bool = false) {
        let apply = { [weak self] in
            guard let self else { return }
            if preview || self.studioDraft != nil || (!self.hasStudioPassEntitlement && !next.additions.isEmpty) {
                if let prior = self.studioDraft, prior != next {
                    self.studioHistory = Array((self.studioHistory + [prior]).suffix(40))
                }
                self.studioDraft = next
                self.studioPreviewPatch = next.patch
            } else {
                self.applyStudio(next)
            }
        }
        if let slots = next.patch.workspace?.rightPanelSlots, slots != studioWorkspace.rightPanelSlots {
            runGuardingUnsavedInspectorChanges(apply)
        } else { apply() }
    }

    func discardStudioDraft() {
        if !hasStudioPassEntitlement { theaterPresented = false }
        studioPreviewPatch = nil
        studioDraft = nil
        studioHistory.removeAll()
    }

    func undoStudio() {
        if studioDraft == nil { undoManager?.undo(); return }
        runGuardingUnsavedInspectorChanges { [weak self] in
            guard let self else { return }
            self.studioDraft = self.studioHistory.popLast()
            self.studioPreviewPatch = self.studioDraft?.patch
        }
    }

    public func revertStudioPreview() {
        runGuardingUnsavedInspectorChanges { [weak self] in self?.discardStudioDraft() }
    }

    public func keepFreeStudioChanges() {
        guard var draft = studioDraft else { return }
        if var a = draft.patch.appearance {
            let baseline = preferences.effectiveStudioAppearance.resolvedForEntitlement(hasStudioPass: false)
            if a.skin.isStudioPass { a.lastFreeSkin = baseline.skin }
            if a.accentSource.isStudioPass { a.lastFreeAccent = baseline.accentSource }
            a.recentCustomHexes = baseline.recentCustomHexes
            draft.patch.appearance = a.resolvedForEntitlement(hasStudioPass: false)
        }
        draft.patch.workspace = draft.patch.workspace?.resolvedForEntitlement(hasStudioPass: false)
        draft.theater = false
        draft.patch.listening = nil
        draft.patch.activeStarterID = nil
        draft.name = nil
        let free = draft
        runGuardingUnsavedInspectorChanges { [weak self] in
            self?.discardStudioDraft()
            self?.applyStudio(free)
        }
    }

    public func commitStudioPreview() {
        guard let draft = studioDraft, !studioLocked else { return }
        discardStudioDraft()
        applyStudio(draft)
    }

    private func applyStudio(_ draft: StudioDraft) {
        guard hasStudioPassEntitlement || draft.additions.isEmpty else { return }
        let before = StudioSnapshot(self)
        if let a = draft.patch.appearance {
            preferences.studioAppearance = a
            preferences.themePreset = a.skin.legacyFreeTheme
            if case .preset(let preset) = a.accentSource { preferences.accentColor = preset.legacyFreeAccent }
            else { preferences.accentColor = .system }
        }
        if let listening = draft.patch.listening {
            preferences.studioListening = listening
        }
        preferences.textSize = draft.text
        preferences.rowDensity = draft.density
        let changedLayout = draft.patch.workspace != nil || draft.sidebar != activeLayout.showSidebar || draft.filters != showColumnBrowser
        if changedLayout {
            var layout = activeLayout
            layout.rightPanel = rightPanel
            layout.showSidebar = draft.sidebar
            layout.showColumnBrowser = draft.filters
            if let columns = draft.columns { layout.columns = columns }
            if let w = draft.patch.workspace {
                layout.studioExtensions = w
                layout.columnBrowserPanes = w.browserFacetKeys.compactMap(BrowserPaneField.init(rawValue:))
                layout.rightPanel = w.panelMode
            }
            if let name = draft.name {
                layout.id = UUID()
                layout.name = name
                layout.builtInKind = nil
                layout.sortOrder = savedLayouts.count + 100
                preferences.activeLayoutID = layout.id
            }
            activeLayout = layout
            if let w = draft.patch.workspace { studioCenterOverride = w.viewMode }
            rightPanel = layout.rightPanel
            showColumnBrowser = layout.showColumnBrowser
            persistActiveLayoutEdits()
        }
        saveStudioPreferences()
        registerStudioUndo(before, changedLayout: changedLayout)
    }

    private struct StudioSnapshot {
        var layout: WorkspaceLayout
        var panel: RightPanelMode
        var filters: Bool
        var center: StudioLibraryViewMode?
        var appearance: StudioAppearancePreferences?
        var listening: StudioListeningPreferences?
        var text: SKTextSize
        var density: SKRowDensity
        var legacy: SKThemePreset
        var accent: SKAccentColor

        @MainActor init(_ state: AppState) {
            layout = state.activeLayout
            panel = state.rightPanel
            filters = state.showColumnBrowser
            center = state.studioCenterOverride
            appearance = state.preferences.studioAppearance
            listening = state.preferences.studioListening
            text = state.preferences.textSize
            density = state.preferences.rowDensity
            legacy = state.preferences.themePreset
            accent = state.preferences.accentColor
        }
    }

    private func registerStudioUndo(_ snapshot: StudioSnapshot, changedLayout: Bool) {
        registerCustomisationUndo(actionName: "Customize") { state in
            state.runGuardingUnsavedInspectorChanges {
                let inverse = StudioSnapshot(state)
                if changedLayout {
                    state.activeLayout = snapshot.layout
                    state.studioCenterOverride = snapshot.center
                    state.preferences.activeLayoutID = snapshot.layout.id
                    state.rightPanel = snapshot.panel
                    state.showColumnBrowser = snapshot.filters
                    state.persistActiveLayoutEdits()
                }
                state.preferences.studioAppearance = snapshot.appearance
                state.preferences.studioListening = snapshot.listening
                state.preferences.textSize = snapshot.text
                state.preferences.rowDensity = snapshot.density
                state.preferences.themePreset = snapshot.legacy
                state.preferences.accentColor = snapshot.accent
                state.saveStudioPreferences()
                state.registerStudioUndo(inverse, changedLayout: changedLayout)
            }
        }
    }
}

extension StudioWorkspaceExtensions {
    var panelMode: RightPanelMode {
        if rightPanelSlots.contains(where: { $0.content == .inspector }) { return .artworkInspector }
        switch rightPanelSlots.first?.content {
        case .upNext: return .queue
        case .liveLyrics: return .lyrics
        case nil: return .none
        default: return .artworkInspector
        }
    }
}

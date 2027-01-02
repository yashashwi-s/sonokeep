import SwiftUI
import SonoKeepCore
import SonoKeepSync

enum StudioTab: String, CaseIterable { case look = "Look", layout = "Layout", modes = "Modes", starters = "Starters", profiles = "Profiles"
    var title: String {
        switch self {
        case .look: return String(localized: "Look")
        case .layout: return String(localized: "Layout")
        case .modes: return String(localized: "Modes")
        case .starters: return String(localized: "Starters")
        case .profiles: return String(localized: "Profiles")
        }
    }
}
enum StudioZone: String, CaseIterable { case sidebar = "Sidebar", filters = "Filters", center = "Center View", right = "Right Side", player = "Transport", statusBar = "Status Bar"
    var title: String {
        switch self {
        case .sidebar: return String(localized: "Sidebar")
        case .filters: return String(localized: "Filters")
        case .center: return String(localized: "Center View")
        case .right: return String(localized: "Right Side")
        case .player: return String(localized: "Transport")
        case .statusBar: return String(localized: "Status Bar")
        }
    }
}

struct RememberedRightPanelArrangement: Equatable {
    var slots: [StudioRightPanelSlot]
    var splitFraction: Double
}

struct StudioCommittedUndoEntry: Identifiable {
    let id = UUID()
    var snapshot: StudioUndoSnapshot
    var changedLayout: Bool
    /// The layout this step added to the list. Undo takes this one out again and no other.
    var addedLayoutID: UUID?
}

struct StudioUndoSnapshot {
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
    var activeProfileID: UUID?
    var syncedArtworkFrame: StudioArtworkFrameStyle
    var syncedWidgetSkin: StudioWidgetSkinStyle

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
        activeProfileID = state.preferences.activeSyncedStudioProfileID
        syncedArtworkFrame = state.preferences.syncedStudioArtworkFrame
        syncedWidgetSkin = state.preferences.syncedStudioWidgetSkin
    }
}

struct StudioDraft: Equatable {
    var patch: StudioPreviewPatch
    var sidebar: Bool
    var filters: Bool
    var text: SKTextSize
    var density: SKRowDensity
    var columns: [TableColumnConfig]?
    var name: String?
    var previewLabel: String? = nil
    var theater = false
    var activeProfileID: UUID? = nil
    var preservesActiveProfile = false
    var syncedArtworkFrame: StudioArtworkFrameStyle? = nil
    var syncedWidgetSkin: StudioWidgetSkinStyle? = nil
    var hasExplicitViewMode = false
    var additions: [String] {
        var result: [String] = []
        var seen = Set<String>()
        func appendUnique(_ title: String) {
            if seen.insert(title).inserted { result.append(title) }
        }
        for feature in patch.paidFeaturesInPreview(for: .macOS) {
            appendUnique(feature.displayName)
        }
        if let frame = syncedArtworkFrame, frame.isStudioPass {
            appendUnique(StudioPassFeature.artworkFrame.displayName)
        }
        if theater { appendUnique(String(localized: "Theater Mode")) }
        if patch.appearance?.accentScope == .fullAtmosphere { appendUnique(String(localized: "Full Atmosphere scope")) }
        if let starter = patch.activeStarterID, starter.isStudioPass { appendUnique(starter.displayName) }
        return result
    }
}

/// Listening Room previews travel only through the appearance patch.
protocol StudioListeningRoomStyle: Hashable, CaseIterable {
    var displayName: String { get }
    var isStudioPass: Bool { get }
}

extension StudioStageStyle: StudioListeningRoomStyle {}
extension StudioMeterFace: StudioListeningRoomStyle {}
extension StudioLinerTreatment: StudioListeningRoomStyle {}
extension StudioLyricsTreatment: StudioListeningRoomStyle {}

extension AppState {
    func listeningRoomBinding<Style: StudioListeningRoomStyle>(
        _ key: WritableKeyPath<StudioAppearancePreferences, Style>
    ) -> Binding<Style> {
        Binding(get: { self.studioAppearance[keyPath: key] }, set: { choice in
            let label = choice.isStudioPass ? NSLocalizedString(choice.displayName, comment: "") : nil
            self.editLook(previewLabel: label) { $0[keyPath: key] = choice }
            if !choice.isStudioPass, self.studioDraft?.additions.isEmpty == true {
                self.studioDraft?.previewLabel = nil
            }
        })
    }

    public var studioAppearance: StudioAppearancePreferences {
        studioPreviewPatch?.appearance ?? preferences.effectiveStudioAppearance.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
    }

    public var studioArtworkFrame: StudioArtworkFrameStyle {
        if let frame = studioDraft?.syncedArtworkFrame { return frame }
        let stored = preferences.syncedStudioArtworkFrame
        return (hasStudioPassEntitlement || !stored.isStudioPass) ? stored : .clean
    }

    public var studioWorkspace: StudioWorkspaceExtensions {
        if let w = studioPreviewPatch?.workspace { return w }
        var layout = activeLayout
        layout.rightPanel = rightPanel
        var value = layout.effectiveStudioExtensions.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
        let hasExplicitNonLegacySlots = activeLayout.studioExtensions != nil
            && !value.rightPanelSlots.isEmpty
            && value.panelMode == .none
        if isInNowPlaying
            || (rightPanel == .none && !hasExplicitNonLegacySlots)
            || rightPanel != activeLayout.rightPanel
            || (!hasStudioPassEntitlement && rightPanel != value.panelMode) {
            layout.studioExtensions = nil
            value.rightPanelSlots = layout.effectiveStudioExtensions.rightPanelSlots
        }
        return value
    }
    public var studioCenterMode: StudioLibraryViewMode {
        if let draft = studioDraft, draft.hasExplicitViewMode, let mode = draft.patch.workspace?.viewMode {
            return mode
        }
        if let override = studioCenterOverride {
            return (hasStudioPassEntitlement || !override.isStudioPass) ? override : .tracks
        }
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

    public var studioSidebar: Bool { studioDraft?.sidebar ?? activeLayout.showSidebar }
    public var studioFilters: Bool { studioDraft?.filters ?? showColumnBrowser }
    public var studioText: SKTextSize { studioDraft?.text ?? preferences.textSize }
    public var studioDensity: SKRowDensity { studioDraft?.density ?? preferences.rowDensity }
    var studioLocked: Bool { !hasStudioPassEntitlement && !(studioDraft?.additions.isEmpty ?? true) }

    public var isRightPanelVisible: Bool { !studioWorkspace.rightPanelSlots.isEmpty }
    public var canCycleRightPanelTabs: Bool { studioWorkspace.rightPanelSlots.contains(where: \.isTabbed) }
    public var canCloseActiveRightPanelTab: Bool { !studioWorkspace.rightPanelSlots.isEmpty }
    public var hasAnyColumnBrowserFilterSelections: Bool {
        columnBrowserSelections.values.contains(where: { !$0.isEmpty })
            || extraFacetSelections.values.contains(where: { !$0.isEmpty })
    }

    private var hasFiltersInTheBar: Bool {
        focusFilter.isActive || hasAnyColumnBrowserFilterSelections || !metadataPivotFilters.isEmpty
    }

    public var isFilterBarShown: Bool { showFocusBar || hasFiltersInTheBar }

    /// The bar only exists on some pages, and stays as long as it holds filters.
    public var canToggleFilterBar: Bool { destination.supportsFilterBar && !isInNowPlaying && !theaterPresented && !hasFiltersInTheBar }

    /// Without any music the page only says how to add some, and has no columns above it.
    public var canToggleColumnBrowser: Bool {
        destination.supportsColumnBrowser && !isInNowPlaying && !theaterPresented
            && !(shouldShowEmptyLibrary && destination.isLibraryOrBrowseDestination)
    }

    public func canMoveActiveRightPanelTab(delta: Int) -> Bool {
        let slots = studioWorkspace.rightPanelSlots
        let idx = slots.indices.contains(focusedRightPanelSlotIndex) ? focusedRightPanelSlotIndex : 0
        guard slots.indices.contains(idx), slots[idx].tabs.count > 1 else { return false }
        let activeID = slots[idx].activeTab.id
        guard let curPos = slots[idx].tabs.firstIndex(where: { $0.id == activeID }) else { return false }
        let destPos = min(max(0, curPos + delta), slots[idx].tabs.count - 1)
        return destPos != curPos
    }

    var currentDraft: StudioDraft {
        studioDraft ?? StudioDraft(patch: .init(), sidebar: activeLayout.showSidebar, filters: showColumnBrowser,
                                   text: preferences.textSize, density: preferences.rowDensity)
    }

    func refreshStudioArtwork() {
        artworkSeedTask?.cancel()
        guard let track = currentTrack, let hash = track.artworkHash, !hash.isEmpty else {
            activeArtworkSeed = nil
            return
        }
        if let cached = StudioArtworkSeedCache.seed(for: hash) {
            if activeArtworkSeed != cached {
                activeArtworkSeed = cached
            }
            return
        }
        // Keep previous seed visible until new artwork resolves so palette never double-flashes.
        artworkSeedTask = Task { [weak self, database, artworkCache] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            var bytes = artworkCache.cachedRawData(hash: hash)
            if bytes == nil { bytes = try? await database.fetchArtwork(hash: hash)?.data }
            if bytes == nil && !Task.isCancelled {
                _ = await artworkCache.loadThumbnail(hash: hash, maxPixelSize: 96, database: database,
                                                      fallbackFilePath: track.filePath, cacheRawData: true)
                bytes = artworkCache.cachedRawData(hash: hash)
            }
            guard !Task.isCancelled else { return }
            guard let bytes else {
                if self?.currentTrack?.artworkHash == hash {
                    self?.activeArtworkSeed = nil
                }
                return
            }
            let seed = await ArtworkPaletteExtractor.shared.extractPalette(artworkHash: hash, imageData: bytes, trackTitleHint: track.displayTitle)
            guard !Task.isCancelled else { return }
            if let seed {
                StudioArtworkSeedCache.store(seed, for: hash)
            }
            guard self?.currentTrack?.artworkHash == hash else { return }
            if self?.activeArtworkSeed != seed {
                self?.activeArtworkSeed = seed
            }
        }
    }

    public var studioListening: StudioListeningPreferences {
        if let preview = studioPreviewPatch?.listening { return preview }
        return preferences.effectiveStudioListening.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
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

    public func setMiniPlayerAlwaysOnTop(_ alwaysOnTop: Bool) {
        guard studioListening.miniPlayerAlwaysOnTop != alwaysOnTop else { return }
        listeningBinding(\.miniPlayerAlwaysOnTop).wrappedValue = alwaysOnTop
    }

    public func toggleStudioColumnBrowser() {
        editDetails { $0.filters.toggle() }
    }

    public func addColumnBrowserFacetKey(_ key: String) {
        var keys = studioWorkspace.browserFacetKeys
        if keys.isEmpty {
            keys = [
                BrowserPaneField.genre.rawValue,
                BrowserPaneField.albumArtist.rawValue,
                BrowserPaneField.album.rawValue
            ]
        }
        guard keys.count < 5, !keys.contains(key) else { return }
        keys.append(key)
        editDetails { draft in
            var next = studioWorkspace
            next.browserFacetKeys = keys
            draft.patch.workspace = next
            draft.filters = true
        }
        recomputeDisplayedTracks()
    }

    public func removeLastColumnBrowserFacetKey() {
        var keys = studioWorkspace.browserFacetKeys
        guard keys.count > 2 else { return }
        let removed = keys.removeLast()
        if let field = BrowserPaneField(rawValue: removed) {
            columnBrowserSelections.removeValue(forKey: field)
        }
        extraFacetSelections.removeValue(forKey: removed)
        editWorkspace { $0.browserFacetKeys = keys }
        recomputeDisplayedTracks()
    }

    public func increaseStudioTextSize() {
        let next = studioText.nextLarger
        guard next != studioText else { return }
        editDetails { $0.text = next }
    }

    public func decreaseStudioTextSize() {
        let next = studioText.nextSmaller
        guard next != studioText else { return }
        editDetails { $0.text = next }
    }

    public func setStudioRowDensity(_ density: SKRowDensity) {
        guard density != studioDensity else { return }
        editDetails { $0.density = density }
    }

    public func setStudioCenterViewMode(_ mode: StudioLibraryViewMode) {
        var next = studioWorkspace
        next.viewMode = mode
        next.rightPanelSlots = StudioWorkspaceExtensions.validatedRightPanelSlots(next.rightPanelSlots)
        var draft = currentDraft
        draft.patch.workspace = next
        draft.hasExplicitViewMode = true
        editStudio(draft)
    }

    public func setStudioRightPanel(_ mode: RightPanelMode) {
        leaveTheater()
        if mode == .none && studioDraft == nil && rightPanel == .none && !studioWorkspace.rightPanelSlots.isEmpty {
            rememberCurrentRightPanelIfNonEmpty(forDraft: false)
            editWorkspace { $0.rightPanelSlots = [] }
            return
        }
        setRightPanel(mode)
    }

    public func setStudioRightPanelVisible(_ visible: Bool) {
        if !visible && studioDraft == nil && rightPanel == .none && !studioWorkspace.rightPanelSlots.isEmpty {
            rememberCurrentRightPanelIfNonEmpty(forDraft: false)
            editWorkspace { $0.rightPanelSlots = [] }
            return
        }
        setRightPanelVisible(visible)
    }

    public func toggleStudioRightPanel() {
        leaveTheater()
        setStudioRightPanelVisible(studioWorkspace.rightPanelSlots.isEmpty)
    }

    public var canAccessTheater: Bool {
        hasStudioPassEntitlement || studioDraft?.theater == true
    }

    public func toggleTheater(_ stage: StudioTheaterStage? = nil) {
        if theaterPresented {
            theaterPresented = false
            return
        }
        if destination == .theater {
            closeEmbeddedTheater()
            return
        }
        studioPresented = false
        if !hasStudioPassEntitlement || stage != nil {
            listeningBinding(\.theaterStage, theater: true).wrappedValue = stage ?? studioListening.theaterStage
        }
        if studioListening.theaterPresentation == .workspaceTab {
            openEmbeddedTheaterTab()
        } else {
            theaterPresented = true
        }
    }

    public func openEmbeddedTheaterTab() {
        if !hasStudioPassEntitlement {
            // Ensure preview mode & theater authorization are explicitly active when entering from unentitled state.
            if studioDraft == nil {
                var draft = currentDraft
                var nextListening = studioListening
                nextListening.theaterPresentation = .workspaceTab
                draft.patch.listening = nextListening
                draft.theater = true
                editStudio(draft, preview: true)
            } else {
                editDetails { $0.theater = true }
            }
        }
        if let existing = tabs.first(where: { $0.destination == .theater }) {
            selectTab(id: existing.id)
            return
        }
        theaterOriginTabID = activeTabID
        openNewTab(destination: .theater, title: String(localized: "Theater"))
        if !hasStudioPassEntitlement {
            previewCreatedTheaterTabIDs.insert(activeTabID)
        }
    }

    public func closeEmbeddedTheater() {
        let origin = theaterOriginTabID
        let theaterTabs = tabs.filter { $0.destination == .theater }
        for theaterTab in theaterTabs {
            previewCreatedTheaterTabIDs.remove(theaterTab.id)
            if tabs.count > 1 {
                closeTab(id: theaterTab.id)
            } else {
                destination = .allTracks
            }
        }
        if destination == .theater {
            destination = .allTracks
        }
        if let origin, tabs.contains(where: { $0.id == origin }) {
            selectTab(id: origin)
        }
        theaterOriginTabID = nil
    }

    public func closePreviewCreatedTheaterTabs() {
        let targetIDs = previewCreatedTheaterTabIDs
        let origin = theaterOriginTabID
        previewCreatedTheaterTabIDs.removeAll()
        for id in targetIDs {
            if let tab = tabs.first(where: { $0.id == id }) {
                if tabs.count > 1 {
                    closeTab(id: tab.id)
                } else {
                    destination = .allTracks
                }
            }
        }
        if !canAccessTheater {
            // Also purge any background Theater tab created before entitlement loss.
            for tab in tabs where tab.destination == .theater {
                if tabs.count > 1 {
                    closeTab(id: tab.id)
                } else {
                    destination = .allTracks
                }
            }
            if destination == .theater {
                destination = .allTracks
            }
            theaterPresented = false
        }
        if let origin, tabs.contains(where: { $0.id == origin }), !tabs.contains(where: { $0.id == activeTabID }) {
            selectTab(id: origin)
        }
        if !tabs.contains(where: { $0.destination == .theater }) {
            theaterOriginTabID = nil
        }
    }

    public func reconcileEntitlementTheaterAccess() {
        guard !hasStudioPassEntitlement else { return }
        if studioDraft?.theater == true {
            studioDraft?.theater = false
        }
        if studioCenterOverride?.isStudioPass == true {
            studioCenterOverride = nil
        }
        theaterPresented = false
        closePreviewCreatedTheaterTabs()
    }

    public func expandEmbeddedTheaterToWindow() {
        let wasPreview = !hasStudioPassEntitlement
        closeEmbeddedTheater()
        if wasPreview {
            editDetails { $0.theater = true }
        }
        theaterPresented = true
    }

    // MARK: - Tabbed Right Panel Slot Mutations (Wave 1 A2)

    func selectRightPanelTab(slotIndex: Int, tabID: UUID) {
        editWorkspace { w in
            guard w.rightPanelSlots.indices.contains(slotIndex) else { return }
            if w.rightPanelSlots[slotIndex].tabs.contains(where: { $0.id == tabID }) {
                w.rightPanelSlots[slotIndex].activeTabID = tabID
            }
        }
    }

    func addRightPanelTab(slotIndex: Int, module: StudioRightPanelModule, source: StudioPanelSource = .playing) {
        editWorkspace { w in
            guard w.rightPanelSlots.indices.contains(slotIndex) else { return }
            if module == .inspector {
                // Only one Inspector across the entire arrangement.
                for idx in w.rightPanelSlots.indices where idx != slotIndex {
                    if w.rightPanelSlots[idx].tabs.contains(where: { $0.content == .inspector }) {
                        return
                    }
                }
            }
            w.rightPanelSlots[slotIndex].addTab(content: module, source: source)
        }
    }

    func removeRightPanelTab(slotIndex: Int, tabID: UUID) {
        editWorkspace { w in
            guard w.rightPanelSlots.indices.contains(slotIndex) else { return }
            let becameEmpty = w.rightPanelSlots[slotIndex].removeTab(id: tabID)
            if becameEmpty {
                w.rightPanelSlots.remove(at: slotIndex)
            }
        }
    }

    func moveRightPanelTab(fromSlot: Int, tabID: UUID, toSlot: Int, insertIndex: Int? = nil) {
        editWorkspace { w in
            guard w.rightPanelSlots.indices.contains(fromSlot),
                  w.rightPanelSlots.indices.contains(toSlot),
                  let srcIdx = w.rightPanelSlots[fromSlot].tabs.firstIndex(where: { $0.id == tabID }) else { return }
            let moving = w.rightPanelSlots[fromSlot].tabs[srcIdx]
            if fromSlot == toSlot {
                var targetIdx = min(max(0, insertIndex ?? srcIdx), w.rightPanelSlots[fromSlot].tabs.count)
                if srcIdx < targetIdx {
                    targetIdx -= 1
                }
                guard srcIdx != targetIdx,
                      targetIdx >= 0,
                      targetIdx < w.rightPanelSlots[fromSlot].tabs.count else { return }
                w.rightPanelSlots[fromSlot].tabs.remove(at: srcIdx)
                w.rightPanelSlots[fromSlot].tabs.insert(moving, at: targetIdx)
                return
            }
            // Prevent duplicate module in destination slot.
            guard !w.rightPanelSlots[toSlot].tabs.contains(where: { $0.content == moving.content }) else { return }
            let empty = w.rightPanelSlots[fromSlot].removeTab(id: tabID)
            let destPos = min(max(0, insertIndex ?? w.rightPanelSlots[toSlot].tabs.count), w.rightPanelSlots[toSlot].tabs.count)
            w.rightPanelSlots[toSlot].tabs.insert(moving, at: destPos)
            w.rightPanelSlots[toSlot].activeTabID = moving.id
            if empty {
                w.rightPanelSlots.remove(at: fromSlot)
            }
        }
    }

    func setRightPanelTabSource(slotIndex: Int, tabID: UUID, source: StudioPanelSource) {
        editWorkspace { w in
            guard w.rightPanelSlots.indices.contains(slotIndex),
                  let idx = w.rightPanelSlots[slotIndex].tabs.firstIndex(where: { $0.id == tabID }) else { return }
            let module = w.rightPanelSlots[slotIndex].tabs[idx].content
            w.rightPanelSlots[slotIndex].tabs[idx].source = StudioRightPanelTab.canonicalSource(for: module, requested: source)
        }
    }

    public func cycleRightPanelTab(step: Int = 1) {
        editWorkspace { w in
            let slots = w.rightPanelSlots
            let targetIdx: Int?
            if slots.indices.contains(focusedRightPanelSlotIndex), slots[focusedRightPanelSlotIndex].isTabbed {
                targetIdx = focusedRightPanelSlotIndex
            } else {
                targetIdx = slots.firstIndex(where: \.isTabbed)
            }
            guard let idx = targetIdx else { return }
            w.rightPanelSlots[idx].selectNextTab(step: step)
        }
    }

    public func moveActiveRightPanelTab(delta: Int) {
        editWorkspace { w in
            let slots = w.rightPanelSlots
            let idx = slots.indices.contains(focusedRightPanelSlotIndex) ? focusedRightPanelSlotIndex : 0
            guard slots.indices.contains(idx), slots[idx].tabs.count > 1 else { return }
            let activeID = slots[idx].activeTab.id
            guard let curPos = slots[idx].tabs.firstIndex(where: { $0.id == activeID }) else { return }
            let destPos = min(max(0, curPos + delta), slots[idx].tabs.count - 1)
            guard destPos != curPos else { return }
            let item = w.rightPanelSlots[idx].tabs.remove(at: curPos)
            w.rightPanelSlots[idx].tabs.insert(item, at: destPos)
        }
    }

    /// Opens or focuses the 100% free standalone Analytical Meters module inside the Right Side Panel.
    public func openAnalyticalMeters() {
        editWorkspace { w in
            if let existingSlotIdx = w.rightPanelSlots.firstIndex(where: { slot in
                slot.tabs.contains(where: { $0.content == .meters })
            }) {
                if let tab = w.rightPanelSlots[existingSlotIdx].tabs.first(where: { $0.content == .meters }) {
                    w.rightPanelSlots[existingSlotIdx].activeTabID = tab.id
                }
                return
            }
            if w.rightPanelSlots.isEmpty {
                w.rightPanelSlots = [StudioRightPanelSlot(content: .meters, source: .playing)]
            } else {
                w.rightPanelSlots[0].addTab(content: .meters, source: .playing)
            }
        }
    }

    public func closeActiveRightPanelTab() {
        let slots = studioWorkspace.rightPanelSlots
        let idx = slots.indices.contains(focusedRightPanelSlotIndex) ? focusedRightPanelSlotIndex : 0
        guard slots.indices.contains(idx) else { return }
        removeRightPanelTab(slotIndex: idx, tabID: slots[idx].activeTab.id)
    }

    /// Length and size of the songs on this page, for the window's title.
    struct ShownTotals: Equatable, Sendable { var count = 0, seconds = 0.0, bytes: Int64 = 0 }

    func shownTotals() async -> ShownTotals {
        if supportsVirtualizedTableForCurrentDestination {
            let sums = try? await virtualizedTrackStore.scopeAggregateStats(
                query: searchQuery, sourceID: virtualizedActiveSourceID, virtualTags: virtualTags
            )
            return ShownTotals(count: sums?.count ?? 0, seconds: sums?.durationSeconds ?? 0, bytes: sums?.totalBytes ?? 0)
        }
        let shown = displayedTracks
        return await Task.detached(priority: .utility) {
            shown.reduce(into: ShownTotals(count: shown.count)) {
                $0.seconds += $1.effectiveDurationSeconds
                $0.bytes += $1.fileSize
            }
        }.value
    }

    /// The same for the selected songs, counted away from the main thread. Nil while not all of them are read.
    func selectedTotals() async -> ShownTotals? {
        let selected = selectedTrackIDs
        if selected.count > 1_000 {
            // Dragging or ⇧↓ over a long list changes the selection many times a second.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return nil }
        }
        let loaded = [tracksByID, queueTracksByID, resolvedTrackCache]
        let lists = [resolvedSelectedTracks, displayedTracks]
        return await Task.detached(priority: .userInitiated) {
            var totals = ShownTotals(count: selected.count)
            var missing = Set<UUID>()
            func add(_ track: Track) {
                totals.seconds += track.effectiveDurationSeconds
                totals.bytes += track.fileSize
            }
            for id in selected {
                if let track = loaded.lazy.compactMap({ $0[id] }).first { add(track) } else { missing.insert(id) }
            }
            for list in lists where !missing.isEmpty {
                for track in list where missing.remove(track.id) != nil { add(track) }
            }
            return missing.isEmpty ? totals : nil
        }.value
    }

    /// Recomputes cached single-scope Status Bar statistics asynchronously (SQLite for virtualized libraries,
    /// zero reductions inside SwiftUI `body`).
    public func refreshStatusBarStats() {
        statusBarStatsTask?.cancel()
        statusBarStatsGeneration &+= 1
        let gen = statusBarStatsGeneration

        let selectedIDs = selectedTrackIDs
        let isVirtualized = isVirtualizedLibraryMode
        let supportsVirtTable = supportsVirtualizedTableForCurrentDestination
        let totalLibraryCount = isVirtualized ? libraryStats.totalTracks : allTracks.count
        let query = searchQuery
        let sourceID = virtualizedActiveSourceID
        let vTags = virtualTags
        let isFiltered = hasActiveTrackFilters
        let currentDest = destination

        // Fast path for non-virtualized small libraries when no SQLite query is needed
        if !isVirtualized {
            let libraryTracks = allTracks
            let visibleTracks = displayedTracks
            let libDur = libraryStats.totalDurationSeconds > 0
                ? libraryStats.totalDurationSeconds
                : libraryTracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
            let libBytes = libraryStats.totalBytes > 0
                ? libraryStats.totalBytes
                : libraryTracks.reduce(Int64(0)) { $0 + $1.fileSize }

            if !selectedIDs.isEmpty {
                let selectedSnapshot = selectedIDs.compactMap { tracksByID[$0] }
                let dur = selectedSnapshot.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                let bytes = selectedSnapshot.reduce(Int64(0)) { $0 + $1.fileSize }
                statusBarStats = StatusBarAggregateStats(
                    scope: .selection,
                    count: selectedIDs.count,
                    totalLibraryCount: totalLibraryCount,
                    durationSeconds: dur,
                    totalBytes: bytes
                )
            } else if currentDest == .albums || currentDest == .theater {
                statusBarStats = StatusBarAggregateStats(
                    scope: .library,
                    count: totalLibraryCount,
                    totalLibraryCount: totalLibraryCount,
                    durationSeconds: libDur,
                    totalBytes: libBytes
                )
            } else if isFiltered || (visibleTracks.count < totalLibraryCount && totalLibraryCount > 0) {
                let dur = visibleTracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                let bytes = visibleTracks.reduce(Int64(0)) { $0 + $1.fileSize }
                statusBarStats = StatusBarAggregateStats(
                    scope: .filtered,
                    count: visibleTracks.count,
                    totalLibraryCount: totalLibraryCount,
                    durationSeconds: dur,
                    totalBytes: bytes
                )
            } else {
                statusBarStats = StatusBarAggregateStats(
                    scope: .library,
                    count: totalLibraryCount,
                    totalLibraryCount: totalLibraryCount,
                    durationSeconds: libDur,
                    totalBytes: libBytes
                )
            }
            return
        }

        // Virtualized large-library path: single consistent aggregate off the main thread (H7, H8).
        let libraryDuration = libraryStats.totalDurationSeconds
        let libraryBytes = libraryStats.totalBytes
        let store = virtualizedTrackStore

        // Fast path: when <= 250 selected tracks all exist in full-Track caches (`tracksByID`/`queueTracksByID`/
        // `resolvedTrackCache` — never `TrackRowSummary`, which omits `fileSize`), compute totals synchronously in RAM.
        if !selectedIDs.isEmpty, selectedIDs.count <= 250 {
            var dur: Double = 0
            var bytes: Int64 = 0
            var allResident = true
            for id in selectedIDs {
                guard let track = tracksByID[id] ?? queueTracksByID[id] ?? resolvedTrackCache[id] else {
                    allResident = false
                    break
                }
                dur += track.effectiveDurationSeconds
                bytes += track.fileSize
            }
            if allResident {
                statusBarStats = StatusBarAggregateStats(
                    scope: .selection,
                    count: selectedIDs.count,
                    totalLibraryCount: totalLibraryCount,
                    durationSeconds: dur,
                    totalBytes: bytes
                )
                return
            }
        }

        // When virtualized table is disabled (Column Browser facets, Focus Filter, Playlists, Grouping),
        // aggregate the actual visible scope asynchronously instead of reporting whole-library totals.
        if !supportsVirtTable {
            if selectedIDs.isEmpty && (currentDest == .albums || currentDest == .theater) {
                statusBarStats = StatusBarAggregateStats(
                    scope: .library,
                    count: totalLibraryCount,
                    totalLibraryCount: totalLibraryCount,
                    durationSeconds: libraryDuration,
                    totalBytes: libraryBytes
                )
                return
            }
            if !selectedIDs.isEmpty {
                let capturedDisplayed = displayedTracks
                statusBarStatsTask = Task.detached(priority: .utility) { [weak self] in
                    let inMemorySelected = capturedDisplayed.filter { selectedIDs.contains($0.id) }
                    let stats: AppState.StatusBarAggregateStats
                    if inMemorySelected.count == selectedIDs.count && !inMemorySelected.isEmpty {
                        let dur = inMemorySelected.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                        let bytes = inMemorySelected.reduce(Int64(0)) { $0 + $1.fileSize }
                        stats = AppState.StatusBarAggregateStats(
                            scope: .selection,
                            count: inMemorySelected.count,
                            totalLibraryCount: totalLibraryCount,
                            durationSeconds: dur,
                            totalBytes: bytes
                        )
                    } else {
                        let agg = (try? await store.scopeAggregateStats(
                            query: "",
                            sourceID: nil,
                            selectedTrackIDs: selectedIDs,
                            virtualTags: vTags
                        )) ?? (count: selectedIDs.count, durationSeconds: 0, totalBytes: 0)
                        stats = AppState.StatusBarAggregateStats(
                            scope: .selection,
                            count: agg.count,
                            totalLibraryCount: totalLibraryCount,
                            durationSeconds: agg.durationSeconds,
                            totalBytes: agg.totalBytes
                        )
                    }
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, self.statusBarStatsGeneration == gen else { return }
                        self.statusBarStats = stats
                    }
                }
                return
            }
            let capturedDisplayed = displayedTracks
            statusBarStatsTask = Task.detached(priority: .utility) { [weak self] in
                let dur = capturedDisplayed.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                let bytes = capturedDisplayed.reduce(Int64(0)) { $0 + $1.fileSize }
                let scope: AppState.StatusBarAggregateStats.Scope = (isFiltered || capturedDisplayed.count < totalLibraryCount) ? .filtered : .library
                let stats = AppState.StatusBarAggregateStats(
                    scope: scope,
                    count: capturedDisplayed.count,
                    totalLibraryCount: totalLibraryCount,
                    durationSeconds: dur,
                    totalBytes: bytes
                )
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.statusBarStatsGeneration == gen else { return }
                    self.statusBarStats = stats
                }
            }
            return
        }

        if selectedIDs.isEmpty && !isFiltered && sourceID == nil {
            statusBarStats = StatusBarAggregateStats(
                scope: .library,
                count: totalLibraryCount,
                totalLibraryCount: totalLibraryCount,
                durationSeconds: libraryDuration,
                totalBytes: libraryBytes
            )
            return
        }

        statusBarStatsTask = Task.detached(priority: .utility) { [weak self] in
            let agg: (count: Int, durationSeconds: Double, totalBytes: Int64) = (try? await store.scopeAggregateStats(
                query: query,
                sourceID: sourceID,
                selectedTrackIDs: selectedIDs.isEmpty ? nil : selectedIDs,
                virtualTags: vTags
            )) ?? (count: selectedIDs.isEmpty ? totalLibraryCount : selectedIDs.count, durationSeconds: 0, totalBytes: 0)
            guard !Task.isCancelled else { return }
            let scope: AppState.StatusBarAggregateStats.Scope = !selectedIDs.isEmpty
                ? .selection
                : ((isFiltered || agg.count < totalLibraryCount) ? .filtered : .library)
            let stats = AppState.StatusBarAggregateStats(
                scope: scope,
                count: agg.count,
                totalLibraryCount: totalLibraryCount,
                durationSeconds: agg.durationSeconds,
                totalBytes: agg.totalBytes
            )
            await MainActor.run { [weak self] in
                guard let self, self.statusBarStatsGeneration == gen else { return }
                self.statusBarStats = stats
            }
        }
    }

    // MARK: - Shared Command Helpers (Status Bar, Toolbar Quick Commands & Shortcuts)

    public var isStatusBarShown: Bool { studioWorkspace.showStatusBar }

    public func setStatusBarVisible(_ show: Bool) {
        editWorkspace { $0.showStatusBar = show }
    }

    public var isAutoDJActive: Bool {
        autoDJRunState.isRunning
    }

    public func stopAutoDJ() {
        stopContinuousAutoDJ()
    }

    public var isEQEnabled: Bool { activeAutoEQRoute.effectiveEQEnabled }

    public func setEQEnabled(_ enabled: Bool) {
        setEqualizerMasterEnabled(enabled)
    }

    public func updateReplayGainSettings(_ settings: ReplayGainSettings) {
        preferences.replayGain = settings
        // The equalizer stays as it is: a preset of a genre or an output device may be on, or one the listener made.
        playbackEngine.applyPreferences(preferences, applyEQ: false)
        savePreferences()
    }

    public func stopPlayback() {
        stopAndSavePlace()
    }

    /// Stops the music and saves how far it got. The task ends when that is stored.
    @discardableResult
    func stopAndSavePlace() -> Task<Void, Never>? {
        if let primary = primaryState { return primary.stopAndSavePlace() }
        // Before the engine stops: afterwards it only knows 0:00.
        let saving = currentTrack.map { saveListeningState(of: $0) }
        playbackCommandCount &+= 1
        newPlayWish()
        stopNeedleDrop()
        cancelFadeOutAndStop(restoreVolume: true)
        stopEarMatchProbe()
        if activeAlbumSessionTracker != nil {
            endAlbumSessionOnInterrupt()
        }
        playbackEngine.stop()
        noteSelectionAtStop()
        playbackStatus = .stopped
        return saving
    }

    public func toggleMute() {
        isMuted.toggle()
    }

    /// DSD goes to the DAC untouched. A paused one does not lock the volume of the radio that plays instead.
    var isVolumeLocked: Bool {
        (primaryState ?? self).playbackEngine.isDoPActive && !internetRadioPlayer.isOn
    }

    public func setVolume(_ value: Float) {
        // DSD goes to the DAC untouched. A change here would do nothing now and surprise the listener on the next track.
        guard !isVolumeLocked else {
            showToast(AppVolumeFormatter.dsdVolumeLockedLabel)
            return
        }
        let wanted = min(1.0, max(0.0, value))
        if usesMacVolume {
            (primaryState ?? self).playbackEngine.setSystemOutputVolume(wanted)
        } else {
            volume = wanted
        }
    }

    // MARK: - Shared Command Dispatcher (Toolbar Quick Commands, Command Palette & Shortcuts)

    public func performCommand(_ command: SonoKeepCommandID, triggeredGlobally: Bool = false) {
        switch command {
        case .playPause: togglePlayPause()
        case .stop: answerPress(.stop)
        case .nextTrack: Task { await nextTrack() }
        case .previousTrack: Task { await previousTrack() }
        case .stopAfterCurrent: stopAfterCurrent.toggle()
        case .toggleShuffle:
            let all = ShuffleMode.allCases
            shuffleMode = all[((all.firstIndex(of: shuffleMode) ?? 0) + 1) % all.count]
        case .cycleRepeat:
            let all = RepeatMode.allCases
            repeatMode = all[((all.firstIndex(of: repeatMode) ?? 0) + 1) % all.count]
        case .volumeUp, .volumeDown:
            changeVolume(by: command == .volumeUp ? 0.05 : -0.05)
        case .toggleMute: toggleMute()
        case .seekForward5: seekRelative(by: 5)
        case .seekBackward5: seekRelative(by: -5)
        case .seekForward30: seekRelative(by: 30)
        case .seekBackward30: seekRelative(by: -30)
        case .speedIncrease: stepPlaybackSpeed(by: 0.05)
        case .speedDecrease: stepPlaybackSpeed(by: -0.05)
        case .speedReset: resetPlaybackSpeed()
        case .loveCurrentTrack:
            Task { await toggleLoveForCommand(triggeredGlobally: triggeredGlobally) }
        case .rate0: Task { await rateForCommand(0, triggeredGlobally: triggeredGlobally) }
        case .rateHalf: Task { await rateForCommand(10, triggeredGlobally: triggeredGlobally) }
        case .rate1: Task { await rateForCommand(20, triggeredGlobally: triggeredGlobally) }
        case .rate1Half: Task { await rateForCommand(30, triggeredGlobally: triggeredGlobally) }
        case .rate2: Task { await rateForCommand(40, triggeredGlobally: triggeredGlobally) }
        case .rate2Half: Task { await rateForCommand(50, triggeredGlobally: triggeredGlobally) }
        case .rate3: Task { await rateForCommand(60, triggeredGlobally: triggeredGlobally) }
        case .rate3Half: Task { await rateForCommand(70, triggeredGlobally: triggeredGlobally) }
        case .rate4: Task { await rateForCommand(80, triggeredGlobally: triggeredGlobally) }
        case .rate4Half: Task { await rateForCommand(90, triggeredGlobally: triggeredGlobally) }
        case .rate5: Task { await rateForCommand(100, triggeredGlobally: triggeredGlobally) }
        case .toggleSkipInAutomation:
            Task { await toggleSkipInAutomationForCommand(triggeredGlobally: triggeredGlobally) }
        case .toggleAutoDJ:
            if isAutoDJActive {
                stopAutoDJ()
            } else {
                Task { await startContinuousAutoDJ() }
            }
        case .openAutoDJRules:
            refreshAutoDJPreview()
            showAutoDJRulesPopover.toggle()
        case .showQueue: navigate(to: .playQueue)
        case .playNextSelection:
            guard !triggeredGlobally else { return }
            Task {
                let songs = await completeSelectedTracks()
                if !songs.isEmpty { playNext(songs) }
            }
        case .playLastSelection:
            guard !triggeredGlobally else { return }
            Task {
                let songs = await completeSelectedTracks()
                if !songs.isEmpty { appendToQueue(songs) }
            }
        case .clearQueue: clearQueue()
        case .addBookmark:
            // The station is heard. The bookmark went to the song that was paused for it.
            guard !isRadioPlayingInMenuBar else { return }
            Task { _ = await addBookmarkAtCurrentPosition() }
        case .showBookmarks:
            refreshBookmarksForCurrentTrack()
            showBookmarksPopover.toggle()
        case .focusSearch:
            NotificationCenter.default.post(name: Notification.Name("audio.sonokeep.focusSearch"), object: nil, userInfo: ["stateID": ObjectIdentifier(self)])
        case .openCommandPalette: isCommandPalettePresented.toggle()
        case .revealCurrentTrack:
            NotificationCenter.default.post(name: Notification.Name("audio.sonokeep.revealCurrentTrack"), object: nil, userInfo: ["stateID": ObjectIdentifier(self)])
        case .goToAllTracks: navigate(to: .allTracks)
        case .goToAlbums: navigate(to: .albums)
        case .goToArtists: navigate(to: .artists)
        case .goToFolders: navigate(to: .folders)
        case .goToInbox: navigate(to: .inbox)
        case .newWorkspaceTab: openNewTab()
        case .closeWorkspaceTab:
            if tabs.count > 1 { closeTab(id: activeTabID) }
        case .toggleSidebar: editDetails { $0.sidebar.toggle() }
        case .toggleColumnBrowser: if canToggleColumnBrowser { toggleStudioColumnBrowser() }
        case .toggleRightPanel: toggleStudioRightPanel()
        case .toggleStatusBar: editWorkspace { $0.showStatusBar.toggle() }
        case .openCustomisationStudio: studioPresented.toggle()
        case .switchRightPanelNextTab: cycleRightPanelTab(step: 1)
        case .switchRightPanelPreviousTab: cycleRightPanelTab(step: -1)
        case .switchLayout1: applyLayoutAtSlotIndex(0)
        case .switchLayout2: applyLayoutAtSlotIndex(1)
        case .switchLayout3: applyLayoutAtSlotIndex(2)
        case .switchLayout4: applyLayoutAtSlotIndex(3)
        case .toggleTheaterMode: toggleTheater()
        case .toggleMiniPlayer: toggleMiniPlayer()
        case .toggleMiniPlayerPin: togglePin()
        case .toggleFocusNowPlaying:
            if isInNowPlaying { exitNowPlaying() } else { enterNowPlaying() }
        case .openAudioOutput:
            refreshAudioDevices()
            showAudioOutputPopover.toggle()
        case .openEqualizer: navigate(to: .eqAndDSP)
        case .toggleEqualizer: setEQEnabled(!isEQEnabled)
        case .cycleReplayGain:
            let all = ReplayGainMode.allCases
            let nextIdx = ((all.firstIndex(of: preferences.replayGain.mode) ?? 0) + 1) % all.count
            var rg = preferences.replayGain
            rg.mode = all[nextIdx]
            updateReplayGainSettings(rg)
        case .openTagWorkbench: navigate(to: .tagWorkbench)
        case .openLibraryHealth: navigate(to: .libraryHealth)
        case .switchLibrary:
            openLibraryManager()
        }
    }

    private func applyLayoutAtSlotIndex(_ idx: Int) {
        guard savedLayouts.indices.contains(idx) else { return }
        applyLayout(savedLayouts[idx])
    }

    func editLook(previewLabel: String? = nil, _ change: (inout StudioAppearancePreferences) -> Void) {
        var next = studioAppearance
        change(&next)
        if !next.skin.isStudioPass { next.lastFreeSkin = next.skin }
        if !next.accentSource.isStudioPass { next.lastFreeAccent = next.accentSource }
        var draft = currentDraft
        draft.patch.appearance = next
        if let previewLabel {
            draft.previewLabel = previewLabel
        }
        draft.preservesActiveProfile = false
        draft.activeProfileID = nil
        editStudio(draft)
    }

    public func editArtworkFrame(_ frame: StudioArtworkFrameStyle) {
        var draft = currentDraft
        draft.syncedArtworkFrame = frame
        if frame.isStudioPass {
            draft.previewLabel = frame.displayName
        }
        draft.preservesActiveProfile = false
        draft.activeProfileID = nil
        editStudio(draft)
    }

    /// Applies one of the 4 curated Living Lookbook collections to cosmetic appearance and artwork frame only,
    /// leaving every functional workspace, sidebar, filter, text size, and density setting untouched.
    public func applyCollection(_ id: StudioCollectionID) {
        let recipe = StudioCollectionRecipe.recipe(for: id)
        var next = recipe.appliedAppearance(to: studioAppearance)
        if !next.skin.isStudioPass { next.lastFreeSkin = next.skin }
        if !next.accentSource.isStudioPass { next.lastFreeAccent = next.accentSource }
        var draft = currentDraft
        draft.patch.appearance = next
        draft.syncedArtworkFrame = recipe.artworkFrame
        draft.previewLabel = recipe.displayName
        draft.preservesActiveProfile = false
        draft.activeProfileID = nil
        editStudio(draft)
    }

    public func editWorkspace(_ change: (inout StudioWorkspaceExtensions) -> Void) {
        var next = studioWorkspace
        let previousViewMode = next.viewMode
        change(&next)
        let didChangeViewMode = (next.viewMode != previousViewMode)
        if !next.seekbarStyle.isStudioPass {
            next.lastFreeSeekbarStyle = next.seekbarStyle
        }
        next.rightPanelSlots = StudioWorkspaceExtensions.validatedRightPanelSlots(next.rightPanelSlots)
        var draft = currentDraft
        draft.patch.workspace = next
        if didChangeViewMode {
            draft.hasExplicitViewMode = true
        }
        editStudio(draft)
    }

    func editDetails(_ change: (inout StudioDraft) -> Void) {
        var draft = currentDraft
        let prevAppearance = draft.patch.appearance
        change(&draft)
        if draft.patch.appearance != prevAppearance {
            draft.preservesActiveProfile = false
            draft.activeProfileID = nil
        }
        editStudio(draft)
    }

    public func beginStudioPreview(_ patch: StudioPreviewPatch) {
        var draft = currentDraft
        if let a = patch.appearance {
            draft.patch.appearance = a
            draft.preservesActiveProfile = false
            draft.activeProfileID = nil
        }
        if let w = patch.workspace {
            draft.patch.workspace = w
            draft.hasExplicitViewMode = true
        }
        if let l = patch.listening { draft.patch.listening = l }
        draft.patch.activeStarterID = patch.activeStarterID
        editStudio(draft, preview: true)
    }

    func trySetup(_ setup: StudioStarterSetupID, accent: Bool, size: Bool) {
        var a = setup.appearance
        if accent { a.accentSource = studioAppearance.accentSource }
        a.lastFreeAccent = studioAppearance.lastFreeAccent
        a.lastFreeSkin = studioAppearance.lastFreeSkin
        var w = setup.workspace
        w.lastFreeSeekbarStyle = w.seekbarStyle.isStudioPass ? studioWorkspace.lastFreeSeekbarStyle : w.seekbarStyle
        var draft = currentDraft
        draft.patch = .init(appearance: a, workspace: w, listening: setup.listening, activeStarterID: setup)
        draft.name = setup.displayName
        draft.previewLabel = setup.displayName
        draft.filters = [.musicBeePowerDesk, .classicalArchive].contains(setup)
        draft.sidebar = setup != .minimalHiFiDeck
        draft.preservesActiveProfile = false
        draft.activeProfileID = nil
        draft.hasExplicitViewMode = true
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
        if let slots = next.patch.workspace?.rightPanelSlots {
            let currentHasInspector = studioWorkspace.rightPanelSlots.contains { slot in
                slot.tabs.contains { $0.content == .inspector }
            }
            let nextHasInspector = slots.contains { slot in
                slot.tabs.contains { $0.content == .inspector }
            }
            if currentHasInspector && !nextHasInspector {
                runGuardingUnsavedInspectorChanges(apply)
            } else {
                apply()
            }
        } else { apply() }
    }

    func discardStudioDraft() {
        studioPreviewPatch = nil
        studioDraft = nil
        studioHistory.removeAll()
        lastNonEmptyDraftRightPanel = nil
        if !hasStudioPassEntitlement {
            theaterPresented = false
            closePreviewCreatedTheaterTabs()
        }
    }

    var canUndoStudio: Bool {
        studioDraft != nil || !studioCommittedUndoStack.isEmpty
    }

    func undoStudio() {
        if studioDraft != nil {
            let nextDraft = studioHistory.last
            let currentHasInspector = studioWorkspace.rightPanelSlots.contains { slot in
                slot.tabs.contains { $0.content == .inspector }
            }
            let nextSlots = nextDraft?.patch.workspace?.rightPanelSlots ?? activeLayout.effectiveStudioExtensions.rightPanelSlots
            let nextHasInspector = nextSlots.contains { slot in
                slot.tabs.contains { $0.content == .inspector }
            }
            let performUndo = { [weak self] in
                guard let self else { return }
                self.studioDraft = self.studioHistory.popLast()
                self.studioPreviewPatch = self.studioDraft?.patch
                if self.studioDraft == nil {
                    self.lastNonEmptyDraftRightPanel = nil
                }
                if !self.canAccessTheater {
                    self.theaterPresented = false
                    self.closePreviewCreatedTheaterTabs()
                }
            }
            if currentHasInspector && !nextHasInspector {
                runGuardingUnsavedInspectorChanges(performUndo)
            } else {
                performUndo()
            }
            return
        }
        guard let entry = studioCommittedUndoStack.popLast() else { return }
        restoreStudioSnapshot(entry.snapshot, changedLayout: entry.changedLayout, removing: entry.addedLayoutID, recordUndoManager: false)
    }

    public func revertStudioPreview() {
        runGuardingUnsavedInspectorChanges { [weak self] in self?.discardStudioDraft() }
    }

    /// Computes the free-tier portion of the active draft so `Keep Free Changes` stays predictable and honest.
    private func resolvedFreeStudioDraft(from draft: StudioDraft) -> StudioDraft {
        var free = draft
        let baselineAppearance = preferences.effectiveStudioAppearance.resolvedForEntitlement(hasStudioPass: false)
        if var a = free.patch.appearance {
            let originalAppearance = a
            if a.skin.isStudioPass { a.lastFreeSkin = baselineAppearance.skin }
            if a.accentSource.isStudioPass { a.lastFreeAccent = baselineAppearance.accentSource }
            a.recentCustomHexes = baselineAppearance.recentCustomHexes
            let resolvedFree = a.resolvedForEntitlement(hasStudioPass: false)
            free.patch.appearance = resolvedFree
            if resolvedFree != originalAppearance {
                free.preservesActiveProfile = false
                free.activeProfileID = nil
            }
        }
        if let frame = free.syncedArtworkFrame, frame.isStudioPass {
            free.syncedArtworkFrame = nil
        }
        if let widget = free.syncedWidgetSkin, widget.isStudioPass {
            free.syncedWidgetSkin = nil
        }
        if var w = free.patch.workspace {
            let baselineWorkspace = activeLayout.effectiveStudioExtensions.resolvedForEntitlement(hasStudioPass: false)
            if w.seekbarStyle.isStudioPass { w.lastFreeSeekbarStyle = baselineWorkspace.seekbarStyle }
            free.patch.workspace = w.resolvedForEntitlement(hasStudioPass: false)
        }
        free.theater = false
        if let listening = free.patch.listening {
            let baselineListening = preferences.effectiveStudioListening.resolvedForEntitlement(hasStudioPass: false)
            let resolvedListening = listening.resolvedForEntitlement(hasStudioPass: false, baseline: baselineListening)
            free.patch.listening = resolvedListening == baselineListening ? nil : resolvedListening
        }
        free.patch.activeStarterID = nil
        // Preserve starter/import copy semantics when free workspace changes remain so we never overwrite the user's active layout.
        if let existingName = free.name, !existingName.isEmpty {
            let baselineWorkspace = activeLayout.effectiveStudioExtensions.resolvedForEntitlement(hasStudioPass: false)
            let hasFreeWorkspaceDiff = (free.patch.workspace != nil && free.patch.workspace != baselineWorkspace)
                || free.sidebar != activeLayout.showSidebar
                || free.filters != showColumnBrowser
                || free.columns != nil
            if !hasFreeWorkspaceDiff {
                free.name = nil
            }
        }
        return free
    }

    /// Human-readable summary of independent free changes that will remain if the user clicks `Keep Free Changes`.
    var freeStudioChangesSummary: [String] {
        guard let draft = studioDraft else { return [] }
        let free = resolvedFreeStudioDraft(from: draft)
        var items: [String] = []

        let baseApp = preferences.effectiveStudioAppearance.resolvedForEntitlement(hasStudioPass: false)
        if let a = free.patch.appearance {
            if a.skin != baseApp.skin { items.append(String(localized: "\(a.skin.displayName) theme")) }
            if a.scheme != baseApp.scheme { items.append(String(localized: "\(a.scheme.displayName) brightness")) }
            if a.accentSource != baseApp.accentSource { items.append(String(localized: "\(a.accentSource.displayName) accent")) }
            if a.artworkMatching != baseApp.artworkMatching, !a.artworkMatching.isStudioPassOnMac {
                items.append(String(localized: "Atmosphere: \(a.artworkMatching.displayName)"))
            }
            if a.coverCornerOverride != baseApp.coverCornerOverride, let corners = a.coverCornerOverride {
                items.append(String(localized: "\(corners.displayName) cover corners"))
            }
            if a.zebraStyle != baseApp.zebraStyle { items.append(String(localized: "Alternating rows: \(a.zebraStyle.displayName)")) }
            if a.accentScope != baseApp.accentScope { items.append(String(localized: "Accent scope: \(a.accentScope.displayName)")) }
            if a.waveformPresentation != baseApp.waveformPresentation {
                items.append(String(localized: "Waveform: \(a.waveformPresentation.displayName)"))
            }
        }

        if free.text != preferences.textSize { items.append(String(localized: "Text size: \(free.text.displayName)")) }
        if free.density != preferences.rowDensity { items.append(String(localized: "Row spacing: \(free.density.displayName)")) }

        let baseWork = activeLayout.effectiveStudioExtensions.resolvedForEntitlement(hasStudioPass: false)
        if free.sidebar != activeLayout.showSidebar { items.append(free.sidebar ? String(localized: "Show sidebar") : String(localized: "Hide sidebar")) }
        if free.filters != showColumnBrowser { items.append(free.filters ? String(localized: "Show Column Browser") : String(localized: "Hide Column Browser")) }
        if let w = free.patch.workspace {
            if w.viewMode != baseWork.viewMode { items.append(String(localized: "View: \(w.viewMode.displayName)")) }
            if w.rightPanelSlots != baseWork.rightPanelSlots {
                if let slot = w.rightPanelSlots.first {
                    items.append(String(localized: "Right panel: \(slot.content.displayName)"))
                } else {
                    items.append(String(localized: "Hide right panel"))
                }
            }
            if w.browserPlacement != baseWork.browserPlacement {
                items.append(String(localized: "Column Browser: \(w.browserPlacement.displayName)"))
            }
            if w.browserPresentation != baseWork.browserPresentation {
                items.append(String(localized: "Browser style: \(w.browserPresentation.displayName)"))
            }
            if w.browserFacetKeys != baseWork.browserFacetKeys { items.append(String(localized: "Column Browser panes")) }
            if w.showAlphabetIndex != baseWork.showAlphabetIndex {
                items.append(w.showAlphabetIndex ? String(localized: "Show Alphabet Index") : String(localized: "Hide Alphabet Index"))
            }
            if w.showStatusBar != baseWork.showStatusBar {
                items.append(w.showStatusBar ? String(localized: "Show Status Bar") : String(localized: "Hide Status Bar"))
            }
            if w.pinnedToolbarCommands != baseWork.pinnedToolbarCommands {
                items.append(String(localized: "Toolbar quick commands"))
            }
            if abs(w.albumCoverZoomPoints - baseWork.albumCoverZoomPoints) >= 1 {
                items.append(String(localized: "Cover size: \(Int(w.albumCoverZoomPoints)) pt"))
            }
            if w.albumCaptionTemplate != baseWork.albumCaptionTemplate {
                items.append(String(localized: "Album grid captions"))
            }
            if w.transportPlacement != baseWork.transportPlacement {
                items.append(String(localized: "Transport: \(w.transportPlacement.displayName)"))
            }
            if w.transportHeight != baseWork.transportHeight {
                items.append(String(localized: "Transport height: \(w.transportHeight.displayName)"))
            }
            if w.transportMetadata != baseWork.transportMetadata {
                items.append(String(localized: "Transport metadata: \(w.transportMetadata.preset.displayName)"))
            }
            if w.seekbarStyle != baseWork.seekbarStyle {
                items.append(String(localized: "Seekbar: \(w.seekbarStyle.displayName)"))
            }
            if w.transportExtras != baseWork.transportExtras { items.append(String(localized: "Transport controls")) }
            if w.hideEmptySidebarSections != baseWork.hideEmptySidebarSections {
                items.append(w.hideEmptySidebarSections ? String(localized: "Hide empty sidebar sections") : String(localized: "Show empty sidebar sections"))
            }
        }
        if free.columns != nil { items.append(String(localized: "Track columns")) }

        let baseListening = preferences.effectiveStudioListening.resolvedForEntitlement(hasStudioPass: false)
        if let l = free.patch.listening {
            if l.miniPlayerDock != baseListening.miniPlayerDock {
                items.append(String(localized: "Mini Player: \(l.miniPlayerDock.displayName)"))
            }
            if l.miniPlayerAlwaysOnTop != baseListening.miniPlayerAlwaysOnTop {
                items.append(l.miniPlayerAlwaysOnTop ? String(localized: "Mini Player always on top") : String(localized: "Mini Player normal window level"))
            }
            if l.miniPlayerShowQueue != baseListening.miniPlayerShowQueue {
                items.append(l.miniPlayerShowQueue ? String(localized: "Mini Player Up Next") : String(localized: "Hide Mini Player Up Next"))
            }
            if l.theaterUseNativeFullScreen != baseListening.theaterUseNativeFullScreen {
                items.append(String(localized: "Theater full-screen setting"))
            }
        }
        return items
    }

    public func keepFreeStudioChanges() {
        guard let draft = studioDraft else { return }
        let free = resolvedFreeStudioDraft(from: draft)
        let hasChanges = !freeStudioChangesSummary.isEmpty
        runGuardingUnsavedInspectorChanges { [weak self] in
            self?.discardStudioDraft()
            if hasChanges {
                self?.applyStudio(free)
            }
        }
    }

    public func commitStudioPreview() {
        guard let draft = studioDraft, !studioLocked else { return }
        discardStudioDraft()
        applyStudio(draft)
    }

    private func applyStudio(_ draft: StudioDraft) {
        guard hasStudioPassEntitlement || draft.additions.isEmpty else { return }
        let before = StudioUndoSnapshot(self)
        if let a = draft.patch.appearance {
            let beforeAppearance = preferences.effectiveStudioAppearance
            let persistedToSave: StudioAppearancePreferences
            if hasStudioPassEntitlement {
                persistedToSave = a
            } else {
                let existing = preferences.effectiveStudioAppearance
                let baseFree = existing.resolvedForEntitlement(hasStudioPass: false)
                let editedFree = a.resolvedForEntitlement(hasStudioPass: false)
                var merged = existing.mergingFreeChanges(from: editedFree, baselineFree: baseFree)
                if editedFree.artworkMatching != baseFree.artworkMatching,
                   !editedFree.artworkMatching.isStudioPassOnMac,
                   merged.artworkMatching != .fullAtmosphere {
                    merged.artworkMatching = editedFree.artworkMatching
                }
                persistedToSave = merged
            }
            preferences.studioAppearance = persistedToSave
            preferences.studioAppearanceUpdatedAt = Date()
            if draft.preservesActiveProfile {
                if let profileID = draft.activeProfileID,
                   preferences.syncedStudioProfiles.contains(where: { $0.id == profileID }) {
                    preferences.activeSyncedStudioProfileID = profileID
                } else {
                    preferences.activeSyncedStudioProfileID = nil
                }
            } else if persistedToSave != beforeAppearance {
                preferences.activeSyncedStudioProfileID = nil
            }
            let effective = persistedToSave.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
            preferences.themePreset = effective.skin.legacyFreeTheme
            if case .preset(let preset) = effective.accentSource { preferences.accentColor = preset.legacyFreeAccent }
            else { preferences.accentColor = .system }
        }
        if let frame = draft.syncedArtworkFrame, hasStudioPassEntitlement || !frame.isStudioPass {
            let previousFrame = preferences.syncedStudioArtworkFrame
            preferences.syncedStudioArtworkFrame = frame
            if !draft.preservesActiveProfile && frame != previousFrame {
                preferences.activeSyncedStudioProfileID = nil
            }
            preferences.studioAppearanceUpdatedAt = Date()
        }
        if let widgetSkin = draft.syncedWidgetSkin, hasStudioPassEntitlement || !widgetSkin.isStudioPass {
            preferences.syncedStudioWidgetSkin = widgetSkin
        }
        if let listening = draft.patch.listening {
            if hasStudioPassEntitlement {
                preferences.studioListening = listening
            } else {
                let existing = preferences.effectiveStudioListening
                let baseFree = existing.resolvedForEntitlement(hasStudioPass: false)
                preferences.studioListening = existing.mergingFreeChanges(
                    from: listening.resolvedForEntitlement(hasStudioPass: false, baseline: baseFree),
                    baselineFree: baseFree
                )
            }
        }
        preferences.textSize = draft.text
        preferences.rowDensity = draft.density
        let changedLayout = draft.patch.workspace != nil || draft.sidebar != activeLayout.showSidebar || draft.filters != showColumnBrowser || draft.columns != nil
        var addedLayoutID: UUID?
        if changedLayout {
            var layout = activeLayout
            layout.rightPanel = rightPanel
            layout.showSidebar = draft.sidebar
            layout.showColumnBrowser = draft.filters
            if let columns = draft.columns { layout.columns = columns }
            if let w = draft.patch.workspace {
                let mergedWorkspace: StudioWorkspaceExtensions
                if hasStudioPassEntitlement {
                    var clean = w
                    clean.rightPanelSlots = StudioWorkspaceExtensions.validatedRightPanelSlots(w.rightPanelSlots)
                    mergedWorkspace = clean
                } else {
                    let existing = layout.effectiveStudioExtensions
                    let baseFree = existing.resolvedForEntitlement(hasStudioPass: false)
                    mergedWorkspace = existing.mergingFreeChanges(
                        from: w.resolvedForEntitlement(hasStudioPass: false),
                        baselineFree: baseFree
                    )
                }
                layout.studioExtensions = mergedWorkspace
                let effectiveW = mergedWorkspace.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
                layout.columnBrowserPanes = effectiveW.browserFacetKeys.compactMap(BrowserPaneField.init(rawValue:))
                layout.rightPanel = effectiveW.panelMode
                if !mergedWorkspace.rightPanelSlots.isEmpty {
                    lastNonEmptyRightPanelByLayout[layout.id] = RememberedRightPanelArrangement(
                        slots: mergedWorkspace.rightPanelSlots,
                        splitFraction: mergedWorkspace.rightPanelSplitFraction
                    )
                }
            }
            if let name = draft.name {
                layout.id = UUID()
                layout.name = name
                layout.builtInKind = nil
                layout.sortOrder = savedLayouts.count + 100
                preferences.activeLayoutID = layout.id
                if let w = layout.studioExtensions, !w.rightPanelSlots.isEmpty {
                    lastNonEmptyRightPanelByLayout[layout.id] = RememberedRightPanelArrangement(
                        slots: w.rightPanelSlots,
                        splitFraction: w.rightPanelSplitFraction
                    )
                }
            }
            activeLayout = layout
            if draft.hasExplicitViewMode, let w = draft.patch.workspace {
                studioCenterOverride = w.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement).viewMode
            }
            let hasInspector = layout.effectiveStudioExtensions
                .resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
                .hasInspectorTab
            isSyncingRightPanel = true
            rightPanel = layout.rightPanel
            if showInspector != hasInspector {
                showInspector = hasInspector
            }
            isSyncingRightPanel = false
            showColumnBrowser = layout.showColumnBrowser
            persistActiveLayoutEdits()
            if draft.name != nil {
                addedLayoutID = layout.id
                // The first window has just saved it with its other changes.
                if isSecondaryWindow { updateSavedLayouts { try await $0.upsertSavedLayout(layout) } }
            }
        }
        saveStudioPreferences()
        let entry = StudioCommittedUndoEntry(snapshot: before, changedLayout: changedLayout, addedLayoutID: addedLayoutID)
        studioCommittedUndoStack = Array((studioCommittedUndoStack + [entry]).suffix(40))
        registerStudioUndo(before, changedLayout: changedLayout, removing: addedLayoutID, entryID: entry.id)
    }

    /// `removing` is the layout the undone step had added, `adding` the one a redo brings back.
    private func restoreStudioSnapshot(
        _ snapshot: StudioUndoSnapshot, changedLayout: Bool, removing: UUID? = nil, adding: WorkspaceLayout? = nil,
        recordUndoManager: Bool, entryID: UUID? = nil
    ) {
        runGuardingUnsavedInspectorChanges { [weak self] in
            guard let self else { return }
            let inverse = StudioUndoSnapshot(self)
            let removed = removing.flatMap { id in
                self.activeLayout.id == id ? self.activeLayout : self.savedLayouts.first { $0.id == id }
            }
            if let entryID {
                self.studioCommittedUndoStack.removeAll { $0.id == entryID }
            }
            if changedLayout {
                self.activeLayout = snapshot.layout
                self.studioCenterOverride = snapshot.center
                self.preferences.activeLayoutID = snapshot.layout.id
                let hasInspector = snapshot.layout.effectiveStudioExtensions
                    .resolvedForEntitlement(hasStudioPass: self.hasStudioPassEntitlement)
                    .hasInspectorTab
                self.isSyncingRightPanel = true
                self.rightPanel = snapshot.panel
                if self.showInspector != hasInspector {
                    self.showInspector = hasInspector
                }
                self.isSyncingRightPanel = false
                self.showColumnBrowser = snapshot.filters
                self.persistActiveLayoutEdits()
                if let removing {
                    // A window that still shows the layout would write it back with the next change.
                    for window in self.otherWindows where window.activeLayout.id == removing {
                        window.applyBuiltInLayout(.songs, persist: !window.isSecondaryWindow, recordUndo: false)
                    }
                    self.updateSavedLayouts { try await $0.deleteSavedLayout(id: removing) }
                } else if let adding {
                    self.updateSavedLayouts { try await $0.upsertSavedLayout(adding) }
                }
            }
            self.preferences.studioAppearance = snapshot.appearance
            self.preferences.studioAppearanceUpdatedAt = Date()
            self.preferences.studioListening = snapshot.listening
            self.preferences.textSize = snapshot.text
            self.preferences.rowDensity = snapshot.density
            self.preferences.themePreset = snapshot.legacy
            self.preferences.accentColor = snapshot.accent
            self.preferences.syncedStudioArtworkFrame = snapshot.syncedArtworkFrame
            self.preferences.syncedStudioWidgetSkin = snapshot.syncedWidgetSkin
            // Preserve the live profile catalog and tombstones across Undo so deleted profiles never resurrect.
            if let prevProfileID = snapshot.activeProfileID,
               self.preferences.syncedStudioProfiles.contains(where: { $0.id == prevProfileID }) {
                self.preferences.activeSyncedStudioProfileID = prevProfileID
            } else {
                self.preferences.activeSyncedStudioProfileID = nil
            }
            self.saveStudioPreferences()
            if recordUndoManager {
                self.registerStudioUndo(inverse, changedLayout: changedLayout, removing: adding?.id, adding: removed, entryID: nil)
            }
        }
    }

    /// Changes the list of layouts after everything that is still being written, and shows it in every window.
    private func updateSavedLayouts(_ change: @escaping @Sendable (LibraryDatabase) async throws -> Void) {
        let pending = (activeLayoutPersistTask, savedLayoutsTask)
        savedLayoutsTask = Task { [database] in
            await pending.0?.value
            await pending.1?.value
            try? await change(database)
            guard let layouts = try? await database.fetchSavedLayouts() else { return }
            self.savedLayouts = layouts
            self.primaryState?.savedLayouts = layouts
        }
    }

    private func registerStudioUndo(
        _ snapshot: StudioUndoSnapshot, changedLayout: Bool, removing: UUID? = nil, adding: WorkspaceLayout? = nil, entryID: UUID?
    ) {
        registerCustomisationUndo(actionName: String(localized: "Customize")) { state in
            state.restoreStudioSnapshot(
                snapshot, changedLayout: changedLayout, removing: removing, adding: adding, recordUndoManager: true, entryID: entryID
            )
        }
    }

    /// Applies an incoming SKS2 Studio Customisation update from a paired iPhone or iPad using LWW timestamp rules.
    /// Independently created cross-device Studio Profiles and deletion tombstones are merged deterministically by ID.
    /// Paid cosmetic fields remain dormant unless this Mac holds a Studio Pass entitlement.
    @discardableResult
    public func applyRemoteStudioCustomisation(_ incoming: SyncedStudioCustomisation) -> Bool {
        var didMergeProfiles = false
        let incomingProfiles = incoming.profiles ?? []
        let incomingTombstones = incoming.deletedProfileTombstones ?? [:]
        if !incomingProfiles.isEmpty || !incomingTombstones.isEmpty {
            let merged = StudioProfileDocument.mergeProfiles(
                local: preferences.syncedStudioProfiles,
                incoming: incomingProfiles,
                localTombstones: preferences.deletedSyncedStudioProfileTombstones,
                incomingTombstones: incomingTombstones
            )
            if merged.profiles != preferences.syncedStudioProfiles
                || merged.tombstones != preferences.deletedSyncedStudioProfileTombstones {
                preferences.syncedStudioProfiles = merged.profiles
                preferences.deletedSyncedStudioProfileTombstones = merged.tombstones
                didMergeProfiles = true
            }
        }
        if let activeID = preferences.activeSyncedStudioProfileID,
           !preferences.syncedStudioProfiles.contains(where: { $0.id == activeID }) {
            preferences.activeSyncedStudioProfileID = nil
            didMergeProfiles = true
        }

        let shouldApplyAppearance = SyncedStudioCustomisation.shouldApply(
            incoming: incoming,
            localUpdatedAt: preferences.studioAppearanceUpdatedAt,
            localOriginDeviceID: "mac"
        )
        guard shouldApplyAppearance || didMergeProfiles else {
            return false
        }

        if shouldApplyAppearance {
            preferences.studioAppearance = incoming.appearance
            preferences.studioAppearanceUpdatedAt = incoming.updatedAt
            if let profileID = incoming.activeProfileID,
               preferences.syncedStudioProfiles.contains(where: { $0.id == profileID }) {
                preferences.activeSyncedStudioProfileID = profileID
            } else {
                preferences.activeSyncedStudioProfileID = nil
            }
            if let frame = incoming.artworkFrame {
                preferences.syncedStudioArtworkFrame = frame
            }
            if let widgetSkin = incoming.widgetSkin {
                preferences.syncedStudioWidgetSkin = widgetSkin
            }
            let effective = incoming.appearance.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement)
            preferences.themePreset = effective.skin.legacyFreeTheme
            if case .preset(let preset) = effective.accentSource {
                preferences.accentColor = preset.legacyFreeAccent
            } else {
                preferences.accentColor = .system
            }
        }
        saveStudioPreferences()
        return true
    }

    // MARK: - Mac Synced Studio Profiles (Free for Everyone, Wi-Fi Synced Across Mac / iPhone / iPad)

    public var activeStudioProfileID: UUID? {
        if let draft = studioDraft {
            return draft.preservesActiveProfile ? draft.activeProfileID : nil
        }
        return preferences.activeSyncedStudioProfileID
    }

    /// Saves the Mac's current committed look as a cross-device `StudioProfileDocument`.
    /// Free for all users; syncs automatically with paired iPhone & iPad over local Wi-Fi.
    @discardableResult
    public func saveCurrentAsSyncedStudioProfile(
        named rawName: String,
        originDeviceID: String = "mac"
    ) -> StudioProfileDocument {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentLook = hasStudioPassEntitlement
            ? preferences.effectiveStudioAppearance
            : preferences.effectiveStudioAppearance.resolvedForEntitlement(hasStudioPass: false)
        let currentSeekbar = studioWorkspace.resolvedForEntitlement(hasStudioPass: hasStudioPassEntitlement).seekbarStyle
        let macOverride = StudioDeviceOverride(
            seekbarStyle: currentSeekbar,
            macDensityName: preferences.rowDensity.rawValue
        )
        let now = Date()
        let profile = StudioProfileDocument(
            name: trimmed.isEmpty ? currentLook.skin.shortName : trimmed,
            sharedAppearance: currentLook,
            artworkFrame: hasStudioPassEntitlement ? preferences.syncedStudioArtworkFrame : .clean,
            widgetSkin: hasStudioPassEntitlement || !preferences.syncedStudioWidgetSkin.isStudioPass
                ? preferences.syncedStudioWidgetSkin : .standard,
            macOverride: macOverride,
            updatedAt: now,
            originDeviceID: originDeviceID
        )
        preferences.deletedSyncedStudioProfileTombstones.removeValue(forKey: profile.id)
        preferences.syncedStudioProfiles.removeAll { $0.id == profile.id }
        preferences.syncedStudioProfiles.insert(profile, at: 0)
        preferences.activeSyncedStudioProfileID = profile.id
        preferences.studioAppearanceUpdatedAt = now
        saveStudioPreferences()
        return profile
    }

    /// Applies a saved cross-device Studio Profile on Mac.
    /// Free profiles commit immediately; profiles with Studio Pass cosmetics enter reversible Live Preview when unentitled.
    public func applySyncedStudioProfile(_ profile: StudioProfileDocument) {
        var look = profile.sharedAppearance
        look.lastFreeSkin = studioAppearance.lastFreeSkin
        look.lastFreeAccent = studioAppearance.lastFreeAccent

        var draft = currentDraft
        draft.patch.appearance = look
        if let macDensity = profile.macOverride?.macDensityName.flatMap(SKRowDensity.init(rawValue:)) {
            draft.density = macDensity
        }
        if let seekbar = profile.macOverride?.seekbarStyle, seekbar != studioWorkspace.seekbarStyle {
            var workspace = studioWorkspace
            workspace.seekbarStyle = seekbar
            if !seekbar.isStudioPass {
                workspace.lastFreeSeekbarStyle = seekbar
            }
            draft.patch.workspace = workspace
        }
        let effectiveFrame = profile.macOverride?.artworkFrame ?? profile.artworkFrame
        draft.syncedArtworkFrame = effectiveFrame
        draft.syncedWidgetSkin = profile.widgetSkin
        draft.previewLabel = profile.name
        draft.preservesActiveProfile = true
        draft.activeProfileID = profile.id

        let needsPreview = !hasStudioPassEntitlement
            && (!profile.paidFeatures(for: .macOS).isEmpty || !draft.additions.isEmpty)
        editStudio(draft, preview: needsPreview)
    }

    /// Creates a 100% free duplicate of a saved cross-device Studio Profile without activating paid cosmetics.
    /// Preserves the original profile and active selection; inserts duplicate at index 0.
    @discardableResult
    public func duplicateSyncedStudioProfile(
        id: UUID,
        originDeviceID: String = "mac"
    ) -> StudioProfileDocument? {
        guard let source = preferences.syncedStudioProfiles.first(where: { $0.id == id }) else {
            return nil
        }
        let now = Date()
        let existingNames = preferences.syncedStudioProfiles.map(\.name)
        let copy = source.duplicated(
            existingNames: existingNames,
            originDeviceID: originDeviceID,
            now: now
        )
        preferences.deletedSyncedStudioProfileTombstones.removeValue(forKey: copy.id)
        preferences.syncedStudioProfiles.insert(copy, at: 0)
        preferences.studioAppearanceUpdatedAt = now
        saveStudioPreferences()
        return copy
    }

    /// Renames a saved cross-device Studio Profile and bumps its LWW timestamp for Wi-Fi sync.
    @discardableResult
    public func renameSyncedStudioProfile(id: UUID, to rawName: String, originDeviceID: String = "mac") -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = preferences.syncedStudioProfiles.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let now = Date()
        preferences.syncedStudioProfiles[idx].name = trimmed
        preferences.syncedStudioProfiles[idx].updatedAt = now
        preferences.syncedStudioProfiles[idx].originDeviceID = originDeviceID
        preferences.studioAppearanceUpdatedAt = now
        saveStudioPreferences()
        return true
    }

    /// Deletes a saved Studio Profile and writes a sync tombstone so paired devices do not resurrect it.
    public func deleteSyncedStudioProfile(id: UUID) {
        let now = Date()
        preferences.syncedStudioProfiles.removeAll { $0.id == id }
        preferences.deletedSyncedStudioProfileTombstones[id] = now
        if preferences.activeSyncedStudioProfileID == id {
            preferences.activeSyncedStudioProfileID = nil
        }
        if studioDraft?.activeProfileID == id {
            studioDraft?.activeProfileID = nil
            studioDraft?.preservesActiveProfile = false
        }
        preferences.studioAppearanceUpdatedAt = now
        saveStudioPreferences()
    }
}

@MainActor
private enum StudioArtworkSeedCache {
    private static var storage: [String: ArtworkColorSeed] = [:]

    static func seed(for hash: String) -> ArtworkColorSeed? {
        storage[hash]
    }

    static func store(_ seed: ArtworkColorSeed, for hash: String) {
        if storage.count >= 256 {
            storage.removeAll(keepingCapacity: true)
        }
        storage[hash] = seed
    }
}

extension StudioWorkspaceExtensions {
    public var hasInspectorTab: Bool {
        rightPanelSlots.contains { slot in
            slot.tabs.contains { $0.content == .inspector }
        }
    }

    public var panelMode: RightPanelMode {
        if hasInspectorTab {
            return .artworkInspector
        }
        if rightPanelSlots.contains(where: { slot in slot.tabs.contains { $0.content == .upNext } }) {
            return .queue
        }
        if rightPanelSlots.contains(where: { slot in slot.tabs.contains { $0.content == .liveLyrics } }) {
            return .lyrics
        }
        return .none
    }
}

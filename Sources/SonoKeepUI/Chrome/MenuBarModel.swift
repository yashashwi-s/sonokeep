import Combine
import Foundation
import SonoKeepCore

/// Tells the menu bar when to rebuild. `AppState` publishes on every change of any of its values, many times during a
/// song or a scan. This publishes only when something the menus show is different.
@MainActor
public final class MenuBarModel: ObservableObject {
    /// Everything the menu bar reads from an `AppState` while it builds. A menu item that reads something new there
    /// needs it here too, or it keeps showing the old value.
    struct Contents: Equatable {
        // Player
        var isRadioPlaying: Bool
        var playbackStatus: PlaybackStatus
        var hasCurrentTrack: Bool
        var isQueueEmpty: Bool
        var stopAfterCurrent: Bool
        var stopAfterCurrentAlbum: Bool
        var isNeedleDropActive: Bool
        var preventIdleSleepDuringPlayback: Bool
        var keepPlayingInMenuBarOnClose: Bool
        var sleepTimerMode: SleepTimerMode
        var sleepTimerEnd: Date?
        var playbackSpeedBypassExplanation: String?
        var playbackSpeedRate: Double
        var preservePitchOnSpeedChange: Bool
        var hasLoopPoint: Bool
        var miniPlayerAlwaysOnTop: Bool
        var cursorFollowsPlayback: Bool
        var playbackFollowsCursor: Bool
        var autoSkipLowRatedInShuffle: Bool

        // Library and selection
        var shouldShowEmptyLibrary: Bool
        var hasSelection: Bool
        var loveTrackTitle: String
        var skipInAutomationTitle: String
        var hasBooklet: Bool
        var canExportYearInReview: Bool

        // Window
        var tabCount: Int
        var theaterPresented: Bool
        var workspaceComplexityMode: WorkspaceComplexityPreset
        var quickPeekHUDEnabled: Bool
        var isFilterBarShown: Bool
        var canToggleFilterBar: Bool
        var studioFilters: Bool
        var canToggleColumnBrowser: Bool
        var browserFacetKeys: [String]
        var virtualTags: [VirtualTagDefinition]
        var hasColumnBrowserSelections: Bool
        var isRightPanelVisible: Bool
        var panelMode: RightPanelMode
        var canCycleRightPanelTabs: Bool
        var canMoveRightPanelTabLeft: Bool
        var canMoveRightPanelTabRight: Bool
        var isStatusBarShown: Bool
        var textSize: SKTextSize
        var rowDensity: SKRowDensity
        var savedLayouts: [WorkspaceLayout]
        var effectiveActiveLayoutID: UUID
        var isInNowPlaying: Bool
        var activeLayoutName: String
        var isActiveLayoutBuiltIn: Bool
        var isActiveLayoutModified: Bool
        var shortcutAssignments: [String: ShortcutAssignment]
    }

    private struct SelectionDerivedKey: Equatable {
        let selectionRevision: Int
        let resolvedSelectedTracksRevision: Int
        let displayedTracksRevision: Int
        let libraryDataRevision: Int
        let bookletAvailabilityRevision: Int
        let tracksByIDCount: Int
        let queueTracksByIDCount: Int
        let resolvedTrackCacheCount: Int
        let currentTrackID: UUID?
        let currentTrackIsLoved: Bool?
        let currentTrackIsSkippedInAutomation: Bool?
        let currentTrackFilePath: String?
    }

    struct SelectionDerivedValues: Equatable {
        let hasSelection: Bool
        let loveTrackTitle: String
        let skipInAutomationTitle: String
        let hasBooklet: Bool
    }

    public private(set) weak var state: AppState?
    @Published private(set) var contents: Contents
    private var change: AnyCancellable?
    private var isRefreshScheduled = false
    private var cachedSelectionKey: SelectionDerivedKey?
    private var cachedSelectionValues: SelectionDerivedValues?
    internal var selectionDerivedRecomputeCountForTesting = 0

    init(state: AppState) {
        self.state = state
        let initialKey = Self.selectionDerivedKey(for: state)
        let initialValues = Self.computeSelectionDerivedValues(for: state)
        self.cachedSelectionKey = initialKey
        self.cachedSelectionValues = initialValues
        self.selectionDerivedRecomputeCountForTesting = 1
        contents = Contents(state, selectionDerived: initialValues)
        change = state.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }
    }

    private static func selectionDerivedKey(for state: AppState) -> SelectionDerivedKey {
        SelectionDerivedKey(
            selectionRevision: state.selectionRevision,
            resolvedSelectedTracksRevision: state.resolvedSelectedTracksRevision,
            displayedTracksRevision: state.selectedTrackIDs.isEmpty ? 0 : state.displayedTracksRevision,
            libraryDataRevision: state.libraryDataRevision,
            bookletAvailabilityRevision: state.bookletAvailabilityRevision,
            tracksByIDCount: state.tracksByID.count,
            queueTracksByIDCount: state.queueTracksByID.count,
            resolvedTrackCacheCount: state.resolvedTrackCache.count,
            currentTrackID: state.currentTrack?.id,
            currentTrackIsLoved: state.currentTrack?.isLoved,
            currentTrackIsSkippedInAutomation: state.currentTrack?.isSkippedInAutomation,
            currentTrackFilePath: state.currentTrack?.filePath
        )
    }

    private static func computeSelectionDerivedValues(for state: AppState) -> SelectionDerivedValues {
        let selected = state.selectedTracks
        let hasSelection = !selected.isEmpty
        let isLoved = selected.isEmpty ? state.currentTrack?.isLoved == true : selected.allSatisfy(\.isLoved)
        let loveTrackTitle = isLoved ? String(localized: "Unlove Track") : String(localized: "Love Track")
        let isSkipped = selected.isEmpty
            ? state.currentTrack?.isSkippedInAutomation == true
            : selected.allSatisfy(\.isSkippedInAutomation)
        let skipInAutomationTitle = isSkipped ? String(localized: "Allow in Automation") : String(localized: "Skip in Automation")
        return SelectionDerivedValues(
            hasSelection: hasSelection,
            loveTrackTitle: loveTrackTitle,
            skipInAutomationTitle: skipInAutomationTitle,
            hasBooklet: state.hasBookletForCurrentSelection
        )
    }

    private func selectionDerivedValues(for state: AppState) -> SelectionDerivedValues {
        let key = Self.selectionDerivedKey(for: state)
        if cachedSelectionKey == key, let cached = cachedSelectionValues {
            return cached
        }
        let values = Self.computeSelectionDerivedValues(for: state)
        cachedSelectionKey = key
        cachedSelectionValues = values
        selectionDerivedRecomputeCountForTesting += 1
        return values
    }

    /// `objectWillChange` comes before the change, and one action often makes several. One look after all of them.
    private func scheduleRefresh() {
        guard !isRefreshScheduled else { return }
        isRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isRefreshScheduled = false
            guard let state = self.state else { return }
            let now = Contents(state, selectionDerived: self.selectionDerivedValues(for: state))
            if now != self.contents { self.contents = now }
        }
    }
}

@MainActor
extension MenuBarModel.Contents {
    init(_ state: AppState, selectionDerived: MenuBarModel.SelectionDerivedValues? = nil) {
        let workspace = state.studioWorkspace
        let isInNowPlaying = state.isInNowPlaying
        let activeLayout = state.activeLayout
        let isBuiltIn = activeLayout.isBuiltIn
        // Compares whole layouts, and only a built-in one can be reset.
        let isModified = !isInNowPlaying && isBuiltIn && activeLayout.isModifiedFromDefault
        let hasTrack = state.currentTrack != nil
        let hasSelection = selectionDerived?.hasSelection ?? !state.selectedTracks.isEmpty
        let loveTrackTitle = selectionDerived?.loveTrackTitle ?? state.loveTrackMenuTitle
        let skipInAutomationTitle = selectionDerived?.skipInAutomationTitle ?? state.skipInAutomationMenuTitle
        let hasBooklet = selectionDerived?.hasBooklet ?? state.hasBookletForCurrentSelection
        let hasLoopPoint = state.abLoop.pointASeconds != nil || state.abLoop.pointBSeconds != nil
        let canExport = state.exportableYearInReviewReport != nil
        let isPanelVisible = !workspace.rightPanelSlots.isEmpty
        self.init(
            isRadioPlaying: state.isRadioPlayingInMenuBar,
            playbackStatus: state.playbackStatus,
            hasCurrentTrack: hasTrack,
            isQueueEmpty: state.queueTrackIDs.isEmpty,
            stopAfterCurrent: state.stopAfterCurrent,
            stopAfterCurrentAlbum: state.stopAfterCurrentAlbum,
            isNeedleDropActive: state.isNeedleDropActive,
            preventIdleSleepDuringPlayback: state.preventIdleSleepDuringPlayback,
            keepPlayingInMenuBarOnClose: state.keepPlayingInMenuBarOnClose,
            sleepTimerMode: state.sleepTimer.mode,
            sleepTimerEnd: state.sleepTimer.targetDate,
            playbackSpeedBypassExplanation: state.playbackSpeedBypassExplanation,
            playbackSpeedRate: state.playbackSpeedRate,
            preservePitchOnSpeedChange: state.preservePitchOnSpeedChange,
            hasLoopPoint: hasLoopPoint,
            miniPlayerAlwaysOnTop: state.studioListening.miniPlayerAlwaysOnTop,
            cursorFollowsPlayback: state.cursorFollowsPlayback,
            playbackFollowsCursor: state.playbackFollowsCursor,
            autoSkipLowRatedInShuffle: state.autoSkipLowRatedInShuffle,
            shouldShowEmptyLibrary: state.shouldShowEmptyLibrary,
            hasSelection: hasSelection,
            loveTrackTitle: loveTrackTitle,
            skipInAutomationTitle: skipInAutomationTitle,
            hasBooklet: hasBooklet,
            canExportYearInReview: canExport,
            tabCount: state.tabs.count,
            theaterPresented: state.theaterPresented || state.destination == .theater,
            workspaceComplexityMode: state.preferences.workspaceComplexityMode,
            quickPeekHUDEnabled: state.preferences.quickPeekHUDEnabled,
            isFilterBarShown: state.isFilterBarShown,
            canToggleFilterBar: state.canToggleFilterBar,
            studioFilters: state.studioFilters,
            canToggleColumnBrowser: state.canToggleColumnBrowser,
            browserFacetKeys: workspace.browserFacetKeys,
            virtualTags: state.virtualTags,
            hasColumnBrowserSelections: state.hasAnyColumnBrowserFilterSelections,
            isRightPanelVisible: isPanelVisible,
            panelMode: workspace.panelMode,
            canCycleRightPanelTabs: workspace.rightPanelSlots.contains(where: \.isTabbed),
            canMoveRightPanelTabLeft: state.canMoveActiveRightPanelTab(delta: -1),
            canMoveRightPanelTabRight: state.canMoveActiveRightPanelTab(delta: 1),
            isStatusBarShown: workspace.showStatusBar,
            textSize: state.studioText,
            rowDensity: state.studioDensity,
            savedLayouts: state.savedLayouts,
            effectiveActiveLayoutID: state.effectiveActiveLayoutID,
            isInNowPlaying: isInNowPlaying,
            activeLayoutName: activeLayout.displayName,
            isActiveLayoutBuiltIn: isBuiltIn,
            isActiveLayoutModified: isModified,
            shortcutAssignments: state.preferences.shortcutAssignments
        )
    }
}

extension AppState {
    public var isRadioPlayingInMenuBar: Bool {
        !isABXBlindSessionActive
            && internetRadioPlayer.activeStation != nil
            && (internetRadioPlayer.isPlaying || internetRadioPlayer.isBuffering)
    }

    public var loveTrackMenuTitle: String {
        let selected = selectedTracks
        let isLoved = selected.isEmpty ? currentTrack?.isLoved == true : selected.allSatisfy(\.isLoved)
        return isLoved ? String(localized: "Unlove Track") : String(localized: "Love Track")
    }

    public var skipInAutomationMenuTitle: String {
        let selected = selectedTracks
        let isSkipped = selected.isEmpty
            ? currentTrack?.isSkippedInAutomation == true
            : selected.allSatisfy(\.isSkippedInAutomation)
        return isSkipped ? String(localized: "Allow in Automation") : String(localized: "Skip in Automation")
    }

    /// The report the export command would use: only on the Year in Review page, and only once it is unlocked.
    public var exportableYearInReviewReport: YearInReviewReport? {
        guard destination == .insights(.yearInReview),
              let report = latestYearInReviewReport,
              YearInReviewGate.isUnlocked(report: report) else { return nil }
        return report
    }
}

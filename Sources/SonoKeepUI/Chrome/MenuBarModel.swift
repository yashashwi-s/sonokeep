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
        var showFocusBar: Bool
        var studioFilters: Bool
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

    public private(set) weak var state: AppState?
    @Published private(set) var contents: Contents
    private var change: AnyCancellable?
    private var isRefreshScheduled = false

    init(state: AppState) {
        self.state = state
        contents = Contents(state)
        change = state.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }
    }

    /// `objectWillChange` comes before the change, and one action often makes several. One look after all of them.
    private func scheduleRefresh() {
        guard !isRefreshScheduled else { return }
        isRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isRefreshScheduled = false
            guard let state = self.state else { return }
            let now = Contents(state)
            if now != self.contents { self.contents = now }
        }
    }
}

@MainActor
extension MenuBarModel.Contents {
    init(_ state: AppState) {
        let workspace = state.studioWorkspace
        let isInNowPlaying = state.isInNowPlaying
        let activeLayout = state.activeLayout
        let isBuiltIn = activeLayout.isBuiltIn
        // Compares whole layouts, and only a built-in one can be reset.
        let isModified = !isInNowPlaying && isBuiltIn && activeLayout.isModifiedFromDefault
        let hasTrack = state.currentTrack != nil
        let hasSelection = !state.selectedTracks.isEmpty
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
            loveTrackTitle: state.loveTrackMenuTitle,
            skipInAutomationTitle: state.skipInAutomationMenuTitle,
            hasBooklet: state.hasBookletForCurrentSelection,
            canExportYearInReview: canExport,
            tabCount: state.tabs.count,
            theaterPresented: state.theaterPresented || state.destination == .theater,
            workspaceComplexityMode: state.preferences.workspaceComplexityMode,
            quickPeekHUDEnabled: state.preferences.quickPeekHUDEnabled,
            showFocusBar: state.showFocusBar,
            studioFilters: state.studioFilters,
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

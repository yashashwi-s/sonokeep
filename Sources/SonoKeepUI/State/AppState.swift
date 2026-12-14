import AppKit
import Combine
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations

public struct LaunchOverrides: Sendable, Equatable {
    public var dataDirectory: URL?
    public var loadDemoLibrary: Bool
    public var scanFolderPath: String?
    public var suppressOnboarding: Bool

    public init(
        dataDirectory: URL? = nil,
        loadDemoLibrary: Bool = false,
        scanFolderPath: String? = nil,
        suppressOnboarding: Bool = false
    ) {
        self.dataDirectory = dataDirectory
        let trimmedScan = scanFolderPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveScan = (trimmedScan?.isEmpty == false) ? trimmedScan : nil
        self.scanFolderPath = effectiveScan
        // --scan-folder / MUSICBEE_SCAN_FOLDER must NEVER load the demo library
        self.loadDemoLibrary = (effectiveScan == nil) ? loadDemoLibrary : false
        self.suppressOnboarding = suppressOnboarding || self.loadDemoLibrary || (effectiveScan != nil)
    }

    public static func parse(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LaunchOverrides {
        var dataDir: URL?
        var loadDemo = false
        var scanFolder: String?
        var suppress = false

        func isTruthy(_ value: String?) -> Bool {
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
                return false
            }
            return raw == "1" || raw == "true" || raw == "yes"
        }

        if let envDataDir = (environment["SONOKEEP_DATA_DIR"] ?? environment["MUSICBEE_DATA_DIR"])?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envDataDir.isEmpty {
            dataDir = URL(fileURLWithPath: envDataDir, isDirectory: true)
        }
        if isTruthy(environment["SONOKEEP_DEMO_LIBRARY"]) || isTruthy(environment["MUSICBEE_DEMO_LIBRARY"]) {
            loadDemo = true
            suppress = true
        }
        if let envScan = (environment["SONOKEEP_SCAN_FOLDER"] ?? environment["MUSICBEE_SCAN_FOLDER"])?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envScan.isEmpty {
            scanFolder = envScan
            suppress = true
        }
        if isTruthy(environment["SONOKEEP_SUPPRESS_ONBOARDING"]) || isTruthy(environment["MUSICBEE_SUPPRESS_ONBOARDING"]) {
            suppress = true
        }

        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "--data-dir", idx + 1 < arguments.count {
                let val = arguments[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    dataDir = URL(fileURLWithPath: val, isDirectory: true)
                }
                idx += 2
                continue
            } else if arg.hasPrefix("--data-dir=") {
                let val = String(arg.dropFirst("--data-dir=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    dataDir = URL(fileURLWithPath: val, isDirectory: true)
                }
            } else if arg == "--demo-library" {
                loadDemo = true
                suppress = true
            } else if arg == "--scan-folder", idx + 1 < arguments.count {
                let val = arguments[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    scanFolder = val
                    suppress = true
                }
                idx += 2
                continue
            } else if arg.hasPrefix("--scan-folder=") {
                let val = String(arg.dropFirst("--scan-folder=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty {
                    scanFolder = val
                    suppress = true
                }
            } else if arg == "--suppress-onboarding" {
                suppress = true
            }
            idx += 1
        }

        return LaunchOverrides(
            dataDirectory: dataDir,
            loadDemoLibrary: loadDemo,
            scanFolderPath: scanFolder,
            suppressOnboarding: suppress
        )
    }
}

public struct PendingAlbumSelection: Equatable, Hashable, Sendable {
    public var album: String
    public var albumArtist: String

    public init(album: String, albumArtist: String) {
        self.album = album
        self.albumArtist = albumArtist
    }
}

@MainActor
public final class AppState: ObservableObject, SonoKeepAppCommandDelegate {
    public enum CredentialKey {
        public static let lastFMAPISecret = "lastfm.apiSecret"
        public static let lastFMSessionKey = "lastfm.sessionKey"
        public static let listenBrainzToken = "listenbrainz.token"
        public static let discogsPersonalToken = "discogs.personalToken"
    }

    internal final class ActiveDatabaseBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _database: LibraryDatabase
        init(_ database: LibraryDatabase) { self._database = database }
        var database: LibraryDatabase {
            get { lock.lock(); defer { lock.unlock() }; return _database }
            set { lock.lock(); _database = newValue; lock.unlock() }
        }
    }

    // MARK: - Core Services
    public let appDataDirectory: URL
    public internal(set) var activeLibraryDirectory: URL
    public internal(set) var albumNotesStore: LocalAlbumNotesStore
    public internal(set) var database: LibraryDatabase
    internal let activeDatabaseBox: ActiveDatabaseBox
    public internal(set) var virtualizedTrackStore: VirtualizedTrackStore
    public let playbackEngine: AudioPlaybackEngine
    public let nowPlayingController: NowPlayingController
    public let folderWatcher: FolderWatcher
    public let networkRendererDiscovery: NetworkRendererDiscovery
    public let queueManager: PlayQueueManager
    public internal(set) var safeTagWriter: SafeTagWriter
    public let autoDJEngine: AutoDJEngine
    public let smartPlaylistEvaluator: SmartPlaylistEvaluator
    public let musicBrainzClient: MusicBrainzClient
    public let discogsClient: DiscogsClient
    public let coverArtClient: CoverArtArchiveClient
    public let lyricsLookupClient: LyricsLookupClient
    public let autoTagMatcher: AutoTagMatcher
    public let lastFMClient: LastFMClient
    public let listenBrainzClient: ListenBrainzClient
    public let scrobbleManager: ScrobbleManager
    public let discordPresence: DiscordPresenceClient
    public let spotlightIndexer: SpotlightIndexer
    #if !MAC_APP_STORE
    public let cdRipperService: CDRipperService
    #endif

    // MARK: - Published Library State
    public static let defaultVirtualizationThreshold: Int = 10_000
    public var virtualizationThreshold: Int = AppState.defaultVirtualizationThreshold
    @Published public internal(set) var isVirtualizedLibraryMode: Bool = false
    @Published public private(set) var isHydratingLargeLibrary: Bool = false
    @Published public internal(set) var virtualizedRowCount: Int = 0
    internal var largeLibraryHydrationTask: Task<Void, Never>?
    internal var hydrationGeneration: UInt64 = 0

    /// P0-A: True ONLY when the catalog genuinely has 0 tracks (never true on 10k+ virtualized libraries before hydration).
    public var shouldShowEmptyLibrary: Bool {
        libraryStats.totalTracks == 0 && allTracks.isEmpty
    }
    @Published public private(set) var virtualizedQueryRevision: Int = 0
    @Published public var allTracks: [Track] = []
    @Published public var displayedTracks: [Track] = []
    @Published public var tracksByID: [UUID: Track] = [:]
    @Published public var sources: [LibrarySource] = []
    @Published public var manualPlaylists: [ManualPlaylist] = []
    @Published public var playlistFolders: [PlaylistFolder] = []
    @Published public var smartPlaylists: [SmartPlaylist] = []
    @Published public var virtualTags: [VirtualTagDefinition] = VirtualTagDefinition.builtIns
    @Published public var tagActionGroups: [TagActionGroup] = TagActionGroup.builtIns
    @Published public var savedLayouts: [WorkspaceLayout] = WorkspaceLayout.builtIns
    @Published public var activeLayout: WorkspaceLayout = WorkspaceLayout.canonicalBuiltIn(for: .songs) {
        didSet { if oldValue.id != activeLayout.id { studioCenterOverride = nil; discardStudioDraft() } }
    }
    @Published public var studioPreviewPatch: StudioPreviewPatch?
    @Published public var activeArtworkSeed: ArtworkColorSeed?
    @Published public internal(set) var hasStudioPassEntitlement = false {
        didSet {
            if !hasStudioPassEntitlement && oldValue {
                reconcileEntitlementTheaterAccess()
            }
        }
    }
    @Published public var theaterPresented = false
    @Published public var studioPresented = false
    @Published var theaterOriginTabID: UUID?
    @Published var pendingJumpToRowIndex: Int?
    @Published var studioCenterOverride: StudioLibraryViewMode?
    @Published var studioZone: StudioZone = .center
    @Published var studioTab: StudioTab = .look
    var studioInitialScrollAnchor: String? = nil
    @Published var studioDraft: StudioDraft?
    @Published var studioHistory: [StudioDraft] = []
    @Published var studioCommittedUndoStack: [StudioCommittedUndoEntry] = []
    var lastNonEmptyRightPanelByLayout: [UUID: RememberedRightPanelArrangement] = [:]
    var lastNonEmptyDraftRightPanel: RememberedRightPanelArrangement?
    var artworkSeedTask: Task<Void, Never>?
    @Published public var preferences: AppPreferences = AppPreferences()
    @Published public var libraryStats: LibraryStats = LibraryStats()
    @Published public var tagTransactions: [TagEditTransaction] = []
    @Published public var playHistory: [PlayHistoryEntry] = []
    @Published public var scrobbleQueue: [ScrobbleQueueItem] = []

    // MARK: - Navigation, Tabs, Focus & Selection
    @Published public var tabs: [WorkspaceTab]
    @Published public var activeTabID: UUID
    private var isSwitchingTabs: Bool = false
    private var customTitledTabIDs: Set<UUID> = []

    @Published public var destination: SidebarDestination = .allTracks {
        didSet {
            if destination != oldValue {
                studioCenterOverride = nil
                if !extraFacetSelections.isEmpty { extraFacetSelections.removeAll() }
            }
            if !isSwitchingTabs && !isRestoringSessionState && destination != oldValue {
                if !columnBrowserSelections.isEmpty {
                    columnBrowserSelections.removeAll()
                }
                switch (oldValue, destination) {
                case (_, .manualPlaylist):
                    if case .manualPlaylist = oldValue {
                        // Staying between manual playlists: reset to playlist order
                    } else {
                        previousNonPlaylistSortSpec = sortSpec
                    }
                    if sortSpec != TrackSortSpec(field: "trackNumber", ascending: true) {
                        sortSpec = TrackSortSpec(field: "trackNumber", ascending: true)
                    }
                case (.manualPlaylist, _):
                    if sortSpec.field == "trackNumber", let saved = previousNonPlaylistSortSpec {
                        sortSpec = saved
                    }
                default:
                    break
                }
            }
            syncActiveTab()
            recomputeDisplayedTracks()
            if destination != oldValue {
                scheduleSessionViewStatePersistence()
            }
        }
    }
    @Published public var pendingAlbumSelection: PendingAlbumSelection? = nil
    @Published public var pendingArtistName: String? = nil
    @Published public var pendingFolderPath: String? = nil
    @Published public var activeAutoDJSeed: AutoDJSeed? = nil
    private var previousNonPlaylistSortSpec: TrackSortSpec? = nil
    @Published public var searchQuery: String = "" {
        didSet {
            syncActiveTab()
            scheduleSearchRefresh()
        }
    }
    @Published public var focusFilter: FocusFilterState = FocusFilterState() {
        didSet {
            syncActiveTab()
            recomputeDisplayedTracks()
        }
    }
    @Published public var metadataPivotFilters: [MetadataPivotFilter] = [] {
        didSet {
            syncActiveTab()
            recomputeDisplayedTracks()
        }
    }
    @Published public var showFocusBar: Bool = false

    // MARK: - Wave 2: Power Controls & Playback Mastery State (All Free)
    @Published public var isRecordingShortcut: Bool = false
    @Published public var shortcutStatusError: String? = nil
    @Published public var autoDJRunState: AutoDJRunState = .inactive
    @Published public var radioWorkspaceMode: RadioWorkspaceMode = .seed
    @Published public var activeWeightedMixPresetID: UUID? = nil
    @Published public var autoDJPreviewTracks: [Track] = []
    @Published public var autoDJStatusMessage: String? = nil
    @Published public var autoDJConstraintNote: String? = nil
    @Published public var autoDJSourceWarnings: [String] = []
    @Published public var playbackSpeedRate: Double = 1.0
    @Published public var preservePitchOnSpeedChange: Bool = true
    @Published public var currentTrackBookmarks: [TrackBookmark] = []
    @Published public var allBookmarks: [TrackBookmark] = []
    @Published public var lastBookmarkConfirmation: TrackBookmark? = nil
    @Published public var showPlaybackSpeedPopover: Bool = false
    @Published public var showBookmarksPopover: Bool = false
    @Published public var showAutoDJRulesPopover: Bool = false
    @Published public var skippedInAutomationTrackIDs: Set<UUID> = []
    /// Optional test hooks allowing deterministic verification of macOS global shortcut transactional registration/rollback.
    public var globalShortcutRegistrarOverride: ((SonoKeepCommandID, ShortcutKeyCombo) -> Bool)? = nil
    public var globalShortcutUnregistrarOverride: ((SonoKeepCommandID) -> Void)? = nil
    var autoDJGeneration: UInt64 = 0
    var autoDJActivationTask: Task<AutoDJMixResult?, Never>?
    var autoDJPreviewTask: Task<Void, Never>?
    var bookmarkConfirmationDismissTask: Task<Void, Never>?

    /// Convenience computed state derived strictly from `autoDJRunState` (never true merely because a seed/mix is selected).
    public var isContinuousAutoDJEnabled: Bool {
        autoDJRunState.isRunning
    }

    // MARK: - Wave 3: Audiophile & Archivist Power Tools State (All Free)
    public enum EQConsoleTab: String, CaseIterable, Identifiable, Sendable {
        case equalizer
        case audioUnits
        case routing
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .equalizer: return "Equalizer"
            case .audioUnits: return "Audio Units"
            case .routing: return "Routing"
            }
        }
    }

    @Published public var eqConsoleTab: EQConsoleTab = .equalizer
    @Published public var availableAudioUnits: [AudioUnitComponentDescriptor] = []
    @Published public var isDiscoveringAudioUnits: Bool = false
    @Published public var audioUnitSlots: [AudioUnitChainSlot] = []
    @Published public var audioUnitMasterBypass: Bool = false
    @Published public var audioUnitOverloadWarning: String? = nil
    @Published public var activeAutoEQRoute: ResolvedAutoEQRoute = AutoEQRoutingResolver.resolve(
        deviceUID: nil,
        deviceName: nil,
        trackGenres: [],
        presets: EQPreset.builtIns,
        routing: .empty,
        isProtectedBypassed: false
    )
    @Published public var showAudioUnitPickerSheet: Bool = false
    @Published public var showAutoEQRoutingPopover: Bool = false
    @Published public var openRawTagsTrackID: UUID? = nil

    // C4 Multi-Library Switcher State
    @Published public var libraryCatalog: [LibraryCatalogEntry] = []
    @Published public var activeLibraryEntry: LibraryCatalogEntry? = nil
    @Published public internal(set) var activeLibraryGeneration: UInt64 = 0
    @Published public var showLibraryManagerSheet: Bool = false
    @Published public var pendingLibrarySwitchPrecheck: LibrarySwitchPrecheck? = nil
    @Published public var librarySwitchRecoveryError: String? = nil
    @Published public var isSwitchingLibrary: Bool = false
    @Published public var hasUnsavedWorkbenchDrafts: Bool = false
    @Published public var activeWriteOperationCount: Int = 0
    @Published public var isSyncingDevices: Bool = false
    private var activeDeviceSyncOperationCount: Int = 0
    private var isCompanionSyncActive: Bool = false
    /// Weak registry of every UndoManager (primary + secondary windows) that has registered library actions.
    internal var registeredUndoManagers: NSHashTable<UndoManager> = .weakObjects()
    /// Weak registry of live secondary browser window states so prechecks aggregate dirty drafts across ALL windows.
    internal var secondaryWindowStates: NSHashTable<AppState> = .weakObjects()

    /// True if the primary window OR any open secondary browser window has unsaved Inspector, Tag Workbench,
    /// or deferred first-edit policy prompt drafts.
    public var hasAnyWindowUnsavedEdits: Bool {
        if let primary = primaryState {
            return primary.hasAnyWindowUnsavedEdits
        }
        if hasUnsavedInspectorChanges || hasUnsavedWorkbenchDrafts || pendingFirstTagEditPrompt != nil {
            return true
        }
        return secondaryWindowStates.allObjects.contains {
            $0.hasUnsavedInspectorChanges || $0.hasUnsavedWorkbenchDrafts || $0.pendingFirstTagEditPrompt != nil
        }
    }

    /// Discards any pending deferred first-edit policy prompt or cover preview on this window (C4 library isolation).
    internal func discardPendingDeferredEditPrompts() {
        let completion = pendingFirstTagEditCompletion
        pendingFirstTagEditPrompt = nil
        pendingFirstTagEditCompletion = nil
        activeCoverPreview = nil
        activeCoverPreviewOnApplied = nil
        completion?(false)
    }

    /// Acquires a write-operation token mutually exclusive with `isSwitchingLibrary` (H7).
    /// Returns `false` if a library switch is currently in progress.
    public func beginWriteOperation() -> Bool {
        if let primary = primaryState {
            return primary.beginWriteOperation()
        }
        guard !isSwitchingLibrary else { return false }
        activeWriteOperationCount += 1
        return true
    }

    public func endWriteOperation() {
        if let primary = primaryState {
            primary.endWriteOperation()
            return
        }
        activeWriteOperationCount = max(0, activeWriteOperationCount - 1)
    }

    @discardableResult
    public func beginDeviceSyncOperation() -> Bool {
        if let primary = primaryState {
            return primary.beginDeviceSyncOperation()
        }
        guard !isSwitchingLibrary else { return false }
        activeDeviceSyncOperationCount += 1
        isSyncingDevices = (activeDeviceSyncOperationCount > 0) || isCompanionSyncActive
        return true
    }

    public func endDeviceSyncOperation() {
        if let primary = primaryState {
            primary.endDeviceSyncOperation()
            return
        }
        activeDeviceSyncOperationCount = max(0, activeDeviceSyncOperationCount - 1)
        isSyncingDevices = (activeDeviceSyncOperationCount > 0) || isCompanionSyncActive
    }

    public func setCompanionSyncActive(_ active: Bool) {
        if let primary = primaryState {
            primary.setCompanionSyncActive(active)
            return
        }
        if active && isSwitchingLibrary { return }
        guard isCompanionSyncActive != active else { return }
        isCompanionSyncActive = active
        isSyncingDevices = (activeDeviceSyncOperationCount > 0) || isCompanionSyncActive
    }

    internal func trackRegisteredUndoManager(_ manager: UndoManager?) {
        guard let manager else { return }
        if !registeredUndoManagers.contains(manager) {
            registeredUndoManagers.add(manager)
        }
    }

    internal func invalidateAllRegisteredUndoManagers() {
        undoManager?.removeAllActions()
        for manager in registeredUndoManagers.allObjects {
            manager.removeAllActions(withTarget: self)
            manager.removeAllActions()
        }
        registeredUndoManagers.removeAllObjects()
        undoTransactionStackByManager.removeAll()
        pendingAfterRestoreCallbacks.removeAll()
    }
    /// Optional test hook allowing deterministic simulation of a failing destination library open to test rollback recovery.
    public var libraryOpenValidatorOverride: ((URL) throws -> Void)? = nil
    /// Optional deterministic test hook invoked inside `switchLibrary` right before tearing down the outgoing library's companion sync server.
    public var onBeforeSwitchTeardownForTesting: (@MainActor () async -> Void)? = nil
    /// Optional deterministic test hook invoked inside `handleFileWatchEvent` after off-main disk parsing and before DB write/UI publish.
    internal var onBeforeFileWatchPublishForTesting: (@MainActor () async -> Void)? = nil
    #if os(macOS)
    internal var audioUnitEditorWindows: [UUID: AnyObject] = [:]
    #endif
    @Published public var selectedTrackIDs: Set<UUID> = [] {
        didSet {
            if selectedTrackIDs != oldValue {
                refreshResolvedSelectedTracksIfNeeded()
            }
        }
    }
    /// A resolved queue entry paired with its exact 0-based index in `queueTrackIDs`.
    public struct QueuedTrackItem: Identifiable, Equatable, Sendable {
        public let queueIndex: Int
        public let track: Track
        public var id: Int { queueIndex }

        public init(queueIndex: Int, track: Track) {
            self.queueIndex = queueIndex
            self.track = track
        }
    }

    /// Audit #1: Bounded cache of resolved full `Track` records for queued, current, and selected rows
    /// that survives `reloadTracksFromDatabase()` in virtualized 10k+ library mode.
    internal var resolvedTrackCache: [UUID: Track] = [:]
    @Published public internal(set) var resolvedSelectedTracks: [Track] = []
    private var selectionResolutionTask: Task<Void, Never>?
    private var pendingSelectionResolutionTask: Task<Void, Never>?
    private var pendingSelectionResolutionToken: UInt64 = 0
    /// Published cache of hydrated `Track` records for the active playback queue so Gallery, Focus,
    /// Transport Bar Up Next, and Play Queue render titles/artists/durations even when `tracksByID`
    /// is empty on a fresh-launch 10,000+ virtualized library.
    @Published public internal(set) var queueTracksByID: [UUID: Track] = [:]
    private var queueHydrationTask: Task<Void, Never>?
    private var inFlightQueueHydrationIDs: Set<UUID> = []
    private var inFlightQueueHydrationBatchByID: [UUID: (token: UInt64, task: Task<Void, Never>)] = [:]
    private var nextQueueHydrationBatchToken: UInt64 = 0
    internal var queueHydrationDBFetchCount: Int = 0
    @Published var extraFacetSelections: [String: Set<String>] = [:] {
        didSet { if oldValue != extraFacetSelections { recomputeDisplayedTracks() } }
    }

    nonisolated static func extraValues(_ key: String, _ track: Track, _ tags: [VirtualTagDefinition]) -> [String] {
        let name = String(key.split(separator: ":", maxSplits: 1).last ?? "")
        if key.hasPrefix("virtual:"), let def = tags.first(where: { $0.key == name }) {
            return [VirtualTagEngine.shared.evaluate(definition: def, for: track)]
        }
        return track.customFields[name] ?? []
    }

    @Published public var columnBrowserSelections: [BrowserPaneField: Set<String>] = [:] {
        didSet {
            syncActiveTab()
            if oldValue != columnBrowserSelections {
                recomputeDisplayedTracks()
            }
        }
    }
    @Published public var sortSpec: TrackSortSpec = TrackSortSpec(field: "album", ascending: true) {
        didSet {
            recomputeDisplayedTracks()
            if sortSpec != oldValue {
                scheduleSessionViewStatePersistence()
            }
        }
    }
    @Published public var showColumnBrowser: Bool = true {
        didSet {
            if showColumnBrowser != oldValue {
                recomputeDisplayedTracks()
                scheduleSessionViewStatePersistence()
            }
        }
    }
    private var isSyncingRightPanel: Bool = false
    @Published public var rightPanel: RightPanelMode = .none {
        didSet {
            guard rightPanel != oldValue else { return }
            if rightPanel != .none {
                lastNonNoneRightPanel = rightPanel
            }
            if !isSyncingRightPanel {
                isSyncingRightPanel = true
                let nextShowInspector = (rightPanel == .artworkInspector)
                if showInspector != nextShowInspector {
                    showInspector = nextShowInspector
                }
                isSyncingRightPanel = false
            }
            scheduleSessionViewStatePersistence()
        }
    }
    @Published public var lastNonNoneRightPanel: RightPanelMode = .artworkInspector
    @Published public var showInspector: Bool = false {
        didSet {
            guard showInspector != oldValue else { return }
            if !isSyncingRightPanel {
                isSyncingRightPanel = true
                if showInspector {
                    rightPanel = .artworkInspector
                } else if rightPanel == .artworkInspector {
                    rightPanel = .none
                }
                isSyncingRightPanel = false
            }
            scheduleSessionViewStatePersistence()
        }
    }
    @Published public var isColumnConfigSheetPresented: Bool = false
    @Published public var isManageLayoutsSheetPresented: Bool = false
    @Published public var isSidebarCustomizationSheetPresented: Bool = false
    @Published public var hasUnsavedInspectorChanges: Bool = false
    internal let inspectorTagsDraftCoordinator = InspectorTagsDraftCoordinator()
    public var inspectorUnsavedTransitionHandler: ((@escaping @MainActor () -> Void) -> Void)? = nil
    public var pendingInspectorGuardedAction: (@MainActor () -> Void)? = nil

    public struct StatusBarAggregateStats: Equatable, Sendable {
        public enum Scope: Equatable, Sendable { case selection, filtered, library }
        public let scope: Scope
        public let count: Int
        public let totalLibraryCount: Int
        public let durationSeconds: Double
        public let totalBytes: Int64

        public static let empty = StatusBarAggregateStats(
            scope: .library,
            count: 0,
            totalLibraryCount: 0,
            durationSeconds: 0,
            totalBytes: 0
        )
    }

    @Published public var statusBarStats: StatusBarAggregateStats = .empty
    @Published public var previewCreatedTheaterTabIDs: Set<UUID> = []
    @Published public var focusedRightPanelSlotIndex: Int = 0
    @Published public var focusedStudioRightSlot: Int? = nil
    internal var statusBarStatsTask: Task<Void, Never>?
    internal var statusBarStatsGeneration: UInt64 = 0

    public struct NowPlayingReturnSnapshot: Equatable, Sendable {
        public let activeLayoutID: UUID
        public let activeLayoutPreset: SKLayoutPreset
        public let destination: SidebarDestination
        public let showColumnBrowser: Bool
        public let showInspector: Bool
        public let rightPanel: RightPanelMode
        public let selectedTrackIDs: Set<UUID>

        public init(
            activeLayoutID: UUID = WorkspaceLayout.songsID,
            activeLayoutPreset: SKLayoutPreset,
            destination: SidebarDestination,
            showColumnBrowser: Bool,
            showInspector: Bool,
            rightPanel: RightPanelMode? = nil,
            selectedTrackIDs: Set<UUID>
        ) {
            self.activeLayoutID = activeLayoutID
            self.activeLayoutPreset = activeLayoutPreset
            self.destination = destination
            self.showColumnBrowser = showColumnBrowser
            self.showInspector = showInspector
            self.rightPanel = rightPanel ?? (showInspector ? .artworkInspector : .none)
            self.selectedTrackIDs = selectedTrackIDs
        }
    }
    @Published public private(set) var nowPlayingReturnSnapshot: NowPlayingReturnSnapshot? = nil
    @Published public private(set) var isInNowPlayingMode: Bool = false
    public var isInNowPlaying: Bool { isInNowPlayingMode || preferences.activeLayoutPreset == .focus }
    public var effectiveActiveLayoutID: UUID { isInNowPlaying ? WorkspaceLayout.nowPlayingID : activeLayout.id }
    @Published public var inspectorTab: InspectorTab = .tags
    @Published public var workbenchTab: WorkbenchToolTab = .findReplace

    // MARK: - Isolated High-Frequency & Bounded Cache Subsystems
    public let playbackProgress: PlaybackProgressState
    public let artworkCache: ArtworkImageCache
    @Published public var artworkCacheRevision: Int = 0
    public let reviewPromptManager: ReviewPromptManager

    public var nonSampleTrackCount: Int {
        if isVirtualizedLibraryMode {
            return libraryStats.totalTracks
        }
        return allTracks.reduce(0) { count, track in
            count + (isSampleLibraryTrack(track) ? 0 : 1)
        }
    }

    public var supportsVirtualizedTableForCurrentDestination: Bool {
        guard isVirtualizedLibraryMode else { return false }
        guard (activeLayout.groupByField?.isEmpty ?? true) else { return false }
        guard !focusFilter.isActive else { return false }
        guard metadataPivotFilters.isEmpty else { return false }
        guard !(studioFilters && (columnBrowserSelections.values.contains { !$0.isEmpty } || extraFacetSelections.values.contains { !$0.isEmpty })) else { return false }
        switch destination {
        case .allTracks, .recentlyAdded, .source:
            return true
        default:
            return false
        }
    }

    public var virtualizedActiveSourceID: UUID? {
        if case .source(let sid) = destination { return sid }
        return nil
    }

    public var virtualizedActiveSortSpec: TrackSortSpec {
        if case .recentlyAdded = destination {
            return TrackSortSpec(field: "dateAdded", ascending: false)
        }
        return sortSpec
    }

    public var effectiveDisplayedTrackCount: Int {
        supportsVirtualizedTableForCurrentDestination ? virtualizedRowCount : displayedTracks.count
    }

    internal func cacheResolvedTrack(_ track: Track) {
        if resolvedTrackCache.count > 2_500 {
            let keepIDs = Set(queueTrackIDs)
                .union(selectedTrackIDs)
                .union(currentTrack.map { [$0.id] } ?? [])
            resolvedTrackCache = resolvedTrackCache.filter { keepIDs.contains($0.key) }
        }
        resolvedTrackCache[track.id] = track
    }

    internal func cacheResolvedTracks(_ tracks: [Track]) {
        for t in tracks { cacheResolvedTrack(t) }
    }

    /// Tracks an in-flight virtualized table row-index selection resolution (e.g. Shift-click across
    /// uncached pages) so menu-bar commands can await the finalized selection instead of acting on stale IDs.
    public func beginPendingSelectionResolution(_ work: @escaping @MainActor () async -> Void) {
        pendingSelectionResolutionTask?.cancel()
        pendingSelectionResolutionToken &+= 1
        let token = pendingSelectionResolutionToken
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.pendingSelectionResolutionToken == token {
                    self.pendingSelectionResolutionTask = nil
                }
            }
            await work()
        }
        pendingSelectionResolutionTask = task
    }

    public func cancelPendingSelectionResolution() {
        pendingSelectionResolutionTask?.cancel()
        pendingSelectionResolutionToken &+= 1
        pendingSelectionResolutionTask = nil
    }

    public var hasPendingSelectionResolution: Bool {
        pendingSelectionResolutionTask != nil
    }

    /// Awaits any in-flight table selection resolution before returning the finalized `selectedTrackIDs`.
    public func awaitResolvedSelectedTrackIDs() async -> Set<UUID> {
        while let task = pendingSelectionResolutionTask {
            let tokenBefore = pendingSelectionResolutionToken
            await task.value
            if pendingSelectionResolutionToken == tokenBefore {
                break
            }
        }
        return selectedTrackIDs
    }

    /// Menu-bar Rate action helper: awaits any in-flight Shift-click selection resolution before rating,
    /// falling back to `currentTrack` only when no row selection exists.
    public func rateCurrentSelection(_ rating: Int) async {
        let selectedSet = await awaitResolvedSelectedTrackIDs()
        if !selectedSet.isEmpty {
            let ids = await resolveOrderedTrackIDs(matching: selectedSet)
            guard !ids.isEmpty else { return }
            await setTracksRating(trackIDs: ids, rating: rating)
        } else if let current = currentTrack {
            await setTracksRating(trackIDs: [current.id], rating: rating)
        }
    }

    /// Menu-bar Toggle Love action helper: awaits any in-flight Shift-click selection resolution before toggling,
    /// falling back to `currentTrack` only when no row selection exists.
    public func toggleLoveCurrentSelection() async {
        let selectedSet = await awaitResolvedSelectedTrackIDs()
        if !selectedSet.isEmpty {
            let resolved = await resolveOrderedTracks(matching: selectedSet)
            guard !resolved.isEmpty else { return }
            let newState = !resolved.allSatisfy(\.isLoved)
            await setTracksLoved(trackIDs: resolved.map(\.id), isLoved: newState)
        } else if let current = currentTrack {
            await setTracksLoved(trackIDs: [current.id], isLoved: !current.isLoved)
        }
    }

    internal func refreshResolvedSelectedTracksIfNeeded() {
        selectionResolutionTask?.cancel()
        guard !selectedTrackIDs.isEmpty else {
            if !resolvedSelectedTracks.isEmpty { resolvedSelectedTracks = [] }
            return
        }
        guard isVirtualizedLibraryMode && displayedTracks.isEmpty else {
            if !resolvedSelectedTracks.isEmpty { resolvedSelectedTracks = [] }
            return
        }
        let targetSet = selectedTrackIDs
        let capturedSort = virtualizedActiveSortSpec
        let capturedQuery = searchQuery
        let capturedSourceID = virtualizedActiveSourceID
        let capturedVTags = virtualTags
        let store = self.virtualizedTrackStore
        let db = self.database
        selectionResolutionTask = Task { [weak self] in
            var orderedIDs = (try? await store.orderedTrackIDs(
                matching: targetSet,
                sort: capturedSort,
                query: capturedQuery,
                sourceID: capturedSourceID,
                virtualTags: capturedVTags
            )) ?? []
            if orderedIDs.count < targetSet.count {
                let leftover = targetSet.subtracting(orderedIDs)
                if !leftover.isEmpty,
                   let extra = try? await store.orderedTrackIDs(
                       matching: leftover,
                       sort: capturedSort,
                       query: "",
                       sourceID: nil,
                       virtualTags: capturedVTags
                   ) {
                    orderedIDs.append(contentsOf: extra)
                }
            }
            guard !Task.isCancelled else { return }

            let resolved: [Track]
            if orderedIDs.isEmpty {
                resolved = []
            } else {
                // Check MainActor caches first, then fetch only missing rows from SQLite while preserving orderedIDs order
                let (cachedMap, missingIDs): ([UUID: Track], [UUID]) = await MainActor.run { [weak self] in
                    guard let self else { return ([:], orderedIDs) }
                    var found: [UUID: Track] = [:]
                    found.reserveCapacity(orderedIDs.count)
                    var missing: [UUID] = []
                    for id in orderedIDs {
                        if let cached = self.tracksByID[id] ?? self.queueTracksByID[id] ?? self.resolvedTrackCache[id] {
                            found[id] = cached
                        } else {
                            missing.append(id)
                        }
                    }
                    return (found, missing)
                }
                guard !Task.isCancelled else { return }
                var combined = cachedMap
                if !missingIDs.isEmpty, let fetched = try? await db.fetchTracks(ids: missingIDs) {
                    for t in fetched { combined[t.id] = t }
                }
                resolved = orderedIDs.compactMap { combined[$0] }
            }

            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.selectedTrackIDs == targetSet,
                      self.virtualizedActiveSortSpec == capturedSort,
                      self.searchQuery == capturedQuery,
                      self.virtualizedActiveSourceID == capturedSourceID else { return }
                self.cacheResolvedTracks(resolved)
                self.resolvedSelectedTracks = resolved
            }
        }
    }

    /// Resolves `ids` into exact on-screen order matching the active table (`displayedTracks` when
    /// non-virtualized, or SQLite `ORDER BY` via `VirtualizedTrackStore` when virtualized — even
    /// for 600+ rows not resident in the page cache). Any selected IDs outside the active search/source
    /// filter are appended in plain sort order instead of being silently dropped.
    public func resolveOrderedTrackIDs(
        matching ids: Set<UUID>,
        sort: TrackSortSpec? = nil,
        query: String? = nil,
        sourceID: UUID? = nil
    ) async -> [UUID] {
        guard !ids.isEmpty else { return [] }
        let effectiveSort = sort ?? virtualizedActiveSortSpec

        var ordered: [UUID]
        if !supportsVirtualizedTableForCurrentDestination && !displayedTracks.isEmpty {
            ordered = displayedTracks.compactMap { ids.contains($0.id) ? $0.id : nil }
            if ordered.count == ids.count {
                return ordered
            }
        } else {
            let effectiveQuery = query ?? searchQuery
            let effectiveSourceID = sourceID ?? virtualizedActiveSourceID
            ordered = (try? await virtualizedTrackStore.orderedTrackIDs(
                matching: ids,
                sort: effectiveSort,
                query: effectiveQuery,
                sourceID: effectiveSourceID,
                virtualTags: virtualTags
            )) ?? []
        }

        guard ordered.count < ids.count else { return ordered }
        let leftover = ids.subtracting(ordered)
        guard !leftover.isEmpty else { return ordered }
        let leftoverOrdered = (try? await virtualizedTrackStore.orderedTrackIDs(
            matching: leftover,
            sort: effectiveSort,
            query: "",
            sourceID: nil,
            virtualTags: virtualTags
        )) ?? []
        if !leftoverOrdered.isEmpty {
            ordered.append(contentsOf: leftoverOrdered)
        }
        return ordered
    }

    /// Resolves `ids` into full `Track` records in exact on-screen order.
    public func resolveOrderedTracks(
        matching ids: Set<UUID>,
        sort: TrackSortSpec? = nil,
        query: String? = nil,
        sourceID: UUID? = nil
    ) async -> [Track] {
        let orderedIDs = await resolveOrderedTrackIDs(
            matching: ids,
            sort: sort,
            query: query,
            sourceID: sourceID
        )
        return await resolveFullTracks(ids: orderedIDs)
    }

    /// Plays `ids` in exact on-screen order (works in both virtualized 10k+ and standard modes).
    public func playSelectedTrackIDs(
        _ ids: Set<UUID>,
        sort: TrackSortSpec? = nil,
        query: String? = nil,
        sourceID: UUID? = nil
    ) async {
        let ordered = await resolveOrderedTracks(
            matching: ids,
            sort: sort,
            query: query,
            sourceID: sourceID
        )
        guard !ordered.isEmpty else { return }
        await playTracks(ordered)
    }

    /// Inserts `ids` into Play Next in exact on-screen order.
    public func playNextSelectedTrackIDs(
        _ ids: Set<UUID>,
        sort: TrackSortSpec? = nil,
        query: String? = nil,
        sourceID: UUID? = nil
    ) async {
        let ordered = await resolveOrderedTracks(
            matching: ids,
            sort: sort,
            query: query,
            sourceID: sourceID
        )
        guard !ordered.isEmpty else { return }
        playNext(ordered)
    }

    /// Appends `ids` to the end of the queue in exact on-screen order.
    public func appendSelectedTrackIDsToQueue(
        _ ids: Set<UUID>,
        sort: TrackSortSpec? = nil,
        query: String? = nil,
        sourceID: UUID? = nil
    ) async {
        let ordered = await resolveOrderedTracks(
            matching: ids,
            sort: sort,
            query: query,
            sourceID: sourceID
        )
        guard !ordered.isEmpty else { return }
        appendToQueue(ordered)
    }

    /// Appends `ids` to an existing manual playlist in exact on-screen order.
    public func addSelectedTrackIDs(
        _ ids: Set<UUID>,
        toManualPlaylist playlistID: UUID,
        sort: TrackSortSpec? = nil,
        query: String? = nil,
        sourceID: UUID? = nil
    ) async {
        let orderedIDs = await resolveOrderedTrackIDs(
            matching: ids,
            sort: sort,
            query: query,
            sourceID: sourceID
        )
        guard !orderedIDs.isEmpty else { return }
        await addTracks(orderedIDs, toManualPlaylist: playlistID)
    }

    /// Creates a manual playlist from the current selection in exact on-screen order.
    public func createManualPlaylistFromSelection(
        name: String,
        folderID: UUID? = nil,
        includeSelection: Bool = true,
        sort: TrackSortSpec? = nil,
        query: String? = nil,
        sourceID: UUID? = nil
    ) async {
        let orderedIDs: [UUID]
        if includeSelection && !selectedTrackIDs.isEmpty {
            orderedIDs = await resolveOrderedTrackIDs(
                matching: selectedTrackIDs,
                sort: sort,
                query: query,
                sourceID: sourceID
            )
        } else {
            orderedIDs = []
        }
        await createManualPlaylist(name: name, folderID: folderID, trackIDs: orderedIDs)
    }

    /// Resolves a queued track from `tracksByID`, `queueTracksByID`, or `resolvedTrackCache`.
    public func queuedTrack(for id: UUID) -> Track? {
        tracksByID[id] ?? queueTracksByID[id] ?? resolvedTrackCache[id]
    }

    /// Returns upcoming queue entries strictly after `queueCurrentIndex` (or starting at 0 when
    /// `queueCurrentIndex` is `nil`), pairing each track with its exact queue index for `jumpToQueueIndex(_:)`.
    /// When `repeatMode == .all` and near/at the end of the queue, wraps around to the start of the queue
    /// without duplicating `queueIndex` values.
    public func upcomingQueueItems(limit: Int? = nil) -> [QueuedTrackItem] {
        let total = queueTrackIDs.count
        guard total > 0 else { return [] }
        let maxCount = limit.map { max(0, $0) } ?? total
        guard maxCount > 0 else { return [] }

        var indices: [Int] = []
        if let cur = queueCurrentIndex {
            let afterStart = cur + 1
            if afterStart < total {
                let tailEnd = min(total, afterStart + maxCount)
                indices.append(contentsOf: afterStart..<tailEnd)
            }
            if repeatMode == .all && indices.count < maxCount {
                let remaining = maxCount - indices.count
                if total == 1 {
                    indices.append(0)
                } else {
                    let wrapEnd = min(cur, remaining)
                    if wrapEnd > 0 {
                        indices.append(contentsOf: 0..<wrapEnd)
                    }
                }
            }
        } else {
            let endIndex = min(total, maxCount)
            indices.append(contentsOf: 0..<endIndex)
        }

        guard !indices.isEmpty else { return [] }
        var result: [QueuedTrackItem] = []
        result.reserveCapacity(indices.count)
        for idx in indices {
            let tid = queueTrackIDs[idx]
            if let track = queuedTrack(for: tid) {
                result.append(QueuedTrackItem(queueIndex: idx, track: track))
            }
        }
        return result
    }

    private func desiredQueueHydrationIDs(around focusIndex: Int? = nil) -> [UUID] {
        let total = queueTrackIDs.count
        guard total > 0 else { return [] }
        var seen = Set<UUID>()
        var ordered: [UUID] = []

        func appendRange(_ lower: Int, _ upper: Int) {
            let lo = max(0, lower)
            let hi = min(total, upper)
            guard lo < hi else { return }
            for idx in lo..<hi {
                let id = queueTrackIDs[idx]
                if seen.insert(id).inserted {
                    ordered.append(id)
                }
            }
        }

        if total <= 1_000 {
            appendRange(0, total)
        } else {
            // Hydrate top of queue (Focus Mode initial viewport & repeat-all wrap) and window around current track
            appendRange(0, 200)
            if let cur = queueCurrentIndex {
                appendRange(cur - 50, cur + 200)
            }
            if let focus = focusIndex {
                // Quantize focus index to 100-row blocks so simultaneous placeholder onAppear calls share one window
                let blockSize = 100
                let blockStart = (max(0, focus) / blockSize) * blockSize
                appendRange(blockStart - blockSize, blockStart + (blockSize * 2))
            }
        }
        return ordered
    }

    @discardableResult
    private func startQueueHydrationBatch(around focusIndex: Int? = nil) -> [Task<Void, Never>] {
        guard !queueTrackIDs.isEmpty else {
            queueHydrationTask?.cancel()
            queueHydrationTask = nil
            inFlightQueueHydrationIDs.removeAll()
            inFlightQueueHydrationBatchByID.removeAll()
            if !queueTracksByID.isEmpty { queueTracksByID = [:] }
            return []
        }

        let targetIDs = desiredQueueHydrationIDs(around: focusIndex)
        let activeSet = Set(queueTrackIDs)
        var nextMap = focusIndex == nil
            ? queueTracksByID.filter { activeSet.contains($0.key) }
            : queueTracksByID
        var missing: [UUID] = []
        var overlappingTasks: [Task<Void, Never>] = []
        var seenBatchTokens = Set<UInt64>()

        for id in targetIDs {
            if nextMap[id] != nil { continue }
            if let cached = tracksByID[id] ?? resolvedTrackCache[id] {
                nextMap[id] = cached
            } else if inFlightQueueHydrationIDs.contains(id) {
                if let entry = inFlightQueueHydrationBatchByID[id],
                   seenBatchTokens.insert(entry.token).inserted {
                    overlappingTasks.append(entry.task)
                }
            } else {
                missing.append(id)
            }
        }
        if nextMap != queueTracksByID {
            queueTracksByID = nextMap
        }
        guard !missing.isEmpty else {
            return overlappingTasks
        }

        nextQueueHydrationBatchToken &+= 1
        let token = nextQueueHydrationBatchToken
        let batchIDs = missing
        inFlightQueueHydrationIDs.formUnion(batchIDs)
        queueHydrationDBFetchCount += 1

        let db = self.database
        let task = Task { @MainActor [weak self] in
            defer {
                if let self {
                    for id in batchIDs {
                        if self.inFlightQueueHydrationBatchByID[id]?.token == token {
                            self.inFlightQueueHydrationBatchByID.removeValue(forKey: id)
                            self.inFlightQueueHydrationIDs.remove(id)
                        }
                    }
                }
            }
            let fetched = (try? await db.fetchTracks(ids: batchIDs)) ?? []
            guard let self, !fetched.isEmpty else { return }
            let liveQueueIDs = Set(self.queueTrackIDs)
            var merged = self.queueTracksByID
            var didChange = false
            for track in fetched where liveQueueIDs.contains(track.id) {
                self.cacheResolvedTrack(track)
                if merged[track.id] != track {
                    merged[track.id] = track
                    didChange = true
                }
            }
            if didChange {
                self.queueTracksByID = merged
            }
        }

        for id in batchIDs {
            inFlightQueueHydrationBatchByID[id] = (token, task)
        }
        if focusIndex == nil {
            queueHydrationTask = task
        }
        overlappingTasks.append(task)
        return overlappingTasks
    }

    /// Ensures queued tracks around the active playback position (and optional scroll focus index)
    /// are hydrated in `queueTracksByID`, even when `tracksByID` is empty in virtualized 10k+ mode.
    public func ensureQueueTracksHydrated(around focusIndex: Int? = nil) async {
        if let primary = primaryState {
            await primary.ensureQueueTracksHydrated(around: focusIndex)
            return
        }
        let tasks = startQueueHydrationBatch(around: focusIndex)
        for task in tasks {
            await task.value
        }
    }

    internal func scheduleQueueTracksHydration(around focusIndex: Int? = nil) {
        if primaryState != nil { return }
        _ = startQueueHydrationBatch(around: focusIndex)
    }

    public func resolveFullTrack(id: UUID) async -> Track? {
        if let cached = tracksByID[id] ?? queueTracksByID[id] ?? resolvedTrackCache[id] { return cached }
        if let fetched = try? await database.fetchTrack(id: id) {
            cacheResolvedTrack(fetched)
            return fetched
        }
        return nil
    }

    public func resolveFullTracks(ids: [UUID], includeBlobs: Bool = false) async -> [Track] {
        guard !ids.isEmpty else { return [] }
        if includeBlobs {
            if let fetched = try? await database.fetchTracks(ids: ids, includeBlobs: true), !fetched.isEmpty {
                cacheResolvedTracks(fetched)
                let byID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                return ids.compactMap { byID[$0] ?? tracksByID[$0] ?? queueTracksByID[$0] ?? resolvedTrackCache[$0] }
            }
        }
        if !isVirtualizedLibraryMode && !tracksByID.isEmpty {
            return ids.compactMap { tracksByID[$0] }
        }
        var found: [UUID: Track] = [:]
        var missing: [UUID] = []
        for id in ids {
            if let cached = tracksByID[id] ?? queueTracksByID[id] ?? resolvedTrackCache[id] {
                found[id] = cached
            } else {
                missing.append(id)
            }
        }
        if !missing.isEmpty, let fetched = try? await database.fetchTracks(ids: missing, includeBlobs: includeBlobs) {
            cacheResolvedTracks(fetched)
            for t in fetched { found[t.id] = t }
        }
        return ids.compactMap { found[$0] }
    }

    public var hasActiveError: Bool {
        if databaseOpenError != nil { return true }
        if reviewPromptManager.hasEncounteredErrorThisSession { return true }
        if toast?.isError == true { return true }
        if let recentError = lastErrorTimestamp, Date().timeIntervalSince(recentError) < 300 {
            return true
        }
        return false
    }

    public var canPresentReviewPrompt: Bool {
        !isSecondaryWindow
            && !isScanning
            && !hasActiveError
            && activeSheet == nil
            && !isCommandPalettePresented
    }

    // MARK: - Playback Mirror & Media State
    @Published public var currentTrack: Track? {
        didSet {
            if oldValue?.id != currentTrack?.id || oldValue?.artworkHash != currentTrack?.artworkHash {
                refreshStudioArtwork()
            }
            if oldValue?.id != currentTrack?.id {
                refreshBookmarksForCurrentTrack()
            }
            if oldValue?.id != currentTrack?.id || oldValue?.genres != currentTrack?.genres {
                recomputeAutoEQRouting()
            }
        }
    }
    @Published public var playbackStatus: PlaybackStatus = .stopped
    /// Non-publishing accessors forwarded to `playbackProgress` so playback ticks never re-render the main library UI.
    public var currentTimeSeconds: Double { playbackProgress.currentTimeSeconds }
    public var durationSeconds: Double { playbackProgress.durationSeconds }
    public var currentWaveform: [Float] { playbackProgress.currentWaveform }
    @Published public var signalPath: SignalPathInfo = SignalPathInfo()
    @Published public var outputDevices: [AudioDeviceInfo] = []
    @Published public var networkRenderers: [NetworkAudioRenderer] = []
    @Published public var activeOutputDevice: AudioDeviceInfo?
    @Published public var volume: Float = 1.0 {
        didSet {
            guard !isSyncingFromPrimary else { return }
            if let primary = primaryState {
                if primary.volume != volume { primary.volume = volume }
            } else {
                playbackEngine.volume = volume
            }
        }
    }
    @Published public var isMuted: Bool = false {
        didSet {
            guard !isSyncingFromPrimary else { return }
            if let primary = primaryState {
                if primary.isMuted != isMuted { primary.isMuted = isMuted }
            } else {
                playbackEngine.isMuted = isMuted
            }
        }
    }
    @Published public var repeatMode: RepeatMode = .off {
        didSet {
            guard !isSyncingFromPrimary else { return }
            if let primary = primaryState {
                if primary.repeatMode != repeatMode { primary.repeatMode = repeatMode }
            } else {
                queueManager.repeatMode = repeatMode
                preloadNextInEngine()
            }
        }
    }
    @Published public var shuffleMode: ShuffleMode = .off {
        didSet {
            guard !isSyncingFromPrimary else { return }
            if let primary = primaryState {
                if primary.shuffleMode != shuffleMode { primary.shuffleMode = shuffleMode }
            } else {
                queueManager.setShuffleMode(shuffleMode, tracksByID: tracksByID)
                syncQueueSnapshot()
                preloadNextInEngine()
            }
        }
    }
    @Published public var stopAfterCurrent: Bool = false {
        didSet {
            guard !isSyncingFromPrimary else { return }
            if let primary = primaryState {
                if primary.stopAfterCurrent != stopAfterCurrent { primary.stopAfterCurrent = stopAfterCurrent }
            } else {
                queueManager.stopAfterCurrent = stopAfterCurrent
                playbackEngine.stopAfterCurrent = stopAfterCurrent
                preloadNextInEngine()
            }
        }
    }
    @Published public var sleepTimer: SleepTimerState = SleepTimerState()
    @Published public var abLoop: ABLoopState = ABLoopState()
    @Published public var queueTrackIDs: [UUID] = []
    @Published public var queueCurrentIndex: Int?
    @Published public var eqPresets: [EQPreset] = EQPreset.builtIns
    @Published public var activeEQPreset: EQPreset = EQPreset.builtIns[0]
    @Published public var headphoneProfiles: [HeadphoneProfile] = HeadphoneProfile.builtIns

    // MARK: - Workbench & Tool State
    @Published public var latestHealthReport: LibraryHealthReport?
    @Published public var latestDuplicateGroups: [DuplicateGroup] = []
    @Published public var isScanning: Bool = false
    @Published public var scanStatusText: String = ""
    @Published public var isCommandPalettePresented: Bool = false
    @Published public var activeSheet: ActiveSheet?
    @Published public var pendingFirstTagEditPrompt: PendingFirstTagEditPrompt?
    private var pendingFirstTagEditCompletion: (@MainActor (Bool) -> Void)?
    @Published public var activeCoverPreview: CoverMatchPreviewModel?
    public var activeCoverPreviewOnApplied: (() -> Void)? = nil
    internal var undoTransactionStackByManager: [ObjectIdentifier: [UUID]] = [:]
    private var pendingAfterRestoreCallbacks: [UUID: @MainActor () -> Void] = [:]
    // Keep failed journal edits available when the inspector is closed or selection changes.
    var unsavedAlbumNotes: [String: AlbumNoteRecord] = [:]

    public struct QueueReplacementUndoSnapshot: Sendable, Equatable {
        public let queueSnapshot: PlayQueueSnapshot
        public let playbackTimeSeconds: Double
        public let wasPlaying: Bool
    }

    @Published public var toast: ToastNotification?
    public var toastActionHandler: (@MainActor () -> Void)? = nil
    @Published public private(set) var lastReplacedQueueSnapshot: QueueReplacementUndoSnapshot?

    // MARK: - SonoKeep v2 State (Devices, Radio, Output Popover, Inbox Albums, Playback Purity)
    @Published public var pairedDevices: [PairedDeviceDescriptor] = []
    @Published public var activeRadioSeedTrack: Track? = nil
    @Published public var showAudioOutputPopover: Bool = false
    @Published public var inboxWatchAlbumCount: Int = 0
    @Published public var bitPerfectListenSeconds: Double = 0
    @Published public var totalListenSecondsForRatio: Double = 0
    @Published public var latestYearInReviewReport: YearInReviewReport? = nil

    // O(1) cached sidebar flags (P1-27: avoid scanning 500k allTracks on every sidebar body render)
    private var cachedClassicalCheckRevision: Int = -1
    private var cachedHasClassicalTracksValue: Bool = false
    private var cachedInboxCountRevision: Int = -1
    private var cachedInboxSourceAlbumCountValue: Int = 0

    public var hasClassicalTracks: Bool {
        if cachedClassicalCheckRevision != libraryDataRevision {
            cachedClassicalCheckRevision = libraryDataRevision
            cachedHasClassicalTracksValue = allTracks.contains { track in
                !track.composers.isEmpty
                    || !(track.work?.isEmpty ?? true)
                    || track.genres.contains(where: { $0.localizedCaseInsensitiveContains("classical") })
            }
        }
        return cachedHasClassicalTracksValue
    }

    public var bitPerfectPlaybackPercent: Double {
        guard totalListenSecondsForRatio > 0 else { return 0 }
        return min(100.0, max(0.0, (bitPerfectListenSeconds / totalListenSecondsForRatio) * 100.0))
    }

    /// P1-18: Returns recorded bit-perfect listening percentage only when real bit-perfect listening
    /// time was observed for the session/year; returns `nil` instead of fabricating losslessPercent.
    public func recordedBitPerfectPercentForYear(_ year: Int) -> Double? {
        let currentYear = Calendar.current.component(.year, from: Date())
        guard year == currentYear, totalListenSecondsForRatio > 0, bitPerfectListenSeconds > 0 else {
            return nil
        }
        return bitPerfectPlaybackPercent
    }

    // MARK: - Memoized Library Projections & Lazy Discovery State
    private var cachedAlbums: [AlbumSummary] = []
    private var cachedAlbumsRevision: Int = -1
    private var cachedClassicalWorks: [ClassicalWorkSummary] = []
    private var cachedClassicalRevision: Int = -1
    private var cachedFolderTree: [FolderTreeNode] = []
    private var cachedFolderTreeRevision: Int = -1
    public private(set) var displayedTracksRevision: Int = 0
    @Published public internal(set) var libraryDataRevision: Int = 0
    @Published public var missingTracksCache: [Track] = []
    @Published public var isHealthScanning: Bool = false
    private var outputDiscoveryRefCount: Int = 0
    internal var filterTask: Task<Void, Never>?

    // MARK: - Internal Tasks & Callbacks
    public let launchOverrides: LaunchOverrides
    public private(set) var suppressOnboarding: Bool = false
    public let isSecondaryWindow: Bool
    public internal(set) var isUsingInMemoryDatabase: Bool
    @Published public internal(set) var databaseOpenError: String? = nil
    private var lastErrorTimestamp: Date? = nil
    internal weak var primaryState: AppState?
    private var isSyncingFromPrimary: Bool = false
    private var isRestoringSessionState: Bool = false
    private var bootstrapTask: Task<Void, Never>?
    private var hasCompletedBootstrap: Bool = false
    private var hasAppliedLaunchOverrides: Bool = false
    private var pendingStartingViewPickerAfterSheetDismissal: Bool = false

    internal var searchDebounceTask: Task<Void, Never>?
    internal var sessionStatePersistTask: Task<Void, Never>?
    internal var studioPersistence: Task<Void, Never>?
    internal var preferencesPersistTask: Task<Void, Never>?
    internal var activeLayoutPersistTask: Task<Void, Never>?
    internal var watcherTask: Task<Void, Never>?
    internal var backupTask: Task<Void, Never>?
    var autoDJTopUpTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var activeSecurityScopedURLs: [UUID: URL] = [:]
    private var lastSpotlightIndexingEnabled: Bool = true
    private var scrobbleTrackedTrackID: UUID?
    private var hasScrobbledCurrentPlay: Bool = false
    private var hasRecordedCurrentPlayEvent: Bool = false
    private var currentPlayEventRecordedAt: Date? = nil
    private var lastObservedPlaybackTime: Double = 0
    private var accumulatedListenSeconds: Double = 0
    private var integrityScanTask: Task<Void, Never>? = nil
    private var sonicAnalysisTask: Task<Void, Never>? = nil
    @Published public var isAnalyzingSonicLibrary: Bool = false
    @Published public var sonicAnalysisCompleted: Int = 0
    @Published public var sonicAnalysisTotal: Int = 0
    @Published public var sonicAnalyzedTrackCount: Int = 0
    public var onToggleMiniPlayerRequested: (() -> Void)?
    public var onOpenBrowserWindowRequested: (() -> Void)?
    public weak var undoManager: UndoManager?

    public func toggleMiniPlayer() {
        if let primary = primaryState {
            primary.toggleMiniPlayer()
            return
        }
        onToggleMiniPlayerRequested?()
    }

    public func openOrFrontBrowserWindow() {
        if let primary = primaryState {
            primary.openOrFrontBrowserWindow()
            return
        }
        onOpenBrowserWindowRequested?()
    }

    deinit {
        bootstrapTask?.cancel()
        filterTask?.cancel()
        searchDebounceTask?.cancel()
        sessionStatePersistTask?.cancel()
        watcherTask?.cancel()
        backupTask?.cancel()
        autoDJTopUpTask?.cancel()
        autoDJActivationTask?.cancel()
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        cancellables.removeAll()
        if Thread.isMainThread, let um = undoManager {
            MainActor.assumeIsolated {
                um.removeAllActions(withTarget: self)
            }
        }
        if !isSecondaryWindow {
            for url in activeSecurityScopedURLs.values {
                url.stopAccessingSecurityScopedResource()
            }
            activeSecurityScopedURLs.removeAll()
        }
    }

    // MARK: - Initialization
    public init(
        appDataDirectory: URL? = nil,
        inMemory: Bool = false,
        launchOverrides: LaunchOverrides? = nil,
        httpClient: (any HTTPClientProtocol)? = nil
    ) {
        let resolvedOverrides: LaunchOverrides
        if let launchOverrides {
            resolvedOverrides = launchOverrides
        } else if appDataDirectory == nil {
            resolvedOverrides = LaunchOverrides.parse()
        } else {
            resolvedOverrides = LaunchOverrides()
        }
        self.launchOverrides = resolvedOverrides
        self.suppressOnboarding = resolvedOverrides.suppressOnboarding
        self.isSecondaryWindow = false

        let initialTab = WorkspaceTab(title: "All Tracks", destination: .allTracks)
        self._tabs = Published(initialValue: [initialTab])
        self._activeTabID = Published(initialValue: initialTab.id)

        let fm = FileManager.default
        let resolvedDir: URL
        if let appDataDirectory {
            resolvedDir = appDataDirectory
        } else if let overrideDir = resolvedOverrides.dataDirectory {
            resolvedDir = overrideDir
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.temporaryDirectory
            resolvedDir = appSupport.appendingPathComponent("SonoKeep", isDirectory: true)
        }
        self.appDataDirectory = resolvedDir
        try? fm.createDirectory(at: resolvedDir, withIntermediateDirectories: true)

        // C4 Multi-Library: load active library directory from app-wide libraries.json if present (non-inMemory)
        var initialLibraryDir = resolvedDir
        var initialCatalogEntries: [LibraryCatalogEntry] = []
        var initialActiveEntry: LibraryCatalogEntry? = nil
        var initialRecoveryErr: String? = nil

        if !inMemory {
            let catalogURL = resolvedDir.appendingPathComponent("libraries.json")
            if let data = try? Data(contentsOf: catalogURL),
               let doc = try? JSONDecoder().decode(LibraryCatalogDocument.self, from: data),
               !doc.entries.isEmpty {
                initialCatalogEntries = doc.entries
                if let active = doc.entries.first(where: { $0.id == doc.activeLibraryID }) {
                    let candidateDir = URL(fileURLWithPath: active.directoryPath, isDirectory: true)
                    let candidateDB = candidateDir.appendingPathComponent("library.sqlite")
                    let isDefaultMainDir = candidateDir.standardizedFileURL.path == resolvedDir.standardizedFileURL.path
                    // M6: Never silently recreate a missing non-default library database on launch; fall back to Main Library.
                    if fm.fileExists(atPath: candidateDir.path) && (isDefaultMainDir || fm.fileExists(atPath: candidateDB.path)) {
                        initialLibraryDir = candidateDir
                        initialActiveEntry = active
                    } else {
                        initialRecoveryErr = "Previous library \"\(active.name)\" at \(active.abbreviatedPath) was unavailable on launch; reopened Main Library."
                    }
                }
            }
            if initialActiveEntry == nil {
                let mainEntry = initialCatalogEntries.first(where: {
                    URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == resolvedDir.standardizedFileURL.path
                }) ?? LibraryCatalogEntry(name: "Main Library", directoryPath: resolvedDir.path)
                if !initialCatalogEntries.contains(where: { $0.id == mainEntry.id }) {
                    initialCatalogEntries.insert(mainEntry, at: 0)
                }
                initialActiveEntry = mainEntry
                initialLibraryDir = URL(fileURLWithPath: mainEntry.directoryPath, isDirectory: true)
            }
        } else {
            let memEntry = LibraryCatalogEntry(name: "Main Library", directoryPath: resolvedDir.path)
            initialCatalogEntries = [memEntry]
            initialActiveEntry = memEntry
        }
        self.activeLibraryDirectory = initialLibraryDir
        try? fm.createDirectory(at: initialLibraryDir, withIntermediateDirectories: true)

        let dbURL = initialLibraryDir.appendingPathComponent("library.sqlite")
        if inMemory {
            self.database = (try? LibraryDatabase(inMemory: true))!
            self.isUsingInMemoryDatabase = true
            self.databaseOpenError = nil
        } else {
            do {
                self.database = try LibraryDatabase(url: dbURL)
                self.isUsingInMemoryDatabase = false
                self.databaseOpenError = nil
            } catch {
                // If an alternate library failed on launch, fall back to Main Library BEFORE deriving notes/snapshots paths!
                let fallbackURL = resolvedDir.appendingPathComponent("library.sqlite")
                if initialLibraryDir.standardizedFileURL.path != resolvedDir.standardizedFileURL.path,
                   let mainDB = try? LibraryDatabase(url: fallbackURL) {
                    self.database = mainDB
                    self.activeLibraryDirectory = resolvedDir
                    self.isUsingInMemoryDatabase = false
                    self.databaseOpenError = nil
                    initialRecoveryErr = "Could not open \"\(initialActiveEntry?.name ?? "selected library")\": \(error.localizedDescription). Restored Main Library."
                    if let mainMatch = initialCatalogEntries.first(where: {
                        URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == resolvedDir.standardizedFileURL.path
                    }) {
                        initialActiveEntry = mainMatch
                    }
                } else {
                    self.database = try! LibraryDatabase(inMemory: true)
                    self.isUsingInMemoryDatabase = true
                    self.databaseOpenError = error.localizedDescription
                }
            }
        }

        // Derive isolated per-library album notes & rollback snapshot paths from the FINAL activeLibraryDirectory
        let finalLibraryDir = self.activeLibraryDirectory
        let albumNotesURL: URL
        if inMemory || self.isUsingInMemoryDatabase {
            albumNotesURL = fm.temporaryDirectory.appendingPathComponent("sonokeep-inmemory-album-notes-\(UUID().uuidString).json")
        } else {
            albumNotesURL = finalLibraryDir.appendingPathComponent(LocalAlbumNotesStore.defaultFilename)
        }
        self.albumNotesStore = LocalAlbumNotesStore(storageURL: albumNotesURL)

        let snapshotsDir = finalLibraryDir.appendingPathComponent("TagSnapshots", isDirectory: true)
        try? fm.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
        self.activeDatabaseBox = ActiveDatabaseBox(self.database)
        self.virtualizedTrackStore = VirtualizedTrackStore(database: self.database)
        self._libraryCatalog = Published(initialValue: initialCatalogEntries)
        self._activeLibraryEntry = Published(initialValue: initialActiveEntry)
        self._librarySwitchRecoveryError = Published(initialValue: initialRecoveryErr)

        self.playbackEngine = AudioPlaybackEngine()
        self.nowPlayingController = NowPlayingController()
        self.folderWatcher = FolderWatcher()
        self.networkRendererDiscovery = NetworkRendererDiscovery()
        self.queueManager = PlayQueueManager()
        self.safeTagWriter = SafeTagWriter(snapshotDirectory: snapshotsDir, backupRawFiles: false)
        self.autoDJEngine = AutoDJEngine()
        self.smartPlaylistEvaluator = SmartPlaylistEvaluator()

        let http: any HTTPClientProtocol = httpClient ?? URLSessionHTTPClient()
        self.musicBrainzClient = MusicBrainzClient(httpClient: http)
        self.discogsClient = DiscogsClient(httpClient: http)
        self.coverArtClient = CoverArtArchiveClient(httpClient: http)
        self.lyricsLookupClient = LyricsLookupClient(httpClient: http)
        self.autoTagMatcher = AutoTagMatcher(musicBrainzClient: musicBrainzClient, discogsClient: discogsClient)
        self.lastFMClient = LastFMClient(httpClient: http)
        self.listenBrainzClient = ListenBrainzClient(httpClient: http)

        let dbBox = self.activeDatabaseBox
        let persistence = ScrobbleQueuePersistence(
            loadAll: { (try? await dbBox.database.fetchScrobbleQueue()) ?? [] },
            save: { item in try? await dbBox.database.enqueueScrobble(item) },
            delete: { ids in
                let db = dbBox.database
                for id in ids {
                    try? await db.deleteScrobbleItem(id: id)
                }
            }
        )
        self.scrobbleManager = ScrobbleManager(
            lastFMClient: lastFMClient,
            listenBrainzClient: listenBrainzClient,
            persistence: persistence
        )
        self.discordPresence = DiscordPresenceClient()
        self.spotlightIndexer = SpotlightIndexer()
        #if !MAC_APP_STORE
        self.cdRipperService = CDRipperService()
        #endif
        self.playbackProgress = PlaybackProgressState()
        self.artworkCache = ArtworkImageCache()
        self.reviewPromptManager = ReviewPromptManager(
            suppressedByEnvironment: inMemory || resolvedOverrides.suppressOnboarding || ReviewPromptManager.isAutomatedSession()
        )
        if self.databaseOpenError != nil {
            self.reviewPromptManager.recordSessionError()
        }

        self.playbackEngine.volume = self.volume
        wireSubsystems()
        self.bootstrapTask = Task { [weak self] in
            guard let self else { return }
            await self.performBootstrap()
        }
    }

    private init(sharingPrimary primary: AppState) {
        self.primaryState = primary
        self.isSecondaryWindow = true
        self.isUsingInMemoryDatabase = primary.isUsingInMemoryDatabase
        self.databaseOpenError = primary.databaseOpenError
        self.launchOverrides = primary.launchOverrides
        self.suppressOnboarding = true

        let initialTab = WorkspaceTab(title: "All Tracks", destination: .allTracks)
        self._tabs = Published(initialValue: [initialTab])
        self._activeTabID = Published(initialValue: initialTab.id)

        self.appDataDirectory = primary.appDataDirectory
        self.activeLibraryDirectory = primary.activeLibraryDirectory
        self.albumNotesStore = primary.albumNotesStore
        self.database = primary.database
        self.activeDatabaseBox = primary.activeDatabaseBox
        self.virtualizedTrackStore = primary.virtualizedTrackStore
        self._libraryCatalog = Published(initialValue: primary.libraryCatalog)
        self._activeLibraryEntry = Published(initialValue: primary.activeLibraryEntry)
        self._audioUnitSlots = Published(initialValue: primary.audioUnitSlots)
        self._audioUnitMasterBypass = Published(initialValue: primary.audioUnitMasterBypass)
        self._audioUnitOverloadWarning = Published(initialValue: primary.audioUnitOverloadWarning)
        self._activeAutoEQRoute = Published(initialValue: primary.activeAutoEQRoute)
        self.virtualizationThreshold = primary.virtualizationThreshold
        self.playbackEngine = primary.playbackEngine
        self.nowPlayingController = primary.nowPlayingController
        self.folderWatcher = primary.folderWatcher
        self.networkRendererDiscovery = primary.networkRendererDiscovery
        self.queueManager = primary.queueManager
        self.safeTagWriter = primary.safeTagWriter
        self.autoDJEngine = primary.autoDJEngine
        self.smartPlaylistEvaluator = primary.smartPlaylistEvaluator
        self.musicBrainzClient = primary.musicBrainzClient
        self.discogsClient = primary.discogsClient
        self.coverArtClient = primary.coverArtClient
        self.lyricsLookupClient = primary.lyricsLookupClient
        self.autoTagMatcher = primary.autoTagMatcher
        self.lastFMClient = primary.lastFMClient
        self.listenBrainzClient = primary.listenBrainzClient
        self.scrobbleManager = primary.scrobbleManager
        self.discordPresence = primary.discordPresence
        self.spotlightIndexer = primary.spotlightIndexer
        #if !MAC_APP_STORE
        self.cdRipperService = primary.cdRipperService
        #endif
        self.playbackProgress = primary.playbackProgress
        self.artworkCache = primary.artworkCache
        self.reviewPromptManager = primary.reviewPromptManager
        self.onToggleMiniPlayerRequested = { [weak primary] in primary?.toggleMiniPlayer() }
        self.onOpenBrowserWindowRequested = { [weak primary] in primary?.openOrFrontBrowserWindow() }

        self.isSyncingFromPrimary = true
        self.isVirtualizedLibraryMode = primary.isVirtualizedLibraryMode
        self.virtualizedRowCount = primary.virtualizedRowCount
        self.virtualizedQueryRevision = primary.virtualizedQueryRevision
        self.allTracks = primary.allTracks
        self.tracksByID = primary.tracksByID
        self.sources = primary.sources
        self.manualPlaylists = primary.manualPlaylists
        self.playlistFolders = primary.playlistFolders
        self.smartPlaylists = primary.smartPlaylists
        self.virtualTags = primary.virtualTags
        self.tagActionGroups = primary.tagActionGroups
        self.savedLayouts = primary.savedLayouts
        self.activeLayout = primary.activeLayout
        self.preferences = primary.preferences
        self.libraryStats = primary.libraryStats
        self.tagTransactions = primary.tagTransactions
        self.artworkCacheRevision = primary.artworkCacheRevision
        self.playHistory = primary.playHistory
        self.scrobbleQueue = primary.scrobbleQueue
        self.currentTrack = primary.currentTrack
        self.playbackStatus = primary.playbackStatus
        self.signalPath = primary.signalPath
        self.outputDevices = primary.outputDevices
        self.networkRenderers = primary.networkRenderers
        self.activeOutputDevice = primary.activeOutputDevice
        self.volume = primary.volume
        self.isMuted = primary.isMuted
        self.repeatMode = primary.repeatMode
        self.shuffleMode = primary.shuffleMode
        self.stopAfterCurrent = primary.stopAfterCurrent
        self.autoDJRunState = primary.autoDJRunState
        self.radioWorkspaceMode = primary.radioWorkspaceMode
        self.activeAutoDJSeed = primary.activeAutoDJSeed
        self.activeWeightedMixPresetID = primary.activeWeightedMixPresetID
        self.autoDJPreviewTracks = primary.autoDJPreviewTracks
        self.autoDJStatusMessage = primary.autoDJStatusMessage
        self.autoDJConstraintNote = primary.autoDJConstraintNote
        self.autoDJSourceWarnings = primary.autoDJSourceWarnings
        self.playbackSpeedRate = primary.playbackSpeedRate
        self.preservePitchOnSpeedChange = primary.preservePitchOnSpeedChange
        self.currentTrackBookmarks = primary.currentTrackBookmarks
        self.allBookmarks = primary.allBookmarks
        self.skippedInAutomationTrackIDs = primary.skippedInAutomationTrackIDs
        self.sleepTimer = primary.sleepTimer
        self.abLoop = primary.abLoop
        self.queueTrackIDs = primary.queueTrackIDs
        self.queueCurrentIndex = primary.queueCurrentIndex
        self.queueTracksByID = primary.queueTracksByID
        self.eqPresets = primary.eqPresets
        self.activeEQPreset = primary.activeEQPreset
        self.headphoneProfiles = primary.headphoneProfiles
        self.isScanning = primary.isScanning
        self.scanStatusText = primary.scanStatusText
        self.showColumnBrowser = primary.showColumnBrowser
        self.lastNonNoneRightPanel = primary.lastNonNoneRightPanel
        self.rightPanel = primary.rightPanel
        self.showInspector = primary.showInspector
        self.sortSpec = primary.sortSpec
        self.isSyncingFromPrimary = false

        bindToPrimary(primary)
        recomputeDisplayedTracks()
    }

    public func makeSecondaryBrowserState() -> AppState {
        let root = primaryState ?? self
        let secondary = AppState(sharingPrimary: root)
        root.secondaryWindowStates.add(secondary)
        return secondary
    }

    private func bindToPrimary(_ primary: AppState) {
        primary.$allTracks
            .dropFirst()
            .sink { [weak self] tracks in
                self?.allTracks = tracks
            }
            .store(in: &cancellables)

        primary.$isVirtualizedLibraryMode
            .dropFirst()
            .sink { [weak self] mode in
                self?.isVirtualizedLibraryMode = mode
            }
            .store(in: &cancellables)

        primary.$tracksByID
            .dropFirst()
            .sink { [weak self] map in
                self?.tracksByID = map
            }
            .store(in: &cancellables)

        primary.$libraryDataRevision
            .dropFirst()
            .sink { [weak self] rev in
                guard let self else { return }
                self.libraryDataRevision = rev
                self.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)

        primary.$sources
            .dropFirst()
            .sink { [weak self] val in
                self?.sources = val
                self?.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)

        primary.$manualPlaylists
            .dropFirst()
            .sink { [weak self] val in
                self?.manualPlaylists = val
                self?.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)

        primary.$playlistFolders
            .dropFirst()
            .sink { [weak self] val in self?.playlistFolders = val }
            .store(in: &cancellables)

        primary.$smartPlaylists
            .dropFirst()
            .sink { [weak self] val in
                self?.smartPlaylists = val
                self?.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)

        primary.$virtualTags
            .dropFirst()
            .sink { [weak self] val in
                self?.virtualTags = val
                self?.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)

        primary.$tagActionGroups
            .dropFirst()
            .sink { [weak self] val in self?.tagActionGroups = val }
            .store(in: &cancellables)

        primary.$savedLayouts
            .dropFirst()
            .sink { [weak self] val in self?.savedLayouts = val }
            .store(in: &cancellables)

        primary.$preferences
            .dropFirst()
            .sink { [weak self] val in
                guard let self else { return }
                var merged = val
                merged.activeLayoutPreset = self.preferences.activeLayoutPreset
                merged.activeLayoutID = self.preferences.activeLayoutID
                self.preferences = merged
            }
            .store(in: &cancellables)

        primary.$pairedDevices
            .dropFirst()
            .sink { [weak self] val in self?.pairedDevices = val }
            .store(in: &cancellables)

        primary.$libraryStats
            .dropFirst()
            .sink { [weak self] val in self?.libraryStats = val }
            .store(in: &cancellables)

        primary.$tagTransactions
            .dropFirst()
            .sink { [weak self] val in self?.tagTransactions = val }
            .store(in: &cancellables)

        primary.$artworkCacheRevision
            .dropFirst()
            .sink { [weak self] val in self?.artworkCacheRevision = val }
            .store(in: &cancellables)

        primary.$playHistory
            .dropFirst()
            .sink { [weak self] val in self?.playHistory = val }
            .store(in: &cancellables)

        primary.$scrobbleQueue
            .dropFirst()
            .sink { [weak self] val in self?.scrobbleQueue = val }
            .store(in: &cancellables)

        primary.$currentTrack
            .dropFirst()
            .sink { [weak self] val in self?.currentTrack = val }
            .store(in: &cancellables)

        primary.$playbackStatus
            .dropFirst()
            .sink { [weak self] val in self?.playbackStatus = val }
            .store(in: &cancellables)

        primary.$signalPath
            .dropFirst()
            .sink { [weak self] val in self?.signalPath = val }
            .store(in: &cancellables)

        primary.$outputDevices
            .dropFirst()
            .sink { [weak self] val in self?.outputDevices = val }
            .store(in: &cancellables)

        primary.$networkRenderers
            .dropFirst()
            .sink { [weak self] val in self?.networkRenderers = val }
            .store(in: &cancellables)

        primary.$activeOutputDevice
            .dropFirst()
            .sink { [weak self] val in self?.activeOutputDevice = val }
            .store(in: &cancellables)

        primary.$abLoop
            .dropFirst()
            .sink { [weak self] val in self?.abLoop = val }
            .store(in: &cancellables)

        primary.$sleepTimer
            .dropFirst()
            .sink { [weak self] val in self?.sleepTimer = val }
            .store(in: &cancellables)

        primary.$queueTrackIDs
            .dropFirst()
            .sink { [weak self] val in self?.queueTrackIDs = val }
            .store(in: &cancellables)

        primary.$queueCurrentIndex
            .dropFirst()
            .sink { [weak self] val in self?.queueCurrentIndex = val }
            .store(in: &cancellables)

        primary.$queueTracksByID
            .dropFirst()
            .sink { [weak self] val in self?.queueTracksByID = val }
            .store(in: &cancellables)

        primary.$eqPresets
            .dropFirst()
            .sink { [weak self] val in self?.eqPresets = val }
            .store(in: &cancellables)

        primary.$activeEQPreset
            .dropFirst()
            .sink { [weak self] val in self?.activeEQPreset = val }
            .store(in: &cancellables)

        primary.$headphoneProfiles
            .dropFirst()
            .sink { [weak self] val in self?.headphoneProfiles = val }
            .store(in: &cancellables)

        primary.$isScanning
            .dropFirst()
            .sink { [weak self] val in self?.isScanning = val }
            .store(in: &cancellables)

        primary.$scanStatusText
            .dropFirst()
            .sink { [weak self] val in self?.scanStatusText = val }
            .store(in: &cancellables)

        primary.$volume
            .dropFirst()
            .sink { [weak self] val in
                guard let self, self.volume != val else { return }
                self.isSyncingFromPrimary = true
                self.volume = val
                self.isSyncingFromPrimary = false
            }
            .store(in: &cancellables)

        primary.$isMuted
            .dropFirst()
            .sink { [weak self] val in
                guard let self, self.isMuted != val else { return }
                self.isSyncingFromPrimary = true
                self.isMuted = val
                self.isSyncingFromPrimary = false
            }
            .store(in: &cancellables)

        primary.$repeatMode
            .dropFirst()
            .sink { [weak self] val in
                guard let self, self.repeatMode != val else { return }
                self.isSyncingFromPrimary = true
                self.repeatMode = val
                self.isSyncingFromPrimary = false
            }
            .store(in: &cancellables)

        primary.$shuffleMode
            .dropFirst()
            .sink { [weak self] val in
                guard let self, self.shuffleMode != val else { return }
                self.isSyncingFromPrimary = true
                self.shuffleMode = val
                self.isSyncingFromPrimary = false
            }
            .store(in: &cancellables)

        primary.$stopAfterCurrent
            .dropFirst()
            .sink { [weak self] val in
                guard let self, self.stopAfterCurrent != val else { return }
                self.isSyncingFromPrimary = true
                self.stopAfterCurrent = val
                self.isSyncingFromPrimary = false
            }
            .store(in: &cancellables)

        primary.$autoDJRunState
            .dropFirst()
            .sink { [weak self] val in self?.autoDJRunState = val }
            .store(in: &cancellables)

        primary.$activeAutoDJSeed
            .dropFirst()
            .sink { [weak self] val in self?.activeAutoDJSeed = val }
            .store(in: &cancellables)

        primary.$activeWeightedMixPresetID
            .dropFirst()
            .sink { [weak self] val in self?.activeWeightedMixPresetID = val }
            .store(in: &cancellables)

        primary.$autoDJPreviewTracks
            .dropFirst()
            .sink { [weak self] val in self?.autoDJPreviewTracks = val }
            .store(in: &cancellables)

        primary.$autoDJStatusMessage
            .dropFirst()
            .sink { [weak self] val in self?.autoDJStatusMessage = val }
            .store(in: &cancellables)

        primary.$autoDJConstraintNote
            .dropFirst()
            .sink { [weak self] val in self?.autoDJConstraintNote = val }
            .store(in: &cancellables)

        primary.$autoDJSourceWarnings
            .dropFirst()
            .sink { [weak self] val in self?.autoDJSourceWarnings = val }
            .store(in: &cancellables)

        primary.$playbackSpeedRate
            .dropFirst()
            .sink { [weak self] val in self?.playbackSpeedRate = val }
            .store(in: &cancellables)

        primary.$preservePitchOnSpeedChange
            .dropFirst()
            .sink { [weak self] val in self?.preservePitchOnSpeedChange = val }
            .store(in: &cancellables)

        primary.$currentTrackBookmarks
            .dropFirst()
            .sink { [weak self] val in self?.currentTrackBookmarks = val }
            .store(in: &cancellables)

        primary.$allBookmarks
            .dropFirst()
            .sink { [weak self] val in self?.allBookmarks = val }
            .store(in: &cancellables)

        primary.$skippedInAutomationTrackIDs
            .dropFirst()
            .sink { [weak self] val in self?.skippedInAutomationTrackIDs = val }
            .store(in: &cancellables)

        primary.$audioUnitSlots
            .dropFirst()
            .sink { [weak self] val in self?.audioUnitSlots = val }
            .store(in: &cancellables)

        primary.$audioUnitMasterBypass
            .dropFirst()
            .sink { [weak self] val in self?.audioUnitMasterBypass = val }
            .store(in: &cancellables)

        primary.$audioUnitOverloadWarning
            .dropFirst()
            .sink { [weak self] val in self?.audioUnitOverloadWarning = val }
            .store(in: &cancellables)

        primary.$activeAutoEQRoute
            .dropFirst()
            .sink { [weak self] val in self?.activeAutoEQRoute = val }
            .store(in: &cancellables)

        primary.$libraryCatalog
            .dropFirst()
            .sink { [weak self] val in self?.libraryCatalog = val }
            .store(in: &cancellables)

        primary.$activeLibraryEntry
            .dropFirst()
            .sink { [weak self] val in self?.activeLibraryEntry = val }
            .store(in: &cancellables)

        primary.$activeLibraryGeneration
            .dropFirst()
            .sink { [weak self, weak primary] gen in
                guard let self, let primary else { return }
                self.activeLibraryGeneration = gen
                self.activeLibraryDirectory = primary.activeLibraryDirectory
                self.database = primary.database
                self.virtualizedTrackStore = primary.virtualizedTrackStore
                self.albumNotesStore = primary.albumNotesStore
                self.safeTagWriter = primary.safeTagWriter
                self.isUsingInMemoryDatabase = primary.isUsingInMemoryDatabase
                self.selectedTrackIDs = []
                self.hasUnsavedInspectorChanges = false
                self.hasUnsavedWorkbenchDrafts = false
                self.discardPendingDeferredEditPrompts()
                self.invalidateAllRegisteredUndoManagers()
                self.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)
    }

    // MARK: - Bootstrap
    public func ensureBootstrapped() async {
        guard !isSecondaryWindow else { return }
        if hasCompletedBootstrap { return }
        await bootstrap()
    }

    public func bootstrap() async {
        guard !isSecondaryWindow else { return }
        if let inFlight = bootstrapTask {
            await inFlight.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performBootstrap()
        }
        self.bootstrapTask = task
        await task.value
    }

    private func performBootstrap() async {
        defer {
            self.bootstrapTask = nil
            self.hasCompletedBootstrap = true
        }
        do {
            var loadedPrefs = try await database.fetchPreferences()

            var loadedLayouts = try await database.fetchSavedLayouts()
            if loadedLayouts.isEmpty {
                loadedLayouts = WorkspaceLayout.builtIns
            }

            if !loadedPrefs.hasMigratedBuiltInInspectorDefaults {
                loadedPrefs.hasMigratedBuiltInInspectorDefaults = true
                try? await database.savePreferences(loadedPrefs)
            }

            if !isUsingInMemoryDatabase {
                var migratedLegacySecrets = false
                if let kcSecret = KeychainCredentialStore.load(key: CredentialKey.lastFMAPISecret), !kcSecret.isEmpty {
                    loadedPrefs.lastFMAPISecret = kcSecret
                } else if !loadedPrefs.lastFMAPISecret.isEmpty {
                    try? KeychainCredentialStore.save(key: CredentialKey.lastFMAPISecret, value: loadedPrefs.lastFMAPISecret)
                    migratedLegacySecrets = true
                }
                if let kcSession = KeychainCredentialStore.load(key: CredentialKey.lastFMSessionKey), !kcSession.isEmpty {
                    loadedPrefs.lastFMSessionKey = kcSession
                } else if !loadedPrefs.lastFMSessionKey.isEmpty {
                    try? KeychainCredentialStore.save(key: CredentialKey.lastFMSessionKey, value: loadedPrefs.lastFMSessionKey)
                    migratedLegacySecrets = true
                }
                if let kcLB = KeychainCredentialStore.load(key: CredentialKey.listenBrainzToken), !kcLB.isEmpty {
                    loadedPrefs.listenBrainzToken = kcLB
                } else if !loadedPrefs.listenBrainzToken.isEmpty {
                    try? KeychainCredentialStore.save(key: CredentialKey.listenBrainzToken, value: loadedPrefs.listenBrainzToken)
                    migratedLegacySecrets = true
                }
                if let kcDiscogs = KeychainCredentialStore.load(key: CredentialKey.discogsPersonalToken), !kcDiscogs.isEmpty {
                    loadedPrefs.discogsPersonalToken = kcDiscogs
                } else if !loadedPrefs.discogsPersonalToken.isEmpty {
                    try? KeychainCredentialStore.save(key: CredentialKey.discogsPersonalToken, value: loadedPrefs.discogsPersonalToken)
                    migratedLegacySecrets = true
                }
                if migratedLegacySecrets {
                    var scrubbed = loadedPrefs
                    scrubbed.lastFMAPISecret = ""
                    scrubbed.lastFMSessionKey = ""
                    scrubbed.listenBrainzToken = ""
                    scrubbed.discogsPersonalToken = ""
                    try? await database.savePreferences(scrubbed)
                }
            }

            // Never reopen trapped inside Now Playing (.focus / ...0206) even if upgrading from a Build 4 DB
            var sanitizedPrefs = loadedPrefs
            if sanitizedPrefs.activeLayoutID == WorkspaceLayout.nowPlayingID || sanitizedPrefs.activeLayoutPreset == .focus {
                let fallbackID = (sanitizedPrefs.activeLayoutID != WorkspaceLayout.nowPlayingID
                    && loadedLayouts.contains(where: { $0.id == sanitizedPrefs.activeLayoutID }))
                    ? sanitizedPrefs.activeLayoutID
                    : WorkspaceLayout.songsID
                sanitizedPrefs.activeLayoutID = fallbackID
                if let resolved = loadedLayouts.first(where: { $0.id == fallbackID }), let kind = resolved.builtInKind {
                    sanitizedPrefs.activeLayoutPreset = kind.legacyPreset
                } else {
                    sanitizedPrefs.activeLayoutPreset = .browser
                }
            } else if sanitizedPrefs.lastDestinationKey == nil
                && sanitizedPrefs.lastShowColumnBrowser == nil
                && sanitizedPrefs.lastShowInspector == nil
                && sanitizedPrefs.lastSortSpec == nil
                && sanitizedPrefs.activeLayoutID == WorkspaceLayout.songsID
            {
                // Backwards-compatible upgrade from 1.0.0 where only activeLayoutPreset was set
                switch sanitizedPrefs.activeLayoutPreset {
                case .gallery:
                    sanitizedPrefs.activeLayoutID = WorkspaceLayout.albumsID
                case .classic:
                    sanitizedPrefs.activeLayoutID = WorkspaceLayout.classicID
                case .browser, .focus:
                    break
                }
            }

            if migrateLegacyShortcutsIfNeeded(&sanitizedPrefs) {
                try? await database.savePreferences(makeDiskSafePreferences(sanitizedPrefs))
            }

            self.preferences = sanitizedPrefs
            self.playbackSpeedRate = sanitizedPrefs.playbackSpeedRate
            self.preservePitchOnSpeedChange = sanitizedPrefs.preservePitchOnSpeedChange
            self.savedLayouts = loadedLayouts
            if let match = self.savedLayouts.first(where: { $0.id == sanitizedPrefs.activeLayoutID && $0.builtInKind != .nowPlaying }) {
                applyLayout(match, persist: false, recordUndo: false)
            } else if let songs = self.savedLayouts.first(where: { $0.id == WorkspaceLayout.songsID }) {
                applyLayout(songs, persist: false, recordUndo: false)
            } else if let first = self.savedLayouts.first(where: { $0.builtInKind != .nowPlaying }) {
                applyLayout(first, persist: false, recordUndo: false)
            }

            let loadedVTags = try await database.fetchVirtualTags()
            self.virtualTags = loadedVTags.isEmpty ? VirtualTagDefinition.builtIns : loadedVTags

            let loadedActionGroups = try await database.fetchTagActionGroups()
            self.tagActionGroups = loadedActionGroups.isEmpty ? TagActionGroup.builtIns : loadedActionGroups

            self.sources = try await database.fetchSources()
            await resolveSecurityScopedBookmarksForSources()

            #if !MAC_APP_STORE
            _ = ExternalFFmpegBookmarkStore.shared.restoreBookmarkIfPresent()
            #endif
            self.playlistFolders = try await database.fetchPlaylistFolders()
            self.manualPlaylists = try await database.fetchManualPlaylists()
            self.smartPlaylists = try await database.fetchSmartPlaylists()
            loadPersistedCustomAudioProfiles()
            loadPersistedPairedDevices()

            if launchOverrides.scanFolderPath == nil && !launchOverrides.loadDemoLibrary {
                restoreSessionViewState(from: sanitizedPrefs)
            }

            refreshInboxWatchBadgeInBackground()
            self.lastSpotlightIndexingEnabled = loadedPrefs.spotlightIndexingEnabled

            await reloadTracksFromDatabase()
            reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
            reviewPromptManager.recordAppActiveDay()
            AppCommandBridge.shared.delegate = self

            // Yield to allow SwiftUI/AppKit to render the primary window before non-critical startup work
            await Task.yield()

            // Audit #5: Run temp-file sweep & case-swap recovery AFTER first paint at background priority
            // with a 1-hour minimum age so startup never blocks walking a NAS or large spinning drive.
            let startupManagedDirs = self.sources.compactMap { source -> URL? in
                guard source.isOnline else { return nil }
                return URL(fileURLWithPath: source.rootPath, isDirectory: true)
            }
            let startupWriter = self.safeTagWriter
            let holdingRoot = self.appDataDirectory.appendingPathComponent("TrashUndoHolding", isDirectory: true)
            Task.detached(priority: .background) {
                startupWriter.sweepLeftoverTempFiles(managedDirectories: startupManagedDirs, minimumAgeSeconds: 3600)
                try? FileManager.default.removeItem(at: holdingRoot)
            }

            if !hasAppliedLaunchOverrides {
                hasAppliedLaunchOverrides = true
                if let scanPath = launchOverrides.scanFolderPath {
                    if preferences.tagWritePolicy != .neverModifyFiles {
                        preferences.tagWritePolicy = .neverModifyFiles
                        try? await database.savePreferences(preferences)
                    }
                    let scanURL = URL(fileURLWithPath: scanPath, isDirectory: true).standardizedFileURL
                    let alreadyAdded = sources.contains {
                        URL(fileURLWithPath: $0.rootPath, isDirectory: true).standardizedFileURL.path == scanURL.path
                    }
                    if !alreadyAdded, FileManager.default.fileExists(atPath: scanURL.path) {
                        await addSource(url: scanURL, mode: .nonDestructive)
                    }
                } else if launchOverrides.loadDemoLibrary && allTracks.isEmpty && libraryStats.totalTracks == 0 {
                    await loadDemoLibrary()
                }
            }

            if !suppressOnboarding && !preferences.hasCompletedOnboarding && allTracks.isEmpty && libraryStats.totalTracks == 0 {
                activeSheet = .onboarding
            } else if !allTracks.isEmpty || libraryStats.totalTracks > 0 {
                _ = presentStartingViewPickerIfNeeded()
            }

            // Recover any mid-batch persisted tag transaction manifests left on disk after a crash.
            let persistedDiskTxs = await Task.detached(priority: .utility) {
                startupWriter.loadPersistedTransactions()
            }.value
            if !persistedDiskTxs.isEmpty {
                let dbTxs = (try? await database.fetchTagTransactions(limit: 200)) ?? []
                let dbByID = Dictionary(uniqueKeysWithValues: dbTxs.map { ($0.id, $0) })
                for diskTx in persistedDiskTxs where !diskTx.snapshots.isEmpty {
                    if let existing = dbByID[diskTx.id] {
                        let existingHasBackups = existing.snapshots.contains { $0.rawTagBackupPath != nil }
                        let diskHasBackups = diskTx.snapshots.contains { $0.rawTagBackupPath != nil }
                        if diskTx.snapshots.count > existing.snapshots.count
                            || (diskHasBackups && !existingHasBackups)
                            || (diskTx.isRestored && !existing.isRestored) {
                            try? await database.saveTagTransaction(diskTx)
                        }
                    } else {
                        try? await database.saveTagTransaction(diskTx)
                    }
                }
            }

            self.tagTransactions = try await database.fetchTagTransactions(limit: 100)
            self.playHistory = try await database.fetchPlayHistory(limit: 200)
            self.scrobbleQueue = try await database.fetchScrobbleQueue()
            self.allBookmarks = (try? await database.fetchAllBookmarks()) ?? []
            refreshBookmarksForCurrentTrack()

            await applyPreferencesToEngines()
            try? await scrobbleManager.loadPersistedQueue()
            if preferences.lastFMEnabled || preferences.listenBrainzEnabled {
                await scrobbleManager.startAutoRetryLoop()
            }

            playbackEngine.deviceManager.startMonitoring()
            refreshAudioDevices()
            await syncAudioUnitsFromPreferences(isLaunchRestore: true)
            recomputeAutoEQRouting()
            updateActiveLibraryCatalogMetadata()
            startFolderWatchers()
            if !isUsingInMemoryDatabase {
                startAutoBackupLoop()
            }
            nowPlayingController.activate()
            if let dbErr = databaseOpenError {
                showToast(
                    "Database Open Failed",
                    detail: "Temporary in-memory mode active: \(dbErr)",
                    isError: true
                )
            }
        } catch {
            showToast("Library Load Failed", detail: error.localizedDescription, isError: true)
        }
    }

    private func wireSubsystems() {
        // Mirror AudioPlaybackEngine published properties cleanly
        playbackEngine.$status
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.playbackStatus = status
                self.updateExternalNowPlaying()
                #if !MAC_APP_STORE
                if status == .stopped && self.preferences.discordPresenceEnabled {
                    Task { await self.discordPresence.clearPresence() }
                }
                #endif
            }
            .store(in: &cancellables)

        playbackEngine.$currentTimeSeconds
            .receive(on: RunLoop.main)
            .sink { [weak self] t in
                guard let self else { return }
                self.playbackProgress.currentTimeSeconds = t
                self.checkScrobbleThresholdIfNeeded(elapsed: t)
            }
            .store(in: &cancellables)

        playbackEngine.$durationSeconds
            .receive(on: RunLoop.main)
            .sink { [weak self] d in self?.playbackProgress.durationSeconds = d }
            .store(in: &cancellables)

        playbackEngine.$signalPath
            .receive(on: RunLoop.main)
            .sink { [weak self] sp in self?.signalPath = sp }
            .store(in: &cancellables)

        // C2: Re-evaluate Auto-EQ routing live from emitted values (never reading stale pre-willSet @Published properties!)
        playbackEngine.$isExclusiveModeActive
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] isExclusive in
                self?.recomputeAutoEQRouting(isExclusiveOverride: isExclusive)
            }
            .store(in: &cancellables)

        playbackEngine.$isDoPActive
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] isDoP in
                self?.recomputeAutoEQRouting(isDoPOverride: isDoP)
            }
            .store(in: &cancellables)

        playbackEngine.$activeOutputDevice
            .dropFirst()
            .sink { [weak self] dev in
                guard let self else { return }
                if self.activeOutputDevice?.uid != dev?.uid {
                    self.activeOutputDevice = dev
                }
                self.recomputeAutoEQRouting(outputDeviceOverride: .some(dev))
            }
            .store(in: &cancellables)

        playbackEngine.$status
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.recomputeAutoEQRouting()
            }
            .store(in: &cancellables)

        playbackEngine.$sleepTimer
            .receive(on: RunLoop.main)
            .sink { [weak self] st in self?.sleepTimer = st }
            .store(in: &cancellables)

        playbackEngine.$abLoop
            .receive(on: RunLoop.main)
            .sink { [weak self] loop in self?.abLoop = loop }
            .store(in: &cancellables)

        playbackEngine.onTrackFinished = { [weak self] finishedTrack in
            Task { @MainActor [weak self] in
                await self?.handleTrackDidFinish(finishedTrack)
            }
        }

        playbackEngine.onPlaybackError = { [weak self] failedTrack, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let detail = failedTrack.map { "\($0.displayTitle): \(error.localizedDescription)" }
                    ?? error.localizedDescription
                self.showToast("Playback Error", detail: detail, isError: true)
            }
        }

        playbackEngine.onOutputDeviceDisconnectedPause = { [weak self] disconnectedName in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let detail = disconnectedName.map { "\($0) disconnected" } ?? "Audio output disconnected"
                self.showToast("Playback Paused", detail: detail)
            }
        }

        AppleScriptBridge.liveSnapshotProvider = { [weak self] in
            self?.makeCurrentNowPlayingSnapshot()
        }

        playbackEngine.audioUnitHost.onChainStateUpdated = { [weak self] updatedSlots, overloadWarning in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleAudioUnitRuntimeUpdate(slots: updatedSlots, overloadWarning: overloadWarning)
            }
        }

        playbackEngine.deviceManager.onDevicesChanged = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAudioDevices()
            }
        }

        networkRendererDiscovery.onRenderersChanged = { [weak self] renderers in
            Task { @MainActor [weak self] in
                self?.networkRenderers = renderers
            }
        }
        // NOTE: Network renderer discovery starts lazily via beginOutputDiscovery() only while
        // the output picker or audio settings are open, with zero idle Bonjour/SSDP sockets at rest.

        nowPlayingController.bind(
            to: playbackEngine,
            onPlay: { [weak self] in
                Task { @MainActor in await self?.handlePlay() }
            },
            onTogglePlayPause: { [weak self] in
                self?.togglePlayPause()
            },
            onNextTrack: { [weak self] in Task { @MainActor in await self?.nextTrack() } },
            onPreviousTrack: { [weak self] in Task { @MainActor in await self?.previousTrack() } },
            onLikeChanged: { [weak self] loved in
                Task { @MainActor in
                    guard let track = self?.currentTrack else { return }
                    await self?.setTrackLoved(trackID: track.id, isLoved: loved)
                }
            },
            onRatingChanged: { [weak self] rating in
                Task { @MainActor in
                    guard let track = self?.currentTrack else { return }
                    await self?.setTrackRating(trackID: track.id, rating: rating)
                }
            }
        )
    }

    // MARK: - Reload & Filtering
    public func reloadTracksFromDatabase() async {
        if let primary = primaryState {
            await primary.reloadTracksFromDatabase()
            return
        }
        do {
            virtualizedTrackStore.invalidate()
            let stats = try await database.fetchLibraryStats()
            self.libraryStats = stats

            if stats.totalTracks > virtualizationThreshold {
                // Virtualized large-library mode: keep launch instant and RAM low on All Tracks / Recently Added / Source.
                // Non-virtualized views (Albums, Artists, Radio, Insights, Devices, etc.) hydrate on demand cleanly (P0-1).
                hydrationGeneration &+= 1
                largeLibraryHydrationTask?.cancel()
                largeLibraryHydrationTask = nil
                self.isHydratingLargeLibrary = false
                self.isVirtualizedLibraryMode = true
                if !self.allTracks.isEmpty { self.allTracks = [] }
                if !self.tracksByID.isEmpty { self.tracksByID = [:] }
                if !self.displayedTracks.isEmpty { self.displayedTracks = [] }
                // Audit #1: Retain resolvedTrackCache entries for active playback, queue, and selection across reloads.
                let retainIDs = Set(queueTrackIDs)
                    .union(selectedTrackIDs)
                    .union(currentTrack.map { [$0.id] } ?? [])
                self.resolvedTrackCache = self.resolvedTrackCache.filter { retainIDs.contains($0.key) }
                if let ct = self.currentTrack { self.resolvedTrackCache[ct.id] = ct }
                self.libraryDataRevision &+= 1
                await syncSkippedInAutomationCacheFromDB()
                recomputeDisplayedTracks()
                refreshResolvedSelectedTracksIfNeeded()
                scheduleQueueTracksHydration()
                return
            }

            self.isVirtualizedLibraryMode = false
            self.virtualizedRowCount = 0
            let tracks = try await database.fetchAllTracks(sort: sortSpec, limit: nil, offset: 0)
            self.allTracks = tracks
            var dict: [UUID: Track] = [:]
            dict.reserveCapacity(tracks.count)
            for t in tracks { dict[t.id] = t }
            self.tracksByID = dict
            let skippedIDs = Set(tracks.filter(\.isSkippedInAutomation).map(\.id))
            self.skippedInAutomationTrackIDs = skippedIDs
            queueManager.setSkippedInAutomationIDs(skippedIDs)
            queueManager.updateTrackMetadata(tracks)
            self.libraryDataRevision &+= 1
            recomputeDisplayedTracks()
        } catch {
            showToast("Database Read Error", detail: error.localizedDescription, isError: true)
        }
    }

    /// Incrementally patches `allTracks` and `tracksByID` without reloading the entire SQLite library.
    public func applyUpsertedTracks(_ upserted: [Track], refreshedStats: LibraryStats? = nil) {
        if let primary = primaryState {
            primary.applyUpsertedTracks(upserted, refreshedStats: refreshedStats)
            return
        }
        guard !upserted.isEmpty else { return }
        virtualizedTrackStore.invalidate()
        // P0-B: Only skip patching in-memory arrays when unhydrated (`allTracks.isEmpty`).
        // Once a virtualized library is hydrated, keep `allTracks` & `tracksByID` strictly in sync with edits!
        if isVirtualizedLibraryMode && allTracks.isEmpty {
            for track in upserted {
                if currentTrack?.id == track.id {
                    currentTrack = track
                }
                if tracksByID[track.id] != nil {
                    tracksByID[track.id] = track
                }
                if resolvedTrackCache[track.id] != nil || selectedTrackIDs.contains(track.id) || queueTrackIDs.contains(track.id) {
                    cacheResolvedTrack(track)
                }
                if queueTracksByID[track.id] != nil || queueTrackIDs.contains(track.id) {
                    queueTracksByID[track.id] = track
                }
                if let idx = resolvedSelectedTracks.firstIndex(where: { $0.id == track.id }) {
                    resolvedSelectedTracks[idx] = track
                }
            }
            if let refreshedStats {
                self.libraryStats = refreshedStats
            }
            queueManager.updateTrackMetadata(upserted)
            self.libraryDataRevision &+= 1
            recomputeDisplayedTracks()
            return
        }
        if upserted.count <= 4 {
            for track in upserted {
                tracksByID[track.id] = track
                if queueTracksByID[track.id] != nil {
                    queueTracksByID[track.id] = track
                }
                if let idx = allTracks.firstIndex(where: { $0.id == track.id }) {
                    allTracks[idx] = track
                } else {
                    allTracks.append(track)
                }
                if currentTrack?.id == track.id {
                    currentTrack = track
                }
            }
        } else {
            var indexByID: [UUID: Int] = [:]
            indexByID.reserveCapacity(allTracks.count)
            for (idx, t) in allTracks.enumerated() {
                indexByID[t.id] = idx
            }
            for track in upserted {
                tracksByID[track.id] = track
                if queueTracksByID[track.id] != nil {
                    queueTracksByID[track.id] = track
                }
                if let idx = indexByID[track.id] {
                    allTracks[idx] = track
                } else {
                    indexByID[track.id] = allTracks.count
                    allTracks.append(track)
                }
                if currentTrack?.id == track.id {
                    currentTrack = track
                }
            }
        }
        if let refreshedStats {
            self.libraryStats = refreshedStats
        }
        queueManager.updateTrackMetadata(upserted)
        self.libraryDataRevision &+= 1
        recomputeDisplayedTracks()
    }

    /// Incrementally removes deleted track IDs from `allTracks` and `tracksByID` without a full database reload.
    public func applyDeletedTrackIDs(_ deletedIDs: Set<UUID>, refreshedStats: LibraryStats? = nil) {
        if let primary = primaryState {
            primary.applyDeletedTrackIDs(deletedIDs, refreshedStats: refreshedStats)
            return
        }
        guard !deletedIDs.isEmpty else { return }
        virtualizedTrackStore.invalidate()
        // P0-B: Only skip patching in-memory arrays when unhydrated (`allTracks.isEmpty`).
        if isVirtualizedLibraryMode && allTracks.isEmpty {
            for id in deletedIDs {
                tracksByID.removeValue(forKey: id)
                resolvedTrackCache.removeValue(forKey: id)
                queueTracksByID.removeValue(forKey: id)
            }
            resolvedSelectedTracks.removeAll { deletedIDs.contains($0.id) }
            selectedTrackIDs.subtract(deletedIDs)
            if let currentID = currentTrack?.id, deletedIDs.contains(currentID) {
                currentTrack = nil
            }
            if let refreshedStats {
                self.libraryStats = refreshedStats
            }
            self.libraryDataRevision &+= 1
            recomputeDisplayedTracks()
            return
        }
        for id in deletedIDs {
            tracksByID.removeValue(forKey: id)
            resolvedTrackCache.removeValue(forKey: id)
            queueTracksByID.removeValue(forKey: id)
        }
        resolvedSelectedTracks.removeAll { deletedIDs.contains($0.id) }
        allTracks.removeAll { deletedIDs.contains($0.id) }
        selectedTrackIDs.subtract(deletedIDs)
        if let currentID = currentTrack?.id, deletedIDs.contains(currentID) {
            currentTrack = nil
        }
        if let refreshedStats {
            self.libraryStats = refreshedStats
        }
        self.libraryDataRevision &+= 1
        recomputeDisplayedTracks()
    }

    public var hasActiveTrackFilters: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || focusFilter.isActive
            || (showColumnBrowser && columnBrowserSelections.values.contains { !$0.isEmpty })
    }

    public var currentDestinationUnfilteredCount: Int {
        switch destination {
        case .inbox:
            return inboxTracksCount
        case .source(let sid):
            return allTracks.reduce(0) { $0 + ($1.sourceID == sid ? 1 : 0) }
        case .manualPlaylist(let pid):
            guard let pl = manualPlaylists.first(where: { $0.id == pid }) else { return 0 }
            return pl.trackIDs.reduce(0) { $0 + (tracksByID[$1] != nil ? 1 : 0) }
        case .smartPlaylist(let spid):
            guard let sp = smartPlaylists.first(where: { $0.id == spid }) else { return 0 }
            let sourceNames = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
            return smartPlaylistEvaluator.evaluate(
                sp,
                tracks: allTracks,
                virtualTagDefinitions: virtualTags,
                sourceNames: sourceNames
            ).count
        default:
            return isVirtualizedLibraryMode ? libraryStats.totalTracks : allTracks.count
        }
    }

    public func goToAlbum(for track: Track) {
        guard !track.album.isEmpty else { return }
        if hasActiveTrackFilters {
            searchQuery = ""
            focusFilter.clear()
            columnBrowserSelections.removeAll()
        }
        pendingAlbumSelection = PendingAlbumSelection(
            album: track.album,
            albumArtist: track.albumArtistDisplay
        )
        destination = .albums
    }

    public func goToArtist(named artistName: String) {
        let trimmed = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if hasActiveTrackFilters {
            searchQuery = ""
            focusFilter.clear()
            columnBrowserSelections.removeAll()
        }
        pendingArtistName = trimmed
        destination = .artists
    }

    public func showInFolderView(directoryPath: String) {
        let trimmed = directoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if hasActiveTrackFilters {
            searchQuery = ""
            focusFilter.clear()
            columnBrowserSelections.removeAll()
        }
        pendingFolderPath = trimmed
        destination = .folders
    }

    private func scheduleSearchRefresh() {
        searchDebounceTask?.cancel()
        searchDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 65_000_000)
            guard !Task.isCancelled else { return }
            self?.recomputeDisplayedTracks()
        }
    }

    public func recomputeDisplayedTracks() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if studioPagesAlbums {
            filterTask?.cancel()
            displayedTracksRevision &+= 1
            virtualizedQueryRevision &+= 1
            return
        }

        // Virtualized 500k-scale SQLite windowed path (never materializes full library in RAM)
        if supportsVirtualizedTableForCurrentDestination {
            filterTask?.cancel()
            let store = virtualizedTrackStore
            let effectiveSort = virtualizedActiveSortSpec
            let scopedSourceID = virtualizedActiveSourceID
            let capturedVTags = virtualTags

            filterTask = Task(priority: .userInitiated) { [weak self] in
                do {
                    // Warm page 0 first so visible rows paint immediately (< 15 ms at 500k)
                    _ = try await store.fetchPage(
                        offset: 0,
                        limit: store.pageSize,
                        sort: effectiveSort,
                        query: trimmed,
                        sourceID: scopedSourceID,
                        virtualTags: capturedVTags
                    )
                    guard !Task.isCancelled else { return }
                    let total = try await store.count(
                        matching: trimmed,
                        sourceID: scopedSourceID,
                        virtualTags: capturedVTags
                    )
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.virtualizedRowCount = total
                        self.virtualizedQueryRevision &+= 1
                        self.displayedTracksRevision &+= 1
                        if !self.selectedTrackIDs.isEmpty {
                            self.refreshResolvedSelectedTracksIfNeeded()
                        }
                        if self.studioWorkspace.showStatusBar {
                            self.refreshStatusBarStats()
                        }
                    }
                } catch {
                    // Preserve last known window on cancellation/transient failure
                }
            }
            return
        }

        // C1 & H6: In virtualized mode (> 10k tracks), `.albums` (SQLite-backed AlbumGridViewModel),
        // `.inbox` (SQLite-backed Inbox), and `.theater` (stage-only) must never trigger full `allTracks` hydration.
        if isVirtualizedLibraryMode {
            switch destination {
            case .albums, .inbox, .theater:
                filterTask?.cancel()
                if !displayedTracks.isEmpty {
                    displayedTracksRevision &+= 1
                    displayedTracks = []
                }
                return
            default:
                break
            }
        }

        let sourceNames = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
        let inboxSourceIDs = Set(sources.filter(\.isInbox).map(\.id))
        let capturedFocus = focusFilter
        let capturedPivots = metadataPivotFilters
        let extras = extraFacetSelections

        // P0-1: In virtualized mode (> 10k tracks), never leave playlists, browse views, column filters, or v2 tools empty!
        if isVirtualizedLibraryMode && allTracks.isEmpty && libraryStats.totalTracks > 0 {
            if case .manualPlaylist(let pid) = destination,
               let pl = manualPlaylists.first(where: { $0.id == pid }) {
                filterTask?.cancel()
                let db = database
                let capturedManual = manualPlaylists
                let capturedSmart = smartPlaylists
                let capturedEval = smartPlaylistEvaluator
                let capturedVTags = virtualTags
                let capturedShowCol = studioFilters
                let capturedColSel = columnBrowserSelections
                let capturedSort = sortSpec
                let capturedDest = destination
                let idsToLoad = pl.trackIDs
                filterTask = Task(priority: .userInitiated) { [weak self] in
                    let fetched = (try? await db.fetchTracks(ids: idsToLoad)) ?? []
                    guard !Task.isCancelled else { return }
                    var byID: [UUID: Track] = [:]
                    byID.reserveCapacity(fetched.count)
                    for t in fetched { byID[t.id] = t }
                    let result = Self.computeFilteredTracks(
                        allTracks: fetched,
                        tracksByID: byID,
                        destination: capturedDest,
                        manualPlaylists: capturedManual,
                        smartPlaylists: capturedSmart,
                        smartEvaluator: capturedEval,
                        virtualTags: capturedVTags,
                        sourceNames: sourceNames,
                        inboxSourceIDs: inboxSourceIDs,
                        showColumnBrowser: capturedShowCol,
                        columnSelections: capturedColSel, extraSelections: extras,
                        focusFilter: capturedFocus,
                        metadataPivotFilters: capturedPivots,
                        searchQuery: trimmed,
                        sortSpec: capturedSort
                    )
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        for t in fetched { self.tracksByID[t.id] = t }
                        self.displayedTracksRevision &+= 1
                        self.displayedTracks = result
                        self.pruneHiddenSelectionIfTableDestination(visibleTracks: result)
                        if self.studioWorkspace.showStatusBar {
                            self.refreshStatusBarStats()
                        }
                    }
                }
                return
            }

            if largeLibraryHydrationTask == nil {
                largeLibraryHydrationTask = Task(priority: .userInitiated) { [weak self] in
                    await self?.ensureAllTracksHydratedIfNeeded()
                }
            }
            return
        }

        // Fast synchronous path for small libraries (<= 2,500 tracks)
        if allTracks.count <= 2_500 {
            filterTask?.cancel()
            let result = Self.computeFilteredTracks(
                allTracks: allTracks,
                tracksByID: tracksByID,
                destination: destination,
                manualPlaylists: manualPlaylists,
                smartPlaylists: smartPlaylists,
                smartEvaluator: smartPlaylistEvaluator,
                virtualTags: virtualTags,
                sourceNames: sourceNames,
                inboxSourceIDs: inboxSourceIDs,
                showColumnBrowser: studioFilters,
                columnSelections: columnBrowserSelections, extraSelections: extras,
                focusFilter: capturedFocus,
                metadataPivotFilters: capturedPivots,
                searchQuery: trimmed,
                sortSpec: sortSpec
            )
            self.displayedTracksRevision &+= 1
            self.displayedTracks = result
            pruneHiddenSelectionIfTableDestination(visibleTracks: result)
            if studioWorkspace.showStatusBar {
                refreshStatusBarStats()
            }
            return
        }

        // Large-library asynchronous path (scales cleanly to 200k+ tracks using SQLite FTS5 + background sort)
        filterTask?.cancel()
        let capturedAll = allTracks
        let capturedByID = tracksByID
        let capturedDest = destination
        let capturedManual = manualPlaylists
        let capturedSmart = smartPlaylists
        let capturedEval = smartPlaylistEvaluator
        let capturedVTags = virtualTags
        let capturedShowCol = studioFilters
        let capturedColSel = columnBrowserSelections
        let capturedSort = sortSpec
        let db = database

        filterTask = Task.detached(priority: .userInitiated) { [weak self] in
            // Use SQLite FTS5 + full query parity via searchTrackIDs across destinations at scale
            let candidateTracks: [Track]
            let queryAlreadyApplied: Bool
            if !trimmed.isEmpty {
                let parsedQuery = SearchQueryParser.parse(trimmed)
                let scopedSourceID: UUID?
                if case .source(let sid) = capturedDest {
                    scopedSourceID = sid
                } else {
                    scopedSourceID = nil
                }
                if let matchedIDs = try? await db.searchTrackIDs(
                    query: parsedQuery,
                    sourceID: scopedSourceID,
                    virtualTags: capturedVTags
                ) {
                    candidateTracks = capturedAll.filter { matchedIDs.contains($0.id) }
                    queryAlreadyApplied = true
                } else {
                    candidateTracks = capturedAll
                    queryAlreadyApplied = false
                }
            } else {
                candidateTracks = capturedAll
                queryAlreadyApplied = false
            }
            guard !Task.isCancelled else { return }

            let effectiveTracksByID: [UUID: Track]
            if queryAlreadyApplied, case .manualPlaylist = capturedDest {
                var filteredMap: [UUID: Track] = [:]
                filteredMap.reserveCapacity(candidateTracks.count)
                for t in candidateTracks { filteredMap[t.id] = t }
                effectiveTracksByID = filteredMap
            } else {
                effectiveTracksByID = capturedByID
            }

            let result = Self.computeFilteredTracks(
                allTracks: candidateTracks,
                tracksByID: effectiveTracksByID,
                destination: capturedDest,
                manualPlaylists: capturedManual,
                smartPlaylists: capturedSmart,
                smartEvaluator: capturedEval,
                virtualTags: capturedVTags,
                sourceNames: sourceNames,
                inboxSourceIDs: inboxSourceIDs,
                showColumnBrowser: capturedShowCol,
                columnSelections: capturedColSel, extraSelections: extras,
                focusFilter: capturedFocus,
                metadataPivotFilters: capturedPivots,
                searchQuery: queryAlreadyApplied ? "" : trimmed,
                sortSpec: capturedSort
            )
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.displayedTracksRevision &+= 1
                self.displayedTracks = result
                self.pruneHiddenSelectionIfTableDestination(visibleTracks: result)
                if self.studioWorkspace.showStatusBar {
                    self.refreshStatusBarStats()
                }
            }
        }
    }

    private func pruneHiddenSelectionIfTableDestination(visibleTracks: [Track]) {
        guard !isScanning else { return }
        guard !selectedTrackIDs.isEmpty else { return }
        switch destination {
        case .allTracks, .inbox, .recentlyAdded, .manualPlaylist, .smartPlaylist, .source:
            let visibleIDs = Set(visibleTracks.map(\.id))
            let pruned = selectedTrackIDs.intersection(visibleIDs)
            if pruned != selectedTrackIDs {
                selectedTrackIDs = pruned
            }
        default:
            break
        }
    }

    private nonisolated static func computeFilteredTracks(
        allTracks: [Track],
        tracksByID: [UUID: Track],
        destination: SidebarDestination,
        manualPlaylists: [ManualPlaylist],
        smartPlaylists: [SmartPlaylist],
        smartEvaluator: SmartPlaylistEvaluator,
        virtualTags: [VirtualTagDefinition],
        sourceNames: [UUID: String],
        inboxSourceIDs: Set<UUID>,
        showColumnBrowser: Bool,
        columnSelections: [BrowserPaneField: Set<String>],
        extraSelections: [String: Set<String>],
        focusFilter: FocusFilterState,
        metadataPivotFilters: [MetadataPivotFilter] = [],
        searchQuery: String,
        sortSpec: TrackSortSpec
    ) -> [Track] {
        var base: [Track]
        switch destination {
        case .allTracks, .albums, .artists, .genres, .classical, .folders,
             .yearsAndDecades, .hiResAndFormats, .radio, .insights, .devices, .device,
             .tagWorkbench, .libraryHealth, .duplicateFinder, .genreCleanup,
             .virtualTags, .cueAndConverter, .importExport, .eqAndDSP, .playQueue, .theater:
            base = allTracks
        case .inbox:
            base = allTracks.filter { track in
                guard let sid = track.sourceID else { return false }
                return inboxSourceIDs.contains(sid)
            }
        case .recentlyAdded:
            base = allTracks.sorted { $0.dateAdded > $1.dateAdded }
        case .source(let sid):
            base = allTracks.filter { $0.sourceID == sid }
        case .manualPlaylist(let pid):
            if let playlist = manualPlaylists.first(where: { $0.id == pid }) {
                base = playlist.trackIDs.compactMap { tracksByID[$0] }
            } else {
                base = []
            }
        case .smartPlaylist(let spid):
            if let sp = smartPlaylists.first(where: { $0.id == spid }) {
                base = smartEvaluator.evaluate(
                    sp,
                    tracks: allTracks,
                    virtualTagDefinitions: virtualTags,
                    sourceNames: sourceNames
                )
            } else {
                base = []
            }
        }

        if showColumnBrowser {
            for (key, values) in extraSelections where !values.isEmpty {
                base = base.filter { !values.isDisjoint(with: Self.extraValues(key, $0, virtualTags)) }
            }
        }
        if showColumnBrowser && !columnSelections.isEmpty {
            let vEngine = VirtualTagEngine.shared
            for (field, selected) in columnSelections where !selected.isEmpty {
                base = base.filter { track in
                    let values = Self.staticColumnValues(for: field, track: track, vEngine: vEngine, virtualTags: virtualTags, sourceNames: sourceNames)
                    return values.contains { selected.contains($0) }
                }
            }
        }

        if focusFilter.isActive {
            base = base.filter { focusFilter.matches($0) }
        }

        if !metadataPivotFilters.isEmpty {
            base = base.filter { track in
                metadataPivotFilters.allSatisfy { pivot in
                    pivot.field.matches(track: track, value: pivot.value)
                }
            }
        }

        if !searchQuery.isEmpty {
            let parsed = SearchQueryParser.parse(searchQuery)
            let needsVTags = parsed.referencesVirtualTags
            let vEngine = VirtualTagEngine.shared
            base = base.filter { track in
                let vMap = needsVTags ? vEngine.evaluateAll(definitions: virtualTags, for: track) : [:]
                let sName = track.sourceID.flatMap { sourceNames[$0] }
                return parsed.matches(track: track, virtualTags: vMap, sourceName: sName)
            }
        }

        switch destination {
        case .manualPlaylist:
            if sortSpec.field != "trackNumber" {
                base = Self.staticSortTracks(base, by: sortSpec, virtualTags: virtualTags)
            }
        case .smartPlaylist, .recentlyAdded:
            break
        default:
            base = Self.staticSortTracks(base, by: sortSpec, virtualTags: virtualTags)
        }
        return base
    }

    nonisolated static func staticColumnValues(
        for field: BrowserPaneField,
        track: Track,
        vEngine: VirtualTagEngine,
        virtualTags: [VirtualTagDefinition],
        sourceNames: [UUID: String]
    ) -> [String] {
        switch field {
        case .genre: return track.genres.isEmpty ? ["(No Genre)"] : track.genres
        case .albumArtist: return [track.albumArtistDisplay.isEmpty ? "(Unknown Artist)" : track.albumArtistDisplay]
        case .artist: return track.artists.isEmpty ? ["(Unknown Artist)"] : track.artists
        case .album: return [track.album.isEmpty ? "(No Album)" : track.album]
        case .composer: return track.composers.isEmpty ? ["(No Composer)"] : track.composers
        case .work: return [track.work?.isEmpty == false ? track.work! : "(No Work)"]
        case .conductor: return track.conductors.isEmpty ? ["(No Conductor)"] : track.conductors
        case .year: return [track.year.map(String.init) ?? "(Unknown Year)"]
        case .decade:
            if let def = virtualTags.first(where: { $0.key == "decade" }) {
                return [vEngine.evaluate(definition: def, for: track)]
            }
            return [track.year.map { "\(($0 / 10) * 10)s" } ?? "Unknown"]
        case .format: return [track.format.displayName]
        case .hiRes: return [track.computedIsHiRes ? "Hi-Res" : (track.isLossless ? "CD Lossless" : "Lossy")]
        case .recordLabel: return [track.recordLabel?.isEmpty == false ? track.recordLabel! : "(No Label)"]
        case .source: return [track.sourceID.flatMap { sourceNames[$0] } ?? "(Unassigned)"]
        }
    }

    private func columnValues(
        for field: BrowserPaneField,
        track: Track,
        vEngine: VirtualTagEngine,
        sourceNames: [UUID: String]
    ) -> [String] {
        Self.staticColumnValues(for: field, track: track, vEngine: vEngine, virtualTags: virtualTags, sourceNames: sourceNames)
    }

    public func columnBrowserItems(for paneIndex: Int) -> [String] {
        let panes = activeLayout.columnBrowserPanes
        guard paneIndex >= 0 && paneIndex < panes.count else { return [] }
        let targetField = panes[paneIndex]
        let sourceNames = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
        let vEngine = VirtualTagEngine.shared

        // Cascading filter: apply selections from earlier panes only
        var subset = allTracks
        if case .source(let sid) = destination {
            subset = subset.filter { $0.sourceID == sid }
        }
        for priorIdx in 0..<paneIndex {
            let priorField = panes[priorIdx]
            if let sel = columnBrowserSelections[priorField], !sel.isEmpty {
                subset = subset.filter { track in
                    columnValues(for: priorField, track: track, vEngine: vEngine, sourceNames: sourceNames)
                        .contains { sel.contains($0) }
                }
            }
        }

        var unique = Set<String>()
        for t in subset {
            for val in columnValues(for: targetField, track: t, vEngine: vEngine, sourceNames: sourceNames) {
                unique.insert(val)
            }
        }
        return unique.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func toggleColumnBrowserSelection(field: BrowserPaneField, value: String) {
        var set = columnBrowserSelections[field] ?? []
        if set.contains(value) {
            set.remove(value)
        } else {
            set = [value]
        }
        columnBrowserSelections[field] = set
        recomputeDisplayedTracks()
    }

    public func clearColumnBrowserSelections() {
        extraFacetSelections.removeAll()
        columnBrowserSelections.removeAll()
        recomputeDisplayedTracks()
    }

    public func sortTracks(_ tracks: [Track], by spec: TrackSortSpec) -> [Track] {
        Self.staticSortTracks(tracks, by: spec, virtualTags: virtualTags)
    }

    private nonisolated static func staticSortTracks(_ tracks: [Track], by spec: TrackSortSpec, virtualTags: [VirtualTagDefinition]) -> [Track] {
        let asc = spec.ascending
        let vEngine = VirtualTagEngine.shared
        return tracks.sorted { a, b in
            let cmp: ComparisonResult
            if spec.field.hasPrefix("virtual:") {
                let key = String(spec.field.dropFirst("virtual:".count))
                let def = virtualTags.first(where: { $0.key == key })
                let va = def.map { vEngine.evaluate(definition: $0, for: a) } ?? ""
                let vb = def.map { vEngine.evaluate(definition: $0, for: b) } ?? ""
                cmp = va.localizedStandardCompare(vb)
            } else {
                switch spec.field {
                case "trackNumber":
                    let da = a.discNumber ?? 1, db = b.discNumber ?? 1
                    if da != db { cmp = da < db ? .orderedAscending : .orderedDescending }
                    else { cmp = (a.trackNumber ?? 0) < (b.trackNumber ?? 0) ? .orderedAscending : ((a.trackNumber ?? 0) > (b.trackNumber ?? 0) ? .orderedDescending : .orderedSame) }
                case "title": cmp = (a.sortTitle ?? a.displayTitle).localizedStandardCompare(b.sortTitle ?? b.displayTitle)
                case "artist": cmp = (a.sortArtist ?? a.artistDisplay).localizedStandardCompare(b.sortArtist ?? b.artistDisplay)
                case "albumArtist": cmp = (a.sortAlbumArtist ?? a.albumArtistDisplay).localizedStandardCompare(b.sortAlbumArtist ?? b.albumArtistDisplay)
                case "genre": cmp = a.genreDisplay.localizedStandardCompare(b.genreDisplay)
                case "composer": cmp = (a.sortComposer ?? a.composerDisplay).localizedStandardCompare(b.sortComposer ?? b.composerDisplay)
                case "work": cmp = (a.work ?? "").localizedStandardCompare(b.work ?? "")
                case "movement": cmp = (a.movement ?? "").localizedStandardCompare(b.movement ?? "")
                case "conductor": cmp = a.conductorDisplay.localizedStandardCompare(b.conductorDisplay)
                case "year": cmp = compareOptional(a.year, b.year)
                case "duration": cmp = a.effectiveDurationSeconds < b.effectiveDurationSeconds ? .orderedAscending : (a.effectiveDurationSeconds > b.effectiveDurationSeconds ? .orderedDescending : .orderedSame)
                case "rating": cmp = a.rating < b.rating ? .orderedAscending : (a.rating > b.rating ? .orderedDescending : .orderedSame)
                case "playCount": cmp = a.playCount < b.playCount ? .orderedAscending : (a.playCount > b.playCount ? .orderedDescending : .orderedSame)
                case "bitrate": cmp = a.bitrateKbps < b.bitrateKbps ? .orderedAscending : (a.bitrateKbps > b.bitrateKbps ? .orderedDescending : .orderedSame)
                case "sampleRate": cmp = a.sampleRate < b.sampleRate ? .orderedAscending : (a.sampleRate > b.sampleRate ? .orderedDescending : .orderedSame)
                case "dynamicRange": cmp = compareOptional(a.dynamicRangeDR, b.dynamicRangeDR)
                case "integrity":
                    let ra = SpectralVerdict.resolved(from: a.spectralVerdict).severityRank
                    let rb = SpectralVerdict.resolved(from: b.spectralVerdict).severityRank
                    cmp = ra < rb ? .orderedAscending : (ra > rb ? .orderedDescending : .orderedSame)
                case "format": cmp = a.format.displayName.localizedStandardCompare(b.format.displayName)
                case "dateAdded": cmp = a.dateAdded < b.dateAdded ? .orderedAscending : (a.dateAdded > b.dateAdded ? .orderedDescending : .orderedSame)
                default: // album
                    let albCmp = (a.sortAlbum ?? a.album).localizedStandardCompare(b.sortAlbum ?? b.album)
                    if albCmp != .orderedSame {
                        cmp = albCmp
                    } else if (a.discNumber ?? 1) != (b.discNumber ?? 1) {
                        cmp = (a.discNumber ?? 1) < (b.discNumber ?? 1) ? .orderedAscending : .orderedDescending
                    } else {
                        cmp = (a.trackNumber ?? 0) < (b.trackNumber ?? 0) ? .orderedAscending : ((a.trackNumber ?? 0) > (b.trackNumber ?? 0) ? .orderedDescending : .orderedSame)
                    }
                }
            }
            if cmp == .orderedSame {
                return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            }
            return asc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }

    private nonisolated static func compareOptional<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case (let x?, let y?):
            if x < y { return .orderedAscending }
            if x > y { return .orderedDescending }
            return .orderedSame
        }
    }

    // MARK: - Selection & Memoized Projections
    public var selectedTracks: [Track] {
        guard !selectedTrackIDs.isEmpty else { return [] }
        if !displayedTracks.isEmpty {
            let fromDisplayed = displayedTracks.filter { selectedTrackIDs.contains($0.id) }
            if fromDisplayed.count == selectedTrackIDs.count {
                return fromDisplayed
            }
            if !fromDisplayed.isEmpty {
                let foundIDs = Set(fromDisplayed.map(\.id))
                let leftover = selectedTrackIDs.subtracting(foundIDs)
                    .sorted { $0.uuidString < $1.uuidString }
                    .compactMap { tracksByID[$0] ?? queueTracksByID[$0] ?? resolvedTrackCache[$0] }
                return fromDisplayed + leftover
            }
        }
        if !resolvedSelectedTracks.isEmpty {
            let fromResolved = resolvedSelectedTracks.filter { selectedTrackIDs.contains($0.id) }
            if fromResolved.count == selectedTrackIDs.count {
                return fromResolved
            }
            if !fromResolved.isEmpty {
                let foundIDs = Set(fromResolved.map(\.id))
                let leftover = selectedTrackIDs.subtracting(foundIDs)
                    .sorted { $0.uuidString < $1.uuidString }
                    .compactMap { tracksByID[$0] ?? queueTracksByID[$0] ?? resolvedTrackCache[$0] }
                return fromResolved + leftover
            }
        }
        if !allTracks.isEmpty {
            let fromAll = allTracks.filter { selectedTrackIDs.contains($0.id) }
            if !fromAll.isEmpty { return fromAll }
        }
        return selectedTrackIDs
            .sorted { $0.uuidString < $1.uuidString }
            .compactMap { tracksByID[$0] ?? queueTracksByID[$0] ?? resolvedTrackCache[$0] }
    }

    public var albums: [AlbumSummary] {
        if cachedAlbumsRevision != displayedTracksRevision {
            cachedAlbums = LibraryDatabase.buildAlbums(from: displayedTracks)
            cachedAlbumsRevision = displayedTracksRevision
        }
        return cachedAlbums
    }

    public var classicalWorks: [ClassicalWorkSummary] {
        if cachedClassicalRevision != displayedTracksRevision {
            cachedClassicalWorks = LibraryDatabase.buildClassicalWorks(from: displayedTracks)
            cachedClassicalRevision = displayedTracksRevision
        }
        return cachedClassicalWorks
    }

    public var folderTree: [FolderTreeNode] {
        if cachedFolderTreeRevision != displayedTracksRevision {
            cachedFolderTree = LibraryDatabase.buildFolderTree(from: displayedTracks, sources: sources)
            cachedFolderTreeRevision = displayedTracksRevision
        }
        return cachedFolderTree
    }

    // MARK: - Lazy Network Audio Discovery (Zero Idle Sockets)
    public func beginOutputDiscovery() {
        if let primary = primaryState {
            primary.beginOutputDiscovery()
            return
        }
        outputDiscoveryRefCount += 1
        if outputDiscoveryRefCount == 1 {
            networkRendererDiscovery.startDiscovery(includeSSDP: true)
        }
    }

    public func endOutputDiscovery() {
        if let primary = primaryState {
            primary.endOutputDiscovery()
            return
        }
        outputDiscoveryRefCount = max(0, outputDiscoveryRefCount - 1)
        if outputDiscoveryRefCount == 0 {
            networkRendererDiscovery.stopDiscovery()
        }
    }

    // MARK: - Bounded Artwork Cache Helpers
    public func artworkImage(for track: Track, maxPixelSize: Int = 192) -> NSImage? {
        guard let hash = track.artworkHash, !hash.isEmpty else { return nil }
        return artworkCache.cachedThumbnail(hash: hash, maxPixelSize: maxPixelSize)
    }

    public func artworkImage(forHash hash: String?, maxPixelSize: Int = 384) -> NSImage? {
        guard let hash, !hash.isEmpty else { return nil }
        return artworkCache.cachedThumbnail(hash: hash, maxPixelSize: maxPixelSize)
    }

    // MARK: - Playback & Queue Control
    public func playTrackFromVirtualizedTable(
        id: UUID,
        sort: TrackSortSpec,
        query: String,
        sourceID: UUID?
    ) async {
        if let primary = primaryState {
            await primary.playTrackFromVirtualizedTable(id: id, sort: sort, query: query, sourceID: sourceID)
            return
        }
        guard let track = await resolveFullTrack(id: id) else { return }
        guard !track.isOffline else {
            showToast("Track Offline", detail: "Reconnect the drive containing \(track.displayTitle).", isError: true)
            return
        }
        invalidateContinuousAutoDJ(clearSelectedSource: true)
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        cacheResolvedTrack(track)
        let orderedIDs = (try? await virtualizedTrackStore.orderedTrackIDs(
            query: query,
            sourceID: sourceID,
            sort: sort,
            onlineOnly: true,
            virtualTags: virtualTags
        )) ?? [id]
        let queueIDs = orderedIDs.isEmpty ? [id] : orderedIDs
        let startIndex = queueIDs.firstIndex(of: id) ?? 0
        var metaMap = tracksByID
        metaMap[track.id] = track
        queueManager.replaceQueue(queueIDs, startAt: startIndex, tracksByID: metaMap)
        syncQueueSnapshot()
        await startPlaybackOfCurrentQueueTrack()
    }

    public func playTrack(_ track: Track, inContext contextTracks: [Track]? = nil) async {
        if let primary = primaryState {
            await primary.playTrack(track, inContext: contextTracks ?? displayedTracks)
            return
        }
        guard !track.isOffline else {
            showToast("Track Offline", detail: "Reconnect the drive containing \(track.displayTitle).", isError: true)
            return
        }
        invalidateContinuousAutoDJ(clearSelectedSource: true)
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        cacheResolvedTrack(track)
        let previousQueue = queueManager.snapshot()
        let previousTime = currentTimeSeconds
        let wasPlaying = (playbackStatus == .playing)

        let context = contextTracks ?? displayedTracks
        if context.isEmpty && isVirtualizedLibraryMode {
            let orderedIDs = (try? await virtualizedTrackStore.orderedTrackIDs(
                query: searchQuery,
                sourceID: virtualizedActiveSourceID,
                sort: virtualizedActiveSortSpec,
                onlineOnly: true,
                virtualTags: virtualTags
            )) ?? [track.id]
            let queueIDs = orderedIDs.isEmpty ? [track.id] : orderedIDs
            let startIndex = queueIDs.firstIndex(of: track.id) ?? 0
            var metaMap = tracksByID
            metaMap[track.id] = track
            queueManager.replaceQueue(queueIDs, startAt: startIndex, tracksByID: metaMap)
        } else {
            let ids = context.filter { !$0.isOffline }.map(\.id)
            var metaMap = tracksByID
            metaMap[track.id] = track
            if let idx = ids.firstIndex(of: track.id) {
                queueManager.replaceQueue(ids, startAt: idx, tracksByID: metaMap)
            } else {
                queueManager.replaceQueue([track.id], startAt: 0, tracksByID: metaMap)
            }
        }
        recordQueueReplacementUndoIfNeeded(previous: previousQueue, previousTime: previousTime, wasPlaying: wasPlaying)
        syncQueueSnapshot()
        await startPlaybackOfCurrentQueueTrack()
    }

    public func playTracks(_ tracks: [Track], startAt index: Int = 0) async {
        await playTracksInternal(tracks, startAt: index, preserveAutoDJSeed: false)
    }

    internal func playTracksInternal(
        _ tracks: [Track],
        startAt index: Int = 0,
        preserveAutoDJSeed: Bool,
        preserveOrder: Bool = false
    ) async {
        if let primary = primaryState {
            await primary.playTracksInternal(
                tracks,
                startAt: index,
                preserveAutoDJSeed: preserveAutoDJSeed,
                preserveOrder: preserveOrder
            )
            return
        }
        let online = tracks.filter { !$0.isOffline }
        guard !online.isEmpty else { return }
        let previousQueue = queueManager.snapshot()
        let previousTime = currentTimeSeconds
        let wasPlaying = (playbackStatus == .playing)

        if !preserveAutoDJSeed {
            invalidateContinuousAutoDJ(clearSelectedSource: true)
            autoDJPreviewTask?.cancel()
            bookmarkConfirmationDismissTask?.cancel()
        }
        cacheResolvedTracks(online)
        let clamped = max(0, min(index, online.count - 1))
        var metaMap = tracksByID
        for t in online { metaMap[t.id] = t }
        queueManager.replaceQueue(online.map(\.id), startAt: clamped, tracksByID: metaMap, preserveOrder: preserveOrder)
        recordQueueReplacementUndoIfNeeded(previous: previousQueue, previousTime: previousTime, wasPlaying: wasPlaying)
        syncQueueSnapshot()
        await startPlaybackOfCurrentQueueTrack()
    }

    private func recordQueueReplacementUndoIfNeeded(
        previous: PlayQueueSnapshot,
        previousTime: Double,
        wasPlaying: Bool
    ) {
        let current = queueManager.snapshot()
        guard previous.queue.count > 1, previous.queue != current.queue else { return }
        let snapshot = QueueReplacementUndoSnapshot(
            queueSnapshot: previous,
            playbackTimeSeconds: previousTime,
            wasPlaying: wasPlaying
        )
        lastReplacedQueueSnapshot = snapshot
        undoManager?.registerUndo(withTarget: self) { target in
            Task { @MainActor in
                _ = await target.undoLastQueueReplacement()
            }
        }
        undoManager?.setActionName("Replace Queue")
        showToast(
            "Queue Replaced",
            detail: "Previous queue (\(previous.queue.count) tracks)",
            actionTitle: "Undo"
        ) { [weak self] in
            Task { @MainActor in
                _ = await self?.undoLastQueueReplacement()
            }
        }
    }

    /// Restores the queue replaced by the most recent `playTrack` or `playTracks` call.
    @discardableResult
    public func undoLastQueueReplacement() async -> Bool {
        if let primary = primaryState {
            return await primary.undoLastQueueReplacement()
        }
        guard let saved = lastReplacedQueueSnapshot else { return false }
        lastReplacedQueueSnapshot = nil
        queueManager.restore(from: saved.queueSnapshot)
        syncQueueSnapshot()
        if let currentID = queueManager.currentTrackID,
           let track = await resolveFullTrack(id: currentID) {
            if saved.wasPlaying {
                do {
                    currentTrack = track
                    try await playbackEngine.play(track: track, startAt: saved.playbackTimeSeconds)
                } catch {
                    playbackEngine.stop()
                }
            } else {
                playbackEngine.stop()
                currentTrack = track
            }
            preloadNextInEngine()
        }
        showToast("Queue Restored", detail: "\(saved.queueSnapshot.queue.count) tracks")
        return true
    }

    public func playNext(_ tracks: [Track]) {
        if let primary = primaryState {
            primary.playNext(tracks)
            return
        }
        let online = tracks.filter { !$0.isOffline }
        cacheResolvedTracks(online)
        queueManager.playNext(online.map(\.id))
        syncQueueSnapshot()
        preloadNextInEngine()
        showToast("Queued Play Next", detail: "\(tracks.count) track(s)")
    }

    public func appendToQueue(_ tracks: [Track]) {
        if let primary = primaryState {
            primary.appendToQueue(tracks)
            return
        }
        let online = tracks.filter { !$0.isOffline }
        cacheResolvedTracks(online)
        queueManager.append(online.map(\.id))
        syncQueueSnapshot()
        preloadNextInEngine()
        showToast("Added to Queue", detail: "\(tracks.count) track(s)")
    }

    public func moveQueueItems(from source: IndexSet, to destination: Int) {
        if let primary = primaryState {
            primary.moveQueueItems(from: source, to: destination)
            return
        }
        queueManager.move(fromOffsets: source, toOffset: destination)
        syncQueueSnapshot()
        preloadNextInEngine()
    }

    public func removeQueueItem(at index: Int) {
        if let primary = primaryState {
            primary.removeQueueItem(at: index)
            return
        }
        queueManager.remove(at: index)
        syncQueueSnapshot()
        preloadNextInEngine()
    }

    /// Count of queued tracks strictly after `queueCurrentIndex` (or all queued tracks when idle).
    public var strictUpcomingQueueCount: Int {
        let total = queueTrackIDs.count
        guard total > 0 else { return 0 }
        if let cur = queueCurrentIndex {
            return max(0, total - (cur + 1))
        }
        return total
    }

    /// Atomically removes all queued tracks strictly after `queueCurrentIndex` (preserving playback history
    /// and the currently playing track even when Repeat All is active).
    public func clearUpcomingQueue() {
        if let primary = primaryState {
            primary.clearUpcomingQueue()
            return
        }
        let total = queueManager.queue.count
        guard total > 0 else { return }
        if let cur = queueManager.currentIndex {
            let start = cur + 1
            guard start < total else { return }
            queueManager.remove(atOffsets: IndexSet(integersIn: start..<total))
        } else {
            queueManager.clear()
        }
        invalidateContinuousAutoDJ(clearSelectedSource: true)
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        syncQueueSnapshot()
        preloadNextInEngine()
    }

    public func clearQueue() {
        if let primary = primaryState {
            primary.clearQueue()
            return
        }
        invalidateContinuousAutoDJ(clearSelectedSource: true)
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        queueManager.clear()
        syncQueueSnapshot()
    }

    public func jumpToQueueIndex(_ index: Int) async {
        if let primary = primaryState {
            await primary.jumpToQueueIndex(index)
            return
        }
        if queueManager.jumpTo(index: index) != nil {
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack()
        }
    }

    public func saveQueueAsPlaylist(name: String) async {
        if let primary = primaryState {
            await primary.saveQueueAsPlaylist(name: name)
            return
        }
        let playlist = queueManager.saveQueueAsPlaylist(name: name)
        try? await database.upsertManualPlaylist(playlist)
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        showToast("Saved Queue", detail: "Created playlist \"\(name)\"")
    }

    public func startAutoDJ(seed: AutoDJSeed, count: Int = 30) async {
        await startContinuousAutoDJ(seed: seed, weightedPreset: nil, batchCountOverride: count)
    }

    private func scheduleAutoDJTopUpIfNeeded() {
        scheduleWave2AutoDJTopUpIfNeeded()
    }

    public func togglePlayPause() {
        if let primary = primaryState {
            if primary.playbackStatus == .stopped,
               let first = selectedTracks.first ?? displayedTracks.first(where: { !$0.isOffline }) {
                Task { await primary.playTrack(first, inContext: displayedTracks) }
                return
            }
            primary.togglePlayPause()
            return
        }
        if playbackStatus == .stopped {
            if let first = selectedTracks.first ?? displayedTracks.first(where: { !$0.isOffline }) {
                Task { await playTrack(first) }
                return
            }
            if supportsVirtualizedTableForCurrentDestination && virtualizedRowCount > 0 {
                Task { [weak self] in
                    guard let self else { return }
                    let firstIDs = (try? await self.virtualizedTrackStore.trackIDs(
                        atRowIndexes: IndexSet(integer: 0),
                        sort: self.sortSpec,
                        query: self.searchQuery,
                        sourceID: self.virtualizedActiveSourceID,
                        virtualTags: self.virtualTags
                    )) ?? []
                    if let firstID = firstIDs.first,
                       let track = try? await self.database.fetchTrack(id: firstID),
                       !track.isOffline {
                        await self.playTrack(track)
                    }
                }
                return
            }
        }
        if playbackStatus == .playing, let track = currentTrack {
            let elapsed = currentTimeSeconds
            let duration = max(durationSeconds, track.effectiveDurationSeconds)
            Task { await persistResumePositionIfNeeded(for: track, elapsedSeconds: elapsed, durationSeconds: duration) }
        }
        playbackEngine.togglePlayPause()
    }

    public func nextTrack() async {
        if let primary = primaryState {
            await primary.nextTrack()
            return
        }
        if let prev = currentTrack {
            let elapsed = currentTimeSeconds
            let duration = max(durationSeconds, prev.effectiveDurationSeconds)
            await persistResumePositionIfNeeded(for: prev, elapsedSeconds: elapsed, durationSeconds: duration)
            await flushCurrentPlayDurationIfRecorded(for: prev)
        }
        if let prev = currentTrack, currentTimeSeconds > 3.0 && durationSeconds > 10.0 && (currentTimeSeconds / durationSeconds) < 0.45 {
            // Mark skip in DB & memory
            try? await database.recordPlay(trackID: prev.id, completed: false, durationPlayed: currentTimeSeconds)
            if var local = tracksByID[prev.id] {
                local.skipCount += 1
                tracksByID[prev.id] = local
                if let idx = allTracks.firstIndex(where: { $0.id == prev.id }) { allTracks[idx] = local }
                if preferences.writeRatingsAndPlayCountsToTags && preferences.tagWritePolicy == .canWriteTags {
                    writeTrackStatsTagInBackground(local, operationName: "Update Skip Count")
                }
                self.libraryDataRevision &+= 1
            }
        }
        if queueManager.nextTrack(manual: true) != nil {
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack()
        } else {
            playbackEngine.stop()
        }
    }

    public func previousTrack() async {
        if let primary = primaryState {
            await primary.previousTrack()
            return
        }
        if currentTimeSeconds > 3.0 {
            try? await playbackEngine.seek(to: 0)
            lastObservedPlaybackTime = 0
            updateExternalNowPlaying()
            return
        }
        if queueManager.previousTrack() != nil {
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack()
        }
    }

    public func seek(to seconds: Double) {
        if let primary = primaryState {
            primary.seek(to: seconds)
            return
        }
        lastObservedPlaybackTime = seconds
        Task {
            try? await playbackEngine.seek(to: seconds)
            updateExternalNowPlaying()
            #if !MAC_APP_STORE
            if preferences.discordPresenceEnabled, let track = currentTrack {
                await discordPresence.updatePresence(
                    track: track,
                    elapsedSeconds: seconds,
                    isPlaying: playbackStatus == .playing
                )
            }
            #endif
        }
    }

    @discardableResult
    internal func startPlaybackOfCurrentQueueTrack(ignoreSavedResume: Bool = false) async -> Bool {
        if let previousTrack = currentTrack,
           playbackStatus == .playing || playbackStatus == .paused {
            await flushCurrentPlayDurationIfRecorded(for: previousTrack)
            let prevElapsed = currentTimeSeconds
            let prevDuration = max(durationSeconds, previousTrack.effectiveDurationSeconds)
            await persistResumePositionIfNeeded(for: previousTrack, elapsedSeconds: prevElapsed, durationSeconds: prevDuration)
        }
        guard let tid = queueManager.currentTrackID,
              let track = await resolveFullTrack(id: tid) else { return false }
        self.currentTrack = track
        self.scrobbleTrackedTrackID = track.id
        self.hasScrobbledCurrentPlay = false
        self.hasRecordedCurrentPlayEvent = false
        self.currentPlayEventRecordedAt = nil
        self.lastObservedPlaybackTime = 0
        self.accumulatedListenSeconds = 0

        loadWaveformAsync(for: track)

        let savedResume = ignoreSavedResume ? nil : track.resumePositionSeconds
        let shouldResume = ResumePlaybackHelper.shouldResume(
            durationSeconds: track.effectiveDurationSeconds,
            resumePositionSeconds: savedResume,
            thresholdMinutes: preferences.resumeThresholdMinutes
        )

        do {
            try await playbackEngine.play(track: track)
            if shouldResume, let pos = savedResume {
                try? await playbackEngine.seek(to: pos)
                self.lastObservedPlaybackTime = pos
                let formatted = ResumePlaybackHelper.formattedTimestamp(pos)
                let trackToRestart = track
                showToast(
                    "Resuming at \(formatted)",
                    actionTitle: "Start Over"
                ) { [weak self] in
                    guard let self else { return }
                    Task { await self.restartTrack(trackToRestart) }
                }
            }
            preloadNextInEngine()
            updateExternalNowPlaying()
            await scrobbleManager.notifyNowPlaying(track: track)
            #if !MAC_APP_STORE
            if preferences.discordPresenceEnabled {
                await discordPresence.updatePresence(track: track, elapsedSeconds: shouldResume ? (savedResume ?? 0) : 0, isPlaying: true)
            }
            #endif
            return playbackEngine.currentTrack?.id == track.id
        } catch {
            playbackEngine.stop()
            playbackStatus = .stopped
            showToast("Playback Error", detail: error.localizedDescription, isError: true)
            return false
        }
    }

    private func loadWaveformAsync(for track: Track) {
        if !track.waveformPeaks.isEmpty {
            self.playbackProgress.currentWaveform = track.waveformPeaks
        } else {
            self.playbackProgress.currentWaveform = []
            let db = self.database
            Task.detached(priority: .utility) { [weak self] in
                if let cached = try? await db.fetchWaveform(trackID: track.id), !cached.isEmpty {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if self.currentTrack?.id == track.id {
                            self.playbackProgress.currentWaveform = cached
                            self.currentTrack?.waveformPeaks = cached
                        }
                        self.tracksByID[track.id]?.waveformPeaks = cached
                        if let idx = self.allTracks.firstIndex(where: { $0.id == track.id }) {
                            self.allTracks[idx].waveformPeaks = cached
                        }
                    }
                    return
                }
                let analyzer = WaveformAnalyzer()
                if let peaks = try? await analyzer.extractPeaks(for: track, bins: 360), !peaks.isEmpty {
                    let encoded = Self.encodeWaveformData(peaks)
                    try? await db.updateWaveform(trackID: track.id, peaks: encoded)
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if self.currentTrack?.id == track.id {
                            self.playbackProgress.currentWaveform = peaks
                            self.currentTrack?.waveformPeaks = peaks
                        }
                        self.tracksByID[track.id]?.waveformPeaks = peaks
                        if let idx = self.allTracks.firstIndex(where: { $0.id == track.id }) {
                            self.allTracks[idx].waveformPeaks = peaks
                        }
                    }
                }
            }
        }
    }

    /// Loads plain and synced LRC lyrics on demand from SQLite (since bulk list queries omit lyrics blobs)
    /// and falls back to embedded audio tags and sidecar `.lrc`/`.txt` files off the main actor.
    public func loadLyrics(for track: Track) async -> LyricsData {
        let dbLyrics = try? await database.fetchLyrics(trackID: track.id)
        var hydrated = track
        if let plain = dbLyrics?.plain, !plain.isEmpty {
            hydrated.lyricsPlain = plain
        }
        if let synced = dbLyrics?.syncedLRC, !synced.isEmpty {
            hydrated.lyricsSyncedLRC = synced
        }
        let target = hydrated
        return await Task.detached(priority: .userInitiated) {
            LyricsManager.loadLyrics(for: URL(fileURLWithPath: target.filePath), track: target)
        }.value
    }

    private func isSampleLibrarySource(_ source: LibrarySource) -> Bool {
        let lowerName = source.name.lowercased()
        if lowerName == "sample library" || lowerName == "demo library" {
            return true
        }
        let demoRoot = appDataDirectory.appendingPathComponent("DemoLibrary", isDirectory: true).standardizedFileURL.path
        let srcPath = URL(fileURLWithPath: source.rootPath).standardizedFileURL.path
        return srcPath == demoRoot || srcPath.hasPrefix(demoRoot + "/")
    }

    private func isSampleLibraryTrack(_ track: Track) -> Bool {
        if let sid = track.sourceID,
           let src = sources.first(where: { $0.id == sid }),
           isSampleLibrarySource(src) {
            return true
        }
        let demoRoot = appDataDirectory.appendingPathComponent("DemoLibrary", isDirectory: true).standardizedFileURL.path
        let trackPath = URL(fileURLWithPath: track.filePath).standardizedFileURL.path
        return trackPath == demoRoot || trackPath.hasPrefix(demoRoot + "/")
    }

    private nonisolated static func resolvedID3Version(from pref: ID3WriteVersionPreference) -> ID3Version? {
        switch pref {
        case .preserveExisting: return nil
        case .v23: return .v23
        case .v24: return .v24
        }
    }

    private func writeTrackStatsTagInBackground(_ track: Track, operationName: String) {
        guard beginWriteOperation() else { return }
        let writer = safeTagWriter
        let policy = preferences.tagWritePolicy
        let id3Version = Self.resolvedID3Version(from: preferences.id3WriteVersion)
        let watcher = folderWatcher
        watcher.suppressPath(track.filePath, duration: 5.0)
        Task { @MainActor [weak self] in
            defer { self?.endWriteOperation() }
            await Task.detached(priority: .utility) {
                _ = try? writer.writeTrack(
                    track,
                    artworks: nil,
                    policy: policy,
                    operationName: operationName,
                    id3Version: id3Version
                )
            }.value
        }
    }

    private nonisolated static func encodeWaveformData(_ peaks: [Float]) -> Data {
        var data = Data(capacity: peaks.count * MemoryLayout<UInt32>.size)
        for peak in peaks {
            var bits = peak.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
        }
        return data
    }

    internal func preloadNextInEngine() {
        if stopAfterCurrent {
            playbackEngine.preloadNext(track: nil)
            return
        }
        let nextID: UUID?
        switch queueManager.repeatMode {
        case .one:
            nextID = queueManager.currentTrackID
        case .all:
            nextID = queueManager.upcomingTrackIDs.first ?? queueManager.queue.first
        case .off:
            nextID = queueManager.upcomingTrackIDs.first
        }
        if let nextID {
            if let nextTrack = tracksByID[nextID] ?? resolvedTrackCache[nextID] {
                if !nextTrack.isOffline {
                    playbackEngine.preloadNext(track: nextTrack)
                } else {
                    playbackEngine.preloadNext(track: nil)
                }
            } else {
                Task { [weak self] in
                    guard let self, let resolved = await self.resolveFullTrack(id: nextID) else { return }
                    guard !resolved.isOffline, !self.stopAfterCurrent else { return }
                    self.playbackEngine.preloadNext(track: resolved)
                }
            }
        } else {
            playbackEngine.preloadNext(track: nil)
        }
    }

    private func handleTrackDidFinish(_ finished: Track) async {
        await clearResumePosition(for: finished.id)
        // P0-5: use genuinely accumulated listening time, never max(..., fullDuration),
        // so seeking to the end of a long track does not inflate listening hours or scrobbles.
        let effectivePlayed = accumulatedListenSeconds
        let minPlayThreshold = min(finished.effectiveDurationSeconds * 0.5, 240.0)
        let qualifiesAsPlay = effectivePlayed >= 5.0 && (finished.effectiveDurationSeconds <= 0 || effectivePlayed >= minPlayThreshold)
        if !hasRecordedCurrentPlayEvent && qualifiesAsPlay {
            hasRecordedCurrentPlayEvent = true
            let now = Date()
            currentPlayEventRecordedAt = now
            await recordPlayEventAndCount(for: finished, durationPlayed: effectivePlayed, completed: true, playedAt: now)
        } else if hasRecordedCurrentPlayEvent {
            // P0-A: Update the previously inserted threshold row with the full accumulated listening duration.
            await flushCurrentPlayDurationIfRecorded(for: finished)
        }
        let isAlbumFinalTrack = (finished.trackTotal ?? 0) > 1
            && (finished.trackNumber ?? 0) == finished.trackTotal
        reviewPromptManager.recordCompletedPlay(
            libraryTrackCount: nonSampleTrackCount,
            playedDurationSeconds: effectivePlayed,
            isSampleLibraryTrack: isSampleLibraryTrack(finished),
            isFullAlbumCompleted: isAlbumFinalTrack,
            canPresentPrompt: canPresentReviewPrompt
        )

        if !hasScrobbledCurrentPlay && ScrobbleManager.shouldScrobble(durationSeconds: finished.effectiveDurationSeconds, listenedSeconds: effectivePlayed) {
            hasScrobbledCurrentPlay = true
            _ = await scrobbleManager.handleTrackPlayback(track: finished, listenedSeconds: effectivePlayed)
            self.scrobbleQueue = (try? await database.fetchScrobbleQueue()) ?? self.scrobbleQueue
        }

        scheduleAutoDJTopUpIfNeeded()

        if stopAfterCurrent {
            stopAfterCurrent = false
            playbackEngine.stop()
            return
        }

        // CRITICAL: If AudioPlaybackEngine already performed a seamless gapless / crossfade
        // transition into the preloaded next track, DO NOT restart playbackEngine.play()!
        // Note: Allow both .playing and .paused so pausing during a gapless transition doesn't restart from 0.
        if let engineTrack = playbackEngine.currentTrack,
           engineTrack.id != finished.id,
           playbackEngine.status != .stopped {
            _ = queueManager.nextTrack(manual: false)
            syncQueueSnapshot()
            let freshNext = tracksByID[engineTrack.id] ?? engineTrack
            self.currentTrack = freshNext
            self.scrobbleTrackedTrackID = freshNext.id
            self.hasScrobbledCurrentPlay = false
            self.hasRecordedCurrentPlayEvent = false
            self.currentPlayEventRecordedAt = nil
            self.lastObservedPlaybackTime = 0
            self.accumulatedListenSeconds = 0
            loadWaveformAsync(for: freshNext)
            preloadNextInEngine()
            updateExternalNowPlaying()
            await scrobbleManager.notifyNowPlaying(track: freshNext)
            #if !MAC_APP_STORE
            if preferences.discordPresenceEnabled {
                await discordPresence.updatePresence(track: freshNext, elapsedSeconds: 0, isPlaying: playbackStatus == .playing)
            }
            #endif
            scheduleAutoDJTopUpIfNeeded()
            return
        }

        if queueManager.nextTrack(manual: false) != nil {
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack()
            scheduleAutoDJTopUpIfNeeded()
        } else {
            playbackEngine.stop()
            #if !MAC_APP_STORE
            if preferences.discordPresenceEnabled {
                await discordPresence.clearPresence()
            }
            #endif
        }
    }

    private func checkScrobbleThresholdIfNeeded(elapsed: Double) {
        let delta = elapsed - lastObservedPlaybackTime
        lastObservedPlaybackTime = elapsed
        // Only accumulate genuine linear listening time (ignore seeks/jumps)
        if delta > 0 && delta <= 1.5 {
            accumulatedListenSeconds += delta
            totalListenSecondsForRatio += delta
            if signalPath.badge == .bitPerfect || signalPath.isExclusiveMode {
                bitPerfectListenSeconds += delta
            }
        }
        guard let track = currentTrack, scrobbleTrackedTrackID == track.id else {
            return
        }
        let duration = max(durationSeconds, track.effectiveDurationSeconds)

        // Clear saved resume position once playback reaches >= 95%
        if track.resumePositionSeconds != nil,
           ResumePlaybackHelper.shouldClearPosition(elapsedSeconds: elapsed, durationSeconds: duration) {
            Task { [weak self] in
                await self?.clearResumePosition(for: track.id)
            }
        }

        // P0-5: require genuinely accumulated listening time >= min(duration * 0.5, 240s);
        // never count a play solely from elapsed position after a seek or Resume Playback jump.
        let requiredSeconds = duration > 0 ? min(duration * 0.5, 240.0) : 240.0
        let reachedPlayThreshold = accumulatedListenSeconds >= requiredSeconds
        if !hasRecordedCurrentPlayEvent && reachedPlayThreshold && accumulatedListenSeconds >= 5.0 {
            hasRecordedCurrentPlayEvent = true
            let listened = accumulatedListenSeconds
            let recordedAt = Date()
            currentPlayEventRecordedAt = recordedAt
            Task { [weak self] in
                await self?.recordPlayEventAndCount(for: track, durationPlayed: listened, completed: true, playedAt: recordedAt)
            }
        }

        guard !hasScrobbledCurrentPlay,
              ScrobbleManager.shouldScrobble(durationSeconds: track.effectiveDurationSeconds, listenedSeconds: accumulatedListenSeconds) else {
            return
        }
        hasScrobbledCurrentPlay = true
        let listened = accumulatedListenSeconds
        Task { [weak self] in
            guard let self else { return }
            _ = await self.scrobbleManager.handleTrackPlayback(track: track, listenedSeconds: listened)
            self.scrobbleQueue = (try? await self.database.fetchScrobbleQueue()) ?? self.scrobbleQueue
        }
    }

    /// P1 #1: Best-effort synchronous flush called from `applicationWillTerminate` before closing SQLite.
    public func flushPendingPlayDurationSynchronously() {
        guard let track = currentTrack,
              hasRecordedCurrentPlayEvent,
              let recordedAt = currentPlayEventRecordedAt,
              accumulatedListenSeconds > 0 else { return }
        let db = database
        let trackID = track.id
        let finalDuration = accumulatedListenSeconds
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            try? await db.updateLatestPlayDuration(
                trackID: trackID,
                playedAt: recordedAt,
                durationPlayed: finalDuration
            )
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + .milliseconds(350))
    }

    private func flushCurrentPlayDurationIfRecorded(for track: Track) async {
        guard hasRecordedCurrentPlayEvent,
              let recordedAt = currentPlayEventRecordedAt,
              accumulatedListenSeconds > 0 else { return }
        let finalDuration = accumulatedListenSeconds
        try? await database.updateLatestPlayDuration(
            trackID: track.id,
            playedAt: recordedAt,
            durationPlayed: finalDuration
        )
        if let idx = playHistory.firstIndex(where: { $0.trackID == track.id && abs($0.playedAt.timeIntervalSince(recordedAt)) < 2.0 }) {
            let existing = playHistory[idx]
            if finalDuration > existing.durationPlayedSeconds {
                playHistory[idx] = PlayHistoryEntry(
                    id: existing.id,
                    trackID: existing.trackID,
                    trackTitle: existing.trackTitle,
                    artistDisplay: existing.artistDisplay,
                    album: existing.album,
                    playedAt: existing.playedAt,
                    durationPlayedSeconds: finalDuration,
                    completed: existing.completed
                )
            }
        }
    }

    private func recordPlayEventAndCount(for track: Track, durationPlayed: Double, completed: Bool, playedAt: Date = Date()) async {
        queueManager.recordPlay(track: track, durationPlayedSeconds: durationPlayed, completed: completed)
        try? await database.recordPlay(trackID: track.id, completed: completed, durationPlayed: durationPlayed, playedAt: playedAt)
        if var local = tracksByID[track.id] {
            if completed {
                local.playCount += 1
                local.lastPlayed = Date()
            } else {
                local.skipCount += 1
            }
            tracksByID[track.id] = local
            if let idx = allTracks.firstIndex(where: { $0.id == track.id }) {
                allTracks[idx] = local
            }
            if currentTrack?.id == track.id {
                currentTrack = local
            }
            if preferences.writeRatingsAndPlayCountsToTags && preferences.tagWritePolicy == .canWriteTags {
                writeTrackStatsTagInBackground(local, operationName: completed ? "Update Play Count" : "Update Skip Count")
            }
            self.libraryDataRevision &+= 1
        }
        self.playHistory = (try? await database.fetchPlayHistory(limit: 200)) ?? self.playHistory
    }

    private func makeCurrentNowPlayingSnapshot() -> NowPlayingSnapshot {
        NowPlayingSnapshot(
            trackID: currentTrack?.id,
            title: currentTrack?.displayTitle ?? "",
            artist: currentTrack?.artistDisplay ?? "",
            album: currentTrack?.album ?? "",
            durationSeconds: durationSeconds,
            elapsedSeconds: currentTimeSeconds,
            rating: currentTrack?.rating ?? 0,
            isLoved: currentTrack?.isLoved ?? false,
            status: playbackStatus
        )
    }

    private func updateExternalNowPlaying() {
        let artData = currentTrack?.artworkHash.flatMap { artworkCache.cachedRawData(hash: $0) }
        nowPlayingController.updateNowPlaying(
            track: currentTrack,
            status: playbackStatus,
            elapsedSeconds: currentTimeSeconds,
            durationSeconds: durationSeconds,
            artworkData: artData
        )
        AppleScriptBridge.updateCachedSnapshot(makeCurrentNowPlayingSnapshot())
        let formatSummary: String
        if let t = currentTrack {
            formatSummary = "\(t.format.displayName) \(t.bitDepth > 0 ? "\(t.bitDepth)-bit " : "")\(t.sampleRate > 0 ? String(format: "%.1f kHz", Double(t.sampleRate) / 1000.0) : "")"
                .trimmingCharacters(in: .whitespaces)
        } else {
            formatSummary = ""
        }
        let shared = SharedNowPlayingSnapshot(
            trackID: currentTrack?.id,
            title: currentTrack?.displayTitle ?? "",
            artist: currentTrack?.artistDisplay ?? "",
            album: currentTrack?.album ?? "",
            formatSummary: formatSummary,
            isPlaying: playbackStatus == .playing,
            elapsedSeconds: currentTimeSeconds,
            durationSeconds: durationSeconds,
            artworkHash: currentTrack?.artworkHash
        )
        SharedNowPlayingSnapshot.write(shared, to: appDataDirectory)
    }

    internal func syncQueueSnapshot() {
        self.queueTrackIDs = queueManager.queue
        self.queueCurrentIndex = queueManager.currentIndex
        scheduleQueueTracksHydration()
    }

    // MARK: - Ratings & Play Stats
    public func setTrackRating(trackID: UUID, rating: Int) async {
        await setTracksRating(trackIDs: [trackID], rating: rating)
    }

    public func setTracksRating(trackIDs: [UUID], rating: Int) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.setTracksRatingInternal(trackIDs: trackIDs, rating: rating, undoManager: initiatingUndo)
            return
        }
        await setTracksRatingInternal(trackIDs: trackIDs, rating: rating, undoManager: initiatingUndo)
    }

    private func setTracksRatingInternal(trackIDs: [UUID], rating: Int, undoManager: UndoManager?) async {
        guard !trackIDs.isEmpty else { return }
        // H7: Acquire write token BEFORE the first suspension and hold it across SQLite + cache updates!
        guard beginWriteOperation() else { return }
        let startLibraryGen = self.activeLibraryGeneration
        defer { endWriteOperation() }

        let clamped = max(0, min(100, rating))
        // Audit #1: Resolve tracks from SQLite when virtualized so rating ALWAYS persists to DB.
        let resolved = await resolveFullTracks(ids: trackIDs)
        guard self.activeLibraryGeneration == startLibraryGen, !resolved.isEmpty else { return }
        let previousRatings: [(UUID, Int)] = resolved.map { ($0.id, $0.rating) }
        let resolvedIDs = resolved.map(\.id)
        do {
            try await database.setTracksRating(trackIDs: resolvedIDs, rating: clamped)
        } catch {
            showToast("Rating Failed", detail: error.localizedDescription, isError: true)
            return
        }
        guard self.activeLibraryGeneration == startLibraryGen else { return }
        var patched: [Track] = []
        patched.reserveCapacity(resolved.count)
        for var t in resolved {
            t.rating = clamped
            patched.append(t)
        }
        cacheResolvedTracks(patched)
        applyUpsertedTracks(patched)

        if let undoManager {
            let newRatings = previousRatings.map { ($0.0, clamped) }
            registerRatingUndo(previous: previousRatings, next: newRatings, on: undoManager)
        }

        if preferences.writeRatingsAndPlayCountsToTags && preferences.tagWritePolicy == .canWriteTags {
            let writer = safeTagWriter
            let policy = preferences.tagWritePolicy
            let id3Version = Self.resolvedID3Version(from: preferences.id3WriteVersion)
            let watcher = folderWatcher
            let diskWritable = patched.filter { $0.cueSheetPath == nil && $0.cueTrackNumber == nil }
            for t in diskWritable { watcher.suppressPath(t.filePath, duration: 5.0) }
            if beginWriteOperation() {
                Task { @MainActor [weak self] in
                    defer { self?.endWriteOperation() }
                    await Task.detached(priority: .utility) {
                        for t in diskWritable {
                            _ = try? writer.writeTrack(
                                t,
                                artworks: nil,
                                policy: policy,
                                operationName: "Update Rating",
                                id3Version: id3Version
                            )
                        }
                    }.value
                }
            }
        }
    }

    private func registerRatingUndo(previous: [(UUID, Int)], next: [(UUID, Int)], on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        undoManager.registerUndo(withTarget: self) { target in
            guard target.activeLibraryGeneration == expectedLibraryGen, !target.isSwitchingLibrary else { return }
            target.registerRatingUndo(previous: next, next: previous, on: undoManager)
            Task { @MainActor in
                await target.applyIndividualRatings(previous, expectedLibraryGen: expectedLibraryGen)
            }
        }
        undoManager.setActionName("Rate \(previous.count == 1 ? "Track" : "Tracks")")
    }

    private func applyIndividualRatings(_ pairs: [(UUID, Int)], expectedLibraryGen: UInt64) async {
        guard self.activeLibraryGeneration == expectedLibraryGen, beginWriteOperation() else { return }
        defer { endWriteOperation() }
        var patched: [Track] = []
        for (id, value) in pairs {
            guard self.activeLibraryGeneration == expectedLibraryGen else { return }
            try? await database.setTracksRating(trackIDs: [id], rating: value)
            guard self.activeLibraryGeneration == expectedLibraryGen else { return }
            if var t = await resolveFullTrack(id: id) {
                t.rating = value
                patched.append(t)
            }
        }
        guard self.activeLibraryGeneration == expectedLibraryGen else { return }
        if !patched.isEmpty {
            cacheResolvedTracks(patched)
            applyUpsertedTracks(patched)
        }
    }

    public func setTrackLoved(trackID: UUID, isLoved: Bool) async {
        await setTracksLoved(trackIDs: [trackID], isLoved: isLoved)
    }

    public func setTracksLoved(trackIDs: [UUID], isLoved: Bool) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.setTracksLovedInternal(trackIDs: trackIDs, isLoved: isLoved, undoManager: initiatingUndo)
            return
        }
        await setTracksLovedInternal(trackIDs: trackIDs, isLoved: isLoved, undoManager: initiatingUndo)
    }

    private func setTracksLovedInternal(trackIDs: [UUID], isLoved: Bool, undoManager: UndoManager?) async {
        guard !trackIDs.isEmpty else { return }
        guard beginWriteOperation() else { return }
        let startLibraryGen = self.activeLibraryGeneration
        defer { endWriteOperation() }
        let resolved = await resolveFullTracks(ids: trackIDs)
        guard self.activeLibraryGeneration == startLibraryGen, !resolved.isEmpty else { return }
        let previousLoved: [(UUID, Bool)] = resolved.map { ($0.id, $0.isLoved) }
        let resolvedIDs = resolved.map(\.id)
        do {
            try await database.setTracksLoved(trackIDs: resolvedIDs, isLoved: isLoved)
        } catch {
            showToast("Update Failed", detail: error.localizedDescription, isError: true)
            return
        }
        guard self.activeLibraryGeneration == startLibraryGen else { return }
        var patched: [Track] = []
        patched.reserveCapacity(resolved.count)
        for var t in resolved {
            t.isLoved = isLoved
            patched.append(t)
        }
        cacheResolvedTracks(patched)
        applyUpsertedTracks(patched)
        if let undoManager {
            let nextLoved = previousLoved.map { ($0.0, isLoved) }
            registerLovedUndo(previous: previousLoved, next: nextLoved, on: undoManager)
        }
    }

    private func registerLovedUndo(previous: [(UUID, Bool)], next: [(UUID, Bool)], on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        undoManager.registerUndo(withTarget: self) { target in
            guard target.activeLibraryGeneration == expectedLibraryGen, !target.isSwitchingLibrary else { return }
            target.registerLovedUndo(previous: next, next: previous, on: undoManager)
            Task { @MainActor in
                guard target.activeLibraryGeneration == expectedLibraryGen, target.beginWriteOperation() else { return }
                defer { target.endWriteOperation() }
                var patched: [Track] = []
                for (id, value) in previous {
                    guard target.activeLibraryGeneration == expectedLibraryGen else { return }
                    try? await target.database.setTracksLoved(trackIDs: [id], isLoved: value)
                    guard target.activeLibraryGeneration == expectedLibraryGen else { return }
                    if var t = await target.resolveFullTrack(id: id) {
                        t.isLoved = value
                        patched.append(t)
                    }
                }
                guard target.activeLibraryGeneration == expectedLibraryGen else { return }
                if !patched.isEmpty {
                    target.cacheResolvedTracks(patched)
                    target.applyUpsertedTracks(patched)
                }
            }
        }
        undoManager.setActionName("Love \(previous.count == 1 ? "Track" : "Tracks")")
    }

    // MARK: - Sources, Live Watching & Sample Library
    public func loadDemoLibrary() async {
        if let primary = primaryState {
            await primary.loadDemoLibrary()
            return
        }
        isScanning = true
        scanStatusText = "Generating playable Sample Library…"
        defer { isScanning = false; scanStatusText = "" }
        do {
            let targetDir = appDataDirectory
            let result = try await Task.detached(priority: .userInitiated) {
                try DemoLibraryGenerator().generate(in: targetDir)
            }.value
            try await database.upsertSource(result.source)
            for (_, art) in result.artworks {
                try await database.saveArtwork(
                    hash: art.hash,
                    mimeType: art.mimeType,
                    width: art.width,
                    height: art.height,
                    data: art.data
                )
                artworkCache.store(hash: art.hash, data: art.data)
            }
            try await database.upsertTracks(result.tracks)
            for p in result.manualPlaylists { try await database.upsertManualPlaylist(p) }
            for sp in result.smartPlaylists { try await database.upsertSmartPlaylist(sp) }
            for ev in result.playEvents {
                try? await database.recordPlay(
                    trackID: ev.trackID,
                    completed: ev.completed,
                    durationPlayed: ev.durationSeconds,
                    playedAt: ev.playedAt
                )
            }

            self.sources = try await database.fetchSources()
            self.manualPlaylists = try await database.fetchManualPlaylists()
            self.smartPlaylists = try await database.fetchSmartPlaylists()
            let wasOnboarding: Bool
            if case .onboarding = self.activeSheet {
                self.activeSheet = nil
                wasOnboarding = true
            } else {
                wasOnboarding = false
            }
            if !self.preferences.hasCompletedOnboarding {
                self.preferences.hasCompletedOnboarding = true
                self.savePreferences()
            }
            await reloadTracksFromDatabase()
            if wasOnboarding {
                if !isStartingViewPickerSuppressed && !preferences.hasChosenStartingView && (!allTracks.isEmpty || libraryStats.totalTracks > 0) {
                    pendingStartingViewPickerAfterSheetDismissal = true
                }
            } else {
                _ = presentStartingViewPickerIfNeeded()
            }
            startFolderWatchers()
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(result.tracks)
            }
            showToast("Sample Library Ready", detail: "\(result.tracks.count) playable tracks, playlists & CUE album loaded")
        } catch {
            showToast("Sample Library Error", detail: error.localizedDescription, isError: true)
        }
    }

    internal func resolveSecurityScopedBookmarksForSources() async {
        var updatedAny = false
        for idx in sources.indices {
            var source = sources[idx]
            guard let data = source.bookmarkData, !data.isEmpty else { continue }
            var isStale = false
            guard let resolvedURL = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                continue
            }
            if activeSecurityScopedURLs[source.id] == nil {
                if resolvedURL.startAccessingSecurityScopedResource() {
                    activeSecurityScopedURLs[source.id] = resolvedURL
                }
            }
            let resolvedPath = resolvedURL.standardizedFileURL.path
            var needsSave = false
            if resolvedPath != source.rootPath {
                source.rootPath = resolvedPath
                needsSave = true
            }
            if isStale,
               let freshData = try? resolvedURL.bookmarkData(
                   options: [.withSecurityScope],
                   includingResourceValuesForKeys: nil,
                   relativeTo: nil
               ) {
                source.bookmarkData = freshData
                needsSave = true
            }
            if needsSave {
                sources[idx] = source
                try? await database.upsertSource(source)
                updatedAny = true
            }
        }
        if updatedAny {
            self.sources = (try? await database.fetchSources()) ?? self.sources
        }
    }

    public func addSource(url: URL, name: String? = nil, mode: SourceManagementMode = .nonDestructive, filter: SourceFilter = SourceFilter(), isInbox: Bool = false) async {
        if let primary = primaryState {
            await primary.addSource(url: url, name: name, mode: mode, filter: filter, isInbox: isInbox)
            return
        }
        let stdURL = url.standardizedFileURL
        let bookmarkData = try? stdURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let vol = FolderWatcher.inspectVolume(at: stdURL)
        let source = LibrarySource(
            name: name ?? stdURL.lastPathComponent,
            rootPath: stdURL.path,
            volumeUUID: vol?.volumeUUID,
            volumeName: vol?.volumeName,
            isExternal: vol?.isExternal ?? false,
            isNetwork: vol?.isNetwork ?? false,
            isOnline: true,
            managementMode: mode,
            filter: filter,
            watchEnabled: true,
            isInbox: isInbox,
            bookmarkData: bookmarkData
        )
        if stdURL.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs[source.id] = stdURL
        }
        try? await database.upsertSource(source)
        self.sources = (try? await database.fetchSources()) ?? self.sources
        await scanSource(source)
        startFolderWatchers()
    }

    /// Reconnects an existing source to a newly selected folder URL, persisting fresh security-scoped bookmark data.
    public func reconnectSource(_ source: LibrarySource, to url: URL) async {
        if let primary = primaryState {
            await primary.reconnectSource(source, to: url)
            return
        }
        let stdURL = url.standardizedFileURL
        activeSecurityScopedURLs.removeValue(forKey: source.id)?.stopAccessingSecurityScopedResource()
        if stdURL.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs[source.id] = stdURL
        }
        let oldPrefix = source.rootPath
        let newPrefix = stdURL.path
        let bookmarkData = try? stdURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let vol = FolderWatcher.inspectVolume(at: stdURL)
        var updated = source
        updated.rootPath = newPrefix
        updated.volumeUUID = vol?.volumeUUID
        updated.volumeName = vol?.volumeName
        updated.isExternal = vol?.isExternal ?? false
        updated.isNetwork = vol?.isNetwork ?? false
        updated.isOnline = true
        updated.bookmarkData = bookmarkData

        try? await database.upsertSource(updated)
        if oldPrefix != newPrefix {
            _ = try? await database.updateTrackPathsForDirectoryRename(
                sourceID: source.id,
                oldPrefix: oldPrefix,
                newPrefix: newPrefix
            )
        }
        try? await database.markSourceOffline(sourceID: source.id, isOffline: false)
        self.sources = (try? await database.fetchSources()) ?? self.sources
        await reloadTracksFromDatabase()
        startFolderWatchers()
        showToast("Source Reconnected", detail: updated.name)
    }

    // MARK: - Inbox Staging, Workspace Tabs, Focus Facets, Tag Action Groups & A-B Loop

    public var inboxTracksCount: Int {
        let inboxIDs = Set(sources.filter(\.isInbox).map(\.id))
        guard !inboxIDs.isEmpty else { return 0 }
        return allTracks.reduce(0) { count, track in
            if let sid = track.sourceID, inboxIDs.contains(sid) { return count + 1 }
            return count
        }
    }

    /// Counts distinct albums staged in Inbox sources plus watch-folder albums (Opus Spec §0.1 & §1; O(1) cached per P1-27).
    public var inboxAlbumCount: Int {
        if cachedInboxCountRevision != libraryDataRevision {
            cachedInboxCountRevision = libraryDataRevision
            let inboxIDs = Set(sources.filter(\.isInbox).map(\.id))
            var albumKeys = Set<String>()
            if !inboxIDs.isEmpty {
                for track in allTracks {
                    if let sid = track.sourceID, inboxIDs.contains(sid) {
                        let artist = track.albumArtistDisplay.lowercased()
                        let album = (track.album.isEmpty ? track.displayTitle : track.album).lowercased()
                        albumKeys.insert("\(artist)|\(album)")
                    }
                }
            }
            cachedInboxSourceAlbumCountValue = albumKeys.count
        }
        return cachedInboxSourceAlbumCountValue + inboxWatchAlbumCount
    }

    /// P1-13: Scans configured watch folders and persistent InboxStaging off the main actor
    /// so the sidebar Inbox badge stays accurate on launch without opening Inbox first.
    public func refreshInboxWatchBadgeInBackground() {
        if let primary = primaryState {
            primary.refreshInboxWatchBadgeInBackground()
            return
        }
        let watchFolders = preferences.inboxWatchFolders
        let bookmarks = (UserDefaults.standard.dictionary(forKey: "audio.sonokeep.inboxWatchFolderBookmarks.v1") as? [String: Data]) ?? [:]
        let stagingRoot = appDataDirectory.appendingPathComponent("InboxStaging", isDirectory: true)
        guard !watchFolders.isEmpty || FileManager.default.fileExists(atPath: stagingRoot.path) else {
            inboxWatchAlbumCount = 0
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            var scopedURLs: [URL] = []
            for path in watchFolders {
                if let bm = bookmarks[path] {
                    var stale = false
                    if let resolved = try? URL(resolvingBookmarkData: bm, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale),
                       resolved.startAccessingSecurityScopedResource() {
                        scopedURLs.append(resolved)
                    }
                }
            }
            defer {
                for u in scopedURLs { u.stopAccessingSecurityScopedResource() }
            }
            var scanFolders = watchFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
            if let stagedSubdirs = try? FileManager.default.contentsOfDirectory(
                at: stagingRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for sub in stagedSubdirs where (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    scanFolders.append(sub)
                }
            }
            let service = NewMusicInboxService()
            let scanResult = try? service.scan(
                watchFolders: scanFolders,
                libraryRoot: stagingRoot,
                autoExtractZips: false
            )
            let groups = scanResult?.albumGroups ?? []
            let archiveCount = watchFolders.reduce(0) { acc, path in
                let dir = URL(fileURLWithPath: path, isDirectory: true)
                let zips = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?
                    .filter { $0.pathExtension.lowercased() == "zip" }.count ?? 0
                return acc + zips
            }
            let total = groups.count + archiveCount
            await MainActor.run { [weak self] in
                self?.inboxWatchAlbumCount = total
            }
        }
    }

    public var shouldShowInboxSidebarRow: Bool {
        !preferences.inboxWatchFolders.isEmpty
            || sources.contains(where: \.isInbox)
            || inboxAlbumCount > 0
    }

    /// Promotes staged Inbox tracks into a main library source by moving files via `FileOrganizer`,
    /// updating `sourceID` & `filePath` in SQLite, and recording an undoable `TagEditTransaction`.
    @discardableResult
    public func promoteInboxTracks(
        _ tracks: [Track],
        to destinationSource: LibrarySource,
        organizePattern: String? = nil
    ) async -> Bool {
        if let primary = primaryState {
            let ok = await primary.promoteInboxTracks(tracks, to: destinationSource, organizePattern: organizePattern)
            if ok { showToast("Promoted to \(destinationSource.name)", detail: "\(tracks.filter { !$0.isOffline }.count) track(s) moved (undoable)") }
            return ok
        }
        guard preferences.tagWritePolicy != .neverModifyFiles else {
            showToast(
                "Library Only Mode",
                detail: "Turn on Safe Tag Writing in Settings ▸ General.",
                isError: true
            )
            return false
        }
        let online = tracks.filter { !$0.isOffline }
        guard !online.isEmpty else { return false }

        let pattern = (organizePattern?.isEmpty == false ? organizePattern! : nil)
            ?? (destinationSource.managedPattern.isEmpty ? "%albumartist%/%year% - %album%/%disc%-%track:02d% %title%" : destinationSource.managedPattern)
        let destRoot = URL(fileURLWithPath: destinationSource.rootPath, isDirectory: true)
        let policy = preferences.tagWritePolicy

        let txID = UUID()
        let snapshots = online.map { prev in
            TagSnapshot(
                transactionID: txID,
                trackID: prev.id,
                filePath: prev.filePath,
                operationName: "Promote from Inbox",
                previousTrack: prev
            )
        }

        do {
            let plan = await Task.detached(priority: .userInitiated) {
                FileOrganizer.previewOrganizePlan(
                    tracks: online,
                    rootDirectory: destRoot,
                    pattern: pattern,
                    fat32Safe: true
                )
            }.value
            let moves = plan.filter(\.willChange).map(\.moveRecord)
            for move in moves {
                folderWatcher.suppressPath(move.sourcePath, duration: 5.0)
                folderWatcher.suppressPath(move.destinationPath, duration: 5.0)
            }

            let executedMoves: [FileMoveRecord] = try await Task.detached(priority: .userInitiated) {
                moves.isEmpty
                    ? []
                    : try FileOrganizer.executeMoves(
                        moves,
                        createDirectories: true,
                        removeEmptySourceDirs: false,
                        policy: policy
                    )
            }.value
            let destByID = Dictionary(
                executedMoves.map { ($0.trackID, $0.destinationPath) },
                uniquingKeysWith: { first, _ in first }
            )

            let updatedTracks: [Track] = online.map { track in
                var copy = track
                copy.sourceID = destinationSource.id
                if let newPath = destByID[track.id] {
                    copy.filePath = newPath
                }
                return copy
            }

            let tx = TagEditTransaction(
                id: txID,
                operationName: "Promote \(updatedTracks.count) Track(s) to \(destinationSource.name)",
                snapshots: snapshots,
                fileMoves: executedMoves,
                writePolicyAtCommit: policy,
                modifiedFilesOnDisk: !executedMoves.isEmpty
            )

            try await database.upsertTracks(updatedTracks)
            try await database.saveTagTransaction(tx)
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(updatedTracks)
            }
            self.tagTransactions = (try? await database.fetchTagTransactions(limit: 100)) ?? self.tagTransactions
            let stats = try? await database.fetchLibraryStats()
            applyUpsertedTracks(updatedTracks, refreshedStats: stats)
            showToast("Tracks Promoted", detail: "Moved \(updatedTracks.count) track(s) to \(destinationSource.name)")
            return true
        } catch {
            showToast("Inbox Promote Failed", detail: error.localizedDescription, isError: true)
            return false
        }
    }

    public func openNewTab(
        destination newDestination: SidebarDestination = .allTracks,
        title: String? = nil,
        focusFilter initialFocusFilter: FocusFilterState = FocusFilterState()
    ) {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCustomTitle = (trimmedTitle?.isEmpty == false)
        let tabTitle = hasCustomTitle ? trimmedTitle! : tabDisplayTitle(for: newDestination)
        let newTab = WorkspaceTab(
            title: tabTitle,
            destination: newDestination,
            focusFilter: initialFocusFilter
        )
        if hasCustomTitle {
            customTitledTabIDs.insert(newTab.id)
        }
        tabs.append(newTab)
        selectTab(id: newTab.id)
        if initialFocusFilter.isActive {
            showFocusBar = true
        }
    }

    public func selectTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        isSwitchingTabs = true
        activeTabID = tab.id
        destination = tab.destination
        searchQuery = tab.searchQuery
        focusFilter = tab.focusFilter
        columnBrowserSelections = tab.columnBrowserSelections
        metadataPivotFilters = tab.metadataPivotFilters
        isSwitchingTabs = false
        recomputeDisplayedTracks()
    }

    public func closeTab(id: UUID) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        customTitledTabIDs.remove(id)
        tabs.remove(at: idx)
        if activeTabID == id {
            let nextIdx = min(idx, tabs.count - 1)
            selectTab(id: tabs[nextIdx].id)
        }
    }

    private func syncActiveTab() {
        guard !isSwitchingTabs else { return }
        guard let idx = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        let previousDestination = tabs[idx].destination
        tabs[idx].destination = destination
        tabs[idx].searchQuery = searchQuery
        tabs[idx].focusFilter = focusFilter
        tabs[idx].columnBrowserSelections = columnBrowserSelections
        tabs[idx].metadataPivotFilters = metadataPivotFilters
        if destination != previousDestination {
            customTitledTabIDs.remove(tabs[idx].id)
        }
        if !customTitledTabIDs.contains(tabs[idx].id) {
            tabs[idx].title = tabDisplayTitle(for: destination)
        }
    }

    private func tabDisplayTitle(for dest: SidebarDestination) -> String {
        switch dest {
        case .manualPlaylist(let pid):
            return manualPlaylists.first(where: { $0.id == pid })?.name ?? "Playlist"
        case .smartPlaylist(let spid):
            return smartPlaylists.first(where: { $0.id == spid })?.name ?? "Smart Playlist"
        case .source(let sid):
            return sources.first(where: { $0.id == sid })?.name ?? "Source"
        case .device(let did):
            return pairedDevices.first(where: { $0.id == did })?.name ?? "Devices"
        default:
            return dest.title
        }
    }

    public func clearFocusFilter() {
        focusFilter.clear()
    }

    public func saveFocusAsSmartPlaylist(name: String) async {
        let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var sp = focusFilter.toSmartPlaylist(name: name)
        if !trimmedSearch.isEmpty {
            let searchSP = SearchQueryParser.parse(trimmedSearch).toSmartPlaylist(name: name)
            var mergedChildren = sp.rootGroup.children
            mergedChildren.append(contentsOf: searchSP.rootGroup.children)
            sp.rootGroup = SmartRuleGroup(matchMode: .all, children: mergedChildren)
        }
        try? await database.upsertSmartPlaylist(sp)
        let refreshed = (try? await database.fetchSmartPlaylists()) ?? self.smartPlaylists
        if let primary = primaryState {
            primary.smartPlaylists = refreshed
        }
        self.smartPlaylists = refreshed
        destination = .smartPlaylist(sp.id)
        showToast("Smart Playlist Created", detail: name)
    }

    public func upsertTagActionGroup(_ group: TagActionGroup) async {
        if let primary = primaryState {
            await primary.upsertTagActionGroup(group)
            return
        }
        try? await database.upsertTagActionGroup(group)
        let fetched = (try? await database.fetchTagActionGroups()) ?? []
        self.tagActionGroups = fetched.isEmpty ? TagActionGroup.builtIns : fetched
    }

    public func deleteTagActionGroup(id: UUID) async {
        if let primary = primaryState {
            await primary.deleteTagActionGroup(id: id)
            return
        }
        try? await database.deleteTagActionGroup(id: id)
        let fetched = (try? await database.fetchTagActionGroups()) ?? []
        self.tagActionGroups = fetched.isEmpty ? TagActionGroup.builtIns : fetched
    }

    public func previewTagActionGroup(_ group: TagActionGroup, on tracks: [Track]) throws -> (updatedTracks: [Track], preview: TagDiffPreview) {
        try TagActionRunner.run(group: group, on: tracks)
    }

    public func setLoopPointA() {
        if let primary = primaryState {
            primary.setLoopPointA()
            return
        }
        let pos = playbackProgress.currentTimeSeconds
        playbackEngine.setLoopPointA(pos)
        showToast("Loop A Set", detail: SonoKeepFormatters.duration(pos))
    }

    public func setLoopPointB() {
        if let primary = primaryState {
            primary.setLoopPointB()
            return
        }
        let pos = playbackProgress.currentTimeSeconds
        playbackEngine.setLoopPointB(pos)
        showToast("Loop B Set", detail: SonoKeepFormatters.duration(pos))
    }

    public func clearABLoop() {
        if let primary = primaryState {
            primary.clearABLoop()
            return
        }
        playbackEngine.clearABLoop()
        showToast("A-B Loop Cleared")
    }

    public func setGroupByField(_ field: String?) {
        activeLayout.groupByField = field
        persistActiveLayoutEdits()
        recomputeDisplayedTracks()
    }

    public func removeSource(_ source: LibrarySource, deleteTracks: Bool) async {
        if let primary = primaryState {
            await primary.removeSource(source, deleteTracks: deleteTracks)
            return
        }
        folderWatcher.stopWatching(sourceID: source.id)
        activeSecurityScopedURLs.removeValue(forKey: source.id)?.stopAccessingSecurityScopedResource()
        let removedTrackIDs: [UUID] = deleteTracks
            ? allTracks.filter { $0.sourceID == source.id }.map(\.id)
            : []
        try? await database.deleteSource(id: source.id, deleteTracks: deleteTracks)
        if deleteTracks && !removedTrackIDs.isEmpty {
            try? await spotlightIndexer.deleteTracks(ids: removedTrackIDs)
        }
        self.sources = (try? await database.fetchSources()) ?? []
        if deleteTracks && !removedTrackIDs.isEmpty {
            let stats = try? await database.fetchLibraryStats()
            applyDeletedTrackIDs(Set(removedTrackIDs), refreshedStats: stats)
        } else {
            await reloadTracksFromDatabase()
        }
        reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
    }

    public func scanSource(_ source: LibrarySource) async {
        await scanSource(source, isMacAppStore: AppDistribution.isMacAppStore, streamingConfig: .standard)
    }

    public func scanSource(
        _ source: LibrarySource,
        isMacAppStore: Bool,
        streamingConfig: ScanStreamingConfiguration = .standard
    ) async {
        if let primary = primaryState {
            await primary.scanSource(source, isMacAppStore: isMacAppStore, streamingConfig: streamingConfig)
            return
        }
        guard FolderWatcher.isSourceOnline(source) else {
            try? await database.markSourceOffline(sourceID: source.id, isOffline: true)
            await reloadTracksFromDatabase()
            return
        }
        isScanning = true
        scanStatusText = "Scanning \(source.name)…"
        defer { isScanning = false; scanStatusText = "" }

        let db = self.database
        let policy = self.preferences.tagWritePolicy
        let spotlightEnabled = self.preferences.spotlightIndexingEnabled
        let spotlight = self.spotlightIndexer
        let watcher = self.folderWatcher
        let firstBatchSize = streamingConfig.firstBatchSize
        let subsequentBatchSize = streamingConfig.subsequentBatchSize
        let throttleSeconds = streamingConfig.uiRefreshThrottleSeconds
        let offlineChunkSize = 500

        do {
            try await db.markSourceOffline(sourceID: source.id, isOffline: false)
            let manifest = try await db.fetchScanManifest(sourceID: source.id)
            let discovery = try await FolderWatcher.scanSourceDetailed(source, isMacAppStore: isMacAppStore)
            let urls = discovery.supportedURLs
            let skippedWMACount = discovery.skippedWMACount

            let scanSummary = try await Task.detached(priority: .userInitiated) { [weak self] () -> (importedCount: Int, skippedUnchangedCount: Int, markedOfflineCount: Int, disconnectedMidScan: Bool) in
                let fm = FileManager.default
                var manifestByKey: [String: [TrackScanFingerprint]] = [:]
                manifestByKey.reserveCapacity(manifest.count)
                for (path, fps) in manifest {
                    manifestByKey[CanonicalPath.key(path), default: []].append(contentsOf: fps)
                }

                var pendingBatch: [Track] = []
                pendingBatch.reserveCapacity(max(firstBatchSize, subsequentBatchSize))
                var pendingUIPublishTracks: [Track] = []
                pendingUIPublishTracks.reserveCapacity(subsequentBatchSize)
                var hasPublishedFirstBatch = false
                var lastUIPublishTime = CFAbsoluteTimeGetCurrent()
                var importedCount = 0
                var skippedUnchangedCount = 0
                var foundCanonicalPaths = Set<String>()
                var disconnectedMidScan = false

                func publishPendingUITracks(force: Bool) async {
                    guard !pendingUIPublishTracks.isEmpty else { return }
                    let now = CFAbsoluteTimeGetCurrent()
                    let isFirst = !hasPublishedFirstBatch
                    guard isFirst || force || (now - lastUIPublishTime) >= throttleSeconds else { return }
                    let uiBatch = pendingUIPublishTracks
                    pendingUIPublishTracks.removeAll(keepingCapacity: true)
                    hasPublishedFirstBatch = true
                    lastUIPublishTime = now
                    let stats = try? await db.fetchLibraryStats()
                    await MainActor.run { [weak self] in
                        self?.publishIncrementalScanBatch(
                            uiBatch,
                            refreshedStats: stats,
                            isFirstPlayableBatch: isFirst
                        )
                    }
                }

                func flushBatch(forceUIPublish: Bool = false) async throws {
                    if !pendingBatch.isEmpty {
                        let batch = pendingBatch
                        pendingBatch.removeAll(keepingCapacity: true)
                        try await db.upsertTracks(batch)
                        if spotlightEnabled {
                            try? await spotlight.indexTracks(batch)
                        }
                        importedCount += batch.count
                        pendingUIPublishTracks.append(contentsOf: batch)
                    }
                    await publishPendingUITracks(force: forceUIPublish)
                }

                func flushIfBatchThresholdReached() async throws {
                    let threshold = hasPublishedFirstBatch ? subsequentBatchSize : firstBatchSize
                    if pendingBatch.count >= threshold {
                        try await flushBatch(forceUIPublish: !hasPublishedFirstBatch)
                    } else if hasPublishedFirstBatch,
                              (!pendingBatch.isEmpty || !pendingUIPublishTracks.isEmpty),
                              throttleSeconds > 0,
                              (CFAbsoluteTimeGetCurrent() - lastUIPublishTime) >= throttleSeconds {
                        try await flushBatch(forceUIPublish: true)
                    }
                }

                // Pass 1: Index CUE sheets first (single-file AND multi-file CUE sheets via referencedAudioFiles)
                var cueBackingAudioKeys = Set<String>()
                let cueURLs = urls.filter { $0.pathExtension.lowercased() == "cue" }
                let audioURLs = urls.filter { $0.pathExtension.lowercased() != "cue" }

                for (cueIdx, cueURL) in cueURLs.enumerated() {
                    if cueIdx % 25 == 0 && !FolderWatcher.isSourceOnline(source) {
                        disconnectedMidScan = true
                        break
                    }
                    guard let sheet = try? CueSheetEngine.parse(url: cueURL) else {
                        if !FolderWatcher.isSourceOnline(source) {
                            disconnectedMidScan = true
                            break
                        }
                        continue
                    }
                    let cueDir = cueURL.deletingLastPathComponent()
                    let referencedNames = CueSheetEngine.referencedAudioFiles(in: sheet)
                    let resolvedAudioURLs: [URL] = referencedNames.compactMap { name in
                        let normalized = name.replacingOccurrences(of: "\\", with: "/")
                        let direct = cueDir.appendingPathComponent(normalized).standardizedFileURL
                        if fm.fileExists(atPath: direct.path) { return direct }
                        let fallback = cueDir.appendingPathComponent(URL(fileURLWithPath: normalized).lastPathComponent).standardizedFileURL
                        return fm.fileExists(atPath: fallback.path) ? fallback : nil
                    }
                    guard !resolvedAudioURLs.isEmpty else { continue }

                    var latestDiskMod = Self.fileAttributes(at: cueURL)?.dateModified ?? .distantPast
                    var sizeByKey: [String: Int64] = [:]
                    for audioURL in resolvedAudioURLs {
                        let key = CanonicalPath.key(audioURL.path)
                        cueBackingAudioKeys.insert(key)
                        foundCanonicalPaths.insert(key)
                        if let attrs = Self.fileAttributes(at: audioURL) {
                            sizeByKey[key] = attrs.fileSize
                            if attrs.dateModified > latestDiskMod {
                                latestDiskMod = attrs.dateModified
                            }
                        }
                    }

                    let existingFingerprints = resolvedAudioURLs.flatMap { manifestByKey[CanonicalPath.key($0.path)] ?? [] }
                        .filter { $0.cueSheetPath != nil }

                    let isUnchanged = !existingFingerprints.isEmpty
                        && existingFingerprints.count >= sheet.tracks.count
                        && existingFingerprints.allSatisfy { fp in
                            guard let expectedSize = sizeByKey[CanonicalPath.key(fp.filePath)] else { return false }
                            return fp.fileSize == expectedSize
                                && abs(fp.dateModified.timeIntervalSince(latestDiskMod)) < 1.0
                                && !fp.hasLegacyMetadataGuard
                        }

                    if isUnchanged {
                        let offlineIDs = existingFingerprints.filter { $0.isOffline || $0.sourceID != source.id }.map(\.id)
                        if !offlineIDs.isEmpty, let fetched = try? await db.fetchTracks(ids: offlineIDs) {
                            for var existing in fetched {
                                existing.isOffline = false
                                if existing.sourceID == nil { existing.sourceID = source.id }
                                pendingBatch.append(existing)
                                try await flushIfBatchThresholdReached()
                            }
                        }
                        skippedUnchangedCount += existingFingerprints.count
                        continue
                    }

                    let expandTarget = resolvedAudioURLs.count > 1 ? cueDir : resolvedAudioURLs[0]
                    if let cueTracks = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: expandTarget, sourceID: source.id) {
                        var existingTracksByKey: [String: [Track]] = [:]
                        for audioURL in resolvedAudioURLs {
                            let existingAtPath = (try? await db.fetchTracks(filePath: audioURL.path)) ?? []
                            existingTracksByKey[CanonicalPath.key(audioURL.path)] = existingAtPath.filter { $0.cueSheetPath != nil }
                        }
                        for var ct in cueTracks {
                            ct.dateModified = latestDiskMod
                            foundCanonicalPaths.insert(CanonicalPath.key(ct.filePath))
                            let existingCueTracks = existingTracksByKey[CanonicalPath.key(ct.filePath)] ?? []
                            if let existing = existingCueTracks.first(where: {
                                $0.cueTrackNumber == ct.cueTrackNumber &&
                                ($0.cueSheetPath == ct.cueSheetPath || $0.cueStartSeconds == ct.cueStartSeconds)
                            }) {
                                Self.preserveDBMetadata(from: existing, into: &ct, readOnlyMode: policy == .neverModifyFiles)
                            }
                            pendingBatch.append(ct)
                            try await flushIfBatchThresholdReached()
                        }
                    }
                }

                // Pass 2: Standalone audio files (manifest O(1) unchanged skips + progressive streaming batches)
                for (idx, url) in audioURLs.enumerated() {
                    if disconnectedMidScan { break }
                    if idx % 25 == 0 {
                        if !FolderWatcher.isSourceOnline(source) {
                            disconnectedMidScan = true
                            break
                        }
                        let progressText = "Scanning \(source.name) (\(idx)/\(audioURLs.count))..."
                        await MainActor.run { [weak self] in
                            self?.scanStatusText = progressText
                        }
                    }
                    let stdURL = url.standardizedFileURL
                    let pathKey = CanonicalPath.key(stdURL.path)
                    if cueBackingAudioKeys.contains(pathKey) {
                        continue
                    }

                    let existingFPs = manifestByKey[pathKey] ?? []
                    if existingFPs.contains(where: { $0.cueSheetPath != nil }) {
                        foundCanonicalPaths.insert(pathKey)
                        continue
                    }

                    if let fp = existingFPs.first(where: { $0.cueSheetPath == nil }),
                       !fp.hasLegacyMetadataGuard,
                       let attrs = Self.fileAttributes(at: stdURL),
                       fp.fileSize == attrs.fileSize,
                       abs(fp.dateModified.timeIntervalSince(attrs.dateModified)) < 1.0 {
                        foundCanonicalPaths.insert(pathKey)
                        if fp.isOffline || fp.sourceID != source.id,
                           var existing = try? await db.fetchTrack(id: fp.id) {
                            existing.isOffline = false
                            if existing.sourceID == nil { existing.sourceID = source.id }
                            pendingBatch.append(existing)
                            try await flushIfBatchThresholdReached()
                        }
                        skippedUnchangedCount += 1
                        continue
                    }

                    if let (track, artworks) = try? MetadataIO.readTrack(at: stdURL, sourceID: source.id) {
                        var t = track
                        if let minBitrate = source.filter.minBitrateKbps, minBitrate > 0, !t.isLossless, t.bitrateKbps > 0, t.bitrateKbps < minBitrate {
                            continue
                        }
                        if source.managementMode == .managed &&
                           !source.managedPattern.isEmpty &&
                           policy != .neverModifyFiles {
                            let moves = FileOrganizer.previewOrganize(
                                tracks: [t],
                                rootDirectory: URL(fileURLWithPath: source.rootPath),
                                pattern: source.managedPattern
                            )
                            if let move = moves.first {
                                watcher.suppressPath(move.sourcePath, duration: 5.0)
                                watcher.suppressPath(move.destinationPath, duration: 5.0)
                                if let executed = try? FileOrganizer.executeMoves(
                                    [move],
                                    createDirectories: true,
                                    removeEmptySourceDirs: false,
                                    policy: policy
                                ),
                                   let done = executed.first {
                                    t.filePath = done.destinationPath
                                }
                            }
                        }
                        // Populate disk artwork hash/dimensions BEFORE `preserveDBMetadata` so H1 can compare
                        // disk cover vs DB cover accurately and clear `legacy_metadata_guard` when matching.
                        let frontCoverArtwork = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first
                        let frontCoverInfo = frontCoverArtwork.flatMap { ArtworkManager.inspectImage($0.data) }
                        if let info = frontCoverInfo {
                            t.artworkHash = info.sha256
                            t.artworkWidth = info.width
                            t.artworkHeight = info.height
                            t.hasFrontCover = true
                        }
                        let existingAtPath = (try? await db.fetchTracks(filePath: t.filePath)) ?? []
                        let existingTrack = existingAtPath.first(where: { $0.cueSheetPath == nil })
                        if let existing = existingTrack {
                            Self.preserveDBMetadata(from: existing, into: &t, readOnlyMode: policy == .neverModifyFiles)
                        }
                        let shouldSaveDiskArtwork =
                            !t.userEditedFields.contains(TrackMetadataField.artwork.rawValue) &&
                            !(t.hasLegacyMetadataGuard && !(existingTrack?.artworkHash?.isEmpty ?? true) && existingTrack?.artworkHash != frontCoverInfo?.sha256)
                        if shouldSaveDiskArtwork,
                           let front = frontCoverArtwork,
                           let info = frontCoverInfo {
                            try? await db.saveArtwork(
                                hash: info.sha256,
                                mimeType: info.mimeType,
                                width: info.width,
                                height: info.height,
                                data: front.data
                            )
                        }
                        foundCanonicalPaths.insert(CanonicalPath.key(t.filePath))
                        pendingBatch.append(t)
                        try await flushIfBatchThresholdReached()
                    } else if !FolderWatcher.isSourceOnline(source) {
                        disconnectedMidScan = true
                        break
                    }
                }

                try await flushBatch(forceUIPublish: true)

                // H2: Re-verify source is still online BEFORE marking missing tracks offline so a drive
                // unplugged mid-scan never erroneously marks existing tracks offline.
                let sourceStillOnline = !disconnectedMidScan && FolderWatcher.isSourceOnline(source)
                var markedOfflineCount = 0
                if sourceStillOnline {
                    // Mark previously indexed tracks in this source whose files were removed on disk as offline
                    var missingIDs: [UUID] = []
                    for (manifestPath, fps) in manifest {
                        let key = CanonicalPath.key(manifestPath)
                        if foundCanonicalPaths.contains(key) { continue }
                        if fm.fileExists(atPath: manifestPath) { continue }
                        for fp in fps where !fp.isOffline {
                            missingIDs.append(fp.id)
                        }
                    }
                    if !missingIDs.isEmpty {
                        var offset = 0
                        while offset < missingIDs.count {
                            let end = min(offset + offlineChunkSize, missingIDs.count)
                            let slice = Array(missingIDs[offset..<end])
                            if let fetched = try? await db.fetchTracks(ids: slice), !fetched.isEmpty {
                                let markedOffline = fetched.map { tr -> Track in
                                    var copy = tr
                                    copy.isOffline = true
                                    return copy
                                }
                                try? await db.upsertTracks(markedOffline)
                                markedOfflineCount += markedOffline.count
                            }
                            offset = end
                        }
                    }
                }

                return (importedCount, skippedUnchangedCount, markedOfflineCount, !sourceStillOnline)
            }.value

            // H2: Re-check source reachability BEFORE saving `isOnline = true` or reporting "Scan Complete".
            if scanSummary.disconnectedMidScan || !FolderWatcher.isSourceOnline(source) {
                var offlineSource = source
                offlineSource.isOnline = false
                try await database.upsertSource(offlineSource)
                self.sources = try await database.fetchSources()
                self.libraryStats = try await database.fetchLibraryStats()
                isScanning = false
                scanStatusText = ""
                showToast(
                    "Drive Disconnected",
                    detail: "Scan stopped because \(source.name) was removed. Existing tracks were preserved.",
                    isError: true
                )
                return
            }

            var updatedSource = source
            updatedSource.lastScanDate = Date()
            updatedSource.isOnline = true
            try await database.upsertSource(updatedSource)
            self.sources = try await database.fetchSources()

            let finalStats = try await database.fetchLibraryStats()
            let needsFullReload = scanSummary.markedOfflineCount > 0
                || (!isVirtualizedLibraryMode && finalStats.totalTracks > virtualizationThreshold)
                || (!isVirtualizedLibraryMode && allTracks.count != finalStats.totalTracks)
            if needsFullReload {
                await reloadTracksFromDatabase()
            } else {
                self.libraryStats = finalStats
            }

            let totalScanned = scanSummary.importedCount + scanSummary.skippedUnchangedCount
            isScanning = false
            scanStatusText = ""
            if pendingStartingViewPickerAfterSheetDismissal && activeSheet == nil {
                pendingStartingViewPickerAfterSheetDismissal = false
                _ = presentStartingViewPickerIfNeeded()
            } else if totalScanned > 0 {
                _ = presentStartingViewPickerIfNeeded()
            }

            if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
                if totalScanned > 0 {
                    showToast(
                        "Scan Complete",
                        detail: "Indexed \(scanSummary.importedCount) updated (\(totalScanned) total) in \(source.name). \(wmaNotice)",
                        durationSeconds: 6.0
                    )
                } else {
                    showToast("WMA Files Skipped", detail: wmaNotice, durationSeconds: 6.0)
                }
            } else {
                showToast("Scan Complete", detail: "Indexed \(scanSummary.importedCount) updated (\(totalScanned) total) in \(source.name)")
            }
            if !isSampleLibrarySource(updatedSource) {
                reviewPromptManager.recordRealLibraryImportCompleted(
                    nonSampleTrackCount: nonSampleTrackCount,
                    canPresentPrompt: canPresentReviewPrompt
                )
            } else {
                reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
            }
        } catch {
            if !FolderWatcher.isSourceOnline(source) {
                var offlineSource = source
                offlineSource.isOnline = false
                try? await database.upsertSource(offlineSource)
                self.sources = (try? await database.fetchSources()) ?? self.sources
                if let stats = try? await database.fetchLibraryStats() {
                    self.libraryStats = stats
                }
                showToast(
                    "Drive Disconnected",
                    detail: "Scan stopped because \(source.name) was removed. Existing tracks were preserved.",
                    isError: true
                )
            } else {
                showToast("Scan Failed", detail: error.localizedDescription, isError: true)
            }
        }
    }

    private func publishIncrementalScanBatch(
        _ batch: [Track],
        refreshedStats: LibraryStats?,
        isFirstPlayableBatch: Bool
    ) {
        guard !batch.isEmpty else { return }
        applyUpsertedTracks(batch, refreshedStats: refreshedStats)

        if isFirstPlayableBatch {
            var closedOnboarding = false
            if case .onboarding = activeSheet {
                activeSheet = nil
                closedOnboarding = true
            }
            if !preferences.hasCompletedOnboarding {
                preferences.hasCompletedOnboarding = true
                savePreferences()
            }
            if closedOnboarding {
                if !isStartingViewPickerSuppressed && !preferences.hasChosenStartingView && (!allTracks.isEmpty || libraryStats.totalTracks > 0) {
                    pendingStartingViewPickerAfterSheetDismissal = true
                }
            } else {
                if !presentStartingViewPickerIfNeeded(),
                   !isStartingViewPickerSuppressed,
                   !preferences.hasChosenStartingView,
                   (!allTracks.isEmpty || libraryStats.totalTracks > 0) {
                    pendingStartingViewPickerAfterSheetDismissal = true
                }
            }
        }
    }

    // MARK: - One-Time Starting View Picker (Albums or Songs)

    public var isStartingViewPickerSuppressed: Bool {
        if isSecondaryWindow || suppressOnboarding {
            return true
        }
        let env = ProcessInfo.processInfo.environment
        if let path = env["SONOKEEP_SCREENSHOT_PATH"] ?? env["MUSICBEE_SCREENSHOT_PATH"],
           !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        // M5: Never let the sample/demo library consume the one-time picker; reserve it for the user's real music.
        if nonSampleTrackCount == 0 {
            return true
        }
        return false
    }

    @discardableResult
    public func presentStartingViewPickerIfNeeded() -> Bool {
        if let primary = primaryState {
            return primary.presentStartingViewPickerIfNeeded()
        }
        guard !isStartingViewPickerSuppressed else { return false }
        guard !preferences.hasChosenStartingView else { return false }
        guard activeSheet == nil else { return false }
        guard pendingFirstTagEditPrompt == nil else { return false }
        guard activeCoverPreview == nil else { return false }
        guard !allTracks.isEmpty || libraryStats.totalTracks > 0 else { return false }
        pendingStartingViewPickerAfterSheetDismissal = false
        activeSheet = .startingViewPicker
        return true
    }

    public func presentCoverPreview(
        _ model: CoverMatchPreviewModel,
        onApplied: (() -> Void)? = nil
    ) {
        activeCoverPreviewOnApplied = onApplied
        activeCoverPreview = model
    }

    /// M11: Opens the read-only-safe `CoverMatchPreviewSheet` for Inspector selection so
    /// "Fetch from Cover Art Archive" works identically in read-only and Safe Tag Writing modes.
    @discardableResult
    public func presentInspectorCoverLookup(
        for tracks: [Track],
        autoSearchOnAppear: Bool = true,
        onApplied: (() -> Void)? = nil
    ) -> CoverMatchPreviewModel? {
        guard !tracks.isEmpty else { return nil }
        let requests = CoverTargetResolver.buildLookupRequests(for: tracks)
        guard !requests.isEmpty else { return nil }
        let model = CoverMatchPreviewModel(
            requests: requests,
            musicBrainzClient: musicBrainzClient,
            coverArtClient: coverArtClient,
            autoSearchOnAppear: autoSearchOnAppear
        )
        presentCoverPreview(model, onApplied: onApplied)
        return model
    }

    public struct AppleMusicImportMergeSummary: Equatable, Sendable {
        public let addedNewCount: Int
        public let mergedExistingCount: Int
        public let manualPlaylistCount: Int
        public let folderCount: Int
        public let smartPlaylistCount: Int
    }

    /// M12: Matches a track's canonical path to the deepest existing `LibrarySource` root that contains it.
    /// Never attaches tracks to an unrelated `sources.first`; returns `nil` when no source root matches.
    public nonisolated static func resolveMatchingSourceID(
        forFilePath filePath: String,
        sources: [LibrarySource]
    ) -> UUID? {
        let trackKey = CanonicalPath.key(filePath)
        var bestMatch: (id: UUID, length: Int)? = nil
        for source in sources {
            var rootKey = CanonicalPath.key(source.rootPath)
            while rootKey.count > 1 && rootKey.hasSuffix("/") {
                rootKey.removeLast()
            }
            guard !rootKey.isEmpty else { continue }
            let isMatch = (trackKey == rootKey)
                || (rootKey == "/" ? trackKey.hasPrefix("/") : trackKey.hasPrefix(rootKey + "/"))
            if isMatch, rootKey.count > (bestMatch?.length ?? -1) {
                bestMatch = (source.id, rootKey.count)
            }
        }
        return bestMatch?.id
    }

    /// H2 & M12: Merges imported Apple Music tracks against SQLite by `CanonicalPath.key`
    /// (works for 10,000+ virtualized libraries and NFC/NFD Unicode filenames) and resolves
    /// each track's `sourceID` strictly by matching root path rather than an unrelated `sources.first`.
    @discardableResult
    public func applyAppleMusicDirectImport(
        _ preview: AppleMusicDirectImportResult
    ) async throws -> AppleMusicImportMergeSummary {
        if let primary = primaryState {
            return try await primary.applyAppleMusicDirectImport(preview)
        }
        let imported = preview.importResult
        let existingByCanonicalPath = try await database.fetchTracksByCanonicalPaths(
            imported.tracks.map(\.filePath)
        )
        let currentSources = self.sources

        var idRemap: [UUID: UUID] = [:]
        idRemap.reserveCapacity(imported.tracks.count)
        var importedByPath: [String: UUID] = [:]
        var tracksToUpsert: [Track] = []
        tracksToUpsert.reserveCapacity(imported.tracks.count)
        var mergedExistingCount = 0
        var addedNewCount = 0

        for rawTrack in imported.tracks {
            var track = rawTrack
            let pathKey = CanonicalPath.key(track.filePath)
            let matchedSourceID = Self.resolveMatchingSourceID(forFilePath: track.filePath, sources: currentSources)
            if let existing = existingByCanonicalPath[pathKey] {
                idRemap[track.id] = existing.id
                if importedByPath[pathKey] == nil {
                    importedByPath[pathKey] = existing.id
                    var merged = existing
                    merged.playCount = max(existing.playCount, track.playCount)
                    merged.skipCount = max(existing.skipCount, track.skipCount)
                    merged.rating = track.rating > 0 ? track.rating : existing.rating
                    merged.isLoved = existing.isLoved || track.isLoved
                    merged.dateAdded = min(existing.dateAdded, track.dateAdded)
                    if let last = track.lastPlayed {
                        merged.lastPlayed = max(existing.lastPlayed ?? .distantPast, last)
                    }
                    if merged.sourceID == nil {
                        merged.sourceID = matchedSourceID
                    }
                    tracksToUpsert.append(merged)
                    mergedExistingCount += 1
                }
            } else if let priorNewID = importedByPath[pathKey] {
                idRemap[track.id] = priorNewID
            } else {
                track.sourceID = matchedSourceID
                importedByPath[pathKey] = track.id
                idRemap[track.id] = track.id
                tracksToUpsert.append(track)
                addedNewCount += 1
            }
        }

        if !tracksToUpsert.isEmpty {
            try await database.upsertTracks(tracksToUpsert)
        }
        for folder in imported.folders {
            try await database.upsertPlaylistFolder(folder)
        }
        for playlist in imported.manualPlaylists {
            var remapped = playlist
            remapped.trackIDs = playlist.trackIDs.map { idRemap[$0] ?? $0 }
            try await database.upsertManualPlaylist(remapped)
        }
        for smart in imported.smartPlaylists {
            try await database.upsertSmartPlaylist(smart)
        }

        self.playlistFolders = (try? await database.fetchPlaylistFolders()) ?? self.playlistFolders
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        self.smartPlaylists = (try? await database.fetchSmartPlaylists()) ?? self.smartPlaylists
        await reloadTracksFromDatabase()

        return AppleMusicImportMergeSummary(
            addedNewCount: addedNewCount,
            mergedExistingCount: mergedExistingCount,
            manualPlaylistCount: imported.manualPlaylists.count,
            folderCount: imported.folders.count,
            smartPlaylistCount: imported.smartPlaylists.count
        )
    }

    public func handleSheetDismissed() {
        if let primary = primaryState {
            primary.handleSheetDismissed()
            return
        }
        if pendingStartingViewPickerAfterSheetDismissal
            && activeSheet == nil
            && pendingFirstTagEditPrompt == nil
            && activeCoverPreview == nil
        {
            pendingStartingViewPickerAfterSheetDismissal = false
            _ = presentStartingViewPickerIfNeeded()
        }
    }

    public func applyStartingViewChoice(_ choice: StartingViewChoice) {
        if let primary = primaryState {
            primary.applyStartingViewChoice(choice)
            return
        }
        pendingStartingViewPickerAfterSheetDismissal = false
        preferences.hasChosenStartingView = true
        switch choice {
        case .albums:
            applyLayoutPreset(.gallery)
            destination = .albums
        case .songs:
            applyLayoutPreset(.browser)
            destination = .allTracks
        }
        savePreferences()
        if case .startingViewPicker = activeSheet {
            activeSheet = nil
        }
    }

    public func dismissStartingViewPicker() {
        if let primary = primaryState {
            primary.dismissStartingViewPicker()
            return
        }
        pendingStartingViewPickerAfterSheetDismissal = false
        if !preferences.hasChosenStartingView {
            preferences.hasChosenStartingView = true
            savePreferences()
        }
        if case .startingViewPicker = activeSheet {
            activeSheet = nil
        }
    }

    private nonisolated static func fileAttributes(at url: URL) -> (fileSize: Int64, dateModified: Date)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize,
              let mod = values.contentModificationDate else {
            return nil
        }
        return (Int64(size), mod)
    }

    internal nonisolated static func preserveDBMetadata(
        from existing: Track,
        into target: inout Track,
        readOnlyMode: Bool = true
    ) {
        _ = readOnlyMode
        // 1. Always preserve DB-only identity, stats, and analysis fields
        target.id = existing.id
        target.dateAdded = existing.dateAdded
        target.playCount = max(existing.playCount, target.playCount)
        target.skipCount = existing.skipCount
        target.rating = existing.rating > 0 ? existing.rating : target.rating
        target.lastPlayed = existing.lastPlayed
        target.isLoved = existing.isLoved
        target.isSkippedInAutomation = existing.isSkippedInAutomation
        if target.waveformPeaks.isEmpty && !existing.waveformPeaks.isEmpty {
            target.waveformPeaks = existing.waveformPeaks
        }
        if target.dynamicRangeDR == nil {
            target.dynamicRangeDR = existing.dynamicRangeDR
        }
        if target.peakToLoudnessRatio == nil {
            target.peakToLoudnessRatio = existing.peakToLoudnessRatio
        }
        if target.spectralVerdict == nil {
            target.spectralVerdict = existing.spectralVerdict
        }
        if target.effectiveCutoffHz == nil {
            target.effectiveCutoffHz = existing.effectiveCutoffHz
        }
        if target.resumePositionSeconds == nil {
            target.resumePositionSeconds = existing.resumePositionSeconds
        }
        if target.albumType == nil {
            target.albumType = existing.albumType
        }

        // 2. Always carry forward edit-tracking state
        target.userEditedFields = existing.userEditedFields
        target.hasLegacyMetadataGuard = existing.hasLegacyMetadataGuard

        // 3. Preserve every explicitly user-edited field from SQLite (unedited fields stay from disk)
        if !existing.userEditedFields.isEmpty {
            for fieldName in existing.userEditedFields {
                guard let field = TrackMetadataField(rawValue: fieldName) else { continue }
                switch field {
                case .title:
                    target.title = existing.title
                case .artist, .artists:
                    target.artists = existing.artists
                case .albumArtist, .albumArtists:
                    target.albumArtists = existing.albumArtists
                case .album:
                    target.album = existing.album
                case .composer:
                    target.composers = existing.composers
                case .conductor:
                    target.conductors = existing.conductors
                case .orchestra:
                    target.orchestra = existing.orchestra
                case .work:
                    target.work = existing.work
                case .movement:
                    target.movement = existing.movement
                case .movementNumber:
                    target.movementNumber = existing.movementNumber
                case .movementTotal:
                    target.movementTotal = existing.movementTotal
                case .genre, .genres:
                    target.genres = existing.genres
                case .year:
                    target.year = existing.year
                case .trackNumber:
                    target.trackNumber = existing.trackNumber
                case .trackTotal:
                    target.trackTotal = existing.trackTotal
                case .discNumber:
                    target.discNumber = existing.discNumber
                case .discTotal:
                    target.discTotal = existing.discTotal
                case .comment:
                    target.comment = existing.comment
                case .bpm:
                    target.bpm = existing.bpm
                case .grouping:
                    target.grouping = existing.grouping
                case .lyrics:
                    target.lyricsPlain = existing.lyricsPlain
                    target.lyricsSyncedLRC = existing.lyricsSyncedLRC
                    target.hasLyricsFlag = existing.hasLyricsFlag
                case .artwork:
                    target.artworkHash = existing.artworkHash
                    target.artworkWidth = existing.artworkWidth
                    target.artworkHeight = existing.artworkHeight
                    target.hasFrontCover = existing.hasFrontCover
                    target.hasBackCover = existing.hasBackCover
                    target.hasBooklet = existing.hasBooklet
                case .customTags:
                    target.customFields = existing.customFields
                case .originalYear:
                    target.originalYear = existing.originalYear
                case .releaseDate:
                    target.releaseDate = existing.releaseDate
                case .copyright:
                    target.copyright = existing.copyright
                case .isrc:
                    target.isrc = existing.isrc
                case .barcode:
                    target.barcode = existing.barcode
                case .catalogNumber:
                    target.catalogNumber = existing.catalogNumber
                case .recordLabel:
                    target.recordLabel = existing.recordLabel
                case .musicalKey:
                    target.musicalKey = existing.musicalKey
                case .isCompilation:
                    target.isCompilation = existing.isCompilation
                case .isGapless:
                    target.isGapless = existing.isGapless
                case .sortTitle:
                    target.sortTitle = existing.sortTitle
                case .sortArtist:
                    target.sortArtist = existing.sortArtist
                case .sortAlbum:
                    target.sortAlbum = existing.sortAlbum
                case .sortAlbumArtist:
                    target.sortAlbumArtist = existing.sortAlbumArtist
                case .sortComposer:
                    target.sortComposer = existing.sortComposer
                case .performers:
                    target.performers = existing.performers
                case .moods:
                    target.moods = existing.moods
                case .styles:
                    target.styles = existing.styles
                case .musicBrainzTrackID:
                    target.musicBrainzTrackID = existing.musicBrainzTrackID
                case .musicBrainzRecordingID:
                    target.musicBrainzRecordingID = existing.musicBrainzRecordingID
                case .musicBrainzReleaseID:
                    target.musicBrainzReleaseID = existing.musicBrainzReleaseID
                case .musicBrainzArtistID:
                    target.musicBrainzArtistID = existing.musicBrainzArtistID
                case .discogsReleaseID:
                    target.discogsReleaseID = existing.discogsReleaseID
                case .albumType:
                    target.albumType = existing.albumType
                }
            }
        }

        // 4. Upgraded pre-v5 library protection: when we cannot distinguish Build 4 user edits
        // from previously scanned tags, never throw away non-empty DB tag values or a non-empty DB cover
        // that differ from disk (empty DB fields and technical audio properties still update from disk).
        // H1: If disk tags + cover already match the DB row (`!anyLegacyDivergence`), automatically clear
        // `hasLegacyMetadataGuard = false` so untouched tracks immediately return to normal disk-sync.
        if existing.hasLegacyMetadataGuard {
            var anyLegacyDivergence = false
            if !existing.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && existing.title != target.title {
                target.title = existing.title
                anyLegacyDivergence = true
            }
            if !existing.artists.isEmpty && existing.artists != target.artists {
                target.artists = existing.artists
                anyLegacyDivergence = true
            }
            if !existing.albumArtists.isEmpty && existing.albumArtists != target.albumArtists {
                target.albumArtists = existing.albumArtists
                anyLegacyDivergence = true
            }
            if !existing.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && existing.album != target.album {
                target.album = existing.album
                anyLegacyDivergence = true
            }
            if !existing.genres.isEmpty && existing.genres != target.genres {
                target.genres = existing.genres
                anyLegacyDivergence = true
            }
            if let year = existing.year, year > 0, existing.year != target.year {
                target.year = year
                anyLegacyDivergence = true
            }
            if !existing.composers.isEmpty && existing.composers != target.composers {
                target.composers = existing.composers
                anyLegacyDivergence = true
            }
            if !existing.conductors.isEmpty && existing.conductors != target.conductors {
                target.conductors = existing.conductors
                anyLegacyDivergence = true
            }
            if let orchestra = existing.orchestra, !orchestra.isEmpty, orchestra != target.orchestra {
                target.orchestra = orchestra
                anyLegacyDivergence = true
            }
            if let work = existing.work, !work.isEmpty, work != target.work {
                target.work = work
                anyLegacyDivergence = true
            }
            if let movement = existing.movement, !movement.isEmpty, movement != target.movement {
                target.movement = movement
                anyLegacyDivergence = true
            }
            if let movNum = existing.movementNumber, movNum > 0, movNum != target.movementNumber {
                target.movementNumber = movNum
                anyLegacyDivergence = true
            }
            if let movTotal = existing.movementTotal, movTotal > 0, movTotal != target.movementTotal {
                target.movementTotal = movTotal
                anyLegacyDivergence = true
            }
            if let comment = existing.comment, !comment.isEmpty, comment != target.comment {
                target.comment = comment
                anyLegacyDivergence = true
            }
            if let bpm = existing.bpm, bpm > 0, bpm != target.bpm {
                target.bpm = bpm
                anyLegacyDivergence = true
            }
            if let grouping = existing.grouping, !grouping.isEmpty, grouping != target.grouping {
                target.grouping = grouping
                anyLegacyDivergence = true
            }
            if let plain = existing.lyricsPlain, !plain.isEmpty, plain != target.lyricsPlain {
                target.lyricsPlain = plain
                anyLegacyDivergence = true
            }
            if let synced = existing.lyricsSyncedLRC, !synced.isEmpty, synced != target.lyricsSyncedLRC {
                target.lyricsSyncedLRC = synced
                anyLegacyDivergence = true
            }
            if let trackNumber = existing.trackNumber, trackNumber > 0, trackNumber != target.trackNumber {
                target.trackNumber = trackNumber
                anyLegacyDivergence = true
            }
            if let trackTotal = existing.trackTotal, trackTotal > 0, trackTotal != target.trackTotal {
                target.trackTotal = trackTotal
                anyLegacyDivergence = true
            }
            if let discNumber = existing.discNumber, discNumber > 0, discNumber != target.discNumber {
                target.discNumber = discNumber
                anyLegacyDivergence = true
            }
            if let discTotal = existing.discTotal, discTotal > 0, discTotal != target.discTotal {
                target.discTotal = discTotal
                anyLegacyDivergence = true
            }
            if !existing.customFields.isEmpty && existing.customFields != target.customFields {
                target.customFields = existing.customFields
                anyLegacyDivergence = true
            }
            if let artHash = existing.artworkHash, !artHash.isEmpty, artHash != target.artworkHash {
                target.artworkHash = existing.artworkHash
                target.artworkWidth = existing.artworkWidth
                target.artworkHeight = existing.artworkHeight
                target.hasFrontCover = existing.hasFrontCover
                anyLegacyDivergence = true
            }
            if !anyLegacyDivergence {
                target.hasLegacyMetadataGuard = false
            }
        }
    }

    private nonisolated static func isBackingAudioForCueSheetInSameFolder(_ audioURL: URL) -> Bool {
        let dir = audioURL.deletingLastPathComponent()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        let targetKey = CanonicalPath.key(audioURL.path)
        for entry in entries where entry.pathExtension.lowercased() == "cue" {
            if let sheet = try? CueSheetEngine.parse(url: entry) {
                for fileName in CueSheetEngine.referencedAudioFiles(in: sheet) {
                    let normalized = fileName.replacingOccurrences(of: "\\", with: "/")
                    let direct = dir.appendingPathComponent(normalized).standardizedFileURL
                    let fallback = dir.appendingPathComponent(URL(fileURLWithPath: normalized).lastPathComponent).standardizedFileURL
                    if CanonicalPath.key(direct.path) == targetKey || CanonicalPath.key(fallback.path) == targetKey {
                        return true
                    }
                }
            }
        }
        return false
    }

    private nonisolated static func path(_ rootPath: String, isWithinMount mountPath: String) -> Bool {
        let normalizedMount = mountPath.hasSuffix("/") && mountPath.count > 1
            ? String(mountPath.dropLast())
            : mountPath
        return rootPath == normalizedMount || rootPath.hasPrefix(normalizedMount + "/")
    }

    internal func startFolderWatchers() {
        folderWatcher.stopAll()
        let watchGeneration = self.activeLibraryGeneration
        let watchDB = self.database
        for source in sources where source.watchEnabled {
            let online = FolderWatcher.isSourceOnline(source)
            if online != source.isOnline {
                Task { [weak self] in
                    guard let self,
                          !self.isSwitchingLibrary,
                          self.activeLibraryGeneration == watchGeneration,
                          self.database === watchDB else { return }
                    try? await watchDB.markSourceOffline(sourceID: source.id, isOffline: !online)
                }
            }
            if online {
                try? folderWatcher.startWatching(source: source)
            }
        }
        watcherTask?.cancel()
        let stream = folderWatcher.eventStream()
        watcherTask = Task { [weak self] in
            for await event in stream {
                guard !Task.isCancelled,
                      let self,
                      self.activeLibraryGeneration == watchGeneration,
                      self.database === watchDB else { break }
                await self.handleFileWatchEvent(event, expectedGeneration: watchGeneration, targetDatabase: watchDB)
            }
        }
    }

    internal func handleFileWatchEvent(
        _ event: FileWatchEvent,
        expectedGeneration: UInt64? = nil,
        targetDatabase: LibraryDatabase? = nil
    ) async {
        let startGen = expectedGeneration ?? self.activeLibraryGeneration
        let db = targetDatabase ?? self.database
        func isStillBoundLibrary() -> Bool {
            !Task.isCancelled
                && !self.isSwitchingLibrary
                && self.activeLibraryGeneration == startGen
                && self.database === db
        }
        guard isStillBoundLibrary() else { return }

        let spotlightEnabled = self.preferences.spotlightIndexingEnabled
        let spotlight = self.spotlightIndexer
        let readOnlyMode = (self.preferences.tagWritePolicy == .neverModifyFiles)

        switch event {
        case .added(let url, let sourceID), .modified(let url, let sourceID):
            guard let source = sources.first(where: { $0.id == sourceID }) else { return }
            let stdURL = url.standardizedFileURL
            let sourceFilter = source.filter

            if stdURL.pathExtension.lowercased() == "cue" {
                struct ParsedCuePayload: Sendable {
                    let cueTracks: [Track]
                    let audioPaths: [String]
                    let sizeByKey: [String: Int64]
                    let latestDiskMod: Date
                    let sheetTrackCount: Int
                }
                let parsedCue: ParsedCuePayload? = await Task.detached(priority: .utility) { () -> ParsedCuePayload? in
                    let fm = FileManager.default
                    guard let sheet = try? CueSheetEngine.parse(url: stdURL) else { return nil }
                    let cueDir = stdURL.deletingLastPathComponent()
                    let referencedNames = CueSheetEngine.referencedAudioFiles(in: sheet)
                    let resolvedAudioURLs: [URL] = referencedNames.compactMap { name in
                        let normalized = name.replacingOccurrences(of: "\\", with: "/")
                        let direct = cueDir.appendingPathComponent(normalized).standardizedFileURL
                        if fm.fileExists(atPath: direct.path) { return direct }
                        let fallback = cueDir.appendingPathComponent(URL(fileURLWithPath: normalized).lastPathComponent).standardizedFileURL
                        return fm.fileExists(atPath: fallback.path) ? fallback : nil
                    }
                    guard !resolvedAudioURLs.isEmpty else { return nil }
                    var latestDiskMod = Self.fileAttributes(at: stdURL)?.dateModified ?? .distantPast
                    var sizeByKey: [String: Int64] = [:]
                    for audioURL in resolvedAudioURLs {
                        let key = CanonicalPath.key(audioURL.path)
                        if let attrs = Self.fileAttributes(at: audioURL) {
                            sizeByKey[key] = attrs.fileSize
                            if attrs.dateModified > latestDiskMod { latestDiskMod = attrs.dateModified }
                        }
                    }
                    let expandTarget = resolvedAudioURLs.count > 1 ? cueDir : resolvedAudioURLs[0]
                    guard let cueTracks = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: expandTarget, sourceID: sourceID) else {
                        return nil
                    }
                    return ParsedCuePayload(
                        cueTracks: cueTracks,
                        audioPaths: resolvedAudioURLs.map(\.path),
                        sizeByKey: sizeByKey,
                        latestDiskMod: latestDiskMod,
                        sheetTrackCount: sheet.tracks.count
                    )
                }.value

                if let hook = onBeforeFileWatchPublishForTesting {
                    await hook()
                }
                guard let parsedCue,
                      isStillBoundLibrary(),
                      sources.contains(where: { $0.id == sourceID }),
                      beginWriteOperation() else { return }
                defer { endWriteOperation() }

                var existingByKey: [String: [Track]] = [:]
                var allExistingCue: [Track] = []
                for audioPath in parsedCue.audioPaths {
                    guard isStillBoundLibrary() else { return }
                    let key = CanonicalPath.key(audioPath)
                    let existingAtPath = ((try? await db.fetchTracks(filePath: audioPath)) ?? []).filter { $0.cueSheetPath != nil }
                    existingByKey[key] = existingAtPath
                    allExistingCue.append(contentsOf: existingAtPath)
                }
                guard isStillBoundLibrary() else { return }

                if !allExistingCue.isEmpty,
                   allExistingCue.count >= parsedCue.sheetTrackCount,
                   allExistingCue.allSatisfy({ tr in
                       guard let expectedSize = parsedCue.sizeByKey[CanonicalPath.key(tr.filePath)] else { return false }
                       return tr.fileSize == expectedSize
                           && abs(tr.dateModified.timeIntervalSince(parsedCue.latestDiskMod)) < 1.0
                           && !tr.isOffline
                           && !tr.hasLegacyMetadataGuard
                   }) {
                    return
                }

                var toSave: [Track] = []
                for var ct in parsedCue.cueTracks {
                    ct.dateModified = parsedCue.latestDiskMod
                    let existingCueTracks = existingByKey[CanonicalPath.key(ct.filePath)] ?? []
                    if let existing = existingCueTracks.first(where: {
                        $0.cueTrackNumber == ct.cueTrackNumber &&
                        ($0.cueSheetPath == ct.cueSheetPath || $0.cueStartSeconds == ct.cueStartSeconds)
                    }) {
                        Self.preserveDBMetadata(from: existing, into: &ct, readOnlyMode: readOnlyMode)
                    }
                    toSave.append(ct)
                }
                guard !toSave.isEmpty, isStillBoundLibrary() else { return }
                do {
                    try await db.upsertTracks(toSave)
                } catch {
                    return
                }
                guard isStillBoundLibrary() else { return }
                if spotlightEnabled {
                    try? await spotlight.indexTracks(toSave)
                }
                guard isStillBoundLibrary() else { return }
                let stats = try? await db.fetchLibraryStats()
                guard isStillBoundLibrary() else { return }
                applyUpsertedTracks(toSave, refreshedStats: stats)
                return
            }

            // Regular audio file: parse purely off-main WITHOUT writing to SQLite until generation & write lock are verified!
            struct ParsedAudioPayload: Sendable {
                let track: Track
                let fileSize: Int64?
                let dateModified: Date?
                let frontCover: EmbeddedArtwork?
                let frontCoverInfo: ArtworkDimensions?
            }
            let parsedAudio: ParsedAudioPayload? = await Task.detached(priority: .utility) { () -> ParsedAudioPayload? in
                if Self.isBackingAudioForCueSheetInSameFolder(stdURL) {
                    return nil
                }
                let attrs = Self.fileAttributes(at: stdURL)
                guard let (track, artworks) = try? MetadataIO.readTrack(at: stdURL, sourceID: sourceID) else {
                    return nil
                }
                if let minBitrate = sourceFilter.minBitrateKbps, minBitrate > 0, !track.isLossless, track.bitrateKbps > 0, track.bitrateKbps < minBitrate {
                    return nil
                }
                let frontCoverArtwork = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first
                let frontCoverInfo = frontCoverArtwork.flatMap { ArtworkManager.inspectImage($0.data) }
                return ParsedAudioPayload(
                    track: track,
                    fileSize: attrs?.fileSize,
                    dateModified: attrs?.dateModified,
                    frontCover: frontCoverArtwork,
                    frontCoverInfo: frontCoverInfo
                )
            }.value

            if let hook = onBeforeFileWatchPublishForTesting {
                await hook()
            }
            guard let parsedAudio,
                  isStillBoundLibrary(),
                  sources.contains(where: { $0.id == sourceID }),
                  beginWriteOperation() else { return }
            defer { endWriteOperation() }

            let existingAtPath = (try? await db.fetchTracks(filePath: stdURL.path)) ?? []
            guard isStillBoundLibrary() else { return }
            if existingAtPath.contains(where: { $0.cueSheetPath != nil }) {
                return
            }

            if let existing = existingAtPath.first(where: { $0.cueSheetPath == nil }),
               !existing.hasLegacyMetadataGuard,
               let expectedSize = parsedAudio.fileSize,
               let expectedMod = parsedAudio.dateModified,
               existing.fileSize == expectedSize,
               abs(existing.dateModified.timeIntervalSince(expectedMod)) < 1.0 {
                if existing.isOffline {
                    var restored = existing
                    restored.isOffline = false
                    do {
                        try await db.upsertTrack(restored)
                    } catch {
                        return
                    }
                    guard isStillBoundLibrary() else { return }
                    let stats = try? await db.fetchLibraryStats()
                    guard isStillBoundLibrary() else { return }
                    applyUpsertedTracks([restored], refreshedStats: stats)
                }
                return
            }

            var t = parsedAudio.track
            if let info = parsedAudio.frontCoverInfo {
                t.artworkHash = info.sha256
                t.artworkWidth = info.width
                t.artworkHeight = info.height
                t.hasFrontCover = true
            }
            let existingTrack = existingAtPath.first(where: { $0.cueSheetPath == nil })
            if let existing = existingTrack {
                Self.preserveDBMetadata(from: existing, into: &t, readOnlyMode: readOnlyMode)
            }
            let shouldSaveDiskArtwork =
                !t.userEditedFields.contains(TrackMetadataField.artwork.rawValue) &&
                !(t.hasLegacyMetadataGuard && !(existingTrack?.artworkHash?.isEmpty ?? true) && existingTrack?.artworkHash != parsedAudio.frontCoverInfo?.sha256)
            if shouldSaveDiskArtwork,
               let front = parsedAudio.frontCover,
               let info = parsedAudio.frontCoverInfo {
                try? await db.saveArtwork(hash: info.sha256, mimeType: info.mimeType, width: info.width, height: info.height, data: front.data)
                guard isStillBoundLibrary() else { return }
            }
            do {
                try await db.upsertTrack(t)
            } catch {
                return
            }
            guard isStillBoundLibrary() else { return }
            if spotlightEnabled {
                try? await spotlight.indexTracks([t])
            }
            guard isStillBoundLibrary() else { return }
            let stats = try? await db.fetchLibraryStats()
            guard isStillBoundLibrary() else { return }
            applyUpsertedTracks([t], refreshedStats: stats)

        case .removed(let url, let sourceID):
            if let source = sources.first(where: { $0.id == sourceID }), FolderWatcher.isSourceOnline(source) {
                guard beginWriteOperation() else { return }
                defer { endWriteOperation() }
                let existingTracks = (try? await db.fetchTracks(filePath: url.path)) ?? []
                guard isStillBoundLibrary(), !existingTracks.isEmpty else { return }
                let marked = existingTracks.map { tr -> Track in
                    var copy = tr
                    copy.isOffline = true
                    return copy
                }
                do {
                    try await db.upsertTracks(marked)
                } catch {
                    return
                }
                guard isStillBoundLibrary() else { return }
                let stats = try? await db.fetchLibraryStats()
                guard isStillBoundLibrary() else { return }
                applyUpsertedTracks(marked, refreshedStats: stats)
            }

        case .renamed(let oldURL, let newURL, let sourceID):
            guard sources.contains(where: { $0.id == sourceID }) else { return }
            guard beginWriteOperation() else { return }
            defer { endWriteOperation() }
            let existingTracks = (try? await db.fetchTracks(filePath: oldURL.path)) ?? []
            guard isStillBoundLibrary(), !existingTracks.isEmpty else { return }
            let updated = existingTracks.map { tr -> Track in
                var copy = tr
                copy.filePath = newURL.path
                copy.isOffline = false
                return copy
            }
            do {
                try await db.upsertTracks(updated)
            } catch {
                return
            }
            guard isStillBoundLibrary() else { return }
            let stats = try? await db.fetchLibraryStats()
            guard isStillBoundLibrary() else { return }
            applyUpsertedTracks(updated, refreshedStats: stats)

        case .directoryRenamed(let oldURL, let newURL, let sourceID):
            guard sources.contains(where: { $0.id == sourceID }) else { return }
            guard beginWriteOperation() else { return }
            defer { endWriteOperation() }
            let updatedCount = (try? await db.updateTrackPathsForDirectoryRename(
                sourceID: sourceID,
                oldPrefix: oldURL.path,
                newPrefix: newURL.path
            )) ?? 0
            guard isStillBoundLibrary(), updatedCount > 0 else { return }
            let oldDir = oldURL.standardizedFileURL.path
            let newDir = newURL.standardizedFileURL.path
            let prefix = oldDir.hasSuffix("/") ? oldDir : oldDir + "/"
            var patched: [Track] = []
            for tr in allTracks where tr.sourceID == sourceID {
                if tr.filePath == oldDir || tr.filePath.hasPrefix(prefix) {
                    var copy = tr
                    if copy.filePath == oldDir {
                        copy.filePath = newDir
                    } else {
                        copy.filePath = newDir + String(copy.filePath.dropFirst(oldDir.count))
                    }
                    if let cue = copy.cueSheetPath, cue.hasPrefix(prefix) {
                        copy.cueSheetPath = newDir + String(cue.dropFirst(oldDir.count))
                    }
                    patched.append(copy)
                }
            }
            if !patched.isEmpty {
                let stats = try? await db.fetchLibraryStats()
                guard isStillBoundLibrary() else { return }
                applyUpsertedTracks(patched, refreshedStats: stats)
            } else {
                await reloadTracksFromDatabase()
            }

        case .directoryRemoved(let url, let sourceID):
            if let source = sources.first(where: { $0.id == sourceID }), FolderWatcher.isSourceOnline(source) {
                guard beginWriteOperation() else { return }
                defer { endWriteOperation() }
                let markedCount = (try? await db.markDirectoryOffline(
                    sourceID: sourceID,
                    dirPrefix: url.path
                )) ?? 0
                guard isStillBoundLibrary(), markedCount > 0 else { return }
                let dir = url.standardizedFileURL.path
                let prefix = dir.hasSuffix("/") ? dir : dir + "/"
                let patched: [Track] = allTracks.compactMap { tr in
                    guard tr.sourceID == sourceID, !tr.isOffline,
                          tr.filePath == dir || tr.filePath.hasPrefix(prefix) else {
                        return nil
                    }
                    var copy = tr
                    copy.isOffline = true
                    return copy
                }
                if !patched.isEmpty {
                    let stats = try? await db.fetchLibraryStats()
                    guard isStillBoundLibrary() else { return }
                    applyUpsertedTracks(patched, refreshedStats: stats)
                } else {
                    await reloadTracksFromDatabase()
                }
            }

        case .rescanRequired(_, let sourceID):
            if !isScanning, isStillBoundLibrary(), let source = sources.first(where: { $0.id == sourceID }) {
                await scanSource(source)
            }

        case .volumeUnmounted(let volumeUUID, let mountPath):
            guard beginWriteOperation() else { return }
            defer { endWriteOperation() }
            for s in sources where s.volumeUUID == volumeUUID || Self.path(s.rootPath, isWithinMount: mountPath) {
                guard isStillBoundLibrary() else { return }
                try? await db.markSourceOffline(sourceID: s.id, isOffline: true)
            }
            guard isStillBoundLibrary() else { return }
            self.sources = (try? await db.fetchSources()) ?? self.sources
            guard isStillBoundLibrary() else { return }
            await reloadTracksFromDatabase()
            guard isStillBoundLibrary() else { return }
            showToast("Drive Disconnected", detail: "\(URL(fileURLWithPath: mountPath).lastPathComponent) tracks marked offline (not deleted)")

        case .volumeMounted(let volumeUUID, let mountPath):
            guard beginWriteOperation() else { return }
            defer { endWriteOperation() }
            for s in sources where s.volumeUUID == volumeUUID || Self.path(s.rootPath, isWithinMount: mountPath) {
                guard isStillBoundLibrary() else { return }
                try? await db.markSourceOffline(sourceID: s.id, isOffline: false)
                guard isStillBoundLibrary() else { return }
                try? folderWatcher.startWatching(source: s)
            }
            guard isStillBoundLibrary() else { return }
            self.sources = (try? await db.fetchSources()) ?? self.sources
            guard isStillBoundLibrary() else { return }
            await reloadTracksFromDatabase()
            guard isStillBoundLibrary() else { return }
            showToast("Drive Reconnected", detail: "\(URL(fileURLWithPath: mountPath).lastPathComponent) tracks restored online")
        }
    }

    // MARK: - Tag Writing, Snapshots & Undo

    /// True when the user is still in default read-only mode and has not yet answered the one-time
    /// first-edit policy prompt.
    public var shouldPromptForFirstTagEdit: Bool {
        let effectivePrefs = primaryState?.preferences ?? preferences
        return effectivePrefs.tagWritePolicy == .neverModifyFiles
            && !effectivePrefs.hasAnsweredFirstTagEditPrompt
    }

    /// Entry point for UI-initiated tag edits (Inspector, Tag Workbench). On the user's first edit in
    /// read-only mode, stages `pendingFirstTagEditPrompt` once so the user chooses between keeping edits
    /// inside SonoKeep or enabling Safe Tag Writing with `.sktagbak` rollback backups.
    @discardableResult
    public func requestTagEditCommit(
        updatedTracks: [Track],
        operationName: String,
        artworksByTrackID: [UUID: [EmbeddedArtwork]] = [:],
        fileMoves: [FileMoveRecord] = [],
        onComplete: (@MainActor (Bool) -> Void)? = nil
    ) async -> TagEditCommitOutcome {
        guard !updatedTracks.isEmpty else {
            onComplete?(false)
            return .committed(false)
        }
        let rootState = primaryState ?? self
        guard !rootState.isSwitchingLibrary else {
            onComplete?(false)
            return .committed(false)
        }
        if shouldPromptForFirstTagEdit {
            // L6: Do not clobber an already-pending first-edit prompt or orphan its completion handler.
            if pendingFirstTagEditPrompt != nil {
                onComplete?(false)
                return .committed(false)
            }
            pendingFirstTagEditCompletion = onComplete
            pendingFirstTagEditPrompt = PendingFirstTagEditPrompt(
                updatedTracks: updatedTracks,
                operationName: operationName,
                artworksByTrackID: artworksByTrackID,
                fileMoves: fileMoves,
                libraryGeneration: rootState.activeLibraryGeneration
            )
            return .awaitingPolicyChoice
        }
        let ok = await commitTagEdits(
            updatedTracks: updatedTracks,
            operationName: operationName,
            artworksByTrackID: artworksByTrackID,
            fileMoves: fileMoves
        )
        onComplete?(ok)
        return .committed(ok)
    }

    /// Resolves the staged first-edit tag policy prompt, persists the user's choice so it is not asked
    /// again, and commits the staged edit unless cancelled or invalidated by a library switch.
    @discardableResult
    public func resolveFirstTagEditPrompt(choice: FirstTagEditPolicyChoice) async -> Bool {
        guard let pending = pendingFirstTagEditPrompt else { return false }
        let completion = pendingFirstTagEditCompletion
        pendingFirstTagEditPrompt = nil
        pendingFirstTagEditCompletion = nil

        let rootState = primaryState ?? self
        guard pending.libraryGeneration == rootState.activeLibraryGeneration,
              !rootState.isSwitchingLibrary else {
            completion?(false)
            return false
        }

        switch choice {
        case .cancel:
            completion?(false)
            return false
        case .keepInSonoKeepOnly:
            if let primary = primaryState {
                primary.preferences.tagWritePolicy = .neverModifyFiles
                primary.preferences.hasAnsweredFirstTagEditPrompt = true
                primary.savePreferences()
            }
            preferences.tagWritePolicy = .neverModifyFiles
            preferences.hasAnsweredFirstTagEditPrompt = true
            savePreferences()
        case .turnOnSafeTagWriting:
            if let primary = primaryState {
                primary.preferences.tagWritePolicy = .canWriteTags
                primary.preferences.hasAnsweredFirstTagEditPrompt = true
                primary.savePreferences()
            }
            preferences.tagWritePolicy = .canWriteTags
            preferences.hasAnsweredFirstTagEditPrompt = true
            savePreferences()
        }

        let ok = await commitTagEdits(
            updatedTracks: pending.updatedTracks,
            operationName: pending.operationName,
            artworksByTrackID: pending.artworksByTrackID,
            fileMoves: pending.fileMoves
        )
        completion?(ok)
        return ok
    }

    public func commitTagEdits(
        updatedTracks: [Track],
        operationName: String,
        artworksByTrackID: [UUID: [EmbeddedArtwork]] = [:],
        fileMoves: [FileMoveRecord] = []
    ) async -> Bool {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            let result = await primary.commitTagEditsInternal(
                updatedTracks: updatedTracks,
                operationName: operationName,
                artworksByTrackID: artworksByTrackID,
                fileMoves: fileMoves,
                suppressToast: true,
                undoManager: initiatingUndo
            )
            if result.success {
                showToast(operationName, detail: result.detail)
            } else if let err = result.errorMessage {
                showToast("Tag Write Failed", detail: err, isError: true)
            }
            return result.success
        }
        let result = await commitTagEditsInternal(
            updatedTracks: updatedTracks,
            operationName: operationName,
            artworksByTrackID: artworksByTrackID,
            fileMoves: fileMoves,
            suppressToast: false,
            undoManager: initiatingUndo
        )
        return result.success
    }

    /// Applies a confirmed cover candidate to the scoped tracks.
    /// In read-only mode (`tagWritePolicy == .neverModifyFiles`), saves strictly inside SQLite (`artwork_cache` + `tracks.artwork_hash`),
    /// NEVER modifies audio files on disk, invalidates `ArtworkImageCache`, and records an undoable transaction with toast Undo + UndoManager support.
    @discardableResult
    public func applyCoverCandidate(
        _ candidate: CoverMatchCandidate,
        scope: CoverTargetScope,
        embedIntoFiles: Bool? = nil,
        operationName: String? = nil
    ) async -> TagEditTransaction? {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            let result = await primary.applyCoverCandidateInternal(
                candidate,
                scope: scope,
                embedIntoFiles: embedIntoFiles,
                operationName: operationName,
                suppressToast: true,
                undoManager: initiatingUndo
            )
            if let tx = result.transaction {
                showToast(
                    result.toastTitle,
                    detail: result.toastDetail,
                    actionTitle: "Undo",
                    durationSeconds: 6.0
                ) { [weak self] in
                    self?.undoToastTransaction(tx, undoManager: initiatingUndo)
                }
            } else if let err = result.errorMessage {
                showToast("Cover Update Failed", detail: err, isError: true)
            }
            return result.transaction
        }
        let result = await applyCoverCandidateInternal(
            candidate,
            scope: scope,
            embedIntoFiles: embedIntoFiles,
            operationName: operationName,
            suppressToast: false,
            undoManager: initiatingUndo
        )
        return result.transaction
    }

    private func applyCoverCandidateInternal(
        _ candidate: CoverMatchCandidate,
        scope: CoverTargetScope,
        embedIntoFiles: Bool?,
        operationName: String?,
        suppressToast: Bool,
        undoManager: UndoManager?
    ) async -> (transaction: TagEditTransaction?, toastTitle: String, toastDetail: String, errorMessage: String?) {
        let targetIDs = CoverTargetResolver.resolveTrackIDs(for: scope, in: allTracks)
        guard !targetIDs.isEmpty else {
            let err = "No matching tracks found for this cover."
            if !suppressToast {
                showToast("Cover Update Failed", detail: err, isError: true)
            }
            return (nil, "", "", err)
        }
        guard let info = ArtworkManager.inspectImage(candidate.imageData) else {
            let err = "Selected cover is not a valid image."
            if !suppressToast {
                showToast("Cover Update Failed", detail: err, isError: true)
            }
            return (nil, "", "", err)
        }

        // Security invariant: never touch audio files on disk while in read-only mode.
        let shouldEmbedOnDisk = (preferences.tagWritePolicy == .canWriteTags) && (embedIntoFiles ?? true)

        do {
            try await database.saveArtwork(
                hash: info.sha256,
                mimeType: info.mimeType,
                width: info.width,
                height: info.height,
                data: candidate.imageData
            )
        } catch {
            let err = "Failed to save cover in SonoKeep cache: \(error.localizedDescription)"
            if !suppressToast {
                showToast("Cover Update Failed", detail: err, isError: true)
            }
            return (nil, "", "", err)
        }

        let embeddedArt = EmbeddedArtwork(
            kind: .frontCover,
            mimeType: info.mimeType,
            width: info.width,
            height: info.height,
            data: candidate.imageData
        )
        var updatedTracks: [Track] = []
        var artworksByTrackID: [UUID: [EmbeddedArtwork]] = [:]
        updatedTracks.reserveCapacity(targetIDs.count)

        let resolvedTargets = await resolveFullTracks(ids: targetIDs)
        let targetsByID = Dictionary(
            resolvedTargets.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for tid in targetIDs {
            guard var track = targetsByID[tid] else { continue }
            track.artworkHash = info.sha256
            track.artworkWidth = info.width
            track.artworkHeight = info.height
            track.hasFrontCover = true
            if !shouldEmbedOnDisk {
                track.userEditedFields.insert(TrackMetadataField.artwork.rawValue)
            }
            updatedTracks.append(track)
            artworksByTrackID[tid] = [embeddedArt]
        }

        guard !updatedTracks.isEmpty else {
            return (nil, "", "", "No target tracks available.")
        }

        let resolvedOpName = operationName ?? "Set Cover Art (\(updatedTracks.count))"
        let commit = await commitTagEditsInternal(
            updatedTracks: updatedTracks,
            operationName: resolvedOpName,
            artworksByTrackID: artworksByTrackID,
            fileMoves: [],
            forceLibraryOnly: !shouldEmbedOnDisk,
            suppressToast: true,
            undoManager: undoManager
        )
        guard commit.success, let tx = commit.transaction else {
            if !suppressToast, let err = commit.errorMessage {
                showToast("Cover Update Failed", detail: err, isError: true)
            }
            return (nil, "", "", commit.errorMessage)
        }

        let toastTitle = shouldEmbedOnDisk ? "Cover Embedded" : "Cover Updated"
        let toastDetail = shouldEmbedOnDisk
            ? "Updated \(updatedTracks.count) \(updatedTracks.count == 1 ? "track" : "tracks")"
            : CoverArtWorkflowNotice.readOnlySaved

        if !suppressToast {
            showToast(
                toastTitle,
                detail: toastDetail,
                actionTitle: "Undo",
                durationSeconds: 6.0
            ) { [weak self] in
                self?.undoToastTransaction(tx, undoManager: undoManager)
            }
        }
        return (tx, toastTitle, toastDetail, nil)
    }

    private func commitTagEditsInternal(
        updatedTracks: [Track],
        operationName: String,
        artworksByTrackID: [UUID: [EmbeddedArtwork]],
        fileMoves: [FileMoveRecord],
        forceLibraryOnly: Bool = false,
        suppressToast: Bool,
        undoManager: UndoManager?
    ) async -> (success: Bool, detail: String, errorMessage: String?, transaction: TagEditTransaction?) {
        guard !updatedTracks.isEmpty else { return (false, "", nil, nil) }
        guard beginWriteOperation() else {
            return (false, "", "Cannot write tags while switching libraries.", nil)
        }
        let startLibraryGen = self.activeLibraryGeneration
        defer { endWriteOperation() }

        let txID = UUID()
        var snapshots: [TagSnapshot] = []
        let policy: TagWritePolicy = forceLibraryOnly ? .neverModifyFiles : preferences.tagWritePolicy

        // H1: Resolve previous tracks via `resolveFullTracks(ids:includeBlobs:)` before creating snapshots or writing tags
        // so virtualized (>10,000 tracks) libraries where `tracksByID` is empty still capture complete undo
        // snapshots and preserve DB-only metadata (playCount, rating, isLoved, dateAdded, DR14, waveformPeaks).
        let resolvedPreviousTracks = await resolveFullTracks(ids: updatedTracks.map(\.id), includeBlobs: true)
        let previousTracksByID: [UUID: Track] = Dictionary(
            resolvedPreviousTracks.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Track artwork hashes touched by this commit so ArtworkImageCache invalidates cleanly.
        var artworkDidChange = false
        var affectedArtworkHashes: Set<String> = []
        for updated in updatedTracks {
            let prev = previousTracksByID[updated.id]
            if prev?.artworkHash != updated.artworkHash || prev?.hasFrontCover != updated.hasFrontCover {
                artworkDidChange = true
                if let oldHash = prev?.artworkHash, !oldHash.isEmpty {
                    affectedArtworkHashes.insert(oldHash)
                }
                if let newHash = updated.artworkHash, !newHash.isEmpty {
                    affectedArtworkHashes.insert(newHash)
                }
            }
        }

        // CUE sub-tracks share one backing audio file on disk; always keep their edits library-only.
        let diskEligibleTracks = updatedTracks.filter { $0.cueSheetPath == nil && $0.cueTrackNumber == nil }
        let cueLibraryOnlyTracks = updatedTracks.filter { $0.cueSheetPath != nil || $0.cueTrackNumber != nil }
        let modifiedDisk = (policy == .canWriteTags && !diskEligibleTracks.isEmpty) || !fileMoves.isEmpty
        var writtenDiskTrackIDs = Set<UUID>()

        if policy == .canWriteTags && !diskEligibleTracks.isEmpty {
            let writer = safeTagWriter
            let id3Version = Self.resolvedID3Version(from: preferences.id3WriteVersion)
            for track in diskEligibleTracks {
                folderWatcher.suppressPath(track.filePath, duration: 5.0)
            }
            for move in fileMoves {
                folderWatcher.suppressPath(move.sourcePath, duration: 5.0)
                folderWatcher.suppressPath(move.destinationPath, duration: 5.0)
            }

            // Pre-batch undo persistence: persist the transaction record BEFORE the batch write loop starts
            // so a crash mid-batch leaves a recoverable undo record in both SQLite and the snapshot manifest.
            let preBatchSnapshots: [TagSnapshot] = diskEligibleTracks.compactMap { updated in
                guard let prev = previousTracksByID[updated.id] else { return nil }
                return TagSnapshot(
                    transactionID: txID,
                    trackID: updated.id,
                    filePath: updated.filePath,
                    operationName: operationName,
                    previousTrack: prev
                )
            }
            let preBatchTransaction = TagEditTransaction(
                id: txID,
                operationName: operationName,
                snapshots: preBatchSnapshots,
                fileMoves: fileMoves,
                isRestored: false,
                writePolicyAtCommit: policy,
                modifiedFilesOnDisk: modifiedDisk
            )
            try? await database.saveTagTransaction(preBatchTransaction)

            do {
                let tx = try await Task.detached(priority: .userInitiated) {
                    try writer.writeTracks(
                        diskEligibleTracks,
                        artworksByTrackID: artworksByTrackID,
                        policy: policy,
                        operationName: operationName,
                        transactionID: txID,
                        id3Version: id3Version
                    )
                }.value
                // H6: Never commit stale write results into a newly switched library!
                guard self.activeLibraryGeneration == startLibraryGen else {
                    return (false, "", "Library changed while tag write was in progress.", nil)
                }
                writtenDiskTrackIDs = Set(tx.snapshots.map(\.trackID))
                snapshots = tx.snapshots.map { snap in
                    guard let existing = previousTracksByID[snap.trackID] else { return snap }
                    var enrichedSnap = snap
                    var prev = snap.previousTrack
                    prev.preserveUnrelatedLibraryOverrides(
                        from: existing,
                        clearedOnDiskFields: [],
                        preserveContentSHA256: true
                    )
                    enrichedSnap.previousTrack = prev
                    return enrichedSnap
                }
            } catch {
                guard self.activeLibraryGeneration == startLibraryGen else {
                    return (false, "", error.localizedDescription, nil)
                }
                if let diskTx = writer.loadPersistedTransaction(id: txID) {
                    if diskTx.isRestored {
                        try? await database.markTagTransactionRestored(id: txID)
                    } else if !diskTx.snapshots.isEmpty {
                        try? await database.saveTagTransaction(diskTx)
                    }
                }
                if !suppressToast {
                    showToast("Tag Write Failed", detail: error.localizedDescription, isError: true)
                }
                return (false, "", error.localizedDescription, nil)
            }
            for updated in cueLibraryOnlyTracks {
                if let prev = previousTracksByID[updated.id] {
                    snapshots.append(TagSnapshot(
                        transactionID: txID,
                        trackID: updated.id,
                        filePath: updated.filePath,
                        operationName: "\(operationName) (CUE Library Only)",
                        previousTrack: prev
                    ))
                }
            }
        } else {
            // Library-only metadata update with snapshot (non-destructive mode or CUE sub-tracks)
            for updated in updatedTracks {
                if let prev = previousTracksByID[updated.id] {
                    let suffix = (updated.cueSheetPath != nil || updated.cueTrackNumber != nil)
                        ? "CUE Library Only"
                        : "Library Only"
                    snapshots.append(TagSnapshot(
                        transactionID: txID,
                        trackID: updated.id,
                        filePath: updated.filePath,
                        operationName: "\(operationName) (\(suffix))",
                        previousTrack: prev
                    ))
                }
            }
        }

        // Update `userEditedFields` & `hasLegacyMetadataGuard` cleanly per track:
        // - Tracks written to disk in Safe Tag Writing mode clear written fields and `hasLegacyMetadataGuard`
        //   (preserving `"artwork"` only if artwork was not embedded in this write).
        // - Library-only edits (read-only mode, CUE sub-tracks, or unwritten tracks) record exact changed fields
        //   into `userEditedFields` so rescans and folder-watcher events preserve them.
        let finalTracks: [Track] = updatedTracks.map { rawUpdated in
            var track = rawUpdated
            let prev = previousTracksByID[track.id]
            if writtenDiskTrackIDs.contains(track.id) {
                var remainingEdited = (prev?.userEditedFields ?? []).union(track.userEditedFields)
                remainingEdited.subtract(TrackMetadataField.nonArtworkRawValues)
                if artworksByTrackID[track.id] != nil {
                    remainingEdited.remove(TrackMetadataField.artwork.rawValue)
                }
                track.userEditedFields = remainingEdited
                track.hasLegacyMetadataGuard = false
                // Invalidate cached whole-file sync hash because file bytes changed on disk
                track.contentSHA256 = nil
            } else {
                var edited = (prev?.userEditedFields ?? []).union(track.userEditedFields)
                if let prev {
                    edited.formUnion(Track.diffEditableFields(from: prev, to: track))
                    track.hasLegacyMetadataGuard = prev.hasLegacyMetadataGuard
                }
                if artworksByTrackID[track.id] != nil {
                    edited.insert(TrackMetadataField.artwork.rawValue)
                }
                track.userEditedFields = edited
            }
            return track
        }
        let finalTracksByID = Dictionary(finalTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let transaction = TagEditTransaction(
            id: txID,
            operationName: operationName,
            snapshots: snapshots,
            fileMoves: fileMoves,
            writePolicyAtCommit: policy,
            modifiedFilesOnDisk: modifiedDisk
        )
        // H6: Final library-generation check before touching the active database
        guard self.activeLibraryGeneration == startLibraryGen else {
            return (false, "", "Library changed before tag write could be recorded.", nil)
        }
        do {
            try await database.upsertTracks(finalTracks)
            try await database.saveTagTransaction(transaction, updatedTracksByID: finalTracksByID)
            if modifiedDisk {
                try? safeTagWriter.persistTransactionManifest(transaction)
            }
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(finalTracks)
            }
            if artworkDidChange {
                artworkCache.invalidate(hashes: affectedArtworkHashes)
                for updated in finalTracks {
                    if let hash = updated.artworkHash, !hash.isEmpty,
                       let arts = artworksByTrackID[updated.id],
                       let front = arts.first(where: { $0.kind == .frontCover }) ?? arts.first {
                        artworkCache.store(hash: hash, data: front.data)
                    }
                }
                artworkCacheRevision &+= 1
            }
            self.tagTransactions = try await database.fetchTagTransactions(limit: 100)
            if finalTracks.count <= 500 {
                let stats = try? await database.fetchLibraryStats()
                applyUpsertedTracks(finalTracks, refreshedStats: stats)
            } else {
                await reloadTracksFromDatabase()
            }
            if artworkDidChange,
               let currentID = currentTrack?.id,
               finalTracks.contains(where: { $0.id == currentID }) {
                updateExternalNowPlaying()
            }
            if let undoManager {
                registerTagCommitUndo(
                    transaction: transaction,
                    redoTracks: finalTracks,
                    operationName: operationName,
                    artworksByTrackID: artworksByTrackID,
                    forceLibraryOnly: forceLibraryOnly,
                    on: undoManager
                )
            }
            let detail: String
            if !cueLibraryOnlyTracks.isEmpty && diskEligibleTracks.isEmpty {
                detail = "Updated \(finalTracks.count) CUE track(s) in library only"
            } else {
                detail = "Updated \(finalTracks.count) track(s) (undo snapshot saved)"
            }
            if !suppressToast {
                showToast(operationName, detail: detail)
            }
            return (true, detail, nil, transaction)
        } catch {
            if !suppressToast {
                showToast("Save Failed", detail: error.localizedDescription, isError: true)
            }
            return (false, "", error.localizedDescription, nil)
        }
    }

    /// M8: Routes toast Undo actions through the active `UndoManager` when the transaction is at the top of
    /// its undo stack so Edit ▸ Undo / Redo and the toast Undo button stay 100% synchronized.
    public func undoToastTransaction(
        _ transaction: TagEditTransaction,
        undoManager preferredUndoManager: UndoManager? = nil,
        afterRestore: (@MainActor () -> Void)? = nil
    ) {
        if let primary = primaryState {
            primary.undoToastTransaction(
                transaction,
                undoManager: preferredUndoManager ?? self.undoManager,
                afterRestore: afterRestore
            )
            return
        }
        if let latest = tagTransactions.first(where: { $0.id == transaction.id }), latest.isRestored {
            return
        }
        let activeUndo = preferredUndoManager ?? self.undoManager
        if let activeUndo,
           activeUndo.canUndo,
           undoTransactionStackByManager[ObjectIdentifier(activeUndo)]?.last == transaction.id
        {
            if let afterRestore {
                pendingAfterRestoreCallbacks[transaction.id] = afterRestore
            }
            activeUndo.undo()
            return
        }
        Task { @MainActor in
            let ok = await self.restoreTagTransaction(transaction)
            if ok {
                afterRestore?()
            }
        }
    }

    private func registerTagCommitUndo(
        transaction: TagEditTransaction,
        redoTracks: [Track],
        operationName: String,
        artworksByTrackID: [UUID: [EmbeddedArtwork]],
        forceLibraryOnly: Bool = false,
        on undoManager: UndoManager
    ) {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        let managerKey = ObjectIdentifier(undoManager)
        undoTransactionStackByManager[managerKey, default: []].append(transaction.id)

        undoManager.registerUndo(withTarget: self) { target in
            guard target.activeLibraryGeneration == expectedLibraryGen else { return }
            if var stack = target.undoTransactionStackByManager[managerKey], stack.last == transaction.id {
                stack.removeLast()
                target.undoTransactionStackByManager[managerKey] = stack
            }
            // M8: Check read-only disk refusal BEFORE registering Redo so a refused undo
            // never puts a bogus Redo item on the Edit menu.
            let requiresDiskRestore = transaction.modifiedFilesOnDisk || !transaction.fileMoves.isEmpty
            if requiresDiskRestore && target.preferences.tagWritePolicy == .neverModifyFiles {
                target.pendingAfterRestoreCallbacks.removeValue(forKey: transaction.id)
                target.showToast(
                    "Library Only Mode",
                    detail: "Turn on Safe Tag Writing in Settings ▸ General.",
                    isError: true
                )
                return
            }

            target.registerTagCommitRedo(
                transaction: transaction,
                redoTracks: redoTracks,
                operationName: operationName,
                artworksByTrackID: artworksByTrackID,
                forceLibraryOnly: forceLibraryOnly,
                on: undoManager
            )
            Task { @MainActor in
                let ok = await target.restoreTagTransaction(transaction)
                let afterRestore = target.pendingAfterRestoreCallbacks.removeValue(forKey: transaction.id)
                if ok {
                    afterRestore?()
                } else {
                    undoManager.removeAllActions(withTarget: target)
                    target.undoTransactionStackByManager.removeValue(forKey: managerKey)
                }
            }
        }
        undoManager.setActionName(operationName)
    }

    private func registerTagCommitRedo(
        transaction: TagEditTransaction,
        redoTracks: [Track],
        operationName: String,
        artworksByTrackID: [UUID: [EmbeddedArtwork]],
        forceLibraryOnly: Bool = false,
        on undoManager: UndoManager
    ) {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        undoManager.registerUndo(withTarget: self) { target in
            guard target.activeLibraryGeneration == expectedLibraryGen else { return }
            let managerKey = ObjectIdentifier(undoManager)
            let requiresDiskWrite = !forceLibraryOnly && transaction.modifiedFilesOnDisk
            if requiresDiskWrite && target.preferences.tagWritePolicy == .neverModifyFiles {
                target.showToast(
                    "Library Only Mode",
                    detail: "Turn on Safe Tag Writing in Settings ▸ General.",
                    isError: true
                )
                return
            }

            target.registerTagCommitUndo(
                transaction: transaction,
                redoTracks: redoTracks,
                operationName: operationName,
                artworksByTrackID: artworksByTrackID,
                forceLibraryOnly: forceLibraryOnly,
                on: undoManager
            )
            Task { @MainActor in
                let result = await target.commitTagEditsInternal(
                    updatedTracks: redoTracks,
                    operationName: operationName,
                    artworksByTrackID: artworksByTrackID,
                    fileMoves: [],
                    forceLibraryOnly: forceLibraryOnly,
                    suppressToast: false,
                    undoManager: nil
                )
                if !result.success {
                    undoManager.removeAllActions(withTarget: target)
                    target.undoTransactionStackByManager.removeValue(forKey: managerKey)
                }
            }
        }
        undoManager.setActionName(operationName)
    }

    @discardableResult
    public func restoreTagTransaction(_ transaction: TagEditTransaction) async -> Bool {
        if let primary = primaryState {
            return await primary.restoreTagTransaction(transaction)
        }
        guard beginWriteOperation() else {
            showToast("Library Switch In Progress", detail: "Retry Undo after library switch finishes.", isError: true)
            return false
        }
        let startLibraryGen = self.activeLibraryGeneration
        defer { endWriteOperation() }

        do {
            let previousByID = Dictionary(transaction.snapshots.map { ($0.trackID, $0.previousTrack) }, uniquingKeysWith: { first, _ in first })
            let resolvedCurrentTracks = await resolveFullTracks(ids: transaction.snapshots.map(\.trackID), includeBlobs: true)
            guard self.activeLibraryGeneration == startLibraryGen else { return false }
            let currentTracksByID = Dictionary(
                resolvedCurrentTracks.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let snapshotUpdatedByID = (try? await database.fetchSnapshotUpdatedTracks(transactionID: transaction.id)) ?? [:]
            guard self.activeLibraryGeneration == startLibraryGen else { return false }
            let requiresDiskRestore = transaction.modifiedFilesOnDisk || !transaction.fileMoves.isEmpty
            let restored: [Track]

            if !requiresDiskRestore {
                // Transaction never touched audio files on disk -> safe DB-only restore under any policy.
                // M3: Preserve earlier library-only edits & legacy guard when undoing a pre-v5 snapshot or
                // one of multiple sequential edits on the same track.
                restored = transaction.snapshots.map { snap in
                    var target = snap.previousTrack
                    if let current = currentTracksByID[snap.trackID] {
                        let comparisonTarget = snapshotUpdatedByID[snap.trackID] ?? current
                        let revertedFields = Track.diffEditableFields(from: snap.previousTrack, to: comparisonTarget)
                        target.userEditedFields = current.userEditedFields
                            .subtracting(revertedFields)
                            .union(snap.previousTrack.userEditedFields)
                        target.hasLegacyMetadataGuard = snap.previousTrack.hasLegacyMetadataGuard || current.hasLegacyMetadataGuard
                    }
                    return target
                }
            } else if preferences.tagWritePolicy == .neverModifyFiles {
                showToast(
                    "Library Only Mode",
                    detail: "Turn on Safe Tag Writing in Settings ▸ General.",
                    isError: true
                )
                return false
            } else {
                for snap in transaction.snapshots {
                    folderWatcher.suppressPath(snap.filePath, duration: 5.0)
                }
                for move in transaction.fileMoves {
                    folderWatcher.suppressPath(move.sourcePath, duration: 5.0)
                    folderWatcher.suppressPath(move.destinationPath, duration: 5.0)
                }
                let writer = safeTagWriter
                let policy = preferences.tagWritePolicy
                let diskRestored = try await Task.detached(priority: .userInitiated) {
                    try writer.restoreTransaction(transaction, policy: policy)
                }.value
                guard self.activeLibraryGeneration == startLibraryGen else { return false }
                // H4: Preserve ALL DB-only metadata AND unrelated library-only overrides, while invalidating whole-file sync hash
                restored = diskRestored.map { diskTrack in
                    guard let snap = previousByID[diskTrack.id] else { return diskTrack }
                    var merged = diskTrack
                    merged.preserveUnrelatedLibraryOverrides(
                        from: snap,
                        clearedOnDiskFields: [],
                        preserveContentSHA256: false
                    )
                    return merged
                }
            }

            guard self.activeLibraryGeneration == startLibraryGen else { return false }

            var artworkDidChange = false
            var affectedArtworkHashes: Set<String> = []
            for track in restored {
                let current = currentTracksByID[track.id]
                if current?.artworkHash != track.artworkHash || current?.hasFrontCover != track.hasFrontCover {
                    artworkDidChange = true
                    if let curHash = current?.artworkHash, !curHash.isEmpty {
                        affectedArtworkHashes.insert(curHash)
                    }
                    if let oldHash = track.artworkHash, !oldHash.isEmpty {
                        affectedArtworkHashes.insert(oldHash)
                    }
                }
            }

            try await database.upsertTracks(restored)
            try await database.markTagTransactionRestored(id: transaction.id)
            safeTagWriter.markTransactionRestored(transaction.id)
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(restored)
            }
            if artworkDidChange {
                artworkCache.invalidate(hashes: affectedArtworkHashes)
                artworkCacheRevision &+= 1
            }
            self.tagTransactions = try await database.fetchTagTransactions(limit: 100)
            if restored.count <= 500 {
                let stats = try? await database.fetchLibraryStats()
                applyUpsertedTracks(restored, refreshedStats: stats)
            } else {
                await reloadTracksFromDatabase()
            }
            if artworkDidChange,
               let currentID = currentTrack?.id,
               restored.contains(where: { $0.id == currentID }) {
                updateExternalNowPlaying()
            }
            showToast("Snapshot Restored", detail: "Reverted \"\(transaction.operationName)\" (\(restored.count) tracks)")
            return true
        } catch {
            showToast("Restore Failed", detail: error.localizedDescription, isError: true)
            return false
        }
    }

    /// Explicitly re-reads metadata and artwork from disk for `trackIDs`, clearing library-only
    /// `userEditedFields` overrides and `hasLegacyMetadataGuard` while preserving DB-only stats.
    @discardableResult
    public func resyncTracksFromDisk(_ trackIDs: [UUID]) async -> Bool {
        if let primary = primaryState {
            return await primary.resyncTracksFromDisk(trackIDs)
        }
        guard !trackIDs.isEmpty else { return false }
        let existingTracks = await resolveFullTracks(ids: trackIDs, includeBlobs: true)
        guard !existingTracks.isEmpty else { return false }

        let db = self.database
        let refreshed: [Track] = await Task.detached(priority: .userInitiated) {
            var out: [Track] = []
            let fm = FileManager.default
            var expandedCueCache: [String: (tracks: [Track], latestMod: Date)] = [:]

            for existing in existingTracks {
                // H1: For CUE sub-tracks, re-expand the `.cue` sheet and match the exact `cueTrackNumber`
                // instead of reading the whole backing audio file (which would clobber CUE offsets & titles).
                if let cuePath = existing.cueSheetPath, !cuePath.isEmpty {
                    let cueURL = URL(fileURLWithPath: cuePath).standardizedFileURL
                    let cacheKey = CanonicalPath.key(cueURL.path)
                    let cached: (tracks: [Track], latestMod: Date)?
                    if let hit = expandedCueCache[cacheKey] {
                        cached = hit
                    } else if fm.fileExists(atPath: cueURL.path),
                              let sheet = try? CueSheetEngine.parse(url: cueURL) {
                        let cueDir = cueURL.deletingLastPathComponent()
                        let referencedNames = CueSheetEngine.referencedAudioFiles(in: sheet)
                        let resolvedAudioURLs: [URL] = referencedNames.compactMap { name in
                            let normalized = name.replacingOccurrences(of: "\\", with: "/")
                            let direct = cueDir.appendingPathComponent(normalized).standardizedFileURL
                            if fm.fileExists(atPath: direct.path) { return direct }
                            let fallback = cueDir.appendingPathComponent(URL(fileURLWithPath: normalized).lastPathComponent).standardizedFileURL
                            return fm.fileExists(atPath: fallback.path) ? fallback : nil
                        }
                        if !resolvedAudioURLs.isEmpty {
                            var latestDiskMod = Self.fileAttributes(at: cueURL)?.dateModified ?? .distantPast
                            for audioURL in resolvedAudioURLs {
                                if let attrs = Self.fileAttributes(at: audioURL), attrs.dateModified > latestDiskMod {
                                    latestDiskMod = attrs.dateModified
                                }
                            }
                            let expandTarget = resolvedAudioURLs.count > 1 ? cueDir : resolvedAudioURLs[0]
                            if let expanded = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: expandTarget, sourceID: existing.sourceID) {
                                let entry = (expanded, latestDiskMod)
                                expandedCueCache[cacheKey] = entry
                                cached = entry
                            } else {
                                cached = nil
                            }
                        } else {
                            cached = nil
                        }
                    } else {
                        cached = nil
                    }

                    guard let cueResult = cached,
                          let matched = cueResult.tracks.first(where: { candidate in
                              candidate.cueTrackNumber == existing.cueTrackNumber &&
                              CanonicalPath.key(candidate.filePath) == CanonicalPath.key(existing.filePath)
                          }) ?? cueResult.tracks.first(where: { $0.cueTrackNumber == existing.cueTrackNumber }) else {
                        continue
                    }

                    var diskTrack = matched
                    if cueResult.latestMod > .distantPast {
                        diskTrack.dateModified = cueResult.latestMod
                    }
                    var cleared = existing
                    cleared.userEditedFields = []
                    cleared.hasLegacyMetadataGuard = false
                    Self.preserveDBMetadata(from: cleared, into: &diskTrack, readOnlyMode: false)
                    out.append(diskTrack)
                    continue
                }

                let url = URL(fileURLWithPath: existing.filePath)
                guard fm.fileExists(atPath: url.path),
                      let (rawDiskTrack, artworks) = try? MetadataIO.readTrack(at: url, sourceID: existing.sourceID) else {
                    continue
                }
                var diskTrack = rawDiskTrack
                var cleared = existing
                cleared.userEditedFields = []
                cleared.hasLegacyMetadataGuard = false
                Self.preserveDBMetadata(from: cleared, into: &diskTrack, readOnlyMode: false)
                if let front = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first,
                   let info = ArtworkManager.inspectImage(front.data) {
                    diskTrack.artworkHash = info.sha256
                    diskTrack.artworkWidth = info.width
                    diskTrack.artworkHeight = info.height
                    diskTrack.hasFrontCover = true
                    try? await db.saveArtwork(
                        hash: info.sha256,
                        mimeType: info.mimeType,
                        width: info.width,
                        height: info.height,
                        data: front.data
                    )
                }
                out.append(diskTrack)
            }
            return out
        }.value

        guard !refreshed.isEmpty else { return false }
        var affectedHashes: Set<String> = []
        for old in existingTracks {
            if let h = old.artworkHash, !h.isEmpty { affectedHashes.insert(h) }
        }
        for updated in refreshed {
            if let h = updated.artworkHash, !h.isEmpty { affectedHashes.insert(h) }
        }
        do {
            try await database.upsertTracks(refreshed)
            let stats = try? await database.fetchLibraryStats()
            applyUpsertedTracks(refreshed, refreshedStats: stats)
            if !affectedHashes.isEmpty {
                artworkCache.invalidate(hashes: affectedHashes)
            }
            artworkCacheRevision &+= 1
            return true
        } catch {
            return false
        }
    }

    // MARK: - Playlists & Virtual Tags & Layouts
    public func saveSearchAsSmartPlaylist(name: String) async {
        let parsed = SearchQueryParser.parse(searchQuery)
        let sp = parsed.toSmartPlaylist(name: name)
        try? await database.upsertSmartPlaylist(sp)
        let refreshed = (try? await database.fetchSmartPlaylists()) ?? self.smartPlaylists
        if let primary = primaryState {
            primary.smartPlaylists = refreshed
        }
        self.smartPlaylists = refreshed
        destination = .smartPlaylist(sp.id)
        showToast("Smart Playlist Created", detail: name)
    }

    public func upsertSmartPlaylist(_ playlist: SmartPlaylist) async {
        if let primary = primaryState {
            await primary.upsertSmartPlaylist(playlist)
            return
        }
        try? await database.upsertSmartPlaylist(playlist)
        self.smartPlaylists = (try? await database.fetchSmartPlaylists()) ?? self.smartPlaylists
        recomputeDisplayedTracks()
    }

    public func deleteSmartPlaylist(id: UUID) async {
        if let primary = primaryState {
            await primary.deleteSmartPlaylist(id: id)
            if case .smartPlaylist(let cur) = destination, cur == id { destination = .allTracks }
            return
        }
        try? await database.deleteSmartPlaylist(id: id)
        self.smartPlaylists = (try? await database.fetchSmartPlaylists()) ?? self.smartPlaylists
        if case .smartPlaylist(let cur) = destination, cur == id { destination = .allTracks }
    }

    public func createManualPlaylist(name: String, folderID: UUID? = nil, trackIDs: [UUID] = []) async {
        if let primary = primaryState {
            await primary.createManualPlaylist(name: name, folderID: folderID, trackIDs: trackIDs)
            return
        }
        let p = ManualPlaylist(name: name, folderID: folderID, trackIDs: trackIDs)
        try? await database.upsertManualPlaylist(p)
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        showToast("Playlist Created", detail: name)
    }

    public func reorderManualPlaylistTracks(playlistID: UUID, orderedTrackIDs: [UUID]) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.setManualPlaylistTrackIDs(
                playlistID: playlistID,
                trackIDs: orderedTrackIDs,
                actionName: "Reorder Playlist",
                toastTitle: nil,
                toastDetail: nil,
                undoManager: initiatingUndo
            )
            return
        }
        await setManualPlaylistTrackIDs(
            playlistID: playlistID,
            trackIDs: orderedTrackIDs,
            actionName: "Reorder Playlist",
            toastTitle: nil,
            toastDetail: nil,
            undoManager: initiatingUndo
        )
    }

    private func setManualPlaylistTrackIDs(
        playlistID: UUID,
        trackIDs: [UUID],
        actionName: String,
        toastTitle: String?,
        toastDetail: String?,
        undoManager: UndoManager?
    ) async {
        guard var p = manualPlaylists.first(where: { $0.id == playlistID }) else { return }
        let previousIDs = p.trackIDs
        guard previousIDs != trackIDs else { return }
        p.trackIDs = trackIDs
        p.dateModified = Date()
        do {
            try await database.upsertManualPlaylist(p)
        } catch {
            showToast("Playlist Update Failed", detail: error.localizedDescription, isError: true)
            return
        }
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        recomputeDisplayedTracks()
        if let undoManager {
            registerManualPlaylistUndo(
                playlistID: playlistID,
                previousIDs: previousIDs,
                nextIDs: trackIDs,
                actionName: actionName,
                on: undoManager
            )
        }
        if let toastTitle, let toastDetail {
            showToast(toastTitle, detail: toastDetail)
        }
    }

    private func registerManualPlaylistUndo(
        playlistID: UUID,
        previousIDs: [UUID],
        nextIDs: [UUID],
        actionName: String,
        on undoManager: UndoManager
    ) {
        undoManager.registerUndo(withTarget: self) { target in
            target.registerManualPlaylistUndo(
                playlistID: playlistID,
                previousIDs: nextIDs,
                nextIDs: previousIDs,
                actionName: actionName,
                on: undoManager
            )
            Task { @MainActor in
                await target.setManualPlaylistTrackIDs(
                    playlistID: playlistID,
                    trackIDs: previousIDs,
                    actionName: actionName,
                    toastTitle: nil,
                    toastDetail: nil,
                    undoManager: nil
                )
            }
        }
        undoManager.setActionName(actionName)
    }

    public func importDroppedURLs(
        _ urls: [URL],
        targetPlaylistID: UUID? = nil,
        isMacAppStore: Bool = AppDistribution.isMacAppStore
    ) async {
        if let primary = primaryState {
            await primary.importDroppedURLs(urls, targetPlaylistID: targetPlaylistID, isMacAppStore: isMacAppStore)
            return
        }
        guard !urls.isEmpty else { return }
        let fm = FileManager.default
        var directories: [URL] = []
        var audioFiles: [URL] = []
        var cueFiles: [URL] = []
        var playlistFiles: [URL] = []
        var skippedWMACount = 0

        for rawURL in urls {
            guard rawURL.isFileURL else { continue }
            let url = rawURL.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                directories.append(url)
            } else {
                let ext = url.pathExtension.lowercased()
                if ext == "cue" {
                    cueFiles.append(url)
                } else if ["m3u", "m3u8", "pls", "xspf"].contains(ext) {
                    playlistFiles.append(url)
                } else if AudioFormat.isSupportedInCurrentBuild(fileExtension: ext, isMacAppStore: isMacAppStore) {
                    audioFiles.append(url)
                } else if AudioFormat.isUnsupportedInMacAppStore(fileExtension: ext, isMacAppStore: isMacAppStore) {
                    skippedWMACount += 1
                }
            }
        }

        for dirURL in directories {
            if let existing = sources.first(where: {
                URL(fileURLWithPath: $0.rootPath, isDirectory: true).standardizedFileURL.path == dirURL.path
            }) {
                await scanSource(existing, isMacAppStore: isMacAppStore)
            } else {
                await addSource(url: dirURL, mode: .nonDestructive)
            }
        }

        var newlyImported: [Track] = []
        var resolvedTrackIDs: [UUID] = []
        var cueBackingPaths = Set<String>()

        for cueURL in cueFiles {
            if let sheet = try? CueSheetEngine.parse(url: cueURL) {
                let audioURL = cueURL.deletingLastPathComponent()
                    .appendingPathComponent(sheet.audioFileName)
                    .standardizedFileURL
                guard fm.fileExists(atPath: audioURL.path) else { continue }
                cueBackingPaths.insert(audioURL.path.lowercased())
                let existing = ((try? await database.fetchTracks(filePath: audioURL.path)) ?? [])
                    .filter { $0.cueSheetPath != nil }
                if !existing.isEmpty {
                    resolvedTrackIDs.append(contentsOf: existing.map(\.id))
                } else if let cueTracks = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: audioURL, sourceID: nil) {
                    newlyImported.append(contentsOf: cueTracks)
                    resolvedTrackIDs.append(contentsOf: cueTracks.map(\.id))
                }
            }
        }

        for fileURL in audioFiles {
            if cueBackingPaths.contains(fileURL.path.lowercased()) { continue }
            let existing = (try? await database.fetchTracks(filePath: fileURL.path)) ?? []
            if let match = existing.first {
                resolvedTrackIDs.append(match.id)
                continue
            }
            if let (track, artworks) = try? MetadataIO.readTrack(at: fileURL, sourceID: nil) {
                var t = track
                if let front = artworks.first(where: { $0.kind == .frontCover }) ?? artworks.first,
                   let info = ArtworkManager.inspectImage(front.data) {
                    t.artworkHash = info.sha256
                    t.artworkWidth = info.width
                    t.artworkHeight = info.height
                    t.hasFrontCover = true
                    try? await database.saveArtwork(
                        hash: info.sha256,
                        mimeType: info.mimeType,
                        width: info.width,
                        height: info.height,
                        data: front.data
                    )
                }
                newlyImported.append(t)
                resolvedTrackIDs.append(t.id)
            }
        }

        if !newlyImported.isEmpty {
            try? await database.upsertTracks(newlyImported)
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(newlyImported)
            }
            await reloadTracksFromDatabase()
        }

        if let targetPlaylistID, !resolvedTrackIDs.isEmpty {
            await addTracks(resolvedTrackIDs, toManualPlaylist: targetPlaylistID)
            if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
                let playlistName = manualPlaylists.first(where: { $0.id == targetPlaylistID })?.name ?? "Playlist"
                showToast(
                    "Added to \(playlistName)",
                    detail: "\(resolvedTrackIDs.count) track\(resolvedTrackIDs.count == 1 ? "" : "s"). \(wmaNotice)",
                    durationSeconds: 6.0
                )
            }
        } else if !newlyImported.isEmpty {
            if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
                showToast(
                    "Imported Tracks",
                    detail: "Added \(newlyImported.count) track\(newlyImported.count == 1 ? "" : "s"). \(wmaNotice)",
                    durationSeconds: 6.0
                )
            } else {
                showToast("Imported Tracks", detail: "Added \(newlyImported.count) track\(newlyImported.count == 1 ? "" : "s")")
            }
        } else if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
            showToast("WMA Files Skipped", detail: wmaNotice, durationSeconds: 6.0)
        }

        for plURL in playlistFiles {
            if let imported = try? PlaylistFileIO.importPlaylist(from: plURL) {
                let matchedIDs = await matchTrackIDsForImportedPlaylist(imported)
                await createManualPlaylist(name: imported.name, trackIDs: matchedIDs)
            }
        }
    }

    /// Audit #1: Matches imported playlist entries against `allTracks` or directly against SQLite when virtualized.
    public func matchTrackIDsForImportedPlaylist(_ imported: ImportedPlaylist) async -> [UUID] {
        if !allTracks.isEmpty {
            let byPath = Dictionary(allTracks.map { ($0.filePath.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
            return imported.entries.compactMap { byPath[$0.filePath.lowercased()] }
        }
        let lowerPaths = imported.entries.map { $0.filePath.lowercased() }
        let byPath = (try? await database.fetchTrackIDsByLowercasedPaths(lowerPaths)) ?? [:]
        return imported.entries.compactMap { byPath[$0.filePath.lowercased()] }
    }

    public func addTracks(_ ids: [UUID], toManualPlaylist playlistID: UUID) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.addTracksInternal(ids, toManualPlaylist: playlistID, undoManager: initiatingUndo)
            return
        }
        await addTracksInternal(ids, toManualPlaylist: playlistID, undoManager: initiatingUndo)
    }

    private func addTracksInternal(_ ids: [UUID], toManualPlaylist playlistID: UUID, undoManager: UndoManager?) async {
        guard !ids.isEmpty, let p = manualPlaylists.first(where: { $0.id == playlistID }) else { return }
        var nextIDs = p.trackIDs
        nextIDs.append(contentsOf: ids)
        await setManualPlaylistTrackIDs(
            playlistID: playlistID,
            trackIDs: nextIDs,
            actionName: "Add to \(p.name)",
            toastTitle: "Added to \(p.name)",
            toastDetail: "\(ids.count) track(s)",
            undoManager: undoManager
        )
    }

    public func removeTracks(_ ids: Set<UUID>, fromManualPlaylist playlistID: UUID) async {
        let initiatingUndo = self.undoManager
        if let primary = primaryState {
            await primary.removeTracksInternal(ids, fromManualPlaylist: playlistID, undoManager: initiatingUndo)
            selectedTrackIDs.subtract(ids)
            return
        }
        await removeTracksInternal(ids, fromManualPlaylist: playlistID, undoManager: initiatingUndo)
    }

    private func removeTracksInternal(_ ids: Set<UUID>, fromManualPlaylist playlistID: UUID, undoManager: UndoManager?) async {
        guard !ids.isEmpty, let p = manualPlaylists.first(where: { $0.id == playlistID }) else { return }
        let nextIDs = p.trackIDs.filter { !ids.contains($0) }
        let removedCount = p.trackIDs.count - nextIDs.count
        guard removedCount > 0 else { return }
        await setManualPlaylistTrackIDs(
            playlistID: playlistID,
            trackIDs: nextIDs,
            actionName: "Remove from \(p.name)",
            toastTitle: "Removed from \(p.name)",
            toastDetail: "\(removedCount) track\(removedCount == 1 ? "" : "s")",
            undoManager: undoManager
        )
        selectedTrackIDs.subtract(ids)
    }

    /// Removes tracks from SonoKeep's local database and playlists without deleting or modifying files on disk.
    public func removeTracksFromLibrary(_ ids: Set<UUID>) async {
        if let primary = primaryState {
            await primary.removeTracksFromLibrary(ids)
            return
        }
        guard !ids.isEmpty else { return }
        do {
            try await database.deleteTracks(ids: Array(ids))
        } catch {
            showToast("Remove Failed", detail: error.localizedDescription, isError: true)
            return
        }
        if let currentID = currentTrack?.id, ids.contains(currentID) {
            playbackEngine.stop()
            currentTrack = nil
        }

        // Keep manual playlists clean of removed track IDs
        var playlistsChanged = false
        for playlist in manualPlaylists where playlist.trackIDs.contains(where: { ids.contains($0) }) {
            var updated = playlist
            updated.trackIDs.removeAll { ids.contains($0) }
            updated.dateModified = Date()
            try? await database.upsertManualPlaylist(updated)
            playlistsChanged = true
        }
        if playlistsChanged {
            self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        }

        try? await spotlightIndexer.deleteTracks(ids: Array(ids))
        let stats = try? await database.fetchLibraryStats()
        applyDeletedTrackIDs(ids, refreshedStats: stats)
        reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
        showToast(
            "Tracks Removed",
            detail: "Removed \(ids.count) track\(ids.count == 1 ? "" : "s") from Library (files kept on disk)"
        )
    }

    public func deleteManualPlaylist(id: UUID) async {
        if let primary = primaryState {
            await primary.deleteManualPlaylist(id: id)
            if case .manualPlaylist(let cur) = destination, cur == id { destination = .allTracks }
            return
        }
        try? await database.deleteManualPlaylist(id: id)
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        if case .manualPlaylist(let cur) = destination, cur == id { destination = .allTracks }
    }

    public func createPlaylistFolder(name: String, parentID: UUID? = nil) async {
        if let primary = primaryState {
            await primary.createPlaylistFolder(name: name, parentID: parentID)
            return
        }
        let f = PlaylistFolder(name: name, parentFolderID: parentID, sortOrder: playlistFolders.count)
        try? await database.upsertPlaylistFolder(f)
        self.playlistFolders = (try? await database.fetchPlaylistFolders()) ?? self.playlistFolders
    }

    public func upsertVirtualTag(_ def: VirtualTagDefinition) async {
        if let primary = primaryState {
            await primary.upsertVirtualTag(def)
            return
        }
        try? await database.upsertVirtualTag(def)
        self.virtualTags = (try? await database.fetchVirtualTags()) ?? self.virtualTags
        recomputeDisplayedTracks()
    }

    public func deleteVirtualTag(id: UUID) async {
        if let primary = primaryState {
            await primary.deleteVirtualTag(id: id)
            return
        }
        try? await database.deleteVirtualTag(id: id)
        self.virtualTags = (try? await database.fetchVirtualTags()) ?? self.virtualTags
        recomputeDisplayedTracks()
    }

    // MARK: - Unified Workspace Layouts & Customisation

    func registerCustomisationUndo(
        actionName: String,
        _ handler: @escaping @MainActor (AppState) -> Void
    ) {
        guard let um = undoManager else { return }
        let needsExplicitGroup = !um.groupsByEvent
        if needsExplicitGroup { um.beginUndoGrouping() }
        um.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                handler(target)
            }
        }
        um.setActionName(actionName)
        if needsExplicitGroup { um.endUndoGrouping() }
    }

    public func runGuardingUnsavedInspectorChanges(_ action: @escaping @MainActor () -> Void) {
        if hasUnsavedInspectorChanges {
            if let handler = inspectorUnsavedTransitionHandler {
                handler(action)
            } else {
                pendingInspectorGuardedAction = action
            }
            return
        }
        action()
    }

    public func resolvePendingInspectorGuardedAction(proceed: Bool) {
        let action = pendingInspectorGuardedAction
        pendingInspectorGuardedAction = nil
        if proceed {
            hasUnsavedInspectorChanges = false
            action?()
        }
    }

    public func applyLayout(
        _ layout: WorkspaceLayout,
        persist: Bool = true,
        recordUndo: Bool = true
    ) {
        if persist && layout.id != effectiveActiveLayoutID {
            runGuardingUnsavedInspectorChanges { [weak self] in
                self?.commitApplyLayout(layout, persist: persist, recordUndo: recordUndo)
            }
            return
        }
        commitApplyLayout(layout, persist: persist, recordUndo: recordUndo)
    }

    public func applyBuiltInLayout(
        _ kind: BuiltInLayoutKind,
        persist: Bool = true,
        recordUndo: Bool = true
    ) {
        let target = savedLayouts.first(where: { $0.id == kind.canonicalID || $0.builtInKind == kind })
            ?? WorkspaceLayout.canonicalBuiltIn(for: kind)
        applyLayout(target, persist: persist, recordUndo: recordUndo)
    }

    private func commitApplyLayout(
        _ layout: WorkspaceLayout,
        persist: Bool,
        recordUndo: Bool
    ) {
        if layout.builtInKind == .nowPlaying || layout.presentationMode == .nowPlaying {
            let prevWasNowPlaying = isInNowPlaying
            if recordUndo && !prevWasNowPlaying {
                registerCustomisationUndo(actionName: "Switch Layout") { target in
                    target.exitNowPlaying()
                }
            }
            enterNowPlaying()
            return
        }

        let prevLayout = activeLayout
        let prevWasNowPlaying = isInNowPlaying
        let prevDest = destination
        let prevColBrowser = showColumnBrowser
        let prevRightPanel = rightPanel
        let prevSort = sortSpec

        isInNowPlayingMode = false
        nowPlayingReturnSnapshot = nil

        discardStudioDraft()
        self.activeLayout = layout
        studioCenterOverride = nil
        self.showColumnBrowser = layout.showColumnBrowser
        self.rightPanel = layout.rightPanel
        if let tab = InspectorTab(rawValue: layout.inspectorTabRawValue) {
            self.inspectorTab = tab
        }
        self.sortSpec = TrackSortSpec(field: layout.sortColumnID, ascending: layout.sortAscending)

        switch layout.primaryDestination {
        case .albums:
            destination = .albums
        case .artists:
            destination = .artists
        case .classical:
            destination = .classical
        case .tagWorkbench:
            destination = .tagWorkbench
        case .allTracks:
            if layout.builtInKind == .classic {
                if case .albums = destination { destination = .allTracks }
                if case .tagWorkbench = destination { destination = .allTracks }
            } else if !destination.supportsColumnBrowser {
                destination = .allTracks
            }
        case .preserveCurrent:
            break
        }

        preferences.activeLayoutID = layout.id
        preferences.activeLayoutPreset = layout.builtInKind?.legacyPreset
            ?? (layout.presentationMode == .gallery ? .gallery : .browser)

        if persist && !isSecondaryWindow {
            savePreferences()
        }

        if recordUndo {
            registerCustomisationUndo(actionName: "Switch Layout") { target in
                if prevWasNowPlaying {
                    target.enterNowPlaying()
                } else {
                    target.commitApplyLayout(prevLayout, persist: persist, recordUndo: true)
                    target.destination = prevDest
                    target.showColumnBrowser = prevColBrowser
                    target.rightPanel = prevRightPanel
                    target.sortSpec = prevSort
                }
            }
        }
    }

    public func persistActiveLayoutEdits() {
        // M10: Entering Now Playing (.focus) or restoring session state must never overwrite
        // the user's saved non-Now-Playing layout configuration.
        guard !isRestoringSessionState else { return }
        if isInNowPlaying {
            guard !isSecondaryWindow else { return }
            let nowPlayingPanel = rightPanel
            Task {
                var npLayout = self.savedLayouts.first(where: { $0.id == WorkspaceLayout.nowPlayingID })
                    ?? WorkspaceLayout.canonicalBuiltIn(for: .nowPlaying)
                guard npLayout.rightPanel != nowPlayingPanel else { return }
                npLayout.rightPanel = nowPlayingPanel
                try? await database.upsertSavedLayout(npLayout)
                let fetched = (try? await database.fetchSavedLayouts()) ?? self.savedLayouts
                self.savedLayouts = fetched
            }
            return
        }
        var layout = activeLayout
        layout.showColumnBrowser = showColumnBrowser
        layout.rightPanel = rightPanel
        layout.inspectorTabRawValue = inspectorTab.rawValue
        layout.sortColumnID = sortSpec.field
        layout.sortAscending = sortSpec.ascending
        self.activeLayout = layout
        if let idx = savedLayouts.firstIndex(where: { $0.id == layout.id }) {
            savedLayouts[idx] = layout
        }
        guard !isSecondaryWindow else { return }
        activeLayoutPersistTask?.cancel()
        activeLayoutPersistTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            try? await self.database.upsertSavedLayout(layout)
            guard !Task.isCancelled else { return }
            if let fetched = try? await self.database.fetchSavedLayouts(), !Task.isCancelled {
                self.savedLayouts = fetched
            }
        }
    }

    private func buildSnapshotLayout(named name: String, id: UUID = UUID(), sortOrder: Int = 100) -> WorkspaceLayout {
        var layout = activeLayout
        layout.id = id
        layout.name = name
        layout.builtInKind = nil
        layout.sortOrder = sortOrder
        layout.showSidebar = activeLayout.showSidebar && !isInNowPlaying
        layout.showColumnBrowser = showColumnBrowser
        layout.rightPanel = rightPanel
        layout.inspectorTabRawValue = inspectorTab.rawValue
        layout.sortColumnID = sortSpec.field
        layout.sortAscending = sortSpec.ascending
        switch destination {
        case .albums:
            layout.primaryDestination = .albums
            layout.presentationMode = .gallery
        case .artists:
            layout.primaryDestination = .artists
            layout.presentationMode = .standard
        case .classical:
            layout.primaryDestination = .classical
            layout.presentationMode = .standard
        case .tagWorkbench:
            layout.primaryDestination = .tagWorkbench
            layout.presentationMode = .standard
        default:
            layout.primaryDestination = .allTracks
            layout.presentationMode = .standard
        }
        return layout
    }

    @discardableResult
    public func saveCurrentAsLayout(name: String, recordUndo: Bool = true) async -> WorkspaceLayout? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prevActive = activeLayout
        let layout = buildSnapshotLayout(named: trimmed)
        try? await database.upsertSavedLayout(layout)
        let fetched = (try? await database.fetchSavedLayouts()) ?? self.savedLayouts
        self.savedLayouts = fetched
        if let primary = primaryState {
            primary.savedLayouts = fetched
        }
        self.isInNowPlayingMode = false
        self.nowPlayingReturnSnapshot = nil
        self.activeLayout = layout
        self.preferences.activeLayoutID = layout.id
        self.preferences.activeLayoutPreset = (layout.presentationMode == .gallery) ? .gallery : .browser
        if !isSecondaryWindow {
            savePreferences()
        }
        if recordUndo {
            registerCustomisationUndo(actionName: "Save Layout") { target in
                Task {
                    _ = await target.deleteLayout(id: layout.id, recordUndo: false)
                    target.applyLayout(prevActive, persist: !target.isSecondaryWindow, recordUndo: false)
                }
            }
        }
        showToast("Layout Saved", detail: trimmed)
        return layout
    }

    public func updateLayout(id: UUID, recordUndo: Bool = true) async {
        guard let existing = savedLayouts.first(where: { $0.id == id }), !existing.isBuiltIn else { return }
        let updated = buildSnapshotLayout(named: existing.name, id: existing.id, sortOrder: existing.sortOrder)
        try? await database.upsertSavedLayout(updated)
        let fetched = (try? await database.fetchSavedLayouts()) ?? self.savedLayouts
        self.savedLayouts = fetched
        if let primary = primaryState {
            primary.savedLayouts = fetched
        }
        if activeLayout.id == updated.id {
            self.activeLayout = updated
        }
        if recordUndo {
            registerCustomisationUndo(actionName: "Update Layout") { target in
                Task {
                    try? await target.database.upsertSavedLayout(existing)
                    let reloaded = (try? await target.database.fetchSavedLayouts()) ?? target.savedLayouts
                    target.savedLayouts = reloaded
                    if let primary = target.primaryState { primary.savedLayouts = reloaded }
                    if target.activeLayout.id == existing.id {
                        target.applyLayout(existing, persist: false, recordUndo: false)
                    }
                }
            }
        }
        showToast("Layout Updated", detail: existing.name)
    }

    public func renameLayout(id: UUID, to newName: String, recordUndo: Bool = true) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let existing = savedLayouts.first(where: { $0.id == id }),
              !existing.isBuiltIn else {
            return
        }
        let previousName = existing.name
        guard trimmed != previousName else { return }
        var updated = existing
        updated.name = trimmed
        try? await database.upsertSavedLayout(updated)
        let fetched = (try? await database.fetchSavedLayouts()) ?? self.savedLayouts
        self.savedLayouts = fetched
        if let primary = primaryState {
            primary.savedLayouts = fetched
        }
        if activeLayout.id == updated.id {
            self.activeLayout = updated
        }
        if recordUndo {
            registerCustomisationUndo(actionName: "Rename Layout") { target in
                Task { await target.renameLayout(id: id, to: previousName, recordUndo: true) }
            }
        }
        showToast("Layout Renamed", detail: trimmed)
    }

    @discardableResult
    public func duplicateLayout(id: UUID, recordUndo: Bool = true) async -> WorkspaceLayout? {
        guard let source = savedLayouts.first(where: { $0.id == id }) else { return nil }
        var copy = source
        copy.id = UUID()
        copy.name = "\(source.name) Copy"
        copy.builtInKind = nil
        copy.sortOrder = 100
        if copy.presentationMode == .nowPlaying {
            copy.presentationMode = .standard
            copy.showSidebar = true
        }
        try? await database.upsertSavedLayout(copy)
        let fetched = (try? await database.fetchSavedLayouts()) ?? self.savedLayouts
        self.savedLayouts = fetched
        if let primary = primaryState {
            primary.savedLayouts = fetched
        }
        if recordUndo {
            registerCustomisationUndo(actionName: "Duplicate Layout") { target in
                Task { _ = await target.deleteLayout(id: copy.id, recordUndo: false) }
            }
        }
        showToast("Layout Duplicated", detail: copy.name)
        return copy
    }

    @discardableResult
    public func deleteLayout(id: UUID, recordUndo: Bool = true) async -> Bool {
        guard let existing = savedLayouts.first(where: { $0.id == id }),
              !existing.isBuiltIn else {
            return false
        }
        let wasActive = (activeLayout.id == id)
        try? await database.deleteSavedLayout(id: id)
        let fetched = (try? await database.fetchSavedLayouts()) ?? self.savedLayouts
        self.savedLayouts = fetched
        if let primary = primaryState {
            primary.savedLayouts = fetched
        }
        if wasActive {
            applyBuiltInLayout(.songs, persist: !isSecondaryWindow, recordUndo: false)
        }
        if recordUndo {
            registerCustomisationUndo(actionName: "Delete Layout") { target in
                Task {
                    try? await target.database.upsertSavedLayout(existing)
                    let reloaded = (try? await target.database.fetchSavedLayouts()) ?? target.savedLayouts
                    target.savedLayouts = reloaded
                    if let primary = target.primaryState { primary.savedLayouts = reloaded }
                    if wasActive {
                        target.applyLayout(existing, persist: !target.isSecondaryWindow, recordUndo: false)
                    }
                }
            }
        }
        showToast("Layout Deleted", detail: existing.name)
        return true
    }

    public func resetBuiltInLayout(id: UUID, recordUndo: Bool = true) async {
        guard let existing = savedLayouts.first(where: { $0.id == id }),
              let kind = existing.builtInKind else {
            return
        }
        let canonical = WorkspaceLayout.canonicalBuiltIn(for: kind)
        try? await database.upsertSavedLayout(canonical)
        let fetched = (try? await database.fetchSavedLayouts()) ?? self.savedLayouts
        self.savedLayouts = fetched
        if let primary = primaryState {
            primary.savedLayouts = fetched
        }
        if activeLayout.id == canonical.id {
            applyLayout(canonical, persist: !isSecondaryWindow, recordUndo: false)
        } else if kind == .nowPlaying && isInNowPlaying {
            rightPanel = canonical.rightPanel
        }
        if recordUndo {
            registerCustomisationUndo(actionName: "Reset Layout") { target in
                Task {
                    try? await target.database.upsertSavedLayout(existing)
                    let reloaded = (try? await target.database.fetchSavedLayouts()) ?? target.savedLayouts
                    target.savedLayouts = reloaded
                    if let primary = target.primaryState { primary.savedLayouts = reloaded }
                    if target.activeLayout.id == existing.id {
                        target.applyLayout(existing, persist: !target.isSecondaryWindow, recordUndo: false)
                    }
                }
            }
        }
        showToast("Layout Reset", detail: canonical.name)
    }

    // MARK: - Undoable Customisation Setters

    public func setRightPanel(_ mode: RightPanelMode, recordUndo: Bool = true) {
        if studioDraft != nil {
            if mode == .none {
                rememberCurrentRightPanelIfNonEmpty(forDraft: true)
                editWorkspace { $0.rightPanelSlots = [] }
            } else {
                var layout = activeLayout
                layout.rightPanel = mode
                layout.studioExtensions = nil
                let targetSlots = layout.effectiveStudioExtensions.rightPanelSlots
                editWorkspace { $0.rightPanelSlots = targetSlots }
            }
            return
        }
        guard mode != rightPanel || (mode != .none && activeLayout.effectiveStudioExtensions.rightPanelSlots.isEmpty) else { return }
        if activeLayout.effectiveStudioExtensions.rightPanelSlots.contains(where: { $0.tabs.contains(where: { $0.content == .inspector }) }) && mode != .artworkInspector {
            runGuardingUnsavedInspectorChanges { [weak self] in
                self?.commitRightPanelChange(mode, recordUndo: recordUndo)
            }
            return
        }
        commitRightPanelChange(mode, recordUndo: recordUndo)
    }

    private func rememberCurrentRightPanelIfNonEmpty(forDraft: Bool) {
        let current = studioWorkspace
        guard !current.rightPanelSlots.isEmpty else { return }
        // H2: When unentitled, never overwrite remembered multi-slot/tabbed premium layout with free fallback.
        if !forDraft && !hasStudioPassEntitlement {
            let existing = activeLayout.effectiveStudioExtensions
            if existing.rightPanelSlots.count >= 2 || existing.rightPanelSlots.contains(where: \.isTabbed) {
                lastNonEmptyRightPanelByLayout[activeLayout.id] = RememberedRightPanelArrangement(
                    slots: existing.rightPanelSlots,
                    splitFraction: existing.rightPanelSplitFraction
                )
                return
            }
        }
        let saved = RememberedRightPanelArrangement(
            slots: current.rightPanelSlots,
            splitFraction: current.rightPanelSplitFraction
        )
        if forDraft {
            lastNonEmptyDraftRightPanel = saved
        } else {
            lastNonEmptyRightPanelByLayout[activeLayout.id] = saved
        }
    }

    private func commitRightPanelChange(_ mode: RightPanelMode, recordUndo: Bool) {
        let previousMode = rightPanel
        let previousExtensions = activeLayout.studioExtensions
        let previousSlots = activeLayout.effectiveStudioExtensions.rightPanelSlots
        let previousSplit = activeLayout.effectiveStudioExtensions.rightPanelSplitFraction

        if mode == .none {
            rememberCurrentRightPanelIfNonEmpty(forDraft: false)
        }

        var nextSlots: [StudioRightPanelSlot] = []
        if mode != .none {
            var temp = activeLayout
            temp.rightPanel = mode
            temp.studioExtensions = nil
            nextSlots = temp.effectiveStudioExtensions.rightPanelSlots
        }

        applyRightPanelSnapshot(
            mode: mode,
            slots: nextSlots,
            splitFraction: previousSplit,
            hadExplicitExtensions: previousExtensions != nil,
            previousMode: previousMode,
            previousSlots: previousSlots,
            previousSplit: previousSplit,
            previousHadExplicitExtensions: previousExtensions != nil,
            actionName: mode == .none ? "Hide Right Panel" : "Show \(mode.shortDisplayName)",
            recordUndo: recordUndo
        )
    }

    /// Unified draft-aware right panel visibility toggle that preserves custom multi-slot arrangements and split ratios.
    public func setRightPanelVisible(_ visible: Bool, recordUndo: Bool = true) {
        if studioDraft != nil {
            let currentlyVisible = !studioWorkspace.rightPanelSlots.isEmpty
            guard visible != currentlyVisible else { return }
            if !visible {
                rememberCurrentRightPanelIfNonEmpty(forDraft: true)
                editWorkspace { $0.rightPanelSlots = [] }
            } else {
                let remembered = lastNonEmptyDraftRightPanel ?? lastNonEmptyRightPanelByLayout[activeLayout.id]
                let fallbackSlots: [StudioRightPanelSlot] = {
                    if let remembered, !remembered.slots.isEmpty { return remembered.slots }
                    var temp = activeLayout
                    temp.rightPanel = lastNonNoneRightPanel == .none ? .artworkInspector : lastNonNoneRightPanel
                    temp.studioExtensions = nil
                    return temp.effectiveStudioExtensions.rightPanelSlots
                }()
                editWorkspace { w in
                    w.rightPanelSlots = fallbackSlots
                    if let remembered {
                        w.rightPanelSplitFraction = remembered.splitFraction
                    }
                }
            }
            return
        }

        let currentlyVisible = !studioWorkspace.rightPanelSlots.isEmpty
        guard visible != currentlyVisible else { return }

        if !visible {
            setRightPanel(.none, recordUndo: recordUndo)
            return
        }

        let previousMode = rightPanel
        let previousExtensions = activeLayout.studioExtensions
        let previousSlots = activeLayout.effectiveStudioExtensions.rightPanelSlots
        let previousSplit = activeLayout.effectiveStudioExtensions.rightPanelSplitFraction

        if let remembered = lastNonEmptyRightPanelByLayout[activeLayout.id], !remembered.slots.isEmpty {
            let resolvedSlots = hasStudioPassEntitlement ? remembered.slots : Array(remembered.slots.prefix(1))
            var tempExt = activeLayout.effectiveStudioExtensions
            tempExt.rightPanelSlots = resolvedSlots
            let restoredMode = tempExt.panelMode
            applyRightPanelSnapshot(
                mode: restoredMode,
                slots: resolvedSlots,
                splitFraction: remembered.splitFraction,
                hadExplicitExtensions: true,
                previousMode: previousMode,
                previousSlots: previousSlots,
                previousSplit: previousSplit,
                previousHadExplicitExtensions: previousExtensions != nil,
                actionName: "Show Right Panel",
                recordUndo: recordUndo
            )
        } else {
            let target = lastNonNoneRightPanel == .none ? .artworkInspector : lastNonNoneRightPanel
            setRightPanel(target, recordUndo: recordUndo)
        }
    }

    private func applyRightPanelSnapshot(
        mode: RightPanelMode,
        slots: [StudioRightPanelSlot],
        splitFraction: Double,
        hadExplicitExtensions: Bool,
        previousMode: RightPanelMode,
        previousSlots: [StudioRightPanelSlot],
        previousSplit: Double,
        previousHadExplicitExtensions: Bool,
        actionName: String,
        recordUndo: Bool
    ) {
        let perform = { [weak self] in
            guard let self else { return }
            self.rightPanel = mode
            self.activeLayout.rightPanel = mode
            if !self.isInNowPlaying {
                let existingExt = self.activeLayout.effectiveStudioExtensions
                let hasDormantPremiumSlots = !self.hasStudioPassEntitlement
                    && (existingExt.rightPanelSlots.count >= 2 || existingExt.rightPanelSlots.contains(where: \.isTabbed))
                if !hasDormantPremiumSlots {
                    if hadExplicitExtensions || slots.count > 1 || (slots.count == 1 && (slots[0].isTabbed || (slots[0].content != .inspector && slots[0].content != .upNext && slots[0].content != .liveLyrics))) {
                        var ext = self.activeLayout.effectiveStudioExtensions
                        ext.rightPanelSlots = slots
                        ext.rightPanelSplitFraction = splitFraction
                        self.activeLayout.studioExtensions = ext
                    } else if self.activeLayout.studioExtensions != nil {
                        self.activeLayout.studioExtensions?.rightPanelSlots = slots
                        self.activeLayout.studioExtensions?.rightPanelSplitFraction = splitFraction
                    }
                }
            }
            if !slots.isEmpty {
                let existingExt = self.activeLayout.effectiveStudioExtensions
                let hasDormantPremiumSlots = !self.hasStudioPassEntitlement
                    && (existingExt.rightPanelSlots.count >= 2 || existingExt.rightPanelSlots.contains(where: \.isTabbed))
                if !hasDormantPremiumSlots {
                    self.lastNonEmptyRightPanelByLayout[self.activeLayout.id] = RememberedRightPanelArrangement(
                        slots: slots,
                        splitFraction: splitFraction
                    )
                }
            }
            self.persistActiveLayoutEdits()
            if recordUndo {
                self.registerCustomisationUndo(actionName: actionName) { target in
                    target.applyRightPanelSnapshot(
                        mode: previousMode,
                        slots: previousSlots,
                        splitFraction: previousSplit,
                        hadExplicitExtensions: previousHadExplicitExtensions,
                        previousMode: mode,
                        previousSlots: slots,
                        previousSplit: splitFraction,
                        previousHadExplicitExtensions: hadExplicitExtensions,
                        actionName: actionName,
                        recordUndo: true
                    )
                }
            }
        }

        let closingInspector = previousSlots.contains(where: { $0.tabs.contains(where: { $0.content == .inspector }) }) && !slots.contains(where: { $0.tabs.contains(where: { $0.content == .inspector }) })
        if closingInspector {
            runGuardingUnsavedInspectorChanges(perform)
        } else {
            perform()
        }
    }

    public func toggleRightPanel() {
        setRightPanelVisible(studioWorkspace.rightPanelSlots.isEmpty)
    }

    public func setThemePreset(_ preset: SKThemePreset, recordUndo: Bool = true) {
        let previous = preferences.themePreset
        guard preset != previous else { return }
        preferences.themePreset = preset
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: "Change Theme") { target in
                target.setThemePreset(previous, recordUndo: true)
            }
        }
    }

    public func setAccentColor(_ accent: SKAccentColor, recordUndo: Bool = true) {
        let previous = preferences.accentColor
        guard accent != previous else { return }
        preferences.accentColor = accent
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: "Change Accent Color") { target in
                target.setAccentColor(previous, recordUndo: true)
            }
        }
    }

    public func setTextSize(_ size: SKTextSize, recordUndo: Bool = true) {
        let previous = preferences.textSize
        guard size != previous else { return }
        preferences.textSize = size
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: "Change Text Size") { target in
                target.setTextSize(previous, recordUndo: true)
            }
        }
    }

    public func setRowDensity(_ density: SKRowDensity, recordUndo: Bool = true) {
        let previous = preferences.rowDensity
        guard density != previous else { return }
        preferences.rowDensity = density
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: "Change Row Density") { target in
                target.setRowDensity(previous, recordUndo: true)
            }
        }
    }

    public func resetAppearanceToDefault(recordUndo: Bool = true) {
        let prevTheme = preferences.themePreset
        let prevAccent = preferences.accentColor
        let prevText = preferences.textSize
        let prevDensity = preferences.rowDensity
        guard prevTheme != .studio || prevAccent != .system || prevText != .standard || prevDensity != .standard else { return }

        preferences.themePreset = .studio
        preferences.accentColor = .system
        preferences.textSize = .standard
        preferences.rowDensity = .standard
        savePreferences()

        if recordUndo {
            registerCustomisationUndo(actionName: "Reset Appearance") { target in
                let curTheme = target.preferences.themePreset
                let curAccent = target.preferences.accentColor
                let curText = target.preferences.textSize
                let curDensity = target.preferences.rowDensity
                target.preferences.themePreset = prevTheme
                target.preferences.accentColor = prevAccent
                target.preferences.textSize = prevText
                target.preferences.rowDensity = prevDensity
                target.savePreferences()
                target.registerCustomisationUndo(actionName: "Reset Appearance") { redoTarget in
                    redoTarget.preferences.themePreset = curTheme
                    redoTarget.preferences.accentColor = curAccent
                    redoTarget.preferences.textSize = curText
                    redoTarget.preferences.rowDensity = curDensity
                    redoTarget.savePreferences()
                }
            }
        }
    }

    public func updateSidebarConfig(
        _ next: SidebarCustomization,
        actionName: String = "Customize Sidebar",
        recordUndo: Bool = true
    ) {
        var normalized = next
        normalized.normalize()
        let previous = preferences.sidebarConfig
        guard normalized != previous else { return }
        preferences.sidebarConfig = normalized
        savePreferences()
        if recordUndo {
            registerCustomisationUndo(actionName: actionName) { target in
                target.updateSidebarConfig(previous, actionName: actionName, recordUndo: true)
            }
        }
    }

    @discardableResult
    public func setSidebarItemVisible(_ item: SidebarItemID, visible: Bool, recordUndo: Bool = true) -> Bool {
        var next = preferences.sidebarConfig
        guard next.setItemVisible(item, visible: visible) else { return false }
        updateSidebarConfig(next, actionName: visible ? "Show Sidebar Item" : "Hide Sidebar Item", recordUndo: recordUndo)
        return true
    }

    @discardableResult
    public func setSidebarSectionVisible(_ section: SidebarSectionID, visible: Bool, recordUndo: Bool = true) -> Bool {
        var next = preferences.sidebarConfig
        guard next.setSectionVisible(section, visible: visible) else { return false }
        updateSidebarConfig(next, actionName: visible ? "Show Sidebar Section" : "Hide Sidebar Section", recordUndo: recordUndo)
        return true
    }

    public func moveSidebarSections(fromOffsets source: IndexSet, toOffset destination: Int, recordUndo: Bool = true) {
        var next = preferences.sidebarConfig
        next.moveSections(fromOffsets: source, toOffset: destination)
        updateSidebarConfig(next, actionName: "Reorder Sidebar Sections", recordUndo: recordUndo)
    }

    public func moveSidebarItems(in section: SidebarSectionID, fromOffsets source: IndexSet, toOffset destination: Int, recordUndo: Bool = true) {
        var next = preferences.sidebarConfig
        next.moveItems(in: section, fromOffsets: source, toOffset: destination)
        updateSidebarConfig(next, actionName: "Reorder Sidebar Items", recordUndo: recordUndo)
    }

    public func resetSidebarToDefault(recordUndo: Bool = true) {
        updateSidebarConfig(.default, actionName: "Reset Sidebar", recordUndo: recordUndo)
    }

    public func updateActiveLayoutColumns(
        _ columns: [TableColumnConfig],
        actionName: String = "Configure Columns",
        recordUndo: Bool = true
    ) {
        // Guardrail: at least one column must remain visible and widths clamped to 40...480 pt
        var sanitized = columns.map { col -> TableColumnConfig in
            var c = col
            c.width = max(40, min(480, c.width.rounded()))
            return c
        }
        if !sanitized.contains(where: \.isVisible), !sanitized.isEmpty {
            sanitized[0].isVisible = true
        }
        let previous = activeLayout.columns
        guard sanitized != previous else { return }
        activeLayout.columns = sanitized
        persistActiveLayoutEdits()
        if recordUndo {
            registerCustomisationUndo(actionName: actionName) { target in
                target.updateActiveLayoutColumns(previous, actionName: actionName, recordUndo: true)
            }
        }
    }

    public func resetActiveLayoutColumnsToDefault(recordUndo: Bool = true) {
        var defaults = TableColumnConfig.defaults
        let defaultIDs = Set(defaults.map(\.id))
        for vtag in virtualTags {
            let colID = "virtual:\(vtag.key)"
            if !defaultIDs.contains(colID) {
                defaults.append(TableColumnConfig(
                    id: colID,
                    title: vtag.displayName,
                    width: 110,
                    isVisible: false,
                    isVirtualTag: true
                ))
            }
        }
        updateActiveLayoutColumns(defaults, actionName: "Reset Columns", recordUndo: recordUndo)
    }

    // MARK: - Custom EQ & Headphone Profile Persistence
    private var customEQPresetsURL: URL { appDataDirectory.appendingPathComponent("custom-eq-presets.json") }
    private var customHeadphoneProfilesURL: URL { appDataDirectory.appendingPathComponent("custom-headphone-profiles.json") }

    private func loadPersistedCustomAudioProfiles() {
        if let data = try? Data(contentsOf: customEQPresetsURL),
           let custom = try? JSONDecoder().decode([EQPreset].self, from: data) {
            let builtInIDs = Set(EQPreset.builtIns.map(\.id))
            let overrides = Dictionary(custom.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            var merged = EQPreset.builtIns.map { overrides[$0.id] ?? $0 }
            merged.append(contentsOf: custom.filter { !builtInIDs.contains($0.id) })
            self.eqPresets = merged
        }
        if let data = try? Data(contentsOf: customHeadphoneProfilesURL),
           let custom = try? JSONDecoder().decode([HeadphoneProfile].self, from: data) {
            let builtInIDs = Set(HeadphoneProfile.builtIns.map(\.id))
            self.headphoneProfiles = HeadphoneProfile.builtIns + custom.filter { !builtInIDs.contains($0.id) }
        }
    }

    public func saveEQPreset(_ preset: EQPreset) {
        if let primary = primaryState {
            primary.saveEQPreset(preset)
            return
        }
        if let idx = eqPresets.firstIndex(where: { $0.id == preset.id }) {
            eqPresets[idx] = preset
        } else {
            eqPresets.append(preset)
        }
        activeEQPreset = preset
        preferences.selectedEQPresetID = preset.id
        preferences.autoEQRouting.manualFallbackPresetID = preset.id
        playbackEngine.equalizer.apply(preset: preset)
        persistCustomAudioProfiles()
        recomputeAutoEQRouting()
        savePreferences()
    }

    public func deleteEQPreset(id: String) {
        if let primary = primaryState {
            primary.deleteEQPreset(id: id)
            return
        }
        guard let target = eqPresets.first(where: { $0.id == id }), !target.isBuiltIn else { return }
        eqPresets.removeAll { $0.id == id }
        if activeEQPreset.id == id, let flat = eqPresets.first {
            activeEQPreset = flat
            preferences.selectedEQPresetID = flat.id
            preferences.autoEQRouting.manualFallbackPresetID = flat.id
            playbackEngine.equalizer.apply(preset: flat)
        }
        // Clean up any Auto-EQ routing references pointing to the deleted preset
        preferences.autoEQRouting.genreRules.removeAll { $0.presetID == id }
        for i in preferences.autoEQRouting.deviceRules.indices {
            if case .usePreset(let pid) = preferences.autoEQRouting.deviceRules[i].action, pid == id {
                preferences.autoEQRouting.deviceRules[i].action = .deferToGenre
            }
        }
        persistCustomAudioProfiles()
        recomputeAutoEQRouting()
        savePreferences()
    }

    public func saveCustomHeadphoneProfile(_ profile: HeadphoneProfile) {
        if let primary = primaryState {
            primary.saveCustomHeadphoneProfile(profile)
            return
        }
        if let idx = headphoneProfiles.firstIndex(where: { $0.id == profile.id }) {
            headphoneProfiles[idx] = profile
        } else {
            headphoneProfiles.append(profile)
        }
        preferences.activeHeadphoneProfileID = profile.id
        playbackEngine.equalizer.headphoneProfile = profile
        persistCustomAudioProfiles()
        savePreferences()
    }

    private func persistCustomAudioProfiles() {
        let customPresets = eqPresets.filter { preset in
            if !preset.isBuiltIn { return true }
            if let orig = EQPreset.builtIn(id: preset.id), orig != preset { return true }
            return false
        }
        if let data = try? JSONEncoder().encode(customPresets) {
            try? data.write(to: customEQPresetsURL, options: .atomic)
        }
        let builtInHPIDs = Set(HeadphoneProfile.builtIns.map(\.id))
        let customHP = headphoneProfiles.filter { !builtInHPIDs.contains($0.id) }
        if let data = try? JSONEncoder().encode(customHP) {
            try? data.write(to: customHeadphoneProfilesURL, options: .atomic)
        }
    }

    // MARK: - Audio Devices & Preferences
    public func refreshAudioDevices() {
        if let primary = primaryState {
            primary.refreshAudioDevices()
            return
        }
        self.outputDevices = playbackEngine.deviceManager.enumerateOutputDevices()
        if let active = playbackEngine.activeOutputDevice {
            self.activeOutputDevice = active
        } else {
            self.activeOutputDevice = outputDevices.first(where: \.isDefault) ?? outputDevices.first
        }
        recomputeAutoEQRouting()
    }

    public func selectOutputDevice(_ device: AudioDeviceInfo) {
        if let primary = primaryState {
            primary.selectOutputDevice(device)
            return
        }
        let settings = preferences.perDeviceAudioSettings[device.uid] ?? PerDeviceAudioSettings(deviceUID: device.uid)
        do {
            try playbackEngine.selectOutputDevice(uid: device.uid, settings: settings)
            self.activeOutputDevice = device
            recomputeAutoEQRouting()
            showToast("Audio Output", detail: device.name)
        } catch {
            showToast("Audio Device Error", detail: error.localizedDescription, isError: true)
        }
    }

    public func updatePerDeviceSettings(_ settings: PerDeviceAudioSettings) {
        if let primary = primaryState {
            primary.updatePerDeviceSettings(settings)
            return
        }
        preferences.perDeviceAudioSettings[settings.deviceUID] = settings
        playbackEngine.updateDeviceSettings(settings)
        recomputeAutoEQRouting()
        savePreferences()
    }

    /// P0-1: Hydrates `allTracks` and `tracksByID` on demand when a virtualized (> 10k track) library opens a
    /// non-virtualized browse view, smart playlist, Column Browser selection, or v2 tool (Radio, Insights, Duplicates, Devices, Workbench).
    public func ensureAllTracksHydratedIfNeeded() async {
        if let primary = primaryState {
            defer {
                self.largeLibraryHydrationTask = nil
                self.isHydratingLargeLibrary = false
            }
            await primary.ensureAllTracksHydratedIfNeeded()
            return
        }
        guard isVirtualizedLibraryMode, allTracks.isEmpty, libraryStats.totalTracks > 0 else {
            largeLibraryHydrationTask = nil
            isHydratingLargeLibrary = false
            return
        }
        // P2-2: Guard state cleanup with a monotonic generation token so a cancelled hydration task never clears a newer one.
        hydrationGeneration &+= 1
        let gen = hydrationGeneration
        isHydratingLargeLibrary = true
        defer {
            if self.hydrationGeneration == gen {
                self.isHydratingLargeLibrary = false
                self.largeLibraryHydrationTask = nil
            }
        }
        let db = database
        let currentSort = sortSpec
        do {
            let tracks = try await db.fetchAllTracks(sort: currentSort, limit: nil, offset: 0)
            guard !Task.isCancelled, self.hydrationGeneration == gen else { return }
            var dict: [UUID: Track] = [:]
            dict.reserveCapacity(tracks.count)
            for t in tracks { dict[t.id] = t }
            self.allTracks = tracks
            self.tracksByID = dict
            queueManager.updateTrackMetadata(tracks)
            self.libraryDataRevision &+= 1
            recomputeDisplayedTracks()
        } catch {
            showToast("Library Hydration Error", detail: error.localizedDescription, isError: true)
        }
    }

    internal func restoreSessionViewState(from loadedPrefs: AppPreferences) {
        isRestoringSessionState = true
        defer { isRestoringSessionState = false }

        let hasExplicitSessionState =
            loadedPrefs.lastDestinationKey != nil ||
            loadedPrefs.lastShowColumnBrowser != nil ||
            loadedPrefs.lastShowInspector != nil ||
            loadedPrefs.lastSortSpec != nil

        if !hasExplicitSessionState {
            // Backwards-compatible upgrade from 1.0.0: layout was already resolved in bootstrap().
            syncActiveTab()
            return
        }

        if let key = loadedPrefs.lastDestinationKey,
           let parsed = SidebarDestination(persistenceKey: key) {
            let resolved = validatedRestoredDestination(parsed)
            if case .manualPlaylist = resolved {
                previousNonPlaylistSortSpec = TrackSortSpec(
                    field: activeLayout.sortColumnID,
                    ascending: activeLayout.sortAscending
                )
            }
            destination = resolved
        }

        if let savedColumnBrowser = loadedPrefs.lastShowColumnBrowser {
            showColumnBrowser = savedColumnBrowser
        }
        if let savedInspector = loadedPrefs.lastShowInspector {
            if savedInspector {
                rightPanel = .artworkInspector
            } else if rightPanel == .artworkInspector {
                rightPanel = .none
            }
        }
        if let savedSort = loadedPrefs.lastSortSpec {
            sortSpec = savedSort
        }

        syncActiveTab()
    }

    private func validatedRestoredDestination(_ candidate: SidebarDestination) -> SidebarDestination {
        switch candidate {
        case .manualPlaylist(let id):
            return manualPlaylists.contains(where: { $0.id == id }) ? candidate : .allTracks
        case .smartPlaylist(let id):
            return smartPlaylists.contains(where: { $0.id == id }) ? candidate : .allTracks
        case .source(let id):
            guard let source = sources.first(where: { $0.id == id }),
                  source.isOnline else {
                return .allTracks
            }
            return candidate
        case .device(let id):
            return pairedDevices.contains(where: { $0.id == id }) ? candidate : .allTracks
        case .theater:
            return canAccessTheater ? .theater : .allTracks
        default:
            return candidate
        }
    }

    internal func makeDiskSafePreferences(_ source: AppPreferences) -> AppPreferences {
        var diskPrefs = source
        // Never persist transient or unentitled Theater preview destinations to disk.
        if diskPrefs.lastDestinationKey == SidebarDestination.theater.persistenceKey, !hasStudioPassEntitlement {
            diskPrefs.lastDestinationKey = SidebarDestination.allTracks.persistenceKey
        }
        // M10 & v1.1: Never persist transient Now Playing (.focus / ...0206) as the relaunch layout
        // or overwrite the user's real prior destination/layout toggles when quitting inside Now Playing.
        if isInNowPlaying || diskPrefs.activeLayoutPreset == .focus || diskPrefs.activeLayoutID == WorkspaceLayout.nowPlayingID {
            if let snapshot = nowPlayingReturnSnapshot {
                let safeID = (snapshot.activeLayoutID == WorkspaceLayout.nowPlayingID)
                    ? WorkspaceLayout.songsID
                    : snapshot.activeLayoutID
                diskPrefs.activeLayoutID = safeID
                diskPrefs.activeLayoutPreset = (snapshot.activeLayoutPreset == .focus) ? .browser : snapshot.activeLayoutPreset
                diskPrefs.lastDestinationKey = snapshot.destination.persistenceKey
                diskPrefs.lastShowColumnBrowser = snapshot.showColumnBrowser
                diskPrefs.lastShowInspector = snapshot.showInspector
            } else {
                let fallbackID = (activeLayout.id == WorkspaceLayout.nowPlayingID)
                    ? WorkspaceLayout.songsID
                    : activeLayout.id
                diskPrefs.activeLayoutID = fallbackID
                let fallbackPreset = activeLayout.builtInKind?.legacyPreset
                diskPrefs.activeLayoutPreset = (fallbackPreset == nil || fallbackPreset == .focus) ? .browser : fallbackPreset!
            }
        }
        if !isUsingInMemoryDatabase {
            diskPrefs.lastFMAPISecret = ""
            diskPrefs.lastFMSessionKey = ""
            diskPrefs.listenBrainzToken = ""
            diskPrefs.discogsPersonalToken = ""
        }
        return diskPrefs
    }

    @discardableResult
    internal func syncSessionViewStateIntoPreferences() -> Bool {
        guard !isSecondaryWindow, !isRestoringSessionState, !isSyncingFromPrimary, hasCompletedBootstrap else {
            return false
        }
        // M10: While in Now Playing (.focus), preserve the return snapshot's real destination and chrome
        // toggles instead of clobbering them with Now Playing's hidden inspector/column browser.
        let effectiveDestKey: String
        let effectiveColumnBrowser: Bool
        let effectiveInspector: Bool
        if isInNowPlaying {
            if let snapshot = nowPlayingReturnSnapshot {
                effectiveDestKey = snapshot.destination.persistenceKey
                effectiveColumnBrowser = snapshot.showColumnBrowser
                effectiveInspector = snapshot.showInspector
            } else {
                return false
            }
        } else if destination == .theater && !hasStudioPassEntitlement {
            effectiveDestKey = preferences.lastDestinationKey ?? SidebarDestination.allTracks.persistenceKey
            effectiveColumnBrowser = showColumnBrowser
            effectiveInspector = showInspector
        } else {
            effectiveDestKey = destination.persistenceKey
            effectiveColumnBrowser = showColumnBrowser
            effectiveInspector = showInspector
        }
        let changed =
            preferences.lastDestinationKey != effectiveDestKey ||
            preferences.lastShowColumnBrowser != effectiveColumnBrowser ||
            preferences.lastShowInspector != effectiveInspector ||
            preferences.lastSortSpec != sortSpec
        if changed {
            preferences.lastDestinationKey = effectiveDestKey
            preferences.lastShowColumnBrowser = effectiveColumnBrowser
            preferences.lastShowInspector = effectiveInspector
            preferences.lastSortSpec = sortSpec
        }
        return changed
    }

    private func scheduleSessionViewStatePersistence() {
        guard !isSecondaryWindow, !isRestoringSessionState, !isSyncingFromPrimary, hasCompletedBootstrap else {
            return
        }
        sessionStatePersistTask?.cancel()
        sessionStatePersistTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled, let self else { return }
            self.sessionStatePersistTask = nil
            guard self.syncSessionViewStateIntoPreferences() else { return }
            let prefsToPersist = self.makeDiskSafePreferences(self.preferences)
            try? await self.database.savePreferences(prefsToPersist)
        }
    }

    /// Best-effort synchronous flush called from `applicationWillTerminate` before closing SQLite.
    public func flushPendingSessionViewStateSynchronously() {
        guard !isSecondaryWindow, !isRestoringSessionState, hasCompletedBootstrap else { return }
        sessionStatePersistTask?.cancel()
        sessionStatePersistTask = nil
        preferencesPersistTask?.cancel()
        preferencesPersistTask = nil
        _ = syncSessionViewStateIntoPreferences()
        let prefsToPersist = makeDiskSafePreferences(preferences)
        let db = database
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            try? await db.savePreferences(prefsToPersist)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + .milliseconds(350))
    }

    /// A visual change must not reconfigure audio or touch credential storage.
    func saveStudioPreferences() {
        if let primary = primaryState {
            primary.preferences.studioAppearance = preferences.studioAppearance
            primary.preferences.studioListening = preferences.studioListening
            primary.preferences.textSize = preferences.textSize
            primary.preferences.rowDensity = preferences.rowDensity
            primary.preferences.themePreset = preferences.themePreset
            primary.preferences.accentColor = preferences.accentColor
            primary.saveStudioPreferences()
            return
        }
        studioPersistence?.cancel()
        studioPersistence = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self else { return }
            do { try await self.database.savePreferences(self.makeDiskSafePreferences(self.preferences)) }
            catch {
                self.showToast("Could not save appearance", detail: error.localizedDescription, isError: true,
                               actionTitle: "Retry") { [weak self] in self?.saveStudioPreferences() }
            }
        }
    }

    public func savePreferences() {
        if let primary = primaryState {
            var merged = self.preferences
            merged.lastDestinationKey = primary.preferences.lastDestinationKey
            merged.lastShowColumnBrowser = primary.preferences.lastShowColumnBrowser
            merged.lastShowInspector = primary.preferences.lastShowInspector
            merged.lastSortSpec = primary.preferences.lastSortSpec
            merged.activeLayoutPreset = primary.preferences.activeLayoutPreset
            merged.activeLayoutID = primary.preferences.activeLayoutID
            primary.preferences = merged
            primary.savePreferences()
            return
        }
        sessionStatePersistTask?.cancel()
        sessionStatePersistTask = nil
        preferencesPersistTask?.cancel()
        _ = syncSessionViewStateIntoPreferences()
        if !isUsingInMemoryDatabase {
            let pairs: [(String, String)] = [
                (CredentialKey.lastFMAPISecret, preferences.lastFMAPISecret),
                (CredentialKey.lastFMSessionKey, preferences.lastFMSessionKey),
                (CredentialKey.listenBrainzToken, preferences.listenBrainzToken),
                (CredentialKey.discogsPersonalToken, preferences.discogsPersonalToken)
            ]
            for (key, value) in pairs {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    KeychainCredentialStore.delete(key: key)
                } else {
                    try? KeychainCredentialStore.save(key: key, value: trimmed)
                }
            }
        }
        let prefsToPersist = makeDiskSafePreferences(preferences)
        preferencesPersistTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            try? await self.database.savePreferences(prefsToPersist)
            guard !Task.isCancelled else { return }
            await self.applyPreferencesToEngines()
        }
    }

    public func applyPreferencesToEngines() async {
        playbackEngine.applyPreferences(preferences)
        playbackEngine.skipCrossfadeOnConsecutiveAlbumTracks = preferences.playbackGestures.skipCrossfadeOnConsecutiveAlbumTracks
        playbackEngine.playbackSpeedRate = preferences.playbackSpeedRate
        playbackEngine.preservePitchOnSpeedChange = preferences.preservePitchOnSpeedChange
        self.playbackSpeedRate = preferences.playbackSpeedRate
        self.preservePitchOnSpeedChange = preferences.preservePitchOnSpeedChange
        // Respect device-specific Headphone Correction override BEFORE falling back to global headphone profile!
        let activeDevHPID = activeOutputDevice.flatMap {
            preferences.perDeviceAudioSettings[$0.uid]?.preferredHeadphoneProfileID
        }
        let effectiveHPID = activeDevHPID ?? preferences.activeHeadphoneProfileID
        if let hpID = effectiveHPID,
           let hp = headphoneProfiles.first(where: { $0.id == hpID }) {
            playbackEngine.equalizer.headphoneProfile = hp
        } else {
            playbackEngine.equalizer.headphoneProfile = nil
        }
        recomputeAutoEQRouting()

        await discogsClient.setPersonalToken(preferences.discogsPersonalToken.isEmpty ? nil : preferences.discogsPersonalToken)
        await scrobbleManager.updateConfiguration(ScrobbleConfiguration(from: preferences))
        if preferences.lastFMEnabled || preferences.listenBrainzEnabled {
            await scrobbleManager.startAutoRetryLoop()
        } else {
            await scrobbleManager.stopAutoRetryLoop()
        }
        #if !MAC_APP_STORE
        await discordPresence.setApplicationID(preferences.discordApplicationID)
        await discordPresence.setEnabled(preferences.discordPresenceEnabled)
        #endif

        if !preferences.spotlightIndexingEnabled && lastSpotlightIndexingEnabled {
            try? await spotlightIndexer.deleteAllIndexedTracks()
        }
        lastSpotlightIndexingEnabled = preferences.spotlightIndexingEnabled

        syncGlobalShortcutsWithSystem()
    }

    // MARK: - Backups & Health
    public func startAutoBackupLoop() {
        backupTask?.cancel()
        guard !isUsingInMemoryDatabase else { return }
        backupTask = Task { [weak self] in
            while !Task.isCancelled {
                let hours: Int
                if let self {
                    hours = max(1, self.preferences.autoBackupIntervalHours)
                } else {
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(hours) * 3_600_000_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.createDatabaseBackup(silent: true)
            }
        }
    }

    public func createDatabaseBackup(silent: Bool = false) async {
        guard !isUsingInMemoryDatabase else {
            if !silent {
                showToast("Backup Unavailable", detail: "Running in temporary in-memory database mode.", isError: true)
            }
            return
        }
        guard !isSwitchingLibrary, beginWriteOperation() else { return }
        defer { endWriteOperation() }
        let targetDB = self.database
        let startGen = self.activeLibraryGeneration
        let backupsDir = activeLibraryDirectory.appendingPathComponent("Backups", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate]
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dest = backupsDir.appendingPathComponent("library-backup-\(stamp).sqlite")
        do {
            try await targetDB.createBackup(to: dest)
            guard self.activeLibraryGeneration == startGen else { return }
            // Keep the 10 most recent backups to prevent unbounded disk growth
            if let files = try? fm.contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: [.creationDateKey]),
               files.count > 10 {
                let sorted = files.sorted { a, b in
                    let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                    return da > db
                }
                for stale in sorted.dropFirst(10) {
                    try? fm.removeItem(at: stale)
                }
            }
            if !silent {
                showToast("Backup Created", detail: dest.lastPathComponent)
            }
        } catch {
            if !silent {
                showToast("Backup Failed", detail: error.localizedDescription, isError: true)
            }
        }
    }

    public func runHealthScan() {
        guard !isHealthScanning else { return }
        isHealthScanning = true
        let tracksSnapshot = allTracks
        let options = HealthScanOptions(
            lowResThresholdPx: preferences.lowResArtworkThresholdPx
        )
        Task.detached(priority: .userInitiated) { [weak self] in
            let report = LibraryHealthScanner.scan(tracks: tracksSnapshot, options: options)
            let fm = FileManager.default
            let missing = tracksSnapshot.filter { $0.isOffline || !fm.fileExists(atPath: $0.filePath) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.latestHealthReport = report
                self.missingTracksCache = missing
                self.isHealthScanning = false
            }
        }
    }

    public func showToast(
        _ title: String,
        detail: String? = nil,
        isError: Bool = false,
        actionTitle: String? = nil,
        durationSeconds: Double = 3.5,
        action: (@MainActor () -> Void)? = nil
    ) {
        if isError {
            lastErrorTimestamp = Date()
            reviewPromptManager.recordSessionError()
        }
        let item = ToastNotification(title: title, detail: detail, isError: isError, actionTitle: actionTitle)
        self.toast = item
        self.toastActionHandler = action

        // Post VoiceOver announcement (Opus Spec §11.7)
        let announcement = [title, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ")
        if let app = NSApp {
            NSAccessibility.post(
                element: app as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: announcement,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue
                ]
            )
        }

        let sleepNs = UInt64(max(1.5, action != nil ? max(durationSeconds, 6.0) : durationSeconds) * 1_000_000_000)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: sleepNs)
            if self?.toast?.id == item.id {
                self?.toast = nil
                self?.toastActionHandler = nil
            }
        }
    }

    public func triggerToastAction() {
        let handler = toastActionHandler
        toast = nil
        toastActionHandler = nil
        handler?()
    }

    // MARK: - SonoKeep v2 Helpers (Layouts, Text Size, Resume, Spectrogram, Radio, Booklet, Devices)

    public func enterNowPlaying() {
        guard !isInNowPlaying else { return }
        runGuardingUnsavedInspectorChanges { [weak self] in
            self?.commitEnterNowPlaying()
        }
    }

    private func commitEnterNowPlaying() {
        guard !isInNowPlaying else { return }
        nowPlayingReturnSnapshot = NowPlayingReturnSnapshot(
            activeLayoutID: activeLayout.id,
            activeLayoutPreset: preferences.activeLayoutPreset,
            destination: destination,
            showColumnBrowser: showColumnBrowser,
            showInspector: showInspector,
            rightPanel: rightPanel,
            selectedTrackIDs: selectedTrackIDs
        )
        isInNowPlayingMode = true
        preferences.activeLayoutPreset = .focus
        showColumnBrowser = false
        let npLayout = savedLayouts.first(where: { $0.id == WorkspaceLayout.nowPlayingID })
            ?? WorkspaceLayout.canonicalBuiltIn(for: .nowPlaying)
        rightPanel = (npLayout.rightPanel == .artworkInspector) ? .queue : npLayout.rightPanel
    }

    public func exitNowPlaying() {
        if let snapshot = nowPlayingReturnSnapshot {
            nowPlayingReturnSnapshot = nil
            isInNowPlayingMode = false
            do {
                isRestoringSessionState = true
                defer { isRestoringSessionState = false }
                if let prior = savedLayouts.first(where: { $0.id == snapshot.activeLayoutID }) {
                    activeLayout = prior
                }
                preferences.activeLayoutID = (snapshot.activeLayoutID == WorkspaceLayout.nowPlayingID)
                    ? WorkspaceLayout.songsID
                    : snapshot.activeLayoutID
                preferences.activeLayoutPreset = (snapshot.activeLayoutPreset == .focus) ? .browser : snapshot.activeLayoutPreset
                destination = snapshot.destination
                showColumnBrowser = snapshot.showColumnBrowser
                rightPanel = snapshot.rightPanel
                selectedTrackIDs = snapshot.selectedTrackIDs
            }
            if !isSecondaryWindow {
                savePreferences()
                scheduleSessionViewStatePersistence()
            }
            return
        }
        if isInNowPlaying {
            isInNowPlayingMode = false
            applyBuiltInLayout(.songs, persist: !isSecondaryWindow, recordUndo: false)
        }
    }

    public func applyLayoutPreset(_ preset: SKLayoutPreset) {
        if preset == .focus {
            enterNowPlaying()
            return
        }
        applyBuiltInLayout(BuiltInLayoutKind(legacyPreset: preset), persist: true, recordUndo: true)
    }

    public func increaseTextSize() {
        let next = preferences.textSize.nextLarger
        guard next != preferences.textSize else { return }
        setTextSize(next)
    }

    public func decreaseTextSize() {
        let next = preferences.textSize.nextSmaller
        guard next != preferences.textSize else { return }
        setTextSize(next)
    }

    public func openSpectrogram(for track: Track? = nil) {
        guard let target = track ?? selectedTracks.first ?? currentTrack else { return }
        activeSheet = .spectrogram(target)
    }

    public func startRadio(from track: Track? = nil) {
        if let seed = track ?? selectedTracks.first ?? currentTrack {
            activeRadioSeedTrack = seed
        }
        destination = .radio
    }

    public var hasBookletForCurrentSelection: Bool {
        guard let target = selectedTracks.first ?? currentTrack,
              !target.filePath.isEmpty else { return false }
        let dirURL = URL(fileURLWithPath: target.filePath).deletingLastPathComponent()
        return DigitalBookletItemLoader.hasBookletContent(in: dirURL)
    }

    @discardableResult
    public func openBooklet(for track: Track? = nil) -> Bool {
        guard let target = track ?? selectedTracks.first ?? currentTrack,
              !target.filePath.isEmpty else {
            return false
        }
        let dirURL = URL(fileURLWithPath: target.filePath).deletingLastPathComponent()
        guard DigitalBookletItemLoader.hasBookletContent(in: dirURL) else {
            return false
        }
        _ = DigitalBookletWindowController.open(for: target, appState: self)
        return true
    }

    /// P0-6 & P1-12: Persists a computed spectral integrity verdict & cutoff to SQLite and updates in-memory state.
    /// Pass `deferRecompute: true` inside batch loops to avoid O(n^2) rebuilds at 500k scale.
    public func recordSpectralAnalysisResult(
        trackID: UUID,
        verdict: SpectralVerdict,
        effectiveCutoffHz: Double,
        deferRecompute: Bool = false
    ) async {
        try? await database.updateSpectralAnalysis(
            trackID: trackID,
            verdict: verdict.rawValue,
            effectiveCutoffHz: effectiveCutoffHz
        )
        if var local = tracksByID[trackID] {
            local.spectralVerdict = verdict.rawValue
            local.effectiveCutoffHz = effectiveCutoffHz
            tracksByID[trackID] = local
            if currentTrack?.id == trackID {
                currentTrack = local
            }
            if !deferRecompute {
                if let idx = allTracks.firstIndex(where: { $0.id == trackID }) {
                    allTracks[idx] = local
                }
                libraryDataRevision &+= 1
                recomputeDisplayedTracks()
            }
        }
    }

    public func cancelLibraryIntegrityScan() {
        integrityScanTask?.cancel()
        integrityScanTask = nil
    }

    /// P0-6, P1-12 & §12.8: Scans unscanned tracks for spectral integrity in a cancellable background task,
    /// persisting verdicts to SQLite and batching in-memory updates so 500k libraries stay O(n).
    public func scanLibraryIntegrity(tracks targetTracks: [Track]? = nil) async {
        if let primary = primaryState {
            await primary.scanLibraryIntegrity(tracks: targetTracks)
            return
        }
        integrityScanTask?.cancel()
        let candidates = (targetTracks ?? allTracks).filter {
            !$0.isOffline && !$0.isCorrupt && ($0.spectralVerdict == nil || $0.spectralVerdict == SpectralVerdict.unscanned.rawValue)
        }
        guard !candidates.isEmpty else {
            showToast("Integrity Scan", detail: "All tracks already scanned")
            return
        }
        isScanning = true
        let total = candidates.count
        scanStatusText = "Checking spectral integrity (0/\(total))…"

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isScanning = false
                self.scanStatusText = ""
                self.integrityScanTask = nil
            }
            let analyzer = SpectralIntegrityAnalyzer()
            var scannedCount = 0
            var suspectCount = 0
            var dirtyIDs = Set<UUID>()

            @MainActor
            func flushBatch() {
                guard !dirtyIDs.isEmpty else { return }
                for i in self.allTracks.indices {
                    let id = self.allTracks[i].id
                    if dirtyIDs.contains(id), let updated = self.tracksByID[id] {
                        self.allTracks[i] = updated
                    }
                }
                dirtyIDs.removeAll(keepingCapacity: true)
                self.libraryDataRevision &+= 1
                self.recomputeDisplayedTracks()
            }

            for track in candidates {
                if Task.isCancelled { break }
                if let res = try? await analyzer.analyze(track: track, renderSpectrogram: false) {
                    await self.recordSpectralAnalysisResult(
                        trackID: track.id,
                        verdict: res.verdict,
                        effectiveCutoffHz: res.effectiveCutoffHz,
                        deferRecompute: true
                    )
                    dirtyIDs.insert(track.id)
                    if res.verdict.isSuspect { suspectCount += 1 }
                }
                scannedCount += 1
                if scannedCount % 25 == 0 || scannedCount == total {
                    flushBatch()
                    self.scanStatusText = "Checking spectral integrity (\(scannedCount)/\(total))…"
                }
            }
            flushBatch()
            if Task.isCancelled {
                self.showToast("Integrity Scan Cancelled", detail: "\(scannedCount) of \(total) checked")
            } else {
                let noun = suspectCount == 1 ? "suspect file" : "suspect files"
                self.showToast("Integrity Scan Complete", detail: "\(scannedCount) checked · \(suspectCount) \(noun)")
            }
        }
        integrityScanTask = task
        await task.value
    }

    /// P1-16: AppState-owned background Sonic vector library analysis so leaving SonicRadioView never orphans or duplicates work.
    public func startSonicLibraryAnalysis() {
        if let primary = primaryState {
            primary.startSonicLibraryAnalysis()
            return
        }
        guard !isAnalyzingSonicLibrary else { return }
        let tracksToScan = allTracks.filter { !$0.isOffline && !$0.isCorrupt }
        guard !tracksToScan.isEmpty else { return }

        isAnalyzingSonicLibrary = true
        sonicAnalysisCompleted = 0
        sonicAnalysisTotal = tracksToScan.count
        isScanning = true
        scanStatusText = "Analyzing sonic vectors (0/\(tracksToScan.count))…"

        let db = database
        let engine = SonicAnalysisEngine()
        sonicAnalysisTask?.cancel()
        sonicAnalysisTask = Task.detached(priority: .utility) { [weak self] in
            var done = 0
            var totalWithVectors = 0
            for track in tracksToScan {
                if Task.isCancelled { break }
                if let existing = try? await db.fetchSonicFeatures(trackID: track.id),
                   let vec = SonicFeatureVector(bytes: existing.vector),
                   vec.isNonZero {
                    totalWithVectors += 1
                } else if let res = try? await engine.analyze(track: track), res.vector.isNonZero {
                    let record = SonicFeaturesRecord(
                        trackID: track.id,
                        vector: res.vector.toBytes(),
                        bpm: res.estimatedBPM,
                        energy: Double(res.vector.values[22]),
                        brightness: Double(res.vector.values[12]),
                        analyzedAt: Date()
                    )
                    try? await db.upsertSonicFeatures(record)
                    totalWithVectors += 1
                }
                done += 1
                if done % 5 == 0 || done == tracksToScan.count {
                    let snapDone = done
                    let snapTotal = tracksToScan.count
                    let snapVecs = totalWithVectors
                    await MainActor.run { [weak self] in
                        self?.sonicAnalysisCompleted = snapDone
                        self?.sonicAnalyzedTrackCount = snapVecs
                        self?.scanStatusText = "Analyzing sonic vectors (\(snapDone)/\(snapTotal))…"
                    }
                }
            }
            let finalVecs = totalWithVectors
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.sonicAnalyzedTrackCount = finalVecs
                self.isAnalyzingSonicLibrary = false
                self.isScanning = false
                self.scanStatusText = ""
                self.sonicAnalysisTask = nil
            }
        }
    }

    public func cancelSonicLibraryAnalysis() {
        sonicAnalysisTask?.cancel()
        sonicAnalysisTask = nil
        isAnalyzingSonicLibrary = false
        isScanning = false
        scanStatusText = ""
    }

    public func persistResumePositionIfNeeded(
        for track: Track,
        elapsedSeconds: Double,
        durationSeconds: Double
    ) async {
        let effectiveDuration = max(durationSeconds, track.effectiveDurationSeconds)
        guard ResumePlaybackHelper.shouldRememberPosition(
            durationSeconds: effectiveDuration,
            thresholdMinutes: preferences.resumeThresholdMinutes
        ) else {
            return
        }
        let valueToStore: Double?
        if elapsedSeconds < 5.0 || ResumePlaybackHelper.shouldClearPosition(elapsedSeconds: elapsedSeconds, durationSeconds: effectiveDuration) {
            valueToStore = nil
        } else {
            valueToStore = elapsedSeconds
        }
        try? await database.updateResumePosition(trackID: track.id, seconds: valueToStore)
        updateInMemoryResumePosition(trackID: track.id, seconds: valueToStore)
    }

    public func clearResumePosition(for trackID: UUID) async {
        try? await database.updateResumePosition(trackID: trackID, seconds: nil)
        updateInMemoryResumePosition(trackID: trackID, seconds: nil)
    }

    private func updateInMemoryResumePosition(trackID: UUID, seconds: Double?) {
        if var local = tracksByID[trackID] {
            guard local.resumePositionSeconds != seconds else { return }
            local.resumePositionSeconds = seconds
            tracksByID[trackID] = local
            if let idx = allTracks.firstIndex(where: { $0.id == trackID }) {
                allTracks[idx] = local
            }
            if let idx = displayedTracks.firstIndex(where: { $0.id == trackID }) {
                displayedTracks[idx] = local
            }
            if currentTrack?.id == trackID {
                currentTrack = local
            }
            displayedTracksRevision &+= 1
        }
    }

    public func restartCurrentTrack() async {
        guard let track = currentTrack else { return }
        await restartTrack(track)
    }

    public func restartTrack(_ track: Track) async {
        if let primary = primaryState {
            await primary.restartTrack(track)
            return
        }
        await clearResumePosition(for: track.id)
        if currentTrack?.id == track.id && playbackStatus != .stopped {
            try? await playbackEngine.seek(to: 0)
            lastObservedPlaybackTime = 0
            updateExternalNowPlaying()
            showToast("Restarted Track", detail: track.displayTitle)
        } else {
            invalidateContinuousAutoDJ(clearSelectedSource: true)
            autoDJPreviewTask?.cancel()
            queueManager.replaceQueue([track.id], startAt: 0, tracksByID: tracksByID)
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack(ignoreSavedResume: true)
        }
    }

    private var pairedDevicesFileURL: URL {
        appDataDirectory.appendingPathComponent("paired-devices.json")
    }

    private func loadPersistedPairedDevices() {
        if let data = try? Data(contentsOf: pairedDevicesFileURL),
           let decoded = try? JSONDecoder().decode([PairedDeviceDescriptor].self, from: data) {
            self.pairedDevices = decoded
        }
    }

    public func updatePairedDevices(_ devices: [PairedDeviceDescriptor]) {
        self.pairedDevices = devices
        if let primary = primaryState {
            primary.updatePairedDevices(devices)
            return
        }
        if let data = try? JSONEncoder().encode(devices) {
            try? data.write(to: pairedDevicesFileURL, options: .atomic)
        }
    }

    // MARK: - SonoKeepAppCommandDelegate (Shortcuts, AppleScript, URL Scheme, Hotkeys)
    public func handlePlayPause() async { togglePlayPause() }
    public func handlePlay() async {
        if playbackStatus == .paused {
            playbackEngine.resume()
        } else if playbackStatus == .stopped {
            if let first = selectedTracks.first ?? displayedTracks.first(where: { !$0.isOffline }) ?? allTracks.first(where: { !$0.isOffline }) {
                await playTrack(first)
            }
        }
    }
    public func handlePause() async { playbackEngine.pause() }
    public func handleStop() async {
        if let track = currentTrack {
            let elapsed = currentTimeSeconds
            let duration = max(durationSeconds, track.effectiveDurationSeconds)
            await persistResumePositionIfNeeded(for: track, elapsedSeconds: elapsed, durationSeconds: duration)
            await flushCurrentPlayDurationIfRecorded(for: track)
        }
        playbackEngine.stop()
        #if !MAC_APP_STORE
        if preferences.discordPresenceEnabled {
            await discordPresence.clearPresence()
        }
        #endif
    }
    public func handleNextTrack() async { await nextTrack() }
    public func handlePreviousTrack() async { await previousTrack() }

    public func handlePlayTrack(id: UUID) async -> Bool {
        guard let track = tracksByID[id] else { return false }
        await playTrack(track)
        return true
    }

    public func handleOpenPlaylist(id: UUID) async -> Bool {
        if manualPlaylists.contains(where: { $0.id == id }) {
            destination = .manualPlaylist(id)
            return true
        }
        if smartPlaylists.contains(where: { $0.id == id }) {
            destination = .smartPlaylist(id)
            return true
        }
        return false
    }

    public func handlePlayPlaylist(named name: String) async -> Bool {
        let lower = name.lowercased()
        if let mp = manualPlaylists.first(where: { $0.name.lowercased() == lower }) {
            let tracks = mp.trackIDs.compactMap { tracksByID[$0] }
            await playTracks(tracks)
            return true
        }
        if let sp = smartPlaylists.first(where: { $0.name.lowercased() == lower }) {
            let sourceNames = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.name) })
            let tracks = smartPlaylistEvaluator.evaluate(sp, tracks: allTracks, virtualTagDefinitions: virtualTags, sourceNames: sourceNames)
            await playTracks(tracks)
            return true
        }
        return false
    }

    public func handleOpenAlbum(artist: String?, album: String) async {
        destination = .allTracks
        if let artist, !artist.isEmpty {
            searchQuery = "artist:\"\(artist)\" album:\"\(album)\""
        } else {
            searchQuery = "album:\"\(album)\""
        }
    }

    public func handleSearch(query: String) async -> [SearchResultSummary] {
        destination = .allTracks
        searchQuery = query
        searchDebounceTask?.cancel()
        recomputeDisplayedTracks()
        if let pending = filterTask {
            await pending.value
        }
        return displayedTracks.prefix(50).map {
            SearchResultSummary(id: $0.id, title: $0.displayTitle, artist: $0.artistDisplay, album: $0.album)
        }
    }

    public func handleRateTrack(id: UUID?, rating: Int) async -> Bool {
        guard let targetID = id ?? currentTrack?.id else { return false }
        await setTrackRating(trackID: targetID, rating: rating)
        return true
    }

    public func handleToggleLoveCurrentTrack() async -> Bool {
        guard let track = currentTrack else { return false }
        await setTrackLoved(trackID: track.id, isLoved: !track.isLoved)
        return true
    }

    public func handleToggleMiniPlayer() async {
        if let primary = primaryState {
            await primary.handleToggleMiniPlayer()
            return
        }
        onToggleMiniPlayerRequested?()
    }

    public func handleOpenCommandPalette() async {
        isCommandPalettePresented = true
    }

    public func handleStartRadio() async {
        startRadio()
    }

    public func handleOpenInbox() async {
        destination = .inbox
    }

    public func handleShowYearInReview() async {
        destination = .insights(.yearInReview)
    }

    public func currentNowPlayingSnapshot() async -> NowPlayingSnapshot {
        makeCurrentNowPlayingSnapshot()
    }
}

// MARK: - Resume Playback Pure Helpers (Opus Spec §9.7)

public enum ResumePlaybackHelper {
    public static let completionClearRatio: Double = 0.95
    public static let minimumSaveElapsedSeconds: Double = 5.0

    public static func shouldRememberPosition(durationSeconds: Double, thresholdMinutes: Int) -> Bool {
        guard thresholdMinutes > 0 else { return false }
        return durationSeconds >= Double(thresholdMinutes) * 60.0
    }

    public static func shouldClearPosition(elapsedSeconds: Double, durationSeconds: Double) -> Bool {
        guard durationSeconds > 0 else { return true }
        return (elapsedSeconds / durationSeconds) >= completionClearRatio
    }

    public static func shouldResume(
        durationSeconds: Double,
        resumePositionSeconds: Double?,
        thresholdMinutes: Int
    ) -> Bool {
        guard let pos = resumePositionSeconds, pos >= minimumSaveElapsedSeconds else { return false }
        guard shouldRememberPosition(durationSeconds: durationSeconds, thresholdMinutes: thresholdMinutes) else { return false }
        return !shouldClearPosition(elapsedSeconds: pos, durationSeconds: durationSeconds)
    }

    public static func formattedRemainingBadge(
        durationSeconds: Double,
        resumePositionSeconds: Double?,
        thresholdMinutes: Int = 15
    ) -> String? {
        guard shouldResume(
            durationSeconds: durationSeconds,
            resumePositionSeconds: resumePositionSeconds,
            thresholdMinutes: thresholdMinutes
        ), let pos = resumePositionSeconds else {
            return nil
        }
        let remaining = max(1, Int((durationSeconds - pos).rounded()))
        return "◔ \(formattedTimestamp(Double(remaining))) left"
    }

    public static func formattedTimestamp(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }
}

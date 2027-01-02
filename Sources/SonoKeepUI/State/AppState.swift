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
        public static let lastFMAPIKey = "lastfm.apiKey"
        public static let lastFMAPISecret = "lastfm.apiSecret"
        public static let lastFMSessionKey = "lastfm.sessionKey"
        public static let listenBrainzToken = "listenbrainz.token"
        public static let discogsPersonalToken = "discogs.personalToken"
        public static let acoustIDAPIKey = "acoustid.apiKey"
    }

    internal struct CredentialStoreBridge {
        var load: (String) -> String?
        var save: (String, String) throws -> Void
        var delete: (String) -> Void

        static let keychain = CredentialStoreBridge(
            load: { KeychainCredentialStore.load(key: $0) },
            save: { try KeychainCredentialStore.save(key: $0, value: $1) },
            delete: { KeychainCredentialStore.delete(key: $0) }
        )
    }

    internal var credentialStore: CredentialStoreBridge = .keychain {
        didSet { lastSavedCredentialValues = nil }
    }
    /// Legacy credentials that already existed in the current library's SQLite DB and failed Keychain migration.
    /// Scoped strictly to their originating library so failed new saves or switched libraries never write plaintext.
    internal var unmigratedLegacyCredentials: [String: String] = [:]
    /// Snapshot of credentials last synced to `credentialStore`, avoiding 5× Keychain IPC on every non-credential save.
    internal var lastSavedCredentialValues: [String: String]? = nil
    /// Snapshot of preferences last applied to engines/integrations so single-setting saves never re-run
    /// unrelated CoreAudio, Carbon hotkey, Discord, Discogs, or Scrobble reconfiguration on `@MainActor`.
    internal var lastAppliedEnginePreferences: AppPreferences? = nil
    private var audioDeviceRefreshTask: Task<Void, Never>? = nil
    private var audioDeviceRefreshGeneration: UInt64 = 0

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
    public let internetRadioPlayer: InternetRadioPlayer
    public let nowPlayingController: NowPlayingController
    public let folderWatcher: FolderWatcher
    public let networkRendererDiscovery: NetworkRendererDiscovery
    public let queueManager: PlayQueueManager
    public internal(set) var safeTagWriter: SafeTagWriter
    public let autoDJEngine: AutoDJEngine
    public let smartPlaylistEvaluator: SmartPlaylistEvaluator
    /// Smart playlists in random order are drawn once per start of the app, the same in every window. Their page is worked
    /// out anew after each heart, rating and play, and without this it showed other songs each time.
    nonisolated static let randomOrderSeed = UInt64.random(in: .min ... .max)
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
    @Published public internal(set) var isVirtualizedLibraryMode: Bool = false {
        didSet {
            if isVirtualizedLibraryMode != oldValue {
                updateCachedDestinationUnfilteredCountFastPath()
            }
        }
    }
    @Published public private(set) var isHydratingLargeLibrary: Bool = false
    @Published public internal(set) var virtualizedRowCount: Int = 0
    internal var largeLibraryHydrationTask: Task<Void, Never>?
    internal var hydrationGeneration: UInt64 = 0

    /// P0-A: True ONLY when the catalog genuinely has 0 tracks (never true on 10k+ virtualized libraries before hydration).
    public var shouldShowEmptyLibrary: Bool {
        libraryStats.totalTracks == 0 && allTracks.isEmpty
    }
    @Published public internal(set) var virtualizedQueryRevision: Int = 0
    @Published public internal(set) var virtualizedMarksRevision: Int = 0
    private var lastLibraryRefreshKind: LargeLibraryRefresh = .readAgain
    private var lastLibraryRefreshMarksAlreadyApplied: Bool = false
    private var lastOptimisticMarkTracks: [UUID: (rating: Int, isLoved: Bool, playCount: Int)] = [:]
    @Published public var allTracks: [Track] = [] {
        didSet {
            LongLists.letGo(oldValue)
            if let wholeList { LongLists.letGo(wholeList.songs) }
            wholeList = nil
            markedList = nil
            groupedRows.clear()
            updateCachedDestinationUnfilteredCountFastPath()
        }
    }
    /// Rows with group headers for the song table, ready together with the list they belong to.
    let groupedRows = GroupedRowsCache()
    @Published public var displayedTracks: [Track] = [] {
        didSet { LongLists.letGo(oldValue) }
    }
    /// Not `Published`: that hands out copies only, so changing one song copied all of them.
    public var tracksByID: [UUID: Track] {
        get { songsByID }
        set {
            objectWillChange.send()
            LongLists.letGo(songsByID)
            songsByID = newValue
            songsByIDChanges.send(.all(newValue))
        }
        _modify {
            objectWillChange.send()
            yield &songsByID
            songsByIDChanges.send(.all(songsByID))
        }
    }
    private var songsByID: [UUID: Track] = [:]
    /// What the other windows are told. Songs that were replaced are named one by one, so no window has to copy the rest.
    enum SongsByIDChange {
        case all([UUID: Track])
        case replaced([UUID: Track])
    }
    private let songsByIDChanges = PassthroughSubject<SongsByIDChange, Never>()

    /// Puts the new version of some songs, or new songs, into `tracksByID` without copying the others.
    func putIntoTracksByID(_ changed: [UUID: Track]) {
        guard !changed.isEmpty else { return }
        objectWillChange.send()
        for (id, track) in changed { songsByID[id] = track }
        songsByIDChanges.send(.replaced(changed))
    }
    @Published public var sources: [LibrarySource] = [] {
        didSet { updateCachedDestinationUnfilteredCountFastPath() }
    }
    @Published public var manualPlaylists: [ManualPlaylist] = []
    /// Playlist edits that are shown but not saved yet.
    var playlistWritesUnderway = 0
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
    @Published public var studioPresented = false {
        didSet { if studioPresented { leaveTheater() } }
    }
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
    @Published public var libraryStats: LibraryStats = LibraryStats() {
        didSet {
            if libraryStats.totalTracks != oldValue.totalTracks {
                updateCachedDestinationUnfilteredCountFastPath()
            }
        }
    }
    @Published public var tagTransactions: [TagEditTransaction] = []
    @Published public var playHistory: [PlayHistoryEntry] = []
    @Published public var scrobbleQueue: [ScrobbleQueueItem] = []

    // MARK: - Navigation, Tabs, Focus & Selection
    @Published public var tabs: [WorkspaceTab]
    @Published public var activeTabID: UUID
    var isSwitchingTabs: Bool = false
    var customTitledTabIDs: Set<UUID> = []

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
                takeSortOrder(from: oldValue)
            }
            syncActiveTab()
            if destination != oldValue, !isSwitchingTabs, !isRestoringSessionState,
               listHoldsWholeLibrary, destination.listsWholeLibrary,
               !supportsVirtualizedTableForCurrentDestination, !studioPagesAlbums {
                listedDestination = destination
                pruneHiddenSelectionIfTableDestination(visibleTracks: displayedTracks)
            } else {
                recomputeDisplayedTracks()
            }
            if destination != oldValue {
                scheduleSessionViewStatePersistence()
                if isScanning { musicRoot.scanPace.clicked(waitingFor: filterTask) }
            }
        }
    }

    /// A playlist opens in its own order, and the page after it in the order the lists had before.
    /// An order chosen in the playlist goes on to the next page of the same tab, but not to another tab.
    private func takeSortOrder(from oldPage: SidebarDestination, inAnotherTab: Bool = false) {
        switch (oldPage, destination) {
        case (_, .manualPlaylist):
            if case .manualPlaylist = oldPage {
                // Staying between manual playlists: reset to playlist order
            } else {
                previousNonPlaylistSortSpec = sortSpec
            }
            if sortSpec != TrackSortSpec(field: "trackNumber", ascending: true) {
                sortSpec = TrackSortSpec(field: "trackNumber", ascending: true)
            }
        case (.manualPlaylist, _):
            if inAnotherTab || sortSpec.field == "trackNumber", let saved = previousNonPlaylistSortSpec {
                sortSpec = saved
            }
        default:
            break
        }
    }

    @Published public var pendingAlbumSelection: PendingAlbumSelection? = nil
    @Published public var pendingArtistName: String? = nil
    /// The song's own artist, for when the artist its album is filed under has no page.
    var pendingArtistOtherwise = ""
    @Published public var pendingFolderPath: String? = nil
    @Published public var activeAutoDJSeed: AutoDJSeed? = nil
    var previousNonPlaylistSortSpec: TrackSortSpec? = nil
    /// The order of the playlist in each tab when the tab was left.
    private var playlistSortsOfTabs: [UUID: (page: SidebarDestination, sort: TrackSortSpec)] = [:]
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
    @Published public var currentTrackPracticeLoops: [TrackPracticeLoop] = []
    @Published public var allBookmarks: [TrackBookmark] = []
    @Published public var lastBookmarkConfirmation: TrackBookmark? = nil
    @Published public var showPlaybackSpeedPopover: Bool = false {
        didSet { if showPlaybackSpeedPopover { leaveTheater() } }
    }
    @Published public var showBookmarksPopover: Bool = false {
        didSet { if showBookmarksPopover { leaveTheater() } }
    }
    @Published public var showAutoDJRulesPopover: Bool = false {
        didSet { if showAutoDJRulesPopover { leaveTheater() } }
    }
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
        case dspLab
        case audioUnits
        case routing
        case abxComparator
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .equalizer: return String(localized: "Equalizer")
            case .dspLab: return String(localized: "DSP Lab")
            case .audioUnits: return String(localized: "Audio Units")
            case .routing: return String(localized: "Routing")
            case .abxComparator: return String(localized: "ABX Test")
            }
        }
    }

    @Published public var eqConsoleTab: EQConsoleTab = .equalizer
    @Published public var isABXBlindSessionActive: Bool = false
    @Published public var openIntegrityVerifierNonce: UInt64 = 0
    @Published public var openListeningJournalNonce: UInt64 = 0
    @Published public var openLyricsSyncStudioNonce: UInt64 = 0
    internal var handledLyricsSyncStudioNonce: UInt64 = 0
    // Kept here and not in the pages: a page is made anew at every visit and would take an old request for a new one.
    private var handledIntegrityVerifierNonce: UInt64 = 0
    private var handledListeningJournalNonce: UInt64 = 0

    /// Whether Library Health was asked to open on the audio check. True once for each request.
    func takeIntegrityVerifierRequest() -> Bool {
        guard openIntegrityVerifierNonce != handledIntegrityVerifierNonce else { return false }
        handledIntegrityVerifierNonce = openIntegrityVerifierNonce
        return true
    }

    /// Whether the queue page was asked to open on the history. True once for each request.
    func takeListeningJournalRequest() -> Bool {
        guard openListeningJournalNonce != handledListeningJournalNonce else { return false }
        handledListeningJournalNonce = openListeningJournalNonce
        return true
    }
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

    // MARK: - Wave L: Edition Compare, Key & Tempo Lab, Album Sessions & Physical Shelf (All Free)
    @Published public var editionCompareState: WaveLEditionCompareState = WaveLEditionCompareState()
    @Published public var isEditionComparePresented: Bool = false
    @Published public var pendingABXSessionConfig: ABXSessionConfig? = nil
    @Published public var masteringAtlasSummary: MasteringAtlasSummary = .empty
    @Published public var isMeasuringMasteringAtlas: Bool = false
    @Published public var masteringAtlasMeasureProgress: (completed: Int, total: Int)? = nil
    @Published public var harmonicAnalysesByTrackID: [UUID: TrackHarmonicAnalysis] = [:]
    @Published public var isAnalyzingHarmonicLibrary: Bool = false
    @Published public var harmonicAnalysisProgress: (completed: Int, total: Int)? = nil
    internal var liveAlbumSessionTracker: AlbumSessionTracker? = nil
    internal var isPublishingAlbumSessionTracker: Bool = false
    @Published public var activeAlbumSessionTracker: AlbumSessionTracker? = nil {
        didSet {
            if !isPublishingAlbumSessionTracker {
                liveAlbumSessionTracker = activeAlbumSessionTracker
            }
        }
    }
    @Published public var activeAlbumSessionPauseAtSideBreak: Bool = false
    @Published public var heardInFullSessions: [AlbumSessionRecord] = []
    /// What was typed on a tool page of this window and not saved when the page was left.
    var cueSheetDraft: CueSheetDraft?
    var virtualTagDraft: VirtualTagDraft?
    /// The open pages with such changes. Emptied when the user gives them up.
    var pagesWithUnsavedInput: Set<SidebarDestination> = []
    @Published public var physicalEditions: [PhysicalEdition] = []
    @Published public var physicalEditionLinksByEditionID: [UUID: [PhysicalEditionLink]] = [:]
    @Published public var isDiscogsImportSheetPresented: Bool = false
    internal var activeAlbumSessionSavedCrossfadeSeconds: Double? = nil
    internal var activeAlbumSessionSavedShuffleMode: ShuffleMode? = nil
    /// `nil` until the running Album Session has been heard, then `true` only while every moment of it was bit-perfect.
    internal var activeAlbumSessionWasBitPerfect: Bool? = nil
    @Published public var sonicEnergyByTrackID: [UUID: Double] = [:]
    @Published public internal(set) var waveLLibraryGeneration: UInt64 = 0
    internal let masterFingerprintCache = MasterFingerprintCache()
    internal let editionCompareWaveformCache = SpectralWaveformCache()
    internal var editionCompareTask: Task<Void, Never>?
    internal var editionCompareAnalysisToken: UInt64 = 0
    internal var editionCompareAuditionToken: UInt64 = 0
    internal var masteringAtlasMeasureTask: Task<Void, Never>?
    internal var masteringAtlasRunToken: UInt64 = 0
    internal var harmonicAnalysisTask: Task<Void, Never>?
    var scriptCounts: ScriptCounts?
    internal var harmonicFlowPlanTask: Task<Void, Never>?

    // MARK: - Wave N: Power Scoop, Tiny Delighters & Reference Instruments State (All Free)
    @Published public var preventIdleSleepDuringPlayback: Bool = true {
        didSet { updateIdleSleepAssertionForCurrentPlaybackState() }
    }
    @Published public var isNeedleDropActive: Bool = false
    @Published public var needleDropSecondsPerTrack: Double = 15.0
    @Published public var needleDropStartFraction: Double = 0.25
    @Published public var cursorFollowsPlayback: Bool = false
    @Published public var playbackFollowsCursor: Bool = false
    @Published public var stopAfterCurrentAlbum: Bool = false {
        didSet {
            guard !isSyncingFromPrimary else { return }
            if let primary = primaryState {
                if primary.stopAfterCurrentAlbum != stopAfterCurrentAlbum { primary.stopAfterCurrentAlbum = stopAfterCurrentAlbum }
            } else {
                preloadNextInEngine()
                if stopAfterCurrentAlbum { dropBufferedTransitionIfStoppingNow() }
            }
        }
    }
    @Published public var stopAfterTrackID: UUID? = nil {
        didSet {
            guard !isSyncingFromPrimary else { return }
            if let primary = primaryState {
                if primary.stopAfterTrackID != stopAfterTrackID { primary.stopAfterTrackID = stopAfterTrackID }
            } else {
                preloadNextInEngine()
                if stopAfterTrackID != nil { dropBufferedTransitionIfStoppingNow() }
            }
        }
    }
    @Published public var autoSkipLowRatedInShuffle: Bool = false
    @Published public var keepPlayingInMenuBarOnClose: Bool = true
    @Published public var lyricsSyncOffsetSeconds: Double = 0.0
    @Published public var nightContourSettings: NightContourSettings = NightContourSettings()
    @Published public var toneConsoleSettings: ToneConsoleSettings = .flat
    @Published public var fineDigitalTrimDb: Double = 0.0
    @Published public var clippingMetrics: ClippingMetrics = .zero
    @Published public var todayHearingDose: HearingDoseDailyRecord? = nil
    @Published public var trackMarginalia: [TrackMarginalia] = [] {
        didSet { rebuildCachedBookletAnchors() }
    }
    @Published public var vaultLedgerEntries: [VaultLedgerEntry] = []
    @Published public var isRunningVaultIntegrityScan: Bool = false
    @Published public var vaultIntegrityScanProgress: (completed: Int, total: Int)? = nil
    @Published public var travelVaultPolicy: TravelVaultBudgetPolicy = TravelVaultBudgetPolicy()
    @Published public var earMatchProbeConfig: EarMatchProbeConfig = EarMatchProbeConfig()
    @Published public var earMatchNotchPins: [EarMatchNotchPin] = []
    @Published public var isEarMatchPreviewActive: Bool = false
    /// "Compare A/B" of the equalizer. There is one sound, so every window shows the same.
    @Published internal private(set) var isEQComparing = false
    @Published public var showAnnotatedFolioPopover: Bool = false {
        didSet { if showAnnotatedFolioPopover { leaveTheater() } }
    }
    @Published public var isPressingForensicsPresented: Bool = false
    @Published public internal(set) var waveNLibraryGeneration: UInt64 = 0

    internal var idleSleepActivityToken: NSObjectProtocol? = nil
    internal var needleDropTask: Task<Void, Never>? = nil
    internal var needleDropSessionID: UInt64 = 0
    internal var fadeOutStopTask: Task<Void, Never>? = nil
    /// Counts every time something other than the end of a song starts or stops playback.
    internal var playbackCommandCount: UInt64 = 0
    private var loadedLyrics: (key: [String?], lyrics: LyricsData)?
    private var lyricsBeingLoaded: [String?]?
    /// Counts what was asked for: Stop, songs to be played and stations. A song that ends meanwhile is none of these.
    private(set) var playWishCount: UInt64 = 0
    /// What was selected when the music last stopped; see `selectionChangedSinceStop`.
    private var selectionWhenStopped: Set<UUID> = []
    /// True when the current queue entry was played to its end, so Play goes on with the one after it.
    private(set) var stoppedBecauseSongEnded = false
    /// Where Play goes on in the song on the player, after a queue or session came back without playing.
    private var placeToStart: (trackID: UUID, seconds: Double)?
    /// The song of the last sample, until another one is started.
    private var sampledTrackID: UUID?
    /// Where recordings were left, or nil for "at the beginning", since the app was started. Pages of a large library hold
    /// their own copies of songs, and those still have the place from before.
    var placesInRecordings: [UUID: Double?] = [:]
    internal var placesInRecordingsClearedOrder: [UUID] = []
    /// The song that could not be read to its end, until it finishes.
    private var unreadableTrackID: UUID?
    /// Where that song was when its file could not be read any further.
    private var unreadableTrackPlace: Double = 0
    /// Songs in a row that broke off like that. Reset by one that plays to its end.
    private var unreadableTracksInARow = 0
    internal var hearingDoseLastTickTime: Date? = nil
    internal var hearingDosePendingSeconds: Double = 0.0
    internal var vaultIntegrityScanTask: Task<Void, Never>? = nil
    internal var vaultScanOperationID: UInt64 = 0
    internal var vaultLedgerRefreshToken: UInt64 = 0
    internal var marginaliaLoadToken: UInt64 = 0
    internal var earMatchPreviewToken: UInt64 = 0
    internal var studioLinkTelemetryToken: AudioTelemetryDistributor.ObserverToken? = nil
    internal var studioLinkTelemetryDistributor: AudioTelemetryDistributor? = nil
    internal var studioLinkTelemetryIdleTask: Task<Void, Never>? = nil
    internal var studioLinkOutputs = RecentOutputs()
    internal var onAfterNeedleDropStartTrackForTesting: (@MainActor () async -> Void)? = nil
    internal var onBeforeSidecarMergeApplyForTesting: (@MainActor () async -> Void)? = nil
    internal var lastTriggeredBookletAnchorID: UUID? = nil
    internal var cachedBookletAnchorsTrackID: UUID? = nil
    internal var cachedSortedBookletAnchors: [TrackMarginalia] = []
    internal var cachedBookletAnchorsNextIndex: Int = 0
    internal var cachedBookletAnchorsLastElapsed: Double = -1.0
    internal var scratchTracksByID: [UUID: Track] = [:]

    // C4 Multi-Library Switcher State
    @Published public var libraryCatalog: [LibraryCatalogEntry] = []
    @Published public var activeLibraryEntry: LibraryCatalogEntry? = nil
    /// The library that was open last but did not open at this start. The next start tries it again, until another one is chosen.
    var libraryToTryAgain: UUID?
    internal var musicLibraryID = UUID()
    internal let privateListen = PrivateListenCoordinator()
    internal lazy var musicWorkspace = MusicWorkspace(state: self)
    internal lazy var keptAccess = KeptAccess(file: appDataDirectory.appendingPathComponent("kept-access.plist"))
    internal lazy var listeningFlight = MacListeningFlightCoordinator(state: self)
    public private(set) lazy var menuBarModel = MenuBarModel(state: self)
    @Published internal var showsMusicWorkspace = false
    @Published internal var showsListeningFlight = false

    @Published public internal(set) var activeLibraryGeneration: UInt64 = 0 {
        didSet { if oldValue != activeLibraryGeneration { resetMusicWorkspace() } }
    }
    @Published public var showLibraryManagerSheet: Bool = false
    @Published public var pendingLibrarySwitchPrecheck: LibrarySwitchPrecheck? = nil
    @Published public var librarySwitchRecoveryError: String? = nil
    @Published public var isSwitchingLibrary: Bool = false
    @Published public var hasUnsavedWorkbenchDrafts: Bool = false
    @Published public var activeWriteOperationCount: Int = 0
    @Published public var isSyncingDevices: Bool = false
    var activeDeviceSyncOperationCount: Int = 0
    var isCompanionSyncActive: Bool = false
    /// Weak registry of every UndoManager (primary + secondary windows) that has registered library actions.
    internal var registeredUndoManagers: NSHashTable<UndoManager> = .weakObjects()
    /// Weak registry of live secondary browser window states so prechecks aggregate dirty drafts across ALL windows.
    internal var secondaryWindowStates: NSHashTable<AppState> = .weakObjects()

    /// Tags or lyrics typed in this window and not saved, or an edit that waits for an answer.
    private var hasUnsavedEditsHere: Bool {
        hasUnsavedInspectorChanges || hasUnsavedPages || pendingFirstTagEditPrompt != nil
            || inspectorLyricsDraft?.libraryGeneration == activeLibraryGeneration
    }

    private var hasUnsavedPages: Bool {
        hasUnsavedWorkbenchDrafts || !pagesWithUnsavedInput.isEmpty || cueSheetDraft != nil || virtualTagDraft != nil
    }

    func setUnsavedInput(_ isUnsaved: Bool, on page: SidebarDestination) {
        if isUnsaved { pagesWithUnsavedInput.insert(page) } else { pagesWithUnsavedInput.remove(page) }
    }

    func forgetUnsavedPages() {
        if hasUnsavedWorkbenchDrafts { hasUnsavedWorkbenchDrafts = false }
        pagesWithUnsavedInput = []
        cueSheetDraft = nil
        virtualTagDraft = nil
    }

    /// The first window keeps what was typed in the inspector while it is closed. Every other window forgets it.
    public var losesEditsWhenClosed: Bool {
        isSecondaryWindow ? hasUnsavedEditsHere : hasUnsavedPages
    }

    /// The question before closing the window was answered with yes.
    public func discardEditsOfClosingWindow() {
        forgetUnsavedPages()
        guard isSecondaryWindow else { return }
        hasUnsavedInspectorChanges = false
        inspectorLyricsDraft = nil
        inspectorTagsDraftCoordinator.detachHandlers()
        discardPendingDeferredEditPrompts()
    }

    /// Releases view-owned closures when a window closes so secondary window states cannot be retained in cycles.
    public func releaseWindowViewClosures() {
        inspectorUnsavedTransitionHandler = nil
        pendingInspectorGuardedAction = nil
        inspectorTagsDraftCoordinator.detachHandlers()
        if isSecondaryWindow {
            inspectorTagsDraftCoordinator.savedSnapshot = nil
        }
        activeCoverPreviewOnApplied = nil
        toastActionHandler = nil
    }

    /// The same for Close All, asked of every window.
    public var losesEditsWhenAllWindowsClose: Bool {
        ([musicRoot] + musicRoot.secondaryWindowStates.allObjects).contains { $0.losesEditsWhenClosed }
    }

    public func discardEditsOfAllWindows() {
        for state in [musicRoot] + musicRoot.secondaryWindowStates.allObjects { state.discardEditsOfClosingWindow() }
    }

    /// True if the primary window OR any open secondary browser window has unsaved Inspector, Tag Workbench, lyrics
    /// or deferred first-edit policy prompt drafts.
    public var hasAnyWindowUnsavedEdits: Bool {
        if let primary = primaryState {
            return primary.hasAnyWindowUnsavedEdits
        }
        return hasUnsavedEditsHere || secondaryWindowStates.allObjects.contains { $0.hasUnsavedEditsHere }
    }

    /// The window this state belongs to.
    public weak var hostWindow: NSWindow?

    /// Where the user presses Command-Z next. The first window does the work for all windows.
    var undoManagerInFront: UndoManager? {
        isSecondaryWindow ? undoManager : (secondaryWindowInFront?.undoManager ?? undoManager)
    }

    /// The window somebody sees who comes from another app. Asked of the first window.
    var windowInFront: AppState { secondaryWindowInFront ?? self }

    private var secondaryWindowInFront: AppState? {
        guard let app = NSApp else { return nil }
        let others = secondaryWindowStates.allObjects
        guard !others.isEmpty else { return nil }
        func state(of window: NSWindow) -> AppState? {
            (others + [self]).first { state in
                guard let host = state.hostWindow else { return false }
                return host === window || host === window.sheetParent
            }
        }
        // While another app is used there is no key window. The frontmost of ours is the one the user comes back to.
        let front = app.keyWindow.map { state(of: $0) } ?? app.orderedWindows.lazy.compactMap { state(of: $0) }.first
        return front === self ? nil : front
    }

    func setEQComparing(_ isComparing: Bool) {
        if let primary = primaryState { return primary.setEQComparing(isComparing) }
        playbackEngine.equalizer.isComparing = isComparing
        if isEQComparing != isComparing { isEQComparing = isComparing }
    }

    /// All windows of the app but this one.
    var otherWindows: [AppState] {
        let root = primaryState ?? self
        return ([root] + root.secondaryWindowStates.allObjects).filter { $0 !== self }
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
            // A new manager can get the address of one that is gone, and must not take over its steps.
            if let staleIDs = undoTransactionStackByManager.removeValue(forKey: ObjectIdentifier(manager)) {
                pruneDeadUndoTransactions(staleIDs)
            }
            registeredUndoManagers.add(manager)
        }
        if !undoTransactionStackByManager.isEmpty {
            let liveIDs = Set(registeredUndoManagers.allObjects.map(ObjectIdentifier.init))
            var removedTransactions: [UUID] = []
            for (key, txIDs) in undoTransactionStackByManager where !liveIDs.contains(key) {
                removedTransactions.append(contentsOf: txIDs)
                undoTransactionStackByManager.removeValue(forKey: key)
            }
            if !removedTransactions.isEmpty {
                pruneDeadUndoTransactions(removedTransactions)
            }
        }
        if !undoMarkByTransaction.isEmpty {
            undoMarkByTransaction = undoMarkByTransaction.filter { $0.value.value != nil }
        }
    }

    private func pruneDeadUndoTransactions(_ candidateIDs: [UUID]) {
        guard !candidateIDs.isEmpty else { return }
        var liveTransactions: Set<UUID> = []
        for stack in undoTransactionStackByManager.values {
            liveTransactions.formUnion(stack)
        }
        for txID in candidateIDs where !liveTransactions.contains(txID) {
            undoMarkByTransaction.removeValue(forKey: txID)
            pendingAfterRestoreCallbacks.removeValue(forKey: txID)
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
        undoMarkByTransaction.removeAll()
        pendingAfterRestoreCallbacks.removeAll()
        // A restored copy of a library has songs with the same ids.
        placesInRecordings.removeAll()
        placesInRecordingsClearedOrder.removeAll()
        clearQueueUndoHistory()
    }

    internal func clearQueueUndoHistory() {
        forgetQueueEdits(queueUndoStack + queueRedoStack)
        for manager in registeredUndoManagers.allObjects {
            for mark in replacedQueueMarks.allObjects { manager.removeAllActions(withTarget: mark) }
        }
        replacedQueueMarks.removeAllObjects()
        queueUndoStack.removeAll()
        queueRedoStack.removeAll()
        lastReplacedQueueSnapshot = nil
        syncQueueUndoFlags()
    }
    /// Optional test hook allowing deterministic simulation of a failing destination library open to test rollback recovery.
    public var libraryOpenValidatorOverride: ((URL) throws -> Void)? = nil
    /// Optional deterministic test hook invoked inside `switchLibrary` right before tearing down the outgoing library's companion sync server.
    public var onBeforeSwitchTeardownForTesting: (@MainActor () async -> Void)? = nil
    /// Optional deterministic test hook invoked inside `handleFileWatchEvent` after off-main disk parsing and before DB write/UI publish.
    internal var onBeforeFileWatchPublishForTesting: (@MainActor () async -> Void)? = nil
    internal struct WeakUndoMark {
        weak var value: UndoMark?
    }
    /// The undo step of a tag edit, as long as it can be undone.
    internal var undoMarkByTransaction: [UUID: WeakUndoMark] = [:]
    /// Optional test hook, called when tags were written, restored or read, before the rows are saved.
    internal var onBeforeSavingTagsForTesting: (@MainActor () async -> Void)? = nil
    /// Runs when an edit of very many songs was worked out away from the main thread and is about to be used.
    internal var onLongEditWorkedOutForTesting: (@MainActor () async -> Void)? = nil
    /// Optional test hook, called away from the main thread before the folder of a source is looked for.
    internal var onFolderLookupForTesting: (@Sendable (UUID) -> Void)? = nil
    /// Optional test hook, called away from the main thread before it is asked whether the drive of a source is there.
    internal var onDriveAskedForTesting: (@Sendable (UUID) -> Void)? = nil
    /// Sources being scanned now. Two scans of one folder would each add the files neither has saved yet.
    var scanningSourceIDs: Set<UUID> = []
    /// Sources asked for again while their scan was running.
    private var sourceIDsToRescan: Set<UUID> = []
    /// Sources that are there, but whose folder macOS did not let SonoKeep read at the last scan.
    @Published internal var unreadableSourceIDs: Set<UUID> = []
    /// When the library was last written before this start. SonoKeep was running until then and knows every file from before.
    private var libraryUsedUntil: Date?
    /// After the start the window, its covers and the first songs come first.
    internal var pauseBeforeLookingForNewFiles: Duration = .seconds(10)
    /// By how much the clock can have been wrong, here or on another computer that used the drive.
    internal var clockDoubtInScan: TimeInterval = 86_400
    /// Sources scanned since SonoKeep was started, whether to the end or not.
    private var sourceIDsScannedSinceStart: Set<UUID> = []
    /// `fileSongs` that move files into the library now.
    private var songFilingsRunning = 0
    /// Where album notes came from when their album got another name, by their place now: Undo takes them back there.
    var albumNoteOrigins: [String: (key: String, songs: Set<UUID>, note: AlbumNoteRecord)] = [:]
    /// What the last scan of a folder found, only while that folder is being added.
    private var filesListedByScan: [UUID: (paths: Set<String>, at: Date)] = [:]
    /// Sources whose last scan somebody stopped.
    private var stoppedSourceIDs: Set<UUID> = []
    #if os(macOS)
    internal var audioUnitEditorWindows: [UUID: AnyObject] = [:]
    #endif
    @Published public var selectedTrackIDs: Set<UUID> = [] {
        didSet {
            if selectedTrackIDs != oldValue {
                selectionRevision &+= 1
                if isScanning { musicRoot.scanPace.clicked() }
                if selectedTrackIDs.isEmpty {
                    cachedSelectedTracksKey = nil
                    cachedSelectedTracksValue = []
                }
                refreshResolvedSelectedTracksIfNeeded()
                // The song chosen now comes next. The one from the queue was ready to join and could be heard before it.
                if playbackFollowsCursor, !isSecondaryWindow, playbackStatus == .playing || playbackStatus == .paused {
                    preloadNextInEngine()
                }
            }
        }
    }
    /// Changes with the selection, so that nothing has to compare thousands of songs to notice it.
    private(set) var selectionRevision = 0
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
    private var resolvedCacheLimit = 2_500
    private(set) var resolvedCacheEvictions = 0
    /// Changes when rows this window holds were replaced by newer ones.
    private var keptRowsRevision = 0
    internal var resolvedSelectedTracksRevision: Int = 0
    @Published public internal(set) var resolvedSelectedTracks: [Track] = [] {
        didSet { resolvedSelectedTracksRevision &+= 1 }
    }
    var selectionResolutionTask: Task<Void, Never>?
    var pendingSelectionResolutionTask: Task<Void, Never>?
    var pendingSelectionResolutionToken: UInt64 = 0
    /// Published cache of hydrated `Track` records for the active playback queue so Gallery, Focus,
    /// Transport Bar Up Next, and Play Queue render titles/artists/durations even when `tracksByID`
    /// is empty on a fresh-launch 10,000+ virtualized library.
    @Published public internal(set) var queueTracksByID: [UUID: Track] = [:] {
        didSet { queueTracksHydrationRevision &+= 1 }
    }
    internal private(set) var queueTracksHydrationRevision: UInt64 = 0
    var queueHydrationTask: Task<Void, Never>?
    var inFlightQueueHydrationIDs: Set<UUID> = []
    var inFlightQueueHydrationBatchByID: [UUID: (token: UInt64, task: Task<Void, Never>)] = [:]
    var nextQueueHydrationBatchToken: UInt64 = 0
    internal var queueHydrationDBFetchCount: Int = 0
    /// The queue revision whose songs `queueTracksByID` was last tidied for, and how often that was done.
    private var tidiedQueueMutationRevision: UInt64 = 0
    private(set) var queueTidyCount = 0
    @Published var extraFacetSelections: [String: Set<String>] = [:] {
        didSet {
            syncActiveTab()
            if oldValue != extraFacetSelections { recomputeDisplayedTracks() }
        }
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
    var isSyncingRightPanel: Bool = false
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
    /// Lyrics typed in the Inspector but not saved. Not published: it changes with every keystroke.
    internal var inspectorLyricsDraft: InspectorLyricsDraft? = nil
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
    @Published public internal(set) var nowPlayingReturnSnapshot: NowPlayingReturnSnapshot? = nil
    @Published public internal(set) var isInNowPlayingMode: Bool = false
    public var isInNowPlaying: Bool { isInNowPlayingMode || preferences.activeLayoutPreset == .focus }
    public var effectiveActiveLayoutID: UUID { isInNowPlaying ? WorkspaceLayout.nowPlayingID : activeLayout.id }
    @Published public var inspectorTab: InspectorTab = .tags
    @Published public var workbenchTab: WorkbenchToolTab = .findReplace

    // MARK: - Isolated High-Frequency & Bounded Cache Subsystems
    public let playbackProgress: PlaybackProgressState
    /// Long work in progress. Ask `musicRoot` for it: the first window's one holds the work of all windows.
    let runningWork = RunningWork()
    /// For all scans of this library together.
    let scanPace = ScanPace()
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

    /// Whether the open page shows nothing in a large library until every song is in memory.
    var pageNeedsEverySong: Bool {
        guard isVirtualizedLibraryMode, !studioPagesAlbums, !supportsVirtualizedTableForCurrentDestination else { return false }
        switch destination {
        case .albums, .manualPlaylist, .inbox: return false
        default: return true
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
        cacheResolvedTracks([track])
    }

    /// Evicts at most once per call. Evicting per track would rebuild the keep set and filter the whole
    /// cache for every insert once a large selection pins more entries than the limit.
    internal func cacheResolvedTracks(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if resolvedTrackCache.count > resolvedCacheLimit {
            var keepIDs = selectedTrackIDs
            keepIDs.formUnion(queueTracksByID.keys)
            if let currentTrack { keepIDs.insert(currentTrack.id) }
            resolvedTrackCache = resolvedTrackCache.filter { keepIDs.contains($0.key) }
            // A long queue or selection keeps them all. Then looking through them again for every rating is of no use.
            resolvedCacheLimit = max(2_500, resolvedTrackCache.count + 1_000)
            resolvedCacheEvictions += 1
        }
        for track in tracks { resolvedTrackCache[track.id] = track }
    }

    /// Puts changed rows over the older copies this window holds. Every window has its own, and an edit made from an old
    /// copy would take back what was changed since.
    private func replaceKeptRows(with changed: [UUID: Track], queuedIDs: Set<UUID>) {
        keptRowsRevision &+= 1
        cacheResolvedTracks(changed.values.filter {
            resolvedTrackCache[$0.id] != nil
                || (isVirtualizedLibraryMode && (selectedTrackIDs.contains($0.id) || queuedIDs.contains($0.id)))
        })
        if !resolvedSelectedTracks.isEmpty {
            var patchedSelection = resolvedSelectedTracks
            Self.replaceTracks(in: &patchedSelection, with: Array(changed.values), appendingMissing: false)
            resolvedSelectedTracks = patchedSelection
        }
    }

    /// Songs that left the library leave the selection and the kept rows of this window. Otherwise its inspector would
    /// still show them, and an edit there would bring them back.
    private func forgetSongs(_ ids: Set<UUID>) {
        for id in ids { resolvedTrackCache.removeValue(forKey: id) }
        if !resolvedSelectedTracks.isEmpty {
            resolvedSelectedTracks = resolvedSelectedTracks.filter { !ids.contains($0.id) }
        }
        if !selectedTrackIDs.isDisjoint(with: ids) { selectedTrackIDs.subtract(ids) }
    }

    /// Rows kept across a reload may be older than the database, so they are read again, for every window.
    private func readKeptRowsAgain() async {
        let windows = [self] + secondaryWindowStates.allObjects
        var ids = Set(queueTracksByID.keys)
        for window in windows {
            ids.formUnion(window.resolvedTrackCache.keys)
            ids.formUnion(window.resolvedSelectedTracks.map(\.id))
        }
        guard !ids.isEmpty else { return }
        let generation = activeLibraryGeneration
        var rows: [Track] = []
        // As below: a change that lands during the read is newer than these rows.
        for _ in 0..<Self.libraryReadAttempts {
            let revision = libraryDataRevision
            guard let read = try? await database.fetchTracks(ids: Array(ids)) else { return }
            guard activeLibraryGeneration == generation else { return }
            rows = read
            if libraryDataRevision == revision { break }
        }
        guard !rows.isEmpty else { return }
        let rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        patchQueueTracks(with: rowsByID, queuedIDs: [])
        for window in windows { window.replaceKeptRows(with: rowsByID, queuedIDs: []) }
    }

    /// The edit of `draft`, put onto the rows the library holds now. Copies in memory can be older.
    /// Songs that were removed from the library since are left out; saving them would bring them back, without their playlists.
    func commitPayload(of draft: InspectorTagsDraftSnapshot) async -> (tracks: [Track], operationName: String)? {
        let ids = draft.heldTracks.map(\.id)
        if ids.count > Self.longEdit {
            // Worked out away from the main thread. If anything was rated, edited or saved meanwhile, it starts again.
            for _ in 0..<3 {
                let revision = libraryDataRevision
                guard let read = try? await database.fetchTracksAndWriteCount(ids: ids, includeBlobs: false) else { break }
                let rows = read.tracks + rowsInMemory(of: ids, besides: read.tracks)
                let payload = await Self.workedOut(awayFromMain: true) {
                    let rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    return draft.onlySongs(in: rowsByID).buildCommitPayload(tracksByID: rowsByID)
                }
                await onLongEditWorkedOutForTesting?()
                let writes = try? await database.writeCount()
                if writes == read.writes, libraryDataRevision == revision { return payload }
            }
        }
        let fresh = try? await database.fetchTracks(ids: ids)
        var rows = Dictionary((fresh ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if rows.count < ids.count {
            for id in ids where rows[id] == nil { rows[id] = tracksByID[id] ?? resolvedTrackCache[id] }
        }
        return (fresh == nil ? draft : draft.onlySongs(in: rows)).buildCommitPayload(tracksByID: rows)
    }

    /// Replaces tracks in place, optionally appending the ones not already present, in one pass.
    nonisolated static func replaceTracks(
        in tracks: inout [Track],
        with replacements: [Track],
        appendingMissing: Bool
    ) {
        // The usual case, one song: comparing its ID is much cheaper than looking up every song of the library.
        if replacements.count == 1, let replacement = replacements.first {
            if let index = tracks.indices.first(where: { tracks[$0].id == replacement.id }) {
                tracks[index] = replacement
            } else if appendingMissing {
                tracks.append(replacement)
            }
            return
        }
        var pending = Dictionary(replacements.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for index in tracks.indices {
            guard !pending.isEmpty else { return }
            if let replacement = pending.removeValue(forKey: tracks[index].id) {
                tracks[index] = replacement
            }
        }
        guard appendingMissing, !pending.isEmpty else { return }
        for track in replacements {
            if let added = pending.removeValue(forKey: track.id) {
                tracks.append(added)
            }
        }
    }

    /// How the table of a large library, which reads its rows from the database, shows an edit.
    public enum LargeLibraryRefresh {
        case readAgain
        /// Only ratings or loved marks changed: the rows stay visible and show the new value at once.
        case listeningMarks(saved: Bool)
        /// Only saved play counts changed.
        case playCounts

        var changesOnlyMarks: Bool {
            if case .readAgain = self { return false }
            return true
        }
    }

    /// Changes `tracks` in every in-memory copy and returns the changed tracks. Starts from the latest
    /// copy of each, so an edit made while the caller was waiting is not lost.
    /// See `LargeLibraryRefresh` for `refresh`.
    @discardableResult
    internal func updateTracksInMemory(
        _ tracks: [Track],
        refresh: LargeLibraryRefresh = .readAgain,
        _ change: (inout Track) -> Void
    ) -> [Track] {
        let updated = tracks.map { track in
            var latest = tracksByID[track.id] ?? resolvedTrackCache[track.id] ?? track
            change(&latest)
            return latest
        }
        cacheResolvedTracks(updated)
        applyUpsertedTracks(updated, refresh: refresh)
        return updated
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

    /// The selected songs, all of them and in the order of the list. Of a large library `selectedTracks` knows a new
    /// selection only a moment later; until then it holds none of its songs, or some.
    func completeSelectedTracks() async -> [Track] {
        let ids = await awaitResolvedSelectedTrackIDs()
        let known = selectedTracks
        return known.count >= ids.count ? known : await resolveOrderedTracks(matching: ids)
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
        let capturedRevision = keptRowsRevision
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
                // Loaded copies first, then only the missing rows from the database, in on-screen order.
                // Select All can cover a whole large library, so the lookups run off the main thread.
                guard let loaded = self.map({ [$0.tracksByID, $0.queueTracksByID, $0.resolvedTrackCache] }) else { return }
                let ids = orderedIDs
                resolved = await Task.detached(priority: .userInitiated) {
                    var found: [UUID: Track] = [:]
                    found.reserveCapacity(ids.count)
                    var missing: [UUID] = []
                    for id in ids {
                        if let track = loaded[0][id] ?? loaded[1][id] ?? loaded[2][id] {
                            found[id] = track
                        } else {
                            missing.append(id)
                        }
                    }
                    if !missing.isEmpty, let fetched = try? await db.fetchTracks(ids: missing) {
                        for track in fetched { found[track.id] = track }
                    }
                    return ids.compactMap { found[$0] }
                }.value
            }

            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.selectedTrackIDs == targetSet,
                      self.virtualizedActiveSortSpec == capturedSort,
                      self.searchQuery == capturedQuery,
                      self.virtualizedActiveSourceID == capturedSourceID else { return }
                // Edited while this was read: the copies here are newer.
                let newest = self.keptRowsRevision == capturedRevision
                    ? resolved
                    : resolved.map { self.resolvedTrackCache[$0.id] ?? $0 }
                self.cacheResolvedTracks(newest)
                self.resolvedSelectedTracks = newest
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
        let ordered = await songsUnlessStopped {
            await resolveOrderedTracks(matching: ids, sort: sort, query: query, sourceID: sourceID)
        }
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

    /// Resolves a queued track from `tracksByID`, `queueTracksByID`, `scratchTracksByID`, or `resolvedTrackCache`.
    public func queuedTrack(for id: UUID) -> Track? {
        tracksByID[id] ?? queueTracksByID[id] ?? scratchTracksByID[id] ?? resolvedTrackCache[id]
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

    func desiredQueueHydrationIDs(around focusIndex: Int? = nil) -> [UUID] {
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
    func startQueueHydrationBatch(around focusIndex: Int? = nil) -> [Task<Void, Never>] {
        guard !queueTrackIDs.isEmpty else {
            queueHydrationTask?.cancel()
            queueHydrationTask = nil
            inFlightQueueHydrationIDs.removeAll()
            inFlightQueueHydrationBatchByID.removeAll()
            if !queueTracksByID.isEmpty { queueTracksByID = [:] }
            return []
        }

        let targetIDs = desiredQueueHydrationIDs(around: focusIndex)
        var nextMap = queueTracksByID
        // Only another queue can have lost songs. The next song leaves the queue as it is.
        if focusIndex == nil, tidiedQueueMutationRevision != queueMutationRevision {
            if !nextMap.isEmpty {
                let activeSet = queueTrackIDSet()
                nextMap = nextMap.filter { activeSet.contains($0.key) }
                queueTidyCount += 1
            }
            tidiedQueueMutationRevision = queueMutationRevision
        }
        var hasMore = nextMap.count != queueTracksByID.count
        var missing: [UUID] = []
        var overlappingTasks: [Task<Void, Never>] = []
        var seenBatchTokens = Set<UInt64>()

        for id in targetIDs {
            if nextMap[id] != nil { continue }
            if let cached = tracksByID[id] ?? resolvedTrackCache[id] {
                nextMap[id] = cached
                hasMore = true
            } else if inFlightQueueHydrationIDs.contains(id) {
                if let entry = inFlightQueueHydrationBatchByID[id],
                   seenBatchTokens.insert(entry.token).inserted {
                    overlappingTasks.append(entry.task)
                }
            } else {
                missing.append(id)
            }
        }
        if nextMap.count > 2_000 {
            var keepIDs = Set(targetIDs)
            if let currentID = currentTrack?.id { keepIDs.insert(currentID) }
            let pruned = nextMap.filter { keepIDs.contains($0.key) }
            if pruned.count != nextMap.count {
                nextMap = pruned
                hasMore = true
            }
        }
        if hasMore {
            queueTracksByID = nextMap
        }
        guard !missing.isEmpty else {
            return overlappingTasks
        }

        nextQueueHydrationBatchToken &+= 1
        let token = nextQueueHydrationBatchToken
        let batchIDs = missing
        let capturedQueueRevision = queueMutationRevision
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
            let liveQueueIDs: Set<UUID>? = (self.queueMutationRevision == capturedQueueRevision) ? nil : self.queueTrackIDSet()
            var merged = self.queueTracksByID
            var accepted: [Track] = []
            accepted.reserveCapacity(fetched.count)
            var didChange = false
            for track in fetched {
                if let liveQueueIDs, !liveQueueIDs.contains(track.id) { continue }
                accepted.append(track)
                if merged[track.id] != track {
                    merged[track.id] = track
                    didChange = true
                }
            }
            if !accepted.isEmpty {
                self.cacheResolvedTracks(accepted)
            }
            if merged.count > 2_000 {
                var keepIDs = Set(self.desiredQueueHydrationIDs(around: focusIndex))
                if let currentID = self.currentTrack?.id { keepIDs.insert(currentID) }
                let pruned = merged.filter { keepIDs.contains($0.key) }
                if pruned.count != merged.count {
                    merged = pruned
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
        if let primary = primaryState {
            if let focusIndex {
                primary.scheduleQueueTracksHydration(around: focusIndex)
            }
            return
        }
        _ = startQueueHydrationBatch(around: focusIndex)
    }

    public func resolveFullTrack(id: UUID) async -> Track? {
        if let cached = tracksByID[id] ?? queueTracksByID[id] ?? scratchTracksByID[id] ?? resolvedTrackCache[id] { return cached }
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
            if !isSecondaryWindow, oldValue?.id != currentTrack?.id
                || oldValue?.filePath != currentTrack?.filePath
                || oldValue?.dateModified != currentTrack?.dateModified
                || oldValue?.fileSize != currentTrack?.fileSize
                || oldValue?.cueStartSeconds != currentTrack?.cueStartSeconds
                || oldValue?.cueEndSeconds != currentTrack?.cueEndSeconds {
                scheduleUnifiedWaveformLoad(for: currentTrack)
            }
            if !isSecondaryWindow, let song = currentTrack, let playing = playbackEngine.currentTrack, playing.id == song.id,
               playing.filePath != song.filePath {
                playbackEngine.songFileDidMove(song)
            }
            if oldValue?.artworkHash != currentTrack?.artworkHash {
                refreshStudioArtwork()
            }
            if oldValue?.id != currentTrack?.id {
                lyricsSyncOffsetSeconds = 0.0
                lastTriggeredBookletAnchorID = nil
                rebuildCachedBookletAnchors()
                refreshBookmarksForCurrentTrack()
                refreshPracticeLoopsForCurrentTrack()
                refreshTrackMarginaliaForCurrentTrack()
                syncNightContourInputsToEngine()
                handleAlbumSessionCurrentTrackChanged(currentTrack)
                handleCursorFollowsPlaybackIfNeeded(newTrack: currentTrack)
            }
            if let waiting = placeToStart, waiting.trackID != currentTrack?.id {
                // The waiting song left the library or another one is on the player. Its place must not stay beside no song.
                placeToStart = nil
                if currentTrack == nil { playbackProgress.currentTimeSeconds = 0 }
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
    /// Set while macOS mutes the current output, or has its volume at zero. SonoKeep's own volume cannot help then.
    @Published public internal(set) var systemOutputSilence: SystemOutputSilence?
    private var silentOutputWarningTask: Task<Void, Never>?
    var isHandingVolumeToMac = false
    /// The silent output that was already pointed out, until it can be heard again.
    private var warnedSilentOutputUID: String?
    @Published public var volume: Float = 1.0 {
        didSet {
            guard !isSyncingFromPrimary else { return }
            if let primary = primaryState {
                if primary.volume != volume { primary.volume = volume }
            } else {
                playbackEngine.volume = volume
                turnRadioToAppVolume()
                syncNightContourInputsToEngine()
                noteVolumeSet()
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
                turnRadioToAppVolume()
            }
        }
    }
    /// Shuffle, repeat, the volume and the chosen output for the next start, and what of it is in the file.
    var keptPlayerSettings = KeptPlayerSettings()
    var writtenPlayerSettings = KeptPlayerSettings()
    /// The volume is being set from the last session, and not by the listener.
    var isTakingKeptVolume = false
    /// The volume was taken from the last session, and the listener has not set it since.
    var isVolumeFromLastTime = false
    /// The chosen output, when it was not connected at the start, until it is used again.
    var outputToComeBack: String?
    /// The volume slider and Mute mean everything that is heard, the radio too.
    private func turnRadioToAppVolume() {
        internetRadioPlayer.appVolume = isMuted ? 0 : AudioPlaybackEngine.perceptualVolumeToLinear(volume)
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
                invalidateAlbumShuffleMetaFetch()
                queueManager.setShuffleMode(shuffleMode, tracksByID: tracksByID)
                syncQueueSnapshot()
                ensureAlbumShuffleMetadataLoadedIfNeeded()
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
    @Published public var queueTrackIDs: [UUID] = [] {
        didSet {
            queueMutationRevision &+= 1
            cachedQueueTrackIDSet = nil
        }
    }
    internal private(set) var queueMutationRevision: UInt64 = 0
    /// The queue of the last session was looked for. Before that the one of now must not take its place in the file.
    var hasTakenKeptQueue = false
    /// What is in the file of the queue, or on its way there.
    var writtenQueue: (url: URL, queue: KeptQueue)?
    private var cachedQueueTrackIDSet: Set<UUID>?
    private var albumShuffleMetaTask: Task<Void, Never>?
    private var albumShuffleMetaGeneration: UInt64 = 0

    internal func invalidateAlbumShuffleMetaFetch() {
        albumShuffleMetaGeneration &+= 1
        albumShuffleMetaTask?.cancel()
        albumShuffleMetaTask = nil
    }

    /// Ensures every track in the active queue has album-shuffle metadata when `.albums` shuffle is active.
    /// Resolves any already-cached tracks synchronously, then loads remaining missing rows from SQLite asynchronously.
    internal func ensureAlbumShuffleMetadataLoadedIfNeeded() {
        guard primaryState == nil, shuffleMode == .albums else { return }
        let missing = queueManager.missingAlbumMetaIDs()
        guard !missing.isEmpty else { return }

        var fromMemory: [UUID: PlayQueueManager.TrackAlbumMeta] = [:]
        var stillMissing: [UUID] = []
        for id in missing {
            if let track = tracksByID[id] ?? queueTracksByID[id] ?? resolvedTrackCache[id] ?? scratchTracksByID[id] {
                fromMemory[id] = PlayQueueManager.TrackAlbumMeta.make(
                    id: track.id,
                    album: track.album,
                    albumArtistDisplay: track.albumArtistDisplay,
                    discNumber: track.discNumber,
                    trackNumber: track.trackNumber
                )
            } else {
                stillMissing.append(id)
            }
        }
        if !fromMemory.isEmpty {
            if queueManager.reapplyAlbumShuffleIfNeeded(meta: fromMemory) {
                syncQueueSnapshot()
                preloadNextInEngine()
            }
        }
        guard !stillMissing.isEmpty else { return }

        invalidateAlbumShuffleMetaFetch()
        let gen = albumShuffleMetaGeneration
        let capturedQueueRevision = queueMutationRevision
        let capturedLibraryGen = activeLibraryGeneration
        let db = database
        albumShuffleMetaTask = Task(priority: .userInitiated) { [weak self] in
            guard let fetched = try? await db.fetchQueueAlbumMeta(ids: stillMissing) else { return }
            guard !Task.isCancelled, let self else { return }
            guard self.albumShuffleMetaGeneration == gen,
                  self.queueMutationRevision == capturedQueueRevision,
                  self.activeLibraryGeneration == capturedLibraryGen,
                  self.shuffleMode == .albums else {
                return
            }
            self.albumShuffleMetaTask = nil
            guard !fetched.isEmpty else { return }
            if self.queueManager.reapplyAlbumShuffleIfNeeded(meta: fetched) {
                self.syncQueueSnapshot()
                self.preloadNextInEngine()
            }
        }
    }

    internal func queueTrackIDSet() -> Set<UUID> {
        if let cached = cachedQueueTrackIDSet {
            return cached
        }
        let built = Set(queueTrackIDs)
        cachedQueueTrackIDSet = built
        return built
    }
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
    var pendingFirstTagEditCompletion: (@MainActor (Bool) -> Void)?
    @Published public var activeCoverPreview: CoverMatchPreviewModel?
    public var activeCoverPreviewOnApplied: (() -> Void)? = nil
    internal var undoTransactionStackByManager: [ObjectIdentifier: [UUID]] = [:]
    var pendingAfterRestoreCallbacks: [UUID: @MainActor () -> Void] = [:]
    // Keep failed journal edits available when the inspector is closed or selection changes.
    var unsavedAlbumNotes: [String: AlbumNoteRecord] = [:]

    public struct QueueReplacementUndoSnapshot: Sendable, Equatable {
        public let queueSnapshot: PlayQueueSnapshot
        public let playbackTimeSeconds: Double
        public let wasPlaying: Bool
        /// Tells the replacements apart, so that each step back in Edit > Undo brings back its own queue.
        let mark: QueueEditMark
    }

    struct QueuePlace: Sendable, Equatable {
        let index: Int?
        let songLeftQueue: Bool
        let songID: UUID?
    }

    private var queuePlace: QueuePlace {
        QueuePlace(index: queueManager.currentIndex, songLeftQueue: queueManager.snapshot().currentLeftQueue == true, songID: currentTrack?.id)
    }

    public struct QueueMutationUndoEntry: Sendable, Equatable {
        public let actionName: String
        public let queueSnapshot: PlayQueueSnapshot
        /// The queue this entry leads away from. When it is another one by now, only the difference is applied.
        let queueBefore: [UUID]
        /// Where that queue stood. When it stands there still, nothing has been played in between.
        let placeBefore: QueuePlace
        public let playbackTimeSeconds: Double
        public let wasPlaying: Bool
        /// The same for an edit and its way back, so Edit > Undo and the queue's own buttons mean the same edit.
        let mark: QueueEditMark
    }

    final class QueueEditMark: NSObject, Sendable {}

    @Published public var toast: ToastNotification?
    public var toastActionHandler: (@MainActor () -> Void)? = nil
    private var toastTimer: Task<Void, Never>?
    private var silentOutputToastID: UUID?
    @Published public private(set) var lastReplacedQueueSnapshot: QueueReplacementUndoSnapshot?
    @Published public private(set) var canUndoQueueMutation: Bool = false
    @Published public private(set) var canRedoQueueMutation: Bool = false
    @Published public private(set) var lastQueueUndoActionName: String? = nil
    @Published public private(set) var savedListeningSessions: [SavedQueue] = []
    @Published public private(set) var activeListeningSessionID: UUID? = nil
    private var queueUndoStack: [QueueMutationUndoEntry] = []
    private var queueRedoStack: [QueueMutationUndoEntry] = []
    /// Every replaced queue that Edit > Undo or Edit > Redo still knows.
    private let replacedQueueMarks = NSHashTable<QueueEditMark>.weakObjects()

    // MARK: - SonoKeep v2 State (Devices, Radio, Output Popover, Inbox Albums, Playback Purity)
    @Published public var pairedDevices: [PairedDeviceDescriptor] = []
    @Published public var activeRadioSeedTrack: Track? = nil
    @Published public var showAudioOutputPopover: Bool = false {
        didSet { if showAudioOutputPopover { leaveTheater() } }
    }
    @Published public var inboxWatchAlbumCount: Int = 0
    @Published public var latestYearInReviewReport: YearInReviewReport? = nil

    // O(1) cached sidebar flags (P1-27: avoid scanning 500k allTracks on every sidebar body render)
    var cachedClassicalCheckRevision: Int = -1
    var cachedHasClassicalTracksValue: Bool = false
    var cachedInboxCountRevision: Int = -1
    var cachedInboxSourceAlbumCountValue: Int = 0

    /// Read from the database while a large library is not in memory. Without it the Classical row and the Inbox number
    /// would appear only after some page had loaded every song.
    @Published var sidebarFacts = LibraryDatabase.SidebarFacts()

    private func readSidebarFacts() {
        let database = database, generation = activeLibraryGeneration
        let inboxes = sources.filter(\.isInbox).map(\.id)
        Task { [weak self] in
            // The first songs of the list go first.
            try? await Task.sleep(for: .milliseconds(400))
            guard let facts = try? await database.fetchSidebarFacts(inboxSourceIDs: inboxes),
                  let self, activeLibraryGeneration == generation, sidebarFacts != facts else { return }
            sidebarFacts = facts
        }
    }

    public var hasClassicalTracks: Bool {
        if let primaryState { return primaryState.hasClassicalTracks }
        if isVirtualizedLibraryMode, allTracks.isEmpty { return sidebarFacts.hasClassicalTracks }
        if cachedClassicalCheckRevision != libraryDataRevision {
            cachedClassicalCheckRevision = libraryDataRevision
            cachedHasClassicalTracksValue = allTracks.contains(where: Self.isClassical)
        }
        return cachedHasClassicalTracksValue
    }

    private nonisolated static func isClassical(_ track: Track) -> Bool {
        !track.composers.isEmpty
            || !(track.work?.isEmpty ?? true)
            || track.genres.contains(where: { $0.localizedCaseInsensitiveContains("classical") })
    }

    // MARK: - Memoized Library Projections & Lazy Discovery State
    var cachedAlbums: [AlbumSummary] = []
    var cachedAlbumsRevision: Int = -1
    var cachedClassicalWorks: [ClassicalWorkSummary] = []
    var cachedClassicalRevision: Int = -1
    var cachedFolderTree: [FolderTreeNode] = []
    var cachedFolderTreeRevision: Int = -1
    internal struct SelectedTracksCacheKey: Equatable {
        let selectionRevision: Int
        let displayedRevision: Int
        let libraryRevision: Int
        let resolvedRevision: Int
        let displayedCount: Int
        let allCount: Int
        let tracksByIDCount: Int
        let queueTracksCount: Int
        let resolvedCacheCount: Int
    }
    internal var cachedSelectedTracksKey: SelectedTracksCacheKey? = nil
    internal var cachedSelectedTracksValue: [Track] = []
    internal var cachedShortcutAssignmentsInput: [String: ShortcutAssignment]? = nil
    internal var cachedResolvedShortcutAssignments: [SonoKeepCommandID: ShortcutAssignment] = [:]
    internal var cachedDestinationUnfilteredCount: Int = 0
    internal var suppressDisplayedTracksRecompute: Bool = false
    /// True while `displayedTracks` is the finished list for the pages that share the whole library with the current
    /// filters and order, so going from one of them to another needs no new filtering and sorting.
    private var listHoldsWholeLibrary = false
    /// All songs in the order of the song list, without a search or filter. A page that shows the whole library gets it
    /// back at once after a page that does not, for example All Tracks, a playlist or Albums. Gone as soon as `allTracks` changes.
    private var wholeList: (songs: [Track], sort: TrackSortSpec, virtualTags: [VirtualTagDefinition])?
    /// `wholeList` as it was before ratings, loved marks or plays, and the songs that have them. These do not change the
    /// order, so the new list is the old one with the new songs in it.
    private var markedList: (songs: [Track], sort: TrackSortSpec, virtualTags: [VirtualTagDefinition], changed: [UUID: Track])?
    /// How often a long list was filtered and sorted from the start.
    private(set) var longListSorts = 0

    @Published public internal(set) var bookletAvailabilityRevision: Int = 0
    internal var bookletAvailabilityCache: [String: Bool] = [:]
    internal var bookletAvailabilityOrder: [String] = []
    internal var bookletProbeInFlightPaths: Set<String> = []
    internal static let maxBookletAvailabilityCacheEntries: Int = 256

    public internal(set) var displayedTracksRevision: Int = 0
    @Published public internal(set) var libraryDataRevision: Int = 0 {
        didSet {
            if !(primaryState ?? self).lastLibraryRefreshKind.changesOnlyMarks { songFactsRevision &+= 1 }
        }
    }
    /// Rises with `libraryDataRevision`, but not for ratings, loved marks and play counts. Lists of genres or years follow this one.
    private(set) var songFactsRevision = 0
    @Published public var missingTracksCache: [Track] = []
    @Published public var isHealthScanning: Bool = false
    var needsHealthScanAgain = false
    var outputDiscoveryRefCount: Int = 0
    internal var filterTask: Task<Void, Never>?
    /// The page the list was last filled for. Until it is the open page, an empty list only means "not read yet".
    internal private(set) var listedDestination: SidebarDestination?
    var isListReady: Bool { listedDestination == destination }

    // MARK: - Internal Tasks & Callbacks
    public let launchOverrides: LaunchOverrides
    public private(set) var suppressOnboarding: Bool = false
    public let isSecondaryWindow: Bool
    public internal(set) var isUsingInMemoryDatabase: Bool
    @Published public internal(set) var databaseOpenError: String? = nil
    /// Set when the library file can't be read, so the window can offer a backup.
    @Published public var libraryRecoveryNotice: LibraryRecoveryNotice?
    var lastErrorTimestamp: Date? = nil
    internal weak var primaryState: AppState?
    var isSyncingFromPrimary: Bool = false
    var isRestoringSessionState: Bool = false
    var bootstrapTask: Task<Void, Never>?
    var hasCompletedBootstrap: Bool = false
    /// False until the library was read once after launch. Until then nobody knows whether it is empty.
    @Published var hasReadLibrary: Bool = false
    var hasAppliedLaunchOverrides: Bool = false
    var pendingStartingViewPickerAfterSheetDismissal: Bool = false

    internal var searchDebounceTask: Task<Void, Never>?
    internal var sessionStatePersistTask: Task<Void, Never>?
    private var customAudioProfilesWriteTask: Task<Void, Never>?
    internal var studioPersistence: Task<Void, Never>?
    internal var preferencesPersistTask: Task<Void, Never>?
    internal var debouncedSavePreferencesTask: Task<Void, Never>?
    internal var pendingSharedNowPlayingSnapshot: SharedNowPlayingSnapshot? = nil
    internal var sharedNowPlayingWriteTask: Task<Void, Never>? = nil
    private var coverAskedForControlCenter: String?
    internal var activeLayoutPersistTask: Task<Void, Never>?
    internal var savedLayoutsTask: Task<Void, Never>?
    internal var watcherTask: Task<Void, Never>?
    internal var backupTask: Task<Void, Never>?
    /// A failed automatic backup is said once, and again only after one that worked.
    internal var hasSaidFailedBackup = false
    var autoDJTopUpTask: Task<Void, Never>?
    var cancellables: Set<AnyCancellable> = []
    var activeSecurityScopedURLs: [UUID: URL] = [:]
    var lastSpotlightIndexingEnabled: Bool = true
    var scrobbleTrackedTrackID: UUID?
    var hasScrobbledCurrentPlay: Bool = false
    /// When the current track started playing. Scrobbling services want this time, not the time of the report.
    var currentPlayStartedAt: Date? = nil
    var hasRecordedCurrentPlayEvent: Bool = false
    var currentPlayEventRecordedAt: Date? = nil
    var lastObservedPlaybackTime: Double = 0
    var accumulatedListenSeconds: Double = 0
    var integrityScanTask: Task<Void, Never>? = nil
    var sonicAnalysisTask: Task<Void, Never>? = nil
    @Published public var isAnalyzingSonicLibrary: Bool = false
    @Published public var sonicAnalysisCompleted: Int = 0
    @Published public var sonicAnalysisTotal: Int = 0
    @Published public var sonicAnalyzedTrackCount: Int = 0
    public var onToggleMiniPlayerRequested: (() -> Void)?
    public var onOpenBrowserWindowRequested: (() -> Void)?
    /// Opens the first window again after it was closed, also while others are open.
    public var onOpenFirstWindowRequested: (() -> Void)?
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

    /// For what somebody asks for in another window, such as Settings. What it opens belongs to the window that comes to the front.
    func bringBrowserWindowToFront() -> AppState {
        openOrFrontBrowserWindow()
        return musicRoot.windowInFront
    }

    /// For what only the first window can show, also after it was closed while another one stayed open.
    func bringFirstWindowToFront() {
        if let primary = primaryState { return primary.bringFirstWindowToFront() }
        NSApp?.activateAppCompat()
        if let hostWindow, hostWindow.isVisible || hostWindow.isMiniaturized {
            hostWindow.makeKeyAndOrderFront(nil)
        } else {
            onOpenFirstWindowRequested?()
        }
    }

    deinit {
        bootstrapTask?.cancel()
        filterTask?.cancel()
        searchDebounceTask?.cancel()
        sessionStatePersistTask?.cancel()
        debouncedSavePreferencesTask?.cancel()
        sharedNowPlayingWriteTask?.cancel()
        watcherTask?.cancel()
        backupTask?.cancel()
        autoDJTopUpTask?.cancel()
        autoDJActivationTask?.cancel()
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        needleDropTask?.cancel()
        fadeOutStopTask?.cancel()
        vaultIntegrityScanTask?.cancel()
        selectionResolutionTask?.cancel()
        pendingSelectionResolutionTask?.cancel()
        statusBarStatsTask?.cancel()
        largeLibraryHydrationTask?.cancel()
        queueHydrationTask?.cancel()
        for entry in inFlightQueueHydrationBatchByID.values {
            entry.task.cancel()
        }
        artworkSeedTask?.cancel()
        audioDeviceRefreshTask?.cancel()
        albumShuffleMetaTask?.cancel()
        silentOutputWarningTask?.cancel()
        integrityScanTask?.cancel()
        sonicAnalysisTask?.cancel()
        editionCompareTask?.cancel()
        masteringAtlasMeasureTask?.cancel()
        harmonicAnalysisTask?.cancel()
        harmonicFlowPlanTask?.cancel()
        studioLinkTelemetryIdleTask?.cancel()
        studioLinkTelemetryIdleTask = nil
        if let token = studioLinkTelemetryToken, let distributor = studioLinkTelemetryDistributor {
            distributor.removeObserver(token)
            studioLinkTelemetryToken = nil
            studioLinkTelemetryDistributor = nil
        }
        if let token = idleSleepActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            idleSleepActivityToken = nil
        }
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

        let initialTab = WorkspaceTab(title: String(localized: "All Tracks"), destination: .allTracks)
        self._tabs = Published(initialValue: [initialTab])
        self._activeTabID = Published(initialValue: initialTab.id)

        let fm = FileManager.default
        let resolvedDir: URL
        if let appDataDirectory {
            resolvedDir = appDataDirectory
        } else if let overrideDir = resolvedOverrides.dataDirectory {
            resolvedDir = overrideDir
        } else if NSClassFromString("XCTestCase") != nil {
            // Tests must never read or change the library of the person who runs them.
            resolvedDir = fm.temporaryDirectory.appendingPathComponent("SonoKeepTests-\(UUID().uuidString)", isDirectory: true)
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
               let doc = try? JSONDecoder().decodeStored(LibraryCatalogDocument.self, from: data),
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
                        initialRecoveryErr = String(localized: "Previous library \"\(active.name)\" at \(active.abbreviatedPath) was unavailable on launch; reopened Main Library.")
                        // Away with its drive, it is still the one that was open last.
                        if SafeTagWriter.isOnMissingDrive(candidateDir) { libraryToTryAgain = active.id }
                    }
                }
            }
            if initialActiveEntry == nil {
                let mainEntry = initialCatalogEntries.first(where: {
                    URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == resolvedDir.standardizedFileURL.path
                }) ?? LibraryCatalogEntry(name: String(localized: "Main Library"), directoryPath: resolvedDir.path)
                if !initialCatalogEntries.contains(where: { $0.id == mainEntry.id }) {
                    initialCatalogEntries.insert(mainEntry, at: 0)
                }
                initialActiveEntry = mainEntry
                initialLibraryDir = URL(fileURLWithPath: mainEntry.directoryPath, isDirectory: true)
            }
        } else {
            let memEntry = LibraryCatalogEntry(name: String(localized: "Main Library"), directoryPath: resolvedDir.path)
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
            // Opening writes to the file, so this comes first.
            let usedUntil = AppState.lastChange(ofLibraryAt: dbURL)
            do {
                self.database = try LibraryOpening.open(dbURL)
                self.libraryUsedUntil = usedUntil
                self.isUsingInMemoryDatabase = false
                self.databaseOpenError = nil
            } catch {
                // If an alternate library failed on launch, fall back to Main Library BEFORE deriving notes/snapshots paths!
                let fallbackURL = resolvedDir.appendingPathComponent("library.sqlite")
                if initialLibraryDir.standardizedFileURL.path != resolvedDir.standardizedFileURL.path,
                   let mainDB = try? LibraryOpening.open(fallbackURL) {
                    self.database = mainDB
                    self.activeLibraryDirectory = resolvedDir
                    self.isUsingInMemoryDatabase = false
                    self.databaseOpenError = nil
                    libraryToTryAgain = initialActiveEntry?.id
                    initialRecoveryErr = String(localized: "Could not open \"\(initialActiveEntry?.name ?? String(localized: "selected library"))\". \(error.plainText) The main library is open instead.")
                    if let mainMatch = initialCatalogEntries.first(where: {
                        URL(fileURLWithPath: $0.directoryPath).standardizedFileURL.path == resolvedDir.standardizedFileURL.path
                    }) {
                        initialActiveEntry = mainMatch
                    }
                } else {
                    self.database = try! LibraryDatabase(inMemory: true)
                    self.isUsingInMemoryDatabase = true
                    self.databaseOpenError = error.plainText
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
        self.internetRadioPlayer = InternetRadioPlayer()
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
        playbackEngine.setLibraryID(musicLibraryID)
        wireSubsystems()
        takeKeptPlayerSettings()
        keepQueueAfterChanges()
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

        let initialTab = WorkspaceTab(title: String(localized: "All Tracks"), destination: .allTracks)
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
        self.internetRadioPlayer = primary.internetRadioPlayer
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
        self.isABXBlindSessionActive = primary.isABXBlindSessionActive
        self.signalPath = primary.signalPath
        self.outputDevices = primary.outputDevices
        self.networkRenderers = primary.networkRenderers
        self.activeOutputDevice = primary.activeOutputDevice
        self.systemOutputSilence = primary.systemOutputSilence
        self.volume = primary.volume
        self.isMuted = primary.isMuted
        self.repeatMode = primary.repeatMode
        self.shuffleMode = primary.shuffleMode
        self.stopAfterCurrent = primary.stopAfterCurrent
        self.stopAfterCurrentAlbum = primary.stopAfterCurrentAlbum
        self.stopAfterTrackID = primary.stopAfterTrackID
        self.isNeedleDropActive = primary.isNeedleDropActive
        self.cursorFollowsPlayback = primary.cursorFollowsPlayback
        self.playbackFollowsCursor = primary.playbackFollowsCursor
        self.autoSkipLowRatedInShuffle = primary.autoSkipLowRatedInShuffle
        self.keepPlayingInMenuBarOnClose = primary.keepPlayingInMenuBarOnClose
        self.lyricsSyncOffsetSeconds = primary.lyricsSyncOffsetSeconds
        self.nightContourSettings = primary.nightContourSettings
        self.toneConsoleSettings = primary.toneConsoleSettings
        self.fineDigitalTrimDb = primary.fineDigitalTrimDb
        self.clippingMetrics = primary.clippingMetrics
        self.todayHearingDose = primary.todayHearingDose
        self.trackMarginalia = primary.trackMarginalia
        self.vaultLedgerEntries = primary.vaultLedgerEntries
        self.travelVaultPolicy = primary.travelVaultPolicy
        self.earMatchProbeConfig = primary.earMatchProbeConfig
        self.earMatchNotchPins = primary.earMatchNotchPins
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
        self.currentTrackPracticeLoops = primary.currentTrackPracticeLoops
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

    /// The same start as in `init(sharingPrimary:)`, with the layout as it was saved. A window that kept the built-in one
    /// showed the wrong columns, and the first change there wrote them over the saved layout.
    private func startWithLayout(of primary: AppState) {
        isSyncingFromPrimary = true
        defer { isSyncingFromPrimary = false }
        preferences.activeLayoutID = primary.preferences.activeLayoutID
        preferences.activeLayoutPreset = primary.preferences.activeLayoutPreset
        activeLayout = primary.activeLayout
        showColumnBrowser = primary.showColumnBrowser
        rightPanel = primary.rightPanel
        lastNonNoneRightPanel = primary.lastNonNoneRightPanel
        sortSpec = primary.sortSpec
    }

    /// Shows what the first window holds, now and after every change.
    private func follow<Value>(_ property: ReferenceWritableKeyPath<AppState, Value>, _ source: Published<Value>.Publisher) {
        source.sink { [weak self] value in self?[keyPath: property] = value }.store(in: &cancellables)
    }

    func bindToPrimary(_ primary: AppState) {
        // Work that always runs in the first window, whichever window it was asked for in, and its results.
        follow(\.unreadableSourceIDs, primary.$unreadableSourceIDs)
        follow(\.savedListeningSessions, primary.$savedListeningSessions)
        follow(\.activeListeningSessionID, primary.$activeListeningSessionID)
        follow(\.canUndoQueueMutation, primary.$canUndoQueueMutation)
        follow(\.canRedoQueueMutation, primary.$canRedoQueueMutation)
        follow(\.lastQueueUndoActionName, primary.$lastQueueUndoActionName)
        follow(\.isAnalyzingSonicLibrary, primary.$isAnalyzingSonicLibrary)
        follow(\.sonicAnalysisCompleted, primary.$sonicAnalysisCompleted)
        follow(\.sonicAnalysisTotal, primary.$sonicAnalysisTotal)
        follow(\.sonicAnalyzedTrackCount, primary.$sonicAnalyzedTrackCount)
        follow(\.sonicEnergyByTrackID, primary.$sonicEnergyByTrackID)
        follow(\.harmonicAnalysesByTrackID, primary.$harmonicAnalysesByTrackID)
        follow(\.isAnalyzingHarmonicLibrary, primary.$isAnalyzingHarmonicLibrary)
        follow(\.harmonicAnalysisProgress, primary.$harmonicAnalysisProgress)
        follow(\.masteringAtlasSummary, primary.$masteringAtlasSummary)
        follow(\.isMeasuringMasteringAtlas, primary.$isMeasuringMasteringAtlas)
        follow(\.masteringAtlasMeasureProgress, primary.$masteringAtlasMeasureProgress)
        follow(\.vaultLedgerEntries, primary.$vaultLedgerEntries)
        follow(\.isRunningVaultIntegrityScan, primary.$isRunningVaultIntegrityScan)
        follow(\.vaultIntegrityScanProgress, primary.$vaultIntegrityScanProgress)
        follow(\.isHealthScanning, primary.$isHealthScanning)
        follow(\.latestHealthReport, primary.$latestHealthReport)
        follow(\.latestDuplicateGroups, primary.$latestDuplicateGroups)
        follow(\.missingTracksCache, primary.$missingTracksCache)
        follow(\.activeAlbumSessionTracker, primary.$activeAlbumSessionTracker)
        follow(\.activeAlbumSessionPauseAtSideBreak, primary.$activeAlbumSessionPauseAtSideBreak)
        follow(\.heardInFullSessions, primary.$heardInFullSessions)
        follow(\.physicalEditions, primary.$physicalEditions)
        follow(\.physicalEditionLinksByEditionID, primary.$physicalEditionLinksByEditionID)
        follow(\.travelVaultPolicy, primary.$travelVaultPolicy)
        follow(\.earMatchNotchPins, primary.$earMatchNotchPins)
        follow(\.isEarMatchPreviewActive, primary.$isEarMatchPreviewActive)
        follow(\.isEQComparing, primary.$isEQComparing)
        follow(\.toneConsoleSettings, primary.$toneConsoleSettings)
        follow(\.autoSkipLowRatedInShuffle, primary.$autoSkipLowRatedInShuffle)
        follow(\.keepPlayingInMenuBarOnClose, primary.$keepPlayingInMenuBarOnClose)
        follow(\.preventIdleSleepDuringPlayback, primary.$preventIdleSleepDuringPlayback)
        follow(\.availableAudioUnits, primary.$availableAudioUnits)
        follow(\.isDiscoveringAudioUnits, primary.$isDiscoveringAudioUnits)
        follow(\.inboxWatchAlbumCount, primary.$inboxWatchAlbumCount)
        follow(\.lastBookmarkConfirmation, primary.$lastBookmarkConfirmation)
        follow(\.cursorFollowsPlayback, primary.$cursorFollowsPlayback)
        follow(\.playbackFollowsCursor, primary.$playbackFollowsCursor)
        follow(\.databaseOpenError, primary.$databaseOpenError)
        follow(\.isHydratingLargeLibrary, primary.$isHydratingLargeLibrary)
        follow(\.sidebarFacts, primary.$sidebarFacts)

        primary.$allTracks
            .dropFirst()
            .sink { [weak self] tracks in
                self?.allTracks = tracks
            }
            .store(in: &cancellables)

        primary.$isABXBlindSessionActive
            .dropFirst()
            .sink { [weak self] active in
                self?.isABXBlindSessionActive = active
            }
            .store(in: &cancellables)

        primary.internetRadioPlayer.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        primary.$isVirtualizedLibraryMode
            .dropFirst()
            .sink { [weak self] mode in
                self?.isVirtualizedLibraryMode = mode
            }
            .store(in: &cancellables)

        primary.songsByIDChanges
            .sink { [weak self] change in
                switch change {
                case .all(let map): self?.tracksByID = map
                case .replaced(let changed): self?.putIntoTracksByID(changed)
                }
            }
            .store(in: &cancellables)

        primary.$libraryDataRevision
            .dropFirst()
            .sink { [weak self, weak primary] rev in
                guard let self else { return }
                self.libraryDataRevision = rev
                if let primary, self.canUseVirtualizedMarksFastPath(for: primary.lastLibraryRefreshKind) {
                    if !primary.lastLibraryRefreshMarksAlreadyApplied {
                        self.virtualizedMarksRevision &+= 1
                    }
                    return
                }
                self.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)

        primary.$sources
            .dropFirst()
            .sink { [weak self] val in
                self?.sources = val
                self?.updateTabsAfterListsChanged()
                self?.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)

        primary.$manualPlaylists
            .dropFirst()
            .sink { [weak self] val in
                self?.manualPlaylists = val
                self?.updateTabsAfterListsChanged()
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
                self?.updateTabsAfterListsChanged()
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
            .sink { [weak self] val in
                guard let self else { return }
                if val == .stopped, self.playbackStatus != .stopped { self.selectionWhenStopped = self.selectedTrackIDs }
                self.playbackStatus = val
            }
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

        primary.$systemOutputSilence
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] val in self?.systemOutputSilence = val }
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

        primary.$stopAfterCurrentAlbum
            .dropFirst()
            .sink { [weak self] val in
                guard let self, self.stopAfterCurrentAlbum != val else { return }
                self.isSyncingFromPrimary = true
                self.stopAfterCurrentAlbum = val
                self.isSyncingFromPrimary = false
            }
            .store(in: &cancellables)

        primary.$stopAfterTrackID
            .dropFirst()
            .sink { [weak self] val in
                guard let self, self.stopAfterTrackID != val else { return }
                self.isSyncingFromPrimary = true
                self.stopAfterTrackID = val
                self.isSyncingFromPrimary = false
            }
            .store(in: &cancellables)

        primary.$isNeedleDropActive
            .dropFirst()
            .sink { [weak self] val in self?.isNeedleDropActive = val }
            .store(in: &cancellables)

        primary.$clippingMetrics
            .dropFirst()
            .sink { [weak self] val in self?.clippingMetrics = val }
            .store(in: &cancellables)

        primary.$nightContourSettings
            .dropFirst()
            .sink { [weak self] val in self?.nightContourSettings = val }
            .store(in: &cancellables)

        primary.$fineDigitalTrimDb
            .dropFirst()
            .sink { [weak self] val in self?.fineDigitalTrimDb = val }
            .store(in: &cancellables)

        primary.$todayHearingDose
            .dropFirst()
            .sink { [weak self] val in self?.todayHearingDose = val }
            .store(in: &cancellables)

        primary.$trackMarginalia
            .dropFirst()
            .sink { [weak self] val in self?.trackMarginalia = val }
            .store(in: &cancellables)

        primary.$lyricsSyncOffsetSeconds
            .dropFirst()
            .sink { [weak self] val in self?.lyricsSyncOffsetSeconds = val }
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

        primary.$currentTrackPracticeLoops
            .dropFirst()
            .sink { [weak self] val in self?.currentTrackPracticeLoops = val }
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
                self.forgetSelectionAndFilters()
                self.activeRadioSeedTrack = nil
                self.hasUnsavedInspectorChanges = false
                self.forgetUnsavedPages()
                self.discardPendingDeferredEditPrompts()
                self.invalidateAllRegisteredUndoManagers()
                self.resetWaveLStateForLibrarySwitch()
                self.recomputeDisplayedTracks()
            }
            .store(in: &cancellables)
    }

    /// What is selected, searched and filtered in this window, in every tab, belongs to the library that was open.
    func forgetSelectionAndFilters() {
        selectedTrackIDs = []
        cachedSelectedTracksKey = nil
        cachedSelectedTracksValue = []
        resolvedSelectedTracks = []
        resolvedTrackCache = [:]
        resolvedCacheLimit = 2_500
        searchQuery = ""
        focusFilter = FocusFilterState()
        metadataPivotFilters = []
        columnBrowserSelections = [:]
        extraFacetSelections = [:]
        var cleared = tabs
        for index in cleared.indices {
            cleared[index].searchQuery = ""
            cleared[index].focusFilter = FocusFilterState()
            cleared[index].metadataPivotFilters = []
            cleared[index].columnBrowserSelections = [:]
            cleared[index].extraFacetSelections = [:]
        }
        if cleared != tabs { tabs = cleared }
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

    func performBootstrap() async {
        defer {
            self.bootstrapTask = nil
            self.hasCompletedBootstrap = true
            if !self.hasReadLibrary { self.hasReadLibrary = true }
        }
        do {
            var loadedPrefs = try await database.fetchPreferences()

            var loadedLayouts = try await database.fetchSavedLayouts()
            if loadedLayouts.isEmpty {
                loadedLayouts = WorkspaceLayout.builtIns
            }
            await takeOverAlbumCoverSize(into: &loadedLayouts)

            var shouldPersistPreferences = false
            if !loadedPrefs.hasMigratedBuiltInInspectorDefaults {
                loadedPrefs.hasMigratedBuiltInInspectorDefaults = true
                shouldPersistPreferences = true
            }

            if !isUsingInMemoryDatabase {
                let migration = migrateLegacyCredentials(on: &loadedPrefs)
                self.unmigratedLegacyCredentials = migration.failedLegacy
                self.lastSavedCredentialValues = captureSyncedCredentialSnapshot(
                    from: loadedPrefs,
                    excludingFailedKeys: Set(migration.failedLegacy.keys)
                )
                if migration.hasScrubbablePlaintext {
                    shouldPersistPreferences = true
                }
            }

            if shouldPersistPreferences {
                try? await database.savePreferences(makeDiskSafePreferences(loadedPrefs))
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
            // A sleeping drive or a server that is gone answers after seconds. The library shows meanwhile; what works on
            // the folders themselves waits for the answer further down.
            let launchGeneration = activeLibraryGeneration
            let foldersFound = Task { @MainActor [weak self] () -> Bool in
                await self?.resolveSecurityScopedBookmarksForSources() ?? false
            }
            let access = keptAccess
            Task {
                _ = await foldersFound.value
                await access.open()
            }

            #if !MAC_APP_STORE
            _ = ExternalFFmpegBookmarkStore.shared.restoreBookmarkIfPresent()
            #endif
            self.playlistFolders = try await database.fetchPlaylistFolders()
            self.manualPlaylists = try await database.fetchManualPlaylists()
            self.smartPlaylists = try await database.fetchSmartPlaylists()
            loadPersistedCustomAudioProfiles()
            loadPersistedPairedDevices()
            await loadWaveNPreferencesAndState()

            if launchOverrides.scanFolderPath == nil && !launchOverrides.loadDemoLibrary {
                restoreSessionViewState(from: sanitizedPrefs)
            }
            // Windows that macOS opens again at launch are made before the layouts are read.
            if !hasCompletedBootstrap {
                for window in secondaryWindowStates.allObjects { window.startWithLayout(of: self) }
            }

            refreshInboxWatchBadgeInBackground()
            self.lastSpotlightIndexingEnabled = loadedPrefs.spotlightIndexingEnabled

            // Reading a large library takes seconds, and the first song can be started meanwhile. It must not sound without the
            // loudness, the equalizer and the speed of the settings. The rest follows in `applyPreferencesToEngines`.
            playbackEngine.applyPreferences(preferences, applyEQ: false)
            playbackEngine.playbackSpeedRate = preferences.playbackSpeedRate
            playbackEngine.preservePitchOnSpeedChange = preferences.preservePitchOnSpeedChange
            recomputeAutoEQRouting()
            await takeKeptOutput()

            await reloadTracksFromDatabase()
            await takeKeptQueue()
            reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
            reviewPromptManager.recordAppActiveDay()
            AppCommandBridge.shared.delegate = self

            // Yield to allow SwiftUI/AppKit to render the primary window before non-critical startup work
            await Task.yield()

            let startupWriter = self.safeTagWriter
            let holdingRoot = self.appDataDirectory.appendingPathComponent("TrashUndoHolding", isDirectory: true)
            Task.detached(priority: .background) {
                try? FileManager.default.removeItem(at: holdingRoot)
            }

            if !hasAppliedLaunchOverrides {
                hasAppliedLaunchOverrides = true
                if launchOverrides.scanFolderPath != nil { _ = await foldersFound.value }
                if let scanPath = launchOverrides.scanFolderPath {
                    if preferences.tagWritePolicy != .neverModifyFiles {
                        preferences.tagWritePolicy = .neverModifyFiles
                        try? await database.savePreferences(makeDiskSafePreferences(preferences))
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

            // With a folder there already, Quit came before its first songs were read. They come by themselves now.
            if !suppressOnboarding && !preferences.hasCompletedOnboarding && allTracks.isEmpty && libraryStats.totalTracks == 0 && sources.isEmpty {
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
                let dbByID = Dictionary(dbTxs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
            refreshPracticeLoopsForCurrentTrack()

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
            if !isUsingInMemoryDatabase {
                startAutoBackupLoop()
                // A paired iPhone finds this Mac without a visit to the Devices page. Without one, nothing goes on the network.
                Task { [weak self] in
                    _ = await foldersFound.value
                    await self?.startIPhoneSyncServerIfPaired()
                }
            }
            nowPlayingController.activate()

            // From here on the folders are open and at their new places: first the songs, then the watchers and their scans.
            let hasMoved = await foldersFound.value
            if activeLibraryGeneration == launchGeneration {
                if hasMoved { await reloadTracksFromDatabase() }
                readWaveformOfWaitingSong()
                startFolderWatchers()
                lookForNewFilesLater(generation: launchGeneration)
                // Audit #5: Run temp-file sweep & case-swap recovery at background priority with a 1-hour minimum age
                // so startup never blocks walking a NAS or large spinning drive.
                let startupManagedDirs = self.sources.compactMap { source -> URL? in
                    guard source.isOnline else { return nil }
                    return URL(fileURLWithPath: source.rootPath, isDirectory: true)
                }
                Task.detached(priority: .background) {
                    startupWriter.sweepLeftoverTempFiles(managedDirectories: startupManagedDirs, minimumAgeSeconds: 3600)
                }
            }
            if let databaseOpenError {
                await offerLibraryBackup(.cannotOpen(databaseOpenError))
            } else if let librarySwitchRecoveryError {
                // Another library is open than the one that was open last, for example because its drive is not connected.
                showToast(String(localized: "Library Could Not Be Opened"), detail: librarySwitchRecoveryError, isError: true, durationSeconds: 10)
            }
        } catch {
            await offerLibraryBackup(.cannotOpen(error.plainText))
        }
    }

    func wireSubsystems() {
        internetRadioPlayer.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        // Control Center, the keyboard and headphones show and control the station while the radio is on.
        internetRadioPlayer.$activeStation
            .combineLatest(internetRadioPlayer.$pausedStation, internetRadioPlayer.$liveTitle, internetRadioPlayer.$isPlaying)
            .dropFirst()
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateExternalNowPlaying()
                self?.updateDockProgressBadgeIfNeeded()
            }
            .store(in: &cancellables)

        // A station that is gone for good says so on its own page. On any other page the music just stopped.
        internetRadioPlayer.$lastError
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                guard let self else { return }
                let window = self.windowInFront
                guard window.destination != .radio || window.radioWorkspaceMode != .liveRadio
                        || window.isInNowPlaying || window.theaterPresented else { return }
                self.showToast(String(localized: "Playback Error"), detail: message, isError: true)
            }
            .store(in: &cancellables)

        // Mirror AudioPlaybackEngine published properties cleanly. `RunLoop.main` would hold these back while a menu is
        // open or a slider is dragged.
        playbackEngine.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                if status == .stopped, self.playbackStatus != .stopped { self.selectionWhenStopped = self.selectedTrackIDs }
                if status == .playing, self.playbackEngine.status == .playing, self.internetRadioPlayer.systemStation != nil { self.internetRadioPlayer.stop() }
                #if !MAC_APP_STORE
                let changesPause = status == .paused || (status == .playing && self.playbackStatus == .paused)
                #endif
                self.playbackStatus = status
                self.updateIdleSleepAssertionForCurrentPlaybackState()
                self.handleHearingDoseStatusChanged(status)
                guard !self.isABXBlindSessionActive && !self.playbackEngine.isPrivateABXAuditionActive else { return }
                // The button in the window saves the place itself. Media keys, unplugged headphones and the radio pause too.
                if status == .paused, let track = self.currentTrack { self.saveListeningState(of: track) }
                self.handleAlbumSessionPlaybackStatusChanged(status)
                self.updateExternalNowPlaying()
                self.updateDockProgressBadgeIfNeeded()
                #if !MAC_APP_STORE
                if status == .stopped && self.preferences.discordPresenceEnabled {
                    Task { await self.discordPresence.clearPresence() }
                } else if changesPause, self.preferences.discordPresenceEnabled, let track = self.currentTrack {
                    // Without it the time on Discord goes on through the pause, and is wrong after it.
                    let elapsed = self.playbackEngine.currentTimeSeconds
                    Task { await self.discordPresence.updatePresence(track: track, elapsedSeconds: elapsed, isPlaying: status == .playing) }
                }
                #endif
            }
            .store(in: &cancellables)

        // Restore gapless next-track preloading whenever an armed rehearsal practice loop disarms.
        playbackEngine.$armedPracticeLoop
            .map { $0 != nil }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isArmed in
                guard let self, !isArmed, self.playbackStatus != .stopped else { return }
                self.preloadNextInEngine()
            }
            .store(in: &cancellables)

        playbackEngine.$currentTimeSeconds
            .receive(on: DispatchQueue.main)
            .sink { [weak self] t in
                // The hidden track's time and length would give a blind test away, so the readouts keep the earlier values.
                guard let self,
                      !self.isABXBlindSessionActive,
                      !self.playbackEngine.isPrivateABXAuditionActive else { return }
                // A stopped engine says 0:00, but the song on the player waits at its own place.
                if self.placeToStart != nil, self.playbackEngine.status == .stopped { return }
                self.playbackProgress.currentTimeSeconds = t
                // Control Center counts on by itself, so it only needs telling about jumps such as a loop starting over.
                if abs(t - self.lastObservedPlaybackTime) > 1.5 {
                    self.nowPlayingController.updatePlaybackProgress(
                        elapsedSeconds: t,
                        status: self.playbackStatus,
                        playbackRate: self.playbackEngine.effectiveMediaTimeRate
                    )
                }
                self.checkScrobbleThresholdIfNeeded(elapsed: t)
                if let activeTrack = self.currentTrack {
                    let dur = max(self.playbackProgress.durationSeconds, activeTrack.effectiveDurationSeconds)
                    self.recordAlbumSessionProgress(trackID: activeTrack.id, positionSeconds: t, durationSeconds: dur)
                }
                self.handleWaveNPlaybackTimeTick(elapsed: t)
                self.updateDockProgressBadgeIfNeeded()
            }
            .store(in: &cancellables)

        playbackEngine.$playbackSpeedRate
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateExternalNowPlaying() }
            .store(in: &cancellables)

        playbackEngine.$durationSeconds
            .receive(on: DispatchQueue.main)
            .sink { [weak self] d in
                guard let self,
                      !self.isABXBlindSessionActive,
                      !self.playbackEngine.isPrivateABXAuditionActive else { return }
                self.playbackProgress.durationSeconds = d
            }
            .store(in: &cancellables)

        playbackEngine.$signalPath
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sp in
                guard let self,
                      !self.isABXBlindSessionActive,
                      !self.playbackEngine.isPrivateABXAuditionActive,
                      self.signalPath != sp else { return }
                self.signalPath = sp
            }
            .store(in: &cancellables)

        playbackEngine.$clippingMetrics
            .receive(on: DispatchQueue.main)
            .sink { [weak self] metrics in
                guard let self, !self.isBlindTestRunning else { return }
                if self.playbackProgress.clippingMetrics != metrics {
                    self.playbackProgress.clippingMetrics = metrics
                }
                let clippedFlipped = metrics.isClipped != self.clippingMetrics.isClipped
                let counterCleared = metrics.clippedSampleCount == 0 && self.clippingMetrics.clippedSampleCount > 0
                if clippedFlipped || counterCleared {
                    self.clippingMetrics = metrics
                }
            }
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
                self.noteOutputChange(to: dev?.uid)
                if self.activeOutputDevice?.uid != dev?.uid {
                    self.activeOutputDevice = dev
                    self.loadFineTrimForActiveOutputDeviceIfStored()
                }
                self.recomputeAutoEQRouting(outputDeviceOverride: .some(dev))
                self.warnSoonIfOutputIsSilent()
                // `$activeOutputDevice` reports before the engine's own values have changed.
                Task { @MainActor [weak self] in self?.syncRadioOutputDevice() }
            }
            .store(in: &cancellables)

        playbackEngine.systemOutputVolume.$level
            .map { $0 != nil }
            .combineLatest($activeOutputDevice.map { $0?.uid }, $volume.map { $0 < 1 })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handVolumeToMacIfNeeded() }
            .store(in: &cancellables)

        playbackEngine.$systemOutputSilence
            .removeDuplicates()
            .sink { [weak self] silence in
                guard let self else { return }
                self.systemOutputSilence = silence
                // Heard again: nothing left to say.
                if silence == nil, let shown = self.toast?.id, shown == self.silentOutputToastID { self.dismissToast() }
                if silence == nil { self.warnedSilentOutputUID = nil }
            }
            .store(in: &cancellables)

        internetRadioPlayer.$isPlaying
            .dropFirst()
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.warnSoonIfOutputIsSilent() }
            .store(in: &cancellables)

        playbackEngine.$status
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] status in
                self?.recomputeAutoEQRouting()
                if status == .playing { self?.warnSoonIfOutputIsSilent() }
            }
            .store(in: &cancellables)

        playbackEngine.$sleepTimer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] st in self?.sleepTimer = st }
            .store(in: &cancellables)

        playbackEngine.$abLoop
            .receive(on: DispatchQueue.main)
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
                self.endAlbumSessionOnInterrupt()
                let detail = failedTrack.map { "\($0.displayTitle): \(error.plainText)" }
                    ?? error.plainText
                self.showToast(String(localized: "Playback Error"), detail: detail, isError: true)
                if let failedTrack, failedTrack.id == self.queueManager.currentTrackID,
                   !self.stopAfterCurrent, !self.isBlindTestRunning, !self.editionCompareState.isAuditioning {
                    await self.advanceToNextPlayableTrack()
                }
            }
        }

        // A new output that cannot be opened, for one. Play goes on in the same song from where it stopped.
        playbackEngine.onRestartFailed = { [weak self] track, seconds, error in
            guard let self else { return }
            self.endAlbumSessionOnInterrupt()
            self.showToast(String(localized: "Playback Error"), detail: "\(track.displayTitle): \(error.plainText)", isError: true)
            if let shown = self.currentTrack, shown.id == track.id, self.queueManager.currentTrackID == track.id {
                self.wait(in: shown, at: seconds)
            }
        }

        playbackEngine.onReadError = { [weak self] failedTrack, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.unreadableTrackID = failedTrack?.id
                self.unreadableTrackPlace = failedTrack?.id == self.currentTrack?.id ? self.playbackEngine.liveCurrentTimeSeconds : 0
                let title = failedTrack.map { "“\($0.displayTitle)”" } ?? String(localized: "this song")
                self.showToast(String(localized: "Couldn’t read all of \(title)"), detail: error.plainText, isError: true)
            }
        }

        playbackEngine.onSleepTimerExpired = { [weak self] in
            // At once and not in the task: by then the stopped engine has reported 0:00.
            self?.savePlaceOfStoppedEngine()
            Task { @MainActor [weak self] in
                guard let self else { return }
                // With only the radio on, the engine reports the end as early as the fade-out has to begin.
                self.internetRadioPlayer.fadeOut(over: self.playbackEngine.sleepTimer.fadeOutSeconds, stopping: true)
                self.stopNeedleDrop()
                self.endAlbumSessionOnInterrupt()
            }
        }

        // The radio goes straight to the Mac's output. At once and not in a task: the next output is chosen right after this.
        playbackEngine.isOtherSoundOnOutput = { [weak self] in self?.internetRadioPlayer.isOn == true }
        playbackEngine.onOutputDeviceDisappeared = { [weak self] disconnectedName in
            guard let self, self.playbackEngine.pauseOnOutputDeviceDisconnect, self.internetRadioPlayer.isOn else { return }
            self.internetRadioPlayer.pause()
            let detail = disconnectedName.map { String(localized: "\($0) disconnected") } ?? String(localized: "Audio output disconnected")
            self.showToast(String(localized: "Playback Paused"), detail: detail)
        }

        playbackEngine.onOutputDeviceDisconnectedPause = { [weak self] disconnectedName in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let detail = disconnectedName.map { String(localized: "\($0) disconnected") } ?? String(localized: "Audio output disconnected")
                self.showToast(String(localized: "Playback Paused"), detail: detail)
            }
        }

        playbackEngine.onOutputDeviceLostStop = { [weak self] disconnectedName in
            // At once, before the time of the stopped engine arrives. Play goes on in the same song from where it stopped.
            if let self, !self.isABXBlindSessionActive {
                self.savePlaceOfStoppedEngine()
                let place = self.lastObservedPlaybackTime
                if place > 0, self.placeToStart == nil, let shown = self.currentTrack, self.queueManager.currentTrackID == shown.id {
                    self.wait(in: shown, at: place)
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.endAlbumSessionOnInterrupt()
                let detail = disconnectedName.map { String(localized: "\($0) disconnected — no fallback output available") }
                    ?? String(localized: "Audio output lost — no fallback output available")
                self.showToast(String(localized: "Playback Stopped"), detail: detail, isError: true)
            }
        }

        playbackEngine.onPrivatePreviewCompleted = { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isEarMatchPreviewActive {
                        self.isEarMatchPreviewActive = false
                    }
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.isEarMatchPreviewActive {
                        self.isEarMatchPreviewActive = false
                    }
                }
            }
        }

        AppleScriptBridge.liveSnapshotProvider = { [weak self] in
            self?.makeCurrentNowPlayingSnapshot()
        }
        AppleScriptBridge.playlistsProvider = { [weak self] in
            guard let self else { return [] }
            let manual = self.manualPlaylists.map { playlist in
                SonoKeepScriptPlaylist(id: playlist.id, name: playlist.name, isSmart: false) { playlist.trackIDs.count }
            }
            let smart = self.smartPlaylists.map { sp in
                SonoKeepScriptPlaylist(id: sp.id, name: sp.name, isSmart: true) { [weak self] in self?.scriptCount(of: sp) ?? 0 }
            }
            return manual + smart
        }
        AppleScriptBridge.selectionProvider = { [weak self] in
            guard let self else { return [] }
            return self.selectedTracks.map { SonoKeepScriptTrack(track: $0) }
        }
        AppleScriptBridge.trackExistsInActiveLibraryProvider = { [weak self] id in
            guard let self, !self.isSwitchingLibrary else { return false }
            if self.scratchTracksByID[id] != nil { return false }
            if self.tracksByID[id] != nil { return true }
            if self.resolvedTrackCache[id] != nil { return true }
            if self.currentTrack?.id == id { return true }
            if self.selectedTrackIDs.contains(id) { return true }
            return false
        }
        AppleScriptBridge.trackByIDProvider = { [weak self] id in
            guard let self, !self.isSwitchingLibrary else { return nil }
            if self.scratchTracksByID[id] != nil { return nil }
            if let track = self.tracksByID[id] ?? self.resolvedTrackCache[id] {
                return SonoKeepScriptTrack(track: track, specifierContext: .selection)
            }
            if let current = self.currentTrack, current.id == id {
                return SonoKeepScriptTrack(track: current, specifierContext: .selection)
            }
            if let selected = self.selectedTracks.first(where: { $0.id == id }) {
                return SonoKeepScriptTrack(track: selected, specifierContext: .selection)
            }
            return nil
        }
        AppleScriptBridge.tracksProvider = { [weak self] in
            guard let self, !self.isSwitchingLibrary else { return [] }
            let pool = !self.allTracks.isEmpty ? self.allTracks : self.displayedTracks
            return pool.map { SonoKeepScriptTrack(track: $0, specifierContext: .selection) }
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
        // NOTE: Network renderer discovery starts only from a "Find Network Speakers" button (beginOutputDiscovery())
        // and stops when that view closes, with zero idle Bonjour/SSDP sockets at rest.

        nowPlayingController.bind(
            to: playbackEngine,
            onPlay: { [weak self] in
                if self?.internetRadioPlayer.answer(.play) == true { return }
                Task { @MainActor in await self?.handlePlay() }
            },
            onTogglePlayPause: { [weak self] in
                if self?.internetRadioPlayer.answer(.toggle) == true { return }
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
        nowPlayingController.onSeek = { [weak self] seconds in self?.seek(to: seconds) }
        nowPlayingController.onPause = { [weak self] in
            if self?.internetRadioPlayer.answer(.pause) == true { return }
            Task { @MainActor in await self?.handlePause() }
        }
        nowPlayingController.onStop = { [weak self] in
            if self?.internetRadioPlayer.answer(.stop) == true { return }
            Task { @MainActor in await self?.handleStop() }
        }
    }

    // MARK: - Reload & Filtering
    /// How often a full read is repeated when the library keeps changing under it, for example during a scan.
    private static let libraryReadAttempts = 4

    public func reloadTracksFromDatabase() async {
        if let primary = primaryState {
            await primary.reloadTracksFromDatabase()
            return
        }
        lastOptimisticMarkTracks.removeAll(keepingCapacity: false)
        do {
            virtualizedTrackStore.invalidate()
            let stats = try await database.fetchLibraryStats()
            // The list was filled before the songs were read. Empty, it said "No Tracks" until they came.
            if stats.totalTracks > 0, allTracks.isEmpty, !isVirtualizedLibraryMode { listedDestination = nil }
            self.libraryStats = stats
            if !hasReadLibrary { hasReadLibrary = true }

            if stats.totalTracks > virtualizationThreshold {
                // Virtualized large-library mode: keep launch instant and RAM low on All Tracks / Recently Added / Source.
                // Non-virtualized views (Albums, Artists, Radio, Insights, Devices, etc.) hydrate on demand cleanly (P0-1).
                hydrationGeneration &+= 1
                largeLibraryHydrationTask?.cancel()
                largeLibraryHydrationTask = nil
                self.isHydratingLargeLibrary = false
                // Without the songs an open page is taken down, and with it what was typed and chosen there. It keeps
                // the old ones until the new ones are read.
                let keepsSongs = !allTracks.isEmpty && !isSwitchingLibrary
                    && ([self] + secondaryWindowStates.allObjects).contains { $0.pageNeedsEverySong }
                self.isVirtualizedLibraryMode = true
                if !keepsSongs {
                    if !self.allTracks.isEmpty { self.allTracks = [] }
                    if !self.tracksByID.isEmpty { self.tracksByID = [:] }
                    if !self.displayedTracks.isEmpty { self.displayedTracks = [] }
                }
                // Audit #1: Retain resolvedTrackCache entries for active playback, queue, and selection across reloads.
                let retainIDs = Set(queueTrackIDs)
                    .union(selectedTrackIDs)
                    .union(currentTrack.map { [$0.id] } ?? [])
                self.resolvedTrackCache = self.resolvedTrackCache.filter { retainIDs.contains($0.key) }
                if let ct = self.currentTrack { self.resolvedTrackCache[ct.id] = ct }
                await readKeptRowsAgain()
                showCurrentTrackAsSaved(currentTrack.flatMap { resolvedTrackCache[$0.id] })
                self.libraryDataRevision &+= 1
                await syncSkippedInAutomationCacheFromDB()
                if keepsSongs { await startLargeLibraryHydrationIfNeeded(again: true)?.value }
                recomputeDisplayedTracks()
                readSidebarFacts()
                refreshResolvedSelectedTracksIfNeeded()
                scheduleQueueTracksHydration()
                return
            }

            self.isVirtualizedLibraryMode = false
            self.virtualizedRowCount = 0
            var tracks: [Track] = []
            // A rating, edit or play that lands during the read is newer than these rows, so read them again.
            for _ in 0..<Self.libraryReadAttempts {
                let revision = libraryDataRevision
                tracks = try await database.fetchAllTracks(sort: sortSpec, limit: nil, offset: 0)
                if libraryDataRevision == revision { break }
            }
            self.allTracks = tracks
            var dict: [UUID: Track] = [:]
            dict.reserveCapacity(tracks.count)
            for t in tracks { dict[t.id] = t }
            self.tracksByID = dict
            showCurrentTrackAsSaved(currentTrack.flatMap { dict[$0.id] })
            let skippedIDs = Set(tracks.filter(\.isSkippedInAutomation).map(\.id))
            self.skippedInAutomationTrackIDs = skippedIDs
            queueManager.setSkippedInAutomationIDs(skippedIDs)
            queueManager.updateTrackMetadata(tracks)
            self.libraryDataRevision &+= 1
            recomputeDisplayedTracks()
        } catch {
            showToast(String(localized: "Database Read Error"), detail: error.plainText, isError: true)
        }
    }

    /// The player and the menus take the heart, the stars and the file from `currentTrack`. A sync, an import or a moved
    /// folder only changes the database.
    private func showCurrentTrackAsSaved(_ saved: Track?) {
        guard var saved, let current = currentTrack, saved.id == current.id else { return }
        // Rows of a list come without it.
        if saved.waveformPeaks.isEmpty { saved.waveformPeaks = current.waveformPeaks }
        if saved != current { currentTrack = saved }
    }

    /// Incrementally patches `allTracks` and `tracksByID` without reloading the entire SQLite library.
    public func applyUpsertedTracks(
        _ upserted: [Track],
        refreshedStats: LibraryStats? = nil,
        refresh: LargeLibraryRefresh = .readAgain
    ) {
        if let primary = primaryState {
            primary.applyUpsertedTracks(upserted, refreshedStats: refreshedStats, refresh: refresh)
            return
        }
        guard !upserted.isEmpty else { return }
        switch refresh {
        case .readAgain: virtualizedTrackStore.invalidate()
        case .listeningMarks(let saved): virtualizedTrackStore.updateListeningMarks(of: upserted, saved: saved)
        case .playCounts: virtualizedTrackStore.updateListeningMarks(of: upserted, saved: true, changedFields: .playCounts)
        }
        // P0-B: Only skip patching in-memory arrays when unhydrated (`allTracks.isEmpty`).
        // Once a virtualized library is hydrated, keep `allTracks` & `tracksByID` strictly in sync with edits!
        // `Published` has no in-place access: writing one element copies the whole collection. Every
        // collection below is therefore changed in a local copy and assigned once.
        var upsertedByID: [UUID: Track] = [:]
        upsertedByID.reserveCapacity(upserted.count)
        for track in upserted {
            upsertedByID[track.id] = track
        }
        let marksAlreadyApplied: Bool
        switch refresh {
        case .listeningMarks(saved: false):
            lastOptimisticMarkTracks = upsertedByID.mapValues { ($0.rating, $0.isLoved, $0.playCount) }
            marksAlreadyApplied = false
        case .listeningMarks(saved: true):
            marksAlreadyApplied = !lastOptimisticMarkTracks.isEmpty && upsertedByID.allSatisfy { id, track in
                lastOptimisticMarkTracks[id].map { $0 == (track.rating, track.isLoved, track.playCount) } == true
            }
            lastOptimisticMarkTracks.removeAll(keepingCapacity: false)
        case .playCounts, .readAgain:
            lastOptimisticMarkTracks.removeAll(keepingCapacity: false)
            marksAlreadyApplied = false
        }
        let updatedCurrent = currentTrack.flatMap { upsertedByID[$0.id] }
        // Only the changed songs matter here, not the whole queue.
        let queuedIDs: Set<UUID>
        if isVirtualizedLibraryMode && !queueTrackIDs.isEmpty {
            let queueSet = queueTrackIDSet()
            var matched = Set<UUID>()
            for id in upsertedByID.keys where queueSet.contains(id) {
                matched.insert(id)
            }
            queuedIDs = matched
        } else {
            queuedIDs = []
        }
        for window in [self] + secondaryWindowStates.allObjects {
            window.replaceKeptRows(with: upsertedByID, queuedIDs: queuedIDs)
        }
        if isVirtualizedLibraryMode && allTracks.isEmpty {
            putIntoTracksByID(upsertedByID.filter { tracksByID[$0.key] != nil })
            patchQueueTracks(with: upsertedByID, queuedIDs: queuedIDs)
            if let updatedCurrent { currentTrack = updatedCurrent }
            if let refreshedStats {
                self.libraryStats = refreshedStats
            }
            if isScanning && upserted.count > 100 && queueTrackIDs.isEmpty {
                let queue = queueManager
                Task.detached(priority: .utility) { queue.updateTrackMetadata(upserted) }
            } else {
                queueManager.updateTrackMetadata(upserted)
            }
            publishLibraryDataRevision(after: refresh, marksAlreadyApplied: marksAlreadyApplied)
            if canUseVirtualizedMarksFastPath(for: refresh) {
                if !marksAlreadyApplied {
                    virtualizedMarksRevision &+= 1
                }
                return
            }
            recomputeDisplayedTracks()
            return
        }
        // In a large library a rating is shown first and comes here again once it is saved. The lists hold it already then.
        var isShownAlready = false
        if case .listeningMarks(saved: true) = refresh {
            isShownAlready = upsertedByID.allSatisfy { tracksByID[$0.key] == $0.value }
        }
        if !isShownAlready {
            let canAppendDirectly = songsByID.count == allTracks.count
                && upsertedByID.count == upserted.count
                && !upserted.contains { songsByID[$0.id] != nil }
            putIntoTracksByID(upsertedByID)
            patchQueueTracks(with: upsertedByID, queuedIDs: [])
            var patchedTracks = allTracks
            if canAppendDirectly {
                patchedTracks.append(contentsOf: upserted)
            } else {
                Self.replaceTracks(in: &patchedTracks, with: upserted, appendingMissing: true)
            }
            var sorted: (songs: [Track], sort: TrackSortSpec, virtualTags: [VirtualTagDefinition], changed: [UUID: Track])?
            if refresh.changesOnlyMarks, patchedTracks.count == allTracks.count {
                sorted = wholeList.map { (songs: $0.songs, sort: $0.sort, virtualTags: $0.virtualTags, changed: [:]) } ?? markedList
            }
            allTracks = patchedTracks
            if var sorted, !Self.marksMoveSongs(in: sorted.sort) {
                sorted.changed.merge(upsertedByID) { _, new in new }
                markedList = sorted
            }
            if isScanning && upserted.count > 100 && queueTrackIDs.isEmpty {
                let queue = queueManager
                Task.detached(priority: .utility) { queue.updateTrackMetadata(upserted) }
            } else {
                queueManager.updateTrackMetadata(upserted)
            }
        }
        if let updatedCurrent { currentTrack = updatedCurrent }
        if let refreshedStats {
            self.libraryStats = refreshedStats
        }
        let hadNoClassical = cachedClassicalCheckRevision == libraryDataRevision && !cachedHasClassicalTracksValue
        publishLibraryDataRevision(after: refresh, marksAlreadyApplied: marksAlreadyApplied)
        if hadNoClassical {
            // Only the changed songs can be the first classical ones. A scan would else ask all of them each time.
            cachedHasClassicalTracksValue = upsertedByID.values.contains(where: Self.isClassical)
            cachedClassicalCheckRevision = libraryDataRevision
        }
        if canUseVirtualizedMarksFastPath(for: refresh) {
            if !marksAlreadyApplied {
                virtualizedMarksRevision &+= 1
            }
            return
        }
        // The list from memory was made with the new value already. Only what the database finds can differ after saving.
        if isShownAlready, !listComesFromDatabase { return }
        recomputeDisplayedTracks()
    }

    private func canUseVirtualizedMarksFastPath(for refresh: LargeLibraryRefresh) -> Bool {
        guard refresh.changesOnlyMarks, supportsVirtualizedTableForCurrentDestination else { return false }
        guard !Self.marksMoveSongs(in: virtualizedActiveSortSpec) else { return false }
        return SearchQueryParser.parse(searchQuery).isFreeTextOnly
    }

    private var listComesFromDatabase: Bool {
        studioPagesAlbums || supportsVirtualizedTableForCurrentDestination
            || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether a rating, a loved mark or a play can move a song in a list of this order.
    private nonisolated static func marksMoveSongs(in sort: TrackSortSpec) -> Bool {
        sort.field.hasPrefix("virtual:")
            || ["rating", "loved", "isLoved", "is_loved", "playCount", "play_count", "skipCount", "skip_count", "lastPlayed", "last_played"].contains(sort.field)
    }

    private func publishLibraryDataRevision(after refresh: LargeLibraryRefresh, marksAlreadyApplied: Bool) {
        lastLibraryRefreshKind = refresh
        lastLibraryRefreshMarksAlreadyApplied = marksAlreadyApplied
        defer {
            lastLibraryRefreshKind = .readAgain
            lastLibraryRefreshMarksAlreadyApplied = false
        }
        raiseLibraryDataRevision(after: refresh)
    }

    /// Ratings, loved marks and play counts say nothing about composers, genres or the Inbox, so what was found out by
    /// reading all songs for these stays right.
    private func raiseLibraryDataRevision(after refresh: LargeLibraryRefresh) {
        let before = libraryDataRevision
        if case .readAgain = refresh {
            libraryDataRevision = before &+ 1
            return
        }
        let knowsClassical = cachedClassicalCheckRevision == before, knowsInbox = cachedInboxCountRevision == before
        libraryDataRevision = before &+ 1
        if knowsClassical { cachedClassicalCheckRevision = before &+ 1 }
        if knowsInbox { cachedInboxCountRevision = before &+ 1 }
    }

    /// Updates queue rows already loaded, plus any track in `queuedIDs`.
    private func patchQueueTracks(with upsertedByID: [UUID: Track], queuedIDs: Set<UUID>) {
        let loaded = queueTracksByID
        let changed = upsertedByID.filter { loaded[$0.key] != nil || queuedIDs.contains($0.key) }
        guard !changed.isEmpty else { return }
        queueTracksByID = loaded.merging(changed) { _, updated in updated }
    }

    /// Incrementally removes deleted track IDs from `allTracks` and `tracksByID` without a full database reload.
    public func applyDeletedTrackIDs(_ deletedIDs: Set<UUID>, refreshedStats: LibraryStats? = nil) {
        if let primary = primaryState {
            primary.applyDeletedTrackIDs(deletedIDs, refreshedStats: refreshedStats)
            return
        }
        guard !deletedIDs.isEmpty else { return }
        lastOptimisticMarkTracks.removeAll(keepingCapacity: false)
        virtualizedTrackStore.invalidate()
        // One assignment per published collection; see `applyUpsertedTracks`.
        var remainingByID = tracksByID
        var remainingQueueTracks = queueTracksByID
        for id in deletedIDs {
            remainingByID.removeValue(forKey: id)
            remainingQueueTracks.removeValue(forKey: id)
        }
        if remainingByID.count != tracksByID.count { tracksByID = remainingByID }
        if remainingQueueTracks.count != queueTracksByID.count { queueTracksByID = remainingQueueTracks }
        // Empty in a large library whose tracks have not been loaded (P0-B).
        if !allTracks.isEmpty {
            allTracks = allTracks.filter { !deletedIDs.contains($0.id) }
        }
        for window in [self] + secondaryWindowStates.allObjects { window.forgetSongs(deletedIDs) }
        if let currentID = currentTrack?.id, deletedIDs.contains(currentID) {
            currentTrack = nil
        }
        let queued = queueManager.queue
        let goneFromQueue = IndexSet(queued.indices.filter { deletedIDs.contains(queued[$0]) })
        if !goneFromQueue.isEmpty {
            queueManager.remove(atOffsets: goneFromQueue)
            // An undo would bring the removed songs back into the queue.
            clearQueueUndoHistory()
            syncQueueSnapshot()
            preloadNextInEngine()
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
            || !metadataPivotFilters.isEmpty
            || (studioFilters && (
                columnBrowserSelections.values.contains { !$0.isEmpty }
                || extraFacetSelections.values.contains { !$0.isEmpty }
            ))
    }

    public var currentDestinationUnfilteredCount: Int {
        cachedDestinationUnfilteredCount
    }

    internal func updateCachedDestinationUnfilteredCountFastPath() {
        switch destination {
        case .inbox:
            if allTracks.count <= 2_500 {
                cachedDestinationUnfilteredCount = inboxTracksCount
            }
        case .source(let sid):
            if !isVirtualizedLibraryMode && allTracks.count <= 2_500 {
                cachedDestinationUnfilteredCount = allTracks.reduce(0) { $0 + ($1.sourceID == sid ? 1 : 0) }
            }
        case .manualPlaylist(let pid):
            if let pl = manualPlaylists.first(where: { $0.id == pid }) {
                cachedDestinationUnfilteredCount = allTracks.isEmpty && isVirtualizedLibraryMode
                    ? pl.trackIDs.count
                    : pl.trackIDs.reduce(0) { $0 + (tracksByID[$1] != nil ? 1 : 0) }
            } else {
                cachedDestinationUnfilteredCount = 0
            }
        case .smartPlaylist:
            break
        default:
            cachedDestinationUnfilteredCount = isVirtualizedLibraryMode ? libraryStats.totalTracks : allTracks.count
        }
    }

    /// Unified navigation entry point that cleanly exits Now Playing (triggering `recomputeDisplayedTracks` at most once),
    /// dismisses Theater and Music Workspace overlays, and activates `destination`.
    public func navigate(to targetDestination: SidebarDestination) {
        if theaterPresented {
            theaterPresented = false
        }
        if showsMusicWorkspace {
            musicWorkspace.close()
            showsMusicWorkspace = false
        }
        if isInNowPlaying {
            suppressDisplayedTracksRecompute = true
            exitNowPlaying()
            suppressDisplayedTracksRecompute = false
            if self.destination == targetDestination {
                recomputeDisplayedTracks()
            } else {
                self.destination = targetDestination
            }
            return
        }
        if self.destination != targetDestination {
            self.destination = targetDestination
        }
    }

    /// Settings stay open beside a sheet of the window. What was typed there, such as the rules of a new smart playlist, must not be lost.
    func openSetupAssistant() {
        if activeSheet == nil { activeSheet = .onboarding }
    }

    /// For what opens in the library or its player bar. The theater covers both, and nothing there can be clicked meanwhile.
    func leaveTheater() {
        if theaterPresented { theaterPresented = false }
    }

    /// Closes what lies over the pages. Going on to another page is up to the caller.
    private func uncoverPages() {
        if theaterPresented { theaterPresented = false }
        if showsMusicWorkspace {
            musicWorkspace.close()
            showsMusicWorkspace = false
        }
        guard isInNowPlaying else { return }
        let wasSuppressed = suppressDisplayedTracksRecompute
        suppressDisplayedTracksRecompute = true
        exitNowPlaying()
        suppressDisplayedTracksRecompute = wasSuppressed
    }

    public func goToAlbum(for track: Track) {
        guard !track.album.isEmpty else { return }
        let didClear = clearAllTrackFiltersIfActive()
        let prevDest = destination
        pendingAlbumSelection = PendingAlbumSelection(
            album: track.album,
            albumArtist: track.albumArtistDisplay
        )
        navigate(to: .albums)
        if didClear && prevDest == .albums {
            recomputeDisplayedTracks()
        }
    }

    public func goToArtist(named artistName: String, otherwise: String = "") {
        let trimmed = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let didClear = clearAllTrackFiltersIfActive()
        let prevDest = destination
        pendingArtistOtherwise = otherwise
        pendingArtistName = trimmed
        navigate(to: .artists)
        if didClear && prevDest == .artists {
            recomputeDisplayedTracks()
        }
    }

    public func showInFolderView(directoryPath: String) {
        let trimmed = directoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let didClear = clearAllTrackFiltersIfActive()
        let prevDest = destination
        pendingFolderPath = trimmed
        navigate(to: .folders)
        if didClear && prevDest == .folders {
            recomputeDisplayedTracks()
        }
    }

    @discardableResult
    private func clearAllTrackFiltersIfActive() -> Bool {
        guard hasActiveTrackFilters else { return false }
        suppressDisplayedTracksRecompute = true
        defer { suppressDisplayedTracksRecompute = false }
        if !searchQuery.isEmpty { searchQuery = "" }
        if focusFilter.isActive { focusFilter.clear() }
        if !metadataPivotFilters.isEmpty { metadataPivotFilters.removeAll() }
        if !columnBrowserSelections.isEmpty { columnBrowserSelections.removeAll() }
        if !extraFacetSelections.isEmpty { extraFacetSelections.removeAll() }
        return true
    }

    func scheduleSearchRefresh() {
        searchDebounceTask?.cancel()
        searchDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 65_000_000)
            guard !Task.isCancelled else { return }
            self?.recomputeDisplayedTracks()
        }
    }

    /// Returns when the lists of all windows are made that are being made now.
    func finishMakingLists() async {
        for window in [self] + secondaryWindowStates.allObjects { await window.filterTask?.value }
    }

    /// Returns when the list shows what was typed into the search field last.
    func finishSearching() async {
        await searchDebounceTask?.value
        await filterTask?.value
    }

    public func recomputeDisplayedTracks() {
        listHoldsWholeLibrary = false
        guard !suppressDisplayedTracksRecompute else { return }
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        updateCachedDestinationUnfilteredCountFastPath()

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
            let capturedDest = destination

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
                    let unfilteredTotal: Int
                    if trimmed.isEmpty {
                        unfilteredTotal = total
                    } else if let scopedSourceID {
                        unfilteredTotal = (try? await store.count(
                            matching: "",
                            sourceID: scopedSourceID,
                            virtualTags: capturedVTags
                        )) ?? total
                    } else {
                        unfilteredTotal = await MainActor.run { [weak self] in
                            self?.libraryStats.totalTracks ?? total
                        }
                    }
                    guard !Task.isCancelled else { return }
                    // Songs a search or a folder hides leave the selection, as they do in a small library.
                    let selectedBefore = await MainActor.run { [weak self] in self?.selectedTrackIDs ?? [] }
                    var stillVisible: Set<UUID>?
                    if !selectedBefore.isEmpty, !trimmed.isEmpty || scopedSourceID != nil {
                        stillVisible = (try? await store.orderedTrackIDs(
                            matching: selectedBefore,
                            sort: effectiveSort,
                            query: trimmed,
                            sourceID: scopedSourceID,
                            virtualTags: capturedVTags
                        )).map(Set.init)
                    }
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, !Task.isCancelled else { return }
                        if let stillVisible, !self.isScanning, self.selectedTrackIDs == selectedBefore,
                           stillVisible != selectedBefore {
                            self.selectedTrackIDs = stillVisible
                        }
                        self.cachedDestinationUnfilteredCount = unfilteredTotal
                        self.virtualizedRowCount = total
                        self.listedDestination = capturedDest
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
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, !Task.isCancelled, !self.isListReady else { return }
                        self.listedDestination = capturedDest
                        self.virtualizedQueryRevision &+= 1
                    }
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
                if case .inbox = destination {
                    cachedDestinationUnfilteredCount = inboxTracksCount
                } else {
                    cachedDestinationUnfilteredCount = libraryStats.totalTracks
                }
                listedDestination = destination
                if !displayedTracks.isEmpty {
                    displayedTracksRevision &+= 1
                    displayedTracks = []
                }
                return
            default:
                break
            }
        }

        let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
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
                filterTask = Task.detached(priority: .userInitiated) { [weak self] in
                    let fetched = (try? await db.fetchTracks(ids: idsToLoad)) ?? []
                    guard !Task.isCancelled else { return }
                    let byID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
                    let computed = Self.computeFilteredTracks(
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
                        guard let self, !Task.isCancelled else { return }
                        self.tracksByID = self.tracksByID.merging(byID) { _, fresh in fresh }
                        self.cachedDestinationUnfilteredCount = computed.unfilteredCount
                        self.listedDestination = capturedDest
                        self.displayedTracksRevision &+= 1
                        self.displayedTracks = computed.tracks
                        self.pruneHiddenSelectionIfTableDestination(visibleTracks: computed.tracks)
                        if self.studioWorkspace.showStatusBar {
                            self.refreshStatusBarStats()
                        }
                    }
                }
                return
            }

            _ = startLargeLibraryHydrationIfNeeded()
            return
        }

        // Fast synchronous path for small libraries (<= 2,500 tracks; <= 500 during an active scan so batches sort off-main)
        let syncSortThreshold = isScanning ? 500 : 2_500
        if allTracks.count <= syncSortThreshold {
            filterTask?.cancel()
            let computed = Self.computeFilteredTracks(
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
            self.cachedDestinationUnfilteredCount = computed.unfilteredCount
            self.listedDestination = destination
            self.displayedTracksRevision &+= 1
            self.displayedTracks = computed.tracks
            listHoldsWholeLibrary = destination.listsWholeLibrary
            pruneHiddenSelectionIfTableDestination(visibleTracks: computed.tracks)
            if studioWorkspace.showStatusBar {
                refreshStatusBarStats()
            }
            return
        }

        let isWholeList = destination.listsWholeLibrary && trimmed.isEmpty && !capturedFocus.isActive && capturedPivots.isEmpty
            && !(studioFilters && (columnBrowserSelections.values.contains { !$0.isEmpty } || extras.values.contains { !$0.isEmpty }))
        if isWholeList, let wholeList, wholeList.sort == sortSpec, wholeList.virtualTags == virtualTags {
            filterTask?.cancel()
            cachedDestinationUnfilteredCount = allTracks.count
            listedDestination = destination
            if !LongLists.isSame(displayedTracks, wholeList.songs) {
                displayedTracksRevision &+= 1
                displayedTracks = wholeList.songs
            }
            listHoldsWholeLibrary = true
            pruneHiddenSelectionIfTableDestination(visibleTracks: wholeList.songs)
            if studioWorkspace.showStatusBar {
                refreshStatusBarStats()
            }
            return
        }

        // Large-library asynchronous path (scales cleanly to 200k+ tracks using SQLite FTS5 + background sort)
        filterTask?.cancel()
        let capturedAll = allTracks
        // Only a playlist needs it, and holding it makes the next edit copy all songs.
        let capturedDest = destination
        let capturedByID: [UUID: Track]
        if case .manualPlaylist = capturedDest { capturedByID = tracksByID } else { capturedByID = [:] }
        let capturedManual = manualPlaylists
        let capturedSmart = smartPlaylists
        let capturedEval = smartPlaylistEvaluator
        let capturedVTags = virtualTags
        let capturedShowCol = studioFilters
        let capturedColSel = columnBrowserSelections
        let capturedSort = sortSpec
        let capturedGroup = activeLayout.groupByField
        let db = database
        let marked = isWholeList && markedList?.sort == sortSpec && markedList?.virtualTags == virtualTags
            ? markedList.map { (songs: $0.songs, changed: Array($0.changed.values)) } : nil
        if marked == nil { longListSorts += 1 }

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

            let computed = marked.map { marked -> (tracks: [Track], unfilteredCount: Int) in
                var songs = marked.songs
                Self.replaceTracks(in: &songs, with: marked.changed, appendingMissing: false)
                return (songs, songs.count)
            } ?? Self.computeFilteredTracks(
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
            let resolvedUnfilteredCount: Int
            if !queryAlreadyApplied {
                resolvedUnfilteredCount = computed.unfilteredCount
            } else {
                resolvedUnfilteredCount = Self.computeDestinationUnfilteredCount(
                    allTracks: capturedAll,
                    tracksByID: capturedByID,
                    destination: capturedDest,
                    manualPlaylists: capturedManual,
                    smartPlaylists: capturedSmart,
                    smartEvaluator: capturedEval,
                    virtualTags: capturedVTags,
                    sourceNames: sourceNames,
                    inboxSourceIDs: inboxSourceIDs
                )
            }
            guard !Task.isCancelled else { return }
            let grouped = GroupedRowsCache.prepared(computed.tracks, groupedBy: capturedGroup)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.groupedRows.keep(grouped)
                self.cachedDestinationUnfilteredCount = resolvedUnfilteredCount
                self.listedDestination = capturedDest
                self.displayedTracksRevision &+= 1
                self.displayedTracks = computed.tracks
                self.listHoldsWholeLibrary = capturedDest.listsWholeLibrary
                if isWholeList, LongLists.isSame(self.allTracks, capturedAll) {
                    self.wholeList = (computed.tracks, capturedSort, capturedVTags)
                    self.markedList = nil
                }
                self.pruneHiddenSelectionIfTableDestination(visibleTracks: computed.tracks)
                if self.studioWorkspace.showStatusBar {
                    self.refreshStatusBarStats()
                }
            }
        }
    }

    func pruneHiddenSelectionIfTableDestination(visibleTracks: [Track]) {
        guard !isScanning else { return }
        guard !selectedTrackIDs.isEmpty else { return }
        switch destination {
        case .allTracks, .inbox, .recentlyAdded, .manualPlaylist, .smartPlaylist, .source:
            // Looks for the few selected songs, instead of making a set of all songs.
            let selected = selectedTrackIDs
            var pruned = Set<UUID>()
            for index in visibleTracks.indices {
                if selected.contains(visibleTracks[index].id) { pruned.insert(visibleTracks[index].id) }
                if pruned.count == selected.count { return }
            }
            selectedTrackIDs = pruned
        default:
            break
        }
    }

    private nonisolated static func computeDestinationUnfilteredCount(
        allTracks: [Track],
        tracksByID: [UUID: Track],
        destination: SidebarDestination,
        manualPlaylists: [ManualPlaylist],
        smartPlaylists: [SmartPlaylist],
        smartEvaluator: SmartPlaylistEvaluator,
        virtualTags: [VirtualTagDefinition],
        sourceNames: [UUID: String],
        inboxSourceIDs: Set<UUID>
    ) -> Int {
        switch destination {
        case .inbox:
            return allTracks.reduce(0) { count, track in
                if let sid = track.sourceID, inboxSourceIDs.contains(sid) { return count + 1 }
                return count
            }
        case .source(let sid):
            return allTracks.reduce(0) { $0 + ($1.sourceID == sid ? 1 : 0) }
        case .manualPlaylist(let pid):
            guard let pl = manualPlaylists.first(where: { $0.id == pid }) else { return 0 }
            return pl.trackIDs.reduce(0) { $0 + (tracksByID[$1] != nil ? 1 : 0) }
        case .smartPlaylist(let spid):
            guard let sp = smartPlaylists.first(where: { $0.id == spid }) else { return 0 }
            return smartEvaluator.evaluate(
                sp,
                tracks: allTracks,
                virtualTagDefinitions: virtualTags,
                sourceNames: sourceNames,
                randomSeed: randomOrderSeed,
                manualPlaylists: manualPlaylists,
                smartPlaylists: smartPlaylists
            ).count
        default:
            return allTracks.count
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
    ) -> (tracks: [Track], unfilteredCount: Int) {
        var base: [Track]
        switch destination {
        case .home, .allTracks, .albums, .artists, .genres, .classical, .folders,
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
                    sourceNames: sourceNames,
                    randomSeed: randomOrderSeed,
                    manualPlaylists: manualPlaylists,
                    smartPlaylists: smartPlaylists
                )
            } else {
                base = []
            }
        }
        let unfilteredCount = base.count

        if showColumnBrowser {
            for (key, values) in extraSelections where !values.isEmpty {
                base = base.filter { !values.isDisjoint(with: Self.extraValues(key, $0, virtualTags)) }
            }
        }
        if showColumnBrowser && !columnSelections.isEmpty {
            let vEngine = VirtualTagEngine.shared
            for (field, chosen) in columnSelections where !chosen.isEmpty {
                let selected = Self.spellings(of: chosen, in: field)
                base = base.filter { track in
                    let values = Self.staticColumnValues(for: field, track: track, vEngine: vEngine, virtualTags: virtualTags, sourceNames: sourceNames)
                    return Self.columnSelection(selected, of: field, matches: values)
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
        return (base, unfilteredCount)
    }

    /// The column browser shows "indie rock" and "Indie Rock" as one genre, so choosing it chooses the songs of both.
    /// `selected` comes from `spellings`, once for all songs: hundreds of genres can be chosen in a library of 50,000 songs.
    nonisolated static func columnSelection(_ selected: Set<String>, of field: BrowserPaneField, matches values: [String]) -> Bool {
        values.contains { selected.contains($0) || (field == .genre && selected.contains($0.lowercased())) }
    }

    nonisolated static func spellings(of selected: Set<String>, in field: BrowserPaneField) -> Set<String> {
        field == .genre ? selected.union(selected.map { $0.lowercased() }) : selected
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
            return [track.year.map { "\(($0 / 10) * 10)s" } ?? String(localized: "Unknown")]
        case .format: return [track.format.displayName]
        case .hiRes: return [track.computedIsHiRes ? "Hi-Res" : (track.isLossless ? "CD Lossless" : "Lossy")]
        case .recordLabel: return [track.recordLabel?.isEmpty == false ? track.recordLabel! : "(No Label)"]
        case .source: return [track.sourceID.flatMap { sourceNames[$0] } ?? "(Unassigned)"]
        }
    }

    func columnValues(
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
        let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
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
        let wasSuppressed = suppressDisplayedTracksRecompute
        suppressDisplayedTracksRecompute = true
        if !extraFacetSelections.isEmpty { extraFacetSelections.removeAll() }
        if !columnBrowserSelections.isEmpty { columnBrowserSelections.removeAll() }
        suppressDisplayedTracksRecompute = wasSuppressed
        recomputeDisplayedTracks()
    }

    public func sortTracks(_ tracks: [Track], by spec: TrackSortSpec) -> [Track] {
        Self.staticSortTracks(tracks, by: spec, virtualTags: virtualTags)
    }

    nonisolated static func staticSortTracks(_ tracks: [Track], by spec: TrackSortSpec, virtualTags: [VirtualTagDefinition]) -> [Track] {
        TrackListSorter.sorted(tracks, by: spec.field, ascending: spec.ascending, virtualTags: virtualTags)
    }

    // MARK: - Selection & Memoized Projections
    /// Reads by pointer and gives back the list itself when all of it is selected: a song has so many fields that copying
    /// 50,000 of them takes a noticeable moment.
    internal func selectedSongs(in list: [Track]) -> [Track] {
        let chosen = selectedTrackIDs
        guard !list.isEmpty, !chosen.isEmpty else { return [] }
        return list.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return [] }
            let count = buffer.count
            var firstMismatch = -1
            for i in 0..<count {
                if !chosen.contains((base + i).pointee.id) {
                    firstMismatch = i
                    break
                }
            }
            if firstMismatch == -1 {
                return list
            }
            var result: [Track] = []
            result.reserveCapacity(min(count, chosen.count))
            if firstMismatch > 0 {
                result.append(contentsOf: buffer[0..<firstMismatch])
            }
            for i in (firstMismatch + 1)..<count {
                if chosen.contains((base + i).pointee.id) {
                    result.append(base[i])
                }
            }
            return result
        }
    }

    /// Compares two UUIDs in exact big-endian byte order, 100% isomorphic to `a.uuidString < b.uuidString`
    /// without allocating 36-byte strings.
    @inline(__always)
    internal static func compareUUIDBytes(_ a: UUID, _ b: UUID) -> Bool {
        let ua = a.uuid
        let ub = b.uuid
        let aHi: UInt64 = (UInt64(ua.0) << 56) | (UInt64(ua.1) << 48) | (UInt64(ua.2) << 40) | (UInt64(ua.3) << 32)
            | (UInt64(ua.4) << 24) | (UInt64(ua.5) << 16) | (UInt64(ua.6) << 8) | UInt64(ua.7)
        let bHi: UInt64 = (UInt64(ub.0) << 56) | (UInt64(ub.1) << 48) | (UInt64(ub.2) << 40) | (UInt64(ub.3) << 32)
            | (UInt64(ub.4) << 24) | (UInt64(ub.5) << 16) | (UInt64(ub.6) << 8) | UInt64(ub.7)
        if aHi != bHi { return aHi < bHi }
        let aLo: UInt64 = (UInt64(ua.8) << 56) | (UInt64(ua.9) << 48) | (UInt64(ua.10) << 40) | (UInt64(ua.11) << 32)
            | (UInt64(ua.12) << 24) | (UInt64(ua.13) << 16) | (UInt64(ua.14) << 8) | UInt64(ua.15)
        let bLo: UInt64 = (UInt64(ub.8) << 56) | (UInt64(ub.9) << 48) | (UInt64(ub.10) << 40) | (UInt64(ub.11) << 32)
            | (UInt64(ub.12) << 24) | (UInt64(ub.13) << 16) | (UInt64(ub.14) << 8) | UInt64(ub.15)
        return aLo < bLo
    }

    /// Resolves cached tracks matching `ids` (minus optional `excludedIDs`) BEFORE sorting, then sorts only
    /// the surviving `[Track]` by raw UUID bytes. When `ids` dwarfs the resident caches (e.g., 500k Select All
    /// with 2,500 cached tracks), iterates the smaller caches instead of probing 500k keys.
    private func cachedSelectedTracksSorted(from ids: Set<UUID>, excluding excludedIDs: Set<UUID>? = nil) -> [Track] {
        let totalCacheEntries = tracksByID.count + queueTracksByID.count + resolvedTrackCache.count
        guard totalCacheEntries > 0 else { return [] }
        var resolved: [Track] = []
        if ids.count > totalCacheEntries {
            var seen: Set<UUID> = []
            let capacity = min(ids.count, totalCacheEntries)
            seen.reserveCapacity(capacity)
            resolved.reserveCapacity(capacity)
            for (id, track) in tracksByID {
                if ids.contains(id), excludedIDs?.contains(id) != true, seen.insert(id).inserted {
                    resolved.append(track)
                }
            }
            for (id, track) in queueTracksByID {
                if ids.contains(id), excludedIDs?.contains(id) != true, seen.insert(id).inserted {
                    resolved.append(track)
                }
            }
            for (id, track) in resolvedTrackCache {
                if ids.contains(id), excludedIDs?.contains(id) != true, seen.insert(id).inserted {
                    resolved.append(track)
                }
            }
        } else {
            resolved.reserveCapacity(ids.count)
            for id in ids {
                if excludedIDs?.contains(id) == true { continue }
                if let track = tracksByID[id] ?? queueTracksByID[id] ?? resolvedTrackCache[id] {
                    resolved.append(track)
                }
            }
        }
        resolved.sort { Self.compareUUIDBytes($0.id, $1.id) }
        return resolved
    }

    public var selectedTracks: [Track] {
        guard !selectedTrackIDs.isEmpty else {
            cachedSelectedTracksKey = nil
            cachedSelectedTracksValue = []
            return []
        }
        let cacheKey = SelectedTracksCacheKey(
            selectionRevision: selectionRevision,
            displayedRevision: displayedTracksRevision,
            libraryRevision: libraryDataRevision,
            resolvedRevision: resolvedSelectedTracksRevision,
            displayedCount: displayedTracks.count,
            allCount: allTracks.count,
            tracksByIDCount: tracksByID.count,
            queueTracksCount: queueTracksByID.count,
            resolvedCacheCount: resolvedTrackCache.count
        )
        if cachedSelectedTracksKey == cacheKey {
            return cachedSelectedTracksValue
        }

        let resolved: [Track]
        if selectedTrackIDs.count == 1, let onlyID = selectedTrackIDs.first {
            if let direct = tracksByID[onlyID] ?? queueTracksByID[onlyID] ?? resolvedTrackCache[onlyID] {
                resolved = [direct]
            } else if let fromResolved = resolvedSelectedTracks.first(where: { $0.id == onlyID }) {
                resolved = [fromResolved]
            } else if let fromDisplayed = displayedTracks.first(where: { $0.id == onlyID }) {
                resolved = [fromDisplayed]
            } else if let fromAll = allTracks.first(where: { $0.id == onlyID }) {
                resolved = [fromAll]
            } else {
                resolved = []
            }
        } else if !displayedTracks.isEmpty {
            let fromDisplayed = selectedSongs(in: displayedTracks)
            if fromDisplayed.count == selectedTrackIDs.count {
                resolved = fromDisplayed
            } else if !fromDisplayed.isEmpty {
                let foundIDs = Set(fromDisplayed.map(\.id))
                let leftover = cachedSelectedTracksSorted(from: selectedTrackIDs, excluding: foundIDs)
                resolved = fromDisplayed + leftover
            } else if !resolvedSelectedTracks.isEmpty {
                let fromResolved = selectedSongs(in: resolvedSelectedTracks)
                if fromResolved.count == selectedTrackIDs.count {
                    resolved = fromResolved
                } else if !fromResolved.isEmpty {
                    let foundIDs = Set(fromResolved.map(\.id))
                    let leftover = cachedSelectedTracksSorted(from: selectedTrackIDs, excluding: foundIDs)
                    resolved = fromResolved + leftover
                } else if !allTracks.isEmpty {
                    let fromAll = selectedSongs(in: allTracks)
                    resolved = !fromAll.isEmpty ? fromAll : cachedSelectedTracksSorted(from: selectedTrackIDs)
                } else {
                    resolved = cachedSelectedTracksSorted(from: selectedTrackIDs)
                }
            } else if !allTracks.isEmpty {
                let fromAll = selectedSongs(in: allTracks)
                resolved = !fromAll.isEmpty ? fromAll : cachedSelectedTracksSorted(from: selectedTrackIDs)
            } else {
                resolved = cachedSelectedTracksSorted(from: selectedTrackIDs)
            }
        } else if !resolvedSelectedTracks.isEmpty {
            let fromResolved = selectedSongs(in: resolvedSelectedTracks)
            if fromResolved.count == selectedTrackIDs.count {
                resolved = fromResolved
            } else if !fromResolved.isEmpty {
                let foundIDs = Set(fromResolved.map(\.id))
                let leftover = cachedSelectedTracksSorted(from: selectedTrackIDs, excluding: foundIDs)
                resolved = fromResolved + leftover
            } else if !allTracks.isEmpty {
                let fromAll = selectedSongs(in: allTracks)
                resolved = !fromAll.isEmpty ? fromAll : cachedSelectedTracksSorted(from: selectedTrackIDs)
            } else {
                resolved = cachedSelectedTracksSorted(from: selectedTrackIDs)
            }
        } else if !allTracks.isEmpty {
            let fromAll = selectedSongs(in: allTracks)
            resolved = !fromAll.isEmpty ? fromAll : cachedSelectedTracksSorted(from: selectedTrackIDs)
        } else {
            resolved = cachedSelectedTracksSorted(from: selectedTrackIDs)
        }

        cachedSelectedTracksKey = cacheKey
        cachedSelectedTracksValue = resolved
        return resolved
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
        let wish = newPlayWish()
        guard let track = await resolveFullTrack(id: id) else { return }
        guard !track.isOffline else {
            showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
            return
        }
        if activeAlbumSessionTracker != nil {
            _ = await endAlbumSession()
        }
        invalidateContinuousAutoDJ(clearSelectedSource: true)
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        cacheResolvedTrack(track)
        let previousQueue = queueManager.snapshot()
        let previousTime = currentTimeSeconds
        let wasPlaying = (playbackStatus == .playing)
        let orderedIDs = (try? await virtualizedTrackStore.orderedTrackIDs(
            query: query,
            sourceID: sourceID,
            sort: sort,
            onlineOnly: true,
            virtualTags: virtualTags
        )) ?? [id]
        guard playWishCount == wish else { return }
        let queueIDs = orderedIDs.isEmpty ? [id] : orderedIDs
        let startIndex = queueIDs.firstIndex(of: id) ?? 0
        let metaMap = tracksByID(including: [track])
        invalidateAlbumShuffleMetaFetch()
        queueManager.replaceQueue(queueIDs, startAt: startIndex, tracksByID: metaMap)
        recordQueueReplacementUndoIfNeeded(previous: previousQueue, previousTime: previousTime, wasPlaying: wasPlaying)
        syncQueueSnapshot()
        ensureAlbumShuffleMetadataLoadedIfNeeded()
        await startPlaybackOfCurrentQueueTrack()
    }

    /// What the queue needs to know about its songs. The library's own list is only copied when a song is missing in it,
    /// because copying it takes a noticeable moment in a large library.
    func tracksByID(including tracks: [Track]) -> [UUID: Track] {
        let missing = tracks.filter { tracksByID[$0.id] == nil }
        guard !missing.isEmpty else { return tracksByID }
        return tracksByID.merging(missing.map { ($0.id, $0) }) { known, _ in known }
    }

    /// The last wish counts: what is still looked up for an earlier one is not played any more.
    @discardableResult
    func newPlayWish() -> UInt64 {
        let player = primaryState ?? self
        player.playWishCount &+= 1
        player.endNeedleDropForChoice()
        return player.playWishCount
    }

    /// A song, a station or a comparison was chosen. The needle drop would leave it after a few seconds.
    func endNeedleDropForChoice() {
        guard isNeedleDropActive else { return }
        // Where the sample is does not count as the place in that song.
        sampledTrackID = currentTrack?.id
        stopNeedleDrop()
    }

    /// `place` tells which of the songs in `contextTracks` it is. Without it, a song that a playlist holds twice plays from
    /// its first place.
    public func playTrack(_ track: Track, inContext contextTracks: [Track]? = nil, at place: Int? = nil) async {
        await playTrack(track, inContext: contextTracks, at: place, wish: newPlayWish())
    }

    private func playTrack(_ track: Track, inContext contextTracks: [Track]?, at place: Int? = nil, wish: UInt64) async {
        let context = contextTracks ?? displayedTracks
        var pageIDs: [UUID]?
        if context.isEmpty && isVirtualizedLibraryMode {
            // Asked in the window that was clicked: every window has its own search and order.
            pageIDs = try? await virtualizedTrackStore.orderedTrackIDs(
                query: searchQuery,
                sourceID: virtualizedActiveSourceID,
                sort: virtualizedActiveSortSpec,
                onlineOnly: true,
                virtualTags: virtualTags
            )
        }
        let player = primaryState ?? self
        guard player.playWishCount == wish else { return }
        await player.playTrack(track, context: context, place: place, pageIDs: pageIDs)
    }

    private func playTrack(_ track: Track, context: [Track], place: Int?, pageIDs: [UUID]?) async {
        guard !track.isOffline else {
            showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
            return
        }
        if activeAlbumSessionTracker != nil {
            _ = await endAlbumSession()
        }
        invalidateContinuousAutoDJ(clearSelectedSource: true)
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        cacheResolvedTrack(track)
        let previousQueue = queueManager.snapshot()
        let previousTime = currentTimeSeconds
        let wasPlaying = (playbackStatus == .playing)

        invalidateAlbumShuffleMetaFetch()
        if let pageIDs, let startIndex = pageIDs.firstIndex(of: track.id) {
            queueManager.replaceQueue(pageIDs, startAt: startIndex, tracksByID: tracksByID(including: [track]))
        } else {
            // A song that is not on the page plays alone.
            let ids = context.filter { !$0.isOffline }.map(\.id)
            let metaMap = tracksByID(including: [track])
            var start = ids.firstIndex(of: track.id)
            if let place, context.indices.contains(place), context[place].id == track.id, !context[place].isOffline {
                start = context[..<place].reduce(0) { $0 + ($1.isOffline ? 0 : 1) }
            }
            if let start {
                queueManager.replaceQueue(ids, startAt: start, tracksByID: metaMap)
            } else {
                queueManager.replaceQueue([track.id], startAt: 0, tracksByID: metaMap)
            }
        }
        recordQueueReplacementUndoIfNeeded(previous: previousQueue, previousTime: previousTime, wasPlaying: wasPlaying)
        syncQueueSnapshot()
        ensureAlbumShuffleMetadataLoadedIfNeeded()
        await startPlaybackOfCurrentQueueTrack()
    }

    /// A menu item that does nothing without a word looks broken.
    private func saySongsAreOffline(_ tracks: [Track]) {
        guard let track = tracks.first else { return }
        showToast(String(localized: "Track Offline"), detail: String(localized: "Reconnect the drive containing \(track.displayTitle)."), isError: true)
    }

    public func playTracks(_ tracks: [Track], startAt index: Int = 0) async {
        // An outdated wish found nothing. It must not take the place of the newer one.
        if !tracks.isEmpty { newPlayWish() }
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
        guard !online.isEmpty else { return saySongsAreOffline(tracks) }
        if activeAlbumSessionTracker != nil {
            _ = await endAlbumSession()
        }
        let previousQueue = queueManager.snapshot()
        let previousTime = currentTimeSeconds
        let wasPlaying = (playbackStatus == .playing)

        if !preserveAutoDJSeed {
            invalidateContinuousAutoDJ(clearSelectedSource: true)
            autoDJPreviewTask?.cancel()
            bookmarkConfirmationDismissTask?.cancel()
        }
        cacheResolvedTracks(online)
        // `index` counts the songs that are offline too.
        let start = min(tracks.prefix(max(0, index)).filter { !$0.isOffline }.count, online.count - 1)
        let metaMap = tracksByID(including: online)
        invalidateAlbumShuffleMetaFetch()
        queueManager.replaceQueue(online.map(\.id), startAt: start, tracksByID: metaMap, preserveOrder: preserveOrder)
        recordQueueReplacementUndoIfNeeded(previous: previousQueue, previousTime: previousTime, wasPlaying: wasPlaying)
        syncQueueSnapshot()
        if !preserveOrder {
            ensureAlbumShuffleMetadataLoadedIfNeeded()
        }
        await startPlaybackOfCurrentQueueTrack()
    }

    func recordQueueReplacementUndoIfNeeded(
        previous: PlayQueueSnapshot,
        previousTime: Double,
        wasPlaying: Bool
    ) {
        let current = queueManager.snapshot()
        guard previous.queue.count > 1, previous.queue != current.queue else { return }
        var strippedPrevious = previous
        strippedPrevious.history = []
        let snapshot = QueueReplacementUndoSnapshot(
            queueSnapshot: strippedPrevious,
            playbackTimeSeconds: previousTime,
            wasPlaying: wasPlaying,
            mark: QueueEditMark()
        )
        lastReplacedQueueSnapshot = snapshot
        replacedQueueMarks.add(snapshot.mark)
        if let undoManager = undoManagerInFront { registerQueueReplacementUndo(to: snapshot, on: undoManager) }
        showToast(
            String(localized: "Queue Replaced"),
            detail: String(localized: "Previous queue (\(countText(previous.queue.count, "track")))"),
            actionTitle: String(localized: "Undo")
        ) { [weak self] in
            Task { @MainActor in
                _ = await self?.undoLastQueueReplacement()
            }
        }
    }

    /// Edit > Undo goes back to the queue in `saved`, and Edit > Redo to the one it takes the place of.
    private func registerQueueReplacementUndo(to saved: QueueReplacementUndoSnapshot, on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        // The undo manager does not keep its target alive; the closure does.
        undoManager.registerUndo(withTarget: saved.mark) { [saved, weak self, weak undoManager] _ in
            guard let self else { return }
            if self.lastReplacedQueueSnapshot?.mark === saved.mark { self.lastReplacedQueueSnapshot = nil }
            var currentSnapshot = self.queueManager.snapshot()
            currentSnapshot.history = []
            let now = QueueReplacementUndoSnapshot(
                queueSnapshot: currentSnapshot,
                playbackTimeSeconds: self.currentTimeSeconds,
                wasPlaying: self.playbackStatus == .playing,
                mark: saved.mark
            )
            if let undoManager { self.registerQueueReplacementUndo(to: now, on: undoManager) }
            Task { @MainActor in await self.bringBackQueue(saved) }
        }
        undoManager.setActionName(String(localized: "Replace Queue"))
    }

    /// Restores the queue replaced by the most recent `playTrack` or `playTracks` call.
    @discardableResult
    public func undoLastQueueReplacement() async -> Bool {
        if let primary = primaryState {
            return await primary.undoLastQueueReplacement()
        }
        guard let saved = lastReplacedQueueSnapshot else { return false }
        lastReplacedQueueSnapshot = nil
        // Used up here, so Edit > Undo goes on with the step before this one.
        for manager in registeredUndoManagers.allObjects { manager.removeAllActions(withTarget: saved.mark) }
        await bringBackQueue(saved)
        return true
    }

    private func bringBackQueue(_ saved: QueueReplacementUndoSnapshot) async {
        if activeAlbumSessionTracker != nil {
            _ = await endAlbumSession()
        }
        // Repeat, shuffle and stop-after were not part of the change. The buttons show how they are now.
        let now = queueManager.snapshot()
        var queue = saved.queueSnapshot
        queue.repeatMode = now.repeatMode
        queue.shuffleMode = now.shuffleMode
        queue.stopAfterCurrent = now.stopAfterCurrent
        queue.history = now.history
        invalidateAlbumShuffleMetaFetch()
        queueManager.restore(from: queue)
        syncQueueSnapshot()
        // The song that played then may not have been in its queue any more. The time belongs to it, not to the song before it.
        if queue.currentLeftQueue == true {
            if let nextID = queueManager.nextTrack(manual: true) {
                syncQueueSnapshot()
                if saved.wasPlaying {
                    await startPlaybackOfCurrentQueueTrack()
                } else if let next = await resolveFullTrack(id: nextID) {
                    // It was silent then. What took the queue's place must not play on.
                    wait(in: next, at: 0)
                }
            }
        } else if let currentID = queueManager.currentTrackID,
           let track = await resolveFullTrack(id: currentID) {
            if saved.wasPlaying {
                await startPlaybackOfCurrentQueueTrack(startAt: saved.playbackTimeSeconds)
            } else {
                wait(in: track, at: saved.playbackTimeSeconds)
            }
        }
        showToast(String(localized: "Queue Restored"), detail: countText(saved.queueSnapshot.queue.count, "track"))
    }

    /// Puts `track` on the player without playing it. Play goes on at `seconds`.
    func wait(in track: Track, at seconds: Double) {
        if let currentTrack { saveListeningState(of: currentTrack) }
        playbackCommandCount &+= 1
        cancelFadeOutAndStop(restoreVolume: true)
        playbackEngine.stop()
        currentTrack = track
        stoppedBecauseSongEnded = false
        // Play means this song now, whatever was selected before.
        for window in [self] + otherWindows { window.selectionWhenStopped = window.selectedTrackIDs }
        placeToStart = seconds > 0 ? (track.id, seconds) : nil
        playbackProgress.currentTimeSeconds = seconds
        playbackProgress.durationSeconds = track.effectiveDurationSeconds
    }

    internal func pushQueueMutationUndo(actionName: String, previous: PlayQueueSnapshot) {
        let current = queueManager.snapshot()
        guard previous != current else { return }
        let entry = QueueMutationUndoEntry(
            actionName: actionName,
            queueSnapshot: previous,
            queueBefore: current.queue,
            placeBefore: queuePlace,
            playbackTimeSeconds: playbackProgress.currentTimeSeconds,
            wasPlaying: playbackStatus == .playing,
            mark: QueueEditMark()
        )
        queueUndoStack.append(entry)
        if queueUndoStack.count > 20 {
            forgetQueueEdits(Array(queueUndoStack.prefix(queueUndoStack.count - 20)))
            queueUndoStack.removeFirst(queueUndoStack.count - 20)
        }
        forgetQueueEdits(queueRedoStack)
        queueRedoStack.removeAll()
        syncQueueUndoFlags()
        if let undoManager = undoManagerInFront { registerQueueUndo(actionName, entry.mark, isUndo: true, on: undoManager) }
    }

    /// Gives Edit > Undo and Edit > Redo the queue edit.
    private func registerQueueUndo(_ actionName: String, _ mark: QueueEditMark, isUndo: Bool, on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        // The undo manager does not keep its target alive; the closure does.
        undoManager.registerUndo(withTarget: mark) { [mark, weak self, weak undoManager] _ in
            guard let self else { return }
            if let undoManager { self.registerQueueUndo(actionName, mark, isUndo: !isUndo, on: undoManager) }
            Task { @MainActor in
                if isUndo { self.undoQueueEdit(mark) } else { self.redoQueueEdit(mark) }
            }
        }
        undoManager.setActionName(actionName)
    }

    private func syncQueueUndoFlags() {
        canUndoQueueMutation = !queueUndoStack.isEmpty
        canRedoQueueMutation = !queueRedoStack.isEmpty
        lastQueueUndoActionName = queueUndoStack.last?.actionName
    }

    /// Puts back the order of an earlier queue. The song playing now, repeat, shuffle, stop-after and the
    /// history were not part of the edit and stay as they are.
    /// - Parameter sameSong: The song of `saved` still plays, so it stands where it stood. A song can be in the queue twice.
    func restoreQueueOrder(from saved: PlayQueueSnapshot, sameSong: Bool = false) {
        let live = queueManager.snapshot()
        var restored = saved
        restored.repeatMode = live.repeatMode
        restored.shuffleMode = live.shuffleMode
        restored.stopAfterCurrent = live.stopAfterCurrent
        restored.history = live.history
        if !sameSong, let playingID = currentTrack?.id {
            let savedIsPlaying = saved.currentIndex.map {
                saved.queue.indices.contains($0) && saved.queue[$0] == playingID
            } ?? false
            if savedIsPlaying {
                restored.currentLeftQueue = nil
            } else if let position = saved.queue.firstIndex(of: playingID) {
                restored.currentIndex = position
                restored.currentLeftQueue = nil
            } else {
                // Only the edit had put it into the queue. The songs heard before it do not come again.
                let place = live.currentIndex.flatMap { live.queue.indices.contains($0) ? $0 : nil }
                if let place { restored.currentIndex = Self.placeBefore(place, in: live.queue, after: saved.queue) }
                let isOpening = live.currentLeftQueue != true && place.map { saved.queue.contains(live.queue[$0]) } ?? false
                restored.currentLeftQueue = isOpening ? nil : true
            }
        }
        queueManager.restore(from: restored)
    }

    /// Undoes the most recent queue edit (Play Next, Append, Move, Remove, Clear Upcoming, Clear, or Replace).
    @discardableResult
    public func undoQueueMutation() async -> Bool {
        if let primary = primaryState {
            return await primary.undoQueueMutation()
        }
        guard let mark = queueUndoStack.last?.mark else { return false }
        // Otherwise the next Command-Z would mean this edit again and take back an older one.
        for manager in registeredUndoManagers.allObjects { manager.removeAllActions(withTarget: mark) }
        undoQueueEdit(mark)
        return true
    }

    /// Not always the newest one: another window may have changed the queue since.
    private func undoQueueEdit(_ mark: QueueEditMark) {
        guard let place = queueUndoStack.lastIndex(where: { $0.mark === mark }) else { return }
        let isNewest = place == queueUndoStack.count - 1
        let entry = queueUndoStack.remove(at: place)
        queueRedoStack.append(applyQueueEdit(entry, isNewest: isNewest))
        if queueRedoStack.count > 20 {
            forgetQueueEdits(Array(queueRedoStack.prefix(queueRedoStack.count - 20)))
            queueRedoStack.removeFirst(queueRedoStack.count - 20)
        }
        syncQueueUndoFlags()
        showToast(String(localized: "Undid \(entry.actionName)"), detail: String(localized: "\(countText(queueManager.queue.count, "track")) in queue"))
    }

    /// Makes the change of `entry` in the queue as it is now, and returns the way back.
    private func applyQueueEdit(_ entry: QueueMutationUndoEntry, isNewest: Bool) -> QueueMutationUndoEntry {
        invalidateAlbumShuffleMetaFetch()
        let now = queueManager.snapshot()
        let target = entry.queueSnapshot
        let merged = Self.repeating(from: entry.queueBefore, to: target.queue, in: now.queue)
        if now.queue == entry.queueBefore || (isNewest && merged == now.queue) {
            restoreQueueOrder(from: target, sameSong: now.queue == entry.queueBefore && queuePlace == entry.placeBefore)
        } else if merged != now.queue {
            // Something else changed the queue since, and that stays.
            var restored = now
            restored.queue = merged
            if now.originalOrder == now.queue {
                restored.originalOrder = merged
            } else {
                let kept = Set(merged), known = Set(now.originalOrder)
                restored.originalOrder = now.originalOrder.filter(kept.contains) + merged.filter { !known.contains($0) }
            }
            let leaves = now.currentIndex.map { now.queue.indices.contains($0) && !merged.contains(now.queue[$0]) } ?? false
            if now.currentLeftQueue == true, let playing = currentTrack?.id, !now.queue.contains(playing),
               let back = merged.firstIndex(of: playing) {
                restored.currentIndex = back
                restored.currentLeftQueue = nil
            } else if leaves || now.currentLeftQueue == true {
                restored.currentIndex = now.currentIndex.flatMap { Self.placeBefore($0, in: now.queue, after: merged) }
                restored.currentLeftQueue = true
            } else {
                restored.currentIndex = now.currentIndex.flatMap { Self.place(of: $0, in: now.queue, after: merged) }
            }
            queueManager.restore(from: restored)
        }
        syncQueueSnapshot()
        preloadNextInEngine()
        return QueueMutationUndoEntry(
            actionName: entry.actionName,
            queueSnapshot: now,
            queueBefore: queueManager.queue,
            placeBefore: queuePlace,
            playbackTimeSeconds: playbackProgress.currentTimeSeconds,
            wasPlaying: playbackStatus == .playing,
            mark: entry.mark
        )
    }

    /// Where the entry at `index` of `old` is in `new`, or the nearest one before it that is still there.
    nonisolated static func place(of index: Int, in old: [UUID], after new: [UUID]) -> Int? {
        guard old.indices.contains(index) else { return nil }
        let present = Set(new)
        guard let kept = old[...index].lastIndex(where: present.contains) else { return new.isEmpty ? nil : 0 }
        // The same copy, when the song is in the queue more than once.
        let copy = old[...kept].filter { $0 == old[kept] }.count
        let places = new.indices.filter { new[$0] == old[kept] }
        return places.indices.contains(copy - 1) ? places[copy - 1] : places.last
    }

    /// Where the queue stands when the playing song is not in `new`: on the nearest song before it. Nil when there is none,
    /// then the first song comes next.
    nonisolated static func placeBefore(_ index: Int, in old: [UUID], after new: [UUID]) -> Int? {
        let present = Set(new)
        guard old.indices.contains(index), let kept = old[...index].lastIndex(where: present.contains) else { return nil }
        return place(of: kept, in: old, after: new)
    }

    /// Takes edits that can't be undone or repeated any more out of Edit > Undo, where they would do nothing.
    private func forgetQueueEdits(_ entries: [QueueMutationUndoEntry]) {
        for manager in registeredUndoManagers.allObjects {
            for entry in entries { manager.removeAllActions(withTarget: entry.mark) }
        }
    }

    /// Re-applies the most recently undone queue edit.
    @discardableResult
    public func redoQueueMutation() async -> Bool {
        if let primary = primaryState {
            return await primary.redoQueueMutation()
        }
        guard let entry = queueRedoStack.last else { return false }
        for manager in registeredUndoManagers.allObjects { manager.removeAllActions(withTarget: entry.mark) }
        redoQueueEdit(entry.mark)
        if let undoManager = undoManagerInFront { registerQueueUndo(entry.actionName, entry.mark, isUndo: true, on: undoManager) }
        return true
    }

    private func redoQueueEdit(_ mark: QueueEditMark) {
        guard let place = queueRedoStack.lastIndex(where: { $0.mark === mark }) else { return }
        let isNewest = place == queueRedoStack.count - 1
        let entry = queueRedoStack.remove(at: place)
        queueUndoStack.append(applyQueueEdit(entry, isNewest: isNewest))
        syncQueueUndoFlags()
        showToast(String(localized: "Redid \(entry.actionName)"), detail: String(localized: "\(countText(queueManager.queue.count, "track")) in queue"))
    }

    // MARK: - Mac Named Listening Sessions (Saved Queues · D4)

    public func refreshSavedListeningSessions() async {
        if let primary = primaryState {
            await primary.refreshSavedListeningSessions()
            return
        }
        let fetched = (try? await database.fetchSavedQueues()) ?? []
        savedListeningSessions = fetched
        if let activeID = activeListeningSessionID, !fetched.contains(where: { $0.id == activeID }) {
            activeListeningSessionID = nil
        }
    }

    @discardableResult
    public func saveCurrentQueueAsSession(name rawName: String) async -> SavedQueue? {
        if let primary = primaryState {
            return await primary.saveCurrentQueueAsSession(name: rawName)
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !queueTrackIDs.isEmpty else { return nil }
        let place = queuePlaceToKeep
        let session = SavedQueue(
            name: trimmed,
            trackIDs: queueTrackIDs,
            currentIndex: place.index,
            currentPositionSeconds: place.seconds,
            updatedAt: Date()
        )
        do {
            try await database.upsertSavedQueue(session)
            activeListeningSessionID = session.id
            await refreshSavedListeningSessions()
            showToast(String(localized: "Session Saved"), detail: String(localized: "“\(trimmed)” (\(countText(session.trackIDs.count, "track")))"))
            return session
        } catch {
            showToast(String(localized: "Could Not Save Session"), detail: error.plainText, isError: true)
            return nil
        }
    }

    @discardableResult
    public func restoreListeningSession(id: UUID, autoPlay: Bool = false) async -> Bool {
        if let primary = primaryState {
            return await primary.restoreListeningSession(id: id, autoPlay: autoPlay)
        }
        guard let session = try? await database.fetchSavedQueue(id: id), !session.trackIDs.isEmpty else {
            return false
        }
        let previous = queueManager.snapshot()
        let prevTime = playbackProgress.currentTimeSeconds
        let wasPlaying = playbackStatus == .playing
        let fetched = (try? await database.fetchTracks(ids: session.trackIDs)) ?? []
        var byID: [UUID: Track] = [:]
        for t in fetched { byID[t.id] = t }
        let kept = session.trackIDs.indices.filter { byID[session.trackIDs[$0]].map { !$0.isOffline } ?? false }
        let orderedTracks = kept.compactMap { byID[session.trackIDs[$0]] }
        guard !orderedTracks.isEmpty else {
            showToast(String(localized: "Session Unavailable"), detail: String(localized: "Tracks in “\(session.name)” are currently offline or missing."), isError: true)
            return false
        }
        if activeAlbumSessionTracker != nil {
            _ = await endAlbumSession()
        }
        cacheResolvedTracks(orderedTracks)
        // Songs that are gone or offline by now moved the others up. Without its own song, the session goes on with the next one.
        let clampedIndex = kept.firstIndex { $0 >= session.currentIndex } ?? orderedTracks.count - 1
        let hasItsSong = kept[clampedIndex] == session.currentIndex
        invalidateAlbumShuffleMetaFetch()
        queueManager.replaceQueue(
            orderedTracks.map(\.id),
            startAt: clampedIndex,
            tracksByID: byID,
            preserveOrder: true
        )
        syncQueueSnapshot()
        recordQueueReplacementUndoIfNeeded(previous: previous, previousTime: prevTime, wasPlaying: wasPlaying)
        activeListeningSessionID = session.id

        let targetTrack = orderedTracks[clampedIndex]
        let resumePos = hasItsSong
            ? min(max(0, session.currentPositionSeconds), max(0, targetTrack.effectiveDurationSeconds - 1)) : 0
        if autoPlay {
            guard await startPlaybackOfCurrentQueueTrack(startAt: resumePos) else { return false }
        } else {
            wait(in: targetTrack, at: resumePos)
        }
        showToast(String(localized: "Session Restored"), detail: String(localized: "“\(session.name)” · \(countText(orderedTracks.count, "track"))"))
        return true
    }

    public func deleteListeningSession(id: UUID) async {
        let initiatingUndo = undoManager
        await (primaryState ?? self).deleteListeningSession(id: id, undoManager: initiatingUndo)
    }

    private func deleteListeningSession(id: UUID, undoManager: UndoManager?) async {
        let removed = savedListeningSessions.first { $0.id == id }
        guard !isSwitchingLibrary else { return }
        let targetDB = database
        let expectedGen = activeLibraryGeneration
        let expectedDBID = ObjectIdentifier(targetDB)
        guard await isSaved({ try await targetDB.deleteSavedQueue(id: id) }) else { return }
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return
        }
        try? await targetDB.upsertSidecarTombstone(SidecarTombstone(
            entityKind: SidecarMergeEngine.EntityKind.savedQueue,
            entityID: id.uuidString,
            deletedAt: Date()
        ))
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return
        }
        let wasActive = activeListeningSessionID == id
        if wasActive { activeListeningSessionID = nil }
        await refreshSavedListeningSessions()
        guard let removed, let undoManager else { return }
        trackRegisteredUndoManager(undoManager)
        undoManager.registerUndo(withTarget: self) { target in
            Task { @MainActor in
                guard !target.isSwitchingLibrary, target.activeLibraryGeneration == expectedGen,
                      ObjectIdentifier(target.database) == expectedDBID else { return }
                // Newer than its deletion, otherwise the next sync with an iPhone deletes it again.
                var back = removed
                back.updatedAt = (try? await targetDB.takeBackDeletion(of: id.uuidString, entityKind: SidecarMergeEngine.EntityKind.savedQueue)) ?? Date()
                try? await targetDB.upsertSavedQueue(back)
                if wasActive { target.activeListeningSessionID = id }
                await target.refreshSavedListeningSessions()
            }
        }
        undoManager.setActionName(String(localized: "Delete Session"))
    }

    /// Songs are still selected after they were added to the queue. Play then means the queue, not these songs alone.
    private func rememberSelectionAsQueued() {
        if playbackStatus == .stopped { selectionWhenStopped = selectedTrackIDs }
    }

    public func playNext(_ tracks: [Track]) {
        rememberSelectionAsQueued()
        if let primary = primaryState {
            primary.playNext(tracks)
            return
        }
        let online = tracks.filter { !$0.isOffline }
        guard !online.isEmpty else { return saySongsAreOffline(tracks) }
        let previous = queueManager.snapshot()
        cacheResolvedTracks(online)
        queueManager.playNext(online.map(\.id))
        syncQueueSnapshot()
        preloadNextInEngine()
        pushQueueMutationUndo(actionName: String(localized: "Play Next"), previous: previous)
        showToast(String(localized: "Queued Play Next"), detail: countText(online.count, "track"))
    }

    public func appendToQueue(_ tracks: [Track]) {
        rememberSelectionAsQueued()
        if let primary = primaryState {
            primary.appendToQueue(tracks)
            return
        }
        let online = tracks.filter { !$0.isOffline }
        guard !online.isEmpty else { return saySongsAreOffline(tracks) }
        let previous = queueManager.snapshot()
        cacheResolvedTracks(online)
        queueManager.append(online.map(\.id))
        syncQueueSnapshot()
        preloadNextInEngine()
        pushQueueMutationUndo(actionName: String(localized: "Add to Queue"), previous: previous)
        showToast(String(localized: "Added to Queue"), detail: countText(online.count, "track"))
    }

    public func moveQueueItems(from source: IndexSet, to destination: Int) {
        if let primary = primaryState {
            primary.moveQueueItems(from: source, to: destination)
            return
        }
        let previous = queueManager.snapshot()
        queueManager.move(fromOffsets: source, toOffset: destination)
        syncQueueSnapshot()
        preloadNextInEngine()
        pushQueueMutationUndo(actionName: String(localized: "Reorder Queue"), previous: previous)
    }

    public func removeQueueItem(at index: Int) {
        if let primary = primaryState {
            primary.removeQueueItem(at: index)
            return
        }
        let previous = queueManager.snapshot()
        queueManager.remove(at: index)
        syncQueueSnapshot()
        preloadNextInEngine()
        pushQueueMutationUndo(actionName: String(localized: "Remove from Queue"), previous: previous)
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
        let previous = queueManager.snapshot()
        invalidateAlbumShuffleMetaFetch()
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
        pushQueueMutationUndo(actionName: String(localized: "Clear Upcoming"), previous: previous)
    }

    public func clearQueue() {
        if let primary = primaryState {
            primary.clearQueue()
            return
        }
        if activeAlbumSessionTracker != nil {
            endAlbumSessionOnInterrupt()
        }
        let previous = queueManager.snapshot()
        invalidateAlbumShuffleMetaFetch()
        invalidateContinuousAutoDJ(clearSelectedSource: true)
        autoDJPreviewTask?.cancel()
        bookmarkConfirmationDismissTask?.cancel()
        queueManager.clear()
        syncQueueSnapshot()
        preloadNextInEngine()
        // The next song may already be buffered. It is not in the queue any more.
        playbackEngine.dropBufferedTransition()
        pushQueueMutationUndo(actionName: String(localized: "Clear Queue"), previous: previous)
    }

    public func jumpToQueueIndex(_ index: Int) async {
        if let primary = primaryState {
            await primary.jumpToQueueIndex(index)
            return
        }
        if queueManager.jumpTo(index: index) != nil {
            endNeedleDropForChoice()
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack()
            scheduleAutoDJTopUpIfNeeded()
        }
    }

    public func saveQueueAsPlaylist(name: String) async {
        if let primary = primaryState {
            await primary.saveQueueAsPlaylist(name: name)
            return
        }
        let playlist = queueManager.saveQueueAsPlaylist(name: name)
        do {
            try await database.upsertManualPlaylist(playlist)
        } catch {
            showToast(String(localized: "Playlist Update Failed"), detail: error.plainText, isError: true)
            return
        }
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        registerUndo(ofNew: .playlist(playlist.id), String(localized: "New Playlist"))
        showToast(String(localized: "Saved Queue"), detail: String(localized: "Created playlist \"\(name)\""))
    }

    public func startAutoDJ(seed: AutoDJSeed, count: Int = 30) async {
        await startContinuousAutoDJ(seed: seed, weightedPreset: nil, batchCountOverride: count)
    }

    func scheduleAutoDJTopUpIfNeeded() {
        scheduleWave2AutoDJTopUpIfNeeded()
    }

    /// Starts a live Internet Radio stream, pausing local playback so both never play simultaneously.
    public func playInternetRadioStation(_ station: InternetRadioStation) {
        if let primary = primaryState {
            primary.playInternetRadioStation(station)
            return
        }
        if isABXBlindSessionActive || editionCompareState.isAuditioning {
            stopEditionCompareAudition()
        }
        if activeAlbumSessionTracker != nil {
            endAlbumSessionOnInterrupt()
        }
        // Also a song that is still being opened: it would start in a moment and end the radio.
        newPlayWish()
        playbackEngine.pause()
        internetRadioPlayer.play(station: station)
    }

    public func stopInternetRadio() {
        if let primary = primaryState {
            primary.stopInternetRadio()
            return
        }
        internetRadioPlayer.stop()
    }

    /// Deep-link navigation helpers for Command Palette and Menu Bar commands.
    public func openDSPLab() {
        navigate(to: .eqAndDSP)
        eqConsoleTab = .dspLab
    }

    public func openABXComparator() {
        navigate(to: .eqAndDSP)
        eqConsoleTab = .abxComparator
    }

    public func openLiveInternetRadio() {
        navigate(to: .radio)
        radioWorkspaceMode = .liveRadio
    }

    public func openDiscoveryLab() {
        navigate(to: .radio)
        radioWorkspaceMode = .discover
    }

    public func openAudioIntegrityVerifier() {
        navigate(to: .libraryHealth)
        openIntegrityVerifierNonce &+= 1
    }

    public func openListeningJournal() {
        navigate(to: .playQueue)
        openListeningJournalNonce &+= 1
    }

    public func openLyricsSyncStudio() {
        guard !selectedTracks.isEmpty || currentTrack != nil else {
            showToast(String(localized: "Select or Play a Track"), detail: String(localized: "Choose a track to sync lyrics in Lyrics Studio."))
            return
        }
        leaveTheater()
        inspectorTab = .lyrics
        setRightPanel(.artworkInspector)
        openLyricsSyncStudioNonce &+= 1
    }

    /// The songs that were selected when the music stopped. Selecting others afterwards means "play these".
    var selectionChangedSinceStop: Bool {
        !selectedTrackIDs.isEmpty && selectedTrackIDs != selectionWhenStopped
    }

    /// Play after Stop goes on with the queue: the same song after Stop, the one after it when a song had ended
    /// (Stop After This Song, sleep timer). False when the queue is empty or was played to its end.
    func continueStoppedQueue() -> Bool {
        guard playbackStatus == .stopped else { return false }
        guard let queuedID = queueManager.currentTrackID else {
            // Songs were added while nothing had been played yet.
            guard queueManager.queue.contains(where: { tracksByID[$0]?.isOffline != true }) else { return false }
            stoppedBecauseSongEnded = false
            queueManager.stopAfterCurrent = false // as below
            Task { await advanceToNextPlayableTrack() }
            return true
        }
        // The stopped song was taken out of the queue: the one after it is next, not the one before it.
        // With Repeat All the first song comes after the last one.
        let songLeftQueue = queueManager.playingIndex == nil && queueManager.trackIDWhenSongEnds != nil
        if stoppedBecauseSongEnded || songLeftQueue {
            guard queueManager.repeatMode == .one || queueManager.repeatMode == .all
                    || queueManager.upcomingTrackIDs.first != nil else { return false }
            stoppedBecauseSongEnded = false
            // Switched on again while the music stood still, it means the song that starts now.
            queueManager.stopAfterCurrent = false
            Task { await advanceToNextPlayableTrack() }
            return true
        }
        guard tracksByID[queuedID]?.isOffline != true else { return false }
        let place = placeToStart.flatMap { $0.trackID == queuedID ? $0.seconds : nil }
        Task { await startPlaybackOfCurrentQueueTrack(startAt: place) }
        return true
    }

    /// Play or Pause beside the name of one song, as on Home: that song, whatever is selected in a list and also when it
    /// has ended. The button in the player goes on with the queue or the selection instead.
    func togglePlayPause(ofShown track: Track, inContext contextTracks: [Track]? = nil) {
        let player = primaryState ?? self
        guard player.currentTrack?.id == track.id else {
            Task { await playTrack(track, inContext: contextTracks) }
            return
        }
        if player.playbackStatus == .stopped {
            if blockedByBlindTest() { return }
            guard player.tracksByID[track.id]?.isOffline != true else { return saySongsAreOffline([track]) }
            guard player.queueManager.currentTrackID == track.id else {
                Task { await playTrack(track, inContext: contextTracks) }
                return
            }
            if !player.stoppedBecauseSongEnded, player.continueStoppedQueue() { return }
            Task { await player.restartTrack(track) }
            return
        }
        // Otherwise this press would only end the station.
        if player.playbackStatus == .paused, player.internetRadioPlayer.activeStation != nil {
            player.internetRadioPlayer.stop()
        }
        player.togglePlayPause()
    }

    /// Space on an album or a recording whose song is in the player. False when that has ended and nothing follows: then it
    /// begins again. The button in the player goes on with the selection or the first song of the library instead.
    func togglesPlayPauseOfLoadedAlbum() -> Bool {
        let player = primaryState ?? self
        guard player.playbackStatus == .stopped, player.internetRadioPlayer.activeStation == nil else {
            togglePlayPause()
            return true
        }
        return blockedByBlindTest() || player.continueStoppedQueue()
    }

    /// The list of a large library is not in memory. The first song is the one on top of it in this window.
    private func playsFirstSongOfLargeList() -> Bool {
        guard supportsVirtualizedTableForCurrentDestination, virtualizedRowCount > 0 else { return false }
        Task { [weak self] in
            guard let self else { return }
            let first = (try? await virtualizedTrackStore.orderedTrackIDs(
                query: searchQuery,
                sourceID: virtualizedActiveSourceID,
                sort: virtualizedActiveSortSpec,
                onlineOnly: true,
                virtualTags: virtualTags,
                limit: 1
            )) ?? []
            guard let id = first.first, let track = try? await database.fetchTrack(id: id) else { return }
            await playTrack(track)
        }
        return true
    }

    public func togglePlayPause() {
        if (primaryState ?? self).playbackStatus == .stopped, blockedByBlindTest() { return }
        if let primary = primaryState {
            if primary.internetRadioPlayer.activeStation != nil,
               primary.playbackStatus != .playing {
                primary.stopInternetRadio()
                return
            }
            if primary.playbackStatus == .stopped, !selectionChangedSinceStop, primary.continueStoppedQueue() {
                return
            }
            if primary.playbackStatus == .stopped,
               let first = selectedTracks.first ?? displayedTracks.first(where: { !$0.isOffline }) {
                Task { await self.playTrack(first) }
                return
            }
            if primary.playbackStatus == .stopped, playsFirstSongOfLargeList() { return }
            primary.togglePlayPause()
            return
        }
        if internetRadioPlayer.activeStation != nil && playbackStatus != .playing {
            internetRadioPlayer.stop()
            return
        }
        if playbackStatus == .paused {
            internetRadioPlayer.stop()
        }
        if playbackStatus == .stopped {
            if !selectionChangedSinceStop, continueStoppedQueue() { return }
            if let first = selectedTracks.first ?? displayedTracks.first(where: { !$0.isOffline }) {
                Task { await playTrack(first) }
                return
            }
            if playsFirstSongOfLargeList() { return }
        }
        if playbackStatus == .playing, let track = currentTrack, !isNeedleDropActive, track.id != sampledTrackID {
            let elapsed = currentTimeSeconds
            let duration = max(durationSeconds, track.effectiveDurationSeconds)
            Task { await persistResumePositionIfNeeded(for: track, elapsedSeconds: elapsed, durationSeconds: duration) }
        }
        // Pausing and resuming both set the level themselves.
        cancelFadeOutAndStop(restoreVolume: false)
        playbackEngine.togglePlayPause()
    }

    public func nextTrack() async {
        if let primary = primaryState {
            await primary.nextTrack()
            return
        }
        if blockedByBlindTest() { return }
        // Playback moves on first. Everything about the outgoing track is captured here and saved
        // afterwards, because the database can be busy for seconds during a folder scan.
        let outgoing = currentTrack
        let elapsed = currentTimeSeconds
        let duration = durationSeconds
        // A song that came back with its queue only waits at its place, and one that is still opening has not begun. Passing
        // it over is no skip in the middle. A song that was heard also opens again, on another output or after a seek.
        let wasHeard = placeToStart == nil && (playbackEngine.status != .loading || accumulatedListenSeconds > 0)
        var savingOutgoing: Task<Void, Never>?
        if let outgoing {
            recordAlbumSessionSkip(trackID: outgoing.id)
            savingOutgoing = saveListeningState(of: outgoing)
        }
        cancelFadeOutAndStop(restoreVolume: true)
        // Songs of a drive that is away are passed over. With nothing behind them the queue stays where it is.
        let before = queueManager.snapshot()
        var nextID = queueManager.nextTrack(manual: true)
        var away: [Track] = []
        while away.count < queueManager.queue.count, let song = nextID.flatMap({ queuedTrack(for: $0) }), song.isOffline {
            away.append(song)
            nextID = queueManager.nextTrack(manual: true)
        }
        if nextID == nil, !away.isEmpty {
            queueManager.restore(from: before)
            saySongsAreOffline(away)
        }
        if nextID != nil {
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack()
            // Going on with Next, one would come to the end of the queue before a song has ended and called for more.
            scheduleAutoDJTopUpIfNeeded()
        } else {
            playbackCommandCount &+= 1
            stoppedBecauseSongEnded = true
            playbackEngine.stop()
            if activeAlbumSessionTracker != nil {
                _ = await endAlbumSession()
            }
        }
        await savingOutgoing?.value
        if let outgoing, wasHeard, elapsed > 3.0, duration > 10.0, elapsed / duration < 0.45 {
            await recordSkip(of: outgoing, durationPlayed: elapsed)
        }
    }

    private func recordSkip(of track: Track, durationPlayed: Double) async {
        try? await database.recordPlay(trackID: track.id, completed: false, durationPlayed: durationPlayed)
        await showSavedPlayCounts(of: track.id)
    }

    /// Where `track` is now. Nil while the engine does not have it open: before a song is ready and after the music has
    /// stopped, the time belongs to another song or is 0:00, and saving that would lose the place.
    private func placeNow(in track: Track) -> Double? {
        guard playbackEngine.status == .playing || playbackEngine.status == .paused,
              playbackEngine.currentTrack?.id == track.id, track.id != sampledTrackID,
              !playbackEngine.isPrivateABXAuditionActive, !isNeedleDropActive else { return nil }
        return playbackEngine.liveCurrentTimeSeconds
    }

    /// Play after Stop goes on with the queue unless other songs were selected since; see `selectionChangedSinceStop`.
    func noteSelectionAtStop() {
        if playbackStatus != .stopped { selectionWhenStopped = selectedTrackIDs }
    }

    /// Captures how far `track` got and how long it was heard, then saves both without holding up playback.
    @discardableResult
    func saveListeningState(of track: Track) -> Task<Void, Never> {
        let duration = max(durationSeconds, track.effectiveDurationSeconds)
        let recordedAt = hasRecordedCurrentPlayEvent ? currentPlayEventRecordedAt : nil
        let listened = accumulatedListenSeconds
        let generation = activeLibraryGeneration
        let resume = placeNow(in: track).flatMap {
            rememberResumePosition(for: track, elapsedSeconds: $0, durationSeconds: duration)
        }
        return Task { @MainActor [weak self] in
            guard let self, self.activeLibraryGeneration == generation else { return }
            if let resume {
                try? await self.database.updateResumePosition(trackID: resume.trackID, seconds: resume.seconds)
            }
            guard self.activeLibraryGeneration == generation, let recordedAt, listened > 0 else { return }
            await self.savePlayDuration(trackID: track.id, recordedAt: recordedAt, seconds: listened)
        }
    }

    public func previousTrack() async {
        if let primary = primaryState {
            await primary.previousTrack()
            return
        }
        if blockedByBlindTest() { return }
        // The song paused for the radio would silently go back to its beginning. The buttons in the windows are off then.
        if internetRadioPlayer.isOn { return }
        cancelFadeOutAndStop(restoreVolume: true)
        if placeToStart != nil, playbackEngine.status == .stopped, currentTimeSeconds > 3.0 {
            seek(to: 0)
            return
        }
        // While a track is still opening, the elapsed time belongs to the one before it.
        if currentTimeSeconds > 3.0, playbackEngine.status != .loading {
            try? await playbackEngine.seek(to: 0)
            lastObservedPlaybackTime = 0
            updateExternalNowPlaying()
            return
        }
        if queueManager.previousTrack() != nil {
            syncQueueSnapshot()
            await startPlaybackOfCurrentQueueTrack()
        } else if playbackEngine.status == .playing || playbackEngine.status == .paused {
            // Nothing comes before the first song. It begins again, as on the iPhone.
            seek(to: 0)
        }
    }

    public func seek(to seconds: Double) {
        if let primary = primaryState {
            primary.seek(to: seconds)
            return
        }
        if isNeedleDropActive {
            stopNeedleDrop()
        }
        cancelFadeOutAndStop(restoreVolume: true)
        if playbackEngine.status == .stopped, let track = currentTrack,
           placeToStart?.trackID == track.id || playbackEngine.currentTrack?.id != track.id {
            // The engine still has the song from before, or none.
            placeToStart = (track.id, max(0, seconds))
            playbackProgress.currentTimeSeconds = max(0, seconds)
            return
        }
        lastObservedPlaybackTime = seconds
        // The engine keeps the wish until the song is open.
        if playbackEngine.status == .loading { playbackProgress.currentTimeSeconds = max(0, seconds) }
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
    internal func startPlaybackOfCurrentQueueTrack(ignoreSavedResume: Bool = false, startAt place: Double? = nil) async -> Bool {
        await startCurrentQueueTrack(ignoreSavedResume: ignoreSavedResume, startAt: place) == .started
    }

    /// `overtaken`: another song, Stop or the sleep timer came while this one was still being opened.
    private enum SongStart { case started, failed, overtaken }

    private func startCurrentQueueTrack(ignoreSavedResume: Bool = false, startAt place: Double? = nil) async -> SongStart {
        playbackCommandCount &+= 1
        let commandCount = playbackCommandCount
        placeToStart = nil
        stoppedBecauseSongEnded = false
        // A fade-out belongs to the music it was asked for. It must not stop what is started now.
        cancelFadeOutAndStop(restoreVolume: true)
        if internetRadioPlayer.activeStation != nil {
            internetRadioPlayer.stop()
        }
        if isABXBlindSessionActive || editionCompareState.isAuditioning {
            editionCompareState.isAuditioning = false
            editionCompareState.isSwitching = false
            isABXBlindSessionActive = false
            playbackEngine.setABXGainTrimDb(0.0)
        }
        if let previousTrack = currentTrack,
           playbackStatus == .playing || playbackStatus == .paused {
            // Not awaited: the new track must not wait for the database.
            saveListeningState(of: previousTrack)
        }
        sampledTrackID = nil
        guard let tid = queueManager.currentTrackID,
              var track = await resolveFullTrack(id: tid),
              // In a large library a song may come from the database. Next was pressed again meanwhile, and that song has started.
              queueManager.currentTrackID == tid else { return .failed }
        // Stop was pressed meanwhile, or the same song was started again.
        guard playbackCommandCount == commandCount else { return .overtaken }
        // In a smaller library the song itself knows it, also a newer place that came from the phone.
        if tracksByID[tid] == nil, let place = placesInRecordings[tid] { track.resumePositionSeconds = place }
        self.currentTrack = track
        self.scrobbleTrackedTrackID = track.id
        self.hasScrobbledCurrentPlay = false
        self.currentPlayStartedAt = Date()
        self.hasRecordedCurrentPlayEvent = false
        self.currentPlayEventRecordedAt = nil
        self.lastObservedPlaybackTime = 0
        self.accumulatedListenSeconds = 0

        let savedResume = ignoreSavedResume ? nil : track.resumePositionSeconds
        let shouldResume = ResumePlaybackHelper.shouldResume(
            durationSeconds: track.effectiveDurationSeconds,
            resumePositionSeconds: savedResume,
            thresholdMinutes: preferences.resumeThresholdMinutes
        )
        let start = place ?? (shouldResume ? (savedResume ?? 0) : 0)
        // Opening can take seconds on a sleeping drive. The place and length of the song before must not stand beside the
        // new name until then, and a click on the seek bar must not be measured by them.
        playbackProgress.currentTimeSeconds = start
        playbackProgress.durationSeconds = track.effectiveDurationSeconds

        do {
            try await playbackEngine.play(track: track, startAt: start)
            guard playbackCommandCount == commandCount, playbackEngine.status != .stopped else { return .overtaken }
            if start > 0 { self.lastObservedPlaybackTime = start }
            if place == nil, shouldResume, let pos = savedResume {
                let formatted = ResumePlaybackHelper.formattedTimestamp(pos)
                let trackToRestart = track
                showToast(
                    String(localized: "Resuming at \(formatted)"),
                    actionTitle: String(localized: "Start Over")
                ) { [weak self] in
                    guard let self else { return }
                    Task { await self.restartTrack(trackToRestart) }
                }
            }
            preloadNextInEngine()
            updateExternalNowPlaying()
            // Not awaited: without an answer from the network it takes half a minute, and the song is on already.
            let startedTrack = track
            Task { await scrobbleManager.notifyNowPlaying(track: startedTrack) }
            #if !MAC_APP_STORE
            if preferences.discordPresenceEnabled {
                await discordPresence.updatePresence(track: track, elapsedSeconds: start, isPlaying: true)
            }
            #endif
            return playbackEngine.currentTrack?.id == track.id ? .started : .overtaken
        } catch {
            playbackEngine.stop()
            playbackStatus = .stopped
            endAlbumSessionOnInterrupt()
            showToast(String(localized: "Playback Error"), detail: error.plainText, isError: true)
            return .failed
        }
    }

    func loadWaveformAsync(for track: Track) {
        scheduleUnifiedWaveformLoad(for: track)
    }

    /// Single owned waveform pipeline feeding both 1,536-bin spectral and 360-bin SQLite legacy peaks.
    func scheduleUnifiedWaveformLoad(for track: Track?) {
        let db = self.database
        let expectedLibraryGen = self.activeLibraryGeneration
        playbackProgress.loadUnifiedWaveform(for: track, database: db) { [weak self] trackID, peaks, shouldPersist in
            guard let self, self.activeLibraryGeneration == expectedLibraryGen, !self.isSwitchingLibrary else { return }
            if self.currentTrack?.id == trackID {
                self.currentTrack?.waveformPeaks = peaks
            }
            // Not into `allTracks`: that would copy the whole library and draw every page again for each song that starts.
            if shouldPersist {
                let encoded = Self.encodeWaveformData(peaks)
                Task.detached(priority: .utility) {
                    try? await db.updateWaveform(trackID: trackID, peaks: encoded)
                }
            }
        }
    }

    /// Loads plain and synced LRC lyrics on demand from SQLite (since bulk list queries omit lyrics blobs)
    /// and falls back to embedded audio tags and sidecar `.lrc`/`.txt` files off the main actor.
    public func loadLyrics(for track: Track) async -> LyricsData {
        let row = try? await database.fetchTrack(id: track.id)
        // Cleared in the library only: what still stands in the file or beside it must not come back. The iPhone does the same.
        if let row, row.userEditedFields.contains(TrackMetadataField.lyrics.rawValue), !row.hasLyrics { return LyricsData() }
        var hydrated = track
        if let row, row.hasLyrics {
            // Both from the library: a copy of the song can still hold a kind that was erased since.
            hydrated.lyricsPlain = row.lyricsPlain?.isEmpty == false ? row.lyricsPlain : nil
            hydrated.lyricsSyncedLRC = row.lyricsSyncedLRC?.isEmpty == false ? row.lyricsSyncedLRC : nil
        }
        let target = hydrated
        return await Task.detached(priority: .userInitiated) {
            await FileReading.run { LyricsManager.loadLyrics(for: URL(fileURLWithPath: target.filePath), track: target) }
        }.value
    }

    /// The song whose words the theater and the remote control show: none while the radio is heard instead.
    var songWithShownLyrics: Track? { isRadioPlayingInMenuBar ? nil : currentTrack }

    /// Changes with that song and when something in the library was edited.
    var shownLyricsKey: [String?] {
        let song = songWithShownLyrics
        return [song?.id.uuidString, "\(libraryDataRevision)", song?.lyricsSyncedLRC, song?.lyricsPlain]
    }

    /// The words of the song in the player. It comes from a list, and the rows of the lists have no lyrics, only the note that
    /// there are some.
    func lyricsOfShownSong() async -> LyricsData {
        guard let song = songWithShownLyrics else { return LyricsData() }
        let key = shownLyricsKey
        if let loadedLyrics, loadedLyrics.key == key { return loadedLyrics.lyrics }
        let lyrics = await loadLyrics(for: song)
        if key == shownLyricsKey, !Task.isCancelled { loadedLyrics = (key, lyrics) }
        return lyrics
    }

    /// The same for the remote control, which asks every second and must not wait: nil until they are read.
    func lyricsOfShownSongIfLoaded() -> LyricsData? {
        let key = shownLyricsKey
        if let loadedLyrics, loadedLyrics.key == key { return loadedLyrics.lyrics }
        if songWithShownLyrics != nil, lyricsBeingLoaded != key {
            lyricsBeingLoaded = key
            Task { [weak self] in
                _ = await self?.lyricsOfShownSong()
                if self?.lyricsBeingLoaded == key { self?.lyricsBeingLoaded = nil }
            }
        }
        // During a scan the library changes all the time. The words of the same song stay until they are read again.
        return loadedLyrics?.key.first == key.first ? loadedLyrics?.lyrics : nil
    }

    func isSampleLibrarySource(_ source: LibrarySource) -> Bool {
        let lowerName = source.name.lowercased()
        if lowerName == "sample library" || lowerName == "demo library" {
            return true
        }
        let demoRoot = appDataDirectory.appendingPathComponent("DemoLibrary", isDirectory: true).standardizedFileURL.path
        let srcPath = URL(fileURLWithPath: source.rootPath).standardizedFileURL.path
        return srcPath == demoRoot || srcPath.hasPrefix(demoRoot + "/")
    }

    func isSampleLibraryTrack(_ track: Track) -> Bool {
        if let sid = track.sourceID,
           let src = sources.first(where: { $0.id == sid }),
           isSampleLibrarySource(src) {
            return true
        }
        let demoRoot = appDataDirectory.appendingPathComponent("DemoLibrary", isDirectory: true).standardizedFileURL.path
        let trackPath = URL(fileURLWithPath: track.filePath).standardizedFileURL.path
        return trackPath == demoRoot || trackPath.hasPrefix(demoRoot + "/")
    }

    nonisolated static func resolvedID3Version(from pref: ID3WriteVersionPreference) -> ID3Version? {
        switch pref {
        case .preserveExisting: return nil
        case .v23: return .v23
        case .v24: return .v24
        }
    }

    /// Copies ratings and play counts into the files. Callers check `writeRatingsAndPlayCountsToTags` first.
    func writePlayStatsTagsInBackground(_ tracks: [Track]) {
        let writable = tracks.filter { $0.cueSheetPath == nil && $0.cueTrackNumber == nil }
        guard !writable.isEmpty, beginWriteOperation() else { return }
        let writer = safeTagWriter
        let policy = preferences.tagWritePolicy
        let id3Version = Self.resolvedID3Version(from: preferences.id3WriteVersion)
        for track in writable { folderWatcher.suppressPath(track.filePath, duration: 5.0) }
        let db = database
        Task { @MainActor [weak self] in
            defer { self?.endWriteOperation() }
            let rows = (try? await db.fetchTracks(ids: writable.map(\.id))) ?? []
            let stamps = await Task.detached(priority: .utility) {
                let upToDate = Self.unchangedSinceLastScan(rows)
                let written = writable.filter {
                    (try? writer.writePlayStats(of: $0, policy: policy, id3Version: id3Version)) != nil
                }
                return Self.fileStamps(of: written.filter { upToDate.contains($0.id) })
            }.value
            try? await db.updateFileStamps(stamps)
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
        if shouldSuppressNextTrackPreloadForWaveN() {
            playbackEngine.preloadNext(track: nil)
            return
        }
        if let nextID = queueManager.trackIDWhenSongEnds {
            if let nextTrack = tracksByID[nextID] ?? resolvedTrackCache[nextID] {
                if !nextTrack.isOffline {
                    playbackEngine.preloadNext(track: nextTrack)
                } else {
                    playbackEngine.preloadNext(track: nil)
                }
            } else {
                Task { [weak self] in
                    guard let self, let resolved = await self.resolveFullTrack(id: nextID) else { return }
                    // The queue may have been changed while the song was read, and another one is ready by now.
                    guard !resolved.isOffline, !self.stopAfterCurrent, !self.shouldSuppressNextTrackPreloadForWaveN(),
                          self.queueManager.trackIDWhenSongEnds == nextID else { return }
                    self.playbackEngine.preloadNext(track: resolved)
                }
            }
        } else {
            playbackEngine.preloadNext(track: nil)
        }
    }

    /// Asked away from the main thread: a drive that has just gone can take a moment to say so.
    private func isMusicFolderGone(of track: Track) async -> Bool {
        let roots = sources.map(\.rootPath).filter { track.filePath.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
        guard let root = roots.max(by: { $0.count < $1.count }) else { return false }
        return await Task.detached(priority: .userInitiated) { !FileManager.default.fileExists(atPath: root) }.value
    }

    func handleTrackDidFinish(_ finished: Track) async {
        let playStartedAt = currentPlayStartedAt
        let commandCount = playbackCommandCount
        let brokeOff = unreadableTrackID == finished.id
        // What was still buffered has played on since, but a stopped engine already says 0.
        let brokeOffAt = max(unreadableTrackPlace, lastObservedPlaybackTime)
        if brokeOff {
            unreadableTrackID = nil
            unreadableTracksInARow += 1
        } else {
            unreadableTracksInARow = 0
        }
        // Neither this nor the play duration below is waited for: the next song must not wait for the database, which can
        // be busy for seconds during a folder scan.
        if brokeOff {
            // The drive went away or the file is damaged: a long recording goes on from here the next time.
            if let resume = rememberResumePosition(for: finished, elapsedSeconds: brokeOffAt, durationSeconds: finished.effectiveDurationSeconds) {
                Task { [database] in try? await database.updateResumePosition(trackID: resume.trackID, seconds: resume.seconds) }
            }
        } else if finished.resumePositionSeconds != nil
            || (currentTrack?.id == finished.id && currentTrack?.resumePositionSeconds != nil)
            || (placesInRecordings[finished.id] ?? nil) != nil
            || tracksByID[finished.id]?.resumePositionSeconds != nil
        {
            updateInMemoryResumePosition(trackID: finished.id, seconds: nil)
            Task { [weak self] in await self?.clearResumePosition(for: finished.id) }
        }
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
        } else if hasRecordedCurrentPlayEvent, let recordedAt = currentPlayEventRecordedAt, effectivePlayed > 0 {
            // P0-A: Update the previously inserted threshold row with the full accumulated listening duration.
            // Captured here, because the counters start again with the next song.
            Task { [weak self] in
                await self?.savePlayDuration(trackID: finished.id, recordedAt: recordedAt, seconds: effectivePlayed)
            }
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
            _ = await scrobbleManager.handleTrackPlayback(track: finished, listenedSeconds: effectivePlayed, playedAt: playStartedAt)
            self.scrobbleQueue = (try? await database.fetchScrobbleQueue()) ?? self.scrobbleQueue
        }

        // Next, Stop or a double-click may have come while the play above was being saved. That choice stands.
        guard playbackCommandCount == commandCount else { return }
        // Starting any song sets this back.
        stoppedBecauseSongEnded = true
        scheduleAutoDJTopUpIfNeeded()

        if playbackEngine.status == .stopped {
            if fadeOutStopTask != nil || playbackEngine.didStopForSleepTimer {
                stopPlayback()
                return
            }
            // Repeat One on a damaged song, or an album on a failing drive, would otherwise go round for ever.
            if unreadableTracksInARow >= 3 {
                unreadableTracksInARow = 0
                stopPlayback()
                return
            }
            // With its whole folder gone, stay on the song, so Play goes on here when the drive is back.
            if brokeOff, await isMusicFolderGone(of: finished) {
                guard playbackCommandCount == commandCount else { return }
                stoppedBecauseSongEnded = false
                stopPlayback()
                return
            }
        }

        let stopDecision = shouldStopAfterTrackFinished(finished)
        if stopDecision.shouldStop {
            if stopAfterCurrent { stopAfterCurrent = false }
            if stopAfterTrackID == finished.id { stopAfterTrackID = nil }
            if stopAfterCurrentAlbum && stopDecision.reason == "End of Album" {
                stopAfterCurrentAlbum = false
            }
            playbackEngine.stop()
            if activeAlbumSessionTracker != nil {
                _ = await endAlbumSession()
            }
            return
        }

        if let cursorTarget = await resolvePlaybackFollowsCursorTarget(excluding: finished.id) {
            if let existingIdx = queueTrackIDs.firstIndex(of: cursorTarget.id) {
                await jumpToQueueIndex(existingIdx)
            } else {
                await playTrack(cursorTarget, inContext: nil, wish: playWishCount)
            }
            return
        }

        // CRITICAL: If AudioPlaybackEngine already performed a seamless gapless / crossfade
        // transition into the preloaded next track, DO NOT restart playbackEngine.play()!
        // Note: Allow both .playing and .paused so pausing during a gapless transition doesn't restart from 0.
        // A track that really ended stops the engine first, so "not stopped" alone means it moved on. The IDs may match:
        // Repeat One and a repeated queue entry both loop straight into the same track.
        if let engineTrack = playbackEngine.currentTrack,
           playbackEngine.status != .stopped {
            // Next or a double-click may have advanced the queue while the play was being recorded.
            // The finished track may also have been taken out of the queue while it was still playing.
            let queueID = queueManager.currentTrackID
            // Out of the queue, the engine may also have gone on with a song that is not next any more, or not queued at all.
            let finishedTrackLeftQueue = queueManager.playingIndex == nil
                || (queueID != engineTrack.id && queueManager.trackIDWhenSongEnds == engineTrack.id)
            guard queueID == finished.id || finishedTrackLeftQueue else { return }
            let nextID = queueManager.nextTrack(manual: false)
            syncQueueSnapshot()
            // The next song is buffered seconds ahead. If the queue was changed in those seconds, the queue wins.
            guard let nextID else {
                stopPlayback()
                return
            }
            if nextID != engineTrack.id {
                await startPlaybackOfCurrentQueueTrack()
                return
            }
            // The engine was given its copy when the song before began. In a large library only the queue knows of a heart since.
            let freshNext = queuedTrack(for: engineTrack.id) ?? engineTrack
            stoppedBecauseSongEnded = false
            self.currentTrack = freshNext
            self.scrobbleTrackedTrackID = freshNext.id
            self.hasScrobbledCurrentPlay = false
            self.currentPlayStartedAt = Date()
            self.hasRecordedCurrentPlayEvent = false
            self.currentPlayEventRecordedAt = nil
            self.lastObservedPlaybackTime = 0
            self.accumulatedListenSeconds = 0
            preloadNextInEngine()
            updateExternalNowPlaying()
            Task { await scrobbleManager.notifyNowPlaying(track: freshNext) }
            #if !MAC_APP_STORE
            if preferences.discordPresenceEnabled {
                await discordPresence.updatePresence(track: freshNext, elapsedSeconds: 0, isPlaying: playbackStatus == .playing)
            }
            #endif
            scheduleAutoDJTopUpIfNeeded()
            return
        }

        // Auto-DJ is still choosing what follows, for example after the last songs were taken out of the queue.
        if autoDJRunState.isRunning, queueManager.trackIDWhenSongEnds == nil, let choosing = autoDJTopUpTask {
            let wish = playWishCount
            await choosing.value
            // A station was clicked meanwhile, or the sleep timer ran out.
            guard playbackCommandCount == commandCount, playWishCount == wish, !playbackEngine.didStopForSleepTimer else { return }
        }
        await advanceToNextPlayableTrack()
        // Nothing came after the song that broke off, so Play goes on in it.
        if brokeOff, playbackCommandCount == commandCount, playbackEngine.status == .stopped,
           queueManager.currentTrackID == finished.id {
            stoppedBecauseSongEnded = false
        }
    }

    /// Starts the next queue entry. A damaged or missing file is skipped so the music goes on, but only a few in a row:
    /// more than that means something else is wrong, such as an unplugged drive.
    private func advanceToNextPlayableTrack() async {
        var skippedAttempts = 0
        var failures = 0
        var passedOver: Track?
        var before = queueManager.snapshot()
        let commandCount = playbackCommandCount
        let maxSkipAttempts = max(1, queueTrackIDs.count)
        while failures < 3, let nextID = queueManager.nextTrack(manual: false) {
            // Songs of a drive that is away are no failures: those behind them can be on another one.
            if let candidate = await resolveFullTrack(id: nextID),
               shouldAutoSkipInShuffle(candidate) || candidate.isOffline,
               skippedAttempts < maxSkipAttempts {
                skippedAttempts += 1
                if candidate.isOffline, passedOver == nil { passedOver = candidate }
                // Another song was chosen while this one was looked up in a large library.
                guard failures > 0 || playbackCommandCount == commandCount else { return }
                continue
            }
            syncQueueSnapshot()
            switch await startCurrentQueueTrack() {
            case .started:
                scheduleAutoDJTopUpIfNeeded()
                return
            case .overtaken:
                return
            case .failed:
                break
            }
            // Not a failure when the user picked something else in the meantime.
            guard playbackEngine.status == .stopped, queueManager.currentTrackID == nextID else { return }
            failures += 1
        }
        if let passedOver, failures == 0, queueManager.queue == before.queue {
            // Nothing else followed. When the drive is back, Play goes on with its songs.
            before.stopAfterCurrent = false
            queueManager.restore(from: before)
            saySongsAreOffline([passedOver])
        }
        playbackEngine.stop()
        if activeAlbumSessionTracker != nil {
            _ = await endAlbumSession()
        }
        #if !MAC_APP_STORE
        if preferences.discordPresenceEnabled {
            await discordPresence.clearPresence()
        }
        #endif
    }

    func checkScrobbleThresholdIfNeeded(elapsed: Double) {
        let delta = elapsed - lastObservedPlaybackTime
        lastObservedPlaybackTime = elapsed
        // Only accumulate genuine linear listening time (ignore seeks/jumps)
        if delta > 0 && delta <= 1.5 {
            accumulatedListenSeconds += delta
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
        let playStartedAt = currentPlayStartedAt
        Task { [weak self] in
            guard let self else { return }
            _ = await self.scrobbleManager.handleTrackPlayback(track: track, listenedSeconds: listened, playedAt: playStartedAt)
            self.scrobbleQueue = (try? await self.database.fetchScrobbleQueue()) ?? self.scrobbleQueue
        }
    }

    /// The sleep timer and an output that is lost stop the engine by themselves, so nothing else saves how far a long
    /// recording got and how long it was heard. A song that ended with the timer is past the part that counts as its end, and
    /// that clears its place.
    private func savePlaceOfStoppedEngine() {
        guard let track = currentTrack, placeToStart == nil, !isNeedleDropActive, track.id != sampledTrackID,
              lastObservedPlaybackTime > 0 else { return }
        let resume = rememberResumePosition(
            for: track, elapsedSeconds: lastObservedPlaybackTime, durationSeconds: track.effectiveDurationSeconds
        )
        let recordedAt = hasRecordedCurrentPlayEvent ? currentPlayEventRecordedAt : nil
        let listened = accumulatedListenSeconds
        Task { [weak self, database] in
            if let resume { try? await database.updateResumePosition(trackID: resume.trackID, seconds: resume.seconds) }
            if let recordedAt, listened > 0 { await self?.savePlayDuration(trackID: track.id, recordedAt: recordedAt, seconds: listened) }
        }
    }

    /// Stores how far a long recording got. Called at Quit, before the engine is shut down and forgets it.
    public func savePlaceBeforeQuit() {
        guard let track = currentTrack, let place = placeNow(in: track),
              let resume = rememberResumePosition(for: track, elapsedSeconds: place, durationSeconds: durationSeconds) else { return }
        let db = database
        let saved = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            try? await db.updateResumePosition(trackID: resume.trackID, seconds: resume.seconds)
            saved.signal()
        }
        _ = saved.wait(timeout: .now() + .milliseconds(350))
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

    private func savePlayDuration(trackID: UUID, recordedAt: Date, seconds finalDuration: Double) async {
        try? await database.updateLatestPlayDuration(
            trackID: trackID,
            playedAt: recordedAt,
            durationPlayed: finalDuration
        )
        if let idx = playHistory.firstIndex(where: { $0.trackID == trackID && abs($0.playedAt.timeIntervalSince(recordedAt)) < 2.0 }) {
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

    func recordPlayEventAndCount(for track: Track, durationPlayed: Double, completed: Bool, playedAt: Date = Date()) async {
        queueManager.recordPlay(track: track, durationPlayedSeconds: durationPlayed, completed: completed)
        try? await database.recordPlay(trackID: track.id, completed: completed, durationPlayed: durationPlayed, playedAt: playedAt)
        await showSavedPlayCounts(of: track.id)
        self.playHistory = (try? await database.fetchPlayHistory(limit: 200)) ?? self.playHistory
    }

    /// Shows the play and skip counts just saved. Does nothing for a file played without being in the library.
    private func showSavedPlayCounts(of trackID: UUID) async {
        let generation = activeLibraryGeneration
        guard let saved = try? await database.fetchTrack(id: trackID), activeLibraryGeneration == generation else { return }
        let counted = updateTracksInMemory([saved], refresh: .playCounts) { track in
            track.playCount = saved.playCount
            track.skipCount = saved.skipCount
            track.lastPlayed = saved.lastPlayed
        }
        if preferences.writeRatingsAndPlayCountsToTags && preferences.tagWritePolicy == .canWriteTags {
            writePlayStatsTagsInBackground(counted)
        }
    }

    func makeCurrentNowPlayingSnapshot() -> NowPlayingSnapshot {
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

    /// Place and length of the song for Control Center and the widget. The engine itself is asked: `playbackProgress` hears of
    /// a change a moment later, and when a song joined the one before or was moved while paused, nothing corrected it after that.
    var placeForControlCenter: (elapsed: Double, duration: Double) {
        guard playbackEngine.status == .playing || playbackEngine.status == .paused,
              !isABXBlindSessionActive, !playbackEngine.isPrivateABXAuditionActive,
              let song = currentTrack, playbackEngine.currentTrack?.id == song.id else {
            return (currentTimeSeconds, durationSeconds)
        }
        return (playbackEngine.currentTimeSeconds, playbackEngine.durationSeconds)
    }

    /// The lists only keep small pictures in memory, so the cover for Control Center is read once for each song that needs it.
    private func loadCoverForControlCenter(of track: Track, hash: String) {
        guard coverAskedForControlCenter != hash else { return }
        coverAskedForControlCenter = hash
        Task { [weak self, database, artworkCache] in
            var data = try? await database.fetchArtwork(hash: hash)?.data
            if data == nil {
                // Reads the picture in the file and saves it in the library.
                _ = await artworkCache.loadThumbnail(hash: hash, maxPixelSize: 512, database: database, fallbackFilePath: track.filePath)
                data = try? await database.fetchArtwork(hash: hash)?.data
            }
            guard let self else { return }
            // A picture that cannot be read is not looked for again with every click, only with another song in between.
            guard let data else { return }
            guard self.currentTrack?.artworkHash == hash else {
                if self.coverAskedForControlCenter == hash { self.coverAskedForControlCenter = nil }
                return
            }
            self.artworkCache.store(hash: hash, data: data)
            self.updateExternalNowPlaying(cover: data)
        }
    }

    /// `cover` is the picture of this song that was just read. The cache keeps none over 12 MB, but Control Center can show it.
    func updateExternalNowPlaying(cover: Data? = nil) {
        let place = placeForControlCenter
        if let station = internetRadioPlayer.systemStation {
            let song = internetRadioPlayer.announcedSong
            nowPlayingController.showLiveStation(
                station.name, title: song?.title ?? "", artist: song?.artist ?? "", isPlaying: internetRadioPlayer.isOn
            )
        } else {
            // After a song without a cover the one before may be needed again, and the cache may have let its cover go.
            if coverAskedForControlCenter != currentTrack?.artworkHash { coverAskedForControlCenter = nil }
            let artData = currentTrack?.artworkHash.flatMap { artworkCache.cachedRawData(hash: $0) } ?? cover
            if artData == nil, let track = currentTrack, let hash = track.artworkHash, !hash.isEmpty {
                loadCoverForControlCenter(of: track, hash: hash)
            }
            nowPlayingController.updateNowPlaying(
                track: currentTrack,
                status: playbackStatus,
                elapsedSeconds: place.elapsed,
                durationSeconds: place.duration,
                artworkData: artData,
                playbackRate: playbackEngine.effectiveMediaTimeRate
            )
        }
        AppleScriptBridge.updateCachedSnapshot(makeCurrentNowPlayingSnapshot())
        let formatSummary: String
        if let t = currentTrack {
            formatSummary = "\(t.format.displayName) \(t.storedBitDepth.map { "\($0)-bit " } ?? "")\(t.sampleRate > 0 ? String(format: "%.1f kHz", Double(t.sampleRate) / 1000.0) : "")"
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
            elapsedSeconds: place.elapsed,
            durationSeconds: place.duration,
            artworkHash: currentTrack?.artworkHash
        )
        enqueueSharedNowPlayingSnapshotWrite(shared)
    }

    private func enqueueSharedNowPlayingSnapshotWrite(_ snapshot: SharedNowPlayingSnapshot) {
        pendingSharedNowPlayingSnapshot = snapshot
        guard sharedNowPlayingWriteTask == nil else { return }
        let targetDir = appDataDirectory
        sharedNowPlayingWriteTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let nextSnapshot: SharedNowPlayingSnapshot? = await MainActor.run { [weak self] in
                    guard let self else { return nil }
                    let snap = self.pendingSharedNowPlayingSnapshot
                    self.pendingSharedNowPlayingSnapshot = nil
                    if snap == nil {
                        self.sharedNowPlayingWriteTask = nil
                    }
                    return snap
                }
                guard let nextSnapshot else { break }
                SharedNowPlayingSnapshot.write(nextSnapshot, to: targetDir)
            }
        }
    }

    /// The queue row of the playing song; nil when that song was taken out of the queue while it plays.
    var queuePlayingIndex: Int? {
        (primaryState ?? self).queueManager.playingIndex == nil ? nil : queueCurrentIndex
    }

    /// Where a saved queue goes on. The time belongs to the playing song: when that is not in the queue any more, the song
    /// after it begins at 0:00.
    var queuePlaceToKeep: (index: Int, seconds: Double) {
        let queue = queueManager.snapshot()
        guard queue.currentLeftQueue == true else { return (index: queue.currentIndex ?? 0, seconds: playbackProgress.currentTimeSeconds) }
        let next = queue.currentIndex.map { $0 + 1 } ?? 0
        return (index: max(0, min(next, queue.queue.count - 1)), seconds: 0)
    }

    internal func syncQueueSnapshot() {
        // Moving to the next song does not change the queue, so nobody has to read a long one again.
        let queue = queueManager.queue
        if queueTrackIDs != queue { queueTrackIDs = queue }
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

    /// Shown already, but not in the database yet. A scan that puts its songs on screen meanwhile must not show the old value.
    private var ratingsBeingSaved: [UUID: Int] = [:]
    private var heartsBeingSaved: [UUID: Bool] = [:]

    /// A scan reads its songs from the database just before it shows them. A mark that was saved in between comes back first
    /// sometimes, and the older songs would then take it off the screen. So it counts a moment longer while folders are scanned.
    private func forgetMarks(areSaved: Bool, _ forget: @escaping @MainActor (AppState) -> Void) {
        guard areSaved, isScanningFolders else { return forget(self) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if let self { forget(self) }
        }
    }

    /// Shows ratings or hearts once more after they were saved. A large library reads its rows from the database. In a
    /// smaller one it is only needed when the search was answered before they were saved, or when songs read from the
    /// database meanwhile brought the old ones back. A newer rating or heart stays.
    private func showSavedMarks(of tracks: [Track], isShown: (Track) -> Bool, _ change: (inout Track) -> Void) {
        if !isVirtualizedLibraryMode {
            // A song that was removed meanwhile must not come back.
            let shown = tracks.compactMap { tracksByID[$0.id] }
            let isSearched = allTracks.count > 2_500
                && ([self] + secondaryWindowStates.allObjects).contains { $0.listComesFromDatabase }
            guard !shown.isEmpty, isSearched || !shown.allSatisfy(isShown) else { return }
            updateTracksInMemory(shown, refresh: .listeningMarks(saved: true), change)
            return
        }
        updateTracksInMemory(tracks, refresh: .listeningMarks(saved: true), change)
    }

    func setTracksRatingInternal(trackIDs: [UUID], rating: Int, undoManager: UndoManager?) async {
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
        // Stars change at once; the database can be busy for seconds during a scan.
        let patched = updateTracksInMemory(resolved, refresh: .listeningMarks(saved: false)) { $0.rating = clamped }
        for id in resolvedIDs { ratingsBeingSaved[id] = clamped }
        var isSaved = false
        defer {
            forgetMarks(areSaved: isSaved) { state in
                for id in resolvedIDs where state.ratingsBeingSaved[id] == clamped { state.ratingsBeingSaved[id] = nil }
            }
        }
        do {
            try await database.setTracksRating(trackIDs: resolvedIDs, rating: clamped)
            isSaved = true
        } catch {
            if self.activeLibraryGeneration == startLibraryGen {
                let previousByID = Dictionary(previousRatings, uniquingKeysWith: { first, _ in first })
                updateTracksInMemory(resolved, refresh: .listeningMarks(saved: true)) { track in
                    // Leave a newer rating alone.
                    if track.rating == clamped, let previous = previousByID[track.id] { track.rating = previous }
                }
            }
            showToast(String(localized: "Rating Failed"), detail: error.plainText, isError: true)
            return
        }
        guard self.activeLibraryGeneration == startLibraryGen else { return }
        showSavedMarks(of: resolved, isShown: { $0.rating == ratingsBeingSaved[$0.id] ?? clamped }) {
            $0.rating = ratingsBeingSaved[$0.id] ?? clamped
        }

        if let undoManager {
            let newRatings = previousRatings.map { ($0.0, clamped) }
            registerRatingUndo(previous: previousRatings, next: newRatings, on: undoManager)
        }

        if preferences.writeRatingsAndPlayCountsToTags && preferences.tagWritePolicy == .canWriteTags {
            writePlayStatsTagsInBackground(patched)
        }
    }

    func registerRatingUndo(previous: [(UUID, Int)], next: [(UUID, Int)], on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
            guard target.activeLibraryGeneration == expectedLibraryGen, !target.isSwitchingLibrary else { return }
            if let undoManager {
                target.registerRatingUndo(previous: next, next: previous, on: undoManager)
            }
            Task { @MainActor in
                await target.applyIndividualRatings(previous, expectedLibraryGen: expectedLibraryGen)
            }
        }
        undoManager.setActionName(previous.count == 1 ? String(localized: "Rate Track") : String(localized: "Rate Tracks"))
    }

    func applyIndividualRatings(_ pairs: [(UUID, Int)], expectedLibraryGen: UInt64) async {
        guard self.activeLibraryGeneration == expectedLibraryGen, beginWriteOperation() else { return }
        let ratingByID = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        // A scan would otherwise show the rating again that is taken back here.
        ratingsBeingSaved.merge(ratingByID) { _, new in new }
        defer {
            endWriteOperation()
            forgetMarks(areSaved: true) { state in
                for (id, rating) in ratingByID where state.ratingsBeingSaved[id] == rating { state.ratingsBeingSaved[id] = nil }
            }
        }
        // One transaction per rating value instead of one per track.
        for (value, members) in Dictionary(grouping: pairs, by: { $0.1 }) {
            try? await database.setTracksRating(trackIDs: members.map { $0.0 }, rating: value)
            guard self.activeLibraryGeneration == expectedLibraryGen else { return }
        }
        let resolved = await resolveFullTracks(ids: pairs.map { $0.0 })
        guard self.activeLibraryGeneration == expectedLibraryGen, !resolved.isEmpty else { return }
        let restored = updateTracksInMemory(resolved, refresh: .listeningMarks(saved: true)) { track in
            if let value = ratingByID[track.id] { track.rating = value }
        }
        if preferences.writeRatingsAndPlayCountsToTags && preferences.tagWritePolicy == .canWriteTags {
            writePlayStatsTagsInBackground(restored)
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

    func setTracksLovedInternal(trackIDs: [UUID], isLoved: Bool, undoManager: UndoManager?) async {
        guard !trackIDs.isEmpty else { return }
        guard beginWriteOperation() else { return }
        let startLibraryGen = self.activeLibraryGeneration
        defer { endWriteOperation() }
        let resolved = await resolveFullTracks(ids: trackIDs)
        guard self.activeLibraryGeneration == startLibraryGen, !resolved.isEmpty else { return }
        let previousLoved: [(UUID, Bool)] = resolved.map { ($0.id, $0.isLoved) }
        let resolvedIDs = resolved.map(\.id)
        // Same order as `setTracksRatingInternal`: show the change, save it, take it back if saving fails.
        updateTracksInMemory(resolved, refresh: .listeningMarks(saved: false)) { $0.isLoved = isLoved }
        for id in resolvedIDs { heartsBeingSaved[id] = isLoved }
        var isSaved = false
        defer {
            forgetMarks(areSaved: isSaved) { state in
                for id in resolvedIDs where state.heartsBeingSaved[id] == isLoved { state.heartsBeingSaved[id] = nil }
            }
        }
        do {
            try await database.setTracksLoved(trackIDs: resolvedIDs, isLoved: isLoved)
            isSaved = true
        } catch {
            if self.activeLibraryGeneration == startLibraryGen {
                let previousByID = Dictionary(previousLoved, uniquingKeysWith: { first, _ in first })
                updateTracksInMemory(resolved, refresh: .listeningMarks(saved: true)) { track in
                    if let previous = previousByID[track.id] { track.isLoved = previous }
                }
            }
            showToast(String(localized: "Update Failed"), detail: error.plainText, isError: true)
            return
        }
        guard self.activeLibraryGeneration == startLibraryGen else { return }
        showSavedMarks(of: resolved, isShown: { $0.isLoved == heartsBeingSaved[$0.id] ?? isLoved }) {
            $0.isLoved = heartsBeingSaved[$0.id] ?? isLoved
        }
        if let undoManager {
            let nextLoved = previousLoved.map { ($0.0, isLoved) }
            registerLovedUndo(previous: previousLoved, next: nextLoved, on: undoManager)
        }
    }

    func registerLovedUndo(previous: [(UUID, Bool)], next: [(UUID, Bool)], on undoManager: UndoManager) {
        trackRegisteredUndoManager(undoManager)
        let expectedLibraryGen = self.activeLibraryGeneration
        undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
            guard target.activeLibraryGeneration == expectedLibraryGen, !target.isSwitchingLibrary else { return }
            if let undoManager {
                target.registerLovedUndo(previous: next, next: previous, on: undoManager)
            }
            Task { @MainActor in
                guard target.activeLibraryGeneration == expectedLibraryGen, target.beginWriteOperation() else { return }
                let lovedByID = Dictionary(previous, uniquingKeysWith: { first, _ in first })
                // As in `applyIndividualRatings`.
                target.heartsBeingSaved.merge(lovedByID) { _, new in new }
                defer {
                    target.endWriteOperation()
                    target.forgetMarks(areSaved: true) { state in
                        for (id, isLoved) in lovedByID where state.heartsBeingSaved[id] == isLoved { state.heartsBeingSaved[id] = nil }
                    }
                }
                for value in [true, false] {
                    let ids = previous.filter { $0.1 == value }.map { $0.0 }
                    guard !ids.isEmpty else { continue }
                    try? await target.database.setTracksLoved(trackIDs: ids, isLoved: value)
                    guard target.activeLibraryGeneration == expectedLibraryGen else { return }
                }
                let resolved = await target.resolveFullTracks(ids: previous.map { $0.0 })
                guard target.activeLibraryGeneration == expectedLibraryGen, !resolved.isEmpty else { return }
                target.updateTracksInMemory(resolved, refresh: .listeningMarks(saved: true)) { track in
                    if let value = lovedByID[track.id] { track.isLoved = value }
                }
            }
        }
        undoManager.setActionName(previous.count == 1 ? String(localized: "Love Track") : String(localized: "Love Tracks"))
    }

    // MARK: - Sources, Live Watching & Sample Library
    private var isLoadingSampleLibrary = false

    public func loadDemoLibrary() async {
        if let primary = primaryState {
            await primary.loadDemoLibrary()
            return
        }
        // The File menu offers it until the songs are there. A second click meanwhile ended with a database error.
        guard !isLoadingSampleLibrary else { return }
        isLoadingSampleLibrary = true
        defer { isLoadingSampleLibrary = false }
        isScanning = true
        scanStatusText = String(localized: "Generating playable Sample Library…")
        let work = runningWork.begin(scanStatusText, canStop: false)
        defer { endAnalysisStatus(); runningWork.end(work) }
        do {
            let targetDir = appDataDirectory
            // Loaded a second time: only one music folder can stand for a place, and its playlists and plays are here.
            if let loaded = try await database.fetchSources().first(where: { isSampleFolder($0) }) {
                // Its files were deleted in the Finder: only they are written again.
                if !FileManager.default.fileExists(atPath: loaded.rootPath) {
                    _ = try await Task.detached(priority: .userInitiated) { try DemoLibraryGenerator().generate(in: targetDir) }.value
                }
                await openSampleLibrary(again: loaded)
                return
            }
            var result = try await Task.detached(priority: .userInitiated) {
                try DemoLibraryGenerator().generate(in: targetDir)
            }.value
            try await keepSampleRows(in: &result)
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
            showToast(String(localized: "Sample Library Ready"), detail: String(localized: "\(result.tracks.count) playable tracks, playlists & CUE album loaded"))
        } catch {
            showToast(String(localized: "Sample Library Error"), detail: error.plainText, isError: true)
        }
    }

    /// Finds the sample songs again that are missing, and shows them.
    private func openSampleLibrary(again source: LibrarySource) async {
        await scanSource(source)
        if case .onboarding = activeSheet { activeSheet = nil }
        if !preferences.hasCompletedOnboarding {
            preferences.hasCompletedOnboarding = true
            savePreferences()
        }
        showToast(String(localized: "Sample Library Ready"), detail: source.name)
    }

    /// After the music folder was removed, its songs may still be here and its smart playlists are:
    /// they are taken up again instead of being added a second time.
    private func keepSampleRows(in result: inout DemoLibraryGenerator.DemoGenerationResult) async throws {
        var kept: [UUID: UUID] = [:]
        for index in result.tracks.indices {
            let song = result.tracks[index]
            let rows = try await database.fetchTracks(filePath: song.filePath)
            guard var row = rows.first(where: { $0.cueTrackNumber == song.cueTrackNumber }) else { continue }
            kept[song.id] = row.id
            row.sourceID = result.source.id
            row.isOffline = false
            result.tracks[index] = row
        }
        if !kept.isEmpty { result.playEvents = [] }
        let manual = Set(try await database.fetchManualPlaylists().filter { !$0.trackIDs.isEmpty }.map(\.name))
        result.manualPlaylists = result.manualPlaylists.filter { !manual.contains($0.name) }.map { playlist in
            var playlist = playlist
            playlist.trackIDs = playlist.trackIDs.map { kept[$0] ?? $0 }
            return playlist
        }
        let smart = Set(try await database.fetchSmartPlaylists().map(\.name))
        result.smartPlaylists.removeAll { smart.contains($0.name) }
    }

    /// Where the bookmark of a source leads now, with access to the folder.
    private struct FoundFolder: Sendable {
        let url: URL
        let path: String
        let isInTrash: Bool
        /// A new bookmark when the old one was out of date.
        let freshBookmark: Data?
        let hasAccess: Bool
    }

    /// A sleeping drive or a server that is gone answers after seconds, so this never runs on the main thread.
    private nonisolated static func findFolder(bookmark: Data) -> FoundFolder? {
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        let hasAccess = url.startAccessingSecurityScopedResource()
        var freshBookmark: Data?
        if isStale {
            freshBookmark = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        return FoundFolder(
            url: url,
            path: url.standardizedFileURL.path,
            // A bookmark also follows a deleted folder into the Trash. That is a missing source, not a moved one.
            isInTrash: url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" },
            freshBookmark: freshBookmark,
            hasAccess: hasAccess
        )
    }

    /// Returns true when a source folder was moved while the app was closed and its tracks' paths were updated.
    /// The folders are looked for side by side, so one drive that does not answer keeps no other waiting.
    @discardableResult
    internal func resolveSecurityScopedBookmarksForSources(only ids: Set<UUID>? = nil) async -> Bool {
        let generation = activeLibraryGeneration
        let db = database
        let hook = onFolderLookupForTesting
        let lookups = sources.compactMap { source -> Task<(isUpdated: Bool, isMoved: Bool), Never>? in
            guard ids?.contains(source.id) ?? true, let bookmark = source.bookmarkData, !bookmark.isEmpty else { return nil }
            return Task { @MainActor [weak self] in
                let found = await Task.detached(priority: .userInitiated) { () -> FoundFolder? in
                    hook?(source.id)
                    return AppState.findFolder(bookmark: bookmark)
                }.value
                guard let found else { return (isUpdated: false, isMoved: false) }
                guard let self, self.activeLibraryGeneration == generation, self.database === db else {
                    if found.hasAccess { found.url.stopAccessingSecurityScopedResource() }
                    return (isUpdated: false, isMoved: false)
                }
                return await self.take(found, for: source)
            }
        }
        var updatedAny = false
        var movedAny = false
        for lookup in lookups {
            let result = await lookup.value
            if result.isUpdated { updatedAny = true }
            if result.isMoved { movedAny = true }
        }
        // The new place of these was still that of another folder, which has moved as well by now.
        var waiting = foldersWaitingForTheirPlace, count = waiting.count + 1
        foldersWaitingForTheirPlace = []
        while !waiting.isEmpty, waiting.count < count, activeLibraryGeneration == generation, database === db {
            count = waiting.count
            var left: [(source: LibrarySource, oldPath: String)] = []
            for folder in waiting {
                do {
                    if try await db.relocateSource(folder.source, from: folder.oldPath) > 0 { movedAny = true }
                } catch {
                    left.append(folder)
                }
            }
            waiting = left
        }
        guard activeLibraryGeneration == generation, database === db else { return false }
        if updatedAny {
            let stored = try? await db.fetchSources()
            if let stored, activeLibraryGeneration == generation, database === db { self.sources = stored }
        }
        return movedAny
    }

    private var foldersWaitingForTheirPlace: [(source: LibrarySource, oldPath: String)] = []

    private func take(_ found: FoundFolder, for source: LibrarySource) async -> (isUpdated: Bool, isMoved: Bool) {
        func close() {
            if found.hasAccess { found.url.stopAccessingSecurityScopedResource() }
        }
        // Removed, or connected to another folder, while the drive was asked.
        guard let index = sources.firstIndex(where: { $0.id == source.id }),
              sources[index].bookmarkData == source.bookmarkData, sources[index].rootPath == source.rootPath else {
            close()
            return (isUpdated: false, isMoved: false)
        }
        if let open = activeSecurityScopedURLs[source.id], open.path == found.url.path {
            close()
        } else {
            activeSecurityScopedURLs.removeValue(forKey: source.id)?.stopAccessingSecurityScopedResource()
            if found.hasAccess { activeSecurityScopedURLs[source.id] = found.url }
        }
        var updated = sources[index]
        if found.path != source.rootPath, !found.isInTrash { updated.rootPath = found.path }
        if let freshBookmark = found.freshBookmark { updated.bookmarkData = freshBookmark }
        guard updated.rootPath != source.rootPath || updated.bookmarkData != source.bookmarkData else {
            return (isUpdated: false, isMoved: false)
        }
        sources[index] = updated
        do {
            let movedCount = try await database.relocateSource(updated, from: source.rootPath)
            return (isUpdated: true, isMoved: movedCount > 0)
        } catch {
            foldersWaitingForTheirPlace.append((updated, source.rootPath))
            return (isUpdated: true, isMoved: false)
        }
    }

    public func addSource(url: URL, name: String? = nil, mode: SourceManagementMode = .nonDestructive, filter: SourceFilter = SourceFilter(), isInbox: Bool = false) async {
        if let primary = primaryState {
            await primary.addSource(url: url, name: name, mode: mode, filter: filter, isInbox: isInbox)
            return
        }
        guard let source = await saveSource(url: url, name: name, mode: mode, filter: filter, isInbox: isInbox) else { return }
        await readAddedSource(source)
    }

    /// Adds folders that were chosen together. All of them are in the library before the first one is read: that can take
    /// an hour, and Quit meanwhile would forget the others without a word. The next start goes on with them. `beforeReading` is
    /// for what must not wait, and not be lost, that long either.
    public func addSources(urls: [URL], beforeReading: @MainActor () async -> Void = {}) async {
        if let primary = primaryState { return await primary.addSources(urls: urls, beforeReading: beforeReading) }
        var added: [UUID] = []
        for url in urls {
            guard let source = await saveSource(url: url), !added.contains(source.id) else { continue }
            added.append(source.id)
        }
        await beforeReading()
        await readAddedSources(added)
    }

    /// One after the other. One that was removed while the folder before it was read is left out.
    func readAddedSources(_ ids: [UUID]) async {
        for id in ids {
            guard let source = sources.first(where: { $0.id == id }) else {
                filesListedByScan[id] = nil
                continue
            }
            await readAddedSource(source)
        }
    }

    /// Makes a folder a music folder, with access to it after the next start too. Whoever calls this reads it next.
    func saveSource(
        url: URL, name: String? = nil, mode: SourceManagementMode = .nonDestructive, filter: SourceFilter = SourceFilter(), isInbox: Bool = false
    ) async -> LibrarySource? {
        let stdURL = url.standardizedFileURL
        let bookmarkData = try? stdURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        let vol = FolderWatcher.inspectVolume(at: stdURL)
        let known = (try? await database.fetchSources()) ?? sources
        var source = LibrarySource(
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
        // Chosen again, a folder stays the one it was, with its settings, and is only scanned again.
        let sameFolder = await Task.detached(priority: .userInitiated) {
            // Also when it is reached through a link or written with other capitals: its songs would be listed twice.
            known.first { $0.rootPath == stdURL.path } ?? known.first {
                Self.isSameFolder($0.rootPath, stdURL.path)
            }
        }.value
        if var same = sameFolder {
            same.volumeUUID = source.volumeUUID
            same.volumeName = source.volumeName
            same.isExternal = source.isExternal
            same.isNetwork = source.isNetwork
            same.isOnline = true
            same.isInbox = same.isInbox || isInbox
            same.bookmarkData = bookmarkData ?? same.bookmarkData
            source = same
        }
        activeSecurityScopedURLs.removeValue(forKey: source.id)?.stopAccessingSecurityScopedResource()
        if stdURL.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs[source.id] = stdURL
        }
        do {
            try await database.upsertSource(source)
        } catch {
            showToast(String(localized: "Save Failed"), detail: error.plainText, isError: true)
            return nil
        }
        // Its turn comes. Starting the watchers after the folder before it must not begin with it as well.
        sourceIDsScannedSinceStart.insert(source.id)
        filesListedByScan[source.id] = (paths: [], at: Date())
        self.sources = (try? await database.fetchSources()) ?? self.sources
        return source
    }

    private func readAddedSource(_ source: LibrarySource) async {
        let library = database
        filesListedByScan[source.id] = (paths: [], at: Date())
        await scanSource(source)
        // The first scan of a large folder takes long, and nobody watches the folder yet. What was copied into it meanwhile is
        // read before the watcher starts: both at the same time could add a song twice.
        var rounds = 0
        while rounds < 3, await hasNewFiles(source), database === library, !isSwitchingLibrary,
              let current = sources.first(where: { $0.id == source.id }) {
            rounds += 1
            await scanSource(current)
        }
        filesListedByScan[source.id] = nil
        startFolderWatchers()
    }

    /// Whether songs came into a folder, or were written to the end, after its scan had listed the files.
    private func hasNewFiles(_ source: LibrarySource) async -> Bool {
        guard let listed = filesListedByScan[source.id], !stoppedSourceIDs.contains(source.id), !scanningSourceIDs.contains(source.id),
              let rows = try? await database.fetchScanManifest(sourceID: source.id) else { return false }
        return await Task.detached(priority: .userInitiated) {
            FolderWatcher.snapshotSource(source).contains { path, modified in
                // Without a song: it could not be read then, and may be complete by now.
                guard let songs = rows[path] else { return !listed.paths.contains(path) || modified > listed.at }
                // Also older: Finder gives a copy the date of its original once it is complete.
                return songs.contains { $0.cueSheetPath == nil && abs(modified.timeIntervalSince($0.dateModified)) > 1 }
            }
        }.value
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

        do {
            try await database.relocateSource(updated, from: oldPrefix, takingOverSameFolder: true)
        } catch {
            showToast(String(localized: "Reconnect Failed"), detail: error.plainText, isError: true)
            return
        }
        try? await database.markSourceOffline(sourceID: source.id, isOffline: false)
        // The same folder, added a second time while this one could not be found, has given its songs back.
        for other in sources where other.id != source.id && other.rootPath == newPrefix {
            folderWatcher.stopWatching(sourceID: other.id)
            activeSecurityScopedURLs.removeValue(forKey: other.id)?.stopAccessingSecurityScopedResource()
        }
        self.sources = (try? await database.fetchSources()) ?? self.sources
        self.manualPlaylists = (try? await database.fetchManualPlaylists()) ?? self.manualPlaylists
        await reloadTracksFromDatabase()
        startFolderWatchers()
        showToast(String(localized: "Source Reconnected"), detail: updated.name)
        // Songs may have been added, changed or deleted while the folder could not be found.
        if let current = sources.first(where: { $0.id == source.id }) { await scanSource(current) }
    }

    // MARK: - Inbox Staging, Workspace Tabs, Focus Facets, Tag Action Groups & A-B Loop

    public var inboxTracksCount: Int {
        let inboxIDs = Set(sources.filter(\.isInbox).map(\.id))
        guard !inboxIDs.isEmpty else { return 0 }
        let songs = allTracks
        return songs.indices.reduce(0) { count, index in
            if let sid = songs[index].sourceID, inboxIDs.contains(sid) { return count + 1 }
            return count
        }
    }

    /// Counts distinct albums staged in Inbox sources plus watch-folder albums (Opus Spec §0.1 & §1; O(1) cached per P1-27).
    public var inboxAlbumCount: Int {
        if let primaryState { return primaryState.inboxAlbumCount }
        if isVirtualizedLibraryMode, allTracks.isEmpty {
            return sidebarFacts.inboxAlbumCount + inboxWatchAlbumCount
        }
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

    /// Runs `move`, which files songs away from the main thread, and saves them in the library that was open when it began.
    /// Until then no other library can be opened, and Quit waits. When they cannot be saved, `moveBack` has to undo the move.
    func fileSongs(_ move: @escaping @Sendable () throws -> [Track], moveBack: @escaping @Sendable () throws -> Void = {}) async throws {
        guard beginWriteOperation() else {
            throw SonoKeepError.tagWriteFailure(String(localized: "Cannot organize files while a library switch is in progress."))
        }
        songFilingsRunning += 1
        defer {
            songFilingsRunning -= 1
            endWriteOperation()
        }
        let targetDB = database
        let songs = try await Task.detached(priority: .userInitiated) { try move() }.value
        await onBeforeSavingTagsForTesting?()
        guard !songs.isEmpty else { return }
        do {
            try await targetDB.upsertTracks(songs)
        } catch {
            try? await Task.detached(priority: .userInitiated) { try moveBack() }.value
            throw error
        }
        if database === targetDB { await reloadTracksFromDatabase() }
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
            if ok { showToast(String(localized: "Promoted to \(destinationSource.name)"), detail: String(localized: "\(countText(tracks.filter { !$0.isOffline }.count, "track")) moved (undoable)")) }
            return ok
        }
        guard preferences.tagWritePolicy != .neverModifyFiles else {
            showToast(
                String(localized: "Library Only Mode"),
                detail: String(localized: "Turn on Safe Tag Writing in Settings ▸ General."),
                isError: true
            )
            return false
        }
        let online = tracks.filter { !$0.isOffline }
        guard !online.isEmpty else { return false }
        guard beginWriteOperation() else {
            showToast(
                String(localized: "Inbox Promote Failed"),
                detail: String(localized: "Cannot organize files while a library switch is in progress."),
                isError: true
            )
            return false
        }
        defer { endWriteOperation() }
        // Moving many files to a slow drive takes minutes. All of it belongs to the library that is open now.
        let targetDB = self.database
        let startLibraryGen = self.activeLibraryGeneration

        let pattern = (organizePattern?.isEmpty == false ? organizePattern! : nil)
            ?? (destinationSource.managedPattern.isEmpty ? "%albumartist%/%year% - %album%/%disc%-%track:02d% %title%" : destinationSource.managedPattern)
        let destRoot = URL(fileURLWithPath: destinationSource.rootPath, isDirectory: true)
        let policy = preferences.tagWritePolicy

        let txID = UUID()
        var executedMoves: [FileMoveRecord] = []
        var snapshots: [TagSnapshot] = []
        var moves: [FileMoveRecord] = []

        do {
            let affectedRows = try await rowsSharingFiles(with: online)
            snapshots = affectedRows.map { prev in
                TagSnapshot(
                    transactionID: txID,
                    trackID: prev.id,
                    filePath: prev.filePath,
                    operationName: String(localized: "Promote from Inbox"),
                    previousTrack: prev
                )
            }
            let plan = await Task.detached(priority: .userInitiated) {
                FileOrganizer.previewOrganizePlan(
                    tracks: online,
                    rootDirectory: destRoot,
                    pattern: pattern,
                    fat32Safe: true
                )
            }.value
            let sheets = Set(affectedRows.compactMap(\.cueSheetPath))
            let planned = await Task.detached(priority: .userInitiated) {
                FileOrganizer.withSheets(plan.filter(\.willChange).map(\.moveRecord), sheets: sheets)
            }.value
            moves = planned
            for move in moves {
                folderWatcher.suppressPath(move.sourcePath, duration: 5.0)
                folderWatcher.suppressPath(move.destinationPath, duration: 5.0)
            }

            if !moves.isEmpty {
                // Saved before the first file moves: if SonoKeep ends in between, the files can still be moved back.
                let movesWithLyrics = await Task.detached(priority: .userInitiated) { FileOrganizer.withLyrics(planned) }.value
                try await targetDB.saveTagTransaction(TagEditTransaction(
                    id: txID,
                    operationName: String(localized: "Rename / Move Files (in progress: \(moves.count))"),
                    snapshots: snapshots,
                    fileMoves: movesWithLyrics,
                    writePolicyAtCommit: policy,
                    modifiedFilesOnDisk: true
                ))
            }

            let work = runningWork.begin(String(localized: "Moving files…"), total: moves.count)
            defer { runningWork.end(work) }
            executedMoves = try await Task.detached(priority: .userInitiated) {
                planned.isEmpty
                    ? []
                    : try FileOrganizer.executeMoves(
                        planned,
                        createDirectories: true,
                        removeEmptySourceDirs: false,
                        policy: policy,
                        onProgress: { done, _ in try work.startItem(done) }
                    )
            }.value
            work.set(done: moves.count)
            await onBeforeSavingTagsForTesting?()
            let destinations = Self.destinationsBySource(executedMoves)
            // Plays and ratings can change while the files move, so take the rows as they are now.
            let currentRows = try await targetDB.fetchTracks(ids: affectedRows.map(\.id), includeBlobs: true)
            let updatedTracks: [Track] = currentRows.map { track in
                var copy = Self.movedTrack(track, to: destinations)
                copy.sourceID = destinationSource.id
                return copy
            }

            let tx = TagEditTransaction(
                id: txID,
                operationName: String(localized: "Promote \(countText(updatedTracks.count, "Track")) to \(destinationSource.name)"),
                snapshots: snapshots,
                fileMoves: executedMoves,
                writePolicyAtCommit: policy,
                modifiedFilesOnDisk: !executedMoves.isEmpty
            )

            try await targetDB.saveTagTransaction(tx)
            try await targetDB.upsertTracks(updatedTracks)
            guard self.activeLibraryGeneration == startLibraryGen else { return true }
            if preferences.spotlightIndexingEnabled {
                try? await spotlightIndexer.indexTracks(updatedTracks)
            }
            self.tagTransactions = (try? await targetDB.fetchTagTransactions(limit: 100)) ?? self.tagTransactions
            let stats = try? await targetDB.fetchLibraryStats()
            applyUpsertedTracks(updatedTracks, refreshedStats: stats)
            showToast(String(localized: "Tracks Promoted"), detail: String(localized: "Moved \(countText(updatedTracks.count, "track")) to \(destinationSource.name)"))
            return true
        } catch {
            var areFilesBack = !(error is FileOrganizerRollbackError)
            if !executedMoves.isEmpty {
                // The rows still have the old paths, so the files go back to them.
                let toUndo = executedMoves
                areFilesBack = (try? await Task.detached(priority: .userInitiated) {
                    try FileOrganizer.undoMoves(toUndo, policy: policy)
                }.value) != nil
            }
            if areFilesBack {
                try? await targetDB.markTagTransactionRestored(id: txID)
            } else {
                // Some files are at the new place and could not go back. The record makes it possible to move them back later.
                try? await targetDB.saveTagTransaction(TagEditTransaction(
                    id: txID,
                    operationName: String(localized: "Rename / Move Files (incomplete)"),
                    snapshots: snapshots,
                    fileMoves: moves,
                    writePolicyAtCommit: policy,
                    modifiedFilesOnDisk: true
                ))
            }
            guard self.activeLibraryGeneration == startLibraryGen else { return false }
            tagTransactions = (try? await targetDB.fetchTagTransactions(limit: 100)) ?? tagTransactions
            if error is CancellationError {
                showToast(String(localized: "Stopped"), detail: String(localized: "Everything is as it was before."))
            } else {
                showToast(String(localized: "Inbox Promote Failed"), detail: error.plainText, isError: true)
            }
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
        // A tab chosen while Now Playing, the theater or a music page is open would open unseen behind it.
        uncoverPages()
        let pageBefore = destination
        let sortBefore = sortSpec
        let queryBefore = searchQuery
        let focusBefore = focusFilter
        let columnsBefore = columnBrowserSelections
        let pivotsBefore = metadataPivotFilters
        let extrasBefore = extraFacetSelections
        if case .manualPlaylist = pageBefore, tabs.contains(where: { $0.id == activeTabID }) {
            playlistSortsOfTabs[activeTabID] = (pageBefore, sortSpec)
        }
        let wasSuppressed = suppressDisplayedTracksRecompute
        suppressDisplayedTracksRecompute = true
        isSwitchingTabs = true
        if activeTabID != tab.id { activeTabID = tab.id }
        if destination != tab.destination { destination = tab.destination }
        if destination != pageBefore {
            takeSortOrder(from: pageBefore, inAnotherTab: true)
            if let left = playlistSortsOfTabs[tab.id], left.page == destination, left.sort != sortSpec { sortSpec = left.sort }
        }
        if searchQuery != tab.searchQuery { searchQuery = tab.searchQuery }
        if focusFilter != tab.focusFilter { focusFilter = tab.focusFilter }
        if columnBrowserSelections != tab.columnBrowserSelections { columnBrowserSelections = tab.columnBrowserSelections }
        if metadataPivotFilters != tab.metadataPivotFilters { metadataPivotFilters = tab.metadataPivotFilters }
        if extraFacetSelections != tab.extraFacetSelections { extraFacetSelections = tab.extraFacetSelections }
        isSwitchingTabs = false
        suppressDisplayedTracksRecompute = wasSuppressed

        let queryInputsChanged = destination != pageBefore
            || sortSpec != sortBefore
            || searchQuery != queryBefore
            || focusFilter != focusBefore
            || columnBrowserSelections != columnsBefore
            || metadataPivotFilters != pivotsBefore
            || extraFacetSelections != extrasBefore
        if queryInputsChanged || !isListReady {
            searchDebounceTask?.cancel()
            recomputeDisplayedTracks()
        }
    }

    /// Call when playlists or music folders were removed or renamed. A tab that shows one that is gone goes back to
    /// All Tracks instead of an empty page without a name, and the other tabs show the new names.
    func updateTabsAfterListsChanged() {
        func isGone(_ page: SidebarDestination) -> Bool {
            switch page {
            case .manualPlaylist(let id): return !manualPlaylists.contains { $0.id == id }
            case .smartPlaylist(let id): return !smartPlaylists.contains { $0.id == id }
            case .source(let id): return !sources.contains { $0.id == id }
            default: return false
            }
        }
        if isGone(destination) { destination = .allTracks }
        for index in tabs.indices {
            var tab = tabs[index]
            if isGone(tab.destination) {
                tab = WorkspaceTab(id: tab.id)
                customTitledTabIDs.remove(tab.id)
            }
            if !customTitledTabIDs.contains(tab.id) { tab.title = tabDisplayTitle(for: tab.destination) }
            if tab != tabs[index] { tabs[index] = tab }
        }
    }

    public func closeTab(id: UUID) {
        guard tabs.count > 1, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        customTitledTabIDs.remove(id)
        playlistSortsOfTabs[id] = nil
        tabs.remove(at: idx)
        if activeTabID == id {
            let nextIdx = min(idx, tabs.count - 1)
            selectTab(id: tabs[nextIdx].id)
        }
    }

    func syncActiveTab() {
        guard !isSwitchingTabs else { return }
        guard let idx = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        var updated = tabs[idx]
        let previousDestination = updated.destination
        updated.destination = destination
        updated.searchQuery = searchQuery
        updated.focusFilter = focusFilter
        updated.columnBrowserSelections = columnBrowserSelections
        updated.metadataPivotFilters = metadataPivotFilters
        updated.extraFacetSelections = extraFacetSelections
        if destination != previousDestination {
            customTitledTabIDs.remove(updated.id)
        }
        if !customTitledTabIDs.contains(updated.id) {
            updated.title = tabDisplayTitle(for: destination)
        }
        if tabs[idx] != updated {
            tabs[idx] = updated
        }
    }

    func tabDisplayTitle(for dest: SidebarDestination) -> String {
        switch dest {
        case .manualPlaylist(let pid):
            return manualPlaylists.first(where: { $0.id == pid })?.name ?? String(localized: "Playlist")
        case .smartPlaylist(let spid):
            return smartPlaylists.first(where: { $0.id == spid })?.name ?? String(localized: "Smart Playlist")
        case .source(let sid):
            return sources.first(where: { $0.id == sid })?.name ?? String(localized: "Source")
        case .device(let did):
            return pairedDevices.first(where: { $0.id == did })?.name ?? String(localized: "Devices")
        default:
            return dest.title
        }
    }

    public func clearFocusFilter() {
        focusFilter.clear()
    }

    /// Combines every filter that narrows the list on screen: Focus, Column Browser, metadata and search.
    func smartPlaylistForActiveFilters(name: String) -> SmartPlaylist {
        let rules = focusFilter.toSmartPlaylist(name: name).rootGroup.children + ActiveFilterRules.nodes(
            columns: studioFilters ? columnBrowserSelections : [:],
            extras: studioFilters ? extraFacetSelections : [:],
            pivots: metadataPivotFilters,
            virtualTags: virtualTags
        )
        var root = SmartRuleGroup(matchMode: .all, children: rules)
        let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            let search = SearchQueryParser.parse(trimmedSearch).toSmartPlaylist(name: name).rootGroup
            if rules.isEmpty {
                root = search
            } else if search.matchMode == .all {
                root.children += search.children
            } else {
                // "jazz OR rock" stays a group, so it still means either one.
                root.children.append(.group(search))
            }
        }
        return SmartPlaylist(name: name, rootGroup: root)
    }

    public func saveFocusAsSmartPlaylist(name: String) async {
        let sp = smartPlaylistForActiveFilters(name: name)
        guard await upsertSmartPlaylist(sp) else { return }
        destination = .smartPlaylist(sp.id)
        showToast(String(localized: "Smart Playlist Created"), detail: name)
    }

    @discardableResult
    public func upsertTagActionGroup(_ group: TagActionGroup) async -> Bool {
        if let primary = primaryState { return await primary.upsertTagActionGroup(group) }
        guard await isSaved({ try await database.upsertTagActionGroup(group) }) else { return false }
        let fetched = (try? await database.fetchTagActionGroups()) ?? []
        self.tagActionGroups = fetched.isEmpty ? TagActionGroup.builtIns : fetched
        return true
    }

    @discardableResult
    public func deleteTagActionGroup(id: UUID) async -> Bool {
        if let primary = primaryState { return await primary.deleteTagActionGroup(id: id) }
        guard await isSaved({ try await database.deleteTagActionGroup(id: id) }) else { return false }
        let fetched = (try? await database.fetchTagActionGroups()) ?? []
        self.tagActionGroups = fetched.isEmpty ? TagActionGroup.builtIns : fetched
        return true
    }

    public func previewTagActionGroup(_ group: TagActionGroup, on tracks: [Track]) throws -> (updatedTracks: [Track], preview: TagDiffPreview) {
        try TagActionRunner.run(group: group, on: tracks)
    }

    /// Where the song is at the moment of a key press. The clock on screen moves five times a second and is up to 0.2 s behind.
    var placeHeardNow: Double {
        playbackEngine.status == .playing ? playbackEngine.liveCurrentTimeSeconds : playbackProgress.currentTimeSeconds
    }

    public func setLoopPointA(_ seconds: Double? = nil) {
        if let primary = primaryState {
            primary.setLoopPointA(seconds)
            return
        }
        let pos = seconds ?? placeHeardNow
        playbackEngine.setLoopPointA(pos)
        abLoop = playbackEngine.abLoop
        showToast(String(localized: "Loop A Set"), detail: SonoKeepFormatters.duration(pos))
    }

    public func setLoopPointB(_ seconds: Double? = nil) {
        if let primary = primaryState {
            primary.setLoopPointB(seconds)
            return
        }
        let pos = seconds ?? placeHeardNow
        playbackEngine.setLoopPointB(pos)
        abLoop = playbackEngine.abLoop
        showToast(String(localized: "Loop B Set"), detail: SonoKeepFormatters.duration(pos))
    }

    public func clearABLoop() {
        if let primary = primaryState {
            primary.clearABLoop()
            return
        }
        playbackEngine.clearABLoop()
        abLoop = playbackEngine.abLoop
        showToast(String(localized: "A-B Loop Cleared"))
    }

    // MARK: - Named Practice Loops (100% Free)

    private var effectiveLoopDurationSeconds: Double? {
        if durationSeconds > 0 { return durationSeconds }
        if let trackDur = currentTrack?.effectiveDurationSeconds, trackDur > 0 { return trackDur }
        return nil
    }

    public func refreshPracticeLoopsForCurrentTrack() {
        guard !isSecondaryWindow else { return }
        guard let track = currentTrack else {
            currentTrackPracticeLoops = []
            return
        }
        let db = database
        Task { [weak self] in
            let rows = (try? await db.fetchPracticeLoops(
                forTrackID: track.id,
                trackPath: track.filePath,
                cueSheetPath: track.cueSheetPath,
                cueTrackNumber: track.cueTrackNumber
            )) ?? []
            await MainActor.run { [weak self] in
                guard let self, self.currentTrack?.id == track.id else { return }
                if self.currentTrackPracticeLoops != rows { self.currentTrackPracticeLoops = rows }
            }
        }
    }

    @discardableResult
    public func saveCurrentPracticeLoop(name: String? = nil) async -> TrackPracticeLoop? {
        if let primary = primaryState {
            return await primary.saveCurrentPracticeLoop(name: name)
        }
        let liveLoop = playbackEngine.abLoop
        guard let track = currentTrack,
              let start = liveLoop.pointASeconds,
              let end = liveLoop.pointBSeconds else {
            return nil
        }
        guard TrackPracticeLoop.isValidRange(
            start: start,
            end: end,
            trackDuration: effectiveLoopDurationSeconds
        ) else {
            return nil
        }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = trimmed.isEmpty
            ? TrackPracticeLoop.defaultName(existingCount: currentTrackPracticeLoops.count)
            : trimmed
        let now = Date()
        let loop = TrackPracticeLoop(
            trackID: track.id,
            trackPath: track.filePath,
            cueSheetPath: track.cueSheetPath,
            cueTrackNumber: track.cueTrackNumber,
            name: resolvedName,
            startSeconds: start,
            endSeconds: end,
            createdAt: now,
            updatedAt: now
        )
        do {
            try await database.upsertPracticeLoop(loop)
        } catch {
            showToast(String(localized: "Loop Save Failed"), detail: error.plainText, isError: true)
            return nil
        }
        let refreshed = (try? await database.fetchPracticeLoops(
            forTrackID: track.id,
            trackPath: track.filePath,
            cueSheetPath: track.cueSheetPath,
            cueTrackNumber: track.cueTrackNumber
        )) ?? currentTrackPracticeLoops
        if currentTrack?.id == track.id {
            currentTrackPracticeLoops = refreshed
        }
        showToast(String(localized: "Loop Saved"), detail: loop.name)
        return loop
    }

    private func reloadPracticeLoopsOfCurrentTrack() async {
        guard let track = currentTrack,
              let loops = try? await database.fetchPracticeLoops(
                  forTrackID: track.id, trackPath: track.filePath, cueSheetPath: track.cueSheetPath, cueTrackNumber: track.cueTrackNumber
              ), currentTrack?.id == track.id else { return }
        currentTrackPracticeLoops = loops
    }

    /// Sets both loop endpoints atomically and seeks playback to point A.
    public func applyPracticeLoop(_ loop: TrackPracticeLoop) {
        if let primary = primaryState {
            primary.applyPracticeLoop(loop)
            return
        }
        guard TrackPracticeLoop.isValidRange(
            start: loop.startSeconds,
            end: loop.endSeconds,
            trackDuration: effectiveLoopDurationSeconds
        ) else {
            return
        }
        playbackEngine.clearABLoop()
        playbackEngine.setLoopPointA(loop.startSeconds)
        playbackEngine.setLoopPointB(loop.endSeconds)
        abLoop = playbackEngine.abLoop
        seek(to: loop.startSeconds)
    }

    @discardableResult
    public func nudgeLoopA(by delta: Double) -> Double? {
        if let primary = primaryState {
            return primary.nudgeLoopA(by: delta)
        }
        let liveLoop = playbackEngine.abLoop
        guard let currentA = liveLoop.pointASeconds, delta.isFinite else { return nil }
        let dur = effectiveLoopDurationSeconds
        let nextA: Double
        if let currentB = liveLoop.pointBSeconds {
            guard let candidate = TrackPracticeLoop.nudgedStart(
                currentStart: currentA,
                currentEnd: currentB,
                delta: delta,
                trackDuration: dur
            ), abs(candidate - currentA) >= 0.001 else {
                return nil
            }
            nextA = candidate
        } else {
            let candidate = ((currentA + delta) * 100.0).rounded() / 100.0
            guard candidate >= 0, abs(candidate - currentA) >= 0.001 else { return nil }
            if let dur, candidate > dur + 0.001 { return nil }
            nextA = candidate
        }
        playbackEngine.setLoopPointA(nextA)
        abLoop = playbackEngine.abLoop
        return nextA
    }

    @discardableResult
    public func nudgeLoopB(by delta: Double) -> Double? {
        if let primary = primaryState {
            return primary.nudgeLoopB(by: delta)
        }
        let liveLoop = playbackEngine.abLoop
        guard let currentB = liveLoop.pointBSeconds, delta.isFinite else { return nil }
        let dur = effectiveLoopDurationSeconds
        let nextB: Double
        if let currentA = liveLoop.pointASeconds {
            guard let candidate = TrackPracticeLoop.nudgedEnd(
                currentStart: currentA,
                currentEnd: currentB,
                delta: delta,
                trackDuration: dur
            ), abs(candidate - currentB) >= 0.001 else {
                return nil
            }
            nextB = candidate
        } else {
            let raw = ((currentB + delta) * 100.0).rounded() / 100.0
            let candidate = dur.map { min($0, raw) } ?? raw
            guard candidate >= 0, abs(candidate - currentB) >= 0.001 else { return nil }
            nextB = candidate
        }
        playbackEngine.setLoopPointB(nextB)
        abLoop = playbackEngine.abLoop
        return nextB
    }

    public func renamePracticeLoop(id: UUID, name rawName: String, registerUndo: Bool = true) async {
        if let primary = primaryState {
            await primary.renamePracticeLoop(id: id, name: rawName, registerUndo: registerUndo)
            return
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing: TrackPracticeLoop?
        if let hit = currentTrackPracticeLoops.first(where: { $0.id == id }) {
            existing = hit
        } else {
            existing = (try? await database.fetchAllPracticeLoops())?.first(where: { $0.id == id })
        }
        guard var updated = existing, updated.name != trimmed else { return }
        let oldName = updated.name
        updated.name = trimmed
        updated.updatedAt = Date()
        let renamed = updated
        guard await isSaved({ try await database.upsertPracticeLoop(renamed) }) else { return }
        if registerUndo {
            registerLibraryUndo(String(localized: "Rename")) { state in
                await state.renamePracticeLoop(id: id, name: oldName, registerUndo: false)
            } redo: { state in
                await state.renamePracticeLoop(id: id, name: trimmed, registerUndo: false)
            }
        }
        if let track = currentTrack {
            let refreshed = (try? await database.fetchPracticeLoops(
                forTrackID: track.id,
                trackPath: track.filePath,
                cueSheetPath: track.cueSheetPath,
                cueTrackNumber: track.cueTrackNumber
            )) ?? []
            if currentTrack?.id == track.id {
                currentTrackPracticeLoops = refreshed
            }
        }
    }

    public func deletePracticeLoop(id: UUID, registerUndo: Bool = true) async {
        if let primary = primaryState {
            await primary.deletePracticeLoop(id: id, registerUndo: registerUndo)
            return
        }
        guard !isSwitchingLibrary else { return }
        let targetDB = database
        let expectedGen = activeLibraryGeneration
        let expectedDBID = ObjectIdentifier(targetDB)
        var removed = currentTrackPracticeLoops.first(where: { $0.id == id })
        if removed == nil {
            removed = (try? await targetDB.fetchAllPracticeLoops())?.first(where: { $0.id == id })
        }
        let capturedTrackID = removed?.trackID
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return
        }
        guard await isSaved({ try await targetDB.deletePracticeLoop(id: id) }) else { return }
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return
        }
        try? await targetDB.upsertSidecarTombstone(SidecarTombstone(
            entityKind: SidecarMergeEngine.EntityKind.practiceLoop,
            entityID: id.uuidString,
            deletedAt: Date(),
            trackID: capturedTrackID
        ))
        if registerUndo, let removed {
            registerLibraryUndo(String(localized: "Delete Loop")) { state in
                // Newer than its deletion, otherwise the next sync with an iPhone deletes it again.
                var back = removed
                back.updatedAt = (try? await state.database.takeBackDeletion(of: id.uuidString, entityKind: SidecarMergeEngine.EntityKind.practiceLoop)) ?? Date()
                try? await state.database.upsertPracticeLoop(back)
                await state.reloadPracticeLoopsOfCurrentTrack()
            } redo: { state in
                await state.deletePracticeLoop(id: id, registerUndo: false)
            }
        }
        guard !Task.isCancelled,
              !isSwitchingLibrary,
              activeLibraryGeneration == expectedGen,
              ObjectIdentifier(database) == expectedDBID else {
            return
        }
        if let track = currentTrack {
            let refreshed = (try? await targetDB.fetchPracticeLoops(
                forTrackID: track.id,
                trackPath: track.filePath,
                cueSheetPath: track.cueSheetPath,
                cueTrackNumber: track.cueTrackNumber
            )) ?? []
            guard !Task.isCancelled,
                  !isSwitchingLibrary,
                  activeLibraryGeneration == expectedGen,
                  ObjectIdentifier(database) == expectedDBID else {
                return
            }
            if currentTrack?.id == track.id {
                currentTrackPracticeLoops = refreshed
            }
        } else {
            currentTrackPracticeLoops = []
        }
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
        var removedTrackIDs: [UUID] = []
        if deleteTracks, isVirtualizedLibraryMode {
            // A large library does not keep its songs in memory, so ask the database which ones go.
            let files = (try? await database.fetchScanManifest(sourceID: source.id)) ?? [:]
            removedTrackIDs = files.values.flatMap { $0.map(\.id) }
        } else if deleteTracks {
            removedTrackIDs = allTracks.filter { $0.sourceID == source.id }.map(\.id)
        }
        // The music was copied to a new drive that was added as a folder of its own. Without this the stars, plays and
        // playlists would go with the drive that is no longer there.
        if deleteTracks, !source.isOnline, sources.count > 1 {
            let generation = activeLibraryGeneration, library = database
            await handOver(
                (try? await library.fetchTracks(ids: removedTrackIDs)) ?? [], toFreshCopiesIn: library, addedSince: .distantPast,
                isStillBoundLibrary: { !self.isSwitchingLibrary && self.activeLibraryGeneration == generation && self.database === library }
            )
        }
        do {
            try await database.deleteSource(id: source.id, deleteTracks: deleteTracks)
        } catch {
            startFolderWatchers()
            showToast(String(localized: "Remove Failed"), detail: error.plainText, isError: true)
            return
        }
        // The songs that stay are still to be played, also after the next start.
        if !deleteTracks, let bookmark = source.bookmarkData, !bookmark.isEmpty {
            await keptAccess.keepFolder(source.rootPath, bookmark: bookmark)
        }
        activeSecurityScopedURLs.removeValue(forKey: source.id)?.stopAccessingSecurityScopedResource()
        // Songs that also lie in another music folder went over to that one.
        var handedOver: Set<UUID> = []
        if deleteTracks, sources.contains(where: { other in
            let key = CanonicalPath.key(other.rootPath), own = CanonicalPath.key(source.rootPath)
            return other.id != source.id && (Self.path(key, isWithinMount: own) || Self.path(own, isWithinMount: key))
        }) {
            handedOver = Set(((try? await database.fetchTracks(ids: removedTrackIDs)) ?? []).map(\.id))
            removedTrackIDs.removeAll { handedOver.contains($0) }
        }
        // As when the songs are removed one by one: the music must not go on with an empty player, and the playlists
        // must not write the removed songs back with the next edit.
        if deleteTracks, let playing = currentTrack?.id, removedTrackIDs.contains(playing) {
            playbackEngine.stop()
            currentTrack = nil
            endAlbumSessionOnInterrupt()
        }
        if deleteTracks { await forgetSampleListening(of: source, trackIDs: removedTrackIDs) }
        if deleteTracks && !removedTrackIDs.isEmpty {
            manualPlaylists = (try? await database.fetchManualPlaylists()) ?? manualPlaylists
            try? await spotlightIndexer.deleteTracks(ids: removedTrackIDs)
        }
        self.sources = (try? await database.fetchSources()) ?? []
        updateTabsAfterListsChanged()
        if deleteTracks && !removedTrackIDs.isEmpty {
            let stats = try? await database.fetchLibraryStats()
            applyDeletedTrackIDs(Set(removedTrackIDs), refreshedStats: stats)
            // What is left may be small enough to be kept in memory again.
            if isVirtualizedLibraryMode || !handedOver.isEmpty { await reloadTracksFromDatabase() }
        } else {
            await reloadTracksFromDatabase()
        }
        reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
        let detail = deleteTracks
            ? String(localized: "Removed \(countText(removedTrackIDs.count, "track")) from Library (files kept on disk)")
            : String(localized: "Songs from “\(source.name)” stay in the library. New files in the folder are no longer added.")
        showToast(String(localized: "Music Folder Removed"), detail: detail, durationSeconds: 6.0)
    }

    /// The sample library came with 180 made-up plays and a playlist. They go with its songs, otherwise Year in Review
    /// and the journal tell of music nobody has heard.
    private func forgetSampleListening(of source: LibrarySource, trackIDs: [UUID]) async {
        guard isSampleFolder(source) else { return }
        try? await database.deleteListening(ofTracks: trackIDs)
        playHistory = (try? await database.fetchPlayHistory(limit: 200)) ?? playHistory
        let gone = Set(trackIDs)
        for playlist in manualPlaylists
        where playlist.description == DemoLibraryGenerator.playlistDescription && playlist.trackIDs.allSatisfy(gone.contains) {
            try? await database.deleteManualPlaylist(id: playlist.id)
        }
        manualPlaylists = (try? await database.fetchManualPlaylists()) ?? manualPlaylists
    }

    private func isSampleFolder(_ source: LibrarySource) -> Bool {
        URL(fileURLWithPath: source.rootPath).standardizedFileURL.path
            == DemoLibraryGenerator.folder(in: appDataDirectory).standardizedFileURL.path
    }

    public func scanSource(_ source: LibrarySource) async {
        await scanSource(source, isMacAppStore: AppDistribution.isMacAppStore, streamingConfig: .standard)
    }

    public func scanSource(
        _ source: LibrarySource,
        isMacAppStore: Bool,
        streamingConfig: ScanStreamingConfiguration = .standard
    ) async {
        await scanSource(source, isMacAppStore: isMacAppStore, streamingConfig: streamingConfig, newSince: nil)
    }

    /// With `newSince`, for a scan nobody asked for: a file that was there before that day and is not in the library was removed
    /// from it, and stays away. The songs of the library are treated as in any other scan.
    private func scanSource(
        _ source: LibrarySource,
        isMacAppStore: Bool,
        streamingConfig: ScanStreamingConfiguration,
        newSince: Date?
    ) async {
        if let primary = primaryState {
            await primary.scanSource(source, isMacAppStore: isMacAppStore, streamingConfig: streamingConfig, newSince: newSince)
            return
        }
        guard scanningSourceIDs.insert(source.id).inserted else {
            sourceIDsToRescan.insert(source.id)
            return
        }
        await performScan(of: source, isMacAppStore: isMacAppStore, streamingConfig: streamingConfig, newSince: newSince)
        scanningSourceIDs.remove(source.id)
        if sourceIDsToRescan.remove(source.id) != nil,
           let current = sources.first(where: { $0.id == source.id }) {
            await scanSource(current, isMacAppStore: isMacAppStore, streamingConfig: streamingConfig)
        }
    }

    /// Waits while the folder is being scanned. False when somebody stopped the scan.
    func finishesScan(of sourceID: UUID) async -> Bool {
        while scanningSourceIDs.contains(sourceID), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return !stoppedSourceIDs.contains(sourceID)
    }

    /// Songs of a music folder are being read. `isScanning` is also on while songs are analyzed or checked.
    var isReadingMusicFolders: Bool { isScanning && !(primaryState ?? self).scanningSourceIDs.isEmpty }

    static let unreadableFolderTitle = String(localized: "Music Folder Can’t Be Read")

    static func unreadableFolderExplanation(_ names: String) -> String {
        String(localized: "SonoKeep is not allowed to read \(names). Allow it in System Settings under Privacy & Security, or change the folder’s permissions in Finder.")
    }

    static func openPrivacySettings() {
        let place = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders"
        if let url = URL(string: place) { NSWorkspace.shared.open(url) }
    }

    /// The scan of a folder does not end with the analysis, or the sample library, that ran beside it.
    func endAnalysisStatus() {
        guard !isScanningFolders else {
            if let folder = sources.first(where: { scanningSourceIDs.contains($0.id) }) {
                scanStatusText = String(localized: "Scanning \(folder.name)…")
            }
            return
        }
        isScanning = false
        scanStatusText = ""
    }

    /// Unlike `isScanning` it is about the folders alone.
    var isScanningFolders: Bool { !scanningSourceIDs.isEmpty }

    /// Clears the scan status unless another source is still being scanned.
    private func endScanStatus() {
        guard scanningSourceIDs.count <= 1 else { return }
        isScanning = false
        scanStatusText = ""
    }

    private func performScan(
        of source: LibrarySource,
        isMacAppStore: Bool,
        streamingConfig: ScanStreamingConfiguration,
        newSince: Date?
    ) async {
        isScanning = true
        stoppedSourceIDs.remove(source.id)
        sourceIDsScannedSinceStart.insert(source.id)
        scanStatusText = String(localized: "Scanning \(source.name)…")
        let work = runningWork.begin(String(localized: "Scanning \(source.name)…"))
        defer {
            endScanStatus()
            runningWork.end(work)
        }
        // A sleeping drive answers only after some seconds, so the window does not wait for it.
        guard await Self.isOnline(source) else {
            // The folder or its drive may only have another name since.
            let library = database
            if await resolveSecurityScopedBookmarksForSources(only: [source.id]) { await reloadTracksFromDatabase() }
            guard database === library else { return }
            if let moved = sources.first(where: { $0.id == source.id }), moved.rootPath != source.rootPath {
                if moved.watchEnabled { try? folderWatcher.startWatching(source: moved) }
                runningWork.end(work) // The scan of the new place says itself what it does, and has its own Stop.
                return await performScan(of: moved, isMacAppStore: isMacAppStore, streamingConfig: streamingConfig, newSince: newSince)
            }
            try? await database.markSourceOffline(sourceID: source.id, isOffline: true)
            sources = (try? await database.fetchSources()) ?? sources
            await reloadTracksFromDatabase()
            showToast(String(localized: "Drive Disconnected"), detail: String(localized: "\(source.name) tracks marked offline (not deleted)"))
            return
        }

        let db = self.database
        let policy = self.preferences.tagWritePolicy
        let spotlightEnabled = self.preferences.spotlightIndexingEnabled
        let spotlight = self.spotlightIndexer
        let watcher = self.folderWatcher
        let firstBatchSize = streamingConfig.firstBatchSize
        let subsequentBatchSize = streamingConfig.subsequentBatchSize
        let throttleSeconds = streamingConfig.uiRefreshThrottleSeconds
        let pace = scanPace
        let clockDoubt = clockDoubtInScan
        let readAttempts = Self.libraryReadAttempts
        let offlineChunkSize = 500

        // A folder inside another one: both scans find the same files, and one row stands for each of them.
        let rootKey = CanonicalPath.key(source.rootPath)
        let otherSources = sources.filter { $0.id != source.id }
        let overlappingIDs = otherSources.filter {
            let key = CanonicalPath.key($0.rootPath)
            return Self.path(key, isWithinMount: rootKey) || Self.path(rootKey, isWithinMount: key)
        }.map(\.id)

        do {
            // Only when the drive is back. Songs whose files are gone would else be shown, and told to the phone, at every scan.
            let stored = try await db.fetchSource(id: source.id)
            if stored?.isOnline != true {
                try await db.markSourceOffline(sourceID: source.id, isOffline: false)
                // The scan finds these files unchanged and shows none of them again, so the lists would keep them as away.
                if stored != nil { await reloadTracksFromDatabase() }
            }
            let manifest = try await db.fetchScanManifest(sourceID: source.id)
            var overlapping: [TrackScanFingerprint] = []
            for id in overlappingIDs {
                for (path, fps) in try await db.fetchScanManifest(sourceID: id) where Self.path(CanonicalPath.key(path), isWithinMount: rootKey) {
                    overlapping.append(contentsOf: fps)
                }
            }
            let songsOfOverlappingFolders = overlapping
            let discovery = try await FolderWatcher.scanSourceDetailed(
                source, isMacAppStore: isMacAppStore, onFound: { found in
                    work.set(done: found)
                    try work.throwIfStopped()
                }
            )
            let urls = discovery.supportedURLs
            if filesListedByScan[source.id] != nil { filesListedByScan[source.id] = (paths: Set(urls.map(\.path)), at: Date()) }
            work.set(done: 0, total: urls.count)
            let skippedWMACount = discovery.skippedWMACount
            let unreadableKeys = Set(discovery.unreadableFolders.map { CanonicalPath.key($0.path) })
            let mayNotBeRead = unreadableKeys.contains(CanonicalPath.key(source.rootPath))
            if mayNotBeRead != unreadableSourceIDs.contains(source.id) {
                if mayNotBeRead { unreadableSourceIDs.insert(source.id) } else { unreadableSourceIDs.remove(source.id) }
            }

            let scanSummary = try await Task.detached(priority: .userInitiated) { [weak self] () -> (importedCount: Int, skippedUnchangedCount: Int, markedOfflineCount: Int, disconnectedMidScan: Bool, replacedTrackIDs: Set<UUID>, movedFiles: Bool, filesRead: Int, stopped: Bool, missing: [Track]) in
                let fm = FileManager.default
                var manifestByKey: [String: [TrackScanFingerprint]] = [:]
                manifestByKey.reserveCapacity(manifest.count)
                for (path, fps) in manifest {
                    manifestByKey[CanonicalPath.key(path), default: []].append(contentsOf: fps)
                }
                for fp in songsOfOverlappingFolders {
                    manifestByKey[CanonicalPath.key(fp.filePath), default: []].append(fp)
                }
                // Imported from another player before this folder was added. Such a path can have "é" as one sign where the disk
                // has two. Only to find the row: the file itself was never read. Looked up when the first unknown file turns up,
                // because there can be a whole library of them and most scans find nothing new.
                var importedByKey: [String: [TrackScanFingerprint]]?
                // Two rows for one song: a file got the name of another one, or its folder was added a second time.
                var mergedRows: [UUID: UUID] = [:]
                for (key, fps) in manifestByKey where fps.count > 1 {
                    let twins = Self.rowsOfSameSongs(fps)
                    guard !twins.isEmpty else { continue }
                    mergedRows.merge(twins) { first, _ in first }
                    manifestByKey[key] = fps.filter { twins[$0.id] == nil }
                }

                var pendingBatch: [Track] = []
                pendingBatch.reserveCapacity(max(firstBatchSize, subsequentBatchSize))
                var pendingUIPublishTracks: [Track] = []
                pendingUIPublishTracks.reserveCapacity(subsequentBatchSize)
                var hasPublishedFirstBatch = false
                var lastUIPublishTime = CFAbsoluteTimeGetCurrent()
                var lastSaveTime = lastUIPublishTime
                var importedCount = 0
                var skippedUnchangedCount = 0
                var foundCanonicalPaths = Set<String>()
                var disconnectedMidScan = false
                // What was read until then stays, and the next scan goes on from there.
                var stopped = false
                var filesRead = 0
                // Rows for a file that another row now stands for (old ID → remaining ID).
                var replacedRows: [UUID: UUID] = [:]
                var refusedRowIDs = Set<UUID>()
                // "Organize by pattern" moves not yet in the undo history.
                var pendingMoves: [FileMoveRecord] = []
                var pendingMoveSnapshots: [TagSnapshot] = []
                var moveTransactionID = UUID()
                var movedFiles = false

                /// Library rows for `url`, including rows from before a rename that only changed letter case or accent form.
                func libraryRows(at url: URL, key: String) async -> [Track] {
                    let rows = (try? await db.fetchTracks(filePath: url.path)) ?? []
                    let knownIDs = Set(rows.map(\.id))
                    if importedByKey == nil {
                        let songsOfNoFolder = (try? await db.fetchScanManifestOfNoSource()) ?? [:]
                        importedByKey = Dictionary(grouping: songsOfNoFolder.values.joined()) { CanonicalPath.key($0.filePath) }
                    }
                    let renamedIDs = ((manifestByKey[key] ?? []) + (importedByKey?[key] ?? []))
                        .filter { !knownIDs.contains($0.id) && Self.isSameFile($0.filePath, as: url) }
                        .map(\.id)
                    guard !renamedIDs.isEmpty else { return rows }
                    return rows + ((try? await db.fetchTracks(ids: renamedIDs, includeBlobs: true)) ?? [])
                }

                // Songs moved or renamed while the app was closed keep their size and modification time.
                var rowsBySizeAndTime: [String: [TrackScanFingerprint]] = [:]
                for fps in manifestByKey.values {
                    for fp in fps where fp.fileSize > 0 {
                        let key = Self.sizeAndTimeKey(fp.fileSize, fp.dateModified, cueTrack: fp.cueTrackNumber)
                        rowsBySizeAndTime[key, default: []].append(fp)
                    }
                }
                var rowsElsewhere: [String: [TrackScanFingerprint]]?
                // Songs another player told about whose files are not where it had them, and how many songs had no music folder then.
                var neverRead: (count: Int, rows: [Track], songs: MovedSongs)?
                let knownWithoutFolder = Set(try await db.fetchScanManifestOfNoSource().values.joined().map(\.id))
                var adoptedRowIDs = Set<UUID>()
                // Files that could be a song whose own file is gone, without it being clear which.
                var unclearPaths = Set<String>()
                // Songs of this folder whose files are not where they were. Looked up when it matters.
                var goneRowIDs: Set<UUID>?
                // Tracks of a CUE sheet that no longer lists them, or that was deleted.
                var unlistedCueRowIDs = Set<UUID>()
                // Songs marked as away whose files are there again, although this scan has not read them (ID → path).
                var backAgain: [UUID: String] = [:]

                /// The library row of a song whose file is gone from its old place and now found at `url`.
                func movedRow(to url: URL, song: Track, size: Int64?, modified: Date?) async -> Track? {
                    if let row = await rowMovedInSonoKeep(to: url, song: song, size: size, modified: modified) { return row }
                    // An import can bring some while this scan runs.
                    guard let count = try? await db.countTracksOfNoSource(), count > 0 else { return nil }
                    if neverRead == nil || count > neverRead!.count {
                        let ids = ((try? await db.fetchScanManifestOfNoSource()) ?? [:]).values.joined()
                            .filter { $0.cueTrackNumber == nil && MovedSongs.isGone($0.filePath) }.map(\.id)
                        let rows = (try? await db.fetchTracks(ids: ids)) ?? []
                        neverRead = (count, rows, MovedSongs(rows))
                    }
                    guard let found = neverRead, let index = found.songs.index(of: song), !adoptedRowIDs.contains(found.rows[index].id),
                          // As it is now: it can have been rated or removed meanwhile.
                          let row = try? await db.fetchTracks(ids: [found.rows[index].id], includeBlobs: true).first,
                          row.filePath == found.rows[index].filePath else { return nil }
                    adoptedRowIDs.insert(row.id)
                    return row
                }

                /// A file without a row that nobody put there since SonoKeep last ran. Never one that may stand for a missing song.
                func wasRemovedFromLibrary(_ path: String) -> Bool {
                    guard let newSince, !unclearPaths.contains(path) else { return false }
                    if FolderWatcher.hasArrived(path, in: source, after: newSince) { return false }
                    // SonoKeep can have been closed again before it had looked. Then the last whole scan is what counts.
                    let scanned = min(newSince, source.lastScanDate ?? newSince)
                    // Another program may have changed its name and its tags and kept its date.
                    let mayBeNew = FolderWatcher.isChanged(path, after: scanned) || FolderWatcher.hasArrived(path, in: source, after: scanned)
                    guard mayBeNew else { return true }
                    // If it is a song of the library, that one is gone from its old place.
                    if goneRowIDs == nil {
                        let gone = manifest.values.joined().filter { !$0.isOffline && Self.isGone($0.filePath) }
                        goneRowIDs = Set(gone.map(\.id))
                    }
                    return goneRowIDs?.isSubset(of: adoptedRowIDs) ?? true
                }

                /// For a scan nobody asked for: whether the file is certainly no song that was renamed or moved.
                func wasNotMoved(_ path: String) -> Bool {
                    guard let newSince else { return false }
                    return FolderWatcher.isWhereItWas(path, in: source, at: newSince)
                }

                func rowMovedInSonoKeep(to url: URL, song: Track, size: Int64?, modified: Date?) async -> Track? {
                    guard let size, let modified else { return nil }
                    let key = Self.sizeAndTimeKey(size, modified, cueTrack: song.cueTrackNumber)
                    func candidates(among rows: [String: [TrackScanFingerprint]]) -> [UUID] {
                        (rows[key] ?? []).filter { !adoptedRowIDs.contains($0.id) && Self.isGone($0.filePath) }.map(\.id)
                    }
                    var ids = candidates(among: rowsBySizeAndTime)
                    if ids.isEmpty {
                        // Moved here from another music folder. Read only when the first unknown file turns up.
                        if rowsElsewhere == nil {
                            let reachable = Self.reachableSources(otherSources)
                            var found: [String: [TrackScanFingerprint]] = [:]
                            for fps in ((try? await db.fetchScanManifest(outside: source.id)) ?? [:]).values {
                                for fp in fps where fp.fileSize > 0 && Self.isReachable(fp.filePath, sourceID: fp.sourceID, reachable: reachable) {
                                    found[Self.sizeAndTimeKey(fp.fileSize, fp.dateModified, cueTrack: fp.cueTrackNumber), default: []].append(fp)
                                }
                            }
                            rowsElsewhere = found
                        }
                        ids = candidates(among: rowsElsewhere ?? [:])
                    }
                    guard !ids.isEmpty else {
                        // A file as large and as old was found first, and it is not certain that the row was its own.
                        let isTaken = (rowsBySizeAndTime[key] ?? []).contains { adoptedRowIDs.contains($0.id) }
                        if isTaken, !wasNotMoved(url.path) { unclearPaths.insert(url.path) }
                        return nil
                    }
                    var rows = (try? await db.fetchTracks(ids: ids, includeBlobs: true)) ?? []
                    // Two songs can be as large and as old. One that was removed from the library must not come back with the
                    // stars and the playlists of another one whose file was deleted.
                    if rows.contains(where: { $0.title != song.title }), wasNotMoved(url.path) {
                        rows.removeAll { $0.title != song.title }
                        if rows.isEmpty { return nil }
                    }
                    guard let match = Self.rowOfMovedSong(song, nowAt: url, among: rows) else {
                        unclearPaths.insert(url.path)
                        return nil
                    }
                    if Self.isCertainlyAnother(song, than: match, nowAt: url, in: source, clockDoubt: clockDoubt) { return nil }
                    // Its drive may have been pulled since: then the file is not gone, only away.
                    if let home = otherSources.first(where: { $0.id == match.sourceID }), !FolderWatcher.isSourceOnline(home) { return nil }
                    adoptedRowIDs.insert(match.id)
                    return match
                }

                func publishPendingUITracks(force: Bool) async {
                    guard !pendingUIPublishTracks.isEmpty else { return }
                    let now = CFAbsoluteTimeGetCurrent()
                    let isFirst = !hasPublishedFirstBatch
                    guard isFirst || force || pace.isDue(after: now - lastUIPublishTime, shortest: throttleSeconds) else { return }
                    let batch = pendingUIPublishTracks
                    pendingUIPublishTracks.removeAll(keepingCapacity: true)
                    hasPublishedFirstBatch = true
                    lastUIPublishTime = now
                    for attempt in 1...readAttempts {
                        let revision = await MainActor.run { [weak self] in self?.libraryDataRevision }
                        let stats = try? await db.fetchLibraryStats()
                        // Saved a moment ago: a song may have been rated, played, edited or removed since, and that must stay
                        // on screen. When it happens during this read, they are read once more.
                        let songs = (try? await db.fetchTracks(ids: batch.map(\.id))) ?? batch
                        let isShown = await MainActor.run { [weak self] () -> Bool in
                            guard let self else { return true }
                            guard attempt == readAttempts || self.libraryDataRevision == revision else { return false }
                            pace.show(in: self) {
                                self.publishIncrementalScanBatch(songs, refreshedStats: stats, isFirstPlayableBatch: isFirst)
                            }
                            return true
                        }
                        if isShown { break }
                    }
                }

                func flushBatch(forceUIPublish: Bool = false) async throws {
                    do {
                        try await saveBatch()
                    } catch {
                        // The scan ends here. Songs that are in the library and wait for their turn are shown all the same.
                        await publishPendingUITracks(force: true)
                        throw error
                    }
                    await publishPendingUITracks(force: forceUIPublish)
                }

                func saveBatch() async throws {
                    if !pendingMoves.isEmpty {
                        let moves = pendingMoves
                        let transaction = TagEditTransaction(
                            id: moveTransactionID,
                            operationName: String(localized: "Organize by Pattern (\(pendingMoveSnapshots.count))"),
                            snapshots: pendingMoveSnapshots,
                            fileMoves: moves,
                            writePolicyAtCommit: policy,
                            modifiedFilesOnDisk: true
                        )
                        pendingMoves.removeAll()
                        pendingMoveSnapshots.removeAll()
                        moveTransactionID = UUID()
                        do {
                            try await db.saveTagTransaction(transaction)
                        } catch {
                            // Without an undo record the files go back to where they were.
                            _ = try? FileOrganizer.undoMoves(moves, policy: policy)
                            throw error
                        }
                        movedFiles = true
                    }
                    if !pendingBatch.isEmpty {
                        let batch = pendingBatch
                        pendingBatch.removeAll(keepingCapacity: true)
                        let saved = try await db.upsertScannedTracks(batch, leavingOutRefused: true)
                        if saved.count < batch.count { refusedRowIDs.formUnion(Set(batch.map(\.id)).subtracting(saved.map(\.id))) }
                        if spotlightEnabled {
                            try? await spotlight.indexTracks(saved)
                        }
                        importedCount += saved.count
                        pendingUIPublishTracks.append(contentsOf: saved)
                        lastSaveTime = CFAbsoluteTimeGetCurrent()
                    }
                }

                func flushIfBatchThresholdReached() async throws {
                    let threshold = hasPublishedFirstBatch ? subsequentBatchSize : firstBatchSize
                    if pendingBatch.count >= threshold {
                        try await flushBatch(forceUIPublish: !hasPublishedFirstBatch)
                    } else if hasPublishedFirstBatch, throttleSeconds > 0 {
                        // Saving never waits for the window: only showing does.
                        if !pendingBatch.isEmpty, CFAbsoluteTimeGetCurrent() - lastSaveTime >= throttleSeconds {
                            try await flushBatch()
                        } else {
                            await publishPendingUITracks(force: false)
                        }
                    }
                }

                // Pass 1: Index CUE sheets first (single-file AND multi-file CUE sheets via referencedAudioFiles)
                var cueBackingAudioKeys = Set<String>()
                var separateTrackFileKeys = Set<String>()
                let cueURLs = urls.filter { $0.pathExtension.lowercased() == "cue" }
                let audioURLs = urls.filter { $0.pathExtension.lowercased() != "cue" }

                for (cueIdx, cueURL) in cueURLs.enumerated() {
                    if work.stopRequested {
                        stopped = true
                        break
                    }
                    filesRead = cueIdx + 1
                    work.set(done: filesRead)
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
                    let resolvedAudioURLs = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: cueURL)
                    guard !resolvedAudioURLs.isEmpty else { continue }
                    let audioKeys = resolvedAudioURLs.map { CanonicalPath.key($0.path) }
                    if CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: resolvedAudioURLs) {
                        separateTrackFileKeys.formUnion(audioKeys)
                        continue
                    }

                    var latestDiskMod = Self.fileAttributes(at: cueURL)?.dateModified ?? .distantPast
                    var sizeByKey: [String: Int64] = [:]
                    for audioURL in resolvedAudioURLs {
                        let key = CanonicalPath.key(audioURL.path)
                        if let attrs = Self.fileAttributes(at: audioURL) {
                            sizeByKey[key] = attrs.fileSize
                            if attrs.dateModified > latestDiskMod {
                                latestDiskMod = attrs.dateModified
                            }
                        }
                    }

                    let audioFingerprints = audioKeys.flatMap { manifestByKey[$0] ?? [] }
                    let existingFingerprints = audioFingerprints.filter { $0.cueSheetPath != nil }
                    // The album was imported as one track before its sheet was added.
                    let wholeFileFingerprints = audioFingerprints.filter { $0.cueSheetPath == nil }

                    let isUnchanged = !existingFingerprints.isEmpty
                        && existingFingerprints.count >= sheet.tracks.count
                        && existingFingerprints.allSatisfy { fp in
                            guard let expectedSize = sizeByKey[CanonicalPath.key(fp.filePath)] else { return false }
                            return fp.fileSize == expectedSize
                                && abs(fp.dateModified.timeIntervalSince(latestDiskMod)) < 1.0
                                && !fp.hasLegacyMetadataGuard
                        }

                    if isUnchanged {
                        cueBackingAudioKeys.formUnion(audioKeys)
                        foundCanonicalPaths.formUnion(audioKeys)
                        for whole in wholeFileFingerprints {
                            let key = CanonicalPath.key(whole.filePath)
                            replacedRows[whole.id] = existingFingerprints.first(where: { CanonicalPath.key($0.filePath) == key })?.id
                        }
                        let offlineIDs = existingFingerprints.filter { $0.isOffline || $0.sourceID == nil }.map(\.id)
                        // Counted when they are saved.
                        var returnedCount = 0
                        if !offlineIDs.isEmpty, let fetched = try? await db.fetchTracks(ids: offlineIDs) {
                            returnedCount = fetched.count
                            for var existing in fetched {
                                existing.isOffline = false
                                if existing.sourceID == nil { existing.sourceID = source.id }
                                pendingBatch.append(existing)
                                try await flushIfBatchThresholdReached()
                            }
                        }
                        skippedUnchangedCount += existingFingerprints.count - returnedCount
                        try await flushIfBatchThresholdReached()
                        continue
                    }

                    let expandTarget = resolvedAudioURLs.count > 1 ? cueDir : resolvedAudioURLs[0]
                    // If the sheet cannot be used, its audio files are imported as normal files in pass 2.
                    if let cueTracks = try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: expandTarget, sourceID: source.id) {
                        cueBackingAudioKeys.formUnion(audioKeys)
                        foundCanonicalPaths.formUnion(audioKeys)
                        var existingTracksByKey: [String: [Track]] = [:]
                        for audioURL in resolvedAudioURLs {
                            let key = CanonicalPath.key(audioURL.path)
                            existingTracksByKey[key] = await libraryRows(at: audioURL, key: key).filter { mergedRows[$0.id] == nil }
                        }
                        var listedRowIDs = Set<UUID>()
                        for var ct in cueTracks {
                            ct.dateModified = latestDiskMod
                            let ctKey = CanonicalPath.key(ct.filePath)
                            foundCanonicalPaths.insert(ctKey)
                            let existingRows = existingTracksByKey[ctKey] ?? []
                            var existing = existingRows.first(where: {
                                $0.cueSheetPath != nil && $0.cueTrackNumber == ct.cueTrackNumber &&
                                ($0.cueSheetPath == ct.cueSheetPath || $0.cueStartSeconds == ct.cueStartSeconds)
                            })
                            if existing == nil {
                                existing = await movedRow(
                                    to: URL(fileURLWithPath: ct.filePath), song: ct, size: sizeByKey[ctKey], modified: latestDiskMod
                                )
                            }
                            if existing == nil, wasRemovedFromLibrary(ct.filePath), wasRemovedFromLibrary(cueURL.path) { continue }
                            if let existing {
                                Self.preserveDBMetadata(from: existing, into: &ct, readOnlyMode: policy == .neverModifyFiles)
                                listedRowIDs.insert(existing.id)
                            }
                            // The first track of the file takes over the statistics and playlist places of the whole-file row.
                            for whole in existingRows where whole.cueSheetPath == nil && replacedRows[whole.id] == nil {
                                if existing == nil { Self.copyPlayStats(from: whole, into: &ct) }
                                replacedRows[whole.id] = ct.id
                            }
                            pendingBatch.append(ct)
                            try await flushIfBatchThresholdReached()
                        }
                        let sheetKey = CanonicalPath.key(cueURL.path)
                        for row in existingTracksByKey.values.joined() where !row.isOffline && !listedRowIDs.contains(row.id) {
                            if let path = row.cueSheetPath, CanonicalPath.key(path) == sheetKey {
                                unlistedCueRowIDs.insert(row.id)
                            }
                        }
                    }
                }

                // Pass 2: Standalone audio files (manifest O(1) unchanged skips + progressive streaming batches)
                for (idx, url) in audioURLs.enumerated() {
                    if disconnectedMidScan || stopped { break }
                    if work.stopRequested {
                        stopped = true
                        break
                    }
                    if idx % 25 == 0, !FolderWatcher.isSourceOnline(source) {
                        disconnectedMidScan = true
                        break
                    }
                    filesRead = cueURLs.count + idx + 1
                    work.set(done: filesRead)
                    let stdURL = url.standardizedFileURL
                    let pathKey = CanonicalPath.key(stdURL.path)
                    if cueBackingAudioKeys.contains(pathKey) {
                        continue
                    }

                    let existingFPs = manifestByKey[pathKey] ?? []
                    var hasCueRows = existingFPs.contains(where: { $0.cueSheetPath != nil })
                    if hasCueRows, !existingFPs.contains(where: { $0.cueSheetPath.map(fm.fileExists(atPath:)) == true }) {
                        // The sheet was deleted, so the file is one whole song again.
                        unlistedCueRowIDs.formUnion(existingFPs.filter { $0.cueSheetPath != nil && !$0.isOffline }.map(\.id))
                        hasCueRows = false
                    }
                    if hasCueRows && !separateTrackFileKeys.contains(pathKey) {
                        foundCanonicalPaths.insert(pathKey)
                        for fp in existingFPs where fp.isOffline && fp.cueSheetPath.map(fm.fileExists(atPath:)) == true {
                            backAgain[fp.id] = fp.filePath
                        }
                        continue
                    }

                    if !hasCueRows,
                       let fp = existingFPs.first(where: { $0.cueSheetPath == nil && $0.filePath == stdURL.path }),
                       !fp.hasLegacyMetadataGuard,
                       // Version 1.0 could not read these files right.
                       !fp.hasNoLength, !MisreadTagText(fp.unusualText).isFound,
                       let attrs = Self.fileAttributes(at: stdURL),
                       fp.fileSize == attrs.fileSize,
                       abs(fp.dateModified.timeIntervalSince(attrs.dateModified)) < 1.0 {
                        foundCanonicalPaths.insert(pathKey)
                        if fp.isOffline || fp.sourceID == nil,
                           var existing = try? await db.fetchTrack(id: fp.id) {
                            existing.isOffline = false
                            if existing.sourceID == nil { existing.sourceID = source.id }
                            // Counted when it is saved.
                            pendingBatch.append(existing)
                        } else {
                            skippedUnchangedCount += 1
                        }
                        // New songs from before wait for their turn, and thousands of unchanged ones may follow.
                        try await flushIfBatchThresholdReached()
                        continue
                    }

                    if let (track, artworks) = try? MetadataIO.readTrack(at: stdURL, sourceID: source.id) {
                        var t = track
                        if let minBitrate = source.filter.minBitrateKbps, minBitrate > 0, !t.isLossless, t.bitrateKbps > 0, t.bitrateKbps < minBitrate {
                            continue
                        }
                        let previousRows = await libraryRows(at: stdURL, key: pathKey).filter { mergedRows[$0.id] == nil }
                        // Rows a sheet once made for this separate track file become the file's own row.
                        var existingTrack = previousRows.first(where: { $0.cueSheetPath == nil })
                            ?? (separateTrackFileKeys.contains(pathKey) ? previousRows.first : nil)
                        // The first scan after the update from version 1.0 reads known songs once more. Only new and changed files
                        // are put in order: these stay where the user left them.
                        func isKnownFile() -> Bool {
                            guard let attrs = Self.fileAttributes(at: stdURL) else { return false }
                            return existingFPs.contains {
                                guard $0.fileSize == attrs.fileSize, Self.isSameFile($0.filePath, as: stdURL) else { return false }
                                // Version 1.0 knew separate files with a sheet beside them only as songs of that sheet, with its date.
                                return $0.cueSheetPath == nil ? abs($0.dateModified.timeIntervalSince(attrs.dateModified)) < 1.0
                                    : separateTrackFileKeys.contains(pathKey)
                            }
                        }
                        var executedMove: FileMoveRecord?
                        // The lyrics file went along with its song, and goes back with it.
                        var movedLyrics: [FileMoveRecord] = []
                        if source.managementMode == .managed &&
                           !source.managedPattern.isEmpty &&
                           policy != .neverModifyFiles, newSince == nil, !isKnownFile() {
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
                                    policy: policy,
                                    preserveAlbumSidecars: false
                                ),
                                   let done = executed.first {
                                    executedMove = done
                                    movedLyrics = Array(executed.dropFirst())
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
                        if existingTrack == nil, executedMove != nil {
                            existingTrack = ((try? await db.fetchTracks(filePath: t.filePath)) ?? [])
                                .first(where: { $0.cueSheetPath == nil })
                        }
                        if existingTrack == nil {
                            let nowAt = URL(fileURLWithPath: t.filePath)
                            let attrs = Self.fileAttributes(at: nowAt)
                            existingTrack = await movedRow(
                                to: nowAt, song: t, size: attrs?.fileSize, modified: attrs?.dateModified
                            )
                        }
                        if existingTrack == nil, previousRows.isEmpty, wasRemovedFromLibrary(t.filePath) { continue }
                        if let existing = existingTrack {
                            let isUnchanged = Self.isUnchangedFile(t, since: existing)
                            Self.preserveDBMetadata(from: existing, into: &t, readOnlyMode: policy == .neverModifyFiles)
                            // Imported from another player and read here for the first time, or the same file in a new place.
                            if existing.fileSize == 0 || existing.sourceID == nil || isUnchanged {
                                AppleMusicIncrementalImporter.fillEmptyTags(of: &t, from: existing)
                            }
                        }
                        if separateTrackFileKeys.contains(pathKey) {
                            for row in previousRows where row.cueSheetPath != nil && row.id != t.id {
                                replacedRows[row.id] = t.id
                            }
                        }
                        if let executedMove {
                            var trackBeforeMove = existingTrack ?? t
                            trackBeforeMove.filePath = executedMove.sourcePath
                            pendingMoveSnapshots.append(TagSnapshot(
                                transactionID: moveTransactionID,
                                trackID: t.id,
                                filePath: executedMove.sourcePath,
                                operationName: String(localized: "Organize by Pattern"),
                                previousTrack: trackBeforeMove
                            ))
                            pendingMoves.append(FileMoveRecord(
                                trackID: t.id,
                                sourcePath: executedMove.sourcePath,
                                destinationPath: executedMove.destinationPath
                            ))
                            pendingMoves += movedLyrics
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
                // An import that came while this scan ran did not find the songs that were read and not saved yet.
                if try await db.countTracksOfNoSource() > 0 {
                    let ids = try await db.fetchScanManifestOfNoSource().values.joined()
                        .filter { $0.cueTrackNumber == nil && !knownWithoutFolder.contains($0.id) && MovedSongs.isGone($0.filePath) }.map(\.id)
                    if !ids.isEmpty {
                        let read = try await db.fetchTracks(ids: db.fetchScanManifest(sourceID: source.id).values.joined().map(\.id))
                        let songs = MovedSongs(read)
                        var taken = Set<Int>()
                        for row in try await db.fetchTracks(ids: ids) {
                            if let index = songs.index(of: row), taken.insert(index).inserted { mergedRows[row.id] = read[index].id }
                        }
                    }
                }
                // A row stays, with its rating and playlists, when the library refused the song that was to stand for it.
                replacedRows = replacedRows.filter { !refusedRowIDs.contains($0.value) }
                if !replacedRows.isEmpty {
                    try await db.replaceTracks(replacedRows)
                    if spotlightEnabled {
                        try? await spotlight.deleteTracks(ids: Array(replacedRows.keys))
                    }
                }
                if !mergedRows.isEmpty {
                    try await db.mergeTracks(mergedRows)
                    if spotlightEnabled { try? await spotlight.deleteTracks(ids: Array(mergedRows.keys)) }
                    pendingUIPublishTracks.append(contentsOf: try await db.fetchTracks(ids: Array(Set(mergedRows.values))))
                    await publishPendingUITracks(force: true)
                }

                // H2: Re-verify source is still online BEFORE marking missing tracks offline so a drive
                // unplugged mid-scan never erroneously marks existing tracks offline.
                let sourceStillOnline = !disconnectedMidScan && FolderWatcher.isSourceOnline(source)
                var markedOfflineCount = 0
                var missing: [Track] = []
                if sourceStillOnline, !stopped {
                    // Mark previously indexed tracks in this source whose files were removed on disk as offline
                    // Nobody knows what is in a folder that may not be read, so its songs stay as they are.
                    func isUnread(_ key: String) -> Bool {
                        unreadableKeys.contains { key.hasPrefix($0 + "/") }
                    }
                    var pathByID: [UUID: String] = [:]
                    for fp in manifestByKey.values.joined() where unlistedCueRowIDs.contains(fp.id) { pathByID[fp.id] = fp.filePath }
                    var missingIDs = Array(unlistedCueRowIDs.subtracting(replacedRows.keys))
                    if !unreadableKeys.isEmpty {
                        let unreadIDs = Set(manifest.filter { isUnread(CanonicalPath.key($0.key)) }.values.joined().map(\.id))
                        missingIDs.removeAll { unreadIDs.contains($0) }
                    }
                    // Songs that stayed when this folder was removed belong to none until their files are found here again.
                    var expected = manifest
                    if !knownWithoutFolder.isEmpty {
                        for (path, fps) in try await db.fetchScanManifestOfNoSource() where Self.path(CanonicalPath.key(path), isWithinMount: rootKey) {
                            expected[path, default: []] += fps
                        }
                    }
                    for (manifestPath, fps) in expected {
                        let key = CanonicalPath.key(manifestPath)
                        if !unreadableKeys.isEmpty, isUnread(key) { continue }
                        if foundCanonicalPaths.contains(key) { continue }
                        if fm.fileExists(atPath: manifestPath) {
                            for fp in fps where fp.isOffline && fp.cueSheetPath == nil && mergedRows[fp.id] == nil { backAgain[fp.id] = fp.filePath }
                            continue
                        }
                        for fp in fps where !fp.isOffline && replacedRows[fp.id] == nil && mergedRows[fp.id] == nil && !adoptedRowIDs.contains(fp.id) {
                            missingIDs.append(fp.id)
                            pathByID[fp.id] = fp.filePath
                        }
                    }
                    if !missingIDs.isEmpty {
                        var offset = 0
                        while offset < missingIDs.count {
                            let end = min(offset + offlineChunkSize, missingIDs.count)
                            let slice = Array(missingIDs[offset..<end])
                            // A song renamed or moved while this scan ran is somewhere else by now, and there.
                            if let fetched = try? await db.fetchTracks(ids: slice).filter({ pathByID[$0.id] == $0.filePath }), !fetched.isEmpty {
                                let markedOffline = fetched.map { tr -> Track in
                                    var copy = tr
                                    copy.isOffline = true
                                    return copy
                                }
                                try? await db.upsertScannedTracks(markedOffline)
                                markedOfflineCount += markedOffline.count
                                missing += markedOffline
                            }
                            offset = end
                        }
                    }
                    if !backAgain.isEmpty, let fetched = try? await db.fetchTracks(ids: Array(backAgain.keys)) {
                        let back = fetched.filter { $0.isOffline && backAgain[$0.id] == $0.filePath }.map { row -> Track in
                            var row = row
                            row.isOffline = false
                            return row
                        }
                        pendingUIPublishTracks.append(contentsOf: (try? await db.upsertScannedTracks(back)) ?? [])
                        await publishPendingUITracks(force: true)
                    }
                }

                return (importedCount, skippedUnchangedCount, markedOfflineCount, !sourceStillOnline, Set(replacedRows.keys).union(mergedRows.keys), movedFiles, filesRead, stopped, missing)
            }.value

            // H2: Re-check source reachability BEFORE saving `isOnline = true` or reporting "Scan Complete".
            // A server that broke off can take a minute to say so, and the window must not wait for it.
            let isStillThere = scanSummary.disconnectedMidScan ? false : await Self.isOnline(source)
            if !scanSummary.replacedTrackIDs.isEmpty {
                let stats = try? await db.fetchLibraryStats()
                applyDeletedTrackIDs(scanSummary.replacedTrackIDs, refreshedStats: stats)
                self.manualPlaylists = (try? await db.fetchManualPlaylists()) ?? self.manualPlaylists
            }
            if scanSummary.movedFiles {
                self.tagTransactions = (try? await db.fetchTagTransactions(limit: 100)) ?? self.tagTransactions
            }

            // Moved to another drive on another computer, or while nobody watched: the copy came into the library first. One that
            // was there at the last scan already is no new place of the song, but a backup.
            if isStillThere, !scanSummary.missing.isEmpty, sources.count > 1 {
                await handOver(scanSummary.missing, toFreshCopiesIn: db, addedSince: source.lastScanDate ?? .distantPast) { self.database === db && !self.isSwitchingLibrary }
            }

            // The folder may have been changed, or removed, while the scan was running. A removed one must not come back.
            guard var updatedSource = try await database.fetchSource(id: source.id) else {
                self.sources = try await database.fetchSources()
                endScanStatus()
                await reloadTracksFromDatabase()
                return
            }

            if !isStillThere {
                // With another place by now, it is only gone from the old one.
                let songsAreOffline = !updatedSource.isOnline
                updatedSource.isOnline = updatedSource.rootPath != source.rootPath
                try await database.upsertSource(updatedSource)
                if songsAreOffline, !updatedSource.isOnline {
                    // The message that the drive is gone came first, and the last songs read were saved after it.
                    try await database.markSourceOffline(sourceID: source.id, isOffline: true)
                    await reloadTracksFromDatabase()
                }
                self.sources = try await database.fetchSources()
                self.libraryStats = try await database.fetchLibraryStats()
                endScanStatus()
                showToast(
                    String(localized: "Drive Disconnected"),
                    detail: String(localized: "Scan stopped because \(source.name) was removed. Existing tracks were preserved."),
                    isError: true
                )
                return
            }

            if !scanSummary.stopped, !mayNotBeRead { updatedSource.lastScanDate = Date() }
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
            let unreadNote = unreadableKeys.isEmpty
                ? ""
                : "\n" + String(localized: "Folders that could not be read: \(unreadableKeys.count.formatted()). Their songs stay as they were.")
            endScanStatus()
            if pendingStartingViewPickerAfterSheetDismissal && activeSheet == nil {
                pendingStartingViewPickerAfterSheetDismissal = false
                _ = presentStartingViewPickerIfNeeded()
            } else if totalScanned > 0 {
                _ = presentStartingViewPickerIfNeeded()
            }

            if scanSummary.stopped {
                sourceIDsToRescan.remove(source.id)
                stoppedSourceIDs.insert(source.id)
                showToast(
                    String(localized: "Scan Stopped"),
                    detail: String(localized: "\(scanSummary.filesRead.formatted()) of \(countText(urls.count, "file")) checked. Scan again to add the rest."),
                    durationSeconds: 6.0
                )
            } else if mayNotBeRead {
                showToast(
                    Self.unreadableFolderTitle,
                    detail: Self.unreadableFolderExplanation("“\(source.name)”"),
                    isError: true,
                    actionTitle: String(localized: "Open Privacy Settings"),
                    durationSeconds: 10.0
                ) { Self.openPrivacySettings() }
            } else if let wmaNotice = AudioFormat.macAppStoreSkippedWMAMessage(count: skippedWMACount) {
                if totalScanned > 0 {
                    showToast(
                        String(localized: "Scan Complete"),
                        detail: String(localized: "Indexed \(scanSummary.importedCount) updated (\(totalScanned) total) in \(source.name). \(wmaNotice)") + unreadNote,
                        durationSeconds: 6.0
                    )
                } else {
                    showToast(String(localized: "WMA Files Skipped"), detail: wmaNotice, durationSeconds: 6.0)
                }
            } else if totalScanned == 0, scanSummary.markedOfflineCount == 0 {
                let quotedName = "“\(source.name)”"
                showToast(
                    String(localized: "No Songs Found"),
                    detail: String(localized: "SonoKeep has not found any songs it can play in \(quotedName).") + unreadNote,
                    durationSeconds: 6.0
                )
            } else {
                showToast(
                    String(localized: "Scan Complete"),
                    detail: String(localized: "Indexed \(scanSummary.importedCount) updated (\(totalScanned) total) in \(source.name)") + unreadNote
                )
            }
            if !isSampleLibrarySource(updatedSource), !scanSummary.stopped {
                reviewPromptManager.recordRealLibraryImportCompleted(
                    nonSampleTrackCount: nonSampleTrackCount,
                    canPresentPrompt: canPresentReviewPrompt
                )
            } else {
                reviewPromptManager.updateLibraryTrackCount(nonSampleTrackCount)
            }
        } catch let error where error is CancellationError && work.stopRequested {
            // Stopped while the folder was still being listed: nothing has changed yet.
            sourceIDsToRescan.remove(source.id)
            stoppedSourceIDs.insert(source.id)
            showToast(String(localized: "Scan Stopped"), detail: String(localized: "Nothing in your library was changed."))
        } catch {
            // As above: a folder that was removed meanwhile must not come back, and one with another place stays there.
            let isStillThere = await Self.isOnline(source)
            let known = (try? await database.fetchSources()) ?? sources
            guard var current = known.first(where: { $0.id == source.id }) else {
                self.sources = known
                endScanStatus()
                await reloadTracksFromDatabase()
                return
            }
            if !isStillThere {
                current.isOnline = current.rootPath != source.rootPath
                try? await database.upsertSource(current)
                self.sources = (try? await database.fetchSources()) ?? self.sources
                if let stats = try? await database.fetchLibraryStats() {
                    self.libraryStats = stats
                }
                showToast(
                    String(localized: "Drive Disconnected"),
                    detail: String(localized: "Scan stopped because \(source.name) was removed. Existing tracks were preserved."),
                    isError: true
                )
            } else {
                showToast(String(localized: "Scan Failed"), detail: error.plainText, isError: true)
            }
        }
    }

    func publishIncrementalScanBatch(
        _ batch: [Track],
        refreshedStats: LibraryStats?,
        isFirstPlayableBatch: Bool
    ) {
        guard !batch.isEmpty else { return }
        let tracksToApply: [Track]
        if ratingsBeingSaved.isEmpty && heartsBeingSaved.isEmpty {
            tracksToApply = batch
        } else {
            tracksToApply = batch.map { stored in
                var track = stored
                track.rating = ratingsBeingSaved[track.id] ?? track.rating
                track.isLoved = heartsBeingSaved[track.id] ?? track.isLoved
                return track
            }
        }
        applyUpsertedTracks(tracksToApply, refreshedStats: refreshedStats)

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

    /// Merges a library read from another player into this one and saves it. Songs are matched in the database, because
    /// a large library is never loaded as a whole. `onProgress` hears how many songs are saved and how many there are. When it
    /// throws, nothing is saved.
    @discardableResult
    public func importLibrary(
        _ library: ITunesImportResult,
        options: AppleMusicIncrementalOptions = AppleMusicIncrementalOptions(),
        onProgress: (@Sendable (_ done: Int, _ total: Int) throws -> Void)? = nil
    ) async throws -> IncrementalImportApplyResult {
        if let primary = primaryState {
            return try await primary.importLibrary(library, options: options, onProgress: onProgress)
        }
        // Matched against this library, so it must not be saved into another one.
        guard beginWriteOperation() else { throw SonoKeepError.databaseError(String(localized: "Library switch in progress.")) }
        defer { endWriteOperation() }
        return try await mergeAndSaveImport(library, options: options, onProgress: onProgress) { database in
            let known = Array(try await database.fetchTracksByCanonicalPaths(library.tracks.map(\.filePath)).values)
            // Songs that are not where the other player has them can be anywhere in this library.
            return known.count < library.tracks.count ? try await database.fetchAllTracks() : known
        }
    }

    /// Works out what an import changes and saves it. A song that is rated or played to the end while a large library is
    /// compared would lose that again, so then the comparison is made anew.
    func mergeAndSaveImport(
        _ library: ITunesImportResult,
        options: AppleMusicIncrementalOptions,
        onProgress: (@Sendable (_ done: Int, _ total: Int) throws -> Void)? = nil,
        existingTracks: @Sendable (LibraryDatabase) async throws -> [Track]
    ) async throws -> IncrementalImportApplyResult {
        if let primary = primaryState {
            return try await primary.mergeAndSaveImport(library, options: options, onProgress: onProgress, existingTracks: existingTracks)
        }
        var attempt = 1
        while true {
            // Something is saved all the time? Then the third try counts, or the import would never end.
            let writes = attempt < 3 ? try await database.writeCount() : nil
            let known = try await existingTracks(database)
            let playlists = manualPlaylists, smart = smartPlaylists, folders = playlistFolders
            let result = await Task.detached(priority: .userInitiated) {
                AppleMusicIncrementalImporter.applyIncrementalImport(
                    importedLibrary: library,
                    existingTracks: known,
                    existingManualPlaylists: playlists,
                    existingSmartPlaylists: smart,
                    existingFolders: folders,
                    options: options
                )
            }.value
            if try await saveLibraryImport(result, ifWriteCountIs: writes, onProgress: onProgress) { return result }
            attempt += 1
        }
    }

    /// Saves the outcome of an import, all of it or nothing. An error reaches the caller, so an incomplete import is never
    /// reported as done. False when something else was saved since `writes`; then nothing is.
    private func saveLibraryImport(
        _ result: IncrementalImportApplyResult, ifWriteCountIs writes: Int?,
        onProgress: (@Sendable (_ done: Int, _ total: Int) throws -> Void)?
    ) async throws -> Bool {
        let sources = self.sources
        let changed = await Task.detached(priority: .userInitiated) {
            (result.addedTracks + result.updatedTracks).map { track in
                var track = track
                if track.sourceID == nil {
                    track.sourceID = Self.resolveMatchingSourceID(forFilePath: track.filePath, sources: sources)
                    // The scan of this folder was stopped or still runs. With the size the other player knows, the file would
                    // pass for read, and never get its cover, length and quality.
                    if track.sourceID != nil, FileManager.default.fileExists(atPath: track.filePath) { track.fileSize = 0 }
                }
                return track
            }
        }.value
        let diff = result.diff
        guard try await database.saveImport(
            tracks: changed,
            folders: diff.newFolders,
            manualPlaylists: diff.newPlaylists + diff.updatedPlaylists.map(\.resultingPlaylist),
            smartPlaylists: diff.newSmartPlaylists + diff.updatedSmartPlaylists.map(\.resultingPlaylist),
            ifWriteCountIs: writes,
            onProgress: onProgress.map { report in { try report($0, changed.count) } }
        ) else { return false }
        // A scan that runs has read songs that were not in the library for this comparison, so now they are there twice. The
        // next one makes one song of each.
        sourceIDsToRescan.formUnion(scanningSourceIDs.intersection(changed.prefix(result.addedTracks.count).compactMap(\.sourceID)))

        // Everything is saved. A list that cannot be read again does not make it a failed import.
        playlistFolders = (try? await database.fetchPlaylistFolders()) ?? playlistFolders
        manualPlaylists = (try? await database.fetchManualPlaylists()) ?? manualPlaylists
        smartPlaylists = (try? await database.fetchSmartPlaylists()) ?? smartPlaylists
        await reloadTracksFromDatabase()
        return true
    }

    @discardableResult
    public func applyAppleMusicDirectImport(
        _ preview: AppleMusicDirectImportResult,
        onProgress: (@Sendable (_ done: Int, _ total: Int) throws -> Void)? = nil
    ) async throws -> AppleMusicImportMergeSummary {
        let imported = preview.importResult
        let result = try await importLibrary(imported, onProgress: onProgress)
        return AppleMusicImportMergeSummary(
            addedNewCount: result.addedTracks.count,
            mergedExistingCount: result.matchedTrackIDs.count,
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

    nonisolated static func fileAttributes(at url: URL) -> (fileSize: Int64, dateModified: Date)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize,
              let mod = values.contentModificationDate else {
            return nil
        }
        return (Int64(size), mod)
    }

    /// Songs whose file is exactly as the library last read it. Any other file may hold edits from another app that the
    /// next scan still has to pick up.
    nonisolated static func unchangedSinceLastScan(_ rows: [Track]) -> Set<UUID> {
        Set(rows.filter { row in
            guard let attrs = fileAttributes(at: URL(fileURLWithPath: row.filePath)) else { return false }
            return attrs.fileSize == row.fileSize && abs(attrs.dateModified.timeIntervalSince(row.dateModified)) < 1
        }.map(\.id))
    }

    nonisolated static func fileStamps(of tracks: [Track]) -> [UUID: (fileSize: Int64, dateModified: Date)] {
        var stamps: [UUID: (fileSize: Int64, dateModified: Date)] = [:]
        for track in tracks { stamps[track.id] = fileAttributes(at: URL(fileURLWithPath: track.filePath)) }
        return stamps
    }

    /// `false` only when `oldPath` still leads to another file, as on a case-sensitive volume that holds
    /// both "Song.mp3" and "song.mp3".
    nonisolated static func isSameFile(_ oldPath: String, as url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let old = (try? URL(fileURLWithPath: oldPath).resourceValues(forKeys: keys))?.fileResourceIdentifier,
              let new = (try? url.resourceValues(forKeys: keys))?.fileResourceIdentifier else { return true }
        return old.isEqual(new)
    }

    /// Whether two paths lead to one folder, links followed. False when one of them cannot be reached.
    nonisolated static func isSameFolder(_ one: String, _ other: String) -> Bool {
        var first = stat(), second = stat()
        return stat(one, &first) == 0 && stat(other, &second) == 0 && first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// False while the drive or a folder on the way may only be out of reach: then nobody knows whether the file is gone.
    nonisolated static func isGone(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }

    /// Whether a music folder is there. A sleeping drive or a server that is gone answers after seconds, so never on the main thread.
    nonisolated static func isOnline(_ source: LibrarySource) async -> Bool {
        await Task.detached(priority: .userInitiated) { FolderWatcher.isSourceOnline(source) }.value
    }

    /// The music folders whose files can be looked for right now.
    nonisolated static func reachableSources(_ sources: [LibrarySource]) -> Set<UUID> {
        Set(sources.filter {
            FolderWatcher.isSourceOnline($0) && (try? FileManager.default.contentsOfDirectory(atPath: $0.rootPath)) != nil
        }.map(\.id))
    }

    /// Whether a file missing at `path` is really gone, and not only on a drive that is away.
    nonisolated static func isReachable(_ path: String, sourceID: UUID?, reachable: Set<UUID>) -> Bool {
        if let sourceID { return reachable.contains(sourceID) }
        let parts = path.split(separator: "/", maxSplits: 2)
        return parts.count < 2 || parts[0] != "Volumes" || FileManager.default.fileExists(atPath: "/Volumes/\(parts[1])")
    }

    /// Whether the file `read` was made from is the one its row knows, so that no other program took a name out of it.
    nonisolated static func isUnchangedFile(_ read: Track, since row: Track) -> Bool {
        row.fileSize > 0 && row.fileSize == read.fileSize && abs(row.dateModified.timeIntervalSince(read.dateModified)) < 1
    }

    /// The row of `song`, which was just found at `url`, among rows of the same size and time whose files are gone.
    nonisolated static func rowOfMovedSong(_ song: Track, nowAt url: URL, among rows: [Track]) -> Track? {
        // Several files can match, such as silent tracks written in the same second.
        let sameName = rows.filter { ($0.filePath as NSString).lastPathComponent == url.lastPathComponent }
        var matches = (sameName.isEmpty ? rows : sameName).filter {
            $0.format == song.format && $0.cueTrackNumber == song.cueTrackNumber && abs($0.durationSeconds - song.durationSeconds) < 0.5
        }
        if matches.count > 1 {
            matches = matches.filter { $0.title == song.title && $0.trackNumber == song.trackNumber }
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// Whether the file at `url`, although as large and as old, is certainly not the one of `row` under a new name. It had its name
    /// before the row came into the library, and so nobody renamed it since. In doubt it is not certain, and the row is kept.
    nonisolated static func isCertainlyAnother(
        _ song: Track, than row: Track, nowAt url: URL, in source: LibrarySource, clockDoubt: TimeInterval
    ) -> Bool {
        // A title edited only in the library says nothing about the file. Without a volume the row was never read from a file here.
        guard !source.isNetwork, song.cueTrackNumber == nil, row.cueTrackNumber == nil,
              song.title != row.title, !row.userEditedFields.contains(TrackMetadataField.title.rawValue),
              let volume = row.volumeUUID, volume == song.volumeUUID,
              // With the same name it can be in a folder that was renamed, and a file does not notice that.
              CanonicalPath.key((row.filePath as NSString).lastPathComponent) != CanonicalPath.key(url.lastPathComponent),
              // A clock that was wrong.
              row.dateAdded <= Date(), !FolderWatcher.isChanged(url.path, after: Date()),
              FolderWatcher.isChanged(url.path, after: song.dateModified.addingTimeInterval(-1)) else { return false }
        return FolderWatcher.hadItsName(url.path, in: source, at: row.dateAdded.addingTimeInterval(-clockDoubt))
    }

    /// Rows that stand for the same song of the same file (superfluous ID → remaining ID).
    nonisolated static func rowsOfSameSongs(_ rows: [TrackScanFingerprint]) -> [UUID: UUID] {
        var result: [UUID: UUID] = [:]
        // The row that is there and fits the file comes first.
        let ranked = rows.map { row -> (row: TrackScanFingerprint, rank: Int) in
            let file = fileAttributes(at: URL(fileURLWithPath: row.filePath))
            let fits = file?.fileSize == row.fileSize && abs((file?.dateModified ?? .distantPast).timeIntervalSince(row.dateModified)) < 1
            return (row, (row.isOffline ? 2 : 0) + (fits ? 0 : 1))
        }.sorted { ($0.rank, $0.row.id.uuidString) < ($1.rank, $1.row.id.uuidString) }.map(\.row)
        for (index, row) in ranked.enumerated() {
            let kept = ranked[..<index].first {
                result[$0.id] == nil && $0.cueTrackNumber == row.cueTrackNumber && $0.cueSheetPath == row.cueSheetPath
                    && ($0.filePath == row.filePath
                        || (FileManager.default.fileExists(atPath: row.filePath) && FileManager.default.fileExists(atPath: $0.filePath)
                            && isSameFile($0.filePath, as: URL(fileURLWithPath: row.filePath))))
            }
            if let kept { result[row.id] = kept.id }
        }
        return result
    }

    /// Carries what the user did with the row over to another row for the same audio, but no tags.
    nonisolated static func copyPlayStats(from existing: Track, into target: inout Track) {
        target.dateAdded = existing.dateAdded
        target.playCount = max(existing.playCount, target.playCount)
        target.skipCount = existing.skipCount
        target.lastPlayed = existing.lastPlayed
        target.rating = existing.rating > 0 ? existing.rating : target.rating
        target.ratingUpdatedAt = existing.ratingUpdatedAt
        target.isLoved = existing.isLoved
        target.lovedUpdatedAt = existing.lovedUpdatedAt
    }

    private nonisolated static func sizeAndTimeKey(_ size: Int64, _ modified: Date, cueTrack: Int?) -> String {
        "\(size)|\(Int64(clamped: modified.timeIntervalSince1970.rounded()))|\(cueTrack ?? 0)"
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
        // A rating the user cleared has a change date and must not come back from the file.
        target.rating = existing.rating > 0 || existing.ratingUpdatedAt != nil ? existing.rating : target.rating
        target.lastPlayed = existing.lastPlayed
        target.isLoved = existing.isLoved
        // Sync compares these to decide which device's change is newer.
        target.ratingUpdatedAt = existing.ratingUpdatedAt
        target.lovedUpdatedAt = existing.lovedUpdatedAt
        target.tagsUpdatedAt = existing.tagsUpdatedAt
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
        target.copyUserEdits(from: existing)

        // 4. Upgraded pre-v5 library protection: when we cannot distinguish Build 4 user edits
        // from previously scanned tags, never throw away non-empty DB tag values or a non-empty DB cover
        // that differ from disk (empty DB fields and technical audio properties still update from disk).
        // H1: If disk tags + cover already match the DB row (`!anyLegacyDivergence`), automatically clear
        // `hasLegacyMetadataGuard = false` so untouched tracks immediately return to normal disk-sync.
        if existing.hasLegacyMetadataGuard {
            var anyLegacyDivergence = false
            // Text that version 1.0 read with the wrong encoding is no edit.
            let misread = MisreadTagText([existing.title, existing.album] + existing.artists + existing.albumArtists + existing.genres)
            if !existing.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && existing.title != target.title
                && !misread.includes(existing.title) {
                target.title = existing.title
                anyLegacyDivergence = true
            }
            if !existing.artists.isEmpty && existing.artists != target.artists && !existing.artists.contains(where: misread.includes) {
                target.artists = existing.artists
                anyLegacyDivergence = true
            }
            if !existing.albumArtists.isEmpty && existing.albumArtists != target.albumArtists && !existing.albumArtists.contains(where: misread.includes) {
                target.albumArtists = existing.albumArtists
                anyLegacyDivergence = true
            }
            if !existing.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && existing.album != target.album
                && !misread.includes(existing.album) {
                target.album = existing.album
                anyLegacyDivergence = true
            }
            if !existing.genres.isEmpty && existing.genres != target.genres && !existing.genres.contains(where: misread.includes) {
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

    /// The CUE sheet beside `audioURL` that turns it into virtual tracks. `nil` when no sheet lists the file,
    /// when the sheet cannot be used, or when it only lists separate track files.
    private nonisolated static func cueSheetExpanding(_ audioURL: URL) -> URL? {
        let dir = audioURL.deletingLastPathComponent()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let targetKey = CanonicalPath.key(audioURL.path)
        for entry in entries where entry.pathExtension.lowercased() == "cue" {
            guard let sheet = try? CueSheetEngine.parse(url: entry) else { continue }
            let audioFiles = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: entry)
            guard audioFiles.contains(where: { CanonicalPath.key($0.path) == targetKey }),
                  !CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: audioFiles) else { continue }
            let expandTarget = audioFiles.count > 1 ? dir : audioFiles[0]
            if (try? CueSheetEngine.expandToVirtualTracks(sheet, audioURL: expandTarget)) != nil {
                return entry
            }
        }
        return nil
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
        let known = sources
        let hook = onDriveAskedForTesting
        Task { [weak self] in
            // A sleeping disk or a server that does not answer takes seconds, and the window must not stand still for them.
            let answered = await Task.detached(priority: .userInitiated) {
                Set(known.filter {
                    hook?($0.id)
                    return FolderWatcher.isSourceOnline($0)
                }.map(\.id))
            }.value
            // A drive can be connected while another one was still being asked, so what seemed to be gone is asked again.
            let asks = known.filter { !answered.contains($0.id) }.map { source in
                (source.id, Task.detached(priority: .userInitiated) { FolderWatcher.isSourceOnline(source) })
            }
            var online = answered
            for (id, ask) in asks where await ask.value { online.insert(id) }
            // Called near the end of a library switch, which must be over first.
            while self?.isSwitchingLibrary == true { try? await Task.sleep(for: .milliseconds(20)) }
            guard let self, self.activeLibraryGeneration == watchGeneration, self.database === watchDB else { return }
            var changed: [(id: UUID, online: Bool)] = []
            // The folders as they are now: one may have been removed or changed meanwhile.
            for source in self.sources {
                guard let before = known.first(where: { $0.id == source.id }) else { continue }
                let isOnline = online.contains(source.id)
                // Connected or taken away meanwhile: that message is newer than the answer.
                if isOnline != source.isOnline, source.isOnline == before.isOnline {
                    changed.append((id: source.id, online: isOnline))
                }
                // One that waits for its first scan is watched after that, see `readAddedSource`.
                if isOnline && source.watchEnabled && self.filesListedByScan[source.id] == nil {
                    try? self.folderWatcher.startWatching(source: source)
                }
            }
            if !changed.isEmpty {
                await self.showDrivesAsFound(changed, generation: watchGeneration, database: watchDB)
            }
            // A first scan that Quit or a crash ended goes on where it was. The watcher only tells about new changes.
            let isScannedAlready = Set(changed.filter(\.online).map(\.id))
            let unfinished = self.sources.filter {
                $0.lastScanDate == nil && online.contains($0.id) && !isScannedAlready.contains($0.id)
                    && !self.sourceIDsScannedSinceStart.contains($0.id)
            }
            for source in unfinished {
                guard !self.isSwitchingLibrary, self.activeLibraryGeneration == watchGeneration, self.database === watchDB else { return }
                guard let current = self.sources.first(where: { $0.id == source.id }) else { continue }
                await self.scanSource(current)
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

    private nonisolated static func lastChange(ofLibraryAt url: URL) -> Date? {
        // What was written last can still be in the file beside it.
        let files = [url.path, url.path + "-wal"]
        return files.compactMap { path -> Date? in
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            return attributes?[.modificationDate] as? Date
        }.max()
    }

    /// The watcher only tells about what happens from now on. What came into a folder or went from it while SonoKeep was closed
    /// is looked for once, some seconds after the start. The look changes nothing: it only says which folders are to be scanned.
    private func lookForNewFilesLater(generation: UInt64) {
        guard let usedUntil = libraryUsedUntil else { return }
        libraryUsedUntil = nil
        let library = database, startedAt = Date(), pause = pauseBeforeLookingForNewFiles
        Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: pause)
            for id in self?.sources.map(\.id) ?? [] {
                guard let source = self?.sourceToLookThrough(id, generation: generation, library: library) else { continue }
                let hasChanged = await Task.detached(priority: .utility) {
                    await Self.hasChanged(source, between: usedUntil, and: startedAt, in: library)
                }.value
                guard hasChanged, let self,
                      let current = self.sourceToLookThrough(id, generation: generation, library: library) else { continue }
                await self.scanSource(
                    current, isMacAppStore: AppDistribution.isMacAppStore, streamingConfig: .standard, newSince: usedUntil
                )
            }
        }
    }

    /// Not a folder that is away, not watched or was scanned already, and not one on a server, where looking can take minutes.
    private func sourceToLookThrough(_ id: UUID, generation: UInt64, library: LibraryDatabase) -> LibrarySource? {
        guard !isSwitchingLibrary, activeLibraryGeneration == generation, database === library,
              let source = sources.first(where: { $0.id == id }),
              source.isOnline, source.watchEnabled, !source.isNetwork, source.lastScanDate != nil,
              !sourceIDsScannedSinceStart.contains(id), !scanningSourceIDs.contains(id),
              !isSampleLibrarySource(source) else { return nil }
        return source
    }

    /// Whether files came into the folder between the two dates, or the file of a song is gone.
    nonisolated static func hasChanged(
        _ source: LibrarySource, between usedUntil: Date, and startedAt: Date, in library: LibraryDatabase
    ) async -> Bool {
        guard FolderWatcher.isSourceOnline(source) else { return false }
        var unknown = FolderWatcher.snapshotSource(source)
        let files = Set(unknown.keys)
        var last: Int64? = 0
        while let rowID = last {
            guard let part = try? await library.fetchPathsOfSongsThere(sourceID: source.id, after: rowID) else { return false }
            for path in part.paths {
                if files.contains(path) {
                    unknown[path] = nil
                } else if isGone(path) {
                    // Not when the drive was pulled meanwhile. Then nothing is deleted.
                    return FolderWatcher.isSourceOnline(source)
                }
            }
            last = part.last
        }
        // What has come since the start, the watcher tells about.
        return unknown.keys.contains {
            FolderWatcher.hasArrived($0, in: source, after: usedUntil) && !FolderWatcher.hasArrived($0, in: source, after: startedAt)
        }
    }

    /// A drive was connected or taken away while SonoKeep was closed, so no mount event told about it.
    private func showDrivesAsFound(
        _ changed: [(id: UUID, online: Bool)], generation: UInt64, database db: LibraryDatabase
    ) async {
        func isStillBoundLibrary() -> Bool {
            !isSwitchingLibrary && activeLibraryGeneration == generation && database === db
        }
        guard isStillBoundLibrary(), beginWriteOperation() else { return }
        defer { endWriteOperation() }
        for source in changed {
            try? await db.markSourceOffline(sourceID: source.id, isOffline: !source.online)
            guard isStillBoundLibrary() else { return }
        }
        let found = (try? await db.fetchSources()) ?? sources
        guard isStillBoundLibrary() else { return }
        sources = found
        await reloadTracksFromDatabase()
        // Songs may have been added, changed or deleted while the drive was used elsewhere.
        let back = Set(changed.filter(\.online).map(\.id))
        let toScan = found.filter { back.contains($0.id) && $0.watchEnabled }.map(\.id)
        guard !toScan.isEmpty else { return }
        Task { [weak self] in
            for id in toScan {
                guard let self, self.activeLibraryGeneration == generation, self.database === db else { return }
                // As the folder is set up now: it may have been changed while the one before it was read.
                guard let source = self.sources.first(where: { $0.id == id }), source.watchEnabled else { continue }
                await self.scanSource(source)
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
        // Albums are being filed from the Inbox. Their songs are saved after the last file: until then a file that has arrived
        // looks like a new song, and it would be in the library twice.
        while songFilingsRunning > 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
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
                    guard let sheet = try? CueSheetEngine.parse(url: stdURL) else { return nil }
                    let cueDir = stdURL.deletingLastPathComponent()
                    let resolvedAudioURLs = CueSheetEngine.existingAudioFiles(in: sheet, sheetURL: stdURL)
                    guard !resolvedAudioURLs.isEmpty,
                          !CueSheetEngine.listsSeparateTrackFiles(sheet, audioFiles: resolvedAudioURLs) else { return nil }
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
                var wholeFileRows: [Track] = []
                for audioPath in parsedCue.audioPaths {
                    guard isStillBoundLibrary() else { return }
                    let key = CanonicalPath.key(audioPath)
                    let existingAtPath = (try? await db.fetchTracks(canonicalFilePath: audioPath)) ?? []
                    existingByKey[key] = existingAtPath.filter { $0.cueSheetPath != nil }
                    allExistingCue.append(contentsOf: existingAtPath.filter { $0.cueSheetPath != nil })
                    wholeFileRows.append(contentsOf: existingAtPath.filter { $0.cueSheetPath == nil })
                }
                guard isStillBoundLibrary() else { return }

                if !allExistingCue.isEmpty,
                   wholeFileRows.isEmpty,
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
                // The album was imported as one track before its sheet was added.
                var replacedRows: [UUID: UUID] = [:]
                for var ct in parsedCue.cueTracks {
                    ct.dateModified = parsedCue.latestDiskMod
                    let ctKey = CanonicalPath.key(ct.filePath)
                    let existingCueTracks = existingByKey[ctKey] ?? []
                    var existing = existingCueTracks.first(where: {
                        $0.cueTrackNumber == ct.cueTrackNumber &&
                        ($0.cueSheetPath == ct.cueSheetPath || $0.cueStartSeconds == ct.cueStartSeconds)
                    })
                    if existing == nil {
                        // The album was renamed or moved by another computer, which only shows as new files.
                        existing = await rowOfSongMovedTo(
                            URL(fileURLWithPath: ct.filePath), song: ct, size: parsedCue.sizeByKey[ctKey],
                            modified: parsedCue.latestDiskMod, database: db
                        )
                    }
                    if let existing {
                        Self.preserveDBMetadata(from: existing, into: &ct, readOnlyMode: readOnlyMode)
                    }
                    for whole in wholeFileRows where replacedRows[whole.id] == nil && CanonicalPath.key(whole.filePath) == ctKey {
                        if existing == nil { Self.copyPlayStats(from: whole, into: &ct) }
                        replacedRows[whole.id] = ct.id
                    }
                    toSave.append(ct)
                }
                guard !toSave.isEmpty, isStillBoundLibrary() else { return }
                do {
                    toSave = try await db.upsertScannedTracks(toSave)
                    try await db.replaceTracks(replacedRows)
                } catch {
                    return
                }
                guard isStillBoundLibrary() else { return }
                if spotlightEnabled {
                    try? await spotlight.indexTracks(toSave)
                    if !replacedRows.isEmpty {
                        try? await spotlight.deleteTracks(ids: Array(replacedRows.keys))
                    }
                }
                guard isStillBoundLibrary() else { return }
                let stats = try? await db.fetchLibraryStats()
                guard isStillBoundLibrary() else { return }
                applyUpsertedTracks(toSave, refreshedStats: stats)
                if !replacedRows.isEmpty {
                    let playlists = try? await db.fetchManualPlaylists()
                    guard isStillBoundLibrary() else { return }
                    applyDeletedTrackIDs(Set(replacedRows.keys), refreshedStats: stats)
                    self.manualPlaylists = playlists ?? self.manualPlaylists
                }
                return
            }

            // An album image can arrive after its sheet, so its virtual tracks come from the sheet at that point.
            let backingSheetURL = await Task.detached(priority: .utility) { Self.cueSheetExpanding(stdURL) }.value
            if let backingSheetURL {
                await handleFileWatchEvent(
                    .modified(url: backingSheetURL, sourceID: sourceID),
                    expectedGeneration: startGen,
                    targetDatabase: db
                )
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

            let existingAtPath = ((try? await db.fetchTracks(canonicalFilePath: stdURL.path)) ?? [])
                .filter { $0.filePath == stdURL.path || Self.isSameFile($0.filePath, as: stdURL) }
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
                if existing.isOffline || existing.filePath != stdURL.path {
                    var restored = existing
                    restored.isOffline = false
                    restored.filePath = stdURL.path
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
            var existingTrack = existingAtPath.first(where: { $0.cueSheetPath == nil })
            if existingTrack == nil {
                // Moved here from another music folder: two folders are watched apart, so no event says so.
                existingTrack = await rowOfSongMovedTo(stdURL, song: t, size: parsedAudio.fileSize, modified: parsedAudio.dateModified, database: db)
                guard isStillBoundLibrary() else { return }
            }
            if let existing = existingTrack {
                let isUnchanged = Self.isUnchangedFile(t, since: existing)
                Self.preserveDBMetadata(from: existing, into: &t, readOnlyMode: readOnlyMode)
                if isUnchanged { AppleMusicIncrementalImporter.fillEmptyTags(of: &t, from: existing) }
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
                t = try await db.upsertScannedTracks([t]).first ?? t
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
            if let source = sources.first(where: { $0.id == sourceID }), await Self.isOnline(source) {
                guard isStillBoundLibrary(), beginWriteOperation() else { return }
                defer { endWriteOperation() }
                let existingTracks = await rowsOfMissingFile(at: url.path, in: db)
                guard isStillBoundLibrary(), !existingTracks.isEmpty else { return }
                var marked = existingTracks.map { tr -> Track in
                    var copy = tr
                    copy.isOffline = true
                    return copy
                }
                do {
                    marked = try await db.upsertScannedTracks(marked)
                } catch {
                    return
                }
                guard isStillBoundLibrary() else { return }
                let stats = try? await db.fetchLibraryStats()
                guard isStillBoundLibrary() else { return }
                applyUpsertedTracks(marked, refreshedStats: stats)
                await handOver(marked, toFreshCopiesIn: db, isStillBoundLibrary: isStillBoundLibrary)
            }

        case .renamed(let oldURL, let newURL, let sourceID):
            guard sources.contains(where: { $0.id == sourceID }) else { return }
            var existingTracks = await rowsOfMissingFile(at: oldURL.path, in: db)
            guard isStillBoundLibrary() else { return }
            // Songs already known under the new name, whose file was replaced or deleted earlier.
            let known = ((try? await db.fetchTracks(canonicalFilePath: newURL.path)) ?? []).filter { row in
                !existingTracks.contains { $0.id == row.id } && (row.filePath == newURL.path || Self.isSameFile(row.filePath, as: newURL))
            }
            guard isStillBoundLibrary() else { return }
            if existingTracks.isEmpty || !known.isEmpty {
                // Written under a passing name, or in place of another song. The song known under the new name stays it,
                // unless the renamed one is clearly another song with a rating or plays of its own.
                var merged: [UUID: UUID] = [:]
                for old in existingTracks {
                    let same = known.first { $0.cueTrackNumber == old.cueTrackNumber && ($0.cueSheetPath == nil) == (old.cueSheetPath == nil) }
                    guard let same else { continue }
                    if old.isUsedAndAnotherSong(than: same) { merged[same.id] = old.id } else { merged[old.id] = same.id }
                }
                if !merged.isEmpty {
                    guard beginWriteOperation() else { return }
                    defer { endWriteOperation() }
                    guard (try? await db.mergeTracks(merged)) != nil, isStillBoundLibrary() else { return }
                    // Another file by now, also when it has the size and the time of the one before.
                    let renamed = Set(existingTracks.map(\.id))
                    let unread = merged.values.filter { !renamed.contains($0) }.map { ($0, (fileSize: Int64(0), dateModified: Date.distantPast)) }
                    try? await db.updateFileStamps(Dictionary(unread, uniquingKeysWith: { first, _ in first }))
                    if spotlightEnabled { try? await spotlight.deleteTracks(ids: Array(merged.keys)) }
                    let stats = try? await db.fetchLibraryStats()
                    let kept = (try? await db.fetchTracks(ids: Array(Set(merged.values)))) ?? []
                    let playlists = try? await db.fetchManualPlaylists()
                    guard isStillBoundLibrary() else { return }
                    applyDeletedTrackIDs(Set(merged.keys), refreshedStats: stats)
                    applyUpsertedTracks(kept, refreshedStats: stats)
                    self.manualPlaylists = playlists ?? self.manualPlaylists
                    existingTracks.removeAll { merged[$0.id] != nil }
                }
                if existingTracks.isEmpty {
                    await handleFileWatchEvent(.modified(url: newURL, sourceID: sourceID), expectedGeneration: startGen, targetDatabase: db)
                    return
                }
            }
            guard beginWriteOperation() else { return }
            defer { endWriteOperation() }
            var updated = existingTracks.map { tr -> Track in
                var copy = tr
                copy.filePath = newURL.path
                copy.isOffline = false
                return copy
            }
            do {
                updated = try await db.upsertScannedTracks(updated)
            } catch {
                return
            }
            guard isStillBoundLibrary() else { return }
            let stats = try? await db.fetchLibraryStats()
            guard isStillBoundLibrary() else { return }
            applyUpsertedTracks(updated, refreshedStats: stats)

        case .directoryRenamed(let oldURL, let newURL, let sourceID):
            guard var folder = sources.first(where: { $0.id == sourceID }) else { return }
            guard beginWriteOperation() else { return }
            var isWriting = true
            defer { if isWriting { endWriteOperation() } }
            // The songs in it can belong to a music folder inside this one, which only hears that they are gone.
            var updatedCount = 0
            // The music folder inside has the new name itself. Its watcher only finds nothing at the old place.
            let movedInside = sources.filter { $0.id != sourceID && Self.path($0.rootPath, isWithinMount: oldURL.path) }
            for inside in movedInside {
                var moved = inside
                moved.rootPath = newURL.path + inside.rootPath.dropFirst(oldURL.path.count)
                moved.isOnline = true
                updatedCount += (try? await db.relocateSource(moved, from: inside.rootPath)) ?? 0
                guard isStillBoundLibrary() else { return }
                if moved.watchEnabled { try? folderWatcher.startWatching(source: moved) }
            }
            if !movedInside.isEmpty {
                let stored = (try? await db.fetchSources()) ?? sources
                guard isStillBoundLibrary() else { return }
                sources = stored
                Task { [weak self] in
                    for id in movedInside.map(\.id) {
                        guard let self, let source = self.sources.first(where: { $0.id == id }) else { continue }
                        await self.scanSource(source)
                    }
                }
            }
            for id in [sourceID] + sources.map(\.id).filter({ $0 != sourceID }) {
                updatedCount += (try? await db.updateTrackPathsForDirectoryRename(
                    sourceID: id,
                    oldPrefix: oldURL.path,
                    newPrefix: newURL.path
                )) ?? 0
                guard isStillBoundLibrary() else { return }
            }
            guard updatedCount > 0 else {
                // A folder nobody has read yet, such as one that got its name right after it was filled.
                let source = folder
                folder.rootPath = newURL.path
                let renamed = folder
                let hasSongs = await Task.detached(priority: .utility) {
                    (try? await FolderWatcher.scanSource(renamed))?.isEmpty == false
                }.value
                guard hasSongs, isStillBoundLibrary() else { return }
                // Reading a folder can take minutes. Quit would wait for it as for an edit.
                isWriting = false
                endWriteOperation()
                await scanSource(source)
                return
            }
            // Rows of songs that were deleted earlier from a folder of this name, before anything here is found again.
            let merged = (try? await db.mergeRowsOfSameSongs(in: newURL.path, sourceID: sourceID)) ?? []
            guard isStillBoundLibrary() else { return }
            // The music folder inside may have reported them as gone a moment earlier.
            let away = (try? await db.fetchOfflineTracks(in: newURL.path)) ?? []
            let there = away.isEmpty ? [] : await Task.detached(priority: .utility) {
                away.filter { $0.cueSheetPath == nil && FileManager.default.fileExists(atPath: $0.filePath) }.map { row -> Track in
                    var row = row
                    row.isOffline = false
                    return row
                }
            }.value
            guard isStillBoundLibrary() else { return }
            if !there.isEmpty { _ = try? await db.upsertScannedTracks(there) }
            let returned = Set(there.map(\.id))
            guard isStillBoundLibrary() else { return }
            if !merged.isEmpty {
                if spotlightEnabled { try? await spotlight.deleteTracks(ids: Array(merged)) }
                let stats = try? await db.fetchLibraryStats()
                let playlists = try? await db.fetchManualPlaylists()
                guard isStillBoundLibrary() else { return }
                applyDeletedTrackIDs(merged, refreshedStats: stats)
                self.manualPlaylists = playlists ?? self.manualPlaylists
                await reloadTracksFromDatabase()
                return
            }
            let oldDir = oldURL.standardizedFileURL.path
            let newDir = newURL.standardizedFileURL.path
            let prefix = oldDir.hasSuffix("/") ? oldDir : oldDir + "/"
            var patched: [Track] = []
            for tr in allTracks {
                if tr.filePath == oldDir || tr.filePath.hasPrefix(prefix) {
                    var copy = tr
                    if copy.filePath == oldDir {
                        copy.filePath = newDir
                    } else {
                        copy.filePath = newDir + String(copy.filePath.dropFirst(oldDir.count))
                    }
                    if returned.contains(copy.id) { copy.isOffline = false }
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
            // The music folder itself: gone, or renamed while SonoKeep is open.
            if let source = sources.first(where: { $0.id == sourceID }), source.isOnline, CanonicalPath.key(source.rootPath) == CanonicalPath.key(url.path) {
                await scanSource(source)
                return
            }
            if let source = sources.first(where: { $0.id == sourceID }), await Self.isOnline(source) {
                guard isStillBoundLibrary(), beginWriteOperation() else { return }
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
                let gone = (try? await db.fetchOfflineTracks(in: url.path)) ?? []
                guard isStillBoundLibrary() else { return }
                await handOver(gone, toFreshCopiesIn: db, isStillBoundLibrary: isStillBoundLibrary)
            }

        case .rescanRequired(_, let sourceID):
            if isStillBoundLibrary(), let source = sources.first(where: { $0.id == sourceID }) {
                await scanSource(source)
            }

        case .volumeUnmounted(let volumeUUID, let mountPath):
            // Every disk image and USB stick reports here, not only the drives with music on them.
            let affected = sources.filter { $0.volumeUUID == volumeUUID || Self.path($0.rootPath, isWithinMount: mountPath) }
            guard !affected.isEmpty, beginWriteOperation() else { return }
            defer { endWriteOperation() }
            for s in affected {
                guard isStillBoundLibrary() else { return }
                try? await db.markSourceOffline(sourceID: s.id, isOffline: true)
            }
            guard isStillBoundLibrary() else { return }
            self.sources = (try? await db.fetchSources()) ?? self.sources
            guard isStillBoundLibrary() else { return }
            await reloadTracksFromDatabase()
            guard isStillBoundLibrary() else { return }
            showToast(String(localized: "Drive Disconnected"), detail: String(localized: "\(URL(fileURLWithPath: mountPath).lastPathComponent) tracks marked offline (not deleted)"))

        case .volumeMounted(let volumeUUID, let mountPath):
            // Songs on it that belong to no music folder.
            let access = keptAccess
            Task { await access.open() }
            let affected = sources.filter {
                $0.volumeUUID == volumeUUID || Self.path($0.rootPath, isWithinMount: mountPath)
                    || (!$0.isOnline && FolderWatcher.isSamePlace(mountPath, as: $0.volumeUUID))
            }
            var backIDs: [UUID] = []
            guard !affected.isEmpty, beginWriteOperation() else { return }
            defer {
                endWriteOperation()
                // Songs may have been added, changed or deleted while the drive was used elsewhere.
                let toScan = backIDs
                Task { [weak self] in
                    for id in toScan {
                        guard let self, let source = self.sources.first(where: { $0.id == id }) else { continue }
                        await self.scanSource(source)
                    }
                }
            }
            // The drive can come back under another name, "Music 1". The folders are then at another place.
            let affectedIDs = Set(affected.map(\.id))
            _ = await resolveSecurityScopedBookmarksForSources(only: affectedIDs)
            guard isStillBoundLibrary() else { return }
            for s in sources.filter({ affectedIDs.contains($0.id) }) {
                guard isStillBoundLibrary() else { return }
                // Another drive of the same name can be at the same place.
                let isThere = await Self.isOnline(s)
                guard isStillBoundLibrary() else { return }
                try? await db.markSourceOffline(sourceID: s.id, isOffline: !isThere)
                guard isThere else { continue }
                guard isStillBoundLibrary() else { return }
                backIDs.append(s.id)
                if s.watchEnabled { try? folderWatcher.startWatching(source: s) }
            }
            guard isStillBoundLibrary() else { return }
            self.sources = (try? await db.fetchSources()) ?? self.sources
            guard isStillBoundLibrary() else { return }
            await reloadTracksFromDatabase()
            guard isStillBoundLibrary() else { return }
            guard !backIDs.isEmpty else {
                // The music was copied to another drive of the same name, or this one was erased. Only the user knows.
                if let folder = sources.first(where: { affectedIDs.contains($0.id) && Self.path($0.rootPath, isWithinMount: mountPath) }),
                   FileManager.default.fileExists(atPath: folder.rootPath) {
                    showToast(
                        String(localized: "Music Folder Not Connected"),
                        detail: String(localized: "This is another drive with the same name. If your music is on it now, right-click “\(folder.name)” in the sidebar and choose Reconnect Folder…"),
                        isError: true, durationSeconds: 10.0
                    )
                }
                return
            }
            showToast(String(localized: "Drive Reconnected"), detail: String(localized: "\(URL(fileURLWithPath: mountPath).lastPathComponent) tracks restored online"))
        }
    }

    /// The rows of a file that went away. The library can have its name with other accent forms than the disk had.
    private func rowsOfMissingFile(at path: String, in db: LibraryDatabase) async -> [Track] {
        ((try? await db.fetchTracks(canonicalFilePath: path)) ?? []).filter { $0.filePath == path || Self.isGone($0.filePath) }
    }

    /// To another drive a song is moved by copying it and deleting the first file. The copy came into the library as a new song
    /// and now takes over the rating, the plays and the places in playlists.
    private func handOver(
        _ gone: [Track], toFreshCopiesIn db: LibraryDatabase, addedSince date: Date = Date().addingTimeInterval(-86_400),
        isStillBoundLibrary: @MainActor () -> Bool
    ) async {
        let songs = gone.filter { $0.fileSize > 0 && $0.id != currentTrack?.id }
        guard !songs.isEmpty,
              let copies = try? await db.fetchUntouchedTracks(
                addedSince: date, fileSizes: Set(songs.map(\.fileSize))
              ), !copies.isEmpty else { return }
        let replacements = await Task.detached(priority: .utility) { () -> [UUID: UUID] in
            var taken = Set<UUID>(), result: [UUID: UUID] = [:]
            let copiesBySize = Dictionary(grouping: copies, by: \.fileSize)
            for song in songs where Self.isGone(song.filePath) {
                let matches = (copiesBySize[song.fileSize] ?? []).filter {
                    $0.id != song.id && !taken.contains($0.id) && $0.dateAdded >= song.dateAdded
                        && abs($0.dateModified.timeIntervalSince(song.dateModified)) < 1
                        && ($0.cueSheetPath == nil) == (song.cueSheetPath == nil)
                        // Two WAV files written in one second can have the same size and length and be two songs.
                        && (($0.filePath as NSString).lastPathComponent == (song.filePath as NSString).lastPathComponent
                            || (!song.title.isEmpty && $0.title == song.title && $0.artistDisplay == song.artistDisplay))
                        && FileManager.default.fileExists(atPath: $0.filePath)
                }
                if let copy = Self.rowOfMovedSong(song, nowAt: URL(fileURLWithPath: song.filePath), among: matches) {
                    taken.insert(copy.id)
                    result[song.id] = copy.id
                }
            }
            return result
        }.value
        guard !replacements.isEmpty, isStillBoundLibrary(), (try? await db.mergeTracks(replacements)) != nil, isStillBoundLibrary() else { return }
        if preferences.spotlightIndexingEnabled { try? await spotlightIndexer.deleteTracks(ids: Array(replacements.keys)) }
        let stats = try? await db.fetchLibraryStats()
        let kept = (try? await db.fetchTracks(ids: Array(replacements.values))) ?? []
        let playlists = try? await db.fetchManualPlaylists()
        guard isStillBoundLibrary() else { return }
        applyDeletedTrackIDs(Set(replacements.keys), refreshedStats: stats)
        applyUpsertedTracks(kept, refreshedStats: stats)
        manualPlaylists = playlists ?? manualPlaylists
    }

    /// The row of a song whose file is now at `url` and gone from the place the library knows.
    private func rowOfSongMovedTo(_ url: URL, song: Track, size: Int64?, modified: Date?, database db: LibraryDatabase) async -> Track? {
        guard let size, let modified, let rows = try? await db.fetchTracks(fileSize: size, modified: modified), !rows.isEmpty else { return nil }
        let folders = sources
        return await Task.detached(priority: .utility) {
            let gone = rows.filter {
                ($0.cueSheetPath == nil) == (song.cueSheetPath == nil) && $0.cueTrackNumber == song.cueTrackNumber && Self.isGone($0.filePath)
            }
            guard !gone.isEmpty else { return nil }
            let reachable = Self.reachableSources(folders.filter { folder in gone.contains { $0.sourceID == folder.id } })
            return Self.rowOfMovedSong(song, nowAt: url, among: gone.filter {
                Self.isReachable($0.filePath, sourceID: $0.sourceID, reachable: reachable)
            })
        }.value
    }

    // MARK: - Custom EQ & Headphone Profile Persistence
    var customEQPresetsURL: URL { appDataDirectory.appendingPathComponent("custom-eq-presets.json") }
    var customHeadphoneProfilesURL: URL { appDataDirectory.appendingPathComponent("custom-headphone-profiles.json") }

    func loadPersistedCustomAudioProfiles() {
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
        playbackEngine.registerHeadphoneProfiles(self.headphoneProfiles)
    }

    /// Scoped undo/redo delta targeting ONLY the single affected preset and owning routing rule so
    /// unrelated rules or presets added later are never discarded by Undo/Redo.
    public enum EQScopedRouteTarget: Equatable, Sendable {
        case deviceRule(ruleID: UUID, previousAction: DeviceEQAction, newAction: DeviceEQAction)
        case genreRule(ruleID: UUID, previousPresetID: String, newPresetID: String)
        case manual(previousSelectedID: String, previousFallbackID: String, newID: String)
    }

    public struct EQScopedEditDelta: Equatable, Sendable {
        public let targetPresetID: String
        public let previousPreset: EQPreset?
        public let updatedPreset: EQPreset
        public let routeTarget: EQScopedRouteTarget
    }

    /// Commits a live EQ edit to the actual owning Auto-EQ destination (device rule, genre rule, or manual fallback)
    /// using collision-free UUID-backed preset IDs and scoped Undo/Redo preserving unrelated later additions.
    @discardableResult
    public func commitRoutedEQEdit(
        preampDb: Double,
        graphicGainsDb: [Double],
        parametricBands: [EQBand],
        undoManager: UndoManager? = nil,
        actionName: String = String(localized: "Edit Equalizer")
    ) -> EQPreset? {
        if let primary = primaryState {
            return primary.commitRoutedEQEdit(
                preampDb: preampDb,
                graphicGainsDb: graphicGainsDb,
                parametricBands: parametricBands,
                undoManager: undoManager,
                actionName: actionName
            )
        }
        guard !playbackEngine.protectedOutputDSPStatus.isBypassed, !isABXBlindSessionActive else {
            return nil
        }

        let active = activeEQPreset
        let targetID: String
        let targetName: String
        let routeTarget: EQScopedRouteTarget

        switch activeAutoEQRoute.source {
        case .devicePreset(let deviceName, _, _):
            if let uid = activeOutputDevice?.uid ?? playbackEngine.activeOutputDevice?.uid,
               let ruleIdx = preferences.autoEQRouting.deviceRules.firstIndex(where: { $0.deviceUID == uid }) {
                let rule = preferences.autoEQRouting.deviceRules[ruleIdx]
                if active.isBuiltIn {
                    targetID = "custom-device-\(rule.id.uuidString.lowercased())"
                    targetName = "\(active.name) (\(deviceName))"
                } else {
                    targetID = active.id
                    targetName = active.name
                }
                let prevAction = rule.action
                let newAction: DeviceEQAction = .usePreset(targetID)
                preferences.autoEQRouting.deviceRules[ruleIdx].action = newAction
                routeTarget = .deviceRule(ruleID: rule.id, previousAction: prevAction, newAction: newAction)
            } else {
                targetID = active.isBuiltIn ? "custom-live" : active.id
                targetName = active.isBuiltIn ? "Custom" : active.name
                let prevSel = preferences.selectedEQPresetID
                let prevFall = preferences.autoEQRouting.manualFallbackPresetID
                preferences.selectedEQPresetID = targetID
                preferences.autoEQRouting.manualFallbackPresetID = targetID
                routeTarget = .manual(previousSelectedID: prevSel, previousFallbackID: prevFall, newID: targetID)
            }
        case .genre(let genreName, _, _):
            let normGenre = genreName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let ruleIdx = preferences.autoEQRouting.genreRules.firstIndex(where: {
                $0.isEnabled && $0.genreName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normGenre
            }) {
                let rule = preferences.autoEQRouting.genreRules[ruleIdx]
                if active.isBuiltIn {
                    targetID = "custom-genre-\(rule.id.uuidString.lowercased())"
                    targetName = "\(active.name) (\(genreName))"
                } else {
                    targetID = active.id
                    targetName = active.name
                }
                let prevPresetID = rule.presetID
                preferences.autoEQRouting.genreRules[ruleIdx].presetID = targetID
                routeTarget = .genreRule(ruleID: rule.id, previousPresetID: prevPresetID, newPresetID: targetID)
            } else {
                targetID = active.isBuiltIn ? "custom-live" : active.id
                targetName = active.isBuiltIn ? "Custom" : active.name
                let prevSel = preferences.selectedEQPresetID
                let prevFall = preferences.autoEQRouting.manualFallbackPresetID
                preferences.selectedEQPresetID = targetID
                preferences.autoEQRouting.manualFallbackPresetID = targetID
                routeTarget = .manual(previousSelectedID: prevSel, previousFallbackID: prevFall, newID: targetID)
            }
        case .manual, .deviceDisabled, .bypassed:
            targetID = active.isBuiltIn ? "custom-live" : active.id
            targetName = active.isBuiltIn ? "Custom" : active.name
            let prevSel = preferences.selectedEQPresetID
            let prevFall = preferences.autoEQRouting.manualFallbackPresetID
            preferences.selectedEQPresetID = targetID
            preferences.autoEQRouting.manualFallbackPresetID = targetID
            routeTarget = .manual(previousSelectedID: prevSel, previousFallbackID: prevFall, newID: targetID)
        }

        let previousPreset = eqPresets.first(where: { $0.id == targetID })
        let updated = EQPreset(
            id: targetID,
            name: targetName,
            preampDb: preampDb,
            graphicGainsDb: graphicGainsDb,
            parametricBands: parametricBands,
            isBuiltIn: false
        )
        let didChangePreset = previousPreset != updated
        let didChangeRoute: Bool = {
            switch routeTarget {
            case .deviceRule(_, let prev, let next): return prev != next
            case .genreRule(_, let prev, let next): return prev != next
            case .manual(let prevSel, let prevFall, let next): return prevSel != next || prevFall != next
            }
        }()

        if let idx = eqPresets.firstIndex(where: { $0.id == updated.id }) {
            eqPresets[idx] = updated
        } else {
            eqPresets.append(updated)
        }
        activeEQPreset = updated
        playbackEngine.equalizer.apply(preset: updated)
        persistCustomAudioProfiles()
        recomputeAutoEQRouting()
        savePreferences()

        if (didChangePreset || didChangeRoute), let manager = undoManager {
            let delta = EQScopedEditDelta(
                targetPresetID: targetID,
                previousPreset: previousPreset,
                updatedPreset: updated,
                routeTarget: routeTarget
            )
            registerScopedEQUndo(delta: delta, isUndoing: true, manager: manager, actionName: actionName)
        }
        return activeEQPreset
    }

    private func applyScopedEQDelta(_ delta: EQScopedEditDelta, reverse: Bool) {
        if let primary = primaryState {
            primary.applyScopedEQDelta(delta, reverse: reverse)
            return
        }
        if reverse {
            if let prev = delta.previousPreset {
                if let idx = eqPresets.firstIndex(where: { $0.id == delta.targetPresetID }) {
                    eqPresets[idx] = prev
                } else {
                    eqPresets.append(prev)
                }
            } else {
                eqPresets.removeAll { $0.id == delta.targetPresetID }
            }
            switch delta.routeTarget {
            case .deviceRule(let ruleID, let prevAction, _):
                if let idx = preferences.autoEQRouting.deviceRules.firstIndex(where: { $0.id == ruleID }) {
                    preferences.autoEQRouting.deviceRules[idx].action = prevAction
                }
            case .genreRule(let ruleID, let prevPresetID, _):
                if let idx = preferences.autoEQRouting.genreRules.firstIndex(where: { $0.id == ruleID }) {
                    preferences.autoEQRouting.genreRules[idx].presetID = prevPresetID
                }
            case .manual(let prevSel, let prevFall, _):
                preferences.selectedEQPresetID = prevSel
                preferences.autoEQRouting.manualFallbackPresetID = prevFall
            }
        } else {
            if let idx = eqPresets.firstIndex(where: { $0.id == delta.updatedPreset.id }) {
                eqPresets[idx] = delta.updatedPreset
            } else {
                eqPresets.append(delta.updatedPreset)
            }
            switch delta.routeTarget {
            case .deviceRule(let ruleID, _, let newAction):
                if let idx = preferences.autoEQRouting.deviceRules.firstIndex(where: { $0.id == ruleID }) {
                    preferences.autoEQRouting.deviceRules[idx].action = newAction
                }
            case .genreRule(let ruleID, _, let newPresetID):
                if let idx = preferences.autoEQRouting.genreRules.firstIndex(where: { $0.id == ruleID }) {
                    preferences.autoEQRouting.genreRules[idx].presetID = newPresetID
                }
            case .manual(_, _, let newID):
                preferences.selectedEQPresetID = newID
                preferences.autoEQRouting.manualFallbackPresetID = newID
            }
        }
        persistCustomAudioProfiles()
        recomputeAutoEQRouting()
        savePreferences()
    }

    private func registerScopedEQUndo(
        delta: EQScopedEditDelta,
        isUndoing: Bool,
        manager: UndoManager,
        actionName: String
    ) {
        trackRegisteredUndoManager(manager)
        manager.registerUndo(withTarget: self) { [weak manager] target in
            guard let manager else { return }
            target.registerScopedEQUndo(delta: delta, isUndoing: !isUndoing, manager: manager, actionName: actionName)
            target.applyScopedEQDelta(delta, reverse: isUndoing)
        }
        manager.setActionName(actionName)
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
        assignPresetToActiveEQRoute(preset.id)
        playbackEngine.equalizer.apply(preset: preset)
        persistCustomAudioProfiles()
        recomputeAutoEQRouting()
        savePreferences()
    }

    /// Points whatever is choosing the EQ right now (device rule, genre rule or the manual preset) at `presetID`,
    /// so picking a preset always changes what is heard, the same way slider edits do.
    private func assignPresetToActiveEQRoute(_ presetID: String) {
        switch activeAutoEQRoute.source {
        case .devicePreset:
            if let uid = activeOutputDevice?.uid ?? playbackEngine.activeOutputDevice?.uid,
               let idx = preferences.autoEQRouting.deviceRules.firstIndex(where: { $0.deviceUID == uid }) {
                preferences.autoEQRouting.deviceRules[idx].action = .usePreset(presetID)
                return
            }
        case .genre(let genreName, _, _):
            let wanted = genreName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let idx = preferences.autoEQRouting.genreRules.firstIndex(where: {
                $0.isEnabled && $0.genreName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
            }) {
                preferences.autoEQRouting.genreRules[idx].presetID = presetID
                return
            }
        case .manual, .deviceDisabled, .bypassed:
            break
        }
        preferences.selectedEQPresetID = presetID
        preferences.autoEQRouting.manualFallbackPresetID = presetID
    }

    public func deleteEQPreset(id: String) {
        if let primary = primaryState {
            primary.deleteEQPreset(id: id)
            return
        }
        guard let target = eqPresets.first(where: { $0.id == id }), !target.isBuiltIn else { return }
        let place = eqPresets.firstIndex(of: target) ?? eqPresets.count
        let wasSelected = preferences.selectedEQPresetID == id
        let wasFallback = preferences.autoEQRouting.manualFallbackPresetID == id
        let genreRules = preferences.autoEQRouting.genreRules.enumerated().filter { $0.element.presetID == id }
        let deviceRules = Set(preferences.autoEQRouting.deviceRules.filter { $0.action == .usePreset(id) }.map(\.id))
        registerCustomisationUndo(actionName: String(localized: "Delete Preset")) { state in
            guard !state.eqPresets.contains(where: { $0.id == id }) else { return }
            state.registerCustomisationUndo(actionName: String(localized: "Delete Preset")) { $0.deleteEQPreset(id: id) }
            state.eqPresets.insert(target, at: min(place, state.eqPresets.count))
            // Only what the deletion changed. Rules made or changed since then stay.
            if wasSelected { state.preferences.selectedEQPresetID = id }
            if wasFallback { state.preferences.autoEQRouting.manualFallbackPresetID = id }
            for (place, rule) in genreRules where !state.preferences.autoEQRouting.genreRules.contains(where: { $0.id == rule.id }) {
                state.preferences.autoEQRouting.genreRules.insert(rule, at: min(place, state.preferences.autoEQRouting.genreRules.count))
            }
            for index in state.preferences.autoEQRouting.deviceRules.indices
            where deviceRules.contains(state.preferences.autoEQRouting.deviceRules[index].id)
                && state.preferences.autoEQRouting.deviceRules[index].action == .deferToGenre {
                state.preferences.autoEQRouting.deviceRules[index].action = .usePreset(id)
            }
            state.persistCustomAudioProfiles()
            state.recomputeAutoEQRouting()
            state.savePreferences()
        }
        eqPresets.removeAll { $0.id == id }
        // Only what pointed at the deleted preset falls back to Flat. A preset used by one device rule
        // must not reset the manual choice. `recomputeAutoEQRouting` below picks the new active preset.
        if let flat = eqPresets.first(where: { $0.id == "flat" }) ?? eqPresets.first {
            if preferences.selectedEQPresetID == id { preferences.selectedEQPresetID = flat.id }
            if preferences.autoEQRouting.manualFallbackPresetID == id {
                preferences.autoEQRouting.manualFallbackPresetID = flat.id
            }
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
        playbackEngine.registerHeadphoneProfiles(headphoneProfiles)
        persistCustomAudioProfiles()
        selectHeadphoneProfile(profile)
    }

    func persistCustomAudioProfiles() {
        let customPresets = eqPresets.filter { preset in
            if !preset.isBuiltIn { return true }
            if let orig = EQPreset.builtIn(id: preset.id), orig != preset { return true }
            return false
        }
        let builtInHPIDs = Set(HeadphoneProfile.builtIns.map(\.id))
        let customHP = headphoneProfiles.filter { !builtInHPIDs.contains($0.id) }
        let presetsURL = customEQPresetsURL
        let hpURL = customHeadphoneProfilesURL
        // Each write waits for the one before it, so an older snapshot can never land last.
        let previousWrite = customAudioProfilesWriteTask
        customAudioProfilesWriteTask = Task.detached(priority: .utility) {
            await previousWrite?.value
            if let data = try? JSONEncoder().encode(customPresets) {
                try? data.write(to: presetsURL, options: .atomic)
            }
            if let data = try? JSONEncoder().encode(customHP) {
                try? data.write(to: hpURL, options: .atomic)
            }
        }
    }

    // MARK: - Audio Devices & Preferences
    public func refreshAudioDevices() {
        if let primary = primaryState {
            primary.refreshAudioDevices()
            return
        }
        audioDeviceRefreshGeneration &+= 1
        let gen = audioDeviceRefreshGeneration
        let devManager = playbackEngine.deviceManager
        audioDeviceRefreshTask?.cancel()
        audioDeviceRefreshTask = Task.detached(priority: .userInitiated) { [weak self] in
            let enumerated = devManager.enumerateOutputDevices()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.audioDeviceRefreshGeneration == gen else { return }
                let devicesChanged = self.outputDevices != enumerated
                if devicesChanged {
                    self.outputDevices = enumerated
                }
                let resolvedActive: AudioDeviceInfo?
                if let active = self.playbackEngine.activeOutputDevice {
                    resolvedActive = active
                } else {
                    resolvedActive = enumerated.first(where: \.isDefault) ?? enumerated.first
                }
                let activeChanged = self.activeOutputDevice != resolvedActive
                if activeChanged {
                    self.activeOutputDevice = resolvedActive
                    self.loadFineTrimForActiveOutputDeviceIfStored()
                }
                if devicesChanged || activeChanged {
                    self.recomputeAutoEQRouting()
                }
            }
        }
    }

    /// Radio has a player of its own, so it has to be told which output was picked.
    func syncRadioOutputDevice() {
        internetRadioPlayer.outputDeviceUID = playbackEngine.chosenOutputDeviceUID
    }

    /// Says so when music is sent to an output that macOS keeps silent. The app looks fine then, yet nothing is heard.
    /// Waits a moment, because macOS restores the saved mute of a device just after it is picked. Muting with the
    /// keyboard while music plays stays without comment.
    func warnSoonIfOutputIsSilent() {
        guard primaryState == nil else { return }
        silentOutputWarningTask?.cancel()
        silentOutputWarningTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.warnIfOutputIsSilent()
        }
    }

    func warnIfOutputIsSilent() {
        guard let silence = systemOutputSilence, let device = activeOutputDevice,
              playbackStatus == .playing || internetRadioPlayer.isPlaying,
              warnedSilentOutputUID != device.uid else { return }
        warnedSilentOutputUID = device.uid
        showToast(
            SystemOutputSilenceText.title(silence, deviceName: device.name),
            symbol: "speaker.slash",
            actionTitle: SystemOutputSilenceText.action(silence),
            durationSeconds: 10
        ) { [weak self] in self?.unmuteSystemOutput() }
        silentOutputToastID = toast?.id
    }

    public func unmuteSystemOutput() {
        if let primary = primaryState {
            primary.unmuteSystemOutput()
            return
        }
        playbackEngine.unmuteSystemOutput()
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
            noteChosenOutput(device)
            syncRadioOutputDevice()
            recomputeAutoEQRouting()
            // Picking an output is a request to hear it, so a silent one is named again.
            warnedSilentOutputUID = nil
            showToast(String(localized: "Audio Output"), detail: device.name)
            warnSoonIfOutputIsSilent()
        } catch {
            showToast(String(localized: "Audio Device Error"), detail: error.plainText, isError: true)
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

    /// Starts or returns the in-flight full-library hydration task so concurrent callers join the same DB read
    /// instead of cancelling/duplicating work, while explicit cancellation (e.g. `switchLibrary`, `reloadTracksFromDatabase`) still aborts it.
    @discardableResult
    private func startLargeLibraryHydrationIfNeeded(again: Bool = false) -> Task<Void, Never>? {
        if let primary = primaryState {
            return primary.startLargeLibraryHydrationIfNeeded(again: again)
        }
        guard isVirtualizedLibraryMode, allTracks.isEmpty || again, libraryStats.totalTracks > 0 else {
            largeLibraryHydrationTask = nil
            isHydratingLargeLibrary = false
            return nil
        }
        if let existing = largeLibraryHydrationTask {
            return existing
        }
        // P2-2: Guard state cleanup with a monotonic generation token so a cancelled hydration task never clears a newer one.
        hydrationGeneration &+= 1
        let gen = hydrationGeneration
        isHydratingLargeLibrary = true
        let db = database
        let currentSort = sortSpec
        let queue = queueManager
        let task = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            defer {
                if self.hydrationGeneration == gen {
                    self.isHydratingLargeLibrary = false
                    self.largeLibraryHydrationTask = nil
                }
            }
            do {
                // Indexing 500k rows takes seconds, so the main thread only publishes the result.
                var tracks: [Track] = []
                var dict: [UUID: Track] = [:]
                for _ in 0..<Self.libraryReadAttempts {
                    let revision = self.libraryDataRevision
                    (tracks, dict) = try await Task.detached(priority: .userInitiated) { () -> ([Track], [UUID: Track]) in
                        let tracks = try await db.fetchAllTracks(sort: currentSort, limit: nil, offset: 0)
                        var dict: [UUID: Track] = [:]
                        dict.reserveCapacity(tracks.count)
                        for t in tracks { dict[t.id] = t }
                        // In parts, because the queue is locked during each call.
                        for start in stride(from: 0, to: tracks.count, by: 2_000) {
                            queue.updateTrackMetadata(Array(tracks[start..<min(start + 2_000, tracks.count)]))
                        }
                        return (tracks, dict)
                    }.value
                    guard !Task.isCancelled, self.hydrationGeneration == gen else { return }
                    // See `reloadTracksFromDatabase`: changes made during the read are newer than these rows.
                    if self.libraryDataRevision == revision { break }
                }
                self.allTracks = tracks
                self.tracksByID = dict
                self.libraryDataRevision &+= 1
                self.recomputeDisplayedTracks()
            } catch is CancellationError {
                return
            } catch {
                self.showToast(String(localized: "Library Hydration Error"), detail: error.plainText, isError: true)
            }
        }
        largeLibraryHydrationTask = task
        return task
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
        if let task = startLargeLibraryHydrationIfNeeded() {
            await task.value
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

    func validatedRestoredDestination(_ candidate: SidebarDestination) -> SidebarDestination {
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

    internal static let credentialFieldSpecs: [(String, WritableKeyPath<AppPreferences, String>)] = [
        (CredentialKey.lastFMAPIKey, \.lastFMAPIKey),
        (CredentialKey.lastFMAPISecret, \.lastFMAPISecret),
        (CredentialKey.lastFMSessionKey, \.lastFMSessionKey),
        (CredentialKey.listenBrainzToken, \.listenBrainzToken),
        (CredentialKey.discogsPersonalToken, \.discogsPersonalToken)
    ]

    /// Loads credentials from Keychain or migrates legacy SQLite plaintext credentials into Keychain.
    /// Keys whose Keychain save fails are returned in `failedLegacy` so their originating DB never loses them.
    internal func migrateLegacyCredentials(
        on prefs: inout AppPreferences
    ) -> (failedLegacy: [String: String], hasScrubbablePlaintext: Bool) {
        var failedLegacy: [String: String] = [:]
        var hasScrubbablePlaintext = false
        for (key, keyPath) in Self.credentialFieldSpecs {
            let sqliteValue = prefs[keyPath: keyPath]
            if let kcValue = credentialStore.load(key), !kcValue.isEmpty {
                prefs[keyPath: keyPath] = kcValue
                if !sqliteValue.isEmpty {
                    hasScrubbablePlaintext = true
                }
            } else if !sqliteValue.isEmpty {
                do {
                    try credentialStore.save(key, sqliteValue)
                    hasScrubbablePlaintext = true
                } catch {
                    failedLegacy[key] = sqliteValue
                }
            }
        }
        return (failedLegacy, hasScrubbablePlaintext)
    }

    /// `ofOpenLibrary` is false for the settings of a library that is about to be opened: Now Playing and its way back belong
    /// to the one still on screen.
    internal func makeDiskSafePreferences(
        _ source: AppPreferences,
        scrubSecrets: Bool? = nil,
        legacyFallbackOverride: [String: String]? = nil,
        ofOpenLibrary: Bool = true
    ) -> AppPreferences {
        var diskPrefs = source
        // A running Album Session turns crossfade and Skip Silence off for a while. Save the listener's own values,
        // so quitting or crashing mid-session never loses them.
        restorePreSessionPlaybackSettings(in: &diskPrefs)
        // Never persist transient or unentitled Theater preview destinations to disk.
        if diskPrefs.lastDestinationKey == SidebarDestination.theater.persistenceKey, !hasStudioPassEntitlement {
            diskPrefs.lastDestinationKey = SidebarDestination.allTracks.persistenceKey
        }
        // M10 & v1.1: Never persist transient Now Playing (.focus / ...0206) as the relaunch layout
        // or overwrite the user's real prior destination/layout toggles when quitting inside Now Playing.
        if !ofOpenLibrary {
            if diskPrefs.activeLayoutPreset == .focus || diskPrefs.activeLayoutID == WorkspaceLayout.nowPlayingID {
                diskPrefs.activeLayoutID = WorkspaceLayout.songsID
                diskPrefs.activeLayoutPreset = .browser
            }
        } else if isInNowPlaying || diskPrefs.activeLayoutPreset == .focus || diskPrefs.activeLayoutID == WorkspaceLayout.nowPlayingID {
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
        let forceAll = (scrubSecrets == true)
        if forceAll || (scrubSecrets ?? !isUsingInMemoryDatabase) {
            let fallback: [String: String]
            if let override = legacyFallbackOverride {
                fallback = override
            } else if forceAll {
                fallback = [:]
            } else {
                fallback = unmigratedLegacyCredentials
            }
            diskPrefs.lastFMAPIKey = fallback[CredentialKey.lastFMAPIKey] ?? ""
            diskPrefs.lastFMAPISecret = fallback[CredentialKey.lastFMAPISecret] ?? ""
            diskPrefs.lastFMSessionKey = fallback[CredentialKey.lastFMSessionKey] ?? ""
            diskPrefs.listenBrainzToken = fallback[CredentialKey.listenBrainzToken] ?? ""
            diskPrefs.discogsPersonalToken = fallback[CredentialKey.discogsPersonalToken] ?? ""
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

    func scheduleSessionViewStatePersistence() {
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
        let pendingProfileWrite = customAudioProfilesWriteTask
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            try? await db.savePreferences(prefsToPersist)
            await pendingProfileWrite?.value
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + .milliseconds(350))
    }

    /// Waits until every scheduled save of settings, layout and session has been written.
    func waitForPendingSavesForTesting() async {
        while let scheduled = sessionStatePersistTask ?? debouncedSavePreferencesTask { await scheduled.value }
        await studioPersistence?.value
        await preferencesPersistTask?.value
        await activeLayoutPersistTask?.value
        await customAudioProfilesWriteTask?.value
    }

    /// A visual change must not reconfigure audio or touch credential storage.
    func saveStudioPreferences() {
        if let primary = primaryState {
            // In one go: every change of the first window's preferences comes straight back to this one.
            var merged = primary.preferences
            merged.studioAppearance = preferences.studioAppearance
            merged.studioAppearanceUpdatedAt = preferences.studioAppearanceUpdatedAt
            merged.studioListening = preferences.studioListening
            merged.textSize = preferences.textSize
            merged.rowDensity = preferences.rowDensity
            merged.themePreset = preferences.themePreset
            merged.accentColor = preferences.accentColor
            merged.syncedStudioArtworkFrame = preferences.syncedStudioArtworkFrame
            merged.syncedStudioWidgetSkin = preferences.syncedStudioWidgetSkin
            merged.syncedStudioProfiles = preferences.syncedStudioProfiles
            merged.activeSyncedStudioProfileID = preferences.activeSyncedStudioProfileID
            merged.deletedSyncedStudioProfileTombstones = preferences.deletedSyncedStudioProfileTombstones
            primary.preferences = merged
            primary.saveStudioPreferences()
            return
        }
        studioPersistence?.cancel()
        studioPersistence = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self else { return }
            do { try await self.database.savePreferences(self.makeDiskSafePreferences(self.preferences)) }
            catch {
                self.showToast(String(localized: "Could not save appearance"), detail: error.plainText, isError: true,
                               actionTitle: String(localized: "Retry")) { [weak self] in self?.saveStudioPreferences() }
            }
        }
    }

    internal func captureSyncedCredentialSnapshot(
        from prefs: AppPreferences,
        excludingFailedKeys failedKeys: Set<String> = []
    ) -> [String: String] {
        var snapshot: [String: String] = [:]
        snapshot.reserveCapacity(Self.credentialFieldSpecs.count)
        for (key, keyPath) in Self.credentialFieldSpecs where !failedKeys.contains(key) {
            snapshot[key] = prefs[keyPath: keyPath].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return snapshot
    }

    /// Debounced preferences persistence for continuous sliders/controls (cancels prior pending save).
    public func scheduleSavePreferences(delayNanoseconds: UInt64 = 250_000_000) {
        if let primary = primaryState {
            var merged = self.preferences
            merged.lastDestinationKey = primary.preferences.lastDestinationKey
            merged.lastShowColumnBrowser = primary.preferences.lastShowColumnBrowser
            merged.lastShowInspector = primary.preferences.lastShowInspector
            merged.lastSortSpec = primary.preferences.lastSortSpec
            merged.activeLayoutPreset = primary.preferences.activeLayoutPreset
            merged.activeLayoutID = primary.preferences.activeLayoutID
            primary.preferences = merged
            primary.scheduleSavePreferences(delayNanoseconds: delayNanoseconds)
            return
        }
        debouncedSavePreferencesTask?.cancel()
        debouncedSavePreferencesTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: delayNanoseconds)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.debouncedSavePreferencesTask = nil
            self.savePreferences()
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
        debouncedSavePreferencesTask?.cancel()
        debouncedSavePreferencesTask = nil
        sessionStatePersistTask?.cancel()
        sessionStatePersistTask = nil
        preferencesPersistTask?.cancel()
        _ = syncSessionViewStateIntoPreferences()
        if !isUsingInMemoryDatabase {
            let pairs: [(String, String)] = [
                (CredentialKey.lastFMAPIKey, preferences.lastFMAPIKey),
                (CredentialKey.lastFMAPISecret, preferences.lastFMAPISecret),
                (CredentialKey.lastFMSessionKey, preferences.lastFMSessionKey),
                (CredentialKey.listenBrainzToken, preferences.listenBrainzToken),
                (CredentialKey.discogsPersonalToken, preferences.discogsPersonalToken)
            ]
            var nextSnapshot = lastSavedCredentialValues ?? [:]
            var keychainSaveFailureMessage: String?
            for (key, value) in pairs {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if let lastSaved = lastSavedCredentialValues?[key], lastSaved == trimmed {
                    continue
                }
                if trimmed.isEmpty {
                    credentialStore.delete(key)
                    unmigratedLegacyCredentials.removeValue(forKey: key)
                    nextSnapshot[key] = ""
                } else {
                    do {
                        try credentialStore.save(key, trimmed)
                        unmigratedLegacyCredentials.removeValue(forKey: key)
                        nextSnapshot[key] = trimmed
                    } catch {
                        // Never promote a newly entered credential into SQLite plaintext on Keychain failure;
                        // only pre-existing legacy SQLite values from bootstrap stay preserved in their own DB.
                        keychainSaveFailureMessage = error.plainText
                    }
                }
            }
            lastSavedCredentialValues = nextSnapshot
            if let failureDetail = keychainSaveFailureMessage {
                showToast(String(localized: "Could not save credential to Keychain"), detail: failureDetail, isError: true)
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

    /// The headphone profile that applies to the active output: its own choice first, then the global one.
    func effectiveHeadphoneProfileID(in prefs: AppPreferences) -> String? {
        guard let uid = activeOutputDevice?.uid, let device = prefs.perDeviceAudioSettings[uid] else {
            return prefs.activeHeadphoneProfileID
        }
        return device.resolvedHeadphoneProfileID(global: prefs.activeHeadphoneProfileID)
    }

    public func applyPreferencesToEngines() async {
        let prev = lastAppliedEnginePreferences
        let current = preferences
        lastAppliedEnginePreferences = current

        let audioEngineChanged = prev == nil
            || prev?.crossfadeSeconds != current.crossfadeSeconds
            || prev?.pauseFadeMilliseconds != current.pauseFadeMilliseconds
            || prev?.pauseOnOutputDeviceDisconnect != current.pauseOnOutputDeviceDisconnect
            || prev?.replayGain != current.replayGain
            || prev?.perDeviceAudioSettings != current.perDeviceAudioSettings
            || prev?.activeHeadphoneProfileID != current.activeHeadphoneProfileID
            || prev?.crossfeedPreset != current.crossfeedPreset
        if audioEngineChanged {
            playbackEngine.applyPreferences(current, applyEQ: false)
        }

        if prev == nil || prev?.playbackGestures.skipCrossfadeOnConsecutiveAlbumTracks != current.playbackGestures.skipCrossfadeOnConsecutiveAlbumTracks {
            playbackEngine.skipCrossfadeOnConsecutiveAlbumTracks = current.playbackGestures.skipCrossfadeOnConsecutiveAlbumTracks
        }
        if prev == nil || prev?.playbackSpeedRate != current.playbackSpeedRate {
            playbackEngine.playbackSpeedRate = current.playbackSpeedRate
            if self.playbackSpeedRate != current.playbackSpeedRate {
                self.playbackSpeedRate = current.playbackSpeedRate
            }
        }
        if prev == nil || prev?.preservePitchOnSpeedChange != current.preservePitchOnSpeedChange {
            playbackEngine.preservePitchOnSpeedChange = current.preservePitchOnSpeedChange
            if self.preservePitchOnSpeedChange != current.preservePitchOnSpeedChange {
                self.preservePitchOnSpeedChange = current.preservePitchOnSpeedChange
            }
        }

        if prev == nil
            || prev?.activeHeadphoneProfileID != current.activeHeadphoneProfileID
            || prev?.perDeviceAudioSettings != current.perDeviceAudioSettings {
            // Respect device-specific Headphone Correction override BEFORE falling back to global headphone profile!
            // Supports built-in, custom imported, and 8,850+ AutoEQ catalog (`autoeq:...`) profiles.
            let effectiveHPID = effectiveHeadphoneProfileID(in: current)
            if let hpID = effectiveHPID, !hpID.isEmpty {
                if let local = headphoneProfiles.first(where: { $0.id == hpID }) {
                    if playbackEngine.equalizer.headphoneProfile != local {
                        playbackEngine.equalizer.headphoneProfile = local
                    }
                } else {
                    let targetID = hpID
                    Task { @MainActor [weak self] in
                        let resolved = await Task.detached(priority: .utility) {
                            HeadphoneProfile.resolve(id: targetID)
                        }.value
                        guard let self, let resolved else { return }
                        guard self.effectiveHeadphoneProfileID(in: self.preferences) == targetID else { return }
                        if self.playbackEngine.equalizer.headphoneProfile != resolved {
                            self.playbackEngine.equalizer.headphoneProfile = resolved
                        }
                    }
                }
            } else if playbackEngine.equalizer.headphoneProfile != nil {
                playbackEngine.equalizer.headphoneProfile = nil
            }
        }

        if prev == nil
            || prev?.autoEQRouting != current.autoEQRouting
            || prev?.eqEnabled != current.eqEnabled
            || prev?.selectedEQPresetID != current.selectedEQPresetID
            || prev?.perDeviceAudioSettings != current.perDeviceAudioSettings {
            recomputeAutoEQRouting()
        }

        if prev == nil
            || prev?.convolutionSettings != current.convolutionSettings
            || prev?.stereoMatrixSettings != current.stereoMatrixSettings
            || prev?.transitionIntelligence != current.transitionIntelligence {
            applyWave4DSPPreferences()
        }

        if prev == nil {
            applyWaveNPreferencesToEngine()
        }

        if prev == nil,
           current.remoteControlAutoStartEnabled,
           !isUsingInMemoryDatabase,
           !isSecondaryWindow,
           !MacRemoteControlCoordinator.shared.isRunning {
            let port = current.remoteControlPort
            Task { @MainActor [weak self] in
                guard let self else { return }
                let remote = MacRemoteControlCoordinator.shared
                _ = try? await remote.start(appState: self, port: port)
                if let problem = remote.lastError {
                    self.showToast(String(localized: "Remote Control Is Off"), detail: problem, isError: true)
                }
            }
        }

        if prev == nil || prev?.discogsPersonalToken != current.discogsPersonalToken {
            await discogsClient.setPersonalToken(current.discogsPersonalToken.isEmpty ? nil : current.discogsPersonalToken)
        }

        let nextScrobble = ScrobbleConfiguration(from: current)
        let prevScrobble = prev.map { ScrobbleConfiguration(from: $0) }
        if prevScrobble != nextScrobble {
            await scrobbleManager.updateConfiguration(nextScrobble)
            if current.lastFMEnabled || current.listenBrainzEnabled {
                await scrobbleManager.startAutoRetryLoop()
            } else {
                await scrobbleManager.stopAutoRetryLoop()
            }
        }

        #if !MAC_APP_STORE
        if prev == nil
            || prev?.discordApplicationID != current.discordApplicationID
            || prev?.discordPresenceEnabled != current.discordPresenceEnabled {
            await discordPresence.setApplicationID(current.discordApplicationID)
            await discordPresence.setEnabled(current.discordPresenceEnabled)
        }
        #endif

        if !current.spotlightIndexingEnabled && lastSpotlightIndexingEnabled {
            try? await spotlightIndexer.deleteAllIndexedTracks()
        }
        lastSpotlightIndexingEnabled = current.spotlightIndexingEnabled

        if prev == nil
            || prev?.globalHotkeysEnabled != current.globalHotkeysEnabled
            || prev?.shortcutAssignments != current.shortcutAssignments {
            syncGlobalShortcutsWithSystem()
        }
    }

    // MARK: - Library Health
    public func runHealthScan() {
        if let primary = primaryState {
            primary.runHealthScan()
            return
        }
        guard !isHealthScanning else {
            // The running check started before the last change. Its answer would still list what was just repaired.
            needsHealthScanAgain = true
            return
        }
        isHealthScanning = true
        needsHealthScanAgain = false
        let tracksSnapshot = allTracks
        // A large library is not in memory yet when the check starts from ⌘K or after a backup came back. Checking
        // nothing called every library healthy.
        let readsSongs = isVirtualizedLibraryMode && tracksSnapshot.isEmpty && libraryStats.totalTracks > 0
        let total = readsSongs ? libraryStats.totalTracks : tracksSnapshot.count
        let db = database, generation = activeLibraryGeneration
        let options = HealthScanOptions(
            lowResThresholdPx: preferences.lowResArtworkThresholdPx
        )
        let work = runningWork.begin(String(localized: "Scanning library…"), total: total)
        Task.detached(priority: .userInitiated) { [weak self] in
            let songs = readsSongs ? try? await db.fetchAllTracks() : tracksSnapshot
            let found = songs.flatMap { Self.checkHealth(of: $0, options: options, work: work) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.runningWork.end(work)
                self.isHealthScanning = false
                guard self.activeLibraryGeneration == generation else {
                    // Asked for in the library that is open now, while the check of the one before still ran.
                    if self.needsHealthScanAgain { self.runHealthScan() }
                    return
                }
                guard let found else {
                    self.needsHealthScanAgain = false
                    return
                }
                self.latestHealthReport = found.report
                self.missingTracksCache = found.missing
                if self.needsHealthScanAgain { self.runHealthScan() }
            }
        }
    }

    /// Nil when it was stopped: the answer from before stays, because half a check would call the rest healthy.
    nonisolated static func checkHealth(
        of tracks: [Track], options: HealthScanOptions, work: WorkCounter
    ) -> (report: LibraryHealthReport, missing: [Track])? {
        // Asking every file whether it is still there is what takes long on a drive or a server.
        let fm = FileManager.default
        var missing: [Track] = []
        for (index, track) in tracks.enumerated() {
            if index % 64 == 0 {
                if work.stopRequested { return nil }
                work.set(done: index)
            }
            if track.isOffline || !fm.fileExists(atPath: track.filePath) { missing.append(track) }
        }
        work.set(done: tracks.count)
        let report = LibraryHealthScanner.scan(tracks: tracks, options: options)
        return work.stopRequested ? nil : (report, missing)
    }

    public func showToast(
        _ title: String,
        detail: String? = nil,
        isError: Bool = false,
        symbol: String? = nil,
        file: URL? = nil,
        actionTitle: String? = nil,
        durationSeconds: Double = 3.5,
        action: (@MainActor () -> Void)? = nil
    ) {
        // The first window does the work for all windows. What it has to say belongs where the user is.
        if !isSecondaryWindow, let front = secondaryWindowInFront {
            front.showToast(title, detail: detail, isError: isError, symbol: symbol, file: file,
                            actionTitle: actionTitle, durationSeconds: durationSeconds, action: action)
            if isError { lastErrorTimestamp = Date() }
            return
        }
        if isError {
            lastErrorTimestamp = Date()
            reviewPromptManager.recordSessionError()
        }
        var actionTitle = actionTitle, action = action
        if let file, action == nil {
            actionTitle = String(localized: "Show in Finder")
            action = { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        let item = ToastNotification(title: title, detail: detail, isError: isError, actionTitle: actionTitle, symbol: symbol)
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

        // Long enough to read: a longer message stays longer.
        let reading = min(10, 1.5 + Double(announcement.count) * 0.05)
        hideToast(after: max(1.5, durationSeconds, reading, action == nil ? 0 : 6))
    }

    private func hideToast(after seconds: Double) {
        toastTimer?.cancel()
        toastTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.dismissToast()
        }
    }

    func dismissToast() {
        toastTimer?.cancel()
        toast = nil
        toastActionHandler = nil
    }

    /// While the pointer is on the message, it stays.
    func holdToast(_ isHeld: Bool) {
        guard toast != nil else { return }
        if isHeld { toastTimer?.cancel() } else { hideToast(after: 2) }
    }

    public func triggerToastAction() {
        let handler = toastActionHandler
        dismissToast()
        handler?()
    }

}

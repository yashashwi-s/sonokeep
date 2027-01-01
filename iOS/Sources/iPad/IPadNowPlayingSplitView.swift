import SwiftUI
import SonoKeepCore

// MARK: - Panel Selection

public enum IPadNowPlayingPanel: String, CaseIterable, Identifiable, Sendable, Hashable {
    case upNext
    case savedQueues
    case lyrics
    case harmonic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .upNext: return String(localized: "Up Next")
        case .savedQueues: return String(localized: "Saved Queues")
        case .lyrics: return String(localized: "Lyrics")
        case .harmonic: return String(localized: "Harmonic")
        }
    }

    /// A tab has room for one or two short words.
    var tabTitle: String { self == .savedQueues ? String(localized: "Saved") : title }

    public var systemImage: String {
        switch self {
        case .upNext: return "list.bullet"
        case .savedQueues: return "list.bullet.rectangle"
        case .lyrics: return "quote.bubble"
        case .harmonic: return "dial.medium"
        }
    }
}

// MARK: - Lightweight State & Actions Contract

/// Value snapshot passed into `IPadNowPlayingSplitView` and mini-player bars so views stay
/// decoupled from concrete audio controllers and plug cleanly into `SonoKeepMobileApp`.
public struct IPadNowPlayingState: Sendable, Equatable {
    public var currentTrack: Track?
    public var isPlaying: Bool
    public var isShuffleEnabled: Bool
    public var repeatMode: RepeatMode
    public var currentTime: Double
    public var duration: Double
    public var queue: [Track] {
        didSet { queueMark.value = nil }
    }
    public var currentQueueIndex: Int
    public var savedQueues: [SavedQueue]
    public var activeSavedQueueID: UUID?
    public var telemetry: MobilePlaybackTelemetry
    public var sleepTimerRemainingSeconds: Double?
    public var sleepTimerEndOfSong: Bool
    public var sleepTimerMode: MobileSleepTimerMode = .off
    public var sleepTimerRemainingSongs: Int? = nil
    public var lastPlaybackError: String?
    public var queueError: String?
    public var lyrics: LyricsData?
    public var syncedLines: [SyncedLyricLine]?
    public var isEQEnabled = false
    /// Also for everything else on the Sound page. The words only speak about the equalizer.
    var changesSound = false
    public var isMiniPlayerDismissed: Bool = false
    public var canUndoQueue: Bool = false
    public var canRedoQueue: Bool = false
    public var isMiniPlayerVisible: Bool {
        currentTrack != nil && !isMiniPlayerDismissed
    }
    /// Total number of songs in the queue, whether materialized in `queue` or stripped via `withoutQueue(revision:)`.
    public var queueCount: Int {
        leftOutSongs ?? queue.count
    }
    public var canSkipForward: Bool {
        currentTrack != nil && (currentQueueIndex + 1 < queueCount || repeatMode == .all)
    }
    /// How many songs the queue has when they are left out of `queue`.
    private(set) var leftOutSongs: Int?
    private var queueRevision = 0

    /// Which queue of which player this is, so that a page can keep what it worked out about it. Nothing when unknown.
    struct QueueMark: Sendable, Hashable {
        let player: ObjectIdentifier
        let revision: Int
    }

    /// Two states with the same songs stay equal, whatever their marks say.
    private struct HiddenQueueMark: Sendable, Equatable {
        var value: QueueMark?
        static func == (lhs: Self, rhs: Self) -> Bool { true }
    }

    private var queueMark = HiddenQueueMark()
    var markOfQueue: QueueMark? { queueMark.value }

    /// Strips the materialized `queue` array while keeping its count and revision so `MainShellNowPlayingBridge`
    /// and SwiftUI view diffs on both iPhone and iPad never retain a second reference to a 50,000-song queue
    /// (which would force ~65 MB CoW copies on single-track edits and O(n) element-by-element equality diffs).
    func withoutQueue(revision: Int) -> IPadNowPlayingState {
        var state = self
        state.leftOutSongs = queue.count
        state.queueRevision = revision
        state.queue = []
        return state
    }

    /// Returns the live queue from `playback` when songs were stripped via `withoutQueue(revision:)`,
    /// falling back to `queue` for previews and standalone tests where `playback` is nil or `queue` is populated.
    @MainActor
    func resolvedQueue(from playback: MobilePlaybackController?) -> [Track] {
        if leftOutSongs != nil, let playback {
            return playback.queue
        }
        return queue
    }

    /// Cache key for `IPadDefaultUpNextPanel.QueueRows` that works both for full snapshots and stripped snapshots
    /// backed by a live `MobilePlaybackController`.
    @MainActor
    func resolvedQueueMark(from playback: MobilePlaybackController?) -> QueueMark? {
        if leftOutSongs != nil, let playback {
            return QueueMark(player: ObjectIdentifier(playback), revision: playback.queueRevision)
        }
        return markOfQueue
    }

    public static let empty = IPadNowPlayingState()

    public init(
        currentTrack: Track? = nil,
        isPlaying: Bool = false,
        isShuffleEnabled: Bool = false,
        repeatMode: RepeatMode = .off,
        currentTime: Double = 0,
        duration: Double = 0,
        queue: [Track] = [],
        currentQueueIndex: Int = 0,
        savedQueues: [SavedQueue] = [],
        activeSavedQueueID: UUID? = nil,
        telemetry: MobilePlaybackTelemetry = MobilePlaybackTelemetry(),
        sleepTimerRemainingSeconds: Double? = nil,
        sleepTimerEndOfSong: Bool = false,
        lastPlaybackError: String? = nil
    ) {
        self.currentTrack = currentTrack
        self.isPlaying = isPlaying
        self.isShuffleEnabled = isShuffleEnabled
        self.repeatMode = repeatMode
        self.currentTime = currentTime
        self.duration = duration
        self.queue = queue
        self.currentQueueIndex = currentQueueIndex
        self.savedQueues = savedQueues
        self.activeSavedQueueID = activeSavedQueueID
        self.telemetry = telemetry
        self.sleepTimerRemainingSeconds = sleepTimerRemainingSeconds
        self.sleepTimerEndOfSong = sleepTimerEndOfSong
        self.lastPlaybackError = lastPlaybackError
    }

    @MainActor
    public init(from playback: any MobilePlaybackControlling) {
        let concrete = playback as? MobilePlaybackController
        let eqSettings = concrete?.activeEQSettings
            ?? playback.perRouteEQ.settings(
                for: playback.telemetry.outputRouteKind,
                deviceName: playback.telemetry.outputRouteName
            )
        let isBypassed = concrete?.isEQBypassedForCompare ?? false
        self.init(
            currentTrack: playback.currentTrack,
            isPlaying: playback.isPlaying,
            isShuffleEnabled: concrete?.isShuffleEnabled ?? false,
            repeatMode: concrete?.repeatMode ?? .off,
            currentTime: 0,
            duration: playback.duration,
            queue: playback.queue,
            currentQueueIndex: playback.currentQueueIndex,
            savedQueues: playback.savedQueues,
            activeSavedQueueID: playback.activeSavedQueueID,
            telemetry: playback.telemetry,
            sleepTimerRemainingSeconds: concrete?.clock.sleepTimerRemainingSeconds ?? playback.sleepTimerRemainingSeconds,
            sleepTimerEndOfSong: playback.sleepTimerEndOfSong,
            lastPlaybackError: playback.lastPlaybackError
        )
        sleepTimerMode = concrete?.sleepTimerMode
            ?? (playback.sleepTimerEndOfSong ? .endOfSong : (playback.sleepTimerRemainingSeconds != nil ? .timed : .off))
        sleepTimerRemainingSongs = concrete?.sleepTimerRemainingSongs
        queueError = concrete?.queueError
        lyrics = concrete?.currentLyrics
        syncedLines = concrete?.parsedSyncedLyrics
        isEQEnabled = !isBypassed
            && (eqSettings.isEffectivelyActive || concrete?.toneConsoleSettings.isEffectivelyActive == true)
        changesSound = concrete?.changesSound ?? isEQEnabled
        isMiniPlayerDismissed = concrete?.isMiniPlayerDismissed ?? false
        canUndoQueue = concrete?.canUndoQueueMutation ?? false
        canRedoQueue = concrete?.canRedoQueueMutation ?? false
        queueMark.value = concrete.map { QueueMark(player: ObjectIdentifier($0), revision: $0.queueRevision) }
    }

    public static func formatSleepTimerBadge(
        mode: MobileSleepTimerMode,
        remainingSongs: Int?,
        remainingSeconds: Double?,
        endOfSongFallback: Bool
    ) -> String? {
        if let songs = remainingSongs, songs > 0 {
            return songs == 1 ? String(localized: "1 song") : String(localized: "\(songs) songs")
        }
        switch mode {
        case .endOfSong:
            return String(localized: "End of song")
        case .endOfAlbum:
            return String(localized: "End of album")
        case .endOfQueue:
            return String(localized: "End of queue")
        case .timed:
            if let remaining = remainingSeconds, remaining > 0 {
                return MobileDesignTokens.formatDuration(remaining)
            }
            return String(localized: "Timer")
        case .off:
            if endOfSongFallback {
                return String(localized: "End of song")
            }
            if let remaining = remainingSeconds, remaining > 0 {
                return MobileDesignTokens.formatDuration(remaining)
            }
            return nil
        }
    }

    public var sleepTimerBadgeText: String? {
        Self.formatSleepTimerBadge(
            mode: sleepTimerMode,
            remainingSongs: sleepTimerRemainingSongs,
            remainingSeconds: sleepTimerRemainingSeconds,
            endOfSongFallback: sleepTimerEndOfSong
        )
    }
}

public struct IPadNowPlayingActions {
    public var onTogglePlayPause: () -> Void
    public var onNextTrack: () -> Void
    public var onPreviousTrack: () -> Void
    public var onToggleShuffle: () -> Void
    public var onCycleRepeatMode: () -> Void
    public var onSeek: (Double) -> Void
    public var onSeekRelative: ((Double) -> Void)?
    public var onToggleLove: (Track) -> Void
    public var onOpenEQ: () -> Void
    public var onOpenSleepTimer: () -> Void
    public var onSelectQueueIndex: (Int) -> Void
    public var onMoveQueueItems: (IndexSet, Int) -> Void
    public var onRemoveQueueItems: (IndexSet) -> Void
    public var onClearQueue: (() -> Void)?
    public var onSaveCurrentQueue: (String) -> Void
    public var onSwitchSavedQueue: (UUID) -> Void
    public var onDeleteSavedQueue: (UUID) -> Void
    public var onRenameSavedQueue: ((UUID, String) -> Void)?
    public var onDismissError: (() -> Void)?
    public var onOpenInNewWindow: (() -> Void)?
    public var onShowLibraryWindow: (() -> Void)?
    public var onDismiss: (() -> Void)?
    public var onDismissMiniPlayer: (() -> Void)?

    public init(
        onTogglePlayPause: @escaping () -> Void = {},
        onNextTrack: @escaping () -> Void = {},
        onPreviousTrack: @escaping () -> Void = {},
        onToggleShuffle: @escaping () -> Void = {},
        onCycleRepeatMode: @escaping () -> Void = {},
        onSeek: @escaping (Double) -> Void = { _ in },
        onSeekRelative: ((Double) -> Void)? = nil,
        onToggleLove: @escaping (Track) -> Void = { _ in },
        onOpenEQ: @escaping () -> Void = {},
        onOpenSleepTimer: @escaping () -> Void = {},
        onSelectQueueIndex: @escaping (Int) -> Void = { _ in },
        onMoveQueueItems: @escaping (IndexSet, Int) -> Void = { _, _ in },
        onRemoveQueueItems: @escaping (IndexSet) -> Void = { _ in },
        onClearQueue: (() -> Void)? = nil,
        onSaveCurrentQueue: @escaping (String) -> Void = { _ in },
        onSwitchSavedQueue: @escaping (UUID) -> Void = { _ in },
        onDeleteSavedQueue: @escaping (UUID) -> Void = { _ in },
        onRenameSavedQueue: ((UUID, String) -> Void)? = nil,
        onDismissError: (() -> Void)? = nil,
        onOpenInNewWindow: (() -> Void)? = nil,
        onShowLibraryWindow: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil,
        onDismissMiniPlayer: (() -> Void)? = nil
    ) {
        self.onTogglePlayPause = onTogglePlayPause
        self.onNextTrack = onNextTrack
        self.onPreviousTrack = onPreviousTrack
        self.onToggleShuffle = onToggleShuffle
        self.onCycleRepeatMode = onCycleRepeatMode
        self.onSeek = onSeek
        self.onSeekRelative = onSeekRelative
        self.onToggleLove = onToggleLove
        self.onOpenEQ = onOpenEQ
        self.onOpenSleepTimer = onOpenSleepTimer
        self.onSelectQueueIndex = onSelectQueueIndex
        self.onMoveQueueItems = onMoveQueueItems
        self.onRemoveQueueItems = onRemoveQueueItems
        self.onClearQueue = onClearQueue
        self.onSaveCurrentQueue = onSaveCurrentQueue
        self.onSwitchSavedQueue = onSwitchSavedQueue
        self.onDeleteSavedQueue = onDeleteSavedQueue
        self.onRenameSavedQueue = onRenameSavedQueue
        self.onDismissError = onDismissError
        self.onOpenInNewWindow = onOpenInNewWindow
        self.onShowLibraryWindow = onShowLibraryWindow
        self.onDismiss = onDismiss
        self.onDismissMiniPlayer = onDismissMiniPlayer
    }
}

// MARK: - Spacious iPad Now Playing Split View

/// Why the player was opened. Two places look at it when it appears, in an order SwiftUI does not promise, and a plain
/// object is up to date for both.
private final class PlayerOpening {
    var isForQueue = false
}

/// True iPadOS Now Playing layout: leading artwork, format telemetry, and transport column paired
/// with a live tabbed Up Next / Saved Queues / Synced Lyrics column. Adapts smoothly to narrow
/// Stage Manager windows without clipping or stretched-phone whitespace.
public struct IPadNowPlayingSplitView<
    ArtworkContent: View,
    UpNextContent: View,
    SavedQueuesContent: View,
    LyricsContent: View,
    AirPlayContent: View
>: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions
    @Binding public var selectedPanel: IPadNowPlayingPanel
    public let showWindowControls: Bool
    public let clock: MobilePlaybackClock?

    private let artworkBuilder: (Track?) -> ArtworkContent
    private let upNextBuilder: () -> UpNextContent
    private let savedQueuesBuilder: () -> SavedQueuesContent
    private let lyricsBuilder: (Track?, Double, @escaping (Double) -> Void) -> LyricsContent
    private let airPlayBuilder: () -> AirPlayContent

    @State private var isScrubbing = false
    @State private var isTurningDisc = false
    @State private var scrubbingTime: Double = 0
    @State private var stackedSection: StackedNowPlayingSection = .player
    @State private var isCurrentlySplit = true
    /// The layout on screen, once there is one.
    @State private var shownSplit: Bool?

    private enum StackedNowPlayingSection: String, CaseIterable, Identifiable {
        case player
        case upNext
        case savedQueues
        case lyrics
        case harmonic

        var id: String { rawValue }

        var title: String {
            switch self {
            case .player: return String(localized: "Player")
            case .upNext: return String(localized: "Up Next")
            case .savedQueues: return String(localized: "Saved")
            case .lyrics: return String(localized: "Lyrics")
            case .harmonic: return String(localized: "Harmonic")
            }
        }

        var systemImage: String {
            switch self {
            case .player: return "play.rectangle"
            case .upNext: return "list.bullet"
            case .savedQueues: return "list.bullet.rectangle"
            case .lyrics: return "quote.bubble"
            case .harmonic: return "dial.medium"
            }
        }
    }

    @Environment(\.mobileThemePalette) private var environmentPalette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsWindows
    @Environment(\.mobileStudio) private var studio
    private var listening: StudioListeningPreferences { studio.value.listening }
    private func splitWidth(_ metrics: MobileLayoutMetrics) -> CGFloat {
        let minimum: CGFloat = metrics.supportsPersistentInspector ? 360 : 320
        let width: CGFloat = min(metrics.containerWidth - minimum - 1, max(minimum, metrics.containerWidth * listening.iPadSplitRatio))
        return max(1, width) // behind an open sheet, two columns can stand in a window that is too narrow for them
    }
    @State private var showingInstruments = false
    @State private var reverseSleeve: GroupedAlbum?
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobilePlaybackController) private var playback
    @State private var showingSignalPath = false
    @State private var showingPractice = false
    @State private var showingLivingRoomDisplay = false
    @Environment(\.playerWindowID) private var windowID
    @Environment(IPadWorkspacePresentation.self) private var workspace: IPadWorkspacePresentation?
    @State private var opening = PlayerOpening()

    private var practiceMarkers: IPadPracticeMarkers {
        IPadPracticeMarkers(controller: playback ?? studio.playback, trackID: state.currentTrack?.id)
    }

    public init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        selectedPanel: Binding<IPadNowPlayingPanel>,
        showWindowControls: Bool = true,
        clock: MobilePlaybackClock? = nil,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent,
        @ViewBuilder upNext: @escaping () -> UpNextContent,
        @ViewBuilder savedQueues: @escaping () -> SavedQueuesContent,
        @ViewBuilder lyrics: @escaping (Track?, Double, @escaping (Double) -> Void) -> LyricsContent,
        @ViewBuilder airPlayControl: @escaping () -> AirPlayContent
    ) {
        self.state = state
        self.actions = actions
        self._selectedPanel = selectedPanel
        self.showWindowControls = showWindowControls
        self.clock = clock
        self.artworkBuilder = artwork
        self.upNextBuilder = upNext
        self.savedQueuesBuilder = savedQueues
        self.lyricsBuilder = lyrics
        self.airPlayBuilder = airPlayControl
    }

    /// Preserves the user's chosen artwork stage (e.g. Vinyl or Compact Studio) even when
    /// `oledPureBlackAccessibility` is enabled; `MobileStageTheme` handles the pure `#000000` canvas.
    private var activePlayerSkin: StudioMobilePlayerSkin {
        studio.value.playerSkin
    }

    private var activeStageStyle: StudioStageStyle {
        studio.value.look.stageStyle
    }

    private var activeArtworkSeed: ArtworkColorSeed? {
        (playback ?? studio.playback)?.artworkSeed ?? studio.seed
    }

    private var stageTheme: MobileStageTheme {
        MobileStageTheme(
            settings: studio.value,
            dark: colorScheme == .dark,
            seed: (playback ?? studio.playback)?.artworkSeed ?? studio.seed,
            flags: environmentPalette.studio.accessibility
        )
    }

    private var palette: MobileThemePalette {
        stageTheme.palette
    }

    /// The page colour behind each pane. Clear when the look paints one wash behind the whole player.
    private var paneBackground: Color {
        stageTheme.gradient.isEmpty ? palette.canvasBackground : .clear
    }

    public var body: some View {
        let theme = stageTheme
        ZStack {
            theme.canvas
                .ignoresSafeArea()
            if !theme.gradient.isEmpty {
                LinearGradient(colors: theme.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            GeometryReader { proxy in
                let metrics = MobileLayoutMetrics(size: proxy.size)
                let fitsSplit = metrics.supportsDualPane && metrics.nowPlayingUsesSplitLayout(dynamicTypeSize: dynamicTypeSize)
                // Turning the iPad must not close a sheet of a panel, such as lyrics that are being set in time.
                let useSplit = workspace?.layout(shown: shownSplit, measured: fitsSplit) ?? fitsSplit

                VStack(spacing: 0) {
                    topBar(metrics: metrics)

                    if let error = state.queueError ?? state.lastPlaybackError, !error.isEmpty {
                        errorBanner(error)
                    }

                    if useSplit {
                        HStack(alignment: .top, spacing: 0) {
                            leadingColumn(metrics: metrics, inSplitLayout: true)
                                .frame(width: splitWidth(metrics))
                                .frame(maxHeight: .infinity)

                            Divider()

                            trailingPanelColumn(metrics: metrics)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        stackedColumnLayout(metrics: metrics)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                .background(theme.gradient.isEmpty ? theme.canvas : Color.clear)
                .foregroundStyle(theme.palette.primaryInk)
                .tint(theme.palette.accentTint)
                .environment(\.mobileLayoutMetrics, metrics)
                .environment(\.mobileThemePalette, theme.palette)
                .environment(\.colorScheme, theme.scheme)
                .modifier(WaitsForOpenSheet(waits: useSplit != fitsSplit, workspace: workspace))
                .onChange(of: useSplit, initial: true) { oldSplit, split in
                    isCurrentlySplit = split
                    shownSplit = split
                    if oldSplit == split {
                        let startsOnQueue = workspace?.opensPlayerOnQueue == true
                        opening.isForQueue = startsOnQueue
                        workspace?.opensPlayerOnQueue = false
                        if !split {
                            if startsOnQueue {
                                stackedSection = .upNext
                            } else if selectedPanel == .lyrics || listening.iPadArrangement == .reading || listening.mobileStage == .lyrics {
                                stackedSection = .lyrics
                            } else if selectedPanel == .savedQueues {
                                stackedSection = .savedQueues
                            } else if selectedPanel == .harmonic {
                                stackedSection = .harmonic
                            } else {
                                stackedSection = .player
                            }
                        }
                        return
                    }
                    isScrubbing = false
                    if !split {
                        // Preserve Player front-and-center when narrowing unless user explicitly entered Reading/Lyrics mode.
                        if listening.iPadArrangement == .reading || listening.mobileStage == .lyrics {
                            stackedSection = .lyrics
                            selectedPanel = .lyrics
                        } else {
                            stackedSection = .player
                            if selectedPanel == .lyrics {
                                selectedPanel = .upNext
                            }
                        }
                    }
                    if UIAccessibility.isVoiceOverRunning {
                        UIAccessibility.post(notification: .announcement, argument: wm(split ? "split" : "stacked"))
                    }
                }
                .onChange(of: selectedPanel) { oldPanel, panel in
                    guard !useSplit, oldPanel != panel else { return }
                    switch panel {
                    case .lyrics: stackedSection = .lyrics
                    case .savedQueues: stackedSection = .savedQueues
                    case .harmonic: stackedSection = .harmonic
                    case .upNext:
                        if oldPanel == .lyrics && stackedSection == .lyrics {
                            stackedSection = .player
                        } else if stackedSection != .player {
                            stackedSection = .upNext
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.keyboard)
        .musicHost()
        .sheet(isPresented: $showingPractice) {
            if let controller = playback ?? studio.playback {
                MobileStudyPracticeSheet(controller: controller).mobileSheetTheme()
            }
        }
        .sheet(isPresented: $showingInstruments) {
            if let controller = playback ?? studio.playback {
                MobileReferenceMeterFaces(controller: controller)
                    .mobileSheetTheme()
            }
        }
        .sheet(isPresented: $showingSignalPath) {
            if let controller = playback ?? studio.playback {
                SignalPathSheet(controller: controller).mobileSheetTheme()
            }
        }
        .reverseSleeveSheet($reverseSleeve, store: library)
        .fullScreenCover(isPresented: $showingLivingRoomDisplay) {
            if let controller = playback ?? studio.playback {
                MobileLivingRoomDisplayView(controller: controller)
                    .mobileSheetTheme()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if actions.onDismiss != nil { MobilePreviewBar() } }
        .onChange(of: listening.mobileStage, initial: true) { old, stage in
            // Opened for its queue: the chosen stage must not put the lyrics or the cover in front of it.
            if old == stage, opening.isForQueue || workspace?.opensPlayerOnQueue == true { return }
            if stage == .lyrics {
                selectedPanel = .lyrics
                stackedSection = .lyrics
            } else if old == .lyrics || stage == .linerNotes {
                stackedSection = .player
                selectedPanel = .upNext
            }
        }
        .onChange(of: listening.iPadArrangement, initial: false) { _, arrangement in
            if arrangement == .reading {
                selectedPanel = .lyrics
                stackedSection = .lyrics
            } else if arrangement == .player && listening.mobileStage != .lyrics {
                selectedPanel = .upNext
                stackedSection = .player
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileJumpToPlayingTrack)) { note in
            guard note.isMeant(forWindow: windowID) else { return }
            if !isCurrentlySplit {
                stackedSection = .upNext
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileToggleQueue)) { note in
            guard note.isMeant(forWindow: windowID) else { return }
            toggleQueue()
        }
    }

    private func toggleQueue() {
        if !isCurrentlySplit {
            stackedSection = stackedSection == .upNext ? .player : .upNext
        } else if selectedPanel != .upNext {
            selectedPanel = .upNext
        } else {
            actions.onDismiss?()
        }
    }

    // MARK: - Stacked Compact/Accessibility Layout (Zero Nested ScrollViews)

    private func stackedTabs(symbols: Bool) -> some View {
        Picker("Now Playing View", selection: $stackedSection) {
            ForEach(StackedNowPlayingSection.allCases) { section in
                if symbols {
                    Image(systemName: section.systemImage).accessibilityLabel(section.title).tag(section)
                } else {
                    Text(section.title).tag(section)
                }
            }
        }
        .pickerStyle(.segmented)
    }

    private func stackedColumnLayout(metrics: MobileLayoutMetrics) -> some View {
        VStack(spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize || metrics.containerWidth < 500 {
                    stackedTabs(symbols: true)
                } else {
                    // All segments are equally wide, so one long name in Spanish or French would be cut.
                    ViewThatFits(in: .horizontal) {
                        stackedTabs(symbols: false)
                        stackedTabs(symbols: true)
                    }
                }
            }
            .padding(.horizontal, metrics.horizontalMargin)
            .padding(.vertical, MobileDesignTokens.space12)
            .accessibilityLabel("Now Playing view switcher")
            .onChange(of: stackedSection) { _, next in
                switch next {
                case .player:
                    if selectedPanel == .lyrics {
                        selectedPanel = .upNext
                    }
                case .upNext: selectedPanel = .upNext
                case .savedQueues: selectedPanel = .savedQueues
                case .lyrics: selectedPanel = .lyrics
                case .harmonic: selectedPanel = .harmonic
                }
            }

            Divider()

            Group {
                switch stackedSection {
                case .player:
                    ScrollView {
                        leadingColumnContent(metrics: metrics, inSplitLayout: false)
                            .padding(.horizontal, metrics.horizontalMargin)
                            .padding(.top, MobileDesignTokens.space16)
                            .padding(.bottom, MobileDesignTokens.space24)
                    }
                    .scrollDisabled(isScrubbing || isTurningDisc)
                    .background(paneBackground)
                case .upNext:
                    upNextBuilder()
                case .savedQueues:
                    savedQueuesBuilder()
                case .lyrics:
                    if let clock {
                        IPadClockLyricsBridge(
                            clock: clock,
                            track: state.currentTrack,
                            onSeek: actions.onSeek,
                            builder: lyricsBuilder
                        )
                    } else {
                        lyricsBuilder(state.currentTrack, state.currentTime, actions.onSeek)
                    }
                case .harmonic:
                    harmonicPanelContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(paneBackground)
        }
    }

    // MARK: - Header Bar

    @ViewBuilder
    private func adaptiveTopBarLabel(_ title: LocalizedStringKey, systemImage: String, showLabels: Bool) -> some View {
        if showLabels {
            Label(title, systemImage: systemImage).labelStyle(.titleAndIcon)
        } else {
            Label(title, systemImage: systemImage).labelStyle(.iconOnly)
        }
    }

    @ViewBuilder
    private func topBar(metrics: MobileLayoutMetrics) -> some View {
        let isCompactTopBar = metrics.containerWidth < 720 || dynamicTypeSize.isAccessibilitySize
        let showLabels = metrics.containerWidth >= 780 && !dynamicTypeSize.isAccessibilitySize
        let hasPlaybackController = playback != nil || studio.playback != nil
        HStack(spacing: isCompactTopBar ? MobileDesignTokens.space8 : MobileDesignTokens.space12) {
            if let onDismiss = actions.onDismiss {
                Button {
                    onDismiss()
                } label: {
                    adaptiveTopBarLabel("Done", systemImage: "chevron.down", showLabels: showLabels)
                        .font(.body)
                        .foregroundStyle(palette.accentColor)
                        .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Close Now Playing")
            } else if !showWindowControls {
                Button {
                    MobileDeepLinkSceneRegistry.shared.showLibraryWindow {
                        if let showLib = actions.onShowLibraryWindow {
                            showLib()
                        } else {
                            openWindow(id: MobileWindowID.main)
                        }
                    }
                } label: {
                    adaptiveTopBarLabel("Show Library", systemImage: "rectangle.grid.2x2", showLabels: showLabels)
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Show Library window")
            }

            Text("Now Playing")
                .font(.headline)
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityAddTraits(.isHeader)

            if let controller = playback ?? studio.playback {
                IPadSessionSideBadge(
                    sessionController: controller.albumSessionController,
                    playback: controller,
                    palette: palette
                )
            }

            Spacer(minLength: 4)

            if isCompactTopBar {
                if let track = state.currentTrack, let library {
                    NowPlayingSongMenu(track: track, store: library, ink: palette.primaryInk)
                        .mobilePointerHover(.highlight)
                }

                if hasPlaybackController || (showWindowControls && supportsWindows) {
                    Menu {
                        if hasPlaybackController {
                            Button("Living-Room Display", systemImage: "display") {
                                showingLivingRoomDisplay = true
                            }
                            Button("Reference Instruments", systemImage: "gauge.with.needle") {
                                showingInstruments = true
                            }
                            Button("Practice", systemImage: "repeat") {
                                showingPractice = true
                            }
                        }
                        if showWindowControls && supportsWindows {
                            Divider()
                            Button("Open in Window", systemImage: "macwindow.badge.plus") {
                                if let custom = actions.onOpenInNewWindow {
                                    custom()
                                } else {
                                    openWindow(id: MobileWindowID.nowPlaying)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "wrench.and.screwdriver") // the song menu beside it has the dots
                            .frame(width: MobileDesignTokens.minTapTarget, height: MobileDesignTokens.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("More Now Playing tools")
                }
            } else {
                if hasPlaybackController {
                    Button { showingLivingRoomDisplay = true } label: {
                        adaptiveTopBarLabel("Living-Room Display", systemImage: "display",
                                            showLabels: showLabels && metrics.containerWidth >= 1040)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Living-Room Display")
                    .accessibilityHint("Full-screen display with a large cover, live lyrics and sound levels.")
                    .help("Living-Room Display")

                    Button { showingInstruments = true } label: {
                        Image(systemName: "gauge.with.needle").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Reference Instruments")
                    .help("Reference Instruments")

                    Button { showingPractice = true } label: {
                        adaptiveTopBarLabel("Practice", systemImage: "repeat",
                                            showLabels: showLabels && metrics.containerWidth >= 880)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Practice")
                    .accessibilityHint("Set a loop, change speed and pitch preservation, or manage bookmarks.")
                    .help("Practice")
                }

                if let track = state.currentTrack, let library {
                    NowPlayingSongMenu(track: track, store: library, ink: palette.primaryInk)
                        .mobilePointerHover(.highlight)
                }

                if showWindowControls && supportsWindows {
                    Button {
                        if let custom = actions.onOpenInNewWindow {
                            custom()
                        } else {
                            openWindow(id: MobileWindowID.nowPlaying)
                        }
                    } label: {
                        adaptiveTopBarLabel("Open in Window", systemImage: "macwindow.badge.plus", showLabels: showLabels)
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Open Now Playing in a separate window")
                }
            }
        }
        .padding(.horizontal, metrics.horizontalMargin)
        .padding(.vertical, MobileDesignTokens.space12)
        .background(paneBackground)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private func errorBanner(_ message: String) -> some View {
        let canSkip = state.queueError == nil && state.canSkipForward && state.queueCount > 1
        return HStack(spacing: MobileDesignTokens.space8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.criticalColor)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(palette.criticalColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if canSkip {
                Button("Skip") {
                    actions.onNextTrack()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .mobilePointerHover(.highlight)
            }
            if let dismiss = actions.onDismissError {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Dismiss error")
            }
        }
        .padding(.horizontal, MobileDesignTokens.space16)
        .padding(.vertical, MobileDesignTokens.space8)
        .background(palette.surfaceBackground)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    // MARK: - Leading Column (Artwork + Telemetry + Transport)

    private func leadingColumn(metrics: MobileLayoutMetrics, inSplitLayout: Bool) -> some View {
        let verticalPadding = metrics.containerHeight < 860 ? MobileDesignTokens.space12 : MobileDesignTokens.space20
        return GeometryReader { area in
            ScrollView {
                VStack(spacing: 0) {
                    if metrics.containerHeight >= 980 {
                        Spacer(minLength: MobileDesignTokens.space12)
                        leadingColumnContent(metrics: metrics, inSplitLayout: inSplitLayout)
                        Spacer(minLength: MobileDesignTokens.space32)
                        Spacer(minLength: 0)
                    } else {
                        Spacer(minLength: 0)
                        leadingColumnContent(metrics: metrics, inSplitLayout: inSplitLayout)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, inSplitLayout ? 24 : metrics.horizontalMargin)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .background(paneBackground)
            // A vertical move changes scrubbing precision. Keep the scroll view stationary
            // while the timeline owns a finger or Pencil drag.
            .scrollDisabled(isScrubbing || isTurningDisc)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder
    private func leadingColumnContent(metrics: MobileLayoutMetrics, inSplitLayout: Bool) -> some View {
        let width = inSplitLayout ? splitWidth(metrics) : metrics.containerWidth
        let available = max(1, width - 2 * metrics.horizontalMargin)
        let artworkEdge = min(available, metrics.nowPlayingArtworkSize(inSplitLayout: inSplitLayout))
        let stackSpacing = metrics.containerHeight < 860 ? MobileDesignTokens.space12 : MobileDesignTokens.space16
        let usesBespokeStage = listening.mobileStage != .linerNotes
            && (activePlayerSkin != .compactStudio || activeStageStyle == .reelToReel || activeStageStyle == .cassetteDeck || activeStageStyle == .jogDisc)
            && activeStageStyle != .standard
        let liveImage = (playback ?? studio.playback)?.currentArtworkImage
        let gesturePrefs = (playback ?? studio.playback)?.gesturePreferences ?? MobileGesturePreferences()

        VStack(spacing: stackSpacing) {
            if listening.mobileStage == .linerNotes, let track = state.currentTrack {
                MobileLinerNotes(track: track)
                trackMetadataHeader
            } else if usesBespokeStage {
                bespokeIPadStageHeader(
                    available: available,
                    paneHeight: metrics.containerHeight,
                    artworkEdge: artworkEdge,
                    liveImage: liveImage,
                    gesturePreferences: gesturePrefs
                )
            } else {
                styledArtwork(edge: artworkEdge, available: available, metrics: metrics)
                    .modifier(ArtworkGestures(
                        preferences: gesturePrefs,
                        perform: performIPadArtworkAction
                    ))
                    .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
                if activePlayerSkin == .compactStudio { technicalTelemetryGrid }
                trackMetadataHeader
            }

            if let track = state.currentTrack {
                // The signal path button below already names the format and the output.
                MobilePlayerBadges(track: track, telemetry: state.telemetry,
                                   technical: activePlayerSkin == .compactStudio || playback != nil || studio.playback != nil)
            }

            // Analytical spectrum, goniometer, waterfall & dBFS levels are 100% Free across every skin (matching NowPlayingView).
            if studio.value.meters {
                if let controller = playback ?? studio.playback {
                    MobileInlineAnalyticalLab(
                        controller: controller,
                        face: studio.value.look.meterFace,
                        palette: studio.value.spectrogramPalette,
                        hasStudioPass: studio.owned || studio.isLockedPreview,
                        isCovered: showingLivingRoomDisplay,
                        onOpenReferenceLab: { showingInstruments = true }
                    )
                } else {
                    MobileSpectrum(levels: true, isCovered: showingLivingRoomDisplay)
                }
            }

            if playback != nil || studio.playback != nil {
                let badge = signalBadge
                Button { showingSignalPath = true } label: {
                    Label(badge.isEmpty || stageNamesFormat ? String(localized: "Signal Path") : badge, systemImage: "waveform.path")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(palette.accentSoftFill, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Signal Path")
                .accessibilityValue(badge)
                .mobilePointerHover(.highlight)
            }

            if let clock {
                IPadClockScrubberView(
                    clock: clock,
                    trackID: state.currentTrack?.id,
                    markers: practiceMarkers,
                    fallbackDuration: max(state.duration, state.currentTrack?.effectiveDurationSeconds ?? 0),
                    isDisabled: state.currentTrack == nil,
                    onSeek: actions.onSeek,
                    isScrubbing: $isScrubbing
                )
                .onDisappear { isScrubbing = false }
            } else {
                scrubberSection
            }

            transportControls

            utilityActionsRow
        }
    }

    /// The format of the song. The output button below already names the output.
    private var signalBadge: String {
        var telemetry = state.telemetry
        telemetry.outputRouteName = ""
        return telemetry.formattedBadge
    }

    /// These looks already print the format next to the title.
    private var stageNamesFormat: Bool {
        guard listening.mobileStage != .linerNotes else { return false }
        switch activeStageStyle {
        case .editorialSplit, .minimalistPrint: return true
        case .reelToReel, .cassetteDeck, .jogDisc: return false
        case .standard, .vinylStage: return activePlayerSkin == .compactStudio
        }
    }

    private func changeOrder(_ change: () -> Void) {
        if let workspace { workspace.changeOrder(of: playback ?? studio.playback, change) } else { change() }
    }

    private func performIPadArtworkAction(_ action: MobileArtworkGestureAction, previous: Bool) {
        switch action {
        case .none:
            break
        case .nextPreviousTrack:
            // The Next button is off after the last song. Swiping the cover would stop the music there.
            if !previous, let controller = playback ?? studio.playback {
                let hasNext = controller.artworkSwipeNavigatesAlbums
                    ? controller.nextAlbumIndex != nil : controller.hasSongToSkipTo
                guard hasNext else { return }
            }
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            if let controller = playback ?? studio.playback, controller.artworkSwipeNavigatesAlbums {
                Task {
                    if previous { await controller.previousAlbum() } else { await controller.nextAlbum() }
                }
            } else if previous {
                actions.onPreviousTrack()
            } else {
                actions.onNextTrack()
            }
        case .playPause:
            actions.onTogglePlayPause()
        case .toggleLyrics:
            if isCurrentlySplit {
                selectedPanel = (selectedPanel == .lyrics) ? .upNext : .lyrics
            } else if stackedSection == .lyrics {
                stackedSection = .player
            } else {
                selectedPanel = .lyrics
                stackedSection = .lyrics
            }
        case .showSignalPath:
            showingSignalPath = true
        case .loveTrack:
            if let track = state.currentTrack {
                actions.onToggleLove(track)
            }
        case .addBookmark:
            if let ctrl = playback ?? studio.playback {
                let pos = ctrl.currentTime
                Task {
                    if let workspace {
                        await workspace.addBookmark(at: pos, in: ctrl)
                    } else {
                        _ = await ctrl.addBookmark(at: pos)
                    }
                }
            }
        }
    }

    private func stageCover(edge: CGFloat, liveImage: UIImage?, gesturePreferences: MobileGesturePreferences) -> some View {
        framedIPadArtwork(edge: edge, cornerRadius: palette.radius, liveImage: liveImage)
            .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
            .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
    }

    /// The width a machine and the cover share when they stand one above the other, or nil when side by side is larger.
    /// A tall pane, as on an upright iPad, would otherwise stay half empty around two small pictures.
    private func stackedStageWidth(available: CGFloat, paneHeight: CGFloat, stageRatio: CGFloat) -> CGFloat? {
        guard !dynamicTypeSize.isAccessibilitySize else { return nil }
        // Title, badges, timeline, buttons and the header above need about this much.
        let reserved: CGFloat = studio.value.meters ? 790 : 620
        let edge = min(available, (paneHeight - reserved) / (1 + stageRatio))
        let sideBySide = (min(available, 860) - 16) * 0.62
        return edge >= 240 && edge > sideBySide ? edge.rounded(.down) : nil
    }

    @ViewBuilder
    private func bespokeIPadStageHeader(
        available: CGFloat,
        paneHeight: CGFloat,
        artworkEdge: CGFloat,
        liveImage: UIImage?,
        gesturePreferences: MobileGesturePreferences
    ) -> some View {
        let hairline = 1.0 / max(1.0, displayScale)
        switch activeStageStyle {
        case .reelToReel:
            if let edge = stackedStageWidth(available: available, paneHeight: paneHeight, stageRatio: 304.0 / 480) {
                VStack(spacing: 16) {
                    MobileOpenReelStage(controller: playback ?? studio.playback, isCovered: showingLivingRoomDisplay).frame(width: edge)
                    stageCover(edge: edge, liveImage: liveImage, gesturePreferences: gesturePreferences)
                }
            } else if available >= 360 && !dynamicTypeSize.isAccessibilitySize {
                let width = min(available, 860)
                let side = (width - 16) * 0.38
                HStack(spacing: 16) {
                    MobileOpenReelStage(controller: playback ?? studio.playback, isCovered: showingLivingRoomDisplay)
                        .frame(width: (width - 16) * 0.62)
                    framedIPadArtwork(edge: side, cornerRadius: palette.radius, liveImage: liveImage)
                        .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                        .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
                }
            } else {
                framedIPadArtwork(edge: artworkEdge, cornerRadius: palette.radius, liveImage: liveImage)
                    .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                    .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
            }
            trackMetadataHeader

        case .standard:
            EmptyView()

        case .editorialSplit:
            if available >= 620 && !dynamicTypeSize.isAccessibilitySize {
                let splitArtEdge = max(160, min(available * 0.52, artworkEdge + 40, 380))
                HStack(alignment: .center, spacing: 24) {
                    framedIPadArtwork(edge: splitArtEdge, cornerRadius: palette.radius, liveImage: liveImage)
                        .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                        .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
                    iPadEditorialMetadata(hairline: hairline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    stageCover(edge: artworkEdge, liveImage: liveImage, gesturePreferences: gesturePreferences)
                        .frame(maxWidth: .infinity, alignment: .center)
                    iPadEditorialMetadata(hairline: hairline)
                }
            }

        case .vinylStage:
            let stageW = max(180, min(560, available, max(220, artworkEdge * 1.48)))
            VStack(spacing: 16) {
                iPadVinylStageArtwork(width: stageW, liveImage: liveImage)
                    .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                    .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }

                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Text(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? String(localized: "Not Playing"))
                            .font(palette.headingFont(.title3, baseSize: 22))
                            .foregroundStyle(palette.primaryInk)
                            .multilineTextAlignment(.center)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        iPadLoveButton
                        Spacer(minLength: 0)
                    }
                    if let track = state.currentTrack {
                        let artist = MobileDesignTokens.artistDisplayName(for: track)
                        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                        MobileCreditLine(text: album.isEmpty ? artist : "\(artist) · \(album)", alignment: .center)
                            .font(palette.bodyFont(.subheadline, baseSize: 16))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
            }

        case .minimalistPrint:
            let printEdge = max(160, min(520, available, max(200, artworkEdge + 36)))
            let spec = iPadAudioSpecLine
            let stackSpec = available < 360 || dynamicTypeSize.isAccessibilitySize
            VStack(spacing: 0) {
                framedIPadArtwork(edge: printEdge, cornerRadius: palette.radius, liveImage: liveImage)
                    .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                    .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
                    .padding(.bottom, 12)

                Rectangle()
                    .fill(palette.separator)
                    .frame(height: max(hairline, 0.5))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? String(localized: "Not Playing"))
                                .font(palette.headingFont(.title3, baseSize: 20))
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            if let track = state.currentTrack {
                                Text(MobileDesignTokens.artistDisplayName(for: track))
                                    .font(palette.bodyFont(.callout, baseSize: 16))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if !stackSpec && !spec.isEmpty {
                            Text(spec)
                                .font(palette.technicalFont(.caption, baseSize: 12))
                                .monospacedDigit()
                                .foregroundStyle(palette.secondaryInk)
                                .multilineTextAlignment(.trailing)
                        }

                        iPadLoveButton
                    }

                    if stackSpec && !spec.isEmpty {
                        Text(spec)
                            .font(palette.technicalFont(.caption, baseSize: 12))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
                .background(palette.surfaceBackground)
            }

        case .cassetteDeck:
            let albumDuration = state.currentTrack.flatMap { library?.album(containing: $0.id)?.totalDurationSeconds }
            if let edge = stackedStageWidth(available: available, paneHeight: paneHeight, stageRatio: 318.0 / 500) {
                VStack(spacing: 16) {
                    MobileCassetteDeckStage(controller: playback ?? studio.playback, programSeconds: albumDuration,
                                            isCovered: showingLivingRoomDisplay)
                        .frame(width: edge)
                    stageCover(edge: edge, liveImage: liveImage, gesturePreferences: gesturePreferences)
                }
            } else if available >= 360 && !dynamicTypeSize.isAccessibilitySize {
                let width = min(available, 860)
                let side = (width - 16) * 0.36
                HStack(spacing: 16) {
                    MobileCassetteDeckStage(
                        controller: playback ?? studio.playback,
                        programSeconds: albumDuration,
                        isCovered: showingLivingRoomDisplay
                    )
                    .frame(width: (width - 16) * 0.64)
                    framedIPadArtwork(edge: side, cornerRadius: palette.radius, liveImage: liveImage)
                        .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                        .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
                }
            } else {
                VStack(spacing: 12) {
                    MobileCassetteDeckStage(
                        controller: playback ?? studio.playback,
                        programSeconds: albumDuration,
                        isCovered: showingLivingRoomDisplay
                    )
                    .frame(maxWidth: min(available, 420))
                    framedIPadArtwork(edge: min(artworkEdge, 140), cornerRadius: palette.radius, liveImage: liveImage)
                        .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                        .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
                }
            }
            trackMetadataHeader

        case .jogDisc:
            let activeController = playback ?? studio.playback
            if let edge = stackedStageWidth(available: available, paneHeight: paneHeight, stageRatio: 388.0 / 340) {
                VStack(spacing: 16) {
                    MobileJogDiscStage(
                        controller: activeController,
                        externalTime: clock?.currentTime ?? state.currentTime,
                        externalDuration: max(state.duration, state.currentTrack?.effectiveDurationSeconds ?? 0),
                        externalIsPlaying: state.isPlaying,
                        externalTrack: state.currentTrack,
                        isCovered: showingLivingRoomDisplay,
                        onScrubbingChanged: { isTurningDisc = $0 },
                        onSeek: actions.onSeek
                    )
                    .frame(width: edge)
                    stageCover(edge: edge, liveImage: liveImage, gesturePreferences: gesturePreferences)
                }
            } else if available >= 360 && !dynamicTypeSize.isAccessibilitySize {
                let width = min(available, 860)
                let discWidth = min(320, (width - 16) * 0.56)
                let side = min(artworkEdge, (width - 16) * 0.40)
                HStack(spacing: 16) {
                    MobileJogDiscStage(
                        controller: activeController,
                        externalTime: clock?.currentTime ?? state.currentTime,
                        externalDuration: max(state.duration, state.currentTrack?.effectiveDurationSeconds ?? 0),
                        externalIsPlaying: state.isPlaying,
                        externalTrack: state.currentTrack,
                        isCovered: showingLivingRoomDisplay,
                        onScrubbingChanged: { isTurningDisc = $0 },
                        onSeek: actions.onSeek
                    )
                    .frame(width: discWidth)
                    framedIPadArtwork(edge: side, cornerRadius: palette.radius, liveImage: liveImage)
                        .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                        .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
                }
            } else {
                VStack(spacing: 12) {
                    MobileJogDiscStage(
                        controller: activeController,
                        externalTime: clock?.currentTime ?? state.currentTime,
                        externalDuration: max(state.duration, state.currentTrack?.effectiveDurationSeconds ?? 0),
                        externalIsPlaying: state.isPlaying,
                        externalTrack: state.currentTrack,
                        isCovered: showingLivingRoomDisplay,
                        onScrubbingChanged: { isTurningDisc = $0 },
                        onSeek: actions.onSeek
                    )
                    .frame(maxWidth: min(available, 320))
                    framedIPadArtwork(edge: min(artworkEdge, 140), cornerRadius: palette.radius, liveImage: liveImage)
                        .modifier(ArtworkGestures(preferences: gesturePreferences, perform: performIPadArtworkAction))
                        .mobileSleeveCorner(track: state.currentTrack, store: library) { reverseSleeve = $0 }
                }
            }
            trackMetadataHeader
        }
    }

    private var iPadAudioSpecLine: String {
        guard let track = state.currentTrack else { return "" }
        let codec = state.telemetry.codecName.trimmingCharacters(in: .whitespacesAndNewlines)
        let format = codec.isEmpty ? track.format.displayName : codec
        let bits = state.telemetry.bitDepth > 0 ? state.telemetry.bitDepth : (track.storedBitDepth ?? 0)
        let rate = state.telemetry.sampleRateHz > 0 ? state.telemetry.sampleRateHz : track.sampleRate
        var parts: [String] = []
        if !format.isEmpty { parts.append(format) }
        if bits > 0 { parts.append("\(bits)-bit") }
        if rate > 0 { parts.append(MobileDesignTokens.formatSampleRate(hz: rate)) }
        return parts.joined(separator: " · ")
    }

    private func iPadEditorialMetadata(hairline: CGFloat) -> some View {
        let spec = iPadAudioSpecLine
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? String(localized: "Not Playing"))
                        .font(palette.headingFont(.title2, baseSize: 24))
                        .tracking(palette.studio.typography == .system ? -0.35 : 0)
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                    if let track = state.currentTrack {
                        Text(MobileDesignTokens.artistDisplayName(for: track))
                            .font(palette.bodyFont(.body, baseSize: 17))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(2)
                        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !album.isEmpty {
                            Text(album)
                                .font(palette.captionFont(.subheadline, baseSize: 15))
                                .foregroundStyle(palette.tertiaryInk)
                                .lineLimit(2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                iPadLoveButton
            }
            if !spec.isEmpty {
                Rectangle()
                    .fill(palette.separator)
                    .frame(height: max(hairline, 0.5))
                Text(spec)
                    .font(palette.technicalFont(.caption, baseSize: 12))
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }

    @ViewBuilder
    private var iPadLoveButton: some View {
        if studio.value.badges.love, let track = state.currentTrack {
            Button {
                MobileHaptics.loveToggled(isLoved: !track.isLoved, reduceMotion: reduceMotion)
                if reduceMotion {
                    actions.onToggleLove(track)
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        actions.onToggleLove(track)
                    }
                }
            } label: {
                Image(systemName: track.isLoved ? "heart.fill" : "heart")
                    .font(.title3)
                    .foregroundStyle(track.isLoved ? palette.accentColor : palette.secondaryInk)
                    .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                    .contentShape(Rectangle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .accessibilityLabel(track.isLoved ? "Remove from Loved" : "Love Song")
            .accessibilityValue(track.isLoved ? "Loved" : "Not loved")
        }
    }

    private func iPadVinylStageArtwork(width: CGFloat, liveImage: UIImage?) -> some View {
        MobileVinylStageArtwork(
            stageWidth: width,
            isPlaying: state.isPlaying && !showingLivingRoomDisplay,
            artworkPrimary: activeArtworkSeed?.primary,
            accentColor: palette.studio.accent.fill
        ) {
            if let liveImage {
                Image(uiImage: liveImage)
                    .resizable()
                    .scaledToFill()
            } else {
                artworkBuilder(state.currentTrack)
            }
        }
        .accessibilityLabel(artworkAccessibilityLabel)
    }

    @ViewBuilder
    private func styledArtwork(edge: CGFloat, available: CGFloat, metrics: MobileLayoutMetrics) -> some View {
        let liveImage = (playback ?? studio.playback)?.currentArtworkImage
        switch activePlayerSkin {
        case .editorial, .oledPureBlack, .daylightPaper:
            framedIPadArtwork(edge: edge, cornerRadius: palette.radius, liveImage: liveImage)

        case .vinylTurntable:
            MobileVinylPlatter(
                image: liveImage,
                diameter: edge,
                playing: state.isPlaying,
                isCovered: showingLivingRoomDisplay
            )
            .accessibilityLabel(artworkAccessibilityLabel)

        case .compactStudio:
            let consoleEdge = max(120, min(edge - 88, 220))
            framedIPadArtwork(edge: consoleEdge, cornerRadius: palette.radius, liveImage: liveImage)

        case .ultraBlur:
            let fullBleedEdge = min(
                max(150, metrics.containerHeight - 390),
                min(edge + 2 * metrics.horizontalMargin, 440),
                available
            )
            framedIPadArtwork(edge: fullBleedEdge, cornerRadius: palette.radius, liveImage: liveImage)
        }
    }

    private func framedIPadArtwork(edge: CGFloat, cornerRadius: CGFloat, liveImage: UIImage?) -> some View {
        MobileFramedArtwork(
            style: studio.value.artworkFrame,
            slotSize: edge,
            cleanCornerRadius: cornerRadius,
            artworkPrimary: activeArtworkSeed?.primary,
            accentColor: palette.studio.accent.fill
        ) {
            if let liveImage {
                Image(uiImage: liveImage)
                    .resizable()
                    .scaledToFill()
            } else {
                artworkBuilder(state.currentTrack)
            }
        }
        .frame(width: edge, height: edge)
        .accessibilityLabel(artworkAccessibilityLabel)
    }

    private var artworkAccessibilityLabel: String {
        guard let track = state.currentTrack else {
            return String(localized: "No song selected")
        }
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !album.isEmpty {
            return String(localized: "Album artwork for \(album)")
        }
        return String(localized: "Artwork for \(MobileDesignTokens.trackDisplayTitle(for: track))")
    }

    private var technicalTelemetryGrid: some View {
        let codec = state.telemetry.codecName.isEmpty
            ? (state.currentTrack?.format.displayName ?? "–")
            : state.telemetry.codecName
        // Until the engine reports the stream, the tags of the file already say this much.
        let bits = state.telemetry.bitDepth > 0 ? state.telemetry.bitDepth : (state.currentTrack?.storedBitDepth ?? 0)
        let rate = state.telemetry.sampleRateHz > 0 ? state.telemetry.sampleRateHz : (state.currentTrack?.sampleRate ?? 0)
        let resolution = [
            bits > 0 ? "\(bits)-bit" : nil,
            rate > 0 ? MobileDesignTokens.formatSampleRate(hz: rate).replacingOccurrences(of: " ", with: "\u{00A0}") : nil,
        ].compactMap { $0 }.joined(separator: "\u{00A0}/ ")
        let replayGain = state.telemetry.replayGainDB.map { shownNumber("%+.1f dB", $0) } ?? String(localized: "Off")

        return LazyVGrid(
            columns: [GridItem(.flexible()), GridItem(.flexible())],
            alignment: .leading,
            spacing: MobileDesignTokens.space8
        ) {
            telemetryCell(label: "Format", value: codec)
            telemetryCell(label: "Resolution", value: resolution.isEmpty ? "–" : resolution)
            telemetryCell(label: "Output", value: state.telemetry.outputRouteName)
            telemetryCell(label: "Loudness", value: replayGain)
        }
        .padding(MobileDesignTokens.space12)
        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: MobileDesignTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MobileDesignTokens.cardRadius, style: .continuous)
                .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth)
        )
    }

    private func telemetryCell(label: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(MobileDesignTokens.technicalLabelFont)
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(MobileDesignTokens.telemetryFont)
                .foregroundStyle(palette.primaryInk)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var trackMetadataHeader: some View {
        HStack(alignment: .top, spacing: MobileDesignTokens.space12) {
            VStack(alignment: .leading, spacing: MobileDesignTokens.space4) {
                Text(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? String(localized: "Not Playing"))
                    .font(MobileDesignTokens.trackTitleFont)
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

                if let track = state.currentTrack {
                    let artist = MobileDesignTokens.artistDisplayName(for: track)
                    let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                    MobileCreditLine(text: album.isEmpty ? artist : "\(artist) · \(album)")
                        .font(MobileDesignTokens.rowSubtitleFont)
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    Text("Choose a song or album to begin playback.")
                        .font(MobileDesignTokens.rowSubtitleFont)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if studio.value.badges.love, let track = state.currentTrack {
                Button {
                    MobileHaptics.loveToggled(isLoved: !track.isLoved, reduceMotion: reduceMotion)
                    if reduceMotion {
                        actions.onToggleLove(track)
                    } else {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            actions.onToggleLove(track)
                        }
                    }
                } label: {
                    Image(systemName: track.isLoved ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(track.isLoved ? palette.accentColor : palette.secondaryInk)
                        .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        .contentShape(Rectangle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel(track.isLoved ? "Remove from Loved" : "Love Song")
                .accessibilityValue(track.isLoved ? "Loved" : "Not loved")
            }
        }
    }

    private var scrubberSection: some View {
        let effectiveDuration = max(state.duration, state.currentTrack?.effectiveDurationSeconds ?? 0, 0)
        let markers = practiceMarkers
        let displayedTime = isScrubbing ? scrubbingTime : min(max(0, state.currentTime), effectiveDuration)
        let binding = Binding<Double>(
            get: { displayedTime },
            set: { newValue in
                scrubbingTime = newValue
            }
        )

        return VStack(spacing: MobileDesignTokens.space4) {
            StudioTimeline(
                value: binding,
                in: 0...max(effectiveDuration, 0.001),
                abLoopStart: markers.start, abLoopEnd: markers.end,
                bookmarkPositions: markers.bookmarks,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if editing {
                        scrubbingTime = state.currentTime
                    }
                },
                onCommit: { target in
                    actions.onSeek(min(effectiveDuration, max(0, target)))
                }
            )
            .disabled(state.currentTrack == nil || effectiveDuration <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityHint("Drag with a finger or Apple Pencil. Move away from the timeline for finer control.")
            .accessibilityAdjustableAction { direction in
                actions.onSeek(min(effectiveDuration, max(0, displayedTime + (direction == .increment ? 15 : -15))))
            }
            .accessibilityValue(
                "\(MobileDesignTokens.formatDuration(displayedTime)) of \(MobileDesignTokens.formatDuration(effectiveDuration))\(markers.spokenSummary)"
            )

            HStack {
                Text(MobileDesignTokens.formatDuration(displayedTime))
                    .font(MobileDesignTokens.timestampFont)
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(MobileDesignTokens.formatRemainingDuration(current: displayedTime, total: effectiveDuration))
                    .font(MobileDesignTokens.timestampFont)
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(.horizontal, 9) // as far in as the timeline's own ends
        }
    }

    private var transportControls: some View {
        HStack(spacing: 0) {
            Button {
                changeOrder(actions.onToggleShuffle)
            } label: {
                Image(systemName: "shuffle")
                    .font(.body)
                    .foregroundStyle(state.isShuffleEnabled ? palette.accentColor : palette.secondaryInk)
                    .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.highlight)
            .background(state.isShuffleEnabled ? palette.accentSoftFill : .clear, in: Circle())
            .accessibilityLabel(state.isShuffleEnabled ? "Shuffle on" : "Shuffle off")
            .accessibilityAddTraits(state.isShuffleEnabled ? [.isSelected] : [])

            Spacer(minLength: 0)

            Button {
                actions.onPreviousTrack()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.title2)
                    .frame(minWidth: 48, minHeight: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.lift)
            .accessibilityLabel("Previous track")

            Spacer(minLength: 0)

            Button {
                actions.onTogglePlayPause()
            } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title)
                    .frame(width: 60, height: 60)
            }
            .buttonStyle(.borderedProminent)
            .mobileProminentButtonTint()
            .buttonBorderShape(.circle)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.lift)
            .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

            Spacer(minLength: 0)

            Button {
                actions.onNextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title2)
                    .frame(minWidth: 48, minHeight: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!state.canSkipForward)
            .mobilePointerHover(.lift)
            .accessibilityLabel("Next track")

            Spacer(minLength: 0)

            Button {
                changeOrder(actions.onCycleRepeatMode)
            } label: {
                Image(systemName: state.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.body)
                    .foregroundStyle(state.repeatMode == .off ? palette.secondaryInk : palette.accentColor)
                    .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state.currentTrack == nil)
            .mobilePointerHover(.highlight)
            .background(state.repeatMode == .off ? .clear : palette.accentSoftFill, in: Circle())
            .accessibilityLabel(state.repeatMode == .off ? "Repeat off" : (state.repeatMode == .one ? "Repeat current song" : "Repeat queue"))
            .accessibilityAddTraits(state.repeatMode == .off ? [] : [.isSelected])
        }
        .frame(maxWidth: 390)
        .padding(.vertical, MobileDesignTokens.space4)
    }

    private var utilityActionsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MobileDesignTokens.space12) {
                airPlaySlot(fullWidth: false)
                eqButton(fullWidth: false)
                sleepTimerButton(fullWidth: false)
            }
            VStack(spacing: MobileDesignTokens.space8) {
                airPlaySlot(fullWidth: true)
                eqButton(fullWidth: true)
                sleepTimerButton(fullWidth: true)
            }
        }
    }

    private func airPlaySlot(fullWidth: Bool) -> some View {
        airPlayBuilder()
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: MobileDesignTokens.minTapTarget)
    }

    private func eqButton(fullWidth: Bool) -> some View {
        Button {
            actions.onOpenEQ()
        } label: {
            Label(state.isEQEnabled ? "EQ On" : "EQ", systemImage: "slider.horizontal.3")
                .font(.subheadline)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .modifier(PlayerUtilityCapsule(isActive: state.changesSound))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Per-output equalizer")
        .accessibilityValue(state.isEQEnabled ? "Enabled" : "Off")
    }

    @ViewBuilder
    private func sleepTimerButton(fullWidth: Bool) -> some View {
        if let clock {
            IPadClockSleepTimerButton(
                clock: clock,
                sleepTimerMode: state.sleepTimerMode,
                sleepTimerRemainingSongs: state.sleepTimerRemainingSongs,
                sleepTimerEndOfSong: state.sleepTimerEndOfSong,
                fullWidth: fullWidth,
                onTap: actions.onOpenSleepTimer
            )
        } else {
            let isActive = state.sleepTimerBadgeText != nil
            Button {
                actions.onOpenSleepTimer()
            } label: {
                Label(
                    state.sleepTimerBadgeText ?? String(localized: "Sleep"),
                    systemImage: isActive ? "moon.zzz.fill" : "moon.zzz"
                )
                .font(.subheadline.monospacedDigit())
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .modifier(PlayerUtilityCapsule(isActive: isActive))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sleep timer")
            .accessibilityValue(state.sleepTimerBadgeText ?? String(localized: "Off"))
        }
    }

    // MARK: - Trailing Column (Up Next / Saved Queues / Synced Lyrics)

    private func panelTabs(symbols: Bool) -> some View {
        Picker("Now Playing Panel", selection: $selectedPanel) {
            ForEach(IPadNowPlayingPanel.allCases) { panel in
                if symbols {
                    Image(systemName: panel.systemImage).accessibilityLabel(panel.title).tag(panel)
                } else {
                    Text(panel.tabTitle).tag(panel)
                }
            }
        }
        .pickerStyle(.segmented)
    }

    private func trailingPanelColumn(metrics: MobileLayoutMetrics) -> some View {
        VStack(spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize || metrics.containerWidth < 720 {
                    panelTabs(symbols: true)
                } else {
                    ViewThatFits(in: .horizontal) {
                        panelTabs(symbols: false)
                        panelTabs(symbols: true)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, MobileDesignTokens.space12)
            .accessibilityLabel("Now Playing side panel")

            Divider()

            Group {
                switch selectedPanel {
                case .upNext:
                    upNextBuilder()
                case .savedQueues:
                    savedQueuesBuilder()
                case .lyrics:
                    if let clock {
                        IPadClockLyricsBridge(
                            clock: clock,
                            track: state.currentTrack,
                            onSeek: actions.onSeek,
                            builder: lyricsBuilder
                        )
                    } else {
                        lyricsBuilder(state.currentTrack, state.currentTime, actions.onSeek)
                    }
                case .harmonic:
                    harmonicPanelContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(paneBackground)
        }
        .background(paneBackground)
    }

    @ViewBuilder
    private var harmonicPanelContent: some View {
        if let library {
            ScrollView {
                MobileHarmonicDial(
                    track: state.currentTrack,
                    store: library,
                    playback: playback ?? studio.playback,
                    embedded: true
                )
                .padding(16)
            }
            .background(paneBackground)
        } else {
            ContentUnavailableView("Harmonic Dial Unavailable", systemImage: "dial.medium")
        }
    }
}

private struct IPadSessionSideBadge: View {
    @ObservedObject var sessionController: MobileAlbumSessionController
    let playback: MobilePlaybackController
    let palette: MobileThemePalette

    var body: some View {
        if let glance = sessionController.formattedGlanceLine {
            Menu {
                if let breakLabel = sessionController.pendingSideBreakLabel {
                    Button("Continue to \(breakLabel)", systemImage: "play.fill") {
                        sessionController.resumeAfterSideBreak(playback: playback)
                    }
                }
                Button("End Album Session", systemImage: "stop.circle", role: .destructive) {
                    Task { _ = await sessionController.endSession(playback: playback) }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "record.circle")
                        .font(.caption.weight(.semibold))
                    Text(glance)
                        .font(.caption.monospaced().monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(palette.primaryInk)
                .padding(.horizontal, 10)
                .frame(minHeight: 32)
                .background(palette.surfaceBackground, in: Capsule())
                .overlay(Capsule().stroke(palette.separator, lineWidth: 0.5))
                .frame(minHeight: MobileDesignTokens.minTapTarget)
                .contentShape(Rectangle())
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Active album session, \(glance)")
        }
    }
}

// MARK: - Convenience Initializers with Native Built-In Default Panels

public extension IPadNowPlayingSplitView
where UpNextContent == IPadDefaultUpNextPanel,
      SavedQueuesContent == IPadDefaultSavedQueuesPanel,
      LyricsContent == IPadDefaultLyricsPanel,
      AirPlayContent == IPadDefaultAirPlayButton {
    init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        selectedPanel: Binding<IPadNowPlayingPanel>,
        showWindowControls: Bool = true,
        clock: MobilePlaybackClock? = nil,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent
    ) {
        self.init(
            state: state,
            actions: actions,
            selectedPanel: selectedPanel,
            showWindowControls: showWindowControls,
            clock: clock,
            artwork: artwork,
            upNext: {
                IPadDefaultUpNextPanel(state: state, actions: actions)
            },
            savedQueues: {
                IPadDefaultSavedQueuesPanel(state: state, actions: actions)
            },
            lyrics: { track, currentTime, onSeek in
                IPadDefaultLyricsPanel(track: track, currentTime: currentTime, onSeek: onSeek,
                                       lyrics: state.lyrics, syncedLines: state.syncedLines)
            },
            airPlayControl: {
                IPadDefaultAirPlayButton(routeName: state.telemetry.outputRouteName)
            }
        )
    }
}

public extension IPadNowPlayingSplitView
where ArtworkContent == MobileArtworkPlaceholderView,
      UpNextContent == IPadDefaultUpNextPanel,
      SavedQueuesContent == IPadDefaultSavedQueuesPanel,
      LyricsContent == IPadDefaultLyricsPanel,
      AirPlayContent == IPadDefaultAirPlayButton {
    init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        selectedPanel: Binding<IPadNowPlayingPanel>,
        showWindowControls: Bool = true
    ) {
        self.init(
            state: state,
            actions: actions,
            selectedPanel: selectedPanel,
            showWindowControls: showWindowControls,
            artwork: { _ in
                MobileArtworkPlaceholderView(cornerRadius: MobileDesignTokens.artworkHeroRadius)
            }
        )
    }
}

// MARK: - Default Up Next Panel

public struct IPadDefaultUpNextPanel: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions

    @SceneStorage("music.queue.focus.track") private var lastFocusedTrack = ""
    @SceneStorage("music.queue.focus.index") private var lastFocusedIndex = -1
    @FocusState private var focusedQueueIndex: Int?
    @Environment(\.playerWindowID) private var windowID
    @State private var editMode: EditMode = .inactive
    @State private var showingSavePrompt = false
    @State private var keeping = QueueKeeping()
    @State private var showingClearConfirm = false
    @State private var newQueueName = ""
    @State private var queueRows = QueueRows()

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileStudio) private var studio

    public init(state: IPadNowPlayingState, actions: IPadNowPlayingActions) {
        self.state = state
        self.actions = actions
    }

    private var defaultQueueName: String {
        let album = state.currentTrack?.album.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return album.isEmpty ? String(localized: "Queue \(state.savedQueues.count + 1)") : album
    }

    struct QueueRowEntry: Identifiable {
        /// Not a text: a queue of 50,000 songs would write 50,000 of them at every change of song.
        struct ID: Hashable {
            let track: UUID
            let occurrence: Int
        }

        let id: ID
        /// The place in the queue. The row takes its song from there: a song is more than a kilobyte, and a copy of
        /// 50,000 of them was made each time the page was drawn.
        let index: Int
    }

    private var activeController: MobilePlaybackController? {
        playback ?? studio.playback
    }

    /// The rows of the queue shown last. The page is drawn again at every play, pause and change of song, and the queue
    /// is mostly the same then.
    final class QueueRows {
        private var known: (mark: IPadNowPlayingState.QueueMark, rows: [QueueRowEntry])?

        func rows(for state: IPadNowPlayingState) -> [QueueRowEntry] {
            rows(for: state.queue, mark: state.markOfQueue)
        }

        @MainActor
        func rows(for state: IPadNowPlayingState, playback: MobilePlaybackController?) -> [QueueRowEntry] {
            rows(for: state.resolvedQueue(from: playback), mark: state.resolvedQueueMark(from: playback))
        }

        private func rows(for queue: [Track], mark: IPadNowPlayingState.QueueMark?) -> [QueueRowEntry] {
            guard let mark else { return IPadDefaultUpNextPanel.rows(for: queue) }
            if let known, known.mark == mark, known.rows.count == queue.count { return known.rows }
            let rows = IPadDefaultUpNextPanel.rows(for: queue)
            known = (mark, rows)
            return rows
        }
    }

    nonisolated static func rows(for queue: [Track]) -> [QueueRowEntry] {
        var counts: [UUID: Int] = [:]
        counts.reserveCapacity(queue.count)
        return queue.enumerated().map { index, track in
            let occurrence = counts[track.id, default: 0]
            counts[track.id] = occurrence + 1
            return QueueRowEntry(
                id: QueueRowEntry.ID(track: track.id, occurrence: occurrence),
                index: index
            )
        }
    }

    /// Maps SwiftUI's 0-based `.onDelete` offsets back to queue indices for zero-copy `ArraySlice` sections.
    nonisolated static func mappedQueueIndices(
        for offsets: IndexSet,
        in entries: ArraySlice<QueueRowEntry>
    ) -> IndexSet {
        IndexSet(offsets.compactMap { offset in
            let sliceIndex = entries.startIndex + offset
            return entries.indices.contains(sliceIndex) ? entries[sliceIndex].index : nil
        })
    }

    public var body: some View {
        let entries = queueRows.rows(for: state, playback: activeController)
        VStack(spacing: 0) {
            queueHeader(count: entries.count)
                .padding(.horizontal, MobileDesignTokens.space16)
                .padding(.vertical, MobileDesignTokens.space8)

            if entries.isEmpty {
                ContentUnavailableView(
                    "Queue Is Empty",
                    systemImage: "list.bullet",
                    description: Text("Play a song or album to build your Up Next queue.")
                )
            } else {
                ScrollViewReader { proxy in
                    List {
                        if editMode == .active {
                            ForEach(entries) { entry in
                                queueRow(entry: entry)
                            }
                            .onMove { source, destination in
                                actions.onMoveQueueItems(source, destination)
                            }
                            .onDelete { offsets in
                                let mapped = IndexSet(offsets.compactMap { entries.indices.contains($0) ? entries[$0].index : nil })
                                guard !mapped.isEmpty else { return }
                                actions.onRemoveQueueItems(mapped)
                            }
                        } else {
                            let currentIdx = state.currentQueueIndex
                            let previousEnd = min(max(0, currentIdx), entries.count)
                            let previousEntries = entries[0..<previousEnd]
                            let upcomingStart = min(entries.count, max(0, currentIdx + 1))
                            let upcomingEntries = entries[upcomingStart..<entries.count]

                            if !previousEntries.isEmpty {
                                Section("Before This Song") {
                                    ForEach(previousEntries) { entry in
                                        queueRow(entry: entry)
                                    }
                                    .onDelete { offsets in
                                        let mapped = Self.mappedQueueIndices(for: offsets, in: previousEntries)
                                        guard !mapped.isEmpty else { return }
                                        actions.onRemoveQueueItems(mapped)
                                    }
                                }
                            }

                            if entries.indices.contains(currentIdx) {
                                Section("Now Playing") {
                                    queueRow(entry: entries[currentIdx])
                                }
                            }

                            if !upcomingEntries.isEmpty {
                                Section("Up Next (\(upcomingEntries.count))") {
                                    ForEach(upcomingEntries) { entry in
                                        queueRow(entry: entry)
                                    }
                                    .onDelete { offsets in
                                        let mapped = Self.mappedQueueIndices(for: offsets, in: upcomingEntries)
                                        guard !mapped.isEmpty else { return }
                                        actions.onRemoveQueueItems(mapped)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.editMode, $editMode)
                    .onAppear {
                        if entries.indices.contains(lastFocusedIndex),
                           entries[lastFocusedIndex].id.track.uuidString == lastFocusedTrack {
                            proxy.scrollTo(entries[lastFocusedIndex].id, anchor: .center)
                            focusedQueueIndex = lastFocusedIndex
                        } else if entries.indices.contains(state.currentQueueIndex) {
                            proxy.scrollTo(entries[state.currentQueueIndex].id, anchor: .center)
                        }
                    }
                    .onChange(of: focusedQueueIndex) { _, index in
                        guard let index, entries.indices.contains(index) else { return }
                        lastFocusedIndex = index
                        lastFocusedTrack = entries[index].id.track.uuidString
                    }
                    .onChange(of: state.currentQueueIndex) { _, index in
                        guard editMode != .active, entries.indices.contains(index) else { return }
                        proxy.scrollTo(entries[index].id)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileJumpToPlayingTrack)) { note in
                        guard note.isMeant(forWindow: windowID) else { return }
                        guard entries.indices.contains(state.currentQueueIndex) else { return }
                        withAnimation(MobileDesignTokens.subtleAnimation(reduceMotion: reduceMotion)) {
                            proxy.scrollTo(entries[state.currentQueueIndex].id, anchor: .center)
                        }
                        focusedQueueIndex = state.currentQueueIndex
                    }
                }
            }
        }
        .mobileQueueTrackDropTarget { ids in
            guard let library, let controller = playback ?? studio.playback else { return false }
            let tracks = ids.compactMap { library.track(by: $0) }
            guard !tracks.isEmpty else { return false }
            controller.enqueueLast(tracks)
            return true
        }
        .alert("Save Queue", isPresented: $showingSavePrompt) {
            if keeping.isImpossible {
                Button("OK", role: .cancel) {}
            } else {
                TextField("Queue name", text: $newQueueName)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let trimmed = newQueueName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                    actions.onSaveCurrentQueue(trimmed)
                }
                .disabled(newQueueName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } message: {
            if let note = keeping.note {
                Text(note)
            } else {
                Text("Store this song order and playback position so you can return to it later.")
            }
        }
        .confirmationDialog(
            "Clear Queue?",
            isPresented: $showingClearConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Queue", role: .destructive) {
                editMode = .inactive
                actions.onClearQueue?()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops playback and clears the current Up Next queue. Your songs stay in your library.")
        }
    }

    /// Long languages and large text need more than the one line that English fits in.
    private func queueHeader(count: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MobileDesignTokens.space8) {
                queueCount(count).lineLimit(1)
                Spacer(minLength: MobileDesignTokens.space8)
                if count > 0 { queueButtons }
            }
            VStack(alignment: .leading, spacing: MobileDesignTokens.space8) {
                queueCount(count)
                if count > 0 {
                    HStack(spacing: MobileDesignTokens.space8) { queueButtons }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: MobileDesignTokens.space8) {
                queueCount(count)
                if count > 0 { queueButtons }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func queueCount(_ count: Int) -> some View {
        Text("\(MobileLibraryFormatting.songCountLabel(count)) in queue")
            .font(.footnote)
            .foregroundStyle(palette.secondaryInk)
    }

    @ViewBuilder
    private var queueButtons: some View {
        Group {
            Button("Save Queue") {
                newQueueName = defaultQueueName
                keeping = QueueKeeping(queue: state.resolvedQueue(from: activeController), library: library)
                showingSavePrompt = true
            }
            Button(editMode == .active ? "Done" : "Reorder") {
                editMode = editMode == .active ? .inactive : .active
            }
            if actions.onClearQueue != nil {
                Button("Clear", role: .destructive) {
                    showingClearConfirm = true
                }
                .accessibilityLabel("Clear Queue")
            }
        }
        .font(.footnote.weight(.medium))
        .buttonStyle(.bordered)
        .mobilePointerHover(.highlight)
    }

    private func queueRow(entry: QueueRowEntry) -> some View {
        let queue = state.resolvedQueue(from: activeController)
        let index = entry.index
        return HStack(spacing: 0) {
            if queue.indices.contains(index) {
                let track = queue[index]
                let isCurrent = index == state.currentQueueIndex
                let artist = MobileDesignTokens.artistDisplayName(for: track)
                let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
                let subtitle = album.isEmpty ? artist : "\(artist) · \(album)"

                Button {
                    guard state.resolvedQueue(from: activeController).indices.contains(index) else { return }
                    actions.onSelectQueueIndex(index)
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        Image(systemName: isCurrent ? (state.isPlaying ? "waveform" : "speaker.wave.2.fill") : "music.note")
                            .font(.caption)
                            .foregroundStyle(isCurrent ? palette.accentColor : palette.tertiaryInk)
                            .mobileIconColumn(20)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(MobileDesignTokens.trackDisplayTitle(for: track))
                                .font(.body.weight(isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? palette.accentColor : palette.primaryInk)
                                .lineLimit(1)

                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text(MobileDesignTokens.formatDuration(track.effectiveDurationSeconds))
                            .font(MobileDesignTokens.timestampFont)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .mobileDraggableTrack(track, fromQueue: true)
                .contextMenu { // a mouse cannot swipe a row
                    IPadQueueRowMenu(index: index, state: state, actions: actions, canRemove: !isCurrent)
                }
                .focused($focusedQueueIndex, equals: index)
                .accessibilityLabel("\(MobileDesignTokens.trackDisplayTitle(for: track)) by \(artist)")
                .accessibilityValue(isCurrent ? (state.isPlaying ? "Playing" : "Current song") : "Position \(index + 1)")
            }
        }
        .listRowBackground(Color.clear)
        .id(entry.id)
    }
}

/// The menu of a song in both queues of the iPad.
struct IPadQueueRowMenu: View {
    let index: Int
    let state: IPadNowPlayingState
    let actions: IPadNowPlayingActions
    var canRemove = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileStudio) private var studio

    private var activeController: MobilePlaybackController? {
        playback ?? studio.playback
    }

    var body: some View {
        Button("Play", systemImage: "play") {
            guard state.resolvedQueue(from: activeController).indices.contains(index) else { return }
            actions.onSelectQueueIndex(index)
        }
        if QueuePlayNext.isOffered(for: index, current: state.currentQueueIndex) {
            Button("Play Next", systemImage: "text.insert") {
                guard state.resolvedQueue(from: activeController).indices.contains(index) else { return }
                actions.onMoveQueueItems(
                    IndexSet(integer: index), QueuePlayNext.destination(current: state.currentQueueIndex)
                )
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            }
        }
        if canRemove {
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive) {
                guard state.resolvedQueue(from: activeController).indices.contains(index) else { return }
                actions.onRemoveQueueItems(IndexSet(integer: index))
            }
        }
    }
}

// MARK: - Default Saved Queues Panel

public struct IPadDefaultSavedQueuesPanel: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions

    @State private var showingSavePrompt = false
    @State private var keeping = QueueKeeping()
    @State private var newQueueName = ""
    @State private var pendingDeleteQueue: SavedQueue?
    @State private var pendingRenameQueue: SavedQueue?
    @State private var editedName = ""

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileStudio) private var studio

    private var activeController: MobilePlaybackController? {
        playback ?? studio.playback
    }

    public init(state: IPadNowPlayingState, actions: IPadNowPlayingActions) {
        self.state = state
        self.actions = actions
    }

    private var defaultQueueName: String {
        let album = state.currentTrack?.album.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return album.isEmpty ? String(localized: "Queue \(state.savedQueues.count + 1)") : album
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(state.savedQueues.count) saved")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryInk)

                Spacer()

                if state.queueCount > 0 {
                    Button {
                        newQueueName = defaultQueueName
                        keeping = QueueKeeping(queue: state.resolvedQueue(from: activeController), library: library)
                        showingSavePrompt = true
                    } label: {
                        Label("Save Queue", systemImage: "plus")
                            .font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .mobilePointerHover(.highlight)
                }
            }
            .padding(.horizontal, MobileDesignTokens.space16)
            .padding(.vertical, MobileDesignTokens.space8)

            if state.savedQueues.isEmpty {
                ContentUnavailableView(
                    "No Saved Queues",
                    systemImage: "list.bullet.rectangle",
                    description: Text("Save your active queue to switch between albums, playlists, or listening sessions.")
                )
            } else {
                List {
                    ForEach(state.savedQueues) { saved in
                        let isActive = saved.id == state.activeSavedQueueID
                        let countLabel = MobileLibraryFormatting.songCountLabel(saved.trackIDs.count)
                        Button {
                            actions.onSwitchSavedQueue(saved.id)
                        } label: {
                            HStack(spacing: MobileDesignTokens.space12) {
                                Image(systemName: isActive ? "checkmark.circle.fill" : "list.bullet.rectangle")
                                    .foregroundStyle(isActive ? palette.accentColor : palette.secondaryInk)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(saved.name)
                                        .font(.body.weight(isActive ? .semibold : .regular))
                                        .foregroundStyle(palette.primaryInk)
                                    Text("\(countLabel) · song \(min(saved.currentIndex + 1, max(1, saved.trackIDs.count))) at \(MobileDesignTokens.formatDuration(saved.currentPositionSeconds))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(palette.secondaryInk)
                                }

                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .mobilePointerHover(.highlight)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            deleteButton(saved) // the first one lies at the edge
                            renameButton(saved)
                        }
                        .contextMenu {
                            renameButton(saved)
                            Divider()
                            deleteButton(saved)
                        }
                        .accessibilityLabel(saved.name)
                        .accessibilityValue(isActive ? String(localized: "Active queue, \(countLabel)") : countLabel)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvasBackground)
            }
        }
        .alert("Save Queue", isPresented: $showingSavePrompt) {
            if keeping.isImpossible {
                Button("OK", role: .cancel) {}
            } else {
                TextField("Queue name", text: $newQueueName)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let trimmed = newQueueName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                    actions.onSaveCurrentQueue(trimmed)
                }
                .disabled(newQueueName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } message: {
            if let note = keeping.note {
                Text(note)
            } else {
                Text("Store this song order and playback position so you can return to it later.")
            }
        }
        .alert("Rename Saved Queue", isPresented: Binding(
            get: { pendingRenameQueue != nil },
            set: { if !$0 { pendingRenameQueue = nil } }
        ), presenting: pendingRenameQueue) { saved in
            TextField("Queue name", text: $editedName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { actions.onRenameSavedQueue?(saved.id, editedName) }
                .disabled(editedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(
            "Delete Saved Queue?",
            isPresented: Binding(
                get: { pendingDeleteQueue != nil },
                set: { if !$0 { pendingDeleteQueue = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let queue = pendingDeleteQueue {
                Button("Delete \"\(queue.name)\"", role: .destructive) {
                    actions.onDeleteSavedQueue(queue.id)
                    pendingDeleteQueue = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteQueue = nil
            }
        } message: {
            Text("This removes the saved queue only. Your songs stay in your library.")
        }
    }

    private func deleteButton(_ saved: SavedQueue) -> some View {
        Button(role: .destructive) { pendingDeleteQueue = saved } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    @ViewBuilder
    private func renameButton(_ saved: SavedQueue) -> some View {
        if actions.onRenameSavedQueue != nil {
            Button {
                editedName = saved.name
                pendingRenameQueue = saved
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .tint(palette.accentColor)
        }
    }
}

// MARK: - Default Synced & Plain Lyrics Panel (Strictly Local Tags & LRC)

public struct IPadDefaultLyricsPanel: View {
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileStudio) private var studio
    @State private var syncSource: MobileTapToSyncLyricsSheet.Source?
    @State private var lyricCard: UIImage?
    public let track: Track?
    public let currentTime: Double
    public let onSeek: (Double) -> Void

    private let lyrics: LyricsData
    private let syncedLines: [SyncedLyricLine]

    public init(track: Track?, currentTime: Double, onSeek: @escaping (Double) -> Void,
                lyrics: LyricsData? = nil, syncedLines: [SyncedLyricLine]? = nil) {
        self.track = track
        self.currentTime = currentTime
        self.onSeek = onSeek
        let source = lyrics ?? LyricsData(plainText: track?.lyricsPlain, syncedLRC: track?.lyricsSyncedLRC)
        self.lyrics = source
        self.syncedLines = syncedLines ?? source.parsedSyncedLines
    }

    public var body: some View {
        Group {
            if let track, let controller = playback ?? studio.playback, controller.currentTrack?.id == track.id {
                LyricsView(
                    lyrics: lyrics, syncedLines: syncedLines, currentTime: currentTime, onSeek: onSeek,
                    lyricsOffsetSeconds: controller.lyricsOffsetSeconds,
                    onNudgeOffset: { controller.nudgeLyricsOffset(by: $0) },
                    onResetOffset: { controller.resetLyricsOffset() },
                    onOpenTapSync: { syncSource = .init(track: track, lyrics: lyrics, syncedLines: syncedLines) },
                    trackTitle: track.displayTitle, trackArtist: track.artistDisplay, trackID: track.id,
                    onShareCard: { lyricCard = $0 }
                )
            } else {
                LyricsView(lyrics: lyrics, syncedLines: syncedLines, currentTime: currentTime, onSeek: onSeek,
                           trackTitle: track?.displayTitle, trackArtist: track?.artistDisplay, trackID: track?.id,
                           onShareCard: { lyricCard = $0 })
            }
        }
        // Outside the two cases above: they change places while the next song begins, and the lines set so far would go.
        .sheet(item: $syncSource) { source in
            if let controller = playback ?? studio.playback {
                MobileTapToSyncLyricsSheet(controller: controller, source: source).mobileSheetTheme()
            }
        }
        .sheet(isPresented: showingLyricCard) {
            if let lyricCard {
                LyricShareCardSheet(image: lyricCard).modifier(HoldsWindowLayout(isActive: true))
            }
        }
    }

    private var showingLyricCard: Binding<Bool> {
        Binding(get: { lyricCard != nil }, set: { if !$0 { lyricCard = nil } })
    }
}

private struct PlayerUtilityCapsule: ViewModifier {
    var isActive: Bool = false
    @Environment(\.mobileThemePalette) private var palette

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isActive ? palette.accentColor : palette.primaryInk)
            .padding(.horizontal, MobileDesignTokens.space12)
            .padding(.vertical, 6)
            .frame(minHeight: MobileDesignTokens.minTapTarget)
            .background(isActive ? palette.accentSoftFill : Color(uiColor: .secondarySystemFill), in: Capsule())
            .contentShape(Capsule())
            .contentShape(.hoverEffect, Capsule())
            .mobilePointerHover(.highlight)
    }
}

private struct IPadClockSleepTimerButton: View {
    @ObservedObject var clock: MobilePlaybackClock
    let sleepTimerMode: MobileSleepTimerMode
    let sleepTimerRemainingSongs: Int?
    let sleepTimerEndOfSong: Bool
    let fullWidth: Bool
    let onTap: () -> Void

    private var badgeText: String? {
        IPadNowPlayingState.formatSleepTimerBadge(
            mode: sleepTimerMode,
            remainingSongs: sleepTimerRemainingSongs,
            remainingSeconds: clock.sleepTimerRemainingSeconds,
            endOfSongFallback: sleepTimerEndOfSong
        )
    }

    var body: some View {
        let isActive = badgeText != nil
        Button(action: onTap) {
            Label(
                badgeText ?? String(localized: "Sleep"),
                systemImage: isActive ? "moon.zzz.fill" : "moon.zzz"
            )
            .font(.subheadline.monospacedDigit())
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .modifier(PlayerUtilityCapsule(isActive: isActive))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(badgeText ?? String(localized: "Off"))
    }
}

public struct IPadDefaultAirPlayButton: View {
    public let routeName: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(routeName: String) {
        self.routeName = routeName
    }

    public var body: some View {
        Label(routeName.isEmpty ? String(localized: "Output") : routeName, systemImage: "airplayaudio")
            .font(.subheadline)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 165)
            .modifier(PlayerUtilityCapsule(isActive: false))
            .accessibilityHidden(true)
            .overlay {
                AirPlayRoutePickerRepresentable(tintColor: .clear, activeTintColor: .clear)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Audio output")
                    .accessibilityValue(routeName.isEmpty ? String(localized: "Default") : routeName)
            }
    }
}

// MARK: - Dedicated Multi-Window Now Playing Scene Root

/// Ready-to-mount scene root for `WindowGroup(id: MobileWindowID.nowPlaying)` on iPadOS.
/// Keeps theme, keyboard shortcuts, and panel toggles self-contained inside the separate window.
public struct IPadNowPlayingWindowView<ArtworkContent: View>: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions
    public let cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement
    public let clock: MobilePlaybackClock?
    private let artwork: (Track?) -> ArtworkContent

    private enum ActiveWindowSheet: String, Identifiable {
        case commandPalette
        case signalPath
        var id: String { rawValue }
    }

    @State private var selectedPanel: IPadNowPlayingPanel = .upNext
    @State private var activeWindowSheet: ActiveWindowSheet?
    @State private var pendingPaletteCommand: IPadPaletteCommand?
    @State private var windowID = UUID()
    @State private var workspace = IPadWorkspacePresentation()
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobileSyncManager) private var syncManager
    @Environment(\.mobileStudio) private var studio
    @Environment(\.musicWorkspace) private var music
    @Environment(\.presentMusicWorkspace) private var presentMusicWorkspace
    @Environment(\.openWindow) private var openWindow

    public init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        cosmetics: CosmeticPreferences = CosmeticPreferences(),
        entitlement: SupporterEntitlement = .free,
        clock: MobilePlaybackClock? = nil,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent
    ) {
        self.state = state
        self.actions = actions
        self.cosmetics = cosmetics
        self.entitlement = entitlement
        self.clock = clock
        self.artwork = artwork
    }

    private var activeController: MobilePlaybackController? {
        playback ?? studio.playback
    }

    private func routeMainWindow(to destination: IPadSidebarDestination) {
        ask(for: .page(destination))
    }

    private func ask(for request: MobileLibraryWindowRequest) {
        MobileDeepLinkSceneRegistry.shared.send(request)
        MobileDeepLinkSceneRegistry.shared.showLibraryWindow {
            if let showMain = actions.onShowLibraryWindow {
                showMain()
            } else {
                openWindow(id: MobileWindowID.main)
            }
        }
    }

    private func executePaletteCommand(_ command: IPadPaletteCommand) {
        switch command {
        case .navigate(let destination):
            routeMainWindow(to: destination)
        case .togglePlayback:
            actions.onTogglePlayPause()
        case .next:
            actions.onNextTrack()
        case .previous:
            actions.onPreviousTrack()
        case .love:
            if let track = state.currentTrack { actions.onToggleLove(track) }
        case .shuffle:
            workspace.changeOrder(of: activeController, actions.onToggleShuffle)
        case .repeatMode:
            workspace.changeOrder(of: activeController, actions.onCycleRepeatMode)
        case .inspector:
            cyclePanel()
        case .audioLab:
            actions.onOpenEQ()
        case .signalPath:
            activeWindowSheet = .signalPath
        case .nowPlaying:
            break
        case .newWindow:
            openWindow(id: MobileWindowID.main)
        case .playerWindow:
            openWindow(id: MobileWindowID.nowPlaying)
        case .session(let id):
            if let controller = activeController {
                Task { await controller.switchToSavedQueue(id, preservePauseState: true) }
            } else {
                actions.onSwitchSavedQueue(id)
            }
        case .song(let id):
            if let library, let track = library.track(by: id) {
                if let album = library.album(containing: id),
                   let idx = album.tracks.firstIndex(where: { $0.id == id }) {
                    library.play(tracks: album.tracks, startingAt: idx)
                } else {
                    library.play(tracks: [track])
                }
            }
        case .album(let id):
            ask(for: .album(id))
        case .music(let surface):
            guard let music else { return }
            music.open(surface)
            presentMusicWorkspace()
        }
    }

    private func cyclePanel() {
        let all = IPadNowPlayingPanel.allCases
        if let idx = all.firstIndex(of: selectedPanel) {
            selectedPanel = all[(idx + 1) % all.count]
        } else {
            selectedPanel = .upNext
        }
    }

    public var body: some View {
        let controller = activeController
        IPadNowPlayingSplitView(
            state: state,
            actions: actions,
            selectedPanel: $selectedPanel,
            showWindowControls: false,
            clock: clock,
            artwork: artwork
        )
        .modifier(ShowsPlayerAnswers(workspace: workspace))
        .environment(\.playerWindowID, windowID)
        .environment(workspace)
        .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        .sheet(item: $activeWindowSheet, onDismiss: {
            guard let command = pendingPaletteCommand else { return }
            pendingPaletteCommand = nil
            executePaletteCommand(command)
        }) { sheet in
            switch sheet {
            case .commandPalette:
                IPadCommandPaletteSheet(state: state) { command in
                    pendingPaletteCommand = command
                    activeWindowSheet = nil
                }
                .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
            case .signalPath:
                if let controller {
                    SignalPathSheet(controller: controller).mobileSheetTheme()
                }
            }
        }
        .mobileKeyboardActions(
            MobileKeyboardCommandActions(
                isPlaying: state.isPlaying,
                canNavigateTracks: state.currentTrack != nil,
                canUndoQueue: controller?.canUndoQueueMutation ?? false,
                canRedoQueue: controller?.canRedoQueueMutation ?? false,
                practiceController: controller,
                onTogglePlayPause: actions.onTogglePlayPause,
                onNextTrack: actions.onNextTrack,
                onPreviousTrack: actions.onPreviousTrack,
                onCommandUp: {
                    if let rel = actions.onSeekRelative {
                        rel(15)
                    } else {
                        let target = min(max(state.duration, 0), state.currentTime + 15)
                        actions.onSeek(target)
                    }
                },
                onCommandDown: {
                    if let rel = actions.onSeekRelative {
                        rel(-15)
                    } else {
                        let target = max(0, state.currentTime - 15)
                        actions.onSeek(target)
                    }
                },
                onSelectHome: { routeMainWindow(to: .home) },
                onSelectLibrary: { routeMainWindow(to: .library(.albums)) },
                onSelectSearch: { routeMainWindow(to: .search) },
                onSelectOpenSubsonic: { routeMainWindow(to: .openSubsonic) },
                onSelectRadio: { routeMainWindow(to: .radio) },
                onSelectJournal: { routeMainWindow(to: .listeningJournal) },
                onFocusSearch: { routeMainWindow(to: .search) },
                // A sheet belongs to the panel below it. Another panel would close it, and lines that are being set in
                // time would be lost.
                onOpenCommandPalette: {
                    guard !workspace.hasOpenSheet else { return }
                    activeWindowSheet = (activeWindowSheet == .commandPalette) ? nil : .commandPalette
                },
                onToggleInspector: {
                    guard !workspace.hasOpenSheet else { return }
                    cyclePanel()
                },
                onOpenAudioLab: {
                    guard !workspace.hasOpenSheet else { return }
                    actions.onOpenEQ()
                },
                onToggleLove: {
                    if let track = state.currentTrack { actions.onToggleLove(track) }
                },
                onToggleShuffle: { workspace.changeOrder(of: controller, actions.onToggleShuffle) },
                onCycleRepeat: { workspace.changeOrder(of: controller, actions.onCycleRepeatMode) },
                onOpenNewWindow: {
                    openWindow(id: MobileWindowID.main)
                },
                onOpenNowPlayingWindow: {
                    openWindow(id: MobileWindowID.nowPlaying)
                },
                onToggleLyrics: {
                    guard !workspace.hasOpenSheet else { return }
                    selectedPanel = selectedPanel == .lyrics ? .upNext : .lyrics
                },
                onToggleQueue: {
                    guard !workspace.hasOpenSheet else { return }
                    NotificationCenter.default.post(name: .sonoKeepMobileToggleQueue, object: windowID)
                },
                onOpenSettings: { routeMainWindow(to: .settings) },
                onImportFromFiles: {
                    ask(for: .importFromFiles)
                },
                onSyncWithMacNow: {
                    if let syncManager, !syncManager.pairedPeers.isEmpty {
                        Task { await syncManager.syncNow() }
                    } else {
                        routeMainWindow(to: .macSync)
                    }
                },
                onPlayAlbumSession: {
                    guard let controller,
                          let current = state.currentTrack,
                          let library,
                          let album = library.album(containing: current.id) else { return }
                    let key = album.tracks.first.map { AlbumGrouper.canonicalAlbumKey(for: $0) } ?? album.id
                    Task {
                        await controller.albumSessionController.startSession(
                            albumKey: key,
                            albumTitle: album.title,
                            albumArtist: album.albumArtist,
                            tracks: album.tracks,
                            playback: controller
                        )
                    }
                },
                onUndoQueue: { controller?.undoLastQueueMutation() },
                onRedoQueue: { controller?.redoLastQueueMutation() },
                onDecreasePlaybackSpeed: {
                    guard let controller else { return }
                    let next = ((controller.playbackRate - 0.1) * 20.0).rounded() / 20.0
                    controller.playbackRate = max(0.5, min(2.0, next))
                },
                onIncreasePlaybackSpeed: {
                    guard let controller else { return }
                    let next = ((controller.playbackRate + 0.1) * 20.0).rounded() / 20.0
                    controller.playbackRate = max(0.5, min(2.0, next))
                },
                onSetStarRating: { stars in
                    guard let library, let track = state.currentTrack else { return }
                    Task { await library.setStarRating(stars, for: [track.id]) }
                },
                onDropBookmark: {
                    guard let controller, let trackID = controller.currentTrack?.id else { return }
                    let pos = controller.currentTime
                    Task { @MainActor in
                        guard controller.currentTrack?.id == trackID else { return }
                        await workspace.addBookmark(at: pos, in: controller)
                    }
                },
                onJumpToPlayingTrack: {
                    guard !workspace.hasOpenSheet else { return }
                    selectedPanel = .upNext
                    NotificationCenter.default.post(name: .sonoKeepMobileJumpToPlayingTrack, object: windowID)
                }
            )
        )
    }
}

private struct IPadPracticeMarkers {
    let start: Double?
    let end: Double?
    let bookmarks: [Double]

    @MainActor init(controller: MobilePlaybackController?, trackID: UUID?) {
        let active = controller?.currentTrack?.id == trackID && trackID != nil ? controller : nil
        start = active?.abLoopStartSeconds
        end = active?.abLoopEndSeconds
        bookmarks = active?.currentTrackBookmarks.map(\.positionSeconds) ?? []
    }

    var spokenSummary: String {
        var summary = ""
        if let start { summary += String(localized: ", A at \(MobileDesignTokens.formatDuration(start))") }
        if let end { summary += String(localized: ", B at \(MobileDesignTokens.formatDuration(end))") }
        if !bookmarks.isEmpty { summary += ", " + countText(bookmarks.count, "bookmark") }
        return summary
    }
}

private struct IPadClockScrubberView: View {
    @ObservedObject var clock: MobilePlaybackClock
    let trackID: UUID?
    let markers: IPadPracticeMarkers
    let fallbackDuration: Double
    let isDisabled: Bool
    let onSeek: (Double) -> Void
    @Binding var isScrubbing: Bool
    @State private var scrubbingTime: Double = 0
    @Environment(\.mobileThemePalette) private var palette

    private var effectiveDuration: Double {
        max(clock.duration, fallbackDuration)
    }

    private var displayedTime: Double {
        isScrubbing ? scrubbingTime : min(max(0, clock.currentTime), effectiveDuration)
    }

    var body: some View {
        VStack(spacing: MobileDesignTokens.space4) {
            StudioTimeline(
                value: Binding(
                    get: { displayedTime },
                    set: { scrubbingTime = $0 }
                ),
                in: 0...max(effectiveDuration, 0.001),
                abLoopStart: markers.start, abLoopEnd: markers.end,
                bookmarkPositions: markers.bookmarks,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if editing {
                        scrubbingTime = clock.currentTime
                    }
                },
                onCommit: { target in
                    onSeek(min(effectiveDuration, max(0, target)))
                }
            )
            .disabled(isDisabled || effectiveDuration <= 0)
            .accessibilityLabel("Playback position")
            .accessibilityHint("Drag with a finger or Apple Pencil. Move away from the timeline for finer control.")
            .accessibilityAdjustableAction { direction in
                onSeek(min(effectiveDuration, max(0, displayedTime + (direction == .increment ? 15 : -15))))
            }
            .accessibilityValue(
                "\(MobileDesignTokens.formatDuration(displayedTime)) of \(MobileDesignTokens.formatDuration(effectiveDuration))\(markers.spokenSummary)"
            )

            HStack {
                Text(MobileDesignTokens.formatDuration(displayedTime))
                    .font(MobileDesignTokens.timestampFont)
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(MobileDesignTokens.formatRemainingDuration(current: displayedTime, total: effectiveDuration))
                    .font(MobileDesignTokens.timestampFont)
                    .foregroundStyle(palette.secondaryInk)
            }
            .padding(.horizontal, 9) // as far in as the timeline's own ends
        }
        .onChange(of: trackID) { _, _ in
            isScrubbing = false
            scrubbingTime = 0
        }
    }
}

struct IPadClockLyricsBridge<LyricsContent: View>: View {
    @ObservedObject var clock: MobilePlaybackClock
    let track: Track?
    let onSeek: (Double) -> Void
    let builder: (Track?, Double, @escaping (Double) -> Void) -> LyricsContent

    var body: some View {
        builder(track, clock.currentTime, onSeek)
    }
}

public extension IPadNowPlayingWindowView where ArtworkContent == MobileArtworkPlaceholderView {
    init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        cosmetics: CosmeticPreferences = CosmeticPreferences(),
        entitlement: SupporterEntitlement = .free
    ) {
        self.init(
            state: state,
            actions: actions,
            cosmetics: cosmetics,
            entitlement: entitlement,
            artwork: { _ in
                MobileArtworkPlaceholderView(cornerRadius: MobileDesignTokens.artworkHeroRadius)
            }
        )
    }
}

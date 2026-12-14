import SwiftUI
import SonoKeepCore

// MARK: - iPad Sidebar Destination Model

/// Every top-level, library, playlist, sync, import, and settings destination in the iPad sidebar.
public enum IPadSidebarDestination: Hashable, Sendable, Identifiable {
    case home
    case search
    case library(MobileLibraryCategory)
    case playlist(UUID)
    case smartPlaylist(UUID)
    case macSync
    case importMusic
    case settings

    public var id: String {
        switch self {
        case .home: return "home"
        case .search: return "search"
        case .library(let category): return "library:\(category.rawValue)"
        case .playlist(let id): return "playlist:\(id.uuidString)"
        case .smartPlaylist(let id): return "smartPlaylist:\(id.uuidString)"
        case .macSync: return "macSync"
        case .importMusic: return "importMusic"
        case .settings: return "settings"
        }
    }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Search"
        case .library(let category): return category.title
        case .playlist: return "Playlist"
        case .smartPlaylist: return "Smart Playlist"
        case .macSync: return "Mac Sync"
        case .importMusic: return "Add Music"
        case .settings: return "Settings"
        }
    }

    public var systemImage: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .library(let category): return category.systemImage
        case .playlist: return "music.note.list"
        case .smartPlaylist: return "gearshape.2"
        case .macSync: return "laptopcomputer.and.iphone"
        case .importMusic: return "square.and.arrow.down"
        case .settings: return "gearshape"
        }
    }

    public var correspondingRootTab: MobileRootTab {
        switch self {
        case .home, .macSync, .importMusic, .settings:
            return .home
        case .search:
            return .search
        case .library, .playlist, .smartPlaylist:
            return .library
        }
    }
}

// MARK: - True iPadOS Workspace (`NavigationSplitView` + Stage Manager + Multi-Window + Drag & Drop)

/// Dedicated iPadOS workspace built around a collapsible `NavigationSplitView`, responsive
/// Stage Manager width metrics, multi-window controls (`main` + `now-playing`), drag & drop,
/// pointer hover support, and a docked bottom Now Playing bar that expands into `IPadNowPlayingSplitView`.
public struct IPadWorkspaceView<
    HomeContent: View,
    LibraryContent: View,
    PlaylistContent: View,
    SmartPlaylistContent: View,
    DeepLinkContent: View,
    SearchContent: View,
    MiniArtworkContent: View,
    EmptyStateContent: View,
    ImportContent: View,
    SyncContent: View,
    SettingsContent: View
>: View {
    @Binding public var selection: IPadSidebarDestination
    @Binding public var detailPath: NavigationPath
    @Binding public var isPresentingNowPlaying: Bool
    @Binding public var nowPlayingPanel: IPadNowPlayingPanel

    public let isLoadingInitialLibrary: Bool
    public let isLibraryEmpty: Bool
    public let sidebarPlaylists: [ManualPlaylist]
    public let sidebarSmartPlaylists: [SmartPlaylist]
    public let syncPhase: MobileSyncPhase
    public let nowPlayingState: IPadNowPlayingState
    public let nowPlayingActions: IPadNowPlayingActions
    public let playbackClock: MobilePlaybackClock?
    public let onDropAudioURLs: ([URL]) -> Void
    public let onDropTracksToPlaylist: ([UUID], UUID) -> Void
    public let onOpenNewWindow: (() -> Void)?
    public let onOpenNowPlayingWindow: (() -> Void)?

    private let homeContent: () -> HomeContent
    private let libraryCategoryContent: (MobileLibraryCategory) -> LibraryContent
    private let playlistDetailContent: (UUID) -> PlaylistContent
    private let smartPlaylistDetailContent: (UUID) -> SmartPlaylistContent
    private let deepLinkDestinationContent: (MobileDeepLinkDestination) -> DeepLinkContent
    private let searchContent: () -> SearchContent
    private let miniArtworkContent: (Track?) -> MiniArtworkContent
    private let emptyStateContent: () -> EmptyStateContent
    private let importHubContent: () -> ImportContent
    private let syncStatusContent: () -> SyncContent
    private let settingsContent: () -> SettingsContent

    @Environment(\.mobileStudio) private var studio
    @State private var customize = false
    @State private var pendingArrangementPresentation: StudioIPadArrangement?
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.openWindow) private var openWindow

    public init(
        selection: Binding<IPadSidebarDestination>,
        detailPath: Binding<NavigationPath>,
        isPresentingNowPlaying: Binding<Bool>,
        nowPlayingPanel: Binding<IPadNowPlayingPanel>,
        isLoadingInitialLibrary: Bool = false,
        isLibraryEmpty: Bool = false,
        sidebarPlaylists: [ManualPlaylist] = [],
        sidebarSmartPlaylists: [SmartPlaylist] = [],
        syncPhase: MobileSyncPhase = .idle,
        nowPlayingState: IPadNowPlayingState = .empty,
        nowPlayingActions: IPadNowPlayingActions = IPadNowPlayingActions(),
        playbackClock: MobilePlaybackClock? = nil,
        onDropAudioURLs: @escaping ([URL]) -> Void = { _ in },
        onDropTracksToPlaylist: @escaping ([UUID], UUID) -> Void = { _, _ in },
        onOpenNewWindow: (() -> Void)? = nil,
        onOpenNowPlayingWindow: (() -> Void)? = nil,
        @ViewBuilder home: @escaping () -> HomeContent,
        @ViewBuilder libraryCategory: @escaping (MobileLibraryCategory) -> LibraryContent,
        @ViewBuilder playlistDetail: @escaping (UUID) -> PlaylistContent,
        @ViewBuilder smartPlaylistDetail: @escaping (UUID) -> SmartPlaylistContent,
        @ViewBuilder deepLinkDestination: @escaping (MobileDeepLinkDestination) -> DeepLinkContent,
        @ViewBuilder search: @escaping () -> SearchContent,
        @ViewBuilder miniArtwork: @escaping (Track?) -> MiniArtworkContent,
        @ViewBuilder emptyState: @escaping () -> EmptyStateContent,
        @ViewBuilder importHub: @escaping () -> ImportContent,
        @ViewBuilder syncStatus: @escaping () -> SyncContent,
        @ViewBuilder settings: @escaping () -> SettingsContent
    ) {
        self._selection = selection
        self._detailPath = detailPath
        self._isPresentingNowPlaying = isPresentingNowPlaying
        self._nowPlayingPanel = nowPlayingPanel
        self.isLoadingInitialLibrary = isLoadingInitialLibrary
        self.isLibraryEmpty = isLibraryEmpty
        self.sidebarPlaylists = sidebarPlaylists
        self.sidebarSmartPlaylists = sidebarSmartPlaylists
        self.syncPhase = syncPhase
        self.nowPlayingState = nowPlayingState
        self.nowPlayingActions = nowPlayingActions
        self.playbackClock = playbackClock
        self.onDropAudioURLs = onDropAudioURLs
        self.onDropTracksToPlaylist = onDropTracksToPlaylist
        self.onOpenNewWindow = onOpenNewWindow
        self.onOpenNowPlayingWindow = onOpenNowPlayingWindow
        self.homeContent = home
        self.libraryCategoryContent = libraryCategory
        self.playlistDetailContent = playlistDetail
        self.smartPlaylistDetailContent = smartPlaylistDetail
        self.deepLinkDestinationContent = deepLinkDestination
        self.searchContent = search
        self.miniArtworkContent = miniArtwork
        self.emptyStateContent = emptyState
        self.importHubContent = importHub
        self.syncStatusContent = syncStatus
        self.settingsContent = settings
    }

    public var body: some View {
        GeometryReader { proxy in
            let metrics = MobileLayoutMetrics(size: proxy.size)
            VStack(spacing: 0) {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebarList
                        .navigationTitle("SonoKeep")
                        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
                } detail: {
                    GeometryReader { detailProxy in
                        let detailMetrics = MobileLayoutMetrics(size: detailProxy.size)
                        NavigationStack(path: $detailPath) {
                            detailBody
                                .navigationBarTitleDisplayMode(.large)
                                .toolbar {
                                    workspaceToolbar
                                }
                                .navigationDestination(for: MobileDeepLinkDestination.self) { destination in
                                    deepLinkDestinationContent(destination)
                                }
                        }
                        .id(selection)
                        .environment(\.mobileLayoutMetrics, detailMetrics)
                        .mobileAudioFileDropTarget(onDropAudioURLs: onDropAudioURLs)
                    }
                }
                .navigationSplitViewStyle(.balanced)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if nowPlayingState.currentTrack != nil {
                    IPadMiniPlayerDockBar(
                        state: nowPlayingState,
                        actions: nowPlayingActions,
                        metrics: metrics,
                        clock: playbackClock,
                        artwork: miniArtworkContent,
                        onExpandNowPlaying: {
                            isPresentingNowPlaying = true
                        },
                        onOpenLyrics: {
                            nowPlayingPanel = .lyrics
                            isPresentingNowPlaying = true
                        },
                        onOpenQueue: {
                            nowPlayingPanel = .upNext
                            isPresentingNowPlaying = true
                        }
                    )
                }
            }
            .environment(\.mobileLayoutMetrics, metrics)
            .environment(\.iPadOpenNowPlayingAction, nowPlayingState.currentTrack != nil ? {
                isPresentingNowPlaying = true
            } : nil)
            .environment(\.iPadSelectSidebarDestination, { destination in
                detailPath = NavigationPath()
                selection = destination
            })
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .sheet(isPresented: $customize) { MobilePlayerStudio(initialPage: .workspace) }
        .onChange(of: studio.value.listening.iPadArrangement) { _, arrangement in
            switch arrangement {
            case .library:
                pendingArrangementPresentation = nil
                isPresentingNowPlaying = false
                columnVisibility = .all
            case .player, .reading:
                nowPlayingPanel = arrangement == .reading ? .lyrics : .upNext
                if customize {
                    pendingArrangementPresentation = arrangement
                } else {
                    isPresentingNowPlaying = true
                }
            }
        }
        .onChange(of: customize) { _, isPresented in
            guard !isPresented, let pending = pendingArrangementPresentation else { return }
            pendingArrangementPresentation = nil
            switch pending {
            case .library:
                isPresentingNowPlaying = false
                columnVisibility = .all
            case .player, .reading:
                nowPlayingPanel = pending == .reading ? .lyrics : .upNext
                isPresentingNowPlaying = true
            }
        }
        .onChange(of: sidebarPlaylists.map(\.id)) { _, ids in
            if case .playlist(let id) = selection, !ids.contains(id) {
                detailPath = NavigationPath()
                selection = .library(.playlists)
            }
        }
        .onChange(of: sidebarSmartPlaylists.map(\.id)) { _, ids in
            if case .smartPlaylist(let id) = selection, !ids.contains(id) {
                detailPath = NavigationPath()
                selection = .library(.playlists)
            }
        }
    }

    // MARK: - Sidebar

    private var sidebarSelectionBinding: Binding<IPadSidebarDestination?> {
        Binding(
            get: { selection },
            set: { newValue in
                if let newValue {
                    detailPath = NavigationPath()
                    selection = newValue
                }
            }
        )
    }

    private var sidebarList: some View {
        List(selection: sidebarSelectionBinding) {
            Section {
                sidebarRow(title: "Home", systemImage: "house", destination: .home)
                sidebarRow(title: "Search", systemImage: "magnifyingglass", destination: .search)
            }

            Section("Library") {
                ForEach(MobileLibraryCategory.allCases) { category in
                    sidebarRow(
                        title: category.title,
                        systemImage: category.systemImage,
                        destination: .library(category)
                    )
                }
            }

            if !sidebarPlaylists.isEmpty || !sidebarSmartPlaylists.isEmpty {
                Section("Playlists") {
                    ForEach(sidebarPlaylists) { playlist in
                        NavigationLink(value: IPadSidebarDestination.playlist(playlist.id)) {
                            HStack(spacing: MobileDesignTokens.space8) {
                                Label(playlist.name, systemImage: "music.note.list")
                                    .lineLimit(1)
                                Spacer()
                                Text("\(playlist.trackIDs.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(palette.tertiaryInk)
                            }
                        }
                        .mobilePointerHover(.highlight)
                        .mobilePlaylistTrackDropTarget(
                            playlistID: playlist.id,
                            playlistName: playlist.name,
                            onDropTracksToPlaylist: onDropTracksToPlaylist
                        )
                        .accessibilityLabel("\(playlist.name) playlist")
                        .accessibilityValue("\(playlist.trackIDs.count) \(playlist.trackIDs.count == 1 ? "song" : "songs")")
                        .accessibilityHint("Drop songs here to add them to this playlist.")
                    }

                    ForEach(sidebarSmartPlaylists) { smart in
                        NavigationLink(value: IPadSidebarDestination.smartPlaylist(smart.id)) {
                            Label(smart.name, systemImage: "gearshape.2")
                                .lineLimit(1)
                        }
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("\(smart.name) smart playlist")
                    }
                }
            }

            Section("Sync & Import") {
                NavigationLink(value: IPadSidebarDestination.macSync) {
                    HStack(spacing: MobileDesignTokens.space8) {
                        Label("Mac Sync", systemImage: "laptopcomputer.and.iphone")
                        Spacer()
                        syncSidebarIndicator
                    }
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Mac Sync")
                .accessibilityValue(syncPhase.statusLine)

                sidebarRow(title: "Add Music", systemImage: "square.and.arrow.down", destination: .importMusic)
                sidebarRow(title: "Settings", systemImage: "gearshape", destination: .settings)
            }
        }
        .listStyle(.sidebar)
        .mobileGroupedListSurface()
        .mobileAudioFileDropTarget(onDropAudioURLs: onDropAudioURLs)
    }

    private func sidebarRow(
        title: String,
        systemImage: String,
        destination: IPadSidebarDestination
    ) -> some View {
        NavigationLink(value: destination) {
            Label(title, systemImage: systemImage)
        }
        .mobilePointerHover(.highlight)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private var syncSidebarIndicator: some View {
        switch syncPhase {
        case .syncing:
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
        case .storageFull, .error:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(palette.criticalColor)
                .accessibilityHidden(true)
        case .pausedBackground:
            Image(systemName: "pause.circle")
                .font(.caption)
                .foregroundStyle(palette.cautionColor)
                .accessibilityHidden(true)
        case .idle, .searching, .pairing:
            EmptyView()
        }
    }

    // MARK: - Detail Destination Routing

    @ViewBuilder
    private var detailBody: some View {
        switch selection {
        case .home:
            if isLoadingInitialLibrary {
                ProgressView("Loading library")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.canvasBackground)
            } else if isLibraryEmpty {
                emptyStateContent()
            } else {
                homeContent()
            }
        case .search:
            if isLoadingInitialLibrary {
                ProgressView("Loading library")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.canvasBackground)
            } else if isLibraryEmpty {
                emptyStateContent()
            } else {
                searchContent()
            }
        case .library(let category):
            if isLoadingInitialLibrary {
                ProgressView("Loading library")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.canvasBackground)
            } else if isLibraryEmpty {
                emptyStateContent()
            } else {
                libraryCategoryContent(category)
            }
        case .playlist(let playlistID):
            playlistDetailContent(playlistID)
        case .smartPlaylist(let playlistID):
            smartPlaylistDetailContent(playlistID)
        case .macSync:
            syncStatusContent()
        case .importMusic:
            importHubContent()
        case .settings:
            settingsContent()
        }
    }

    // MARK: - Multi-Window & Workspace Toolbar

    private var detailSuppliesOwnNowPlayingToolbarItem: Bool {
        if case .smartPlaylist = selection {
            return true
        }
        return false
    }

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if nowPlayingState.currentTrack != nil, !detailSuppliesOwnNowPlayingToolbarItem {
                Button {
                    isPresentingNowPlaying = true
                } label: {
                    Label("Now Playing", systemImage: "waveform")
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Open Now Playing")
            }

            Menu {
                Button("Customize Workspace", systemImage: "slider.horizontal.3") { customize = true }
                Button("Open Here", systemImage: "play.rectangle") { isPresentingNowPlaying = true }
                Button {
                    if let custom = onOpenNewWindow {
                        custom()
                    } else {
                        openWindow(id: MobileWindowID.main)
                    }
                } label: {
                    Label("New Window", systemImage: "macwindow.badge.plus")
                }

                Button {
                    if let custom = onOpenNowPlayingWindow {
                        custom()
                    } else {
                        openWindow(id: MobileWindowID.nowPlaying)
                    }
                } label: {
                    Label("New Player Window", systemImage: "rectangle.split.2x1")
                }
            } label: {
                Label("New Window", systemImage: "plus.rectangle.on.rectangle")
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Window options")
            .accessibilityHint("Open a new library window or a dedicated Now Playing window.")
        }
    }
}

// MARK: - Docked iPad Mini-Player Bar (Native Material)

public struct IPadMiniPlayerDockBar<ArtworkContent: View>: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions
    public let metrics: MobileLayoutMetrics
    public let clock: MobilePlaybackClock?
    public let artwork: (Track?) -> ArtworkContent
    public let onExpandNowPlaying: () -> Void
    public let onOpenLyrics: () -> Void
    public let onOpenQueue: () -> Void

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        metrics: MobileLayoutMetrics,
        clock: MobilePlaybackClock? = nil,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent,
        onExpandNowPlaying: @escaping () -> Void,
        onOpenLyrics: @escaping () -> Void,
        onOpenQueue: @escaping () -> Void
    ) {
        self.state = state
        self.actions = actions
        self.metrics = metrics
        self.clock = clock
        self.artwork = artwork
        self.onExpandNowPlaying = onExpandNowPlaying
        self.onOpenLyrics = onOpenLyrics
        self.onOpenQueue = onOpenQueue
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let clock {
                IPadDockProgressLine(clock: clock, fallbackDuration: state.duration)
            } else {
                Divider()
            }

            HStack(spacing: MobileDesignTokens.space12) {
                Button {
                    onExpandNowPlaying()
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        artwork(state.currentTrack)
                            .frame(width: 44, height: 44)
                            .mobileArtworkFrame(cornerRadius: MobileDesignTokens.artworkCompactRadius)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            let tpl = studio.value.metadataTemplate
                            let resolved = state.currentTrack.map { tpl.resolve(for: $0) }
                            let line2IntentionallyEmpty = (tpl.preset == .custom && tpl.line2Tokens.isEmpty)
                            let primaryText: String = {
                                guard let track = state.currentTrack else { return "Not Playing" }
                                let rendered = resolved?.line1 ?? ""
                                return rendered.isEmpty ? MobileDesignTokens.trackDisplayTitle(for: track) : rendered
                            }()
                            Text(primaryText)
                                .font(palette.headingFont(.subheadline, baseSize: 15))
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                            if let track = state.currentTrack, !line2IntentionallyEmpty {
                                let rendered = resolved?.line2 ?? ""
                                Text(rendered.isEmpty ? subtitle(for: track) : rendered)
                                    .font(palette.captionFont(.caption, baseSize: 12))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel(dockAccessibilityLabel)
                .accessibilityHint("Open full Now Playing view")

                HStack(spacing: MobileDesignTokens.space4) {
                    if metrics.widthClass == .expanded && !dynamicTypeSize.isAccessibilitySize {
                        Button {
                            actions.onToggleShuffle()
                        } label: {
                            Image(systemName: "shuffle")
                                .foregroundStyle(state.isShuffleEnabled ? palette.accentColor : palette.secondaryInk)
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel(state.isShuffleEnabled ? "Shuffle on" : "Shuffle off")
                    }

                    if metrics.containerWidth >= 460 && !dynamicTypeSize.isAccessibilitySize {
                        Button {
                            actions.onPreviousTrack()
                        } label: {
                            Image(systemName: "backward.fill")
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Previous track")
                    }

                    Button {
                        actions.onTogglePlayPause()
                    } label: {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

                    Button {
                        actions.onNextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.canSkipForward)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Next track")

                    if metrics.widthClass == .expanded && !dynamicTypeSize.isAccessibilitySize {
                        Button {
                            actions.onCycleRepeatMode()
                        } label: {
                            Image(systemName: state.repeatMode == .one ? "repeat.1" : "repeat")
                                .foregroundStyle(state.repeatMode == .off ? palette.secondaryInk : palette.accentColor)
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel(state.repeatMode == .off ? "Repeat off" : (state.repeatMode == .one ? "Repeat current song" : "Repeat queue"))
                    }

                    if !dynamicTypeSize.isAccessibilitySize && metrics.containerWidth >= 650 {
                        Divider()
                            .frame(height: 20)
                            .padding(.horizontal, MobileDesignTokens.space4)

                        Button {
                            onOpenLyrics()
                        } label: {
                            Image(systemName: "quote.bubble")
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Show lyrics")

                        Button {
                            onOpenQueue()
                        } label: {
                            Image(systemName: "list.bullet")
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Show queue")
                    }
                    Menu {
                        Button("Open Here", systemImage: "arrow.up.left.and.arrow.down.right", action: onExpandNowPlaying)
                        Button("Previous", systemImage: "backward.fill", action: actions.onPreviousTrack)
                        Button("Next", systemImage: "forward.fill", action: actions.onNextTrack)
                        Button("Shuffle", systemImage: "shuffle", action: actions.onToggleShuffle)
                        Button("Repeat", systemImage: "repeat", action: actions.onCycleRepeatMode)
                        Button("Up Next", systemImage: "list.bullet", action: onOpenQueue)
                        Button("Lyrics", systemImage: "quote.bubble", action: onOpenLyrics)
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    }.accessibilityLabel("More playback actions")
                }
            }
            .padding(.horizontal, metrics.horizontalMargin)
            .padding(.vertical, studio.value.listening.iPadDockHeight == .studio ? 20 : 8)
        }
        .background(palette.studio.transportBackground.color)
    }

    @Environment(\.mobileStudio) private var studio
    private var dockAccessibilityLabel: String {
        guard let track = state.currentTrack else {
            return "Now Playing: Not Playing"
        }
        let title = MobileDesignTokens.trackDisplayTitle(for: track)
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        return "Now Playing: \(title) by \(artist), \(state.isPlaying ? "Playing" : "Paused")"
    }

    private func subtitle(for track: Track) -> String {
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        guard metrics.widthClass == .expanded else { return artist }
        var parts: [String] = [artist]
        if !state.telemetry.codecName.isEmpty {
            parts.append(state.telemetry.codecName)
        }
        if state.telemetry.bitDepth > 0 && state.telemetry.sampleRateHz > 0 {
            let khzText = MobileDesignTokens.formatSampleRate(hz: state.telemetry.sampleRateHz)
            parts.append("\(state.telemetry.bitDepth)-bit / \(khzText)")
        }
        return parts.joined(separator: " · ")
    }
}

private struct IPadDockProgressLine: View {
    @ObservedObject var clock: MobilePlaybackClock
    let fallbackDuration: Double
    @Environment(\.mobileThemePalette) private var palette

    private var fraction: CGFloat {
        let total = max(clock.duration, fallbackDuration)
        guard total > 0 else { return 0 }
        return CGFloat(min(1.0, max(0.0, clock.currentTime / total)))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(palette.separator.opacity(0.45))
                Rectangle()
                    .fill(palette.accentColor)
                    .frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

struct IPadStudioControls: View {
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        Section("This Window") {
            Picker("Arrangement", selection: studio.binding(\.listening.iPadArrangement)) {
                ForEach(StudioIPadArrangement.allCases) { Text($0.displayName).tag($0) }
            }
            LabeledContent("Player split", value: studio.value.listening.iPadSplitRatio.formatted(.percent.precision(.fractionLength(0))))
            Slider(value: studio.binding(\.listening.iPadSplitRatio), in: 0.35...0.65, step: 0.01)
                .accessibilityLabel("Player split")
            if !metrics.nowPlayingUsesSplitLayout(dynamicTypeSize: type) { Text("Stacked at this width").font(.caption) }
            Picker("Dock", selection: studio.binding(\.listening.iPadDockHeight)) {
                ForEach(StudioTransportHeight.allCases) { Text($0.displayName).tag($0) }
            }
        }
        Section("Songs Browser") {
            Toggle("Thumbnail Facets on Songs", isOn: studio.binding(\.iPadThumbnailFacets))
            if studio.value.iPadThumbnailFacets {
                Picker("Thumbnail Size", selection: studio.binding(\.iPadThumbnailSize)) {
                    ForEach(StudioThumbnailSize.allCases) { Text($0.displayName).tag($0) }
                }
            }
        }
    }
}

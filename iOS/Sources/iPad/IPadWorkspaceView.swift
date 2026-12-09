import SwiftUI
import SonoKeepCore

// MARK: - iPad Sidebar Destination Model

/// Every top-level, library, playlist, sync, import, and settings destination in the iPad sidebar.
public enum IPadSidebarDestination: Hashable, Sendable, Identifiable {
    case home
    case search
    case library(MobileLibraryCategory)
    case playlist(UUID)
    case macSync
    case importMusic
    case settings

    public var id: String {
        switch self {
        case .home: return "home"
        case .search: return "search"
        case .library(let category): return "library:\(category.rawValue)"
        case .playlist(let id): return "playlist:\(id.uuidString)"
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
        case .library, .playlist:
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
    SearchContent: View,
    NowPlayingContent: View,
    MiniArtworkContent: View,
    EmptyStateContent: View,
    ImportContent: View,
    SyncContent: View,
    SettingsContent: View
>: View {
    @Binding public var selection: IPadSidebarDestination
    @Binding public var isPresentingNowPlaying: Bool
    @Binding public var nowPlayingPanel: IPadNowPlayingPanel

    public let isLibraryEmpty: Bool
    public let sidebarPlaylists: [ManualPlaylist]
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
    private let searchContent: () -> SearchContent
    private let nowPlayingContent: (Binding<IPadNowPlayingPanel>) -> NowPlayingContent
    private let miniArtworkContent: (Track?) -> MiniArtworkContent
    private let emptyStateContent: () -> EmptyStateContent
    private let importHubContent: () -> ImportContent
    private let syncStatusContent: () -> SyncContent
    private let settingsContent: () -> SettingsContent

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.openWindow) private var openWindow

    public init(
        selection: Binding<IPadSidebarDestination>,
        isPresentingNowPlaying: Binding<Bool>,
        nowPlayingPanel: Binding<IPadNowPlayingPanel>,
        isLibraryEmpty: Bool = false,
        sidebarPlaylists: [ManualPlaylist] = [],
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
        @ViewBuilder search: @escaping () -> SearchContent,
        @ViewBuilder nowPlaying: @escaping (Binding<IPadNowPlayingPanel>) -> NowPlayingContent,
        @ViewBuilder miniArtwork: @escaping (Track?) -> MiniArtworkContent,
        @ViewBuilder emptyState: @escaping () -> EmptyStateContent,
        @ViewBuilder importHub: @escaping () -> ImportContent,
        @ViewBuilder syncStatus: @escaping () -> SyncContent,
        @ViewBuilder settings: @escaping () -> SettingsContent
    ) {
        self._selection = selection
        self._isPresentingNowPlaying = isPresentingNowPlaying
        self._nowPlayingPanel = nowPlayingPanel
        self.isLibraryEmpty = isLibraryEmpty
        self.sidebarPlaylists = sidebarPlaylists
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
        self.searchContent = search
        self.nowPlayingContent = nowPlaying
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
                    NavigationStack {
                        detailBody
                            .navigationBarTitleDisplayMode(.large)
                            .toolbar {
                                workspaceToolbar
                            }
                    }
                    .mobileAudioFileDropTarget(onDropAudioURLs: onDropAudioURLs)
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
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .fullScreenCover(isPresented: $isPresentingNowPlaying) {
            nowPlayingContent($nowPlayingPanel)
        }
    }

    // MARK: - Sidebar

    private var sidebarSelectionBinding: Binding<IPadSidebarDestination?> {
        Binding(
            get: { selection },
            set: { newValue in
                if let newValue {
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

            if !sidebarPlaylists.isEmpty {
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
                        .accessibilityValue("\(playlist.trackIDs.count) tracks")
                        .accessibilityHint("Drop songs here to add them to this playlist.")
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
            if isLibraryEmpty {
                emptyStateContent()
            } else {
                homeContent()
            }
        case .search:
            if isLibraryEmpty {
                emptyStateContent()
            } else {
                searchContent()
            }
        case .library(let category):
            if isLibraryEmpty {
                emptyStateContent()
            } else {
                libraryCategoryContent(category)
            }
        case .playlist(let playlistID):
            playlistDetailContent(playlistID)
        case .macSync:
            syncStatusContent()
        case .importMusic:
            importHubContent()
        case .settings:
            settingsContent()
        }
    }

    // MARK: - Multi-Window & Workspace Toolbar

    @ToolbarContentBuilder
    private var workspaceToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if nowPlayingState.currentTrack != nil {
                Button {
                    isPresentingNowPlaying = true
                } label: {
                    Label("Now Playing", systemImage: "waveform")
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Open Now Playing")
            }

            Menu {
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
                    Label("Now Playing Window", systemImage: "rectangle.split.2x1")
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
                            Text(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? "Not Playing")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(1)

                            if let track = state.currentTrack {
                                Text(subtitle(for: track))
                                    .font(.caption)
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
                .accessibilityLabel("Now Playing: \(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? "Not Playing")")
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

                    if !dynamicTypeSize.isAccessibilitySize {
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
                }
            }
            .padding(.horizontal, metrics.horizontalMargin)
            .padding(.vertical, MobileDesignTokens.space8)
        }
        .background(.bar)
    }

    private func subtitle(for track: Track) -> String {
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        guard metrics.widthClass == .expanded else { return artist }
        var parts: [String] = [artist]
        if !state.telemetry.codecName.isEmpty {
            parts.append(state.telemetry.codecName)
        }
        if state.telemetry.bitDepth > 0 && state.telemetry.sampleRateHz > 0 {
            let khz = Double(state.telemetry.sampleRateHz) / 1000.0
            let khzText = khz.truncatingRemainder(dividingBy: 1) == 0
                ? String(format: "%.0f kHz", khz)
                : String(format: "%.1f kHz", khz)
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

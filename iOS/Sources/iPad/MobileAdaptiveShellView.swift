import SwiftUI
import SonoKeepCore

// MARK: - Adaptive iPhone & iPad Root Shell

/// Unified root navigation shell for SonoKeep on iPhone and iPad.
/// - `horizontalSizeClass == .regular`: renders `IPadWorkspaceView` (collapsible sidebar, multi-column
///   content, Stage Manager responsive layout, multi-window controls, drag & drop, split Now Playing).
/// - `horizontalSizeClass == .compact`: renders a native 3-tab `TabView` (`Home`, `Library`, `Search`)
///   with iOS 26+ `tabViewBottomAccessory` + `.tabBarMinimizeBehavior(.onScrollDown)`, iOS 18+ `Tab(...)`
///   with a docked mini-player bar, and iOS 17 `.tabItem` with the same docked mini-player bar.
public struct MobileAdaptiveShellView<
    HomeContent: View,
    CompactLibraryContent: View,
    LibraryCategoryContent: View,
    PlaylistContent: View,
    SearchContent: View,
    CompactNowPlayingContent: View,
    IPadNowPlayingContent: View,
    MiniArtworkContent: View,
    EmptyStateContent: View,
    ImportContent: View,
    SyncContent: View,
    SettingsContent: View
>: View {
    public let isLibraryEmpty: Bool
    public let cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement
    public let sidebarPlaylists: [ManualPlaylist]
    public let syncPhase: MobileSyncPhase
    public let nowPlayingState: IPadNowPlayingState
    public let nowPlayingActions: IPadNowPlayingActions
    public let playbackClock: MobilePlaybackClock?

    public let onDropAudioURLs: ([URL]) -> Void
    public let onDropTracksToPlaylist: ([UUID], UUID) -> Void
    public let onImportFromFiles: () -> Void
    public let onSyncWithMacNow: () -> Void
    public let onFocusSearch: () -> Void
    public let onCompactSheetVisibilityChanged: ((Bool) -> Void)?

    private let homeContent: () -> HomeContent
    private let compactLibraryContent: () -> CompactLibraryContent
    private let libraryCategoryContent: (MobileLibraryCategory) -> LibraryCategoryContent
    private let playlistDetailContent: (UUID) -> PlaylistContent
    private let searchContent: () -> SearchContent
    private let compactNowPlayingContent: (Binding<IPadNowPlayingPanel>) -> CompactNowPlayingContent
    private let iPadNowPlayingContent: (Binding<IPadNowPlayingPanel>) -> IPadNowPlayingContent
    private let miniArtworkContent: (Track?) -> MiniArtworkContent
    private let emptyStateContent: () -> EmptyStateContent
    private let importHubContent: () -> ImportContent
    private let syncStatusContent: () -> SyncContent
    private let settingsContent: () -> SettingsContent

    @State private var selectedTab: MobileRootTab = .home
    @State private var sidebarDestination: IPadSidebarDestination = .home
    @State private var lastLibraryCategory: MobileLibraryCategory = .albums
    @State private var isPresentingNowPlaying = false
    @State private var nowPlayingPanel: IPadNowPlayingPanel = .upNext
    @State private var activeCompactSheet: CompactUtilitySheet?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.openWindow) private var openWindow

    public enum CompactUtilitySheet: String, Identifiable {
        case settings
        case macSync
        case importMusic

        public var id: String { rawValue }
    }

    public init(
        isLibraryEmpty: Bool = false,
        cosmetics: CosmeticPreferences = CosmeticPreferences(),
        entitlement: SupporterEntitlement = .free,
        sidebarPlaylists: [ManualPlaylist] = [],
        syncPhase: MobileSyncPhase = .idle,
        nowPlayingState: IPadNowPlayingState = .empty,
        nowPlayingActions: IPadNowPlayingActions = IPadNowPlayingActions(),
        playbackClock: MobilePlaybackClock? = nil,
        onDropAudioURLs: @escaping ([URL]) -> Void = { _ in },
        onDropTracksToPlaylist: @escaping ([UUID], UUID) -> Void = { _, _ in },
        onImportFromFiles: @escaping () -> Void = {},
        onSyncWithMacNow: @escaping () -> Void = {},
        onFocusSearch: @escaping () -> Void = {},
        onCompactSheetVisibilityChanged: ((Bool) -> Void)? = nil,
        @ViewBuilder home: @escaping () -> HomeContent,
        @ViewBuilder compactLibrary: @escaping () -> CompactLibraryContent,
        @ViewBuilder libraryCategory: @escaping (MobileLibraryCategory) -> LibraryCategoryContent,
        @ViewBuilder playlistDetail: @escaping (UUID) -> PlaylistContent,
        @ViewBuilder search: @escaping () -> SearchContent,
        @ViewBuilder compactNowPlaying: @escaping (Binding<IPadNowPlayingPanel>) -> CompactNowPlayingContent,
        @ViewBuilder iPadNowPlaying: @escaping (Binding<IPadNowPlayingPanel>) -> IPadNowPlayingContent,
        @ViewBuilder miniArtwork: @escaping (Track?) -> MiniArtworkContent,
        @ViewBuilder emptyState: @escaping () -> EmptyStateContent,
        @ViewBuilder importHub: @escaping () -> ImportContent,
        @ViewBuilder syncStatus: @escaping () -> SyncContent,
        @ViewBuilder settings: @escaping () -> SettingsContent
    ) {
        self.isLibraryEmpty = isLibraryEmpty
        self.cosmetics = cosmetics
        self.entitlement = entitlement
        self.sidebarPlaylists = sidebarPlaylists
        self.syncPhase = syncPhase
        self.nowPlayingState = nowPlayingState
        self.nowPlayingActions = nowPlayingActions
        self.playbackClock = playbackClock
        self.onDropAudioURLs = onDropAudioURLs
        self.onDropTracksToPlaylist = onDropTracksToPlaylist
        self.onImportFromFiles = onImportFromFiles
        self.onSyncWithMacNow = onSyncWithMacNow
        self.onFocusSearch = onFocusSearch
        self.onCompactSheetVisibilityChanged = onCompactSheetVisibilityChanged
        self.homeContent = home
        self.compactLibraryContent = compactLibrary
        self.libraryCategoryContent = libraryCategory
        self.playlistDetailContent = playlistDetail
        self.searchContent = search
        self.compactNowPlayingContent = compactNowPlaying
        self.iPadNowPlayingContent = iPadNowPlaying
        self.miniArtworkContent = miniArtwork
        self.emptyStateContent = emptyState
        self.importHubContent = importHub
        self.syncStatusContent = syncStatus
        self.settingsContent = settings
    }

    public var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                IPadWorkspaceView(
                    selection: $sidebarDestination,
                    isPresentingNowPlaying: $isPresentingNowPlaying,
                    nowPlayingPanel: $nowPlayingPanel,
                    isLibraryEmpty: isLibraryEmpty,
                    sidebarPlaylists: sidebarPlaylists,
                    syncPhase: syncPhase,
                    nowPlayingState: nowPlayingState,
                    nowPlayingActions: nowPlayingActions,
                    playbackClock: playbackClock,
                    onDropAudioURLs: onDropAudioURLs,
                    onDropTracksToPlaylist: onDropTracksToPlaylist,
                    home: homeContent,
                    libraryCategory: libraryCategoryContent,
                    playlistDetail: playlistDetailContent,
                    search: searchContent,
                    nowPlaying: iPadNowPlayingContent,
                    miniArtwork: miniArtworkContent,
                    emptyState: emptyStateContent,
                    importHub: importHubContent,
                    syncStatus: syncStatusContent,
                    settings: settingsContent
                )
            } else {
                compactPhoneShell
            }
        }
        .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        .mobileKeyboardActions(keyboardCommandActions)
        .onChange(of: sidebarDestination) { _, destination in
            if case .library(let category) = destination {
                lastLibraryCategory = category
            }
            let mapped = destination.correspondingRootTab
            if selectedTab != mapped {
                selectedTab = mapped
            }
        }
        .onChange(of: selectedTab) { _, tab in
            guard horizontalSizeClass == .compact else { return }
            switch tab {
            case .home:
                sidebarDestination = .home
            case .library:
                sidebarDestination = .library(lastLibraryCategory)
            case .search:
                sidebarDestination = .search
            }
        }
    }

    // MARK: - iPhone / Compact Stage Manager 3-Tab Shell

    private var compactPhoneShell: some View {
        GeometryReader { proxy in
            let metrics = MobileLayoutMetrics(size: proxy.size)
            compactTabView
                .environment(\.mobileLayoutMetrics, metrics)
        }
        .mobileAudioFileDropTarget(onDropAudioURLs: onDropAudioURLs)
        .fullScreenCover(isPresented: $isPresentingNowPlaying) {
            compactNowPlayingContent($nowPlayingPanel)
                .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        }
        .sheet(item: $activeCompactSheet) { sheet in
            NavigationStack {
                Group {
                    switch sheet {
                    case .settings:
                        settingsContent()
                    case .macSync:
                        syncStatusContent()
                    case .importMusic:
                        importHubContent()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            activeCompactSheet = nil
                        }
                    }
                }
            }
            .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        }
        .onChange(of: activeCompactSheet) { _, newSheet in
            onCompactSheetVisibilityChanged?(newSheet != nil)
        }
    }

    @ViewBuilder
    private var compactTabView: some View {
        if #available(iOS 26.0, *) {
            let baseTabView = compactModernTabView(dockLegacyMiniPlayer: false)
                .tabBarMinimizeBehavior(.onScrollDown)

            if #available(iOS 26.1, *) {
                baseTabView
                    .tabViewBottomAccessory(isEnabled: nowPlayingState.currentTrack != nil) {
                        CompactMiniPlayerAccessoryView(
                            state: nowPlayingState,
                            actions: nowPlayingActions,
                            artwork: miniArtworkContent,
                            onExpand: {
                                isPresentingNowPlaying = true
                            }
                        )
                    }
            } else {
                baseTabView
                    .tabViewBottomAccessory {
                        if nowPlayingState.currentTrack != nil {
                            CompactMiniPlayerAccessoryView(
                                state: nowPlayingState,
                                actions: nowPlayingActions,
                                artwork: miniArtworkContent,
                                onExpand: {
                                    isPresentingNowPlaying = true
                                }
                            )
                        }
                    }
            }
        } else if #available(iOS 18.0, *) {
            compactModernTabView(dockLegacyMiniPlayer: true)
        } else {
            compactLegacyTabView
        }
    }

    @available(iOS 18.0, *)
    private func compactModernTabView(dockLegacyMiniPlayer: Bool) -> some View {
        TabView(selection: $selectedTab) {
            Tab(MobileRootTab.home.title, systemImage: MobileRootTab.home.systemImage, value: MobileRootTab.home) {
                compactHomeNavigationStack(dockLegacyMiniPlayer: dockLegacyMiniPlayer)
            }

            Tab(MobileRootTab.library.title, systemImage: MobileRootTab.library.systemImage, value: MobileRootTab.library) {
                compactLibraryNavigationStack(dockLegacyMiniPlayer: dockLegacyMiniPlayer)
            }

            Tab(MobileRootTab.search.title, systemImage: MobileRootTab.search.systemImage, value: MobileRootTab.search, role: .search) {
                compactSearchNavigationStack(dockLegacyMiniPlayer: dockLegacyMiniPlayer)
            }
        }
    }

    private var compactLegacyTabView: some View {
        TabView(selection: $selectedTab) {
            compactHomeNavigationStack(dockLegacyMiniPlayer: true)
                .tabItem {
                    Label(MobileRootTab.home.title, systemImage: MobileRootTab.home.systemImage)
                }
                .tag(MobileRootTab.home)

            compactLibraryNavigationStack(dockLegacyMiniPlayer: true)
                .tabItem {
                    Label(MobileRootTab.library.title, systemImage: MobileRootTab.library.systemImage)
                }
                .tag(MobileRootTab.library)

            compactSearchNavigationStack(dockLegacyMiniPlayer: true)
                .tabItem {
                    Label(MobileRootTab.search.title, systemImage: MobileRootTab.search.systemImage)
                }
                .tag(MobileRootTab.search)
        }
    }

    private func compactHomeNavigationStack(dockLegacyMiniPlayer: Bool) -> some View {
        applyingLegacyMiniPlayerInset(enabled: dockLegacyMiniPlayer) {
            NavigationStack {
                Group {
                    if isLibraryEmpty {
                        emptyStateContent()
                    } else {
                        homeContent()
                    }
                }
                .id(isLibraryEmpty)
                .navigationTitle(isLibraryEmpty ? "SonoKeep" : MobileRootTab.home.title)
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    compactUtilityToolbar
                }
            }
        }
    }

    private func compactLibraryNavigationStack(dockLegacyMiniPlayer: Bool) -> some View {
        applyingLegacyMiniPlayerInset(enabled: dockLegacyMiniPlayer) {
            NavigationStack {
                Group {
                    if isLibraryEmpty {
                        emptyStateContent()
                    } else {
                        compactLibraryContent()
                    }
                }
                .toolbar {
                    compactUtilityToolbar
                }
            }
        }
    }

    private func compactSearchNavigationStack(dockLegacyMiniPlayer: Bool) -> some View {
        applyingLegacyMiniPlayerInset(enabled: dockLegacyMiniPlayer) {
            NavigationStack {
                if isLibraryEmpty {
                    emptyStateContent()
                } else {
                    searchContent()
                }
            }
        }
    }

    @ViewBuilder
    private func applyingLegacyMiniPlayerInset<Content: View>(
        enabled: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if enabled {
            content()
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if nowPlayingState.currentTrack != nil {
                        CompactLegacyMiniPlayerBar(
                            state: nowPlayingState,
                            actions: nowPlayingActions,
                            clock: playbackClock,
                            artwork: miniArtworkContent,
                            onExpand: {
                                isPresentingNowPlaying = true
                            }
                        )
                    }
                }
        } else {
            content()
        }
    }

    @ToolbarContentBuilder
    private var compactUtilityToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !isLibraryEmpty {
                Button {
                    activeCompactSheet = .importMusic
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Music")
            }

            Button {
                activeCompactSheet = .settings
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Settings")
        }
    }

    // MARK: - Keyboard Shortcuts Wiring

    private var keyboardCommandActions: MobileKeyboardCommandActions {
        MobileKeyboardCommandActions(
            isPlaying: nowPlayingState.isPlaying,
            canNavigateTracks: nowPlayingState.currentTrack != nil,
            onTogglePlayPause: {
                nowPlayingActions.onTogglePlayPause()
            },
            onNextTrack: {
                nowPlayingActions.onNextTrack()
            },
            onPreviousTrack: {
                nowPlayingActions.onPreviousTrack()
            },
            onCommandUp: {
                if let rel = nowPlayingActions.onSeekRelative {
                    rel(15)
                } else {
                    let target = min(max(nowPlayingState.duration, 0), nowPlayingState.currentTime + 15)
                    nowPlayingActions.onSeek(target)
                }
            },
            onCommandDown: {
                if let rel = nowPlayingActions.onSeekRelative {
                    rel(-15)
                } else {
                    let target = max(0, nowPlayingState.currentTime - 15)
                    nowPlayingActions.onSeek(target)
                }
            },
            onSelectHome: {
                selectedTab = .home
                sidebarDestination = .home
            },
            onSelectLibrary: {
                selectedTab = .library
                sidebarDestination = .library(lastLibraryCategory)
            },
            onSelectSearch: {
                selectedTab = .search
                sidebarDestination = .search
            },
            onFocusSearch: {
                selectedTab = .search
                sidebarDestination = .search
                onFocusSearch()
            },
            onOpenNewWindow: {
                openWindow(id: MobileWindowID.main)
            },
            onOpenNowPlayingWindow: {
                openWindow(id: MobileWindowID.nowPlaying)
            },
            onToggleLyrics: {
                if isPresentingNowPlaying && nowPlayingPanel == .lyrics {
                    isPresentingNowPlaying = false
                } else {
                    nowPlayingPanel = .lyrics
                    isPresentingNowPlaying = true
                }
            },
            onToggleQueue: {
                if isPresentingNowPlaying && nowPlayingPanel == .upNext {
                    isPresentingNowPlaying = false
                } else {
                    nowPlayingPanel = .upNext
                    isPresentingNowPlaying = true
                }
            },
            onOpenSettings: {
                if horizontalSizeClass == .regular {
                    sidebarDestination = .settings
                } else {
                    activeCompactSheet = .settings
                }
            },
            onImportFromFiles: {
                onImportFromFiles()
            },
            onSyncWithMacNow: {
                onSyncWithMacNow()
            }
        )
    }
}

// MARK: - Native iOS 26 Tab Bar Bottom Accessory Mini-Player

@available(iOS 26.0, *)
public struct CompactMiniPlayerAccessoryView<ArtworkContent: View>: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions
    public let artwork: (Track?) -> ArtworkContent
    public let onExpand: () -> Void

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    public init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent,
        onExpand: @escaping () -> Void
    ) {
        self.state = state
        self.actions = actions
        self.artwork = artwork
        self.onExpand = onExpand
    }

    public var body: some View {
        let isInline = placement == .inline
        let artworkSize: CGFloat = isInline ? 28 : 36

        HStack(spacing: isInline ? MobileDesignTokens.space8 : MobileDesignTokens.space12) {
            Button {
                onExpand()
            } label: {
                HStack(spacing: isInline ? MobileDesignTokens.space8 : MobileDesignTokens.space12) {
                    artwork(state.currentTrack)
                        .frame(width: artworkSize, height: artworkSize)
                        .mobileArtworkFrame(cornerRadius: MobileDesignTokens.artworkCompactRadius)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? "Not Playing")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)

                        if !isInline, let track = state.currentTrack {
                            Text(MobileDesignTokens.artistDisplayName(for: track))
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Now Playing: \(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? "Not Playing")")
            .accessibilityHint("Open Now Playing")

            Button {
                actions.onTogglePlayPause()
            } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 36, minHeight: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

            if !isInline {
                Button {
                    actions.onNextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .frame(minWidth: 36, minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next track")
            }
        }
        .padding(.horizontal, MobileDesignTokens.space12)
        .padding(.vertical, MobileDesignTokens.space4)
    }
}

// MARK: - iOS 17–25 Docked Mini-Player Bar (Above Tab Bar)

public struct CompactLegacyMiniPlayerBar<ArtworkContent: View>: View {
    public let state: IPadNowPlayingState
    public let actions: IPadNowPlayingActions
    public let clock: MobilePlaybackClock?
    public let artwork: (Track?) -> ArtworkContent
    public let onExpand: () -> Void

    @Environment(\.mobileThemePalette) private var palette

    public init(
        state: IPadNowPlayingState,
        actions: IPadNowPlayingActions,
        clock: MobilePlaybackClock? = nil,
        @ViewBuilder artwork: @escaping (Track?) -> ArtworkContent,
        onExpand: @escaping () -> Void
    ) {
        self.state = state
        self.actions = actions
        self.clock = clock
        self.artwork = artwork
        self.onExpand = onExpand
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: MobileDesignTokens.space12) {
                Button {
                    onExpand()
                } label: {
                    HStack(spacing: MobileDesignTokens.space12) {
                        artwork(state.currentTrack)
                            .frame(width: 36, height: 36)
                            .mobileArtworkFrame(cornerRadius: MobileDesignTokens.artworkCompactRadius)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? "Not Playing")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(1)

                            if let track = state.currentTrack {
                                Text(MobileDesignTokens.artistDisplayName(for: track))
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Now Playing: \(state.currentTrack.map(MobileDesignTokens.trackDisplayTitle(for:)) ?? "Not Playing")")
                .accessibilityHint("Open Now Playing")

                Button {
                    actions.onTogglePlayPause()
                } label: {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.body.weight(.semibold))
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

                Button {
                    actions.onNextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .frame(minWidth: 40, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.queue.count <= 1 && state.repeatMode == .off)
                .accessibilityLabel("Next track")
            }
            .padding(.horizontal, MobileDesignTokens.space12)
            .padding(.vertical, MobileDesignTokens.space8)

            if let clock {
                CompactLegacyMiniPlayerProgressLine(clock: clock, fallbackDuration: state.duration)
            }
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.separator.opacity(0.45), lineWidth: palette.hairlineWidth)
        )
        .padding(.horizontal, MobileDesignTokens.space8)
        .padding(.bottom, MobileDesignTokens.space4)
    }
}

private struct CompactLegacyMiniPlayerProgressLine: View {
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
                    .fill(palette.separator.opacity(0.35))
                Rectangle()
                    .fill(palette.accentColor)
                    .frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

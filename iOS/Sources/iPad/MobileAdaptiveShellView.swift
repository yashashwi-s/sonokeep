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
    SmartPlaylistContent: View,
    DeepLinkContent: View,
    SearchContent: View,
    CompactNowPlayingContent: View,
    IPadNowPlayingContent: View,
    MiniArtworkContent: View,
    EmptyStateContent: View,
    ImportContent: View,
    SyncContent: View,
    SettingsContent: View
>: View {
    public let isLoadingInitialLibrary: Bool
    public let isLibraryEmpty: Bool
    public let cosmetics: CosmeticPreferences
    public let entitlement: SupporterEntitlement
    public let sidebarPlaylists: [ManualPlaylist]
    public let sidebarSmartPlaylists: [SmartPlaylist]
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
    private let smartPlaylistDetailContent: (UUID) -> SmartPlaylistContent
    private let deepLinkDestinationContent: (MobileDeepLinkDestination) -> DeepLinkContent
    private let searchContent: () -> SearchContent
    private let compactNowPlayingContent: (Binding<IPadNowPlayingPanel?>) -> CompactNowPlayingContent
    private let iPadNowPlayingContent: (Binding<IPadNowPlayingPanel>) -> IPadNowPlayingContent
    private let miniArtworkContent: (Track?) -> MiniArtworkContent
    private let emptyStateContent: () -> EmptyStateContent
    private let importHubContent: () -> ImportContent
    private let syncStatusContent: () -> SyncContent
    private let settingsContent: () -> SettingsContent

    @State private var selectedTab: MobileRootTab = .home
    @State private var sidebarDestination: IPadSidebarDestination = .home
    @State private var iPadDetailPath = NavigationPath()
    @State private var compactLibraryPath = NavigationPath()
    @State private var lastLibraryCategory: MobileLibraryCategory = .albums
    @State private var isPresentingNowPlaying = false
    @State private var nowPlayingPanel: IPadNowPlayingPanel = .upNext
    @State private var compactPanel: IPadNowPlayingPanel?
    @State private var activeCompactSheet: CompactUtilitySheet?
    @State private var pendingActionAfterNowPlayingDismiss: PostNowPlayingAction?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.openWindow) private var openWindow

    private enum PostNowPlayingAction {
        case openCompactSettings
        case importFromFiles
    }

    public enum CompactUtilitySheet: String, Identifiable {
        case settings
        case macSync
        case importMusic

        public var id: String { rawValue }
    }

    public init(
        isLoadingInitialLibrary: Bool = false,
        isLibraryEmpty: Bool = false,
        cosmetics: CosmeticPreferences = CosmeticPreferences(),
        entitlement: SupporterEntitlement = .free,
        sidebarPlaylists: [ManualPlaylist] = [],
        sidebarSmartPlaylists: [SmartPlaylist] = [],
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
        @ViewBuilder smartPlaylistDetail: @escaping (UUID) -> SmartPlaylistContent,
        @ViewBuilder deepLinkDestination: @escaping (MobileDeepLinkDestination) -> DeepLinkContent,
        @ViewBuilder search: @escaping () -> SearchContent,
        @ViewBuilder compactNowPlaying: @escaping (Binding<IPadNowPlayingPanel?>) -> CompactNowPlayingContent,
        @ViewBuilder iPadNowPlaying: @escaping (Binding<IPadNowPlayingPanel>) -> IPadNowPlayingContent,
        @ViewBuilder miniArtwork: @escaping (Track?) -> MiniArtworkContent,
        @ViewBuilder emptyState: @escaping () -> EmptyStateContent,
        @ViewBuilder importHub: @escaping () -> ImportContent,
        @ViewBuilder syncStatus: @escaping () -> SyncContent,
        @ViewBuilder settings: @escaping () -> SettingsContent
    ) {
        self.isLoadingInitialLibrary = isLoadingInitialLibrary
        self.isLibraryEmpty = isLibraryEmpty
        self.cosmetics = cosmetics
        self.entitlement = entitlement
        self.sidebarPlaylists = sidebarPlaylists
        self.sidebarSmartPlaylists = sidebarSmartPlaylists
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
        self.smartPlaylistDetailContent = smartPlaylistDetail
        self.deepLinkDestinationContent = deepLinkDestination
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
                    detailPath: $iPadDetailPath,
                    isPresentingNowPlaying: $isPresentingNowPlaying,
                    nowPlayingPanel: $nowPlayingPanel,
                    isLoadingInitialLibrary: isLoadingInitialLibrary,
                    isLibraryEmpty: isLibraryEmpty,
                    sidebarPlaylists: sidebarPlaylists,
                    sidebarSmartPlaylists: sidebarSmartPlaylists,
                    syncPhase: syncPhase,
                    nowPlayingState: nowPlayingState,
                    nowPlayingActions: nowPlayingActions,
                    playbackClock: playbackClock,
                    onDropAudioURLs: onDropAudioURLs,
                    onDropTracksToPlaylist: onDropTracksToPlaylist,
                    home: homeContent,
                    libraryCategory: libraryCategoryContent,
                    playlistDetail: playlistDetailContent,
                    smartPlaylistDetail: smartPlaylistDetailContent,
                    deepLinkDestination: deepLinkDestinationContent,
                    search: searchContent,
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
        .fullScreenCover(
            isPresented: $isPresentingNowPlaying,
            onDismiss: {
                compactPanel = nil
                if let pending = pendingActionAfterNowPlayingDismiss {
                    pendingActionAfterNowPlayingDismiss = nil
                    switch pending {
                    case .openCompactSettings:
                        activeCompactSheet = .settings
                    case .importFromFiles:
                        onImportFromFiles()
                    }
                }
            }
        ) {
            Group {
                if horizontalSizeClass == .regular {
                    iPadNowPlayingContent($nowPlayingPanel)
                } else {
                    compactNowPlayingContent($compactPanel)
                }
            }
            .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        }
        .onChange(of: horizontalSizeClass) { oldSize, newSize in
            if oldSize == .regular && newSize == .compact {
                switch sidebarDestination {
                case .settings:
                    activeCompactSheet = .settings
                case .macSync:
                    activeCompactSheet = .macSync
                case .importMusic:
                    activeCompactSheet = .importMusic
                default:
                    break
                }
            } else if oldSize == .compact && newSize == .regular, let sheet = activeCompactSheet {
                activeCompactSheet = nil
                iPadDetailPath = NavigationPath()
                switch sheet {
                case .settings:
                    sidebarDestination = .settings
                case .macSync:
                    sidebarDestination = .macSync
                case .importMusic:
                    sidebarDestination = .importMusic
                }
            }
        }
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
        .onAppear {
            MobileIntentRouter.shared.onOpenDestination = { destination in
                handleDeepLink(destination)
            }
            if let pending = MobileIntentRouter.shared.consumePendingDestination() {
                handleDeepLink(pending)
            }
        }
    }

    private func handleDeepLink(_ destination: MobileDeepLinkDestination) {
        switch destination {
        case .nowPlaying:
            activeCompactSheet = nil
            isPresentingNowPlaying = true
        case .home:
            isPresentingNowPlaying = false
            activeCompactSheet = nil
            selectedTab = .home
            iPadDetailPath = NavigationPath()
            sidebarDestination = .home
        case .library:
            isPresentingNowPlaying = false
            activeCompactSheet = nil
            selectedTab = .library
            compactLibraryPath = NavigationPath()
            iPadDetailPath = NavigationPath()
            sidebarDestination = .library(.albums)
        case .loved:
            isPresentingNowPlaying = false
            activeCompactSheet = nil
            selectedTab = .library
            compactLibraryPath = NavigationPath([MobileDeepLinkDestination.loved])
            iPadDetailPath = NavigationPath([MobileDeepLinkDestination.loved])
            sidebarDestination = .library(.songs)
        case .recentlyAdded:
            isPresentingNowPlaying = false
            activeCompactSheet = nil
            selectedTab = .library
            compactLibraryPath = NavigationPath([MobileDeepLinkDestination.recentlyAdded])
            iPadDetailPath = NavigationPath([MobileDeepLinkDestination.recentlyAdded])
            sidebarDestination = .library(.albums)
        case .search:
            isPresentingNowPlaying = false
            activeCompactSheet = nil
            selectedTab = .search
            iPadDetailPath = NavigationPath()
            sidebarDestination = .search
            onFocusSearch()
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if sheet == .settings {
                    MobilePreviewBar()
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
        #if compiler(>=6.2)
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
            } else if nowPlayingState.currentTrack != nil {
                baseTabView
                    .tabViewBottomAccessory {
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
            }
        } else if #available(iOS 18.0, *) {
            compactModernTabView(dockLegacyMiniPlayer: true)
        } else {
            compactLegacyTabView
        }
        #else
        if #available(iOS 18.0, *) {
            compactModernTabView(dockLegacyMiniPlayer: true)
        } else {
            compactLegacyTabView
        }
        #endif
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
                    if isLoadingInitialLibrary {
                        ProgressView("Loading library")
                    } else if isLibraryEmpty {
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
            NavigationStack(path: $compactLibraryPath) {
                Group {
                    if isLoadingInitialLibrary {
                        ProgressView("Loading library")
                            .navigationTitle("SonoKeep")
                    } else if isLibraryEmpty {
                        emptyStateContent()
                            .navigationTitle("SonoKeep")
                    } else {
                        compactLibraryContent()
                    }
                }
                .id(isLibraryEmpty)
                .navigationDestination(for: MobileDeepLinkDestination.self) { destination in
                    deepLinkDestinationContent(destination)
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
                Group {
                    if isLoadingInitialLibrary {
                        ProgressView("Loading library")
                            .navigationTitle("SonoKeep")
                            .toolbar { compactUtilityToolbar }
                    } else if isLibraryEmpty {
                        emptyStateContent()
                            .navigationTitle("SonoKeep")
                            .toolbar { compactUtilityToolbar }
                    } else {
                        searchContent()
                    }
                }
                .id(isLibraryEmpty)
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
                isPresentingNowPlaying = false
                selectedTab = .home
                iPadDetailPath = NavigationPath()
                sidebarDestination = .home
            },
            onSelectLibrary: {
                isPresentingNowPlaying = false
                selectedTab = .library
                iPadDetailPath = NavigationPath()
                sidebarDestination = .library(lastLibraryCategory)
            },
            onSelectSearch: {
                isPresentingNowPlaying = false
                selectedTab = .search
                iPadDetailPath = NavigationPath()
                sidebarDestination = .search
            },
            onFocusSearch: {
                isPresentingNowPlaying = false
                selectedTab = .search
                iPadDetailPath = NavigationPath()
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
                if horizontalSizeClass != .regular {
                    compactPanel = isPresentingNowPlaying && compactPanel == .lyrics ? nil : .lyrics
                    isPresentingNowPlaying = true
                } else if isPresentingNowPlaying && nowPlayingPanel == .lyrics {
                    isPresentingNowPlaying = false
                } else {
                    nowPlayingPanel = .lyrics
                    isPresentingNowPlaying = true
                }
            },
            onToggleQueue: {
                if horizontalSizeClass != .regular {
                    compactPanel = isPresentingNowPlaying && compactPanel == .upNext ? nil : .upNext
                    isPresentingNowPlaying = true
                } else if isPresentingNowPlaying && nowPlayingPanel == .upNext {
                    isPresentingNowPlaying = false
                } else {
                    nowPlayingPanel = .upNext
                    isPresentingNowPlaying = true
                }
            },
            onOpenSettings: {
                if horizontalSizeClass == .regular {
                    isPresentingNowPlaying = false
                    iPadDetailPath = NavigationPath()
                    sidebarDestination = .settings
                } else if isPresentingNowPlaying {
                    pendingActionAfterNowPlayingDismiss = .openCompactSettings
                    isPresentingNowPlaying = false
                } else {
                    activeCompactSheet = .settings
                }
            },
            onImportFromFiles: {
                if isPresentingNowPlaying {
                    pendingActionAfterNowPlayingDismiss = .importFromFiles
                    isPresentingNowPlaying = false
                } else {
                    onImportFromFiles()
                }
            },
            onSyncWithMacNow: {
                onSyncWithMacNow()
            }
        )
    }
}

// MARK: - Native iOS 26 Tab Bar Bottom Accessory Mini-Player

#if compiler(>=6.2)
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
        let buttonSize: CGFloat = isInline ? 36 : MobileDesignTokens.minTapTarget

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
            .mobilePointerHover(.highlight)
            .accessibilityLabel(accessibleNowPlayingLabel)
            .accessibilityHint("Open Now Playing")

            Button {
                actions.onTogglePlayPause()
            } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.body.weight(.semibold))
                    .frame(minWidth: buttonSize, minHeight: buttonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

            if !isInline {
                Button {
                    actions.onNextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .frame(minWidth: buttonSize, minHeight: buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!state.canSkipForward)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Next track")
            }
        }
        .padding(.horizontal, MobileDesignTokens.space12)
        .padding(.vertical, MobileDesignTokens.space4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var accessibleNowPlayingLabel: String {
        guard let track = state.currentTrack else { return "Now Playing: Not Playing" }
        let title = MobileDesignTokens.trackDisplayTitle(for: track)
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        return "Now Playing: \(title) by \(artist), \(state.isPlaying ? "Playing" : "Paused")"
    }
}
#endif

// MARK: - iOS 17 to 25 Docked Mini-Player Bar (Above Tab Bar)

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
                .mobilePointerHover(.highlight)
                .accessibilityLabel(accessibleNowPlayingLabel)
                .accessibilityHint("Open Now Playing")

                Button {
                    actions.onTogglePlayPause()
                } label: {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.body.weight(.semibold))
                        .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

                Button {
                    actions.onNextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!state.canSkipForward)
                .mobilePointerHover(.highlight)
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

    private var accessibleNowPlayingLabel: String {
        guard let track = state.currentTrack else { return "Now Playing: Not Playing" }
        let title = MobileDesignTokens.trackDisplayTitle(for: track)
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        return "Now Playing: \(title) by \(artist), \(state.isPlaying ? "Playing" : "Paused")"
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

import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import UIKit

// MARK: - iPad Sidebar Destination Model

/// Every top-level, library, playlist, sync, import, and settings destination in the iPad sidebar.
public enum IPadSidebarDestination: Hashable, Sendable, Identifiable {
    case home
    case search
    case library(MobileLibraryCategory)
    case collection(MobileCollectionDestination)
    case playlist(UUID)
    case smartPlaylist(UUID)
    case openSubsonic
    case radio
    case listeningJournal
    case waveN(MobileWaveNInstrument)
    case studioLink
    case macSync
    case importMusic
    case settings

    public var id: String {
        switch self {
        case .home: return "home"
        case .search: return "search"
        case .collection(let item): return "collection:\(item.rawValue)"
        case .library(let category): return "library:\(category.rawValue)"
        case .playlist(let id): return "playlist:\(id.uuidString)"
        case .smartPlaylist(let id): return "smartPlaylist:\(id.uuidString)"
        case .openSubsonic: return "openSubsonic"
        case .radio: return "radio"
        case .listeningJournal: return "listeningJournal"
        case .waveN(let instrument): return "waveN:\(instrument.rawValue)"
        case .studioLink: return "studioLink"
        case .macSync: return "macSync"
        case .importMusic: return "importMusic"
        case .settings: return "settings"
        }
    }

    public var title: String {
        switch self {
        case .home: return String(localized: "Home")
        case .search: return String(localized: "Search")
        case .collection(let item): return item.title
        case .library(let category): return category.title
        case .playlist: return String(localized: "Playlist")
        case .smartPlaylist: return String(localized: "Smart Playlist")
        case .openSubsonic: return String(localized: "Servers")
        case .radio: return String(localized: "Internet Radio")
        case .listeningJournal: return String(localized: "Listening Journal")
        case .waveN(let instrument): return instrument.title
        case .studioLink: return String(localized: "Studio Link")
        case .macSync: return String(localized: "Mac Sync")
        case .importMusic: return String(localized: "Add Music")
        case .settings: return String(localized: "Settings")
        }
    }

    public var systemImage: String {
        switch self {
        case .home: return "house"
        case .search: return "magnifyingglass"
        case .collection(let item): return item.icon
        case .library(let category): return category.systemImage
        case .playlist: return "music.note.list"
        case .smartPlaylist: return "gearshape.2"
        case .openSubsonic: return "server.rack"
        case .radio: return "antenna.radiowaves.left.and.right"
        case .listeningJournal: return "chart.bar.doc.horizontal"
        case .waveN(let instrument): return instrument.systemImage
        case .studioLink: return "lock.shield"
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
        case .library, .collection, .playlist, .smartPlaylist, .openSubsonic, .radio, .listeningJournal, .waveN, .studioLink:
            return .library
        }
    }
}

// Stored by the shell so crossing the Slide Over breakpoint preserves each window's preferences.
@Observable final class IPadWorkspacePresentation {
    var sidebarVisible = true
    var drawerVisible = false
    var inspectorVisible = true
    var floatingInspector = false
    private let preferences: MobileInspectorPreferences
    private var storedWidth: CGFloat?
    var inspectorWidth: CGFloat? {
        get { storedWidth }
        set {
            storedWidth = newValue.map(MobileInspectorPreferences.clampedWidth)
            preferences.width = storedWidth
        }
    }
    var panel: MobileInspectorPanel {
        didSet { preferences.panel = panel }
    }
    var paletteVisible = false
    /// Set when the player is opened for its queue. A narrow window otherwise starts on the cover.
    @ObservationIgnored var opensPlayerOnQueue = false
    /// What the player answers to a bookmark or a locked button, for a moment.
    var playerAnswer: ArtworkFeedback?
    /// Goes up when the page that is already chosen is asked for again, which brings its first page back.
    var stackResets = 0

    /// Sheets that are open over this window's pages. Read only where it matters, so opening one redraws nothing.
    /// Each one answers whether it is really still there, so a sheet that closed unnoticed can never hold the window.
    private var openSheets: [UUID: @MainActor () -> Bool] = [:]
    /// The width class the window shows right now.
    @ObservationIgnored var shownTier: MobileLayoutTier?
    /// What is typed in Search, for the next time its page is built.
    @ObservationIgnored var searchText = ""
    /// The page on screen, when it can be opened again. Most links that lead to it are recorded by no navigation path.
    @ObservationIgnored var openPage: OpenPage?
    /// The full-screen player hides the pages, but they are still open.
    @ObservationIgnored var isPlayerOpen = false

    struct OpenPage: Equatable {
        let route: IPadPageRoute
        let page: UUID
    }

    func pageClosed(_ page: UUID) {
        if openPage?.page == page && !isPlayerOpen { openPage = nil }
    }

    func sheetOpened(_ id: UUID, isStillOpen: @escaping @MainActor () -> Bool = { true }) {
        openSheets[id] = isStillOpen
    }

    func sheetClosed(_ id: UUID) {
        if openSheets[id] != nil { openSheets[id] = nil }
    }

    @MainActor var hasOpenSheet: Bool {
        openSheets.values.contains { isStillOpen in isStillOpen() }
    }

    @MainActor func forgetClosedSheets() {
        for (id, isStillOpen) in openSheets where !isStillOpen() { openSheets[id] = nil }
    }

    /// What was asked for from outside while a sheet was open. The last wish counts.
    @ObservationIgnored private(set) var waitingRequest: MobileLibraryWindowRequest?

    /// False while a sheet is open: then the request is kept for `requestAfterSheets`.
    @MainActor func canOpen(_ request: MobileLibraryWindowRequest) -> Bool {
        guard hasOpenSheet else { return true }
        waitingRequest = request
        return false
    }

    /// The kept request, as soon as no sheet is open any more.
    @MainActor func requestAfterSheets() async -> MobileLibraryWindowRequest? {
        while hasOpenSheet {
            try? await Task.sleep(for: .milliseconds(150))
        }
        defer { waitingRequest = nil }
        return waitingRequest
    }

    /// The narrow and the wide layout are two different sets of pages, and a sheet closes with the page it belongs to.
    /// So a window that is resized with a sheet open, such as the tag editor, changes over when the sheet is closed.
    @MainActor func tier(measured: MobileLayoutTier) -> MobileLayoutTier {
        guard let shownTier, (shownTier == .compact) != (measured == .compact), hasOpenSheet else { return measured }
        return shownTier == .compact ? .compact : .split
    }

    /// The same for a layout inside the window that has its own pages, such as the player with two columns or one.
    /// Reads the open sheets only when the two differ, so opening one redraws nothing.
    @MainActor func layout(shown: Bool?, measured: Bool) -> Bool {
        guard let shown, shown != measured, hasOpenSheet else { return measured }
        return shown
    }

    init(preferences: MobileInspectorPreferences = .init()) {
        self.preferences = preferences
        storedWidth = preferences.width
        panel = preferences.panel
    }

    @MainActor func changeOrder(of player: MobilePlaybackController?, _ change: () -> Void) {
        guard let player else { return change() }
        if let refusal = ArtworkFeedback.changingOrder(of: player, change) { playerAnswer = refusal }
    }

    @MainActor func addBookmark(at seconds: Double, in player: MobilePlaybackController) async {
        if let answer = await ArtworkFeedback.addingBookmark(at: seconds, in: player) { playerAnswer = answer }
    }

    func toggleInspector(persistent: Bool) {
        drawerVisible = false
        if persistent { inspectorVisible.toggle() }
        else { floatingInspector.toggle() }
    }
}

extension MobileLayoutMetrics {
    /// The widest the pinned inspector may be, so that the page between the two columns stays usable.
    func widestInspector(besideSidebar sidebar: CGFloat) -> CGFloat {
        max(MobileInspectorPreferences.clampedWidth(0), containerWidth - sidebar - 420)
    }
}

/// A page inside the library that the window can open by itself.
enum IPadPageRoute: Hashable {
    case album(String)
    case artist(String)
    case genre(String)
    case composer(String)
    case folder(String)
    case playlist(UUID)
    case smartPlaylist(UUID)

    /// The part of the library whose list leads to this page.
    var category: MobileLibraryCategory {
        switch self {
        case .album: return .albums
        case .artist: return .artists
        case .genre: return .genres
        case .composer: return .composers
        case .folder: return .folders
        case .playlist, .smartPlaylist: return .playlists
        }
    }

    /// The sidebar opens playlists directly, so this page may be the first one already.
    func isFirstPage(of destination: IPadSidebarDestination) -> Bool {
        switch (self, destination) {
        case (.playlist(let id), .playlist(let chosen)): return id == chosen
        case (.smartPlaylist(let id), .smartPlaylist(let chosen)): return id == chosen
        default: return false
        }
    }
}

struct IPadPageRouteView: View {
    let route: IPadPageRoute
    let store: MobileLibraryStore

    var body: some View {
        switch route {
        case .album(let id):
            AlbumDetailView(albumID: id, store: store)
        case .artist(let key):
            ArtistDetailView(artistKey: key, store: store)
        case .genre(let key):
            if let group = store.genre(byNormalizedKey: key) {
                MobileCategoryDetailView(group: group, store: store, allowPinGenreToHome: true)
            } else {
                ContentUnavailableView(
                    "Genre Not Found",
                    systemImage: "guitars",
                    description: Text("No songs in your library match this entry anymore.")
                )
            }
        case .composer(let key):
            if let group = store.composer(byNormalizedKey: key) {
                MobileCategoryDetailView(group: group, store: store)
            } else {
                ContentUnavailableView(
                    "Composer Not Found",
                    systemImage: "music.quarternote.3",
                    description: Text("No songs in your library match this entry anymore.")
                )
            }
        case .folder(let path):
            if let node = store.folder(byPath: path) {
                FolderNodeDetailView(node: node, store: store)
            } else {
                ContentUnavailableView(
                    "Folder Not Found",
                    systemImage: "folder",
                    description: Text("This folder no longer contains any songs in your library.")
                )
            }
        case .playlist(let id):
            ManualPlaylistDetailView(playlistID: id, store: store)
        case .smartPlaylist(let id):
            SmartPlaylistDetailView(playlistID: id, store: store)
        }
    }
}

extension NavigationPath {
    /// The path with this page on top. Nothing changes when it is there already.
    func showing(_ route: IPadPageRoute) -> NavigationPath {
        var path = self
        if !path.isEmpty {
            path.removeLast()
            var fromHome = path
            fromHome.append(LibraryPage(route: route))
            path.append(route)
            // Home and Search have their own name for a page. It is the same one, and Back must not show it twice.
            if path == self || fromHome == self { return path }
        }
        path = self
        path.append(route)
        return path
    }
}

/// Tells the window that a sheet is open, for as long as the sheet is on screen.
struct HoldsWindowLayout: ViewModifier {
    let isActive: Bool
    @Environment(IPadWorkspacePresentation.self) private var workspace: IPadWorkspacePresentation?
    @State private var sheetID = UUID()
    @State private var place = SheetPlace()

    func body(content: Content) -> some View {
        content
            .background {
                SheetPlaceReader(place: place).accessibilityHidden(true)
            }
            .onAppear { hold() }
            .onDisappear {
                // A full-screen page above the sheet hides it, but the sheet is still open.
                if !place.isCovered { workspace?.sheetClosed(sheetID) }
            }
    }

    private func hold() {
        guard isActive else { return }
        let sheet = place
        // The place goes with the sheet's view, so a sheet that is torn down counts as closed.
        workspace?.sheetOpened(sheetID) { [weak sheet] in sheet?.isOpen ?? false }
    }
}

/// The same for a sheet that is opened from outside the window's pages, such as pairing with a Mac. It does not know the
/// window it lies over.
struct HoldsPagesBelowSheet: ViewModifier {
    let isOpen: Bool
    let workspace: IPadWorkspacePresentation
    @State private var sheetID = UUID()

    func body(content: Content) -> some View {
        content.onChange(of: isOpen, initial: true) { _, open in
            if open { workspace.sheetOpened(sheetID) } else { workspace.sheetClosed(sheetID) }
        }
    }
}

/// Where a sheet is on screen. UIKit knows whether it is still presented, also when SwiftUI said nothing.
@MainActor
final class SheetPlace {
    private weak var page: UIViewController?
    private var wasPlaced = false

    func put(on page: UIViewController) {
        self.page = page
        wasPlaced = true
    }

    var isOpen: Bool {
        guard wasPlaced else { return true } // just opening
        return page?.presentingViewController != nil
    }

    var isCovered: Bool {
        isOpen && page?.presentedViewController != nil
    }

    /// The same for a page that is no sheet itself. A search field in use counts as a presented page in UIKit.
    var hasPageOnTop: Bool {
        guard let top = page?.presentedViewController else { return false }
        return !(top is UISearchController)
    }
}

struct SheetPlaceReader: UIViewRepresentable {
    let place: SheetPlace

    final class Probe: UIView {
        weak var place: SheetPlace?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var responder: UIResponder? = next
            while let current = responder {
                if let page = current as? UIViewController {
                    place?.put(on: page)
                    return
                }
                responder = current.next
            }
        }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.place = place
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.place = place
    }
}

/// Brings typed search words back when the page is built again: after a change of the window's width, or a look at
/// another page of the sidebar.
struct KeepsTypedSearch: ViewModifier {
    @Binding var text: String
    @Environment(IPadWorkspacePresentation.self) private var workspace: IPadWorkspacePresentation?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard text.isEmpty, let typed = workspace?.searchText, !typed.isEmpty else { return }
                text = typed
            }
            .onChange(of: text) { _, typed in workspace?.searchText = typed }
    }
}

/// Looks again while a layout waits for a sheet. Nothing else would if the sheet closed without a word.
struct WaitsForOpenSheet: ViewModifier {
    let waits: Bool
    let workspace: IPadWorkspacePresentation?

    func body(content: Content) -> some View {
        content.task(id: waits) {
            while waits && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                workspace?.forgetClosedSheets()
            }
        }
    }
}

/// Lets the window find the open page again when its width class changes.
struct KeepsOpenPage: ViewModifier {
    let route: IPadPageRoute
    @Environment(IPadWorkspacePresentation.self) private var workspace: IPadWorkspacePresentation?
    @State private var page = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { workspace?.openPage = IPadWorkspacePresentation.OpenPage(route: route, page: page) }
            .onChange(of: route) { _, renamed in
                // The ID of an album or artist is made of its name. The old one leads nowhere after an edit.
                guard workspace?.openPage?.page == page else { return }
                workspace?.openPage = IPadWorkspacePresentation.OpenPage(route: renamed, page: page)
            }
            .onDisappear {
                // The page goes in the same moment as the old layout, and the new one still has to read this.
                Task { @MainActor in workspace?.pageClosed(page) }
            }
    }
}

/// The detail stack stays mounted while either side column collapses or moves over the library.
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
    @Environment(\.mobilePlaybackController) private var playback
    @State private var customize = false
    @State private var pendingArrangementPresentation: StudioIPadArrangement?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(IPadWorkspacePresentation.self) private var scenePresentation: IPadWorkspacePresentation?
    @State private var localPresentation = IPadWorkspacePresentation()
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.displayScale) private var displayScale
    @State private var hoveringDivider = false
    /// Whether the inspector has its own column right now. A sheet opened from it goes when it changes its place.
    @State private var showsInspectorColumn: Bool?
    @GestureState private var dividerTranslation: CGFloat = 0
    private var workspace: IPadWorkspacePresentation { scenePresentation ?? localPresentation }

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.windowImporter) private var importer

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
                workspaceToolbar(metrics)
                Divider()
                if let importer, !showsImportItself { WindowImportBar(importer: importer) }
                columns(metrics)

                if nowPlayingState.isMiniPlayerVisible {
                    IPadMiniPlayerDockBar(
                        state: nowPlayingState,
                        actions: nowPlayingActions,
                        metrics: metrics,
                        clock: playbackClock,
                        artwork: miniArtworkContent,
                        onExpandNowPlaying: {
                            isPresentingNowPlaying = true
                        },
                        onOpenLyrics: { showPanel(.lyrics, metrics: metrics) },
                        onOpenQueue: { showPanel(.queue, metrics: metrics) }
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
        .sheet(isPresented: $customize) {
            MobilePlayerStudio(initialPage: .workspace)
                .mobileSheetTheme()
        }
        .onChange(of: studio.value.listening.iPadArrangement) { oldArrangement, arrangement in
            guard oldArrangement != arrangement else { return }
            switch arrangement {
            case .library:
                pendingArrangementPresentation = nil
                isPresentingNowPlaying = false
                workspace.sidebarVisible = true
            case .player, .reading:
                guard nowPlayingState.currentTrack != nil else { return }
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
                workspace.sidebarVisible = true
            case .player, .reading:
                guard nowPlayingState.currentTrack != nil else { return }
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

    /// Home, Add Music, Settings and "Add your music" have their own progress.
    private var showsImportItself: Bool {
        switch selection {
        case .home, .importMusic, .settings: return true
        default: return isLibraryEmpty
        }
    }

    // MARK: - Sidebar

    private var sidebarList: some View {
        List {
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

            Section("Sync & Import") {
                sourceButton(IPadSidebarDestination.macSync) {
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

            if !sidebarPlaylists.isEmpty || !sidebarSmartPlaylists.isEmpty {
                Section("Playlists") {
                    ForEach(sidebarPlaylists) { playlist in
                        sourceButton(IPadSidebarDestination.playlist(playlist.id)) {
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
                        .modifier(SidebarPlaylistMenu(isEmpty: playlist.trackIDs.isEmpty) { $0.tracks(for: playlist) })
                        .mobilePlaylistTrackDropTarget(
                            playlistID: playlist.id,
                            playlistName: playlist.name,
                            onDropTracksToPlaylist: onDropTracksToPlaylist
                        )
                        .accessibilityLabel("\(playlist.name) playlist")
                        .accessibilityValue(countText(playlist.trackIDs.count, "song"))
                        .accessibilityHint("Drop songs here to add them to this playlist.")
                    }

                    ForEach(sidebarSmartPlaylists) { smart in
                        sourceButton(IPadSidebarDestination.smartPlaylist(smart.id)) {
                            Label(smart.name, systemImage: "gearshape.2")
                                .lineLimit(1)
                        }
                        .mobilePointerHover(.highlight)
                        .modifier(SidebarPlaylistMenu { $0.tracks(for: smart) })
                        .accessibilityLabel("\(smart.name) smart playlist")
                    }
                }
            }

            Section("Explore Your Library") {
                ForEach([MobileCollectionDestination.focus, .bookmarks, .discover, .insights], id: \.self) { item in
                    sidebarRow(title: item.title, systemImage: item.icon, destination: .collection(item))
                }
            }

            Section("Explore & Streams") {
                ForEach([IPadSidebarDestination.openSubsonic, .radio, .listeningJournal]) { item in
                    sidebarRow(title: item.title, systemImage: item.systemImage, destination: item)
                }
            }

            Section("Archive & Mastering") {
                ForEach([MobileCollectionDestination.heardInFull, .masteringAtlas, .physicalShelf], id: \.self) { item in
                    sidebarRow(title: item.title, systemImage: item.icon, destination: .collection(item))
                }
            }

            Section("Studio Instruments") {
                ForEach(MobileWaveNInstrument.allCases) { instrument in
                    sidebarRow(title: instrument.title, systemImage: instrument.systemImage, destination: .waveN(instrument))
                }
                sidebarRow(title: "Studio Link", systemImage: "lock.shield", destination: .studioLink)
            }
        }
        .listStyle(.sidebar)
        .contentMargins(.top, 4, for: .scrollContent)
        .mobileGroupedListSurface()
        .mobileAudioFileDropTarget(onDropAudioURLs: onDropAudioURLs)
    }

    private func sourceButton<Content: View>(
        _ destination: IPadSidebarDestination, @ViewBuilder label: () -> Content
    ) -> some View {
        Button {
            workspace.drawerVisible = false
            detailPath = NavigationPath()
            if destination == selection {
                workspace.stackResets += 1
            } else {
                selection = destination
            }
        } label: {
            label()
                .lineLimit(3) // long names need the third line in the wide typewriter font
                .foregroundStyle(palette.primaryInk) // the accent is only checked against the page, not against the fill
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background {
                    if selection == destination {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(palette.selectionBackground)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(palette.separator, lineWidth: palette.hairlineWidth))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityAddTraits(selection == destination ? .isSelected : [])
    }

    private func sidebarRow(
        title: String,
        systemImage: String,
        destination: IPadSidebarDestination
    ) -> some View {
        sourceButton(destination) {
            Label(LocalizedStringKey(title), systemImage: systemImage)
        }
        .mobilePointerHover(.highlight)
        .accessibilityLabel(Text(LocalizedStringKey(title)))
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
        case .collection(let item):
            if let library { item.destination(store: library) }
        case .playlist(let playlistID):
            playlistDetailContent(playlistID)
                .environment(\.isSidebarPage, true)
        case .smartPlaylist(let playlistID):
            smartPlaylistDetailContent(playlistID)
                .environment(\.isSidebarPage, true)
        case .openSubsonic:
            MobileOpenSubsonicView()
        case .radio:
            MobileInternetRadioView()
        case .listeningJournal:
            if let library {
                MobileListeningJournalView(store: library)
            } else {
                ContentUnavailableView("Journal Unavailable", systemImage: selection.systemImage)
            }
        case .waveN(let instrument):
            MobileWaveNInstrumentDestinationView(instrument: instrument)
        case .studioLink:
            StudioLinkConsoleView()
        case .macSync:
            syncStatusContent()
        case .importMusic:
            importHubContent()
        case .settings:
            settingsContent()
        }
    }

    // MARK: - Columns and window controls

    private func showPanel(_ panel: MobileInspectorPanel, metrics: MobileLayoutMetrics) {
        workspace.panel = panel
        workspace.drawerVisible = false
        if metrics.supportsPersistentInspector { workspace.inspectorVisible = true }
        else { workspace.floatingInspector = true }
    }

    private func columns(_ metrics: MobileLayoutMetrics) -> some View {
        let hasColumn = workspace.layout(shown: showsInspectorColumn, measured: metrics.supportsPersistentInspector)
        let pinned = hasColumn && workspace.inspectorVisible
        let drawer = !metrics.supportsDualPane && workspace.drawerVisible
        let floating = !hasColumn && workspace.floatingInspector
        let widest = metrics.widestInspector(besideSidebar: workspace.sidebarVisible ? sidebarWidth(metrics) : 0)
        // The chosen width is kept for the next wide window. Only what is shown gives way.
        let width = min(widest, workspace.inspectorWidth ?? metrics.idealInspectorWidth)
        return ZStack {
            HStack(spacing: 0) {
                if metrics.supportsDualPane && workspace.sidebarVisible {
                    sources(showCloseButton: false).frame(width: sidebarWidth(metrics))
                    Divider()
                }
                GeometryReader { detail in
                    NavigationStack(path: $detailPath) {
                        detailBody
                            .navigationBarTitleDisplayMode(.inline)
                            .navigationDestination(for: MobileDeepLinkDestination.self) { destination in
                                deepLinkDestinationContent(destination)
                            }
                            .navigationDestination(for: IPadPageRoute.self) { route in
                                if let library { IPadPageRouteView(route: route, store: library) }
                            }
                    }
                    // Most pages open with links that the path does not record, so clearing the path
                    // alone would leave the old page on screen under a new title.
                    .id(StackIdentity(source: selection, resets: workspace.stackResets))
                    .environment(\.mobileLayoutMetrics, MobileLayoutMetrics(size: detail.size))
                    .mobileAudioFileDropTarget(onDropAudioURLs: onDropAudioURLs)
                }
                if pinned {
                    inspector
                        .frame(width: resizedWidth(width, by: dividerTranslation, widest: widest))
                        .overlay(alignment: .leading) { resizeHandle(width, widest: widest) }
                }
            }
            .accessibilityHidden(drawer || floating)

            ZStack {
                if drawer || floating {
                    Color.black.opacity(0.24)
                        .onTapGesture {
                            workspace.drawerVisible = false
                            workspace.floatingInspector = false
                        }
                        .accessibilityHidden(true)
                }
                if drawer {
                    HStack(spacing: 0) {
                        sources(showCloseButton: true)
                            .frame(width: min(320, metrics.containerWidth - 60))
                            .accessibilityAddTraits(.isModal)
                            .accessibilityAction(.escape) {
                                workspace.drawerVisible = false
                            }
                        Spacer(minLength: 0)
                    }
                    .transition(.move(edge: .leading))
                }
                if floating {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        inspector
                            .frame(width: min(workspace.inspectorWidth ?? 380, metrics.containerWidth - 32))
                            .accessibilityAddTraits(.isModal)
                            .accessibilityAction(.escape) {
                                workspace.floatingInspector = false
                            }
                    }
                    .transition(.move(edge: .trailing))
                }
            }
            .animation(MobileDesignTokens.subtleAnimation(reduceMotion: reduceMotion), value: drawer)
            .animation(MobileDesignTokens.subtleAnimation(reduceMotion: reduceMotion), value: floating)
        }
        .onChange(of: metrics.layoutTier) { _, _ in workspace.drawerVisible = false }
        .modifier(WaitsForOpenSheet(waits: hasColumn != metrics.supportsPersistentInspector, workspace: workspace))
        .onChange(of: hasColumn, initial: true) { _, pinned in
            showsInspectorColumn = pinned
            if pinned, workspace.floatingInspector {
                workspace.inspectorVisible = true
                workspace.floatingInspector = false
            }
        }
    }

    private func sources(showCloseButton: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Sources")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if showCloseButton {
                    Button {
                        workspace.drawerVisible = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: MobileDesignTokens.minTapTarget, height: MobileDesignTokens.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Close Sources")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, showCloseButton ? 8 : 16)
            .padding(.vertical, showCloseButton ? 6 : 14)
            sidebarList
        }
        .background(palette.canvasBackground)
    }

    private var inspector: some View {
        IPadListeningInspector(workspace: workspace, state: nowPlayingState, actions: nowPlayingActions, clock: playbackClock)
    }

    /// Large accessibility text needs more room, or words such as "Albums" break in the middle.
    private func sidebarWidth(_ metrics: MobileLayoutMetrics) -> CGFloat {
        guard typeSize.isAccessibilitySize else { return metrics.idealSidebarWidth }
        return min(metrics.idealSidebarWidth * 1.5, metrics.containerWidth * 0.42)
    }

    private struct StackIdentity: Hashable {
        let source: IPadSidebarDestination
        let resets: Int
    }

    private func resizedWidth(_ width: CGFloat, by delta: CGFloat, widest: CGFloat) -> CGFloat {
        min(widest, MobileInspectorPreferences.clampedWidth(width + (direction == .rightToLeft ? delta : -delta)))
    }

    private var destinationTitle: String {
        switch selection {
        case .playlist(let id): return sidebarPlaylists.first { $0.id == id }?.name ?? selection.title
        case .smartPlaylist(let id): return sidebarSmartPlaylists.first { $0.id == id }?.name ?? selection.title
        default: return selection.title
        }
    }

    private func resizeHandle(_ width: CGFloat, widest: CGFloat) -> some View {
        // Keep the grab zone strictly inside the inspector's leading margin (zero protrusion into the
        // detail column) so it never steals touches from trailing `MobileAlphabetIndexRail` controls.
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(palette.separator)
                .frame(width: 1 / displayScale)
                .frame(maxHeight: .infinity)
            if hoveringDivider || dividerTranslation != 0 {
                Capsule()
                    .fill(palette.secondaryInk)
                    .frame(width: 5, height: 42)
                    .padding(.leading, 3)
            }
        }
        .frame(width: 20, alignment: .leading)
        .frame(maxHeight: .infinity)
        .onHover { hoveringDivider = $0 }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .updating($dividerTranslation) { drag, value, _ in
                    if abs(drag.translation.width) >= abs(drag.translation.height) * 0.75 {
                        value = drag.translation.width
                    }
                }
                .onEnded { drag in
                    guard abs(drag.translation.width) >= abs(drag.translation.height) * 0.75 else { return }
                    workspace.inspectorWidth = resizedWidth(width, by: drag.translation.width, widest: widest)
                }
        )
        .accessibilityElement()
        .accessibilityLabel("Inspector width")
        .accessibilityValue("\(Int(width)) points")
        .accessibilityAdjustableAction { change in
            workspace.inspectorWidth = width + (change == .increment ? 10 : -10)
        }
    }

    private func workspaceToolbar(_ metrics: MobileLayoutMetrics) -> some View {
        let expanded = metrics.supportsDualPane
        let visible = metrics.supportsPersistentInspector ? workspace.inspectorVisible : workspace.floatingInspector
        return HStack(spacing: 4) {
            Button {
                if expanded { workspace.sidebarVisible.toggle() }
                else {
                    workspace.floatingInspector = false
                    workspace.drawerVisible.toggle()
                }
            } label: {
                Image(systemName: "sidebar.left").frame(width: 44, height: 44)
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Toggle Sources")
            // The highlighted row in the sidebar and the page's own title already say this.
            if !(expanded && workspace.sidebarVisible) {
                Text(destinationTitle).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            if nowPlayingState.currentTrack != nil && nowPlayingState.isMiniPlayerDismissed {
                Button {
                    if let controller = playback ?? studio.playback {
                        controller.showMiniPlayer()
                    } else {
                        isPresentingNowPlaying = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.circle")
                        if expanded {
                            Text("Now Playing").font(.subheadline)
                        }
                    }
                    .foregroundStyle(palette.accentColor)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Now Playing")
                .accessibilityHint("Restores the minimized player for your paused queue")
                .help("Restore Mini Player")
            }
            Button { workspace.paletteVisible = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "command")
                    if expanded { Text("Commands").font(.subheadline) }
                }
                .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Command Palette")
            .help("Command Palette (⌘K)")
            Button { workspace.toggleInspector(persistent: metrics.supportsPersistentInspector) } label: {
                Image(systemName: "sidebar.right").frame(width: 44, height: 44)
                    .foregroundStyle(visible ? palette.accentColor : palette.primaryInk)
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel(visible ? "Hide Listening Inspector" : "Show Listening Inspector")
            .help("Listening Inspector (⌥⌘I)")
            Menu {
                Button("Customize Workspace", systemImage: "slider.horizontal.3") { customize = true }
                Button("Open Now Playing", systemImage: "play.rectangle") {
                    (playback ?? studio.playback)?.showMiniPlayer()
                    isPresentingNowPlaying = true
                }
                if supportsMultipleWindows {
                    Button("New Window", systemImage: "macwindow.badge.plus") {
                        if let onOpenNewWindow { onOpenNewWindow() }
                        else { openWindow(id: MobileWindowID.main) }
                    }
                    Button("New Player Window", systemImage: "rectangle.split.2x1") {
                        if let onOpenNowPlayingWindow { onOpenNowPlayingWindow() }
                        else { openWindow(id: MobileWindowID.nowPlaying) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("Window options")
        }
        .padding(.horizontal, 10)
        .background(palette.canvasBackground) // the page starts right below, so a bar material would show as a band
    }
}

private struct SidebarPageKey: EnvironmentKey {
    static let defaultValue = false
}

private struct WindowImporterKey: EnvironmentKey {
    static let defaultValue: MobileImportManager? = nil
}

extension EnvironmentValues {
    /// The sidebar opened this page, so there is none to go back to. `dismiss()` would close the whole window on iPadOS.
    var isSidebarPage: Bool {
        get { self[SidebarPageKey.self] }
        set { self[SidebarPageKey.self] = newValue }
    }

    /// Imports that a page of the iPad window started, for example by a drop of files.
    var windowImporter: MobileImportManager? {
        get { self[WindowImporterKey.self] }
        set { self[WindowImporterKey.self] = newValue }
    }
}

/// Says how far a longer import is, and stops it, while another page is open.
private struct WindowImportBar: View {
    @ObservedObject var importer: MobileImportManager

    var body: some View {
        if importer.isLongImport {
            ImportProgressRow(
                text: importer.importProgressText ?? String(localized: "Importing audio"),
                fraction: importer.importFraction,
                onStop: importer.canStopImport ? { importer.stopImport() } : nil
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            Divider()
        }
    }
}

/// A right-click or long press on a playlist in the sidebar offers the same as on the Playlists page.
private struct SidebarPlaylistMenu: ViewModifier {
    var isEmpty = false
    let songs: @MainActor (MobileLibraryStore) -> [Track]
    @Environment(\.nowPlayingLibrary) private var library

    func body(content: Content) -> some View {
        content.contextMenu {
            if let library {
                SongGroupMenuContent(store: library, isEmpty: isEmpty) { songs(library) }
            }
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
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(IPadWorkspacePresentation.self) private var workspace: IPadWorkspacePresentation?

    private func changeOrder(_ change: () -> Void) {
        if let workspace { workspace.changeOrder(of: playback, change) } else { change() }
    }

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
                                guard let track = state.currentTrack else { return String(localized: "Not Playing") }
                                let rendered = resolved?.line1 ?? ""
                                return rendered.isEmpty ? MobileDesignTokens.trackDisplayTitle(for: track) : rendered
                            }()
                            Text(primaryText)
                                .font(palette.headingFont(.subheadline, baseSize: 15))
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                            if !state.isPlaying, state.currentTrack != nil, let problem = state.lastPlaybackError, !problem.isEmpty {
                                Text(problem)
                                    .font(palette.captionFont(.caption, baseSize: 12))
                                    .foregroundStyle(palette.cautionColor)
                                    .lineLimit(1)
                            } else if let track = state.currentTrack, !line2IntentionallyEmpty {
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
                            changeOrder(actions.onToggleShuffle)
                        } label: {
                            Image(systemName: "shuffle")
                                .foregroundStyle(state.isShuffleEnabled ? palette.accentColor : palette.secondaryInk)
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                                .contentShape(Rectangle())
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
                                .contentShape(Rectangle())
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
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel(state.isPlaying ? "Pause" : "Play")

                    Button {
                        actions.onNextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.canSkipForward)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Next track")

                    if metrics.widthClass == .expanded && !dynamicTypeSize.isAccessibilitySize {
                        Button {
                            changeOrder(actions.onCycleRepeatMode)
                        } label: {
                            Image(systemName: state.repeatMode == .one ? "repeat.1" : "repeat")
                                .foregroundStyle(state.repeatMode == .off ? palette.secondaryInk : palette.accentColor)
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel(state.repeatMode == .off ? "Repeat off" : (state.repeatMode == .one ? "Repeat current song" : "Repeat queue"))
                    }

                    if !dynamicTypeSize.isAccessibilitySize && metrics.containerWidth >= 580 {
                        Divider()
                            .frame(height: 20)
                            .padding(.horizontal, MobileDesignTokens.space4)

                        Button {
                            onOpenLyrics()
                        } label: {
                            Image(systemName: "quote.bubble")
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Show lyrics")

                        Button {
                            onOpenQueue()
                        } label: {
                            Image(systemName: "list.bullet")
                                .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Show queue")
                    }
                    Menu {
                        Button("Open Here", systemImage: "arrow.up.left.and.arrow.down.right", action: onExpandNowPlaying)
                            .disabled(state.currentTrack == nil)
                        Button("Previous", systemImage: "backward.fill", action: actions.onPreviousTrack)
                            .disabled(state.currentTrack == nil)
                        Button("Next", systemImage: "forward.fill", action: actions.onNextTrack)
                            .disabled(!state.canSkipForward)
                        if let track = state.currentTrack {
                            Button(track.isLoved ? "Remove from Loved" : "Love Song", systemImage: track.isLoved ? "heart.fill" : "heart") {
                                actions.onToggleLove(track)
                            }
                        }
                        Button("Shuffle", systemImage: "shuffle") { changeOrder(actions.onToggleShuffle) }
                        Button("Repeat", systemImage: "repeat") { changeOrder(actions.onCycleRepeatMode) }
                        Button("Up Next", systemImage: "list.bullet", action: onOpenQueue)
                        Button("Lyrics", systemImage: "quote.bubble", action: onOpenLyrics)
                        if let onDismissMiniPlayer = actions.onDismissMiniPlayer {
                            Divider()
                            Button("Hide Mini Player", systemImage: "chevron.down.circle", action: onDismissMiniPlayer)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(palette.primaryInk)
                            .frame(width: 44, height: 44)
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("More playback actions")
                }
            }
            .padding(.horizontal, metrics.horizontalMargin)
            .padding(.vertical, studio.value.listening.iPadDockHeight == .studio ? 20 : 8)
        }
        .background(palette.transportBackground)
    }

    @Environment(\.mobileStudio) private var studio
    private var dockAccessibilityLabel: String {
        guard let track = state.currentTrack else {
            return String(localized: "Now Playing: Not Playing")
        }
        let title = MobileDesignTokens.trackDisplayTitle(for: track)
        let artist = MobileDesignTokens.artistDisplayName(for: track)
        return state.isPlaying
            ? String(localized: "Now Playing: \(title) by \(artist), Playing")
            : String(localized: "Now Playing: \(title) by \(artist), Paused")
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
            if !metrics.supportsDualPane || !metrics.nowPlayingUsesSplitLayout(dynamicTypeSize: type) { Text("Stacked at this width").font(.caption) }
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

// MARK: - Listening Inspector

struct IPadListeningInspector: View {
    @Bindable var workspace: IPadWorkspacePresentation
    let state: IPadNowPlayingState
    let actions: IPadNowPlayingActions
    let clock: MobilePlaybackClock?
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.nowPlayingLibrary) private var library
    @Environment(\.mobileThemePalette) private var palette
    @State private var showingSignalPath = false
    @State private var booklets: [DigitalBookletAsset] = []
    @State private var openBooklet: [DigitalBookletAsset]?
    @State private var queueRows = IPadDefaultUpNextPanel.QueueRows()
    @Environment(\.playerWindowID) private var windowID

    private var album: GroupedAlbum? {
        guard let track = state.currentTrack else { return nil }
        return library?.album(containing: track.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(openBooklet == nil ? workspace.panel.title : String(localized: "Booklet")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if !booklets.isEmpty || openBooklet != nil {
                    Button {
                        openBooklet = openBooklet == nil ? booklets : nil
                    } label: {
                        Image(systemName: openBooklet == nil ? "book" : "book.fill")
                            .frame(width: 44, height: 44)
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel(openBooklet == nil ? "Open album booklet" : "Close booklet")
                    .accessibilityAddTraits(openBooklet == nil ? [] : .isSelected)
                }
                Button {
                    if workspace.floatingInspector { workspace.floatingInspector = false }
                    else { workspace.inspectorVisible = false }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.secondary)
                        .frame(width: 44, height: 44)
                }
                // Escape closes the inspector only where it lies over the page.
                .keyboardShortcut(workspace.floatingInspector ? KeyboardShortcut.cancelAction : nil)
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Close Listening Inspector")
            }
            .padding(.leading, 16)
            HStack(spacing: 0) {
                ForEach(MobileInspectorPanel.allCases) { panel in
                    Button {
                        openBooklet = nil
                        workspace.panel = panel
                    } label: {
                        Image(systemName: panel.icon)
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                            .background(openBooklet == nil && workspace.panel == panel ? palette.accentSoftFill : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel(panel.title)
                    .accessibilityAddTraits(openBooklet == nil && workspace.panel == panel ? .isSelected : [])
                    .help(panel.title)
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 8)
            Divider()
            Group {
                if let openBooklet {
                    MobileAlbumBookletViewer(assets: openBooklet)
                } else {
                    switch workspace.panel {
                    case .queue: queue
                    case .lyrics:
                        if let clock {
                            IPadClockLyricsBridge(clock: clock, track: state.currentTrack, onSeek: actions.onSeek) { track, time, seek in
                                IPadDefaultLyricsPanel(track: track, currentTime: time, onSeek: seek,
                                                       lyrics: state.lyrics, syncedLines: state.syncedLines)
                            }
                        } else {
                            IPadDefaultLyricsPanel(track: state.currentTrack, currentTime: state.currentTime, onSeek: actions.onSeek,
                                                   lyrics: state.lyrics, syncedLines: state.syncedLines)
                        }
                    case .practice:
                        if let playback {
                            MobilePracticePanel(controller: playback)
                        } else {
                            ContentUnavailableView("Playback Unavailable", systemImage: "repeat")
                        }
                    case .signal: signalPath
                    case .credits:
                        if let track = state.currentTrack {
                            InspectorCredits(track: track)
                        } else {
                            ContentUnavailableView("No Song Selected", systemImage: "person.2")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.canvasBackground)
        .task(id: album?.id ?? state.currentTrack?.id.uuidString) {
            openBooklet = nil
            guard let track = state.currentTrack else {
                if !booklets.isEmpty { booklets = [] }
                return
            }
            let found = await MobileAlbumBooklets.discover(for: album?.tracks ?? [track])
            if !Task.isCancelled && booklets != found {
                booklets = found
            }
        }
        .onChange(of: workspace.panel) { _, _ in openBooklet = nil }
        .sheet(isPresented: $showingSignalPath) {
            if let playback { SignalPathSheet(controller: playback).mobileSheetTheme() }
        }
    }

    private var queue: some View {
        let entries = queueRows.rows(for: state, playback: playback)
        let firstQueueTrack = state.resolvedQueue(from: playback).first
        return VStack(spacing: 0) {
            if !state.savedQueues.isEmpty {
                Menu {
                    ForEach(state.savedQueues) { session in
                        Button {
                            actions.onSwitchSavedQueue(session.id)
                        } label: {
                            Label(session.name, systemImage: session.id == state.activeSavedQueueID ? "checkmark" : "list.bullet")
                        }
                    }
                } label: {
                    let active = state.savedQueues.first { $0.id == state.activeSavedQueueID }
                    Label(active?.name ?? String(localized: "Saved Queues"), systemImage: "rectangle.stack")
                        .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .padding(.horizontal)
            }
            if let problem = state.queueError, !problem.isEmpty {
                HStack(spacing: 8) {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(palette.cautionColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let dismiss = actions.onDismissError {
                        Button("Dismiss", action: dismiss).buttonStyle(MobileTextButtonStyle())
                    }
                }
                .padding(.horizontal)
            }
            if entries.isEmpty {
                ContentUnavailableView("Queue Empty", systemImage: "text.append",
                                       description: Text("Drop songs here or choose a saved queue."))
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(entries) { entry in
                            inspectorQueueRow(entry: entry)
                        }
                        .onMove(perform: actions.onMoveQueueItems)
                        .onDelete(perform: actions.onRemoveQueueItems)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onAppear {
                        // In a long queue the playing song would otherwise be far below the first rows.
                        guard state.currentQueueIndex > 4, entries.indices.contains(state.currentQueueIndex) else { return }
                        proxy.scrollTo(entries[state.currentQueueIndex].id, anchor: .center)
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileJumpToPlayingTrack)) { note in
                        guard note.isMeant(forWindow: windowID) else { return }
                        guard entries.indices.contains(state.currentQueueIndex) else { return }
                        proxy.scrollTo(entries[state.currentQueueIndex].id, anchor: .center)
                    }
                }
                if let firstQueueTrack, entries.count > 1 {
                    Label("Drag all \(entries.count) songs", systemImage: "rectangle.stack.fill")
                        .font(.footnote).frame(maxWidth: .infinity, minHeight: 44)
                        .mobileDraggableTracks(firstTrack: firstQueueTrack, count: entries.count, fromQueue: true) {
                            entries.dropFirst().map(\.id.track)
                        }
                        .accessibilityHint("Drag to a playlist to add the queue.")
                }
            }
        }
        .mobileQueueTrackDropTarget { ids in
            guard let library, let playback else { return false }
            let tracks = ids.compactMap { library.track(by: $0) }
            guard !tracks.isEmpty else { return false }
            playback.enqueueLast(tracks)
            return true
        }
    }

    private func inspectorQueueRow(entry: IPadDefaultUpNextPanel.QueueRowEntry) -> some View {
        let resolved = state.resolvedQueue(from: playback)
        let index = entry.index
        return HStack(spacing: 0) {
            if resolved.indices.contains(index) {
                let track = resolved[index]
                Button {
                    guard state.resolvedQueue(from: playback).indices.contains(index) else { return }
                    actions.onSelectQueueIndex(index)
                } label: {
                    HStack(spacing: 10) {
                        Group {
                            if index == state.currentQueueIndex {
                                Image(systemName: "waveform").foregroundStyle(palette.accentColor)
                                    .accessibilityLabel("Current song")
                            } else {
                                Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .lineLimit(1).minimumScaleFactor(0.6)
                            }
                        }
                        .mobileIconColumn(22) // one column, so every title starts at the same place
                        VStack(alignment: .leading, spacing: 3) {
                            Text(MobileDesignTokens.trackDisplayTitle(for: track)).font(.subheadline.weight(.medium))
                            Text(MobileDesignTokens.artistDisplayName(for: track)).font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .mobileDraggableTrack(track, fromQueue: true)
                .contextMenu { // a mouse cannot swipe a row
                    IPadQueueRowMenu(index: index, state: state, actions: actions)
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .listRowBackground(Color.clear)
        .id(entry.id)
    }

    private var signalPath: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if state.currentTrack != nil, state.telemetry.sampleRateHz > 0 {
                    let verdict = state.telemetry.signalPathVerdict
                    Label(verdict.displayName, systemImage: "waveform.path")
                        .font(.headline).foregroundStyle(verdict.indicatorColor)
                    ForEach(state.telemetry.signalPathStages) { stage in
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(stage.title).font(.subheadline.bold())
                                Text(stage.detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: stage.symbolName) }
                    }
                } else {
                    Text("Waiting for source information").foregroundStyle(.secondary)
                }
                VStack(spacing: 8) {
                    LabeledContent("Output", value: state.telemetry.outputRouteName)
                    LabeledContent("EQ", value: state.isEQEnabled ? String(localized: "On") : String(localized: "Off"))
                    let stages = state.telemetry.activeDSPStages
                    LabeledContent("DSP", value: stages.isEmpty ? String(localized: "Off") : stages.joined(separator: ", "))
                }
                .font(.subheadline).padding()
                .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12))
                if playback != nil {
                    Button("Open Signal Path", systemImage: "waveform.path") { showingSignalPath = true }
                        .buttonStyle(.bordered).frame(minHeight: 44)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
    }
}

private struct InspectorCredits: View {
    let track: Track
    @Environment(\.nowPlayingLibrary) private var library
    @State private var report: CreditsConnectionReport?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MobileLinerNotes(track: track)
                if let report {
                    connections("Appears On", report.appearsOn)
                    connections("Same Composer", report.sameComposer)
                    connections("Same Label", report.sameLabel)
                }
            }
            .padding(12)
        }
        .task(id: "\(track.id.uuidString)-\(library?.searchIndexVersion ?? 0)") {
            guard let libraryTracks = library?.tracks, !libraryTracks.isEmpty else {
                report = nil
                return
            }
            let currentTrack = track
            let worker = Task.detached(priority: .utility) { () -> CreditsConnectionReport? in
                guard !Task.isCancelled else { return nil }
                return CreditsGraphEngine.explore(for: currentTrack, in: libraryTracks, maxPerSection: 3)
            }
            let computed = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled {
                report = computed
            }
        }
    }

    @ViewBuilder
    private func connections(_ title: LocalizedStringKey, _ items: [CreditConnectionItem]) -> some View {
        if !items.isEmpty {
            Text(title).font(.headline)
            ForEach(items) { item in
                VStack(alignment: .leading) {
                    Text(MobileDesignTokens.trackDisplayTitle(for: item.track))
                    Text(item.sharedEntity).font(.caption).foregroundStyle(.secondary)
                }
                .mobileDraggableTrack(item.track)
            }
        }
    }
}

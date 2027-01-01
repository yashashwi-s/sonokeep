import SwiftUI
import SonoKeepCore
import UIKit

/// What the separate player window, a widget or a Shortcut can ask a library window to do.
enum MobileLibraryWindowRequest: Equatable, Sendable {
    case link(MobileDeepLinkDestination)
    case page(IPadSidebarDestination)
    case album(String)
    case importFromFiles

    @MainActor func post() {
        let center = NotificationCenter.default
        switch self {
        case .link(let destination): MobileIntentRouter.shared.openDestination(destination)
        case .page(let destination): center.post(name: .sonoKeepMobileNavigateSidebarDestination, object: destination)
        case .album(let id): center.post(name: .sonoKeepMobileNavigateAlbumRoute, object: id)
        case .importFromFiles: center.post(name: .sonoKeepMobileOpenImportSheet, object: nil)
        }
    }
}

extension MobileDeepLinkDestination {
    /// The part of the sidebar that a link opens.
    var sidebarDestination: IPadSidebarDestination? {
        switch self {
        case .home: return .home
        case .library, .recentlyAdded: return .library(.albums)
        case .loved: return .library(.songs)
        case .search: return .search
        case .nowPlaying: return nil
        }
    }

    /// The sidebar shows this part already, so choosing it changes nothing on screen.
    func staysOnPage(_ shown: IPadSidebarDestination) -> Bool {
        sidebarDestination == shown
    }
}

/// Scene-keyed deep-link & cross-window notification router so multiple iPadOS windows never
/// leave dead handlers on close or hijack newly created `⌘N` windows with stale destinations.
@MainActor
final class MobileDeepLinkSceneRegistry {
    static let shared = MobileDeepLinkSceneRegistry()

    private struct Entry {
        let id: UUID
        var isActive: Bool
        var lastActivatedAt: Date
        var handler: (MobileDeepLinkDestination) -> Void
    }

    private var entries: [Entry] = []
    private var installedOnRouter = false
    private var sessions: [UUID: UISceneSession] = [:]
    private var waitingRequest: MobileLibraryWindowRequest?
    /// The window a link arrived in, while the link is carried out.
    private var addressedWindow: UUID?

    init() {}

    /// iPadOS picks the window for a link and brings it to the front. It may not be the one that was used last.
    func deliver(to session: UISceneSession?, _ open: () -> Void) {
        let window = session.flatMap { arrived in sessions.first { $0.value === arrived }?.key }
        deliver(toWindow: window, open)
    }

    func deliver(toWindow window: UUID?, _ open: () -> Void) {
        addressedWindow = window
        defer { addressedWindow = nil }
        open()
    }

    func setSession(_ session: UISceneSession, for id: UUID) {
        // A window that iPadOS closed in the background comes back with the same session and new pages.
        for (old, known) in sessions where old != id && known === session {
            entries.removeAll { $0.id == old }
            sessions[old] = nil
        }
        sessions[id] = session
    }

    /// iPadOS closes windows in the background without telling them. Their session stays, but has no scene.
    private func isLive(_ entry: Entry) -> Bool {
        guard let session = sessions[entry.id] else { return true }
        return session.scene != nil
    }

    /// Hands the request to an open library window, or keeps it for the next one that opens.
    func send(_ request: MobileLibraryWindowRequest) {
        if entries.contains(where: { isLive($0) }) {
            request.post()
        } else {
            waitingRequest = request
        }
    }

    func takeWaitingRequest() -> MobileLibraryWindowRequest? {
        defer { waitingRequest = nil }
        return waitingRequest
    }

    /// Brings the library window that was used last to the front. Without one, `openNew` opens a window.
    /// `openWindow` alone would add another window every time.
    func showLibraryWindow(orOpen openNew: () -> Void) {
        let open = UIApplication.shared.openSessions
        var windows = entries.sorted { $0.lastActivatedAt > $1.lastActivatedAt }
        if let preferred = preferredEntry() { windows.insert(preferred, at: 0) }
        for window in windows {
            guard let session = sessions[window.id], open.contains(session) else { continue }
            UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil, errorHandler: nil)
            return
        }
        openNew()
    }

    func register(id: UUID, isActive: Bool, handler: @escaping (MobileDeepLinkDestination) -> Void) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].isActive = isActive
            if isActive { entries[idx].lastActivatedAt = Date() }
            entries[idx].handler = handler
        } else {
            entries.append(Entry(id: id, isActive: isActive, lastActivatedAt: Date(), handler: handler))
        }
        installForwarderIfNeeded()
    }

    func setActive(_ isActive: Bool, for id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].isActive = isActive
        if isActive {
            entries[idx].lastActivatedAt = Date()
        }
    }

    func unregister(id: UUID) {
        entries.removeAll { $0.id == id }
        sessions[id] = nil
        if entries.isEmpty {
            MobileIntentRouter.shared.onOpenDestination = nil
            installedOnRouter = false
        }
    }

    func shouldHandleCrossWindowNotification(for id: UUID) -> Bool {
        guard let target = preferredEntry() else { return false }
        return target.id == id
    }

    private func preferredEntry() -> Entry? {
        let live = entries.filter { isLive($0) }
        if let addressed = live.first(where: { $0.id == addressedWindow }) { return addressed }
        if let active = live.filter(\.isActive).max(by: { $0.lastActivatedAt < $1.lastActivatedAt }) {
            return active
        }
        return live.max(by: { $0.lastActivatedAt < $1.lastActivatedAt })
    }

    private func installForwarderIfNeeded() {
        guard !installedOnRouter else { return }
        installedOnRouter = true
        MobileIntentRouter.shared.onOpenDestination = { [weak self] destination in
            _ = MobileIntentRouter.shared.consumePendingDestination()
            guard let self else { return }
            if let window = self.preferredEntry() {
                window.handler(destination)
            } else {
                // No window is open. Without a handler the router keeps the wish, and the next window takes it.
                MobileIntentRouter.shared.onOpenDestination = nil
                self.installedOnRouter = false
                MobileIntentRouter.shared.openDestination(destination)
            }
        }
    }
}

/// Tells which window a view is in.
struct WindowSessionReader: UIViewRepresentable {
    let onSession: (UISceneSession) -> Void

    final class Probe: UIView {
        var onSession: ((UISceneSession) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let session = window?.windowScene?.session { onSession?(session) }
        }
    }

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.onSession = onSession
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.onSession = onSession
    }
}

// MARK: - Window Shell Layout Tier Environment Key

private struct MobileShellLayoutTierKey: EnvironmentKey {
    static let defaultValue: MobileLayoutTier? = nil
}

public extension EnvironmentValues {
    /// Window-level `MobileLayoutTier` computed by `MobileAdaptiveShellView` (used by sheet hosts so
    /// iPad Split View never duplicates compact sheets when `horizontalSizeClass == .compact`).
    var mobileShellLayoutTier: MobileLayoutTier? {
        get { self[MobileShellLayoutTierKey.self] }
        set { self[MobileShellLayoutTierKey.self] = newValue }
    }
}

private struct PlayerWindowIDKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    /// The window a page is in. "Jump to Playing Track" moves only the pages of the window it was asked for in.
    var playerWindowID: UUID? {
        get { self[PlayerWindowIDKey.self] }
        set { self[PlayerWindowIDKey.self] = newValue }
    }
}

extension Notification {
    func isMeant(forWindow window: UUID?) -> Bool {
        (object as? UUID) == window
    }
}

// MARK: - Adaptive iPhone & iPad Root Shell

/// Unified root navigation shell for SonoKeep on iPhone and iPad.
/// Phones keep the native tab shell. iPad windows use measured width, including
/// narrow Split View configurations that report a compact horizontal size class.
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
    /// The app shows one of its own sheets over this window, such as pairing with a Mac.
    private let isSheetAbove: Bool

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

    @AppStorage(MobileTabConfiguration.defaultsKey) private var tabConfiguration = MobileTabConfiguration()
    @State private var selectedTab: MobileRootTab = .home
    @State private var sidebarDestination: IPadSidebarDestination = .home
    @State private var iPadDetailPath = NavigationPath()
    @State private var compactLibraryPath = NavigationPath()
    /// Goes up when a link asks for the Library, which brings its first page back.
    @State private var compactLibraryResets = 0
    @State private var lastLibraryCategory: MobileLibraryCategory = .albums
    @State private var isPresentingNowPlaying = false
    @State private var nowPlayingPanel: IPadNowPlayingPanel = .upNext
    @State private var compactPanel: IPadNowPlayingPanel?
    @State private var activeCompactSheet: CompactUtilitySheet?
    @State private var pendingActionAfterNowPlayingDismiss: PostNowPlayingAction?

    @State private var workspace = IPadWorkspacePresentation()
    @State private var windowRouteID = UUID()
    @State private var activeShellModal: ActiveShellModal?
    @State private var pendingShellModal: ActiveShellModal?
    @State private var pendingCommand: IPadPaletteCommand?
    @State private var compactSource: IPadSidebarDestination?
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.nowPlayingLibrary) private var injectedLibrary
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileSyncManager) private var syncManager
    @Environment(\.musicWorkspace) private var music
    @Environment(\.presentMusicWorkspace) private var presentMusicWorkspace
    @Environment(\.showsMusicWorkspace) private var showsMusicWorkspace
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var sceneLibrary: MobileLibraryStore

    // StudioSceneModifier installs the library alongside its configured controller.
    // A standalone shell can supply only the optional key, or neither dependency.
    private var library: MobileLibraryStore? {
        if let injectedLibrary { return injectedLibrary }
        guard let playback, studio.playback === playback else { return nil }
        return sceneLibrary
    }

    private enum ActiveShellModal: String, Identifiable {
        case commandPalette
        case sound
        case signal
        case compactInspector

        var id: String { rawValue }
    }

    @Environment(\.openWindow) private var openWindow

    private enum PostNowPlayingAction {
        case palette
        case command(IPadPaletteCommand)
        case openCompactSheet(CompactUtilitySheet)
        case importFromFiles
        case syncWithMac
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
        isSheetAbove: Bool = false,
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
        self.isSheetAbove = isSheetAbove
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
        GeometryReader { proxy in
            let metrics = MobileLayoutMetrics(size: proxy.size)
            let measured: MobileLayoutTier = UIDevice.current.userInterfaceIdiom == .phone ? .compact : metrics.layoutTier
            let tier = workspace.tier(measured: measured)
            let waitsForSheet = (tier == .compact) != (measured == .compact)
            shell(tier: tier)
                .task(id: waitsForSheet) {
                    // Nothing else would look again if a sheet closed without a word.
                    while waitsForSheet && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(300))
                        workspace.forgetClosedSheets()
                    }
                }
                .modifier(HoldsPagesBelowSheet(isOpen: isSheetAbove || showsMusicWorkspace, workspace: workspace))
                .environment(workspace)
                .environment(\.nowPlayingLibrary, library)
                .environment(\.mobileShellLayoutTier, tier)
                .environment(\.playerWindowID, windowRouteID)
                .background {
                    WindowSessionReader { session in
                        MobileDeepLinkSceneRegistry.shared.setSession(session, for: windowRouteID)
                    }
                    .accessibilityHidden(true)
                }
        }
    }

    private func presentShellModal(_ modal: ActiveShellModal) {
        if activeShellModal == modal {
            return
        }
        if activeShellModal != nil {
            pendingShellModal = modal
            activeShellModal = nil
        } else {
            activeShellModal = modal
        }
    }

    // Built from small parts: older compilers cannot check the whole screen in one piece.

    private func shell(tier: MobileLayoutTier) -> some View {
        shellWithSheets(tier: tier)
            .onChange(of: tier, initial: true) { _, shown in workspace.shownTier = shown }
            .onChange(of: isPresentingNowPlaying) { _, isOpen in workspace.isPlayerOpen = isOpen }
            .onChange(of: sidebarDestination) { _, destination in
                if case .library(let category) = destination {
                    lastLibraryCategory = category
                }
            }
            .onChange(of: tabConfiguration, initial: true) { _, configuration in
                guard !configuration.tabs.contains(selectedTab) else { return }
                selectedTab = .library
                if tier == .compact {
                    sidebarDestination = compactSource ?? .library(lastLibraryCategory)
                }
            }
            .onAppear {
                MobileDeepLinkSceneRegistry.shared.register(
                    id: windowRouteID,
                    isActive: scenePhase == .active
                ) { destination in
                    openFromOutside(.link(destination))
                }
                if let pending = MobileIntentRouter.shared.consumePendingDestination() {
                    openFromOutside(.link(pending))
                }
                if let waiting = MobileDeepLinkSceneRegistry.shared.takeWaitingRequest() {
                    // This window starts to listen for it only after it has appeared.
                    Task { @MainActor in waiting.post() }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                MobileDeepLinkSceneRegistry.shared.setActive(phase == .active, for: windowRouteID)
            }
            .onDisappear {
                // The full-screen player only hides these pages. The window still takes links and requests.
                guard !isPresentingNowPlaying else { return }
                MobileDeepLinkSceneRegistry.shared.unregister(id: windowRouteID)
                if activeCompactSheet != nil {
                    activeCompactSheet = nil
                    onCompactSheetVisibilityChanged?(false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileNavigateSidebarDestination)) { note in
                guard MobileDeepLinkSceneRegistry.shared.shouldHandleCrossWindowNotification(for: windowRouteID) else { return }
                if let destination = note.object as? IPadSidebarDestination { openFromOutside(.page(destination)) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileNavigateAlbumRoute)) { note in
                guard MobileDeepLinkSceneRegistry.shared.shouldHandleCrossWindowNotification(for: windowRouteID) else { return }
                if let albumID = note.object as? String, !albumID.isEmpty { openFromOutside(.album(albumID)) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileOpenImportSheet)) { _ in
                guard MobileDeepLinkSceneRegistry.shared.shouldHandleCrossWindowNotification(for: windowRouteID) else { return }
                openFromOutside(.importFromFiles)
            }
    }

    private func shellWithSheets(tier: MobileLayoutTier) -> some View {
        Group {
            if tier != .compact {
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
        .modifier(MobileTagUndoOffer(bottomPadding: 128))
        .modifier(ShowsPlayerAnswers(workspace: workspace, isShown: !isPresentingNowPlaying))
        .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        .environment(\.openMobileImportHub, {
            if tier != .compact {
                iPadDetailPath = NavigationPath()
                sidebarDestination = .importMusic
            } else {
                activeCompactSheet = .importMusic
            }
        })
        .mobileKeyboardActions(keyboardCommandActions(tier: tier))
        .sheet(item: $activeShellModal, onDismiss: { shellModalDismissed(tier: tier) }) { modal in
            shellModalContent(modal)
        }
        .onChange(of: workspace.paletteVisible) { _, visible in
            if visible {
                presentShellModal(.commandPalette)
            } else if activeShellModal == .commandPalette {
                activeShellModal = nil
            }
        }
        .onChange(of: workspace.floatingInspector) { _, floating in
            guard tier == .compact else { return }
            if floating {
                presentShellModal(.compactInspector)
            } else if activeShellModal == .compactInspector {
                activeShellModal = nil
            }
        }
        .onChange(of: activeCompactSheet) { _, newSheet in
            onCompactSheetVisibilityChanged?(newSheet != nil)
            if newSheet == nil && tier == .compact { leaveSheetDestination() }
        }
        .fullScreenCover(
            isPresented: $isPresentingNowPlaying,
            onDismiss: { nowPlayingDismissed(tier: tier) }
        ) {
            Group {
                if tier != .compact {
                    iPadNowPlayingContent($nowPlayingPanel)
                } else {
                    compactNowPlayingContent($compactPanel)
                }
            }
            .modifier(MobileTagUndoOffer(usesWindowUndo: false))
            .modifier(ShowsPlayerAnswers(workspace: workspace))
            .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        }
        .onChange(of: tier) { old, next in layoutChanged(from: old, to: next) }
    }

    private func shellModalDismissed(tier: MobileLayoutTier) {
        if workspace.paletteVisible && pendingShellModal != .commandPalette {
            workspace.paletteVisible = false
        }
        if tier == .compact && workspace.floatingInspector && pendingShellModal != .compactInspector {
            workspace.floatingInspector = false
        }
        if let queued = pendingShellModal {
            pendingShellModal = nil
            activeShellModal = queued
            return
        }
        // The next sheet or full-screen player can only present after the palette has left.
        guard let command = pendingCommand else { return }
        pendingCommand = nil
        execute(command, tier: tier)
    }

    @ViewBuilder
    private func shellModalContent(_ modal: ActiveShellModal) -> some View {
        switch modal {
        case .commandPalette:
            IPadCommandPaletteSheet(state: nowPlayingState) { command in
                pendingCommand = command
                activeShellModal = nil
            }
            .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        case .signal:
            if let playback {
                SignalPathSheet(controller: playback).mobileSheetTheme()
            }
        case .sound:
            if let playback {
                PerRouteEQSheet(controller: playback, openAudioLab: true).mobileSheetTheme()
            }
        case .compactInspector:
            IPadListeningInspector(workspace: workspace, state: nowPlayingState, actions: nowPlayingActions, clock: playbackClock)
                .environment(\.mobilePlaybackController, playback)
                .mobileTheme(cosmetics: cosmetics, entitlement: entitlement)
        }
    }

    private func nowPlayingDismissed(tier: MobileLayoutTier) {
        compactPanel = nil
        if let pending = pendingActionAfterNowPlayingDismiss {
            pendingActionAfterNowPlayingDismiss = nil
            switch pending {
            case .palette:
                workspace.paletteVisible = true
            case .command(let command):
                execute(command, tier: tier)
            case .openCompactSheet(let sheet):
                if tier == .compact { activeCompactSheet = sheet }
            case .importFromFiles:
                onImportFromFiles()
            case .syncWithMac:
                onSyncWithMacNow()
            }
        }
    }

    private func layoutChanged(from old: MobileLayoutTier, to next: MobileLayoutTier) {
        if next == .compact {
            workspace.drawerVisible = false
            if isPresentingNowPlaying {
                compactPanel = nowPlayingPanel
            }
            if workspace.floatingInspector {
                presentShellModal(.compactInspector)
            }
            let openPage = workspace.openPage?.route
            selectCompactRoot(for: sidebarDestination)
            switch sidebarDestination {
            case .settings: openSheetAfterPlayer(.settings)
            case .macSync: openSheetAfterPlayer(.macSync)
            case .importMusic: openSheetAfterPlayer(.importMusic)
            case .home, .search:
                // Home and Search have no path of their own there, so an open page moves to Library.
                if let openPage {
                    selectedTab = .library
                    compactSource = nil
                    compactLibraryPath = iPadDetailPath.showing(openPage)
                }
            default:
                if iPadDetailPath.isEmpty {
                    pushCompactSource(sidebarDestination)
                } else {
                    compactSource = nil
                    compactLibraryPath = iPadDetailPath
                }
                if let openPage, !openPage.isFirstPage(of: sidebarDestination) {
                    compactLibraryPath = compactLibraryPath.showing(openPage)
                }
            }
        } else if old == .compact {
            dropWaitingSheet() // the sidebar still shows that page
            if isPresentingNowPlaying, let openCompactPanel = compactPanel {
                nowPlayingPanel = openCompactPanel
            }
            if activeShellModal == .compactInspector {
                activeShellModal = nil
            }
            if let sheet = activeCompactSheet {
                activeCompactSheet = nil
                onCompactSheetVisibilityChanged?(false)
                switch sheet {
                case .settings: sidebarDestination = .settings
                case .macSync: sidebarDestination = .macSync
                case .importMusic: sidebarDestination = .importMusic
                }
            } else {
                onCompactSheetVisibilityChanged?(false)
                if let openPage = workspace.openPage?.route { showInWideLayout(openPage) }
            }
            if next == .workstation && workspace.floatingInspector {
                workspace.inspectorVisible = true
                workspace.floatingInspector = false
            }
        }
    }

    private func showInWideLayout(_ page: IPadPageRoute) {
        // The Library tab does not record which of its lists led to the page. The sidebar has to show one.
        if case .library = sidebarDestination, selectedTab == .library, compactSource == nil, iPadDetailPath.isEmpty {
            sidebarDestination = .library(page.category)
        }
        if !page.isFirstPage(of: sidebarDestination) {
            iPadDetailPath = iPadDetailPath.showing(page)
        }
    }

    /// No sheet can open above the full-screen player, so it waits until the player is closed.
    private func openSheetAfterPlayer(_ sheet: CompactUtilitySheet) {
        if isPresentingNowPlaying {
            pendingActionAfterNowPlayingDismiss = .openCompactSheet(sheet)
        } else {
            activeCompactSheet = sheet
        }
    }

    /// Going somewhere else also drops the sheet that waited for the player to close.
    private func dropWaitingSheet() {
        if case .openCompactSheet(_)? = pendingActionAfterNowPlayingDismiss {
            pendingActionAfterNowPlayingDismiss = nil
        }
    }

    /// A closed Settings, Mac Sync or Add Music sheet must not come back as a page when the window gets wider.
    private func leaveSheetDestination() {
        switch sidebarDestination {
        case .settings, .macSync, .importMusic:
            sidebarDestination = page(of: compactSelection.wrappedValue)
        default:
            break
        }
    }

    private func page(of tab: MobileRootTab) -> IPadSidebarDestination {
        switch tab {
        case .home: return .home
        case .search: return .search
        case .library: return compactSource ?? .library(lastLibraryCategory)
        default: return .library(tab.category ?? lastLibraryCategory)
        }
    }

    // Keep explicit routes (including Loved and album detail) on the Library stack.
    // User selections alone should map a promoted tab back to its sidebar category.
    private var compactSelection: Binding<MobileRootTab> {
        Binding(
            get: { tabConfiguration.tabs.contains(selectedTab) ? selectedTab : .library },
            set: { tab in
                guard tabConfiguration.tabs.contains(tab), tab != selectedTab else { return }
                selectedTab = tab
                iPadDetailPath = NavigationPath()
                sidebarDestination = page(of: tab)
            }
        )
    }

    private func selectCompactRoot(for destination: IPadSidebarDestination) {
        let target = destination.correspondingRootTab
        if tabConfiguration.tabs.contains(target) {
            selectedTab = target
        } else {
            selectedTab = .library
            if destination == .home { pushCompactSource(.home) }
        }
    }

    private func pushCompactSource(_ destination: IPadSidebarDestination) {
        compactSource = destination
        compactLibraryPath = NavigationPath([destination])
    }

    private func navigate(_ destination: IPadSidebarDestination, tier: MobileLayoutTier) {
        workspace.drawerVisible = false
        workspace.floatingInspector = false
        dropWaitingSheet()
        isPresentingNowPlaying = false
        iPadDetailPath = NavigationPath()
        activeCompactSheet = nil
        // Asking for the page that is already chosen goes back to its first page. Search keeps its results,
        // except when another page is open above them.
        if destination == sidebarDestination && (destination != .search || workspace.openPage != nil) {
            workspace.stackResets += 1
        }
        workspace.openPage = nil
        sidebarDestination = destination
        if destination == .search { onFocusSearch() }
        guard tier == .compact else { return }
        selectCompactRoot(for: destination)
        switch destination {
        case .settings: activeCompactSheet = .settings
        case .macSync: activeCompactSheet = .macSync
        case .importMusic: activeCompactSheet = .importMusic
        case .home, .search: break
        default: pushCompactSource(destination)
        }
    }

    /// A page shortcut waits while a sheet is open: the page below would go, and an unsaved tag edit with it.
    private func navigateFromKeyboard(_ destination: IPadSidebarDestination, tier: MobileLayoutTier) {
        guard !workspace.hasOpenSheet else { return }
        navigate(destination, tier: tier)
    }

    private func execute(_ command: IPadPaletteCommand, tier: MobileLayoutTier) {
        switch command {
        case .navigate(let destination): navigate(destination, tier: tier)
        case .togglePlayback: nowPlayingActions.onTogglePlayPause()
        case .next: nowPlayingActions.onNextTrack()
        case .previous: nowPlayingActions.onPreviousTrack()
        case .love:
            if let track = nowPlayingState.currentTrack { nowPlayingActions.onToggleLove(track) }
        case .shuffle: workspace.changeOrder(of: playback ?? studio.playback, nowPlayingActions.onToggleShuffle)
        case .repeatMode: workspace.changeOrder(of: playback ?? studio.playback, nowPlayingActions.onCycleRepeatMode)
        case .inspector, .audioLab, .signalPath:
            if isPresentingNowPlaying {
                pendingActionAfterNowPlayingDismiss = .command(command)
                isPresentingNowPlaying = false
            } else if command == .inspector {
                workspace.toggleInspector(persistent: tier == .workstation)
            } else if playback != nil {
                presentShellModal(command == .audioLab ? .sound : .signal)
            } else if command == .audioLab {
                nowPlayingActions.onOpenEQ()
            }
        case .nowPlaying:
            (playback ?? studio.playback)?.showMiniPlayer()
            isPresentingNowPlaying = true
        case .newWindow: openWindow(id: MobileWindowID.main)
        case .playerWindow: openWindow(id: MobileWindowID.nowPlaying)
        case .session(let id):
            if let playback {
                Task {
                    await playback.switchToSavedQueue(id, preservePauseState: true)
                    // The palette is closed by now, and the page under it does not show problems of the player.
                    if let problem = playback.queueError {
                        playback.clearQueueError()
                        MobileIntentRouter.shared.queueResumeError = problem
                    }
                }
            } else {
                nowPlayingActions.onSwitchSavedQueue(id)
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
            navigate(.library(.albums), tier: tier)
            let route = IPadPageRoute.album(id)
            iPadDetailPath.append(route)
            if tier == .compact { compactLibraryPath.append(route) }
        case .music(let surface):
            guard let music else { return }
            music.open(surface)
            presentMusicWorkspace()
        }
    }

    /// Something asked for from outside this window's pages. An open sheet, such as the tag editor, belongs to the page
    /// below it and would go with that page, unsaved edits included. So the wish waits until the sheet is closed.
    private func openFromOutside(_ request: MobileLibraryWindowRequest) {
        if activeShellModal == .commandPalette { activeShellModal = nil } // nothing in there can be lost
        let isWaiting = workspace.waitingRequest != nil
        guard workspace.canOpen(request) else {
            guard !isWaiting else { return }
            Task { @MainActor in
                if let request = await workspace.requestAfterSheets() { carryOut(request) }
            }
            return
        }
        carryOut(request)
    }

    private func carryOut(_ request: MobileLibraryWindowRequest) {
        let tier = workspace.shownTier ?? .compact
        switch request {
        case .link(let destination):
            handleDeepLink(destination)
        case .page(let destination):
            navigate(destination, tier: tier)
        case .album(let id):
            execute(.album(id), tier: tier)
        case .importFromFiles:
            if isPresentingNowPlaying {
                pendingActionAfterNowPlayingDismiss = .importFromFiles
                isPresentingNowPlaying = false
            } else {
                onImportFromFiles()
            }
        }
    }

    /// Most pages open with links that no path records, so an empty path alone leaves the old page on screen.
    private func leaveOpenPages(for destination: MobileDeepLinkDestination) {
        if destination.staysOnPage(sidebarDestination), destination != .search || workspace.openPage != nil {
            workspace.stackResets += 1
        }
        switch destination {
        case .library, .loved, .recentlyAdded: compactLibraryResets += 1
        case .home, .search, .nowPlaying: break
        }
    }

    private func handleDeepLink(_ destination: MobileDeepLinkDestination) {
        workspace.floatingInspector = false
        workspace.drawerVisible = false
        if destination != .nowPlaying {
            leaveOpenPages(for: destination)
            workspace.openPage = nil
            compactSource = nil
            dropWaitingSheet()
        }
        switch destination {
        case .nowPlaying:
            activeCompactSheet = nil
            (playback ?? studio.playback)?.showMiniPlayer()
            isPresentingNowPlaying = true
        case .home:
            isPresentingNowPlaying = false
            activeCompactSheet = nil
            selectCompactRoot(for: .home)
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

    // MARK: - iPhone / Compact Stage Manager Tab Shell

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
        .onChange(of: compactLibraryPath.count) { old, count in
            guard selectedTab == .library, count < old else { return }
            if count == 0 {
                compactSource = nil
                sidebarDestination = .library(lastLibraryCategory)
                iPadDetailPath = NavigationPath()
            } else if compactSource != nil && count == 1 {
                iPadDetailPath = NavigationPath()
            }
        }
    }

    @ViewBuilder
    private var compactTabView: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.1, *) {
            configuredTabView(dockLegacyMiniPlayer: false)
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: nowPlayingState.isMiniPlayerVisible) {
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
            configuredTabView(dockLegacyMiniPlayer: true)
        }
        #else
        configuredTabView(dockLegacyMiniPlayer: true)
        #endif
    }

    private func configuredTabView(dockLegacyMiniPlayer: Bool) -> some View {
        TabView(selection: compactSelection) {
            ForEach(tabConfiguration.tabs) { tab in
                compactRoot(tab, dockLegacyMiniPlayer: dockLegacyMiniPlayer)
                    .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                    .tag(tab)
            }
        }
    }

    @ViewBuilder
    private func compactRoot(_ tab: MobileRootTab, dockLegacyMiniPlayer: Bool) -> some View {
        switch tab {
        case .home: compactHomeNavigationStack(dockLegacyMiniPlayer: dockLegacyMiniPlayer)
        case .library: compactLibraryNavigationStack(dockLegacyMiniPlayer: dockLegacyMiniPlayer)
        case .search: compactSearchNavigationStack(dockLegacyMiniPlayer: dockLegacyMiniPlayer)
        default:
            if let category = tab.category {
                applyingLegacyMiniPlayerInset(enabled: dockLegacyMiniPlayer) {
                    NavigationStack {
                        Group {
                            if isLoadingInitialLibrary { LoadingLibraryPage() }
                            else if isLibraryEmpty { emptyStateContent() }
                            else { libraryCategoryContent(category) }
                        }
                        .navigationDestination(for: IPadSidebarDestination.self) { source in
                            compactSourceView(source)
                        }
                        .navigationTitle(tab.title)
                        .toolbar { compactUtilityToolbar }
                    }
                }
            }
        }
    }

    private func compactHomeNavigationStack(dockLegacyMiniPlayer: Bool) -> some View {
        applyingLegacyMiniPlayerInset(enabled: dockLegacyMiniPlayer) {
            NavigationStack {
                Group {
                    if isLoadingInitialLibrary {
                        LoadingLibraryPage()
                    } else if isLibraryEmpty {
                        emptyStateContent()
                    } else {
                        homeContent()
                    }
                }
                .navigationDestination(for: IPadSidebarDestination.self) { source in
                    compactSourceView(source)
                }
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
                        LoadingLibraryPage()
                            .navigationTitle("SonoKeep")
                    } else if isLibraryEmpty {
                        emptyStateContent()
                            .navigationTitle("SonoKeep")
                    } else {
                        compactLibraryContent()
                    }
                }
                .navigationDestination(for: IPadSidebarDestination.self) { source in
                    compactSourceView(source)
                }
                .navigationDestination(for: IPadPageRoute.self) { route in
                    if let library { IPadPageRouteView(route: route, store: library) }
                }
                .navigationDestination(for: LibraryPage.self) { page in
                    // From Home, when an iPad window gets narrow with two pages open.
                    if let library { LibraryPageView(route: page.route, store: library) }
                }
                .navigationDestination(for: MobileDeepLinkDestination.self) { destination in
                    deepLinkDestinationContent(destination)
                }
                .toolbar {
                    compactUtilityToolbar
                }
            }
            .id(compactLibraryResets)
        }
    }

    @ViewBuilder
    private func compactSourceView(_ source: IPadSidebarDestination) -> some View {
        switch source {
        case .home: homeContent()
        case .library(let category): libraryCategoryContent(category)
        case .collection(let item):
            if let library { item.destination(store: library) }
        case .playlist(let id): playlistDetailContent(id)
        case .smartPlaylist(let id): smartPlaylistDetailContent(id)
        case .openSubsonic: MobileOpenSubsonicView()
        case .radio: MobileInternetRadioView()
        case .listeningJournal:
            if let library { MobileListeningJournalView(store: library) }
        case .waveN(let instrument):
            MobileWaveNInstrumentDestinationView(instrument: instrument)
        case .studioLink:
            StudioLinkConsoleView()
        default: compactLibraryContent()
        }
    }

    private func compactSearchNavigationStack(dockLegacyMiniPlayer: Bool) -> some View {
        applyingLegacyMiniPlayerInset(enabled: dockLegacyMiniPlayer) {
            NavigationStack {
                Group {
                    if isLoadingInitialLibrary {
                        LoadingLibraryPage()
                            .navigationTitle("SonoKeep")
                            .toolbar { compactUtilityToolbar }
                    } else if isLibraryEmpty {
                        emptyStateContent()
                            .navigationTitle("SonoKeep")
                            .toolbar { compactUtilityToolbar }
                    } else {
                        searchContent()
                            .toolbar {
                                if nowPlayingState.currentTrack != nil && nowPlayingState.isMiniPlayerDismissed {
                                    ToolbarItem(placement: .topBarTrailing) {
                                        restoreMiniPlayerToolbarButton
                                    }
                                }
                            }
                    }
                }
                .navigationDestination(for: IPadSidebarDestination.self) { source in
                    compactSourceView(source)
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
                    if nowPlayingState.isMiniPlayerVisible {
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

    private var restoreMiniPlayerToolbarButton: some View {
        Button {
            if let controller = playback ?? studio.playback {
                controller.showMiniPlayer()
            } else {
                isPresentingNowPlaying = true
            }
        } label: {
            Image(systemName: "waveform.circle")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Now Playing")
        .accessibilityHint("Restores the mini player for your paused queue")
    }

    @ToolbarContentBuilder
    private var compactUtilityToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if nowPlayingState.currentTrack != nil && nowPlayingState.isMiniPlayerDismissed {
                restoreMiniPlayerToolbarButton
            }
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

    private func keyboardCommandActions(tier: MobileLayoutTier) -> MobileKeyboardCommandActions {
        let activeController = playback ?? studio.playback
        return MobileKeyboardCommandActions(
            isPlaying: nowPlayingState.isPlaying,
            canNavigateTracks: nowPlayingState.currentTrack != nil,
            canUndoQueue: nowPlayingState.canUndoQueue || (activeController?.canUndoQueueMutation ?? false),
            canRedoQueue: nowPlayingState.canRedoQueue || (activeController?.canRedoQueueMutation ?? false),
            practiceController: activeController,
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
            onSelectHome: { navigateFromKeyboard(.home, tier: tier) },
            onSelectLibrary: {
                guard !workspace.hasOpenSheet else { return }
                navigate(.library(lastLibraryCategory), tier: tier)
                if tier == .compact {
                    compactSource = nil
                    compactLibraryPath = NavigationPath()
                }
            },
            onSelectSearch: { navigateFromKeyboard(.search, tier: tier) },
            onSelectOpenSubsonic: { navigateFromKeyboard(.openSubsonic, tier: tier) },
            onSelectRadio: { navigateFromKeyboard(.radio, tier: tier) },
            onSelectJournal: { navigateFromKeyboard(.listeningJournal, tier: tier) },
            onFocusSearch: { navigateFromKeyboard(.search, tier: tier) },
            onOpenCommandPalette: {
                guard activeShellModal == .commandPalette || !workspace.hasOpenSheet else { return }
                if isPresentingNowPlaying {
                    pendingActionAfterNowPlayingDismiss = .palette
                    isPresentingNowPlaying = false
                } else if activeShellModal == .commandPalette {
                    activeShellModal = nil
                } else {
                    workspace.paletteVisible = true
                }
            },
            onToggleInspector: {
                guard !workspace.hasOpenSheet else { return }
                execute(.inspector, tier: tier)
            },
            onOpenAudioLab: {
                guard !workspace.hasOpenSheet else { return }
                execute(.audioLab, tier: tier)
            },
            onToggleLove: { execute(.love, tier: tier) },
            onToggleShuffle: { execute(.shuffle, tier: tier) },
            onCycleRepeat: { execute(.repeatMode, tier: tier) },
            onOpenNewWindow: {
                openWindow(id: MobileWindowID.main)
            },
            onOpenNowPlayingWindow: {
                openWindow(id: MobileWindowID.nowPlaying)
            },
            onToggleLyrics: {
                guard !workspace.hasOpenSheet else { return }
                if tier == .compact {
                    compactPanel = isPresentingNowPlaying && compactPanel == .lyrics ? nil : .lyrics
                    isPresentingNowPlaying = true
                } else if isPresentingNowPlaying && nowPlayingPanel == .lyrics {
                    nowPlayingPanel = .upNext
                } else {
                    nowPlayingPanel = .lyrics
                    isPresentingNowPlaying = true
                }
            },
            onToggleQueue: {
                guard !workspace.hasOpenSheet else { return }
                if tier == .compact {
                    compactPanel = isPresentingNowPlaying && compactPanel == .upNext ? nil : .upNext
                    isPresentingNowPlaying = true
                } else if isPresentingNowPlaying {
                    // Only the player knows whether the queue stands beside the cover or behind it.
                    NotificationCenter.default.post(name: .sonoKeepMobileToggleQueue, object: windowRouteID)
                } else {
                    workspace.opensPlayerOnQueue = true
                    nowPlayingPanel = .upNext
                    isPresentingNowPlaying = true
                }
            },
            onOpenSettings: {
                guard !workspace.hasOpenSheet else { return }
                if tier != .compact {
                    navigate(.settings, tier: tier)
                } else if isPresentingNowPlaying {
                    pendingActionAfterNowPlayingDismiss = .openCompactSheet(.settings)
                    isPresentingNowPlaying = false
                } else {
                    activeCompactSheet = .settings
                }
            },
            onImportFromFiles: {
                guard !workspace.hasOpenSheet else { return }
                if isPresentingNowPlaying {
                    pendingActionAfterNowPlayingDismiss = .importFromFiles
                    isPresentingNowPlaying = false
                } else {
                    onImportFromFiles()
                }
            },
            onSyncWithMacNow: {
                // Without a paired Mac this opens the pairing sheet, which can't show above another sheet or the player.
                if let syncManager, !syncManager.pairedPeers.isEmpty {
                    onSyncWithMacNow()
                } else if !workspace.hasOpenSheet {
                    if isPresentingNowPlaying {
                        pendingActionAfterNowPlayingDismiss = .syncWithMac
                        isPresentingNowPlaying = false
                    } else {
                        onSyncWithMacNow()
                    }
                }
            },
            onPlayAlbumSession: {
                guard let controller = playback ?? studio.playback,
                      let current = nowPlayingState.currentTrack,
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
            onUndoQueue: {
                activeController?.undoLastQueueMutation()
            },
            onRedoQueue: {
                activeController?.redoLastQueueMutation()
            },
            onDecreasePlaybackSpeed: {
                guard let controller = activeController else { return }
                let next = ((controller.playbackRate - 0.1) * 20.0).rounded() / 20.0
                controller.playbackRate = max(0.5, min(2.0, next))
            },
            onIncreasePlaybackSpeed: {
                guard let controller = activeController else { return }
                let next = ((controller.playbackRate + 0.1) * 20.0).rounded() / 20.0
                controller.playbackRate = max(0.5, min(2.0, next))
            },
            onSetStarRating: { stars in
                guard let library, let track = nowPlayingState.currentTrack else { return }
                Task { await library.setStarRating(stars, for: [track.id]) }
            },
            onDropBookmark: {
                guard let controller = activeController, let trackID = controller.currentTrack?.id else { return }
                let position = controller.currentTime
                Task { @MainActor in
                    guard controller.currentTrack?.id == trackID else { return }
                    await workspace.addBookmark(at: position, in: controller)
                }
            },
            onJumpToPlayingTrack: {
                guard !workspace.hasOpenSheet, let track = nowPlayingState.currentTrack else { return }
                if isPresentingNowPlaying {
                    nowPlayingPanel = .upNext
                    NotificationCenter.default.post(name: .sonoKeepMobileJumpToPlayingTrack, object: windowRouteID)
                } else if tier != .compact {
                    if let library, let album = library.album(containing: track.id) {
                        navigate(.library(.albums), tier: tier)
                        iPadDetailPath.append(IPadPageRoute.album(album.id))
                    } else {
                        workspace.panel = .queue
                        if tier == .workstation { workspace.inspectorVisible = true }
                        else { workspace.floatingInspector = true }
                    }
                    NotificationCenter.default.post(name: .sonoKeepMobileJumpToPlayingTrack, object: windowRouteID)
                } else {
                    compactPanel = .upNext
                    isPresentingNowPlaying = true
                    NotificationCenter.default.post(name: .sonoKeepMobileJumpToPlayingTrack, object: windowRouteID)
                }
            }
        )
    }
}

private struct LoadingLibraryPage: View {
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        ProgressView("Loading library")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.canvasBackground)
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
        PhoneMiniPlayerRow(
            track: state.currentTrack, problem: state.isPlaying ? nil : state.lastPlaybackError,
            isPlaying: state.isPlaying, canSkipForward: state.canSkipForward,
            inline: placement == .inline, artwork: artwork(state.currentTrack), onExpand: onExpand,
            onPlayPause: actions.onTogglePlayPause, onNext: actions.onNextTrack, onPrevious: actions.onPreviousTrack,
            onSwipeDownDismiss: actions.onDismissMiniPlayer
        )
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
            PhoneMiniPlayerRow(
                track: state.currentTrack, problem: state.isPlaying ? nil : state.lastPlaybackError,
                isPlaying: state.isPlaying, canSkipForward: state.canSkipForward,
                inline: false, artwork: artwork(state.currentTrack), onExpand: onExpand,
                onPlayPause: actions.onTogglePlayPause, onNext: actions.onNextTrack, onPrevious: actions.onPreviousTrack,
                onSwipeDownDismiss: actions.onDismissMiniPlayer
            )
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

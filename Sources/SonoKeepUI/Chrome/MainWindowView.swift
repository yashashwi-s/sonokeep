import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations

public struct MainWindowView: View {
    public static let transportHeight: CGFloat = 66

    @EnvironmentObject private var appState: AppState
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var panelStillSlidesIn = false
    @State private var panelStillSlidesOut = false
    @State private var panelOpenedAt = Date.distantPast
    @State private var availableDecades: [Int] = []
    @State private var availableGenres: [String] = []
    @State private var selectedPromoteSourceID: UUID?
    @State private var pendingRevealTrackID: UUID? = nil
    @State private var shownTotals = AppState.ShownTotals()
    @State private var selectedTotals = AppState.ShownTotals()

    @State private var addAfterFlight = false
    @State private var showSearchSyntaxSheet: Bool = false
    /// Set while ⌘F opens a page that has the search field, until the field is there.
    @State private var focusSearchWhenShown = false
    @FocusState private var isSearchFocused: Bool

    /// When the genres and decades of the filter bar have to be read again: as soon as the bar can be seen, and after every
    /// scan or edit.
    struct FilterMenusKey: Equatable {
        let isBarVisible: Bool
        let library: UInt64
        let songFacts: Int

        @MainActor init(_ state: AppState) {
            isBarVisible = state.isFilterBarShown && state.destination.supportsFilterBar
            library = state.activeLibraryGeneration
            songFacts = state.songFactsRevision
        }
    }

    private var hasQuery: Bool {
        !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasActiveColumnFilters: Bool {
        appState.columnBrowserSelections.values.contains { !$0.isEmpty } || appState.extraFacetSelections.values.contains { !$0.isEmpty }
    }

    private var isFilterBarVisible: Bool {
        appState.isFilterBarShown
    }

    public init() {}

    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var toolbarName = ToolbarName()
    @State private var width: CGFloat = 0
    @State private var editorWidth: CGFloat = 312
    @State private var lockedStudioDocked: Bool? = nil
    @State private var isSyncingColumnVisibility: Bool = false
    @GestureState private var resizing: CGFloat = 0
    private var canDock: Bool {
        width >= (appState.studioWorkspace.rightPanelSlots.isEmpty ? 1060 : 1350) + max(0, editorWidth - 312)
    }
    private var isStudioDocked: Bool {
        lockedStudioDocked ?? canDock
    }
    private var bottomDockHeight: CGFloat {
        let transportAtBottom: CGFloat = appState.studioWorkspace.transportPlacement == .bottom
            ? appState.studioWorkspace.transportHeight.nominalPoints
            : 0
        let previewBarHeight: CGFloat = appState.studioDraft == nil ? 0 : 42
        let statusBarHeight: CGFloat = appState.studioWorkspace.showStatusBar ? 24 : 0
        return transportAtBottom + previewBarHeight + statusBarHeight
    }
    private var resolvedPalette: SKTokens.Palette {
        SKTokens.palette(appearance: appState.studioAppearance, dark: scheme == .dark,
                         seed: appState.activeArtworkSeed, increaseContrast: colorSchemeContrast == .increased)
    }

    @ViewBuilder private var studioDock: some View {
        if appState.studioPresented && isStudioDocked {
            HStack(spacing: 0) {
                Rectangle().fill(resolvedPalette.hairline).frame(width: 4)
                    .gesture(DragGesture(coordinateSpace: .global)
                        .updating($resizing) { value, delta, _ in delta = -value.translation.width }
                        .onEnded { editorWidth = min(380, max(288, editorWidth - $0.translation.width)) })
                    .help("Drag to resize Studio")
                CustomisationStudioView(initialScrollAnchor: appState.studioInitialScrollAnchor)
                    .frame(width: min(380, max(288, editorWidth + resizing)))
            }
        }
    }

    private var rightPanelPresentedBinding: Binding<Bool> {
        Binding(
            get: { (!appState.studioWorkspace.rightPanelSlots.isEmpty && !panelStillSlidesOut) || panelStillSlidesIn },
            set: { isPresented in
                guard isPresented else {
                    // Held back by the lines below, nobody can close it.
                    guard !panelStillSlidesOut else { return }
                    guard Date().timeIntervalSince(panelOpenedAt) < 0.45 else { return appState.setStudioRightPanelVisible(false) }
                    // The other way round: this speaks of the panel that was closed a moment ago and still slid out when the
                    // next one was opened. That one must stay, and slides in right after.
                    panelStillSlidesOut = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        panelStillSlidesOut = false
                    }
                    return
                }
                // SwiftUI also writes this for a panel that still slides in. When it was closed again in that moment, by Undo or
                // a second click, the system forgets about the closing. So it slides in, and is closed right after that.
                guard appState.studioWorkspace.rightPanelSlots.isEmpty, !panelStillSlidesIn else { return }
                panelStillSlidesIn = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    panelStillSlidesIn = false
                }
            }
        )
    }

    /// How narrow the page between the two sides may get. Since macOS 26 the page runs on below the right panel, and the system counts
    /// the panel twice when it adds up what the window needs. With more than nothing here, the panel is pushed out of small windows.
    private static var narrowestPage: CGFloat {
        if #available(macOS 26.0, *) { return 0 }
        return 240
    }

    private var navigationWorkspace: some View {
        let palette = resolvedPalette
        return NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .studioHighlight(.sidebar, appState, palette)
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            VStack(spacing: 0) {
                Divider()
                if let dbErr = appState.databaseOpenError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.cautionTextColor)
                            .accessibilityHidden(true)
                        Text("SonoKeep couldn’t open your library, so changes you make now aren’t saved. \(dbErr)")
                            .font(.caption)
                            .foregroundStyle(palette.cautionTextColor)
                            .lineLimit(3)
                            .help(dbErr)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(SKTokens.cautionColor.opacity(0.12))
                    Divider()
                }
                if appState.tabs.count > 1 && !appState.isInNowPlaying {
                    workspaceTabBar
                }
                if shouldShowLibrarySearchBar {
                    librarySearchBar
                }
                if isFilterBarVisible && !appState.isInNowPlaying && destinationSupportsFilterBar {
                    FilterBar(
                        availableDecades: availableDecades,
                        availableGenres: availableGenres
                    )
                }
                if appState.isInNowPlaying {
                    FocusModeWorkspaceView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    mainContentArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                RunningWorkStrip(work: appState.musicRoot.runningWork)
            }
            .background(palette.background)
            .frame(minWidth: Self.narrowestPage)
            .navigationTitle(resolvedDestinationTitle)
            .navigationSubtitle(navigationSubtitleText)
            .task(id: [appState.displayedTracksRevision, appState.virtualizedQueryRevision, appState.libraryDataRevision, showsPartOfLibrary ? 1 : 0, showsSubtitle ? 1 : 0, appState.isListReady ? 1 : 0]) {
                guard showsSubtitle, appState.isListReady, showsPartOfLibrary else { return }
                shownTotals = await appState.shownTotals()
            }
            .task(id: [appState.selectionRevision, appState.resolvedSelectedTracksRevision, appState.displayedTracksRevision, destinationListsSongs ? 1 : 0, showsSubtitle ? 1 : 0, appState.isListReady ? 1 : 0]) {
                guard showsSubtitle, appState.isListReady, destinationListsSongs, !appState.selectedTrackIDs.isEmpty,
                      let totals = await appState.selectedTotals(), !Task.isCancelled else { return }
                selectedTotals = totals
            }
            .hiddenWindowToolbarBackground()
            .toolbar(id: toolbarName.value) {
                MainToolbarContent(appState: appState)
            }
            .onDisappear { toolbarName.handOn() }
        }
        .inspectorCompat(isPresented: rightPanelPresentedBinding, minWidth: 256, idealWidth: 300, maxWidth: 420) {
            RightSidePanelView()
                .overlay {
                    if appState.studioPresented && appState.studioTab == .layout
                        && appState.studioZone == .right && appState.focusedStudioRightSlot == nil {
                        Rectangle().strokeBorder(palette.selectionBorder, lineWidth: 2).allowsHitTesting(false)
                    }
                }
        }
        .onChange(of: appState.studioWorkspace.rightPanelSlots.isEmpty) { _, isClosed in
            if !isClosed { panelOpenedAt = Date() }
        }
    }

    private var destinationSupportsLibrarySearch: Bool {
        appState.destination.supportsFilterBar
    }

    private var destinationSupportsFilterBar: Bool {
        destinationSupportsLibrarySearch
    }

    private var destinationUsesLibraryCenter: Bool {
        switch appState.destination {
        case .allTracks, .recentlyAdded, .albums, .manualPlaylist, .smartPlaylist, .source:
            return true
        default:
            return false
        }
    }

    private var shouldShowLibrarySearchBar: Bool {
        guard !appState.isInNowPlaying else { return false }
        guard destinationSupportsLibrarySearch else { return false }
        if appState.shouldShowEmptyLibrary && !appState.isScanning && appState.destination.isLibraryOrBrowseDestination {
            return false
        }
        return true
    }

    private var isLiteralAlbumSearchPath: Bool {
        guard destinationUsesLibraryCenter else { return false }
        return appState.studioCenterMode == .albums || appState.studioPagesAlbums
    }

    /// The song table can hold on to the keyboard while the page changes, so ask until the field has it.
    private func focusSearch() {
        focusSearchWhenShown = false
        isSearchFocused = true
        Task { @MainActor in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(30))
                guard !(NSApp.keyWindow?.firstResponder is NSText) else { return }
                isSearchFocused = false
                await Task.yield()
                isSearchFocused = true
            }
        }
    }

    private func leaveSearch(selectingFirstSong: Bool = false) {
        isSearchFocused = false
        PageKeyboard.giveBack(to: appState, selectingFirstSong: selectingFirstSong)
    }

    /// Center-scoped search bar so macOS never floats a toolbar search pill over Inspector or Customisation Studio.
    private var librarySearchBar: some View {
        let palette = resolvedPalette
        let literalAlbumSearch = isLiteralAlbumSearchPath
        let placeholder = literalAlbumSearch ? String(localized: "Search albums or artists…") : String(localized: "Search library…")
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isSearchFocused ? palette.accentText : palette.secondaryInk)
                    .accessibilityHidden(true)

                TextField(placeholder, text: $appState.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(palette.ink)
                    .focused($isSearchFocused)
                    .writingToolsDisabledIfAvailable()
                    .onAppear {
                        if focusSearchWhenShown { focusSearch() }
                    }
                    .onSubmit { leaveSearch(selectingFirstSong: true) }
                    .onKeyPressIfAvailable(.downArrow) {
                        leaveSearch(selectingFirstSong: true)
                        return .handled
                    }
                    .onExitCommand {
                        if hasQuery {
                            appState.searchQuery = ""
                        }
                        leaveSearch()
                    }

                if hasQuery {
                    Button {
                        appState.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("Clear Search")
                    .accessibilityLabel("Clear search")
                }

                if !literalAlbumSearch {
                    Menu {
                        Section("Operators") {
                            ForEach(SearchScopeToken.builtIns) { item in
                                Button("\(item.label)  \(item.description)") {
                                    appState.searchQuery = searchCompletionText(for: item.token)
                                    isSearchFocused = true
                                }
                            }
                        }
                        if !appState.virtualTags.isEmpty {
                            Section("Virtual Tags") {
                                ForEach(appState.virtualTags) { vtag in
                                    Button("virtual:\(vtag.key):  \(vtag.displayName)") {
                                        appState.searchQuery = searchCompletionText(for: "virtual:\(vtag.key):")
                                        isSearchFocused = true
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    }
                    .menuStyle(.button).buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Search Operators")
                    .accessibilityLabel("Insert search operator")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isSearchFocused ? palette.selectionBorder : palette.hairline, lineWidth: isSearchFocused ? 1.5 : 0.75)
            )
            .frame(maxWidth: 420)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.background)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased))
        }
    }

    private var libraryFrame: some View {
        let palette = resolvedPalette
        let transportPlacement = appState.studioWorkspace.transportPlacement
        return VStack(spacing: 0) {
            TransportChromeLayout(transportAtTop: transportPlacement == .top) {
                TransportBarView(placement: transportPlacement)
                    .studioHighlight(.player, appState, palette)
                    .zIndex(1)

                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        navigationWorkspace
                            .disabled(appState.showsMusicWorkspace)
                            .accessibilityHidden(appState.showsMusicWorkspace)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay {
                                if appState.showsMusicWorkspace {
                                    MusicWorkspaceView(workspace: appState.musicWorkspace)
                                }
                            }
                        studioDock
                    }
                    if appState.studioDraft != nil { StudioPassPreviewBar() }
                }
            }
            if appState.studioWorkspace.showStatusBar {
                StatusBarView()
                    .studioHighlight(.statusBar, appState, palette)
            }
        }
        .background(GeometryReader { geo in
            Color.clear.onChange(of: geo.size.width, initial: true) { _, value in
                width = value
                if appState.studioPresented && lockedStudioDocked == nil && value > 0 {
                    lockedStudioDocked = canDock
                }
            }
        })
        .onChange(of: appState.studioPresented, initial: true) { _, presented in
            if presented {
                lockedStudioDocked = width > 0 ? canDock : nil
            } else {
                lockedStudioDocked = nil
            }
        }
        .overlay(alignment: .topTrailing) {
            Color.clear.frame(width: 1, height: 1)
                .popover(isPresented: Binding(get: { appState.studioPresented && !isStudioDocked && width > 0 },
                                               set: { if !isStudioDocked { appState.studioPresented = $0 } })) {
                    CustomisationStudioView(initialScrollAnchor: appState.studioInitialScrollAnchor)
                        .frame(width: 312, height: 480)
                        .skThemedPresentation(appState: appState)
                }
        }
        .overlay {
            // Keyboard-first Command Palette overlay (⌘K)
            Group {
                if appState.isCommandPalettePresented {
                    CommandPaletteView()
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: appState.isCommandPalettePresented)
        }
        .overlay(alignment: .bottom) {
            messages(palette)
            .padding(.bottom, bottomDockHeight + 12)
            .modifier(AboveRunningWork(work: appState.musicRoot.runningWork))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: appState.toast?.id)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: appState.lastBookmarkConfirmation?.id)
        }
    }

    /// What the app says for a few seconds: over the library, and over the theater, which covers the library.
    private func messages(_ palette: SKTokens.Palette) -> some View {
        VStack(spacing: 8) {
            if let bm = appState.lastBookmarkConfirmation {
                BookmarkConfirmationBanner(bookmark: bm)
                    .environmentObject(appState)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // Quiet native status toast anchored above the transport bar (P1-8: Inbox hosts its own toast above its rule bar)
            if let toast = appState.toast, appState.destination != .inbox || appState.theaterPresented {
                HStack(spacing: 8) {
                    Image(systemName: toast.isError ? "exclamationmark.triangle" : "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(toast.isError ? palette.criticalTextColor : palette.secondaryInk)
                        .accessibilityHidden(true)
                    Text(toast.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let detail = toast.detail, !detail.isEmpty {
                        // Many of these say what to do next, and in French or German they take two lines.
                        Text("· \(detail)")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(3)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let actionTitle = toast.actionTitle {
                        Button(actionTitle) {
                            appState.triggerToastAction()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: 480)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                        .stroke(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased))
                )
                .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2)
                .allowsHitTesting(toast.actionTitle != nil)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    toast.detail.flatMap { $0.isEmpty ? nil : "\(toast.title). \($0)" } ?? toast.title
                )
                .accessibilityAction(named: Text(toast.actionTitle ?? String(localized: "Dismiss"))) {
                    if toast.actionTitle != nil {
                        appState.triggerToastAction()
                    } else {
                        appState.toast = nil
                    }
                }
            }
        }
    }

    private var themedLibrary: some View {
        let palette = resolvedPalette
        return libraryFrame
        .disabled(appState.theaterPresented)
        .accessibilityHidden(appState.theaterPresented)
        .overlay {
            if appState.theaterPresented {
                // Above its controls, and higher while the bar of a look that is tried out is there too.
                TheaterModeView().overlay(alignment: .bottom) {
                    messages(palette)
                        .padding(.bottom, appState.studioDraft == nil ? 94 : 136)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: appState.toast?.id)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: appState.lastBookmarkConfirmation?.id)
                }
            }
        }
        .environment(\.skPalette, palette)
        .environment(\.skArtworkContext, SonoKeepArtworkContext(cache: appState.artworkCache, database: appState.database))
        .environment(\.skArtworkRevision, appState.artworkCacheRevision)
        .environment(\.musicEntry) { surface in
            appState.openMusic(surface, track: appState.currentTrack)
        }
        .environment(\.skTextSize, appState.studioText)
        .environment(\.skRowDensity, appState.studioDensity)
        .foregroundStyle(palette.ink)
        .fontDesign(palette.fontDesign)
        .environment(\.colorScheme, palette.preferredColorScheme ?? scheme)
        .preferredColorScheme(palette.preferredColorScheme)
        .task(id: scenePhase) { await StudioPassManager.shared.reconcile() }
        .onReceive(StudioPassManager.shared.$owned) { appState.hasStudioPassEntitlement = $0 }
        .onChange(of: appState.studioSidebar, initial: true) { _, visible in
            let target: NavigationSplitViewVisibility = visible && !appState.isInNowPlaying ? .all : .detailOnly
            if columnVisibility != target {
                isSyncingColumnVisibility = true
                columnVisibility = target
                DispatchQueue.main.async { isSyncingColumnVisibility = false }
            }
        }
        .onChange(of: columnVisibility) { _, nextVisibility in
            guard !isSyncingColumnVisibility, !appState.isInNowPlaying else { return }
            let isSidebarVisible = (nextVisibility != .detailOnly)
            if appState.studioSidebar != isSidebarVisible {
                appState.editDetails { $0.sidebar = isSidebarVisible }
            }
        }
        .tint(palette.accentText)
    }

    private var searchableLibrary: some View {
        themedLibrary
    }

    private func installWorkspace() {
        appState.undoManager = undoManager
        syncScheme(appState.studioAppearance.scheme)
        appState.applyMacAppIcon(appState.studioAppearance.appIcon)
        if appState.isInNowPlaying && columnVisibility != .detailOnly {
            isSyncingColumnVisibility = true
            columnVisibility = .detailOnly
            DispatchQueue.main.async { isSyncingColumnVisibility = false }
        }
    }

    private func syncScheme(_ mode: StudioColorSchemePreference) {
        let colorScheme: ColorScheme?
        switch mode {
        case .light: colorScheme = .light
        case .dark: colorScheme = .dark
        case .automatic: colorScheme = nil
        }
        SKTokens.syncAppAppearance(for: colorScheme)
    }

    private var activeLibrary: some View {
        searchableLibrary
        .onAppear(perform: installWorkspace)
        .onChange(of: appState.studioAppearance.scheme, initial: true) { _, mode in syncScheme(mode) }
        .onChange(of: appState.studioAppearance.appIcon, initial: true) { _, icon in
            appState.applyMacAppIcon(icon)
        }
        .onChange(of: undoManager) { _, newManager in
            appState.undoManager = newManager
        }
        .onChange(of: appState.isInNowPlaying) { _, inNowPlaying in
            let nextVisibility: NavigationSplitViewVisibility = inNowPlaying || !appState.studioSidebar ? .detailOnly : .all
            guard columnVisibility != nextVisibility else { return }
            isSyncingColumnVisibility = true
            if reduceMotion {
                columnVisibility = nextVisibility
            } else {
                withAnimation(SKTokens.standardAnimation(reduceMotion: reduceMotion)) {
                    columnVisibility = nextVisibility
                }
            }
            DispatchQueue.main.async { isSyncingColumnVisibility = false }
        }
        .frame(minWidth: 900, minHeight: 580)
    }

    private var filteredLibrary: some View {
        activeLibrary
        .onChange(of: appState.studioPagesAlbums) { _, active in
            if !active { appState.recomputeDisplayedTracks() }
        }
        .onChange(of: appState.studioFilters) { _, _ in
            if appState.hasActiveTrackFilters || hasActiveColumnFilters { appState.recomputeDisplayedTracks() }
        }
        .onChange(of: appState.studioWorkspace.browserFacetKeys) { _, keys in
            let extras = appState.extraFacetSelections.filter { keys.contains($0.key) }
            if extras != appState.extraFacetSelections { appState.extraFacetSelections = extras }
            let standard = appState.columnBrowserSelections.filter { keys.contains($0.key.rawValue) }
            if standard != appState.columnBrowserSelections { appState.columnBrowserSelections = standard }
        }
    }

    public var body: some View {
        filteredLibrary
        .modifier(LibraryRecoveryAlert(appState: appState))
        .onExitCommand {
            if appState.isCommandPalettePresented {
                appState.isCommandPalettePresented = false
            } else if appState.theaterPresented {
                appState.theaterPresented = false
            } else if appState.showsMusicWorkspace {
                appState.musicWorkspace.returnToOrigin()
            } else if appState.isInNowPlaying {
                appState.exitNowPlaying()
            } else if hasQuery || appState.focusFilter.isActive || hasActiveColumnFilters || !appState.metadataPivotFilters.isEmpty {
                if hasQuery { appState.searchQuery = "" }
                if appState.focusFilter.isActive { appState.clearFocusFilter() }
                if hasActiveColumnFilters { appState.clearColumnBrowserSelections() }
                if !appState.metadataPivotFilters.isEmpty { appState.clearAllMetadataPivotFilters() }
            } else if appState.showFocusBar {
                appState.showFocusBar = false
            }
        }
        .sheet(isPresented: $appState.showsListeningFlight, onDismiss: {
            if addAfterFlight && appState.activeSheet == nil { appState.activeSheet = .addSource }
            addAfterFlight = false
        }) {
            VStack {
                ScrollView {
                    ListeningFlightView(model: appState.listeningFlight, add: {
                        addAfterFlight = true
                        appState.showsListeningFlight = false
                    }, kept: { appState.showsListeningFlight = false })
                }
                Button(musicText("done", "Done")) { appState.showsListeningFlight = false }
                    .keyboardShortcut(.cancelAction)
            }.padding(24).frame(width: 450, height: 600)
        }
        .sheet(item: $appState.activeSheet, onDismiss: {
            appState.handleSheetDismissed()
        }) { sheet in
            sheetContent(for: sheet)
                .skThemedPresentation(appState: appState)
        }
        .sheet(item: $appState.pendingFirstTagEditPrompt, onDismiss: {
            appState.handleSheetDismissed()
        }) { prompt in
            FirstTagEditPolicyPromptSheet(prompt: prompt)
                .skThemedPresentation(appState: appState)
        }
        .sheet(item: $appState.activeCoverPreview, onDismiss: {
            appState.activeCoverPreviewOnApplied = nil
            appState.handleSheetDismissed()
        }) { model in
            CoverMatchPreviewSheet(model: model) {
                appState.activeCoverPreviewOnApplied?()
            }
            .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $showSearchSyntaxSheet) {
            SearchSyntaxCheatSheetView()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $appState.isColumnConfigSheetPresented) {
            ColumnConfigSheet()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $appState.isManageLayoutsSheetPresented) {
            ManageLayoutsSheet()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $appState.isSidebarCustomizationSheetPresented) {
            SidebarCustomizationSheet()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $appState.showLibraryManagerSheet) {
            LibraryManagerSheetView()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $appState.isDiscogsImportSheetPresented) {
            DiscogsImportSheet()
                .skThemedPresentation(appState: appState)
        }
        .sheet(isPresented: $appState.isPressingForensicsPresented) {
            PressingForensicsView()
                .skThemedPresentation(appState: appState)
        }
        .task(id: FilterMenusKey(appState)) {
            guard isFilterBarVisible && destinationSupportsFilterBar else { return }
            // A scan reports new songs again and again.
            if !availableGenres.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let snapshot = appState.allTracks
            if snapshot.isEmpty && appState.libraryStats.totalTracks > 0 {
                let db = appState.database
                let raw = (try? await db.fetchDistinctBrowserFacets(fields: [.decade, .genre], sourceID: nil)) ?? []
                guard !Task.isCancelled else { return }
                let decadeStrings = raw.indices.contains(0) ? raw[0] : []
                let genreStrings = raw.indices.contains(1) ? raw[1] : []
                let decades = decadeStrings
                    .compactMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "sS "))) }
                    .filter { $0 > 1000 }
                    .sorted(by: >)
                // The Column Browser has a row for songs without a genre. This menu has none, in a small library either.
                let genres = genreStrings.filter { $0 != "(No Genre)" }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                availableDecades = decades
                availableGenres = genres
                return
            }
            let computed = await Task.detached(priority: .utility) { () -> ([Int], [String]) in
                var decadeSet = Set<Int>()
                var genreSet = Set<String>()
                for (idx, track) in snapshot.enumerated() {
                    if (idx & 4095) == 0 && Task.isCancelled { return ([], []) }
                    if let year = track.year, year > 1000 {
                        decadeSet.insert((year / 10) * 10)
                    }
                    for genre in track.genres where !genre.isEmpty {
                        genreSet.insert(genre)
                    }
                }
                let decades = decadeSet.sorted(by: >)
                let genres = genreSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                return (decades, genres)
            }.value
            guard !Task.isCancelled else { return }
            availableDecades = computed.0
            availableGenres = computed.1
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("audio.sonokeep.focusSearch"))) { note in
            if let stateID = note.userInfo?["stateID"] as? ObjectIdentifier,
               stateID != ObjectIdentifier(appState) {
                return
            }
            guard !appState.shouldShowEmptyLibrary else { return }
            if appState.theaterPresented { appState.theaterPresented = false }
            // All its pages: going back by one would leave the library covered.
            if appState.showsMusicWorkspace { appState.musicWorkspace.close() }
            let isFieldShown = shouldShowLibrarySearchBar
            if appState.isInNowPlaying {
                appState.exitNowPlaying()
            }
            if !destinationSupportsLibrarySearch {
                appState.destination = .allTracks
            }
            if isFieldShown { focusSearch() } else { focusSearchWhenShown = true }
        }
        .onChange(of: appState.isCommandPalettePresented) { _, isOpen in
            if !isOpen { PageKeyboard.giveBack(to: appState) }
            // It opens over the library and would be hidden behind the theater, as the search field would.
            if isOpen, appState.theaterPresented { appState.theaterPresented = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("audio.sonokeep.showSearchSyntax"))) { note in
            if let stateID = note.userInfo?["stateID"] as? ObjectIdentifier,
               stateID != ObjectIdentifier(appState) {
                return
            }
            showSearchSyntaxSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("audio.sonokeep.revealCurrentTrack"))) { note in
            handleRevealCurrentTrack(note)
        }
    }

    private func handleRevealCurrentTrack(_ note: Notification) {
        if let stateID = note.userInfo?["stateID"] as? ObjectIdentifier,
           stateID != ObjectIdentifier(appState) {
            return
        }
        let targetID = (note.userInfo?["trackID"] as? UUID) ?? (note.object as? UUID) ?? appState.currentTrack?.id
        guard let trackID = targetID else { return }

        if appState.theaterPresented {
            appState.theaterPresented = false
        }
        if appState.showsMusicWorkspace {
            appState.musicWorkspace.close()
        }
        if appState.isInNowPlaying {
            appState.exitNowPlaying()
        }

        let isTableDestination: Bool
        switch appState.destination {
        case .allTracks, .recentlyAdded, .manualPlaylist, .smartPlaylist, .source:
            isTableDestination = true
        default:
            isTableDestination = false
        }
        let trackAlreadyVisibleInTable = isTableDestination
            && appState.studioCenterMode == .tracks
            && !appState.isVirtualizedLibraryMode
            && appState.displayedTracks.contains(where: { $0.id == trackID })

        if !trackAlreadyVisibleInTable {
            let hasColumnFilter = appState.studioFilters && hasActiveColumnFilters
            let hasPivotFilters = !appState.metadataPivotFilters.isEmpty
            let hasFilters = !appState.searchQuery.isEmpty || appState.focusFilter.isActive || hasColumnFilter || hasPivotFilters
            if hasFilters {
                if !appState.searchQuery.isEmpty { appState.searchQuery = "" }
                if appState.focusFilter.isActive { appState.clearFocusFilter() }
                if hasColumnFilter { appState.clearColumnBrowserSelections() }
                if hasPivotFilters { appState.clearAllMetadataPivotFilters() }
            }
            if appState.destination != .allTracks {
                appState.navigate(to: .allTracks)
            }
            if appState.studioCenterMode != .tracks {
                appState.setStudioCenterViewMode(.tracks)
            }
        }
        appState.selectedTrackIDs = [trackID]
        pendingRevealTrackID = trackID
    }

    // MARK: - Title, Subtitle & Search Suggestions

    private var resolvedDestinationTitle: String {
        switch appState.destination {
        case .manualPlaylist(let id):
            return appState.manualPlaylists.first(where: { $0.id == id })?.name ?? String(localized: "Playlist")
        case .smartPlaylist(let id):
            return appState.smartPlaylists.first(where: { $0.id == id })?.name ?? String(localized: "Smart Playlist")
        case .source(let id):
            return appState.sources.first(where: { $0.id == id })?.name ?? String(localized: "Source")
        case .device(let id):
            return appState.pairedDevices.first(where: { $0.id == id })?.name ?? String(localized: "Devices")
        default:
            return appState.destination.title
        }
    }

    private var showsSubtitle: Bool {
        !(appState.studioWorkspace.showStatusBar && appState.destination != .inbox)
    }

    private var navigationSubtitleText: String {
        // A scan and other long work show themselves at the bottom of the page, so the counts stay readable here.
        // When the optional footer Status Bar is enabled, avoid duplicating track/album counts in the toolbar subtitle.
        if !showsSubtitle {
            return ""
        }
        guard appState.libraryStats.totalTracks > 0 else {
            return ""
        }
        let baseSummary: String
        switch appState.destination {
        case .albums:
            let albumCount = appState.libraryStats.totalAlbums > 0
                ? appState.libraryStats.totalAlbums
                : appState.albums.count
            let countLabel = countText(albumCount, "album")
            baseSummary = composeSubtitleParts(
                countLabel: countLabel, seconds: appState.libraryStats.totalDurationSeconds, bytes: appState.libraryStats.totalBytes
            )
        case .inbox:
            let waiting = appState.inboxAlbumCount
            return waiting == 0
                ? String(localized: "Inbox clear")
                : String(localized: "\(countText(waiting, "album")) waiting")
        default:
            baseSummary = statusSummaryText
        }

        let selectedCount = appState.selectedTrackIDs.count
        if selectedCount > 0 && destinationListsSongs {
            let length = selectedTotals.count == selectedCount ? Self.compactDuration(selectedTotals.seconds) : nil
            return Self.selectionText(count: selectedCount, length: length, page: baseSummary)
        }
        return baseSummary
    }

    static func selectionText(count: Int, length: String?, page: String) -> String {
        guard let length else { return String(localized: "\(count) selected · \(page)") }
        return String(localized: "\(count) selected (\(length)) · \(page)")
    }

    /// Songs can only be selected where there are some. Elsewhere "3 selected" speaks of a page that is not there.
    private var destinationListsSongs: Bool {
        switch appState.destination {
        case .home, .albums, .insights, .devices, .device, .eqAndDSP, .radio, .playQueue, .importExport, .theater: return false
        default: return true
        }
    }

    private var showsPartOfLibrary: Bool {
        appState.effectiveDisplayedTrackCount != appState.libraryStats.totalTracks && appState.libraryStats.totalTracks > 0
    }

    private func composeSubtitleParts(countLabel: String, seconds: Double, bytes: Int64) -> String {
        [countLabel, Self.compactDuration(seconds), bytes > 0 ? fileSizeText(bytes) : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var statusSummaryText: String {
        let library = appState.libraryStats
        guard showsPartOfLibrary else {
            return composeSubtitleParts(countLabel: countText(library.totalTracks, "track"), seconds: library.totalDurationSeconds, bytes: library.totalBytes)
        }
        let count = appState.effectiveDisplayedTrackCount
        // A playlist without a search is complete: "24 tracks", not "24 of 318 tracks".
        let all = appState.destination.listsWholeLibrary ? library.totalTracks : max(count, appState.currentDestinationUnfilteredCount)
        let label = count == all ? countText(count, "track") : String(localized: "\(count) of \(all) tracks")
        let totals = shownTotals.count == count ? shownTotals : AppState.ShownTotals()
        return composeSubtitleParts(countLabel: label, seconds: totals.seconds, bytes: totals.bytes)
    }

    static func compactDuration(_ seconds: Double) -> String? {
        guard seconds > 0 else { return nil }
        let total = Int(clamped: seconds.rounded())
        if total < 60 { return String(localized: "<1 min") }
        return total >= 3600 ? shortTimeText(seconds.rounded()) : String(localized: "\(total / 60) min")
    }

    private var shouldShowOperatorSuggestions: Bool {
        appState.searchQuery.isEmpty || appState.searchQuery.hasSuffix(" ")
    }

    private func searchCompletionText(for token: String) -> String {
        if appState.searchQuery.isEmpty {
            return token
        }
        if appState.searchQuery.last?.isWhitespace == true {
            return appState.searchQuery + token
        }
        return appState.searchQuery + " " + token
    }

    // MARK: - Native macOS Style Workspace Tab Bar (Safari / Finder Equal-Width Strip)

    private var workspaceTabBar: some View {
        let shouldScrollTabs = appState.tabs.count > 5
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if shouldScrollTabs {
                    ScrollViewReader { strip in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                workspaceTabItems(minWidth: 110)
                            }
                        }
                        // A new tab stands at the end, where a small window does not reach.
                        .onChange(of: appState.activeTabID, initial: true) { _, id in strip.scrollTo(id) }
                    }
                } else {
                    workspaceTabItems(minWidth: nil)
                }

                Divider()
                    .frame(height: 16)

                Button {
                    appState.openNewTab()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(resolvedPalette.secondaryInk)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Tab (⌘T)")
                .accessibilityLabel("New Workspace Tab")
            }
            .frame(height: 28)
            .background(resolvedPalette.background)

            Rectangle()
                .fill(resolvedPalette.hairline)
                .frame(height: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased))
        }
    }

    @ViewBuilder
    private func workspaceTabItems(minWidth: CGFloat?) -> some View {
        ForEach(Array(appState.tabs.enumerated()), id: \.element.id) { index, tab in
            let isActive = (tab.id == appState.activeTabID)
            let nextIsActive = (index + 1 < appState.tabs.count)
                && (appState.tabs[index + 1].id == appState.activeTabID)

            WorkspaceTabItemView(
                title: tab.title,
                isActive: isActive,
                canClose: appState.tabs.count > 1,
                showTrailingSeparator: !isActive && !nextIsActive && index < appState.tabs.count - 1,
                onSelect: { appState.selectTab(id: tab.id) },
                onClose: { appState.closeTab(id: tab.id) },
                onCloseOthers: { closeOtherTabs(keeping: tab.id) },
                onDuplicate: { duplicateTab(tab) }
            )
            .frame(minWidth: minWidth)
        }
    }

    private func closeOtherTabs(keeping id: UUID) {
        let others = appState.tabs.map(\.id).filter { $0 != id }
        appState.selectTab(id: id)
        for otherID in others {
            appState.closeTab(id: otherID)
        }
    }

    private func duplicateTab(_ tab: WorkspaceTab) {
        appState.openNewTab(
            destination: tab.destination,
            focusFilter: tab.focusFilter
        )
        if !tab.searchQuery.isEmpty {
            appState.searchQuery = tab.searchQuery
        }
        if !tab.columnBrowserSelections.isEmpty {
            appState.columnBrowserSelections = tab.columnBrowserSelections
        }
        if !tab.metadataPivotFilters.isEmpty {
            appState.metadataPivotFilters = tab.metadataPivotFilters
        }
        if !tab.extraFacetSelections.isEmpty {
            appState.extraFacetSelections = tab.extraFacetSelections
        }
    }

    // MARK: - Main Content Area

    @ViewBuilder
    private var mainContentArea: some View {
        let needsHydrationLoading = appState.pageNeedsEverySong && appState.allTracks.isEmpty
            && appState.libraryStats.totalTracks > 0

        if appState.shouldShowEmptyLibrary && appState.destination.isLibraryOrBrowseDestination {
            if !appState.musicRoot.hasReadLibrary {
                ReadingMusicView(isOpening: true)
            } else if appState.isScanning {
                ReadingMusicView()
            } else {
                LibraryEmptyStateView()
            }
        } else if needsHydrationLoading {
            VStack(spacing: SKTokens.space12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Loading library (\(appState.libraryStats.totalTracks) tracks)…")
                    .font(SKTokens.bodyFont(appState.preferences.textSize))
                    .foregroundStyle(resolvedPalette.secondaryInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: appState.destination) {
                await appState.ensureAllTracksHydratedIfNeeded()
            }
            .shownAfterAMoment()
        } else {
            switch appState.destination {
            case .home:
                MacHomeView()
            case .allTracks, .recentlyAdded, .manualPlaylist, .smartPlaylist, .source:
                libraryCenter
            case .inbox:
                NewMusicInboxView(
                    onOpenSpectrogram: { track in
                        appState.openSpectrogram(for: track)
                    },
                    onInspectTracks: { tracks in
                        appState.selectedTrackIDs = Set(tracks.map(\.id))
                        appState.showInspector = true
                    }
                )
                .scrollsSideways(below: 620)
            case .albums:
                libraryCenter
            case .artists:
                ArtistsView()
            case .genres:
                GenresView()
            case .classical:
                ClassicalBrowserView()
                    .scrollsSideways(below: 612)
            case .folders:
                FolderTreeView()
            case .yearsAndDecades:
                YearsAndDecadesView()
            case .hiResAndFormats:
                FormatsAndHiResView()
            case .radio:
                SonicRadioView(
                    initialSeedTrack: appState.activeRadioSeedTrack,
                    onAnalyzeLibrary: {
                        appState.destination = .libraryHealth
                    }
                )
                // The mixer has two columns that need more.
                .scrollsSideways(below: appState.radioWorkspaceMode == .mixer ? 664 : 620)
            case .insights(let tab):
                InsightsContainerView(
                    initialTab: tab,
                    onOpenFocusFilter: { title, filter in
                        appState.openNewTab(destination: .allTracks, title: title, focusFilter: filter)
                    },
                    onReviewSuspectFiles: {
                        appState.openNewTab(destination: .allTracks, title: String(localized: "Suspect Files"))
                        appState.searchQuery = "integrity:suspect"
                    },
                    onOpenArtist: { artist in
                        appState.pendingArtistName = artist
                        appState.destination = .artists
                    }
                )
            case .devices:
                DevicesSyncHubView(
                    selectedDeviceID: appState.pairedDevices.first(where: { !$0.kind.isComingSoon })?.id,
                    pairedDevices: appState.pairedDevices,
                    onPairedDevicesChanged: { updated in
                        appState.updatePairedDevices(updated)
                    }
                )
                .scrollsSideways(below: 540)
            case .device(let deviceID):
                DevicesSyncHubView(
                    selectedDeviceID: deviceID,
                    pairedDevices: appState.pairedDevices,
                    onPairedDevicesChanged: { updated in
                        appState.updatePairedDevices(updated)
                    }
                )
                .scrollsSideways(below: 540)
            case .tagWorkbench:
                TagWorkbenchView()
                    .scrollsSideways(below: 640)
            case .libraryHealth:
                LibraryHealthView()
                    .scrollsSideways(below: 672)
            case .duplicateFinder:
                DuplicateQualityMatrixView(
                    onOpenSpectrogram: { track in
                        appState.openSpectrogram(for: track)
                    }
                )
                .scrollsSideways(below: 640)
            case .genreCleanup:
                GenreCleanupView()
                    .scrollsSideways(below: 644)
            case .virtualTags:
                VirtualTagsEditorView()
                    // Else a tag of the library before stays in the editor, and Save puts it into this one.
                    .id(appState.activeLibraryGeneration)
                    .scrollsSideways(below: 652)
            case .cueAndConverter:
                CueAndConverterView()
                    .id(appState.activeLibraryGeneration)
                    .scrollsSideways(below: 620)
            case .importExport:
                ImportExportView()
                    .scrollsSideways(below: 642)
            case .eqAndDSP:
                EQAndDSPView()
            case .playQueue:
                PlayQueueView()
            case .theater:
                if appState.canAccessTheater {
                    TheaterModeView(embedded: true)
                } else {
                    libraryCenter
                }
            }
        }
    }

    private var libraryCenter: some View {
        let w = appState.studioWorkspace
        let leftRailWidth: CGFloat = w.browserPresentation == .thumbnails
            ? max(180, CGFloat(w.thumbnailSize.points) + 124)
            : 174
        return HStack(spacing: 0) {
            if appState.studioFilters && w.browserPlacement == .left {
                ColumnBrowserView().frame(width: leftRailWidth).studioHighlight(.filters, appState, resolvedPalette)
                Divider()
            }
            VStack(spacing: 0) {
                if appState.studioFilters && w.browserPlacement == .top {
                    let topMin: CGFloat = w.browserPresentation == .thumbnails
                        ? (w.thumbnailSize == .large ? 124 : (w.thumbnailSize == .medium ? 108 : 92))
                        : 122
                    let topIdeal: CGFloat = w.browserPresentation == .thumbnails
                        ? (w.thumbnailSize == .large ? 132 : (w.thumbnailSize == .medium ? 116 : 100))
                        : 170
                    let topMax: CGFloat = w.browserPresentation == .thumbnails
                        ? (w.thumbnailSize == .large ? 142 : (w.thumbnailSize == .medium ? 126 : 110))
                        : 220
                    ColumnBrowserView().frame(minHeight: topMin, idealHeight: topIdeal, maxHeight: topMax)
                        .studioHighlight(.filters, appState, resolvedPalette)
                    Divider()
                }
                ZStack {
                    switch appState.studioCenterMode {
                    case .albums: AlbumGridView()
                    case .albumTracks: AlbumTracksHybridView()
                    case .tracks:
                        TrackTableView(pendingRevealTrackID: pendingRevealTrackID, onRevealCompleted: { pendingRevealTrackID = nil })
                        if appState.effectiveDisplayedTrackCount == 0 && appState.isListReady && !appState.isHydratingLargeLibrary {
                            emptyTrackTableOverlay
                        }
                    }
                }.studioHighlight(.center, appState, resolvedPalette)
            }
        }
    }

    @ViewBuilder
    private var emptyTrackTableOverlay: some View {
        Group {
            if hasQuery {
                SonoKeepUnavailableView.search(text: appState.searchQuery)
            } else if appState.focusFilter.isActive || hasActiveColumnFilters || !appState.metadataPivotFilters.isEmpty {
                SonoKeepUnavailableView(
                    String(localized: "No Matching Tracks"),
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("No tracks match the active filters.")
                ) {
                    Button("Clear Filters") {
                        if appState.focusFilter.isActive { appState.clearFocusFilter() }
                        if hasActiveColumnFilters { appState.clearColumnBrowserSelections() }
                        if !appState.metadataPivotFilters.isEmpty { appState.clearAllMetadataPivotFilters() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if case .manualPlaylist(let playlistID) = appState.destination {
                SonoKeepUnavailableView(
                    String(localized: "Empty Playlist"),
                    systemImage: "music.note.list",
                    description: Text("Drag tracks or audio files here, or right-click tracks to add them.")
                )
                .onDrop(of: DroppedSongs.songTypes + [.fileURL], isTargeted: nil) { providers in
                    handleEmptyPlaylistDrop(providers: providers, playlistID: playlistID)
                }
            } else if case .smartPlaylist(let spID) = appState.destination {
                SonoKeepUnavailableView(
                    String(localized: "No Matching Tracks"),
                    systemImage: "gearshape",
                    description: Text("No tracks in your library match this smart playlist’s rules.")
                ) {
                    if let sp = appState.smartPlaylists.first(where: { $0.id == spID }) {
                        Button("Edit Rules…") {
                            appState.activeSheet = .smartPlaylistEditor(sp)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } else if case .inbox = appState.destination {
                SonoKeepUnavailableView(
                    String(localized: "Inbox Is Empty"),
                    systemImage: "tray",
                    description: Text("Files added to your Inbox folder appear here for tagging before promotion.")
                )
            } else if appState.isReadingMusicFolders {
                ReadingMusicView()
            } else if case .source(let sourceID) = appState.destination,
                      let source = appState.sources.first(where: { $0.id == sourceID }) {
                LibraryEmptyStateView(folder: source)
            } else {
                SonoKeepUnavailableView(
                    String(localized: "No Tracks"),
                    systemImage: "music.note",
                    description: Text("Add a music folder or drop audio files here to get started.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(resolvedPalette.surface)
    }

    private func handleEmptyPlaylistDrop(providers: [NSItemProvider], playlistID: UUID) -> Bool {
        guard !providers.isEmpty else { return false }
        Task {
            let dropped = await DroppedSongs(providers, in: appState)
            if !dropped.songs.isEmpty { await appState.addTracks(dropped.songs, toManualPlaylist: playlistID) }
            if !dropped.files.isEmpty { await appState.importDroppedURLs(dropped.files, targetPlaylistID: playlistID) }
        }
        return true
    }

    private var inboxStagingBanner: some View {
        let isReadOnly = appState.preferences.tagWritePolicy == .neverModifyFiles
        let onlineMainSources = appState.sources.filter { !$0.isInbox && $0.isOnline }
        let resolvedSource = onlineMainSources.first(where: { $0.id == selectedPromoteSourceID }) ?? onlineMainSources.first
        let sourceBinding = Binding<UUID?>(
            get: { resolvedSource?.id },
            set: { selectedPromoteSourceID = $0 }
        )

        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "tray")
                    .font(.body)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Inbox Staging · \(countText(appState.displayedTracks.count, "track"))")
                        .font(.callout.weight(.semibold))
                    Text("Verify tags, artwork, and loudness before promoting into your main library.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if onlineMainSources.isEmpty {
                    Text("No online main library folder configured.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Add Music Folder…") {
                        appState.activeSheet = .addSource
                    }
                    .controlSize(.small)
                } else if let targetSource = resolvedSource {
                    Picker("Target", selection: sourceBinding) {
                        ForEach(onlineMainSources) { src in
                            Text(src.name).tag(Optional(src.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 190, alignment: .leading)
                    .controlSize(.small)

                    Button("Promote Selected to Main Library") {
                        let selected = appState.selectedTracks
                        Task {
                            _ = await appState.promoteInboxTracks(selected, to: targetSource)
                        }
                    }
                    .buttonStyle(StudioPrimaryButton())
                    .tint(resolvedPalette.buttonTint)
                    .controlSize(.small)
                    .disabled(appState.selectedTracks.isEmpty || isReadOnly)
                    .help(isReadOnly ? "Turn on Safe Tag Writing in Settings ▸ General." : "Move selected tracks into \(targetSource.name)")

                    Button("Promote All") {
                        let all = appState.displayedTracks
                        Task {
                            _ = await appState.promoteInboxTracks(all, to: targetSource)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.displayedTracks.isEmpty || isReadOnly)
                    .help(isReadOnly ? "Turn on Safe Tag Writing in Settings ▸ General." : "Move all Inbox tracks into \(targetSource.name)")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(resolvedPalette.surface)

            Rectangle()
                .fill(resolvedPalette.hairline)
                .frame(height: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased))
        }
    }

    @ViewBuilder
    private func sheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .onboarding:
            OnboardingSheetView()
        case .startingViewPicker:
            StartingViewPickerSheet()
        case .smartPlaylistEditor(let existing):
            SmartPlaylistEditorSheet(existing: existing)
        case .autoTagTracks(let ids):
            AutoTagWizardView(trackIDs: ids)
                .frame(minWidth: 820, minHeight: 560)
        case .newManualPlaylist:
            NewPlaylistPromptSheet(
                selectedCount: appState.selectedTrackIDs.count
            ) { name, includeSelection in
                Task {
                    await appState.createManualPlaylistFromSelection(
                        name: name,
                        includeSelection: includeSelection
                    )
                }
                appState.activeSheet = nil
            } onCancel: {
                appState.activeSheet = nil
            }
        case .newPlaylistFolder:
            NewItemPromptSheet(
                title: String(localized: "New Playlist Folder"),
                placeholder: String(localized: "Folder name"),
                confirmLabel: String(localized: "Create")
            ) { name in
                Task { await appState.createPlaylistFolder(name: name) }
                appState.activeSheet = nil
            } onCancel: {
                appState.activeSheet = nil
            }
        case .addSource:
            AddSourceSheet()
        case .saveLayout:
            NewItemPromptSheet(
                title: String(localized: "Save Current Layout"),
                placeholder: String(localized: "Layout name"),
                confirmLabel: String(localized: "Save")
            ) { name in
                Task { await appState.saveCurrentAsLayout(name: name) }
                appState.activeSheet = nil
            } onCancel: {
                appState.activeSheet = nil
            }
        case .reportBug:
            ReportBugSheetView(onExportDiagnostics: {
                DiagnosticsExporter.exportWithSavePanel(from: appState)
            })
        case .spectrogram(let track):
            SpectrogramSheetView(track: track)
        case .importWizard(let step, let source, let fileURL):
            ImportWizardSheet(
                initialStep: step,
                initialSource: source,
                initialFileURL: fileURL
            )
        case .yearInReviewExport(let report):
            YearInReviewExportSheet(report: report)
        }
    }
}

// MARK: - Now Playing Focus Mode & Lyrics Engine

public enum NowPlayingLyricsEngine {
    /// Parses standard `.lrc` synced lyrics into chronologically ordered lines,
    /// honoring multi-timestamp lines and `[offset:ms]` headers.
    public static func parseSyncedLRC(_ lrcText: String) -> [SyncedLyricLine] {
        LyricsManager.parseLRC(lrcText).lines
    }

    /// Computes the active lyric line index for the given playback timestamp using binary search.
    /// Returns `nil` when `lines` is empty or playback has not yet reached the first timestamp.
    public static func activeLineIndex(
        in lines: [SyncedLyricLine],
        at elapsedSeconds: Double
    ) -> Int? {
        guard !lines.isEmpty else { return nil }
        var lo = 0
        var hi = lines.count - 1
        var best: Int? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].timestampSeconds <= elapsedSeconds {
                best = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return best
    }
}

private struct FocusModeWorkspaceView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var showAudioDetailsPopover: Bool = false

    var body: some View {
        mainNowPlayingCanvas
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
    }

    // MARK: - Main Now Playing Canvas

    private var mainNowPlayingCanvas: some View {
        GeometryReader { geo in
            let isCompactHeight = geo.size.height < 540
            let artSize = min(
                380,
                max(
                    180,
                    min(geo.size.width - 96, geo.size.height - (isCompactHeight ? 248 : 284))
                )
            )
            let hairlineWidth = SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased)

            VStack(spacing: 0) {
                // Quiet top bar: Back on leading, Audio Details info button on trailing
                HStack(spacing: SKTokens.space12) {
                    Button {
                        appState.exitNowPlaying()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Back")
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                        }
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.horizontal, SKTokens.space8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .fill(palette.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                .stroke(palette.hairline, lineWidth: hairlineWidth)
                        )
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Return to previous view (Esc)")
                    .accessibilityLabel("Return to previous view")
                    Menu("Theater Mode") {
                        ForEach(StudioTheaterStage.allCases) { stage in
                            Button(stage.displayName) { appState.toggleTheater(stage) }
                        }
                    }.fixedSize()

                    Spacer()

                    if let track = appState.currentTrack {
                        Button {
                            showAudioDetailsPopover.toggle()
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(showAudioDetailsPopover ? palette.accentText : palette.secondaryInk)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Audio Details & Signal Path")
                        .accessibilityLabel("Audio details and signal path")
                        .popover(isPresented: $showAudioDetailsPopover, arrowEdge: .bottom) {
                            NowPlayingAudioDetailsPopover(
                                track: track,
                                onOpenSpectrogram: {
                                    showAudioDetailsPopover = false
                                    appState.openSpectrogram(for: track)
                                }
                            )
                            .environmentObject(appState)
                            .environment(\.skPalette, palette)
                            .environment(\.skTextSize, textSize)
                        }
                    }
                }
                .padding(.horizontal, SKTokens.space24)
                .padding(.top, SKTokens.space16)

                Spacer(minLength: SKTokens.space12)

                if appState.isRadioPlayingInMenuBar {
                    NowPlayingRadioView()
                } else if let track = appState.currentTrack {
                    VStack(spacing: isCompactHeight ? SKTokens.space16 : SKTokens.space24) {
                        CachedArtworkView(
                            hash: track.artworkHash,
                            fallbackPath: track.filePath,
                            size: artSize,
                            cornerRadius: 6
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(palette.hairline, lineWidth: hairlineWidth)
                        )
                        .shadow(color: Color.black.opacity(0.18), radius: 18, y: 8)
                        .overlay(alignment: .topTrailing) { ReverseSleeveButton(track: track) }

                        VStack(spacing: SKTokens.space8) {
                            VStack(spacing: SKTokens.space4) {
                                Text(track.displayTitle)
                                    .font(.system(size: max(20, textSize.bodyFontSize + 7), weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)

                                let subtitle = [track.artistDisplay, track.album]
                                    .filter { !$0.isEmpty }
                                    .joined(separator: " · ")
                                if !subtitle.isEmpty {
                                    Text(subtitle)
                                        .font(SKTokens.bodyFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }

                            // Love & Rating controls right below title/artist/album
                            HStack(spacing: SKTokens.space12) {
                                Button {
                                    let nextLoved = !track.isLoved
                                    Task { await appState.setTrackLoved(trackID: track.id, isLoved: nextLoved) }
                                } label: {
                                    Image(systemName: track.isLoved ? "heart.fill" : "heart")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(track.isLoved ? palette.accent : palette.secondaryInk)
                                        .frame(width: 24, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(track.isLoved ? "Unlove Track" : "Love Track")
                                .accessibilityLabel(track.isLoved ? "Loved track" : "Love track")
                                .accessibilityValue(track.isLoved ? "Loved" : "Not loved")

                                PlayerStarRatingControl(
                                    rating: track.rating,
                                    isSkippedInAutomation: track.isSkippedInAutomation,
                                    starSize: 12
                                ) { newRating in
                                    Task { await appState.setTrackRating(trackID: track.id, rating: newRating) }
                                }
                            }
                        }
                        .frame(maxWidth: min(460, max(280, geo.size.width - 80)))

                        // Restrained scrub slider + playback controls
                        VStack(spacing: SKTokens.space12) {
                            NowPlayingScrubBarView(
                                progress: appState.playbackProgress,
                                songID: track.id,
                                fallbackDurationSeconds: track.effectiveDurationSeconds
                            ) { targetSeconds in
                                appState.seek(to: targetSeconds)
                            }
                            .frame(maxWidth: min(440, max(260, geo.size.width - 96)))

                            HStack(spacing: SKTokens.space24) {
                                Button {
                                    Task { await appState.previousTrack() }
                                } label: {
                                    Image(systemName: "backward.fill")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                        .frame(width: 34, height: 30)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Previous Track")
                                .accessibilityLabel("Previous track")

                                Button {
                                    appState.togglePlayPause()
                                } label: {
                                    Group {
                                        if appState.playbackStatus == .loading {
                                            ProgressView()
                                                .controlSize(.small)
                                        } else {
                                            Image(systemName: appState.playbackStatus == .playing ? "pause.fill" : "play.fill")
                                                .font(.system(size: 24, weight: .semibold))
                                                .foregroundStyle(palette.ink)
                                        }
                                    }
                                    .frame(width: 42, height: 36)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(appState.playbackStatus == .playing ? "Pause" : "Play")
                                .accessibilityLabel(appState.playbackStatus == .playing ? "Pause" : "Play")

                                Button {
                                    Task { await appState.nextTrack() }
                                } label: {
                                    Image(systemName: "forward.fill")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                        .frame(width: 34, height: 30)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Next Track")
                                .accessibilityLabel("Next track")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, SKTokens.space24)
                } else {
                    VStack(spacing: SKTokens.space12) {
                        Image(systemName: "music.note")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(palette.tertiaryInk)
                        Text("No track playing.")
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                        Button("Return to Library") {
                            appState.exitNowPlaying()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity)
                }

                Spacer(minLength: SKTokens.space16)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// The station that is heard, instead of the song that was paused for it.
private struct NowPlayingRadioView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    var body: some View {
        let radio = appState.internetRadioPlayer
        let station = radio.activeStation?.name ?? String(localized: "Live Radio")
        VStack(spacing: SKTokens.space12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(palette.playerAccent)
                .accessibilityHidden(true)
            Text(radio.liveTitle.isEmpty ? station : radio.liveTitle)
                .font(.system(size: max(20, textSize.bodyFontSize + 7), weight: .semibold))
                .foregroundStyle(palette.ink)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(radio.liveArtist.isEmpty ? station : "\(radio.liveArtist) · \(station)")
                .font(SKTokens.bodyFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
            Button("Stop Internet Radio") { appState.stopInternetRadio() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SKTokens.space24)
    }
}

/// Isolated 5Hz scrub bar subview so playback ticks never re-render Now Playing artwork or chrome.
struct NowPlayingScrubBarView: View {
    @ObservedObject var progress: PlaybackProgressState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    var songID: UUID? = nil
    let fallbackDurationSeconds: Double
    let onSeek: (Double) -> Void
    var editingChanged: (Bool) -> Void = { _ in }

    @State private var isScrubbing: Bool = false
    @State private var scrubSeconds: Double = 0
    @State private var hasPendingScrubValue: Bool = false
    @State private var drag = SeekDrag()

    private var effectiveDuration: Double {
        let dur = progress.durationSeconds > 0 ? progress.durationSeconds : fallbackDurationSeconds
        return max(0, dur)
    }

    private var displayedElapsed: Double {
        isScrubbing ? scrubSeconds : min(progress.currentTimeSeconds, effectiveDuration)
    }

    private var displayedRemaining: Double {
        max(0, effectiveDuration - displayedElapsed)
    }

    var body: some View {
        let sliderMax = max(1.0, effectiveDuration)
        let sliderBinding = Binding<Double>(
            get: { min(max(0, displayedElapsed), sliderMax) },
            set: { newValue in
                scrubSeconds = newValue
                hasPendingScrubValue = true
                if !isScrubbing {
                    onSeek(newValue)
                }
            }
        )

        VStack(spacing: SKTokens.space4) {
            Slider(
                value: sliderBinding,
                in: 0...sliderMax,
                onEditingChanged: { editing in
                    editingChanged(editing)
                    if editing {
                        if !hasPendingScrubValue {
                            scrubSeconds = progress.currentTimeSeconds
                        }
                        isScrubbing = true
                        drag.move(in: songID)
                    } else {
                        isScrubbing = false
                        if hasPendingScrubValue {
                            if drag.isMeant(for: songID) { onSeek(scrubSeconds) }
                            hasPendingScrubValue = false
                        }
                        drag.end()
                    }
                }
            )
            .controlSize(.small)
            .tint(palette.accent)
            .disabled(effectiveDuration <= 0)
            .accessibilityLabel("Playback position")

            HStack {
                Text(SonoKeepFormatters.duration(displayedElapsed))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .monospacedDigit()
                Spacer()
                Text("-\(SonoKeepFormatters.duration(displayedRemaining))")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .monospacedDigit()
            }
        }
    }
}

/// Clean native popover behind the Now Playing info (`info.circle`) button.
private struct NowPlayingAudioDetailsPopover: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    let track: Track
    let onOpenSpectrogram: () -> Void

    var body: some View {
        let signalPath = appState.signalPath
        let spStyle = SignalQualityStyle.forBadge(signalPath.badge, accent: palette.accent)
        let modeSummary = "\(signalPath.isExclusiveMode ? String(localized: "Exclusive") : String(localized: "Shared")) · \(signalPath.isDoPActive ? "DoP" : "PCM") · \(signalPath.isResampling ? String(localized: "Resampled") : String(localized: "1:1 Native"))"

        VStack(alignment: .leading, spacing: SKTokens.space12) {
            Text("Audio Details")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            VStack(alignment: .leading, spacing: 6) {
                detailRow(label: String(localized: "Codec"), value: track.format.displayName)
                detailRow(
                    label: String(localized: "Sample Rate"),
                    value: SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: track.format.isDSD)
                )
                detailRow(
                    label: String(localized: "Bit Depth"),
                    value: track.storedBitDepth.map { "\($0)-bit" } ?? String(localized: "None (lossy)")
                )
                if track.bitrateKbps > 0 {
                    detailRow(label: String(localized: "Bitrate"), value: String(localized: "\(track.bitrateKbps) kbps"))
                }
                if let dr = track.dynamicRangeDR {
                    detailRow(label: String(localized: "Dynamic Range"), value: String(localized: "DR\(dr)"))
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: SKTokens.space4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(spStyle.dotColor)
                        .frame(width: 6, height: 6)
                    Text("Signal Path")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Text(spStyle.label)
                        .font(SKTokens.captionFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                }

                Text(modeSummary)
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)

                Text(appState.activeOutputDevice?.name ?? String(localized: "System Default"))
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
            }

            Divider()

            HStack(spacing: SKTokens.space8) {
                Text("Integrity")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                SKIntegrityLabel(
                    verdict: SpectralVerdict.resolved(from: track.spectralVerdict),
                    sampleRateHz: Double(track.sampleRate),
                    cutoffHz: track.effectiveCutoffHz
                )
            }

            Divider()

            Button {
                onOpenSpectrogram()
            } label: {
                Label("Open Spectrogram", systemImage: "waveform.path.ecg")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(SKTokens.space16)
        .frame(width: 296)
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            Spacer()
            Text(value)
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(palette.ink)
                .monospacedDigit()
        }
    }
}

private struct WorkspaceTabItemView: View {
    @Environment(\.skPalette) private var palette
    let title: String
    let isActive: Bool
    let canClose: Bool
    let showTrailingSeparator: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    let onDuplicate: () -> Void

    @State private var isHovered: Bool = false
    @State private var isCloseHovered: Bool = false

    var body: some View {
        ZStack {
            if isActive {
                palette.surface
            } else if isHovered {
                palette.ink.opacity(0.04)
            } else {
                Color.clear
            }

            HStack(spacing: 4) {
                if canClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(isCloseHovered ? palette.ink : palette.secondaryInk)
                            .frame(width: 16, height: 16)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(isCloseHovered ? palette.ink.opacity(0.12) : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(isHovered || isActive ? (isHovered ? 1.0 : 0.65) : 0.0)
                    .onHover { isCloseHovered = $0 }
                    .help("Close Tab (⌘W)")
                    .accessibilityLabel("Close tab \(title)")
                } else {
                    Color.clear.frame(width: 16, height: 16)
                }

                Spacer(minLength: 4)

                Text(title)
                    .font(.caption.weight(isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? palette.ink : palette.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                // Mirror spacer keeps title visually centered
                Color.clear.frame(width: 16, height: 16)
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if isActive {
                Rectangle()
                    .fill(palette.accent)
                    .frame(height: 1.5)
            }
        }
        .overlay(alignment: .leading) {
            if isActive {
                Rectangle().fill(palette.hairline).frame(width: 0.5)
            }
        }
        .overlay(alignment: .trailing) {
            if isActive || showTrailingSeparator {
                Rectangle()
                    .fill(palette.hairline)
                    .frame(width: 0.5)
                    .padding(.vertical, isActive ? 0 : 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Duplicate Tab", action: onDuplicate)
            Divider()
            Button("Close Tab", action: onClose)
                .disabled(!canClose)
            Button("Close Other Tabs", action: onCloseOthers)
                .disabled(!canClose)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) tab")
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Select Tab", onSelect)
        .accessibilityAction(named: "Close Tab") {
            if canClose { onClose() }
        }
    }
}

private struct NewPlaylistPromptSheet: View {
    let selectedCount: Int
    let onConfirm: (String, Bool) -> Void
    let onCancel: () -> Void
    @State private var text: String = ""
    @State private var includeSelectedTracks: Bool = false
    @State private var isConfirmed = false
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Playlist").font(.headline)
            TextField("Playlist name", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit { submit() }
            if selectedCount > 0 {
                Toggle(
                    "Include \(countText(selectedCount, "selected track"))",
                    isOn: $includeSelectedTracks
                )
                .font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Create") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            isFieldFocused = true
        }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A second Return can arrive while the sheet closes.
        guard !trimmed.isEmpty, !isConfirmed else { return }
        isConfirmed = true
        onConfirm(trimmed, includeSelectedTracks)
    }
}

private struct NewItemPromptSheet: View {
    let title: String
    let placeholder: String
    let confirmLabel: String
    let onConfirm: (String) -> Void
    let onCancel: () -> Void
    @State private var isConfirmed = false
    @State private var text: String = ""
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit { submit() }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            isFieldFocused = true
        }
    }

    private func submit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isConfirmed else { return }
        isConfirmed = true
        onConfirm(trimmed)
    }
}

private struct AddSourceSheet: View {
    @EnvironmentObject private var appState: AppState
    @State private var folderURL: URL?
    @State private var name: String = ""
    @State private var mode: SourceManagementMode = .nonDestructive
    @State private var excludePattern: String = "*/.Trashes/*, */._*"
    @State private var isInbox: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Music Folder")
                .font(.headline)
            HStack {
                Text(folderURL?.path ?? String(localized: "No folder selected"))
                    .font(.callout)
                    .foregroundStyle(folderURL == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Choose Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        // The name of the folder chosen before is no name somebody typed.
                        if name.isEmpty || name == folderURL?.lastPathComponent { name = url.lastPathComponent }
                        folderURL = url
                    }
                }
            }
            TextField("Source Display Name", text: $name)
                .textFieldStyle(.roundedBorder)
            Picker("Organization Mode", selection: $mode) {
                Text("Non-Destructive (keep files where they are)").tag(SourceManagementMode.nonDestructive)
                Text("Managed (organize by pattern)").tag(SourceManagementMode.managed)
            }
            TextField("Exclude Globs (comma-separated)", text: $excludePattern)
                .textFieldStyle(.roundedBorder)
            Toggle("Inbox / Staging Folder", isOn: $isInbox)
            HStack {
                Spacer()
                Button("Cancel") { appState.activeSheet = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Add & Scan") {
                    guard let url = folderURL else { return }
                    let excludes = excludePattern
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    let filter = SourceFilter(excludePatterns: excludes)
                    Task {
                        await appState.addSource(
                            url: url,
                            name: name.isEmpty ? url.lastPathComponent : name,
                            mode: mode,
                            filter: filter,
                            isInbox: isInbox
                        )
                    }
                    appState.activeSheet = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folderURL == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// Custom two-child layout that reorders the persistent `TransportBarView` between Top and Bottom
/// without unmounting or resetting its SwiftUI structural identity, playback waveform, focus, or popovers.
private struct TransportChromeLayout: Layout {
    let transportAtTop: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 1024
        let height = proposal.height ?? 720
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let transport = subviews[0]
        let workspace = subviews[1]
        let transportSize = transport.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let transportHeight = min(bounds.height, transportSize.height)
        let workspaceHeight = max(0, bounds.height - transportHeight)

        if transportAtTop {
            transport.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                proposal: ProposedViewSize(width: bounds.width, height: transportHeight)
            )
            workspace.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + transportHeight),
                proposal: ProposedViewSize(width: bounds.width, height: workspaceHeight)
            )
        } else {
            workspace.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                proposal: ProposedViewSize(width: bounds.width, height: workspaceHeight)
            )
            transport.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + workspaceHeight),
                proposal: ProposedViewSize(width: bounds.width, height: transportHeight)
            )
        }
    }
}

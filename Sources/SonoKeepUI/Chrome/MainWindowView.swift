import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepAudio
import SonoKeepIntegrations

public struct MainWindowView: View {
    public static let transportHeight: CGFloat = 60

    @EnvironmentObject private var appState: AppState
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var availableDecades: [Int] = []
    @State private var availableGenres: [String] = []
    @State private var selectedPromoteSourceID: UUID?
    @State private var pendingRevealTrackID: UUID? = nil

    @State private var showSaveLayoutPopover: Bool = false
    @State private var newLayoutName: String = ""
    @State private var showSearchSyntaxSheet: Bool = false
    @FocusState private var isSearchFocused: Bool

    private struct FocusFacetSignature: Equatable {
        let isFilterBarVisible: Bool
        let count: Int
        let firstID: UUID?
        let lastID: UUID?
    }

    private var hasQuery: Bool {
        !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasActiveColumnFilters: Bool {
        appState.columnBrowserSelections.values.contains { !$0.isEmpty }
    }

    private var isFilterBarVisible: Bool {
        appState.showFocusBar || appState.focusFilter.isActive || hasActiveColumnFilters
    }

    private var focusFacetSignature: FocusFacetSignature {
        FocusFacetSignature(
            isFilterBarVisible: isFilterBarVisible,
            count: appState.allTracks.count,
            firstID: appState.allTracks.first?.id,
            lastID: appState.allTracks.last?.id
        )
    }

    public init() {}

    private var resolvedPalette: SKTokens.Palette {
        SKTokens.palette(
            for: appState.preferences.themePreset,
            increaseContrast: colorSchemeContrast == .increased
        )
    }

    public var body: some View {
        let palette = resolvedPalette
        let textSize = appState.preferences.textSize

        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .padding(.bottom, Self.transportHeight)
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            VStack(spacing: 0) {
                Divider()
                if let dbErr = appState.databaseOpenError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text("Database failed to open. Running in temporary in-memory mode; changes will not be saved. (\(dbErr))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.10))
                    Divider()
                }
                if appState.tabs.count > 1 && appState.preferences.activeLayoutPreset != .focus {
                    workspaceTabBar
                }
                if isFilterBarVisible && appState.preferences.activeLayoutPreset != .focus {
                    FilterBar(
                        availableDecades: availableDecades,
                        availableGenres: availableGenres
                    )
                }
                if appState.preferences.activeLayoutPreset == .focus {
                    FocusModeWorkspaceView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    mainContentArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(palette.background)
            .padding(.bottom, Self.transportHeight)
            .frame(minWidth: 480)
            .navigationTitle(resolvedDestinationTitle)
            .navigationSubtitle(navigationSubtitleText)
            .hiddenWindowToolbarBackground()
        }
        .inspectorCompat(isPresented: $appState.showInspector, minWidth: 260, idealWidth: 300, maxWidth: 400) {
            InspectorDrawerView()
                .padding(.bottom, Self.transportHeight)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TransportBarView()
        }
        .overlay {
            // Keyboard-first Command Palette overlay (⌘K)
            if appState.isCommandPalettePresented {
                CommandPaletteView()
            }
        }
        .overlay(alignment: .bottom) {
            // Quiet native status toast anchored above the 60pt transport bar (P1-8: Inbox hosts its own toast above its rule bar)
            if let toast = appState.toast, appState.destination != .inbox {
                HStack(spacing: 8) {
                    Image(systemName: toast.isError ? "exclamationmark.triangle" : "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(toast.isError ? SKTokens.criticalColor : palette.secondaryInk)
                    Text(toast.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    if let detail = toast.detail, !detail.isEmpty {
                        Text("· \(detail)")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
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
                .background(.thickMaterial, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                        .stroke(palette.hairline, lineWidth: SKTokens.hairlineWidth(increaseContrast: colorSchemeContrast == .increased))
                )
                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 2)
                .padding(.bottom, Self.transportHeight + 12)
                .allowsHitTesting(toast.actionTitle != nil)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(toast.title)
                .accessibilityAction(named: Text(toast.actionTitle ?? "Dismiss")) {
                    if toast.actionTitle != nil {
                        appState.triggerToastAction()
                    } else {
                        appState.toast = nil
                    }
                }
            }
        }
        .environment(\.skPalette, palette)
        .environment(\.skTextSize, textSize)
        .preferredColorScheme(palette.preferredColorScheme)
        .tint(palette.preset == .studio ? nil : palette.accentText)
        .toolbar(id: "sonokeep-main") {
            MainToolbarContent(
                appState: appState,
                showSaveLayoutPopover: $showSaveLayoutPopover,
                newLayoutName: $newLayoutName,
                onCommitSaveLayout: commitSaveLayout
            )
        }
        .searchable(text: $appState.searchQuery, placement: .toolbar, prompt: "Search")
        .searchSuggestions {
            if shouldShowOperatorSuggestions {
                Section("Operators") {
                    ForEach(SearchScopeToken.builtIns) { item in
                        HStack {
                            Text(item.label)
                                .font(.callout.monospaced())
                            Spacer()
                            Text(item.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .searchCompletion(searchCompletionText(for: item.token))
                    }
                }
                if !appState.virtualTags.isEmpty {
                    Section("Virtual Tags") {
                        ForEach(appState.virtualTags) { vtag in
                            HStack {
                                Text("virtual:\(vtag.key):")
                                    .font(.callout.monospaced())
                                Spacer()
                                Text(vtag.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .searchCompletion(searchCompletionText(for: "virtual:\(vtag.key):"))
                        }
                    }
                }
            }
        }
        .searchFocusedIfAvailable($isSearchFocused)
        .writingToolsDisabledIfAvailable()
        .onAppear {
            appState.undoManager = undoManager
            if appState.preferences.activeLayoutPreset == .focus {
                columnVisibility = .detailOnly
            }
        }
        .onChange(of: undoManager) { _, newManager in
            appState.undoManager = newManager
        }
        .onChange(of: appState.preferences.activeLayoutPreset) { _, newPreset in
            let nextVisibility: NavigationSplitViewVisibility = (newPreset == .focus) ? .detailOnly : .all
            if reduceMotion {
                columnVisibility = nextVisibility
            } else {
                withAnimation(SKTokens.standardAnimation(reduceMotion: reduceMotion)) {
                    columnVisibility = nextVisibility
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: appState.isCommandPalettePresented)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: appState.toast?.id)
        .frame(minWidth: 900, minHeight: 580)
        .onChange(of: appState.showInspector) { _, _ in
            appState.persistActiveLayoutEdits()
        }
        .onExitCommand {
            if appState.isCommandPalettePresented {
                appState.isCommandPalettePresented = false
            } else if appState.preferences.activeLayoutPreset == .focus {
                appState.exitNowPlaying()
            } else if hasQuery || appState.focusFilter.isActive || hasActiveColumnFilters {
                if hasQuery { appState.searchQuery = "" }
                if appState.focusFilter.isActive { appState.clearFocusFilter() }
                if hasActiveColumnFilters { appState.clearColumnBrowserSelections() }
            } else if appState.showFocusBar {
                appState.showFocusBar = false
            }
        }
        .sheet(item: $appState.activeSheet, onDismiss: {
            appState.handleSheetDismissed()
        }) { sheet in
            sheetContent(for: sheet)
                .environmentObject(appState)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, textSize)
                .preferredColorScheme(palette.preferredColorScheme)
        }
        .sheet(item: $appState.pendingFirstTagEditPrompt, onDismiss: {
            appState.handleSheetDismissed()
        }) { prompt in
            FirstTagEditPolicyPromptSheet(prompt: prompt)
                .environmentObject(appState)
                .environment(\.skPalette, palette)
                .environment(\.skTextSize, textSize)
                .preferredColorScheme(palette.preferredColorScheme)
        }
        .sheet(item: $appState.activeCoverPreview, onDismiss: {
            appState.activeCoverPreviewOnApplied = nil
            appState.handleSheetDismissed()
        }) { model in
            CoverMatchPreviewSheet(model: model) {
                appState.activeCoverPreviewOnApplied?()
            }
            .environmentObject(appState)
            .environment(\.skPalette, palette)
            .environment(\.skTextSize, textSize)
            .preferredColorScheme(palette.preferredColorScheme)
        }
        .sheet(isPresented: $showSearchSyntaxSheet) {
            SearchSyntaxCheatSheetView()
        }
        .task(id: focusFacetSignature) {
            guard isFilterBarVisible else { return }
            let snapshot = appState.allTracks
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
            if #available(macOS 15.0, *) {
                isSearchFocused = true
            } else {
                MacOS14SearchFocusFallback.focusActiveWindowSearchField()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("audio.sonokeep.showSearchSyntax"))) { note in
            if let stateID = note.userInfo?["stateID"] as? ObjectIdentifier,
               stateID != ObjectIdentifier(appState) {
                return
            }
            showSearchSyntaxSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("audio.sonokeep.revealCurrentTrack"))) { note in
            if let stateID = note.userInfo?["stateID"] as? ObjectIdentifier,
               stateID != ObjectIdentifier(appState) {
                return
            }
            let targetID = (note.userInfo?["trackID"] as? UUID) ?? (note.object as? UUID) ?? appState.currentTrack?.id
            guard let trackID = targetID else { return }
            let isTableDestination: Bool
            switch appState.destination {
            case .allTracks, .inbox, .recentlyAdded, .manualPlaylist, .smartPlaylist, .source:
                isTableDestination = true
            default:
                isTableDestination = false
            }
            let isDisplayed = appState.displayedTracks.contains { $0.id == trackID }
            if !isTableDestination || !isDisplayed {
                if !isTableDestination {
                    appState.destination = .allTracks
                }
                if !appState.searchQuery.isEmpty {
                    appState.searchQuery = ""
                }
                if appState.focusFilter.isActive {
                    appState.clearFocusFilter()
                }
                if appState.columnBrowserSelections.values.contains(where: { !$0.isEmpty }) {
                    appState.clearColumnBrowserSelections()
                }
                if !appState.displayedTracks.contains(where: { $0.id == trackID }) && appState.destination != .allTracks {
                    appState.destination = .allTracks
                }
            }
            appState.selectedTrackIDs = [trackID]
            pendingRevealTrackID = trackID
        }
    }

    // MARK: - Title, Subtitle & Search Suggestions

    private var resolvedDestinationTitle: String {
        switch appState.destination {
        case .manualPlaylist(let id):
            return appState.manualPlaylists.first(where: { $0.id == id })?.name ?? "Playlist"
        case .smartPlaylist(let id):
            return appState.smartPlaylists.first(where: { $0.id == id })?.name ?? "Smart Playlist"
        case .source(let id):
            return appState.sources.first(where: { $0.id == id })?.name ?? "Source"
        case .device(let id):
            return appState.pairedDevices.first(where: { $0.id == id })?.name ?? "Devices"
        default:
            return appState.destination.title
        }
    }

    private var navigationSubtitleText: String {
        if appState.isScanning {
            return appState.scanStatusText.isEmpty ? "Scanning…" : appState.scanStatusText
        }
        guard appState.libraryStats.totalTracks > 0 else {
            return ""
        }
        let baseSummary: String
        switch appState.destination {
        case .albums:
            let albumCount = appState.albums.count
            let countLabel = "\(albumCount.formatted()) album\(albumCount == 1 ? "" : "s")"
            baseSummary = composeSubtitleParts(countLabel: countLabel)
        case .inbox:
            let waiting = appState.inboxAlbumCount
            return waiting == 0
                ? "Inbox clear"
                : "\(waiting) album\(waiting == 1 ? "" : "s") waiting"
        default:
            baseSummary = statusSummaryText
        }

        let selectedCount = appState.selectedTracks.count
        if selectedCount > 0 && appState.destination != .albums {
            return "\(selectedCount.formatted()) selected · \(baseSummary)"
        }
        return baseSummary
    }

    private func composeSubtitleParts(countLabel: String) -> String {
        var parts = [countLabel]
        if let duration = formatCompactTotalDuration(appState.libraryStats.totalDurationSeconds) {
            parts.append(duration)
        }
        if appState.libraryStats.totalBytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: appState.libraryStats.totalBytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    private var statusSummaryText: String {
        let count = appState.effectiveDisplayedTrackCount
        let totalCount = appState.libraryStats.totalTracks
        let countLabel: String
        if count != totalCount && totalCount > 0 {
            countLabel = "\(count.formatted()) of \(totalCount.formatted()) tracks"
        } else {
            countLabel = "\(totalCount.formatted()) track\(totalCount == 1 ? "" : "s")"
        }
        return composeSubtitleParts(countLabel: countLabel)
    }

    private func formatCompactTotalDuration(_ seconds: Double) -> String? {
        guard seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        if total < 60 { return "<1 min" }
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        let mins = (total % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins) min"
    }

    private var shouldShowOperatorSuggestions: Bool {
        appState.searchQuery.isEmpty || appState.searchQuery.hasSuffix(" ")
    }

    private func searchCompletionText(for token: String) -> String {
        if appState.searchQuery.isEmpty {
            return token
        }
        return appState.searchQuery + token
    }

    private func commitSaveLayout() {
        let name = newLayoutName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        showSaveLayoutPopover = false
        Task {
            await appState.saveCurrentAsLayout(name: name)
        }
    }

    // MARK: - Native macOS Style Workspace Tab Bar (Safari / Finder Equal-Width Strip)

    private var workspaceTabBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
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
                        onClose: { appState.closeTab(id: tab.id) }
                    )
                }

                Divider()
                    .frame(height: 16)

                Button {
                    appState.openNewTab()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Tab (⌘T)")
                .accessibilityLabel("New Workspace Tab")
            }
            .frame(height: 28)
            .background(Color.primary.opacity(0.035))

            Divider()
        }
    }

    // MARK: - Main Content Area

    @ViewBuilder
    private var mainContentArea: some View {
        let needsHydrationLoading: Bool = {
            guard appState.isVirtualizedLibraryMode,
                  appState.allTracks.isEmpty,
                  appState.libraryStats.totalTracks > 0,
                  !appState.supportsVirtualizedTableForCurrentDestination else {
                return false
            }
            if case .manualPlaylist = appState.destination { return false }
            if case .inbox = appState.destination { return false }
            return true
        }()

        if appState.shouldShowEmptyLibrary && !appState.isScanning && appState.destination.isLibraryOrBrowseDestination {
            LibraryEmptyStateView()
        } else if needsHydrationLoading {
            VStack(spacing: SKTokens.space12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Loading library (\(appState.libraryStats.totalTracks.formatted()) tracks)…")
                    .font(SKTokens.bodyFont(appState.preferences.textSize))
                    .foregroundStyle(resolvedPalette.secondaryInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: appState.destination) {
                await appState.ensureAllTracksHydratedIfNeeded()
            }
        } else {
            switch appState.destination {
            case .allTracks, .recentlyAdded, .manualPlaylist, .smartPlaylist, .source:
                VStack(spacing: 0) {
                    if appState.showColumnBrowser {
                        ColumnBrowserView()
                            .frame(minHeight: 140, idealHeight: 180, maxHeight: 240)
                        Divider()
                    }
                    ZStack {
                        TrackTableView(
                            pendingRevealTrackID: pendingRevealTrackID,
                            onRevealCompleted: { pendingRevealTrackID = nil }
                        )
                        if appState.effectiveDisplayedTrackCount == 0 && !appState.isScanning && !appState.isHydratingLargeLibrary {
                            emptyTrackTableOverlay
                        }
                    }
                }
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
            case .albums:
                if appState.preferences.activeLayoutPreset == .gallery {
                    HSplitView {
                        AlbumGridView()
                            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                        GalleryNowPlayingPanel()
                            .frame(minWidth: 260, idealWidth: 310, maxWidth: 380, maxHeight: .infinity)
                    }
                } else {
                    AlbumGridView()
                }
            case .artists:
                ArtistsView()
            case .genres:
                GenresView()
            case .classical:
                ClassicalBrowserView()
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
            case .insights(let tab):
                InsightsContainerView(
                    initialTab: tab,
                    onOpenFocusFilter: { title, filter in
                        appState.openNewTab(destination: .allTracks, title: title, focusFilter: filter)
                    },
                    onReviewSuspectFiles: {
                        appState.openNewTab(destination: .allTracks, title: "Suspect Files")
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
            case .device(let deviceID):
                DevicesSyncHubView(
                    selectedDeviceID: deviceID,
                    pairedDevices: appState.pairedDevices,
                    onPairedDevicesChanged: { updated in
                        appState.updatePairedDevices(updated)
                    }
                )
            case .tagWorkbench:
                TagWorkbenchView()
            case .libraryHealth:
                LibraryHealthView()
            case .duplicateFinder:
                DuplicateQualityMatrixView(
                    onOpenSpectrogram: { track in
                        appState.openSpectrogram(for: track)
                    }
                )
            case .genreCleanup:
                GenreCleanupView()
            case .virtualTags:
                VirtualTagsEditorView()
            case .cueAndConverter:
                CueAndConverterView()
            case .importExport:
                ImportExportView()
            case .eqAndDSP:
                EQAndDSPView()
            case .playQueue:
                PlayQueueView()
            }
        }
    }

    @ViewBuilder
    private var emptyTrackTableOverlay: some View {
        Group {
            if hasQuery {
                SonoKeepUnavailableView.search(text: appState.searchQuery)
            } else if appState.focusFilter.isActive || hasActiveColumnFilters {
                SonoKeepUnavailableView(
                    "No Matching Tracks",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("No tracks match the active filters.")
                ) {
                    Button("Clear Filters") {
                        if appState.focusFilter.isActive { appState.clearFocusFilter() }
                        if hasActiveColumnFilters { appState.clearColumnBrowserSelections() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if case .manualPlaylist(let playlistID) = appState.destination {
                SonoKeepUnavailableView(
                    "Empty Playlist",
                    systemImage: "music.note.list",
                    description: Text("Drag tracks or audio files here, or right-click tracks to add them.")
                )
                .onDrop(of: [.sonoKeepTrackID, .fileURL], isTargeted: nil) { providers in
                    handleEmptyPlaylistDrop(providers: providers, playlistID: playlistID)
                }
            } else if case .smartPlaylist(let spID) = appState.destination {
                SonoKeepUnavailableView(
                    "No Matching Tracks",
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
                    "Inbox Is Empty",
                    systemImage: "tray",
                    description: Text("Files added to your Inbox folder appear here for tagging before promotion.")
                )
            } else {
                SonoKeepUnavailableView(
                    "No Tracks",
                    systemImage: "music.note",
                    description: Text("Add a music folder or drop audio files here to get started.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func handleEmptyPlaylistDrop(providers: [NSItemProvider], playlistID: UUID) -> Bool {
        guard !providers.isEmpty else { return false }
        Task {
            var trackIDs: [UUID] = []
            var fileURLs: [URL] = []
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.sonoKeepTrackID.identifier) {
                    let str: String? = await withCheckedContinuation { cont in
                        provider.loadDataRepresentation(forTypeIdentifier: UTType.sonoKeepTrackID.identifier) { data, _ in
                            cont.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) })
                        }
                    }
                    if let raw = str?.trimmingCharacters(in: .whitespacesAndNewlines),
                       let uuid = UUID(uuidString: raw) {
                        trackIDs.append(uuid)
                        continue
                    }
                }
                if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                    let url: URL? = await withCheckedContinuation { cont in
                        provider.loadDataRepresentation(forTypeIdentifier: "public.file-url") { data, _ in
                            cont.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                        }
                    }
                    if let url { fileURLs.append(url) }
                }
            }
            if !trackIDs.isEmpty {
                await appState.addTracks(trackIDs, toManualPlaylist: playlistID)
            }
            if !fileURLs.isEmpty {
                await appState.importDroppedURLs(fileURLs, targetPlaylistID: playlistID)
            }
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
                    Text("Inbox Staging · \(appState.displayedTracks.count) track\(appState.displayedTracks.count == 1 ? "" : "s")")
                        .font(.callout.weight(.semibold))
                    Text("Verify tags, artwork, and loudness before promoting into your main library.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
                    .frame(maxWidth: 190)
                    .controlSize(.small)

                    Button("Promote Selected to Main Library") {
                        let selected = appState.selectedTracks
                        Task {
                            _ = await appState.promoteInboxTracks(selected, to: targetSource)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SKTokens.palette(for: appState.preferences.themePreset).accent)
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
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()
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
                title: "New Playlist Folder",
                placeholder: "Folder name",
                confirmLabel: "Create"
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
                title: "Save Current Layout",
                placeholder: "Layout name",
                confirmLabel: "Save"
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
            SpectrogramSheetView(track: track, onSeek: { seconds in
                appState.seek(to: seconds)
            })
        case .importWizard(let step, let source, let fileURL):
            ImportWizardSheet(
                initialStep: step,
                initialSource: source,
                initialFileURL: fileURL
            )
        case .yearInReviewExport(let report, let bitPerfectPercent):
            YearInReviewExportSheet(
                report: report,
                bitPerfectPercent: bitPerfectPercent
            )
        }
    }
}

// MARK: - v2 Layout Companion Views (Gallery Now Playing & Focus Mode, Opus Spec §2)

private struct GalleryNowPlayingPanel: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: SKTokens.space16) {
            HStack {
                Text("Now Playing")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                if let track = appState.currentTrack {
                    SKIntegrityLabel(
                        verdict: SpectralVerdict.resolved(from: track.spectralVerdict),
                        sampleRateHz: Double(track.sampleRate),
                        cutoffHz: track.effectiveCutoffHz
                    )
                }
            }

            if let track = appState.currentTrack {
                CachedArtworkView(
                    hash: track.artworkHash,
                    fallbackPath: track.filePath,
                    size: 240,
                    cornerRadius: SKTokens.artworkRadius
                )
                .frame(maxWidth: .infinity, alignment: .center)

                VStack(alignment: .leading, spacing: SKTokens.space4) {
                    Text(track.displayTitle)
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                    Text(track.artistDisplay)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                    if !track.album.isEmpty {
                        Text(track.album)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .lineLimit(1)
                    }
                }

                HStack(spacing: SKTokens.space8) {
                    Text("\(track.format.displayName) · \(track.bitDepth > 0 ? "\(track.bitDepth)/" : "")\(String(format: "%.1f kHz", Double(track.sampleRate) / 1000.0))")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                    Button("Spectrogram") {
                        appState.openSpectrogram(for: track)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                Spacer()
                Text("Select an album or play a track.")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer()
            }

            Divider()

            Text("Up Next")
                .font(SKTokens.captionFont(textSize, weight: .semibold))
                .foregroundStyle(palette.secondaryInk)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: SKTokens.space4) {
                    let upcoming = appState.upcomingQueueItems(limit: 12)
                    if upcoming.isEmpty {
                        Text("No upcoming tracks.")
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                            .padding(.vertical, SKTokens.space4)
                    } else {
                        ForEach(upcoming) { entry in
                            Button {
                                Task { await appState.jumpToQueueIndex(entry.queueIndex) }
                            } label: {
                                HStack(spacing: SKTokens.space8) {
                                    Text(entry.track.displayTitle)
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(SonoKeepFormatters.duration(entry.track.effectiveDurationSeconds))
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                        .monospacedDigit()
                                }
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(SKTokens.space16)
        .background(palette.surface)
    }
}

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
    private enum SidePanelMode: String, CaseIterable, Identifiable {
        case queue = "Queue"
        case lyrics = "Lyrics"
        var id: String { rawValue }
    }

    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var sidePanelMode: SidePanelMode = .queue
    @State private var showAudioDetailsPopover: Bool = false
    @State private var syncedLines: [SyncedLyricLine] = []
    @State private var plainLyrics: String = ""
    @State private var loadedLyricsTrackID: UUID? = nil

    private struct LyricsLoadKey: Equatable {
        let trackID: UUID?
        let syncedLRC: String?
        let plain: String?
    }

    private var lyricsLoadKey: LyricsLoadKey {
        LyricsLoadKey(
            trackID: appState.currentTrack?.id,
            syncedLRC: appState.currentTrack?.lyricsSyncedLRC,
            plain: appState.currentTrack?.lyricsPlain
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            mainNowPlayingCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            sideColumn
                .frame(width: 340)
                .background(palette.surface)
        }
        .background(palette.background)
        .task(id: lyricsLoadKey) {
            await loadLyricsForCurrentTrack()
        }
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

                if let track = appState.currentTrack {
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

    // MARK: - Side Column (Queue / Lyrics Segmented Toggle)

    private var sideColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: SKTokens.space8) {
                Picker("Now Playing Panel", selection: $sidePanelMode) {
                    ForEach(SidePanelMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 168)

                Spacer(minLength: 4)

                if sidePanelMode == .queue {
                    Text("\(appState.queueTrackIDs.count) \(appState.queueTrackIDs.count == 1 ? "track" : "tracks")")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .monospacedDigit()
                } else if !syncedLines.isEmpty {
                    Text("Synced")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                } else if !plainLyrics.isEmpty {
                    Text("Plain")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
            .padding(.horizontal, SKTokens.space16)
            .padding(.vertical, SKTokens.space12)

            Divider()

            switch sidePanelMode {
            case .queue:
                queueListContent
            case .lyrics:
                lyricsContent
            }
        }
    }

    private var queueListContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: SKTokens.space4) {
                if appState.queueTrackIDs.isEmpty {
                    Text("Queue is empty.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, SKTokens.space32)
                } else {
                    ForEach(appState.queueTrackIDs.indices, id: \.self) { idx in
                        let tid = appState.queueTrackIDs[idx]
                        if let item = appState.queuedTrack(for: tid) {
                            let isCurrent = (idx == appState.queueCurrentIndex)
                            Button {
                                Task { await appState.jumpToQueueIndex(idx) }
                            } label: {
                                HStack(spacing: SKTokens.space8) {
                                    if isCurrent {
                                        Image(systemName: appState.playbackStatus == .playing ? "speaker.wave.2.fill" : "pause.fill")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(palette.accentText)
                                            .frame(width: 24, alignment: .trailing)
                                    } else {
                                        Text("\(idx + 1)")
                                            .font(SKTokens.monoCaption(textSize))
                                            .foregroundStyle(palette.tertiaryInk)
                                            .monospacedDigit()
                                            .frame(width: 24, alignment: .trailing)
                                    }
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.displayTitle)
                                            .font(SKTokens.bodyFont(textSize, weight: isCurrent ? .semibold : .regular))
                                            .foregroundStyle(isCurrent ? palette.accentText : palette.ink)
                                            .lineLimit(1)
                                        Text(item.artistDisplay)
                                            .font(SKTokens.captionFont(textSize))
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(SonoKeepFormatters.duration(item.effectiveDurationSeconds))
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, SKTokens.space16)
                                .padding(.vertical, 5)
                                .background(
                                    isCurrent ? palette.accent.opacity(0.08) : Color.clear
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Color.clear
                                .frame(height: 36)
                                .onAppear {
                                    Task { await appState.ensureQueueTracksHydrated(around: idx) }
                                }
                        }
                    }
                }
            }
            .padding(.vertical, SKTokens.space8)
        }
    }

    @ViewBuilder
    private var lyricsContent: some View {
        if appState.currentTrack == nil {
            VStack(spacing: SKTokens.space8) {
                Text("No track playing.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !syncedLines.isEmpty {
            NowPlayingSyncedLyricsView(
                progress: appState.playbackProgress,
                lines: syncedLines,
                onSeek: { timestamp in
                    appState.seek(to: timestamp)
                }
            )
        } else if !plainLyrics.isEmpty {
            ScrollView {
                Text(plainLyrics)
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.ink)
                    .lineSpacing(6)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(SKTokens.space16)
            }
        } else {
            VStack(spacing: SKTokens.space8) {
                Image(systemName: "text.quote")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(palette.tertiaryInk)
                Text("No lyrics available for this track.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .multilineTextAlignment(.center)
            }
            .padding(SKTokens.space24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func loadLyricsForCurrentTrack() async {
        guard let track = appState.currentTrack else {
            syncedLines = []
            plainLyrics = ""
            loadedLyricsTrackID = nil
            return
        }
        // Seed immediately from in-memory track fields if present
        if let inlineSynced = track.lyricsSyncedLRC, !inlineSynced.isEmpty {
            syncedLines = NowPlayingLyricsEngine.parseSyncedLRC(inlineSynced)
        } else {
            syncedLines = []
        }
        if let inlinePlain = track.lyricsPlain, !inlinePlain.isEmpty {
            plainLyrics = inlinePlain
        } else {
            plainLyrics = ""
        }

        let targetID = track.id
        let loaded = await appState.loadLyrics(for: track)
        guard !Task.isCancelled, appState.currentTrack?.id == targetID else { return }
        loadedLyricsTrackID = targetID
        if let lrc = loaded.syncedLRC, !lrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            syncedLines = NowPlayingLyricsEngine.parseSyncedLRC(lrc)
        } else {
            syncedLines = []
        }
        plainLyrics = loaded.plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

/// Isolated 5Hz scrub bar subview so playback ticks never re-render Now Playing artwork or chrome.
private struct NowPlayingScrubBarView: View {
    @ObservedObject var progress: PlaybackProgressState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    let fallbackDurationSeconds: Double
    let onSeek: (Double) -> Void

    @State private var isScrubbing: Bool = false
    @State private var scrubSeconds: Double = 0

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
                    isScrubbing = editing
                    if !editing {
                        onSeek(scrubSeconds)
                    } else {
                        scrubSeconds = progress.currentTimeSeconds
                    }
                }
            )
            .controlSize(.small)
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

/// Isolated 5Hz synced lyrics list that highlights and smoothly scrolls to the active line.
private struct NowPlayingSyncedLyricsView: View {
    @ObservedObject var progress: PlaybackProgressState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let lines: [SyncedLyricLine]
    let onSeek: (Double) -> Void

    var body: some View {
        let activeIdx = NowPlayingLyricsEngine.activeLineIndex(
            in: lines,
            at: progress.currentTimeSeconds
        )

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: SKTokens.space4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        let isActive = (idx == activeIdx)
                        let isPast = activeIdx.map { idx < $0 } ?? false

                        Button {
                            onSeek(line.timestampSeconds)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: SKTokens.space8) {
                                Text(SonoKeepFormatters.duration(line.timestampSeconds))
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(isActive ? palette.accentText : palette.tertiaryInk)
                                    .monospacedDigit()
                                    .frame(width: 38, alignment: .trailing)

                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(
                                        isActive
                                            ? .system(size: textSize.bodyFontSize + 1, weight: .semibold)
                                            : SKTokens.bodyFont(textSize)
                                    )
                                    .foregroundStyle(
                                        isActive
                                            ? palette.ink
                                            : (isPast ? palette.tertiaryInk : palette.secondaryInk)
                                    )
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, SKTokens.space12)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                                    .fill(isActive ? palette.accent.opacity(0.10) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(idx)
                        .help("Jump to \(SonoKeepFormatters.duration(line.timestampSeconds))")
                    }
                }
                .padding(.horizontal, SKTokens.space8)
                .padding(.vertical, SKTokens.space12)
            }
            .onAppear {
                if let activeIdx {
                    proxy.scrollTo(activeIdx, anchor: .center)
                }
            }
            .onChange(of: lines) { _, _ in
                if let activeIdx {
                    proxy.scrollTo(activeIdx, anchor: .center)
                }
            }
            .onChange(of: activeIdx) { _, newIdx in
                guard let newIdx else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    proxy.scrollTo(newIdx, anchor: .center)
                }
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
        let modeSummary = "\(signalPath.isExclusiveMode ? "Exclusive" : "Shared") · \(signalPath.isDoPActive ? "DoP" : "PCM") · \(signalPath.isResampling ? "Resampled" : "1:1 Native")"

        VStack(alignment: .leading, spacing: SKTokens.space12) {
            Text("Audio Details")
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            VStack(alignment: .leading, spacing: 6) {
                detailRow(label: "Codec", value: track.format.displayName)
                detailRow(
                    label: "Sample Rate",
                    value: SonoKeepFormatters.sampleRate(track.sampleRate, isDSD: track.format.isDSD)
                )
                detailRow(
                    label: "Bit Depth",
                    value: track.bitDepth > 0 ? "\(track.bitDepth)-bit" : "—"
                )
                if track.bitrateKbps > 0 {
                    detailRow(label: "Bitrate", value: "\(track.bitrateKbps) kbps")
                }
                if let dr = track.dynamicRangeDR {
                    detailRow(label: "Dynamic Range", value: "DR\(dr)")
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

                Text(appState.activeOutputDevice?.name ?? "System Default")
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
    let title: String
    let isActive: Bool
    let canClose: Bool
    let showTrailingSeparator: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovered: Bool = false
    @State private var isCloseHovered: Bool = false

    var body: some View {
        ZStack {
            if isActive {
                Color(nsColor: .textBackgroundColor)
            } else if isHovered {
                Color.primary.opacity(0.03)
            } else {
                Color.clear
            }

            HStack(spacing: 4) {
                if canClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(isCloseHovered ? .primary : .secondary)
                            .frame(width: 16, height: 16)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(isCloseHovered ? Color.primary.opacity(0.12) : Color.clear)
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
                    .foregroundStyle(isActive ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                // Mirror spacer keeps title visually centered
                Color.clear.frame(width: 16, height: 16)
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .leading) {
            if isActive {
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 0.5)
            }
        }
        .overlay(alignment: .trailing) {
            if isActive || showTrailingSeparator {
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 0.5)
                    .padding(.vertical, isActive ? 0 : 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
    }
}

private struct NewPlaylistPromptSheet: View {
    let selectedCount: Int
    let onConfirm: (String, Bool) -> Void
    let onCancel: () -> Void
    @State private var text: String = ""
    @State private var includeSelectedTracks: Bool = false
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
                    "Include \(selectedCount) selected track\(selectedCount == 1 ? "" : "s")",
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
        guard !trimmed.isEmpty else { return }
        onConfirm(trimmed, includeSelectedTracks)
    }
}

private struct NewItemPromptSheet: View {
    let title: String
    let placeholder: String
    let confirmLabel: String
    let onConfirm: (String) -> Void
    let onCancel: () -> Void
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
        guard !trimmed.isEmpty else { return }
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
                Text(folderURL?.path ?? "No folder selected")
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
                        folderURL = url
                        if name.isEmpty { name = url.lastPathComponent }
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

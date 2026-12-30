import SonoKeepCore
import SwiftUI

/// Customizable Home view for SonoKeep on iPhone and iPad.
/// Renders user-ordered sections from `HomeSectionConfig` and presents a calm native empty state
/// when no local songs have been imported or synced yet.
public struct MobileHomeView: View {
    @ObservedObject private var store: MobileLibraryStore
    private let importer: MobileImportManager?
    private let onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.iPadSelectSidebarDestination) private var selectSidebarDestination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobilePlaybackController) private var playback
    private enum DiscoveryDestination: Hashable { case sonic, insights, journal, radio }
    @State private var discovery: DiscoveryDestination?
    @State private var bookmarks: [TrackBookmark] = []
    @State private var bookmarkRefreshTick: Int = 0
    @State private var mixBuildTask: Task<Void, Never>?
    @State private var showingSectionEditor = false
    @State private var queuePendingDeletion: SavedQueue?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var tracksToEditTags: [Track]?
    @State private var pendingRemoval: SongRemoval?
    /// The mix that takes long enough to say so.
    @State private var buildingMix: String?
    @State private var mixNumber = 0

    public init(
        store: MobileLibraryStore,
        importer: MobileImportManager? = nil,
        onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)? = nil
    ) {
        self.store = store
        self.importer = importer
        self.onOpenEmptyStateAction = onOpenEmptyStateAction
    }

    private var horizontalMargin: CGFloat {
        MobileDesignTokens.libraryMargin
    }

    private var usesTwoColumnGrid: Bool {
        horizontalSizeClass == .regular
            && !dynamicTypeSize.isAccessibilitySize
            && metrics.containerWidth >= 600
    }

    private var albumCardWidth: CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return 190 }
        return horizontalSizeClass == .regular ? 182 : 156
    }

    private var twoColumnGridColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 14, alignment: .top),
            GridItem(.flexible(), spacing: 14, alignment: .top)
        ]
    }

    public var body: some View {
        Group {
            if store.isEmpty && !store.isLoading {
                emptyStateView
            } else {
                homeScrollContent
            }
        }
        .navigationTitle("Home")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button("Sonic Discover", systemImage: "waveform") { discovery = .sonic }
                    Button("Insights & Year in Review", systemImage: "chart.bar") { discovery = .insights }
                    Button("Listening Journal", systemImage: "chart.line.uptrend.xyaxis") { discovery = .journal }
                    Button("Internet Radio", systemImage: "antenna.radiowaves.left.and.right") { discovery = .radio }
                    if horizontalSizeClass == .compact {
                        Divider()
                        Button("Customize Home", systemImage: "slider.horizontal.3") { showingSectionEditor = true }
                    }
                } label: {
                    Label("Listen & Discover", systemImage: "headphones.circle")
                }
                if horizontalSizeClass != .compact {
                    Button("Edit") { showingSectionEditor = true }
                }
            }
        }
        .navigationDestination(item: $discovery) { destination in
            switch destination {
            case .sonic: MobileDiscoverView(store: store)
            case .insights: MobileInsightsAndYearInReviewView(store: store)
            case .journal: MobileListeningJournalView(store: store)
            case .radio: MobileInternetRadioView()
            }
        }
        .navigationBarTitleDisplayMode(selectSidebarDestination == nil ? .large : .inline)
        .sheet(isPresented: $showingSectionEditor) {
            HomeSectionEditorSheet(store: store)
                .mobileSheetTheme()
        }
        .modifier(ChosenSongSheets(trackIDs: $trackIDsToAddToPlaylist, tracks: $tracksToEditTags, store: store))
        .opensLibraryPages(store: store)
        .opensSongPages(store: store)
        .confirmSongRemoval($pendingRemoval, store: store)
        .confirmationDialog(
            "Delete Saved Queue?",
            isPresented: Binding(
                get: { queuePendingDeletion != nil },
                set: { if !$0 { queuePendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = queuePendingDeletion {
                Button("Delete \"\(target.name)\"", role: .destructive) {
                    Task {
                        await store.deleteSavedQueue(id: target.id)
                    }
                    queuePendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) {
                queuePendingDeletion = nil
            }
        } message: {
            Text("This removes the saved queue from this device. Your songs remain in your library.")
        }
        .task(id: "\(showsBookmarks)-\(store.searchIndexVersion)-\(bookmarkRefreshTick)") {
            if showsBookmarks {
                bookmarks = await store.fetchAllBookmarks()
            }
        }
        .onAppear {
            if showsBookmarks {
                bookmarkRefreshTick &+= 1
            }
        }
        .onDisappear {
            forgetMix()
        }
        .onReceive(NotificationCenter.default.publisher(for: .sonoKeepMobileLibraryDidChange)) { _ in
            if showsBookmarks {
                bookmarkRefreshTick &+= 1
            }
        }
        .background {
            if showsBookmarks, let playback {
                HomeBookmarkChangeObserver(playback: playback) {
                    bookmarkRefreshTick &+= 1
                }
            }
        }
        .task {
            if !store.hasCompletedInitialLoad && !store.isLoading {
                await store.reload()
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        ScrollView {
            VStack(spacing: 24) {
                if let errorMessage = store.lastErrorMessage {
                    MobileLibraryErrorBanner(
                        message: errorMessage,
                        onRetry: { Task { await store.reload() } },
                        onDismiss: { store.clearError() }
                    )
                    .padding(.top, 8)
                }

                VStack(spacing: 10) {
                    Image(systemName: "music.note.house")
                        .font(.system(size: 44, weight: .regular))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)

                    Text("Your library is empty")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)

                    Text("Sync directly from SonoKeep on your Mac over Wi-Fi, import audio files from this device, or load sample music.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .padding(.top, 32)

                VStack(spacing: 12) {
                    Button {
                        onOpenEmptyStateAction?(.fromMac)
                    } label: {
                        Label("From Your Mac", systemImage: "laptopcomputer.and.iphone")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .mobileProminentButtonTint()
                    .controlSize(.large)
                    .mobilePointerHover(.highlight)

                    Button {
                        onOpenEmptyStateAction?(.fromFiles)
                    } label: {
                        Label("From Files", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .mobilePointerHover(.highlight)

                    Button {
                        onOpenEmptyStateAction?(.trySampleMusic)
                    } label: {
                        Label("Try sample music", systemImage: "music.note")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .mobilePointerHover(.highlight)
                }
                .frame(maxWidth: 340)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, horizontalMargin)
            .padding(.bottom, 32)
        }
        .background(palette.canvasBackground)
    }

    // MARK: - Home Content

    private var homeScrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let importer { HomeImportStatus(importer: importer) }
                LazyVStack(alignment: .leading, spacing: 32) {
                    if let errorMessage = store.lastErrorMessage {
                        MobileLibraryErrorBanner(
                            message: errorMessage,
                            onRetry: { Task { await store.reload() } },
                            onDismiss: { store.clearError() }
                        )
                        .padding(.horizontal, horizontalMargin)
                    }

                    // The phase is read here so that Home is drawn again when the app is opened in the evening. The
                    // sections and the mix of the morning stayed, because nothing in the library had changed.
                    let now = Self.moment(in: scenePhase)
                    let visible = store.homeConfig.visibleSections.filter { item in
                        store.presentation(forHomeSectionID: item.id).timeOfDayRule.matches(date: now)
                    }
                    let visiblePinned = store.homeCustomization.pinnedSections.filter {
                        $0.isVisible && $0.timeOfDayRule.matches(date: now)
                    }
                    // M9: check only visible, valid smart-playlist pins so hidden or deleted pins
                    // do not suppress the automatic smart playlists shelf.
                    let hasVisibleValidPin = visible.contains { item in
                        if case .smartPlaylist(let id) = item.kind {
                            return store.smartPlaylist(by: id) != nil
                        }
                        return false
                    }
                    let showSmart = !store.smartPlaylists.isEmpty && (studio.value.smart == .show || (studio.value.smart == .automatic && !hasVisibleValidPin))
                    if visible.isEmpty && visiblePinned.isEmpty && !showSmart {
                        ContentUnavailableView {
                            Label("No Home Sections", systemImage: "rectangle.stack")
                        } description: {
                            Text("Choose sections to show on Home.")
                        } actions: {
                            Button {
                                showingSectionEditor = true
                            } label: {
                                Text("Customize Home").frame(minHeight: 30)
                            }
                            .buttonStyle(.borderedProminent)
                            .mobileProminentButtonTint()
                            .mobilePointerHover(.highlight)
                        }
                        .padding(.top, 36)
                    } else {
                        ForEach(visible) { item in
                            sectionView(for: item)
                                .contextMenu {
                                    Button("Customize Home Sections…", systemImage: "slider.horizontal.3") {
                                        showingSectionEditor = true
                                    }
                                }
                        }

                        ForEach(visiblePinned) { pinned in
                            pinnedSectionView(for: pinned)
                                .contextMenu {
                                    Button("Customize Home Sections…", systemImage: "slider.horizontal.3") {
                                        showingSectionEditor = true
                                    }
                                }
                        }

                        mobileInstantMixesHeader

                        if showSmart { defaultSmartPlaylistsShelf }

                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { footerButtons(stacked: false) }
                            VStack(alignment: .leading, spacing: 10) { footerButtons(stacked: true) }
                        }
                        .padding(.horizontal, horizontalMargin)
                        .padding(.top, 4)
                    }
                }
                .padding(.vertical, horizontalMargin)
            }
        }
        .background(palette.canvasBackground)
        .refreshable {
            await store.reload()
            if showsBookmarks { bookmarks = await store.fetchAllBookmarks() }
        }
    }

    @ViewBuilder
    private func footerButtons(stacked: Bool) -> some View {
        if !store.tracks.isEmpty {
            Button {
                runOffMainMix(title: String(localized: "Shuffle Library")) { tracks in
                    tracks.shuffled()
                }
            } label: {
                Label("Shuffle Library", systemImage: "shuffle")
                    .lineLimit(stacked ? nil : 1)
                    .frame(maxWidth: stacked ? .infinity : nil, minHeight: 30)
            }
            .buttonStyle(.bordered)
            .mobilePointerHover(.highlight)
        }

        Button {
            showingSectionEditor = true
        } label: {
            Label(stacked ? "Customize Home" : "Customize", systemImage: "slider.horizontal.3")
                .lineLimit(stacked ? nil : 1)
                .frame(maxWidth: stacked ? .infinity : nil, minHeight: 30)
        }
        .buttonStyle(.bordered)
        .mobilePointerHover(.highlight)
        .accessibilityLabel("Customize Home")
    }

    private var showsBookmarks: Bool {
        store.homeConfig.visibleSections.contains { $0.kind == .bookmarks }
    }

    @ViewBuilder
    private func sectionView(for item: HomeSectionItem) -> some View {
        switch item.kind {
        case .recentlyAdded, .albums, .unplayedAlbums, .rediscover, .hiResAudio, .availableOffline:
            albumSection(item)
        case .continueListening, .recentlyPlayed, .mostPlayed, .loved, .thisTimeLastYear, .genre:
            trackSection(item)
        case .smartPlaylist(let id):
            if store.smartPlaylist(by: id) == nil && !item.rule.hideIfEmpty {
                missingPlaylistSection(playlistID: id, fallbackTitle: item.displayTitle)
            } else {
                trackSection(item)
            }
        case .favoriteArtists:
            artistSection(item)
        case .bookmarks:
            bookmarkSection(item)
        case .savedQueues:
            let queues = store.savedQueues(forSection: item)
            if queues.isEmpty {
                emptySection(item)
            } else {
                savedQueuesSection(title: item.displayTitle, queues: queues)
            }
        }
    }

    @ViewBuilder
    private func emptySection(_ item: HomeSectionItem) -> some View {
        if !item.rule.hideIfEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader(title: item.displayTitle, subtitle: nil) { EmptyView() }
                quietEmptyHint("No matching items yet.")
            }
        }
    }

    @ViewBuilder
    private func albumSection(_ item: HomeSectionItem) -> some View {
        let albums = store.albums(forSection: item)
        let style = store.presentation(forHomeSectionID: item.id).displayStyle
        if albums.isEmpty {
            emptySection(item)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader(title: item.displayTitle, subtitle: nil) {
                    if item.kind == .recentlyAdded {
                        if let only = albums.first, albums.count == 1 {
                            sectionTrailingButton("Play") {
                                forgetMix()
                                store.playAlbum(only, shuffled: false)
                            }
                        }
                        NavigationLink {
                            AlbumsGridView(store: store, initialSort: .recentlyAdded)
                        } label: {
                            sectionTrailingLabel("See All")
                        }
                    } else if item.kind == .albums {
                        seeAllDestinationButton(sidebarDestination: .library(.albums)) {
                            AlbumsGridView(store: store)
                        }
                    }
                }
                albumShelf(albums, displayStyle: style)
            }
        }
    }

    @ViewBuilder
    private func trackSection(_ item: HomeSectionItem) -> some View {
        let tracks = store.tracks(forSection: item)
        let style = store.presentation(forHomeSectionID: item.id).displayStyle
        if tracks.isEmpty {
            emptySection(item)
        } else {
            let plays = store.playHistoryStats.totalPlays
            let subtitle = item.kind == .mostPlayed && plays > 0 ? String(localized: "\(plays) plays on this device") : nil
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader(title: item.displayTitle, subtitle: subtitle) {
                    if case .smartPlaylist(let id) = item.kind {
                        LibraryPageLink(.smartPlaylist(id)) {
                            sectionTrailingLabel("Open")
                        }
                    } else {
                        sectionTrailingButton("Play All") { play(tracks, index: 0, section: item, all: true) }
                    }
                }
                renderTracks(tracks, displayStyle: style, isContinueListening: item.kind == .continueListening, isMostPlayed: item.kind == .mostPlayed) { index in
                    play(tracks, index: index, section: item)
                }
            }
        }
    }

    @ViewBuilder
    private func pinnedSectionView(for pinned: MobilePinnedHomeSection) -> some View {
        switch pinned.source {
        case .manualPlaylist(let playlistID):
            if let playlist = store.manualPlaylist(by: playlistID) {
                let preview = store.homePreview(of: playlist)
                let title = pinned.shownTitle(named: playlist.name)
                if !preview.songs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader(title: title, subtitle: MobileLibraryFormatting.songCountLabel(preview.count)) {
                            LibraryPageLink(.playlist(playlist.id)) {
                                sectionTrailingLabel("Open")
                            }
                        }
                        renderTracks(preview.songs, displayStyle: pinned.displayStyle, isContinueListening: false, isMostPlayed: false) { index in
                            forgetMix()
                            playQueue(store.tracks(for: playlist), startingAt: index, title: title)
                        }
                    }
                }
            }
        case .folder(let path, _):
            if let node = store.folderNode(atPath: path) {
                let previewTracks = Self.firstTracks(in: node, limit: 16)
                let title = pinned.shownTitle(named: node.name)
                if !previewTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader(title: title, subtitle: MobileLibraryFormatting.songCountLabel(node.totalTrackCount)) {
                            LibraryPageLink(.folder(node.path)) {
                                sectionTrailingLabel("Open")
                            }
                        }
                        renderTracks(previewTracks, displayStyle: pinned.displayStyle, isContinueListening: false, isMostPlayed: false) { index in
                            forgetMix()
                            let targetNode = node
                            mixBuildTask = Task {
                                let allFolderTracks = await Task.detached(priority: .userInitiated) {
                                    targetNode.allTracksRecursive
                                }.value
                                guard !Task.isCancelled, !allFolderTracks.isEmpty else { return }
                                playQueue(allFolderTracks, startingAt: min(index, allFolderTracks.count - 1), title: title)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func renderTracks(
        _ tracks: [Track],
        displayStyle: MobileHomeSectionDisplayStyle,
        isContinueListening: Bool,
        isMostPlayed: Bool,
        onTapTrack: @escaping (Int) -> Void
    ) -> some View {
        let rows = HomeSongRow.rows(of: tracks)
        switch displayStyle {
        case .compactList:
            adaptiveCardList(items: rows, dividerLeading: 72) { index, row in
                let track = row.track
                let duration = MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)
                let count = countText(track.playCount, "play")
                let position = isContinueListening ? track.resumePositionSeconds : nil
                let trailing = position.map { MobileLibraryFormatting.trackDuration($0) }
                compactTrackRow(track: track, trailingText: trailing ?? (isMostPlayed ? count : duration),
                                progress: position.map { $0 / max(1, track.effectiveDurationSeconds) }) {
                    onTapTrack(index)
                }
            }
        case .shelf, .largeCover:
            let cardWidth: CGFloat = displayStyle == .largeCover
                ? min(280, max(180, metrics.containerWidth - 2 * horizontalMargin - 24))
                : albumCardWidth
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(rows) { row in
                        songCard(row.track, width: cardWidth, isContinueListening: isContinueListening) {
                            onTapTrack(row.index)
                        }
                    }
                }
                .padding(.horizontal, horizontalMargin)
            }
        }
    }

    private func songCard(
        _ track: Track, width: CGFloat, isContinueListening: Bool, onTap: @escaping () -> Void
    ) -> some View {
        let isPlayingThis = store.nowPlayingTrackID == track.id
        let position = isContinueListening ? track.resumePositionSeconds : nil
        let lines: Int? = dynamicTypeSize.isAccessibilitySize ? nil : 1
        return Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                MobileArtworkImage(
                    artworkHash: track.artworkHash,
                    trackFilePath: track.artworkFallbackFilePath,
                    size: width,
                    cornerRadius: 8,
                    cache: store.artworkCache
                )
                .frame(width: width, height: width)
                .overlay(alignment: .bottomTrailing) {
                    if isPlayingThis { playingBadge }
                }
                if let position {
                    ProgressView(value: min(1, max(0, position / max(1, track.effectiveDurationSeconds))))
                        .controlSize(.mini)
                        .tint(palette.accentColor)
                }
                Text(track.displayTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isPlayingThis ? palette.accentColor : .primary)
                    .lineLimit(lines)
                Text(track.artistDisplay)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(lines)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.lift)
        .contextMenu { songMenu(for: track, onPlay: onTap) }
    }

    private var playingBadge: some View {
        Image(systemName: store.isPlaybackPlaying ? "waveform" : "pause.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Color.black.opacity(0.6), in: Circle())
            .padding(6)
            .accessibilityHidden(true)
    }

    private func songMenu(for track: Track, onPlay: @escaping () -> Void) -> some View {
        MobileTrackActionsMenuContent(
            track: track,
            store: store,
            onPlay: onPlay,
            onAddToPlaylist: { ids in
                trackIDsToAddToPlaylist = ids
            },
            onEditTags: { tracks in
                tracksToEditTags = tracks
            },
            onRequestRemoval: { removal in
                pendingRemoval = removal
            }
        )
    }

    private func albumMenu(for album: GroupedAlbum) -> some View {
        MobileAlbumActionsMenuContent(
            album: album,
            store: store,
            onAddToPlaylist: { chosen in
                trackIDsToAddToPlaylist = chosen.trackIDs
            },
            onEditTags: { chosen in
                tracksToEditTags = chosen.tracks
            },
            onRequestRemoval: { removal in
                pendingRemoval = removal
            },
            onWillPlay: { forgetMix() }
        )
    }

    private static func firstTracks(in node: MobileFolderNode, limit: Int) -> [Track] {
        guard limit > 0 else { return [] }
        var result: [Track] = []
        result.reserveCapacity(limit)
        func collect(_ current: MobileFolderNode) {
            if result.count >= limit { return }
            let remaining = limit - result.count
            result.append(contentsOf: current.songs.prefix(remaining).map(\.song))
            for child in current.subfolders {
                if result.count >= limit { return }
                collect(child)
            }
        }
        collect(node)
        return result
    }

    private func playQueue(_ tracks: [Track], startingAt index: Int, title: String) {
        guard tracks.indices.contains(index) else { return }
        guard let playback else {
            store.play(tracks: tracks, startingAt: index)
            return
        }
        Task { await playback.play(tracks: tracks, startingAt: index, sourceLabel: title) }
    }

    private func playMix(_ tracks: [Track], title: String) {
        playQueue(tracks, startingAt: 0, title: title)
    }

    /// Whatever is tapped after a mix counts. A mix that is still being put together must not start over it.
    private func forgetMix() {
        mixBuildTask?.cancel()
        mixBuildTask = nil
        mixNumber &+= 1
        buildingMix = nil
    }

    private func runOffMainMix(title: String, build: @escaping @Sendable ([Track]) -> [Track]) {
        forgetMix()
        let number = mixNumber
        let snapshot = store.tracks
        mixBuildTask = Task {
            // Only a very large library takes long enough to see this.
            let late = Task {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled, mixNumber == number { buildingMix = title }
            }
            let picks = await Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return [Track]() }
                return build(snapshot)
            }.value
            late.cancel()
            guard !Task.isCancelled else { return }
            buildingMix = nil
            guard !picks.isEmpty else {
                // A mood leaves out songs that are kept out of mixes, and those can be all of them.
                MobileIntentRouter.shared.say(
                    String(localized: "No matching songs are available on this device."), title: title
                )
                return
            }
            playMix(picks, title: title)
        }
    }

    private func play(_ tracks: [Track], index: Int, section: HomeSectionItem, all: Bool = false) {
        forgetMix()
        guard tracks.indices.contains(index) else { return }
        guard let playback else {
            store.play(tracks: tracks, startingAt: index)
            return
        }
        let track = tracks[index]
        Task {
            if section.kind == .continueListening, track.id == playback.currentTrack?.id {
                if !playback.isPlaying { playback.resumePlayback() }
                return
            }
            let elapsed = section.kind == .continueListening ? track.resumePositionSeconds ?? 0 : 0
            let (songs, start) = section.kind == .continueListening && !all ? Self.goingOn(with: index, of: tracks) : (tracks, index)
            await playback.play(tracks: songs, startingAt: start, sourceLabel: section.displayTitle, elapsedSeconds: elapsed)
        }
    }

    /// The other long recordings under Continue Listening stay out of the queue. The music would come to them by itself,
    /// begin them anew and lose the place in them.
    nonisolated static func goingOn(with index: Int, of tracks: [Track]) -> (songs: [Track], start: Int) {
        let kept = tracks.indices.filter { $0 == index || tracks[$0].effectiveDurationSeconds < 15 * 60 }
        return (kept.map { tracks[$0] }, kept.firstIndex(of: index) ?? 0)
    }

    @ViewBuilder
    private func artistSection(_ item: HomeSectionItem) -> some View {
        let artists = store.favoriteArtists(forSection: item)
        if artists.isEmpty {
            emptySection(item)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader(title: item.displayTitle, subtitle: nil) {
                    seeAllDestinationButton(sidebarDestination: .library(.artists)) { ArtistsListView(store: store) }
                }
                adaptiveCardList(items: artists, dividerLeading: 60) { _, artist in
                    LibraryPageLink(.artist(artist.id)) {
                        HStack(spacing: 12) {
                            Image(systemName: "music.mic").foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading) {
                                Text(artist.name.shownName)
                                Text(MobileLibraryFormatting.songCountLabel(artist.songs.count))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                        }
                        .padding(14).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func bookmarkSection(_ item: HomeSectionItem) -> some View {
        let available = bookmarks.filter { store.track(by: $0.trackID) != nil }
        let shown = resolvedGroups(available, rule: item.rule, title: { $0.name }) { bookmark in
            store.track(by: bookmark.trackID).map { [$0] } ?? []
        }
        if shown.isEmpty {
            emptySection(item)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader(title: item.displayTitle, subtitle: nil) { EmptyView() }
                adaptiveCardList(items: shown, dividerLeading: 60) { _, bookmark in
                    if let track = store.track(by: bookmark.trackID) {
                        let resume: () -> Void = {
                            guard let playback else { return }
                            forgetMix()
                            Task {
                                await playback.play(
                                    tracks: [track],
                                    startingAt: 0,
                                    sourceLabel: item.displayTitle,
                                    elapsedSeconds: bookmark.positionSeconds
                                )
                            }
                        }
                        Button(action: resume) {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(bookmark.name.isEmpty ? track.displayTitle : bookmark.name, systemImage: "bookmark")
                                Text("\(track.displayTitle) · \(MobileLibraryFormatting.trackDuration(bookmark.positionSeconds))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(14).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(playback == nil)
                        .accessibilityHint("Plays from the bookmark")
                        .contextMenu { songMenu(for: track, onPlay: resume) }
                    }
                }
            }
        }
    }

    // Non-album groups retain their native ranking unless a rule overrides it.
    private func resolvedGroups<Item>(
        _ items: [Item], rule: HomeSectionFilterRule, title: (Item) -> String, tracks: (Item) -> [Track]
    ) -> [Item] {
        let cutoff = rule.excludePlayedWithinDays.map { Date().addingTimeInterval(-Double($0) * 86400) }
        let filtering = cutoff != nil || rule.losslessOnly || rule.hiResOnly || rule.lovedOnly
        if !filtering && rule.sort == .default { return Array(items.prefix(rule.limit)) }
        var groups: [(item: Item, score: Double)] = []
        for item in items {
            let songs = tracks(item)
            if filtering && !songs.contains(where: { track in
                let hiRes = track.isHiRes || track.sampleRate > 48000 || track.bitDepth > 16
                    || track.format == .dsf || track.format == .dff
                return (!rule.losslessOnly || track.isLossless) && (!rule.hiResOnly || hiRes)
                    && (!rule.lovedOnly || track.isLoved)
                    && (cutoff.map { (track.lastPlayed ?? .distantPast) < $0 } ?? true)
            }) { continue }
            let score: Double
            switch rule.sort {
            case .default, .titleAscending: score = 0
            case .recentlyAdded: score = (songs.map(\.dateAdded).max() ?? .distantPast).timeIntervalSince1970
            case .recentlyPlayed: score = (songs.compactMap(\.lastPlayed).max() ?? .distantPast).timeIntervalSince1970
            case .yearDescending: score = Double(songs.compactMap(\.year).max() ?? 0)
            case .mostPlayed, .leastPlayed:
                score = Double(songs.reduce(0) { $0 + $1.playCount }) * (rule.sort == .leastPlayed ? -1 : 1)
            }
            groups.append((item, score))
        }
        if rule.sort == .titleAscending {
            groups.sort { title($0.item).localizedStandardCompare(title($1.item)) == .orderedAscending }
        } else if rule.sort != .default {
            groups.sort { $0.score > $1.score }
        }
        return groups.prefix(rule.limit).map(\.item)
    }

    private func missingPlaylistSection(playlistID: UUID, fallbackTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(title: fallbackTitle, subtitle: nil) {
                Button(role: .destructive) {
                    var updated = store.homeConfig
                    updated.remove(kind: .smartPlaylist(playlistID))
                    store.updateHomeConfig(updated)
                } label: {
                    Text("Remove Section")
                        .font(.subheadline)
                        .foregroundStyle(palette.criticalColor)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
            }
            quietEmptyHint("Playlist unavailable · Relink or Remove")
            Menu {
                ForEach(store.smartPlaylists) { playlist in
                    Button(playlist.name) {
                        var updated = store.homeConfig
                        if let index = updated.sections.firstIndex(where: { $0.kind == .smartPlaylist(playlistID) }) {
                            updated.sections[index].kind = .smartPlaylist(playlist.id)
                            updated.sections[index].customTitle = playlist.name
                            store.updateHomeConfig(HomeSectionConfig(sections: updated.sections))
                        }
                    }
                }
            } label: {
                Text("Relink").frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .padding(.horizontal, horizontalMargin)
            .disabled(store.smartPlaylists.isEmpty)
        }
    }

    @ViewBuilder
    private func savedQueuesSection(title: String, queues: [SavedQueue]) -> some View {
        if !queues.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader(title: title, subtitle: nil) { EmptyView() }

                adaptiveCardList(items: queues, dividerLeading: 62) { _, queue in
                    Button {
                        forgetMix()
                        store.activateSavedQueue(queue)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "list.bullet.rectangle")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .frame(width: 36, height: 36)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(queue.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                Text(MobileLibraryFormatting.songCountLabel(queue.trackIDs.count))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Image(systemName: "play.fill")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mobilePointerHover(.highlight)
                    .contextMenu {
                        Button {
                            forgetMix()
                            store.activateSavedQueue(queue)
                        } label: {
                            Label("Resume Queue", systemImage: "play")
                        }
                        Divider()
                        Button(role: .destructive) {
                            queuePendingDeletion = queue
                        } label: {
                            Label("Delete Saved Queue", systemImage: "trash")
                        }
                    }
                    .accessibilityLabel("\(queue.name), \(MobileLibraryFormatting.songCountLabel(queue.trackIDs.count))")
                    .accessibilityHint("Resumes this saved queue")
                }
            }
        }
    }

    private var defaultSmartPlaylistsShelf: some View {
        let shown = Array(store.smartPlaylists.prefix(usesTwoColumnGrid ? 6 : 5))
        return VStack(alignment: .leading, spacing: 8) {
            sectionHeader(title: String(localized: "Smart Playlists"), subtitle: nil) {
                seeAllDestinationButton(sidebarDestination: .library(.playlists)) {
                    PlaylistsView(store: store)
                }
            }

            adaptiveCardList(items: shown, dividerLeading: 58) { _, playlist in
                let count = store.songCount(in: playlist)
                LibraryPageLink(.smartPlaylist(playlist.id)) {
                    HStack(spacing: 12) {
                        Image(systemName: "gearshape.2")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(playlist.name)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            Text(MobileLibraryFormatting.songCountLabel(count))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
            }
        }
    }

    // MARK: - Reusable Section Subviews

    @ViewBuilder
    private func adaptiveCardList<Item: Identifiable, Row: View>(
        items: [Item],
        dividerLeading: CGFloat,
        @ViewBuilder row: @escaping (Int, Item) -> Row
    ) -> some View {
        if usesTwoColumnGrid {
            LazyVGrid(columns: twoColumnGridColumns, spacing: 12) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    row(index, item)
                        .background(palette.surfaceBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.horizontal, horizontalMargin)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    row(index, item)
                    if index < items.count - 1 {
                        Divider().padding(.leading, dividerLeading)
                    }
                }
            }
            .background(palette.surfaceBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, horizontalMargin)
        }
    }

    @ViewBuilder
    private func seeAllDestinationButton<Destination: View>(
        sidebarDestination: IPadSidebarDestination,
        @ViewBuilder compactDestination: () -> Destination
    ) -> some View {
        if horizontalSizeClass == .regular, let selectSidebar = selectSidebarDestination {
            sectionTrailingButton("See All") {
                selectSidebar(sidebarDestination)
            }
        } else {
            NavigationLink {
                compactDestination()
            } label: {
                sectionTrailingLabel("See All")
            }
            .mobilePointerHover(.highlight)
        }
    }

    private func sectionTrailingButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { sectionTrailingLabel(title) }
            .mobilePointerHover(.highlight)
    }

    /// Beside a long title the words stay in one line and the title takes a second one.
    private func sectionTrailingLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
            .frame(minWidth: 44, minHeight: 44, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
            .contentShape(Rectangle())
    }

    private func sectionHeader<Trailing: View>(
        title: String,
        subtitle: String?,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        // Side by side, the largest text sizes leave the title too little room for a whole word.
        let isStacked = dynamicTypeSize.isAccessibilitySize
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if !isStacked { Spacer(minLength: 8) }
            trailing()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, horizontalMargin)
    }

    @ViewBuilder private func albumShelf(
        _ albums: [GroupedAlbum],
        displayStyle: MobileHomeSectionDisplayStyle = .shelf
    ) -> some View {
        if displayStyle == .compactList {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(albums) { album in
                    compactAlbumRow(album)
                }
            }.padding(.horizontal, horizontalMargin)
        } else if displayStyle == .largeCover {
            if !albums.isEmpty {
                let width = min(320, max(180, metrics.containerWidth - 2 * horizontalMargin))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in albumShelfCard(album, width: width) }
                    }
                    .padding(.horizontal, horizontalMargin)
                }
            }
        } else {
            switch studio.value.shelf {
            case .standard:
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in albumShelfCard(album) }
                    }.padding(.horizontal, horizontalMargin)
                }
            case .compactRows:
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(albums) { album in
                        compactAlbumRow(album)
                    }
                }.padding(.horizontal, horizontalMargin)
            case .sleeveGrid:
                let space = metrics.containerWidth - 2 * horizontalMargin
                let columns = max(2, Int((space + 12) / (150 + 12)))
                let width = max(100, ((space - CGFloat(columns - 1) * 12) / CGFloat(columns)).rounded(.down))
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 12, alignment: .top), count: columns),
                          alignment: .leading, spacing: 14) {
                    ForEach(albums) { album in albumShelfCard(album, width: width) }
                }.padding(.horizontal, horizontalMargin)
            case .featuredAlbum:
                if !albums.isEmpty {
                    let width = min(340, max(160, metrics.containerWidth - 2 * horizontalMargin))
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(albums) { album in albumShelfCard(album, width: width) }
                        }
                        .padding(.horizontal, horizontalMargin)
                    }
                }
            }
        }
    }

    private func compactAlbumRow(_ album: GroupedAlbum) -> some View {
        LibraryPageLink(.album(album.id)) {
            HStack(spacing: 12) {
                MobileArtworkImage(
                    artworkHash: album.artworkHash,
                    trackFilePath: album.artworkFallbackFilePath,
                    size: 44,
                    cornerRadius: 6,
                    cache: store.artworkCache
                )
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title.shownName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    Text(album.albumArtist.shownName)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .contextMenu { albumMenu(for: album) }
    }

    private func albumShelfCard(_ album: GroupedAlbum, width: CGFloat? = nil) -> some View {
        let albumCardWidth = width ?? self.albumCardWidth
        return LibraryPageLink(.album(album.id)) {
            VStack(alignment: .leading, spacing: 6) {
                MobileArtworkImage(
                    artworkHash: album.artworkHash,
                    trackFilePath: album.artworkFallbackFilePath,
                    size: albumCardWidth,
                    cornerRadius: 8,
                    cache: store.artworkCache
                )
                .frame(width: albumCardWidth, height: albumCardWidth)

                Text(album.title.shownName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                Text(album.albumArtist.shownName)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .frame(width: albumCardWidth, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.lift)
        .contextMenu { albumMenu(for: album) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(album.title.shownName) by \(album.albumArtist.shownName)")
    }

    private func compactTrackRow(
        track: Track,
        trailingText: String,
        progress: Double? = nil,
        onTap: @escaping () -> Void
    ) -> some View {
        let isPlayingThis = store.nowPlayingTrackID == track.id
        let trailingIsBelow = showsBelow(trailingText)
        return Button(action: onTap) {
            HStack(spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    ZStack {
                        MobileArtworkImage(
                            artworkHash: track.artworkHash,
                            trackFilePath: track.artworkFallbackFilePath,
                            size: 46,
                            cornerRadius: 6,
                            cache: store.artworkCache
                        )
                        .frame(width: 46, height: 46)

                        if isPlayingThis {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.45))
                                .frame(width: 46, height: 46)
                            Image(systemName: store.isPlaybackPlaying ? "waveform" : "pause.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .accessibilityHidden(true)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(progress != nil && !track.album.isEmpty ? track.album : track.displayTitle)
                        .font(.body.weight(isPlayingThis ? .semibold : .regular))
                        .foregroundStyle(isPlayingThis ? palette.accentColor : .primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    Text(progress != nil && !track.album.isEmpty
                         ? track.displayTitle
                         : (track.artistDisplay.isEmpty ? track.album : track.artistDisplay))
                        .font(palette.captionFont(.footnote, baseSize: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    if let progress {
                        ProgressView(value: progress).controlSize(.mini).tint(palette.accentColor)
                    }
                    if trailingIsBelow { trailingLabel(trailingText) }
                }

                Spacer(minLength: 8)

                if !trailingIsBelow {
                    trailingLabel(trailingText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .mobileDraggableTrack(track)
        .contextMenu { songMenu(for: track, onPlay: onTap) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(compactTrackAccessibilityLabel(track: track, trailingText: trailingText, isPlayingThis: isPlayingThis))
    }

    private func trailingLabel(_ text: String) -> some View {
        Text(text)
            .font(palette.captionFont(.footnote, baseSize: 13))
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    /// "12 Wiedergaben" beside the title would leave it a few letters on a narrow screen, and with the largest text
    /// sizes it would not fit on the screen at all.
    private func showsBelow(_ trailingText: String) -> Bool {
        if dynamicTypeSize.isAccessibilitySize { return true }
        guard trailingText.count > 8 else { return false }
        return metrics.containerWidth < 350 || dynamicTypeSize >= .xxLarge
    }

    private func compactTrackAccessibilityLabel(track: Track, trailingText: String, isPlayingThis: Bool) -> String {
        var parts: [String] = [track.displayTitle]
        let subtitle = track.artistDisplay.isEmpty ? track.album : track.artistDisplay
        if !subtitle.isEmpty { parts.append(subtitle) }
        parts.append(trailingText)
        if track.isLoved { parts.append(String(localized: "Loved")) }
        if isPlayingThis { parts.append(store.isPlaybackPlaying ? String(localized: "Playing") : String(localized: "Paused")) }
        return parts.joined(separator: ", ")
    }

    private func quietEmptyHint(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, horizontalMargin)
    }

    private static func moment(in phase: ScenePhase) -> Date { Date() }

    private var mobileTimeOfDayTitle: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return String(localized: "Morning Focus")
        case 11..<17: return String(localized: "Afternoon Energy")
        case 17..<22: return String(localized: "Evening Unwind")
        default: return String(localized: "Late-Night Chill")
        }
    }

    private var mobileTimeOfDayIcon: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return "sunrise"
        case 11..<17: return "sun.max"
        case 17..<22: return "sunset"
        default: return "moon.stars"
        }
    }

    private var mobileInstantMixesHeader: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                instantMixChip(title: String(localized: "Sonic Discover"), icon: "waveform") { discovery = .sonic }
                instantMixChip(title: String(localized: "Insights & Year in Review"), icon: "chart.bar") { discovery = .insights }

                instantMixChip(title: mobileTimeOfDayTitle, icon: mobileTimeOfDayIcon) {
                    let hour = Calendar.current.component(.hour, from: Date())
                    let title = mobileTimeOfDayTitle
                    let (energy, warmth): (Double, Double) = {
                        switch hour {
                        case 5..<11: return (0.55, 0.35)
                        case 11..<17: return (0.78, 0.60)
                        case 17..<22: return (0.42, 0.30)
                        default: return (0.22, 0.25)
                        }
                    }()
                    runOffMainMix(title: title) { tracks in
                        SonicJourneyEngine.moodMix(in: tracks, targetEnergy: energy, targetWarmth: warmth, limit: 35)
                    }
                }

                instantMixChip(title: String(localized: "Rediscover"), icon: "diamond") {
                    let cutoff = Date().addingTimeInterval(-30 * 86_400)
                    runOffMainMix(title: String(localized: "Rediscover")) { tracks in
                        var picks = tracks.filter {
                            ($0.lastPlayed == nil || ($0.lastPlayed ?? .distantFuture) < cutoff)
                                && ($0.isLoved || $0.rating >= 60 || $0.playCount >= 2)
                        }
                        if picks.count < 8 {
                            picks = SonicJourneyEngine.deepCuts(in: tracks, limit: 30)
                        }
                        if picks.isEmpty {
                            picks = Array(tracks.shuffled().prefix(25))
                        }
                        return Array(picks.shuffled().prefix(30))
                    }
                }

                instantMixChip(title: String(localized: "Heavy Rotation"), icon: "flame") {
                    runOffMainMix(title: String(localized: "Heavy Rotation")) { tracks in
                        let top = Array(
                            tracks
                                .filter { $0.playCount > 0 }
                                .sorted { ($0.playCount, $0.rating) > ($1.playCount, $1.rating) }
                                .prefix(35)
                        )
                        return top.isEmpty ? Array(tracks.prefix(25)) : top
                    }
                }

                if store.hasHiResTracks {
                    instantMixChip(title: String(localized: "Hi-Res"), icon: "hifispeaker") {
                        runOffMainMix(title: String(localized: "Hi-Res")) { tracks in
                            Array(tracks.filter { MobileLibraryStore.isEffectiveHiRes($0) }.shuffled().prefix(35))
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .contentMargins(.horizontal, horizontalMargin, for: .scrollContent)
    }

    private func instantMixChip(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            action()
        } label: {
            Label {
                Text(title)
            } icon: {
                if buildingMix == title {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon)
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(palette.primaryInk)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(palette.surfaceBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.separator.opacity(0.6), lineWidth: palette.hairlineWidth(displayScale: displayScale)))
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
    }
}

/// "Add to Playlist" and "Edit Tags" for the songs chosen on Home and in Search. The songs themselves open the sheet:
/// with a switch beside them that only the sheet reads, the first sheet of a page was built before it knew its songs.
struct ChosenSongSheets: ViewModifier {
    @Binding var trackIDs: [UUID]?
    @Binding var tracks: [Track]?
    let store: MobileLibraryStore

    func body(content: Content) -> some View {
        let chosenIDs = trackIDs
        let chosenTracks = tracks
        content
            .sheet(isPresented: Binding(get: { trackIDs != nil }, set: { if !$0 { trackIDs = nil } })) {
                if let chosenIDs {
                    AddToPlaylistSheet(trackIDs: chosenIDs, store: store)
                        .mobileSheetTheme()
                }
            }
            .sheet(isPresented: Binding(get: { tracks != nil }, set: { if !$0 { tracks = nil } })) {
                if let chosenTracks {
                    MobileTagEditorSheet(tracks: chosenTracks, store: store)
                        .mobileSheetTheme()
                }
            }
    }
}

extension MobilePinnedHomeSection {
    /// A title that was cleared gives way to the name of what is pinned, as in the other sections of Home.
    func shownTitle(named name: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? name : title
    }
}

/// A song on Home. A playlist may hold the same song twice, so the song alone does not name its place.
struct HomeSongRow: Identifiable {
    struct ID: Hashable {
        let song: UUID
        let copy: Int
    }

    let id: ID
    let index: Int
    let track: Track

    static func rows(of tracks: [Track]) -> [HomeSongRow] {
        var copies: [UUID: Int] = [:]
        return tracks.enumerated().map { index, track in
            let copy = copies[track.id, default: 0]
            copies[track.id] = copy + 1
            return HomeSongRow(id: ID(song: track.id, copy: copy), index: index, track: track)
        }
    }
}

/// An import goes on after its page was closed, so Home says how far it is and can stop it.
private struct HomeImportStatus: View {
    @ObservedObject var importer: MobileImportManager
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        if importer.isLongImport {
            ImportProgressRow(
                text: importer.importProgressText ?? String(localized: "Importing audio"),
                fraction: importer.importFraction,
                onStop: importer.canStopImport ? { importer.stopImport() } : nil
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, MobileDesignTokens.libraryMargin)
            .padding(.top, 8)
        }
    }
}

private struct HomeBookmarkChangeObserver: View {
    let playback: MobilePlaybackController
    let onChange: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onReceive(playback.$currentTrackBookmarks.dropFirst()) { _ in
                onChange()
            }
    }
}

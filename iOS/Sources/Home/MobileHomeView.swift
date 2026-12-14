import SonoKeepCore
import SwiftUI

/// Customizable Home view for SonoKeep on iPhone and iPad.
/// Renders user-ordered sections from `HomeSectionConfig` and presents a calm native empty state
/// when no local songs have been imported or synced yet.
public struct MobileHomeView: View {
    @ObservedObject private var store: MobileLibraryStore
    private let onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)?

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.iPadSelectSidebarDestination) private var selectSidebarDestination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.mobileStudio) private var studio
    @State private var showingSectionEditor = false
    @State private var queuePendingDeletion: SavedQueue?
    @State private var trackIDsForPlaylistPicker: [UUID] = []
    @State private var showingAddToPlaylist = false
    @State private var tracksForTagEditor: [Track] = []
    @State private var showingTagEditor = false
    @State private var pendingRemoval: SongRemoval?

    public init(
        store: MobileLibraryStore,
        onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)? = nil
    ) {
        self.store = store
        self.onOpenEmptyStateAction = onOpenEmptyStateAction
    }

    private var horizontalMargin: CGFloat {
        metrics.horizontalMargin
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
            ToolbarItem(placement: .topBarTrailing) { Button("Edit") { showingSectionEditor = true } }
        }
        .navigationBarTitleDisplayMode(.large)
        .sheet(isPresented: $showingSectionEditor) {
            HomeSectionEditorSheet(store: store)
                .mobileSheetTheme()
        }
        .sheet(isPresented: $showingAddToPlaylist) {
            AddToPlaylistSheet(trackIDs: trackIDsForPlaylistPicker, store: store)
                .mobileSheetTheme()
        }
        .sheet(isPresented: $showingTagEditor) {
            MobileTagEditorSheet(tracks: tracksForTagEditor, store: store)
                .mobileSheetTheme()
        }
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
            LazyVStack(alignment: .leading, spacing: 24) {
                if let errorMessage = store.lastErrorMessage {
                    MobileLibraryErrorBanner(
                        message: errorMessage,
                        onRetry: { Task { await store.reload() } },
                        onDismiss: { store.clearError() }
                    )
                    .padding(.horizontal, horizontalMargin)
                }

                let visible = store.homeConfig.visibleSections
                // M9: check only visible, valid smart-playlist pins so hidden or deleted pins
                // do not suppress the automatic smart playlists shelf.
                let hasVisibleValidPin = visible.contains { item in
                    if case .smartPlaylist(let id) = item.kind {
                        return store.smartPlaylist(by: id) != nil
                    }
                    return false
                }
                let showSmart = !store.smartPlaylists.isEmpty && (studio.value.smart == .show || (studio.value.smart == .automatic && !hasVisibleValidPin))
                if visible.isEmpty && !showSmart {
                    ContentUnavailableView {
                        Label("No Home Sections", systemImage: "rectangle.stack")
                    } description: {
                        Text("Choose sections to show on Home.")
                    } actions: {
                        Button("Customize Home") {
                            showingSectionEditor = true
                        }
                        .buttonStyle(.borderedProminent)
                        .mobileProminentButtonTint()
                        .mobilePointerHover(.highlight)
                    }
                    .padding(.top, 36)
                } else {
                    ForEach(visible) { item in
                        sectionView(for: item)
                    }

                    if showSmart { defaultSmartPlaylistsShelf }

                    let footerLayout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                        : AnyLayout(HStackLayout(spacing: 12))

                    footerLayout {
                        if !store.tracks.isEmpty {
                            Button {
                                store.play(tracks: store.tracks.shuffled(), startingAt: 0)
                            } label: {
                                Label("Shuffle Library", systemImage: "shuffle")
                                    .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                            .mobilePointerHover(.highlight)
                        }

                        Button {
                            showingSectionEditor = true
                        } label: {
                            Label("Customize Home", systemImage: "slider.horizontal.3")
                                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .mobilePointerHover(.highlight)
                    }
                    .padding(.horizontal, horizontalMargin)
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 16)
        }
        .background(palette.canvasBackground)
        .refreshable {
            await store.reload()
        }
    }

    @ViewBuilder
    private func sectionView(for item: HomeSectionItem) -> some View {
        switch item.kind {
        case .recentlyAdded:
            recentlyAddedSection(title: item.displayTitle)
        case .albums:
            albumsShelfSection(title: item.displayTitle)
        case .mostPlayed:
            mostPlayedSection(title: item.displayTitle)
        case .loved:
            lovedSection(title: item.displayTitle)
        case .thisTimeLastYear:
            thisTimeLastYearSection(title: item.displayTitle)
        case .smartPlaylist(let playlistID):
            smartPlaylistSection(playlistID: playlistID, fallbackTitle: item.displayTitle)
        case .genre(let genreName):
            genreSection(genreName: genreName, title: item.displayTitle)
        case .savedQueues:
            savedQueuesSection(title: item.displayTitle)
        }
    }

    // MARK: - Individual Home Sections

    private func recentlyAddedSection(title: String) -> some View {
        let albums = store.recentlyAddedAlbums(limit: 16)
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: title, subtitle: nil) {
                // M8: Push AlbumsGridView with initialSort: .recentlyAdded directly on both iPhone
                // and iPad so "See All" preserves the Recently Added ordering instead of jumping
                // to generic artist-sorted Albums on iPad.
                NavigationLink {
                    AlbumsGridView(store: store, initialSort: .recentlyAdded)
                } label: {
                    Text("See All")
                        .font(.subheadline)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .mobilePointerHover(.highlight)
            }

            if albums.isEmpty {
                quietEmptyHint("Recently imported albums will appear here.")
            } else {
                albumShelf(albums)
            }
        }
    }

    @ViewBuilder
    private func albumsShelfSection(title: String) -> some View {
        let albums = Array(store.groupedAlbums.prefix(16))
        let recentlyAddedIsVisible = store.homeConfig.visibleSections.contains { $0.kind == .recentlyAdded }
        let duplicatesRecent = recentlyAddedIsVisible && albums.map(\.id) == store.recentlyAddedAlbums(limit: 16).map(\.id)
        // Hide Albums shelf when it would simply mirror Recently Added verbatim
        if !albums.isEmpty && !duplicatesRecent {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: nil) {
                    seeAllDestinationButton(sidebarDestination: .library(.albums)) {
                        AlbumsGridView(store: store)
                    }
                }

                albumShelf(albums)
            }
        }
    }

    @ViewBuilder
    private func mostPlayedSection(title: String) -> some View {
        let topTracks = store.mostPlayedTracks(limit: 8)
        if !topTracks.isEmpty {
            let totalPlays = store.playHistoryStats.totalPlays
            let statsSubtitle: String? = totalPlays > 0
                ? "\(totalPlays) \(totalPlays == 1 ? "play" : "plays") on this device"
                : nil
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: statsSubtitle) {
                    sectionTrailingButton("Play All") {
                        store.play(tracks: topTracks, startingAt: 0)
                    }
                }

                adaptiveCardList(items: topTracks, dividerLeading: 72) { index, track in
                    compactTrackRow(
                        track: track,
                        trailingText: "\(track.playCount) \(track.playCount == 1 ? "play" : "plays")"
                    ) {
                        store.play(tracks: topTracks, startingAt: index)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func lovedSection(title: String) -> some View {
        let loved = store.lovedTracks(limit: 12)
        if !loved.isEmpty {
            let shown = Array(loved.prefix(6))
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: nil) {
                    sectionTrailingButton("Play All") {
                        store.play(tracks: loved, startingAt: 0)
                    }
                }

                adaptiveCardList(items: shown, dividerLeading: 72) { index, track in
                    compactTrackRow(
                        track: track,
                        trailingText: MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)
                    ) {
                        store.play(tracks: loved, startingAt: index)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func thisTimeLastYearSection(title: String) -> some View {
        let tracks = store.thisTimeLastYearTracks
        if !tracks.isEmpty {
            let shown = Array(tracks.prefix(6))
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: nil) {
                    sectionTrailingButton("Play All") {
                        store.play(tracks: tracks, startingAt: 0)
                    }
                }

                adaptiveCardList(items: shown, dividerLeading: 72) { index, track in
                    compactTrackRow(
                        track: track,
                        trailingText: MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)
                    ) {
                        store.play(tracks: tracks, startingAt: index)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func smartPlaylistSection(playlistID: UUID, fallbackTitle: String) -> some View {
        if let playlist = store.smartPlaylist(by: playlistID) {
            let matching = store.tracks(for: playlist)
            let shown = Array(matching.prefix(usesTwoColumnGrid ? 6 : 5))
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(
                    title: playlist.name,
                    subtitle: MobileLibraryFormatting.songCountLabel(matching.count)
                ) {
                    NavigationLink {
                        SmartPlaylistDetailView(playlistID: playlist.id, store: store)
                    } label: {
                        Text("Open")
                            .font(.subheadline)
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .mobilePointerHover(.highlight)
                }

                if matching.isEmpty {
                    quietEmptyHint("No songs currently match this smart playlist.")
                } else {
                    adaptiveCardList(items: shown, dividerLeading: 72) { index, track in
                        compactTrackRow(
                            track: track,
                            trailingText: MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)
                        ) {
                            store.play(tracks: matching, startingAt: index)
                        }
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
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
                Menu("Relink") {
                    ForEach(store.smartPlaylists) { playlist in
                        Button(playlist.name) {
                            var updated = store.homeConfig
                            if let index = updated.sections.firstIndex(where: { $0.kind == .smartPlaylist(playlistID) }) {
                                updated.sections[index] = HomeSectionItem(kind: .smartPlaylist(playlist.id), customTitle: playlist.name)
                                store.updateHomeConfig(HomeSectionConfig(sections: updated.sections))
                            }
                        }
                    }
                }.padding(.horizontal, horizontalMargin).disabled(store.smartPlaylists.isEmpty)
            }
        }
    }

    private func genreSection(genreName: String, title: String) -> some View {
        let albums = store.albums(inGenre: genreName)
        let genreTracks = store.tracks(inGenre: genreName)
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader(
                title: title,
                subtitle: MobileLibraryFormatting.songCountLabel(genreTracks.count)
            ) {
                if !genreTracks.isEmpty {
                    sectionTrailingButton("Play All") {
                        store.play(tracks: genreTracks, startingAt: 0)
                    }
                }
            }

            if albums.isEmpty {
                quietEmptyHint("No albums tagged with \(genreName).")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums.prefix(16)) { album in
                            albumShelfCard(album)
                        }
                    }
                    .padding(.horizontal, horizontalMargin)
                }
            }
        }
    }

    @ViewBuilder
    private func savedQueuesSection(title: String) -> some View {
        let queues = store.savedQueues
        if !queues.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: nil) { EmptyView() }

                adaptiveCardList(items: queues, dividerLeading: 62) { _, queue in
                    Button {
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
                            store.activateSavedQueue(queue)
                        } label: {
                            Label("Resume Queue", systemImage: "play")
                        }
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
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: "Smart Playlists", subtitle: nil) {
                seeAllDestinationButton(sidebarDestination: .library(.playlists)) {
                    PlaylistsView(store: store)
                }
            }

            adaptiveCardList(items: shown, dividerLeading: 58) { _, playlist in
                let count = store.tracks(for: playlist).count
                NavigationLink {
                    SmartPlaylistDetailView(playlistID: playlist.id, store: store)
                } label: {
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
                Text("See All")
                    .font(.subheadline)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .mobilePointerHover(.highlight)
        }
    }

    private func sectionTrailingButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .mobilePointerHover(.highlight)
    }

    private func sectionHeader<Trailing: View>(
        title: String,
        subtitle: String?,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center) {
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
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, horizontalMargin)
    }

    @ViewBuilder private func albumShelf(_ albums: [GroupedAlbum]) -> some View {
        switch studio.value.shelf {
        case .standard:
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in albumShelfCard(album) }
                }.padding(.horizontal, horizontalMargin)
            }
        case .compactRows:
            LazyVStack(alignment: .leading) {
                ForEach(albums.prefix(6)) { album in
                    NavigationLink { AlbumDetailView(albumID: album.id, store: store) } label: {
                        HStack {
                            MobileArtworkImage(artworkHash: album.artworkHash, trackFilePath: album.tracks.first?.filePath, size: 44)
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading) {
                                Text(album.title).font(.headline)
                                Text(album.albumArtist).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, horizontalMargin)
        case .sleeveGrid:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 12)], spacing: 14) {
                ForEach(albums.prefix(8)) { album in albumShelfCard(album, width: 128) }
            }.padding(.horizontal, horizontalMargin)
        case .featuredAlbum:
            if let first = albums.first {
                albumShelfCard(first, width: min(340, max(160, metrics.containerWidth - 2 * horizontalMargin)))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func albumShelfCard(_ album: GroupedAlbum, width: CGFloat? = nil) -> some View {
        let albumCardWidth = width ?? self.albumCardWidth
        return
        NavigationLink {
            AlbumDetailView(albumID: album.id, store: store)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                MobileArtworkImage(
                    artworkHash: album.artworkHash,
                    trackFilePath: album.tracks.first?.filePath,
                    size: albumCardWidth,
                    cornerRadius: 8,
                    cache: store.artworkCache
                )
                .frame(width: albumCardWidth, height: albumCardWidth)

                Text(album.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                Text(album.albumArtist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .frame(width: albumCardWidth, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.lift)
        .contextMenu {
            Button {
                store.playAlbum(album, shuffled: false)
            } label: {
                Label("Play", systemImage: "play")
            }
            Button {
                store.playAlbum(album, shuffled: true)
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            Button {
                store.playNext(album.tracks)
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
            Button {
                store.addToQueue(album.tracks)
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
            } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(album.title) by \(album.albumArtist)")
    }

    private func compactTrackRow(
        track: Track,
        trailingText: String,
        onTap: @escaping () -> Void
    ) -> some View {
        let isPlayingThis = store.nowPlayingTrackID == track.id
        return Button(action: onTap) {
            HStack(spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    ZStack {
                        MobileArtworkImage(
                            artworkHash: track.artworkHash,
                            trackFilePath: track.filePath,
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
                    Text(track.displayTitle)
                        .font(.body)
                        .foregroundStyle(isPlayingThis ? palette.accentColor : .primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    Text(track.artistDisplay.isEmpty ? track.album : track.artistDisplay)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }

                Spacer(minLength: 8)

                Text(trailingText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .mobileDraggableTrack(track)
        .contextMenu {
            MobileTrackActionsMenuContent(
                track: track,
                store: store,
                onPlay: onTap,
                onAddToPlaylist: { ids in
                    trackIDsForPlaylistPicker = ids
                    showingAddToPlaylist = true
                },
                onEditTags: { tracks in
                    tracksForTagEditor = tracks
                    showingTagEditor = true
                },
                onRequestRemoval: { removal in
                    pendingRemoval = removal
                }
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(compactTrackAccessibilityLabel(track: track, trailingText: trailingText, isPlayingThis: isPlayingThis))
    }

    private func compactTrackAccessibilityLabel(track: Track, trailingText: String, isPlayingThis: Bool) -> String {
        var parts: [String] = [track.displayTitle]
        let subtitle = track.artistDisplay.isEmpty ? track.album : track.artistDisplay
        if !subtitle.isEmpty { parts.append(subtitle) }
        parts.append(trailingText)
        if track.isLoved { parts.append("Loved") }
        if isPlayingThis { parts.append(store.isPlaybackPlaying ? "Playing" : "Paused") }
        return parts.joined(separator: ", ")
    }

    private func quietEmptyHint(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, horizontalMargin)
    }
}

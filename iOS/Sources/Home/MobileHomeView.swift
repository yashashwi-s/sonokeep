import SonoKeepCore
import SwiftUI

/// Customizable Home view for SonoKeep on iPhone and iPad.
/// Renders user-ordered sections from `HomeSectionConfig` and presents a calm native empty state
/// when no local tracks have been imported or synced yet.
public struct MobileHomeView: View {
    @ObservedObject private var store: MobileLibraryStore
    private let onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showingSectionEditor = false
    @State private var queuePendingDeletion: SavedQueue?

    public init(
        store: MobileLibraryStore,
        onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)? = nil
    ) {
        self.store = store
        self.onOpenEmptyStateAction = onOpenEmptyStateAction
    }

    private var albumCardWidth: CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return 190 }
        return horizontalSizeClass == .regular ? 182 : 156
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
        .navigationBarTitleDisplayMode(.large)
        .sheet(isPresented: $showingSectionEditor) {
            HomeSectionEditorSheet(store: store)
        }
        .confirmationDialog(
            "Delete Saved Queue",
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
            if store.tracks.isEmpty && !store.isLoading {
                await store.reload()
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        ScrollView {
            VStack(spacing: 24) {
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
                        Label("From your Mac", systemImage: "laptopcomputer.and.iphone")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        onOpenEmptyStateAction?(.fromFiles)
                    } label: {
                        Label("From Files", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        onOpenEmptyStateAction?(.trySampleMusic)
                    } label: {
                        Label("Try sample music", systemImage: "music.note")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .frame(maxWidth: 340)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
    }

    // MARK: - Home Content

    private var homeScrollContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                let visible = store.homeConfig.visibleSections
                if visible.isEmpty {
                    ContentUnavailableView {
                        Label("No Home Sections", systemImage: "rectangle.stack")
                    } description: {
                        Text("Choose sections to show on Home.")
                    } actions: {
                        Button("Customize Home") {
                            showingSectionEditor = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 36)
                } else {
                    ForEach(visible) { item in
                        sectionView(for: item)
                    }

                    // Surface Smart Playlists cleanly by default when present and none are explicitly pinned yet.
                    if !store.smartPlaylists.isEmpty && !visible.contains(where: {
                        if case .smartPlaylist = $0.kind { return true }
                        return false
                    }) {
                        defaultSmartPlaylistsShelf
                    }

                    HStack(spacing: 12) {
                        if !store.tracks.isEmpty {
                            Button {
                                store.play(tracks: store.tracks.shuffled(), startingAt: 0)
                            } label: {
                                Label("Shuffle Library", systemImage: "shuffle")
                            }
                            .buttonStyle(.bordered)
                        }

                        Button {
                            showingSectionEditor = true
                        } label: {
                            Label("Customize Home", systemImage: "slider.horizontal.3")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 16)
        }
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
                NavigationLink {
                    AlbumsGridView(store: store, initialSort: .recentlyAdded)
                } label: {
                    Text("See All")
                        .font(.subheadline)
                }
            }

            if albums.isEmpty {
                quietEmptyHint("Recently imported albums will appear here.")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in
                            albumShelfCard(album)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    @ViewBuilder
    private func albumsShelfSection(title: String) -> some View {
        let albums = Array(store.groupedAlbums.prefix(16))
        let recentIDs = store.recentlyAddedAlbums(limit: 16).map(\.id)
        let recentlyAddedIsVisible = store.homeConfig.visibleSections.contains { $0.kind == .recentlyAdded }
        // Hide Albums shelf when it would simply mirror Recently Added verbatim
        if !albums.isEmpty && !(recentlyAddedIsVisible && albums.map(\.id) == recentIDs) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: nil) {
                    NavigationLink {
                        AlbumsGridView(store: store)
                    } label: {
                        Text("See All")
                            .font(.subheadline)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in
                            albumShelfCard(album)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    @ViewBuilder
    private func mostPlayedSection(title: String) -> some View {
        let topTracks = store.mostPlayedTracks(limit: 8)
        if !topTracks.isEmpty {
            let statsSubtitle: String? = store.playHistoryStats.totalPlays > 0
                ? "\(store.playHistoryStats.totalPlays) plays on this device"
                : nil
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: statsSubtitle) {
                    Button("Play All") {
                        store.play(tracks: topTracks, startingAt: 0)
                    }
                    .font(.subheadline)
                }

                VStack(spacing: 0) {
                    ForEach(Array(topTracks.enumerated()), id: \.element.id) { index, track in
                        compactTrackRow(
                            track: track,
                            trailingText: "\(track.playCount) \(track.playCount == 1 ? "play" : "plays")"
                        ) {
                            store.play(tracks: topTracks, startingAt: index)
                        }
                        if index < topTracks.count - 1 {
                            Divider().padding(.leading, 72)
                        }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private func lovedSection(title: String) -> some View {
        let loved = store.lovedTracks(limit: 12)
        if !loved.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: nil) {
                    Button("Play All") {
                        store.play(tracks: loved, startingAt: 0)
                    }
                    .font(.subheadline)
                }

                VStack(spacing: 0) {
                    ForEach(Array(loved.prefix(6).enumerated()), id: \.element.id) { index, track in
                        compactTrackRow(
                            track: track,
                            trailingText: MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)
                        ) {
                            store.play(tracks: loved, startingAt: index)
                        }
                        if index < min(6, loved.count) - 1 {
                            Divider().padding(.leading, 72)
                        }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private func thisTimeLastYearSection(title: String) -> some View {
        let tracks = store.thisTimeLastYearTracks
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(title: title, subtitle: nil) {
                    Button("Play All") {
                        store.play(tracks: tracks, startingAt: 0)
                    }
                    .font(.subheadline)
                }

                VStack(spacing: 0) {
                    ForEach(Array(tracks.prefix(6).enumerated()), id: \.element.id) { index, track in
                        compactTrackRow(
                            track: track,
                            trailingText: MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)
                        ) {
                            store.play(tracks: tracks, startingAt: index)
                        }
                        if index < min(6, tracks.count) - 1 {
                            Divider().padding(.leading, 72)
                        }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private func smartPlaylistSection(playlistID: UUID, fallbackTitle: String) -> some View {
        if let playlist = store.smartPlaylist(by: playlistID) {
            let matching = store.tracks(for: playlist)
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
                    }
                }

                if matching.isEmpty {
                    quietEmptyHint("No songs currently match this smart playlist.")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(matching.prefix(5).enumerated()), id: \.element.id) { index, track in
                            compactTrackRow(
                                track: track,
                                trailingText: MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)
                            ) {
                                store.play(tracks: matching, startingAt: index)
                            }
                            if index < min(5, matching.count) - 1 {
                                Divider().padding(.leading, 72)
                            }
                        }
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader(title: fallbackTitle, subtitle: nil) { EmptyView() }
                quietEmptyHint("This smart playlist is no longer in your library.")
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
                    Button("Play All") {
                        store.play(tracks: genreTracks, startingAt: 0)
                    }
                    .font(.subheadline)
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
                    .padding(.horizontal, 16)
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

                VStack(spacing: 0) {
                    ForEach(Array(queues.enumerated()), id: \.element.id) { index, queue in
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
                                        .lineLimit(1)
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
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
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

                        if index < queues.count - 1 {
                            Divider().padding(.leading, 62)
                        }
                    }
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
    }

    private var defaultSmartPlaylistsShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: "Smart Playlists", subtitle: nil) {
                NavigationLink {
                    PlaylistsView(store: store)
                } label: {
                    Text("See All")
                        .font(.subheadline)
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(store.smartPlaylists.prefix(5).enumerated()), id: \.element.id) { index, playlist in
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
                                    .lineLimit(1)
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
                    }
                    .buttonStyle(.plain)

                    if index < min(5, store.smartPlaylists.count) - 1 {
                        Divider().padding(.leading, 58)
                    }
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Reusable Section Subviews

    private func sectionHeader<Trailing: View>(
        title: String,
        subtitle: String?,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 16)
    }

    private func albumShelfCard(_ album: GroupedAlbum) -> some View {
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
                    .lineLimit(1)

                Text(album.albumArtist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: albumCardWidth, alignment: .leading)
        }
        .buttonStyle(.plain)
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
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
            Button {
                store.addToQueue(album.tracks)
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
        Button(action: onTap) {
            HStack(spacing: 12) {
                MobileArtworkImage(
                    artworkHash: track.artworkHash,
                    trackFilePath: track.filePath,
                    size: 46,
                    cornerRadius: 6,
                    cache: store.artworkCache
                )
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.displayTitle)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(track.artistDisplay.isEmpty ? track.album : track.artistDisplay)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(trailingText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                onTap()
            } label: {
                Label("Play", systemImage: "play")
            }
            Button {
                store.playNext([track])
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
            Button {
                store.addToQueue([track])
            } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
            Button {
                Task { await store.toggleLoved(for: track) }
            } label: {
                Label(track.isLoved ? "Remove Love" : "Love", systemImage: track.isLoved ? "heart.slash" : "heart")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(track.displayTitle), \(track.artistDisplay), \(trailingText)")
    }

    private func quietEmptyHint(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
    }
}

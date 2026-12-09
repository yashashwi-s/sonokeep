import SonoKeepCore
import SwiftUI

public enum MobileSongSortOption: String, CaseIterable, Identifiable, Sendable {
    case title
    case artist
    case album
    case recentlyAdded
    case mostPlayed
    case rating
    case duration

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .recentlyAdded: return "Recently Added"
        case .mostPlayed: return "Most Played"
        case .rating: return "Rating"
        case .duration: return "Duration"
        }
    }
}

public enum MobileSongFilterOption: String, CaseIterable, Identifiable, Sendable {
    case all
    case loved
    case lossless

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All Songs"
        case .loved: return "Loved"
        case .lossless: return "Lossless"
        }
    }
}

/// Fast `List` of library songs with sort menu, filter menu, and native multi-select batch tag editing & playlists.
public struct SongsListView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var sortOption: MobileSongSortOption = .title
    @State private var sortAscending: Bool = true
    @State private var tableSortOrder: [KeyPathComparator<Track>] = [KeyPathComparator(\Track.displayTitle, order: .forward)]
    @State private var filterOption: MobileSongFilterOption = .all
    @State private var isSelecting: Bool = false
    @State private var selectedTrackIDs: Set<UUID> = []

    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var tracksPendingDeletion: [Track]?

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var displayedTracks: [Track] {
        let filtered: [Track]
        switch filterOption {
        case .all:
            filtered = store.tracks
        case .loved:
            filtered = store.tracks.filter(\.isLoved)
        case .lossless:
            filtered = store.tracks.filter { $0.isLossless || $0.format.isLossless }
        }

        return filtered.sorted { lhs, rhs in
            let ascendingResult: Bool
            switch sortOption {
            case .title:
                let c = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
                ascendingResult = c == .orderedSame
                    ? lhs.artistDisplay.localizedStandardCompare(rhs.artistDisplay) == .orderedAscending
                    : c == .orderedAscending
            case .artist:
                let c = lhs.artistDisplay.localizedStandardCompare(rhs.artistDisplay)
                ascendingResult = c == .orderedSame
                    ? lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
                    : c == .orderedAscending
            case .album:
                let c = lhs.album.localizedStandardCompare(rhs.album)
                if c != .orderedSame {
                    ascendingResult = c == .orderedAscending
                } else {
                    let d1 = lhs.discNumber ?? 1
                    let d2 = rhs.discNumber ?? 1
                    if d1 != d2 {
                        ascendingResult = d1 < d2
                    } else {
                        ascendingResult = (lhs.trackNumber ?? Int.max) < (rhs.trackNumber ?? Int.max)
                    }
                }
            case .recentlyAdded:
                ascendingResult = lhs.dateAdded < rhs.dateAdded
            case .mostPlayed:
                ascendingResult = lhs.playCount < rhs.playCount
            case .rating:
                ascendingResult = lhs.rating < rhs.rating
            case .duration:
                ascendingResult = lhs.effectiveDurationSeconds < rhs.effectiveDurationSeconds
            }
            return sortAscending ? ascendingResult : !ascendingResult
        }
    }

    private var selectedTracks: [Track] {
        displayedTracks.filter { selectedTrackIDs.contains($0.id) }
    }

    public var body: some View {
        let items = displayedTracks

        Group {
            if items.isEmpty {
                ContentUnavailableView(
                    filterOption == .all ? "No Songs" : "No Matching Songs",
                    systemImage: "music.note",
                    description: Text(filterOption == .all
                        ? "Songs you sync or import will appear here."
                        : "No songs match the current filter.")
                )
            } else if horizontalSizeClass == .regular && !isSelecting {
                iPadSongsTable(items: items)
            } else {
                List(selection: isSelecting ? $selectedTrackIDs : .constant(Set<UUID>())) {
                    if !isSelecting {
                        HStack(spacing: 12) {
                            Button {
                                store.play(tracks: items, startingAt: 0)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)

                            Button {
                                store.play(tracks: items.shuffled(), startingAt: 0)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                        .listRowSeparator(.hidden)
                    }

                    ForEach(Array(items.enumerated()), id: \.element.id) { index, track in
                        songRow(track: track, index: index, list: items)
                            .tag(track.id)
                    }
                }
                .listStyle(.plain)
                .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
            }
        }
        .navigationTitle("Songs")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isSelecting {
                    Menu {
                        Picker("Filter", selection: $filterOption) {
                            ForEach(MobileSongFilterOption.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        if horizontalSizeClass != .regular {
                            Divider()
                            Picker("Sort By", selection: $sortOption) {
                                ForEach(MobileSongSortOption.allCases) { option in
                                    Text(option.title).tag(option)
                                }
                            }
                            Divider()
                            Button {
                                sortAscending.toggle()
                            } label: {
                                Label(
                                    sortAscending ? "Sort Descending" : "Sort Ascending",
                                    systemImage: sortAscending ? "arrow.down" : "arrow.up"
                                )
                            }
                        }
                    } label: {
                        Label(
                            horizontalSizeClass == .regular ? "Filter" : "Sort and Filter",
                            systemImage: horizontalSizeClass == .regular ? "line.3.horizontal.decrease.circle" : "arrow.up.arrow.down"
                        )
                    }
                    .accessibilityLabel(horizontalSizeClass == .regular ? "Filter songs" : "Sort and filter songs")
                }

                Button(isSelecting ? "Done" : "Select") {
                    isSelecting.toggle()
                    if !isSelecting {
                        selectedTrackIDs.removeAll()
                    }
                }
            }

            if isSelecting {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        let chosen = selectedTracks
                        guard !chosen.isEmpty else { return }
                        tracksToEditTags = chosen
                    } label: {
                        Label("Edit Tags", systemImage: "tag")
                    }
                    .disabled(selectedTrackIDs.isEmpty)

                    Spacer()

                    Button {
                        let ids = selectedTracks.map(\.id)
                        guard !ids.isEmpty else { return }
                        trackIDsToAddToPlaylist = ids
                    } label: {
                        Label("Add to Playlist", systemImage: "text.badge.plus")
                    }
                    .disabled(selectedTrackIDs.isEmpty)

                    Spacer()

                    Button(role: .destructive) {
                        let chosen = selectedTracks
                        guard !chosen.isEmpty else { return }
                        tracksPendingDeletion = chosen
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .disabled(selectedTrackIDs.isEmpty)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { tracksToEditTags != nil },
            set: { if !$0 { tracksToEditTags = nil } }
        )) {
            if let chosen = tracksToEditTags {
                MobileTagEditorSheet(tracks: chosen, store: store)
            }
        }
        .sheet(isPresented: Binding(
            get: { trackIDsToAddToPlaylist != nil },
            set: { if !$0 { trackIDsToAddToPlaylist = nil } }
        )) {
            if let ids = trackIDsToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store)
            }
        }
        .confirmationDialog(
            "Delete Songs from Library",
            isPresented: Binding(
                get: { tracksPendingDeletion != nil },
                set: { if !$0 { tracksPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let targets = tracksPendingDeletion {
                Button("Delete \(MobileLibraryFormatting.songCountLabel(targets.count))", role: .destructive) {
                    Task {
                        try? await store.deleteTracks(ids: targets.map(\.id), removeManagedLocalFiles: true)
                        selectedTrackIDs.removeAll()
                    }
                    tracksPendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) {
                tracksPendingDeletion = nil
            }
        } message: {
            if let targets = tracksPendingDeletion {
                Text("Remove \(MobileLibraryFormatting.songCountLabel(targets.count)) from this device. Files on your Mac are not deleted.")
            }
        }
    }

    private func iPadSongsTable(items: [Track]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    store.play(tracks: items, startingAt: 0)
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    store.play(tracks: items.shuffled(), startingAt: 0)
                } label: {
                    Label("Shuffle", systemImage: "shuffle")
                }
                .buttonStyle(.bordered)

                Spacer()

                Text(MobileLibraryFormatting.songCountLabel(items.count))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            Divider()

            Table(items, sortOrder: $tableSortOrder) {
                TableColumn("Title", value: \.displayTitle) { track in
                    let isPlayingThis = store.nowPlayingTrackID == track.id
                    Button {
                        if let idx = items.firstIndex(where: { $0.id == track.id }) {
                            store.play(tracks: items, startingAt: idx)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                MobileArtworkImage(
                                    artworkHash: track.artworkHash,
                                    trackFilePath: track.filePath,
                                    size: 32,
                                    cornerRadius: 4,
                                    cache: store.artworkCache
                                )
                                .frame(width: 32, height: 32)

                                if isPlayingThis {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.black.opacity(0.45))
                                        .frame(width: 32, height: 32)
                                    Image(systemName: store.isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .accessibilityHidden(true)

                            Text(track.displayTitle)
                                .font(.body.weight(isPlayingThis ? .semibold : .regular))
                                .foregroundStyle(isPlayingThis ? Color.accentColor : Color.primary)
                                .lineLimit(1)

                            if track.isLoved {
                                Image(systemName: "heart.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .width(min: 190, ideal: 280)

                TableColumn("Artist", value: \.artistDisplay) { track in
                    Text(track.artistDisplay)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                        .lineLimit(1)
                }
                .width(min: 110, ideal: 160)

                TableColumn("Album", value: \.album) { track in
                    Text(track.album)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                        .lineLimit(1)
                }
                .width(min: 110, ideal: 150)

                TableColumn("Time", value: \.effectiveDurationSeconds) { track in
                    HStack(spacing: 8) {
                        Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                        songRowActionMenu(track: track, index: items.firstIndex(where: { $0.id == track.id }) ?? 0, list: items)
                    }
                }
                .width(min: 76, ideal: 92, max: 108)
            }
            .onChange(of: tableSortOrder) { _, nextOrder in
                guard let primary = nextOrder.first else { return }
                sortAscending = (primary.order == .forward)
                switch primary.keyPath {
                case \Track.displayTitle: sortOption = .title
                case \Track.artistDisplay: sortOption = .artist
                case \Track.album: sortOption = .album
                case \Track.effectiveDurationSeconds: sortOption = .duration
                default: break
                }
            }
        }
    }

    private func songRowActionMenu(track: Track, index: Int, list: [Track]) -> some View {
        Menu {
            Button {
                store.play(tracks: list, startingAt: index)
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
                trackIDsToAddToPlaylist = [track.id]
            } label: {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
            Divider()
            Button {
                Task { await store.toggleLoved(for: track) }
            } label: {
                Label(track.isLoved ? "Remove Love" : "Love", systemImage: track.isLoved ? "heart.slash" : "heart")
            }
            MobileStarRatingMenu(currentRating: track.rating) { stars in
                Task { await store.setStarRating(stars, for: [track.id]) }
            }
            Button {
                tracksToEditTags = [track]
            } label: {
                Label("Edit Tags", systemImage: "tag")
            }
            Divider()
            Button(role: .destructive) {
                tracksPendingDeletion = [track]
            } label: {
                Label("Delete from Library", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        }
        .accessibilityLabel("More actions for \(track.displayTitle)")
    }

    private func songRow(track: Track, index: Int, list: [Track]) -> some View {
        let isPlayingThis = store.nowPlayingTrackID == track.id
        return HStack(spacing: 12) {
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
                        .fill(Color.black.opacity(0.42))
                        .frame(width: 46, height: 46)
                    Image(systemName: store.isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle)
                    .font(.body.weight(isPlayingThis ? .semibold : .regular))
                    .foregroundStyle(isPlayingThis ? Color.accentColor : Color.primary)
                    .lineLimit(1)

                let subtitle = [track.artistDisplay, track.album]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if track.isLoved {
                Image(systemName: "heart.fill")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Loved")
            }

            Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            if !isSelecting {
                songRowActionMenu(track: track, index: index, list: list)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                if selectedTrackIDs.contains(track.id) {
                    selectedTrackIDs.remove(track.id)
                } else {
                    selectedTrackIDs.insert(track.id)
                }
            } else {
                store.play(tracks: list, startingAt: index)
            }
        }
        .contextMenu {
            Button {
                store.play(tracks: list, startingAt: index)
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
                trackIDsToAddToPlaylist = [track.id]
            } label: {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
            Divider()
            Button {
                Task { await store.toggleLoved(for: track) }
            } label: {
                Label(track.isLoved ? "Remove Love" : "Love", systemImage: track.isLoved ? "heart.slash" : "heart")
            }
            MobileStarRatingMenu(currentRating: track.rating) { stars in
                Task { await store.setStarRating(stars, for: [track.id]) }
            }
            Button {
                tracksToEditTags = [track]
            } label: {
                Label("Edit Tags", systemImage: "tag")
            }
            Divider()
            Button(role: .destructive) {
                tracksPendingDeletion = [track]
            } label: {
                Label("Delete from Library", systemImage: "trash")
            }
        }
    }
}

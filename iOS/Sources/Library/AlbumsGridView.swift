import SonoKeepCore
import SwiftUI

/// Release-type filter for `AlbumsGridView`, separating Albums, EPs, Singles, and Compilations.
public enum MobileAlbumReleaseFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case album
    case ep
    case single
    case compilation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .album: return "Full Albums"
        case .ep: return "EPs"
        case .single: return "Singles"
        case .compilation: return "Compilations"
        }
    }

    public func matches(_ album: GroupedAlbum) -> Bool {
        switch self {
        case .all: return true
        case .album: return album.releaseType == .album
        case .ep: return album.releaseType == .ep
        case .single: return album.releaseType == .single
        case .compilation: return album.releaseType == .compilation
        }
    }
}

public enum MobileAlbumSortOption: String, CaseIterable, Identifiable, Sendable {
    case artist
    case title
    case yearNewest
    case yearOldest
    case recentlyAdded

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .artist: return "Album Artist"
        case .title: return "Title"
        case .yearNewest: return "Year (Newest)"
        case .yearOldest: return "Year (Oldest)"
        case .recentlyAdded: return "Recently Added"
        }
    }
}

/// High-frame-rate `LazyVGrid` of grouped albums using off-main-thread downscaled `MobileArtworkImage`.
public struct AlbumsGridView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var filter: MobileAlbumReleaseFilter
    @State private var sortOption: MobileAlbumSortOption
    @State private var albumToEditTags: GroupedAlbum?
    @State private var albumToAddToPlaylist: GroupedAlbum?
    @State private var albumPendingDeletion: GroupedAlbum?

    public init(
        store: MobileLibraryStore,
        initialFilter: MobileAlbumReleaseFilter = .all,
        initialSort: MobileAlbumSortOption = .artist
    ) {
        self.store = store
        _filter = State(initialValue: initialFilter)
        _sortOption = State(initialValue: initialSort)
    }

    private var filteredAlbums: [GroupedAlbum] {
        let base = store.groupedAlbums.filter { filter.matches($0) }
        switch sortOption {
        case .artist:
            return base.sorted { lhs, rhs in
                let c = lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
                if c != .orderedSame { return c == .orderedAscending }
                let y1 = lhs.year ?? Int.max
                let y2 = rhs.year ?? Int.max
                if y1 != y2 { return y1 < y2 }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .title:
            return base.sorted { lhs, rhs in
                let c = lhs.title.localizedStandardCompare(rhs.title)
                if c != .orderedSame { return c == .orderedAscending }
                return lhs.albumArtist.localizedStandardCompare(rhs.albumArtist) == .orderedAscending
            }
        case .yearNewest:
            return base.sorted { lhs, rhs in
                let y1 = lhs.year ?? Int.min
                let y2 = rhs.year ?? Int.min
                if y1 != y2 { return y1 > y2 }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .yearOldest:
            return base.sorted { lhs, rhs in
                let y1 = lhs.year ?? Int.max
                let y2 = rhs.year ?? Int.max
                if y1 != y2 { return y1 < y2 }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .recentlyAdded:
            return base.sorted { lhs, rhs in
                let d1 = lhs.tracks.map(\.dateAdded).max() ?? .distantPast
                let d2 = rhs.tracks.map(\.dateAdded).max() ?? .distantPast
                if d1 != d2 { return d1 > d2 }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
    }

    private var gridColumns: [GridItem] {
        let minWidth: CGFloat = dynamicTypeSize.isAccessibilitySize ? 220 : 154
        return [GridItem(.adaptive(minimum: minWidth, maximum: 240), spacing: 16, alignment: .top)]
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                releaseTypeFilterBar

                let items = filteredAlbums
                if items.isEmpty {
                    ContentUnavailableView(
                        "No \(filter.title)",
                        systemImage: "square.stack",
                        description: Text(filter == .all
                            ? "Albums you sync or import will appear here."
                            : "No releases classified under \(filter.title).")
                    )
                    .padding(.top, 44)
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 20) {
                        ForEach(items) { album in
                            albumGridCell(album)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
            }
            .padding(.top, 8)
        }
        .navigationTitle("Albums")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort By", selection: $sortOption) {
                        ForEach(MobileAlbumSortOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort albums")
            }
        }
        .sheet(item: $albumToEditTags) { album in
            MobileTagEditorSheet(tracks: album.tracks, store: store)
        }
        .sheet(item: $albumToAddToPlaylist) { album in
            AddToPlaylistSheet(trackIDs: album.trackIDs, store: store)
        }
        .confirmationDialog(
            "Delete Album from Library",
            isPresented: Binding(
                get: { albumPendingDeletion != nil },
                set: { if !$0 { albumPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = albumPendingDeletion {
                Button("Delete \(MobileLibraryFormatting.songCountLabel(target.trackCount))", role: .destructive) {
                    Task {
                        try? await store.deleteTracks(ids: target.trackIDs, removeManagedLocalFiles: true)
                    }
                    albumPendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) {
                albumPendingDeletion = nil
            }
        } message: {
            if let target = albumPendingDeletion {
                Text("Remove \"\(target.title)\" and its \(MobileLibraryFormatting.songCountLabel(target.trackCount)) from this device.")
            }
        }
    }

    @ViewBuilder
    private var releaseTypeFilterBar: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker("Release Type", selection: $filter) {
                ForEach(MobileAlbumReleaseFilter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, 16)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MobileAlbumReleaseFilter.allCases) { option in
                        let selected = filter == option
                        Button {
                            filter = option
                        } label: {
                            Text(option.title)
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    selected
                                        ? Color.accentColor.opacity(0.16)
                                        : Color(uiColor: .secondarySystemFill)
                                )
                                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
        }
    }

    private func albumGridCell(_ album: GroupedAlbum) -> some View {
        NavigationLink {
            AlbumDetailView(albumID: album.id, store: store)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                MobileArtworkImage(
                    artworkHash: album.artworkHash,
                    trackFilePath: album.tracks.first?.filePath,
                    size: 180,
                    cornerRadius: 8,
                    cache: store.artworkCache
                )

                Text(album.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                Text(album.albumArtist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let year = album.year {
                    Text(String(year))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }

                if album.discCount > 1 || album.releaseType != .album {
                    Text(albumBadgeLine(for: album))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
            Divider()
            Button {
                albumToAddToPlaylist = album
            } label: {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
            Button {
                albumToEditTags = album
            } label: {
                Label("Edit Album Tags", systemImage: "tag")
            }
            Divider()
            Button(role: .destructive) {
                albumPendingDeletion = album
            } label: {
                Label("Delete from Library", systemImage: "trash")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(albumAccessibilityLabel(album))
    }

    private func albumBadgeLine(for album: GroupedAlbum) -> String {
        var parts: [String] = []
        if album.releaseType != .album {
            parts.append(album.releaseType.displayName)
        }
        if album.discCount > 1 {
            parts.append("\(album.discCount) Discs")
        }
        return parts.joined(separator: " · ")
    }

    private func albumAccessibilityLabel(_ album: GroupedAlbum) -> String {
        var parts = [album.title, "by \(album.albumArtist)"]
        if let year = album.year {
            parts.append(String(year))
        }
        parts.append(album.releaseType.displayName)
        parts.append(MobileLibraryFormatting.songCountLabel(album.trackCount))
        return parts.joined(separator: ", ")
    }
}

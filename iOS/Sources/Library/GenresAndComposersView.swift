import SonoKeepCore
import SwiftUI

public struct GenresListView: View {
    @ObservedObject private var store: MobileLibraryStore

    public init(store: MobileLibraryStore) { self.store = store }

    public var body: some View {
        CategoryBrowser(store: store, groups: store.genres, title: "Genres", symbol: "guitars",
                        emptyHint: "Genres appear once songs have genre tags.", allowsPinning: true)
    }
}

public struct ComposersListView: View {
    @ObservedObject private var store: MobileLibraryStore

    public init(store: MobileLibraryStore) { self.store = store }

    public var body: some View {
        CategoryBrowser(store: store, groups: store.composers, title: "Composers", symbol: "music.quarternote.3",
                        emptyHint: "Composers appear once songs include composer metadata.", allowsPinning: false)
    }
}

private struct CategoryBrowser: View {
    let store: MobileLibraryStore
    let groups: [MobileCategoryGroup]
    let title: String
    let symbol: String
    let emptyHint: String
    let allowsPinning: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @ScaledMetric(relativeTo: .headline) private var tileWidth: CGFloat = 260

    var body: some View {
        Group {
            if groups.isEmpty {
                ContentUnavailableView("No \(title)", systemImage: symbol, description: Text(emptyHint))
            } else if sizeClass == .regular && !typeSize.isAccessibilitySize {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: max(260, tileWidth)), spacing: 16, alignment: .top)],
                              spacing: 16) {
                        ForEach(groups) { group in
                            NavigationLink {
                                detail(for: group)
                            } label: {
                                row(for: group, artSize: 56)
                                    .padding(12)
                                    .background(palette.surfaceBackground,
                                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .mobilePointerHover(.highlight)
                        }
                    }
                    .padding(metrics.horizontalMargin)
                }
                .background(palette.canvasBackground)
            } else {
                List(groups) { group in
                    NavigationLink {
                        detail(for: group)
                    } label: {
                        row(for: group, artSize: 44)
                    }
                    .mobilePointerHover(.highlight)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvasBackground)
            }
        }
        .navigationTitle(title)
    }

    private func detail(for group: MobileCategoryGroup) -> some View {
        MobileCategoryDetailView(group: group, store: store, allowPinGenreToHome: allowsPinning)
    }

    private func row(for group: MobileCategoryGroup, artSize: CGFloat) -> some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                MobileArtworkImage(artworkHash: group.artworkHash, trackFilePath: group.tracks.first?.filePath,
                                   size: artSize, cornerRadius: 8, cache: store.artworkCache)
                    .frame(width: artSize, height: artSize)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(group.name)
                    .font(artSize == 56 ? .headline : .body)
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                Text("\(MobileLibraryFormatting.albumCountLabel(group.albums.count)) · \(MobileLibraryFormatting.songCountLabel(group.tracks.count))")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

/// Shared detail screen for a single Genre or Composer showing matching albums and songs.
public struct MobileCategoryDetailView: View {
    public let group: MobileCategoryGroup
    @ObservedObject private var store: MobileLibraryStore
    public let allowPinGenreToHome: Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileThemePalette) private var palette
    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?

    public init(
        group: MobileCategoryGroup,
        store: MobileLibraryStore,
        allowPinGenreToHome: Bool = false
    ) {
        self.group = group
        self.store = store
        self.allowPinGenreToHome = allowPinGenreToHome
    }

    private var liveGroup: MobileCategoryGroup? {
        if allowPinGenreToHome {
            return store.genre(byNormalizedKey: group.id)
        }
        return store.composer(byNormalizedKey: group.id)
    }

    private func isGenrePinned(_ genreName: String) -> Bool {
        let targetID = HomeSectionKind.genre(genreName).id
        return store.homeConfig.sections.contains { $0.kind.id == targetID && $0.isVisible }
    }

    public var body: some View {
        Group {
            if let current = liveGroup {
                List {
                    Section {
                        MobilePlayShuffleBar(
                            playTitle: "Play All",
                            isDisabled: current.tracks.isEmpty,
                            regularMaxWidth: 380,
                            onPlay: { store.play(tracks: current.tracks, startingAt: 0) },
                            onShuffle: { store.play(tracks: current.tracks.shuffled(), startingAt: 0) }
                        )
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                    }

                    if !current.albums.isEmpty {
                        Section("Albums") {
                            if horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 156, maximum: 210), spacing: 16, alignment: .top)],
                                    spacing: 18
                                ) {
                                    ForEach(current.albums) { album in
                                        NavigationLink {
                                            AlbumDetailView(albumID: album.id, store: store)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                MobileArtworkImage(
                                                    artworkHash: album.artworkHash,
                                                    trackFilePath: album.tracks.first?.filePath,
                                                    size: 200,
                                                    cornerRadius: 8,
                                                    cache: store.artworkCache
                                                )
                                                Text(album.title)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(palette.primaryInk)
                                                    .lineLimit(1)
                                                Text(album.albumArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(palette.secondaryInk)
                                                    .lineLimit(1)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .mobilePointerHover(.lift)
                                    }
                                }
                                .padding(.vertical, 6)
                            } else {
                                ForEach(current.albums) { album in
                                    NavigationLink {
                                        AlbumDetailView(albumID: album.id, store: store)
                                    } label: {
                                        HStack(spacing: 12) {
                                            MobileArtworkImage(
                                                artworkHash: album.artworkHash,
                                                trackFilePath: album.tracks.first?.filePath,
                                                size: 48,
                                                cornerRadius: 6,
                                                cache: store.artworkCache
                                            )
                                            .frame(width: 48, height: 48)

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(album.title)
                                                    .font(.body)
                                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                                Text(album.albumArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                            }
                                        }
                                    }
                                    .mobilePointerHover(.highlight)
                                }
                            }
                        }
                    }

                    Section("Songs") {
                        ForEach(Array(current.tracks.enumerated()), id: \.element.id) { index, track in
                            MobileRichTrackRow(
                                track: track,
                                subtitle: track.artistDisplay,
                                showArtwork: false,
                                store: store,
                                onPlay: { store.play(tracks: current.tracks, startingAt: index) },
                                onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                onEditTags: { tracksToEditTags = $0 },
                                onRequestRemoval: { removal = $0 }
                            )
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .mobileGroupedListSurface()
                .navigationTitle(current.name)
                .toolbar {
                    if allowPinGenreToHome {
                        let pinned = isGenrePinned(current.name)
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                var next = store.homeConfig
                                if pinned {
                                    next.remove(kind: .genre(current.name))
                                } else {
                                    next.addGenre(current.name)
                                }
                                store.updateHomeConfig(next)
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            } label: {
                                Label(
                                    pinned ? "Pinned" : "Pin to Home",
                                    systemImage: pinned ? "checkmark.circle.fill" : "house"
                                )
                            }
                            .mobilePointerHover(.highlight)
                            .accessibilityLabel(pinned ? "Remove \(current.name) from Home" : "Pin \(current.name) to Home")
                            .accessibilityAddTraits(pinned ? .isSelected : [])
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    allowPinGenreToHome ? "Genre Not Found" : "Composer Not Found",
                    systemImage: allowPinGenreToHome ? "guitars" : "music.quarternote.3",
                    description: Text("No songs in your library match this entry anymore.")
                )
                .navigationTitle(group.name)
            }
        }
        .iPadNowPlayingToolbarItem()
        .sheet(isPresented: Binding(
            get: { tracksToEditTags != nil },
            set: { if !$0 { tracksToEditTags = nil } }
        )) {
            if let chosen = tracksToEditTags {
                MobileTagEditorSheet(tracks: chosen, store: store)
                    .mobileSheetTheme()
            }
        }
        .sheet(isPresented: Binding(
            get: { trackIDsToAddToPlaylist != nil },
            set: { if !$0 { trackIDsToAddToPlaylist = nil } }
        )) {
            if let ids = trackIDsToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store)
                    .mobileSheetTheme()
            }
        }
        .confirmSongRemoval($removal, store: store)
    }
}

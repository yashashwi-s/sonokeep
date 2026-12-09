import SonoKeepCore
import SwiftUI

/// Alphabetical list of library artists grouped by canonical Album Artist.
public struct ArtistsListView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var iPadColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 20, alignment: .top)]
    }

    public var body: some View {
        Group {
            if store.artists.isEmpty {
                ContentUnavailableView(
                    "No Artists",
                    systemImage: "music.mic",
                    description: Text("Artists appear once songs are synced or imported.")
                )
            } else if horizontalSizeClass == .regular {
                ScrollView {
                    LazyVGrid(columns: iPadColumns, spacing: 24) {
                        ForEach(store.artists) { artist in
                            NavigationLink {
                                ArtistDetailView(artistKey: artist.id, store: store)
                            } label: {
                                VStack(spacing: 10) {
                                    MobileArtworkImage(
                                        artworkHash: artist.artworkHash,
                                        trackFilePath: artist.tracks.first?.filePath,
                                        size: 136,
                                        cornerRadius: 68,
                                        cache: store.artworkCache
                                    )
                                    .frame(width: 136, height: 136)

                                    VStack(spacing: 2) {
                                        Text(artist.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(MobileLibraryFormatting.albumCountLabel(artist.albums.count)) · \(MobileLibraryFormatting.songCountLabel(artist.tracks.count))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(12)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(24)
                }
            } else {
                List(store.artists) { artist in
                    NavigationLink {
                        ArtistDetailView(artistKey: artist.id, store: store)
                    } label: {
                        HStack(spacing: 12) {
                            MobileArtworkImage(
                                artworkHash: artist.artworkHash,
                                trackFilePath: artist.tracks.first?.filePath,
                                size: 46,
                                cornerRadius: 23,
                                cache: store.artworkCache
                            )
                            .frame(width: 46, height: 46)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(artist.name)
                                    .font(.body)
                                    .lineLimit(1)
                                Text("\(MobileLibraryFormatting.albumCountLabel(artist.albums.count)) · \(MobileLibraryFormatting.songCountLabel(artist.tracks.count))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Artists")
    }
}

/// Artist detail screen separating Albums, EPs, Singles, and Compilations cleanly.
public struct ArtistDetailView: View {
    public let artistKey: String
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var tracksToEditTags: [Track]?

    public init(artistKey: String, store: MobileLibraryStore) {
        self.artistKey = artistKey
        self.store = store
    }

    private var artist: MobileArtistGroup? {
        store.artist(byNormalizedKey: artistKey)
    }

    public var body: some View {
        Group {
            if let artist {
                if horizontalSizeClass == .regular {
                    iPadArtistDetailBody(artist)
                } else {
                    compactArtistDetailBody(artist)
                }
            } else {
                ContentUnavailableView(
                    "Artist Not Found",
                    systemImage: "music.mic",
                    description: Text("This artist is no longer in your library.")
                )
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
    }

    private func iPadArtistDetailBody(_ artist: MobileArtistGroup) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 12) {
                    Button {
                        store.play(tracks: artist.tracks, startingAt: 0)
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        store.play(tracks: artist.tracks.shuffled(), startingAt: 0)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Text("\(MobileLibraryFormatting.albumCountLabel(artist.albums.count)) · \(MobileLibraryFormatting.songCountLabel(artist.tracks.count))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                ForEach(AlbumReleaseType.allCases) { releaseType in
                    let matching = artist.albums.filter { $0.releaseType == releaseType }
                    if !matching.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(releaseType.pluralDisplayName)
                                .font(.title3.weight(.semibold))

                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 164, maximum: 220), spacing: 18, alignment: .top)],
                                spacing: 20
                            ) {
                                ForEach(matching) { album in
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
                                                .lineLimit(1)
                                            Text(album.year.map { "\($0) · \(MobileLibraryFormatting.songCountLabel(album.trackCount))" } ?? MobileLibraryFormatting.songCountLabel(album.trackCount))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Songs")
                        .font(.title3.weight(.semibold))

                    VStack(spacing: 0) {
                        ForEach(Array(artist.tracks.enumerated()), id: \.element.id) { index, track in
                            artistTrackRow(index: index, track: track, tracks: artist.tracks)
                                .padding(.vertical, 8)
                                .padding(.horizontal, 14)
                            if index < artist.tracks.count - 1 {
                                Divider()
                                    .padding(.leading, 14)
                            }
                        }
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(24)
        }
        .navigationTitle(artist.name)
        .iPadNowPlayingToolbarItem()
    }

    private func compactArtistDetailBody(_ artist: MobileArtistGroup) -> some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Button {
                        store.play(tracks: artist.tracks, startingAt: 0)
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        store.play(tracks: artist.tracks.shuffled(), startingAt: 0)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            }

            ForEach(AlbumReleaseType.allCases) { releaseType in
                let matching = artist.albums.filter { $0.releaseType == releaseType }
                if !matching.isEmpty {
                    Section(releaseType.pluralDisplayName) {
                        ForEach(matching) { album in
                            NavigationLink {
                                AlbumDetailView(albumID: album.id, store: store)
                            } label: {
                                HStack(spacing: 12) {
                                    MobileArtworkImage(
                                        artworkHash: album.artworkHash,
                                        trackFilePath: album.tracks.first?.filePath,
                                        size: 52,
                                        cornerRadius: 6,
                                        cache: store.artworkCache
                                    )
                                    .frame(width: 52, height: 52)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(album.title)
                                            .font(.body)
                                            .lineLimit(1)
                                        HStack(spacing: 4) {
                                            if let year = album.year {
                                                Text(String(year))
                                                    .monospacedDigit()
                                                Text("·")
                                            }
                                            Text(MobileLibraryFormatting.songCountLabel(album.trackCount))
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Section("Songs") {
                ForEach(Array(artist.tracks.enumerated()), id: \.element.id) { index, track in
                    artistTrackRow(index: index, track: track, tracks: artist.tracks)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(artist.name)
    }

    private func artistTrackRow(index: Int, track: Track, tracks: [Track]) -> some View {
        let isPlayingThis = store.nowPlayingTrackID == track.id
        return HStack(spacing: 10) {
            Button {
                store.play(tracks: tracks, startingAt: index)
            } label: {
                HStack(spacing: 10) {
                    if isPlayingThis {
                        Image(systemName: store.isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 18)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(.body.weight(isPlayingThis ? .semibold : .regular))
                            .foregroundStyle(isPlayingThis ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                        Text(track.album)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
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
                Button {
                    tracksToEditTags = [track]
                } label: {
                    Label("Edit Tags", systemImage: "tag")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel("More actions for \(track.displayTitle)")
        }
    }
}

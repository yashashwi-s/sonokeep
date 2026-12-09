import SonoKeepCore
import SwiftUI

/// Alphabetical list of library artists grouped by canonical Album Artist.
public struct ArtistsListView: View {
    @ObservedObject private var store: MobileLibraryStore

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            if store.artists.isEmpty {
                ContentUnavailableView(
                    "No Artists",
                    systemImage: "music.mic",
                    description: Text("Artists appear once songs are synced or imported.")
                )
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
                            Button {
                                store.play(tracks: artist.tracks, startingAt: index)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.displayTitle)
                                            .font(.body)
                                            .foregroundStyle(.primary)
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
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle(artist.name)
            } else {
                ContentUnavailableView(
                    "Artist Not Found",
                    systemImage: "music.mic",
                    description: Text("This artist is no longer in your library.")
                )
            }
        }
    }
}

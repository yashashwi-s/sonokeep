import SonoKeepCore
import SwiftUI

/// Browse library tracks and albums grouped by Genre.
public struct GenresListView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            if store.genres.isEmpty {
                ContentUnavailableView(
                    "No Genres",
                    systemImage: "guitars",
                    description: Text("Genres appear once songs have genre tags.")
                )
            } else if horizontalSizeClass == .regular {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 16, alignment: .top)],
                        spacing: 16
                    ) {
                        ForEach(store.genres) { genre in
                            NavigationLink {
                                MobileCategoryDetailView(
                                    group: genre,
                                    store: store,
                                    allowPinGenreToHome: true
                                )
                            } label: {
                                HStack(spacing: 14) {
                                    MobileArtworkImage(
                                        artworkHash: genre.artworkHash,
                                        trackFilePath: genre.tracks.first?.filePath,
                                        size: 56,
                                        cornerRadius: 8,
                                        cache: store.artworkCache
                                    )
                                    .frame(width: 56, height: 56)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(genre.name)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(MobileLibraryFormatting.albumCountLabel(genre.albums.count)) · \(MobileLibraryFormatting.songCountLabel(genre.tracks.count))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(12)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(24)
                }
            } else {
                List(store.genres) { genre in
                    NavigationLink {
                        MobileCategoryDetailView(
                            group: genre,
                            store: store,
                            allowPinGenreToHome: true
                        )
                    } label: {
                        HStack(spacing: 12) {
                            MobileArtworkImage(
                                artworkHash: genre.artworkHash,
                                trackFilePath: genre.tracks.first?.filePath,
                                size: 44,
                                cornerRadius: 6,
                                cache: store.artworkCache
                            )
                            .frame(width: 44, height: 44)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(genre.name)
                                    .font(.body)
                                    .lineLimit(1)
                                Text("\(MobileLibraryFormatting.albumCountLabel(genre.albums.count)) · \(MobileLibraryFormatting.songCountLabel(genre.tracks.count))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Genres")
    }
}

/// Browse library tracks and albums grouped by Composer.
public struct ComposersListView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            if store.composers.isEmpty {
                ContentUnavailableView(
                    "No Composers",
                    systemImage: "music.quarternote.3",
                    description: Text("Composers appear once songs include composer metadata.")
                )
            } else if horizontalSizeClass == .regular {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 16, alignment: .top)],
                        spacing: 16
                    ) {
                        ForEach(store.composers) { composer in
                            NavigationLink {
                                MobileCategoryDetailView(
                                    group: composer,
                                    store: store,
                                    allowPinGenreToHome: false
                                )
                            } label: {
                                HStack(spacing: 14) {
                                    MobileArtworkImage(
                                        artworkHash: composer.artworkHash,
                                        trackFilePath: composer.tracks.first?.filePath,
                                        size: 56,
                                        cornerRadius: 8,
                                        cache: store.artworkCache
                                    )
                                    .frame(width: 56, height: 56)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(composer.name)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .multilineTextAlignment(.leading)
                                        Text("\(MobileLibraryFormatting.albumCountLabel(composer.albums.count)) · \(MobileLibraryFormatting.songCountLabel(composer.tracks.count))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(12)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(24)
                }
            } else {
                List(store.composers) { composer in
                    NavigationLink {
                        MobileCategoryDetailView(
                            group: composer,
                            store: store,
                            allowPinGenreToHome: false
                        )
                    } label: {
                        HStack(spacing: 12) {
                            MobileArtworkImage(
                                artworkHash: composer.artworkHash,
                                trackFilePath: composer.tracks.first?.filePath,
                                size: 44,
                                cornerRadius: 6,
                                cache: store.artworkCache
                            )
                            .frame(width: 44, height: 44)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(composer.name)
                                    .font(.body)
                                    .lineLimit(1)
                                Text("\(MobileLibraryFormatting.albumCountLabel(composer.albums.count)) · \(MobileLibraryFormatting.songCountLabel(composer.tracks.count))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Composers")
    }
}

/// Shared detail screen for a single Genre or Composer showing matching albums and songs.
public struct MobileCategoryDetailView: View {
    public let group: MobileCategoryGroup
    @ObservedObject private var store: MobileLibraryStore
    public let allowPinGenreToHome: Bool

    public init(
        group: MobileCategoryGroup,
        store: MobileLibraryStore,
        allowPinGenreToHome: Bool = false
    ) {
        self.group = group
        self.store = store
        self.allowPinGenreToHome = allowPinGenreToHome
    }

    public var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Button {
                        store.play(tracks: group.tracks, startingAt: 0)
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(group.tracks.isEmpty)

                    Button {
                        store.play(tracks: group.tracks.shuffled(), startingAt: 0)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(group.tracks.isEmpty)
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            }

            if !group.albums.isEmpty {
                Section("Albums") {
                    ForEach(group.albums) { album in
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
                                        .lineLimit(1)
                                    Text(album.albumArtist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }

            Section("Songs") {
                ForEach(Array(group.tracks.enumerated()), id: \.element.id) { index, track in
                    Button {
                        store.play(tracks: group.tracks, startingAt: index)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayTitle)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(track.artistDisplay)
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
        .navigationTitle(group.name)
        .toolbar {
            if allowPinGenreToHome {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        var next = store.homeConfig
                        next.addGenre(group.name)
                        store.updateHomeConfig(next)
                    } label: {
                        Label("Pin to Home", systemImage: "house")
                    }
                    .accessibilityLabel("Pin \(group.name) to Home")
                }
            }
        }
    }
}

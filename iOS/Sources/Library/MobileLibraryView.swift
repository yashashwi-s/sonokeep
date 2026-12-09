import SonoKeepCore
import SwiftUI

/// Root Library screen presenting all 7 library categories (`Albums`, `Artists`, `Songs`,
/// `Playlists`, `Genres`, `Composers`, `Folders`) plus a Recently Added grid preview.
public struct MobileLibraryView: View {
    @ObservedObject private var store: MobileLibraryStore
    private let onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)?

    public init(
        store: MobileLibraryStore,
        onOpenEmptyStateAction: ((MobileEmptyStateAction) -> Void)? = nil
    ) {
        self.store = store
        self.onOpenEmptyStateAction = onOpenEmptyStateAction
    }

    public var body: some View {
        List {
            Section {
                ForEach(MobileLibraryCategory.allCases) { category in
                    NavigationLink {
                        MobileLibraryCategoryDestinationView(category: category, store: store)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: category.systemImage)
                                .font(.body)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 26)
                                .accessibilityHidden(true)

                            Text(category.title)
                                .font(.body)

                            Spacer()

                            let count = store.categoryCount(for: category)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                    .accessibilityLabel("\(category.title), \(store.categoryCount(for: category)) \(store.categoryCount(for: category) == 1 ? "item" : "items")")
                }
            }

            if store.isEmpty && !store.isLoading {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("No music on this device yet")
                            .font(.headline)
                        Text("Sync from your Mac over Wi-Fi, import local files, or load sample music.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if let onOpenEmptyStateAction {
                            HStack(spacing: 10) {
                                Button("From your Mac") {
                                    onOpenEmptyStateAction(.fromMac)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                Button("From Files") {
                                    onOpenEmptyStateAction(.fromFiles)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 6)
                }
            } else {
                let recent = store.recentlyAddedAlbums(limit: 8)
                if !recent.isEmpty {
                    Section("Recently Added") {
                        ForEach(recent) { album in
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
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Library")
        .refreshable {
            await store.reload()
        }
        .task {
            if store.tracks.isEmpty && !store.isLoading {
                await store.reload()
            }
        }
    }
}

/// Canonical router mapping any `MobileLibraryCategory` to its destination view.
/// Shared by iPhone `NavigationStack` and iPad `NavigationSplitView` sidebars.
public struct MobileLibraryCategoryDestinationView: View {
    public let category: MobileLibraryCategory
    @ObservedObject private var store: MobileLibraryStore

    public init(category: MobileLibraryCategory, store: MobileLibraryStore) {
        self.category = category
        self.store = store
    }

    public var body: some View {
        switch category {
        case .albums:
            AlbumsGridView(store: store)
        case .artists:
            ArtistsListView(store: store)
        case .songs:
            SongsListView(store: store)
        case .playlists:
            PlaylistsView(store: store)
        case .genres:
            GenresListView(store: store)
        case .composers:
            ComposersListView(store: store)
        case .folders:
            FoldersBrowserView(store: store)
        }
    }
}

// MARK: - Shared Rating Picker Menu (0..5 Stars)

struct MobileStarRatingMenu: View {
    let currentRating: Int
    let onSelectStars: (Int) -> Void

    private var currentStars: Int {
        MobileLibraryFormatting.stars(fromRating: currentRating)
    }

    var body: some View {
        Menu {
            ForEach(1...5, id: \.self) { stars in
                Button {
                    onSelectStars(stars)
                } label: {
                    let label = stars == 1 ? "1 Star" : "\(stars) Stars"
                    if currentStars == stars {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
            if currentStars > 0 {
                Divider()
                Button("Clear Rating") {
                    onSelectStars(0)
                }
            }
        } label: {
            Label(
                currentStars > 0 ? "Rating (\(currentStars)/5)" : "Rate",
                systemImage: currentStars > 0 ? "star.fill" : "star"
            )
        }
    }
}

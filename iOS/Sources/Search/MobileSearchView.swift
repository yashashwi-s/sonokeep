import SonoKeepCore
import SwiftUI

/// Debounce-free instant fuzzy search backed by shared `FuzzyLibrarySearchIndex` / `FuzzySearchMatcher`.
/// Searches across songs, albums, artists, composers, playlists, and lyrics off the main thread
/// with automatic cancellation on each keystroke.
public struct MobileSearchView: View {
    @ObservedObject private var store: MobileLibraryStore

    @State private var query: String = ""
    @State private var results: FuzzyLibrarySearchResults = FuzzyLibrarySearchResults(query: "")
    @State private var searchTask: Task<Void, Never>?

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        Group {
            if trimmedQuery.isEmpty {
                emptyQueryView
            } else if results.isEmpty && results.query == trimmedQuery {
                ContentUnavailableView.search(text: trimmedQuery)
            } else {
                resultsListView
            }
        }
        .navigationTitle("Search")
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Songs, albums, artists, composers, lyrics"
        )
        .onSubmit(of: .search) {
            store.recordRecentSearch(trimmedQuery)
        }
        .onChange(of: query) { _, nextQuery in
            runInstantSearch(for: nextQuery)
        }
        .onChange(of: store.searchIndexVersion) { _, _ in
            if !trimmedQuery.isEmpty {
                runInstantSearch(for: query)
            }
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    // MARK: - Instant Off-Main-Thread Search Execution (Zero Debounce)

    private func runInstantSearch(for rawQuery: String) {
        searchTask?.cancel()
        let cleaned = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            results = FuzzyLibrarySearchResults(query: "")
            return
        }

        searchTask = Task {
            let found = await store.search(query: cleaned, limitPerCategory: 25)
            guard !Task.isCancelled else { return }
            results = found
        }
    }

    // MARK: - Empty Query / Recent Searches

    private var emptyQueryView: some View {
        List {
            if !store.recentSearches.isEmpty {
                Section {
                    ForEach(store.recentSearches, id: \.self) { recent in
                        Button {
                            query = recent
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock")
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                                Text(recent)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Recent Searches")
                        Spacer()
                        Button("Clear") {
                            store.clearRecentSearches()
                        }
                        .font(.caption)
                    }
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Instant fuzzy search")
                            .font(.headline)
                        Text("Matches songs, albums, artists, composers, playlists, and lyrics even with missing punctuation, accents, or minor typos.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Categorized Results

    private var resultsListView: some View {
        List {
            if !results.songs.isEmpty {
                Section("Songs") {
                    let resolvedTracks = results.songs.compactMap { store.track(by: $0.trackID) }
                    ForEach(Array(results.songs.enumerated()), id: \.element.id) { index, match in
                        Button {
                            store.recordRecentSearch(trimmedQuery)
                            if let track = store.track(by: match.trackID) {
                                let startIdx = resolvedTracks.firstIndex(where: { $0.id == track.id }) ?? 0
                                let queueTracks = resolvedTracks.isEmpty ? [track] : resolvedTracks
                                store.play(tracks: queueTracks, startingAt: startIdx)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                MobileArtworkImage(
                                    artworkHash: match.artworkHash,
                                    trackFilePath: store.track(by: match.trackID)?.filePath,
                                    size: 44,
                                    cornerRadius: 6,
                                    cache: store.artworkCache
                                )
                                .frame(width: 44, height: 44)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(match.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text([match.artist, match.album].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if let track = store.track(by: match.trackID) {
                                Button {
                                    store.play(tracks: [track], startingAt: 0)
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
                            }
                        }
                    }
                }
            }

            if !results.albums.isEmpty {
                Section("Albums") {
                    ForEach(results.albums) { match in
                        NavigationLink {
                            AlbumDetailView(albumID: match.albumKey, store: store)
                        } label: {
                            HStack(spacing: 12) {
                                MobileArtworkImage(
                                    artworkHash: match.artworkHash,
                                    trackFilePath: store.album(by: match.albumKey)?.tracks.first?.filePath,
                                    size: 46,
                                    cornerRadius: 6,
                                    cache: store.artworkCache
                                )
                                .frame(width: 46, height: 46)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(match.album)
                                        .font(.body)
                                        .lineLimit(1)
                                    Text(match.albumArtist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }

            if !results.artists.isEmpty {
                Section("Artists") {
                    ForEach(results.artists) { match in
                        NavigationLink {
                            ArtistDetailView(artistKey: match.normalizedKey, store: store)
                        } label: {
                            HStack {
                                Image(systemName: "music.mic")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                                    .accessibilityHidden(true)
                                Text(match.name)
                                    .lineLimit(1)
                                Spacer()
                                Text(MobileLibraryFormatting.songCountLabel(match.trackCount))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !results.composers.isEmpty {
                Section("Composers") {
                    ForEach(results.composers) { match in
                        if let composerGroup = store.composer(byNormalizedKey: match.normalizedKey) {
                            NavigationLink {
                                MobileCategoryDetailView(group: composerGroup, store: store)
                            } label: {
                                HStack {
                                    Image(systemName: "music.quarternote.3")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24)
                                        .accessibilityHidden(true)
                                    Text(match.name)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(MobileLibraryFormatting.songCountLabel(match.trackCount))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            HStack {
                                Image(systemName: "music.quarternote.3")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                                    .accessibilityHidden(true)
                                Text(match.name)
                                Spacer()
                                Text(MobileLibraryFormatting.songCountLabel(match.trackCount))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !results.playlists.isEmpty {
                Section("Playlists") {
                    ForEach(results.playlists) { match in
                        NavigationLink {
                            if match.isSmart {
                                SmartPlaylistDetailView(playlistID: match.playlistID, store: store)
                            } else {
                                ManualPlaylistDetailView(playlistID: match.playlistID, store: store)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: match.isSmart ? "gearshape.2" : "list.bullet")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24)
                                    .accessibilityHidden(true)
                                Text(match.name)
                                    .lineLimit(1)
                                Spacer()
                                Text(match.isSmart ? "Smart" : "Playlist")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !results.lyricsMatches.isEmpty {
                Section("Lyrics") {
                    ForEach(results.lyricsMatches) { match in
                        Button {
                            store.recordRecentSearch(trimmedQuery)
                            if let track = store.track(by: match.trackID) {
                                store.play(tracks: [track], startingAt: 0)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 10) {
                                    MobileArtworkImage(
                                        artworkHash: match.artworkHash,
                                        trackFilePath: store.track(by: match.trackID)?.filePath,
                                        size: 38,
                                        cornerRadius: 6,
                                        cache: store.artworkCache
                                    )
                                    .frame(width: 38, height: 38)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(match.title)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(match.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }

                                if let snippet = match.matchedLyricSnippet, !snippet.isEmpty {
                                    Text("\"\(snippet)\"")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .italic()
                                        .lineLimit(2)
                                        .padding(.leading, 48)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

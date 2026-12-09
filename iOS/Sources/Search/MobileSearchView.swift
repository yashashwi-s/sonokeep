import SonoKeepCore
import SwiftUI

/// Debounce-free instant fuzzy search backed by shared `FuzzyLibrarySearchIndex` / `FuzzySearchMatcher`.
/// Searches across songs, albums, artists, composers, playlists, and lyrics off the main thread
/// with automatic cancellation on each keystroke.
public struct MobileSearchView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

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

    // MARK: - Top Result & Categorized Results

    private enum TopResultItem {
        case album(FuzzyAlbumMatch)
        case artist(FuzzyNameMatch)
        case song(FuzzyTrackMatch)
    }

    private var topResult: TopResultItem? {
        var bestScore: Double = -1
        var best: TopResultItem?

        if let album = results.albums.first {
            let boosted = album.score + 25.0
            if boosted > bestScore {
                bestScore = boosted
                best = .album(album)
            }
        }
        if let artist = results.artists.first {
            let boosted = artist.score + 20.0
            if boosted > bestScore {
                bestScore = boosted
                best = .artist(artist)
            }
        }
        if let song = results.songs.first {
            if song.score > bestScore {
                bestScore = song.score
                best = .song(song)
            }
        }
        return best
    }

    @ViewBuilder
    private var resultsListView: some View {
        if horizontalSizeClass == .regular {
            ScrollView {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 20) {
                        if let top = topResult {
                            iPadCardSection(title: "Top Result") {
                                topResultRow(top)
                            }
                        }

                        if !results.songs.isEmpty {
                            iPadCardSection(title: "Songs") {
                                let resolvedTracks = results.songs.compactMap { store.track(by: $0.trackID) }
                                VStack(spacing: 0) {
                                    ForEach(Array(results.songs.prefix(12).enumerated()), id: \.element.id) { idx, match in
                                        songResultRow(match: match, resolvedTracks: resolvedTracks)
                                            .padding(.vertical, 6)
                                        if idx < min(12, results.songs.count) - 1 {
                                            Divider()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                    VStack(alignment: .leading, spacing: 20) {
                        if !results.albums.isEmpty {
                            iPadCardSection(title: "Albums") {
                                VStack(spacing: 0) {
                                    ForEach(Array(results.albums.prefix(8).enumerated()), id: \.element.id) { idx, match in
                                        albumResultLink(match)
                                            .padding(.vertical, 6)
                                        if idx < min(8, results.albums.count) - 1 {
                                            Divider()
                                        }
                                    }
                                }
                            }
                        }

                        if !results.artists.isEmpty {
                            iPadCardSection(title: "Artists") {
                                VStack(spacing: 0) {
                                    ForEach(Array(results.artists.prefix(8).enumerated()), id: \.element.id) { idx, match in
                                        artistResultLink(match)
                                            .padding(.vertical, 6)
                                        if idx < min(8, results.artists.count) - 1 {
                                            Divider()
                                        }
                                    }
                                }
                            }
                        }

                        if !results.lyricsMatches.isEmpty {
                            iPadCardSection(title: "Lyrics") {
                                VStack(spacing: 0) {
                                    ForEach(Array(results.lyricsMatches.prefix(8).enumerated()), id: \.element.id) { idx, match in
                                        lyricResultRow(match)
                                            .padding(.vertical, 6)
                                        if idx < min(8, results.lyricsMatches.count) - 1 {
                                            Divider()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .padding(24)
            }
        } else {
            compactResultsList
        }
    }

    private func iPadCardSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private func topResultRow(_ item: TopResultItem) -> some View {
        switch item {
        case .album(let match):
            NavigationLink {
                AlbumDetailView(albumID: match.albumKey, store: store)
            } label: {
                HStack(spacing: 14) {
                    MobileArtworkImage(
                        artworkHash: match.artworkHash,
                        trackFilePath: store.album(by: match.albumKey)?.tracks.first?.filePath,
                        size: 56,
                        cornerRadius: 8,
                        cache: store.artworkCache
                    )
                    .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.album)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("Album · \(match.albumArtist)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

        case .artist(let match):
            NavigationLink {
                ArtistDetailView(artistKey: match.normalizedKey, store: store)
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "music.mic")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, height: 56)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("Artist · \(MobileLibraryFormatting.songCountLabel(match.trackCount))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

        case .song(let match):
            Button {
                store.recordRecentSearch(trimmedQuery)
                if let track = store.track(by: match.trackID) {
                    store.play(tracks: [track], startingAt: 0)
                }
            } label: {
                HStack(spacing: 14) {
                    MobileArtworkImage(
                        artworkHash: match.artworkHash,
                        trackFilePath: store.track(by: match.trackID)?.filePath,
                        size: 56,
                        cornerRadius: 8,
                        cache: store.artworkCache
                    )
                    .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("Song · \(match.artist)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func songResultRow(match: FuzzyTrackMatch, resolvedTracks: [Track]) -> some View {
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

    private func albumResultLink(_ match: FuzzyAlbumMatch) -> some View {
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
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(match.albumArtist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func artistResultLink(_ match: FuzzyNameMatch) -> some View {
        NavigationLink {
            ArtistDetailView(artistKey: match.normalizedKey, store: store)
        } label: {
            HStack {
                Image(systemName: "music.mic")
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(match.name)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Text(MobileLibraryFormatting.songCountLabel(match.trackCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func lyricResultRow(_ match: FuzzyTrackMatch) -> some View {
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

    private var compactResultsList: some View {
        List {
            if let top = topResult {
                Section("Top Result") {
                    topResultRow(top)
                }
            }

            if !results.songs.isEmpty {
                Section("Songs") {
                    let resolvedTracks = results.songs.compactMap { store.track(by: $0.trackID) }
                    ForEach(results.songs) { match in
                        songResultRow(match: match, resolvedTracks: resolvedTracks)
                    }
                }
            }

            if !results.albums.isEmpty {
                Section("Albums") {
                    ForEach(results.albums) { match in
                        albumResultLink(match)
                    }
                }
            }

            if !results.artists.isEmpty {
                Section("Artists") {
                    ForEach(results.artists) { match in
                        artistResultLink(match)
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

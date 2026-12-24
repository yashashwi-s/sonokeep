import SonoKeepCore
import SwiftUI

/// Debounced fuzzy search backed by shared `FuzzyLibrarySearchIndex` / `FuzzySearchMatcher`.
/// Searches across songs, albums, artists, composers, playlists, and lyrics off the main thread
/// with automatic cancellation on each keystroke.
public struct MobileSearchView: View {
    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: MobileSearchFilter = .all
    @State private var query = ""
    @State private var results = FuzzyLibrarySearchResults(query: "")
    @State private var loadedRequest: SearchRequest?
    @State private var generation: UInt64 = 0
    @State private var expansion: Expansion?
    @State private var showDelayedSpinner = false
    @State private var measuredWidth: CGFloat = 0
    @State private var localSearchPresentation = false

    @State private var trackIDsForPlaylistPicker: [UUID] = []
    @State private var showingAddToPlaylist = false
    @State private var tracksForTagEditor: [Track] = []
    @State private var showingTagEditor = false
    @State private var pendingRemoval: SongRemoval?

    private var searchPresentation: Binding<Bool>?

    private struct SearchCriteria: Hashable {
        var query: String
        var indexVersion: Int
        var filter: MobileSearchFilter
        var lovedVersion: Int
        var smartMembershipVersion: Int
        var playlistMutationVersion: Int
    }

    private struct SearchRequest: Hashable {
        let criteria: SearchCriteria
        let limit: Int
    }

    private struct Expansion {
        let query: String
        let filter: MobileSearchFilter
        let title: String
        var limit: Int
    }

    private var activeExpansion: Expansion? {
        guard expansion?.query == trimmedQuery, expansion?.filter == filter else { return nil }
        return expansion
    }

    private var request: SearchRequest {
        SearchRequest(
            criteria: SearchCriteria(
                query: trimmedQuery,
                indexVersion: store.searchIndexVersion,
                filter: filter,
                lovedVersion: filter == .loved ? store.lovedVersion : 0,
                smartMembershipVersion: filter == .all ? 0 : store.smartMembershipVersion,
                playlistMutationVersion: store.playlistMutationVersion
            ),
            limit: activeExpansion?.limit ?? 25
        )
    }

    private var loadedLimit: Int { loadedRequest?.limit ?? 25 }

    private enum ResultSectionKind: Hashable, Identifiable {
        case songs
        case albums
        case artists
        case composers
        case playlists
        case lyrics

        var id: Self { self }
    }

    public init(store: MobileLibraryStore, isPresented: Binding<Bool>? = nil) {
        self.store = store
        self.searchPresentation = isPresented
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var effectiveWidth: CGFloat {
        measuredWidth > 0 ? measuredWidth : metrics.containerWidth
    }

    private func resolvedArtistKey(for match: FuzzyNameMatch) -> String? {
        if let exact = store.artist(byNormalizedKey: match.normalizedKey) {
            return exact.id
        }
        return store.resolvedArtistKey(for: match.name)
    }

    private var resolvableArtists: [FuzzyNameMatch] {
        results.artists.filter { resolvedArtistKey(for: $0) != nil }
    }

    private var resolvableComposers: [FuzzyNameMatch] {
        results.composers.filter { store.composer(byNormalizedKey: $0.normalizedKey) != nil }
    }

    private var populatedSections: [ResultSectionKind] {
        var sections: [ResultSectionKind] = []
        if !results.songs.isEmpty { sections.append(.songs) }
        if !results.albums.isEmpty { sections.append(.albums) }
        if !resolvableArtists.isEmpty { sections.append(.artists) }
        if !resolvableComposers.isEmpty { sections.append(.composers) }
        if !results.playlists.isEmpty { sections.append(.playlists) }
        if !results.lyricsMatches.isEmpty { sections.append(.lyrics) }
        return sections
    }

    private var usesWideLayout: Bool {
        horizontalSizeClass == .regular
            && effectiveWidth >= 740
            && !dynamicTypeSize.isAccessibilitySize
            && populatedSections.count >= 2
    }

    public var body: some View {
        let current = request
        let isRefreshing = loadedRequest?.criteria != current.criteria
        let hasRenderableResults = !populatedSections.isEmpty
        Group {
            if trimmedQuery.isEmpty {
                emptyQueryView
            } else if hasRenderableResults {
                resultsListView
                    .overlay(alignment: .topTrailing) {
                        if isRefreshing && showDelayedSpinner {
                            ProgressView()
                                .padding(8)
                                .background(.regularMaterial, in: Circle())
                                .padding(12)
                                .accessibilityLabel("Updating search results")
                        }
                    }
            } else if isRefreshing {
                if showDelayedSpinner {
                    ProgressView("Searching…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Color.clear
                }
            } else {
                if filter == .all {
                    ContentUnavailableView.search(text: trimmedQuery)
                } else {
                    ContentUnavailableView {
                        Label("No Matching Music", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("No results for “\(trimmedQuery)” with \(NSLocalizedString(filter.rawValue, comment: "")) selected.")
                    } actions: {
                        Button("Clear Filters") { filter = .all }
                            .buttonStyle(MobileTextButtonStyle())
                    }
                }
            }
        }
        .background(palette.canvasBackground)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        if abs(measuredWidth - proxy.size.width) > 1 {
                            measuredWidth = proxy.size.width
                        }
                    }
                    .onChange(of: proxy.size.width) { _, newWidth in
                        if abs(measuredWidth - newWidth) > 1 {
                            measuredWidth = newWidth
                        }
                    }
            }
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            if !trimmedQuery.isEmpty {
                MobileFilterChips(options: MobileSearchFilter.allCases, selection: $filter)
                    .contentMargins(.horizontal, metrics.horizontalMargin, for: .scrollContent)
                    .background(palette.canvasBackground)
            }
        }
        .onChange(of: filter) { _, _ in expansion = nil }
        .onChange(of: trimmedQuery) { _, _ in expansion = nil }
        .navigationTitle("Search")
        .searchable(
            text: $query,
            isPresented: searchPresentation ?? $localSearchPresentation,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search your music"
        )
        .onSubmit(of: .search) {
            store.recordRecentSearch(trimmedQuery)
        }
        .modifier(KeepsTypedSearch(text: $query))
        .opensSongPages(store: store) { store.recordRecentSearch(trimmedQuery) }
        .sheet(isPresented: $showingAddToPlaylist) {
            AddToPlaylistSheet(trackIDs: trackIDsForPlaylistPicker, store: store)
                .mobileSheetTheme()
        }
        .sheet(isPresented: $showingTagEditor) {
            MobileTagEditorSheet(tracks: tracksForTagEditor, store: store)
                .mobileSheetTheme()
        }
        .confirmSongRemoval($pendingRemoval, store: store)
        .task(id: current) {
            guard !Task.isCancelled, current == request else { return }
            generation &+= 1
            let ticket = generation
            showDelayedSpinner = false
            guard !current.criteria.query.isEmpty else {
                filter = .all
                results = FuzzyLibrarySearchResults(query: "")
                loadedRequest = nil
                return
            }
            if loadedRequest?.criteria != current.criteria {
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                guard !Task.isCancelled, generation == ticket else { return }
            }
            // Most searches are done long before this. Only a slow one shows that it is still looking.
            let late = Task {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                if generation == ticket { showDelayedSpinner = true }
            }
            defer { late.cancel() }
            // Fetch one extra row to distinguish an exact count from a lower bound.
            let found = await store.search(query: current.criteria.query, limitPerCategory: current.limit + 1,
                                           filter: current.criteria.filter)
            guard !Task.isCancelled, generation == ticket, request == current else { return }
            results = found
            loadedRequest = current
            showDelayedSpinner = false
        }
    }

    // MARK: - Empty Query / Recent Searches

    private var emptyQueryView: some View {
        MobileList {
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
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                Spacer()
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .contextMenu {
                            Button(role: .destructive) {
                                store.removeRecentSearch(recent)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                    .onDelete { offsets in
                        store.removeRecentSearch(at: offsets)
                    }
                } header: {
                    HStack {
                        Text("Recent Searches")
                        Spacer()
                        Button("Clear") {
                            store.clearRecentSearches()
                        }
                        .font(.caption)
                        .textCase(nil)
                        .buttonStyle(MobileTextButtonStyle())
                        .mobilePointerHover(.highlight)
                    }
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Find music in your library")
                            .font(.headline)
                        Text("Search songs, albums, artists, composers, playlists, and lyrics. Small typos and missing accents are OK.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
    }

    // MARK: - Top Result & Categorized Results

    private enum TopResultItem {
        case album(FuzzyAlbumMatch)
        case artist(FuzzyNameMatch)
        case composer(FuzzyNameMatch)
        case playlist(FuzzyPlaylistMatch)
        case song(FuzzyTrackMatch)
        case lyric(FuzzyTrackMatch)
    }

    private var topResult: TopResultItem? {
        var bestScore: Double = -.infinity
        var best: TopResultItem?

        if let album = results.albums.first {
            let candidateScore = album.score + 25.0
            if candidateScore > bestScore {
                bestScore = candidateScore
                best = .album(album)
            }
        }
        if let artist = resolvableArtists.first {
            let candidateScore = artist.score + 20.0
            if candidateScore > bestScore {
                bestScore = candidateScore
                best = .artist(artist)
            }
        }
        if let composer = resolvableComposers.first {
            let candidateScore = composer.score + 15.0
            if candidateScore > bestScore {
                bestScore = candidateScore
                best = .composer(composer)
            }
        }
        if let playlist = results.playlists.first {
            let candidateScore = playlist.score + 15.0
            if candidateScore > bestScore {
                bestScore = candidateScore
                best = .playlist(playlist)
            }
        }
        if let song = results.songs.first {
            // Normalize against FuzzyLibrarySearch's +50.0 song-title bonus so exact albums, artists,
            // composers, and playlists compete fairly with exact song titles.
            let candidateScore = song.score - 50.0
            if candidateScore > bestScore {
                bestScore = candidateScore
                best = .song(song)
            }
        }
        if let lyric = results.lyricsMatches.first {
            let candidateScore = lyric.score - 10.0
            if candidateScore > bestScore {
                bestScore = candidateScore
                best = .lyric(lyric)
            }
        }
        return best
    }

    @ViewBuilder
    private var resultsListView: some View {
        if usesWideLayout {
            wideResults
        } else {
            compactResultsList
        }
    }

    private var wideResults: some View {
        let tracks = results.songs.prefix(loadedLimit).compactMap { store.track(by: $0.trackID) }
        let sections = populatedSections
        let primarySection = sections.first
        let secondarySections = Array(sections.dropFirst())

        return ScrollView {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 20) {
                    if let top = topResult {
                        iPadCardSection(title: "Top Result") { topResultRow(top) }
                    }
                    if let primarySection {
                        categorySection(for: primarySection, resolvedTracks: tracks)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                VStack(alignment: .leading, spacing: 20) {
                    ForEach(secondarySections) { section in
                        categorySection(for: section, resolvedTracks: tracks)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .padding(metrics.horizontalMargin)
        }
        .background(palette.canvasBackground)
    }

    @ViewBuilder
    private func categorySection(for section: ResultSectionKind, resolvedTracks: [Track]) -> some View {
        switch section {
        case .songs:
            resultSection("Songs", matches: results.songs) { songResultRow(match: $0, resolvedTracks: resolvedTracks) }
        case .albums:
            resultSection("Albums", matches: results.albums, row: albumResultLink)
        case .artists:
            resultSection("Artists", matches: resolvableArtists, row: artistResultLink)
        case .composers:
            resultSection("Composers", matches: resolvableComposers, row: composerResultLink)
        case .playlists:
            resultSection("Playlists", matches: results.playlists, row: playlistResultLink)
        case .lyrics:
            resultSection("Lyrics", matches: results.lyricsMatches, row: lyricResultRow)
        }
    }

    @ViewBuilder
    private func resultSection<Item: Identifiable, Row: View>(
        _ title: String, matches: [Item], @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        if !matches.isEmpty {
            if usesWideLayout {
                iPadCardSection(title: title) {
                    LazyVStack(spacing: 0) {
                        previewRows(title, matches: matches, row: row)
                    }
                }
            } else {
                Section {
                    previewRows(title, matches: matches, row: row)
                } header: {
                    Text(LocalizedStringKey(title))
                }
            }
        }
    }

    @ViewBuilder
    private func previewRows<Item: Identifiable, Row: View>(
        _ title: String, matches: [Item], @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        let expanded = activeExpansion?.title == title
        let shownTitle = NSLocalizedString(title, comment: "")
        let shown = min(loadedLimit, matches.count)
        let hasMore = matches.count > loadedLimit
        let count = "\(shown)" + (hasMore ? "+" : "")
        let wide = usesWideLayout
        ForEach(matches.prefix(expanded ? shown : 5)) { match in
            row(match)
                .frame(minHeight: 44)
                .padding(.vertical, wide ? 5 : 0)
            if wide && match.id != matches.last?.id { Divider() }
        }
        if expanded {
            if loadedRequest != request {
                ProgressView("Loading more \(shownTitle)…").frame(minHeight: 44)
            } else if hasMore {
                Button("Show More · \(shown) shown") { expansion?.limit += 250 }
                    .buttonStyle(MobileTextButtonStyle())
                    .accessibilityLabel("Show more \(shownTitle), \(shown) shown")
            }
            Button("Show Less · \(count)") { expansion = nil }
                .buttonStyle(MobileTextButtonStyle())
                .accessibilityLabel("Show fewer \(shownTitle)")
        } else if matches.count > 5 {
            Button {
                expansion = Expansion(query: trimmedQuery, filter: filter, title: title,
                                      limit: hasMore ? max(250, loadedLimit) : loadedLimit)
            } label: {
                Text("See All (\(count))")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("See all \(shownTitle), \(count) matches")
        }
    }

    private func iPadCardSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey(title))
                .accessibilityAddTraits(.isHeader)
                .font(.headline)
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    @ViewBuilder
    private func topResultRow(_ item: TopResultItem) -> some View {
        let querySnapshot = trimmedQuery
        switch item {
        case .album(let match):
            NavigationLink {
                AlbumDetailView(albumID: match.albumKey, store: store)
                    .onAppear { store.recordRecentSearch(querySnapshot) }
            } label: {
                HStack(spacing: 14) {
                    MobileArtworkImage(
                        artworkHash: match.artworkHash,
                        trackFilePath: store.album(by: match.albumKey)?.artworkFallbackFilePath,
                        size: 56,
                        cornerRadius: 8,
                        cache: store.artworkCache
                    )
                    .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.album.shownName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        Text("Album · \(match.albumArtist.shownName)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .contextMenu {
                albumContextMenuContent(for: match.albumKey)
            }

        case .artist(let match):
            let destinationKey = resolvedArtistKey(for: match) ?? match.normalizedKey
            NavigationLink {
                ArtistDetailView(artistKey: destinationKey, store: store)
                    .onAppear { store.recordRecentSearch(querySnapshot) }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "music.mic")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, height: 56)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.name.shownName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        Text("Artist · \(MobileLibraryFormatting.songCountLabel(match.trackCount))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .songGroupMenu(store: store) { artistSongs(destinationKey) }

        case .composer(let match):
            if let composer = store.composer(byNormalizedKey: match.normalizedKey) {
                NavigationLink {
                    MobileCategoryDetailView(group: composer, store: store)
                        .onAppear { store.recordRecentSearch(querySnapshot) }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "music.quarternote.3")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .frame(width: 56, height: 56)
                            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(match.name.shownName)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            Text("Composer · \(MobileLibraryFormatting.songCountLabel(match.trackCount))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .mobilePointerHover(.highlight)
                .songGroupMenu(store: store) { composer.tracks }
            }

        case .playlist(let match):
            NavigationLink {
                Group {
                    if match.isSmart {
                        SmartPlaylistDetailView(playlistID: match.playlistID, store: store)
                    } else {
                        ManualPlaylistDetailView(playlistID: match.playlistID, store: store)
                    }
                }
                .onAppear { store.recordRecentSearch(querySnapshot) }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: match.isSmart ? "gearshape.2" : "list.bullet")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, height: 56)
                        .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        Text(match.isSmart ? "Smart Playlist" : "Playlist")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .songGroupMenu(store: store) { playlistSongs(match) }

        case .song(let match):
            let resolvedTrack = store.track(by: match.trackID)
            let isPlayingThis = store.nowPlayingTrackID == match.trackID
            let button = Button {
                store.recordRecentSearch(trimmedQuery)
                if let track = resolvedTrack {
                    store.play(tracks: [track], startingAt: 0)
                }
            } label: {
                HStack(spacing: 14) {
                    MobileArtworkImage(
                        artworkHash: match.artworkHash,
                        trackFilePath: resolvedTrack?.artworkFallbackFilePath,
                        size: 56,
                        cornerRadius: 8,
                        cache: store.artworkCache
                    )
                    .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.title)
                            .font(.headline)
                            .foregroundStyle(isPlayingThis ? palette.accentColor : .primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        Text("Song · \(match.artist.shownName)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .contextMenu {
                if let track = resolvedTrack {
                    searchSongContextMenuContent(for: track) {
                        store.recordRecentSearch(trimmedQuery)
                        store.play(tracks: [track], startingAt: 0)
                    }
                }
            }

            if let track = resolvedTrack {
                button.mobileDraggableTrack(track)
            } else {
                button
            }

        case .lyric(let match):
            let resolvedTrack = store.track(by: match.trackID)
            let isPlayingThis = store.nowPlayingTrackID == match.trackID
            let button = Button {
                store.recordRecentSearch(trimmedQuery)
                if let track = resolvedTrack {
                    store.play(tracks: [track], startingAt: 0)
                }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) {
                        MobileArtworkImage(
                            artworkHash: match.artworkHash,
                            trackFilePath: resolvedTrack?.artworkFallbackFilePath,
                            size: 56,
                            cornerRadius: 8,
                            cache: store.artworkCache
                        )
                        .frame(width: 56, height: 56)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(match.title)
                                .font(.headline)
                                .foregroundStyle(isPlayingThis ? palette.accentColor : .primary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            Text("Lyrics · \(match.artist.shownName)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        }
                        Spacer()
                    }
                    if let snippet = match.matchedLyricSnippet, !snippet.isEmpty {
                        Text("\"\(snippet)\"")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .italic()
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .contextMenu {
                if let track = resolvedTrack {
                    searchSongContextMenuContent(for: track) {
                        store.recordRecentSearch(trimmedQuery)
                        store.play(tracks: [track], startingAt: 0)
                    }
                }
            }

            if let track = resolvedTrack {
                button.mobileDraggableTrack(track)
            } else {
                button
            }
        }
    }

    @ViewBuilder
    private func songResultRow(match: FuzzyTrackMatch, resolvedTracks: [Track]) -> some View {
        let resolvedTrack = store.track(by: match.trackID)
        let isPlayingThis = store.nowPlayingTrackID == match.trackID
        let playAction: () -> Void = {
            store.recordRecentSearch(trimmedQuery)
            if let track = resolvedTrack {
                let startIdx = resolvedTracks.firstIndex(where: { $0.id == track.id }) ?? 0
                let queueTracks = resolvedTracks.isEmpty ? [track] : resolvedTracks
                store.play(tracks: queueTracks, startingAt: startIdx)
            }
        }

        let row = Button(action: playAction) {
            HStack(spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    ZStack {
                        MobileArtworkImage(
                            artworkHash: match.artworkHash,
                            trackFilePath: resolvedTrack?.artworkFallbackFilePath,
                            size: 44,
                            cornerRadius: 6,
                            cache: store.artworkCache
                        )
                        .frame(width: 44, height: 44)

                        if isPlayingThis {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.45))
                                .frame(width: 44, height: 44)
                            Image(systemName: store.isPlaybackPlaying ? "waveform" : "pause.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .accessibilityHidden(true)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(match.title)
                        .font(.body)
                        .foregroundStyle(isPlayingThis ? palette.accentColor : .primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    Text([match.artist, match.album].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .contextMenu {
            if let track = resolvedTrack {
                searchSongContextMenuContent(for: track, onPlay: playAction)
            }
        }

        if let track = resolvedTrack {
            row.mobileDraggableTrack(track)
                .modifier(MobileSongSwipes(
                    track: track,
                    store: store,
                    addToPlaylist: { ids in
                        trackIDsForPlaylistPicker = ids
                        showingAddToPlaylist = true
                    },
                    editTags: { tracks in
                        tracksForTagEditor = tracks
                        showingTagEditor = true
                    }
                ))
        } else {
            row
        }
    }

    private func albumResultLink(_ match: FuzzyAlbumMatch) -> some View {
        let querySnapshot = trimmedQuery
        return NavigationLink {
            AlbumDetailView(albumID: match.albumKey, store: store)
                .onAppear { store.recordRecentSearch(querySnapshot) }
        } label: {
            HStack(spacing: 12) {
                MobileArtworkImage(
                    artworkHash: match.artworkHash,
                    trackFilePath: store.album(by: match.albumKey)?.artworkFallbackFilePath,
                    size: 46,
                    cornerRadius: 6,
                    cache: store.artworkCache
                )
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(match.album.shownName)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    Text(match.albumArtist.shownName)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .contextMenu {
            albumContextMenuContent(for: match.albumKey)
        }
    }

    private func artistResultLink(_ match: FuzzyNameMatch) -> some View {
        let querySnapshot = trimmedQuery
        let destinationKey = resolvedArtistKey(for: match) ?? match.normalizedKey
        return NavigationLink {
            ArtistDetailView(artistKey: destinationKey, store: store)
                .onAppear { store.recordRecentSearch(querySnapshot) }
        } label: {
            nameRow(match.name.shownName, icon: "music.mic", detail: MobileLibraryFormatting.songCountLabel(match.trackCount))
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .songGroupMenu(store: store) { artistSongs(destinationKey) }
    }

    @ViewBuilder
    private func lyricResultRow(_ match: FuzzyTrackMatch) -> some View {
        let resolvedTrack = store.track(by: match.trackID)
        let isPlayingThis = store.nowPlayingTrackID == match.trackID
        let playAction: () -> Void = {
            store.recordRecentSearch(trimmedQuery)
            if let track = resolvedTrack {
                store.play(tracks: [track], startingAt: 0)
            }
        }

        let row = Button(action: playAction) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        MobileArtworkImage(
                            artworkHash: match.artworkHash,
                            trackFilePath: resolvedTrack?.artworkFallbackFilePath,
                            size: 38,
                            cornerRadius: 6,
                            cache: store.artworkCache
                        )
                        .frame(width: 38, height: 38)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(match.title)
                            .font(.body)
                            .foregroundStyle(isPlayingThis ? palette.accentColor : .primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        Text(match.artist.shownName)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                    Spacer()
                }

                if let snippet = match.matchedLyricSnippet, !snippet.isEmpty {
                    Text("\"\(snippet)\"")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .italic()
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : 48)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .contextMenu {
            if let track = resolvedTrack {
                searchSongContextMenuContent(for: track, onPlay: playAction)
            }
        }

        if let track = resolvedTrack {
            row.mobileDraggableTrack(track)
        } else {
            row
        }
    }

    private var compactResultsList: some View {
        MobileList {
            if let top = topResult {
                Section("Top Result") {
                    topResultRow(top)
                }
            }

            let tracks = results.songs.prefix(loadedLimit).compactMap { store.track(by: $0.trackID) }
            ForEach(populatedSections) { section in
                categorySection(for: section, resolvedTracks: tracks)
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
    }

    @ViewBuilder
    private func composerResultLink(_ match: FuzzyNameMatch) -> some View {
        let querySnapshot = trimmedQuery
        if let composer = store.composer(byNormalizedKey: match.normalizedKey) {
            NavigationLink {
                MobileCategoryDetailView(group: composer, store: store)
                    .onAppear { store.recordRecentSearch(querySnapshot) }
            } label: {
                nameRow(match.name.shownName, icon: "music.quarternote.3",
                        detail: MobileLibraryFormatting.songCountLabel(match.trackCount))
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .songGroupMenu(store: store) { composer.tracks }
        }
    }

    private func playlistResultLink(_ match: FuzzyPlaylistMatch) -> some View {
        let querySnapshot = trimmedQuery
        return NavigationLink {
            Group {
                if match.isSmart {
                    SmartPlaylistDetailView(playlistID: match.playlistID, store: store)
                } else {
                    ManualPlaylistDetailView(playlistID: match.playlistID, store: store)
                }
            }
            .onAppear { store.recordRecentSearch(querySnapshot) }
        } label: {
            nameRow(match.name, icon: match.isSmart ? "gearshape.2" : "list.bullet",
                    detail: match.isSmart ? String(localized: "Smart Playlist") : String(localized: "Playlist"))
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.highlight)
        .songGroupMenu(store: store) { playlistSongs(match) }
    }

    @ViewBuilder
    private func albumContextMenuContent(for albumKey: String) -> some View {
        if let album = store.album(by: albumKey) {
            Button {
                store.recordRecentSearch(trimmedQuery)
                store.playAlbum(album, shuffled: false)
            } label: {
                Label("Play", systemImage: "play")
            }
            Button {
                store.recordRecentSearch(trimmedQuery)
                store.playAlbum(album, shuffled: true)
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            Button {
                store.playNext(album.tracks)
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
            Button {
                store.addToQueue(album.tracks)
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
            } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
            Divider()
            Button {
                trackIDsForPlaylistPicker = album.trackIDs
                showingAddToPlaylist = true
            } label: {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
            Button {
                tracksForTagEditor = album.tracks
                showingTagEditor = true
            } label: {
                Label("Edit Album Tags", systemImage: "tag")
            }
            Divider()
            Button(role: .destructive) {
                pendingRemoval = SongRemoval(album.tracks, album: album.title.shownName)
            } label: {
                Label("Remove from Device", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func searchSongContextMenuContent(for track: Track, onPlay: @escaping () -> Void) -> some View {
        MobileTrackActionsMenuContent(
            track: track,
            store: store,
            onPlay: onPlay,
            onAddToPlaylist: { ids in
                trackIDsForPlaylistPicker = ids
                showingAddToPlaylist = true
            },
            onEditTags: { tracks in
                tracksForTagEditor = tracks
                showingTagEditor = true
            },
            onRequestRemoval: { removal in
                pendingRemoval = removal
            }
        )
    }

    private func artistSongs(_ key: String) -> [Track] {
        store.artist(byNormalizedKey: key)?.tracks ?? []
    }

    private func playlistSongs(_ match: FuzzyPlaylistMatch) -> [Track] {
        if match.isSmart {
            return store.smartPlaylist(by: match.playlistID).map { store.tracks(for: $0) } ?? []
        }
        return store.manualPlaylist(by: match.playlistID).map { store.tracks(for: $0) } ?? []
    }

    private func nameRow(_ name: String, icon: String, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .mobileIconColumn(24)
                .accessibilityHidden(true)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(name)
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// A labeled, horizontally scrolling single selection shared by search and streaming browsers.
struct MobileFilterChips<Option: RawRepresentable & Hashable>: View where Option.RawValue == String {
    let options: [Option]
    @Binding var selection: Option
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    let selected = selection == option
                    Button {
                        guard !selected else { return }
                        selection = option
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        HStack(spacing: 5) {
                            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                            Text(LocalizedStringKey(option.rawValue))
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(selected ? palette.accentColor.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                    in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

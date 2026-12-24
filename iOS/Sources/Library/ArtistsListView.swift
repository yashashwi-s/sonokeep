import SonoKeepCore
import SwiftUI

/// Reference-typed tracker kept outside `@State` so per-row `.onAppear`/`.onDisappear`
/// during 120 Hz ProMotion scrolling never triggers a SwiftUI body invalidation.
private final class ArtistVisibleIndexTracker {
    private var indices = Set<Int>()

    func insert(_ index: Int) -> Int? {
        indices.insert(index)
        return indices.min()
    }

    func remove(_ index: Int) -> Int? {
        indices.remove(index)
        return indices.min()
    }

    func reset() {
        indices.removeAll(keepingCapacity: true)
    }
}

/// Alphabetical list of library artists grouped by canonical Album Artist.
public struct ArtistsListView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.mobileStudio) private var studio
    @State private var artistAnchors: [AlphabetIndexAnchor] = []
    @State private var alphabetRailState = AlphabetRailState()
    @State private var pendingScrollArtistID: String?
    @State private var visibleTracker = ArtistVisibleIndexTracker()

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var iPadColumns: [GridItem] {
        // An adaptive column left one narrow strip in the middle of the page.
        let usable = metrics.containerWidth - metrics.horizontalMargin * 2 - 24
        let count = min(6, max(1, Int((usable + 20) / (194 + 20))))
        return Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .top), count: count)
    }

    private nonisolated static func computeArtistAnchors(_ artists: [MobileArtistGroup]) -> [AlphabetIndexAnchor] {
        var seen = Set<String>()
        var result: [AlphabetIndexAnchor] = []
        for (idx, artist) in artists.enumerated() {
            if Task.isCancelled { return [] }
            let letter = LibraryDatabase.alphabetBucket(for: artist.name)
            if seen.insert(letter).inserted {
                result.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: idx))
            }
        }
        return result
    }

    private func updateScrollActiveArtistLetter(topIndex: Int?) {
        guard let topIdx = topIndex, store.artists.indices.contains(topIdx) else { return }
        let letter = LibraryDatabase.alphabetBucket(for: store.artists[topIdx].name)
        if alphabetRailState.activeLetter != letter {
            alphabetRailState.activeLetter = letter
        }
    }

    private var showsRail: Bool {
        studio.value.showAlphabetIndex && !artistAnchors.isEmpty && !typeSize.isAccessibilitySize
    }

    public var body: some View {
        Group {
            if store.artists.isEmpty {
                ContentUnavailableView(
                    "No Artists",
                    systemImage: "music.mic",
                    description: Text("Artists appear once songs are synced or imported.")
                )
            } else if horizontalSizeClass == .regular && !typeSize.isAccessibilitySize {
                ScrollViewReader { proxy in
                    HStack(spacing: 0) {
                        ScrollView {
                            LazyVGrid(columns: iPadColumns, spacing: 24) {
                                ForEach(NumberedRows(store.artists)) { row in
                                    let index = row.index
                                    let artist = row.item
                                    NavigationLink {
                                        ArtistDetailView(artistKey: artist.id, store: store)
                                    } label: {
                                        VStack(spacing: 10) {
                                            MobileArtworkImage(
                                                artworkHash: artist.artworkHash,
                                                trackFilePath: artist.albums.first?.artworkFallbackFilePath ?? artist.tracks.first?.artworkFallbackFilePath,
                                                size: 136,
                                                cornerRadius: 68,
                                                cache: store.artworkCache
                                            )
                                            .frame(width: 136, height: 136)
                                            .accessibilityHidden(true)

                                            VStack(spacing: 2) {
                                                Text(artist.name)
                                                    .font(palette.headingFont(.subheadline, baseSize: 15))
                                                    .foregroundStyle(palette.primaryInk)
                                                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                                    .multilineTextAlignment(.center)
                                                Text("\(MobileLibraryFormatting.albumCountLabel(artist.albums.count)) · \(MobileLibraryFormatting.songCountLabel(artist.tracks.count))")
                                                    .font(palette.captionFont(.caption, baseSize: 12))
                                                    .foregroundStyle(palette.secondaryInk)
                                                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                            }
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(12)
                                        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .mobilePointerHover(.lift)
                                    .songGroupMenu(store: store) { artist.tracks }
                                    .id(artist.id)
                                    .onAppear {
                                        let top = visibleTracker.insert(index)
                                        updateScrollActiveArtistLetter(topIndex: top)
                                    }
                                    .onDisappear {
                                        let top = visibleTracker.remove(index)
                                        updateScrollActiveArtistLetter(topIndex: top)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(metrics.horizontalMargin)
                        }
                        .background(palette.canvasBackground)

                        if studio.value.showAlphabetIndex && !artistAnchors.isEmpty {
                            MobileAlphabetIndexRail(
                                anchors: artistAnchors,
                                railState: alphabetRailState
                            ) { anchor in
                                alphabetRailState.activeLetter = anchor.letter
                                if store.artists.indices.contains(anchor.firstRowIndex) {
                                    proxy.scrollTo(store.artists[anchor.firstRowIndex].id, anchor: .top)
                                }
                            }
                        }
                    }
                    .background(palette.canvasBackground.ignoresSafeArea())
                    .onChange(of: pendingScrollArtistID) { _, targetID in
                        guard let targetID else { return }
                        proxy.scrollTo(targetID, anchor: .top)
                        pendingScrollArtistID = nil
                    }
                }
            } else {
                ScrollViewReader { proxy in
                    HStack(spacing: showsRail ? -MobileDesignTokens.railOverlap : 0) {
                        List(NumberedRows(store.artists)) { row in
                            let index = row.index
                            let artist = row.item
                            NavigationLink {
                                ArtistDetailView(artistKey: artist.id, store: store)
                            } label: {
                                HStack(spacing: 12) {
                                    MobileArtworkImage(
                                        artworkHash: artist.artworkHash,
                                        trackFilePath: artist.albums.first?.artworkFallbackFilePath ?? artist.tracks.first?.artworkFallbackFilePath,
                                        size: 46,
                                        cornerRadius: 23,
                                        cache: store.artworkCache
                                    )
                                    .frame(width: 46, height: 46)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(artist.name)
                                            .font(palette.bodyFont(.body, baseSize: 17))
                                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                        Text("\(MobileLibraryFormatting.albumCountLabel(artist.albums.count)) · \(MobileLibraryFormatting.songCountLabel(artist.tracks.count))")
                                            .font(palette.captionFont(.caption, baseSize: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .listRowBackground(MobileRowSurface(palette.canvasBackground))
                            .listRowSeparator(index == 0 ? .hidden : .automatic, edges: .top)
                            .mobilePointerHover(.highlight)
                            .songGroupMenu(store: store) { artist.tracks }
                            .id(artist.id)
                            .onAppear {
                                let top = visibleTracker.insert(index)
                                updateScrollActiveArtistLetter(topIndex: top)
                            }
                            .onDisappear {
                                let top = visibleTracker.remove(index)
                                updateScrollActiveArtistLetter(topIndex: top)
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .background(palette.canvasBackground)

                        if showsRail {
                            MobileAlphabetIndexRail(
                                anchors: artistAnchors,
                                railState: alphabetRailState
                            ) { anchor in
                                alphabetRailState.activeLetter = anchor.letter
                                if store.artists.indices.contains(anchor.firstRowIndex) {
                                    proxy.scrollTo(store.artists[anchor.firstRowIndex].id, anchor: .top)
                                }
                            }
                        }
                    }
                    .background(palette.canvasBackground.ignoresSafeArea())
                    .onChange(of: pendingScrollArtistID) { _, targetID in
                        guard let targetID else { return }
                        proxy.scrollTo(targetID, anchor: .top)
                        pendingScrollArtistID = nil
                    }
                }
            }
        }
        .navigationTitle("Artists")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Group Artists By", selection: $store.groupArtistsByTrackArtist) {
                        Text("Album Artist").tag(false)
                        Text("Track Artist").tag(true)
                    }
                    Divider()
                    Toggle("Split Multi-Value Artists", isOn: $store.splitMultiValueArtists)
                } label: {
                    Label("Artist Grouping", systemImage: "line.3.horizontal.decrease.circle")
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Artist grouping options")

                if studio.value.showAlphabetIndex && typeSize.isAccessibilitySize && !artistAnchors.isEmpty {
                    MobileAlphabetJumpMenu(
                        anchors: artistAnchors,
                        railState: alphabetRailState
                    ) { anchor in
                        alphabetRailState.activeLetter = anchor.letter
                        if store.artists.indices.contains(anchor.firstRowIndex) {
                            pendingScrollArtistID = store.artists[anchor.firstRowIndex].id
                        }
                    }
                }
            }
        }
        .task(id: "\(store.searchIndexVersion)-\(store.artistsVersion)") {
            let snapshot = store.artists
            let worker = Task.detached(priority: .userInitiated) {
                Self.computeArtistAnchors(snapshot)
            }
            let computed = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            visibleTracker.reset()
            artistAnchors = computed
            if let current = alphabetRailState.activeLetter,
               !computed.contains(where: { $0.letter == current }) {
                alphabetRailState.activeLetter = computed.first?.letter
            } else if alphabetRailState.activeLetter == nil {
                alphabetRailState.activeLetter = computed.first?.letter
            }
        }
    }
}

/// Artist detail screen separating Albums, EPs, Singles, and Compilations cleanly.
public struct ArtistDetailView: View {
    public let artistKey: String
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?
    @State private var keyedTrackID: UUID?
    @State private var cachedTopSongs: [Track] = []
    @State private var anchorTrackID: UUID?

    public init(artistKey: String, store: MobileLibraryStore) {
        self.artistKey = artistKey
        self.store = store
    }

    private var artist: MobileArtistGroup? {
        store.artist(byNormalizedKey: artistKey)
            ?? store.resolvedArtistKey(for: artistKey).flatMap { store.artist(byNormalizedKey: $0) }
            ?? renamedArtist
    }

    /// The artist's key is the name itself. After the name is edited, one of the songs still leads to the artist.
    private var renamedArtist: MobileArtistGroup? {
        guard let anchorTrackID, let track = store.track(by: anchorTrackID) else { return nil }
        return store.resolvedArtistKey(for: track.artistDisplay).flatMap { store.artist(byNormalizedKey: $0) }
    }

    public var body: some View {
        Group {
            if let artist {
                Group {
                    if horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize {
                        iPadArtistDetailBody(artist)
                    } else {
                        compactArtistDetailBody(artist)
                    }
                }
                .mobileRowKeys($keyedTrackID, start: store.nowPlayingTrackID, ids: { artist.tracks.map(\.id) }) { row in
                    store.play(tracks: artist.tracks.map { store.track(by: $0.id) ?? $0 }, startingAt: row)
                }
            } else {
                ContentUnavailableView(
                    "Artist Not Found",
                    systemImage: "music.mic",
                    description: Text("This artist is no longer in your library.")
                )
            }
        }
        .onAppear {
            if anchorTrackID == nil { anchorTrackID = artist?.tracks.first?.id }
        }
        .opensSongPages(store: store, from: .artist(artistKey))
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
        .task(id: "\(artistKey)-\(store.searchIndexVersion)-\(store.artistsVersion)-\(store.lovedVersion)-\(store.trackStatsVersion)-\(store.playHistoryStats.totalPlays)") {
            guard let currentArtist = artist else {
                cachedTopSongs = []
                return
            }
            let artistTracks = currentArtist.tracks.map { store.track(by: $0.id) ?? $0 }
            let worker = Task.detached(priority: .userInitiated) {
                Self.computeTopSongs(from: artistTracks)
            }
            let computed = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled {
                cachedTopSongs = computed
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
                    .mobileProminentButtonTint()
                    .mobilePointerHover(.highlight)

                    Button {
                        store.play(tracks: artist.tracks.shuffled(), startingAt: 0)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    .buttonStyle(.bordered)
                    .mobilePointerHover(.highlight)

                    Spacer()

                    Text("\(MobileLibraryFormatting.albumCountLabel(artist.albums.count)) · \(MobileLibraryFormatting.songCountLabel(artist.tracks.count))")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                }

                let topSongs = cachedTopSongs
                if !topSongs.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Top Songs")
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            ForEach(Array(topSongs.enumerated()), id: \.offset) { idx, track in
                                artistTrackRow(index: idx, track: track, tracks: topSongs)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                if idx < topSongs.count - 1 {
                                    Divider().padding(.leading, 14)
                                }
                            }
                        }
                        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }

                ForEach(AlbumReleaseType.allCases) { releaseType in
                    let matching = artist.albums.filter { $0.releaseType == releaseType }
                    if !matching.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(releaseType.pluralDisplayName)
                                .font(.title3.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)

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
                                                trackFilePath: album.artworkFallbackFilePath,
                                                size: 220,
                                                cornerRadius: 8,
                                                cache: store.artworkCache
                                            )
                                            Text(album.title)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(palette.primaryInk)
                                                .lineLimit(1)
                                            Text(album.year.map { "\($0) · \(MobileLibraryFormatting.songCountLabel(album.trackCount))" } ?? MobileLibraryFormatting.songCountLabel(album.trackCount))
                                                .font(.caption)
                                                .foregroundStyle(palette.secondaryInk)
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .mobilePointerHover(.lift)
                                    .contextMenu { albumMenu(album) }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Songs")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)

                    LazyVStack(spacing: 0) {
                        ForEach(NumberedRows(artist.tracks)) { row in
                            let index = row.index
                            let track = row.item
                            artistTrackRow(index: index, track: track, tracks: artist.tracks)
                                .mobileRowKeyChoice(keyedTrackID == track.id)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 14)
                            if index < artist.tracks.count - 1 {
                                Divider()
                                    .padding(.leading, 14)
                            }
                        }
                    }
                    .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(metrics.horizontalMargin)
        }
        .background(palette.canvasBackground)
        .navigationTitle(artist.name)
    }

    @ViewBuilder
    private func albumMenu(_ album: GroupedAlbum) -> some View {
        MobileAlbumActionsMenuContent(
            album: album,
            store: store,
            onAddToPlaylist: { trackIDsToAddToPlaylist = $0.trackIDs },
            onEditTags: { tracksToEditTags = $0.tracks },
            onRequestRemoval: { removal = $0 }
        )
    }

    private func compactArtistDetailBody(_ artist: MobileArtistGroup) -> some View {
        MobileList {
            Section {
                MobilePlayShuffleBar(
                    playTitle: "Play All",
                    regularMaxWidth: 380,
                    onPlay: { store.play(tracks: artist.tracks, startingAt: 0) },
                    onShuffle: { store.play(tracks: artist.tracks.shuffled(), startingAt: 0) }
                )
                .mobilePlayBarRow()
            }

            let topSongs = cachedTopSongs
            if !topSongs.isEmpty {
                Section("Top Songs") {
                    ForEach(Array(topSongs.enumerated()), id: \.offset) { idx, track in
                        artistTrackRow(index: idx, track: track, tracks: topSongs)
                    }
                }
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
                                        trackFilePath: album.artworkFallbackFilePath,
                                        size: 52,
                                        cornerRadius: 6,
                                        cache: store.artworkCache
                                    )
                                    .frame(width: 52, height: 52)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(album.title)
                                            .font(.body)
                                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                        let meta = album.year.map { "\($0) · \(MobileLibraryFormatting.songCountLabel(album.trackCount))" }
                                            ?? MobileLibraryFormatting.songCountLabel(album.trackCount)
                                        Text(meta)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                            }
                            .mobilePointerHover(.highlight)
                            .contextMenu { albumMenu(album) }
                        }
                    }
                }
            }

            Section("Songs") {
                ForEach(NumberedRows(artist.tracks)) { row in
                    let index = row.index
                    let track = row.item
                    artistTrackRow(index: index, track: track, tracks: artist.tracks)
                        .mobileRowKeyChoice(keyedTrackID == track.id)
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
        .navigationTitle(artist.name)
    }

    private nonisolated static func computeTopSongs(from tracks: [Track]) -> [Track] {
        guard tracks.count > 1 else { return [] }
        let ranked = tracks
            .filter { $0.playCount > 0 || $0.isLoved || $0.rating >= 60 }
            .sorted { ($0.playCount, $0.rating, $0.isLoved ? 1 : 0) > ($1.playCount, $1.rating, $1.isLoved ? 1 : 0) }
        return Array(ranked.prefix(5))
    }

    private func artistTrackRow(index: Int, track snapshot: Track, tracks: [Track]) -> some View {
        let track = store.track(by: snapshot.id) ?? snapshot
        return MobileRichTrackRow(
            track: track,
            subtitle: track.album,
            showArtwork: false,
            isPlayingThis: store.nowPlayingTrackID == track.id,
            isPlaybackPlaying: store.isPlaybackPlaying,
            store: store,
            onPlay: {
                let liveTracks = tracks.map { store.track(by: $0.id) ?? $0 }
                store.play(tracks: liveTracks, startingAt: index)
            },
            onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
            onEditTags: { tracksToEditTags = $0 },
            onRequestRemoval: { removal = $0 }
        )
    }
}

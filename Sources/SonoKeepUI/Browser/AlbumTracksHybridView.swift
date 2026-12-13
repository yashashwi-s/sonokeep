import SwiftUI
import SonoKeepCore

/// SQLite-backed libraries page album descriptors. Only visible groups ask for track data.
struct AlbumTracksHybridView: View {
    @EnvironmentObject private var state: AppState
    @StateObject private var model = AlbumGridViewModel()
    @State private var cards: [AlbumSummaryCardModel] = []
    @State private var hasMore = true
    @State private var generation = UUID()
    @State private var loading = false
    private struct Revision: Hashable {
        var tracks: Int
        var library: Int
        var query: AlbumGridQueryState
    }
    private var query: AlbumGridQueryState {
        .init(searchQuery: state.searchQuery, sourceID: state.virtualizedActiveSourceID, includeOffline: true)
    }

    var body: some View {
        GeometryReader { size in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(cards) { card in
                        HybridAlbum(card: card, inline: size.size.width < 560, model: model)
                    }
                    if hasMore {
                        ProgressView().controlSize(.small).padding()
                            .task(id: cards.count) { if !cards.isEmpty { await nextPage() } }
                    } else if cards.isEmpty { Text("No matching albums").padding() }
                }.id(generation)
            }.coordinateSpace(name: "hybrid")
        }
        .task(id: Revision(tracks: state.displayedTracksRevision, library: state.libraryDataRevision, query: query)) {
            generation = UUID()
            cards = []
            loading = false
            hasMore = true
            model.invalidateTrackCache()
            if !state.shouldUseSQLiteAlbumSummaries {
                let tracks = state.displayedTracks
                let descriptors = await Task.detached(priority: .userInitiated) {
                    AlbumGrouper.group(tracks: tracks).map { group in
                        AlbumSummaryCardModel(id: group.id, album: group.title, albumArtist: group.albumArtist,
                                              year: group.year, trackCount: group.trackCount,
                                              artworkHash: group.artworkHash, trackIDs: group.trackIDs)
                    }.sorted {
                        if $0.albumArtist == $1.albumArtist { return $0.album.localizedStandardCompare($1.album) == .orderedAscending }
                        return $0.albumArtist.localizedStandardCompare($1.albumArtist) == .orderedAscending
                    }
                }.value
                guard !Task.isCancelled else { return }
                cards = descriptors
                hasMore = false
            } else {
                await nextPage()
            }
        }
    }

    private func nextPage() async {
        guard hasMore && !loading else { return }
        loading = true
        let token = generation
        let page = await model.fetchPage(appState: state, query: query, offset: cards.count, limit: 96)
        guard token == generation else { return }
        if Task.isCancelled { loading = false; return }
        cards.append(contentsOf: page)
        hasMore = page.count == 96
        loading = false
    }
}

private struct HybridAlbum: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var p
    @Environment(\.skTextSize) private var text
    @Environment(\.skRowDensity) private var density
    let card: AlbumSummaryCardModel
    let inline: Bool
    let model: AlbumGridViewModel
    @State private var groups: [GroupedAlbum] = []
    @State private var loaded = false
    @State private var anchor: UUID?

    var body: some View {
        VStack(spacing: 0) {
            if !loaded {
                Color.clear.frame(height: CGFloat(card.trackCount) * density.tableRowHeight(for: text) + 52)
            }
            ForEach(groups) { album in
                VStack(spacing: 0) {
                    header(album)
                    let isMultiDisc = Set(album.tracks.map { $0.discNumber ?? 1 }).count > 1
                    LazyVStack(spacing: 0) {
                        ForEach(album.tracks.indices, id: \.self) { i in
                            let track = album.tracks[i]
                            if isMultiDisc && (i == 0 || album.tracks[i - 1].discNumber != track.discNumber) {
                                Text("Disc \(track.discNumber ?? 1)").font(.caption.weight(.semibold))
                                    .foregroundStyle(p.secondaryInk).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10).frame(height: 22)
                            }
                            row(track, in: album)
                        }
                    }
                    Divider()
                }
                .padding(.leading, inline ? 0 : 144)
                .overlay(alignment: .leading) {
                    if !inline {
                        GeometryReader { geo in
                            let side = min(120, max(40, geo.size.height - 12))
                            let top = max(6, min(6 - geo.frame(in: .named("hybrid")).minY, geo.size.height - side - 6))
                            cover(album, side).offset(x: (144 - side) / 2, y: top)
                        }.frame(width: 144)
                    }
                }
            }
        }
        .task(id: card.id) {
            let tracks = await model.loadTracks(for: card, appState: state)
            guard !Task.isCancelled else { return }
            let source = state.virtualizedActiveSourceID
            let search = SearchQueryParser.parse(state.searchQuery)
            let tags = state.virtualTags
            let names = Dictionary(uniqueKeysWithValues: state.sources.map { ($0.id, $0.name) })
            let filtered = tracks.filter { track in
                guard source == nil || track.sourceID == source else { return false }
                if !state.shouldUseSQLiteAlbumSummaries { return true }
                if state.focusFilter.isActive && !state.focusFilter.matches(track) { return false }
                if state.studioFilters {
                    for (key, selected) in state.extraFacetSelections where !selected.isEmpty {
                        if selected.isDisjoint(with: AppState.extraValues(key, track, tags)) { return false }
                    }
                    for (field, selected) in state.columnBrowserSelections where !selected.isEmpty {
                        let values = AppState.staticColumnValues(for: field, track: track, vEngine: .shared, virtualTags: tags, sourceNames: names)
                        if selected.isDisjoint(with: values) { return false }
                    }
                }
                switch state.destination {
                case .manualPlaylist, .smartPlaylist:
                    if !state.displayedTracks.contains(where: { $0.id == track.id }) { return false }
                default: break
                }
                if state.searchQuery.isEmpty { return true }
                return search.matches(track: track, virtualTags: VirtualTagEngine.shared.evaluateAll(definitions: tags, for: track),
                                      sourceName: track.sourceID.flatMap { names[$0] } ?? "")
            }
            guard !Task.isCancelled else { return }
            groups = AlbumGrouper.group(tracks: filtered)
            loaded = true
        }
        .onDisappear { groups = []; loaded = false }
    }

    private func play(_ album: GroupedAlbum) {
        Task { await state.playTracks(album.tracks.filter { !$0.isOffline }) }
    }
    private func cover(_ album: GroupedAlbum, _ side: CGFloat) -> some View {
        CachedArtworkView(hash: album.artworkHash, fallbackPath: album.tracks.first?.filePath, size: side, cornerRadius: p.coverRadius)
            .onTapGesture(count: 2) { play(album) }
            .onTapGesture { state.selectedTrackIDs = Set(album.trackIDs) }
            .accessibilityLabel("Select \(album.title)")
    }

    private func header(_ album: GroupedAlbum) -> some View {
        HStack(spacing: 8) {
            if inline { cover(album, 36) }
            Text(album.title).font(.headline)
            Text(album.albumArtist).foregroundStyle(p.secondaryInk)
            if !inline, let year = album.year { Text(String(year)).font(.caption).foregroundStyle(p.secondaryInk) }
            Spacer(minLength: 0)
            Text("\(album.trackCount) tracks").font(.caption)
            Button { play(album) } label: { Image(systemName: "play.fill") }
                .buttonStyle(.plain).foregroundStyle(p.accentText).accessibilityLabel("Play \(album.title)")
                .disabled(album.tracks.allSatisfy(\.isOffline))
        }
        .foregroundStyle(p.ink).lineLimit(1).padding(.horizontal, 10).frame(height: inline ? 44 : 28)
        .background(p.resolved?.chromeHeaderBackground.color ?? p.surface)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { play(album) }
        .onTapGesture { state.selectedTrackIDs = Set(album.trackIDs) }
        .contextMenu {
            Button("Play Next") { state.playNext(album.tracks) }
            Button("Add to Queue") { state.appendToQueue(album.tracks) }
        }
    }

    private func row(_ track: Track, in album: GroupedAlbum) -> some View {
        let selected = state.selectedTrackIDs.contains(track.id)
        let isPlaying = state.currentTrack?.id == track.id
        return HStack(spacing: 6) {
            Group {
                if isPlaying {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.caption)
                        .foregroundStyle(p.accentText)
                } else {
                    Color.clear
                }
            }
            .frame(width: 16, alignment: .center)
            Text(track.trackNumber.map(String.init) ?? "")
                .monospacedDigit()
                .frame(width: 24, alignment: .trailing)
            Text(track.displayTitle).font(SKTokens.bodyFont(text))
            Spacer()
            Text(track.artistDisplay).foregroundStyle(p.secondaryInk)
            Text(SonoKeepFormatters.duration(track.effectiveDurationSeconds)).monospacedDigit().frame(width: 52, alignment: .trailing)
        }
        .foregroundStyle(p.ink).lineLimit(1).padding(.horizontal, 10).frame(height: density.tableRowHeight(for: text))
        .background(selected ? p.selectionBackground : p.surface)
        .overlay(alignment: .leading) { if selected { Rectangle().fill(p.selectionBorder).frame(width: 3) } }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if !track.isOffline { Task { await state.playTracks([track]) } } }
        .onTapGesture {
            let mods = NSEvent.modifierFlags
            if mods.contains(.shift), let anchor, let a = album.trackIDs.firstIndex(of: anchor), let b = album.trackIDs.firstIndex(of: track.id) {
                state.selectedTrackIDs = Set(album.trackIDs[min(a,b)...max(a,b)])
            } else {
                if mods.contains(.command) { state.selectedTrackIDs.formSymmetricDifference([track.id]) }
                else { state.selectedTrackIDs = [track.id] }
                anchor = track.id
            }
        }
    }
}

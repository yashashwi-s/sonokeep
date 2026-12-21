import SonoKeepCore
import SwiftUI

public enum MobileSongSortOption: String, CaseIterable, Identifiable, Sendable {
    case title
    case artist
    case album
    case recentlyAdded
    case mostPlayed
    case rating
    case duration

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .recentlyAdded: return "Recently Added"
        case .mostPlayed: return "Most Played"
        case .rating: return "Rating"
        case .duration: return "Duration"
        }
    }
}

public enum MobileSongFilterOption: String, CaseIterable, Identifiable, Sendable {
    case all
    case loved
    case lossless

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All Songs"
        case .loved: return "Loved"
        case .lossless: return "Lossless"
        }
    }
}

/// Keep expensive sorting off the main thread and independent of playback and selection updates.
/// Uses a Schwartzian transform (precomputed sort keys) so `stripDiscSuffix` regex and artist
/// resolution run O(N) instead of O(N log N) inside the comparator.
struct SongListQuery: Hashable, Sendable {
    let filter: MobileSongFilterOption
    let sort: MobileSongSortOption
    let ascending: Bool
    let version: Int

    func rows(in tracks: [Track]) -> [Track] {
        let filtered: [Track]
        switch filter {
        case .all: filtered = tracks
        case .loved: filtered = tracks.filter(\.isLoved)
        case .lossless: filtered = tracks.filter { $0.isLossless || $0.format.isLossless }
        }
        guard filtered.count > 1 else { return filtered }

        switch sort {
        case .title:
            var keyed: [(title: String, artist: String, id: String, track: Track)] = []
            keyed.reserveCapacity(filtered.count)
            for track in filtered {
                keyed.append((track.displayTitle, track.artistDisplay, track.id.uuidString, track))
            }
            keyed.sort { lhs, rhs in
                let a = ascending ? lhs : rhs
                let b = ascending ? rhs : lhs
                let title = a.title.localizedStandardCompare(b.title)
                if title != .orderedSame { return title == .orderedAscending }
                let artist = a.artist.localizedStandardCompare(b.artist)
                if artist != .orderedSame { return artist == .orderedAscending }
                return a.id < b.id
            }
            return keyed.map(\.track)

        case .artist:
            var keyed: [(artist: String, title: String, id: String, track: Track)] = []
            keyed.reserveCapacity(filtered.count)
            for track in filtered {
                keyed.append((track.artistDisplay, track.displayTitle, track.id.uuidString, track))
            }
            keyed.sort { lhs, rhs in
                let a = ascending ? lhs : rhs
                let b = ascending ? rhs : lhs
                let artist = a.artist.localizedStandardCompare(b.artist)
                if artist != .orderedSame { return artist == .orderedAscending }
                let title = a.title.localizedStandardCompare(b.title)
                if title != .orderedSame { return title == .orderedAscending }
                return a.id < b.id
            }
            return keyed.map(\.track)

        case .album:
            struct AlbumSortKey {
                let baseAlbum: String
                let albumArtist: String
                let disc: Int
                let trackNum: Int
                let title: String
                let id: String
                let track: Track
            }
            var keyed: [AlbumSortKey] = []
            keyed.reserveCapacity(filtered.count)
            for track in filtered {
                let stripped = AlbumGrouper.stripDiscSuffix(from: track.album)
                let disc = (track.discNumber ?? 0) > 0 ? track.discNumber! : (stripped.inferredDisc ?? 1)
                keyed.append(AlbumSortKey(
                    baseAlbum: stripped.baseTitle,
                    albumArtist: AlbumGrouper.resolvedAlbumArtist(for: track),
                    disc: disc,
                    trackNum: track.trackNumber ?? Int.max,
                    title: track.displayTitle,
                    id: track.id.uuidString,
                    track: track
                ))
            }
            keyed.sort { lhs, rhs in
                let a = ascending ? lhs : rhs
                let b = ascending ? rhs : lhs
                let albumCmp = a.baseAlbum.localizedStandardCompare(b.baseAlbum)
                if albumCmp != .orderedSame { return albumCmp == .orderedAscending }
                let artistCmp = a.albumArtist.localizedStandardCompare(b.albumArtist)
                if artistCmp != .orderedSame { return artistCmp == .orderedAscending }
                if a.disc != b.disc { return a.disc < b.disc }
                if a.trackNum != b.trackNum { return a.trackNum < b.trackNum }
                let titleCmp = a.title.localizedStandardCompare(b.title)
                if titleCmp != .orderedSame { return titleCmp == .orderedAscending }
                return a.id < b.id
            }
            return keyed.map(\.track)

        case .recentlyAdded:
            var keyed: [(date: Date, title: String, id: String, track: Track)] = []
            keyed.reserveCapacity(filtered.count)
            for track in filtered {
                keyed.append((track.dateAdded, track.displayTitle, track.id.uuidString, track))
            }
            keyed.sort { lhs, rhs in
                let a = ascending ? lhs : rhs
                let b = ascending ? rhs : lhs
                if a.date != b.date { return a.date < b.date }
                let titleCmp = a.title.localizedStandardCompare(b.title)
                if titleCmp != .orderedSame { return titleCmp == .orderedAscending }
                return a.id < b.id
            }
            return keyed.map(\.track)

        case .mostPlayed:
            var keyed: [(plays: Int, title: String, id: String, track: Track)] = []
            keyed.reserveCapacity(filtered.count)
            for track in filtered {
                keyed.append((track.playCount, track.displayTitle, track.id.uuidString, track))
            }
            keyed.sort { lhs, rhs in
                let a = ascending ? lhs : rhs
                let b = ascending ? rhs : lhs
                if a.plays != b.plays { return a.plays < b.plays }
                let titleCmp = a.title.localizedStandardCompare(b.title)
                if titleCmp != .orderedSame { return titleCmp == .orderedAscending }
                return a.id < b.id
            }
            return keyed.map(\.track)

        case .rating:
            var keyed: [(rating: Int, title: String, id: String, track: Track)] = []
            keyed.reserveCapacity(filtered.count)
            for track in filtered {
                keyed.append((track.rating, track.displayTitle, track.id.uuidString, track))
            }
            keyed.sort { lhs, rhs in
                let a = ascending ? lhs : rhs
                let b = ascending ? rhs : lhs
                if a.rating != b.rating { return a.rating < b.rating }
                let titleCmp = a.title.localizedStandardCompare(b.title)
                if titleCmp != .orderedSame { return titleCmp == .orderedAscending }
                return a.id < b.id
            }
            return keyed.map(\.track)

        case .duration:
            var keyed: [(duration: Double, title: String, id: String, track: Track)] = []
            keyed.reserveCapacity(filtered.count)
            for track in filtered {
                keyed.append((track.effectiveDurationSeconds, track.displayTitle, track.id.uuidString, track))
            }
            keyed.sort { lhs, rhs in
                let a = ascending ? lhs : rhs
                let b = ascending ? rhs : lhs
                if a.duration != b.duration { return a.duration < b.duration }
                let titleCmp = a.title.localizedStandardCompare(b.title)
                if titleCmp != .orderedSame { return titleCmp == .orderedAscending }
                return a.id < b.id
            }
            return keyed.map(\.track)
        }
    }
}

/// Reference-typed tracker kept outside `@State` so per-row `.onAppear`/`.onDisappear`
/// during 120 Hz ProMotion scrolling never triggers a SwiftUI body invalidation.
private final class MobileVisibleIndexTracker {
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

/// Fast `List` / iPad `Table` of library songs with sort menu, filter menu, and native multi-select batch tag editing & playlists.
public struct SongsListView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.mobileStudio) private var studio
    @State private var measuredWidth: CGFloat = 0
    @State private var displayedTracks: [Track] = []
    @State private var displayedIndexByID: [UUID: Int] = [:]
    @State private var loadedQuery: SongListQuery?
    @State private var selectedArtistFacet: String? = nil
    @State private var alphabetAnchors: [AlphabetIndexAnchor] = []
    @State private var alphabetRailState = AlphabetRailState()
    @State private var pendingScrollTrackID: UUID? = nil
    @State private var visibleTracker = MobileVisibleIndexTracker()

    @State private var sortOption: MobileSongSortOption = .title
    @State private var sortAscending: Bool = true
    @State private var tableSortOrder: [KeyPathComparator<Track>] = [KeyPathComparator(\Track.displayTitle, order: .forward)]
    @State private var filterOption: MobileSongFilterOption = .all
    @State private var isSelecting: Bool = false
    @State private var selectedTrackIDs: Set<UUID> = []

    @AppStorage(MobileSongSwipeAction.leadingKey) private var leadingSwipe = MobileSongSwipeAction.defaultLeading
    @AppStorage(MobileSongSwipeAction.trailingKey) private var trailingSwipe = MobileSongSwipeAction.defaultTrailing
    @AppStorage("audio.sonokeep.songsTable.showFormat.v1") private var showFormatColumn = true
    @AppStorage("audio.sonokeep.songsTable.showDR.v1") private var showDRColumn = false
    @AppStorage("audio.sonokeep.songsTable.showBPM.v1") private var showBPMColumn = false
    @AppStorage("audio.sonokeep.songsTable.showKey.v1") private var showKeyColumn = false
    @AppStorage("audio.sonokeep.songsTable.showRating.v1") private var showRatingColumn = false

    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?

    public init(store: MobileLibraryStore) {
        self.store = store
        let initialQuery = SongListQuery(
            filter: .all,
            sort: .title,
            ascending: true,
            version: store.searchIndexVersion
        )
        if let hit = store.cachedSongListResult, hit.query == initialQuery {
            _displayedTracks = State(initialValue: hit.tracks)
            _displayedIndexByID = State(initialValue: hit.indexByID)
            _alphabetAnchors = State(initialValue: hit.anchors)
            _loadedQuery = State(initialValue: hit.query)
            _alphabetRailState = State(initialValue: AlphabetRailState(activeLetter: hit.anchors.first?.letter))
        }
    }

    private var query: SongListQuery {
        SongListQuery(filter: filterOption, sort: sortOption, ascending: sortAscending,
                      version: store.searchIndexVersion &+ (filterOption == .loved ? store.lovedVersion : 0))
    }

    private var effectiveWidth: CGFloat {
        measuredWidth > 0 ? measuredWidth : metrics.containerWidth
    }

    private var usesTable: Bool {
        horizontalSizeClass == .regular && !typeSize.isAccessibilitySize && effectiveWidth >= 580
    }

    private var showsAlbumColumn: Bool {
        effectiveWidth >= 680
    }

    private var selectedTracks: [Track] {
        displayedTracks.filter { selectedTrackIDs.contains($0.id) }
    }

    private var navigationTitleText: String {
        if isSelecting {
            return "\(selectedTrackIDs.count) Selected"
        }
        return "Songs"
    }

    private static func computeAlphabetAnchors(
        tracks: [Track],
        sort: MobileSongSortOption
    ) -> [AlphabetIndexAnchor] {
        guard sort == .title || sort == .artist || sort == .album, !tracks.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [AlphabetIndexAnchor] = []
        for (idx, track) in tracks.enumerated() {
            let value: String
            switch sort {
            case .artist:
                value = (track.sortArtist?.isEmpty == false ? track.sortArtist! : track.artistDisplay)
            case .album:
                value = (track.sortAlbum?.isEmpty == false ? track.sortAlbum! : track.album)
            default:
                value = (track.sortTitle?.isEmpty == false ? track.sortTitle! : track.displayTitle)
            }
            let letter = LibraryDatabase.alphabetBucket(for: value)
            if seen.insert(letter).inserted {
                result.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: idx))
            }
        }
        return result
    }

    @ViewBuilder
    private var iPadThumbnailFacetStrip: some View {
        let thumbPt = CGFloat(studio.value.iPadThumbnailSize.points)
        let artists = store.artists
        if !artists.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    Button {
                        selectedArtistFacet = nil
                    } label: {
                        let isAll = selectedArtistFacet == nil
                        VStack(spacing: 4) {
                            ZStack {
                                Circle().fill(isAll ? palette.accentSoftFill : palette.surfaceBackground)
                                Image(systemName: "person.2")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(isAll ? palette.accentColor : palette.secondaryInk)
                            }
                            .frame(width: thumbPt, height: thumbPt)
                            .overlay(Circle().stroke(isAll ? palette.selectionBorder : palette.separator, lineWidth: isAll ? 2 : 0.75))
                            Text("All")
                                .font(palette.captionFont(.caption, baseSize: 12))
                                .foregroundStyle(isAll ? palette.primaryInk : palette.secondaryInk)
                                .lineLimit(1)
                        }
                        .frame(minWidth: max(44, thumbPt + 12), minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedArtistFacet == nil ? .isSelected : [])

                    ForEach(artists) { artist in
                        let isSelected = selectedArtistFacet == artist.name
                        Button {
                            selectedArtistFacet = isSelected ? nil : artist.name
                        } label: {
                            VStack(spacing: 4) {
                                MobileArtworkImage(
                                    artworkHash: artist.artworkHash,
                                    trackFilePath: artist.tracks.first?.filePath,
                                    size: thumbPt,
                                    cornerRadius: thumbPt / 2,
                                    cache: store.artworkCache
                                )
                                .frame(width: thumbPt, height: thumbPt)
                                .overlay(Circle().stroke(isSelected ? palette.selectionBorder : palette.separator.opacity(0.6), lineWidth: isSelected ? 2 : 0.75))
                                Text(artist.name)
                                    .font(palette.captionFont(.caption, baseSize: 12))
                                    .foregroundStyle(isSelected ? palette.primaryInk : palette.secondaryInk)
                                    .lineLimit(1)
                                    .frame(maxWidth: max(60, thumbPt + 14))
                            }
                            .frame(minWidth: max(44, thumbPt + 12), minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, MobileDesignTokens.libraryMargin)
                .padding(.vertical, 8)
            }
            .background(palette.surfaceBackground)
            Divider()
        }
    }

    private var showsThumbnailFacetStrip: Bool {
        horizontalSizeClass == .regular && studio.value.iPadThumbnailFacets && !isSelecting
    }

    private func updateScrollActiveSongLetter(topIndex: Int?, items: [Track]) {
        guard let topIdx = topIndex, items.indices.contains(topIdx) else { return }
        guard sortOption == .title || sortOption == .artist || sortOption == .album else { return }
        let track = items[topIdx]
        let value: String
        switch sortOption {
        case .artist:
            value = (track.sortArtist?.isEmpty == false ? track.sortArtist! : track.artistDisplay)
        case .album:
            value = (track.sortAlbum?.isEmpty == false ? track.sortAlbum! : track.album)
        default:
            value = (track.sortTitle?.isEmpty == false ? track.sortTitle! : track.displayTitle)
        }
        let letter = LibraryDatabase.alphabetBucket(for: value)
        if alphabetRailState.activeLetter != letter {
            alphabetRailState.activeLetter = letter
        }
    }

    public var body: some View {
        let items: [Track] = {
            guard let facet = selectedArtistFacet else { return displayedTracks }
            return displayedTracks.filter {
                $0.albumArtistDisplay.caseInsensitiveCompare(facet) == .orderedSame
                || $0.artistDisplay.caseInsensitiveCompare(facet) == .orderedSame
            }
        }()
        let effectiveAnchors: [AlphabetIndexAnchor] = selectedArtistFacet == nil
            ? alphabetAnchors
            : Self.computeAlphabetAnchors(tracks: items, sort: sortOption)

        VStack(spacing: 0) {
            if showsThumbnailFacetStrip {
                iPadThumbnailFacetStrip
            } else if let activeFacet = selectedArtistFacet {
                HStack(spacing: 10) {
                    Label("Filtered by \(activeFacet)", systemImage: "line.3.horizontal.decrease.circle.fill")
                        .font(palette.captionFont(.subheadline, baseSize: 14).weight(.medium))
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                    Button {
                        selectedArtistFacet = nil
                    } label: {
                        Text("Clear")
                            .font(palette.captionFont(.subheadline, baseSize: 14).weight(.semibold))
                            .foregroundStyle(palette.accentColor)
                            .padding(.horizontal, 12)
                            .frame(minWidth: MobileDesignTokens.minTapTarget, minHeight: MobileDesignTokens.minTapTarget)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear artist filter \(activeFacet)")
                }
                .padding(.horizontal, MobileDesignTokens.libraryMargin)
                .background(palette.accentSoftFill)
                Divider()
            }

            Group {
                if loadedQuery == nil {
                    ProgressView("Loading songs...")
                } else if items.isEmpty {
                    ContentUnavailableView {
                        Label(filterOption == .all ? "No Songs" : "No Matching Songs", systemImage: "music.note")
                    } description: {
                        Text(filterOption == .all
                            ? "Songs you sync or import will appear here."
                            : "No songs match the current filter.")
                    } actions: {
                        if filterOption != .all || selectedArtistFacet != nil {
                            Button("Show All Songs") {
                                filterOption = .all
                                selectedArtistFacet = nil
                            }
                            .buttonStyle(.borderedProminent)
                            .mobileProminentButtonTint()
                        }
                    }
                } else if usesTable {
                    iPadSongsTable(items: items, anchors: effectiveAnchors)
                } else {
                    ScrollViewReader { proxy in
                        HStack(spacing: 0) {
                            List(selection: isSelecting ? $selectedTrackIDs : .constant(Set<UUID>())) {
                                if !isSelecting {
                                    MobilePlayShuffleBar(
                                        playTitle: "Play",
                                        regularMaxWidth: nil,
                                        onPlay: { store.play(tracks: items, startingAt: 0) },
                                        onShuffle: { store.play(tracks: items.shuffled(), startingAt: 0) }
                                    )
                                    .listRowSeparator(.hidden)
                                }

                                ForEach(items.indices, id: \.self) { index in
                                    let track = items[index]
                                    songRow(track: track, index: index, list: items)
                                        .listRowInsets(EdgeInsets(top: 8, leading: MobileDesignTokens.libraryMargin,
                                                                  bottom: 8, trailing: MobileDesignTokens.libraryMargin))
                                        .listRowBackground(index.isMultiple(of: 2) ? palette.surfaceBackground : palette.studio.zebraRow.color)
                                        .id(track.id)
                                        .tag(track.id)
                                        .onAppear {
                                            let top = visibleTracker.insert(index)
                                            updateScrollActiveSongLetter(topIndex: top, items: items)
                                        }
                                        .onDisappear {
                                            let top = visibleTracker.remove(index)
                                            updateScrollActiveSongLetter(topIndex: top, items: items)
                                        }
                                }
                            }
                            .listStyle(.plain)
                            .scrollContentBackground(.hidden)
                            .background(palette.canvasBackground)
                            .environment(\.editMode, .constant(isSelecting ? .active : .inactive))

                            if studio.value.showAlphabetIndex && !isSelecting && !effectiveAnchors.isEmpty {
                                MobileAlphabetIndexRail(
                                    anchors: effectiveAnchors,
                                    railState: alphabetRailState
                                ) { anchor in
                                    alphabetRailState.activeLetter = anchor.letter
                                    if items.indices.contains(anchor.firstRowIndex) {
                                        proxy.scrollTo(items[anchor.firstRowIndex].id, anchor: .top)
                                    }
                                }
                            }
                        }
                        .onChange(of: pendingScrollTrackID) { _, targetID in
                            guard let targetID else { return }
                            proxy.scrollTo(targetID, anchor: .top)
                            pendingScrollTrackID = nil
                        }
                    }
                }
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { measuredWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in measuredWidth = width }
            }
        )
        .navigationTitle(navigationTitleText)
        .task(id: query) {
            let request = query
            if let hit = store.cachedSongListResult, hit.query == request {
                if loadedQuery != request {
                    visibleTracker.reset()
                    displayedTracks = hit.tracks
                    displayedIndexByID = hit.indexByID
                    alphabetAnchors = hit.anchors
                    if let cur = alphabetRailState.activeLetter, !hit.anchors.contains(where: { $0.letter == cur }) {
                        alphabetRailState.activeLetter = hit.anchors.first?.letter
                    } else if alphabetRailState.activeLetter == nil {
                        alphabetRailState.activeLetter = hit.anchors.first?.letter
                    }
                    loadedQuery = request
                }
                return
            }
            let library = store.tracks
            let (updated, anchors, indexMap) = await Task.detached(priority: .userInitiated) {
                let rows = request.rows(in: library)
                let computedAnchors = Self.computeAlphabetAnchors(tracks: rows, sort: request.sort)
                var map: [UUID: Int] = [:]
                map.reserveCapacity(rows.count)
                for (i, t) in rows.enumerated() { map[t.id] = i }
                return (rows, computedAnchors, map)
            }.value
            guard !Task.isCancelled else { return }
            store.cachedSongListResult = MobileLibraryStore.CachedSongListResult(
                query: request,
                tracks: updated,
                indexByID: indexMap,
                anchors: anchors
            )
            visibleTracker.reset()
            displayedTracks = updated
            displayedIndexByID = indexMap
            alphabetAnchors = anchors
            if let cur = alphabetRailState.activeLetter, !anchors.contains(where: { $0.letter == cur }) {
                alphabetRailState.activeLetter = anchors.first?.letter
            } else if alphabetRailState.activeLetter == nil {
                alphabetRailState.activeLetter = anchors.first?.letter
            }
            loadedQuery = request
            if !selectedTrackIDs.isEmpty {
                selectedTrackIDs.formIntersection(updated.map(\.id))
            }
        }
        .toolbar {
            if isSelecting && !items.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    let allSelected = selectedTrackIDs.count == items.count
                    Button(allSelected ? "Deselect All" : "Select All") {
                        if allSelected {
                            selectedTrackIDs.removeAll()
                        } else {
                            selectedTrackIDs = Set(items.map(\.id))
                        }
                    }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isSelecting && studio.value.showAlphabetIndex && typeSize.isAccessibilitySize && !effectiveAnchors.isEmpty {
                    MobileAlphabetJumpMenu(
                        anchors: effectiveAnchors,
                        railState: alphabetRailState
                    ) { anchor in
                        alphabetRailState.activeLetter = anchor.letter
                        if items.indices.contains(anchor.firstRowIndex) {
                            pendingScrollTrackID = items[anchor.firstRowIndex].id
                        }
                    }
                }

                if usesTable {
                    Menu {
                        Toggle("Format", isOn: $showFormatColumn)
                        Toggle("Dynamic Range (DR)", isOn: $showDRColumn)
                        Toggle("BPM", isOn: $showBPMColumn)
                        Toggle("Key", isOn: $showKeyColumn)
                        Toggle("Rating", isOn: $showRatingColumn)
                    } label: {
                        Label("Columns", systemImage: "tablecells")
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Configure table columns")
                }

                if !isSelecting {
                    Menu {
                        Picker("Filter", selection: $filterOption) {
                            ForEach(MobileSongFilterOption.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        Divider()
                        Picker("Sort By", selection: Binding(
                            get: { sortOption },
                            set: { next in
                                sortOption = next
                                sortAscending = ![.recentlyAdded, .mostPlayed, .rating].contains(next)
                            }
                        )) {
                            ForEach(MobileSongSortOption.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        Divider()
                        Button {
                            sortAscending.toggle()
                        } label: {
                            Label(
                                sortAscending ? "Sort Descending" : "Sort Ascending",
                                systemImage: sortAscending ? "arrow.down" : "arrow.up"
                            )
                        }
                    } label: {
                        Label(
                            "Sort and Filter",
                            systemImage: filterOption != .all
                                ? "line.3.horizontal.decrease.circle.fill"
                                : (usesTable ? "line.3.horizontal.decrease.circle" : "arrow.up.arrow.down")
                        )
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel(filterOption != .all ? "Sort and filter songs, \(filterOption.title) active" : "Sort and filter songs")
                }

                Button(isSelecting ? "Done" : "Select") {
                    isSelecting.toggle()
                    if !isSelecting {
                        selectedTrackIDs.removeAll()
                    }
                }
                .mobilePointerHover(.highlight)
                .disabled(items.isEmpty && !isSelecting)
            }

            if isSelecting {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        let chosen = selectedTracks
                        guard !chosen.isEmpty else { return }
                        tracksToEditTags = chosen
                    } label: {
                        Label("Edit Tags", systemImage: "tag")
                    }
                    .disabled(selectedTrackIDs.isEmpty)

                    Spacer()

                    Button {
                        let ids = selectedTracks.map(\.id)
                        guard !ids.isEmpty else { return }
                        trackIDsToAddToPlaylist = ids
                    } label: {
                        Label("Add to Playlist", systemImage: "text.badge.plus")
                    }
                    .disabled(selectedTrackIDs.isEmpty)

                    Spacer()

                    Button(role: .destructive) {
                        let chosen = selectedTracks
                        guard !chosen.isEmpty else { return }
                        removal = SongRemoval(chosen)
                    } label: {
                        Label("Remove from Device", systemImage: "trash")
                    }
                    .disabled(selectedTrackIDs.isEmpty)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { tracksToEditTags != nil },
            set: { if !$0 { tracksToEditTags = nil } }
        )) {
            if let chosen = tracksToEditTags {
                MobileTagEditorSheet(tracks: chosen, store: store) {
                    if isSelecting {
                        selectedTrackIDs.removeAll()
                        isSelecting = false
                    }
                }
                .mobileSheetTheme()
            }
        }
        .sheet(isPresented: Binding(
            get: { trackIDsToAddToPlaylist != nil },
            set: { if !$0 { trackIDsToAddToPlaylist = nil } }
        )) {
            if let ids = trackIDsToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store) {
                    if isSelecting {
                        selectedTrackIDs.removeAll()
                        isSelecting = false
                    }
                }
                .mobileSheetTheme()
            }
        }
        .confirmSongRemoval($removal, store: store) {
            selectedTrackIDs.removeAll()
            isSelecting = false
        }
    }

    private func playTrackFromTable(_ track: Track, in items: [Track]) {
        guard !isSelecting, let idx = items.firstIndex(where: { $0.id == track.id }) else { return }
        store.play(tracks: items, startingAt: idx)
    }

    private func iPadSongsTable(items: [Track], anchors: [AlphabetIndexAnchor]) -> some View {
        let isNonColumnSort = [.recentlyAdded, .mostPlayed, .rating].contains(sortOption)
        let hasActiveSelection = !selectedTrackIDs.isEmpty
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                if hasActiveSelection {
                    Text("\(selectedTrackIDs.count) of \(items.count) selected")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryInk)
                        .monospacedDigit()

                    Button {
                        let chosen = items.filter { selectedTrackIDs.contains($0.id) }
                        guard !chosen.isEmpty else { return }
                        store.play(tracks: chosen, startingAt: 0)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .mobileProminentButtonTint()

                    Button {
                        let ids = items.filter { selectedTrackIDs.contains($0.id) }.map(\.id)
                        guard !ids.isEmpty else { return }
                        trackIDsToAddToPlaylist = ids
                    } label: {
                        Label("Playlist", systemImage: "text.badge.plus")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        let chosen = items.filter { selectedTrackIDs.contains($0.id) }
                        guard !chosen.isEmpty else { return }
                        tracksToEditTags = chosen
                    } label: {
                        Label("Tags", systemImage: "tag")
                    }
                    .buttonStyle(.bordered)

                    Button("Clear") {
                        selectedTrackIDs.removeAll()
                        isSelecting = false
                    }
                    .buttonStyle(.borderless)
                } else {
                    Button {
                        store.play(tracks: items, startingAt: 0)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .mobileProminentButtonTint()
                    .mobilePointerHover(.highlight)

                    Button {
                        store.play(tracks: items.shuffled(), startingAt: 0)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    .buttonStyle(.bordered)
                    .mobilePointerHover(.highlight)
                }

                Spacer()

                if isNonColumnSort {
                    Text("Sorted by \(sortOption.title)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.accentColor)
                }

                if studio.value.showAlphabetIndex && !isSelecting && !anchors.isEmpty {
                    MobileAlphabetJumpMenu(
                        anchors: anchors,
                        railState: alphabetRailState
                    ) { anchor in
                        alphabetRailState.activeLetter = anchor.letter
                        if items.indices.contains(anchor.firstRowIndex) {
                            pendingScrollTrackID = items[anchor.firstRowIndex].id
                        }
                    }
                }

                Text(MobileLibraryFormatting.songCountLabel(items.count))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, MobileDesignTokens.libraryMargin)
            .padding(.vertical, 10)

            Divider()

            ScrollViewReader { proxy in
                let indexByID: [UUID: Int] = selectedArtistFacet == nil
                    ? displayedIndexByID
                    : Dictionary(items.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
                HStack(spacing: 0) {
                    Group {
                        if #available(iOS 17.4, *) {
                            iPadConfigurableTable(items: items, indexByID: indexByID)
                        } else {
                            iPadLegacyTable(items: items, indexByID: indexByID)
                        }
                    }
                    .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
                    .contextMenu(forSelectionType: Track.ID.self) { selectedIDs in
                        if selectedIDs.count == 1,
                           let id = selectedIDs.first,
                           let track = items.first(where: { $0.id == id }) {
                            songActions(track: track, index: nil, list: items)
                        } else if !selectedIDs.isEmpty {
                            let chosen = items.filter { selectedIDs.contains($0.id) }
                            Button {
                                store.play(tracks: chosen, startingAt: 0)
                            } label: {
                                Label("Play \(MobileLibraryFormatting.songCountLabel(chosen.count))", systemImage: "play")
                            }
                            Button {
                                trackIDsToAddToPlaylist = chosen.map(\.id)
                            } label: {
                                Label("Add to Playlist", systemImage: "text.badge.plus")
                            }
                            Button {
                                tracksToEditTags = chosen
                            } label: {
                                Label("Edit Tags", systemImage: "tag")
                            }
                            Divider()
                            Button(role: .destructive) {
                                removal = SongRemoval(chosen)
                            } label: {
                                Label("Remove from Device", systemImage: "trash")
                            }
                        }
                    } primaryAction: { selectedIDs in
                        guard !isSelecting,
                              let id = selectedIDs.first,
                              let track = items.first(where: { $0.id == id }) else { return }
                        playTrackFromTable(track, in: items)
                    }

                    if studio.value.showAlphabetIndex && !isSelecting && !anchors.isEmpty {
                        MobileAlphabetIndexRail(
                            anchors: anchors,
                            railState: alphabetRailState
                        ) { anchor in
                            alphabetRailState.activeLetter = anchor.letter
                            if items.indices.contains(anchor.firstRowIndex) {
                                proxy.scrollTo(items[anchor.firstRowIndex].id, anchor: .top)
                            }
                        }
                    }
                }
                .onChange(of: pendingScrollTrackID) { _, targetID in
                    guard let targetID else { return }
                    proxy.scrollTo(targetID, anchor: .top)
                    pendingScrollTrackID = nil
                }
            }
            .onChange(of: tableSortOrder) { _, nextOrder in
                guard let primary = nextOrder.first else { return }
                sortAscending = (primary.order == .forward)
                switch primary.keyPath {
                case \Track.displayTitle: sortOption = .title
                case \Track.artistDisplay: sortOption = .artist
                case \Track.album: sortOption = .album
                case \Track.rating: sortOption = .rating
                case \Track.effectiveDurationSeconds: sortOption = .duration
                default: break
                }
            }
        }
    }

    @available(iOS 17.4, *)
    private func iPadConfigurableTable(items: [Track], indexByID: [UUID: Int]) -> some View {
        Table(items, selection: $selectedTrackIDs, sortOrder: $tableSortOrder) {
            TableColumn("Title", value: \.displayTitle) { track in
                tableTitleCell(track: track, rowIndex: indexByID[track.id], items: items)
            }
            .width(min: 180, ideal: 250)

            TableColumn("Artist", value: \.artistDisplay) { track in
                tableTextCell(track.artistDisplay, track: track, items: items)
            }
            .width(min: 110, ideal: 150)

            if showsAlbumColumn {
                TableColumn("Album", value: \.album) { track in
                    tableTextCell(track.album, track: track, items: items)
                }
                .width(min: 110, ideal: 145)
            }

            if showFormatColumn {
                TableColumn("Format") { track in
                    tableMonoCell(track.formatBadge, track: track, items: items)
                }
                .width(min: 76, ideal: 96, max: 120)
            }

            if showDRColumn {
                TableColumn("DR") { track in
                    tableMonoCell(track.dynamicRangeDR.map { "DR\($0)" } ?? "—", track: track, items: items)
                }
                .width(min: 48, ideal: 58, max: 72)
            }

            if showBPMColumn {
                TableColumn("BPM") { track in
                    tableMonoCell(track.bpm.map { "\($0)" } ?? "—", track: track, items: items)
                }
                .width(min: 52, ideal: 62, max: 76)
            }

            if showKeyColumn {
                TableColumn("Key") { track in
                    tableMonoCell(track.musicalKey?.isEmpty == false ? track.musicalKey! : "—", track: track, items: items)
                }
                .width(min: 56, ideal: 68, max: 86)
            }

            if showRatingColumn {
                TableColumn("Rating", value: \.rating) { track in
                    let stars = MobileLibraryFormatting.stars(fromRating: track.rating)
                    tableMonoCell(stars > 0 ? String(repeating: "★", count: stars) : "—", track: track, items: items)
                }
                .width(min: 68, ideal: 82, max: 96)
            }

            TableColumn("Time", value: \.effectiveDurationSeconds) { track in
                tableTimeCell(track: track, items: items)
            }
            .width(min: 92, ideal: 108, max: 130)
        }
    }

    @ViewBuilder
    private func iPadLegacyTable(items: [Track], indexByID: [UUID: Int]) -> some View {
        let hasAudioMeta = showFormatColumn || showDRColumn || showBPMColumn || showKeyColumn || showRatingColumn
        if showsAlbumColumn && hasAudioMeta {
            Table(items, selection: $selectedTrackIDs, sortOrder: $tableSortOrder) {
                TableColumn("Title", value: \.displayTitle) { track in
                    tableTitleCell(track: track, rowIndex: indexByID[track.id], items: items)
                }
                .width(min: 180, ideal: 240)
                TableColumn("Artist", value: \.artistDisplay) { track in
                    tableTextCell(track.artistDisplay, track: track, items: items)
                }
                .width(min: 110, ideal: 145)
                TableColumn("Album", value: \.album) { track in
                    tableTextCell(track.album, track: track, items: items)
                }
                .width(min: 110, ideal: 140)
                TableColumn("Info") { track in
                    tableMonoCell(combinedOptionalColumnSummary(for: track), track: track, items: items)
                }
                .width(min: 110, ideal: 150)
                TableColumn("Time", value: \.effectiveDurationSeconds) { track in
                    tableTimeCell(track: track, items: items)
                }
                .width(min: 92, ideal: 108, max: 130)
            }
        } else if showsAlbumColumn {
            Table(items, selection: $selectedTrackIDs, sortOrder: $tableSortOrder) {
                TableColumn("Title", value: \.displayTitle) { track in
                    tableTitleCell(track: track, rowIndex: indexByID[track.id], items: items)
                }
                .width(min: 190, ideal: 280)
                TableColumn("Artist", value: \.artistDisplay) { track in
                    tableTextCell(track.artistDisplay, track: track, items: items)
                }
                .width(min: 110, ideal: 160)
                TableColumn("Album", value: \.album) { track in
                    tableTextCell(track.album, track: track, items: items)
                }
                .width(min: 110, ideal: 150)
                TableColumn("Time", value: \.effectiveDurationSeconds) { track in
                    tableTimeCell(track: track, items: items)
                }
                .width(min: 96, ideal: 112, max: 136)
            }
        } else {
            Table(items, selection: $selectedTrackIDs, sortOrder: $tableSortOrder) {
                TableColumn("Title", value: \.displayTitle) { track in
                    tableTitleCell(track: track, rowIndex: indexByID[track.id], items: items)
                }
                .width(min: 190, ideal: 280)
                TableColumn("Artist", value: \.artistDisplay) { track in
                    tableTextCell(track.artistDisplay, track: track, items: items)
                }
                .width(min: 110, ideal: 160)
                TableColumn("Time", value: \.effectiveDurationSeconds) { track in
                    tableTimeCell(track: track, items: items)
                }
                .width(min: 96, ideal: 112, max: 136)
            }
        }
    }

    private func combinedOptionalColumnSummary(for track: Track) -> String {
        var parts: [String] = []
        if showFormatColumn { parts.append(track.formatBadge) }
        if showDRColumn, let dr = track.dynamicRangeDR { parts.append("DR\(dr)") }
        if showBPMColumn, let bpm = track.bpm { parts.append("\(bpm) BPM") }
        if showKeyColumn, let key = track.musicalKey, !key.isEmpty { parts.append(key) }
        if showRatingColumn {
            let stars = MobileLibraryFormatting.stars(fromRating: track.rating)
            if stars > 0 { parts.append(String(repeating: "★", count: stars)) }
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func draggedTracks(for track: Track, in items: [Track]) -> [Track] {
        if selectedTrackIDs.contains(track.id) && selectedTrackIDs.count > 1 {
            return items.filter { selectedTrackIDs.contains($0.id) }
        }
        return [track]
    }

    private func tableMonoCell(_ value: String, track: Track, items: [Track]) -> some View {
        Text(value)
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func tableTitleCell(track snapshot: Track, rowIndex: Int?, items: [Track]) -> some View {
        let track = store.track(by: snapshot.id) ?? snapshot
        let isPlayingThis = store.nowPlayingTrackID == track.id
        let content = HStack(spacing: 10) {
            Button {
                playTrackFromTable(track, in: items)
            } label: {
                ZStack {
                    MobileArtworkImage(
                        artworkHash: track.artworkHash,
                        trackFilePath: track.filePath,
                        size: 32,
                        cornerRadius: 4,
                        cache: store.artworkCache
                    )
                    .frame(width: 32, height: 32)

                    if isPlayingThis {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 32, height: 32)
                        Image(systemName: store.isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            Text(track.displayTitle)
                .font(.body.weight(isPlayingThis ? .semibold : .regular))
                .foregroundStyle(isPlayingThis ? palette.accentColor : Color.primary)
                .lineLimit(1)

            if track.isLoved {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(palette.accentColor)
                    .accessibilityLabel("Loved")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(isPlayingThis ? (store.isPlaybackPlaying ? "Playing" : "Paused") : "")

        content
            .mobilePointerHover(.highlight)
            .mobileDraggableTracks(draggedTracks(for: track, in: items))
            .modifier(swipeAccessibility(for: track))
            .onAppear {
                if let rowIndex {
                    let top = visibleTracker.insert(rowIndex)
                    updateScrollActiveSongLetter(topIndex: top, items: items)
                }
            }
            .onDisappear {
                if let rowIndex {
                    let top = visibleTracker.remove(rowIndex)
                    updateScrollActiveSongLetter(topIndex: top, items: items)
                }
            }
    }

    @ViewBuilder
    private func tableTextCell(_ value: String, track: Track, items: [Track]) -> some View {
        Text(value)
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func tableTimeCell(track: Track, items: [Track]) -> some View {
        HStack(spacing: 8) {
            Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .contentShape(Rectangle())

            if !isSelecting {
                songRowActionMenu(track: track, index: nil, list: items)
            }
        }
    }

    @ViewBuilder
    private func songActions(track: Track, index: Int?, list: [Track]) -> some View {
        MobileTrackActionsMenuContent(
            track: track,
            store: store,
            onPlay: {
                guard let start = index ?? list.firstIndex(where: { $0.id == track.id }) else { return }
                store.play(tracks: list, startingAt: start)
            },
            onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
            onEditTags: { tracksToEditTags = $0 },
            onRequestRemoval: { removal = $0 }
        )
    }

    private func songRowActionMenu(track: Track, index: Int?, list: [Track]) -> some View {
        Menu {
            songActions(track: track, index: index, list: list)
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .mobilePointerHover(.highlight)
        .accessibilityLabel("More actions for \(track.displayTitle)")
    }

    @ViewBuilder
    private func songRow(track snapshot: Track, index: Int, list: [Track]) -> some View {
        let track = store.track(by: snapshot.id) ?? snapshot
        if isSelecting {
            // Let native List selection own the tap, keyboard and VoiceOver behavior.
            songLabel(track)
        } else {
            HStack(spacing: 4) {
                Button { store.play(tracks: list, startingAt: index) } label: {
                    songLabel(track)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Plays this song and the songs that follow")
                .modifier(swipeAccessibility(for: track))
                songRowActionMenu(track: track, index: index, list: list)
            }
            .mobilePointerHover(.highlight)
            .mobileDraggableTrack(track)
            .contextMenu { songActions(track: track, index: index, list: list) }
            .modifier(SongSwipeEdge(edge: .leading, action: leadingSwipe, loved: track.isLoved) {
                performSwipe(leadingSwipe, track: track)
            })
            .modifier(SongSwipeEdge(edge: .trailing, action: trailingSwipe, loved: track.isLoved) {
                performSwipe(trailingSwipe, track: track)
            })
        }
    }

    private func swipeAccessibility(for track: Track) -> some ViewModifier {
        SongSwipeAccessibility(leading: leadingSwipe, trailing: trailingSwipe, loved: track.isLoved) {
            performSwipe($0, track: track)
        }
    }

    private func performSwipe(_ action: MobileSongSwipeAction, track: Track) {
        switch action {
        case .playNext, .addToQueue:
            if action == .playNext { store.playNext([track]) }
            else { store.addToQueue([track]) }
            MobileHaptics.queueAdded(reduceMotion: reduceMotion)
            return
        case .addToPlaylist: trackIDsToAddToPlaylist = [track.id]
        case .editTags: tracksToEditTags = [track]
        case .toggleLove:
            Task {
                await store.toggleLoved(for: track)
                if store.track(by: track.id)?.isLoved == !track.isLoved {
                    MobileHaptics.loveToggled(isLoved: !track.isLoved, reduceMotion: reduceMotion)
                }
            }
            return
        case .none: return
        }
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
    }

    private func songLabel(_ track: Track) -> some View {
        let isPlayingThis = store.nowPlayingTrackID == track.id
        return HStack(spacing: 10) {
            if !typeSize.isAccessibilitySize {
                ZStack {
                    MobileArtworkImage(
                        artworkHash: track.artworkHash,
                        trackFilePath: track.filePath,
                        size: 46,
                        cornerRadius: 6,
                        cache: store.artworkCache
                    )
                    .frame(width: 46, height: 46)

                    if isPlayingThis {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.black.opacity(0.42))
                            .frame(width: 46, height: 46)
                        Image(systemName: store.isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle)
                    .font(.body.weight(isPlayingThis ? .semibold : .regular))
                    .foregroundStyle(isPlayingThis ? palette.accentColor : Color.primary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)

                let subtitle = [track.artistDisplay, track.album]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                Text(subtitle)
                    .font(palette.captionFont(.footnote, baseSize: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }

            Spacer(minLength: 8)

            if track.isLoved {
                Image(systemName: "heart.fill")
                    .font(.caption)
                    .foregroundStyle(palette.accentColor)
                    .accessibilityLabel("Loved")
            }

            if !typeSize.isAccessibilitySize {
                Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                    .font(palette.captionFont(.footnote, baseSize: 13))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 40, alignment: .trailing)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(minHeight: 46)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(isPlayingThis ? (store.isPlaybackPlaying ? "Playing" : "Paused") : "")
    }
}

private extension MobileSongSwipeAction {
    func label(loved: Bool) -> String {
        self == .toggleLove ? (loved ? "Remove from Loved" : "Love Song") : title
    }
}

private struct SongSwipeEdge: ViewModifier {
    let edge: HorizontalEdge
    let action: MobileSongSwipeAction
    let loved: Bool
    let perform: () -> Void

    func body(content: Content) -> some View {
        if action == .none {
            content
        } else {
            content.swipeActions(edge: edge) {
                Button(action: perform) {
                    Label(action.label(loved: loved),
                          systemImage: action == .toggleLove && loved ? "heart.slash" : action.symbol)
                }
                .tint(action == .toggleLove ? Color.pink : (edge == .leading ? Color.indigo : Color.teal))
                .accessibilityLabel(action.label(loved: loved))
            }
        }
    }
}

private struct SongSwipeAccessibility: ViewModifier {
    let leading: MobileSongSwipeAction
    let trailing: MobileSongSwipeAction
    let loved: Bool
    let perform: (MobileSongSwipeAction) -> Void

    func body(content: Content) -> some View {
        let primary = leading == .none ? trailing : leading
        if primary == .none {
            content
        } else if trailing != .none && trailing != primary {
            content
                .accessibilityAction(named: Text(primary.label(loved: loved))) { perform(primary) }
                .accessibilityAction(named: Text(trailing.label(loved: loved))) { perform(trailing) }
        } else {
            content.accessibilityAction(named: Text(primary.label(loved: loved))) { perform(primary) }
        }
    }
}

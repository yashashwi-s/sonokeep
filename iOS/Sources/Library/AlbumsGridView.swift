import SonoKeepCore
import SwiftUI

/// Release-type filter for `AlbumsGridView`, separating Albums, EPs, Singles, and Compilations.
public enum MobileAlbumReleaseFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case album
    case ep
    case single
    case compilation

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return String(localized: "All")
        case .album: return String(localized: "Full Albums")
        case .ep: return String(localized: "EPs")
        case .single: return String(localized: "Singles")
        case .compilation: return String(localized: "Compilations")
        }
    }

    public func matches(_ album: GroupedAlbum) -> Bool {
        switch self {
        case .all: return true
        case .album: return album.releaseType == .album
        case .ep: return album.releaseType == .ep
        case .single: return album.releaseType == .single
        case .compilation: return album.releaseType == .compilation
        }
    }
}

public enum MobileAlbumSortOption: String, CaseIterable, Identifiable, Sendable {
    case artist
    case title
    case yearNewest
    case yearOldest
    case recentlyAdded

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .artist: return String(localized: "Album Artist")
        case .title: return String(localized: "Title")
        case .yearNewest: return String(localized: "Year (Newest)")
        case .yearOldest: return String(localized: "Year (Oldest)")
        case .recentlyAdded: return String(localized: "Recently Added")
        }
    }
}

private final class AlbumVisibleIndexTracker {
    private var indices = Set<Int>()
    func insert(_ index: Int) -> Int? { indices.insert(index); return indices.min() }
    func remove(_ index: Int) -> Int? { indices.remove(index); return indices.min() }
    func reset() { indices.removeAll(keepingCapacity: true) }
}

struct AlbumGridQuery: Hashable, Sendable {
    let filter: MobileAlbumReleaseFilter
    let sort: MobileAlbumSortOption
    let version: Int
    let search: String

    init(filter: MobileAlbumReleaseFilter, sort: MobileAlbumSortOption, version: Int, search: String) {
        self.filter = filter
        self.sort = sort
        self.version = version
        // The keyboard adds a space after a word it suggested, and no name contains that one.
        self.search = search.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Why the page shows no album, so that it can say what to do next.
    enum EmptyReason: Equatable {
        case noAlbums
        case filter
        case search
        case searchWithFilter
    }

    var emptyReason: EmptyReason {
        if search.isEmpty { return filter == .all ? .noAlbums : .filter }
        return filter == .all ? .search : .searchWithFilter
    }

    func compute(from albums: [GroupedAlbum]) -> [GroupedAlbum] {
        guard !Task.isCancelled else { return [] }
        let base = albums.filter {
            filter.matches($0) && (search.isEmpty || $0.title.localizedStandardContains(search)
                || $0.albumArtist.localizedStandardContains(search))
        }
        guard !Task.isCancelled else { return [] }
        switch sort {
        case .artist:
            return base.sorted { lhs, rhs in
                let c = lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
                if c != .orderedSame { return c == .orderedAscending }
                let y1 = lhs.year ?? Int.max
                let y2 = rhs.year ?? Int.max
                if y1 != y2 { return y1 < y2 }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .title:
            return base.sorted { lhs, rhs in
                let c = lhs.title.localizedStandardCompare(rhs.title)
                if c != .orderedSame { return c == .orderedAscending }
                return lhs.albumArtist.localizedStandardCompare(rhs.albumArtist) == .orderedAscending
            }
        case .yearNewest:
            return base.sorted { lhs, rhs in
                let y1 = lhs.year ?? Int.min
                let y2 = rhs.year ?? Int.min
                if y1 != y2 { return y1 > y2 }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .yearOldest:
            return base.sorted { lhs, rhs in
                let y1 = lhs.year ?? Int.max
                let y2 = rhs.year ?? Int.max
                if y1 != y2 { return y1 < y2 }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        case .recentlyAdded:
            // Precompute each album's latest dateAdded once in O(tracks) instead of allocating inside the comparator.
            var latestDates: [String: Date] = Dictionary(minimumCapacity: base.count)
            for album in base {
                if Task.isCancelled { return [] }
                var latest = Date.distantPast
                for track in album.tracks where track.dateAdded > latest {
                    latest = track.dateAdded
                }
                latestDates[album.id] = latest
            }
            return base.sorted { lhs, rhs in
                let d1 = latestDates[lhs.id] ?? .distantPast
                let d2 = latestDates[rhs.id] ?? .distantPast
                if d1 != d2 { return d1 > d2 }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
    }
}

/// The page without albums, the same for the grid, the archive and the rack.
struct MobileAlbumsEmptyView: View {
    let query: AlbumGridQuery
    let onShowAll: () -> Void

    var body: some View {
        switch query.emptyReason {
        case .noAlbums:
            ContentUnavailableView(
                "No Albums",
                systemImage: "square.stack",
                description: Text("Albums you sync or import will appear here.")
            )
        case .filter:
            ContentUnavailableView {
                Label("No \(query.filter.title)", systemImage: "square.stack")
            } description: {
                Text("No releases classified under \(query.filter.title).")
            } actions: {
                Button("Clear Filters", action: onShowAll)
                    .buttonStyle(MobileTextButtonStyle())
            }
        case .search:
            ContentUnavailableView.search(text: query.search)
        case .searchWithFilter:
            ContentUnavailableView {
                Label("No Matching Music", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("No results for “\(query.search)” with \(query.filter.title) selected.")
            } actions: {
                Button("Clear Filters", action: onShowAll)
                    .buttonStyle(MobileTextButtonStyle())
            }
        }
    }
}

/// High-frame-rate `LazyVGrid` of grouped albums using off-main-thread downscaled `MobileArtworkImage`.
public struct AlbumsGridView: View {

    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileStudio) private var studio

    /// Not for the pages that open with an order of their own, like Recently Added from Home.
    private let remembersOrder: Bool
    @State private var filter: MobileAlbumReleaseFilter
    @State private var sortOption: MobileAlbumSortOption
    private enum Presentation: String, CaseIterable {
        case grid = "Grid"
        case archive = "Chromatic Archive"
        case rack = "Record Rack"

        var icon: String {
            switch self {
            case .grid: "square.grid.2x2"
            case .archive: "swatchpalette"
            case .rack: "books.vertical"
            }
        }
    }
    @State private var presentation = Presentation.grid
    @State private var showEdition = false
    @State private var archiveRevision = 0
    @State private var search = ""
    @State private var cachedAlbums: [GroupedAlbum] = []
    @State private var albumAnchors: [AlphabetIndexAnchor] = []
    @State private var alphabetRailState = AlphabetRailState()
    @State private var pendingScrollAlbumID: String?
    @State private var visibleTracker = AlbumVisibleIndexTracker()
    @State private var loadedQuery: AlbumGridQuery?
    @State private var hasLoadedQuery = false
    @State private var albumToEditTags: GroupedAlbum?
    @State private var albumToAddToPlaylist: GroupedAlbum?
    @State private var removal: SongRemoval?
    @State private var rackOwnedPhysicallyOnly = false
    @AppStorage("audio.sonokeep.albumsGrid.columnCount.v1") private var pinnedColumnCount: Int = 0
    @State private var pinchStartColumnCount: Int? = nil

    public init(
        store: MobileLibraryStore,
        initialFilter: MobileAlbumReleaseFilter = .all,
        initialSort: MobileAlbumSortOption? = nil
    ) {
        self.store = store
        self.remembersOrder = initialSort == nil
        let initialSort = initialSort ?? RememberedAlbumOrder.load()
        _filter = State(initialValue: initialFilter)
        _sortOption = State(initialValue: initialSort)
        let initialQuery = AlbumGridQuery(
            filter: initialFilter,
            sort: initialSort,
            version: store.searchIndexVersion,
            search: ""
        )
        if let hit = store.cachedAlbumGridResult, hit.query == initialQuery {
            _cachedAlbums = State(initialValue: hit.albums)
            _albumAnchors = State(initialValue: hit.anchors)
            _alphabetRailState = State(initialValue: AlphabetRailState(activeLetter: hit.anchors.first?.letter))
            _loadedQuery = State(initialValue: hit.query)
            _hasLoadedQuery = State(initialValue: true)
        } else if !store.groupedAlbums.isEmpty, store.groupedAlbums.count <= 300 {
            // Sorting a small library takes a few milliseconds, so skip the loading spinner.
            let albums = initialQuery.compute(from: store.groupedAlbums)
            let anchors = Self.computeAlbumAnchors(albums: albums, sort: initialSort)
            _cachedAlbums = State(initialValue: albums)
            _albumAnchors = State(initialValue: anchors)
            _alphabetRailState = State(initialValue: AlphabetRailState(activeLetter: anchors.first?.letter))
            _loadedQuery = State(initialValue: initialQuery)
            _hasLoadedQuery = State(initialValue: true)
        }
    }

    private var gridQuery: AlbumGridQuery {
        AlbumGridQuery(filter: filter, sort: sortOption, version: store.searchIndexVersion, search: search)
    }

    private var emptyView: MobileAlbumsEmptyView {
        MobileAlbumsEmptyView(query: loadedQuery ?? gridQuery) { filter = .all }
    }

    private var isCompactGrid: Bool {
        metrics.containerWidth < 360
            || studio.value.shelf == .compactRows
            || studio.value.iPadThumbnailSize == .small
    }

    private var gridSpacing: CGFloat {
        isCompactGrid ? MobileDesignTokens.space12 : MobileDesignTokens.space16
    }

    private var catalogCornerRadius: CGFloat {
        studio.value.look.coverCornerOverride != nil ? palette.radius : 3
    }

    private var maxAllowedColumns: Int {
        let spacing = gridSpacing
        let usable = max(240, metrics.containerWidth - metrics.horizontalMargin * 2)
        return min(6, max(2, Int((usable + spacing) / (100 + spacing))))
    }

    private var automaticColumnCount: Int {
        let spacing = gridSpacing
        let usable = max(240, metrics.containerWidth - metrics.horizontalMargin * 2)
        return min(maxAllowedColumns, max(2, Int((usable + spacing) / (154 + spacing))))
    }

    private var effectiveColumnCount: Int {
        if (2...6).contains(pinnedColumnCount) {
            return min(maxAllowedColumns, max(2, pinnedColumnCount))
        }
        return automaticColumnCount
    }

    private var gridColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: gridSpacing, alignment: .top)]
        }
        // An adaptive column fell back to a single album per row on 393-point iPhones, because the
        // letter index beside the grid takes some of the width. The count here is never below two.
        return Array(repeating: GridItem(.flexible(), spacing: gridSpacing, alignment: .top), count: effectiveColumnCount)
    }

    private static func computeAlbumAnchors(
        albums: [GroupedAlbum],
        sort: MobileAlbumSortOption
    ) -> [AlphabetIndexAnchor] {
        guard sort == .title || sort == .artist, !albums.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [AlphabetIndexAnchor] = []
        for (idx, album) in albums.enumerated() {
            let raw = sort == .artist ? album.albumArtist : album.title
            let letter = LibraryDatabase.alphabetBucket(for: raw)
            if seen.insert(letter).inserted {
                result.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: idx))
            }
        }
        return result
    }

    private func updateScrollActiveAlbumLetter(topIndex: Int?, items: [GroupedAlbum]) {
        guard sortOption == .title || sortOption == .artist else { return }
        guard let topIdx = topIndex, items.indices.contains(topIdx) else { return }
        let raw = sortOption == .artist ? items[topIdx].albumArtist : items[topIdx].title
        let letter = LibraryDatabase.alphabetBucket(for: raw)
        if alphabetRailState.activeLetter != letter {
            alphabetRailState.activeLetter = letter
        }
    }

    private var cellArtworkPointSize: CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return 200 }
        let spacing = gridSpacing
        let usable = max(320, metrics.containerWidth - metrics.horizontalMargin * 2)
        let columns = max(2, effectiveColumnCount)
        let cellWidth = (usable - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        return min(240, max(100, cellWidth.rounded(.up)))
    }

    public var body: some View {
        let items = cachedAlbums
        Group {
            switch presentation {
            case .archive:
                VStack(spacing: 4) {
                    releaseTypeFilterBar
                    MobileChromaticArchive(albums: items, store: store, revision: archiveRevision, emptyView: emptyView)
                }
            case .rack:
                VStack(spacing: 4) {
                    releaseTypeFilterBar
                    MobileRecordRackView(albums: items, store: store, revision: archiveRevision,
                                         anchors: studio.value.showAlphabetIndex ? albumAnchors : [],
                                         railState: alphabetRailState, pendingID: $pendingScrollAlbumID,
                                         ownedPhysicallyOnly: $rackOwnedPhysicallyOnly, emptyView: emptyView)
                }
            case .grid:
                grid(items)
            }
        }
        .background(palette.canvasBackground)
        .searchable(text: $search, prompt: "Search albums or artists")
        .opensSongPages(store: store)
        .navigationTitle(presentation == .grid ? LocalizedStringKey("Albums") : LocalizedStringKey(presentation.rawValue))
        .onChange(of: sortOption) { _, sort in
            if remembersOrder { RememberedAlbumOrder.save(sort) }
        }
        .task(id: gridQuery) {
            let request = gridQuery
            if let hit = store.cachedAlbumGridResult, hit.query == request {
                if loadedQuery != request {
                    visibleTracker.reset()
                    cachedAlbums = hit.albums
                    archiveRevision += 1
                    albumAnchors = hit.anchors
                    if let cur = alphabetRailState.activeLetter, !hit.anchors.contains(where: { $0.letter == cur }) {
                        alphabetRailState.activeLetter = hit.anchors.first?.letter
                    } else if alphabetRailState.activeLetter == nil {
                        alphabetRailState.activeLetter = hit.anchors.first?.letter
                    }
                    loadedQuery = request
                    hasLoadedQuery = true
                }
                return
            }
            if !request.search.isEmpty {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let allAlbums = store.groupedAlbums
            let worker = Task.detached(priority: .userInitiated) {
                let items = request.compute(from: allAlbums)
                guard !Task.isCancelled else { return ([GroupedAlbum](), [AlphabetIndexAnchor](), [String: Int]()) }
                let computed = Self.computeAlbumAnchors(albums: items, sort: request.sort)
                guard !Task.isCancelled else { return ([GroupedAlbum](), [AlphabetIndexAnchor](), [String: Int]()) }
                var map: [String: Int] = Dictionary(minimumCapacity: items.count)
                for (i, album) in items.enumerated() {
                    if Task.isCancelled { return ([GroupedAlbum](), [AlphabetIndexAnchor](), [String: Int]()) }
                    map[album.id] = i
                }
                return (items, computed, map)
            }
            let (sorted, anchors, indexMap) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            store.cachedAlbumGridResult = MobileLibraryStore.CachedAlbumGridResult(
                query: request,
                albums: sorted,
                anchors: anchors,
                indexByID: indexMap
            )
            visibleTracker.reset()
            cachedAlbums = sorted
            archiveRevision += 1
            albumAnchors = anchors
            if let cur = alphabetRailState.activeLetter, !anchors.contains(where: { $0.letter == cur }) {
                alphabetRailState.activeLetter = anchors.first?.letter
            } else if alphabetRailState.activeLetter == nil {
                alphabetRailState.activeLetter = anchors.first?.letter
            }
            loadedQuery = request
            hasLoadedQuery = true
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("View", selection: $presentation) {
                        ForEach(Presentation.allCases, id: \.self) { mode in
                            Label(LocalizedStringKey(mode.rawValue), systemImage: mode.icon).tag(mode)
                        }
                    }
                    if presentation == .grid {
                        Divider()
                        Picker("Columns", selection: Binding(
                            get: { pinnedColumnCount == 0 ? 0 : min(maxAllowedColumns, max(2, pinnedColumnCount)) },
                            set: { pinnedColumnCount = $0 }
                        )) {
                            Text("Automatic").tag(0)
                            ForEach(2...maxAllowedColumns, id: \.self) { count in
                                Text("\(count) Columns").tag(count)
                            }
                        }
                    }
                    if presentation == .rack {
                        Picker("Shelf Finish", selection: studio.listeningChoice(\.linerTreatment)) {
                            ForEach(StudioLinerTreatment.allCases) { finish in
                                mobileChoiceLabel(finish.displayName, paid: finish.isStudioPass, owned: studio.owned).tag(finish)
                            }
                        }
                    }
                } label: {
                    Image(systemName: presentation.icon).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Album view")
                .accessibilityValue(Text(LocalizedStringKey(presentation.rawValue)))
                if presentation != .archive {
                    Button { showEdition = true } label: {
                        Label("Archive Edition", systemImage: "square.and.arrow.up").frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(items.isEmpty)
                }
                if presentation != .archive
                    && !(presentation == .rack && rackOwnedPhysicallyOnly)
                    && studio.value.showAlphabetIndex
                    && dynamicTypeSize.isAccessibilitySize
                    && !albumAnchors.isEmpty
                    && !items.isEmpty {
                    MobileAlphabetJumpMenu(
                        anchors: albumAnchors,
                        railState: alphabetRailState
                    ) { anchor in
                        alphabetRailState.activeLetter = anchor.letter
                        if items.indices.contains(anchor.firstRowIndex) {
                            pendingScrollAlbumID = items[anchor.firstRowIndex].id
                        }
                    }
                }

                if presentation != .archive {
                    Menu {
                        Picker("Sort By", selection: $sortOption) {
                            ForEach(MobileAlbumSortOption.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                    .mobilePointerHover(.highlight)
                    .accessibilityLabel("Sort albums")
                }
            }
        }
        .sheet(isPresented: $showEdition) {
            MobileArchiveEditionSheet(albums: items, store: store).mobileSheetTheme()
        }
        .sheet(item: $albumToEditTags) { album in
            MobileTagEditorSheet(tracks: album.tracks, store: store)
                .mobileSheetTheme()
        }
        .sheet(item: $albumToAddToPlaylist) { album in
            AddToPlaylistSheet(trackIDs: album.trackIDs, store: store)
                .mobileSheetTheme()
        }
        .confirmSongRemoval($removal, store: store)
    }

    private func grid(_ items: [GroupedAlbum]) -> some View {
        let showsRail = studio.value.showAlphabetIndex && !albumAnchors.isEmpty && !items.isEmpty && !dynamicTypeSize.isAccessibilitySize
        return ScrollViewReader { proxy in
            ZStack(alignment: .trailing) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        releaseTypeFilterBar

                        if !hasLoadedQuery && !store.groupedAlbums.isEmpty {
                            ProgressView("Loading albums...")
                                .frame(maxWidth: .infinity)
                                .padding(.top, 44)
                        } else if items.isEmpty {
                            emptyView
                                .padding(.top, 44)
                        } else {
                            let artSize = cellArtworkPointSize
                            LazyVGrid(columns: gridColumns, spacing: gridSpacing) {
                                ForEach(NumberedRows(items)) { row in
                                    let index = row.index
                                    let album = row.item
                                    albumGridCell(album, artworkSize: artSize)
                                        .id(album.id)
                                        .onAppear {
                                            let top = visibleTracker.insert(index)
                                            updateScrollActiveAlbumLetter(topIndex: top, items: items)
                                        }
                                        .onDisappear {
                                            let top = visibleTracker.remove(index)
                                            updateScrollActiveAlbumLetter(topIndex: top, items: items)
                                        }
                                }
                            }
                            .padding(.leading, metrics.horizontalMargin)
                            .padding(.trailing, showsRail ? MobileDesignTokens.minTapTarget - 8 : metrics.horizontalMargin)
                            .padding(.bottom, 24)
                        }
                    }
                    .padding(.top, 8)
                }
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            guard !dynamicTypeSize.isAccessibilitySize else { return }
                            let base = pinchStartColumnCount ?? effectiveColumnCount
                            if pinchStartColumnCount == nil {
                                pinchStartColumnCount = base
                            }
                            let delta: Int
                            if value.magnification > 1.38 {
                                delta = -2
                            } else if value.magnification > 1.16 {
                                delta = -1
                            } else if value.magnification < 0.72 {
                                delta = 2
                            } else if value.magnification < 0.86 {
                                delta = 1
                            } else {
                                delta = 0
                            }
                            let target = min(maxAllowedColumns, max(2, base + delta))
                            if target != effectiveColumnCount {
                                if reduceMotion {
                                    pinnedColumnCount = target
                                } else {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        pinnedColumnCount = target
                                    }
                                }
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            }
                        }
                        .onEnded { _ in
                            pinchStartColumnCount = nil
                        }
                )

                if showsRail {
                    MobileAlphabetIndexRail(
                        anchors: albumAnchors,
                        railState: alphabetRailState
                    ) { anchor in
                        alphabetRailState.activeLetter = anchor.letter
                        if items.indices.contains(anchor.firstRowIndex) {
                            proxy.scrollTo(items[anchor.firstRowIndex].id, anchor: .top)
                        }
                    }
                    .padding(.top, 56) // leaves the row of filters free
                }
            }
            .onChange(of: pendingScrollAlbumID) { _, targetID in
                guard let targetID else { return }
                proxy.scrollTo(targetID, anchor: .top)
                pendingScrollAlbumID = nil
            }
        }
    }

    @ViewBuilder
    private var releaseTypeFilterBar: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker("Release Type", selection: $filter) {
                ForEach(MobileAlbumReleaseFilter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, metrics.horizontalMargin)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MobileAlbumReleaseFilter.allCases) { option in
                        let selected = filter == option
                        Button {
                            filter = option
                        } label: {
                            Text(option.title)
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    selected
                                        ? palette.accentSoftFill
                                        : Color(uiColor: .secondarySystemFill),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(selected ? palette.selectionBorder : Color.clear, lineWidth: palette.hairlineWidth)
                                )
                                .foregroundStyle(selected ? palette.accentColor : palette.primaryInk)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .mobilePointerHover(.highlight)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            .contentMargins(.horizontal, metrics.horizontalMargin, for: .scrollContent)
        }
    }

    private func albumGridCell(_ album: GroupedAlbum, artworkSize: CGFloat) -> some View {
        let canvasRGB = studio.value.oledPureBlackAccessibility ? StudioSRGB.black : palette.studio.surfaces.canvas
        let matteRGB = palette.studio.surfaces.surface
        let secondaryLine = albumYearAndEditionLine(for: album)

        return SongPageLink(.album(album.id)) {
            VStack(alignment: .leading, spacing: MobileDesignTokens.space8) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        // The size of this column, not of the page: a cover may never grow over the gap beside it.
                        GeometryReader { slot in
                            MobileCatalogSleeveView(
                                artworkHash: album.artworkHash,
                                trackFilePath: album.artworkFallbackFilePath,
                                title: album.title.shownName,
                                subtitle: album.albumArtist.shownName,
                                targetPointSize: artworkSize,
                                slotSize: slot.size.width,
                                frameStyle: studio.value.artworkFrame,
                                cleanCornerRadius: catalogCornerRadius,
                                canvasRGB: canvasRGB,
                                matteRGB: matteRGB,
                                cache: store.artworkCache
                            )
                        }
                    }

                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title.shownName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                    Text(album.albumArtist.shownName)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                    if !secondaryLine.isEmpty {
                        Text(secondaryLine)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                            .monospacedDigit()
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .mobilePointerHover(.lift)
        .mobileDraggableTracks(album.tracks)
        .contextMenu {
            MobileAlbumActionsMenuContent(
                album: album,
                store: store,
                onAddToPlaylist: { albumToAddToPlaylist = $0 },
                onEditTags: { albumToEditTags = $0 },
                onRequestRemoval: { removal = $0 }
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(albumAccessibilityLabel(album))
    }

    private func albumYearAndEditionLine(for album: GroupedAlbum) -> String {
        var parts: [String] = []
        if let year = album.year, year > 0 {
            parts.append(String(year))
        }
        if album.releaseType != .album {
            parts.append(album.releaseType.displayName)
        }
        if album.discCount > 1 {
            parts.append(countText(album.discCount, "disc"))
        }
        return parts.joined(separator: " · ")
    }

    private func albumAccessibilityLabel(_ album: GroupedAlbum) -> String {
        var parts = [String(localized: "\(album.title.shownName) by \(album.albumArtist.shownName)")]
        if let year = album.year {
            parts.append(String(year))
        }
        parts.append(album.releaseType.displayName)
        parts.append(MobileLibraryFormatting.songCountLabel(album.trackCount))
        return parts.joined(separator: ", ")
    }
}

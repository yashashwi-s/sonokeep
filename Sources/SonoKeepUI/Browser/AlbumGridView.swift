import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepIntegrations

// MARK: - Pure Unit-Testable Album Grid Keyboard Navigator

public struct AlbumGridNavigator: Sendable, Equatable {
    public enum Direction: Sendable, Equatable {
        case left
        case right
        case up
        case down
        case home
        case end
    }

    public enum ReturnAction: Sendable, Equatable {
        case openDetail(index: Int)
        case playFocusedAlbum(index: Int)
        case none
    }

    public enum ClickAction: Sendable, Equatable {
        /// `movesAlbum`: a panel in a row above closes, so the clicked album slides from under the pointer.
        case open(movesAlbum: Bool)
        case closeUnlessDoubleClicked
    }

    public enum SpaceAction: Sendable, Equatable {
        case togglePlayPause
        case playFocusedAlbum(index: Int)
        case ignored
    }

    public struct EscapeResult: Sendable, Equatable {
        public let focusedIndex: Int?
        public let expandedIndex: Int?
        public let handled: Bool

        public init(focusedIndex: Int?, expandedIndex: Int?, handled: Bool) {
            self.focusedIndex = focusedIndex
            self.expandedIndex = expandedIndex
            self.handled = handled
        }
    }

    public init() {}

    /// Computes dynamic grid column count from available viewport width, card size, and spacing.
    public static func columnsCount(
        availableWidth: CGFloat,
        cardSize: CGFloat,
        spacing: CGFloat = 16,
        minColumns: Int = 2
    ) -> Int {
        let clampedWidth = max(200, availableWidth)
        let clampedCard = max(80, cardSize)
        let computed = Int((clampedWidth + spacing) / (clampedCard + spacing))
        return max(max(1, minColumns), computed)
    }

    /// Computes exact fixed tile width for `columnCount` cards fitting within `availableWidth`.
    public static func tileWidth(
        availableWidth: CGFloat,
        columnCount: Int,
        spacing: CGFloat = 16,
        minTileWidth: CGFloat = 116
    ) -> CGFloat {
        let cols = max(1, columnCount)
        let clampedWidth = max(200, availableWidth)
        return max(minTileWidth, floor((clampedWidth - spacing * CGFloat(cols - 1)) / CGFloat(cols)))
    }

    /// Moves selection index cleanly across a 2D album grid, clamped to `[0, itemCount - 1]`.
    public static func move(
        currentIndex: Int?,
        direction: Direction,
        itemCount: Int,
        columnsCount: Int
    ) -> Int? {
        guard itemCount > 0 else { return nil }
        let lastIndex = itemCount - 1
        let cols = max(1, columnsCount)

        switch direction {
        case .home:
            return 0
        case .end:
            return lastIndex
        case .left, .right, .up, .down:
            guard let rawCurrent = currentIndex else {
                return 0
            }
            let current = max(0, min(lastIndex, rawCurrent))
            switch direction {
            case .left:
                return max(0, current - 1)
            case .right:
                return min(lastIndex, current + 1)
            case .up:
                return max(0, current - cols)
            case .down:
                return min(lastIndex, current + cols)
            case .home, .end:
                return current
            }
        }
    }

    /// Convenience ID-based wrapper over `move(currentIndex:direction:itemCount:columnsCount:)`.
    public static func moveID(
        currentID: String?,
        in ids: [String],
        direction: Direction,
        columnsCount: Int
    ) -> String? {
        let currentIndex = currentID.flatMap { ids.firstIndex(of: $0) }
        guard let nextIndex = move(
            currentIndex: currentIndex,
            direction: direction,
            itemCount: ids.count,
            columnsCount: columnsCount
        ) else {
            return nil
        }
        return ids[nextIndex]
    }

    /// A click opens an album at once. Only closing the album that is already open waits, because the click may be the
    /// first half of a double click, which plays the album and leaves it open.
    public static func click(clickedIndex: Int?, expandedIndex: Int?, columnsCount: Int) -> ClickAction {
        guard let clickedIndex, let expandedIndex else { return .open(movesAlbum: false) }
        if expandedIndex == clickedIndex { return .closeUnlessDoubleClicked }
        let cols = max(1, columnsCount)
        return .open(movesAlbum: expandedIndex / cols < clickedIndex / cols)
    }

    /// Evaluates Return/Enter: opens detail when closed (or for a different album), plays focused album when detail is open.
    public static func handleReturn(
        focusedIndex: Int?,
        expandedIndex: Int?,
        itemCount: Int
    ) -> ReturnAction {
        guard itemCount > 0, let focused = focusedIndex, focused >= 0, focused < itemCount else {
            return .none
        }
        if expandedIndex == focused {
            return .playFocusedAlbum(index: focused)
        }
        return .openDetail(index: focused)
    }

    /// Evaluates Escape: closes inline detail panel while preserving keyboard focus on the selected album card.
    public static func handleEscape(
        focusedIndex: Int?,
        expandedIndex: Int?
    ) -> EscapeResult {
        guard let expanded = expandedIndex else {
            return EscapeResult(focusedIndex: focusedIndex, expandedIndex: nil, handled: false)
        }
        return EscapeResult(focusedIndex: focusedIndex ?? expanded, expandedIndex: nil, handled: true)
    }

    /// Evaluates Spacebar: ignores when editing text, toggles play/pause if the focused album is currently loaded,
    /// otherwise plays the focused album.
    public static func handleSpace(
        focusedIndex: Int?,
        itemCount: Int,
        isEditingText: Bool,
        isFocusedAlbumCurrent: Bool
    ) -> SpaceAction {
        guard !isEditingText else { return .ignored }
        if isFocusedAlbumCurrent {
            return .togglePlayPause
        }
        guard itemCount > 0, let focused = focusedIndex, focused >= 0, focused < itemCount else {
            return .ignored
        }
        return .playFocusedAlbum(index: focused)
    }

    /// Computes the index immediately after the row containing `expandedIndex` for inline detail panel insertion.
    public static func inlineDetailSplitIndex(
        expandedIndex: Int,
        itemCount: Int,
        columnsCount: Int
    ) -> Int {
        guard itemCount > 0 else { return 0 }
        let cols = max(1, columnsCount)
        let clamped = max(0, min(itemCount - 1, expandedIndex))
        return min(itemCount, ((clamped / cols) + 1) * cols)
    }
}

// MARK: - Album Grid View

public struct AlbumGridView: View {
    @EnvironmentObject private var appState: AppState

    private struct AlbumRefreshTrigger: Equatable {
        let qualityFilter: AlbumGridQualityFilter
        let sortOption: AlbumGridSortOption
        let selectedTypes: Set<AlbumType>
        let searchQuery: String
        let artworkRevision: Int
        let libraryDataRevision: Int
        let displayedTracksRevision: Int
        let isVirtualized: Bool
        let totalTracks: Int
        let sourceID: UUID?
        let includeOffline: Bool
    }

    private var storedCardSize: Double { appState.studioWorkspace.albumCoverZoomPoints }
    private var cardSize: Double { isDraggingCoverZoom ? draftCoverZoom : storedCardSize }
    @State private var draftCoverZoom: Double = 148
    @State private var isDraggingCoverZoom: Bool = false
    @State private var showCaptionControls = false
    @State private var shelfExpanded = true
    @AppStorage("albumGrid.sortOption") private var sortOptionRaw: String = AlbumGridSortOption.artist.rawValue
    @AppStorage("albumGrid.qualityFilter") private var qualityFilterRaw: String = AlbumGridQualityFilter.all.rawValue
    @AppStorage("albumGrid.collapseEditions") private var collapseEditions: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @StateObject private var viewModel = AlbumGridViewModel()
    @State private var focusedAlbumID: String?
    @State private var pendingScrollTarget: ScrollJumpRequest?
    private struct ScrollJumpRequest: Equatable {
        let nonce: UInt64
        let albumID: String
        let anchor: UnitPoint
    }
    @State private var scrollRequestNonce: UInt64 = 0
    private enum BrowserMode: String, CaseIterable {
        case grid = "Grid"
        case archive = "Chromatic Archive"
        case rack = "Record Rack"
    }
    @State private var mode: BrowserMode = .grid
    @State private var rack = RecordRackSnapshot()
    @State private var showEdition = false
    private var archive: Bool { mode == .archive }
    @State private var archiveOrder = ArchiveOrder()
    @State private var reverseAlbum: AlbumSummaryCardModel?
    @State private var selectedAlbumTypes: Set<AlbumType> = []
    @State private var currentColumnCount: Int = 4
    @State private var typeSelectBuffer: String = ""
    @State private var typeSelectResetTask: Task<Void, Never>?
    @State private var pendingCloseTask: Task<Void, Never>?
    @State private var doubleClickKeeper = AlbumDoubleClickKeeper()
    @State private var actionTask: Task<Void, Never>?
    @FocusState private var isGridFocused: Bool

    @State private var visibilityTracker = AlbumScrollVisibilityTracker()
    @State private var alphabetRailState = AlbumAlphabetRailState()

    private static var todayDateKey: String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    private var shouldShowOnThisDayShelf: Bool {
        !viewModel.anniversaries.isEmpty && appState.preferences.dismissedOnThisDayDateKey != Self.todayDateKey
    }

    private var sortOption: AlbumGridSortOption {
        AlbumGridSortOption(rawValue: sortOptionRaw) ?? .artist
    }

    /// Nothing while the scroll bars only show up when somebody scrolls.
    static var scrollBarWidth: CGFloat {
        guard NSScroller.preferredScrollerStyle == .legacy else { return 0 }
        return NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    }

    private var showsLetters: Bool {
        appState.studioWorkspace.showAlphabetIndex && (sortOption == .title || sortOption == .artist)
    }

    private var qualityFilter: AlbumGridQualityFilter {
        AlbumGridQualityFilter(rawValue: qualityFilterRaw) ?? .all
    }

    private var sortOptionBinding: Binding<AlbumGridSortOption> {
        Binding(
            get: { sortOption },
            set: { sortOptionRaw = $0.rawValue }
        )
    }

    private var qualityFilterBinding: Binding<AlbumGridQualityFilter> {
        Binding(
            get: { qualityFilter },
            set: { qualityFilterRaw = $0.rawValue }
        )
    }

    private func requestScroll(to albumID: String, anchor: UnitPoint = .center) {
        scrollRequestNonce &+= 1
        pendingScrollTarget = ScrollJumpRequest(nonce: scrollRequestNonce, albumID: albumID, anchor: anchor)
    }

    private func runGuardedAction(_ operation: @escaping @MainActor () async -> Void) {
        actionTask?.cancel()
        actionTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    private var currentQueryState: AlbumGridQueryState {
        AlbumGridQueryState(
            qualityFilter: qualityFilter,
            sortOption: sortOption,
            selectedTypes: selectedAlbumTypes,
            searchQuery: appState.searchQuery,
            sourceID: appState.virtualizedActiveSourceID,
            // As in a small library: albums on a drive that is away stay in the grid. Asked for only when there are
            // any, because leaving them out is faster.
            includeOffline: appState.libraryStats.offlineTrackCount > 0
        )
    }

    /// Albums read from the database do not follow the song list. During a scan they were read and laid out a second time
    /// for every part of it, as soon as the song list was sorted.
    @MainActor static func songListRevision(for state: AppState) -> Int {
        state.shouldUseSQLiteAlbumSummaries ? 0 : state.displayedTracksRevision
    }

    private var refreshTrigger: AlbumRefreshTrigger {
        AlbumRefreshTrigger(
            qualityFilter: qualityFilter,
            sortOption: sortOption,
            selectedTypes: selectedAlbumTypes,
            searchQuery: appState.searchQuery,
            artworkRevision: appState.artworkCacheRevision,
            libraryDataRevision: appState.libraryDataRevision,
            displayedTracksRevision: Self.songListRevision(for: appState),
            isVirtualized: appState.isVirtualizedLibraryMode,
            totalTracks: appState.libraryStats.totalTracks,
            sourceID: appState.virtualizedActiveSourceID,
            includeOffline: appState.libraryStats.offlineTrackCount > 0
        )
    }

    public static func trackRowAccessibilityLabel(track: Track, isPlaying: Bool) -> String {
        var parts: [String] = []
        if let num = track.trackNumber, num > 0 {
            parts.append(String(localized: "Track \(num)"))
        }
        parts.append(track.displayTitle)
        let artist = track.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty {
            parts.append(artist)
        }
        parts.append(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
        if isPlaying {
            parts.append(String(localized: "now playing"))
        }
        return parts.joined(separator: ", ")
    }

    public init() {}

    private struct AlbumAlphabetTaskKey: Equatable {
        let enabled: Bool
        let sortOption: AlbumGridSortOption
        let loadGeneration: UInt64
        let collapseEditions: Bool
        let count: Int
        let firstID: String?
        let lastID: String?
        let libraryRevision: Int
    }

    nonisolated static func computeAlbumAlphabetAnchors(
        albums: [AlbumSummaryCardModel],
        sortOption: AlbumGridSortOption
    ) -> [AlphabetIndexAnchor] {
        guard sortOption == .title || sortOption == .artist, !albums.isEmpty else { return [] }
        var seen = Set<String>()
        var result: [AlphabetIndexAnchor] = []
        for (idx, album) in albums.enumerated() {
            let raw = (sortOption == .artist ? album.albumArtist : album.album)
            let letter = LibraryDatabase.alphabetBucket(for: raw)
            if seen.insert(letter).inserted {
                result.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: idx))
            }
        }
        return result
    }

    public var body: some View {
        let displayed = viewModel.displayedAlbums
        VStack(spacing: 0) {
            if !appState.shouldShowEmptyLibrary {
                headerToolbar
                Divider()
            }

            if displayed.isEmpty {
                emptyState
            } else if archive {
                ChromaticArchiveView(model: viewModel, order: $archiveOrder, selectedID: $focusedAlbumID,
                                     columnCount: $currentColumnCount, select: selectSleeve, flip: flipSleeve,
                                     edition: { showEdition = true })
            } else if mode == .rack {
                RecordRackView(model: viewModel, rack: $rack, selectedID: $focusedAlbumID, sort: sortOption,
                               select: selectSleeve, open: openRackAlbum, flip: flipSleeve)
            } else {
                GeometryReader { geo in
                    let horizontalPadding: CGFloat = SKTokens.space16
                    let spacing: CGFloat = appState.studioDensity == .compact ? SKTokens.space12 : SKTokens.space16
                    // The cards leave room for the letters. Otherwise they pushed them out of the window, and nobody ever saw them.
                    let gridWidth = max(0, geo.size.width - (showsLetters ? AlphabetIndexRail.width : 0))
                    // A scroll bar that is always shown takes its width from the cards. Not counted, the page stuck out on both sides.
                    let availableWidth: CGFloat = max(200, gridWidth - Self.scrollBarWidth - horizontalPadding * 2)
                    let columnCount = AlbumGridNavigator.columnsCount(
                        availableWidth: availableWidth,
                        cardSize: cardSize,
                        spacing: spacing
                    )
                    let tileWidth = AlbumGridNavigator.tileWidth(
                        availableWidth: availableWidth,
                        columnCount: columnCount,
                        spacing: spacing
                    )
                    let gridColumns = Array(
                        repeating: GridItem(.fixed(tileWidth), spacing: spacing, alignment: .top),
                        count: columnCount
                    )
                    let artSize = max(64, tileWidth - 8)
                    let albums = displayed
                    let editionsByID = viewModel.displayedEditionsByID
                    let groupKeyByID = viewModel.displayedGroupKeyByID
                    let artworkFrame = appState.studioArtworkFrame
                    let captionTemplate = appState.studioWorkspace.albumCaptionTemplate
                    let hasCoverCornerOverride = appState.studioAppearance.coverCornerOverride != nil
                    let playlistMenuSignature = AlbumCardPlaylistMenuSignature(
                        items: appState.manualPlaylists.map { .init(id: $0.id, name: $0.name) }
                    )
                    let expandedIndex = viewModel.expandedAlbumID.flatMap { id in
                        albums.firstIndex(where: { $0.id == id })
                    }
                    let splitPoint = expandedIndex.map {
                        AlbumGridNavigator.inlineDetailSplitIndex(
                            expandedIndex: $0,
                            itemCount: albums.count,
                            columnsCount: columnCount
                        )
                    } ?? albums.count
                    let topSlice = albums[..<splitPoint]
                    let bottomSlice = albums[splitPoint..<albums.count]

                    ScrollViewReader { proxy in
                        HStack(spacing: 0) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: spacing) {
                                    if shouldShowOnThisDayShelf {
                                        DisclosureGroup("On This Day", isExpanded: $shelfExpanded) { onThisDayShelf }
                                    }

                                    // Persistent top grid avoids tearing down all cards when expanding/collapsing inline detail.
                                    LazyVGrid(columns: gridColumns, spacing: spacing) {
                                        ForEach(topSlice) { album in
                                            let groupKey = groupKeyByID[album.id] ?? album.id
                                            let editions = editionsByID[album.id] ?? [album]
                                            albumCard(
                                                album,
                                                tileWidth: tileWidth,
                                                groupKey: groupKey,
                                                editions: editions,
                                                artworkFrame: artworkFrame,
                                                captionTemplate: captionTemplate,
                                                hasCoverCornerOverride: hasCoverCornerOverride,
                                                playlistMenuSignature: playlistMenuSignature
                                            )
                                                .id(album.id)
                                                .onAppear {
                                                    visibilityTracker.noteAppear(
                                                        albumID: album.id,
                                                        albums: albums,
                                                        generation: viewModel.loadGeneration,
                                                        collapseEditions: collapseEditions,
                                                        sortOption: sortOption,
                                                        columnCount: columnCount,
                                                        artSize: artSize,
                                                        alphabetState: alphabetRailState,
                                                        appState: appState
                                                    )
                                                }
                                                .onDisappear {
                                                    visibilityTracker.noteDisappear(
                                                        albumID: album.id,
                                                        albums: albums,
                                                        sortOption: sortOption,
                                                        alphabetState: alphabetRailState
                                                    )
                                                }
                                        }
                                    }

                                    if let expandedIndex {
                                        let expandedAlbum = albums[expandedIndex]
                                        AlbumInlineDetailPanel(
                                            album: expandedAlbum,
                                            tracks: viewModel.expandedAlbumTracks,
                                            isLoadingTracks: viewModel.isLoadingExpandedTracks,
                                            onPlayAlbum: {
                                                runGuardedAction {
                                                    await viewModel.playAlbum(expandedAlbum, appState: appState)
                                                }
                                            },
                                            onPlayNext: {
                                                runGuardedAction {
                                                    await viewModel.queueAlbum(expandedAlbum, appState: appState, playNext: true)
                                                }
                                            },
                                            onQueueAlbum: {
                                                runGuardedAction {
                                                    await viewModel.queueAlbum(expandedAlbum, appState: appState, playNext: false)
                                                }
                                            },
                                            onFindCover: {
                                                openCoverFinder(for: expandedAlbum, pickLocalFirst: false)
                                            },
                                            onChooseCover: {
                                                openCoverFinder(for: expandedAlbum, pickLocalFirst: true)
                                            },
                                            onEditTags: {
                                                runGuardedAction {
                                                    await viewModel.openAlbumInTagWorkbench(expandedAlbum, appState: appState)
                                                }
                                            },
                                            onClose: {
                                                closeExpandedDetail(preserveFocusOn: expandedAlbum.id)
                                            }
                                        )
                                        .transition(.opacity)
                                    }

                                    // Persistent trailing grid (empty when collapsed) preserves structural stability.
                                    LazyVGrid(columns: gridColumns, spacing: spacing) {
                                        ForEach(bottomSlice) { album in
                                            let groupKey = groupKeyByID[album.id] ?? album.id
                                            let editions = editionsByID[album.id] ?? [album]
                                            albumCard(
                                                album,
                                                tileWidth: tileWidth,
                                                groupKey: groupKey,
                                                editions: editions,
                                                artworkFrame: artworkFrame,
                                                captionTemplate: captionTemplate,
                                                hasCoverCornerOverride: hasCoverCornerOverride,
                                                playlistMenuSignature: playlistMenuSignature
                                            )
                                                .id(album.id)
                                                .onAppear {
                                                    visibilityTracker.noteAppear(
                                                        albumID: album.id,
                                                        albums: albums,
                                                        generation: viewModel.loadGeneration,
                                                        collapseEditions: collapseEditions,
                                                        sortOption: sortOption,
                                                        columnCount: columnCount,
                                                        artSize: artSize,
                                                        alphabetState: alphabetRailState,
                                                        appState: appState
                                                    )
                                                }
                                                .onDisappear {
                                                    visibilityTracker.noteDisappear(
                                                        albumID: album.id,
                                                        albums: albums,
                                                        sortOption: sortOption,
                                                        alphabetState: alphabetRailState
                                                    )
                                                }
                                        }
                                    }
                                }
                                .padding(horizontalPadding)
                            }
                            .frame(width: gridWidth)

                            AlbumAlphabetRailHost(state: alphabetRailState) { anchor in
                                guard albums.indices.contains(anchor.firstRowIndex) else { return }
                                let targetID = albums[anchor.firstRowIndex].id
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.12)) {
                                    proxy.scrollTo(targetID, anchor: .top)
                                }
                            }
                        }
                        .task(id: AlbumAlphabetTaskKey(
                            enabled: showsLetters,
                            sortOption: sortOption,
                            loadGeneration: viewModel.loadGeneration,
                            collapseEditions: collapseEditions,
                            count: albums.count,
                            firstID: albums.first?.id,
                            lastID: albums.last?.id,
                            libraryRevision: appState.libraryDataRevision
                        )) {
                            visibilityTracker.reset()
                            guard showsLetters else {
                                alphabetRailState.setAnchors([])
                                return
                            }
                            let snapshot = albums
                            let option = sortOption
                            let computed: [AlphabetIndexAnchor]
                            if snapshot.count > 400 {
                                computed = await Task.detached(priority: .userInitiated) {
                                    Self.computeAlbumAlphabetAnchors(albums: snapshot, sortOption: option)
                                }.value
                            } else {
                                computed = Self.computeAlbumAlphabetAnchors(albums: snapshot, sortOption: option)
                            }
                            guard !Task.isCancelled else { return }
                            alphabetRailState.setAnchors(computed)
                        }
                        .onChange(of: pendingScrollTarget) { _, req in
                            guard let req else { return }
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                                proxy.scrollTo(req.albumID, anchor: req.anchor)
                            }
                        }
                        .onChange(of: columnCount) { _, newCount in
                            currentColumnCount = newCount
                        }
                        .onAppear {
                            currentColumnCount = columnCount
                            if let focusedAlbumID { proxy.scrollTo(focusedAlbumID, anchor: .center) }
                        }
                    }
                }
            }
        }
        .background(palette.background)
        .sheet(isPresented: $showEdition) {
            ArchiveEditionSheet(albums: archive && !archiveOrder.albums.isEmpty ? archiveOrder.albums : viewModel.albums,
                                selectedID: focusedAlbumID)
                .skThemedPresentation(appState: appState)
        }
        .sheet(item: $reverseAlbum) { album in
            ReverseSleeveSheet(album: album)
                .skThemedPresentation(appState: appState)
        }
        .focusable()
        .focused($isGridFocused)
        .focusEffectDisabledIfAvailable()
        .onKeyPress(.leftArrow, phases: [.down, .repeat]) { _ in
            navigateGrid(.left)
        }
        .onKeyPress(.rightArrow, phases: [.down, .repeat]) { _ in
            navigateGrid(.right)
        }
        .onKeyPress(.upArrow, phases: [.down, .repeat]) { _ in
            navigateGrid(.up)
        }
        .onKeyPress(.downArrow, phases: [.down, .repeat]) { _ in
            navigateGrid(.down)
        }
        .onKeyPress(.home, phases: .down) { _ in
            navigateGrid(.home)
        }
        .onKeyPress(.end, phases: .down) { _ in
            navigateGrid(.end)
        }
        .onKeyPress(.return, phases: .down) { _ in
            handleReturnKey()
        }
        .onKeyPress(.space, phases: .down) { press in
            if !typeSelectBuffer.isEmpty, PageKeyboard.isTypingAName {
                _ = handleTypeSelect(press)
                return .handled
            }
            return handleSpaceKey()
        }
        .onKeyPress(.escape, phases: .down) { _ in
            handleEscapeKey()
        }
        .onKeyPress(characters: .alphanumerics, phases: .down) { press in
            handleTypeSelect(press)
        }
        .onChange(of: mode) { _, next in
            if next != .archive { archiveOrder = ArchiveOrder() }
            if next != .rack { rack = RecordRackSnapshot() }
            isGridFocused = true
        }
        .onChange(of: collapseEditions) { _, enabled in
            viewModel.setCollapseEditions(enabled)
            reconcileFocusAfterReload()
        }
        .onChange(of: appState.studioWorkspace.albumCoverZoomPoints) { _, newVal in
            if !isDraggingCoverZoom {
                draftCoverZoom = newVal
            }
        }
        .onDisappear {
            typeSelectResetTask?.cancel()
            typeSelectResetTask = nil
            pendingCloseTask?.cancel()
            pendingCloseTask = nil
            doubleClickKeeper.release()
            actionTask?.cancel()
            actionTask = nil
            // An album that is not there must not take the filter away at the next visit.
            appState.pendingAlbumSelection = nil
        }
        .onAppear {
            draftCoverZoom = appState.studioWorkspace.albumCoverZoomPoints
            viewModel.setCollapseEditions(collapseEditions)
            viewModel.refresh(appState: appState, query: currentQueryState, debounce: false)
            applyPendingAlbumSelectionIfNeeded()
            PageKeyboard.giveBack(to: appState, tries: 30)
        }
        .onReceive(NotificationCenter.default.publisher(for: PageKeyboard.albumGridTakesIt)) { note in
            guard note.userInfo?["stateID"] as? ObjectIdentifier == ObjectIdentifier(appState) else { return }
            // Asked for before the grid was in the window, the focus is noted but not given. Only a change asks again.
            isGridFocused = false
            Task { isGridFocused = true }
        }
        .onChange(of: refreshTrigger) { oldValue, newValue in
            let isSearchOnlyChange =
                oldValue.searchQuery != newValue.searchQuery &&
                oldValue.qualityFilter == newValue.qualityFilter &&
                oldValue.sortOption == newValue.sortOption &&
                oldValue.selectedTypes == newValue.selectedTypes &&
                oldValue.artworkRevision == newValue.artworkRevision &&
                oldValue.libraryDataRevision == newValue.libraryDataRevision &&
                oldValue.displayedTracksRevision == newValue.displayedTracksRevision &&
                oldValue.isVirtualized == newValue.isVirtualized &&
                oldValue.totalTracks == newValue.totalTracks
            let sameSongs = oldValue.sourceID == newValue.sourceID && oldValue.includeOffline == newValue.includeOffline
            viewModel.refresh(appState: appState, query: currentQueryState, debounce: isSearchOnlyChange && sameSongs)
        }
        .onChange(of: viewModel.loadGeneration) { _, _ in
            reconcileFocusAfterReload()
            applyPendingAlbumSelectionIfNeeded()
        }
        .onChange(of: appState.pendingAlbumSelection) { _, _ in
            applyPendingAlbumSelectionIfNeeded()
        }
    }

    // MARK: - Keyboard Navigation Handlers

    private func selectSleeve(_ album: AlbumSummaryCardModel) {
        focusedAlbumID = album.id
        isGridFocused = true
        if viewModel.expandedAlbumID != nil, viewModel.expandedAlbumID != album.id {
            viewModel.scheduleExpandAlbum(nil, appState: appState)
        }
    }

    private func flipSleeve(_ album: AlbumSummaryCardModel) {
        selectSleeve(album)
        reverseAlbum = album
    }

    private func openRackAlbum(_ album: AlbumSummaryCardModel) {
        selectSleeve(album)
        mode = .grid
        if !viewModel.displayedAlbums.contains(where: { $0.id == album.id }),
           let groupKey = viewModel.displayedAlbumEntries.first(where: { entry in
               entry.editions.contains(where: { $0.id == album.id })
           })?.groupKey {
            viewModel.selectEdition(id: album.id, forGroupKey: groupKey)
        }
        viewModel.scheduleExpandAlbum(album, appState: appState)
        requestScroll(to: album.id, anchor: .center)
    }

    private func navigateGrid(_ direction: AlbumGridNavigator.Direction) -> KeyPress.Result {
        if mode == .rack {
            focusedAlbumID = rack.move(from: focusedAlbumID, direction: direction)
            return .handled
        }
        let albums = archive ? archiveOrder.albums : viewModel.displayedAlbums
        guard !albums.isEmpty else { return .ignored }
        isGridFocused = true
        let currentIndex = focusedAlbumID.flatMap { id in
            archive ? archiveOrder.indices[id] : albums.firstIndex(where: { $0.id == id })
        }
        guard let nextIndex = AlbumGridNavigator.move(
            currentIndex: currentIndex,
            direction: direction,
            itemCount: albums.count,
            columnsCount: currentColumnCount
        ) else {
            return .ignored
        }
        let target = albums[nextIndex]
        if archive {
            selectSleeve(target)
        } else {
            focusedAlbumID = target.id
            requestScroll(to: target.id, anchor: .center)
        }
        return .handled
    }

    private func handleTypeSelect(_ press: KeyPress) -> KeyPress.Result {
        let albums = archive ? archiveOrder.albums : viewModel.displayedAlbums
        guard !albums.isEmpty,
              !press.modifiers.contains(.command),
              !press.modifiers.contains(.control),
              !press.modifiers.contains(.option),
              !SKGlobalKeyMonitorPolicy.isEditableTextResponder(NSApp?.keyWindow?.firstResponder) else {
            return .ignored
        }
        PageKeyboard.noteTyping(press.characters)
        let chars = press.characters.trimmingCharacters(in: .newlines)
        guard !chars.isEmpty else { return .ignored }
        typeSelectBuffer += chars.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        typeSelectResetTask?.cancel()
        typeSelectResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            typeSelectBuffer = ""
        }
        let prefix = typeSelectBuffer
        let match = albums.first { album in
            let primary: String
            switch sortOption {
            case .artist:
                primary = album.displayArtist
            default:
                primary = album.displayAlbum
            }
            let foldedPrimary = primary.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            if foldedPrimary.hasPrefix(prefix) { return true }
            let foldedAlbum = album.album.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            return foldedAlbum.hasPrefix(prefix)
        }
        if let match {
            isGridFocused = true
            focusedAlbumID = match.id
            requestScroll(to: match.id, anchor: .center)
            return .handled
        }
        return .ignored
    }

    private func handleReturnKey() -> KeyPress.Result {
        if mode == .rack {
            guard let id = focusedAlbumID,
                  let match = viewModel.albums.first(where: { $0.id == id }) else {
                return .ignored
            }
            openRackAlbum(match)
            return .handled
        }
        if archive {
            guard let id = focusedAlbumID, let index = archiveOrder.indices[id] else { return .ignored }
            flipSleeve(archiveOrder.albums[index])
            return .handled
        }
        let albums = viewModel.displayedAlbums
        let focusedIndex = focusedAlbumID.flatMap { id in
            albums.firstIndex(where: { $0.id == id })
        }
        let expandedIndex = viewModel.expandedAlbumID.flatMap { id in
            albums.firstIndex(where: { $0.id == id })
        }
        switch AlbumGridNavigator.handleReturn(
            focusedIndex: focusedIndex,
            expandedIndex: expandedIndex,
            itemCount: albums.count
        ) {
        case .openDetail(let index):
            let album = albums[index]
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                viewModel.scheduleExpandAlbum(album, appState: appState)
            }
            requestScroll(to: album.id, anchor: .center)
            return .handled
        case .playFocusedAlbum(let index):
            let album = albums[index]
            runGuardedAction { await viewModel.playAlbum(album, appState: appState) }
            return .handled
        case .none:
            return .ignored
        }
    }

    private func handleSpaceKey() -> KeyPress.Result {
        let isEditingText = SKGlobalKeyMonitorPolicy.isEditableTextResponder(NSApp?.keyWindow?.firstResponder)
        let albums: [AlbumSummaryCardModel]
        if mode == .rack {
            albums = viewModel.albums
        } else if archive {
            albums = archiveOrder.albums
        } else {
            albums = viewModel.displayedAlbums
        }
        let focusedIndex = focusedAlbumID.flatMap { id in
            albums.firstIndex(where: { $0.id == id })
        }
        let focusedAlbum = focusedIndex.map { albums[$0] }
        let isCurrent = focusedAlbum.map {
            appState.isAlbumCurrentlyLoaded(
                album: $0.album,
                albumArtist: $0.albumArtist
            )
        } ?? false

        switch AlbumGridNavigator.handleSpace(
            focusedIndex: focusedIndex,
            itemCount: albums.count,
            isEditingText: isEditingText,
            isFocusedAlbumCurrent: isCurrent
        ) {
        case .togglePlayPause:
            if !appState.togglesPlayPauseOfLoadedAlbum(), let focusedAlbum {
                runGuardedAction { await viewModel.playAlbum(focusedAlbum, appState: appState) }
            }
            return .handled
        case .playFocusedAlbum(let index):
            let album = albums[index]
            runGuardedAction { await viewModel.playAlbum(album, appState: appState) }
            return .handled
        case .ignored:
            return .ignored
        }
    }

    private func handleEscapeKey() -> KeyPress.Result {
        let albums = viewModel.displayedAlbums
        let focusedIndex = focusedAlbumID.flatMap { id in
            albums.firstIndex(where: { $0.id == id })
        }
        let expandedIndex = viewModel.expandedAlbumID.flatMap { id in
            albums.firstIndex(where: { $0.id == id })
        }
        let result = AlbumGridNavigator.handleEscape(
            focusedIndex: focusedIndex,
            expandedIndex: expandedIndex
        )
        guard result.handled else { return .ignored }
        let keepID = result.focusedIndex.flatMap { idx in
            albums.indices.contains(idx) ? albums[idx].id : nil
        } ?? focusedAlbumID
        closeExpandedDetail(preserveFocusOn: keepID)
        return .handled
    }

    private func closeExpandedDetail(preserveFocusOn albumID: String?) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            viewModel.scheduleExpandAlbum(nil, appState: appState)
        }
        if let albumID {
            focusedAlbumID = albumID
        }
        isGridFocused = true
    }

    private func reconcileFocusAfterReload() {
        guard let focusedID = focusedAlbumID else { return }
        let albums = viewModel.displayedAlbums
        if !albums.contains(where: { $0.id == focusedID }) {
            focusedAlbumID = albums.first?.id
        }
    }

    // MARK: - Cover Finder & Pending Selection

    private func openCoverFinder(for album: AlbumSummaryCardModel, pickLocalFirst: Bool) {
        Task { @MainActor in
            let tracks = await viewModel.loadTracks(for: album, appState: appState)
            let req = CoverTargetResolver.request(for: album.asAlbumSummary, tracks: tracks)
            if pickLocalFirst {
                guard let imgURL = NativeFilePanels.chooseFile(
                    title: String(localized: "Choose Cover Art Image"),
                    allowedContentTypes: [.jpeg, .png, .webP]
                ) else { return }
                let model = CoverMatchPreviewModel(
                    requests: [req],
                    musicBrainzClient: appState.musicBrainzClient,
                    coverArtClient: appState.coverArtClient,
                    autoSearchOnAppear: false
                )
                if model.addLocalImage(url: imgURL) {
                    appState.presentCoverPreview(model) {
                        viewModel.refresh(appState: appState, query: currentQueryState, debounce: false)
                    }
                } else if let err = model.errorMessage {
                    appState.showToast(String(localized: "Invalid Image"), detail: err, isError: true)
                }
            } else {
                let model = CoverMatchPreviewModel(
                    requests: [req],
                    musicBrainzClient: appState.musicBrainzClient,
                    coverArtClient: appState.coverArtClient,
                    autoSearchOnAppear: true
                )
                appState.presentCoverPreview(model) {
                    viewModel.refresh(appState: appState, query: currentQueryState, debounce: false)
                }
            }
        }
    }

    /// The "Go to Album" the filter was taken away for.
    @State private var unfilteredFor: PendingAlbumSelection?

    /// The album that was asked for. Its name alone is enough only when all albums are there: behind a filter "Greatest Hits"
    /// would be the one of somebody else.
    nonisolated static func album(
        for pending: PendingAlbumSelection, shown: [AlbumSummaryCardModel], all: [AlbumSummaryCardModel], isWholeLibrary: Bool
    ) -> AlbumSummaryCardModel? {
        func isNamed(_ album: AlbumSummaryCardModel) -> Bool { album.album.caseInsensitiveCompare(pending.album) == .orderedSame }
        func isByArtist(_ album: AlbumSummaryCardModel) -> Bool {
            pending.albumArtist.isEmpty || album.albumArtist.caseInsensitiveCompare(pending.albumArtist) == .orderedSame
        }
        if let exact = shown.first(where: { isNamed($0) && isByArtist($0) }) ?? all.first(where: { isNamed($0) && isByArtist($0) }) {
            return exact
        }
        guard isWholeLibrary else { return nil }
        return shown.first(where: isNamed) ?? shown.first(where: {
            // Insights names an album without its "(Disc 1)".
            AlbumGrouper.stripDiscSuffix(from: $0.album).baseTitle.caseInsensitiveCompare(pending.album) == .orderedSame && isByArtist($0)
        })
    }

    private func applyPendingAlbumSelectionIfNeeded() {
        guard let pending = appState.pendingAlbumSelection else { return }
        let searchPool = viewModel.displayedAlbums
        let isFiltered = qualityFilter != .all || !selectedAlbumTypes.isEmpty
        let match = Self.album(
            for: pending, shown: searchPool, all: viewModel.albums,
            isWholeLibrary: !isFiltered && viewModel.loadedQuery?.searchQuery == appState.searchQuery
        )
        if let match {
            if !searchPool.contains(where: { $0.id == match.id }),
               let groupKey = viewModel.displayedAlbumEntries.first(where: { $0.editions.contains(where: { $0.id == match.id }) })?.groupKey {
                viewModel.selectEdition(id: match.id, forGroupKey: groupKey)
            }
            focusedAlbumID = match.id
            if mode == .rack {
                selectSleeve(match)
            } else if archive {
                flipSleeve(match)
            } else {
                viewModel.scheduleExpandAlbum(match, appState: appState)
                requestScroll(to: match.id, anchor: .center)
            }
            appState.pendingAlbumSelection = nil
            unfilteredFor = nil
        } else if viewModel.loadedQuery == currentQueryState, isFiltered {
            // Without the filter it was not there either, and now somebody has chosen a filter: that choice stays.
            guard unfilteredFor != pending else {
                unfilteredFor = nil
                appState.pendingAlbumSelection = nil
                return
            }
            unfilteredFor = pending
            // "Go to Album" while the page shows only Hi-Res, for example: the album would never come up.
            qualityFilterRaw = AlbumGridQualityFilter.all.rawValue
            selectedAlbumTypes.removeAll()
        }
    }

    // MARK: - Scope Bar

    /// What the bar above the albums can leave out, most spacious first.
    private enum BarRoom {
        case all, menuForMode, noSlider, menuForQuality
    }

    private var headerToolbar: some View {
        ViewThatFits(in: .horizontal) {
            headerBar(.all)
            headerBar(.menuForMode)
            headerBar(.noSlider)
            headerBar(.menuForQuality)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 28)
        .background(palette.background)
    }

    private func headerBar(_ room: BarRoom) -> some View {
        HStack(spacing: room == .menuForQuality ? 8 : 12) {
            if room == .menuForQuality {
                Menu(qualityFilterBinding.wrappedValue.title) {
                    Picker("Filter albums by quality", selection: qualityFilterBinding) {
                        ForEach(AlbumGridQualityFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Filter albums by quality")
            } else {
                StudioSegmentedControl(
                    options: AlbumGridQualityFilter.allCases.map { ($0, $0.title) },
                    selection: qualityFilterBinding,
                    equalWidth: false
                )
                .fixedSize()
                .accessibilityLabel("Filter albums by quality")
            }

            if viewModel.presentTypeCounts.count > 1 {
                albumTypeMenu.fixedSize()
            }

            if mode == .grid {
                Toggle(isOn: $collapseEditions) {
                    if room == .menuForQuality {
                        Label("Collapse Editions", systemImage: "square.stack").labelStyle(.iconOnly)
                    } else {
                        Text("Collapse Editions")
                    }
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .fixedSize()
                .help("Group multiple local editions or remasters of the same album into one card with an edition switcher")
            }

            Spacer(minLength: 0)

            Group {
                if room == .all {
                    StudioSegmentedControl(
                        options: BrowserMode.allCases.map { ($0, NSLocalizedString($0.rawValue, comment: "")) },
                        selection: $mode,
                        equalWidth: false
                    )
                    .accessibilityLabel("Album browser")
                } else {
                    Menu(LocalizedStringKey(mode.rawValue)) {
                        Picker("Album browser", selection: $mode) {
                            ForEach(BrowserMode.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                        }
                    }
                }
            }
            .controlSize(.small)
            .fixedSize()

            if !archive {
                albumSortMenu.fixedSize()
                if mode == .grid && (room == .all || room == .menuForMode) {
                    albumSizeSlider.fixedSize()
                }
                Button { showEdition = true } label: {
                    if room == .all {
                        Label("Archive Edition…", systemImage: "square.grid.3x3")
                    } else {
                        Image(systemName: "square.grid.3x3")
                    }
                }
                .fixedSize()
                .help("Archive Edition…").accessibilityLabel("Archive Edition…")
                .controlSize(.small).disabled(viewModel.albums.isEmpty)
            }
        }
        .padding(.horizontal, 12)
    }

    private var albumTypeMenu: some View {
        Menu {
            Button("All Types") {
                selectedAlbumTypes.removeAll()
            }
            Divider()
            ForEach(viewModel.presentTypeCounts) { item in
                Toggle(
                    "\(item.type.displayName) (\(item.count))",
                    isOn: Binding(
                        get: { selectedAlbumTypes.contains(item.type) },
                        set: { isOn in
                            if isOn {
                                selectedAlbumTypes.insert(item.type)
                            } else {
                                selectedAlbumTypes.remove(item.type)
                            }
                        }
                    )
                )
            }
        } label: {
            Text(
                selectedAlbumTypes.isEmpty
                    ? String(localized: "Type")
                    : (selectedAlbumTypes.count == 1
                        ? selectedAlbumTypes.first!.displayName
                        : String(localized: "Type (\(selectedAlbumTypes.count))"))
            )
        }
        .menuStyle(.button)
        .controlSize(.small)
        .accessibilityLabel("Filter albums by release type")
    }

    @ViewBuilder
    private var onThisDayShelf: some View {
        let items = Array(viewModel.anniversaries.prefix(8))
        if items.count == 1, let item = items.first {
            let fallbackPath = item.trackIDs.first.flatMap { appState.tracksByID[$0]?.filePath }
            HStack(alignment: .center, spacing: SKTokens.space12) {
                Button {
                    openOnThisDayItem(item)
                } label: {
                    HStack(alignment: .center, spacing: SKTokens.space12) {
                        StudioFramedArtwork(
                            style: appState.studioArtworkFrame,
                            size: 56,
                            cleanCornerRadius: palette.coverRadius
                        ) {
                            CachedArtworkView(
                                hash: item.artworkHash,
                                fallbackPath: fallbackPath,
                                size: 56,
                                cornerRadius: palette.coverRadius,
                                isRawFrameContent: true
                            )
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(GroupedNames.shown(item.album))
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            HStack(spacing: 5) {
                                Text(GroupedNames.shown(item.albumArtist))
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                                Text("·")
                                    .foregroundStyle(palette.tertiaryInk)
                                Text(item.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(palette.tertiaryInk)
                                    .lineLimit(1)
                            }
                            .font(SKTokens.captionFont(textSize))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("On This Day: \(item.album) by \(item.albumArtist), \(item.caption)")

                Spacer(minLength: SKTokens.space12)

                HStack(spacing: SKTokens.space8) {
                    Button {
                        playOnThisDayItem(item)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Play \(GroupedNames.shown(item.album))")

                    Button("Dismiss") {
                        appState.preferences.dismissedOnThisDayDateKey = Self.todayDateKey
                        appState.savePreferences()
                    }
                    .buttonStyle(.borderless)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .help("Hide On This Day for today")
                }
            }
            .skCard(padding: SKTokens.space12)
        } else {
            VStack(alignment: .leading, spacing: SKTokens.space8) {
                HStack(alignment: .firstTextBaseline) {
                    Spacer()
                    Button("Dismiss") {
                        appState.preferences.dismissedOnThisDayDateKey = Self.todayDateKey
                        appState.savePreferences()
                    }
                    .buttonStyle(.borderless)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .help("Hide On This Day for today")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: SKTokens.space12) {
                        ForEach(items) { item in
                            let fallbackPath = item.trackIDs.first.flatMap { appState.tracksByID[$0]?.filePath }
                            Button {
                                openOnThisDayItem(item)
                            } label: {
                                VStack(alignment: .leading, spacing: SKTokens.space4) {
                                    StudioFramedArtwork(
                                        style: appState.studioArtworkFrame,
                                        size: 108,
                                        cleanCornerRadius: palette.coverRadius
                                    ) {
                                        CachedArtworkView(
                                            hash: item.artworkHash,
                                            fallbackPath: fallbackPath,
                                            size: 108,
                                            cornerRadius: palette.coverRadius,
                                            isRawFrameContent: true
                                        )
                                    }
                                    Text(GroupedNames.shown(item.album))
                                        .font(SKTokens.captionFont(textSize, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text(GroupedNames.shown(item.albumArtist))
                                        .font(SKTokens.captionFont(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                    let captionParts = item.caption.components(separatedBy: " · ")
                                    if captionParts.count == 2 {
                                        Text("\(captionParts[0]) ago")
                                            .font(SKTokens.captionFont(textSize).monospacedDigit())
                                            .foregroundStyle(palette.tertiaryInk)
                                            .lineLimit(1)
                                        Text(captionParts[1].replacingOccurrences(of: " ", with: "\u{00A0}"))
                                            .font(SKTokens.captionFont(textSize).monospacedDigit())
                                            .foregroundStyle(palette.tertiaryInk)
                                            .lineLimit(1)
                                    } else {
                                        Text(item.caption)
                                            .font(SKTokens.captionFont(textSize).monospacedDigit())
                                            .foregroundStyle(palette.tertiaryInk)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .frame(width: 112, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(item.album) by \(item.albumArtist), \(item.caption)")
                        }
                    }
                }
            }
            .skCard(padding: SKTokens.space12)
        }
    }

    private func openOnThisDayItem(_ item: OnThisDayAnniversary) {
        let displayed = viewModel.displayedAlbums
        if let match = displayed.first(where: {
            $0.album.caseInsensitiveCompare(item.album) == .orderedSame
                && $0.albumArtist.caseInsensitiveCompare(item.albumArtist) == .orderedSame
        }) ?? viewModel.albums.first(where: {
            $0.album.caseInsensitiveCompare(item.album) == .orderedSame
                && $0.albumArtist.caseInsensitiveCompare(item.albumArtist) == .orderedSame
        }) {
            if !displayed.contains(where: { $0.id == match.id }),
               let groupKey = viewModel.displayedAlbumEntries.first(where: { $0.editions.contains(where: { $0.id == match.id }) })?.groupKey {
                viewModel.selectEdition(id: match.id, forGroupKey: groupKey)
            }
            focusedAlbumID = match.id
            viewModel.scheduleExpandAlbum(match, appState: appState)
            requestScroll(to: match.id, anchor: .center)
        } else if let song = item.trackIDs.lazy.compactMap({ appState.tracksByID[$0] }).first, !song.album.isEmpty {
            // Hidden by the filter or the search, or named with its "(Disc 1)" here.
            appState.goToAlbum(for: song)
        } else {
            playOnThisDayItem(item)
        }
    }

    private func playOnThisDayItem(_ item: OnThisDayAnniversary) {
        runGuardedAction {
            let resolved = await appState.songsUnlessStopped { await appState.resolveFullTracks(ids: item.trackIDs) }
            guard !Task.isCancelled else { return }
            if !resolved.isEmpty {
                await appState.playTracks(resolved)
            }
        }
    }

    private var albumSortMenu: some View {
        Menu {
            Picker("Sort Albums", selection: sortOptionBinding) {
                ForEach(AlbumGridSortOption.allCases) { opt in
                    Text(LocalizedStringKey(opt.rawValue)).tag(opt)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
        }
        .menuStyle(.button).buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Sort: \(NSLocalizedString(sortOption.rawValue, comment: ""))")
        .accessibilityLabel("Sort albums")
        .accessibilityValue(sortOption.rawValue)
    }

    private var albumSizeSlider: some View {
        HStack(spacing: 4) {
            Image(systemName: "square.grid.3x3")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
                .accessibilityHidden(true)
            Button { showCaptionControls.toggle() } label: {
                // One width for all sizes, so that nothing beside it moves while the slider does.
                Text("\(Int(cardSize)) pt").monospacedDigit().frame(minWidth: 42)
            }
                .popover(isPresented: $showCaptionControls) { StudioCaptionControls().padding().frame(width: 268) }
            Slider(
                value: Binding(
                    get: { cardSize },
                    set: { v in
                        draftCoverZoom = v
                        if !isDraggingCoverZoom {
                            appState.editWorkspace { $0.albumCoverZoomPoints = v }
                        }
                    }
                ),
                in: 96...320,
                step: 8,
                onEditingChanged: { editing in
                    isDraggingCoverZoom = editing
                    if editing {
                        draftCoverZoom = storedCardSize
                    } else {
                        let committed = draftCoverZoom
                        if abs(storedCardSize - committed) >= 0.5 {
                            appState.editWorkspace { $0.albumCoverZoomPoints = committed }
                        }
                    }
                }
            )
            .controlSize(.small)
            .frame(width: 84)
            .accessibilityLabel("Album cover size")
            Image(systemName: "square.grid.2x2")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Album Card

    private func select(_ album: AlbumSummaryCardModel) {
        isGridFocused = true
        focusedAlbumID = album.id
        pendingCloseTask?.cancel()
        pendingCloseTask = nil
        let albums = viewModel.displayedAlbums
        switch AlbumGridNavigator.click(
            clickedIndex: albums.firstIndex { $0.id == album.id },
            expandedIndex: viewModel.expandedAlbumID.flatMap { id in albums.firstIndex { $0.id == id } },
            columnsCount: currentColumnCount
        ) {
        case .open(let movesAlbum):
            if movesAlbum {
                doubleClickKeeper.keep(after: NSApp.currentEvent) { play(album) }
            }
            expand(album)
        case .closeUnlessDoubleClicked:
            let delayNs = UInt64(min(0.20, max(0.14, NSEvent.doubleClickInterval * 0.42)) * 1_000_000_000)
            pendingCloseTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled else { return }
                pendingCloseTask = nil
                if viewModel.expandedAlbumID == album.id { expand(nil) }
            }
        }
    }

    private func expand(_ album: AlbumSummaryCardModel?) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            viewModel.scheduleExpandAlbum(album, appState: appState)
        }
    }

    private func play(_ album: AlbumSummaryCardModel) {
        pendingCloseTask?.cancel()
        pendingCloseTask = nil
        isGridFocused = true
        focusedAlbumID = album.id
        runGuardedAction { await viewModel.playAlbum(album, appState: appState) }
    }

    private func albumCard(
        _ album: AlbumSummaryCardModel,
        tileWidth: CGFloat,
        groupKey: String = "",
        editions: [AlbumSummaryCardModel] = [],
        artworkFrame: StudioArtworkFrameStyle,
        captionTemplate: StudioCaptionTemplate,
        hasCoverCornerOverride: Bool,
        playlistMenuSignature: AlbumCardPlaylistMenuSignature
    ) -> some View {
        let firstTrack: Track? = album.trackIDs.first.flatMap { appState.tracksByID[$0] }
        let fallbackPath: String? = viewModel.isUsingSQLiteBacking ? nil : firstTrack?.filePath
        let firstTrackCaptionInfo: AlbumCardTrackCaptionInfo? = firstTrack.map {
            AlbumCardTrackCaptionInfo(
                formatDisplayName: $0.format.displayName,
                bitrateKbps: $0.bitrateKbps,
                dynamicRangeDR: $0.dynamicRangeDR
            )
        }
        let isFocused = (focusedAlbumID == album.id)
        let isExpanded = (viewModel.expandedAlbumID == album.id)
        let albumSongs: @MainActor () async -> [Track] = {
            await viewModel.loadTracks(for: album, appState: appState)
        }

        return AlbumGridCard(
            album: album,
            groupKey: groupKey,
            editions: editions,
            fallbackPath: fallbackPath,
            firstTrackCaptionInfo: firstTrackCaptionInfo,
            artSize: max(64, tileWidth - 8),
            isFocused: isFocused,
            isExpanded: isExpanded,
            showKeyboardFocusRing: isFocused && isGridFocused,
            captionTemplate: captionTemplate,
            artworkFrame: artworkFrame,
            hasCoverCornerOverride: hasCoverCornerOverride,
            playlistMenuSignature: playlistMenuSignature,
            onSelect: { select(album) },
            onSelectEdition: { chosen in
                if !groupKey.isEmpty {
                    viewModel.selectEdition(id: chosen.id, forGroupKey: groupKey)
                    focusedAlbumID = chosen.id
                    if viewModel.expandedAlbumID == album.id {
                        viewModel.scheduleExpandAlbum(chosen, appState: appState)
                    }
                }
            },
            onPlay: { play(album) },
            onQueue: {
                runGuardedAction { await viewModel.queueAlbum(album, appState: appState, playNext: false) }
            },
            onPlayNext: {
                runGuardedAction { await viewModel.queueAlbum(album, appState: appState, playNext: true) }
            },
            onAutoDJ: {
                runGuardedAction { await appState.startAutoDJ(seed: .album(album: album.album, albumArtist: album.albumArtist)) }
            },
            onFindCover: {
                openCoverFinder(for: album, pickLocalFirst: false)
            },
            onChooseCover: {
                openCoverFinder(for: album, pickLocalFirst: true)
            },
            onAutoTag: {
                Task {
                    let songs = await albumSongs()
                    if !songs.isEmpty { appState.activeSheet = .autoTagTracks(songs.map(\.id)) }
                }
            },
            onOpenWorkbench: {
                runGuardedAction { await viewModel.openAlbumInTagWorkbench(album, appState: appState) }
            },
            placesMenu: {
                AlbumPlacesMenu(album: album.album, artist: album.albumArtist, appState: appState, songs: albumSongs)
            },
            revealButton: {
                RevealAlbumButton(appState: appState, songs: albumSongs)
            }
        )
        .equatable()
        .frame(width: tileWidth, alignment: .topLeading)
    }

    @ViewBuilder
    private var emptyState: some View {
        if appState.shouldShowEmptyLibrary {
            LibraryEmptyStateView()
        } else if !viewModel.hasLoadedOnce || viewModel.isLoading || appState.isHydratingLargeLibrary {
            VStack(spacing: SKTokens.space12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Loading albums…")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            SonoKeepUnavailableView.search(text: appState.searchQuery)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if qualityFilter != .all {
            SonoKeepUnavailableView(
                String(localized: "No \(qualityFilter.title) Albums"),
                systemImage: "square.stack",
                description: Text("No albums match the current quality filter.")
            ) {
                Button("Show All Albums") {
                    qualityFilterRaw = AlbumGridQualityFilter.all.rawValue
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !selectedAlbumTypes.isEmpty {
            SonoKeepUnavailableView(
                String(localized: "No Matching Release Types"),
                systemImage: "square.stack",
                description: Text("No albums match the selected release type filter.")
            ) {
                Button("Show All Types") {
                    selectedAlbumTypes.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SonoKeepUnavailableView(
                String(localized: "No Albums"),
                systemImage: "square.stack",
                description: appState.libraryStats.totalTracks > 0
                    ? Text("Songs without an album tag are in All Tracks. Add an album name in the Inspector to see them here.")
                    : nil
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Individual Album Card

private struct AlbumCardTrackCaptionInfo: Equatable, Sendable {
    let formatDisplayName: String
    let bitrateKbps: Int
    let dynamicRangeDR: Int?
}

private struct AlbumCardPlaylistMenuSignature: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        let id: UUID
        let name: String
    }

    let items: [Item]
}

private struct AlbumGridCard: View, Equatable {
    @Environment(\.skArtworkContext) private var artworkContext
    @Environment(\.skArtworkRevision) private var artworkRevision
    @State private var representative: Track?

    private var detail: String {
        captionTemplate.detailTokens.compactMap { key -> String? in
            switch StudioCaptionToken(rawValue: key) {
            case .year: return album.year.map(String.init)
            case .hiRes: return album.isHiRes ? String(localized: "Hi-Res") : nil
            case .trackCount: return countText(album.trackCount, "track")
            case .discCount: return countText(album.discCount, "disc")
            case .format: return firstTrackCaptionInfo?.formatDisplayName ?? representative?.format.displayName ?? album.subtleFormatLabel
            case .bitrate:
                let kbps = firstTrackCaptionInfo?.bitrateKbps ?? representative?.bitrateKbps ?? 0
                return kbps > 0 ? String(localized: "\(kbps) kbps") : nil
            case .dr:
                return (firstTrackCaptionInfo?.dynamicRangeDR ?? representative?.dynamicRangeDR).map { String(localized: "DR\($0)") }
            default: return nil
            }
        }.joined(separator: captionTemplate.separator.glyph)
    }

    let album: AlbumSummaryCardModel
    let groupKey: String
    let editions: [AlbumSummaryCardModel]
    let fallbackPath: String?
    let firstTrackCaptionInfo: AlbumCardTrackCaptionInfo?
    let artSize: CGFloat
    let isFocused: Bool
    let isExpanded: Bool
    let showKeyboardFocusRing: Bool
    let captionTemplate: StudioCaptionTemplate
    let artworkFrame: StudioArtworkFrameStyle
    let hasCoverCornerOverride: Bool
    let playlistMenuSignature: AlbumCardPlaylistMenuSignature
    let onSelect: () -> Void
    let onSelectEdition: ((AlbumSummaryCardModel) -> Void)?
    let onPlay: () -> Void
    let onQueue: () -> Void
    let onPlayNext: () -> Void
    let onAutoDJ: () -> Void
    let onFindCover: () -> Void
    let onChooseCover: () -> Void
    let onAutoTag: () -> Void
    let onOpenWorkbench: () -> Void
    let placesMenu: () -> AlbumPlacesMenu
    let revealButton: () -> RevealAlbumButton

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @State private var loadedEdgeInk: (key: EdgeInkKey, result: ArtworkEdgeInkResult)?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.album == rhs.album
            && lhs.groupKey == rhs.groupKey
            && lhs.editions == rhs.editions
            && lhs.fallbackPath == rhs.fallbackPath
            && lhs.firstTrackCaptionInfo == rhs.firstTrackCaptionInfo
            && lhs.artSize == rhs.artSize
            && lhs.isFocused == rhs.isFocused
            && lhs.isExpanded == rhs.isExpanded
            && lhs.showKeyboardFocusRing == rhs.showKeyboardFocusRing
            && lhs.captionTemplate == rhs.captionTemplate
            && lhs.artworkFrame == rhs.artworkFrame
            && lhs.hasCoverCornerOverride == rhs.hasCoverCornerOverride
            && lhs.playlistMenuSignature == rhs.playlistMenuSignature
    }

    private struct EdgeInkKey: Equatable {
        let hash: String?
        let canvasHex: String
        let matteHex: String
        let revision: Int
    }

    private var isSelected: Bool {
        isFocused || isExpanded
    }

    private var catalogCornerRadius: CGFloat {
        hasCoverCornerOverride ? palette.coverRadius : SKTokens.artworkRadius
    }

    private var canvasSRGB: StudioSRGB {
        if let resolved = palette.resolved {
            return resolved.surfaces.canvas
        }
        if let bridged = StudioSRGB(ns: palette.backgroundNSColor) {
            return bridged
        }
        return colorScheme == .dark ? StudioSRGB(r: 24, g: 25, b: 27) : StudioSRGB(r: 246, g: 244, b: 238)
    }

    private var matteSRGB: StudioSRGB {
        if let resolved = palette.resolved {
            return resolved.surfaces.surface
        }
        if let bridged = StudioSRGB(ns: palette.surfaceNSColor) {
            return bridged
        }
        return canvasSRGB
    }

    // The two layers over the cover stand on their own: inside the body they are too much for the compiler of Xcode 27.

    private var editionsBadge: some View {
        VStack {
            HStack {
                Spacer()
                Menu {
                    ForEach(editions) { ed in
                        Button {
                            onSelectEdition?(ed)
                        } label: {
                            let yearPart = ed.year.map { " (\($0))" } ?? ""
                            let tier = ed.isHiRes ? " · " + String(localized: "Hi-Res") : (ed.isLossless ? " · " + String(localized: "Lossless") : "")
                            if ed.id == album.id {
                                Label("\(ed.album)\(yearPart)\(tier)", systemImage: "checkmark")
                            } else {
                                Text("\(ed.album)\(yearPart)\(tier)")
                            }
                        }
                    }
                } label: {
                    Text("\(editions.count) ED.")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(palette.background.opacity(0.92), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 0.75)
                        )
                }
                .menuStyle(.button).buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Switch between \(editions.count) collapsed local editions")
                .accessibilityLabel("\(editions.count) editions available, choose edition")
            }
            Spacer()
        }
        .padding(6)
    }

    @ViewBuilder
    private func hoverButtons(over resolvedEdgeInk: ArtworkEdgeInkResult) -> some View {
        let useMonoInverted = (palette.preset == .studioMono && palette.accentColor == .system)
        let queueGlyphIsLight = resolvedEdgeInk.overlayInkIsLight
        let queueNeedsOpaque = resolvedEdgeInk.overlayNeedsBacking
        let queueGlyphColor: Color = queueGlyphIsLight ? .white : .black
        let queueBackingColor: Color = queueNeedsOpaque
            ? (queueGlyphIsLight ? Color(white: 0.12) : Color(white: 0.94))
            : (queueGlyphIsLight ? Color.black.opacity(0.62) : Color.white.opacity(0.80))
        HStack(spacing: 5) {
            Button(action: onPlay) {
                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(useMonoInverted ? palette.surface : palette.onFill)
                    .frame(width: 26, height: 26)
                    .background(useMonoInverted ? palette.ink : palette.buttonFillColor, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Play Album")
            .accessibilityLabel("Play \(album.album)")

            Button(action: onQueue) {
                Image(systemName: "text.badge.plus")
                    .font(Font.caption.weight(.semibold))
                    .foregroundStyle(queueGlyphColor)
                    .frame(width: 26, height: 26)
                    .background(queueBackingColor, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Add Album to Queue")
            .accessibilityLabel("Add \(album.album) to queue")
        }
        .padding(6)
    }

    var body: some View {
        let canvasRGB = canvasSRGB
        let matteRGB = matteSRGB
        let edgeKey = EdgeInkKey(
            hash: album.artworkHash,
            canvasHex: canvasRGB.hexString,
            matteHex: matteRGB.hexString,
            revision: artworkRevision
        )
        let missingFallbackInk = ArtworkImageCache.missingArtworkEdgeInk(
            canvasRGB: canvasRGB,
            matteRGB: matteRGB,
            overlayCorner: .bottomTrailing
        )
        let resolvedEdgeInk: ArtworkEdgeInkResult = {
            guard let hash = album.artworkHash, !hash.isEmpty else {
                return missingFallbackInk
            }
            if let syncHit = artworkContext?.cache.cachedEdgeInk(
                hash: hash,
                canvasRGB: canvasRGB,
                matteRGB: matteRGB,
                overlayCorner: .bottomTrailing
            ) {
                return syncHit
            }
            if let stateHit = loadedEdgeInk, stateHit.key == edgeKey {
                return stateHit.result
            }
            return missingFallbackInk
        }()

        VStack(alignment: .leading, spacing: SKTokens.space8) {
            ZStack(alignment: .bottomTrailing) {
                StudioFramedArtwork(
                    style: artworkFrame,
                    size: artSize,
                    cleanCornerRadius: catalogCornerRadius,
                    edgeInk: resolvedEdgeInk
                ) {
                    CachedArtworkView(
                        hash: album.artworkHash,
                        fallbackPath: fallbackPath,
                        size: artSize,
                        cornerRadius: catalogCornerRadius,
                        isRawFrameContent: true,
                        preserveAspectRatio: true,
                        matteColor: matteRGB.color,
                        fallbackTitle: album.displayAlbum,
                        fallbackSubtitle: album.displayArtist,
                        computeEdgeSample: true
                    )
                }

                if editions.count > 1 { editionsBadge }
                if isHovering { hoverButtons(over: resolvedEdgeInk) }
            }
            .onHover { hovering in
                isHovering = hovering
            }
            .task(id: edgeKey) {
                guard let hash = album.artworkHash, !hash.isEmpty, let ctx = artworkContext else {
                    loadedEdgeInk = nil
                    return
                }
                if let hit = ctx.cache.cachedEdgeInk(
                    hash: hash,
                    canvasRGB: canvasRGB,
                    matteRGB: matteRGB,
                    overlayCorner: .bottomTrailing
                ) {
                    loadedEdgeInk = (edgeKey, hit)
                    return
                }
                if let computed = await ctx.cache.loadEdgeInk(
                    hash: hash,
                    fallbackFilePath: fallbackPath,
                    database: ctx.database,
                    canvasRGB: canvasRGB,
                    matteRGB: matteRGB,
                    overlayCorner: .bottomTrailing,
                    preferredPixelSize: ArtworkImageCache.bucketPixelSize(Int((artSize * 2).rounded()))
                ), !Task.isCancelled {
                    loadedEdgeInk = (edgeKey, computed)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(album.displayAlbum)
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .lineLimit(captionTemplate.twoLineTitle ? 2 : 1, reservesSpace: captionTemplate.twoLineTitle)
                    .foregroundStyle(palette.ink)
                if captionTemplate.showArtistByline {
                    Text(album.displayArtist).font(SKTokens.captionFont(textSize))
                        .lineLimit(1).foregroundStyle(palette.secondaryInk)
                }
                if !detail.isEmpty {
                    Text(detail).lineLimit(1).font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
            }
            .task(id: captionTemplate.detailTokens) {
                guard album.trackIDs.isEmpty, let id = album.representativeTrackID,
                      let database = artworkContext?.database,
                      captionTemplate.detailTokens.contains(where: { ["format", "bitrate", "dr"].contains($0) }) else { return }
                representative = try? await database.fetchTrack(id: id)
            }
        }
        .padding(SKTokens.space4)
        .background(
            isSelected ? palette.accentSoftFill : (palette.resolved?.chromeStyle == .softCard ? palette.surface : .clear),
            in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(
                    (showKeyboardFocusRing || isExpanded)
                        ? palette.accent
                        : (isFocused ? palette.accent.opacity(0.65) : Color.clear),
                    lineWidth: (showKeyboardFocusRing || isExpanded) ? 2 : 1.5
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 {
                onPlay()
            } else {
                onSelect()
            }
        }
        .onDrag {
            let payload = AlbumDragPayload.text(
                title: album.album,
                artist: album.albumArtist,
                trackIDs: album.trackIDs,
                representativeTrackID: album.representativeTrackID
            )
            return NSItemProvider(object: payload as NSString)
        }
        .contextMenu {
            Button("Play Album", action: onPlay)
            Button("Play Next", action: onPlayNext)
            Button("Add to Queue", action: onQueue)
            Button("Start Auto-DJ Album Radio", action: onAutoDJ)
            Divider()
            placesMenu()
            Divider()
            Button("Find Cover…", action: onFindCover)
            Button("Choose Cover…", action: onChooseCover)
            Divider()
            Button("Auto-Tag Album…", action: onAutoTag)
            Button("Open Tracks in Tag Workbench", action: onOpenWorkbench)
            Divider()
            revealButton()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(album.accessibilityLabel(isExpanded: isExpanded))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(
            isExpanded
                ? "Press Return to play album, or Escape to close tracklist"
                : "Press Return or click to expand tracklist"
        )
        .accessibilityAction(named: "Play Album", onPlay)
        .accessibilityAction(named: "Play Next", onPlayNext)
        .accessibilityAction(named: "Add to Queue", onQueue)
    }
}

// MARK: - Inline Expanding Multi-Disc Album Detail Panel

private struct AlbumInlineDetailPanel: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    let album: AlbumSummaryCardModel
    let tracks: [Track]
    let isLoadingTracks: Bool
    let onPlayAlbum: () -> Void
    let onPlayNext: () -> Void
    let onQueueAlbum: () -> Void
    let onFindCover: () -> Void
    let onChooseCover: () -> Void
    let onEditTags: () -> Void
    let onClose: () -> Void
    @State private var hasBooklet: Bool = false
    @State private var playTask: Task<Void, Never>?

    private var isMissingCover: Bool {
        album.artworkHash == nil || album.artworkHash?.isEmpty == true
    }

    private var albumDirectoryURL: URL? {
        guard let path = tracks.first(where: { !$0.filePath.isEmpty })?.filePath else { return nil }
        return URL(fileURLWithPath: path).deletingLastPathComponent()
    }

    private var effectiveDiscCount: Int {
        max(album.discCount, tracks.compactMap(\.discNumber).max() ?? 1)
    }

    private var effectiveGenres: [String] {
        if !album.genres.isEmpty { return album.genres }
        return Array(Set(tracks.flatMap(\.genres).filter { !$0.isEmpty }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var groupedByDisc: [(disc: Int, tracks: [Track])] {
        let grouped = Dictionary(grouping: tracks) { max(1, $0.discNumber ?? 1) }
        return grouped.keys.sorted().map { disc in
            let discTracks = (grouped[disc] ?? []).sorted { a, b in
                let t1 = a.trackNumber ?? Int.max
                let t2 = b.trackNumber ?? Int.max
                if t1 != t2 { return t1 < t2 }
                return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            }
            return (disc, discTracks)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                ZStack(alignment: .bottom) {
                    let detailRadius = appState.studioAppearance.coverCornerOverride != nil ? palette.coverRadius : SKTokens.artworkRadius
                    let detailMatte = palette.resolved?.surfaces.surface.color ?? palette.surface
                    StudioFramedArtwork(
                        style: appState.studioArtworkFrame,
                        size: 104,
                        cleanCornerRadius: detailRadius
                    ) {
                        CachedArtworkView(
                            hash: album.artworkHash,
                            fallbackPath: tracks.first?.filePath,
                            size: 104,
                            cornerRadius: detailRadius,
                            isRawFrameContent: true,
                            preserveAspectRatio: true,
                            matteColor: detailMatte,
                            fallbackTitle: album.displayAlbum,
                            fallbackSubtitle: album.displayArtist
                        )
                    }

                    if isMissingCover {
                        Button(action: onFindCover) {
                            Label("Find Cover", systemImage: "photo.badge.plus")
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 6)
                        .help("Find cover art for \(album.displayAlbum)")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    ReverseSleeveButton(album: album, tracks: tracks)
                }
                .contextMenu {
                    Button("Find Cover…", action: onFindCover)
                    Button("Choose Cover…", action: onChooseCover)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(album.displayAlbum)
                        .font(.system(size: max(14, textSize.bodyFontSize + 2), weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)

                    Text(album.displayArtist)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)

                    HStack(spacing: 6) {
                        if let year = album.year, year > 0 {
                            Text(verbatim: String(year)).monospacedDigit()
                            Text("·")
                        }
                        Text(countText(album.trackCount, "track")).monospacedDigit()
                        Text("·")
                        Text(SonoKeepFormatters.longDuration(album.totalDurationSeconds)).monospacedDigit()
                        if effectiveDiscCount > 1 {
                            Text("·")
                            Text(countText(effectiveDiscCount, "disc")).monospacedDigit()
                        }
                        if album.isHiRes {
                            Text("·")
                            Text("Hi-Res")
                        } else if album.isLossless {
                            Text("·")
                            Text("Lossless")
                        }
                        if album.isCompilation {
                            Text("·")
                            Text("Compilation")
                        }
                        if !effectiveGenres.isEmpty {
                            Text("·")
                            Text(effectiveGenres.prefix(3).joined(separator: ", "))
                        }
                    }
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            primaryDetailButtons
                            secondaryDetailButtons
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                primaryDetailButtons
                            }
                            HStack(spacing: 6) {
                                secondaryDetailButtons
                            }
                        }
                    }
                    .padding(.top, 4)
                }

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Close Album Details")
                .accessibilityLabel("Close album details")
            }

            Divider()

            if isLoadingTracks && tracks.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading tracklist…")
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(groupedByDisc, id: \.disc) { section in
                        if groupedByDisc.count > 1 {
                            Text("Disc \(section.disc)")
                                .font(SKTokens.captionFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.secondaryInk)
                                .padding(.top, 2)
                        }

                        VStack(spacing: 0) {
                            ForEach(section.tracks) { track in
                                albumTrackRow(track)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
        )
        .onDisappear {
            playTask?.cancel()
            playTask = nil
        }
        .task(id: "\(album.id)-\(tracks.count)") {
            guard let dir = albumDirectoryURL else {
                hasBooklet = false
                return
            }
            hasBooklet = await Task.detached(priority: .utility) {
                await FileReading.run { DigitalBookletItemLoader.hasBookletContent(in: dir) }
            }.value
        }
    }

    @ViewBuilder
    private var primaryDetailButtons: some View {
        Button(action: onPlayAlbum) {
            Label("Play Album", systemImage: "play.fill")
        }
        .buttonStyle(StudioPrimaryButton())
        .tint(palette.buttonTint)
        .controlSize(.small)

        Button(action: onPlayNext) {
            Label("Play Next", systemImage: "text.insert")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Button(action: onQueueAlbum) {
            Label("Queue", systemImage: "text.badge.plus")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private var secondaryDetailButtons: some View {
        if hasBooklet, let firstTrack = tracks.first {
            Button {
                appState.openBooklet(for: firstTrack)
            } label: {
                Label("Booklet", systemImage: "book")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Open Digital Booklet (⌥⌘B)")
        }

        Button {
            playTask?.cancel()
            playTask = Task { await appState.startAutoDJ(seed: .album(album: album.album, albumArtist: album.albumArtist)) }
        } label: {
            Label("Auto-DJ", systemImage: "waveform.path")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Menu {
            Button("Find Cover…", action: onFindCover)
            Button("Choose Cover…", action: onChooseCover)
        } label: {
            Label(isMissingCover ? "Find Cover…" : "Cover", systemImage: "photo")
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
        .help(isMissingCover ? "Find or choose cover art for this album" : "Replace cover art for this album")

        Button(action: onEditTags) {
            Label("Edit Tags", systemImage: "tag")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func albumTrackRow(_ track: Track) -> some View {
        let isPlaying = appState.currentTrack?.id == track.id
        let isSelected = appState.selectedTrackIDs.contains(track.id)
        return Button {
            appState.selectedTrackIDs = [track.id]
            let eventType = NSApp.currentEvent?.type
            let isSingleMouseClick = (eventType == .leftMouseUp || eventType == .leftMouseDown)
                && (NSApp.currentEvent?.clickCount ?? 0) < 2
            if !isSingleMouseClick {
                playTask?.cancel()
                playTask = Task { await appState.playTrack(track, inContext: tracks) }
            }
        } label: {
            HStack(spacing: 10) {
                Group {
                    if isPlaying {
                        Image(systemName: appState.playbackStatus == .playing ? "speaker.wave.2.fill" : "pause.fill")
                            .font(Font.caption)
                            .foregroundStyle(palette.accent)
                    } else {
                        Text(track.trackNumber.map(String.init) ?? "")
                            .font(SKTokens.captionFont(textSize).monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                .frame(width: 24, alignment: .trailing)

                if track.isOffline {
                    Image(systemName: "externaldrive.badge.xmark")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(track.displayTitle)
                        .font(SKTokens.bodyFont(textSize, weight: isPlaying ? .semibold : .regular))
                        .foregroundStyle(isPlaying ? palette.accentText : palette.ink)
                        .lineLimit(1)
                    if album.isCompilation || track.artistDisplay != album.albumArtist {
                        Text(track.artistDisplay)
                            .font(SKTokens.captionFont(textSize))
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if track.rating > 0 {
                    RatingReadout(rating: track.rating, size: textSize.captionFontSize - 1)
                }

                Text(track.formatBadge)
                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)

                Text(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                    .font(SKTokens.bodyFont(textSize).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize()
                    .frame(minWidth: 46, alignment: .trailing)
            }
            .opacity(track.isOffline ? 0.45 : 1.0)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                isSelected ? palette.selectionBackground : Color.clear,
                in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onKeyPressIfAvailable(.return) {
            appState.selectedTrackIDs = [track.id]
            Task { await appState.playTrack(track, inContext: tracks) }
            return .handled
        }
        .accessibilityLabel(AlbumGridView.trackRowAccessibilityLabel(track: track, isPlaying: isPlaying))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Press to play track")
        .contextMenu {
            Button("Play") { Task { await appState.playTrack(track, inContext: tracks) } }
            Button("Play Next") { appState.playNext([track]) }
            Button("Add to Queue") { appState.appendToQueue([track]) }
            Button("Start Radio") { appState.startRadio(from: track) }
            Divider()
            SongPlacesMenu(track: track, appState: appState, isOnAlbumPage: true)
            Divider()
            Menu("Rating") {
                Button("No Rating") { Task { await appState.setTrackRating(trackID: track.id, rating: 0) } }
                ForEach(1...5, id: \.self) { stars in
                    Button(countText(stars, "Star")) {
                        Task { await appState.setTrackRating(trackID: track.id, rating: stars * 20) }
                    }
                }
            }
            Button(track.isLoved ? "Unlove" : "Love") {
                Task { await appState.setTrackLoved(trackID: track.id, isLoved: !track.isLoved) }
            }
            Divider()
            Button("Get Info") {
                appState.selectedTrackIDs = [track.id]
                appState.inspectorTab = .tags
                appState.showInspector = true
            }
            Button("Show Spectrogram") { appState.openSpectrogram(for: track) }
            Divider()
            Button("Reveal in Finder") { FinderIntegration.revealInFinder(tracks: [track]) }
                .disabled(track.isOffline)
            Button("Quick Look") { QuickLookPreviewController.shared.showPreviewPanel(for: [track]) }
                .disabled(track.isOffline)
            Divider()
            Button("Remove from Library", role: .destructive) {
                appState.askBeforeRemovingFromLibrary(count: 1, title: track.displayTitle, in: NSApp.keyWindow) {
                    Task { await appState.removeTracksFromLibrary([track.id]) }
                }
            }
        }
    }
}

struct StudioCaptionControls: View {
    @EnvironmentObject private var state: AppState
    @State private var draftCoverZoom: Double = 148
    @State private var isDraggingCoverZoom: Bool = false
    private var w: StudioWorkspaceExtensions { state.studioWorkspace }
    private var displayCoverZoom: Double { isDraggingCoverZoom ? draftCoverZoom : w.albumCoverZoomPoints }
    private func toggle(_ path: WritableKeyPath<StudioCaptionTemplate, Bool>) -> Binding<Bool> {
        Binding(get: { w.albumCaptionTemplate[keyPath: path] }, set: { v in
            state.editWorkspace { $0.albumCaptionTemplate[keyPath: path] = v }
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cover size · \(Int(displayCoverZoom)) pt").monospacedDigit()
            Slider(
                value: Binding(
                    get: { displayCoverZoom },
                    set: { v in
                        draftCoverZoom = v
                        if !isDraggingCoverZoom {
                            state.editWorkspace { $0.albumCoverZoomPoints = v }
                        }
                    }
                ),
                in: 96...320,
                step: 8,
                onEditingChanged: { editing in
                    isDraggingCoverZoom = editing
                    if editing {
                        draftCoverZoom = w.albumCoverZoomPoints
                    } else {
                        let committed = draftCoverZoom
                        if abs(w.albumCoverZoomPoints - committed) >= 0.5 {
                            state.editWorkspace { $0.albumCoverZoomPoints = committed }
                        }
                    }
                }
            )
            .accessibilityLabel("Cover size")
            AccentToggle("Two-line title", isOn: toggle(\.twoLineTitle))
            AccentToggle("Artist byline", isOn: toggle(\.showArtistByline))
            Text("Details · up to three").font(.headline)
            ForEach(StudioCaptionToken.allCases) { token in
                let chosen = w.albumCaptionTemplate.detailTokens.contains(token.rawValue)
                AccentToggle(token.displayName, isOn: Binding(get: { chosen }, set: { on in
                    state.editWorkspace {
                        $0.albumCaptionTemplate.detailTokens.removeAll { $0 == token.rawValue }
                        if on { $0.albumCaptionTemplate.detailTokens.append(token.rawValue) }
                    }
                })).disabled(!chosen && w.albumCaptionTemplate.detailTokens.count >= 3)
            }
            Button("Reset Captions") { state.editWorkspace { $0.albumCaptionTemplate = .standard } }
        }
        .onAppear {
            draftCoverZoom = w.albumCoverZoomPoints
        }
        .onChange(of: w.albumCoverZoomPoints) { _, newVal in
            if !isDraggingCoverZoom {
                draftCoverZoom = newVal
            }
        }
    }
}

// MARK: - Isolated Scroll Visibility & Alphabet Rail State (Zero Body Invalidation During Scroll)

@MainActor
private final class AlbumAlphabetRailState: ObservableObject {
    @Published var anchors: [AlphabetIndexAnchor] = []
    @Published var activeLetter: String?

    func setAnchors(_ newAnchors: [AlphabetIndexAnchor]) {
        anchors = newAnchors
        if newAnchors.isEmpty {
            activeLetter = nil
        } else if let cur = activeLetter, !newAnchors.contains(where: { $0.letter == cur }) {
            activeLetter = newAnchors.first?.letter
        } else if activeLetter == nil {
            activeLetter = newAnchors.first?.letter
        }
    }

    func updateActiveLetter(_ letter: String) {
        if activeLetter != letter {
            activeLetter = letter
        }
    }
}

private struct AlbumAlphabetRailHost: View {
    @ObservedObject var state: AlbumAlphabetRailState
    let onSelect: (AlphabetIndexAnchor) -> Void

    var body: some View {
        if !state.anchors.isEmpty {
            AlphabetIndexRail(
                anchors: state.anchors,
                activeLetter: state.activeLetter
            ) { anchor in
                state.updateActiveLetter(anchor.letter)
                onSelect(anchor)
            }
        }
    }
}

@MainActor
private final class AlbumScrollVisibilityTracker {
    private var visibleIndices: Set<Int> = []
    private var indexByID: [String: Int] = [:]
    private var cachedGeneration: UInt64 = 0
    private var cachedCollapse: Bool = false
    private var cachedCount: Int = -1
    private var lastPrefetchHighIndex: Int = -1

    func reset() {
        visibleIndices.removeAll(keepingCapacity: true)
        lastPrefetchHighIndex = -1
    }

    private func ensureIndexMap(for albums: [AlbumSummaryCardModel], generation: UInt64, collapseEditions: Bool) {
        guard cachedGeneration != generation || cachedCollapse != collapseEditions || cachedCount != albums.count else {
            return
        }
        cachedGeneration = generation
        cachedCollapse = collapseEditions
        cachedCount = albums.count
        var map: [String: Int] = [:]
        map.reserveCapacity(albums.count)
        for (i, album) in albums.enumerated() {
            map[album.id] = i
        }
        indexByID = map
        visibleIndices.removeAll(keepingCapacity: true)
        lastPrefetchHighIndex = -1
    }

    func noteAppear(
        albumID: String,
        albums: [AlbumSummaryCardModel],
        generation: UInt64,
        collapseEditions: Bool,
        sortOption: AlbumGridSortOption,
        columnCount: Int,
        artSize: CGFloat,
        alphabetState: AlbumAlphabetRailState,
        appState: AppState
    ) {
        ensureIndexMap(for: albums, generation: generation, collapseEditions: collapseEditions)
        guard let idx = indexByID[albumID] else { return }
        visibleIndices.insert(idx)
        updateLetter(albums: albums, sortOption: sortOption, alphabetState: alphabetState)

        let lookaheadCount = max(1, columnCount) * 2
        let prefetchStart = idx + 1
        let prefetchEnd = min(albums.count, prefetchStart + lookaheadCount)
        if prefetchEnd > lastPrefetchHighIndex && prefetchStart < prefetchEnd {
            let effectiveStart = max(prefetchStart, lastPrefetchHighIndex)
            lastPrefetchHighIndex = prefetchEnd
            var hashes: [String] = []
            hashes.reserveCapacity(prefetchEnd - effectiveStart)
            for i in effectiveStart..<prefetchEnd {
                if let h = albums[i].artworkHash, !h.isEmpty {
                    hashes.append(h)
                }
            }
            if !hashes.isEmpty {
                appState.artworkCache.prefetchThumbnails(
                    hashes: hashes,
                    maxPixelSize: Int((artSize * 2).rounded()),
                    database: appState.database,
                    computeEdgeSample: true
                )
            }
        }
    }

    func noteDisappear(
        albumID: String,
        albums: [AlbumSummaryCardModel],
        sortOption: AlbumGridSortOption,
        alphabetState: AlbumAlphabetRailState
    ) {
        guard let idx = indexByID[albumID] else { return }
        visibleIndices.remove(idx)
        updateLetter(albums: albums, sortOption: sortOption, alphabetState: alphabetState)
    }

    private func updateLetter(
        albums: [AlbumSummaryCardModel],
        sortOption: AlbumGridSortOption,
        alphabetState: AlbumAlphabetRailState
    ) {
        guard !alphabetState.anchors.isEmpty,
              let minIdx = visibleIndices.min(),
              albums.indices.contains(minIdx) else { return }
        let raw = sortOption == .artist ? albums[minIdx].albumArtist : albums[minIdx].album
        let letter = LibraryDatabase.alphabetBucket(for: raw)
        alphabetState.updateActiveLetter(letter)
    }
}

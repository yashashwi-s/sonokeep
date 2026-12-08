import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepIntegrations

public struct AlbumGridView: View {
    @EnvironmentObject private var appState: AppState

    private enum AlbumSortOption: String, CaseIterable, Identifiable {
        case artist = "Album Artist"
        case title = "Album Title"
        case yearNewest = "Year (Newest)"
        case yearOldest = "Year (Oldest)"
        case trackCount = "Track Count"
        var id: String { rawValue }
    }

    private enum AlbumQualityFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case hiRes = "Hi-Res"
        case lossless = "Lossless"
        var id: String { rawValue }
    }

    private struct AlbumQueryKey: Equatable {
        let token: TrackCollectionToken
        let artworkRevision: Int
        let filter: AlbumQualityFilter
        let sort: AlbumSortOption
        let selectedTypes: Set<AlbumType>
    }

    @AppStorage("albumGrid.cardSize") private var cardSize: Double = 160
    @AppStorage("albumGrid.sortOption") private var sortOptionRaw: String = AlbumSortOption.artist.rawValue
    @AppStorage("albumGrid.qualityFilter") private var qualityFilterRaw: String = AlbumQualityFilter.all.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var selectedAlbumID: String?
    @State private var displayedAlbums: [AlbumSummary] = []
    @State private var selectedAlbumTypes: Set<AlbumType> = []
    @State private var presentTypeCounts: [AlbumTypeCount] = []
    @State private var anniversaries: [OnThisDayAnniversary] = []
    @State private var currentColumnCount: Int = 4
    @FocusState private var isGridFocused: Bool

    private static var todayDateKey: String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    private var shouldShowOnThisDayShelf: Bool {
        !anniversaries.isEmpty && appState.preferences.dismissedOnThisDayDateKey != Self.todayDateKey
    }

    private var sortOption: AlbumSortOption {
        AlbumSortOption(rawValue: sortOptionRaw) ?? .artist
    }

    private var qualityFilter: AlbumQualityFilter {
        AlbumQualityFilter(rawValue: qualityFilterRaw) ?? .all
    }

    private var sortOptionBinding: Binding<AlbumSortOption> {
        Binding(
            get: { sortOption },
            set: { sortOptionRaw = $0.rawValue }
        )
    }

    private var qualityFilterBinding: Binding<AlbumQualityFilter> {
        Binding(
            get: { qualityFilter },
            set: { qualityFilterRaw = $0.rawValue }
        )
    }

    public static func trackRowAccessibilityLabel(track: Track, isPlaying: Bool) -> String {
        var parts: [String] = []
        if let num = track.trackNumber, num > 0 {
            parts.append("Track \(num)")
        }
        parts.append(track.displayTitle)
        let artist = track.artistDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty {
            parts.append(artist)
        }
        parts.append(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
        if isPlaying {
            parts.append("now playing")
        }
        return parts.joined(separator: ", ")
    }

    public init() {}

    private var queryKey: AlbumQueryKey {
        AlbumQueryKey(
            token: TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.displayedTracksRevision),
            artworkRevision: appState.artworkCacheRevision,
            filter: qualityFilter,
            sort: sortOption,
            selectedTypes: selectedAlbumTypes
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !appState.allTracks.isEmpty {
                headerToolbar
                Divider()
            }

            if displayedAlbums.isEmpty {
                emptyState
            } else {
                GeometryReader { geo in
                    let horizontalPadding: CGFloat = 16
                    let spacing: CGFloat = 14
                    let availableWidth = max(200, geo.size.width - horizontalPadding * 2)
                    let columnCount = max(2, Int((availableWidth + spacing) / (cardSize + spacing)))
                    let tileWidth = max(116, floor((availableWidth - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount)))
                    let gridColumns = Array(repeating: GridItem(.fixed(tileWidth), spacing: spacing, alignment: .top), count: columnCount)

                    let selectedIndex = selectedAlbumID.flatMap { id in displayedAlbums.firstIndex(where: { $0.id == id }) }

                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                if shouldShowOnThisDayShelf {
                                    onThisDayShelf
                                }
                                if let selectedIndex {
                                    let splitPoint = min(displayedAlbums.count, ((selectedIndex / columnCount) + 1) * columnCount)
                                    let topSlice = Array(displayedAlbums[0..<splitPoint])
                                    let bottomSlice = Array(displayedAlbums[splitPoint..<displayedAlbums.count])
                                    let selectedAlbum = displayedAlbums[selectedIndex]

                                    LazyVGrid(columns: gridColumns, spacing: 16) {
                                        ForEach(topSlice) { album in
                                            albumCard(album, tileWidth: tileWidth, isSelected: album.id == selectedAlbum.id)
                                                .id(album.id)
                                        }
                                    }

                                    AlbumInlineDetailPanel(
                                        album: selectedAlbum,
                                        tracks: tracksForAlbum(selectedAlbum),
                                        onFindCover: {
                                            openCoverFinder(for: selectedAlbum, pickLocalFirst: false)
                                        },
                                        onChooseCover: {
                                            openCoverFinder(for: selectedAlbum, pickLocalFirst: true)
                                        },
                                        onClose: {
                                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                                selectedAlbumID = nil
                                            }
                                        }
                                    )
                                    .transition(.opacity)

                                    if !bottomSlice.isEmpty {
                                        LazyVGrid(columns: gridColumns, spacing: 16) {
                                            ForEach(bottomSlice) { album in
                                                albumCard(album, tileWidth: tileWidth, isSelected: false)
                                                    .id(album.id)
                                            }
                                        }
                                    }
                                } else {
                                    LazyVGrid(columns: gridColumns, spacing: 16) {
                                        ForEach(displayedAlbums) { album in
                                            albumCard(album, tileWidth: tileWidth, isSelected: false)
                                                .id(album.id)
                                        }
                                    }
                                }
                            }
                            .padding(horizontalPadding)
                        }
                        .onChange(of: selectedAlbumID) { _, newID in
                            if let newID {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                                    proxy.scrollTo(newID, anchor: .center)
                                }
                            }
                        }
                        .onChange(of: columnCount) { _, newCount in
                            currentColumnCount = newCount
                        }
                        .onAppear {
                            currentColumnCount = columnCount
                        }
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .focusable()
        .focused($isGridFocused)
        .focusEffectDisabledIfAvailable()
        .onKeyPressIfAvailable(.leftArrow) {
            moveAlbumSelection(delta: -1)
            return .handled
        }
        .onKeyPressIfAvailable(.rightArrow) {
            moveAlbumSelection(delta: 1)
            return .handled
        }
        .onKeyPressIfAvailable(.upArrow) {
            moveAlbumSelection(delta: -max(1, currentColumnCount))
            return .handled
        }
        .onKeyPressIfAvailable(.downArrow) {
            moveAlbumSelection(delta: max(1, currentColumnCount))
            return .handled
        }
        .onKeyPressIfAvailable(.return) {
            if let id = selectedAlbumID, let album = displayedAlbums.first(where: { $0.id == id }) {
                let tracks = tracksForAlbum(album)
                Task { await appState.playTracks(tracks) }
                return .handled
            }
            return .ignored
        }
        .onKeyPressIfAvailable(.escape) {
            if selectedAlbumID != nil {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    selectedAlbumID = nil
                }
                return .handled
            }
            return .ignored
        }
        .onAppear {
            rebuildAlbums()
            applyPendingAlbumSelectionIfNeeded()
        }
        .onChange(of: queryKey) { _, _ in
            rebuildAlbums()
            applyPendingAlbumSelectionIfNeeded()
        }
        .onChange(of: appState.pendingAlbumSelection) { _, _ in
            applyPendingAlbumSelectionIfNeeded()
        }
    }

    private func openCoverFinder(for album: AlbumSummary, pickLocalFirst: Bool) {
        let tracks = tracksForAlbum(album)
        let req = CoverTargetResolver.request(for: album, tracks: tracks)
        if pickLocalFirst {
            guard let imgURL = NativeFilePanels.chooseFile(
                title: "Choose Cover Art Image",
                allowedContentTypes: [.jpeg, .png, .webP]
            ) else { return }
            let model = CoverMatchPreviewModel(
                requests: [req],
                musicBrainzClient: appState.musicBrainzClient,
                coverArtClient: appState.coverArtClient,
                autoSearchOnAppear: false
            )
            if model.addLocalImage(url: imgURL) {
                appState.presentCoverPreview(model)
            } else if let err = model.errorMessage {
                appState.showToast("Invalid Image", detail: err, isError: true)
            }
        } else {
            let model = CoverMatchPreviewModel(
                requests: [req],
                musicBrainzClient: appState.musicBrainzClient,
                coverArtClient: appState.coverArtClient,
                autoSearchOnAppear: true
            )
            appState.presentCoverPreview(model)
        }
    }

    private func applyPendingAlbumSelectionIfNeeded() {
        guard let pending = appState.pendingAlbumSelection else { return }
        if let match = displayedAlbums.first(where: {
            $0.album.caseInsensitiveCompare(pending.album) == .orderedSame &&
            (pending.albumArtist.isEmpty || $0.albumArtist.caseInsensitiveCompare(pending.albumArtist) == .orderedSame)
        }) ?? displayedAlbums.first(where: { $0.album.caseInsensitiveCompare(pending.album) == .orderedSame }) {
            selectedAlbumID = match.id
            appState.pendingAlbumSelection = nil
        }
    }

    private func moveAlbumSelection(delta: Int) {
        guard !displayedAlbums.isEmpty else { return }
        if let currentID = selectedAlbumID,
           let idx = displayedAlbums.firstIndex(where: { $0.id == currentID }) {
            let nextIdx = max(0, min(displayedAlbums.count - 1, idx + delta))
            selectedAlbumID = displayedAlbums[nextIdx].id
        } else {
            selectedAlbumID = displayedAlbums.first?.id
        }
    }

    // MARK: - Memoized Sorting & Filtering

    private func rebuildAlbums() {
        var list = appState.albums

        // Compute AlbumType classification per album (only present types populate Type ▾ menu, Opus §9.8)
        var typeByAlbumID: [String: AlbumType] = [:]
        var typeCounts: [AlbumType: Int] = [:]
        for album in list {
            let albumTracks = album.trackIDs.compactMap { appState.tracksByID[$0] }
            let kind = albumTracks.isEmpty
                ? AlbumTypeClassifier.classify(summary: album)
                : AlbumTypeClassifier.classify(tracks: albumTracks)
            typeByAlbumID[album.id] = kind
            typeCounts[kind, default: 0] += 1
        }
        presentTypeCounts = AlbumType.allCases.compactMap { type in
            guard let count = typeCounts[type], count > 0 else { return nil }
            return AlbumTypeCount(type: type, count: count)
        }
        anniversaries = OnThisDayCalculator.anniversaries(from: appState.allTracks, limit: 8)

        switch qualityFilter {
        case .all: break
        case .hiRes: list = list.filter(\.isHiRes)
        case .lossless: list = list.filter(\.isLossless)
        }

        if !selectedAlbumTypes.isEmpty {
            list = list.filter { album in
                guard let kind = typeByAlbumID[album.id] else { return false }
                return selectedAlbumTypes.contains(kind)
            }
        }

        switch sortOption {
        case .artist:
            list.sort { lhs, rhs in
                let c = lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
                if c != .orderedSame { return c == .orderedAscending }
                if let y1 = lhs.year, let y2 = rhs.year, y1 != y2 { return y1 < y2 }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
        case .title:
            list.sort { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        case .yearNewest:
            list.sort { lhs, rhs in
                let y1 = lhs.year ?? Int.min
                let y2 = rhs.year ?? Int.min
                if y1 != y2 { return y1 > y2 }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
        case .yearOldest:
            list.sort { lhs, rhs in
                let y1 = lhs.year ?? Int.max
                let y2 = rhs.year ?? Int.max
                if y1 != y2 { return y1 < y2 }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
        case .trackCount:
            list.sort { lhs, rhs in
                if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
        }

        displayedAlbums = list
    }

    // MARK: - Scope Bar

    private var headerToolbar: some View {
        HStack(spacing: 12) {
            Picker("Filter", selection: qualityFilterBinding) {
                ForEach(AlbumQualityFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel("Filter albums by quality")

            if presentTypeCounts.count > 1 {
                albumTypeMenu
            }

            Spacer(minLength: 8)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    albumSortMenu
                    albumSizeSlider
                }
                albumSortMenu
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(palette.background)
    }

    private var albumTypeMenu: some View {
        Menu {
            Button("All Types") {
                selectedAlbumTypes.removeAll()
            }
            Divider()
            ForEach(presentTypeCounts) { item in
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
                    ? "Type"
                    : (selectedAlbumTypes.count == 1
                        ? selectedAlbumTypes.first!.displayName
                        : "Type (\(selectedAlbumTypes.count))")
            )
        }
        .menuStyle(.button)
        .controlSize(.small)
        .accessibilityLabel("Filter albums by release type")
    }

    private var onThisDayShelf: some View {
        VStack(alignment: .leading, spacing: SKTokens.space8) {
            HStack(alignment: .firstTextBaseline) {
                Text("On This Day")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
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
                    ForEach(Array(anniversaries.prefix(8))) { item in
                        let fallbackPath = item.trackIDs.first.flatMap { appState.tracksByID[$0]?.filePath }
                        Button {
                            if let match = displayedAlbums.first(where: {
                                $0.album.caseInsensitiveCompare(item.album) == .orderedSame
                                    && $0.albumArtist.caseInsensitiveCompare(item.albumArtist) == .orderedSame
                            }) {
                                selectedAlbumID = match.id
                            } else {
                                let tracks = item.trackIDs.compactMap { appState.tracksByID[$0] }
                                Task { await appState.playTracks(tracks) }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: SKTokens.space4) {
                                CachedArtworkView(
                                    hash: item.artworkHash,
                                    fallbackPath: fallbackPath,
                                    size: 108,
                                    cornerRadius: SKTokens.artworkRadius
                                )
                                Text(item.album)
                                    .font(SKTokens.captionFont(textSize, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Text(item.albumArtist)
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

    private var albumSortMenu: some View {
        Menu {
            Picker("Sort Albums", selection: sortOptionBinding) {
                ForEach(AlbumSortOption.allCases) { opt in
                    Text(opt.rawValue).tag(opt)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Sort: \(sortOption.rawValue)")
        .accessibilityLabel("Sort albums")
        .accessibilityValue(sortOption.rawValue)
    }

    private var albumSizeSlider: some View {
        HStack(spacing: 4) {
            Image(systemName: "square.grid.3x3")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(value: $cardSize, in: 128...224, step: 16)
                .controlSize(.small)
                .frame(width: 84)
                .accessibilityLabel("Album cover size")
            Image(systemName: "square.grid.2x2")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Album Card

    private func albumCard(_ album: AlbumSummary, tileWidth: CGFloat, isSelected: Bool) -> some View {
        let fallbackPath = album.trackIDs.first.flatMap { appState.tracksByID[$0]?.filePath }
        return AlbumGridCard(
            album: album,
            fallbackPath: fallbackPath,
            artSize: max(108, tileWidth - 8),
            isSelected: isSelected,
            onSelect: {
                isGridFocused = true
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    selectedAlbumID = (selectedAlbumID == album.id) ? nil : album.id
                }
            },
            onPlay: {
                let tracks = tracksForAlbum(album)
                Task { await appState.playTracks(tracks) }
            },
            onQueue: {
                appState.appendToQueue(tracksForAlbum(album))
            },
            onPlayNext: {
                appState.playNext(tracksForAlbum(album))
            },
            onAutoDJ: {
                Task { await appState.startAutoDJ(seed: .album(album: album.album, albumArtist: album.albumArtist)) }
            },
            onFindCover: {
                openCoverFinder(for: album, pickLocalFirst: false)
            },
            onChooseCover: {
                openCoverFinder(for: album, pickLocalFirst: true)
            },
            onOpenWorkbench: {
                appState.selectedTrackIDs = Set(album.trackIDs)
                appState.destination = .tagWorkbench
            }
        )
        .frame(width: tileWidth, alignment: .topLeading)
    }

    private func tracksForAlbum(_ album: AlbumSummary) -> [Track] {
        album.trackIDs.compactMap { appState.tracksByID[$0] }
    }

    @ViewBuilder
    private var emptyState: some View {
        if appState.isHydratingLargeLibrary || (appState.isVirtualizedLibraryMode && appState.allTracks.isEmpty && appState.libraryStats.totalTracks > 0) {
            VStack(spacing: SKTokens.space12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Loading albums…")
                    .font(SKTokens.bodyFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if appState.allTracks.isEmpty {
            LibraryEmptyStateView()
        } else if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            SonoKeepUnavailableView.search(text: appState.searchQuery)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if qualityFilter != .all {
            SonoKeepUnavailableView(
                "No \(qualityFilter.rawValue) Albums",
                systemImage: "square.stack",
                description: Text("No albums match the current quality filter.")
            ) {
                Button("Show All Albums") {
                    qualityFilterRaw = AlbumQualityFilter.all.rawValue
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SonoKeepUnavailableView("No Albums", systemImage: "square.stack")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Individual Album Card

private struct AlbumGridCard: View {
    let album: AlbumSummary
    let fallbackPath: String?
    let artSize: CGFloat
    let isSelected: Bool
    let onSelect: () -> Void
    let onPlay: () -> Void
    let onQueue: () -> Void
    let onPlayNext: () -> Void
    let onAutoDJ: () -> Void
    let onFindCover: () -> Void
    let onChooseCover: () -> Void
    let onOpenWorkbench: () -> Void

    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var isHovering = false

    private var subtleFormatLabel: String? {
        if album.isHiRes { return "Hi-Res" }
        if album.isLossless { return "Lossless" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                CachedArtworkView(
                    hash: album.artworkHash,
                    fallbackPath: fallbackPath,
                    size: artSize,
                    cornerRadius: SKTokens.artworkRadius
                )

                if isHovering {
                    HStack(spacing: 5) {
                        Button(action: onPlay) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(palette.accent, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Play Album")
                        .accessibilityLabel("Play \(album.album)")

                        Button(action: onQueue) {
                            Image(systemName: "text.badge.plus")
                                .font(Font.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(Color.black.opacity(0.65), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Add Album to Queue")
                        .accessibilityLabel("Add \(album.album) to queue")
                    }
                    .padding(6)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                    .strokeBorder(isSelected ? palette.accent : Color.clear, lineWidth: 2)
            )
            .onHover { hovering in
                isHovering = hovering
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(album.album)
                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(palette.ink)

                Text(album.albumArtist.isEmpty ? "Unknown Artist" : album.albumArtist)
                    .font(SKTokens.captionFont(textSize))
                    .lineLimit(1)
                    .foregroundStyle(palette.secondaryInk)

                HStack(spacing: 4) {
                    if let year = album.year, year > 0 {
                        Text(verbatim: String(year))
                            .monospacedDigit()
                    }
                    if album.discCount > 1 {
                        Text("· \(album.discCount) Discs")
                            .monospacedDigit()
                    }
                    Spacer(minLength: 2)
                    if let fmt = subtleFormatLabel {
                        Text(fmt)
                    }
                    if album.isCompilation {
                        Text("Compilation")
                    }
                }
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            }
        }
        .padding(SKTokens.space4)
        .background(
            isSelected ? palette.accent.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous)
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
            let payload = album.trackIDs.map(\.uuidString).joined(separator: "\n")
            return NSItemProvider(object: payload as NSString)
        }
        .contextMenu {
            Button("Play Album", action: onPlay)
            Button("Play Next", action: onPlayNext)
            Button("Add to Queue", action: onQueue)
            Button("Start Auto-DJ Album Radio", action: onAutoDJ)
            Divider()
            Button("Find Cover…", action: onFindCover)
            Button("Choose Cover…", action: onChooseCover)
            Divider()
            Button("Open Tracks in Tag Workbench", action: onOpenWorkbench)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(album.album) by \(album.albumArtist), \(album.trackCount) tracks")
        .accessibilityHint("Click to expand tracklist")
    }
}

// MARK: - Inline Expanding Multi-Disc Album Detail Panel

private struct AlbumInlineDetailPanel: View {
    @EnvironmentObject private var appState: AppState
    let album: AlbumSummary
    let tracks: [Track]
    let onFindCover: () -> Void
    let onChooseCover: () -> Void
    let onClose: () -> Void
    @State private var hasBooklet: Bool = false

    private var isMissingCover: Bool {
        album.artworkHash == nil || album.artworkHash?.isEmpty == true
    }

    private var albumDirectoryURL: URL? {
        guard let path = tracks.first(where: { !$0.filePath.isEmpty })?.filePath else { return nil }
        return URL(fileURLWithPath: path).deletingLastPathComponent()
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
                    CachedArtworkView(
                        hash: album.artworkHash,
                        fallbackPath: tracks.first?.filePath,
                        size: 104,
                        cornerRadius: 4
                    )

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
                        .help("Find cover art for \(album.album)")
                    }
                }
                .contextMenu {
                    Button("Find Cover…", action: onFindCover)
                    Button("Choose Cover…", action: onChooseCover)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(album.album)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)

                    Text(album.albumArtist.isEmpty ? "Unknown Artist" : album.albumArtist)
                        .font(Font.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        if let year = album.year {
                            Text(verbatim: String(year)).monospacedDigit()
                            Text("·")
                        }
                        Text("\(album.trackCount) tracks").monospacedDigit()
                        Text("·")
                        Text(SonoKeepFormatters.longDuration(album.totalDurationSeconds)).monospacedDigit()
                        if album.discCount > 1 {
                            Text("·")
                            Text("\(album.discCount) discs").monospacedDigit()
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
                        if !album.genres.isEmpty {
                            Text("·")
                            Text(album.genres.prefix(3).joined(separator: ", "))
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                    HStack(spacing: 6) {
                        Button {
                            Task { await appState.playTracks(tracks) }
                        } label: {
                            Label("Play Album", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            appState.playNext(tracks)
                        } label: {
                            Label("Play Next", systemImage: "text.insert")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            appState.appendToQueue(tracks)
                        } label: {
                            Label("Queue", systemImage: "text.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if hasBooklet, let firstTrack = tracks.first {
                            Button {
                                _ = appState.openBooklet(for: firstTrack)
                            } label: {
                                Label("Booklet", systemImage: "book")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Open Digital Booklet (⌥⌘B)")
                        }

                        Button {
                            Task { await appState.startAutoDJ(seed: .album(album: album.album, albumArtist: album.albumArtist)) }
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

                        Button {
                            appState.selectedTrackIDs = Set(tracks.map(\.id))
                            appState.destination = .tagWorkbench
                        } label: {
                            Label("Edit Tags", systemImage: "tag")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.top, 4)
                }

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Close Album Details")
                .accessibilityLabel("Close album details")
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                ForEach(groupedByDisc, id: \.disc) { section in
                    if groupedByDisc.count > 1 {
                        Text("Disc \(section.disc)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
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
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
        .task(id: album.id) {
            guard let dir = albumDirectoryURL else {
                hasBooklet = false
                return
            }
            hasBooklet = await Task.detached(priority: .utility) {
                DigitalBookletItemLoader.hasBookletContent(in: dir)
            }.value
        }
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
                Task { await appState.playTrack(track, inContext: tracks) }
            }
        } label: {
            HStack(spacing: 10) {
                Group {
                    if isPlaying {
                        Image(systemName: appState.playbackStatus == .playing ? "speaker.wave.2.fill" : "pause.fill")
                            .font(Font.caption)
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text(track.trackNumber.map(String.init) ?? "")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 24, alignment: .trailing)

                if track.isOffline {
                    Image(systemName: "externaldrive.badge.xmark")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(track.displayTitle)
                        .font(.system(size: 12, weight: isPlaying ? .semibold : .regular))
                        .foregroundStyle(isPlaying ? Color.accentColor : .primary)
                        .lineLimit(1)
                    if album.isCompilation || track.artistDisplay != album.albumArtist {
                        Text(track.artistDisplay)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if track.rating > 0 {
                    Text(SonoKeepFormatters.starsString(rating: track.rating))
                        .font(Font.caption)
                        .foregroundStyle(.secondary)
                }

                Text(track.formatBadge)
                    .font(Font.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Text(SonoKeepFormatters.duration(track.effectiveDurationSeconds))
                    .font(Font.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .trailing)
            }
            .opacity(track.isOffline ? 0.45 : 1.0)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                isSelected ? Color.accentColor.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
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
            Button("Show Spectrogram") { appState.openSpectrogram(for: track) }
            Divider()
            Button("Reveal in Finder") { FinderIntegration.revealInFinder(tracks: [track]) }
            Button("Quick Look") { QuickLookPreviewController.shared.showPreviewPanel(for: [track]) }
        }
    }
}

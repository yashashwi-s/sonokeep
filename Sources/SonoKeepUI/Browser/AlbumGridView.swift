import AppKit
import SwiftUI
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
        case compilations = "Compilations"
        var id: String { rawValue }
    }

    private struct AlbumQueryKey: Equatable {
        let token: TrackCollectionToken
        let filter: AlbumQualityFilter
        let sort: AlbumSortOption
    }

    @AppStorage("albumGrid.cardSize") private var cardSize: Double = 160
    @AppStorage("albumGrid.sortOption") private var sortOptionRaw: String = AlbumSortOption.artist.rawValue
    @AppStorage("albumGrid.qualityFilter") private var qualityFilterRaw: String = AlbumQualityFilter.all.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedAlbumID: String?
    @State private var displayedAlbums: [AlbumSummary] = []
    @State private var currentColumnCount: Int = 4
    @FocusState private var isGridFocused: Bool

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

    public init() {}

    private var queryKey: AlbumQueryKey {
        AlbumQueryKey(
            token: TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count),
            filter: qualityFilter,
            sort: sortOption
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
                        .onChange(of: selectedAlbumID) { newID in
                            if let newID {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) {
                                    proxy.scrollTo(newID, anchor: .center)
                                }
                            }
                        }
                        .onChange(of: columnCount) { newCount in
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
        .onChange(of: queryKey) { _ in
            rebuildAlbums()
            applyPendingAlbumSelectionIfNeeded()
        }
        .onChange(of: appState.pendingAlbumSelection) { _ in
            applyPendingAlbumSelectionIfNeeded()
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

        switch qualityFilter {
        case .all: break
        case .hiRes: list = list.filter(\.isHiRes)
        case .lossless: list = list.filter(\.isLossless)
        case .compilations: list = list.filter(\.isCompilation)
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
        .background(Color(nsColor: .windowBackgroundColor))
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
        if appState.allTracks.isEmpty {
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
    let onOpenWorkbench: () -> Void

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
                    cornerRadius: 4
                )

                if isHovering {
                    HStack(spacing: 5) {
                        Button(action: onPlay) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(Color.accentColor, in: Circle())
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
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .onHover { hovering in
                isHovering = hovering
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(album.album)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                Text(album.albumArtist.isEmpty ? "Unknown Artist" : album.albumArtist)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)

                HStack(spacing: 4) {
                    if let year = album.year, year > 0 {
                        Text("\(year)")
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
                .font(Font.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(4)
        .background(
            isSelected ? Color.accentColor.opacity(0.08) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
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
    let onClose: () -> Void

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
                CachedArtworkView(
                    hash: album.artworkHash,
                    fallbackPath: tracks.first?.filePath,
                    size: 104,
                    cornerRadius: 4
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(album.album)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)

                    Text(album.albumArtist.isEmpty ? "Unknown Artist" : album.albumArtist)
                        .font(Font.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        if let year = album.year {
                            Text("\(year)").monospacedDigit()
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

                        Button {
                            Task { await appState.startAutoDJ(seed: .album(album: album.album, albumArtist: album.albumArtist)) }
                        } label: {
                            Label("Auto-DJ", systemImage: "waveform.path")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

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
    }

    private func albumTrackRow(_ track: Track) -> some View {
        let isPlaying = appState.currentTrack?.id == track.id
        return HStack(spacing: 10) {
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
            appState.selectedTrackIDs.contains(track.id) ? Color.accentColor.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            appState.selectedTrackIDs = [track.id]
            if NSApp.currentEvent?.clickCount == 2 {
                Task { await appState.playTrack(track, inContext: tracks) }
            }
        }
        .contextMenu {
            Button("Play") { Task { await appState.playTrack(track, inContext: tracks) } }
            Button("Play Next") { appState.playNext([track]) }
            Button("Add to Queue") { appState.appendToQueue([track]) }
            Divider()
            Button("Reveal in Finder") { FinderIntegration.revealInFinder(tracks: [track]) }
            Button("Quick Look") { QuickLookPreviewController.shared.showPreviewPanel(for: [track]) }
        }
    }
}

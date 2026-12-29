import SwiftUI
import SonoKeepCore

private struct RackLayoutKey: Equatable {
    let revision: Int
    let width: Int
    let surface: RecordRackSurface
    let ownedOnly: Bool
    let ownedCount: Int
}

private struct RackLayout {
    var items: [RecordRackItem] = []
    var shelves: [RecordRackShelfRow] = []
    /// The album to bring back to the top after the change. Nil: begin at the first shelf.
    var place: String?

    static func make(_ albums: [GroupedAlbum], key: RackLayoutKey, old: [RecordRackItem], topID: String?) async -> Self {
        var items: [RecordRackItem] = []
        items.reserveCapacity(albums.count)
        for album in albums {
            guard !Task.isCancelled else { return Self() }
            items.append(RecordRackItem(id: album.id, title: album.title.shownName,
                                        artist: album.albumArtist.shownName, year: album.year,
                                        trackCount: album.trackCount, discCount: album.discCount,
                                        artworkHash: album.artworkHash, isLossless: album.isLossless,
                                        isHiRes: album.isHiRes, representativeTrackID: album.tracks.first?.id))
        }
        var rows = RecordRackLayout.partitionShelves(items: items, availableWidth: Double(key.width),
                                                     surface: key.surface, horizontalPadding: 0)
        // Keep the physical spine widths, but reserve distinct 44 pt hit areas on iPad.
        if key.surface == .iPad {
            let gap = Int(RecordRackLayout.spineGap)
            let capacity = max(1, (key.width + gap) / (44 + gap))
            if rows.contains(where: { $0.itemRange.count > capacity }) {
                rows = stride(from: 0, to: items.count, by: capacity).map { first in
                    RecordRackShelfRow(index: first / capacity, itemRange: first..<min(items.count, first + capacity))
                }
            }
        }
        let place = RackPlace.kept(topID, old: old.map(\.id), new: items.map(\.id))
        return Self(items: items, shelves: rows, place: place)
    }
}

/// Where the rack stands after its albums changed. Songs that arrive or leave must not send the reader back to the start.
enum RackPlace {
    /// `topID`, when it is still there and the albums that stayed are in the same order. A new sorting begins at the top.
    static func kept(_ topID: String?, old: [String], new: [String]) -> String? {
        guard let topID else { return nil }
        let remaining = Set(new)
        guard remaining.contains(topID) else { return nil }
        let before = Set(old)
        let stayed = old.filter { remaining.contains($0) }
        guard stayed == new.filter({ before.contains($0) }) else { return nil }
        return topID
    }
}

/// Reference-typed visible row tracker kept outside `@State` so per-shelf `.onAppear`/`.onDisappear`
/// during 120 Hz scrolling never triggers a SwiftUI body invalidation.
private final class RackVisibleRowsTracker {
    private var rows = Set<Int>()

    func insert(_ row: Int) -> Int? {
        rows.insert(row)
        return rows.min()
    }

    func remove(_ row: Int) -> Int? {
        rows.remove(row)
        return rows.min()
    }

    func snapshot() -> Set<Int> {
        rows
    }

    /// A shelf that stays on the screen does not appear again when its albums change, so it has to stay known.
    func keepRows(below count: Int) {
        rows = rows.filter { $0 < count }
    }
}

struct MobileRecordRackView: View {
    let albums: [GroupedAlbum]
    let store: MobileLibraryStore
    let revision: Int
    let anchors: [AlphabetIndexAnchor]
    let railState: AlphabetRailState
    @Binding var pendingID: String?
    @Binding var ownedPhysicallyOnly: Bool
    let emptyView: MobileAlbumsEmptyView
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.displayScale) private var scale
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var layout = RackLayout()
    @State private var loaded: RackLayoutKey?
    @State private var visibleTracker = RackVisibleRowsTracker()
    @State private var windowLoadTask: Task<Void, Never>?
    @State private var signatures = [String: ArtworkArchiveSignature]()
    @State private var selection: String?
    @State private var destination: String?
    @State private var reverse: GroupedAlbum?
    @State private var physicalFormatByAlbumID: [String: PhysicalMediaFormat] = [:]
    @GestureState private var browsing = false

    private var displayedAlbums: [GroupedAlbum] {
        guard ownedPhysicallyOnly else { return albums }
        return albums.filter { physicalFormatByAlbumID[$0.id] != nil }
    }

    private var surface: RecordRackSurface {
        (horizontalSizeClass == .regular && metrics.containerWidth >= 560) ? .iPad : .iPhone
    }
    private var finish: RecordRackShelfFinish {
        .resolved(treatment: studio.value.look.linerTreatment,
                  hasStudioPass: studio.owned || studio.preview != nil, isDark: theme.studio.isDark)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !physicalFormatByAlbumID.isEmpty || ownedPhysicallyOnly {
                HStack(spacing: 10) {
                    Button {
                        ownedPhysicallyOnly.toggle()
                        MobileHaptics.selectionConfirmed(reduceMotion: reduced)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: ownedPhysicallyOnly ? "books.vertical.fill" : "books.vertical")
                            Text("Owned Physically (\(physicalFormatByAlbumID.count))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .foregroundStyle(ownedPhysicallyOnly ? theme.canvasBackground : theme.primaryInk)
                        .background(
                            ownedPhysicallyOnly ? theme.primaryInk : theme.surfaceBackground,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(ownedPhysicallyOnly ? [.isSelected] : [])
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }

            HStack(spacing: 0) {
                GeometryReader { space in
                    let activeAlbums = displayedAlbums
                    let key = RackLayoutKey(
                        revision: revision,
                        width: max(1, Int(space.size.width) - 24),
                        surface: surface,
                        ownedOnly: ownedPhysicallyOnly,
                        ownedCount: ownedPhysicallyOnly ? physicalFormatByAlbumID.count : 0
                    )
                    shelves
                        .task(id: key) {
                            guard key != loaded, key.width > 1 else { return }
                            let result = await RackLayout.make(activeAlbums, key: key, old: layout.items, topID: topAlbumID)
                            guard !Task.isCancelled else { return }
                            if let selection, !result.items.contains(where: { $0.id == selection }) { self.selection = nil }
                            visibleTracker.keepRows(below: result.shelves.count)
                            layout = result
                            loaded = key
                            scheduleWindowLoad(immediate: true)
                        }
                        .overlay {
                            if activeAlbums.isEmpty && ownedPhysicallyOnly {
                                ContentUnavailableView("No Physically Owned Albums", systemImage: "books.vertical")
                            } else if activeAlbums.isEmpty {
                                emptyView
                            } else if loaded == nil {
                                ProgressView("Arranging records…")
                            }
                        }
                }
                if !anchors.isEmpty && !type.isAccessibilitySize && !ownedPhysicallyOnly {
                    MobileAlphabetIndexRail(anchors: anchors, railState: railState) { anchor in
                        railState.activeLetter = anchor.letter
                        if albums.indices.contains(anchor.firstRowIndex) { pendingID = albums[anchor.firstRowIndex].id }
                    }
                }
            }
        }
        .onDisappear {
            windowLoadTask?.cancel()
            windowLoadTask = nil
        }
        .task(id: revision) {
            await loadPhysicalOwnership()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selection, let album = store.album(by: selection) { inspection(album) }
        }
        .navigationDestination(item: $destination) { AlbumDetailView(albumID: $0, store: store) }
        .sheet(item: $reverse) {
            MobileReverseSleeveView(album: $0, store: store)
                .mobileSheetTheme()
        }
    }

    private var shelves: some View {
        // Lazy rows can outlive a search or rotation. Keep their ranges paired with the same snapshot.
        let snapshot = layout
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(snapshot.shelves) { row in
                        shelf(row, items: snapshot.items)
                            .id(row.index)
                            .onAppear {
                                let top = visibleTracker.insert(row.index)
                                updateActiveLetter(topRow: top)
                                scheduleWindowLoad(immediate: false)
                            }
                            .onDisappear {
                                let top = visibleTracker.remove(row.index)
                                updateActiveLetter(topRow: top)
                                scheduleWindowLoad(immediate: false)
                            }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 16)
            }
            .onChange(of: pendingID) { _, id in
                guard let id else { return }
                scroll(to: id, proxy: proxy)
                pendingID = nil
            }
            .onChange(of: loaded) { old, new in
                if let selection, old?.width != new?.width {
                    scroll(to: selection, proxy: proxy)
                } else if let place = layout.place {
                    scroll(to: place, proxy: proxy, anchor: .top)
                } else if let selection {
                    scroll(to: selection, proxy: proxy)
                } else {
                    proxy.scrollTo(0, anchor: .top)
                }
            }
        }
    }

    /// The first album of the topmost shelf on the screen, or nil while the rack stands at its start.
    private var topAlbumID: String? {
        guard let row = visibleTracker.snapshot().min(), row > 0, layout.shelves.indices.contains(row) else { return nil }
        let first = layout.shelves[row].itemRange.lowerBound
        return layout.items.indices.contains(first) ? layout.items[first].id : nil
    }

    private func scroll(to id: String, proxy: ScrollViewProxy, anchor: UnitPoint = .center) {
        if let index = layout.items.firstIndex(where: { $0.id == id }),
           let row = layout.shelves.first(where: { $0.itemRange.contains(index) }) {
            proxy.scrollTo(row.index, anchor: anchor)
        }
    }

    private func updateActiveLetter(topRow: Int?) {
        guard let topRow, layout.shelves.indices.contains(topRow) else { return }
        let first = layout.shelves[topRow].itemRange.lowerBound
        let next = anchors.last(where: { $0.firstRowIndex <= first })?.letter
        if railState.activeLetter != next {
            railState.activeLetter = next
        }
    }

    private func scheduleWindowLoad(immediate: Bool) {
        windowLoadTask?.cancel()
        windowLoadTask = Task { @MainActor in
            if !immediate {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
            }
            await loadWindow()
        }
    }

    private func loadWindow() async {
        // One cancellable scan over only the visible and immediately adjacent rows,
        // skipping albums whose signatures are already loaded and merging results cleanly.
        let currentVisible = visibleTracker.snapshot()
        let rows: Set<Int> = currentVisible.isEmpty
            ? Set(0..<min(3, layout.shelves.count))
            : Set(currentVisible.flatMap { [$0 - 1, $0, $0 + 1] })
        var batch: [GroupedAlbum] = []
        for row in rows.sorted() where layout.shelves.indices.contains(row) {
            for i in layout.shelves[row].itemRange {
                let itemID = layout.items[i].id
                if signatures[itemID] == nil, let album = store.album(by: itemID) {
                    batch.append(album)
                }
            }
        }
        guard !batch.isEmpty else { return }
        let result = await MobileArchiveIndex.signatures(for: batch, database: store.database, cache: store.artworkCache)
        guard !Task.isCancelled, !result.isEmpty else { return }
        var merged = signatures
        for (id, sig) in result {
            merged[id] = sig
        }
        signatures = merged
    }

    private func width(_ item: RecordRackItem) -> CGFloat {
        RecordRackLayout.spineWidth(trackCount: item.trackCount, discCount: item.discCount, surface: surface)
    }

    private func shelf(_ row: RecordRackShelfRow, items: [RecordRackItem]) -> some View {
        let edge = finish
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: RecordRackLayout.spineGap) {
                ForEach(row.itemRange, id: \.self) { index in
                    spine(items[index])
                }
            }
            .padding(.top, surface.selectedLift)
            .contentShape(Rectangle())
            .highPriorityGesture(browse(row))
            Rectangle().fill(edge.railFace.color)
                .frame(height: surface.shelfEdgeHeight)
                .overlay(alignment: .top) { edge.railTop.color.frame(height: 1 / scale) }
                .overlay(alignment: .bottom) { edge.railShadow.color.frame(height: 1 / scale) }
        }
    }

    private func browse(_ row: RecordRackShelfRow) -> some Gesture {
        LongPressGesture(minimumDuration: 0.32, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($browsing) { value, active, _ in
                if case .second(true, _) = value { active = true }
            }
            .onChanged { value in
                guard case .second(true, let drag?) = value,
                      abs(drag.translation.width) >= abs(drag.translation.height),
                      layout.items.indices.contains(row.itemRange.lowerBound),
                      row.itemRange.upperBound <= layout.items.count else { return }
                var x = drag.location.x
                for index in row.itemRange {
                    let item = layout.items[index]
                    x -= max(44, width(item)) + RecordRackLayout.spineGap
                    if x <= 0 || index == row.itemRange.upperBound - 1 {
                        if selection != item.id { selection = item.id }
                        break
                    }
                }
            }
    }

    private func spine(_ item: RecordRackItem) -> some View {
        let selected = selection == item.id
        let sig = signatures[item.id]
        let palette = RecordRackLayout.spinePalette(
            signature: sig?.classification == .missingArtwork ? nil : sig,
            isDark: theme.studio.isDark
        )
        let ink = palette.primaryInk.color
        let detail = palette.secondaryInk.contrastRatio(against: palette.paper) >= 4.5 ? palette.secondaryInk.color : ink
        let w = CGFloat(width(item))
        let h = CGFloat(surface.spineHeight)
        let status = item.isHiRes ? String(localized: "High resolution") : (item.isLossless ? String(localized: "Lossless") : "")
        let physicalFormat = physicalFormatByAlbumID[item.id]
        let ownedLabel = physicalFormat.map { String(localized: "Owned on \($0.displayName)") } ?? ""
        let accessibilitySummary = [item.title, item.artist, status, ownedLabel].filter { !$0.isEmpty }.joined(separator: ", ")

        return Button {
            guard !browsing else { return }
            if selected { destination = item.id } else { selection = item.id }
        } label: {
            spineFace(
                item: item,
                palette: palette,
                ink: ink,
                detail: detail,
                width: w,
                height: h,
                selected: selected,
                physicalGlyph: physicalFormat?.spineGlyph
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityValue("\(item.trackCount) tracks, \(item.discCount) discs")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "Open album" : "Inspect sleeve")
        .accessibilityAction(named: "Play") {
            if let album = store.album(by: item.id) { store.playAlbum(album) }
        }
        .accessibilityAction(named: "Reverse Sleeve") {
            reverse = store.album(by: item.id)
        }
    }

    @ViewBuilder
    private func spineFace(
        item: RecordRackItem,
        palette: RecordRackSpinePalette,
        ink: Color,
        detail: Color,
        width w: CGFloat,
        height h: CGFloat,
        selected: Bool,
        physicalGlyph: String?
    ) -> some View {
        let hairline: CGFloat = 1.0 / max(1.0, scale)
        let liftOffset: CGFloat = (selected && !reduced) ? -CGFloat(surface.selectedLift) : 0
        let borderColor: Color = selected ? ink : palette.edgeBorder.color
        let borderWidth: CGFloat = selected ? 2 : hairline
        let showsStatusDot = item.isLossless || item.isHiRes
        let topInset: CGFloat = physicalGlyph != nil ? 20 : 8
        let bottomInset: CGFloat = showsStatusDot ? 22 : 8
        let textLength = max(20, h - topInset - bottomInset)
        let textThickness = max(14, w - 6)

        ZStack {
            Rectangle().fill(palette.paper.color)

            if let physicalGlyph {
                VStack {
                    Text(physicalGlyph)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 2)
                        .padding(.top, 5)
                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ink)
                Text(item.artist)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(detail)
            }
            .lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.large)
            .frame(width: textLength, height: textThickness, alignment: .leading)
            .clipped()
            .rotationEffect(.degrees(90))
            .offset(y: (topInset - bottomInset) / 2)

            if showsStatusDot {
                VStack {
                    Spacer()
                    Circle()
                        .fill(palette.statusDot.color)
                        .frame(width: 6, height: 6)
                        .padding(2)
                        .overlay(Circle().stroke(ink, lineWidth: item.isHiRes ? 1 : 0))
                        .padding(.bottom, 8)
                }
            }

            Rectangle().strokeBorder(borderColor, lineWidth: borderWidth)
            if selected && reduced {
                Rectangle().inset(by: 4).stroke(ink, lineWidth: 1)
            }
        }
        .frame(width: w, height: h)
        .clipped()
        .offset(y: liftOffset)
        .animation(reduced ? nil : .easeOut(duration: 0.16), value: selected)
        .frame(minWidth: 44)
        .contentShape(Rectangle())
    }

    private func inspection(_ album: GroupedAlbum) -> some View {
        let size = min(surface.sleeveInspectionSize, max(80, Double(metrics.containerWidth) - 192))
        let summary = MobileLibraryFormatting.formatSummary(for: album)
        let details = [album.year.map(String.init), summary].compactMap { $0 }.filter { !$0.isEmpty }
        return HStack(spacing: 12) {
            Button { destination = album.id } label: {
                MobileArtworkImage(artworkHash: album.artworkHash, trackFilePath: album.artworkFallbackFilePath,
                                   size: size, cornerRadius: 0, cache: store.artworkCache, showsBorder: false)
                    .frame(width: size, height: size).clipped()
            }
            .accessibilityLabel("Open Album")
            VStack(alignment: .leading, spacing: 0) {
                Text(album.title.shownName).font(.headline).lineLimit(2)
                Text(album.albumArtist.shownName).font(.subheadline).lineLimit(1)
                if !type.isAccessibilitySize {
                    Text(details.joined(separator: " · "))
                        .font(.caption.monospacedDigit()).lineLimit(1)
                }
                HStack(spacing: 4) {
                    Button { store.playAlbum(album) } label: {
                        ViewThatFits(in: .horizontal) {
                            Label("Play", systemImage: "play.fill").fixedSize()
                            Image(systemName: "play.fill")
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Play")
                    Button { reverse = album } label: {
                        Image(systemName: "arrow.triangle.2.circlepath").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Reverse Sleeve")
                    Button { selection = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Close inspection")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(12)
        .foregroundStyle(theme.primaryInk)
        .background(theme.canvasBackground)
        .overlay(alignment: .top) { theme.separator.frame(height: 1 / scale) }
    }

    private func loadPhysicalOwnership() async {
        guard let editions = try? await store.database.fetchAllPhysicalEditions(), !Task.isCancelled else { return }
        let links = (try? await store.database.fetchAllPhysicalEditionLinks()) ?? [:]
        let albums = albums
        // Working out the key of every album takes a while in a large library, and scrolling must not wait for it.
        let mapped = await Task.detached(priority: .userInitiated) {
            Self.physicalFormats(of: albums, in: editions, links: links)
        }.value
        guard !Task.isCancelled else { return }
        physicalFormatByAlbumID = mapped
    }

    nonisolated static func physicalFormats(
        of albums: [GroupedAlbum], in editions: [PhysicalEdition], links: [UUID: [PhysicalEditionLink]] = [:]
    ) -> [String: PhysicalMediaFormat] {
        var byKey: [String: PhysicalMediaFormat] = [:]
        // The album may have had another name when the copy was entered. Its songs still lead to it.
        var bySong: [UUID: PhysicalMediaFormat] = [:]
        for edition in editions {
            for link in links[edition.id] ?? [] where bySong[link.trackID] == nil {
                bySong[link.trackID] = edition.format
            }
            if let key = edition.albumKey, !key.isEmpty, byKey[key] == nil {
                byKey[key] = edition.format
            }
        }
        guard !byKey.isEmpty || !bySong.isEmpty else { return [:] }
        var mapped: [String: PhysicalMediaFormat] = [:]
        for album in albums {
            if let format = byKey[album.id] {
                mapped[album.id] = format
            } else if let first = album.tracks.first,
                      let format = byKey[AlbumGrouper.canonicalAlbumKey(for: first)] {
                mapped[album.id] = format
            } else if let format = album.tracks.lazy.compactMap({ bySong[$0.id] }).first {
                mapped[album.id] = format
            }
        }
        return mapped
    }
}

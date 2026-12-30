import SwiftUI
import SonoKeepCore

/// One immutable order for both the lazy grid and its keyboard navigator.
struct ArchiveOrder {
    var albums: [AlbumSummaryCardModel] = []
    var firstMissing = 0
    var indices: [String: Int] = [:]

    /// The same sleeves in the same places. The albums themselves can still have changed.
    func hasPlaces(of other: Self) -> Bool {
        firstMissing == other.firstMissing && albums.lazy.map(\.id).elementsEqual(other.albums.lazy.map(\.id))
    }

    static func sorted(_ albums: [AlbumSummaryCardModel], by signatures: [String: ArtworkArchiveSignature]) -> Self {
        var count = 0
        let keyed = albums.map { album in
            let signature = album.artworkHash.flatMap { signatures[$0] }
            // Pending covers stay on the wall until extraction has actually failed.
            let missing = (album.artworkHash ?? "").isEmpty || signature?.classification == .missingArtwork
            if !missing { count += 1 }
            let key = ArtworkArchiveSorter.sortKey(for: signature, albumTitle: album.album, albumID: album.id)
            return (album, missing, key)
        }
        let sorted = keyed.sorted { a, b in a.1 != b.1 ? b.1 : a.2 < b.2 }.map { $0.0 }
        var indices: [String: Int] = [:]
        for (index, album) in sorted.enumerated() { indices[album.id] = index }
        return Self(albums: sorted, firstMissing: count, indices: indices)
    }
}

struct ChromaticArchiveView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("albumGrid.archiveWidth") private var width = 112.0
    @AppStorage("albumGrid.archiveGallery") private var gallery = false
    @ObservedObject var model: AlbumGridViewModel
    @Binding var order: ArchiveOrder
    @Binding var selectedID: String?
    @Binding var columnCount: Int
    let select: (AlbumSummaryCardModel) -> Void
    let flip: (AlbumSummaryCardModel) -> Void
    var edition: () -> Void = {}
    @State private var hover: AlbumSummaryCardModel?
    @State private var representative: Track?
    @State private var completed = 0
    @State private var total = 0
    @State private var browsing = false
    @State private var pending: ArchiveOrder?
    @State private var cacheFailed = false
    @State private var orderRevision: Int = 0
    /// Covers that could not be read. They are tried again after every heart and play, and stand under Missing Artwork meanwhile.
    @State private var unreadable: [String: ArtworkArchiveSignature] = [:]
    @State private var actionTask: Task<Void, Never>?
    @State private var prefetchTracker = ChromaticArchivePrefetchTracker()

    private struct ArchiveIndexKey: Equatable {
        let loadGeneration: UInt64
        let albumCount: Int
    }

    private func runAction(_ operation: @escaping @MainActor () async -> Void) {
        actionTask?.cancel()
        actionTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    private var featured: AlbumSummaryCardModel? {
        if let hover { return hover }
        if let id = selectedID, let index = order.indices[id] { return order.albums[index] }
        return order.albums.first
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let gap: CGFloat = gallery ? 8 : 0
                let usable = max(64, geometry.size.width - 56)
                let count = max(1, Int((usable + gap) / (width + gap)))
                let pixels = Int(((usable - CGFloat(count - 1) * gap) * scale).rounded(.down))
                let sizes = (0..<count).map { CGFloat(pixels / count + ($0 < pixels % count ? 1 : 0)) / scale }
                let columns = sizes.map { GridItem(.fixed($0), spacing: gap) }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            section(0..<order.firstMissing, columns: columns, widths: sizes, gap: gap)
                            if order.firstMissing < order.albums.count {
                                Text("Missing Artwork").font(.headline).padding(.vertical, 16)
                                section(order.firstMissing..<order.albums.count, columns: columns, widths: sizes, gap: gap)
                            }
                        }
                        .padding(28)
                    }
                    .onChange(of: count, initial: true) { _, value in columnCount = value }
                    .onChange(of: selectedID) { _, id in
                        browsing = true
                        hover = nil
                        if let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: orderRevision, initial: true) { _, _ in
                        if let selectedID { proxy.scrollTo(selectedID, anchor: .center) }
                    }
                    .background(ListeningScrollMonitor { browsing = true })
                }
            }
            Rectangle().fill(palette.hairline).frame(height: 1 / scale)
            rail
        }
        .task(id: ArchiveIndexKey(loadGeneration: model.loadGeneration, albumCount: model.albums.count)) {
            prefetchTracker.reset()
            await index(model.albums)
        }
        .onDisappear {
            actionTask?.cancel()
            actionTask = nil
        }
    }

    private func section(_ range: Range<Int>, columns: [GridItem], widths: [CGFloat], gap: CGFloat) -> some View {
        let tileHeight: CGFloat = widths.first ?? width
        return LazyVGrid(columns: columns, spacing: gap) {
            ForEach(order.albums[range]) { album in
                let index = order.indices[album.id] ?? range.lowerBound
                let tileWidth = widths[(index - range.lowerBound) % columns.count]
                tile(album, width: tileWidth, height: tileHeight)
                    .id(album.id)
                    .onAppear {
                        prefetchTracker.noteAppear(
                            index: index,
                            albums: order.albums,
                            columnCount: columns.count,
                            tileHeight: tileHeight,
                            appState: state
                        )
                    }
            }
        }
    }

    private func fallback(_ album: AlbumSummaryCardModel) -> String? {
        album.representativeTrackID.flatMap { state.tracksByID[$0]?.filePath }
    }

    private func tile(_ album: AlbumSummaryCardModel, width: CGFloat, height: CGFloat) -> some View {
        let selected = album.id == selectedID
        return Button {
            browsing = true
            if selected { flip(album) } else { select(album) }
        } label: {
            CachedArtworkView(hash: album.artworkHash, fallbackPath: fallback(album), size: height,
                              cornerRadius: 0, isRawFrameContent: true)
                .frame(width: width, height: height).clipped().contentShape(Rectangle())
                .overlay {
                    if selected {
                        Rectangle().strokeBorder(.white, lineWidth: 2)
                        Rectangle().strokeBorder(.black, lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain).focusable(false)
        .offset(y: selected && !reduceMotion ? -3 : 0)
        .zIndex(selected ? 1 : 0)
        .animation(reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.16), value: selected)
        .onHover { inside in
            if inside { hover = album } else if hover?.id == album.id { hover = nil }
        }
        .accessibilityLabel(album.accessibilityLabel())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "Reverse Sleeve") { flip(album) }
        .accessibilityAction(named: "Play") { runAction { await model.playAlbum(album, appState: state) } }
    }

    private var rail: some View {
        HStack(spacing: 12) {
            if let album = featured {
                CachedArtworkView(hash: album.artworkHash, fallbackPath: fallback(album), size: 48, cornerRadius: 0)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.displayAlbum).font(.headline)
                    Text(album.displayArtist)
                    Text(spec(for: album)).font(.caption.monospacedDigit())
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .task(id: album.id) {
                    guard let id = album.representativeTrackID ?? album.trackIDs.first else {
                        representative = nil
                        return
                    }
                    if let track = state.tracksByID[id] { representative = track; return }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    let track = try? await state.database.fetchTrack(id: id)
                    if !Task.isCancelled { representative = track }
                }
                Group {
                    Button("Play", systemImage: "play.fill") {
                        select(album)
                        runAction { await model.playAlbum(album, appState: state) }
                    }.help("Play")
                    Button("Add to Queue", systemImage: "text.append") {
                        select(album)
                        runAction { await model.queueAlbum(album, appState: state) }
                    }.help("Add to Queue")
                    Button("Reverse Sleeve", systemImage: "arrow.triangle.2.circlepath") {
                        flip(album)
                    }.help("Reverse Sleeve")
                }.labelStyle(.iconOnly).buttonStyle(.plain)
            } else { Spacer() }
            if total > completed {
                ProgressView(value: Double(completed), total: Double(total))
                    .frame(width: 64).accessibilityLabel("Indexing artwork")
                    .help("\(completed) / \(total)")
            }
            if let pending {
                Button("Refresh Colours", systemImage: "arrow.clockwise") {
                    order = pending
                    orderRevision &+= 1
                    self.pending = nil
                }.labelStyle(.iconOnly).help("Refresh Colours")
            }
            if cacheFailed {
                Image(systemName: "exclamationmark.triangle").help("Artwork colours could not be saved")
                    .accessibilityLabel("Artwork colours could not be saved")
            }
            Button("Archive Edition…", systemImage: "square.grid.3x3", action: edition)
                .labelStyle(.iconOnly).help("Archive Edition…")
            Menu {
                Picker("Spacing", selection: $gallery) {
                    Text("Contact Sheet").tag(false)
                    Text("Gallery").tag(true)
                }.pickerStyle(.inline)
                Divider()
                Picker("Sleeve Width", selection: $width) {
                    ForEach([64, 80, 96, 112, 128, 144], id: \.self) { n in
                        Text(verbatim: "\(n) pt").tag(Double(n))
                    }
                }
            } label: {
                Label("Chromatic Archive", systemImage: gallery ? "square.grid.2x2" : "square.grid.3x3.fill")
                    .labelStyle(.iconOnly)
            }.fixedSize().help(gallery ? String(localized: "Gallery") : String(localized: "Contact Sheet"))
        }
        .padding(.horizontal, 28).frame(height: 64).background(palette.surface)
    }

    private func spec(for album: AlbumSummaryCardModel) -> String {
        let year = album.year.flatMap { $0 > 0 ? String($0) : nil }
        let id = album.representativeTrackID ?? album.trackIDs.first
        let format = representative.flatMap { $0.id == id ? PlayerIcons.compactFormatSummary(for: $0) : nil }
            ?? album.subtleFormatLabel
        return [year, format].compactMap { $0 }.joined(separator: " · ")
    }

    /// Bound extraction to one background operation. Publish once per batch, never per sleeve.
    private func index(_ albums: [AlbumSummaryCardModel]) async {
        hover = nil
        pending = nil
        browsing = false
        cacheFailed = false
        completed = 0
        total = 0
        let database = state.database
        var seen = Set<String>()
        let jobs: [(String, String?)] = albums.compactMap { album in
            guard let hash = album.artworkHash, !hash.isEmpty, seen.insert(hash).inserted else { return nil }
            return (hash, fallback(album))
        }
        var signatures = (try? await database.fetchArtworkArchiveSignatures(hashes: Array(seen))) ?? [:]
        guard !Task.isCancelled else { return }
        let known = signatures.merging(unreadable) { read, _ in read }
        let initial = await Task.detached(priority: .userInitiated) {
            ArchiveOrder.sorted(albums, by: known)
        }.value
        guard !Task.isCancelled else { return }
        let hasMoved = !initial.hasPlaces(of: order)
        order = initial
        // A heart or a play leaves every sleeve in its place, and the page where somebody scrolled to.
        if hasMoved { orderRevision &+= 1 }
        if let selectedID, initial.indices[selectedID] == nil { self.selectedID = nil }
        let missing = jobs.filter { signatures[$0.0] == nil }
        guard !missing.isEmpty else { return }
        total = missing.count
        var batch: [ArtworkArchiveSignature] = []
        for (index, job) in missing.enumerated() {
            guard !Task.isCancelled else { return }
            let (hash, path) = job
            let thumbnail = await state.artworkCache.loadThumbnail(hash: hash, maxPixelSize: 96,
                                                                   database: database, fallbackFilePath: path)
            guard !Task.isCancelled else { return }
            if let image = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let signature = await Task.detached(priority: .utility) {
                    ArtworkArchiveExtractor.extract(from: image, artworkHash: hash)
                }.value
                signatures[hash] = signature
                unreadable[hash] = nil
                batch.append(signature)
            } else {
                // A temporarily inaccessible file should be retried next time.
                signatures[hash] = .missingArtwork(artworkHash: hash)
                unreadable[hash] = .missingArtwork(artworkHash: hash)
            }
            if (index + 1).isMultiple(of: 24) || index + 1 == total {
                do { try await database.upsertArtworkArchiveSignatures(batch) }
                catch { if !Task.isCancelled { cacheFailed = true } }
                guard !Task.isCancelled else { return }
                batch.removeAll(keepingCapacity: true)
                completed = index + 1
            }
        }
        let updated = await Task.detached(priority: .utility) { [signatures] in
            ArchiveOrder.sorted(albums, by: signatures)
        }.value
        guard !Task.isCancelled else { return }
        if updated.hasPlaces(of: order) {
            order = updated
        } else if browsing || hover != nil {
            pending = updated
        } else {
            order = updated
            orderRevision &+= 1
        }
    }
}

@MainActor
private final class ChromaticArchivePrefetchTracker {
    private var lastPrefetchHighIndex: Int = -1

    func reset() {
        lastPrefetchHighIndex = -1
    }

    func noteAppear(
        index: Int,
        albums: [AlbumSummaryCardModel],
        columnCount: Int,
        tileHeight: CGFloat,
        appState: AppState
    ) {
        let lookaheadCount = max(1, columnCount) * 2
        let prefetchStart = index + 1
        let prefetchEnd = min(albums.count, prefetchStart + lookaheadCount)
        guard prefetchEnd > lastPrefetchHighIndex, prefetchStart < prefetchEnd else { return }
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
                maxPixelSize: Int((tileHeight * 2).rounded()),
                database: appState.database
            )
        }
    }
}

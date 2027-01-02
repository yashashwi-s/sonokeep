import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

private extension AlbumSummaryCardModel {
    var editionItem: ArchiveEditionItem {
        ArchiveEditionItem(albumID: id, title: displayAlbum, artist: displayArtist, year: year, artworkHash: artworkHash)
    }
}

private struct EditionComposition: Equatable, Sendable {
    let items: [ArchiveEditionItem]
    let options: ArchiveEditionOptions
}

/// The shared renderer has a synchronous artwork provider. Prepare one bounded,
/// oriented PNG per hash in sequence, never a collection of original cover images.
private actor EditionPrinter {
    private var thumbnailCache: [String: Data] = [:]

    private func thumbnail(_ data: Data, size: Int) -> Data? {
        autoreleasepool {
            let properties: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size
            ]
            let output = NSMutableData()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, properties as CFDictionary),
                  let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }
    }

    private func artwork(_ job: EditionComposition, database: LibraryDatabase, cache: ArtworkImageCache,
                         preview: Bool) async throws -> [String: Data] {
        let geometry = ArchiveEditionGeometry(gridSize: job.options.gridSize, format: job.options.format)
        let size = preview ? 320 : geometry.tileSize
        var result: [String: Data] = [:]
        for hash in job.items.compactMap(\.artworkHash) where result[hash] == nil {
            try Task.checkCancellation()
            if preview, let data = thumbnailCache[hash] {
                result[hash] = data
                continue
            }
            var raw = await cache.cachedRawData(hash: hash)
            if raw == nil { raw = try await database.fetchArtwork(hash: hash)?.data }
            try Task.checkCancellation()
            if let raw { result[hash] = thumbnail(raw, size: size) }
        }
        if preview { thumbnailCache = result }
        return result
    }

    func preview(_ job: EditionComposition, database: LibraryDatabase, cache: ArtworkImageCache) async throws -> CGImage {
        let data = try await artwork(job, database: database, cache: cache, preview: true)
        // Local previews can show every ink. Only the export path uses the actual entitlement.
        guard let master = try ArchiveEditionRenderer.renderCGImage(
            items: job.items, options: job.options, hasStudioPass: true, artworkDataByHash: data
        ) else { throw CocoaError(.fileReadCorruptFile) }
        try Task.checkCancellation()
        let width = 960, height = master.height * width / master.width
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        context.interpolationQuality = .high
        context.draw(master, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    func export(_ job: EditionComposition, database: LibraryDatabase, cache: ArtworkImageCache,
                entitled: Bool, url: URL) async throws {
        let data = try await artwork(job, database: database, cache: cache, preview: false)
        guard let png = try ArchiveEditionRenderer.renderPNGData(
            items: job.items, options: job.options, hasStudioPass: entitled, artworkDataByHash: data
        ) else { throw CocoaError(.fileWriteUnknown) }
        try Task.checkCancellation()
        try png.write(to: url, options: .atomic)
    }
}

struct ArchiveEditionSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.skPalette) private var theme
    private let albums: [AlbumSummaryCardModel]?
    private let selectedID: String?
    private let review: YearInReviewReport?
    @State private var options = ArchiveEditionOptions(gridSize: 3)
    @State private var ordering = ArchiveEditionOrdering.library
    @State private var selection: [ArchiveEditionItem] = []
    @State private var manual: [String] = []
    @State private var sourceOrder: [String: Int] = [:]
    @State private var librarySeed: [AlbumSummaryCardModel] = []
    @State private var signatures: [String: ArtworkArchiveSignature] = [:]
    @State private var queryingHue = false
    @State private var picking = false
    @State private var showPass = false
    @State private var image: CGImage?
    @State private var printer = EditionPrinter()
    @State private var exporting = false
    @State private var exportTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var initialized = false
    @State private var refreshing = false

    init(albums: [AlbumSummaryCardModel]? = nil, selectedID: String? = nil, review: YearInReviewReport? = nil) {
        self.albums = albums
        self.selectedID = selectedID
        self.review = review
    }

    private var ref: WaveKReferencePalette { .resolved(isDark: scheme == .dark).themed(theme.resolved) }
    private var previewing: Bool { options.treatment.isStudioPass && !state.hasStudioPassEntitlement }
    private var capacity: Int { options.requiredAlbumCount }

    private var ordered: [ArchiveEditionItem] {
        var items = selection
        if ordering == .library, !sourceOrder.isEmpty {
            items.sort { (sourceOrder[$0.id] ?? Int.max) < (sourceOrder[$1.id] ?? Int.max) }
        } else if ordering == .manual {
            items = manual.compactMap { id in selection.first { $0.id == id } }
        } else if ordering == .hue {
            for i in items.indices {
                if let hash = items[i].artworkHash, let signature = signatures[hash] {
                    items[i].hueSortKey = signature.classification == .chromatic ? signature.dominantOKLCH.h : 360
                }
            }
        }
        return ArchiveEditionRenderer.orderedItems(items, by: ordering)
    }

    private var composition: EditionComposition { EditionComposition(items: ordered, options: options) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Archive Edition").font(.system(size: 26, design: .serif))
                settings
                selectionList
            }
            .padding(20).frame(width: 350)
            Rectangle().fill(ref.secondaryInk.color).frame(width: 1 / scale)
            VStack(alignment: .leading, spacing: 12) {
                preview
                Text("Visible artwork may include artist names even when captions are hidden.")
                    .font(.caption).foregroundStyle(ref.secondaryInk.color)
                if let errorMessage { Text(errorMessage).foregroundStyle(ref.terracottaLow.color) }
                actions
            }.padding(20)
        }
        .frame(minWidth: 850, idealWidth: 960, maxWidth: 1160, minHeight: 600, idealHeight: 680, maxHeight: 850)
        .foregroundStyle(ref.primaryInk.color)
        .background(ref.instrumentPaper.color)
        .disabled(exporting)
        .interactiveDismissDisabled(exporting)
        .task { await seed() }
        .task(id: selection) {
            guard let albums else { return }
            let positions = await Self.positions(of: Set(selection.map(\.id)), in: albums)
            if !Task.isCancelled { sourceOrder = positions }
        }
        .task(id: ordering == .hue ? selection : []) { await resolveHue() }
        .task(id: composition) { await refresh(composition) }
        .onChange(of: options.gridSize) { _, _ in resizeSelection() }
        .onDisappear { exportTask?.cancel() }
        .sheet(isPresented: $showPass) { StudioPassSheet(previewItems: [options.treatment.displayName]) }
        .sheet(isPresented: $picking) {
            EditionAlbumPicker(albums: albums, capacity: capacity, initial: selection) { items in
                selection = items
                manual = items.map(\.id)
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Grid", selection: $options.gridSize) {
                ForEach(ArchiveEditionOptions.validGridSizes, id: \.self) { n in Text("\(n) × \(n)").tag(n) }
            }.segmentedSwitch()
            RowPicker("Format", selection: $options.format) {
                ForEach(ArchiveEditionFormat.allCases, id: \.self) { Text(LocalizedStringKey($0.displayName)).tag($0) }
            }
            RowPicker("Order", selection: $ordering) {
                ForEach(ArchiveEditionOrdering.allCases, id: \.self) { Text(LocalizedStringKey($0.displayName)).tag($0) }
            }
            RowPicker("Finish", selection: $options.treatment) {
                ForEach(StudioLinerTreatment.allCases) { finish in
                    Group {
                        if finish.isStudioPass && !state.hasStudioPassEntitlement {
                            Text(LocalizedStringKey(finish.displayName)) + Text(" · ") + Text("Studio Pass")
                        } else {
                            Text(LocalizedStringKey(finish.displayName))
                        }
                    }
                    .tag(finish)
                }
            }
            TextField("Title (optional)", text: Binding(
                get: { options.title ?? "" }, set: { options.title = $0.isEmpty ? nil : $0 }
            ))
            AccentToggle("Numbered index", isOn: $options.showIndex).disabled(options.format != .portrait)
            AccentToggle("Show artist names", isOn: $options.showArtistNames)
        }
    }

    private var selectionList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(selection.count) / \(capacity) albums").monospacedDigit()
                Spacer()
                Button("Choose Albums…") { picking = true }.disabled(!initialized)
            }
            if let review {
                Text("Starts with your top albums from \(String(review.year)). Add more from your library.")
                    .font(.caption).foregroundStyle(ref.secondaryInk.color)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { i, item in
                        HStack(spacing: 8) {
                            Text(String(format: "%02d", i + 1)).font(.caption.monospaced())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).fontWeight(.medium)
                                Text(item.artist).font(.caption).foregroundStyle(ref.secondaryInk.color)
                            }.lineLimit(1)
                            Spacer(minLength: 0)
                            if ordering == .manual {
                                Button("Move up", systemImage: "arrow.up") { move(i, -1) }.disabled(i == 0)
                                Button("Move down", systemImage: "arrow.down") { move(i, 1) }.disabled(i + 1 == selection.count)
                            }
                        }.labelStyle(.iconOnly).controlSize(.small).padding(.vertical, 6)
                        Rectangle().fill(ref.secondaryInk.color.opacity(0.4)).frame(height: 1 / scale)
                    }
                }
            }
        }
    }

    private var preview: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                    .overlay(Rectangle().strokeBorder(ref.secondaryInk.color, lineWidth: 1 / scale))
            }
            if refreshing || exporting { ProgressView().controlSize(.small) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Archive Edition preview, \(options.format.displayName), \(countText(selection.count, "album"))")
    }

    private var actions: some View {
        HStack {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            if previewing { Button("Unlock Studio Pass") { showPass = true } }
            Button(previewing ? LocalizedStringKey("Export in Standard") : LocalizedStringKey("Export PNG…")) { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.count != capacity || queryingHue || refreshing)
        }
    }

    private func move(_ index: Int, _ delta: Int) {
        guard manual.indices.contains(index), manual.indices.contains(index + delta) else { return }
        manual.swapAt(index, index + delta)
    }

    nonisolated private static func positions(of ids: Set<String>, in albums: [AlbumSummaryCardModel]) async -> [String: Int] {
        var result: [String: Int] = [:]
        for (index, album) in albums.enumerated() {
            if result.count == ids.count || Task.isCancelled { break }
            if ids.contains(album.id) { result[album.id] = index }
        }
        return result
    }

    private func seed() async {
        guard !initialized else { return }
        if let review {
            options.title = String(review.year)
            var ranked: [ArchiveEditionItem] = []
            for album in review.topAlbums.prefix(capacity) {
                var representative: Track?
                if let id = album.trackIDs.first {
                    representative = state.tracksByID[id]
                    if representative == nil { representative = try? await state.database.fetchTrack(id: id) }
                }
                guard !Task.isCancelled else { return }
                ranked.append(ArchiveEditionItem(
                    albumID: album.id, title: GroupedNames.shown(album.album), artist: GroupedNames.shown(album.albumArtist), year: representative?.year,
                    artworkHash: album.artworkHash ?? representative?.artworkHash
                ))
            }
            selection = ranked
        } else if albums != nil {
            resizeSelection()
        } else {
            let cards = await AlbumGridViewModel().fetchPage(
                appState: state, query: AlbumGridQueryState(), offset: 0, limit: 25
            )
            guard !Task.isCancelled else { return }
            librarySeed = cards
            selection = cards.prefix(capacity).map(\.editionItem)
        }
        manual = selection.map(\.id)
        initialized = true
    }

    private func resizeSelection() {
        let retained = Array(ordered.prefix(capacity))
        let ids = Set(retained.map(\.id))
        selection.removeAll { !ids.contains($0.id) }
        let albums = self.albums ?? librarySeed
        if !albums.isEmpty, selection.count < capacity {
            let start = selectedID.flatMap { id in albums.firstIndex(where: { $0.id == id }) } ?? 0
            let lower = min(start, max(0, albums.count - capacity))
            for card in albums[lower...] where selection.count < capacity {
                if !selection.contains(where: { $0.id == card.id }) { selection.append(card.editionItem) }
                if selection.count == capacity { break }
            }
        }
        manual = retained.map(\.id) + selection.filter { !ids.contains($0.id) }.map(\.id)
    }

    private func resolveHue() async {
        guard ordering == .hue else { queryingHue = false; return }
        queryingHue = true
        let result = await ArchiveSignatureReader.shared.load(
            selection.compactMap(\.artworkHash), database: state.database, cache: state.artworkCache
        )
        guard !Task.isCancelled else { return }
        signatures = result
        queryingHue = false
    }

    private func refresh(_ job: EditionComposition) async {
        refreshing = true
        defer { if !Task.isCancelled { refreshing = false } }
        do {
            try await Task.sleep(for: .milliseconds(180))
            let result = try await printer.preview(job, database: state.database, cache: state.artworkCache)
            try Task.checkCancellation()
            image = result
            errorMessage = nil
        } catch {
            if !Task.isCancelled { image = nil; errorMessage = error.plainText }
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Archive Edition.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let entitled = state.hasStudioPassEntitlement
        let job = EditionComposition(items: ordered, options: options.resolved(hasStudioPass: entitled))
        exporting = true
        exportTask = Task { @MainActor in
            defer { exporting = false }
            do {
                try await printer.export(job, database: state.database, cache: state.artworkCache, entitled: entitled, url: url)
                guard !Task.isCancelled else { return }
                state.showToast(String(localized: "Archive Edition saved"), detail: url.lastPathComponent, file: url)
                dismiss()
            } catch {
                if !Task.isCancelled { errorMessage = error.plainText }
            }
        }
    }
}

private struct EditionAlbumPicker: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let albums: [AlbumSummaryCardModel]?
    let capacity: Int
    let initial: [ArchiveEditionItem]
    let confirm: ([ArchiveEditionItem]) -> Void

    @State private var items: [ArchiveEditionItem] = []
    @State private var matches: [ArchiveEditionItem] = []
    @State private var query = ""
    @State private var page = 0
    @State private var hasNext = false
    private let size = 50

    private struct Request: Equatable {
        let text: String
        let page: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Choose Albums").font(.headline)
                Spacer()
                Text("\(items.count) / \(capacity)").monospacedDigit()
                Button("Clear") { items = [] }
            }
            TextField("Search by album or artist", text: $query)
            HStack(alignment: .top, spacing: 12) {
                List(matches) { item in
                    let chosen = items.contains { $0.id == item.id }
                    Button {
                        if chosen { items.removeAll { $0.id == item.id } }
                        else if items.count < capacity { items.append(item) }
                    } label: {
                        HStack {
                            Image(systemName: chosen ? "checkmark.circle.fill" : "plus.circle")
                            CachedArtworkView(hash: item.artworkHash, size: 32, cornerRadius: 0, isRawFrameContent: true)
                                .frame(width: 32, height: 32).clipped()
                            VStack(alignment: .leading) {
                                Text(item.title)
                                Text(item.artist).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!chosen && items.count == capacity)
                }
                List(items) { item in
                    HStack {
                        Text(item.title).lineLimit(1)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") { items.removeAll { $0.id == item.id } }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }.frame(width: 220)
            }
            HStack {
                Button("Previous") { page -= 1 }.disabled(page == 0)
                Button("Next") { page += 1 }.disabled(!hasNext)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Selection") { confirm(items); dismiss() }
                    .disabled(items.count != capacity).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 640, height: 490)
        .onAppear { items = initial }
        .onChange(of: query) { _, _ in page = 0 }
        .task(id: Request(text: query, page: page)) {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let offset = page * size
            let results: [ArchiveEditionItem]
            if let albums {
                results = await Self.search(albums, text: text, offset: offset, limit: size + 1)
            } else {
                let cards = await AlbumGridViewModel().fetchPage(
                    appState: state, query: AlbumGridQueryState(searchQuery: text), offset: offset, limit: size + 1
                )
                results = cards.map(\.editionItem)
            }
            guard !Task.isCancelled else { return }
            hasNext = results.count > size
            matches = Array(results.prefix(size))
        }
    }

    nonisolated private static func search(_ albums: [AlbumSummaryCardModel], text: String,
                                           offset: Int, limit: Int) async -> [ArchiveEditionItem] {
        if text.isEmpty { return albums.dropFirst(offset).prefix(limit).map(\.editionItem) }
        var results: [ArchiveEditionItem] = []
        var skip = offset
        for album in albums {
            if Task.isCancelled { break }
            guard album.album.localizedCaseInsensitiveContains(text) || album.displayArtist.localizedCaseInsensitiveContains(text)
            else { continue }
            if skip > 0 { skip -= 1; continue }
            results.append(album.editionItem)
            if results.count == limit { break }
        }
        return results
    }
}

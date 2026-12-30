import SwiftUI
import UIKit
import SonoKeepCore

struct MobileArchiveEditionSheet: View {
    let albums: [GroupedAlbum]
    let store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mobileStudio) private var studio
    @State private var options = ArchiveEditionOptions(gridSize: 3)
    @State private var order: ArchiveEditionOrdering
    @State private var selection: [String]
    @State private var hues = [String: Double]()
    @State private var indexed: Set<String> = []
    @State private var proof: EditionProof?
    @State private var failed = false
    @State private var share: EditionFile?
    @State private var exporting: Task<Void, Never>?
    @State private var error = false
    @State private var renderer = MobileEditionRenderer()

    init(albums: [GroupedAlbum], store: MobileLibraryStore, initialSelection: [String]? = nil) {
        self.albums = albums
        self.store = store
        var seen = Set<String>()
        let initial = initialSelection ?? albums.prefix(9).map(\.id)
        _selection = State(initialValue: Array(initial.filter { seen.insert($0).inserted }.prefix(9)))
        _order = State(initialValue: initialSelection == nil ? .library : .manual)
    }

    private var selectedAlbums: [GroupedAlbum] { selection.compactMap { store.album(by: $0) } }
    private var treatment: StudioLinerTreatment { studio.value.look.linerTreatment }
    private var locked: Bool { treatment.isStudioPass && !studio.owned }
    private var ready: Bool { order != .hue || indexed == Set(selection) }

    private func libraryOrder(_ ids: [String]) -> [String] {
        let chosen = Set(ids)
        return albums.compactMap { chosen.contains($0.id) ? $0.id : nil }
    }

    private var ordering: Binding<ArchiveEditionOrdering> {
        Binding(get: { order }, set: { new in
            if new == .library { selection = libraryOrder(selection) }
            else if new == .manual { selection = composition.items.map(\.id) }
            order = new
        })
    }

    private var composition: EditionComposition {
        var printOptions = options
        printOptions.treatment = treatment
        let selected = selectedAlbums
        let items = selected.map { album in
            ArchiveEditionItem(albumID: album.id, title: album.title, artist: album.albumArtist,
                               year: album.year, artworkHash: album.artworkHash, hueSortKey: hues[album.id])
        }
        return EditionComposition(options: printOptions, items: ArchiveEditionRenderer.orderedItems(items, by: order))
    }

    var body: some View {
        let request = composition
        NavigationStack {
            MobileList {
                Section {
                    preview(request)
                    controls
                }
                Section {
                    NavigationLink {
                        EditionAlbumPicker(albums: albums, store: store, selection: $selection,
                                           limit: options.requiredAlbumCount)
                            .onDisappear {
                                if order == .library { selection = libraryOrder(selection) }
                            }
                    } label: {
                        LabeledContent("Choose Albums", value: "\(request.items.count) / \(options.requiredAlbumCount)")
                            .frame(minHeight: 44)
                    }
                    Picker("Order", selection: ordering) {
                        ForEach(ArchiveEditionOrdering.allCases, id: \.self) { Text(LocalizedStringKey($0.displayName)).tag($0) }
                    }
                    if !ready { ProgressView("Reading local artwork…") }
                    if albums.count < options.requiredAlbumCount {
                        Text("An edition of this size needs \(options.requiredAlbumCount) albums. There are \(albums.count) here.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if request.items.count < options.requiredAlbumCount {
                        Text("Choose \(options.requiredAlbumCount - request.items.count) more albums to complete this edition.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button {
                        export(request)
                    } label: {
                        if exporting != nil {
                            ProgressView("Preparing PNG…")
                        } else {
                            Label(locked ? LocalizedStringKey("Export in Standard") : LocalizedStringKey("Share PNG"),
                                  systemImage: "square.and.arrow.up")
                                .frame(minHeight: 44)
                        }
                    }
                    .disabled(!ready || request.items.count != options.requiredAlbumCount || exporting != nil)
                    if locked {
                        Text("This finish is a Studio Pass preview. Standard includes full resolution and no watermark.")
                            .font(.footnote)
                    }
                } footer: {
                    Text("Visible artwork may include artist names even when captions are hidden.")
                }
                Section("Print order") {
                    ForEach(request.items) { item in
                        printRow(item, in: request.items)
                    }
                    .onMove { offsets, destination in
                        var ids = request.items.map(\.id)
                        ids.move(fromOffsets: offsets, toOffset: destination)
                        order = .manual
                        selection = ids
                    }
                }
            }
            // A change now would throw away the picture that is being prepared, without a word.
            .disabled(exporting != nil)
            .mobileGroupedListSurface()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Archive Edition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { EditButton() }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if studio.preview != nil { MobilePreviewBar() }
            }
            .onChange(of: options.gridSize) { _, _ in
                selection = Array(selection.prefix(options.requiredAlbumCount))
            }
            .task(id: order == .hue ? Set(selection) : []) {
                guard order == .hue, !ready else { return }
                let ids = Set(selection)
                let signatures = await MobileArchiveIndex.signatures(for: selectedAlbums, database: store.database,
                                                                      cache: store.artworkCache)
                guard !Task.isCancelled else { return }
                hues = signatures.compactMapValues { signature -> Double? in
                    switch signature.classification {
                    case .chromatic: signature.dominantOKLCH.h
                    case .monochrome: 360
                    case .missingArtwork: nil
                    }
                }
                indexed = ids
            }
            .task(id: ready ? request : nil) {
                guard ready, proof?.request != request else { return }
                failed = false
                do {
                    try await Task.sleep(for: .milliseconds(180))
                    let image = try await renderer.preview(request, albums: selectedAlbums, cache: store.artworkCache)
                    try Task.checkCancellation()
                    proof = EditionProof(request: request, image: image)
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
            .sheet(item: $share) { file in EditionShareSheet(file: file) }
            .alert("Couldn’t prepare this edition", isPresented: $error) {
                Button("OK", role: .cancel) {}
            } message: { Text("Check available storage and try again.") }
        }
        .onDisappear { exporting?.cancel() }
        .mobilePresentationSizingPage()
    }

    @ViewBuilder private var controls: some View {
        Picker("Grid", selection: $options.gridSize) {
            ForEach(ArchiveEditionOptions.validGridSizes, id: \.self) { n in
                Text("\(n) × \(n)").tag(n)
            }
        }
        .pickerStyle(.segmented).frame(minHeight: 44)
        Picker("Format", selection: $options.format) {
            ForEach(ArchiveEditionFormat.allCases, id: \.self) { Text(LocalizedStringKey($0.displayName)).tag($0) }
        }
        TextField("Optional title", text: Binding(
            get: { options.title ?? "" }, set: { options.title = String($0.prefix(42)) }
        ))
        .frame(minHeight: 44)
        if options.format == .portrait { Toggle("Show Index", isOn: $options.showIndex) }
        Toggle("Show Artist Names", isOn: $options.showArtistNames)
        Picker("Print Finish", selection: studio.listeningChoice(\.linerTreatment)) {
            ForEach(StudioLinerTreatment.allCases) { finish in
                mobileChoiceLabel(finish.displayName, paid: finish.isStudioPass, owned: studio.owned).tag(finish)
            }
        }
    }

    private func preview(_ request: EditionComposition) -> some View {
        let geometry = ArchiveEditionGeometry(gridSize: options.gridSize, format: options.format)
        return Color.clear
            .aspectRatio(CGFloat(geometry.width) / CGFloat(geometry.height), contentMode: .fit)
            .overlay {
                if let proof, proof.request == request, ready {
                    Image(uiImage: proof.image).resizable().scaledToFit()
                        .accessibilityLabel("\(treatment.displayName) print preview, \(request.items.count) albums")
                } else if failed {
                    Text("Preview unavailable").font(.footnote)
                } else {
                    ProgressView("Composing…")
                }
            }
            .frame(maxHeight: 420).frame(maxWidth: .infinity)
    }

    private func printRow(_ item: ArchiveEditionItem, in items: [ArchiveEditionItem]) -> some View {
        let index = items.firstIndex(where: { $0.id == item.id }) ?? 0
        return HStack(spacing: 12) {
            Text(String(format: "%02d", index + 1)).font(.caption.monospaced())
            VStack(alignment: .leading) {
                Text(item.title).font(.body.weight(.medium))
                Text(item.artist).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                selection.removeAll { $0 == item.id }
            } label: {
                Image(systemName: "minus.circle").frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove \(item.title)")
        }
    }

    private func export(_ request: EditionComposition) {
        guard exporting == nil else { return }
        let owned = studio.owned
        let chosen = selectedAlbums
        exporting = Task {
            defer { exporting = nil }
            do {
                let file = try await renderer.export(request, albums: chosen, cache: store.artworkCache, owned: owned)
                try Task.checkCancellation()
                guard request == composition, !owned || studio.owned else { return }
                share = file
            } catch {
                if !Task.isCancelled { self.error = true }
            }
        }
    }
}

private struct EditionAlbumPicker: View {
    let albums: [GroupedAlbum]
    let store: MobileLibraryStore
    @Binding var selection: [String]
    let limit: Int
    @State private var query = ""
    @State private var matches: [GroupedAlbum] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MobileList {
            Button("Clear Selection") { selection = [] }.disabled(selection.isEmpty)
            ForEach(query.isEmpty ? albums : matches) { album in
                let chosen = selection.contains(album.id)
                Button {
                    if chosen { selection.removeAll { $0 == album.id } }
                    else if selection.count < limit { selection.append(album.id) }
                } label: {
                    HStack(spacing: 12) {
                        MobileArtworkImage(artworkHash: album.artworkHash, trackFilePath: album.artworkFallbackFilePath,
                                           size: 48, cornerRadius: 0, cache: store.artworkCache, showsBorder: false)
                            .frame(width: 48, height: 48).clipped()
                        VStack(alignment: .leading) {
                            Text(album.title.shownName).fontWeight(.medium)
                            Text(album.albumArtist.shownName).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if chosen { Image(systemName: "checkmark") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .disabled(!chosen && selection.count >= limit)
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle("\(selection.count) of \(limit) Albums")
        .toolbar { Button("Done") { dismiss() } }
        .searchable(text: $query, prompt: "Album or artist")
        .task(id: query) {
            guard !query.isEmpty else { matches = []; return }
            let found = await Self.filter(albums, query: query)
            if !Task.isCancelled { matches = found }
        }
    }

    private nonisolated static func filter(_ albums: [GroupedAlbum], query: String) async -> [GroupedAlbum] {
        albums.filter { $0.title.localizedStandardContains(query) || $0.albumArtist.localizedStandardContains(query) }
    }
}

private struct EditionComposition: Equatable, Sendable {
    var options: ArchiveEditionOptions
    var items: [ArchiveEditionItem]
}

private struct EditionProof {
    let request: EditionComposition
    let image: UIImage
}

/// The renderer requests bytes synchronously. Stage one local original at a time,
/// never retain the full set in memory, and remove the private staging directory on every exit.
private actor MobileEditionRenderer {
    private enum Failure: Error { case rendering }

    private func render<T>(_ request: EditionComposition, albums: [GroupedAlbum], cache: MobileArtworkCache,
                           draw: ([ArchiveEditionItem], [String: URL]) throws -> T) async throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var items = request.items
        var sources: [String: URL] = [:]
        for index in items.indices {
            try Task.checkCancellation()
            let key = String(index)
            items[index].artworkHash = key
            guard let album = albums.first(where: { $0.id == items[index].id }) else { continue }
            if let hash = album.artworkHash, !hash.isEmpty {
                let cached = cache.originalDiskURL(forHash: hash)
                if FileManager.default.fileExists(atPath: cached.path) {
                    sources[key] = cached
                    continue
                }
            }
            let path = album.tracks.first(where: { $0.artworkHash == album.artworkHash })?.artworkFallbackFilePath
                ?? album.artworkFallbackFilePath
            if let bytes = await cache.loadOriginalData(artworkHash: album.artworkHash, trackFilePath: path) {
                try Task.checkCancellation()
                let url = directory.appendingPathComponent(key)
                try bytes.write(to: url)
                sources[key] = url
            }
        }
        try Task.checkCancellation()
        return try draw(items, sources)
    }

    private func provider(_ sources: [String: URL]) -> ArchiveEditionRenderer.ArtworkDataProvider {
        { key, _ in
            guard let url = sources[key] else { return nil }
            return try? Data(contentsOf: url, options: .mappedIfSafe)
        }
    }

    func preview(_ request: EditionComposition, albums: [GroupedAlbum], cache: MobileArtworkCache) async throws -> UIImage {
        try await render(request, albums: albums, cache: cache) { items, sources in
            // A proof may show any finish. Only the export method can create a shareable file.
            guard let image = try ArchiveEditionRenderer.renderCGImage(items: items, options: request.options,
                hasStudioPass: true, artworkProvider: provider(sources)) else { throw Failure.rendering }
            let width = 960
            let height = width * image.height / image.width
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Failure.rendering }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let preview = context.makeImage() else { throw Failure.rendering }
            return UIImage(cgImage: preview)
        }
    }

    func export(_ request: EditionComposition, albums: [GroupedAlbum], cache: MobileArtworkCache,
                owned: Bool) async throws -> EditionFile {
        let data = try await render(request, albums: albums, cache: cache) { items, sources in
            try ArchiveEditionRenderer.renderPNGData(items: items, options: request.options.resolved(hasStudioPass: owned),
                hasStudioPass: owned, artworkProvider: provider(sources))
        }
        guard let data else { throw Failure.rendering }
        try Task.checkCancellation()
        return try EditionFile(data)
    }
}

private final class EditionFile: Identifiable, Sendable {
    let url: URL

    init(_ data: Data) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent("Archive Edition.png")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do { try data.write(to: url, options: .atomic) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
    }

    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

private struct EditionShareSheet: UIViewControllerRepresentable {
    let file: EditionFile
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { [file, dismiss] _, _, _, _ in
            Task { @MainActor in
                withExtendedLifetime(file) { dismiss() }
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

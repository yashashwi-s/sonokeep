import SwiftUI
import SonoKeepCore

/// The cache owns local file access and downsampling. Keep only one extraction in flight
/// and commit small batches so a cancelled scan can resume from the persistent index.
enum MobileArchiveIndex {
    /// Small rack windows and edition selections use the same persistent signature index as the wall.
    /// Keep path-only covers transient and leave failed reads eligible for a later retry.
    static func signatures(for albums: [GroupedAlbum], database: LibraryDatabase,
                           cache: MobileArtworkCache) async -> [String: ArtworkArchiveSignature] {
        let hashes = Set(albums.compactMap(\.artworkHash).filter { !$0.isEmpty })
        var known = (try? await database.fetchArtworkArchiveSignatures(hashes: Array(hashes))) ?? [:]
        var result: [String: ArtworkArchiveSignature] = [:]
        var batch: [ArtworkArchiveSignature] = []
        for album in albums {
            guard !Task.isCancelled else { return [:] }
            let hash = album.artworkHash ?? ""
            if let found = known[hash] {
                result[album.id] = found
            } else if let image = await cache.loadImage(artworkHash: album.artworkHash,
                trackFilePath: album.tracks.first?.filePath, maxPixelSize: 48)?.cgImage {
                let entry = ArtworkArchiveExtractor.extract(from: image, artworkHash: hash)
                result[album.id] = entry
                if !hash.isEmpty {
                    known[hash] = entry
                    batch.append(entry)
                }
            }
        }
        if !batch.isEmpty { try? await database.upsertArtworkArchiveSignatures(batch) }
        return result
    }

    struct Wall {
        var sleeves: [GroupedAlbum] = []
        var missing: [GroupedAlbum] = []
        var pending: [GroupedAlbum] = []
    }

    static func scan(_ albums: [GroupedAlbum], database: LibraryDatabase, cache: MobileArtworkCache,
                     publish: @MainActor (Wall, Bool) -> Void) async {
        let hashes = Set(albums.compactMap(\.artworkHash).filter { !$0.isEmpty })
        var signatures = (try? await database.fetchArtworkArchiveSignatures(hashes: Array(hashes))) ?? [:]
        // Path-only covers are session-local. They have no content hash to invalidate on edits.
        func key(_ album: GroupedAlbum) -> String {
            if let hash = album.artworkHash, !hash.isEmpty { return hash }
            return "album:" + album.id
        }
        func snapshot() -> Wall {
            var wall = Wall()
            var ordered: [(ArtworkArchiveSorter.SortKey, GroupedAlbum)] = []
            for album in albums {
                guard let signature = signatures[key(album)] else {
                    wall.pending.append(album)
                    continue
                }
                let sort = ArtworkArchiveSorter.sortKey(for: signature, albumTitle: album.title, albumID: album.id)
                ordered.append((sort, album))
            }
            for (_, album) in ordered.sorted(by: { $0.0 < $1.0 }) {
                if signatures[key(album)]?.classification == .missingArtwork { wall.missing.append(album) }
                else { wall.sleeves.append(album) }
            }
            return wall
        }
        let initial = snapshot()
        await publish(initial, !initial.pending.isEmpty)
        guard !initial.pending.isEmpty else { return }
        var batch: [ArtworkArchiveSignature] = []
        var nextUpdate = 32
        for (index, album) in initial.pending.enumerated() {
            guard !Task.isCancelled else { return }
            let hash = key(album)
            if signatures[hash] == nil {
                if let image = await cache.loadImage(artworkHash: album.artworkHash,
                    trackFilePath: album.tracks.first?.filePath, maxPixelSize: 48)?.cgImage {
                    let entry = ArtworkArchiveExtractor.extract(from: image, artworkHash: hash)
                    signatures[hash] = entry
                    if hashes.contains(hash) { batch.append(entry) }
                } else {
                    // Retry unavailable files after a later import or local sync.
                    signatures[hash] = .missingArtwork(artworkHash: hash)
                }
            }
            let finished = index + 1 == initial.pending.count
            if batch.count >= 32 || finished {
                try? await database.upsertArtworkArchiveSignatures(batch)
                batch.removeAll(keepingCapacity: true)
            }
            if finished || index + 1 == nextUpdate {
                await publish(snapshot(), !finished)
                nextUpdate *= 2
            }
        }
    }
}

struct MobileChromaticArchive: View {
    let albums: [GroupedAlbum]
    let store: MobileLibraryStore
    let revision: Int
    @Environment(\.displayScale) private var scale
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileThemePalette) private var palette
    @State private var wall = MobileArchiveIndex.Wall()
    @State private var update: MobileArchiveIndex.Wall?
    @State private var lastRevision: Int?
    @State private var busy = false
    @State private var browsing = false
    @State private var showEdition = false
    @State private var gallery = false
    @State private var compact = false
    @State private var selection: String?
    @State private var destination: String?
    @State private var reverse: GroupedAlbum?
    @FocusState private var focused: String?

    private var wide: Bool { sizeClass == .regular }
    private var margin: CGFloat { wide ? 20 : 12 }
    private var gap: CGFloat { gallery ? (wide ? 8 : 5) : 0 }

    var body: some View {
        GeometryReader { geometry in
            let columns = columns(for: geometry.size.width - margin * 2)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    wallSection(wall.sleeves, columns: columns)
                    if !wall.pending.isEmpty {
                        Text("Indexing artwork").font(.caption).padding(.vertical, 10)
                        wallSection(wall.pending, columns: columns)
                    }
                    if !wall.missing.isEmpty {
                        Text("Missing artwork").font(.headline).padding(.vertical, 12)
                        wallSection(wall.missing, columns: columns)
                    }
                }
                .padding(.horizontal, margin)
                .padding(.vertical, 6)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in browsing = true })
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let selection, let album = store.album(by: selection) {
                    rail(album, stacked: type.isAccessibilitySize || geometry.size.width < 360)
                }
            }
            .overlay {
                if albums.isEmpty { ContentUnavailableView("No Albums", systemImage: "square.stack") }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Archive Edition", systemImage: "square.and.arrow.up") { showEdition = true }
                    Picker("Spacing", selection: $gallery) {
                        Text("Contact Sheet").tag(false)
                        Text("Gallery").tag(true)
                    }
                    Toggle("Small Sleeves", isOn: $compact)
                    if let update {
                        Button("Refresh Colours", systemImage: "arrow.clockwise") {
                            wall = update
                            self.update = nil
                        }
                    }
                } label: {
                    Label("Chromatic Archive", systemImage: update == nil ? "square.grid.4x3.fill" : "arrow.clockwise")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityValue(busy ? Text("Indexing artwork") : Text(""))
            }
        }
        .task(id: revision) {
            if lastRevision != revision {
                browsing = false
                update = nil
                lastRevision = revision
                if !albums.contains(where: { $0.id == selection }) { selection = nil }
            } else if !busy {
                return
            }
            busy = true
            await MobileArchiveIndex.scan(albums, database: store.database, cache: store.artworkCache) { next, scanning in
                guard !Task.isCancelled else { return }
                busy = scanning
                if browsing { update = next } else { wall = next }
            }
        }
        .onChange(of: focused) { _, id in
            if let id { browsing = true; selection = id }
        }
        .navigationDestination(item: $destination) { AlbumDetailView(albumID: $0, store: store) }
        .sheet(isPresented: $showEdition) {
            MobileArchiveEditionSheet(albums: wall.sleeves + wall.pending + wall.missing, store: store)
                .mobileSheetTheme()
        }
        .sheet(item: $reverse) { MobileReverseSleeveView(album: $0, store: store) }
    }

    private func columns(for width: CGFloat) -> [GridItem] {
        let target: CGFloat = compact ? (wide ? 64 : 52) : (wide ? 96 : 76)
        let minimum: CGFloat = wide ? 64 : 52
        let ideal = ((width + gap) / (target + gap)).rounded()
        let count = max(1, Int(min(ideal, floor((width + gap) / (minimum + gap)))))
        let pixels = max(1, Int(((width - CGFloat(count - 1) * gap) * scale).rounded()))
        return (0..<count).map { index in
            let cell = pixels / count + (index < pixels % count ? 1 : 0)
            return GridItem(.fixed(CGFloat(cell) / scale), spacing: gap)
        }
    }

    private func wallSection(_ items: [GroupedAlbum], columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: gap) {
            ForEach(items) { album in
                wallCell(album)
            }
        }
    }

    private func wallCell(_ album: GroupedAlbum) -> some View {
        let selected = selection == album.id
        let thumbSize: CGFloat = wide ? 112 : 88
        let hairline: CGFloat = 1 / max(1, scale)
        let liftY: CGFloat = (selected && !reduceMotion) ? -3 : 0
        return Button {
            if selected {
                destination = album.id
            } else {
                selection = album.id
                browsing = true
            }
        } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { thumbnail(album, size: thumbSize) }
                .clipped()
                .overlay {
                    if selected {
                        Rectangle()
                            .strokeBorder(Color.white, lineWidth: 2)
                            .overlay(Rectangle().strokeBorder(Color.black, lineWidth: hairline))
                    }
                }
                .offset(y: liftY)
                .animation(reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.16), value: selected)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused, equals: album.id)
        .zIndex(selected ? 1 : 0)
        .accessibilityLabel(Text("\(album.title), \(album.albumArtist)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "Play") { store.playAlbum(album) }
        .accessibilityAction(named: "Add to Queue") { store.addToQueue(album.tracks) }
        .accessibilityAction(named: "Open Album") { destination = album.id }
        .accessibilityAction(named: "Reverse Sleeve") { reverse = album }
    }

    private func thumbnail(_ album: GroupedAlbum, size: CGFloat) -> some View {
        MobileArtworkImage(artworkHash: album.artworkHash, trackFilePath: album.tracks.first?.filePath,
                           size: size, cornerRadius: 0, cache: store.artworkCache, showsBorder: false)
            .accessibilityHidden(true)
    }

    private func rail(_ album: GroupedAlbum, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 4))
        let summary = MobileLibraryFormatting.formatSummary(for: album)
        let details = [album.year.map(String.init), summary]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return layout {
            HStack(spacing: 8) {
                thumbnail(album, size: 48).frame(width: 48, height: 48).clipped()
                VStack(alignment: .leading, spacing: 1) {
                    Text(album.title).font(.subheadline.bold())
                    Text(album.albumArtist).font(.caption)
                    Text(details).font(.caption2.monospacedDigit()).accessibilityLabel(Text(details))
                }
                .lineLimit(type.isAccessibilitySize ? 2 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 0) {
                railButton("Play", "play.fill") { store.playAlbum(album) }
                railButton("Add to Queue", "text.append") { store.addToQueue(album.tracks) }
                railButton("Open Album", "square.stack") { destination = album.id }
                railButton("Reverse Sleeve", "arrow.triangle.2.circlepath") { reverse = album }
            }
        }
        .padding(.horizontal, margin)
        .padding(.vertical, 4)
        .frame(minHeight: wide ? 64 : 72)
        .background(palette.canvasBackground)
        .overlay(alignment: .top) { Rectangle().fill(palette.separator).frame(height: 1 / scale) }
    }

    private func railButton(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(title))
    }
}

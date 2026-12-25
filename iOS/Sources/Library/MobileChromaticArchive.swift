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
                trackFilePath: album.artworkFallbackFilePath, maxPixelSize: 48)?.cgImage {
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
                     progress: @MainActor (_ done: Int, _ total: Int) -> Void = { _, _ in },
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

        struct PendingTarget: Sendable {
            let hash: String
            let artworkHash: String?
            let filePath: String?
            let persistable: Bool
        }

        var seenKeys = Set<String>()
        var targets: [PendingTarget] = []
        targets.reserveCapacity(initial.pending.count)
        for album in initial.pending {
            let h = key(album)
            if signatures[h] == nil && seenKeys.insert(h).inserted {
                targets.append(PendingTarget(
                    hash: h,
                    artworkHash: album.artworkHash,
                    filePath: album.artworkFallbackFilePath,
                    persistable: hashes.contains(h)
                ))
            }
        }
        guard !targets.isEmpty else {
            await publish(snapshot(), false)
            return
        }

        await progress(0, targets.count)
        var batch: [ArtworkArchiveSignature] = []
        var completed = 0
        var nextUpdate = 32
        let maxConcurrent = 4

        await withTaskGroup(of: (String, ArtworkArchiveSignature, Bool)?.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < targets.count, !Task.isCancelled else { return }
                let target = targets[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    if let image = await cache.loadImage(
                        artworkHash: target.artworkHash,
                        trackFilePath: target.filePath,
                        maxPixelSize: 48
                    )?.cgImage {
                        let entry = ArtworkArchiveExtractor.extract(from: image, artworkHash: target.hash)
                        return (target.hash, entry, target.persistable)
                    } else {
                        return (target.hash, .missingArtwork(artworkHash: target.hash), false)
                    }
                }
            }

            for _ in 0..<min(maxConcurrent, targets.count) {
                enqueueNext()
            }

            while let outcome = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                if let (hash, entry, persistable) = outcome {
                    signatures[hash] = entry
                    if persistable {
                        batch.append(entry)
                    }
                }
                completed += 1
                enqueueNext()

                let finished = completed == targets.count
                if finished || completed.isMultiple(of: 4) { await progress(completed, targets.count) }
                if batch.count >= 32 || (finished && !batch.isEmpty) {
                    try? await database.upsertArtworkArchiveSignatures(batch)
                    batch.removeAll(keepingCapacity: true)
                }
                if finished || completed == nextUpdate {
                    await publish(snapshot(), !finished)
                    nextUpdate *= 2
                }
            }
        }
    }
}

/// How many covers have been read. An object of its own, so that counting does not draw the whole wall again.
@MainActor
final class MobileArchiveProgress: ObservableObject {
    @Published private(set) var done = 0
    @Published private(set) var total = 0

    func show(_ done: Int, of total: Int) {
        self.done = done
        self.total = total
    }
}

private struct MobileArchiveProgressBar: View {
    @ObservedObject var progress: MobileArchiveProgress
    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Indexing artwork")
                Spacer(minLength: 4)
                Text("\(progress.done) of \(progress.total)")
                    .monospacedDigit()
            }
            .font(.subheadline)
            .foregroundStyle(palette.primaryInk)
            ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
        }
        .padding(.vertical, 8)
    }
}

struct MobileChromaticArchive: View {
    let albums: [GroupedAlbum]
    let store: MobileLibraryStore
    let revision: Int
    let emptyView: MobileAlbumsEmptyView
    @Environment(\.displayScale) private var scale
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileThemePalette) private var palette
    @State private var wall = MobileArchiveIndex.Wall()
    @State private var update: MobileArchiveIndex.Wall?
    @State private var lastRevision: Int?
    @State private var busy = false
    @State private var progress = MobileArchiveProgress()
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
                LazyVGrid(columns: columns, spacing: gap) {
                    Section {
                        ForEach(wall.sleeves) { album in
                            wallCell(album)
                        }
                    }
                    if !wall.pending.isEmpty {
                        Section {
                            ForEach(wall.pending) { album in
                                wallCell(album)
                            }
                        } header: {
                            Text("Indexing artwork")
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 10)
                        }
                    }
                    if !wall.missing.isEmpty {
                        Section {
                            ForEach(wall.missing) { album in
                                wallCell(album)
                            }
                        } header: {
                            Text("Missing artwork")
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 12)
                        }
                    }
                }
                .padding(.horizontal, margin)
                .padding(.vertical, 6)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in browsing = true })
            .safeAreaInset(edge: .top, spacing: 0) {
                if busy {
                    MobileLateView {
                        MobileArchiveProgressBar(progress: progress)
                            .padding(.horizontal, margin)
                            .background(.bar)
                    }
                } else if let pending = update {
                    HStack(spacing: 10) {
                        Image(systemName: "swatchpalette")
                            .foregroundStyle(palette.accentColor)
                            .accessibilityHidden(true)
                        Text("Updated colour sort ready")
                            .font(.subheadline)
                            .foregroundStyle(palette.primaryInk)
                        Spacer(minLength: 4)
                        Button {
                            wall = pending
                            update = nil
                            browsing = false
                        } label: {
                            Text("Refresh Colours")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.accentColor)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, margin)
                    .background(.bar)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(palette.separator).frame(height: 1 / max(1, scale))
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let selection, let album = store.album(by: selection) {
                    rail(album, stacked: type.isAccessibilitySize || geometry.size.width < 430)
                }
            }
            .overlay {
                if albums.isEmpty { emptyView }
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
                            browsing = false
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
            await MobileArchiveIndex.scan(albums, database: store.database, cache: store.artworkCache,
                                          progress: { progress.show($0, of: $1) }) { next, scanning in
                guard !Task.isCancelled else { return }
                busy = scanning
                // Before the first result there is nothing on the wall that a new order could disturb.
                let isBlank = wall.sleeves.isEmpty && wall.pending.isEmpty && wall.missing.isEmpty
                if browsing && !isBlank { update = next } else { wall = next }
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
        .sheet(item: $reverse) {
            MobileReverseSleeveView(album: $0, store: store)
                .mobileSheetTheme()
        }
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

    private static func trackListFingerprint(for album: GroupedAlbum) -> Int {
        var hasher = Hasher()
        hasher.combine(album.tracks.count)
        for track in album.tracks {
            hasher.combine(track.id)
        }
        return hasher.finalize()
    }

    private func wallCell(_ album: GroupedAlbum) -> some View {
        let selected = selection == album.id
        let thumbSize: CGFloat = wide ? 112 : 88
        let hairline: CGFloat = 1 / max(1, scale)
        return ChromaticWallCell(
            albumID: album.id,
            title: album.title.shownName,
            albumArtist: album.albumArtist.shownName,
            artworkHash: album.artworkHash,
            firstTrackPath: album.artworkFallbackFilePath,
            trackListFingerprint: Self.trackListFingerprint(for: album),
            selected: selected,
            thumbSize: thumbSize,
            hairline: hairline,
            reduceMotion: reduceMotion,
            cache: store.artworkCache,
            onTap: {
                if selected {
                    destination = album.id
                } else {
                    selection = album.id
                    browsing = true
                }
            },
            onPlay: { store.playAlbum(album) },
            onAddToQueue: { store.addToQueue(album.tracks) },
            onOpenAlbum: { destination = album.id },
            onReverseSleeve: { reverse = album }
        )
        .equatable()
        .focused($focused, equals: album.id)
        .zIndex(selected ? 1 : 0)
    }

    private func thumbnail(_ album: GroupedAlbum, size: CGFloat) -> some View {
        MobileArtworkImage(artworkHash: album.artworkHash, trackFilePath: album.artworkFallbackFilePath,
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
                    Text(album.title.shownName).font(.subheadline.bold())
                    Text(album.albumArtist.shownName).font(.caption)
                    Text(details).font(.caption2.monospacedDigit()).accessibilityLabel(Text(details))
                }
                .lineLimit(type.isAccessibilitySize ? 2 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 0) {
                railButton("Play", "play.fill") { store.playAlbum(album) }
                railButton("Add to Queue", "text.append") {
                    store.addToQueue(album.tracks)
                    MobileHaptics.queueAdded(reduceMotion: reduceMotion)
                }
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

private struct ChromaticWallCell: View, Equatable {
    let albumID: String
    let title: String
    let albumArtist: String
    let artworkHash: String?
    let firstTrackPath: String?
    let trackListFingerprint: Int
    let selected: Bool
    let thumbSize: CGFloat
    let hairline: CGFloat
    let reduceMotion: Bool
    let cache: MobileArtworkCache
    let onTap: () -> Void
    let onPlay: () -> Void
    let onAddToQueue: () -> Void
    let onOpenAlbum: () -> Void
    let onReverseSleeve: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.albumID == rhs.albumID
            && lhs.title == rhs.title
            && lhs.albumArtist == rhs.albumArtist
            && lhs.artworkHash == rhs.artworkHash
            && lhs.firstTrackPath == rhs.firstTrackPath
            && lhs.trackListFingerprint == rhs.trackListFingerprint
            && lhs.selected == rhs.selected
            && lhs.thumbSize == rhs.thumbSize
            && lhs.hairline == rhs.hairline
            && lhs.reduceMotion == rhs.reduceMotion
    }

    var body: some View {
        let liftY: CGFloat = (selected && !reduceMotion) ? -3 : 0
        Button(action: onTap) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    MobileArtworkImage(
                        artworkHash: artworkHash,
                        trackFilePath: firstTrackPath,
                        size: thumbSize,
                        cornerRadius: 0,
                        cache: cache,
                        showsBorder: false
                    )
                    .accessibilityHidden(true)
                }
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
        .accessibilityLabel(Text("\(title), \(albumArtist)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "Play", onPlay)
        .accessibilityAction(named: "Add to Queue", onAddToQueue)
        .accessibilityAction(named: "Open Album", onOpenAlbum)
        .accessibilityAction(named: "Reverse Sleeve", onReverseSleeve)
    }
}

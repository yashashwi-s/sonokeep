import ImageIO
import SwiftUI
import SonoKeepCore

struct RecordRackSnapshot {
    var items: [RecordRackItem] = []
    var rows: [RecordRackShelfRow] = []
    var indices: [String: Int] = [:]
    var anchors: [AlphabetIndexAnchor] = []

    func row(for index: Int) -> Int? {
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rows[mid].itemRange.upperBound <= index { lo = mid + 1 } else { hi = mid }
        }
        return lo < rows.count ? lo : nil
    }

    func move(from id: String?, direction: AlbumGridNavigator.Direction) -> String? {
        guard let id, let i = indices[id], let r = row(for: i) else { return items.first?.id }
        switch direction {
        case .home: return items.first?.id
        case .end: return items.last?.id
        case .left: return items[max(0, i - 1)].id
        case .right: return items[min(items.count - 1, i + 1)].id
        case .up, .down:
            let target = r + (direction == .up ? -1 : 1)
            guard rows.indices.contains(target) else { return id }
            let range = rows[target].itemRange
            let offset = i - rows[r].itemRange.lowerBound
            return items[min(range.upperBound - 1, range.lowerBound + offset)].id
        }
    }

    nonisolated static func make(albums: [AlbumSummaryCardModel], width: CGFloat,
                                 sort: AlbumGridSortOption, alphabet: Bool) async -> Self {
        var result = Self()
        result.items.reserveCapacity(albums.count)
        for album in albums {
            if Task.isCancelled { return Self() }
            result.indices[album.id] = result.items.count
            result.items.append(RecordRackItem(
                id: album.id, title: album.album, artist: album.displayArtist, year: album.year,
                trackCount: album.trackCount, discCount: album.discCount, artworkHash: album.artworkHash,
                isLossless: album.isLossless, isHiRes: album.isHiRes, representativeTrackID: album.representativeTrackID
            ))
        }
        result.rows = RecordRackLayout.partitionShelves(items: result.items, availableWidth: width, surface: .mac)
        if alphabet { result.anchors = AlbumGridView.computeAlbumAlphabetAnchors(albums: albums, sortOption: sort) }
        return result
    }
}

/// Share serial, local signature extraction between visible shelves and print selection.
actor ArchiveSignatureReader {
    static let shared = ArchiveSignatureReader()

    func load(_ hashes: [String], database: LibraryDatabase, cache: ArtworkImageCache) async -> [String: ArtworkArchiveSignature] {
        let unique = Array(Set(hashes.filter { !$0.isEmpty }))
        guard !unique.isEmpty else { return [:] }
        var result = (try? await database.fetchArtworkArchiveSignatures(hashes: unique)) ?? [:]
        var additions: [ArtworkArchiveSignature] = []
        for hash in unique where result[hash] == nil {
            guard !Task.isCancelled else { return [:] }
            var data = await cache.cachedRawData(hash: hash)
            if data == nil { data = try? await database.fetchArtwork(hash: hash)?.data }
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            let settings: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 48
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary) else { continue }
            let signature = ArtworkArchiveExtractor.extract(from: image, artworkHash: hash)
            result[hash] = signature
            additions.append(signature)
        }
        if !additions.isEmpty, !Task.isCancelled { try? await database.upsertArtworkArchiveSignatures(additions) }
        return result
    }
}

struct RecordRackView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @ObservedObject var model: AlbumGridViewModel
    @Binding var rack: RecordRackSnapshot
    @Binding var selectedID: String?
    let sort: AlbumGridSortOption
    let select: (AlbumSummaryCardModel) -> Void
    let open: (AlbumSummaryCardModel) -> Void
    let flip: (AlbumSummaryCardModel) -> Void
    @State private var hovering: String?
    @State private var preview: String?
    @State private var visible = Set<Int>()
    @State private var representative: Track?
    @State private var ownedPhysicallyOnly: Bool = false

    private var dark: Bool { scheme == .dark }
    private var ref: WaveKReferencePalette { .resolved(isDark: dark) }
    private let surface = RecordRackSurface.mac
    private var filteredAlbums: [AlbumSummaryCardModel] {
        guard ownedPhysicallyOnly else { return model.albums }
        return model.albums.filter { state.physicalEditionGlyph(forAlbumKey: $0.id) != nil }
    }
    private var inspected: AlbumSummaryCardModel? {
        let list = filteredAlbums
        guard let id = preview ?? selectedID, let index = rack.indices[id],
              list.indices.contains(index), list[index].id == id else { return list.first }
        return list[index]
    }

    private struct LayoutKey: Equatable {
        let width: Int
        let sort: AlbumGridSortOption
        let alphabet: Bool
        let ownedPhysicallyOnly: Bool
        let physicalCount: Int
        let albums: [AlbumSummaryCardModel]
    }

    var body: some View {
        VStack(spacing: 0) {
            rackFilterStrip
            Rectangle().fill(ref.secondaryInk.color.opacity(0.35)).frame(height: 1 / scale)
            HStack(spacing: 0) {
                GeometryReader { geometry in
                    let alphabet = state.studioWorkspace.showAlphabetIndex && (sort == .artist || sort == .title)
                    let width = max(40, Int(geometry.size.width) - (alphabet ? 24 : 0))
                    HStack(spacing: 0) {
                        shelves
                        if alphabet, !rack.anchors.isEmpty {
                            AlphabetIndexRail(anchors: rack.anchors, activeLetter: activeLetter) { anchor in
                                let list = filteredAlbums
                                if list.indices.contains(anchor.firstRowIndex) { select(list[anchor.firstRowIndex]) }
                            }.frame(width: 24)
                        }
                    }
                    .task(id: LayoutKey(width: width, sort: sort, alphabet: alphabet, ownedPhysicallyOnly: ownedPhysicallyOnly, physicalCount: state.physicalEditions.count, albums: model.albums)) {
                        do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                        let source = filteredAlbums
                        let result = await RecordRackSnapshot.make(albums: source, width: CGFloat(width),
                                                                   sort: sort, alphabet: alphabet)
                        guard !Task.isCancelled else { return }
                        hovering = nil
                        preview = nil
                        rack = result
                        if selectedID.flatMap({ result.indices[$0] }) == nil { selectedID = result.items.first?.id }
                    }
                }
                Rectangle().fill(ref.secondaryInk.color).frame(width: 1 / scale)
                if let album = inspected { inspector(album).frame(width: surface.sleeveInspectionSize) }
            }
        }
        .foregroundStyle(ref.primaryInk.color)
        .background(ref.instrumentPaper.color)
        .task {
            if state.physicalEditions.isEmpty {
                await state.refreshPhysicalEditions()
            }
        }
        .task(id: hovering) {
            guard let hovering else { preview = nil; return }
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            preview = hovering
        }
    }

    private var rackFilterStrip: some View {
        let ownedCount = model.albums.filter { state.physicalEditionGlyph(forAlbumKey: $0.id) != nil }.count
        return HStack(spacing: 10) {
            Button {
                ownedPhysicallyOnly.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: ownedPhysicallyOnly ? "checkmark.square.fill" : "square")
                        .font(.system(size: 11))
                    Text("Owned Physically")
                        .font(.system(size: 11, weight: .medium))
                    if ownedCount > 0 {
                        Text("\(ownedCount)")
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(ownedPhysicallyOnly ? ref.instrumentPaper.color : ref.secondaryInk.color)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .foregroundStyle(ownedPhysicallyOnly ? ref.instrumentPaper.color : ref.primaryInk.color)
                .background(ownedPhysicallyOnly ? ref.primaryInk.color : Color.clear)
                .overlay(Rectangle().strokeBorder(ref.secondaryInk.color.opacity(0.6), lineWidth: 1 / scale))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter Record Rack to Owned Physically")
            .accessibilityValue(ownedPhysicallyOnly ? "On, \(ownedCount) albums" : "Off")

            Spacer()

            Button("Import Discogs CSV…") {
                state.isDiscogsImportSheetPresented = true
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(ref.secondaryInk.color)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(ref.instrumentPaper.color)
    }

    private var activeLetter: String? {
        guard let first = visible.min(), rack.rows.indices.contains(first) else { return nil }
        let i = rack.rows[first].itemRange.lowerBound
        return rack.anchors.last(where: { $0.firstRowIndex <= i })?.letter
    }

    private var shelves: some View {
        let finish = RecordRackShelfFinish.resolved(
            treatment: state.studioAppearance.linerTreatment,
            hasStudioPass: state.hasStudioPassEntitlement || state.studioPreviewPatch != nil, isDark: dark
        )
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(rack.rows) { row in
                        RecordShelf(items: rack.items[row.itemRange], selectedID: selectedID, finish: finish,
                                    hovering: $hovering) { item in
                            let list = filteredAlbums
                            guard let i = rack.indices[item.id], list.indices.contains(i),
                                  list[i].id == item.id else { return }
                            select(list[i])
                        }
                        .id(row.index)
                        .onAppear { visible.insert(row.index) }
                        .onDisappear { visible.remove(row.index) }
                    }
                }.padding(.vertical, 12)
            }
            .onChange(of: selectedID) { _, _ in
                hovering = nil
                preview = nil
            }
            .onChange(of: selectedID.flatMap { rack.indices[$0] }.flatMap { rack.row(for: $0) }, initial: true) { _, row in
                if let row { proxy.scrollTo(row) }
            }
        }
    }

    private func inspector(_ album: AlbumSummaryCardModel) -> some View {
        let track = representative?.id == album.representativeTrackID ? representative : nil
        let badge = track.map { PlayerIcons.compactFormatSummary(for: $0) } ?? album.subtleFormatLabel
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let hash = album.artworkHash ?? track?.artworkHash, !hash.isEmpty {
                    CachedArtworkView(hash: hash, fallbackPath: track?.filePath, size: surface.sleeveInspectionSize,
                                      cornerRadius: 0, isRawFrameContent: true)
                        .frame(width: surface.sleeveInspectionSize, height: surface.sleeveInspectionSize)
                        .clipped()
                        .id(hash + (track?.filePath ?? ""))
                } else {
                    Text(album.album).font(.system(.title, design: .serif)).padding()
                        .frame(width: surface.sleeveInspectionSize, height: surface.sleeveInspectionSize)
                        .background(ref.secondaryInk.color.opacity(0.08))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(album.album).font(.system(.title2, design: .serif)).lineLimit(3)
                    Text(album.displayArtist).font(.body.weight(.medium))
                    HStack {
                        if let year = album.year, year > 0 { Text(String(year)) }
                        Text("\(album.trackCount) tracks")
                    }.foregroundStyle(ref.secondaryInk.color)
                    if let badge {
                        Text(badge).font(.caption.monospaced()).padding(4)
                            .overlay(Rectangle().strokeBorder(ref.secondaryInk.color, lineWidth: 1 / scale))
                    }
                    Divider().padding(.vertical, 4)
                    Button("Play", systemImage: "play.fill") {
                        select(album)
                        Task { await model.playAlbum(album, appState: state) }
                    }
                    Button("Play as Album Session", systemImage: "opticaldisc") {
                        select(album)
                        let expectedGeneration = state.waveLLibraryGeneration
                        let expectedDBID = ObjectIdentifier(state.database)
                        Task {
                            let tracks = await model.loadTracks(for: album, appState: state)
                            guard state.isWaveLLibraryCurrent(expectedGeneration: expectedGeneration, expectedDBID: expectedDBID),
                                  !tracks.isEmpty else { return }
                            await state.startAlbumSession(
                                albumKey: album.id,
                                title: album.album,
                                artist: album.displayArtist,
                                tracks: tracks,
                                medium: .vinylLP12
                            )
                        }
                    }
                    Button("Open Album", systemImage: "rectangle.expand.vertical") { open(album) }
                    Button("Reverse Sleeve", systemImage: "arrow.triangle.2.circlepath") { flip(album) }
                    if let phys = state.physicalEditions(forAlbumKey: album.id).first {
                        Divider().padding(.vertical, 4)
                        Text("OWNED · \(phys.catalogueLine)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(ref.secondaryInk.color)
                    }
                }.padding(.horizontal, 16).padding(.bottom, 16)
            }.frame(width: surface.sleeveInspectionSize, alignment: .leading)
        }
        .task(id: album.representativeTrackID) {
            representative = nil
            guard let id = album.representativeTrackID else { return }
            if let track = state.tracksByID[id] { representative = track; return }
            let track = try? await state.database.fetchTrack(id: id)
            if !Task.isCancelled { representative = track }
        }
    }
}

private struct RecordShelf: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let items: ArraySlice<RecordRackItem>
    let selectedID: String?
    let finish: RecordRackShelfFinish
    @Binding var hovering: String?
    let select: (RecordRackItem) -> Void
    @State private var signatures: [String: ArtworkArchiveSignature] = [:]
    private let surface = RecordRackSurface.mac

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: RecordRackLayout.spineGap) {
                ForEach(items) { item in spine(item) }
            }
            .padding(.horizontal, 24).padding(.top, surface.selectedLift)
            Rectangle().fill(finish.railFace.color).frame(height: surface.shelfEdgeHeight)
                .overlay(alignment: .top) { finish.railTop.color.frame(height: 1 / scale) }
                .overlay(alignment: .bottom) { finish.railShadow.color.frame(height: 1 / scale) }
        }
        .task(id: items) {
            let hashes = items.compactMap(\.artworkHash)
            let result = await ArchiveSignatureReader.shared.load(hashes, database: state.database, cache: state.artworkCache)
            if !Task.isCancelled { signatures = result }
        }
    }

    private func spine(_ item: RecordRackItem) -> some View {
        let selected = selectedID == item.id
        let width = RecordRackLayout.spineWidth(trackCount: item.trackCount, discCount: item.discCount, surface: surface)
        let signature = item.artworkHash.flatMap { signatures[$0] }
        let color = RecordRackLayout.spinePalette(signature: signature?.classification == .missingArtwork ? nil : signature,
                                                 isDark: scheme == .dark)
        let quality = item.isHiRes ? "Hi-Res" : (item.isLossless ? "Lossless" : "")
        let physicalGlyph = state.physicalEditionGlyph(forAlbumKey: item.id)
        return Button { select(item) } label: {
            HStack(spacing: 6) {
                Text(item.artist).frame(minWidth: 44, maxWidth: 82, alignment: .leading)
                Rectangle().frame(width: 1 / scale, height: 10)
                Text(item.title)
                Spacer(minLength: 0)
                if let physicalGlyph {
                    Text(physicalGlyph)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(color.paper.color)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 0.5)
                        .background(color.primaryInk.color)
                }
                if item.isLossless || item.isHiRes {
                    Circle().fill(color.statusDot.color).frame(width: 5, height: 5)
                        .overlay(Circle().strokeBorder(color.primaryInk.color, lineWidth: 1 / scale))
                }
            }
            .font(.system(size: 11, weight: .medium)).lineLimit(1)
            .foregroundStyle(color.primaryInk.color)
            .padding(.horizontal, 10)
            .frame(width: surface.spineHeight, height: width)
            .rotationEffect(.degrees(90))
            .frame(width: width, height: surface.spineHeight)
            .background(color.paper.color)
            .overlay(Rectangle().strokeBorder(color.edgeBorder.color, lineWidth: 1 / scale))
            .overlay {
                if selected {
                    Rectangle().strokeBorder(color.primaryInk.color, lineWidth: 1 / scale)
                    if reduceMotion { Rectangle().inset(by: 2).strokeBorder(color.primaryInk.color, lineWidth: 1 / scale) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .background(alignment: .bottom) {
            if selected && !reduceMotion { Color.black.opacity(0.12).frame(height: 2).offset(y: 2) }
        }
        .offset(y: selected && !reduceMotion ? -surface.selectedLift : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
        .onHover { inside in
            if inside { hovering = item.id } else if hovering == item.id { hovering = nil }
        }
        .help("\(item.artist) · \(item.title) — \(item.trackCount) tracks\(physicalGlyph.map { " · Owned (\($0))" } ?? "")")
        .accessibilityLabel("\(item.title), \(item.artist), \(item.trackCount) tracks, \(quality)\(physicalGlyph.map { ", owned physically \($0)" } ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

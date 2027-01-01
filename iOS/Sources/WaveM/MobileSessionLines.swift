import SwiftUI
import SonoKeepCore

struct MobileSessionLines: View {
    @ObservedObject var workspace: MobileMusicWorkspace
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var names: [CreditID] = []
    @State private var start: CreditID?
    @State private var target: CreditID?
    @State private var indexCount = 0
    @State private var indexing = true
    @State private var indexingTask: Task<Void, Never>?
    @State private var indexingGeneration: UInt64 = 0
    @State private var hasAttemptedIndex = false
    @State private var cachedLinerDocument: AlbumLinerDocument?
    @State private var strict = true
    @State private var labels = false
    @State private var itinerary = false
    @State private var sortByYear = false
    @State private var picking = false
    @State private var pickingTarget = false
    @State private var search = ""
    /// The names that match, once they are found.
    @State private var matches: [CreditID]?
    @State private var result: ThreadResult?
    @State private var tracing = false
    @State private var expanded: Int?
    @State private var proof: Station?
    @State private var budget = ThreadQuery.defaultExpansionBudget
    @State private var pins: Set<UUID> = []
    @State private var excluded: Set<UUID> = []
    private var ink: WaveKReferencePalette { theme.instrument }
    private var store: MobileLibraryStore { workspace.store }
    private var query: ThreadQuery? {
        guard let start else { return nil }
        return ThreadQuery(start: start, target: target, allowedRelations: strict ? .strict : labels ? .all : .standard,
                           pinnedTrackIDs: pins.sorted { $0.uuidString < $1.uuidString },
                           excludedTrackIDs: excluded, expansionBudget: budget)
    }

    private struct Station: Identifiable {
        let id: Int
        let kind: ThreadTransferKind?
        let rows: [CreditOccurrence]
        var relation: String {
            switch kind {
            case .sameTrack: return wm("lines.same")
            case .sameEditionSplit: return wm("lines.split")
            case .publication: return wm("lines.publication")
            case nil: return rows.first?.entity.displayName ?? ""
            }
        }
    }

    private var stations: [Station] {
        guard let result else { return [] }
        let stops: [Station]
        if target == nil {
            var seen = Set<UUID>()
            stops = result.discographyOccurrences.filter { seen.insert($0.trackID).inserted }.enumerated().map {
                Station(id: $0.offset, kind: nil, rows: [$0.element])
            }
        } else {
            stops = result.transfers.enumerated().map {
                Station(id: $0.offset, kind: $0.element.kind, rows: [$0.element.fromOccurrence, $0.element.toOccurrence])
            }
        }
        guard sortByYear && (itinerary || voiceOver) else { return stops }
        return stops.sorted { ($0.rows.first?.releaseYear ?? Int.max, $0.id) < ($1.rows.first?.releaseYear ?? Int.max, $1.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Button(start?.displayName ?? wm("lines.from")) { choose(false) }
                        .lineLimit(1)
                        .disabled(names.isEmpty)
                        .buttonStyle(MobileTextButtonStyle())
                    Image(systemName: "arrow.right")
                    Button(target?.displayName ?? wm("lines.to")) { choose(true) }
                        .lineLimit(1)
                        .disabled(names.isEmpty)
                        .buttonStyle(MobileTextButtonStyle())
                    Spacer(minLength: 4)
                    optionsMenu
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Button(start?.displayName ?? wm("lines.from")) { choose(false) }
                            .lineLimit(1)
                            .disabled(names.isEmpty)
                            .buttonStyle(MobileTextButtonStyle())
                        Spacer()
                        optionsMenu
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.right")
                            .font(.subheadline)
                        Button(target?.displayName ?? wm("lines.to")) { choose(true) }
                            .lineLimit(1)
                            .disabled(names.isEmpty)
                            .buttonStyle(MobileTextButtonStyle())
                    }
                }
            }.font(.headline)
            if indexing {
                let total = store.tracks.count
                ProgressView(wm("lines.partial") + "  \(indexCount) / \(total)",
                             value: Double(min(indexCount, total)), total: Double(max(1, total)))
                Button(wm("cancel")) { indexingTask?.cancel() }.buttonStyle(MobileTextButtonStyle())
            } else if store.tracks.isEmpty {
                ContentUnavailableView("No Songs", systemImage: "music.note",
                                       description: Text("Songs you sync or import will appear here."))
            } else {
                GeometryReader { proxy in
                    let wide = proxy.size.width >= 720 && !itinerary && !voiceOver
                    HStack(alignment: .top, spacing: 12) {
                        if wide, let doc = cachedLinerDocument {
                            MobileLinerPaper(document: doc, style: .swissCatalogue, showEditions: nil) { row in
                                workspace.select(row.id)
                                workspace.open(.rehearsal)
                            }.frame(width: proxy.size.width * 0.4)
                        }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                if indexCount < store.tracks.count {
                                    let done = wm("lines.partial") + "  \(indexCount) / \(store.tracks.count)"
                                    Button(done + " · " + String(localized: "Continue")) { index() }
                                }
                                if start == nil, indexCount >= store.tracks.count { // not after Stop
                                    Text(wm("lines.nobody")).font(.subheadline)
                                } else if target == nil, result != nil {
                                    Text(wm("lines.hint")).font(.subheadline)
                                }
                                if tracing { MobileLateView { ProgressView() } }
                                if let result {
                                    if wide { TransitPrint(result: result, ink: ink) }
                                    if result.continuation.isPausedAtBudget {
                                        Button(wm("lines.more")) { budget += ThreadQuery.defaultExpansionBudget }
                                    } else if stations.isEmpty { Text(wm("lines.none")) }
                                    if target == nil {
                                        ForEach(result.recurringContributors, id: \.entity) { name in
                                            Button(name.entity.displayName + " · \(name.sharedTrackCount)") {
                                                target = name.entity
                                            }.buttonStyle(MobileTextButtonStyle())
                                        }
                                    }
                                    ForEach(stations) { station in stationRow(station) }
                                }
                            }
                        }
                    }
                }
                if let result, !stations.isEmpty { commits(result) }
            }
        }
        .onAppear {
            if !hasAttemptedIndex && names.isEmpty {
                hasAttemptedIndex = true
                index()
            }
        }
        .onDisappear { indexingTask?.cancel() }
        .task(id: workspace.selection?.trackID) {
            guard let id = workspace.selection?.trackID,
                  let album = store.album(containing: id) else {
                cachedLinerDocument = nil
                return
            }
            let title = album.title
            let artist = album.albumArtist
            let tracks = album.tracks
            let built = await Task.detached(priority: .userInitiated) {
                AlbumLinerDocument.build(albumTitle: title, albumArtist: artist, tracks: tracks)
            }.value
            guard !Task.isCancelled else { return }
            cachedLinerDocument = built
        }
        .task(id: query) {
            result = nil
            expanded = nil
            tracing = query != nil
            guard let query else { return }
            do {
                let answer = try await SessionLineSearch(database: store.database).trace(query)
                try Task.checkCancellation()
                result = answer
                tracing = false
            } catch {
                guard !Task.isCancelled else { return }
                tracing = false
                workspace.error = error.plainText
            }
        }
        .sheet(isPresented: $picking) { picker }
        .sheet(item: $proof) { station in
            NavigationStack {
                MobileList {
                    ForEach(station.rows, id: \.occurrenceKey) { occurrence in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(occurrence.entity.displayName).font(.headline)
                            Text(occurrence.sourceKey + "  ·  " + occurrence.rawValue).font(.subheadline.monospaced())
                            Text(occurrence.albumTitle + "  ·  " + (occurrence.releaseKey ?? "—")).font(.subheadline)
                            Text(number(occurrence) + "  " + occurrence.trackTitle).font(.subheadline)
                            if !occurrence.isPlayable {
                                Text(wm("unavailable")).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .mobileGroupedListSurface()
                .navigationTitle(station.relation)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button(wm("done")) { proof = nil } }
            }
            .mobileSheetTheme()
        }
    }

    private var optionsMenu: some View {
        Menu {
            Toggle(wm("lines.strict"), isOn: $strict)
            Toggle(wm("lines.publication"), isOn: $labels).disabled(strict)
            Toggle(wm("lines.text"), isOn: $itinerary)
            Toggle(wm("lines.year"), isOn: $sortByYear).disabled(!itinerary && !voiceOver)
            Button(wm("reset")) { target = nil; excluded = []; pins = []; budget = ThreadQuery.defaultExpansionBudget }
        } label: { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }.accessibilityLabel(wm("edit"))
    }

    private func choose(_ end: Bool) { search = ""; pickingTarget = end; picking = true }
    private var picker: some View {
        NavigationStack {
            let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let shown = words.isEmpty ? names : (matches ?? names)
            MobileList {
                ForEach(shown, id: \.self) { name in
                    Button {
                        if pickingTarget { target = name } else { start = name }
                        picking = false
                    } label: {
                        Text(name.displayName)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .mobileGroupedListSurface()
            .overlay { if shown.isEmpty, !search.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search)
            .task(id: words) {
                // A large library has thousands of names. Looked through in the page itself, every letter waited for them.
                guard !words.isEmpty else { matches = nil; return }
                let all = names
                let found = await Task.detached(priority: .userInitiated) {
                    all.filter { $0.displayName.localizedStandardContains(words) }
                }.value
                if !Task.isCancelled { matches = found }
            }
            .navigationTitle(wm("lines.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(wm("done")) { picking = false } }
        }
        .mobileSheetTheme()
    }

    private func number(_ row: CreditOccurrence) -> String {
        [row.releaseYear, row.discNumber, row.trackNumber].map { $0.map(String.init) ?? "—" }.joined(separator: " · ")
    }

    private func stationRow(_ station: Station) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if !itinerary && !voiceOver {
                TransitMark(kind: station.kind, ink: ink).frame(width: 28).accessibilityHidden(true)
            }
            VStack(alignment: .leading) {
                Button {
                    expanded = expanded == station.id ? nil : station.id
                    if let row = station.rows.first { workspace.select(row.trackID) }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(station.id+1)   " + station.rows.map(\.entity.displayName).joined(separator: " → ")).bold()
                        Text(station.relation).font(.caption)
                        ForEach(station.rows, id: \.occurrenceKey) { row in
                            Text(number(row) + "  " + row.trackTitle).monospacedDigit()
                            if !row.isPlayable { Text(wm("unavailable")) }
                        }
                    }.frame(minHeight: 44, alignment: .leading)
                }
                if expanded == station.id || itinerary || voiceOver {
                    Button(wm("lines.proof")) { proof = station }.buttonStyle(MobileTextButtonStyle())
                    if let row = station.rows.first {
                        HStack {
                            Button(wm("map.pin")) {
                                if !pins.insert(row.trackID).inserted { pins.remove(row.trackID) }
                            }.bold(pins.contains(row.trackID)).buttonStyle(MobileTextButtonStyle())
                            Button(wm("lines.alternate")) { excluded.insert(row.trackID) }.buttonStyle(MobileTextButtonStyle())
                        }
                    }
                }
            }
        }
    }

    private func commits(_ result: ThreadResult) -> some View {
        var seen = Set<UUID>()
        let tracks = (target == nil ? result.discographyOccurrences.map(\.trackID) :
                      result.orderedWitnessTrackIDs).filter { seen.insert($0).inserted }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(wm("lines.follow")) {
                    workspace.perform {
                        let route = try await draft(tracks)
                        try await workspace.commit(route, action: .play)
                    }
                }
                    .buttonStyle(MobileTextButtonStyle()).bold()
                Spacer()
                Button(wm("map.title")) {
                    workspace.perform {
                        let route = try await draft(tracks)
                        // The pages may have been closed meanwhile.
                        guard workspace.root != nil else { return }
                        workspace.open(.map, draft: route)
                    }
                }
                    .buttonStyle(MobileTextButtonStyle())
                    .disabled(tracks.count > 50)
            }
            if tracks.count > 50 {
                Text("Sound Map supports up to 50 tracks (\(tracks.count) in line)")
                    .font(.caption)
                    .foregroundStyle(ink.secondaryInk.color)
            }
        }.disabled(tracks.isEmpty)
    }

    /// A list of everything by one name leaves out what can't be played here, as its rows say. A way from one name to
    /// another needs each of its songs.
    private func draft(_ tracks: [UUID]) async throws -> RouteDraft {
        var ids = tracks
        if target == nil { ids = await workspace.playable(tracks) }
        guard !ids.isEmpty else { throw MobileMusicError.unavailable }
        return RouteDraft(orderedIDs: ids, pinnedIndices: Array(ids.indices))
    }

    private func index() {
        indexingTask?.cancel()
        indexingGeneration &+= 1
        let generation = indexingGeneration
        indexing = true
        let db = store.database
        let ids = store.tracks.map(\.id)
        indexingTask = Task {
            defer {
                if indexingGeneration == generation {
                    indexing = false
                    indexingTask = nil
                }
            }
            do {
                while !Task.isCancelled {
                    let updated = try await db.refreshCreditIndex(limit: 256)
                    let covered = try await db.creditIndexCoverage().indexedTracks
                    if indexingGeneration == generation { indexCount = covered }
                    if updated <= 0 { break }
                    await Task.yield()
                }
                if indexingGeneration == generation {
                    indexCount = try await db.creditIndexCoverage().indexedTracks
                }
                await populateIndexedNames(db: db, trackIDs: ids, generation: generation)
            } catch is CancellationError {
                await populateIndexedNames(db: db, trackIDs: ids, generation: generation)
            } catch {
                if indexingGeneration == generation && !Task.isCancelled {
                    workspace.error = error.plainText
                }
            }
        }
    }

    private func populateIndexedNames(db: LibraryDatabase, trackIDs: [UUID], generation: UInt64) async {
        // Use a non-cancelled child query so partial indexing results remain usable after cancel.
        let collected = await Task.detached(priority: .userInitiated) { () -> ([CreditID], Int?) in
            var credits = Set<CreditID>()
            let covered = (try? await db.creditIndexCoverage().indexedTracks)
            for offset in stride(from: 0, to: trackIDs.count, by: 256) {
                let page = Array(trackIDs[offset..<min(trackIDs.count, offset + 256)])
                if let rows = try? await db.creditOccurrences(forTrackIDs: page) {
                    for item in rows where !item.entity.isPlaceholderHub {
                        credits.insert(item.entity)
                    }
                }
            }
            // Thousands of names take longer to sort than a frame.
            return (credits.sorted(), covered)
        }.value
        guard indexingGeneration == generation else { return }
        if let covered = collected.1 {
            indexCount = covered
        }
        if !collected.0.isEmpty || names.isEmpty {
            names = collected.0
        }
        if start == nil {
            let first = workspace.selection.flatMap { store.track(by: $0.trackID) }?.primaryArtist
            start = workspace.credit ?? names.first(where: { $0.displayName == first }) ?? names.first
        }
    }
}

private struct TransitMark: View {
    let kind: ThreadTransferKind?
    let ink: WaveKReferencePalette
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width/2, y: 20)
            var line = Path()
            line.move(to: CGPoint(x: center.x, y: 0))
            line.addLine(to: CGPoint(x: center.x, y: size.height))
            context.stroke(line, with: .color(ink.prussian.color),
                           style: StrokeStyle(lineWidth: 3, dash: kind == .publication ? [4,4] : []))
            let ring = CGRect(x: center.x-9, y: center.y-9, width: 18, height: 18)
            context.fill(Path(ellipseIn: ring), with: .color(ink.instrumentPaper.color))
            context.stroke(Path(ellipseIn: ring), with: .color(ink.prussian.color), lineWidth: 3)
            if kind == .sameTrack {
                context.stroke(Path(ellipseIn: ring.insetBy(dx: 4, dy: 4)), with: .color(ink.prussian.color), lineWidth: 2)
            } else if kind == .sameEditionSplit {
                context.fill(Path(CGRect(x: 0, y: 18, width: size.width, height: 4)), with: .color(ink.instrumentPaper.color))
            }
        }
    }
}

private struct TransitPrint: View {
    let result: ThreadResult
    let ink: WaveKReferencePalette
    var body: some View {
        let plan = TransitLayout.arrange(result, laneLimit: 4)
        return ScrollView(.horizontal) {
            Canvas { context, _ in
                for segment in plan.segments {
                    var path = Path()
                    path.addLines(segment.points)
                    context.stroke(path, with: .color(segment.laneIndex.isMultiple(of: 2) ? ink.prussian.color : ink.celadonHigh.color),
                                   style: StrokeStyle(lineWidth: 3, lineJoin: .round, dash: segment.isDashed ? [5,4] : []))
                }
                for bridge in plan.bridges {
                    let p = bridge.point
                    context.fill(Path(CGRect(x: p.x-2, y: p.y-4, width: 4, height: 8)), with: .color(ink.instrumentPaper.color))
                }
                for stop in plan.stops {
                    let p = stop.position
                    let mark = CGRect(x: p.x-7,y: p.y-7,width: 14,height: 14)
                    context.fill(Path(ellipseIn: mark), with: .color(ink.instrumentPaper.color))
                    context.stroke(Path(ellipseIn: mark), with: .color(ink.primaryInk.color), lineWidth: 2)
                    if stop.marker == .doubleRing {
                        context.stroke(Path(ellipseIn: mark.insetBy(dx: 3, dy: 3)), with: .color(ink.primaryInk.color), lineWidth: 1.5)
                    } else if stop.marker == .splitSemicircles {
                        context.fill(Path(CGRect(x: p.x-9, y: p.y-2, width: 18, height: 4)), with: .color(ink.instrumentPaper.color))
                    }
                    context.draw(Text(String(stop.routeOrderNumber)).font(.caption), at: CGPoint(x: p.x,y: p.y-20))
                }
                for column in plan.columns {
                    context.draw(Text(column.releaseYear.map(String.init) ?? "—").font(.caption),
                                 at: CGPoint(x: column.x, y: 10))
                }
            }.frame(width: plan.canvasSize.width, height: plan.canvasSize.height)
        }.accessibilityHidden(true)
    }
}

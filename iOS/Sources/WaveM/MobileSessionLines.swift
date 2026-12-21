import SwiftUI
import SonoKeepCore

struct MobileSessionLines: View {
    @ObservedObject var workspace: MobileMusicWorkspace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var names: [CreditID] = []
    @State private var start: CreditID?
    @State private var target: CreditID?
    @State private var indexCount = 0
    @State private var indexing = true
    @State private var indexingTask: Task<Void, Never>?
    @State private var strict = true
    @State private var labels = false
    @State private var itinerary = false
    @State private var sortByYear = false
    @State private var picking = false
    @State private var pickingTarget = false
    @State private var search = ""
    @State private var result: ThreadResult?
    @State private var expanded: Int?
    @State private var proof: Station?
    @State private var budget = ThreadQuery.defaultExpansionBudget
    @State private var pins: Set<UUID> = []
    @State private var excluded: Set<UUID> = []
    private var ink: WaveKReferencePalette { .resolved(isDark: scheme == .dark) }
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
            HStack {
                Button(start?.displayName ?? wm("lines.from")) { choose(false) }.frame(minHeight: 44)
                Image(systemName: "arrow.right")
                Button(target?.displayName ?? wm("lines.to")) { choose(true) }.frame(minHeight: 44)
                Spacer()
                Menu {
                    Toggle(wm("lines.strict"), isOn: $strict)
                    Toggle(wm("lines.publication"), isOn: $labels).disabled(strict)
                    Toggle(wm("lines.text"), isOn: $itinerary)
                    Toggle(wm("lines.year"), isOn: $sortByYear).disabled(!itinerary && !voiceOver)
                    Button(wm("reset")) { target = nil; excluded = []; pins = []; budget = ThreadQuery.defaultExpansionBudget }
                } label: { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }.accessibilityLabel(wm("edit"))
            }.font(.headline)
            if indexing {
                ProgressView(wm("lines.partial") + "  \(indexCount) / \(store.tracks.count)")
                Button(wm("cancel")) { indexingTask?.cancel() }.frame(minHeight: 44)
            } else {
                GeometryReader { proxy in
                    let wide = proxy.size.width >= 720 && !itinerary && !voiceOver
                    HStack(alignment: .top, spacing: 12) {
                        if wide, let id = workspace.selection?.trackID, let album = store.album(containing: id) {
                            let doc = AlbumLinerDocument.build(albumTitle: album.title, albumArtist: album.albumArtist,
                                                               tracks: album.tracks)
                            MobileLinerPaper(document: doc, style: .swissCatalogue, showEditions: nil) { row in
                                workspace.select(row.id)
                                workspace.open(.rehearsal)
                            }.frame(width: proxy.size.width * 0.4)
                        }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                if indexCount < store.tracks.count {
                                    Button(wm("lines.partial") + "  \(indexCount) / \(store.tracks.count)") { index() }
                                }
                                if let result {
                                    if wide { TransitPrint(result: result, ink: ink) }
                                    if result.continuation.isPausedAtBudget {
                                        Button(wm("lines.more")) { budget += ThreadQuery.defaultExpansionBudget }
                                    } else if stations.isEmpty { Text(wm("lines.none")) }
                                    if target == nil {
                                        ForEach(result.recurringContributors, id: \.entity) { name in
                                            Button(name.entity.displayName + " · \(name.sharedTrackCount)") {
                                                target = name.entity
                                            }.frame(minHeight: 44)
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
        .onAppear { if names.isEmpty { index() } }
        .onDisappear { indexingTask?.cancel() }
        .task(id: query) {
            result = nil
            expanded = nil
            guard let query else { return }
            do {
                let answer = try await SessionLineSearch(database: store.database).trace(query)
                try Task.checkCancellation()
                result = answer
            } catch { if !Task.isCancelled { workspace.error = error.localizedDescription } }
        }
        .sheet(isPresented: $picking) { picker }
        .sheet(item: $proof) { station in
            NavigationStack {
                List(station.rows, id: \.occurrenceKey) { occurrence in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(occurrence.entity.displayName).font(.title2.bold())
                        Text(occurrence.sourceKey + "  ·  " + occurrence.rawValue).font(.body.monospaced())
                        Text(occurrence.albumTitle + "  ·  " + (occurrence.releaseKey ?? "—"))
                        Text(number(occurrence) + "  " + occurrence.trackTitle)
                        if !occurrence.isPlayable { Text(wm("unavailable")) }
                    }
                }.navigationTitle(station.relation)
                    .toolbar { Button(wm("done")) { proof = nil } }
            }
        }
    }

    private func choose(_ end: Bool) { search = ""; pickingTarget = end; picking = true }
    private var picker: some View {
        NavigationStack {
            List(names.filter { search.isEmpty || $0.displayName.localizedStandardContains(search) }, id: \.self) { name in
                Button(name.displayName) {
                    if pickingTarget { target = name } else { start = name }
                    picking = false
                }.frame(minHeight: 44)
            }.searchable(text: $search).navigationTitle(wm("lines.title")).toolbar {
                Button(wm("done")) { picking = false }
            }
        }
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
                    Button(wm("lines.proof")) { proof = station }.frame(minHeight: 44)
                    if let row = station.rows.first {
                        HStack {
                            Button(wm("map.pin")) {
                                if !pins.insert(row.trackID).inserted { pins.remove(row.trackID) }
                            }.bold(pins.contains(row.trackID)).frame(minHeight: 44)
                            Button(wm("lines.alternate")) { excluded.insert(row.trackID) }.frame(minHeight: 44)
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
        let draft = RouteDraft(orderedIDs: tracks, pinnedIndices: Array(tracks.indices))
        return HStack {
            Button(wm("lines.follow")) { workspace.perform { try await workspace.commit(draft, action: .play) } }
                .frame(minHeight: 44).bold()
            Spacer()
            Button(wm("map.title")) { workspace.open(.map, draft: draft) }.frame(minHeight: 44).disabled(tracks.count > 50)
        }.disabled(tracks.isEmpty)
    }

    private func index() {
        indexing = true
        indexingTask = Task {
            defer { indexing = false }
            do {
                let db = store.database
                while try await db.refreshCreditIndex(limit: 256) > 0 {
                    indexCount = try await db.creditIndexCoverage().indexedTracks
                    try Task.checkCancellation()
                    await Task.yield()
                }
                indexCount = try await db.creditIndexCoverage().indexedTracks
                var credits = Set<CreditID>()
                let ids = store.tracks.map(\.id)
                for offset in stride(from: 0, to: ids.count, by: 256) {
                    try Task.checkCancellation()
                    let page = Array(ids[offset..<min(ids.count, offset+256)])
                    for item in try await db.creditOccurrences(forTrackIDs: page) where !item.entity.isPlaceholderHub {
                        credits.insert(item.entity)
                    }
                }
                names = credits.sorted()
                let first = workspace.selection.flatMap { store.track(by: $0.trackID) }?.primaryArtist
                start = workspace.credit ?? names.first(where: { $0.displayName == first }) ?? names.first
            } catch { if !Task.isCancelled { workspace.error = error.localizedDescription } }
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

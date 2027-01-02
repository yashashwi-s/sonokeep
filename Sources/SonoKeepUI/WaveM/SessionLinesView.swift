import SwiftUI
import SonoKeepCore

@MainActor @Observable
final class CreditJourney {
    var origin: CreditID?
    var start = ""
    var target = ""
    var labels = false
    var strict = true
    var itinerary = false
    var result: ThreadResult?
    var plan: TransitPlan?
    var index = 0
    var working = false
    var budget = ThreadQuery.defaultExpansionBudget
    var pins = [UUID]()
    var job: Task<Void, Never>?
    var stops: [TransitStop] { plan?.stops ?? [] }
    var witnesses: RouteDraft {
        var seen = Set<UUID>()
        let ids = (result?.orderedWitnessTrackIDs ?? []).filter { seen.insert($0).inserted }
        return RouteDraft(orderedIDs: ids, pinnedIndices: Array(ids.indices))
    }

    func install(_ response: ThreadResult) {
        result = response
        var widths: [UUID: Double] = [:]
        for occurrence in response.discographyOccurrences + response.transfers.map(\.fromOccurrence) {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11)]
            widths[occurrence.trackID] = ceil((occurrence.trackTitle as NSString).size(withAttributes: attrs).width) + 26
        }
        plan = TransitLayout.arrange(response, laneLimit: 4, captionWidths: widths)
        index = 0
    }

    func search(_ db: LibraryDatabase, page: MusicPage) {
        job?.cancel()
        let name = CreditID.cleanDisplay(start)
        guard !name.isEmpty else { working = false; return }
        let source = origin?.displayName == name ? origin! : CreditID(kind: .contributor, displayName: name)
        let destination = CreditID.cleanDisplay(target)
        let mask: ThreadRelationMask = strict ? .strict : (labels ? .all : .standard)
        let query = ThreadQuery(start: source, target: destination.isEmpty ? nil : .init(kind: .contributor, displayName: destination),
                                allowedRelations: mask, pinnedTrackIDs: pins, expansionBudget: budget)
        result = nil
        plan = nil
        working = true
        job = Task { [weak self, weak page] in
            defer { if !Task.isCancelled { self?.working = false } }
            do {
                for _ in 0..<8 {
                    try Task.checkCancellation()
                    if try await db.refreshCreditIndex(limit: 256) < 256 { break }
                }
                try Task.checkCancellation()
                let response = try await SessionLineSearch(database: db).trace(query)
                try Task.checkCancellation()
                self?.install(response)
            } catch { if !Task.isCancelled { page?.message = error.plainText } }
        }
    }

    func move(_ offset: Int) {
        index = max(0, min(stops.count-1,index+offset))
    }

    func evidence(_ stop: TransitStop) -> [CreditOccurrence] {
        guard let result else { return [] }
        let i = stop.routeOrderNumber-1
        if result.transfers.indices.contains(i) {
            let t = result.transfers[i]
            return [t.fromOccurrence, t.toOccurrence]
        }
        return result.discographyOccurrences.filter { $0.trackID == stop.trackID }
    }
}

struct SessionLinesView: View {
    let workspace: MusicWorkspace
    let page: MusicPage
    let ink: WaveKReferencePalette
    var journey: CreditJourney { page.lines }
    /// The theme's accent can be a blue like the first line.
    private var lane: WaveKReferencePalette { .resolved(isDark: ink.primaryInk.r > 128) }
    var colors: [Color] { [ink.prussian.color, lane.terracottaLow.color, ink.celadonHigh.color, ink.oxblood.color] }
    @State private var viewWidth: CGFloat = 900
    @State private var isFollowingThread: Bool = false

    private func laneColor(_ index: Int) -> Color {
        guard !colors.isEmpty else { return ink.primaryInk.color }
        return colors[abs(index) % colors.count]
    }

    var body: some View {
        @Bindable var journey = journey
        let searchFields = HStack(spacing: 8) {
            TextField(musicText("lines.from", "Credit"), text: $journey.start)
            Image(systemName: "arrow.right")
            TextField(musicText("lines.to", "Destination credit"), text: $journey.target)
            Button(musicText("lines.trace", "Trace")) { search() }
        }
        let searchToggles = HStack(spacing: 12) {
            AccentToggle(musicText("lines.strict", "Same track only"), isOn: $journey.strict)
            AccentToggle(musicText("lines.publication", "Shared label"), isOn: $journey.labels).disabled(journey.strict)
            AccentToggle(musicText("lines.text", "Itinerary"), isOn: $journey.itinerary)
        }
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if viewWidth < 760 {
                    VStack(alignment: .leading, spacing: 8) {
                        searchFields
                        searchToggles
                    }
                } else {
                    HStack(spacing: 12) {
                        searchFields
                        searchToggles
                    }
                }
            }
            .onSubmit { search() }
            if journey.working {
                HStack {
                    Text(musicText("lines.partial", "Indexing credits"))
                    Button(musicText("cancel", "Cancel")) { journey.job?.cancel(); journey.working = false }
                }
            }
            if let result = journey.result {
                if result.continuation.isPartiallyIndexed || result.continuation.isPausedAtBudget {
                    Button("\(musicText("lines.more", "Continue search"))   \(result.continuation.indexedTrackCount) / \(result.continuation.totalTrackCount)") {
                        journey.budget += ThreadQuery.defaultExpansionBudget
                        search()
                    }
                }
                if !result.recurringContributors.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(result.recurringContributors, id: \.entity) { credit in
                                Button("\(credit.entity.displayName) · \(credit.sharedTrackCount)") {
                                    journey.target = credit.entity.displayName
                                    search()
                                }
                            }
                        }
                    }
                }
                if let plan = journey.plan, !plan.stops.isEmpty {
                    if journey.itinerary { itinerary(plan) } else { diagram(plan) }
                    Divider()
                    if plan.stops.indices.contains(journey.index) {
                        proof(plan.stops[journey.index])
                            .task(id: plan.stops[journey.index].trackID) {
                                let targetID = plan.stops[journey.index].trackID
                                if page.track?.id != targetID {
                                    workspace.select(targetID)
                                }
                            }
                    }
                } else {
                    Text(musicText("lines.empty", "No connection in the indexed credits."))
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button(musicText("lines.follow", "Follow Thread")) {
                    guard !isFollowingThread else { return }
                    isFollowingThread = true
                    Task {
                        defer { isFollowingThread = false }
                        do { try await workspace.commit(journey.witnesses, action: .play) }
                        catch { page.message = error.plainText }
                    }
                }
                .prominentButton(ink.terracottaLow)
                .disabled(isFollowingThread || journey.witnesses.orderedIDs.isEmpty)
                Button(musicText("lines.send", "Send witnesses to Sound Map")) {
                    workspace.show(.init(surface: .map, selection: page.selection, draft: journey.witnesses))
                }
                .disabled(journey.witnesses.orderedIDs.isEmpty)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if w > 0 { viewWidth = w }
        }
        .onChange(of: journey.strict) { search() }
        .onChange(of: journey.labels) { search() }
        .onAppear {
            if journey.result == nil {
                // What was typed before the page was left stays.
                if journey.start.isEmpty { journey.start = journey.origin?.displayName ?? page.track?.primaryArtist ?? "" }
                search()
            }
        }
        .onChange(of: page.track?.id) {
            if journey.start.isEmpty { journey.start = page.track?.primaryArtist ?? ""; search() }
        }
        .onDisappear { journey.job?.cancel(); journey.working = false }
    }

    private func search() {
        guard let db = workspace.state?.database else { return }
        journey.search(db, page: page)
    }

    private func choose(_ i: Int) {
        guard journey.stops.indices.contains(i) else { return }
        journey.index = i
        workspace.select(journey.stops[i].trackID)
    }

    private func relation(_ stop: TransitStop) -> String {
        switch stop.marker {
        case .terminal: musicText("lines.from", "Credit")
        case .doubleRing: musicText("lines.same", "Same track")
        case .splitSemicircles: musicText("lines.split", "Different tracks on one edition")
        case .publicationDash: musicText("lines.publication", "Shared label")
        }
    }

    private func caption(_ stop: TransitStop) -> String {
        let names = journey.evidence(stop).map { "\($0.entity.displayName) · \($0.trackTitle)" }
        return "\(stop.routeOrderNumber)   \(relation(stop))   \(names.joined(separator: " → "))"
    }

    private func itinerary(_ plan: TransitPlan) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading) {
                ForEach(plan.stops, id: \.routeOrderNumber) { stop in
                    Button(caption(stop)) { choose(stop.routeOrderNumber-1) }
                        .buttonStyle(.plain).padding(.vertical, 6)
                }
            }
        }
    }

    private func diagram(_ plan: TransitPlan) -> some View {
        GeometryReader { proxy in
            let leading = min(200, proxy.size.width*0.22)
            let factor = min(2.5, max(1,(proxy.size.width-leading-24)/max(1,plan.canvasSize.width)))
            ScrollViewReader { reader in
                ScrollView([.horizontal,.vertical]) {
                    HStack(spacing: 0) {
                        ZStack(alignment: .topLeading) {
                            ForEach(plan.lanes, id: \.laneIndex) { lane in
                                Text(lane.entity.displayName).font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(laneColor(lane.laneIndex)).lineLimit(2)
                                    .frame(width: leading-12, alignment: .leading).position(x: leading/2, y: lane.y)
                            }
                        }.frame(width: leading)
                        ZStack(alignment: .topLeading) {
                            Canvas { c, _ in rails(plan, &c, factor) }
                            ForEach(plan.columns, id: \.columnIndex) { column in
                                Text(column.releaseYear.map(String.init) ?? musicText("lines.undated", "Undated"))
                                    .font(.caption.monospacedDigit()).position(x: column.x*factor, y: 12)
                            }
                            ForEach(plan.stops, id: \.routeOrderNumber) { stop in
                                let i = stop.routeOrderNumber-1
                                let colWidth = plan.columns.indices.contains(stop.columnIndex) ? plan.columns[stop.columnIndex].width : 120.0
                                Button { choose(i) } label: {
                                    VStack(spacing: 2) {
                                        Text("\(i+1)")
                                            .font(.system(size: 11, weight: .bold))
                                            .padding(.horizontal, 4)
                                            .background(ink.instrumentPaper.color)
                                        Spacer().frame(height: 20)
                                        Text(journey.evidence(stop).first?.trackTitle ?? "")
                                            .lineLimit(1)
                                            .font(.system(size: 11))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(ink.instrumentPaper.color)
                                    }
                                    .frame(width: min(164, max(44, colWidth*factor-4)), height: 56)
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel(caption(stop)).id(i)
                                .position(x: stop.position.x*factor, y: stop.position.y)
                            }
                        }.frame(width: plan.canvasSize.width*factor)
                    }.frame(height: plan.canvasSize.height+20)
                }
                .onChange(of: journey.index) { reader.scrollTo(journey.index) }
            }
        }.quietFocusable()
        .onKeyPress(keys: [.leftArrow,.rightArrow,.return]) { key in
            if key.key != .return { journey.move(key.key == .leftArrow ? -1 : 1) }
            choose(journey.index)
            return .handled
        }
    }

    private func rails(_ plan: TransitPlan, _ c: inout GraphicsContext, _ scale: Double) {
        let paper = ink.instrumentPaper.color
        for segment in plan.segments {
            var path = Path()
            path.addLines(segment.points.map { CGPoint(x: $0.x*scale, y: $0.y) })
            let style = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round, dash: segment.isDashed ? [6,6] : [])
            c.stroke(path, with: .color(laneColor(segment.laneIndex)), style: style)
        }
        for bridge in plan.bridges {
            let x = bridge.point.x*scale, y = bridge.point.y
            let gap = CGRect(x: x-4,y: y-4,width: 8,height: 8)
            c.fill(Path(gap), with: .color(paper))
            if let over = plan.segments.first(where: { segment in
                segment.laneIndex == bridge.overLaneIndex && zip(segment.points,segment.points.dropFirst()).contains { a,b in
                    let dx = b.x-a.x, dy = b.y-a.y
                    return abs((bridge.point.x-a.x)*dy-(y-a.y)*dx) < 0.01 &&
                        (min(a.x,b.x)...max(a.x,b.x)).contains(bridge.point.x) && (min(a.y,b.y)...max(a.y,b.y)).contains(y)
                }
            }) {
                var clipped = c
                clipped.clip(to: Path(gap))
                var path = Path()
                path.addLines(over.points.map { CGPoint(x: $0.x*scale,y: $0.y) })
                clipped.stroke(path, with: .color(laneColor(bridge.overLaneIndex)), lineWidth: 3)
            }
        }
        for stop in plan.stops {
            let p = CGPoint(x: stop.position.x*scale, y: stop.position.y)
            let color = laneColor(stop.laneIndex)
            let ring = Path(ellipseIn: CGRect(x: p.x-8,y: p.y-8,width: 16,height: 16))
            c.fill(ring, with: .color(paper))
            if stop.marker == .splitSemicircles {
                for sign in [-1.0,1.0] {
                    var arc = Path()
                    arc.addArc(center: CGPoint(x: p.x+sign*2,y: p.y), radius: 7,
                               startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: sign < 0)
                    let lane = sign < 0 ? stop.laneIndex : (stop.secondaryLaneIndex ?? stop.laneIndex)
                    c.stroke(arc, with: .color(laneColor(lane)), lineWidth: 3)
                }
            } else {
                c.stroke(ring, with: .color(color), style: StrokeStyle(lineWidth: 2.5, dash: stop.marker == .publicationDash ? [4,3] : []))
                if stop.marker == .doubleRing {
                    let inner = Path(ellipseIn: CGRect(x: p.x-4,y: p.y-4,width: 8,height: 8))
                    c.stroke(inner, with: .color(ink.primaryInk.color), lineWidth: 2)
                }
            }
            if stop.routeOrderNumber == journey.index+1 {
                c.stroke(Path(CGRect(x: p.x-14,y: p.y-12,width: 28,height: 24)), with: .color(ink.terracottaLow.color), lineWidth: 1)
            }
        }
        // Draw explicit terminus nodes only at true dead-end rail endpoints not covered by a stop or another segment.
        for (segIdx, segment) in plan.segments.enumerated() {
            guard let end = segment.points.last else { continue }
            let coveredByStop = plan.stops.contains { stop in
                abs(stop.position.x - end.x) < 1.0 && abs(stop.position.y - end.y) < 1.0
            }
            let connectedToOtherSegment = plan.segments.enumerated().contains { otherIdx, other in
                guard otherIdx != segIdx else { return false }
                return other.points.contains { pt in abs(pt.x - end.x) < 1.0 && abs(pt.y - end.y) < 1.0 }
            }
            if !coveredByStop && !connectedToOtherSegment {
                let p = CGPoint(x: end.x * scale, y: end.y)
                let cap = Path(ellipseIn: CGRect(x: p.x - 5.5, y: p.y - 5.5, width: 11, height: 11))
                c.fill(cap, with: .color(paper))
                c.stroke(cap, with: .color(laneColor(segment.laneIndex)), lineWidth: 2.5)
                let dot = Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4))
                c.fill(dot, with: .color(laneColor(segment.laneIndex)))
            }
        }
    }

    private func proof(_ stop: TransitStop) -> some View {
        HStack(alignment: .top, spacing: 24) {
            if page.track?.id == stop.trackID, let image = page.art {
                Image(nsImage: image).resizable().frame(width: 90, height: 90)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("\(stop.routeOrderNumber)   /   \(relation(stop))").font(.headline)
                ForEach(journey.evidence(stop), id: \.occurrenceKey) { item in
                    HStack {
                        Text("\(item.sourceKey)   \(item.rawValue)").font(.system(.body, design: .monospaced))
                        Text("\(item.albumTitle)   \(item.discNumber ?? 1).\(item.trackNumber.map(String.init) ?? "–")   \(item.trackTitle)")
                    }
                }
            }
            Spacer()
            Button(journey.pins.contains(stop.trackID) ? musicText("map.unpin", "Unpin") : musicText("map.pin", "Pin stop")) {
                if journey.pins.contains(stop.trackID) { journey.pins.removeAll { $0 == stop.trackID } }
                else { journey.pins.append(stop.trackID) }
                search()
            }
        }.frame(minHeight: 94)
    }
}

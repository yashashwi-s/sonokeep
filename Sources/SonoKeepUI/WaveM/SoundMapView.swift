import SwiftUI
import SonoKeepCore

@MainActor @Observable
final class MapDrawing {
    var map: SoundMap?
    var stroke = [SIMD2<Float>]()
    var pins = [Int: UUID]()
    var count = PencilRoute.defaultStops
    var radius = PencilRoute.defaultCorridorRadius
    var draft = RouteDraft(orderedIDs: [])
    var solution: PathSolution?
    var titles: [UUID: String] = [:]
    var zoom = 1.0
    var pan = CGSize.zero
    var literal = false
    var generation: UInt64 = 0
    var solving = false
    var drawing = true
    private var pending: Task<Void, Never>?

    var canCommit: Bool {
        !solving && draft.generation == generation && !draft.orderedIDs.isEmpty &&
        (solution?.holeIndices.isEmpty ?? true)
    }
    var stations: [UUID?] { solution?.stops.map(\.trackID) ?? draft.orderedIDs.map { Optional($0) } }

    func install(_ route: RouteDraft) {
        pending?.cancel()
        pending = nil
        solving = false
        solution = nil
        stroke = []
        draft = route
        generation = route.generation
        count = min(50, max(2, route.orderedIDs.count))
        pins = [:]
        // A drawn line has room for this many stops. A longer route from Session Lines keeps all its songs.
        for i in route.pinnedIndices where route.orderedIDs.indices.contains(i) && i < PencilRoute.maxStops { pins[i] = route.orderedIDs[i] }
    }

    var stopRange: ClosedRange<Int> { min(PencilRoute.maxStops, max(PencilRoute.minStops, pins.count))...PencilRoute.maxStops }

    func reorder(_ ids: [UUID]) {
        install(.init(orderedIDs: ids, pinnedIndices: Array(ids.indices), generation: generation &+ 1))
    }

    func toggle(_ i: Int) {
        guard stations.indices.contains(i), i < PencilRoute.maxStops, let id = stations[i] else { return }
        pins[i] = pins[i] == nil ? id : nil
        if stroke.isEmpty {
            draft = .init(orderedIDs: draft.orderedIDs, pinnedIndices: pins.keys.sorted(), generation: generation)
        }
    }

    func resize(_ length: Int) {
        guard length >= pins.count else { return }
        var shifted: [Int: UUID] = [:]
        var lower = 0
        for (offset, index) in pins.keys.sorted().enumerated() {
            let proportional = Int((Double(index * (length - 1)) / Double(count - 1)).rounded())
            let target = max(lower, min(proportional, length - pins.count + offset))
            shifted[target] = pins[index]
            lower = target + 1
        }
        pins = shifted
        count = length
    }

    func solve(on page: MusicPage, immediate: Bool = true) {
        guard map != nil, !stroke.isEmpty else { return }
        generation &+= 1
        solving = true
        if !immediate && pending != nil { return }
        pending?.cancel()
        pending = Task { [weak self, weak page] in
            if !immediate { try? await Task.sleep(for: .milliseconds(50)) }
            guard let self, !Task.isCancelled, let map = self.map else { return }
            let (stroke, count, pins, radius, version) = (self.stroke, self.count, self.pins, self.radius, self.generation)
            let result = await Task.detached(priority: .userInitiated) {
                Result { try PencilRoute.solve(stroke: stroke, stops: count, pins: pins, in: map,
                                               corridorRadius: radius, generation: version) }
            }.value
            guard !Task.isCancelled else { return }
            self.pending = nil
            if self.generation != version {
                if let page { self.solve(on: page, immediate: false) }
                return
            }
            self.solving = false
            do {
                let route = try result.get()
                self.solution = route
                self.draft = route.draft
                page?.message = nil
            } catch { page?.message = error.plainText }
        }
    }

    func nearest(_ point: SIMD2<Float>, tolerance: Float) -> UUID? {
        guard let map else { return nil }
        let cell = map.cellCoordinates(for: point)
        let r = Int(ceil(tolerance * Float(map.gridDimension)))
        var best = tolerance * tolerance
        var hit: UUID?
        for y in (cell.y-r)...(cell.y+r) {
            for x in (cell.x-r)...(cell.x+r) {
                for i in map.rowIndices(inCellX: x, cellY: y) {
                    let d = map.positions[i] - point
                    let distance = d.x*d.x + d.y*d.y
                    if distance < best { best = distance; hit = map.rows[i].id }
                }
            }
        }
        return hit
    }
}

private struct MapScale {
    var size: CGSize
    var zoom: Double
    var pan: CGSize
    var side: Double { max(1, min(size.width, size.height) * zoom) }
    func screen(_ point: SIMD2<Float>) -> CGPoint {
        CGPoint(x: size.width/2 + pan.width + (Double(point.x)-0.5)*side,
                y: size.height/2 + pan.height - (Double(point.y)-0.5)*side)
    }
    func field(_ p: CGPoint) -> SIMD2<Float> {
        SIMD2(Float((p.x-size.width/2-pan.width)/side+0.5), Float(0.5-(p.y-size.height/2-pan.height)/side))
    }
}

/// Follows the app's state by itself: the page around it is not drawn again with every song that was read.
private struct MapScanButton: View {
    @ObservedObject var state: AppState

    var body: some View {
        if state.isAnalyzingSonicLibrary {
            Button("\(musicText("cancel", "Cancel")) · \(state.sonicAnalysisCompleted)/\(max(state.sonicAnalysisTotal, state.sonicAnalysisCompleted))") {
                state.cancelSonicLibraryAnalysis()
            }.monospacedDigit()
        } else {
            Button(musicText("map.analyze", "Analyze missing tracks")) { state.scanMusicMap() }
        }
    }
}

struct SoundMapView: View {
    let workspace: MusicWorkspace
    let page: MusicPage
    let ink: WaveKReferencePalette
    var model: MapDrawing { page.drawing }
    @State private var panStart: CGSize?
    @State private var previousStroke: [SIMD2<Float>]?
    @State private var name = ""
    @State private var naming = false
    @State private var adding = false
    @State private var query = ""
    @State private var results = [Track]()
    @State private var refit = 0
    @State private var spaceDown = false
    @State private var committing = false
    /// A page of the workspace is not drawn again when the app's state changes, so it is told when an analysis begins and ends.
    @State private var isAnalyzing = false

    var body: some View {
        if let root = workspace.state?.musicRoot {
            mapPage.onReceive(root.$isAnalyzingSonicLibrary) { isAnalyzing = $0 }
        }
    }

    @ViewBuilder private var mapPage: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    Picker("", selection: $model.drawing) {
                        Text(musicText("map.draw", "Draw")).tag(true)
                        Text(musicText("map.pan", "Pan")).tag(false)
                    }.labelsHidden().segmentedSwitch(ink.terracottaLow).frame(width: 140)
                    HStack(spacing: 6) {
                        Text(musicText("map.zoom", "Zoom"))
                            .font(.caption)
                            .foregroundStyle(ink.secondaryInk.color)
                        Slider(value: $model.zoom, in: 1...10)
                            .frame(width: 84)
                            .accessibilityLabel(musicText("map.zoom", "Zoom"))
                    }
                    Divider().frame(height: 14)
                    Stepper("\(model.count)", value: Binding(get: { model.count }, set: {
                        model.resize($0); model.solve(on: page)
                    }), in: model.stopRange).monospacedDigit()
                    Button(musicText("map.add", "Add stop")) { adding = true }.popover(isPresented: $adding) { search }
                    Button(musicText("map.reverse", "Reverse")) {
                        model.reorder(Array(model.draft.orderedIDs.reversed()))
                    }.disabled(!model.canCommit)
                    Button(musicText("map.refit", "Refit")) { model.pan = .zero; model.zoom = 1; refit += 1 }
                    AccentToggle(musicText("map.literal", "Brightness × Energy"), isOn: $model.literal)
                    scanButton
                }.padding(.vertical, 3)
            }
            GeometryReader { proxy in
                let scale = MapScale(size: proxy.size, zoom: model.zoom, pan: model.pan)
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in draw(&context, scale) }
                    if let map = model.map {
                        legend(map).padding(10)
                        if let id = page.selection?.trackID, let i = map.rowIndex(for: id) {
                            loupe(map, i, scale).allowsHitTesting(false)
                        }
                    } else {
                        VStack(spacing: 10) {
                            Text(page.track?.album ?? "")
                            scanButton
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .clipped().contentShape(Rectangle())
                .overlay(Rectangle().stroke(ink.steelReference.color, lineWidth: 0.5).allowsHitTesting(false))
                .onContinuousHover { phase in
                    if case .active(let p) = phase, previousStroke == nil, panStart == nil,
                       let id = model.nearest(scale.field(p), tolerance: Float(10/scale.side)) { workspace.select(id) }
                }
                .simultaneousGesture(drag(scale))
                .quietFocusable().onKeyPress(.space, phases: [.down, .up]) { key in
                    spaceDown = key.phase == .down
                    return .handled
                }
                .onKeyPress(.escape) {
                    guard let previousStroke else { return .ignored }
                    model.stroke = previousStroke
                    self.previousStroke = nil
                    if previousStroke.isEmpty { model.install(.init(orderedIDs: [])) } else { model.solve(on: page) }
                    return .handled
                }
            }
            runningOrder
            actions
        }
        .task(id: "\(refit)-\(model.literal)-\(isAnalyzing)") {
            guard let state = workspace.state, !state.musicRoot.isAnalyzingSonicLibrary else { return }
            do {
                let basisMatchesMode = model.map?.basis.isLiteralBrightnessEnergy == model.literal
                let basis = (refit == 0 && basisMatchesMode) ? model.map?.basis : nil
                let loaded = try await LocalMapScan.build(state.database, basis: basis, literal: model.literal)
                try Task.checkCancellation()
                model.map = loaded
                if !model.stroke.isEmpty {
                    model.solve(on: page, immediate: true)
                }
            } catch SoundMapError.noCoverage { model.map = nil }
            catch { if !Task.isCancelled { page.message = error.plainText } }
        }
        .task(id: model.draft) {
            let ids = model.draft.orderedIDs
            guard !ids.isEmpty, let db = workspace.state?.database,
                  let rows = try? await db.fetchTracks(ids: ids),
                  !Task.isCancelled else { return }
            model.titles = Dictionary(rows.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })
        }
    }

    @ViewBuilder private var scanButton: some View {
        if let state = workspace.state?.musicRoot { MapScanButton(state: state) }
    }

    private var search: some View {
        VStack {
            TextField(musicText("map.add", "Add stop"), text: $query)
            List(results) { track in
                Button("\(track.displayTitle) · \(track.artistDisplay)") {
                    model.reorder(model.draft.orderedIDs + [track.id])
                    workspace.select(track.id)
                    adding = false
                }.disabled(model.draft.orderedIDs.contains(track.id) || model.draft.orderedIDs.count >= 50)
            }
        }.frame(width: 320, height: 330).padding()
        .task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
            }
            guard let db = workspace.state?.database else { return }
            let rows = try? await db.searchTracks(query: query, limit: 100)
            if !Task.isCancelled { results = rows ?? [] }
        }
    }

    private func drag(_ scale: MapScale) -> some Gesture {
        DragGesture(minimumDistance: 2).onChanged { value in
            if !model.drawing || spaceDown || panStart != nil {
                let start = panStart ?? model.pan
                panStart = start
                model.pan = CGSize(width: start.width+value.translation.width, height: start.height+value.translation.height)
            } else if model.map != nil {
                if previousStroke == nil {
                    previousStroke = model.stroke
                    model.stroke = [scale.field(value.startLocation)]
                }
                model.stroke.append(scale.field(value.location))
                model.solve(on: page, immediate: false)
            }
        }.onEnded { _ in
            if previousStroke != nil { model.solve(on: page) }
            panStart = nil
            previousStroke = nil
        }
    }

    private func legend(_ map: SoundMap) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(map.basis.isLiteralBrightnessEnergy ? musicText("map.literal", "Brightness × Energy") : musicText("map.axes", "Close together = sounds alike"))   \(map.basis.totalVarianceRetained.formatted(.percent.precision(.fractionLength(1))))")
                .help(musicText("map.axes.help", "The map squeezes many measurements of each track into two directions. The percentage shows how much of the difference between tracks it keeps."))
            Text("\(musicText("map.measured", "Measured"))  \(map.coverage.measuredCount)")
            Text("\(musicText("map.provisional", "Provisional"))  \(map.coverage.provisionalCount)")
            Text("\(musicText("map.unmapped", "Unmapped"))  \(map.coverage.unmappedCount + map.coverage.staleCount)")
        }.font(.system(size: 11, design: .monospaced)).padding(8).background(ink.instrumentPaper.color)
    }

    private func loupe(_ map: SoundMap, _ i: Int, _ scale: MapScale) -> some View {
        let point = scale.screen(map.positions[i])
        let cardWidth: Double = 226
        let margin: Double = 14
        let halfCard = cardWidth / 2
        // Prefer placing the loupe outward into open archival margin away from the route center.
        let outwardSign: Double = point.x < scale.size.width / 2 ? -1 : 1
        let preferredX = point.x + outwardSign * 172
        let centerX: Double = {
            if preferredX - halfCard >= margin && preferredX + halfCard <= scale.size.width - margin {
                return preferredX
            }
            let inwardX = point.x - outwardSign * 172
            return min(max(halfCard + margin, inwardX), max(halfCard + margin, scale.size.width - halfCard - margin))
        }()
        let center = CGPoint(x: centerX, y: min(max(62, point.y - 60), max(62, scale.size.height - 62)))
        let row = map.rows[i]
        return ZStack(alignment: .topLeading) {
            Path { p in p.move(to: point); p.addLine(to: center) }.stroke(ink.terracottaLow.color, lineWidth: 1)
            HStack(spacing: 10) {
                let hydratedMatchesRow = (page.track?.id == row.id)
                if hydratedMatchesRow, let image = page.art {
                    Image(nsImage: image).resizable().frame(width: 92, height: 92)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text((hydratedMatchesRow ? page.track?.displayTitle : nil) ?? row.artistKey).fontWeight(.semibold).lineLimit(2)
                    if let bpm = row.harmonicProfile.bpm { Text(shownNumber("%.1f BPM", bpm)) }
                    if let hz = row.centroidHz { Text(String(format: "%.0f Hz", hz)) }
                    if let dr = row.dynamicRangeDR { Text(shownNumber("DR %.1f", dr)) }
                }.font(.system(size: 11, design: .monospaced))
            }.padding(8).frame(width: 226, alignment: .leading).background(ink.instrumentPaper.color)
                .overlay(Rectangle().stroke(ink.primaryInk.color, lineWidth: 0.75)).position(center)
        }
    }

    private func draw(_ c: inout GraphicsContext, _ scale: MapScale) {
        var grid = Path()
        for i in 0...8 {
            let t = Float(i)/8
            grid.move(to: scale.screen([0,t])); grid.addLine(to: scale.screen([1,t]))
            grid.move(to: scale.screen([t,0])); grid.addLine(to: scale.screen([t,1]))
        }
        c.stroke(grid, with: .color(ink.steelReference.color.opacity(0.32)), lineWidth: 0.5)
        guard let map = model.map else { return }
        for level in map.contours {
            var path = Path()
            for points in level.polylines { path.addLines(points.map(scale.screen)) }
            c.stroke(path, with: .color(ink.prussian.color.opacity(level.isIndexContour ? 0.9 : 0.55)),
                     lineWidth: level.isIndexContour ? 1.25 : 0.75)
        }
        var points = Path()
        for coordinate in map.positions {
            let p = scale.screen(coordinate)
            if CGRect(origin: .zero, size: scale.size).contains(p) {
                points.addEllipse(in: CGRect(x: p.x-1, y: p.y-1, width: 2, height: 2))
            }
        }
        c.fill(points, with: .color(ink.primaryInk.color.opacity(0.45)))
        if let cell = map.peakCellIndex {
            let n = map.gridDimension
            let peak = SIMD2((Float(cell%n)+0.5)/Float(n), (Float(cell/n)+0.5)/Float(n))
            c.draw(Text("\(map.peakCellCount)").font(.caption.bold()).foregroundColor(ink.oxblood.color), at: scale.screen(peak), anchor: .bottom)
        }
        var pencil = Path()
        pencil.addLines(model.stroke.map(scale.screen))
        c.stroke(pencil, with: .color(ink.terracottaLow.color), lineWidth: 1)
        var line = Path()
        var connected = false
        var marks: [(CGPoint, Bool, Int)] = []
        for (i, id) in model.stations.enumerated() {
            let target = model.solution?.stops[i].stationPoint
            let snapped = id.flatMap(map.rowIndex).map { map.positions[$0] }
            guard let coord = snapped ?? target else { connected = false; continue }
            let p = scale.screen(coord)
            if let target {
                var tether = Path()
                tether.move(to: scale.screen(target)); tether.addLine(to: p)
                c.stroke(tether, with: .color(ink.steelReference.color), lineWidth: 0.75)
            }
            if connected && snapped != nil { line.addLine(to: p) } else { line.move(to: p) }
            connected = snapped != nil
            marks.append((p, connected, i))
        }
        c.stroke(line, with: .color(ink.instrumentPaper.color), lineWidth: 4.5)
        c.stroke(line, with: .color(ink.primaryInk.color), lineWidth: 2.5)
        for (p, resolved, i) in marks {
            let color = model.pins[i] != nil ? ink.celadonHigh.color : ink.primaryInk.color
            let circle = Path(ellipseIn: CGRect(x: p.x-10, y: p.y-10, width: 20, height: 20))
            c.fill(circle, with: .color(resolved ? color : ink.instrumentPaper.color))
            c.stroke(circle, with: .color(resolved ? ink.instrumentPaper.color : ink.oxblood.color), lineWidth: 1.5)
            c.draw(Text("\(i+1)").font(.caption.bold()).foregroundColor(resolved ? ink.instrumentPaper.color : ink.oxblood.color), at: p)
        }
    }

    private var runningOrder: some View {
        // Read once: a new route can be shorter than the one the rows were made for.
        let stations = model.stations
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(stations.indices), id: \.self) { index in
                    if let id = stations[index] {
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                workspace.select(id)
                            } label: {
                                Text("\(index+1)   \(model.titles[id] ?? String(id.uuidString.prefix(6)))").lineLimit(1)
                            }.buttonStyle(.plain)
                            Button(model.pins[index] != nil ? musicText("map.unpin", "Unpin") : musicText("map.pin", "Pin stop")) {
                                model.toggle(index); model.solve(on: page)
                            }.buttonStyle(.plain).foregroundStyle(ink.celadonHigh.color)
                        }
                        .frame(width: 96, alignment: .leading).padding(.vertical, 5)
                        .overlay(alignment: .top) {
                            (id == page.selection?.trackID ? ink.terracottaLow.color : ink.steelReference.color).frame(height: 1)
                        }
                        .contextMenu {
                            Button(musicText("map.remove", "Remove")) { model.reorder(model.draft.orderedIDs.filter { $0 != id }) }
                            Button(musicText("map.earlier", "Move earlier")) {
                                var ids = model.draft.orderedIDs
                                if let i = ids.firstIndex(of: id), i > 0 { ids.swapAt(i-1,i); model.reorder(ids) }
                            }
                        }
                    } else {
                        Button(musicText("map.gap", "No match · Widen")) { model.radius *= 1.5; model.solve(on: page) }
                    }
                }
            }
            .padding(.trailing, 20)
        }
        .frame(height: 54)
        .mask(
            HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 24)
            }
        )
    }

    private var actions: some View {
        let isPreviewing = workspace.isPreviewing
        let trimmedPlaylistName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack {
            Button(isPreviewing ? musicText("stop", "Stop") : musicText("map.listen", "Listen")) {
                if isPreviewing {
                    workspace.stopPreview()
                } else {
                    listen()
                }
            }
            .disabled(page.selection == nil && !isPreviewing)
            Spacer()
            if model.solution?.isApproximate == true { Text(musicText("map.approx", "Approximate route")).font(.caption) }
            Group {
                Button(musicText("map.append", "Append")) { commit(.append) }
                Button(musicText("map.save", "Save as Playlist")) { naming = true }
                    .popover(isPresented: $naming) {
                        HStack {
                            TextField(musicText("map.name", "Playlist name"), text: $name)
                                .onSubmit {
                                    guard !trimmedPlaylistName.isEmpty else { return }
                                    commit(.savePlaylist(name: trimmedPlaylistName))
                                }
                            Button(musicText("save", "Save")) {
                                commit(.savePlaylist(name: trimmedPlaylistName))
                            }
                            .disabled(trimmedPlaylistName.isEmpty)
                        }.frame(width: 300).padding()
                    }
                Button(musicText("map.play", "Play set")) { commit(.play) }.prominentButton(ink.terracottaLow)
            }.disabled(!model.canCommit || committing)
        }
    }

    private func listen() {
        guard let selection = page.selection else { return }
        workspace.stopPreview()
        workspace.preview = Task {
            defer {
                if !Task.isCancelled {
                    workspace.preview = nil
                }
            }
            do { try await workspace.audition(selection) }
            catch { if !Task.isCancelled { page.message = error.plainText } }
        }
    }

    private func commit(_ action: RouteCommit) {
        committing = true
        Task {
            defer { committing = false; naming = false }
            do {
                try await workspace.commit(model.draft, action: action)
                if case .savePlaylist = action {
                    name = ""
                }
            } catch {
                page.message = error.plainText
            }
        }
    }
}

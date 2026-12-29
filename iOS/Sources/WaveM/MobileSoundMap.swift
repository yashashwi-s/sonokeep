import SwiftUI
import SonoKeepCore
import SonoKeepAudio

private typealias MapPoint = SIMD2<Float>

struct MobileSoundMap: View {
    @ObservedObject var workspace: MobileMusicWorkspace
    let draft: RouteDraft?
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var phase
    @State private var map: SoundMap?
    @State private var stroke: [MapPoint] = []
    @State private var slots: [UUID?] = []
    @State private var pins: [Int: UUID] = [:]
    @State private var solution: PathSolution?
    private enum SoundMapToolMode: String, CaseIterable {
        case draw
        case pan
        case pin

        var next: SoundMapToolMode {
            switch self {
            case .draw: return .pan
            case .pan: return .pin
            case .pin: return .draw
            }
        }
    }

    @State private var length = 12
    @State private var radius = PencilRoute.defaultCorridorRadius
    @State private var toolMode: SoundMapToolMode = UIDevice.current.userInterfaceIdiom != .pad ? .draw : .pan
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    @State private var focus: UUID?
    @State private var hoverLocation: CGPoint?
    @State private var hoveredTrackID: UUID?
    @State private var expanded = false
    @State private var choosing = false
    @State private var saving = false
    @State private var name = ""
    /// What Append and Save did. The queue and the playlists are not on this page.
    @State private var answer: String?
    @State private var loading = true
    @State private var scan: Task<Void, Never>?
    @State private var scanDone = 0
    @State private var scanTotal = 0
    @State private var scanWait: SoundMapScanWait?
    @State private var revision: UInt64 = 0
    @State private var solve: Task<Void, Never>?
    @State private var solving = false
    @State private var lastSolve = 0.0
    @State private var missing = 0
    @State private var playing: UUID?
    @State private var auditionTask: Task<Void, Never>?
    @State private var auditionGeneration: UInt64 = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var loadGeneration: UInt64 = 0
    private var ink: WaveKReferencePalette { theme.instrument }
    private var ids: [UUID] { slots.compactMap { $0 } }
    private var store: MobileLibraryStore { workspace.store }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 720
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                              : AnyLayout(VStackLayout(spacing: 8))
            layout {
                VStack(spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            toolModePicker
                            refitMenu
                            zoomStepperControl
                        }
                        VStack(spacing: 4) {
                            toolModePicker
                            HStack(spacing: 8) {
                                refitMenu
                                Spacer()
                                zoomStepperControl
                            }
                        }
                    }
                    if let map {
                        field(map)
                        Text("\(map.basis.xAxis.label)  ×  \(map.basis.yAxis.label)  ·  " +
                             map.basis.totalVarianceRetained.formatted(.percent.precision(.fractionLength(0))))
                            .font(.caption.monospacedDigit())
                    } else if loading { ProgressView() }
                    else {
                        Text(store.tracks.isEmpty ? String(localized: "Songs you sync or import will appear here.") : wm("map.empty"))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: wide ? nil : min(proxy.size.width + 72, proxy.size.height * (voiceOver ? 0.22 : 0.53)))
                runningOrder(wide: wide).frame(width: wide ? min(380, proxy.size.width * 0.43) : nil)
            }
        }
        .interactiveDismissDisabled(true)
        .task {
            if let draft, slots.isEmpty {
                slots = draft.orderedIDs.map(Optional.some)
                pins = Dictionary(draft.pinnedIndices.filter { draft.orderedIDs.indices.contains($0) }
                    .map { ($0, draft.orderedIDs[$0]) }, uniquingKeysWith: { first, _ in first })
                // The songs that came along are pinned, and a line needs a stop for each of them.
                length = max(2, slots.count)
            }
            if map == nil { triggerLoad() }
        }
        .onDisappear {
            scan?.cancel()
            solve?.cancel()
            loadTask?.cancel()
            loadTask = nil
            auditionGeneration &+= 1
            auditionTask?.cancel()
            auditionTask = nil
            playing = nil
            workspace.stopListening()
        }
        .onChange(of: slots) { _, _ in answer = nil }
        .onChange(of: phase) { _, value in
            if value != .active {
                auditionGeneration &+= 1
                auditionTask?.cancel()
                auditionTask = nil
                playing = nil
            }
        }
        .sheet(isPresented: $choosing) { chooser }
        .alert(wm("map.save"), isPresented: $saving) {
            TextField(wm("name"), text: $name)
            Button(wm("save")) { commit(.savePlaylist(name: name)) }
            Button(wm("cancel"), role: .cancel) {}
        }
    }

    private var toolModePicker: some View {
        Picker(wm("map.title"), selection: $toolMode) {
            Text(wm("map.draw")).tag(SoundMapToolMode.draw)
            Text(wm("map.pan")).tag(SoundMapToolMode.pan)
            Text(wm("map.pin")).tag(SoundMapToolMode.pin)
        }.pickerStyle(.segmented)
    }

    private var refitMenu: some View {
        Menu {
            Button(wm("reset")) { zoom = 1; pan = .zero }
            Button(wm("map.refit")) { triggerLoad(refit: true) }
            Button(wm("map.literal")) { triggerLoad(literal: true) }
        } label: { Image(systemName: "scope").frame(width: 44, height: 44) }
            .accessibilityLabel(wm("map.refit"))
    }

    private var zoomStepperControl: some View {
        HStack(spacing: 6) {
            Text("×\(Int(zoom))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(ink.secondaryInk.color)
            Stepper("×\(Int(zoom))", value: $zoom, in: 1...12)
                .labelsHidden()
        }
    }

    nonisolated static func isChooserEligibleTrack(_ track: Track) -> Bool {
        !track.isSkippedInAutomation && !track.isOffline && !track.isCorrupt
    }

    private var chooser: some View {
        MobileSongPickerSheet(
            title: LocalizedStringKey(wm("map.add")),
            tracks: store.tracks,
            tracksVersion: store.searchIndexVersion,
            excludedTrackIDs: Set(ids),
            includeTrack: { Self.isChooserEligibleTrack($0) },
            onSelect: { row in
                edit { $0.append(row.id) }
                focus = row.id
                workspace.select(row.id)
                choosing = false
            },
            onCancel: { choosing = false }
        )
    }

    private func field(_ map: SoundMap) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let edge = max(1, min(size.width, size.height) - 16) * zoom
            let origin = CGPoint(x: (size.width-edge)/2 + pan.width, y: (size.height-edge)/2 + pan.height)
            ZStack(alignment: .topLeading) {
                MapPrint(map: map, stroke: stroke, solution: solution, pins: pins, slots: slots,
                         origin: origin, edge: edge, ink: ink, solving: solving)
                if let activeID = hoveredTrackID ?? focus, let track = store.track(by: activeID), let index = map.rowIndex(for: activeID) {
                    let row = map.rows[index]
                    let point = map.positions[index]
                    HStack {
                        MobileArtworkImage(artworkHash: track.artworkHash, trackFilePath: nil, size: 60,
                                           cornerRadius: 0, cache: store.artworkCache, showsBorder: false)
                        VStack(alignment: .leading) {
                            Text(track.displayTitle).bold().lineLimit(1)
                            if let bpm = row.harmonicProfile.bpm { Text(shownNumber("%.1f BPM", bpm)) }
                            if let hz = row.centroidHz { Text(String(format: "%.0f Hz", hz)) }
                            if hoveredTrackID != nil {
                                Text(wm("map." + toolMode.rawValue))
                                    .foregroundStyle(ink.prussian.color)
                            }
                        }.font(.caption.monospacedDigit())
                    }.padding(6).background(ink.instrumentPaper.color)
                        .overlay(Rectangle().stroke(ink.secondaryInk.color.opacity(0.45), lineWidth: 0.5))
                        .frame(maxWidth: 204)
                        .offset(x: min(max(0, origin.x + Double(point.x)*edge - 102), max(0, size.width - 204)),
                                y: origin.y + Double(1-point.y)*edge > size.height/2 ? 0 : max(0, size.height-88))
                        .allowsHitTesting(false)
                }
                if let hoverLocation {
                    Circle()
                        .stroke(ink.prussian.color, lineWidth: 1.25)
                        .frame(width: 18, height: 18)
                        .position(hoverLocation)
                        .allowsHitTesting(false)
                }
                MapInput { location, delta, pencil, began, ended, cancelled in
                    if toolMode == .pan && !pencil {
                        guard !cancelled else { return }
                        pan.width += delta.width
                        pan.height += delta.height
                        return
                    }
                    let p = MapPoint(Float(max(0, min(1, (location.x - origin.x) / edge))),
                                     Float(max(0, min(1, 1 - (location.y - origin.y) / edge))))
                    let nearest = nearestTrackID(in: map, at: p)
                    if toolMode == .pin {
                        guard !cancelled else { return }
                        focus = nearest
                        if ended, let nearest {
                            workspace.select(nearest)
                            if let existingIndex = slots.firstIndex(of: nearest) {
                                if pins[existingIndex] == nil { pins[existingIndex] = nearest }
                                else { pins[existingIndex] = nil }
                            } else if slots.count < 50 {
                                let newIndex = slots.count
                                slots.append(nearest)
                                pins[newIndex] = nearest
                                length = max(length, slots.count)
                            }
                            MobileHaptics.selectionConfirmed()
                        }
                        return
                    }
                    if cancelled {
                        if !stroke.isEmpty { resolve(final: true) }
                        return
                    }
                    if began { stroke = [] }
                    stroke.append(p)
                    focus = nearest
                    if ended, let nearest { workspace.select(nearest) }
                    resolve(final: ended)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverLocation = location
                    let p = MapPoint(Float(max(0, min(1, (location.x - origin.x) / edge))),
                                     Float(max(0, min(1, 1 - (location.y - origin.y) / edge))))
                    hoveredTrackID = nearestTrackID(in: map, at: p)
                case .ended:
                    hoverLocation = nil
                    hoveredTrackID = nil
                }
            }
            .modifier(SoundMapPencilSqueezeModifier {
                toolMode = toolMode.next
                MobileHaptics.selectionConfirmed()
            })
            .clipped()
        }.accessibilityHidden(true)
    }

    private func nearestTrackID(in map: SoundMap, at point: MapPoint) -> UUID? {
        let cell = map.cellCoordinates(for: point)
        var best: Float = .infinity
        var nearest: UUID?
        for x in (cell.x - 5)...(cell.x + 5) {
            for y in (cell.y - 5)...(cell.y + 5) {
                for index in map.rowIndices(inCellX: x, cellY: y) {
                    let d = map.positions[index] - point
                    let distance = d.x * d.x + d.y * d.y
                    if distance < best {
                        best = distance
                        nearest = map.rows[index].id
                    }
                }
            }
        }
        return nearest
    }

    private func runningOrder(wide: Bool) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(wm("map.order") + " · \(ids.count)") { expanded.toggle() }.buttonStyle(MobileTextButtonStyle())
                    Spacer()
                    Button(wm("map.add")) { choosing = true }.buttonStyle(MobileTextButtonStyle())
                        .disabled(slots.count >= 50 || store.isEmpty)
                }
                if let map {
                    Text(wm("map.coverage") + "  \(map.coverage.measuredCount) / \(map.coverage.provisionalCount) / \(missing)")
                        .font(.caption.monospacedDigit())
                    Stepper(countText(length, "song"), value: $length, in: max(2, (pins.keys.max() ?? 0)+1)...50)
                        .onChange(of: length) { _, _ in resolve(final: true) }
                    if solution?.isApproximate == true { Text(wm("map.approx")).font(.caption) }
                }
                if scan != nil {
                    ProgressView(value: Double(min(scanDone, scanTotal)), total: Double(max(1, scanTotal)))
                    if let scanWait { Text(scanWait.text).font(.caption) }
                    Button(wm("cancel") + " · \(scanDone) / \(scanTotal)") {
                        scan?.cancel()
                        // The songs measured so far are kept, so they belong on the map.
                        triggerLoad()
                    }
                        .buttonStyle(MobileTextButtonStyle())
                } else if missing > 0 {
                    Button(wm("map.analyze")) { startScan() }.buttonStyle(MobileTextButtonStyle())
                }
                if map != nil, slots.isEmpty {
                    Text(wm("map.hint")).font(.subheadline)
                }
                if !slots.isEmpty {
                    ViewThatFits {
                        HStack { commitActions }
                        VStack(alignment: .leading) { commitActions }
                    }.disabled(solving || slots.contains(nil))
                    if let answer { Text(answer).font(.callout) }
                    Button(wm("map.reverse")) { edit { $0.reverse() } }.buttonStyle(MobileTextButtonStyle())
                }
                ForEach(slots.indices, id: \.self) { i in
                    // A new route can be shorter than the one the rows were made for.
                    if slots.indices.contains(i), wide || expanded || voiceOver || i < 3 {
                        if let id = slots[i], let row = store.track(by: id) { station(i, row) }
                        else {
                            Button("\(i+1) · " + wm("map.gap")) { radius *= 1.5; resolve(final: true) }
                                .buttonStyle(MobileTextButtonStyle())
                        }
                        Divider()
                    }
                }
            }
        }
    }

    @ViewBuilder private var commitActions: some View {
        Button(wm("play")) { commit(.play) }.buttonStyle(MobileTextButtonStyle())
        Button(wm("map.append")) { commit(.append) }.buttonStyle(MobileTextButtonStyle())
        Button(wm("map.save")) { saving = true }.buttonStyle(MobileTextButtonStyle())
    }

    private func station(_ i: Int, _ row: Track) -> some View {
        HStack {
            Button {
                workspace.select(row.id)
                focus = row.id
                if pins[i] == nil { pins[i] = row.id } else { pins[i] = nil }
                length = max(length, i+1)
            } label: {
                VStack(alignment: .leading) {
                    Text("\(i+1)   " + row.displayTitle).bold(pins[i] != nil)
                    if let transition = solution?.transitions.first(where: { $0.toTrackID == row.id }) {
                        Text(transition.harmonicTransition.reason).font(.caption)
                    }
                    if pins[i] != nil { Image(systemName: "pin.fill") }
                }.frame(minHeight: 44)
            }.accessibilityHint(wm("map.pin"))
            Spacer()
            Button {
                workspace.select(row.id)
                if playing == row.id {
                    auditionGeneration &+= 1
                    auditionTask?.cancel()
                    auditionTask = nil
                    workspace.stopListening()
                    playing = nil
                } else {
                    auditionGeneration &+= 1
                    let generation = auditionGeneration
                    auditionTask?.cancel()
                    playing = row.id
                    auditionTask = Task {
                        defer {
                            if auditionGeneration == generation {
                                playing = nil
                                auditionTask = nil
                            }
                        }
                        do {
                            try await workspace.audition(
                                MusicSelection(libraryID: store.musicLibraryID, trackID: row.id),
                                onLoss: {
                                    if auditionGeneration == generation {
                                        playing = nil
                                    }
                                }
                            )
                            try await Task.sleep(for: .seconds(6))
                        } catch is CancellationError {
                            return
                        } catch {
                            if auditionGeneration == generation {
                                workspace.error = error.plainText
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: playing == row.id ? "stop.fill" : "ear").frame(width: 44, height: 44)
            }.accessibilityLabel(wm("map.listen"))
            Menu {
                Button(wm("map.earlier")) { move(row, at: i, by: -1) }.disabled(i == 0)
                Button(wm("map.later")) { move(row, at: i, by: 1) }.disabled(i+1 >= slots.count)
                Button(wm("remove")) { remove(row, at: i) }
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.accessibilityLabel(wm("edit"))
        }
    }

    /// The route can be worked out again while the menu is open. Then the place belongs to another song, or to none.
    private func move(_ row: Track, at i: Int, by offset: Int) {
        guard slots.indices.contains(i), slots.indices.contains(i + offset), slots[i] == row.id else { return }
        edit { $0.swapAt(i, i + offset) }
    }

    private func remove(_ row: Track, at i: Int) {
        guard slots.indices.contains(i), slots[i] == row.id else { return }
        edit { $0.remove(at: i) }
    }

    private func edit(_ change: (inout [UUID?]) -> Void) {
        revision &+= 1
        solve?.cancel()
        solving = false
        change(&slots)
        solution = nil
        pins = [:]
        for (i, id) in slots.enumerated() { pins[i] = id }
        length = max(2, slots.count)
        stroke = ids.compactMap { id in map.flatMap { m in m.rowIndex(for: id).map { m.positions[$0] } } }
    }

    private func commit(_ action: RouteCommit) {
        let draft = RouteDraft(orderedIDs: ids, pinnedIndices: pins.keys.sorted(), generation: revision)
        answer = nil
        workspace.perform {
            try await workspace.commit(draft, action: action)
            // A new line may have been drawn meanwhile.
            guard draft.orderedIDs == ids else { return }
            answer = Self.answer(to: action, songs: draft.orderedIDs.count)
        }
    }

    static func answer(to action: RouteCommit, songs: Int) -> String? {
        switch action {
        case .play:
            return nil
        case .append:
            return String(localized: "Added \(countText(songs, "track")) to the queue")
        case .savePlaylist(let name):
            let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let shown = typed.isEmpty ? String(localized: "Untitled Playlist") : typed
            return String(localized: "Saved “\(shown)” in Playlists.")
        }
    }

    private func resolve(final: Bool) {
        guard let map, !stroke.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard final || now - lastSolve >= 0.05 else { return }
        lastSolve = now
        revision &+= 1
        solve?.cancel()
        solving = true
        let generation = revision
        let points = stroke, fixed = pins, count = length, corridor = radius
        solve = Task {
            let worker = Task.detached(priority: .userInitiated) {
                try PencilRoute.solve(stroke: points, stops: count, pins: fixed, in: map,
                                      corridorRadius: corridor, generation: generation)
            }
            defer { if revision == generation { solving = false } }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard revision == generation, !Task.isCancelled else { return }
                solution = result
                slots = result.stops.map(\.trackID)
            } catch { if final && revision == generation && !Task.isCancelled { workspace.error = error.plainText } }
        }
    }

    private func triggerLoad(refit: Bool = false, literal: Bool = false) {
        loadTask?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration
        loadTask = Task {
            await load(refit: refit, literal: literal, generation: generation)
        }
    }

    private func load(refit: Bool = false, literal: Bool = false, generation: UInt64) async {
        loading = true
        defer {
            if loadGeneration == generation {
                loading = false
                loadTask = nil
            }
        }
        let db = store.database, basis = refit ? nil : map?.basis
        do {
            let worker = Task.detached(priority: .userInitiated) {
                var rows: [MapRow] = []
                while true {
                    try Task.checkCancellation()
                    let page = try await db.mapRows(afterID: rows.last?.id, limit: 512)
                    rows += page
                    if page.count < 512 { break }
                }
                return try literal ? SoundMapBuilder.buildLiteralBrightnessEnergy(rows) : SoundMapBuilder.build(rows, basis: basis)
            }
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, loadGeneration == generation else { return }
            map = result
            missing = result.coverage.totalTracks - result.coverage.mappedCount
            focus = workspace.selection?.trackID
        } catch is CancellationError {
            return
        } catch SoundMapError.noCoverage {
            if loadGeneration == generation { missing = store.tracks.count }
        } catch {
            if !Task.isCancelled, loadGeneration == generation {
                workspace.error = error.plainText
            }
        }
    }

    private func startScan() {
        guard !store.musicScanInProgress else { workspace.error = wm("busy"); return }
        store.musicScanInProgress = true
        scanDone = 0
        scanTotal = missing
        let networkSourceIDs = Set(store.sources.filter(\.isNetwork).map(\.id))
        scan = Task {
            defer { store.musicScanInProgress = false; scan = nil; scanWait = nil }
            let analyzer = SonicAnalysisEngine()
            let db = store.database
            let active = workspace.selection?.trackID
            let libraryTracks = store.tracks
            let currentMap = map
            let candidateWorker = Task.detached(priority: .userInitiated) {
                Self.scanCandidates(tracks: libraryTracks, map: currentMap, activeTrackID: active)
            }
            let candidates = await withTaskCancellationHandler {
                await candidateWorker.value
            } onCancel: {
                candidateWorker.cancel()
            }
            guard !Task.isCancelled else { return }
            scanTotal = candidates.count
            do {
                for row in candidates {
                    // Control Center or a short look at another app must not end this.
                    await MobileBackgroundWork.waitUntilForeground()
                    try Task.checkCancellation()
                    defer { scanDone += 1 }
                    while let wait = SoundMapScanWait(
                        thermalState: ProcessInfo.processInfo.thermalState,
                        isLoopOn: workspace.player.engine.isEngineLoopArmed
                    ) {
                        if scanWait != wait { scanWait = wait }
                        try await Task.sleep(for: .seconds(1))
                    }
                    if scanWait != nil { scanWait = nil }
                    guard row.sourceID.map({ !networkSourceIDs.contains($0) }) ?? true else { continue }
                    let readableLocally = await Task.detached(priority: .utility) { row.canListenLocally }.value
                    guard readableLocally else { continue }
                    let rev = MapMeasurementWriter.TrackRevision.resolve(for: row)
                    guard let value = try? await analyzer.analyzeWithMapMeasurement(track: row),
                          let fresh = try await db.fetchTrack(id: row.id), fresh.filePath == row.filePath,
                          MapMeasurementWriter.TrackRevision.resolve(for: fresh) == rev else { continue }
                    try Task.checkCancellation()
                    guard try await MapMeasurementWriter.persistIfRevisionMatches(value.measurement, for: fresh, to: db) != nil else { continue }
                    try await db.upsertSonicFeatures(SonicFeaturesRecord(trackID: row.id, vector: value.result.vector.toBytes(),
                                                                        bpm: value.result.measuredBPM,
                                                                        energy: Double(value.result.vector.values[22]),
                                                                        brightness: Double(value.result.vector.values[12])))
                    await Task.yield()
                }
            } catch is CancellationError { return }
            catch { workspace.error = error.plainText }
            triggerLoad()
        }
    }

    nonisolated static func scanCandidates(
        tracks: [Track],
        map: SoundMap?,
        activeTrackID: UUID?
    ) -> [Track] {
        var mappedIDs: Set<UUID> = []
        if let map {
            mappedIDs.reserveCapacity(map.rows.count)
            for index in map.rows.indices {
                if (index & 0xFF) == 0 && Task.isCancelled { return [] }
                mappedIDs.insert(map.rows[index].trackID)
            }
        }
        var activeMatches: [Track] = []
        var others: [Track] = []
        others.reserveCapacity(max(0, tracks.count - mappedIDs.count))
        for index in tracks.indices {
            if (index & 0xFF) == 0 && Task.isCancelled { return [] }
            let track = tracks[index]
            if !mappedIDs.isEmpty, mappedIDs.contains(track.id) { continue }
            if let activeTrackID, track.id == activeTrackID {
                activeMatches.append(track)
            } else {
                others.append(track)
            }
        }
        if activeMatches.isEmpty {
            return others
        }
        activeMatches.append(contentsOf: others)
        return activeMatches
    }
}

/// Why the measuring of songs stands still. Without a word it looks as if it hung.
enum SoundMapScanWait: Equatable {
    case deviceIsHot
    case loopIsOn

    init?(thermalState: ProcessInfo.ThermalState, isLoopOn: Bool) {
        if thermalState == .serious || thermalState == .critical {
            self = .deviceIsHot
        } else if isLoopOn {
            self = .loopIsOn
        } else {
            return nil
        }
    }

    var text: String {
        switch self {
        case .deviceIsHot: String(localized: "Waiting until the device has cooled down.")
        case .loopIsOn: String(localized: "Waiting until the repeated passage is switched off.")
        }
    }
}

/// Contours and the dot of every song. A layer of its own: a line being drawn changes with every touch, and with a large
/// library these dots were all drawn again each time.
private struct MapField: View, Equatable {
    let map: SoundMap
    let origin: CGPoint
    let edge: CGFloat
    let ink: WaveKReferencePalette

    var body: some View {
        Canvas { context, size in
            func project(_ point: MapPoint) -> CGPoint {
                CGPoint(x: origin.x + Double(point.x)*edge, y: origin.y + Double(1-point.y)*edge)
            }
            var minor = Path(), major = Path()
            for contour in map.contours {
                for line in contour.polylines {
                    if contour.isIndexContour { major.addLines(line.map(project)) }
                    else { minor.addLines(line.map(project)) }
                }
            }
            context.stroke(minor, with: .color(ink.steelReference.color), lineWidth: 0.75)
            context.stroke(major, with: .color(ink.prussian.color), lineWidth: 1.25)
            var dots = Path()
            let bounds = CGRect(origin: .zero, size: size)
            for point in map.positions {
                let p = project(point)
                if bounds.contains(p) { dots.addEllipse(in: CGRect(x: p.x-1, y: p.y-1, width: 2, height: 2)) }
            }
            context.fill(dots, with: .color(ink.secondaryInk.color))
        }
    }
}

private struct MapPrint: View {
    let map: SoundMap
    let stroke: [MapPoint]
    let solution: PathSolution?
    let pins: [Int: UUID]
    let slots: [UUID?]
    let origin: CGPoint
    let edge: CGFloat
    let ink: WaveKReferencePalette
    let solving: Bool

    private func project(_ point: MapPoint) -> CGPoint {
        CGPoint(x: origin.x + Double(point.x)*edge, y: origin.y + Double(1-point.y)*edge)
    }

    var body: some View {
        ZStack {
            MapField(map: map, origin: origin, edge: edge, ink: ink).equatable()
            route
        }
    }

    private var route: some View {
        Canvas { context, _ in
            var path = Path()
            path.addLines(stroke.map(project))
            context.stroke(path, with: .color(ink.instrumentPaper.color), lineWidth: 4.5)
            context.stroke(path, with: .color(ink.primaryInk.color), lineWidth: 2.5)
            context.opacity = solving ? 0.4 : 1
            for (i, id) in slots.enumerated() {
                guard let id, let index = map.rowIndex(for: id) else {
                    if let solution, solution.stops.indices.contains(i) {
                        let p = project(solution.stops[i].stationPoint)
                        context.stroke(Path(ellipseIn: CGRect(x: p.x-5,y: p.y-5,width: 10,height: 10)),
                                       with: .color(ink.oxblood.color), lineWidth: 1.5)
                    }
                    continue
                }
                let p = project(map.positions[index])
                let rect = CGRect(x: p.x-10, y: p.y-10, width: 20, height: 20)
                context.fill(pins[i] == nil ? Path(ellipseIn: rect) : Path(rect),
                             with: .color(pins[i] == nil ? ink.terracottaLow.color : ink.celadonHigh.color))
                context.draw(Text(String(i+1)).font(.caption2.bold()).foregroundColor(ink.instrumentPaper.color), at: p)
            }
        }
    }
}

private struct MapInput: UIViewRepresentable {
    let sample: (CGPoint, CGSize, Bool, Bool, Bool, Bool) -> Void
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) { view.sample = sample }
    final class Surface: UIView {
        var sample: ((CGPoint, CGSize, Bool, Bool, Bool, Bool) -> Void)?
        private func record(_ touches: Set<UITouch>, began: Bool = false, ended: Bool = false, cancelled: Bool = false) {
            guard let touch = touches.first else { return }
            let point = touch.location(in: self), prior = touch.previousLocation(in: self)
            sample?(point, CGSize(width: point.x - prior.x, height: point.y - prior.y), touch.type == .pencil, began, ended, cancelled)
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { record(touches, began: true) }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { record(touches) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { record(touches, ended: true) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { record(touches, ended: true, cancelled: true) }
    }
}

private struct SoundMapPencilSqueezeModifier: ViewModifier {
    let onSqueeze: () -> Void

    func body(content: Content) -> some View {
        #if canImport(UIKit)
        if #available(iOS 17.5, *) {
            content.onPencilSqueeze { phase in
                if case .ended = phase {
                    onSqueeze()
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

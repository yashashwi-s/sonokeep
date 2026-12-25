import SwiftUI
import SonoKeepCore
import SonoKeepAudio

struct MobileListeningFlightView: View {
    @ObservedObject var room: MobileListeningFlightCoordinator
    let done: () -> Void
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var phase
    @State private var tool: Instrument = .compare
    @State private var key: String?
    @State private var front = false
    @State private var keeping: Task<Void, Never>?
    @State private var scrub: Double?
    @State private var isShown = false
    private var palette: WaveKReferencePalette { theme.instrument }

    private enum Instrument: String, CaseIterable {
        case compare, waveform, eq, sleeve, reel, atlas, dial
        var label: String { wm("flight." + rawValue) }
    }

    var body: some View {
        GeometryReader { size in
            let wide = size.size.width >= 720 && !type.isAccessibilitySize
            let width = wide ? (size.size.width - 52) * 0.46 : size.size.width - 40
            let edge = max(44, min(type.isAccessibilitySize ? 64 : size.size.height < 650 ? 112 : 164, (width - 12) / 2))
            ScrollView {
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                                  : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                VStack(alignment: .leading, spacing: 16) {
                    header
                    layout {
                        VStack(alignment: .leading, spacing: 12) {
                            if let error = room.error { Text(error).foregroundStyle(palette.oxblood.color) }
                            if let pack = room.pack {
                                transport(pack, edge: edge)
                            } else if room.phase == .failed {
                                Button(wm("retry")) { Task { await room.prepare() } }.buttonStyle(.bordered)
                            } else {
                                ProgressView(wm("flight.preparing")).frame(maxWidth: .infinity, minHeight: edge)
                            }
                        }.frame(width: max(1, width), alignment: .leading)
                        if let pack = room.pack {
                            VStack(alignment: .leading, spacing: 12) {
                                Picker(wm("instruments"), selection: $tool) {
                                    ForEach(Instrument.allCases, id: \.self) { Text($0.label).tag($0) }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .buttonStyle(.bordered)
                                .accessibilityLabel(wm("instruments"))
                                instrument(pack)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.padding(20)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { keepBar }
        .background(palette.instrumentPaper.color)
        .foregroundStyle(palette.primaryInk.color).tint(palette.terracottaLow.color)
        .task {
            isShown = true
            await room.prepare()
        }
        .onChange(of: room.phase) { _, value in
            // The page of the tab that was just left emptied the room for this one too.
            if value == .idle, isShown { Task { await room.prepare() } }
        }
        .onChange(of: tool) { _, value in if value != .eq { room.gain = 0; room.bypass = false } }
        .onChange(of: phase) { _, value in
            // Pulling down Control Center to change the volume must not stop the sample songs.
            if value == .background && room.phase != .keeping {
                room.stop()
            }
        }
        .onDisappear {
            isShown = false
            keeping?.cancel()
            room.cancel()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(wm("flight.title")).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Button(wm("done")) {
                    isShown = false
                    keeping?.cancel()
                    room.cancel()
                    done()
                }
                    .buttonStyle(.bordered)
            }
            Text(wm("flight.count")).font(.subheadline).foregroundStyle(palette.secondaryInk.color)
        }
    }

    /// The one decision on this screen stays in reach while the content scrolls behind it.
    private var keepBar: some View {
        VStack(spacing: 0) {
            Divider()
            Group {
                if room.phase == .keeping {
                    keepProgress
                } else {
                    Button {
                        keeping = Task {
                            await room.keep()
                            if room.phase == .kept { done() }
                        }
                    } label: {
                        Text(wm("flight.keep")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(room.pack == nil || room.starting)
                }
            }
            .controlSize(.large)
            .frame(maxWidth: 480)
            .padding(.horizontal, 20)
            .padding(.top, 10)
            Text("To remove them later, open Songs, tap Select, mark them and choose “Remove from Device”.")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk.color)
                .multilineTextAlignment(.center)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // the page behind must stay in sight
                .frame(maxWidth: 480)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity)
        .background(palette.instrumentPaper.color)
    }

    @ViewBuilder
    private var keepProgress: some View {
        if let step = room.keepStep {
            ImportProgressRow(
                text: String(localized: "Importing \(step.song) of \(step.total)"),
                fraction: Double(step.song - 1) / Double(max(1, step.total)),
                onStop: { keeping?.cancel() }
            )
        } else {
            ImportProgressRow(text: String(localized: "Preparing import"), onStop: { keeping?.cancel() })
        }
    }

    private func cover(_ pack: ListeningFlight, id: UUID, size: CGFloat) -> some View {
        Group {
            if let hash = pack.tracks.first(where: { $0.id == id })?.artworkHash,
               let data = pack.artwork[hash], let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
            }
        }.frame(width: size, height: size)
    }

    @ViewBuilder private func transport(_ pack: ListeningFlight, edge: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach([pack.pair.a, pack.pair.b], id: \.self) { id in
                Button {
                    Task { await room.choose(id) }
                } label: {
                    VStack(spacing: 6) {
                        cover(pack, id: id, size: edge)
                        Text(id == pack.pair.a ? wm("flight.original") : wm("flight.remaster")).bold()
                        Rectangle().fill(room.selected == id ? palette.terracottaLow.color : palette.secondaryInk.color.opacity(0.25))
                            .frame(height: room.selected == id ? 3 : 1).frame(height: 3)
                    }.frame(width: edge)
                }
                .accessibilityAddTraits(room.selected == id ? .isSelected : [])
                .disabled(room.starting)
            }
        }.frame(maxWidth: .infinity)
        if room.isPair {
            Text(wm("flight.intro"))
            spectral(pack, ids: [pack.pair.a, pack.pair.b])
        } else {
            Button(wm("flight.return")) { Task { await room.choose(pack.pair.a) } }.buttonStyle(.bordered)
        }
        Button {
            Task { await room.toggle() }
        } label: {
            let label = room.phase == .listening ? wm("pause") : room.position >= room.duration ? wm("flight.replay")
                : room.isPair ? wm("flight.play") : wm("play") + " " + (room.track?.title ?? "")
            Text(label).bold().frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(palette.instrumentPaper.color).background(palette.primaryInk.color)
        }.disabled(room.starting || room.phase == .keeping)
        if room.isPair {
            Toggle(wm("flight.repeat"), isOn: $room.repeating).frame(minHeight: 44)
            Button(wm("flight.album")) { Task { await room.choose(pack.pair.a, play: true, album: true) } }
                .buttonStyle(.bordered)
        }
        if let chamber = pack.catalogue.first(where: { $0.key == "np.01" }) {
            Button { Task { await room.choose(chamber.trackID); tool = .sleeve } } label: {
                HStack { cover(pack, id: chamber.trackID, size: 44); Text(wm("flight.chamber")) }
            }
        }
    }

    private func spectral(_ pack: ListeningFlight, ids: [UUID]) -> some View {
        let duration = max(0.001, room.duration)
        let fraction = (scrub ?? room.position) / duration
        return GeometryReader { proxy in
            VStack(spacing: 2) {
                ForEach(ids, id: \.self) { id in
                    if let envelope = ids.count == 1 ? pack.envelopes[id] : pack.comparisonEnvelopes[id] {
                        MusicSpectralStrip(envelope: envelope, fallback: [], progress: fraction,
                                           loupe: scrub != nil, alignment: id == pack.pair.b ? room.alignment : nil)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                scrub = duration * max(0, min(1, value.location.x / max(1, proxy.size.width)))
            }.onEnded { _ in room.seek(scrub ?? room.position); scrub = nil })
        }
        .frame(height: ids.count == 1 ? 108 : 48)
        .accessibilityElement().accessibilityLabel(wm("flight.waveform"))
        .accessibilityValue(shownNumber("%.2f s", fraction * duration))
        .accessibilityAdjustableAction { room.seek(room.position + ($0 == .increment ? 0.25 : -0.25)) }
    }

    private func difference(_ label: String, _ value: Double, unit: String) -> some View {
        LabeledContent(label) { Text(shownNumber("%+.1f", value) + unit).monospacedDigit() }
    }

    @ViewBuilder private func instrument(_ pack: ListeningFlight) -> some View {
        if let track = room.track {
            Text(track.title).font(.headline)
            switch tool {
            case .compare:
                if room.isPair {
                    Text(wm("flight.delta")).font(.subheadline).foregroundStyle(palette.secondaryInk.color)
                    difference(NSLocalizedString("Loudness", comment: ""), pack.diff.deltaIntegratedLU, unit: " LU")
                    difference(wm("flight.range"), pack.diff.deltaDynamicRangeDR, unit: " dB")
                    difference(NSLocalizedString("True Peak", comment: ""), pack.diff.deltaTruePeakDB, unit: " dB")
                    if !pack.alignment.isReliable {
                        Text(wm("flight.alignment"))
                        Stepper(String(format: "%+.0f ms", room.manualOffset * 1000), value: $room.manualOffset,
                                in: -0.5...0.5, step: 0.001).onChange(of: room.manualOffset) { _, _ in room.seek(room.position) }
                    }
                } else {
                    Button(wm("flight.return")) { Task { await room.choose(pack.pair.a) } }.buttonStyle(.bordered)
                }
            case .waveform:
                spectral(pack, ids: [track.id])
                HStack {
                    Button("−250 ms") { room.seek(room.position - 0.25) }.keyboardShortcut(.leftArrow, modifiers: [])
                    Spacer()
                    Text(shownNumber("%.1f s", room.position)).monospacedDigit()
                    Spacer()
                    Button("+250 ms") { room.seek(room.position + 0.25) }.keyboardShortcut(.rightArrow, modifiers: [])
                }.frame(minHeight: 44).buttonStyle(.bordered)
            case .eq:
                Text(shownNumber("1 kHz · Q 1 · %+.1f dB", room.gain)).monospacedDigit()
                Slider(value: $room.gain, in: -12...12, step: 0.5).accessibilityLabel("1 kHz")
                Toggle(wm("flight.bypass"), isOn: $room.bypass)
                Button(wm("reset")) { room.gain = 0; room.bypass = false }.buttonStyle(.bordered)
            case .sleeve:
                Button(front ? wm("flight.sleeve") : wm("flight.front")) { front.toggle() }.buttonStyle(.bordered)
                if front { cover(pack, id: track.id, size: 168) }
                else {
                    let rows = pack.tracks.filter { $0.album == track.album }
                    let doc = AlbumLinerDocument.build(albumTitle: track.album, albumArtist: track.artistDisplay, tracks: rows)
                    MobileLinerPaper(document: doc, style: .swissCatalogue, showEditions: nil) { row in
                        Task { await room.choose(row.id, play: true) }
                    }.frame(height: 400).environment(\.musicWorkspace, nil)
                }
            case .reel:
                FlightReels(position: room.position, duration: room.duration, playing: room.phase == .listening)
            case .atlas:
                ForEach(pack.atlas.points, id: \.albumKey) { point in
                    Button {
                        if let id = pack.tracks.first(where: { $0.album == point.title })?.id {
                            Task { await room.choose(id) }
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(point.title)
                            Text(shownNumber("DR %.1f  ·  n = %d", point.medianDR, point.trackCount)).monospacedDigit()
                            ProgressView(value: point.medianDR, total: pack.atlas.points.map(\.medianDR).max() ?? 1)
                        }
                    }
                }
            case .dial:
                if let entry = pack.catalogue.first(where: { $0.trackID == track.id }) {
                    Text("\(entry.musicalKey) · \(entry.bpm) BPM · " + wm("flight.tagged"))
                    let active = key ?? entry.musicalKey
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 46))]) {
                        ForEach((1...12).flatMap { ["\($0)A", "\($0)B"] }, id: \.self) { label in
                            Button(label) { key = label }.frame(minWidth: 44, minHeight: 44).bold(active == label)
                        }
                    }
                    let matches = pack.catalogue.filter { $0.musicalKey == active }
                    if matches.isEmpty { Button(wm("flight.key")) { key = nil }.frame(minHeight: 44) }
                    ForEach(matches, id: \.key) { row in
                        Button(pack.tracks.first(where: { $0.id == row.trackID })?.title ?? row.key) {
                            Task { await room.choose(row.trackID, play: true) }
                        }.frame(minHeight: 44)
                    }
                }
            }
        }
    }
}

private struct FlightReels: View {
    let position: Double
    let duration: Double
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Canvas { context, size in
            let r = min(size.width / 4.4, size.height / 2.2)
            for side in 0...1 {
                let center = CGPoint(x: size.width * (side == 0 ? 0.25 : 0.75), y: size.height / 2)
                let ratio = min(1, position / max(duration, 0.01))
                let wound = r * sqrt(0.1 + (side == 0 ? 1 - ratio : ratio) * 0.68)
                for radius in [r, wound, r * 0.28] {
                    context.stroke(Path(ellipseIn: CGRect(x: center.x-radius, y: center.y-radius,
                        width: 2*radius, height: 2*radius)), with: .foreground, lineWidth: radius == wound ? 6 : 1)
                }
                for spoke in 0..<3 {
                    let a = Double(spoke) * 2 * .pi / 3 + (reduced ? 0 : position * 4)
                    var path = Path()
                    path.move(to: center)
                    path.addLine(to: CGPoint(x: center.x + cos(a)*r, y: center.y + sin(a)*r))
                    context.stroke(path, with: .foreground, lineWidth: 3)
                }
            }
        }.aspectRatio(480.0 / 304, contentMode: .fit)
            .accessibilityLabel(playing ? wm("play") : wm("pause")).accessibilityValue(shownNumber("%.2f s", position))
    }
}

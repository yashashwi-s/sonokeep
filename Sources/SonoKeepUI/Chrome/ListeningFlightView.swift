import SwiftUI
import SonoKeepCore
import SonoKeepAudio

struct ListeningFlightView: View {
    @Bindable var model: MacListeningFlightCoordinator
    /// Nil where the choices for adding music stand right beside it.
    let add: (() -> Void)?
    let kept: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.skPalette) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var expanded = false
    @State private var selectedKey: String?
    @State private var scrub: Double?
    @State private var isRetrying = false
    @State private var isStartingPlayback = false
    @State private var actionTask: Task<Void, Never>? = nil
    var ink: WaveKReferencePalette { .resolved(isDark: scheme == .dark).themed(theme.resolved) }
    var surface: WaveLInstrumentSurface { WaveLInstrumentSurface.resolved(isDark: scheme == .dark).themed(theme, .standard) }
    var names: [String] {
        [musicText("flight.compare", "Edition Compare"), musicText("flight.wave", "Waveform"),
         musicText("flight.eq", "Mastering EQ"), musicText("flight.reverse", "Reverse Sleeve"),
         musicText("flight.reel", "Open Reel"), musicText("flight.atlas", "Mastering Atlas"),
         musicText("flight.dial", "Harmonic Dial")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(musicText("flight.title", "Listening Room")).font(.system(size: add == nil ? 15 : 24, weight: .semibold))
                Spacer()
                if let add { Button(musicText("flight.add", "Add your music")) { model.pause(); add() } }
            }
            Text(musicText("flight.intro", "Same recording. Two masters. Listen at matched volume."))
                .fixedSize(horizontal: false, vertical: true)
            if let message = model.message {
                Text(message).foregroundStyle(ink.oxblood.color).fixedSize(horizontal: false,vertical: true)
            }
            if let pack = model.flight {
                HStack(spacing: 24) {
                    jacket(pack,0,musicText("flight.original", "Original"))
                    jacket(pack,4,musicText("flight.remaster", "Remaster"))
                }.frame(maxWidth: .infinity)
                strip(pack)
                HStack {
                    Button(playTitle) { toggle() }
                        .prominentButton(ink.terracottaLow)
                        .controlSize(.large)
                        .disabled(isStartingPlayback)
                    Spacer()
                    if model.comparing {
                        EditionRockerControl(position: model.index == 4 ? .b : .a,isSwitching: false,surface: surface) {
                            model.select($0 == .b ? 4 : 0)
                        }
                    } else {
                        Button(musicText("flight.pair", "Compare Morning Light")) { model.select(0) }
                    }
                }
                if model.comparing {
                    HStack {
                        AccentToggle(musicText("flight.repeat", "Repeat excerpt"), isOn: $model.repeating)
                        Spacer()
                        Text(shownNumber("B   %+.2f dB    ΔDR %+.1f",pack.diff.loudnessMatchGainDbForB,pack.diff.deltaDynamicRangeDR))
                            .monospacedDigit()
                    }.font(.caption)
                } else {
                    Text(model.active?.displayTitle ?? "").lineLimit(1)
                }
                HStack {
                    menu(musicText("flight.sound", "Sound"),0...2)
                    menu(musicText("flight.record", "Record"),3...4)
                    menu(musicText("flight.collection", "Collection"),5...6)
                }
                .popover(isPresented: $expanded) {
                    instrument(pack).padding(20).frame(width: 480)
                        .foregroundStyle(ink.primaryInk.color).background(ink.instrumentPaper.color)
                }
                .onChange(of: expanded) { if !expanded { model.gain = 0; model.bypass = false } }
                Divider()
                HStack {
                    Button { model.select(5) } label: {
                        HStack {
                            if let image = image(pack,5) { Image(nsImage: image).resizable().frame(width: 30,height: 30) }
                            Text(musicText("flight.chamber", "Chamber study"))
                        }
                    }.buttonStyle(.plain)
                    Spacer()
                    Button(musicText("flight.keep", "Keep 3 albums")) { model.requestKeep(completion: kept) }
                }
                Text(musicText("flight.count", "3 sample albums · 7 tracks · Offline")).font(.caption)
            } else if model.phase == .failed {
                Button(musicText("flight.retry", "Retry")) {
                    guard !isRetrying else { return }
                    isRetrying = true
                    actionTask?.cancel()
                    actionTask = Task {
                        defer { isRetrying = false }
                        await model.prepare()
                    }
                }
                .disabled(isRetrying)
            } else {
                ProgressView().frame(maxWidth: .infinity,minHeight: 164)
            }
        }
        .frame(maxWidth: 392,alignment: .leading)
        .disabled(model.phase == .keeping)
        .tint(ink.primaryInk.color)
        .task { await model.prepare() }
        .onDisappear {
            actionTask?.cancel()
            actionTask = nil
            model.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in model.pause() }
    }

    private var playTitle: String {
        if model.playing { return musicText("pause", "Pause") }
        if model.comparing && model.seconds == 0 { return musicText("flight.play", "Play Morning Light") }
        return musicText("play", "Play")
    }

    private func toggle() {
        if model.playing {
            model.pause()
        } else {
            guard !isStartingPlayback else { return }
            isStartingPlayback = true
            actionTask?.cancel()
            actionTask = Task {
                defer { isStartingPlayback = false }
                await model.start()
            }
        }
    }

    private func menu(_ title: String, _ range: ClosedRange<Int>) -> some View {
        Menu(title) {
            ForEach(Array(range),id: \.self) { i in
                if names.indices.contains(i) {
                    Button(names[i]) {
                        if i == 0 { model.select(model.index == 4 ? 4 : 0) }
                        model.instrument = i
                        selectedKey = nil
                        expanded = true
                    }
                }
            }
            if range.contains(3) {
                Button(musicText("flight.album", "Play album")) {
                    model.select(model.index >= 5 ? 5 : 0,play: true,album: true)
                }
            }
        }
    }

    private func image(_ pack: ListeningFlight,_ index: Int) -> NSImage? {
        guard pack.catalogue.indices.contains(index) else { return nil }
        return model.images[pack.catalogue[index].artworkHash]
    }

    private func jacket(_ pack: ListeningFlight, _ index: Int, _ label: String) -> some View {
        Button { model.select(index) } label: {
            VStack(spacing: 5) {
                if let image = image(pack,index) {
                    Image(nsImage: image).resizable().aspectRatio(1,contentMode: .fit).frame(maxWidth: 164)
                }
                Text(label).fontWeight(.medium)
                (model.index == index ? ink.terracottaLow.color : Color.clear).frame(height: 2)
            }.frame(maxWidth: 164)
        }.buttonStyle(.plain)
    }

    private func strip(_ pack: ListeningFlight) -> some View {
        GeometryReader { proxy in
            let width = max(1,proxy.size.width)
            let fraction = scrub ?? model.seconds/max(0.001,model.duration)
            ZStack(alignment: .leading) {
                if model.album {
                    HStack(spacing: 0) {
                        ForEach(pack.tracks.filter { $0.album == model.active?.album }) { track in
                            if let data = pack.envelopes[track.id] {
                                MusicSpectrum(envelope: data,dark: scheme == .dark)
                                    .frame(width: width*track.durationSeconds/max(0.001,model.duration))
                            }
                        }
                    }
                } else {
                    VStack(spacing: 2) {
                        ForEach(model.comparing ? [0,4] : [model.index],id: \.self) { index in
                            if let data = pack.comparisonEnvelopes[pack.tracks[index].id] {
                                MusicSpectrum(envelope: data,dark: scheme == .dark)
                            }
                        }
                    }
                }
                ink.terracottaLow.color.frame(width: 2).offset(x: fraction*width)
            }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                scrub = max(0,min(1,value.location.x/width))
            }.onEnded { _ in model.seek((scrub ?? 0)*model.duration); scrub = nil })
        }.frame(height: 48)
        .accessibilityElement().accessibilityLabel(names[1])
        .accessibilityValue(shownNumber("%.2f s",model.seconds))
        .accessibilityAdjustableAction { model.seek(model.seconds + ($0 == .increment ? 0.25 : -0.25)) }
    }

    @ViewBuilder private func instrument(_ pack: ListeningFlight) -> some View {
        let instrumentTitle = names.indices.contains(model.instrument) ? names[model.instrument] : (names.first ?? "")
        VStack(alignment: .leading,spacing: 14) {
            HStack {
                Text(instrumentTitle).font(.title2.bold())
                Spacer()
                Button(playTitle) { toggle() }
                    .disabled(isStartingPlayback)
                Button(musicText("done", "Done")) { expanded = false }
            }
            switch model.instrument {
            case 0:
                if let a = pack.fingerprints[pack.pair.a], let b = pack.fingerprints[pack.pair.b] {
                    AlignedSpectralComparePanel(fingerprintA: a,fingerprintB: b,waveformA: pack.envelopes[pack.pair.a],
                        waveformB: pack.envelopes[pack.pair.b],alignment: pack.alignment,surface: surface,onScrubToTimeA: model.seek)
                    EditionRockerControl(position: model.index == 4 ? .b : .a,isSwitching: false,surface: surface) {
                        model.select($0 == .b ? 4 : 0)
                    }
                    Text(shownNumber("B − A   %+.2f LU   %+.2f DR   %+.2f dBTP",pack.diff.deltaIntegratedLU,
                                pack.diff.deltaDynamicRangeDR,pack.diff.deltaTruePeakDB)).monospacedDigit()
                }
            case 1:
                if let track = model.active, let data = pack.envelopes[track.id], !model.album {
                    WaveformSeekbarView(peaks: data.peaks,rms: data.rms,spectralBins: data.spectralBins,
                        presentation: .referenceSpectral,currentTime: model.seconds,duration: model.duration,onSeek: model.seek)
                } else { strip(pack) }
            case 2:
                Text(shownNumber("1 kHz    Q 1    %+.1f dB",model.gain)).monospacedDigit()
                Slider(value: $model.gain,in: -12...0,step: 0.5).accessibilityLabel(names.indices.contains(2) ? names[2] : "Mastering EQ")
                AccentToggle(musicText("flight.bypass", "Bypass"),isOn: $model.bypass)
                Button(musicText("flight.reset", "Reset")) {
                    model.gain = 0
                    model.bypass = false
                }
            case 3:
                if let active = model.active {
                    Text(active.album).font(.title2)
                    Text([active.recordLabel,active.catalogNumber,active.artistDisplay].compactMap { $0 }.joined(separator: " / "))
                    ForEach(pack.tracks.indices.filter { pack.tracks[$0].album == active.album },id: \.self) { i in
                        let track = pack.tracks[i]
                        Button("\(track.trackNumber ?? 1)    \(track.displayTitle)    \(SonoKeepFormatters.duration(track.durationSeconds))") {
                            model.select(i,play: true)
                        }
                    }
                }
            case 4:
                reel
            case 5:
                ForEach(pack.atlas.points) { point in
                    Button {
                        if let i = pack.tracks.firstIndex(where: { $0.album == point.title }) { model.select(i) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text("\(point.title)   ×\(point.trackCount)   DR \(point.medianDR.formatted())")
                            ink.celadonHigh.color.frame(width: 400*point.medianDR/max(1,pack.atlas.points.map(\.medianDR).max() ?? 1),height: 5)
                        }
                    }.buttonStyle(.plain)
                }
            default: dial(pack)
            }
        }
    }

    private func dial(_ pack: ListeningFlight) -> some View {
        let key = selectedKey ?? model.active?.musicalKey.flatMap(HarmonicKey.parse)?.camelotCode
        let codes = pack.catalogue.map { HarmonicKey.parse($0.musicalKey)?.camelotCode }
        return VStack {
            ZStack {
                ForEach(0..<24,id: \.self) { i in
                    let num = (i % 12) + 1
                    let code = "\(num)" + (i < 12 ? "A" : "B")
                    let angle = Double(num % 12) * Double.pi / 6
                    let radius = i < 12 ? 86.0 : 130.0
                    Button(code) { selectedKey = code }.buttonStyle(.plain)
                        .foregroundStyle(key == code ? ink.terracottaLow.color : ink.primaryInk.color)
                        .offset(x: sin(angle)*radius,y: -cos(angle)*radius)
                }
                Text("\(musicText("flight.tag", "Tagged"))\n\(key ?? "–")\n\(model.active?.bpm ?? 0) BPM").multilineTextAlignment(.center)
            }.frame(width: 300,height: 302)
            ForEach(codes.indices.filter { codes[$0] == key },id: \.self) { i in
                Button(pack.tracks[i].displayTitle) { model.select(i,play: true) }
            }
            Button(musicText("flight.return", "Return to current key")) { selectedKey = nil }
        }.frame(maxWidth: .infinity)
    }

    private var reel: some View {
        let g = ReelTransportGeometry(elapsed: model.seconds,duration: model.duration)
        return Canvas { c,size in
            c.scaleBy(x: size.width/480,y: size.width/480)
            for left in [true,false] {
                let x: CGFloat = left ? 130 : 350
                let r = left ? g.supplyRadius : g.takeUpRadius
                let angle = reduce ? 0 : (left ? g.supplyAngleRadians : g.takeUpAngleRadians)
                let guide = left ? g.supplyGuide : g.takeUpGuide
                var path = Path()
                for p in [guide.packContact,guide.rollerEntry,guide.rollerExit,guide.headContact] {
                    if path.isEmpty { path.move(to: .init(x:p.x,y:p.y)) } else { path.addLine(to: .init(x:p.x,y:p.y)) }
                }
                c.stroke(path,with: .color(ink.oxblood.color),lineWidth: 2)
                var reel = c
                reel.translateBy(x: x,y: 108)
                reel.rotate(by: .radians(-angle))
                for radius in [98.0,r,30,9] {
                    let disc = Path(ellipseIn: CGRect(x:-radius,y:-radius,width:radius*2,height:radius*2))
                    if radius == r { reel.fill(disc,with: .color(ink.oxblood.color)) }
                    if radius == 30 { reel.fill(disc,with: .color(ink.instrumentPaper.color)) }
                    reel.stroke(disc,with: .color(ink.primaryInk.color),lineWidth: 1.5)
                }
                for _ in 0..<3 {
                    reel.fill(Path(CGRect(x: -4,y: 30,width: 8,height: 66)),with: .color(ink.steelReference.color))
                    reel.rotate(by: .degrees(120))
                }
            }
            c.stroke(Path(CGRect(x: 182,y: 216,width: 116,height: 28)),with: .color(ink.primaryInk.color),lineWidth: 2)
            c.draw(Text(ReelTransportGeometry.formatTapeCounter(model.seconds)).monospacedDigit(),at: .init(x:240,y:278))
        }.frame(width: 420,height: 266)
    }
}

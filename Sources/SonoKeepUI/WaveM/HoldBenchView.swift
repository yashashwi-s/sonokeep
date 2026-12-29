import Combine
import SwiftUI
import SonoKeepCore
import SonoKeepAudio

@MainActor @Observable
final class HoldInstrument {
    struct Pin {
        let seconds: Double
        let hz: Double
        let db: Float
        let media: Double?
    }
    var settings = BenchSettings()
    var frame: BenchFrame?
    var held: BenchSlice?
    var observer: UUID?
    var preset: CrossfeedPreset = .default
    var difference = false
    var cursor = 0.55
    var row = 0
    var a: Pin?
    var b: Pin?
    var revision = 0
    var lever: CrossfeedListen?
    var isFlat = false

    var reading: Pin? {
        guard let frame, frame.waterfallRidges.indices.contains(row), frame.ridgeTimestamps.indices.contains(row) else { return nil }
        let frac = isFlat ? cursor : (cursor - 0.08*Double(row)/47)/0.92
        guard (0...1).contains(frac) else { return nil }
        let bins = BenchGeometry.mapLinearBinsToLogColumns(magnitudesDB: frame.waterfallRidges[row],
            sampleRate: frame.sampleRate, fftSize: frame.fftSize, columnCount: 1024)
        guard let peak = bins[min(1023, Int(frac*1024))] else { return nil }
        let time = frame.ridgeTimestamps[row]
        var media: Double?
        if let held, held.canTransferToRehearsal, let start = held.mediaStartSeconds, let end = held.mediaEndSeconds {
            let fraction = (time*held.sampleRate-Double(held.startOutputFrame))/Double(held.frameCount)
            if (0...1).contains(fraction) { media = start + (end-start)*fraction }
        }
        return Pin(seconds: time, hz: peak.peakFrequencyHz, db: peak.peakDB, media: media)
    }

    func passage(library: UUID) -> MusicSelection? {
        guard let held, held.canTransferToRehearsal, let id = held.trackID, let frame,
              frame.epoch == held.epoch, !frame.isUncertainMapping,
              let start = held.mediaStartSeconds, let end = held.mediaEndSeconds else { return nil }
        var range = start..<end
        if let a, let b {
            guard let x = a.media, let y = b.media, abs(x-y) > TrackPracticeLoop.minimumLoopDurationSeconds else { return nil }
            range = min(x,y)..<max(x,y)
        }
        return .init(libraryID: library, trackID: id, mediaRange: range, editionID: frame.activeSelection?.editionID)
    }

    func reset() {
        revision += 1
        held = nil
        frame = nil
        a = nil
        b = nil
        row = 0
        lever = nil
    }

    func stepBin(_ delta: Int) {
        guard let frame else { return }
        let hz = reading?.hz ?? BenchGeometry.frequencyHz(forX: cursor, maxHz: min(20_000, frame.sampleRate/2), width: 1)
        let next = max(20, hz + Double(delta)*frame.fftBinSpacingHz)
        let frac = log(next/20) / log(min(20_000, frame.sampleRate/2)/20)
        cursor = max(0, min(1, isFlat ? frac : frac*0.92 + 0.08*Double(row)/47))
    }
}

struct HoldBenchView: View {
    let workspace: MusicWorkspace
    let page: MusicPage
    let ink: WaveKReferencePalette
    var model: HoldInstrument { page.bench }
    var engine: AudioPlaybackEngine? { workspace.state?.playbackEngine }
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var holdTask: Task<Void, Never>? = nil
    @State private var inWindow: Bool = false
    @State private var viewWidth: CGFloat = 900
    @State private var cachedImpulseKey: String = ""
    @State private var cachedImpulse: (direct: [Float], crossed: [Float]) = ([], [])
    @State private var cachedResponseKey: String = ""
    @State private var cachedResponse: CrossfeedResponse? = nil

    var body: some View {
        @Bindable var model = model
        let sourceControls = HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(BenchSource.allCases, id: \.self) { src in
                    let selected = model.settings.source == src
                    Button {
                        model.settings.source = src
                    } label: {
                        Text(src.shortLabel)
                            .font(.system(size: 12, weight: selected ? .semibold : .medium, design: .monospaced))
                            .frame(minWidth: 34, minHeight: 26)
                            .foregroundStyle(selected ? ink.instrumentPaper.color : ink.primaryInk.color)
                            .background(selected ? ink.primaryInk.color : Color.clear)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .overlay(Rectangle().stroke(ink.secondaryInk.color, lineWidth: 0.75))
            Picker("", selection: $model.settings.msPerDiv) {
                ForEach([0.1,0.5,1,2,5,10], id: \.self) { Text("\($0.formatted()) ms/div").tag($0) }
            }.labelsHidden().frame(width: 110)
            Picker("", selection: $model.settings.fsPerDiv) {
                ForEach([Float(0.05),0.1,0.25,0.5,1], id: \.self) { Text("\($0.formatted()) FS/div").tag($0) }
            }.labelsHidden().frame(width: 116)
        }
        let modeAndHoldControls = HStack(spacing: 10) {
            benchToggle(String(localized: "2× FFT"), isOn: $model.settings.longFFTMode)
            benchToggle(musicText("bench.flat", "Flat"), isOn: $model.isFlat)
            Spacer(minLength: 6)
            Button {
                model.difference.toggle()
            } label: {
                Text(musicText("bench.difference", "Difference"))
                    .font(.system(size: 12, weight: model.difference ? .semibold : .medium))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 26)
                    .foregroundStyle(model.difference ? ink.instrumentPaper.color : ink.primaryInk.color)
                    .background(model.difference ? ink.primaryInk.color : Color.clear)
                    .overlay(Rectangle().stroke(model.difference ? ink.primaryInk.color : ink.secondaryInk.color.opacity(0.7), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(model.difference ? .isSelected : [])
            Button(model.held == nil ? musicText("bench.hold", "Hold") : musicText("bench.live", "Live")) {
                toggleHold()
            }.prominentButton(ink.terracottaLow).disabled(model.frame == nil)
        }

        VStack(alignment: .leading, spacing: 12) {
            if viewWidth < 760 {
                VStack(alignment: .leading, spacing: 8) {
                    sourceControls
                    modeAndHoldControls
                }
            } else {
                HStack(spacing: 12) {
                    sourceControls
                    modeAndHoldControls
                }
            }
            if let frame = model.frame {
                diagnostics(frame)
                instrument(frame)
                if model.difference { difference(frame) }
                pins(frame)
            } else {
                Spacer()
                Text(workspace.state?.isBlindTestRunning == true
                    ? musicText("bench.blind", "Hidden during a blind test")
                    : musicText("bench.wait", "Play a track from this Mac to see its sound here"))
                    .frame(maxWidth: .infinity)
                if let track = page.track {
                    Button(musicText("play", "Play")) { Task { await workspace.state?.playTracks([track]) } }
                        .frame(maxWidth: .infinity)
                }
                Spacer()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if w > 0 { viewWidth = w }
        }
        .background(ListeningWindowVisibility(visible: $inWindow).allowsHitTesting(false))
        .onAppear { if reduceMotion { model.isFlat = true }; subscribe(); syncObserverLiveState() }
        .onChange(of: inWindow) { _, visible in syncObserverLiveState(inWindow: visible) }
        .onChange(of: model.held != nil) { _, held in syncObserverLiveState(isHeld: held) }
        .onReceive(workspace.state?.$playbackStatus.eraseToAnyPublisher() ?? Empty<PlaybackStatus, Never>().eraseToAnyPublisher()) { status in syncObserverLiveState(playbackStatus: status) }
        .onReceive(workspace.state?.musicRoot.$isABXBlindSessionActive.eraseToAnyPublisher() ?? Empty<Bool, Never>().eraseToAnyPublisher()) { active in syncObserverLiveState(abxActive: active) }
        .onReceive(workspace.state?.musicRoot.$editionCompareState.eraseToAnyPublisher() ?? Empty<WaveLEditionCompareState, Never>().eraseToAnyPublisher()) { compare in syncObserverLiveState(editionAuditioning: compare.isAuditioning) }
        .onChange(of: model.settings) { restart() }
        .onDisappear { unsubscribe() }
    }

    private func benchToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                Rectangle()
                    .fill(isOn.wrappedValue ? ink.primaryInk.color : Color.clear)
                    .frame(width: 9, height: 9)
                    .overlay(Rectangle().stroke(ink.primaryInk.color, lineWidth: 1))
                Text(title)
                    .font(.system(size: 12, weight: isOn.wrappedValue ? .semibold : .regular))
                    .foregroundStyle(ink.primaryInk.color)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 26)
            .overlay(Rectangle().stroke(ink.secondaryInk.color.opacity(0.7), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private func formattedFrequency(_ hz: Double) -> String {
        hz >= 1000 ? String(format: "%.0f Hz", hz) : shownNumber("%.1f Hz", hz)
    }

    private func diagnostics(_ frame: BenchFrame) -> some View {
        HStack {
            Text(musicText("bench.pcm", "Sound after EQ, effects and volume"))
            Text(shownNumber("%.0f Hz  /  N %d  /  Δf %.2f Hz", frame.sampleRate, frame.fftSize, frame.fftBinSpacingHz))
            Spacer()
            if frame.droppedGapCount > 0 || frame.isUncertainMapping {
                Text(musicText("bench.gap", "Capture interrupted")).foregroundStyle(ink.oxblood.color)
            } else if frame.triggerLocked {
                Text("LOCK").foregroundStyle(ink.celadonHigh.color)
            }
            if let reading = model.reading {
                Text("\(shownNumber("%.3f s", reading.seconds))   \(formattedFrequency(reading.hz))   \(shownNumber("%.2f dBFS", reading.db))")
            }
        }.font(.system(size: 12, design: .monospaced))
    }

    private func instrument(_ frame: BenchFrame) -> some View {
        VStack(spacing: 3) {
            GeometryReader { proxy in
                RidgeRenderer(frame: frame, ink: ink, flat: model.isFlat, selected: model.row,
                              fsPerDiv: model.settings.fsPerDiv, cursor: model.cursor)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                        model.cursor = min(1, max(0, value.location.x/max(1,proxy.size.width)))
                    })
            }
            HStack {
                let nyquist = min(20000, Int(frame.sampleRate/2))
                Text("20 Hz"); Spacer(); Text("200 Hz"); Spacer(); Text("2 kHz"); Spacer()
                Text(nyquist >= 1000 ? "\(nyquist / 1000) kHz" : "\(nyquist) Hz")
            }.font(.caption.monospacedDigit())
            if model.held != nil && frame.ridgeTimestamps.count > 1 {
                Slider(value: Binding(get: { Double(model.row) }, set: { hold(at: Int($0)) }),
                       in: 0...Double(frame.ridgeTimestamps.count-1), step: 1)
                    .accessibilityLabel(musicText("bench.depth", "Captured window"))
            }
        }
        .focusable()
        .onKeyPress(.space) { toggleHold(); return .handled }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
            let delta = key.key == .leftArrow ? -1 : 1
            if key.modifiers.contains(.shift) { hold(at: model.row + delta) } else { model.stepBin(delta) }
            return .handled
        }
    }

    private func pins(_ frame: BenchFrame) -> some View {
        HStack(spacing: 12) {
            ForEach(["A","B"], id: \.self) { label in
                let pin = label == "A" ? model.a : model.b
                Button("\(musicText("bench.pin", "Pin")) \(label)") {
                    if label == "A" { model.a = model.reading } else { model.b = model.reading }
                }.disabled(model.held == nil || model.reading == nil)
                if let pin { Text(shownNumber("%.3f s", pin.seconds)) }
            }
            if let a = model.a, let b = model.b {
                let dHz = b.hz - a.hz
                let deltaHzText = abs(dHz) >= 1000
                    ? String(format: "%+.0f Hz", dHz)
                    : shownNumber("%+.1f Hz", dHz)
                Text("\(shownNumber("Δ %+.2f ms", (b.seconds - a.seconds) * 1000))   \(deltaHzText)   \(shownNumber("%+.2f dB", b.db - a.db))")
                    .foregroundStyle(ink.celadonHigh.color)
            }
            Spacer()
            Button(musicText("bench.rehearse", "Rehearse passage")) {
                if let selection = model.passage(library: workspace.libraryID) {
                    page.selection = selection
                    workspace.navigate(.rehearsal)
                }
            }.disabled(model.passage(library: workspace.libraryID) == nil)
        }.monospacedDigit()
    }

    private func difference(_ frame: BenchFrame) -> some View {
        @Bindable var model = model
        let hz = model.reading?.hz ?? BenchGeometry.frequencyHz(forX: model.cursor, width: 1)
        let impulseKey = "\(model.preset.rawValue)|\(Int(frame.sampleRate.rounded()))"
        let responseKey = "\(impulseKey)|\(Int(clamped: (hz * 10).rounded()))"
        let response = (cachedResponseKey == responseKey ? cachedResponse : nil)
            ?? CrossfeedDifference.response(preset: model.preset, sampleRate: frame.sampleRate, frequencyHz: hz)
        let impulse = cachedImpulseKey == impulseKey
            ? cachedImpulse
            : CrossfeedDifference.impulse(preset: model.preset, sampleRate: frame.sampleRate, frameCount: 128)
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Picker("", selection: $model.preset) {
                    ForEach(CrossfeedPreset.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden().fixedSize()
                Text(musicText("bench.isolated", "Crossfeed only · isolated replay"))
                Spacer()
                Text("\(shownNumber("D %d   %.3f ms", response.delaySamples, response.delaySeconds * 1000))   \(formattedFrequency(hz))")
                if let phase = response.relativePhaseRadians { Text(shownNumber("φ %+.2f°", phase*180/Double.pi)) }
            }.monospacedDigit()
            HStack(spacing: 20) {
                Canvas { c, size in
                    for (index, samples) in [impulse.direct, impulse.crossed].enumerated() {
                        let y = size.height * (index == 0 ? 0.42 : 0.92)
                        var path = Path()
                        path.move(to: .init(x: 0,y: y)); path.addLine(to: .init(x: size.width,y: y))
                        for (i, sample) in samples.enumerated() {
                            let x = 1+size.width*CGFloat(i)/CGFloat(max(1, samples.count))
                            path.move(to: .init(x: x,y: y))
                            path.addLine(to: .init(x: x,y: y-CGFloat(sample)*size.height*0.42))
                        }
                        c.stroke(path, with: .color(index == 0 ? ink.primaryInk.color : ink.celadonHigh.color), lineWidth: 1.5)
                    }
                }.frame(height: 68)
                HStack(spacing: 0) {
                    lever(.dry, musicText("flight.original", "Original"))
                    lever(.wet, musicText("bench.crossfed", "Crossfed"))
                    lever(.difference, musicText("bench.difference", "Difference"))
                }.overlay(Rectangle().stroke(ink.primaryInk.color))
                .disabled(model.held == nil || engine?.isProtectedOutputBypassingDSP == true)
                Button(musicText("stop", "Stop")) { workspace.stopPreview(); model.lever = nil }
            }
        }
        .task(id: impulseKey) {
            cachedImpulse = CrossfeedDifference.impulse(preset: model.preset, sampleRate: frame.sampleRate, frameCount: 128)
            cachedImpulseKey = impulseKey
        }
        .task(id: responseKey) {
            cachedResponse = CrossfeedDifference.response(preset: model.preset, sampleRate: frame.sampleRate, frequencyHz: hz)
            cachedResponseKey = responseKey
        }
    }

    private func lever(_ output: CrossfeedListen, _ label: String) -> some View {
        Button { listen(output) } label: {
            Text(label).padding(10)
                .foregroundStyle(model.lever == output ? ink.instrumentPaper.color : ink.primaryInk.color)
                .background(model.lever == output ? ink.primaryInk.color : ink.instrumentPaper.color)
        }.buttonStyle(.plain)
    }

    private func listen(_ output: CrossfeedListen) {
        guard let slice = model.held else { return }
        workspace.stopPreview()
        workspace.preview = Task {
            do {
                guard let root = workspace.state?.musicRoot, let lease = workspace.lease, let engine else {
                    throw MusicWorkspaceError.unavailable
                }
                model.lever = output
                try await lease.replay(state: root, owner: workspace.owner, duration: slice.durationSeconds) {
                    try await engine.listen(slice, preset: model.preset, output: output)
                }
                try await Task.sleep(for: .seconds(slice.durationSeconds))
            } catch { if !Task.isCancelled { page.message = error.plainText } }
            if !Task.isCancelled { model.lever = nil }
        }
    }

    private func isLivePollingAllowed(
        inWindow: Bool? = nil,
        playbackStatus: PlaybackStatus? = nil,
        abxActive: Bool? = nil,
        editionAuditioning: Bool? = nil,
        isHeld: Bool? = nil
    ) -> Bool {
        guard let state = workspace.state else { return false }
        let root = state.musicRoot
        let visible = inWindow ?? self.inWindow
        let status = playbackStatus ?? state.playbackStatus
        let blind = (abxActive ?? root.isABXBlindSessionActive) && !(editionAuditioning ?? root.editionCompareState.isAuditioning)
        let held = isHeld ?? (model.held != nil)
        return visible && status == .playing && !blind && !held
    }

    private func syncObserverLiveState(
        inWindow: Bool? = nil,
        playbackStatus: PlaybackStatus? = nil,
        abxActive: Bool? = nil,
        editionAuditioning: Bool? = nil,
        isHeld: Bool? = nil
    ) {
        guard let state = workspace.state else { return }
        let root = state.musicRoot
        let blind = (abxActive ?? root.isABXBlindSessionActive) && !(editionAuditioning ?? root.editionCompareState.isAuditioning)
        if blind && model.frame != nil {
            model.reset()
        }
        guard let token = model.observer else { return }
        let live = isLivePollingAllowed(
            inWindow: inWindow,
            playbackStatus: playbackStatus,
            abxActive: abxActive,
            editionAuditioning: editionAuditioning,
            isHeld: isHeld
        )
        state.playbackEngine.setBenchObserverLive(token, live: live)
    }

    private func subscribe() {
        guard model.observer == nil, let state = workspace.state else { return }
        let bench = model
        let pageRef = page
        let engine = state.playbackEngine
        bench.observer = engine.observeBench(bench.settings, live: isLivePollingAllowed()) { [weak bench, weak pageRef, weak state] frame in
            guard let bench else { return }
            if state?.isBlindTestRunning == true {
                if bench.frame != nil { bench.reset() }
                return
            }
            if let last = bench.frame, last.epoch != frame.epoch { bench.reset() }
            bench.frame = frame
            if let selection = frame.activeSelection, pageRef?.selection?.trackID != selection.trackID {
                pageRef?.selection = selection
            }
        }
        engine.benchProbe.armDifference(true)
    }

    private func unsubscribe() {
        holdTask?.cancel()
        holdTask = nil
        if let token = model.observer { engine?.removeBenchObserver(token) }
        model.observer = nil
        workspace.stopPreview()
    }

    private func restart() { unsubscribe(); model.reset(); subscribe() }
    private func toggleHold() {
        if model.held != nil { restart() } else { hold(at: 0) }
    }

    private func hold(at row: Int) {
        guard let frame = model.frame, frame.ridgeTimestamps.indices.contains(row), let engine else { return }
        holdTask?.cancel()
        model.revision += 1
        let revision = model.revision
        let index = UInt64((frame.ridgeTimestamps[row]*frame.sampleRate).rounded())
        holdTask = Task {
            do {
                let slice = try await engine.holdBench(at: index)
                guard !Task.isCancelled, revision == model.revision, model.observer != nil, slice.epoch == frame.epoch else { return }
                model.held = slice
                model.row = row
                if let selection = model.passage(library: workspace.libraryID) { page.selection = selection }
            } catch {
                if !Task.isCancelled, revision == model.revision { page.message = error.plainText }
            }
        }
    }
}

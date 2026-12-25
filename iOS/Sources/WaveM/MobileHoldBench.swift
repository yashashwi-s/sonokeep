import SwiftUI
import SonoKeepCore
import SonoKeepAudio

struct MobileHoldBench: View {
    @ObservedObject var workspace: MobileMusicWorkspace
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var settings = BenchSettings.default
    @State private var observer: UUID?
    @State private var frame: BenchFrame?
    @State private var held: BenchSlice?
    @State private var request = 0
    @State private var depth = 0
    @State private var cursor = 0.5
    @State private var flat = false
    @State private var preset = CrossfeedPreset.default
    @State private var lever = CrossfeedListen.dry
    @State private var a: Pin?
    @State private var b: Pin?
    @State private var isVisible = false
    @State private var holdTask: Task<Void, Never>?
    @GestureState private var isScrubbingDepth = false
    @GestureState private var isHoldingDifference = false
    @State private var cachedColumnsFrameID: UInt64?
    @State private var cachedColumnsDepth = -1
    @State private var cachedColumns: [LogSpectrumColumnReading?] = []
    @State private var cachedImpulsePreset: CrossfeedPreset?
    @State private var cachedImpulseSampleRate = 0.0
    @State private var cachedImpulse: (direct: [Float], crossed: [Float]) = ([], [])
    private var engine: MobileAudioEngine { workspace.player.engine }
    private var ink: WaveKReferencePalette { theme.instrument }

    private struct ProbeSubscriptionKey: Equatable {
        let source: BenchSource
        let triggerMode: BenchTriggerMode
        let triggerLevel: Float
        let triggerRising: Bool
        let triggerHoldoffSamples: Int
        let msPerDiv: Double
        let longFFTMode: Bool
    }

    private var probeSubscriptionKey: ProbeSubscriptionKey {
        ProbeSubscriptionKey(
            source: settings.source,
            triggerMode: settings.triggerMode,
            triggerLevel: settings.triggerLevel,
            triggerRising: settings.triggerRising,
            triggerHoldoffSamples: settings.triggerHoldoffSamples,
            msPerDiv: settings.msPerDiv,
            longFFTMode: settings.longFFTMode
        )
    }

    private struct Pin {
        let frame: BenchFrame
        let peak: LogSpectrumColumnReading
        let time: Double
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 720
            VStack(spacing: 8) {
                HStack {
                    Button(held == nil ? wm("bench.hold") : wm("bench.live")) {
                        if held == nil { hold(depth) } else { subscribe() }
                    }.disabled(frame == nil).buttonStyle(MobileTextButtonStyle()).bold()
                    Spacer()
                    Toggle(wm("bench.flat"), isOn: $flat).fixedSize()
                    Menu { adjustments } label: { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }
                        .accessibilityLabel(wm("edit"))
                }
                if let frame {
                    BenchScopePrint(samples: frame.scopeSamples, scale: settings.fsPerDiv, ink: ink)
                        .frame(height: min(144, proxy.size.height * 0.19))
                    Text(shownNumber("%@ · %.0f Hz · %.1f ms/div · %.2f FS/div", settings.source.shortLabel,
                                frame.sampleRate, settings.msPerDiv, settings.fsPerDiv))
                        .font(.caption.monospacedDigit())
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(wm("bench.pcm") + "  ·  " + (held != nil ? wm("bench.hold") :
                                    frame.triggerLocked ? wm("bench.lock") : wm("bench.wait")))
                            if frame.droppedGapCount > 0 || frame.isUncertainMapping { Text(wm("bench.gap")) }
                            depthPlot(frame).frame(height: wide ? 264 : 176)
                            if let value = pin(frame) {
                                Text(readout(value)).monospacedDigit()
                                Text(shownNumber("N %d · Δf %.4f Hz", frame.fftSize, frame.fftBinSpacingHz)).font(.caption)
                                HStack {
                                    Button("A") { a = value }.buttonStyle(MobileTextButtonStyle())
                                    Button("B") { b = value }.buttonStyle(MobileTextButtonStyle())
                                    Spacer()
                                    Button(wm("bench.rehearse")) { rehearse() }
                                        .disabled(held?.canTransferToRehearsal != true).buttonStyle(MobileTextButtonStyle())
                                }
                            }
                            let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 8))
                            layout {
                                if let a { pinned(a, label: "A") }
                                if let b { pinned(b, label: "B") }
                            }
                            if let a, let b {
                                Text(shownNumber("Δ %+.2f ms · %+.2f Hz · %+.2f dB", (b.time-a.time)*1000,
                                            b.peak.peakFrequencyHz-a.peak.peakFrequencyHz, b.peak.peakDB-a.peak.peakDB))
                            }
                            Divider()
                            crossfeed(frame)
                        }
                    }
                    .scrollDisabled(isScrubbingDepth)
                } else {
                    if workspace.store.isEmpty {
                        startText(String(localized: "Songs you sync or import will appear here."))
                    } else {
                        startText(wm("bench.start"))
                        Button(wm("play")) {
                            if let id = workspace.selection?.trackID, let row = workspace.store.track(by: id) {
                                Task { await workspace.player.play(tracks: [row], startingAt: 0) }
                            }
                        }.buttonStyle(MobileTextButtonStyle()).disabled(workspace.selection == nil)
                    }
                }
            }
        }
        .onAppear {
            isVisible = true
            flat = reduced
            refreshCachedImpulse(preset: preset, sampleRate: frame?.sampleRate ?? 48_000)
            subscribe()
        }
        .onChange(of: reduced) { _, value in if value { flat = true } }
        .onChange(of: probeSubscriptionKey) { _, _ in if isVisible { subscribe() } }
        .onChange(of: depth) { _, newDepth in
            if let frame { refreshCachedColumns(for: frame, depth: newDepth) }
        }
        .onChange(of: preset) { _, newPreset in
            refreshCachedImpulse(preset: newPreset, sampleRate: frame?.sampleRate ?? 48_000)
        }
        .onChange(of: phase) { _, value in
            if value == .active {
                if isVisible && held == nil { subscribe() }
            } else {
                unsubscribe()
            }
        }
        .onDisappear {
            isVisible = false
            unsubscribe()
        }
    }

    private func startText(_ words: String) -> some View {
        Text(words).font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var adjustments: some View {
        Picker("PCM", selection: $settings.source) {
            ForEach(BenchSource.allCases, id: \.self) { Text($0.shortLabel).tag($0) }
        }
        Picker(wm("bench.trigger"), selection: $settings.triggerMode) {
            ForEach(BenchTriggerMode.allCases, id: \.self) { Text(wm("bench." + $0.rawValue)).tag($0) }
        }
        Toggle(wm("bench.rising"), isOn: $settings.triggerRising)
        Stepper(shownNumber("%.2f FS", settings.triggerLevel), value: $settings.triggerLevel, in: -1...1, step: 0.05)
        Stepper("\(settings.triggerHoldoffSamples) SMP", value: $settings.triggerHoldoffSamples, in: 0...4096, step: 32)
        Picker("ms/div", selection: $settings.msPerDiv) {
            ForEach([0.1,0.5,1,2,5,10], id: \.self) { Text($0.formatted()).tag($0) }
        }
        Picker("FS/div", selection: $settings.fsPerDiv) {
            ForEach([Float(0.05),0.1,0.25,0.5,1], id: \.self) { Text($0.formatted()).tag($0) }
        }
        Toggle("FFT × 2", isOn: $settings.longFFTMode)
    }

    private func depthPlot(_ frame: BenchFrame) -> some View {
        let last = max(0, frame.ridgeTimestamps.count-1)
        return GeometryReader { geo in
            MobileRidgeRenderer(frame: frame, flat: flat, depth: depth, cursor: cursor, ink: ink)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isScrubbingDepth) { _, state, _ in state = true }
                        .onChanged { value in
                            let age = max(0, min(1, (1 - value.location.y / max(1, geo.size.height)) / (flat ? 1 : 0.72)))
                            let skew = flat ? 0.0 : BenchGeometry.defaultObliqueSkewFraction
                            cursor = min(1, max(0, (value.location.x / max(1, geo.size.width) - age * skew) / (1 - skew)))
                            let index = Int((age * Double(last)).rounded())
                            if held == nil || index != depth { hold(index) }
                        }
                )
        }
        .accessibilityElement().accessibilityLabel(wm("bench.depth"))
        .accessibilityValue(pin(frame).map(readout) ?? "—")
        .accessibilityAdjustableAction { hold(min(last, max(0, depth + ($0 == .increment ? 1 : -1)))) }
        .accessibilityAction(named: Text("+ Hz")) { cursor = min(1,cursor+0.01) }
        .accessibilityAction(named: Text("− Hz")) { cursor = max(0,cursor-0.01) }
    }

    private func pin(_ frame: BenchFrame) -> Pin? {
        guard frame.waterfallRidges.indices.contains(depth), frame.ridgeTimestamps.indices.contains(depth) else { return nil }
        let columns: [LogSpectrumColumnReading?]
        if cachedColumnsFrameID == frame.frameID && cachedColumnsDepth == depth && !cachedColumns.isEmpty {
            columns = cachedColumns
        } else {
            columns = MobileRidgeRenderer.columns(frame.waterfallRidges[depth], frame: frame, width: 256)
        }
        let targetIndex = Int((cursor * 255).rounded())
        guard let peak = nearestColumn(in: columns, targetIndex: targetIndex) else { return nil }
        return Pin(frame: frame, peak: peak, time: frame.ridgeTimestamps[depth])
    }

    private func nearestColumn(in columns: [LogSpectrumColumnReading?], targetIndex: Int) -> LogSpectrumColumnReading? {
        guard !columns.isEmpty else { return nil }
        let clamped = min(columns.count - 1, max(0, targetIndex))
        if let direct = columns[clamped] { return direct }
        for offset in 1..<columns.count {
            let left = clamped - offset
            let right = clamped + offset
            if left >= 0, let reading = columns[left] { return reading }
            if right < columns.count, let reading = columns[right] { return reading }
        }
        return nil
    }

    private func refreshCachedColumns(for frame: BenchFrame, depth: Int) {
        guard frame.waterfallRidges.indices.contains(depth) else {
            cachedColumns = []
            cachedColumnsFrameID = frame.frameID
            cachedColumnsDepth = depth
            return
        }
        cachedColumns = MobileRidgeRenderer.columns(frame.waterfallRidges[depth], frame: frame, width: 256)
        cachedColumnsFrameID = frame.frameID
        cachedColumnsDepth = depth
    }

    private func refreshCachedImpulse(preset: CrossfeedPreset, sampleRate: Double) {
        guard cachedImpulsePreset != preset || abs(cachedImpulseSampleRate - sampleRate) > 0.5 || cachedImpulse.direct.isEmpty else {
            return
        }
        cachedImpulse = CrossfeedDifference.impulse(preset: preset, sampleRate: sampleRate, frameCount: 160)
        cachedImpulsePreset = preset
        cachedImpulseSampleRate = sampleRate
    }

    private func readout(_ pin: Pin) -> String {
        shownNumber("%.4f s · %.4f Hz · %.2f dBFS", pin.time, pin.peak.peakFrequencyHz, pin.peak.peakDB)
    }

    private func pinned(_ value: Pin, label: String) -> some View {
        VStack(alignment: .leading) {
            Text(label + "  " + readout(value)).font(.caption.monospacedDigit())
            BenchScopePrint(samples: value.frame.scopeSamples, scale: settings.fsPerDiv, ink: ink).frame(height: 76)
        }
    }

    @ViewBuilder private func crossfeed(_ frame: BenchFrame) -> some View {
        let frequency = pin(frame)?.peak.peakFrequencyHz ?? 1000
        let response = CrossfeedDifference.response(preset: preset, sampleRate: frame.sampleRate, frequencyHz: frequency)
        let impulse = (cachedImpulsePreset == preset && abs(cachedImpulseSampleRate - frame.sampleRate) <= 0.5 && !cachedImpulse.direct.isEmpty)
            ? cachedImpulse
            : CrossfeedDifference.impulse(preset: preset, sampleRate: frame.sampleRate, frameCount: 160)
        Text(wm("bench.isolated")).font(.headline)
        Picker("Crossfeed", selection: $preset) {
            Text(wm("off")).tag(CrossfeedPreset.off)
            Text(wm("default")).tag(CrossfeedPreset.default)
            Text("Chu Moy").tag(CrossfeedPreset.cmoy)
            Text("Jan Meier").tag(CrossfeedPreset.jmeier)
        }.pickerStyle(.menu)
        BenchScopePrint(samples: impulse.direct, scale: 0.25, ink: ink).frame(height: 40)
        BenchScopePrint(samples: impulse.crossed, scale: 0.025, ink: ink).frame(height: 40)
        Text(wm("bench.delay") + shownNumber("  %d SMP · %.3f ms", response.delaySamples, response.delaySeconds*1000))
        if let phase = response.relativePhaseRadians {
            Text(shownNumber("%.2f Hz · φ %+.2f°", frequency, phase*180 / .pi))
        }
        HStack {
            ForEach([CrossfeedListen.dry, .wet], id: \.self) { mode in
                Button(mode == .dry ? wm("flight.original") : wm("bench.wet")) {
                    lever = mode
                    listen(mode)
                }.buttonStyle(MobileTextButtonStyle()).bold(lever == mode)
            }
            Text(wm("bench.difference"))
                .fontWeight(isHoldingDifference ? .bold : .regular)
                .foregroundStyle(
                    held?.isContinuityReliable == true
                        ? (isHoldingDifference ? ink.terracottaLow.color : ink.primaryInk.color)
                        : ink.secondaryInk.color
                )
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isHoldingDifference) { _, state, _ in
                            state = true
                        }
                )
                .onChange(of: isHoldingDifference) { _, active in
                    if active {
                        guard held?.isContinuityReliable == true else { return }
                        lever = .difference
                        listen(.difference)
                    } else {
                        workspace.stopListening()
                    }
                }
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(wm("bench.difference"))
                .accessibilityAction {
                    guard held?.isContinuityReliable == true else { return }
                    lever = .difference
                    listen(.difference)
                }
        }.disabled(held?.isContinuityReliable != true)
    }

    private func listen(_ output: CrossfeedListen) {
        guard let held else { return }
        workspace.perform {
            try await workspace.listen(seconds: held.durationSeconds) {
                try await engine.listen(held, preset: preset, output: output)
            }
        }
    }

    private func rehearse() {
        guard let held, held.canTransferToRehearsal, let id = held.trackID,
              engine.currentTrack?.id == id, let lo = held.mediaStartSeconds, let hi = held.mediaEndSeconds else { return }
        workspace.perform {
            let fresh = try await engine.holdBench(at: held.startOutputFrame + UInt64(held.frameCount/2))
            guard fresh.epoch == held.epoch, fresh.trackID == id, fresh.isContinuityReliable else { throw MobileMusicError.invalid }
            workspace.select(id, range: lo..<hi)
            workspace.open(.rehearsal)
        }
    }

    private func hold(_ index: Int) {
        guard let frame, frame.ridgeTimestamps.indices.contains(index) else { return }
        let output = UInt64(max(0, (frame.ridgeTimestamps[index] * frame.sampleRate).rounded()))
        holdTask?.cancel()
        request += 1
        let revision = request
        depth = index
        refreshCachedColumns(for: frame, depth: index)
        holdTask = Task {
            do {
                let slice = try await engine.holdBench(at: output)
                guard !Task.isCancelled, revision == request else { return }
                held = slice
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled, revision == request {
                    workspace.error = wm("bench.gap")
                    subscribe()
                }
            }
        }
    }

    private func subscribe() {
        unsubscribe()
        frame = nil
        held = nil
        depth = 0
        cachedColumns = []
        cachedColumnsFrameID = nil
        cachedColumnsDepth = -1
        observer = engine.observeBench(settings) { next in
            if frame?.epoch != next.epoch { a = nil; b = nil; held = nil }
            frame = next
            refreshCachedColumns(for: next, depth: depth)
            refreshCachedImpulse(preset: preset, sampleRate: next.sampleRate)
        }
        engine.benchProbe.armDifference(true)
    }

    private func unsubscribe() {
        request += 1
        holdTask?.cancel()
        holdTask = nil
        workspace.stopListening()
        if let observer { engine.removeBenchObserver(observer) }
        observer = nil
    }
}

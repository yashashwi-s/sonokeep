import SwiftUI
import SonoKeepCore
import SonoKeepAudio

struct MobileHoldBench: View {
    @ObservedObject var workspace: MobileMusicWorkspace
    @Environment(\.colorScheme) private var scheme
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
    @State private var differenceDown = false
    private var engine: MobileAudioEngine { workspace.player.engine }
    private var ink: WaveKReferencePalette { .resolved(isDark: scheme == .dark) }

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
                    }.disabled(frame == nil).frame(minHeight: 44).bold()
                    Spacer()
                    Toggle(wm("bench.flat"), isOn: $flat).fixedSize()
                    Menu { adjustments } label: { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }
                        .accessibilityLabel(wm("edit"))
                }
                if let frame {
                    BenchScopePrint(samples: frame.scopeSamples, scale: settings.fsPerDiv, ink: ink)
                        .frame(height: min(144, proxy.size.height * 0.19))
                    Text(String(format: "%@ · %.0f Hz · %.1f ms/div · %.2f FS/div", settings.source.shortLabel,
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
                                Text(String(format: "N %d · Δf %.4f Hz", frame.fftSize, frame.fftBinSpacingHz)).font(.caption)
                                HStack {
                                    Button("A") { a = value }.frame(minWidth: 44, minHeight: 44)
                                    Button("B") { b = value }.frame(minWidth: 44, minHeight: 44)
                                    Spacer()
                                    Button(wm("bench.rehearse")) { rehearse() }
                                        .disabled(held?.canTransferToRehearsal != true).frame(minHeight: 44)
                                }
                            }
                            let layout = wide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 8))
                            layout {
                                if let a { pinned(a, label: "A") }
                                if let b { pinned(b, label: "B") }
                            }
                            if let a, let b {
                                Text(String(format: "Δ %+.2f ms · %+.2f Hz · %+.2f dB", (b.time-a.time)*1000,
                                            b.peak.peakFrequencyHz-a.peak.peakFrequencyHz, b.peak.peakDB-a.peak.peakDB))
                            }
                            Divider()
                            crossfeed(frame)
                        }
                    }
                } else {
                    Text(wm("bench.wait"))
                    Button(wm("play")) {
                        if let id = workspace.selection?.trackID, let row = workspace.store.track(by: id) {
                            Task { await workspace.player.play(tracks: [row], startingAt: 0) }
                        }
                    }.frame(minHeight: 44)
                }
            }
        }
        .onAppear { flat = reduced; subscribe() }
        .onChange(of: reduced) { _, value in if value { flat = true } }
        .onChange(of: settings) { _, _ in subscribe() }
        .onChange(of: phase) { _, value in if value == .active { subscribe() } else { unsubscribe() } }
        .onDisappear { unsubscribe() }
    }

    @ViewBuilder private var adjustments: some View {
        Picker("PCM", selection: $settings.source) {
            ForEach(BenchSource.allCases, id: \.self) { Text($0.shortLabel).tag($0) }
        }
        Picker(wm("bench.trigger"), selection: $settings.triggerMode) {
            ForEach(BenchTriggerMode.allCases, id: \.self) { Text(wm("bench." + $0.rawValue)).tag($0) }
        }
        Toggle(wm("bench.rising"), isOn: $settings.triggerRising)
        Stepper(String(format: "%.2f FS", settings.triggerLevel), value: $settings.triggerLevel, in: -1...1, step: 0.05)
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
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let age = max(0, min(1, (1-value.location.y/max(1,geo.size.height))/(flat ? 1 : 0.72)))
                    let skew = flat ? 0.0 : BenchGeometry.defaultObliqueSkewFraction
                    cursor = min(1,max(0,(value.location.x/max(1,geo.size.width) - age*skew)/(1-skew)))
                    let index = Int((age*Double(last)).rounded())
                    if held == nil || index != depth { hold(index) }
                })
        }
        .accessibilityElement().accessibilityLabel(wm("bench.depth"))
        .accessibilityValue(pin(frame).map(readout) ?? "—")
        .accessibilityAdjustableAction { hold(min(last, max(0, depth + ($0 == .increment ? 1 : -1)))) }
        .accessibilityAction(named: Text("+ Hz")) { cursor = min(1,cursor+0.01) }
        .accessibilityAction(named: Text("− Hz")) { cursor = max(0,cursor-0.01) }
    }

    private func pin(_ frame: BenchFrame) -> Pin? {
        guard frame.waterfallRidges.indices.contains(depth), frame.ridgeTimestamps.indices.contains(depth) else { return nil }
        let columns = MobileRidgeRenderer.columns(frame.waterfallRidges[depth], frame: frame, width: 256)
        let index = Int((cursor*255).rounded())
        guard columns.indices.contains(index), let peak = columns[index] else { return nil }
        return Pin(frame: frame, peak: peak, time: frame.ridgeTimestamps[depth])
    }

    private func readout(_ pin: Pin) -> String {
        String(format: "%.4f s · %.4f Hz · %.2f dBFS", pin.time, pin.peak.peakFrequencyHz, pin.peak.peakDB)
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
        let impulse = CrossfeedDifference.impulse(preset: preset, sampleRate: frame.sampleRate, frameCount: 160)
        Text(wm("bench.isolated")).font(.headline)
        Picker("Crossfeed", selection: $preset) {
            Text(wm("off")).tag(CrossfeedPreset.off)
            Text(wm("default")).tag(CrossfeedPreset.default)
            Text("Chu Moy").tag(CrossfeedPreset.cmoy)
            Text("Jan Meier").tag(CrossfeedPreset.jmeier)
        }.pickerStyle(.menu)
        BenchScopePrint(samples: impulse.direct, scale: 0.25, ink: ink).frame(height: 40)
        BenchScopePrint(samples: impulse.crossed, scale: 0.025, ink: ink).frame(height: 40)
        Text(wm("bench.delay") + String(format: "  %d SMP · %.3f ms", response.delaySamples, response.delaySeconds*1000))
        if let phase = response.relativePhaseRadians {
            Text(String(format: "%.2f Hz · φ %+.2f°", frequency, phase*180 / .pi))
        }
        HStack {
            ForEach([CrossfeedListen.dry, .wet], id: \.self) { mode in
                Button(mode == .dry ? wm("flight.original") : wm("bench.wet")) {
                    lever = mode
                    listen(mode)
                }.frame(minWidth: 44, minHeight: 44).bold(lever == mode)
            }
            Button(wm("bench.difference")) { listen(.difference) }
                .frame(minHeight: 44)
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.2).onEnded { _ in
                    differenceDown = true
                    listen(.difference)
                }.sequenced(before: DragGesture(minimumDistance: 0)).onEnded { _ in
                    if differenceDown { workspace.stopListening(); differenceDown = false }
                })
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
        request += 1
        let revision = request
        depth = index
        Task {
            do {
                let slice = try await engine.holdBench(at: output)
                if revision == request { held = slice }
            } catch { if revision == request { workspace.error = wm("bench.gap"); subscribe() } }
        }
    }

    private func subscribe() {
        unsubscribe()
        frame = nil
        held = nil
        depth = 0
        observer = engine.observeBench(settings) { next in
            if frame?.epoch != next.epoch { a = nil; b = nil; held = nil }
            frame = next
        }
        engine.benchProbe.armDifference(true)
    }

    private func unsubscribe() {
        request += 1
        workspace.stopListening()
        if let observer { engine.removeBenchObserver(observer) }
        observer = nil
    }
}

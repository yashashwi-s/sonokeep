import SwiftUI
import UIKit
import SonoKeepAudio
import SonoKeepCore

private typealias Plot = EQPlotGeometry

private struct DeckRequest: Equatable, Sendable {
    let settings: EQSettings
    let sampleRate: Double
    let count: Int

    nonisolated func evaluate(revision: UInt64) async -> EQResponseSnapshot {
        EQResponseSnapshotBuilder.evaluate(settings: settings, sampleRate: sampleRate,
                                           sampleCount: count, revision: revision)
    }
}

struct MobileMasteringEQDeck: View {
    @ObservedObject var controller: MobilePlaybackController
    let settings: EQSettings
    let sampleRate: Double
    let active: Bool
    let bypassed: Bool
    let transactionID: AnyHashable
    @Binding var selection: UUID?
    let setBands: ([EQBand]) -> Void
    let edit: (Bool) -> Void
    let cancel: () -> Void
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false
    @State private var snapshot: EQResponseSnapshot?
    @State private var revision: UInt64 = 0
    @State private var unavailable: String?
    @State private var hoverLocation: CGPoint? = nil
    @State private var plotSize: CGSize = .zero
    @State private var isNudgingWithKeyboard = false
    @State private var nudgeCommitTask: Task<Void, Never>? = nil

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var colors: WaveKReferencePalette { .resolved(isDark: theme.studio.isDark) }
    private var bands: [EQBand] { settings.parametricBands }
    private var selected: EQBand? { bands.first { $0.id == selection } ?? bands.first }
    private var spectrumUnavailable: Bool {
        active && (unavailable != nil || !controller.telemetry.outputSampleRateHz.isFinite
                   || controller.telemetry.outputSampleRateHz < 8_000)
    }
    private var canEdit: Bool { settings.isEnabled && !bypassed }
    private var height: CGFloat { isPad ? 300 : (verticalSize == .compact ? 240 : 220) }
    private var request: DeckRequest {
        DeckRequest(settings: bypassed ? .flat : settings, sampleRate: sampleRate, count: isPad ? 512 : 256)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                if isPad && !typeSize.isAccessibilitySize {
                    HStack(alignment: .top, spacing: 16) {
                        instrument.frame(minWidth: 540)
                        inspector.frame(width: 260)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    instrument
                    inspector
                }
            }
        }
        .buttonStyle(.borderless)
        .onChange(of: transactionID) { _, _ in
            nudgeCommitTask?.cancel()
            nudgeCommitTask = nil
            isNudgingWithKeyboard = false
        }
        .onDisappear {
            nudgeCommitTask?.cancel()
            nudgeCommitTask = nil
            if isNudgingWithKeyboard {
                isNudgingWithKeyboard = false
                edit(false)
            }
        }
        .task(id: request) {
            let input = request
            revision &+= 1
            let response = await input.evaluate(revision: revision)
            guard !Task.isCancelled, response.revision == revision else { return }
            snapshot = response
        }
    }

    private var instrument: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Toggle("Phase ±180°", isOn: $phase)
                    .font(.subheadline.weight(.medium))
                MobileInfoPopoverButton(
                    title: String(localized: "Mastering EQ Gestures"),
                    message: String(localized: "Double-tap to add a filter or zero its gain. Drag a node to tune frequency and gain, pinch to adjust Q, or press and hold for filter type options.")
                )
            }
            .frame(minHeight: 44)
            if bypassed {
                Text("Compare bypass · Flat output").font(.footnote.weight(.medium))
            }
            ZStack {
                if active && controller.isPlaying && controller.telemetry.outputSampleRateHz >= 8_000 {
                    MobileTelemetryDisplay(controller: controller) { frame in
                        spectrum(frame)
                            .onChange(of: frame.unavailableReason, initial: true) { _, reason in
                                unavailable = frame.isAvailable ? nil : NSLocalizedString(reason ?? "Spectrum unavailable", comment: "")
                            }
                            .onDisappear { unavailable = nil }
                    }
                }
                if let snapshot {
                    DeckPlot(snapshot: snapshot, bands: bypassed ? [] : bands, selected: selected?.id,
                             enabled: settings.isEnabled && !bypassed, colors: colors, pixel: 1 / scale)
                }
                if canEdit {
                    DeckInput(bands: bands, selected: selected?.id, sampleRate: sampleRate,
                              transactionID: transactionID,
                              select: { selection = $0 }, replace: setBands, edit: edit, cancel: cancel)
                }
                if let hover = hoverLocation, plotSize.width > 1, plotSize.height > 1 {
                    let rect = DeckPlot.bounds(plotSize)
                    if rect.contains(hover) {
                        let normX = max(0, min(1, Double((hover.x - rect.minX) / rect.width)))
                        let freqHz = Plot.frequencyHz(forNormalizedX: normX, sampleRate: sampleRate)
                        let cursorGainDb = Plot.gainDb(forNormalizedY: Double((hover.y - rect.minY) / rect.height))
                        let curveDb = snapshot.map { snap -> Double in
                            let idx = max(0, min(snap.magnitudeDb.count - 1, Int((normX * Double(snap.magnitudeDb.count - 1)).rounded())))
                            return snap.magnitudeDb[idx]
                        } ?? cursorGainDb
                        let freqLabel = freqHz >= 1_000
                            ? shownNumber("%.2f kHz", freqHz / 1_000.0)
                            : String(format: "%.0f Hz", freqHz)
                        let dbLabel = shownNumber("%+.1f dB", curveDb)
                        ZStack(alignment: .topLeading) {
                            Path { path in
                                path.move(to: CGPoint(x: hover.x, y: rect.minY))
                                path.addLine(to: CGPoint(x: hover.x, y: rect.maxY))
                            }
                            .stroke(colors.prussian.color.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                            Text("\(freqLabel) · \(dbLabel)")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(colors.instrumentPaper.color.opacity(0.95), in: RoundedRectangle(cornerRadius: 4))
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(colors.secondaryInk.color.opacity(0.5), lineWidth: 0.5))
                                .offset(
                                    x: min(max(rect.minX, hover.x - 54), max(rect.minX, rect.maxX - 116)),
                                    y: max(rect.minY, 4)
                                )
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .allowsHitTesting(false)
                    }
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { plotSize = geo.size }
                        .onChange(of: geo.size) { _, newSize in plotSize = newSize }
                }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverLocation = location
                case .ended:
                    hoverLocation = nil
                }
            }
            .modifier(MasteringEQPencilSqueezeModifier {
                handlePencilSqueeze()
            })
            .frame(height: height)
            .focusable(canEdit)
            .onKeyPress(.leftArrow) { nudge(frequency: 1 / 1.02) }
            .onKeyPress(.rightArrow) { nudge(frequency: 1.02) }
            .onKeyPress(.upArrow) { nudge(gain: 0.1) }
            .onKeyPress(.downArrow) { nudge(gain: -0.1) }
            if phase, let snapshot {
                phaseStrip(snapshot).frame(height: 64)
            }
            VStack(alignment: .leading, spacing: 4) {
                if !bypassed, snapshot?.headphoneCorrectionDb != nil {
                    Label("Headphone correction", systemImage: "line.diagonal")
                }
                if spectrumUnavailable {
                    Text(unavailable ?? String(localized: "Output spectrum unavailable"))
                    Text("Editing EQ curve without live spectrum")
                } else if active {
                    Text(controller.isPlaying ? "Output spectrum · Louder channel" : "Output spectrum · Paused")
                } else {
                    Text("Profile preview · Inactive output")
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(colors.steelReference.color)
            .padding(.horizontal, 8).padding(.bottom, 8)
        }
        .padding(.horizontal, 4)
        .foregroundStyle(colors.primaryInk.color)
        .background(colors.instrumentPaper.color)
        .border(colors.secondaryInk.color, width: 1 / scale)
    }

    private func handlePencilSqueeze() {
        if bands.count > 1 {
            if let currentID = selection,
               let idx = bands.firstIndex(where: { $0.id == currentID }) {
                selection = bands[(idx + 1) % bands.count].id
            } else {
                selection = bands.first?.id
            }
        } else if active {
            controller.isEQBypassedForCompare.toggle()
        }
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
    }

    private func nudge(frequency: Double = 1, gain: Double = 0) -> KeyPress.Result {
        guard canEdit, let selected, let i = bands.firstIndex(where: { $0.id == selected.id }) else { return .ignored }
        if gain != 0, !Plot.supportsGainAdjustment(selected.filterType) { return .ignored }
        if !isNudgingWithKeyboard {
            isNudgingWithKeyboard = true
            edit(true)
        }
        var changed = bands
        if gain != 0 {
            changed[i].gainDb = Plot.clampGainDb(selected.gainDb + gain)
        } else {
            changed[i].frequencyHz = Plot.clampFrequency(selected.frequencyHz * frequency, sampleRate: sampleRate)
        }
        setBands(changed)
        nudgeCommitTask?.cancel()
        nudgeCommitTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            guard isNudgingWithKeyboard else { return }
            isNudgingWithKeyboard = false
            nudgeCommitTask = nil
            edit(false)
        }
        return .handled
    }

    private func spectrum(_ frame: AudioMeterSnapshot) -> some View {
        Canvas { context, size in
            guard frame.isAvailable else { return }
            let rect = DeckPlot.bounds(size)
            let upper = min(20_000, sampleRate / 2)
            for (i, level) in frame.spectrum48.enumerated() where level > 0 {
                let hz = 28 * pow(upper / 28, (Double(i) + 0.5) / 48)
                let x = rect.minX + rect.width * Plot.normalizedX(forFrequencyHz: hz)
                let h = rect.height * CGFloat(min(1, level))
                let bar = CGRect(x: x - 1, y: rect.maxY - h, width: 2, height: h)
                context.fill(Path(bar), with: .color(colors.steelReference.color.opacity(0.42)))
            }
        }
        .accessibilityHidden(true)
    }

    private func phaseStrip(_ response: EQResponseSnapshot) -> some View {
        Canvas { context, size in
            let rect = DeckPlot.bounds(size)
            let line = CGRect(x: rect.minX, y: 32, width: rect.width, height: 1 / scale)
            context.fill(Path(line), with: .color(colors.secondaryInk.color))
            for (label, y) in [("+180°", 8.0), ("−180°", 56.0)] {
                context.draw(Text(label).font(.caption2.monospaced()).foregroundColor(colors.secondaryInk.color),
                             at: CGPoint(x: rect.minX - 6, y: y), anchor: .trailing)
            }
            var path = Path()
            for run in Plot.continuousPhaseSegments(phaseDegrees: response.phaseDegrees) {
                for i in run {
                    let x = rect.minX + rect.width * Plot.normalizedX(forFrequencyHz: response.frequenciesHz[i])
                    let y = 4 + 56 * Plot.normalizedY(forPhaseDegrees: response.phaseDegrees[i])
                    if i == run.lowerBound { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            context.stroke(path, with: .color(colors.prussian.color), lineWidth: 1.5)
        }
        .accessibilityLabel("Phase response from minus 180 to plus 180 degrees")
    }

    @ViewBuilder private var inspector: some View {
        if let band = selected, let index = bands.firstIndex(where: { $0.id == band.id }) {
            VStack(spacing: 4) {
                HStack {
                    Menu {
                        ForEach(Array(bands.enumerated()), id: \.element.id) { i, item in
                            Button("\(i + 1) · \(item.frequencyHz.formatted(.number.precision(.fractionLength(0)))) Hz") { selection = item.id }
                        }
                    } label: {
                        Label("Filter \(index + 1)", systemImage: "list.number").frame(minHeight: 44)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        setBands(bands.filter { $0.id != band.id })
                        selection = nil
                    } label: {
                        Image(systemName: "trash").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Delete filter \(index + 1)")
                }
                ParametricFilterRow(band: Binding(get: { band }, set: { next in
                    var changed = bands
                    changed[index] = next
                    setBands(changed)
                }), sampleRate: sampleRate, onEdit: edit)
            }
            .disabled(!canEdit)
        } else {
            Text(settings.isEnabled ? "Add a filter to begin." : "Enable the equalizer to tune filters.")
                .font(.footnote)
        }
    }
}

private struct DeckPlot: View {
    let snapshot: EQResponseSnapshot
    let bands: [EQBand]
    let selected: UUID?
    let enabled: Bool
    let colors: WaveKReferencePalette
    let pixel: CGFloat

    nonisolated static func bounds(_ size: CGSize) -> CGRect {
        CGRect(x: 44, y: 22, width: max(1, size.width - 66), height: max(1, size.height - 58))
    }

    var body: some View {
        Canvas { context, size in
            let rect = Self.bounds(size)
            let ink = colors.primaryInk.color
            let accent = colors.terracottaLow.color
            let rule = colors.secondaryInk.color
            func x(_ hz: Double) -> CGFloat { rect.minX + rect.width * Plot.normalizedX(forFrequencyHz: hz) }
            func y(_ db: Double) -> CGFloat { rect.minY + rect.height * Plot.normalizedY(forGainDb: db) }
            func curve(_ values: [Double]) -> Path {
                var path = Path()
                for i in values.indices {
                    let p = CGPoint(x: x(snapshot.frequenciesHz[i]), y: y(values[i]))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                return path
            }
            for tick in Plot.visibleFrequencyTicks(plotWidth: rect.width) {
                let xx = x(tick.frequencyHz)
                context.fill(Path(CGRect(x: xx, y: rect.minY, width: pixel, height: rect.height)),
                             with: .color(rule.opacity(0.4)))
                context.draw(Text(tick.label).font(.caption2.monospaced()).foregroundColor(rule),
                             at: CGPoint(x: xx, y: rect.maxY + 21))
            }
            for db in Plot.standardGainTicksDb {
                let yy = (y(db) / pixel).rounded() * pixel
                context.fill(Path(CGRect(x: rect.minX, y: yy, width: rect.width, height: pixel)),
                             with: .color(db == 0 ? ink : rule.opacity(0.4)))
                let label = db > 0 ? "+\(Int(db))" : "\(Int(db))"
                context.draw(Text(label).font(.caption2.monospaced()).foregroundColor(rule),
                             at: CGPoint(x: rect.minX - 12, y: yy), anchor: .trailing)
            }
            if let headphone = snapshot.headphoneCorrectionDb {
                context.stroke(curve(headphone), with: .color(colors.steelReference.color),
                               style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
            context.stroke(curve(snapshot.magnitudeDb), with: .color(ink), lineWidth: 2)
            if enabled, let band = bands.first(where: { $0.id == selected }), band.isEnabled {
                let response = EQResponseSnapshotBuilder.singleBandCurve(
                    band: band, frequenciesHz: snapshot.frequenciesHz, sampleRate: snapshot.sampleRate
                )
                context.stroke(curve(response), with: .color(accent), lineWidth: 1.5)
            }
            // Paint the selected node last so coincident filters remain legible.
            let order = bands.indices.filter { bands[$0].id != selected } + bands.indices.filter { bands[$0].id == selected }
            for i in order {
                let band = bands[i]
                let chosen = band.id == selected
                let xx = x(band.frequencyHz)
                let yy = y(Plot.supportsGainAdjustment(band.filterType) ? band.gainDb : 0)
                if chosen, let nearest = snapshot.frequenciesHz.indices.min(by: {
                    abs(snapshot.frequenciesHz[$0] - band.frequencyHz) < abs(snapshot.frequenciesHz[$1] - band.frequencyHz)
                }) {
                    var leader = Path()
                    leader.move(to: CGPoint(x: xx, y: yy))
                    leader.addLine(to: CGPoint(x: xx, y: y(snapshot.magnitudeDb[nearest])))
                    context.stroke(leader, with: .color(accent), lineWidth: 1)
                }
                let radius: CGFloat = chosen ? (i >= 99 ? 13 : 10) : 6
                let node = Path(ellipseIn: CGRect(x: xx - radius, y: yy - radius, width: 2 * radius, height: 2 * radius))
                let color = chosen ? accent : ink
                let solid = chosen && enabled && band.isEnabled
                context.fill(node, with: .color(solid ? color : colors.instrumentPaper.color))
                context.stroke(node, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: band.isEnabled ? [] : [2, 2]))
                if chosen {
                    context.draw(Text("\(i + 1)").font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(solid ? colors.instrumentPaper.color : color), at: CGPoint(x: xx, y: yy))
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityLabel("Combined EQ response, 20 hertz to \(Int(Plot.maxEditableFrequencyHz(sampleRate: snapshot.sampleRate))) hertz, plus or minus 18 decibels")
    }
}

extension EQFilterType {
    var mobileFilterName: String {
        switch self {
        case .peaking: String(localized: "Peaking")
        case .lowShelf: String(localized: "Low Shelf")
        case .highShelf: String(localized: "High Shelf")
        case .lowPass: String(localized: "Low Pass")
        case .highPass: String(localized: "High Pass")
        case .notch: String(localized: "Notch")
        case .bandPass: String(localized: "Band Pass")
        case .allPass: String(localized: "All Pass")
        }
    }
}

/// Reject pans outside handles before they compete with the enclosing list.
/// Pinch, pan and the context menu are mutually exclusive transactions.
private struct DeckInput: UIViewRepresentable {
    let bands: [EQBand]
    let selected: UUID?
    let sampleRate: Double
    let transactionID: AnyHashable
    let select: (UUID?) -> Void
    let replace: ([EQBand]) -> Void
    let edit: (Bool) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let c = context.coordinator
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.drag(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = c
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        pinch.delegate = c
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        for gesture in [pan, pinch, single, double] { view.addGestureRecognizer(gesture) }
        c.panRecognizer = pan
        c.pinchRecognizer = pinch
        c.activeRecognizers = [pan, pinch]
        c.lastTransactionID = transactionID
        view.addInteraction(UIContextMenuInteraction(delegate: c))
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let c = context.coordinator
        c.input = self
        if c.lastTransactionID != transactionID {
            c.lastTransactionID = transactionID
            c.invalidateActiveGestures()
        }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
        var input: DeckInput
        weak var panRecognizer: UIPanGestureRecognizer?
        weak var pinchRecognizer: UIPinchGestureRecognizer?
        var activeRecognizers: [UIGestureRecognizer] = []
        var lastTransactionID: AnyHashable?
        private weak var activeGesture: UIGestureRecognizer?
        private var initial: EQBand?
        private var touched: UUID?
        private var lastChange: TimeInterval = 0
        init(_ input: DeckInput) { self.input = input }

        func invalidateActiveGestures() {
            let hadActive = initial != nil
            activeGesture = nil
            initial = nil
            touched = nil
            for recognizer in activeRecognizers {
                if recognizer.state == .began || recognizer.state == .changed {
                    recognizer.isEnabled = false
                    recognizer.isEnabled = true
                }
            }
            if hadActive {
                input.cancel()
            }
        }

        private func hit(_ point: CGPoint, in view: UIView, cycle: Bool = false) -> UUID? {
            let rect = DeckPlot.bounds(view.bounds.size)
            func candidate(_ bands: [EQBand], current: UUID?) -> UUID? {
                Plot.hitTestBand(pointX: point.x - rect.minX, pointY: point.y - rect.minY,
                                 plotWidth: rect.width, plotHeight: rect.height, bands: bands,
                                 selectedBandID: current, hitRadius: 22)
            }
            if !cycle, let id = candidate(input.bands.filter { $0.id == input.selected }, current: nil) { return id }
            return candidate(input.bands, current: cycle ? input.selected : nil)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        // A node is held: the list and the sheet wait until this drag is over.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer === panRecognizer && touched != nil && otherGestureRecognizer is UIPanGestureRecognizer
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if let active = activeGesture, active !== gestureRecognizer {
                return false
            }
            if gestureRecognizer === panRecognizer {
                return touched != nil
            }
            if gestureRecognizer === pinchRecognizer {
                return input.selected != nil
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if let active = activeGesture, active !== gestureRecognizer {
                return false
            }
            if gestureRecognizer === panRecognizer {
                guard let view = gestureRecognizer.view else { return false }
                touched = hit(touch.location(in: view), in: view)
                return touched != nil
            }
            if gestureRecognizer === pinchRecognizer {
                return input.selected != nil
            }
            return true
        }

        private func update(_ id: UUID, _ change: (inout EQBand) -> Void) {
            var bands = input.bands
            guard let i = bands.firstIndex(where: { $0.id == id }) else { return }
            change(&bands[i])
            input.replace(bands)
        }

        @objc func tap(_ tap: UITapGestureRecognizer) {
            guard activeGesture == nil, let view = tap.view else { return }
            let point = tap.location(in: view)
            let double = tap.numberOfTapsRequired == 2
            if let id = hit(point, in: view, cycle: !double) {
                input.select(id)
                if double {
                    update(id) { if Plot.supportsGainAdjustment($0.filterType) { $0.gainDb = 0 } }
                }
            } else if double, input.bands.count < EqualizerDSP.maxActiveBands - 10 {
                let rect = DeckPlot.bounds(view.bounds.size)
                guard rect.contains(point) else { return }
                let hz = Plot.frequencyHz(forNormalizedX: (point.x - rect.minX) / rect.width, sampleRate: input.sampleRate)
                let gain = Plot.gainDb(forNormalizedY: (point.y - rect.minY) / rect.height)
                let band = EQBand(frequencyHz: hz, gainDb: gain)
                input.replace(input.bands + [band])
                input.select(band.id)
            }
        }

        @objc func drag(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let translation = pan.translation(in: view)
            let rect = DeckPlot.bounds(view.bounds.size)
            transact(from: pan, id: touched) { [sampleRate = input.sampleRate] band, start in
                let x = Plot.normalizedX(forFrequencyHz: start.frequencyHz) + translation.x / rect.width
                let y = Plot.normalizedY(forGainDb: start.gainDb) + translation.y / rect.height
                if translation.x != 0 { band.frequencyHz = Plot.frequencyHz(forNormalizedX: x, sampleRate: sampleRate) }
                if translation.y != 0, Plot.supportsGainAdjustment(start.filterType) {
                    band.gainDb = Plot.gainDb(forNormalizedY: y)
                }
            }
        }

        @objc func pinch(_ pinch: UIPinchGestureRecognizer) {
            transact(from: pinch, id: input.selected) { band, start in
                band.q = Plot.adjustedQ(currentQ: start.q, pinchScale: pinch.scale)
            }
        }

        private func transact(from recognizer: UIGestureRecognizer, id: UUID?, change: (inout EQBand, EQBand) -> Void) {
            let state = recognizer.state
            if state == .began {
                guard activeGesture == nil, let start = input.bands.first(where: { $0.id == id }) else { return }
                activeGesture = recognizer
                initial = start
                input.select(start.id)
                input.edit(true)
            }
            guard activeGesture === recognizer, let start = initial else { return }
            if state == .cancelled || state == .failed {
                activeGesture = nil
                initial = nil
                input.cancel()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            if state == .changed && now - lastChange < 1.0 / 60 { return }
            lastChange = now
            update(start.id) { change(&$0, start) }
            if state == .ended {
                activeGesture = nil
                initial = nil
                input.edit(false)
            }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint)
            -> UIContextMenuConfiguration? {
            guard activeGesture == nil,
                  let view = interaction.view, let id = hit(location, in: view),
                  let band = input.bands.first(where: { $0.id == id }) else { return nil }
            input.select(id)
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                var actions = EQFilterType.allCases.map { type in
                    UIAction(title: type.mobileFilterName, state: type == band.filterType ? .on : .off) { [weak self] _ in
                        self?.update(id) { $0.filterType = type }
                    }
                }
                actions.append(UIAction(title: band.isEnabled ? String(localized: "Disable") : String(localized: "Enable")) { [weak self] _ in
                    self?.update(id) { $0.isEnabled.toggle() }
                })
                actions.append(UIAction(title: String(localized: "Delete"), attributes: .destructive) { [weak self] _ in
                    guard let self else { return }
                    self.input.replace(self.input.bands.filter { $0.id != id })
                })
                return UIMenu(children: actions)
            }
        }
    }
}

private struct MasteringEQPencilSqueezeModifier: ViewModifier {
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

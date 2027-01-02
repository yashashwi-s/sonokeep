import AppKit
import SwiftUI
import SonoKeepAudio
import SonoKeepCore

private typealias Plot = EQPlotGeometry

/// Shared transaction ownership key for both Mastering EQ Deck direct manipulation and numeric row sliders.
struct EQEditTransactionIdentity: Equatable {
    let trackID: UUID?
    let route: ResolvedAutoEQRoute
    let deviceUID: String?
    let sampleRate: Double
    let presetID: String
    let presetRevision: Int
    let protected: Bool
    let active: Bool
}

private struct EQDeckConfiguration: Equatable {
    var atomicConfig: EqualizerDSP.AtomicConfigurationSnapshot
    var displayedBands: [EQBand]
    let isActive: Bool
    let isProtected: Bool
    let selected: UUID?
    let revision: Int

    nonisolated func response() async -> (EQResponseSnapshot, [Double]) {
        let effectiveProfile = isProtected ? nil : atomicConfig.headphoneProfile
        let evaluatedConfig = EqualizerDSP.AtomicConfigurationSnapshot(
            isEnabled: isActive && !isProtected,
            sampleRate: atomicConfig.sampleRate,
            preampDb: atomicConfig.preampDb,
            graphicGainsDb: atomicConfig.graphicGainsDb,
            parametricBands: displayedBands,
            headphoneProfile: effectiveProfile,
            version: UInt64(truncatingIfNeeded: revision)
        )
        let snapshot = EQResponseSnapshotBuilder.evaluate(
            configuration: evaluatedConfig,
            sampleCount: Plot.macSampleCount
        )
        guard isActive, !isProtected,
              let band = displayedBands.first(where: { $0.id == selected }),
              band.isEnabled else { return (snapshot, []) }
        return (snapshot, EQResponseSnapshotBuilder.singleBandCurve(
            band: band, frequenciesHz: snapshot.frequenciesHz, sampleRate: evaluatedConfig.sampleRate
        ))
    }
}

struct MasteringEQDeck: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.skPalette) private var theme
    @Environment(\.displayScale) private var scale
    @Binding var selected: UUID?
    @Binding var expanded: Bool
    let bands: [EQBand]
    let revision: Int
    let commit: ([EQBand]) -> Void
    let capturedTelemetry: AudioMeterSnapshot?

    @State private var phase: Bool

    init(
        selected: Binding<UUID?>,
        expanded: Binding<Bool>,
        bands: [EQBand],
        revision: Int,
        commit: @escaping ([EQBand]) -> Void,
        initialPhase: Bool = false,
        capturedTelemetry: AudioMeterSnapshot? = nil
    ) {
        self._selected = selected
        self._expanded = expanded
        self.bands = bands
        self.revision = revision
        self.commit = commit
        self.capturedTelemetry = capturedTelemetry
        self._phase = State(initialValue: initialPhase)
    }
    @State private var snapshot = EQResponseSnapshot.flat()
    @State private var filter: [Double] = []
    @State private var startBand: EQBand?
    @State private var dragNormalizedX: Double?
    @State private var dragNormalizedY: Double?
    @State private var startTransaction: EQEditTransactionIdentity?
    @State private var draft: [EQBand]?
    @State private var previewTask: Task<Void, Never>?
    @State private var wheelTask: Task<Void, Never>?
    @State private var lastPreviewVersion: UInt64?
    @State private var inViewport = true
    @FocusState private var focused: Bool

    private var eq: EqualizerDSP { state.playbackEngine.equalizer }
    private var isComparing: Bool { state.isEQComparing }
    private var rate: Double { eq.sampleRate }
    private var protected: Bool { state.playbackEngine.protectedOutputDSPStatus.isBypassed || state.isABXBlindSessionActive }
    private var active: Bool { !protected && eq.isEnabled && state.activeAutoEQRoute.effectiveEQEnabled }
    private var ref: WaveKReferencePalette { .resolved(isDark: scheme == .dark).themed(theme.resolved) }
    private var displayed: [EQBand] { draft ?? bands }
    private var index: Int? { displayed.firstIndex { $0.id == selected } }
    private var transactionIdentity: EQEditTransactionIdentity {
        EQEditTransactionIdentity(
            trackID: state.currentTrack?.id,
            route: state.activeAutoEQRoute,
            deviceUID: state.activeOutputDevice?.uid,
            sampleRate: rate,
            presetID: state.activeEQPreset.id,
            presetRevision: revision,
            protected: protected,
            active: active
        )
    }
    private var configuration: EQDeckConfiguration {
        let atomic = eq.captureAtomicConfiguration()
        return EQDeckConfiguration(
            atomicConfig: atomic,
            displayedBands: displayed,
            isActive: active,
            isProtected: protected,
            selected: selected,
            revision: revision
        )
    }

    var body: some View {
        let config = configuration
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Mastering EQ").font(.system(size: 13, weight: .semibold))
                Text(active && !isComparing ? "Combined response" : "EQ bypassed")
                    .foregroundStyle(ref.secondaryInk.color)
                Spacer()
                Toggle("Compare A/B", isOn: Binding(get: { isComparing }, set: { state.setEQComparing($0) })).accentCheckbox()
                    .disabled(protected || !(isComparing || eq.isEffectivelyActive))
                    .help("Turns equalizer and headphone correction off, at about the same loudness")
                Toggle("Phase", isOn: $phase).accentCheckbox()
                Button {
                    expanded.toggle()
                } label: {
                    Label(expanded ? "Compact" : "Expand", systemImage: expanded
                          ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
            }.padding(.horizontal, 12).padding(.vertical, 8)
            if protected {
                Text(state.isABXBlindSessionActive ? "Blind comparison · Response hidden" : "Protected output · DSP bypassed")
                    .padding(.horizontal, 12).foregroundStyle(ref.terracottaLow.color)
            }
            plot
            if isComparing, eq.loudnessGainDb >= 0.5 {
                Text("The equalizer makes the music about \(shownNumber("%.1f", eq.loudnessGainDb)) dB louder. Louder often seems better.")
                    .foregroundStyle(ref.secondaryInk.color).padding(.horizontal, 12)
            }
            if phase, !protected {
                EQDeckChart(snapshot: snapshot, filter: [], bands: [], selected: nil, ref: ref,
                            scale: scale, phase: true, active: active)
                    .equatable()
                    .frame(height: 64)
                    .accessibilityLabel("Phase, plus or minus 180 degrees")
            }
            if !protected, snapshot.headphoneCorrectionDb != nil {
                HStack(spacing: 6) {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 4))
                        path.addLine(to: CGPoint(x: 30, y: 4))
                    }.stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).frame(width: 30, height: 8)
                    Text("Headphone correction")
                }.foregroundStyle(ref.steelReference.color).padding(.horizontal, 12)
            }
            Text(readout).font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(index == nil ? ref.secondaryInk.color : ref.terracottaLow.color).padding(.horizontal, 12).padding(.vertical, 8)
        }
        .controlSize(.small).font(.system(size: 11, weight: .medium))
        .foregroundStyle(ref.primaryInk.color)
        .frame(minWidth: 420, maxWidth: .infinity)
        .background(ref.instrumentPaper.color, in: RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: SKTokens.cardRadius, style: .continuous).strokeBorder(focused ? ref.terracottaLow.color : theme.hairline, lineWidth: 1 / scale))
        .task(id: config) {
            guard !Task.isCancelled else { return }
            let result = await config.response()
            guard !Task.isCancelled else { return }
            if snapshot != result.0 || filter != result.1 {
                (snapshot, filter) = result
            }
        }
        .onChange(of: bands, initial: true) { _, new in
            cancel()
            if !new.contains(where: { $0.id == selected }) { selected = new.first?.id }
        }
        .onChange(of: transactionIdentity) { _, _ in cancel() }
        .onChange(of: state.effectiveHeadphoneProfileID(in: state.preferences)) { _, _ in cancel() }
        .onDisappear {
            cancel()
            state.setEQComparing(false)
        }
        .onChange(of: protected) { _, new in if new { state.setEQComparing(false) } }
    }

    private var readout: String {
        guard !protected else { return String(localized: "Editing unavailable") }
        guard let index else { return String(localized: "Double-click to add a peaking filter") }
        let band = displayed[index]
        let gain = Plot.supportsGainAdjustment(band.filterType) ? shownNumber("%+.1f dB", band.gainDb) : String(localized: "Gain locked")
        return shownNumber("%02d   %.1f Hz   %@   Q %.2f", index + 1, band.frequencyHz, gain, band.q)
            + (band.isEnabled ? "" : String(localized: "   Off"))
    }

    private var plot: some View {
        GeometryReader { proxy in
            let region = EQDeckChart.region(proxy.size, phase: false)
            ZStack(alignment: .topLeading) {
                EQDeckSpectrum(ref: ref, observing: inViewport && !protected, protected: protected, captured: capturedTelemetry)
                EQDeckChart(snapshot: protected ? .flat() : snapshot, filter: active ? filter : [],
                            bands: protected ? [] : displayed, selected: selected,
                            ref: ref, scale: scale, phase: false, active: active)
                    .equatable()
                if !protected {
                    EQPointerSurface(
                        down: { location, clicks in down(location, clicks, region) },
                        drag: { delta, fine in drag(delta, fine, region) },
                        up: { if startBand != nil { finish() } },
                        scroll: { delta in scroll(delta) },
                        menu: { location in menu(at: location, region) }
                    )
                }
            }
        }
        .frame(height: expanded ? 300 : 200)
        .onGeometryChange(for: Bool.self) { proxy in
            guard let bounds = proxy.bounds(of: .scrollView(axis: .vertical)) else { return true }
            return bounds.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { inViewport = $0 }
        .quietFocusable().focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
            guard !protected, index != nil else { return .ignored }
            let direction = key.key == .leftArrow || key.key == .downArrow ? -1.0 : 1.0
            let step = key.modifiers.contains(.shift) ? direction / 10 : direction
            if key.modifiers.contains(.option) { adjust(q: step) }
            else if key.key == .leftArrow || key.key == .rightArrow { adjust(hz: step) }
            else { adjust(db: step) }
            return .handled
        }
        .onExitCommand { cancel() }
        .help("Double-click to add a filter or reset gain. Shift-drag for precision. Option-scroll for Q. Right-click for filter options.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mastering EQ. Output spectrum · Louder channel")
        .accessibilityValue(readout)
        .accessibilityAction(named: "Increase frequency") { adjust(hz: 1) }
        .accessibilityAction(named: "Decrease frequency") { adjust(hz: -1) }
        .accessibilityAction(named: "Increase gain") { adjust(db: 1) }
        .accessibilityAction(named: "Decrease gain") { adjust(db: -1) }
        .accessibilityAction(named: "Increase Q") { adjust(q: 1) }
        .accessibilityAction(named: "Decrease Q") { adjust(q: -1) }
    }

    private func hit(_ point: CGPoint, _ rect: CGRect, cycle: Bool) -> UUID? {
        func resolve(_ candidates: [EQBand], after id: UUID?) -> UUID? {
            Plot.hitTestBand(pointX: point.x - rect.minX, pointY: point.y - rect.minY,
                             plotWidth: rect.width, plotHeight: rect.height, bands: candidates,
                             selectedBandID: id, hitRadius: 10)
        }
        if !cycle, let index, let current = resolve([displayed[index]], after: nil) { return current }
        return resolve(displayed, after: cycle ? selected : nil)
    }

    private func down(_ point: CGPoint, _ clicks: Int, _ rect: CGRect) {
        focused = true
        finish()
        if let id = hit(point, rect, cycle: clicks == 1) {
            selected = id
            guard let band = bands.first(where: { $0.id == id }) else { return }
            if clicks == 2 {
                if Plot.supportsGainAdjustment(band.filterType) { edit(id) { $0.gainDb = 0 } }
            } else {
                startBand = band
                dragNormalizedX = Plot.normalizedX(forFrequencyHz: band.frequencyHz)
                dragNormalizedY = Plot.normalizedY(forGainDb: band.gainDb)
                startTransaction = transactionIdentity
            }
        } else if clicks == 2, rect.contains(point),
                  bands.count < EqualizerDSP.maxActiveBands - EqualizerDSP.graphicBandCount {
            let hz = Plot.frequencyHz(forNormalizedX: (point.x - rect.minX) / rect.width, sampleRate: rate)
            let db = Plot.gainDb(forNormalizedY: (point.y - rect.minY) / rect.height)
            let band = EQBand(frequencyHz: hz, gainDb: db)
            selected = band.id
            commit(bands + [band])
        }
    }

    private func drag(_ step: CGSize, _ fine: Bool, _ rect: CGRect) {
        guard let band = startBand,
              startTransaction == transactionIdentity,
              !protected,
              let i = bands.firstIndex(where: { $0.id == band.id }) else {
            cancel()
            return
        }
        let factor = fine ? 0.1 : 1.0
        let baseX = dragNormalizedX ?? Plot.normalizedX(forFrequencyHz: band.frequencyHz)
        let nextX = max(0.0, min(1.0, baseX + factor * step.width / rect.width))
        dragNormalizedX = nextX
        var next = bands
        next[i].frequencyHz = Plot.frequencyHz(forNormalizedX: nextX, sampleRate: rate)
        if Plot.supportsGainAdjustment(band.filterType) {
            let baseY = dragNormalizedY ?? Plot.normalizedY(forGainDb: band.gainDb)
            let nextY = max(0.0, min(1.0, baseY + factor * step.height / rect.height))
            dragNormalizedY = nextY
            next[i].gainDb = Plot.gainDb(forNormalizedY: nextY)
        }
        preview(next)
    }

    private func scroll(_ delta: Double) {
        guard let index, startBand == nil, !protected else { return }
        if startTransaction == nil {
            startTransaction = transactionIdentity
        } else if startTransaction != transactionIdentity {
            cancel()
            return
        }
        let capturedTx = transactionIdentity
        var next = displayed
        next[index].q = Plot.adjustedQ(currentQ: next[index].q, scrollDelta: delta)
        preview(next)
        wheelTask?.cancel()
        wheelTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled {
                if self.transactionIdentity == capturedTx {
                    finish()
                } else {
                    cancel()
                }
            }
        }
    }

    private func preview(_ next: [EQBand]) {
        guard !protected, startTransaction == nil || startTransaction == transactionIdentity else {
            cancel()
            return
        }
        draft = next
        let capturedTx = transactionIdentity
        guard active, previewTask == nil else { return }
        previewTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let draft, active, !protected,
                  self.transactionIdentity == capturedTx else {
                previewTask = nil
                return
            }
            eq.parametricBands = draft
            lastPreviewVersion = eq.parametricVersion
            previewTask = nil
        }
    }

    private func finish() {
        let result = draft
        let txMatches = startTransaction == nil || startTransaction == transactionIdentity
        clearDraft()
        if let result, result != bands, !protected, txMatches {
            commit(result)
        } else if result != nil || lastPreviewVersion != nil {
            restorePreview()
        }
        lastPreviewVersion = nil
    }

    private func clearDraft() {
        previewTask?.cancel()
        wheelTask?.cancel()
        previewTask = nil
        wheelTask = nil
        startBand = nil
        dragNormalizedX = nil
        dragNormalizedY = nil
        startTransaction = nil
        draft = nil
    }

    private func restorePreview() {
        // Restore only while the engine still holds this gesture's exact parametric revision.
        if let version = lastPreviewVersion, eq.parametricVersion == version {
            eq.parametricBands = bands
        }
    }

    private func cancel() {
        clearDraft()
        restorePreview()
        lastPreviewVersion = nil
    }

    private func edit(_ id: UUID, _ update: (inout EQBand) -> Void) {
        guard !protected, let i = displayed.firstIndex(where: { $0.id == id }) else { return }
        var next = displayed
        update(&next[i])
        draft = next
        finish()
    }

    private func adjust(hz: Double = 0, db: Double = 0, q: Double = 0) {
        guard let selected else { return }
        edit(selected) { band in
            if hz != 0 { band.frequencyHz = Plot.clampFrequency(band.frequencyHz * pow(2, hz / 12), sampleRate: rate) }
            if db != 0, Plot.supportsGainAdjustment(band.filterType) { band.gainDb = Plot.clampGainDb(band.gainDb + db) }
            if q != 0 { band.q = Plot.adjustedQ(currentQ: band.q, scrollDelta: q) }
        }
    }

    private func menu(at point: CGPoint, _ rect: CGRect) -> [EQMenuCommand] {
        guard let id = hit(point, rect, cycle: false), let band = displayed.first(where: { $0.id == id }) else { return [] }
        selected = id
        let filters: [(String, EQFilterType)] = [(String(localized: "Peaking"), .peaking), (String(localized: "Low Shelf"), .lowShelf),
                                                 (String(localized: "High Shelf"), .highShelf), (String(localized: "High Pass"), .highPass), (String(localized: "Low Pass"), .lowPass),
                                                 (String(localized: "Notch"), .notch), (String(localized: "Band Pass"), .bandPass), (String(localized: "All Pass"), .allPass)]
        var items = filters.map { name, type in
            EQMenuCommand(name, checked: type == band.filterType) { edit(id) { $0.filterType = type } }
        }
        items.append(EQMenuCommand(band.isEnabled ? String(localized: "Disable") : String(localized: "Enable")) { edit(id) { $0.isEnabled.toggle() } })
        items.append(EQMenuCommand(String(localized: "Delete Filter")) { cancel(); commit(bands.filter { $0.id != id }) })
        return items
    }
}

private struct EQMenuCommand {
    let name: String
    let checked: Bool
    let action: () -> Void
    init(_ name: String, checked: Bool = false, action: @escaping () -> Void) {
        self.name = name
        self.checked = checked
        self.action = action
    }
}

/// Local AppKit event handling leaves ordinary scroll events with the surrounding console.
private struct EQPointerSurface: NSViewRepresentable {
    let down: (CGPoint, Int) -> Void
    let drag: (CGSize, Bool) -> Void
    let up: () -> Void
    let scroll: (Double) -> Void
    let menu: (CGPoint) -> [EQMenuCommand]

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.events = self }

    final class Surface: NSView {
        var events: EQPointerSurface?
        var lastPoint = CGPoint.zero
        var commands: [EQMenuCommand] = []
        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
            let point = convert(event.locationInWindow, from: nil)
            lastPoint = point
            events?.down(point, event.clickCount)
        }
        override func mouseDragged(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let step = CGSize(width: point.x - lastPoint.x, height: point.y - lastPoint.y)
            lastPoint = point
            events?.drag(step, event.modifierFlags.contains(.shift))
        }
        override func mouseUp(with event: NSEvent) { events?.up() }
        override func scrollWheel(with event: NSEvent) {
            guard event.modifierFlags.contains(.option) else { super.scrollWheel(with: event); return }
            if event.scrollingDeltaY != 0 { events?.scroll(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.12 : 1)) }
        }
        override func rightMouseDown(with event: NSEvent) {
            commands = events?.menu(convert(event.locationInWindow, from: nil)) ?? []
            guard !commands.isEmpty else { return }
            let menu = NSMenu()
            for (i, command) in commands.enumerated() {
                let item = menu.addItem(withTitle: command.name, action: #selector(performCommand(_:)), keyEquivalent: "")
                item.tag = i
                item.state = command.checked ? .on : .off
                item.target = self
            }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            commands.removeAll()
        }
        @objc private func performCommand(_ item: NSMenuItem) {
            guard commands.indices.contains(item.tag) else { return }
            commands[item.tag].action()
        }
    }
}

// Keep 30 Hz frames local to this layer. The response and filter table only observe edits.
private struct EQDeckSpectrum: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var state: AppState
    @State private var telemetry = AudioMeterSnapshot.silent
    let ref: WaveKReferencePalette
    let observing: Bool
    let protected: Bool
    let captured: AudioMeterSnapshot?

    private var activeTelemetry: AudioMeterSnapshot { captured ?? telemetry }

    var body: some View {
        let current = activeTelemetry
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                guard current.isAvailable, !protected else { return }
                let rect = EQDeckChart.region(size, phase: false)
                let upper = min(20_000, current.sampleRate * 0.5)
                for (i, value) in current.spectrum48.prefix(48).enumerated() where value > 0 {
                    // Match AudioTelemetryTap's 28 Hz lower limit and independent −72...0 dBFS scale.
                    let hz = 28 * pow(upper / 28, (Double(i) + 0.5) / 48)
                    let x = rect.minX + rect.width * Plot.normalizedX(forFrequencyHz: hz)
                    let height = rect.height * CGFloat(value)
                    let bar = CGRect(x: x - 1, y: rect.maxY - height, width: 2, height: height)
                    context.fill(Path(bar), with: .color(ref.steelReference.color.opacity(0.48)))
                }
            }
            if !protected {
                Text(current.isAvailable ? String(localized: "Output spectrum · Louder channel") : current.unavailableReason ?? String(localized: "Output spectrum unavailable"))
                    .lineLimit(1)
                    .foregroundStyle(current.isAvailable ? ref.steelReference.color : ref.terracottaLow.color)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                    .background(current.isAvailable ? Color.clear : ref.terracottaLow.color.opacity(0.08))
            }
        }
        .modifier(TelemetrySubscription(active: observing && captured == nil, interval: reduceMotion ? 0.25 : 0) { telemetry = $0 })
        .onChange(of: state.currentTrack?.id) { _, _ in telemetry = .silent }
    }
}

private struct EQDeckChart: View, Equatable {
    let snapshot: EQResponseSnapshot
    let filter: [Double]
    let bands: [EQBand]
    let selected: UUID?
    let ref: WaveKReferencePalette
    let scale: CGFloat
    let phase: Bool
    let active: Bool

    static func region(_ size: CGSize, phase: Bool) -> CGRect {
        CGRect(x: 56, y: phase ? 7 : 28, width: max(1, size.width - 78),
               height: max(1, size.height - (phase ? 14 : 54)))
    }

    var body: some View {
        Canvas { context, size in
            let rect = Self.region(size, phase: phase)
            drawGrid(&context, rect)
            if phase {
                for segment in Plot.continuousPhaseSegments(phaseDegrees: snapshot.phaseDegrees) {
                    curve(&context, rect, snapshot.phaseDegrees, segment, ref.primaryInk.color, 1.5)
                }
            } else {
                let db = snapshot.magnitudeDb
                curve(&context, rect, db, db.indices, ref.primaryInk.color, 2)
                if let correction = snapshot.headphoneCorrectionDb {
                    curve(&context, rect, correction, correction.indices, ref.steelReference.color, 1, dash: [5, 3])
                }
                curve(&context, rect, filter, filter.indices, ref.terracottaLow.color, 1.5)
                for (i, band) in bands.enumerated() where band.id != selected {
                    node(&context, rect, band, i, selected: false)
                }
                if let i = bands.firstIndex(where: { $0.id == selected }) {
                    node(&context, rect, bands[i], i, selected: true)
                }
            }
        }
    }

    private func drawGrid(_ context: inout GraphicsContext, _ rect: CGRect) {
        let pixel = 1 / scale
        let ink = ref.secondaryInk.color
        let font = Font.system(size: 10, weight: .medium, design: .monospaced)
        let ticks = Plot.visibleFrequencyTicks(plotWidth: rect.width)
        for tick in ticks {
            let x = ((rect.minX + tick.normalizedX * rect.width) * scale).rounded() / scale
            context.fill(Path(CGRect(x: x, y: rect.minY, width: pixel, height: rect.height)), with: .color(ink.opacity(0.36)))
            if !phase {
                context.draw(Text(tick.label).font(font).foregroundColor(ink), at: CGPoint(x: x, y: rect.maxY + 14))
            }
        }
        let values: [Double] = phase ? [180, 0, -180] : Plot.standardGainTicksDb
        for value in values {
            let fraction = phase ? Plot.normalizedY(forPhaseDegrees: value) : Plot.normalizedY(forGainDb: value)
            let y = ((rect.minY + fraction * rect.height) * scale).rounded() / scale
            context.fill(Path(CGRect(x: rect.minX, y: y, width: rect.width, height: pixel)),
                         with: .color(ink.opacity(value == 0 ? 1 : 0.36)))
            let label = (value > 0 ? "+" : "") + String(Int(value)) + (phase ? "°" : "")
            context.draw(Text(label).font(font).foregroundColor(ink), at: CGPoint(x: rect.minX - 10, y: y), anchor: .trailing)
        }
        if !phase {
            context.draw(Text("dB/Hz").font(font).foregroundColor(ink),
                         at: CGPoint(x: rect.minX - 14, y: rect.maxY + 14), anchor: .trailing)
        }
    }

    private func curve(_ context: inout GraphicsContext, _ rect: CGRect, _ values: [Double],
                       _ indices: Range<Int>, _ ink: Color, _ width: CGFloat, dash: [CGFloat] = []) {
        var path = Path()
        for i in indices {
            let x = Plot.normalizedX(forFrequencyHz: snapshot.frequenciesHz[i])
            let y = phase ? Plot.normalizedY(forPhaseDegrees: values[i]) : (18 - values[i]) / 36
            let point = CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
            if i == indices.lowerBound { path.move(to: point) } else { path.addLine(to: point) }
        }
        var clipped = context
        clipped.clip(to: Path(rect.insetBy(dx: -1, dy: -1)))
        clipped.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: width, lineJoin: .round, dash: dash))
    }

    private func node(_ context: inout GraphicsContext, _ rect: CGRect, _ band: EQBand, _ index: Int, selected: Bool) {
        let db = Plot.supportsGainAdjustment(band.filterType) ? band.gainDb : 0
        let x = rect.minX + rect.width * Plot.normalizedX(forFrequencyHz: band.frequencyHz)
        let y = rect.minY + rect.height * Plot.normalizedY(forGainDb: db)
        let ink = selected ? ref.terracottaLow.color : ref.primaryInk.color
        if selected, active, band.isEnabled,
           let onCurve = snapshot.magnitudeDb(nearestToFrequencyHz: band.frequencyHz) {
            let composite = rect.minY + rect.height * Plot.normalizedY(forGainDb: onCurve)
            context.fill(Path(CGRect(x: x, y: min(y, composite), width: 1 / scale, height: abs(y - composite))),
                         with: .color(ink))
        }
        let dot = Path(ellipseIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12))
        let filled = active && band.isEnabled
        context.fill(dot, with: .color(filled ? ink : ref.instrumentPaper.color))
        context.stroke(dot, with: .color(ink), lineWidth: 1 / scale)
        let font = Font.system(size: index < 9 ? 9 : (index < 99 ? 7 : 6), weight: .semibold, design: .monospaced)
        context.draw(Text(String(index + 1)).font(font).foregroundColor(filled ? ref.instrumentPaper.color : ink),
                     at: CGPoint(x: x, y: y))
    }
}

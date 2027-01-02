import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// Wave 4 Audiophile DSP Lab:
/// 1. Interactive Parametric EQ transfer-function canvas (20 Hz–20 kHz) with draggable nodes & EqualizerAPO export.
/// 2. Real-time Partitioned FFT Convolution Engine (Room & Headphone Impulse Responses) with IR waveform preview.
/// 3. Stereo Channel Matrix, Polarity Flip, M/S Width & Roon-style Digital Headroom Management.
/// 4. Plexamp-inspired Loudness-Aware Sweet Fades & Silence Trimmer controls.
public struct Wave4DSPLabView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var selectedBandID: UUID? = nil
    @State private var curveTick: Int = 0
    @State private var pendingPersistTask: Task<Void, Never>? = nil
    @State private var containerWidth: CGFloat = 900

    // Buffered slider draft values during continuous drag (live-pushed to engine, persisted on release)
    @State private var activeDragSliderID: String? = nil
    @State private var draftConvWetDry: Double? = nil
    @State private var draftConvGainDb: Double? = nil
    @State private var draftHeadroomDb: Double? = nil
    @State private var draftBalance: Double? = nil
    @State private var draftStereoWidth: Double? = nil
    @State private var draftMaxSweetFade: Double? = nil
    @State private var draftSilenceThresholdDb: Double? = nil

    public init() {}

    private var isProtectedOrBlind: Bool {
        appState.playbackEngine.protectedOutputDSPStatus.isBypassed || appState.isABXBlindSessionActive
    }

    private var maxParametricBands: Int {
        EqualizerDSP.maxActiveBands - EqualizerDSP.graphicBandCount
    }

    private var isCompactLayout: Bool {
        containerWidth < 760
    }

    private var hairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            interactiveCurveSection
            hairline
            if isCompactLayout {
                VStack(alignment: .leading, spacing: 16) {
                    convolutionCard
                    stereoMatrixCard
                }
            } else {
                HStack(alignment: .top, spacing: 20) {
                    convolutionCard
                        .frame(maxWidth: .infinity, alignment: .leading)
                    stereoMatrixCard
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            hairline
            NightContourAndClippingPanel()
            hairline
            sweetFadesCard
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { containerWidth = width }
        }
        .onDisappear {
            flushPendingPersist()
            flushBufferedSliders()
        }
    }

    // MARK: - 1. Interactive Parametric EQ Transfer Curve

    private var interactiveCurveSection: some View {
        let bands = appState.playbackEngine.equalizer.parametricBands
        let atBandCap = bands.count >= maxParametricBands
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Frequency Response")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: String(localized: "Frequency Response"),
                    message: String(localized: "What all your EQ settings do together, from deep bass (left) to high treble (right). Above the middle line is louder, below is quieter. Drag a dot to change it.")
                )
                Spacer()
                Button("Add Peak Band") {
                    guard !isProtectedOrBlind, bands.count < maxParametricBands else { return }
                    var updated = appState.playbackEngine.equalizer.parametricBands
                    let newBand = EQBand(frequencyHz: 1_000, gainDb: 0.0, q: 1.4, filterType: .peaking, isEnabled: true)
                    updated.append(newBand)
                    appState.playbackEngine.equalizer.parametricBands = updated
                    appState.persistLiveEqualizerSettings(enableEQ: true)
                    selectedBandID = newBand.id
                    curveTick &+= 1
                }
                .controlSize(.small)
                .disabled(isProtectedOrBlind || atBandCap)

                Button("Export EqualizerAPO…") {
                    appState.presentExportEqualizerAPOPanel()
                }
                .controlSize(.small)
            }

            GeometryReader { geo in
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )

                    Canvas { context, size in
                        let _ = curveTick
                        drawGrid(in: &context, size: size)
                        drawResponseCurve(in: &context, size: size)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    if !isProtectedOrBlind {
                        ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
                            let pt = pointForBand(band, in: geo.size)
                            let isSelected = selectedBandID == band.id
                            let usesGain = EQPlotGeometry.supportsGainAdjustment(band.filterType)
                            Circle()
                                .fill(band.isEnabled ? (isSelected ? palette.ink : palette.accent) : palette.tertiaryInk)
                                .frame(width: isSelected ? 14 : 11, height: isSelected ? 14 : 11)
                                .overlay(
                                    Circle()
                                        .strokeBorder(palette.background, lineWidth: 2)
                                )
                                .position(pt)
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { value in
                                            guard !isProtectedOrBlind else { return }
                                            selectedBandID = band.id
                                            updateBandFromDrag(index: index, location: value.location, size: geo.size)
                                        }
                                        .onEnded { _ in
                                            flushPendingPersist()
                                        }
                                )
                                .help("\(Int(clamped: band.frequencyHz)) Hz · \(usesGain ? shownNumber("%+.1f dB", band.gainDb) : String(localized: "Gain locked")) · Q \(shownNumber("%.2f", band.q))")
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Parametric band \(index + 1), \(filterDisplayName(band.filterType))")
                                .accessibilityValue("\(Int(clamped: band.frequencyHz.rounded())) Hertz, \(usesGain ? String(localized: "\(shownNumber("%+.1f", band.gainDb)) decibels") : String(localized: "Gain locked")), Q \(shownNumber("%.2f", band.q))")
                                .accessibilityHint("Select to edit frequency, gain, and Q below, or adjust gain with arrow keys")
                                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction {
                                    selectedBandID = band.id
                                }
                                .accessibilityAdjustableAction { direction in
                                    guard !isProtectedOrBlind, usesGain else { return }
                                    selectedBandID = band.id
                                    let delta = direction == .increment ? 0.5 : -0.5
                                    mutateBand(index: index, immediatePersist: true) { b in
                                        b.gainDb = max(-18.0, min(18.0, ((b.gainDb + delta) * 2.0).rounded() / 2.0))
                                    }
                                }
                        }
                    }
                }
            }
            .frame(height: 175)

            if !isProtectedOrBlind,
               let selectedID = selectedBandID,
               let idx = bands.firstIndex(where: { $0.id == selectedID }) {
                selectedBandEditorBar(index: idx, band: bands[idx])
            }
        }
    }

    private func filterDisplayName(_ type: EQFilterType) -> String {
        switch type {
        case .peaking: return String(localized: "Peaking")
        case .lowShelf: return String(localized: "Low Shelf")
        case .highShelf: return String(localized: "High Shelf")
        case .lowPass: return String(localized: "Low Pass")
        case .highPass: return String(localized: "High Pass")
        case .notch: return String(localized: "Notch")
        case .bandPass: return String(localized: "Band Pass")
        case .allPass: return String(localized: "All Pass")
        }
    }

    private func selectedBandEditorBar(index: Int, band: EQBand) -> some View {
        let usesGain = EQPlotGeometry.supportsGainAdjustment(band.filterType)
        return HStack(spacing: 10) {
            Text("Band \(index + 1)")
                .font(SKTokens.captionFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            RowPicker("Filter Type", selection: Binding(
                get: { band.filterType },
                set: { newType in
                    mutateBand(index: index, immediatePersist: true) { $0.filterType = newType }
                }
            )) {
                ForEach(EQFilterType.allCases, id: \.self) { t in
                    Text(filterDisplayName(t)).tag(t)
                }
            }
            .labelsHidden()
            .frame(width: 104, alignment: .leading)
            .controlSize(.small)
            .disabled(isProtectedOrBlind)
            .accessibilityLabel("Band \(index + 1) filter type")

            HStack(spacing: 4) {
                Text("Hz")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Slider(
                    value: Binding(
                        get: { log10(max(20.0, min(20_000.0, band.frequencyHz))) },
                        set: { logVal in
                            let hz = min(20_000.0, max(20.0, pow(10.0, logVal).rounded()))
                            mutateBand(index: index) { $0.frequencyHz = hz }
                        }
                    ),
                    in: log10(20.0)...log10(20_000.0),
                    onEditingChanged: { editing in if !editing { flushPendingPersist() } }
                )
                .frame(minWidth: 60, maxWidth: 82)
                .controlSize(.small)
                .disabled(isProtectedOrBlind)
                .accessibilityLabel("Band \(index + 1) frequency")
                .accessibilityValue("\(Int(clamped: band.frequencyHz.rounded())) Hertz")
                Text("\(Int(clamped: band.frequencyHz.rounded())) Hz")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 58, alignment: .trailing)
            }

            HStack(spacing: 4) {
                Text("dB")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Slider(
                    value: Binding(
                        get: { usesGain ? band.gainDb : 0.0 },
                        set: { g in
                            guard usesGain else { return }
                            let snapped = (g * 2.0).rounded() / 2.0
                            mutateBand(index: index) { $0.gainDb = snapped }
                        }
                    ),
                    in: -18.0...18.0,
                    step: 0.5,
                    onEditingChanged: { editing in if !editing { flushPendingPersist() } }
                )
                .frame(minWidth: 58, maxWidth: 78)
                .controlSize(.small)
                .disabled(!usesGain || isProtectedOrBlind)
                .opacity(usesGain ? 1.0 : 0.45)
                .accessibilityLabel("Band \(index + 1) gain")
                .accessibilityValue(usesGain ? String(localized: "\(shownNumber("%+.1f", band.gainDb)) decibels") : String(localized: "Gain locked"))
                Text(usesGain ? shownNumber("%+.1f dB", band.gainDb) : "—")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 52, alignment: .trailing)
            }

            HStack(spacing: 4) {
                Text("Q")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .help("How narrow the band is. A higher Q affects fewer notes.")
                Slider(
                    value: Binding(
                        get: { band.q },
                        set: { newQ in mutateBand(index: index) { $0.q = newQ } }
                    ),
                    in: 0.3...10.0,
                    onEditingChanged: { editing in if !editing { flushPendingPersist() } }
                )
                .frame(minWidth: 56, maxWidth: 72)
                .controlSize(.small)
                .disabled(isProtectedOrBlind)
                .accessibilityLabel("Band \(index + 1) Q factor")
                .accessibilityValue(shownNumber("%.2f", band.q))
                Text(shownNumber("%.2f", band.q))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 32, alignment: .trailing)
            }

            Spacer(minLength: 4)

            Button(role: .destructive) {
                guard !isProtectedOrBlind else { return }
                var updated = appState.playbackEngine.equalizer.parametricBands
                guard index < updated.count else { return }
                updated.remove(at: index)
                appState.playbackEngine.equalizer.parametricBands = updated
                appState.persistLiveEqualizerSettings()
                selectedBandID = nil
                curveTick &+= 1
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(isProtectedOrBlind)
            .help("Remove selected parametric band")
            .accessibilityLabel("Remove band \(index + 1)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func mutateBand(index: Int, immediatePersist: Bool = false, _ transform: (inout EQBand) -> Void) {
        guard !isProtectedOrBlind else { return }
        var updated = appState.playbackEngine.equalizer.parametricBands
        guard index < updated.count else { return }
        transform(&updated[index])
        appState.playbackEngine.equalizer.parametricBands = updated
        curveTick &+= 1
        if immediatePersist {
            pendingPersistTask?.cancel()
            pendingPersistTask = nil
            appState.persistLiveEqualizerSettings(enableEQ: true)
        } else {
            schedulePersist()
        }
    }

    private func schedulePersist() {
        pendingPersistTask?.cancel()
        pendingPersistTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            appState.persistLiveEqualizerSettings(enableEQ: true)
        }
    }

    private func flushPendingPersist() {
        guard pendingPersistTask != nil else { return }
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        appState.persistLiveEqualizerSettings(enableEQ: true)
    }

    private func updateBandFromDrag(index: Int, location: CGPoint, size: CGSize) {
        let padX: CGFloat = 28
        let padY: CGFloat = 16
        let plotW = max(1, size.width - padX * 2)
        let plotH = max(1, size.height - padY * 2)
        let nx = min(1, max(0, (location.x - padX) / plotW))
        let ny = min(1, max(0, (location.y - padY) / plotH))

        let minLog = log10(20.0)
        let maxLog = log10(20_000.0)
        let freq = pow(10.0, minLog + Double(nx) * (maxLog - minLog))
        let gain = 18.0 - Double(ny) * 36.0
        mutateBand(index: index) { band in
            band.frequencyHz = min(20_000, max(20, freq.rounded()))
            if EQPlotGeometry.supportsGainAdjustment(band.filterType) {
                band.gainDb = (min(18.0, max(-18.0, gain)) * 2.0).rounded() / 2.0
            }
        }
    }

    private func pointForBand(_ band: EQBand, in size: CGSize) -> CGPoint {
        let padX: CGFloat = 28
        let padY: CGFloat = 16
        let plotW = max(1, size.width - padX * 2)
        let plotH = max(1, size.height - padY * 2)
        let minLog = log10(20.0)
        let maxLog = log10(20_000.0)
        let nx = (log10(max(20.0, min(20_000.0, band.frequencyHz))) - minLog) / (maxLog - minLog)
        let gainDb = EQPlotGeometry.supportsGainAdjustment(band.filterType) ? band.gainDb : 0.0
        let ny = (18.0 - max(-18.0, min(18.0, gainDb))) / 36.0
        return CGPoint(x: padX + CGFloat(nx) * plotW, y: padY + CGFloat(ny) * plotH)
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        let padX: CGFloat = 28
        let padY: CGFloat = 16
        let plotW = max(1, size.width - padX * 2)
        let plotH = max(1, size.height - padY * 2)
        let minLog = log10(20.0)
        let maxLog = log10(20_000.0)

        for db in [-12.0, -6.0, 0.0, 6.0, 12.0] {
            let y = padY + CGFloat((18.0 - db) / 36.0) * plotH
            var p = Path()
            p.move(to: CGPoint(x: padX, y: y))
            p.addLine(to: CGPoint(x: padX + plotW, y: y))
            context.stroke(p, with: .color(db == 0 ? palette.secondaryInk.opacity(0.35) : palette.hairline), lineWidth: db == 0 ? 1.2 : 0.75)
            context.draw(
                Text(db == 0 ? "0 dB" : String(format: "%+.0f", db))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk),
                at: CGPoint(x: padX - 4, y: y),
                anchor: .trailing
            )
        }

        for freq in [30.0, 60.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0] {
            let x = padX + CGFloat((log10(freq) - minLog) / (maxLog - minLog)) * plotW
            var p = Path()
            p.move(to: CGPoint(x: x, y: padY))
            p.addLine(to: CGPoint(x: x, y: padY + plotH))
            context.stroke(p, with: .color(palette.hairline), lineWidth: 0.75)
            context.draw(
                Text(freq >= 1000 ? "\(Int(freq / 1000))k" : (freq == 30 ? "30 Hz" : "\(Int(freq))"))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundStyle(palette.secondaryInk),
                at: CGPoint(x: x, y: padY + plotH + padY / 2),
                anchor: .center
            )
        }
    }

    private func drawResponseCurve(in context: inout GraphicsContext, size: CGSize) {
        let padX: CGFloat = 28
        let padY: CGFloat = 16
        let plotW = max(1, size.width - padX * 2)
        let plotH = max(1, size.height - padY * 2)
        let minLog = log10(20.0)
        let maxLog = log10(20_000.0)
        let samples = 140

        var curve = Path()
        let bypassedOrBlind = isProtectedOrBlind
        let response = bypassedOrBlind ? [] : appState.playbackEngine.equalizer.combinedMagnitudeResponseDb(
            atFrequenciesHz: (0...samples).map { pow(10.0, minLog + Double($0) / Double(samples) * (maxLog - minLog)) }
        )
        for i in 0...samples {
            let t = Double(i) / Double(samples)
            let db: Double = bypassedOrBlind ? 0.0 : max(-18.0, min(18.0, response[i]))
            let x = padX + CGFloat(t) * plotW
            let y = padY + CGFloat((18.0 - db) / 36.0) * plotH
            if i == 0 {
                curve.move(to: CGPoint(x: x, y: y))
            } else {
                curve.addLine(to: CGPoint(x: x, y: y))
            }
        }
        context.stroke(curve, with: .color(bypassedOrBlind ? palette.secondaryInk.opacity(0.55) : palette.accent), lineWidth: 2.0)
    }

    // MARK: - 2. Convolution Engine Card

    private var convolutionCard: some View {
        let conv = appState.preferences.convolutionSettings
        let loaded = appState.playbackEngine.convolutionEngine.currentLoadedInfo
        let wetDry = draftConvWetDry ?? conv.wetDryMix
        let gainDb = draftConvGainDb ?? conv.gainDb
        let isImpulseMissing = conv.impulseFilePath != nil && loaded?.filePath != conv.impulseFilePath
        let convControlsDisabled = !conv.isEnabled || conv.impulseFilePath == nil || isImpulseMissing || isProtectedOrBlind

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Convolution IR", systemImage: "waveform.path.ecg")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: String(localized: "Convolution IR"),
                    message: String(localized: "Applies a correction file (an impulse response) to everything you play. Room-correction tools such as REW and some headphone profiles give you one as a .wav file.")
                )
                Spacer()
                Toggle("Enable Convolution IR", isOn: Binding(
                    get: { conv.isEnabled && !isImpulseMissing },
                    set: { newValue in
                        var updated = conv
                        updated.isEnabled = newValue
                        appState.updateConvolutionSettings(updated)
                    }
                ))
                .labelsHidden()
                .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                .controlSize(.small)
                .disabled(conv.impulseFilePath == nil || isProtectedOrBlind)
                .accessibilityLabel("Enable Convolution IR")
            }

            HStack(spacing: 8) {
                Button("Load Impulse (.wav)…") {
                    appState.presentConvolutionImpulsePicker()
                }
                .controlSize(.small)
                .disabled(isProtectedOrBlind)

                if conv.impulseFilePath != nil {
                    Button("Clear") {
                        draftConvWetDry = nil
                        draftConvGainDb = nil
                        appState.clearConvolutionImpulse()
                    }
                    .controlSize(.small)
                    .disabled(isProtectedOrBlind)
                }

                Spacer()
                Text(
                    conv.impulseFilePath == nil
                        ? String(localized: "No IR loaded")
                        : (isImpulseMissing ? String(localized: "File not found: \(conv.effectiveDisplayName)") : conv.effectiveDisplayName)
                )
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(isImpulseMissing ? SKTokens.cautionColor : palette.secondaryInk)
                .lineLimit(1)
                .help(isImpulseMissing ? String(localized: "Convolution is off because its file can't be opened. Reconnect the drive and switch it on again, or load the file again.") : (conv.impulseFilePath ?? ""))
            }

            if let loaded, !loaded.waveformPreview.isEmpty {
                Canvas { context, size in
                    let bars = loaded.waveformPreview
                    let w = size.width / CGFloat(max(1, bars.count))
                    for (i, amp) in bars.enumerated() {
                        let h = max(2, CGFloat(amp) * (size.height - 8))
                        let rect = CGRect(x: CGFloat(i) * w + 0.5, y: (size.height - h) * 0.5, width: max(1, w - 1), height: h)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(palette.accent.opacity(0.8)))
                    }
                }
                .frame(height: 44)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                let maxTaps = ConvolutionEngine.maxImpulseFrames
                let neededTaps = Double(loaded.frameCount) * loaded.targetSampleRate / max(1, loaded.originalSampleRate)
                let isCut = neededTaps > Double(maxTaps)
                Text("\(loaded.channelCount)ch · \(Int(loaded.originalSampleRate)) Hz · \(loaded.frameCount.formatted()) taps\(isCut ? String(localized: " (end cut off)") : "") · \(shownNumber("%.1f ms", appState.playbackEngine.convolutionEngine.latencyMilliseconds)) latency")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .help(isCut
                        ? "This file is too long. Only the first \(maxTaps.formatted()) samples are used, so the last part of its echo is missing."
                        : "Taps are the length of the correction file in samples. Latency is the delay it adds.")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Wet / Dry Mix")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text("\(Int((wetDry * 100).rounded()))%")
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { wetDry },
                        set: { v in
                            draftConvWetDry = v
                            var live = appState.preferences.convolutionSettings
                            live.wetDryMix = v
                            if let draftGain = draftConvGainDb { live.gainDb = draftGain }
                            appState.playbackEngine.convolutionEngine.updateSettings(live)
                            if activeDragSliderID != "convWetDry" {
                                commitConvolutionDraft()
                            }
                        }
                    ),
                    in: 0...1,
                    onEditingChanged: { editing in
                        if editing {
                            activeDragSliderID = "convWetDry"
                        } else if activeDragSliderID == "convWetDry" {
                            activeDragSliderID = nil
                            commitConvolutionDraft()
                        }
                    }
                )
                .controlSize(.small)
                .disabled(convControlsDisabled)

                HStack {
                    Text("Output Trim")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text(shownNumber("%+.1f dB", gainDb))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { gainDb },
                        set: { v in
                            let snapped = (v * 2).rounded() / 2
                            draftConvGainDb = snapped
                            var live = appState.preferences.convolutionSettings
                            live.gainDb = snapped
                            if let draftWet = draftConvWetDry { live.wetDryMix = draftWet }
                            appState.playbackEngine.convolutionEngine.updateSettings(live)
                            if activeDragSliderID != "convGain" {
                                commitConvolutionDraft()
                            }
                        }
                    ),
                    in: -18...12,
                    onEditingChanged: { editing in
                        if editing {
                            activeDragSliderID = "convGain"
                        } else if activeDragSliderID == "convGain" {
                            activeDragSliderID = nil
                            commitConvolutionDraft()
                        }
                    }
                )
                .controlSize(.small)
                .disabled(convControlsDisabled)

                HStack {
                    AccentToggle("Auto-normalize IR", isOn: Binding(
                        get: { conv.autoNormalizeGain },
                        set: { v in
                            var updated = conv
                            updated.autoNormalizeGain = v
                            appState.updateConvolutionSettings(updated)
                        }
                    ))
                    .font(SKTokens.captionFont(textSize))
                    .disabled(convControlsDisabled)
                    Spacer()
                    if conv.autoNormalizeGain, let loaded {
                        Text(shownNumber("%+.1f dB", 20 * log10(Double(loaded.normalizationGainLinear))))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
            }
            .opacity(convControlsDisabled ? 0.55 : 1.0)
        }
        .padding(14)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    // MARK: - 3. Stereo Matrix & Headroom Card

    private var stereoMatrixCard: some View {
        let m = appState.preferences.stereoMatrixSettings
        let headroomDb = draftHeadroomDb ?? m.headroomDb
        let balance = draftBalance ?? m.balance
        let stereoWidth = draftStereoWidth ?? m.stereoWidth
        let matrixDisabled = isProtectedOrBlind

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Stereo Matrix", systemImage: "slider.horizontal.below.square.and.square.filled")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: String(localized: "Stereo Matrix"),
                    message: String(localized: "Headroom turns the music down a little so EQ boosts don't distort. You can also move the sound left or right, make it wider, play it in mono, swap the speakers, or flip one channel's polarity to correct wiring.")
                )
                Spacer()
                let hasNonNeutralMatrix = abs(m.headroomDb) > 0.01
                    || abs(m.balance) > 0.005
                    || abs(m.stereoWidth - 1.0) > 0.005
                    || m.monoDownmix || m.swapChannels
                    || m.invertPolarityLeft || m.invertPolarityRight
                Button("Reset") {
                    draftHeadroomDb = nil
                    draftBalance = nil
                    draftStereoWidth = nil
                    appState.resetStereoMatrix()
                }
                .controlSize(.mini)
                .disabled(!hasNonNeutralMatrix || matrixDisabled)

                Toggle("Enable Stereo Matrix", isOn: Binding(
                    get: { m.isEnabled },
                    set: { v in
                        var updated = m
                        updated.isEnabled = v
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
                .labelsHidden()
                .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                .controlSize(.small)
                .disabled(matrixDisabled)
                .accessibilityLabel("Enable Stereo Matrix")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Headroom")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text(shownNumber("%.1f dB", headroomDb))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { headroomDb },
                        set: { v in
                            let snapped = (v * 2).rounded() / 2
                            draftHeadroomDb = snapped
                            applyLiveStereoMatrixDraft()
                            if activeDragSliderID != "matrixHeadroom" {
                                commitStereoMatrixDraft()
                            }
                        }
                    ),
                    in: -12...0,
                    onEditingChanged: { editing in
                        if editing {
                            activeDragSliderID = "matrixHeadroom"
                        } else if activeDragSliderID == "matrixHeadroom" {
                            activeDragSliderID = nil
                            commitStereoMatrixDraft()
                        }
                    }
                )
                .controlSize(.small)
                .disabled(matrixDisabled)

                HStack {
                    Text("Channel Balance")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text(balanceLabel(balance))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { balance },
                        set: { v in
                            let snapped = abs(v) < 0.03 ? 0.0 : v
                            draftBalance = snapped
                            applyLiveStereoMatrixDraft()
                            if activeDragSliderID != "matrixBalance" {
                                commitStereoMatrixDraft()
                            }
                        }
                    ),
                    in: -1...1,
                    onEditingChanged: { editing in
                        if editing {
                            activeDragSliderID = "matrixBalance"
                        } else if activeDragSliderID == "matrixBalance" {
                            activeDragSliderID = nil
                            commitStereoMatrixDraft()
                        }
                    }
                )
                .controlSize(.small)
                .disabled(matrixDisabled)

                HStack {
                    Text("Stereo Width")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text("\(Int((stereoWidth * 100).rounded()))%")
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { stereoWidth },
                        set: { v in
                            let snapped = abs(v - 1.0) < 0.03 ? 1.0 : v
                            draftStereoWidth = snapped
                            applyLiveStereoMatrixDraft()
                            if activeDragSliderID != "matrixWidth" {
                                commitStereoMatrixDraft()
                            }
                        }
                    ),
                    in: 0...1.5,
                    onEditingChanged: { editing in
                        if editing {
                            activeDragSliderID = "matrixWidth"
                        } else if activeDragSliderID == "matrixWidth" {
                            activeDragSliderID = nil
                            commitStereoMatrixDraft()
                        }
                    }
                )
                .controlSize(.small)
                .disabled(m.monoDownmix || matrixDisabled)
            }

            HStack(spacing: 14) {
                AccentToggle("Mono Downmix", isOn: Binding(
                    get: { m.monoDownmix },
                    set: { v in
                        var updated = m
                        updated.monoDownmix = v
                        if v { updated.isEnabled = true }
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
                AccentToggle("Swap L/R", isOn: Binding(
                    get: { m.swapChannels },
                    set: { v in
                        var updated = m
                        updated.swapChannels = v
                        if v { updated.isEnabled = true }
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
            }
            .font(SKTokens.captionFont(textSize))
            .disabled(matrixDisabled)

            HStack(spacing: 14) {
                AccentToggle("Invert L", isOn: Binding(
                    get: { m.invertPolarityLeft },
                    set: { v in
                        var updated = m
                        updated.invertPolarityLeft = v
                        if v { updated.isEnabled = true }
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
                AccentToggle("Invert R", isOn: Binding(
                    get: { m.invertPolarityRight },
                    set: { v in
                        var updated = m
                        updated.invertPolarityRight = v
                        if v { updated.isEnabled = true }
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
            }
            .font(SKTokens.captionFont(textSize))
            .disabled(matrixDisabled)
        }
        .padding(14)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    // MARK: - 4. Sweet Fades & Silence Trimmer Card

    private var sweetFadesCard: some View {
        let t = appState.preferences.transitionIntelligence
        let minFadeBound = max(2.0, t.minSweetFadeSeconds)
        let maxFadeBound = max(minFadeBound + 0.5, 10.0)
        let maxSweetFade = max(t.minSweetFadeSeconds, draftMaxSweetFade ?? t.maxSweetFadeSeconds)
        let silenceThresholdDb = draftSilenceThresholdDb ?? t.silenceThresholdDb

        let sweetFadeColumn = VStack(alignment: .leading, spacing: 8) {
            AccentToggle("Sweet Fades", isOn: Binding(
                get: { t.sweetFadesEnabled },
                set: { v in
                    var updated = t
                    updated.sweetFadesEnabled = v
                    appState.updateTransitionIntelligence(updated)
                }
            ))
            AccentToggle("Keep albums gapless", isOn: Binding(
                get: { t.preserveGaplessAlbums },
                set: { v in
                    var updated = t
                    updated.preserveGaplessAlbums = v
                    appState.updateTransitionIntelligence(updated)
                }
            ))
            .disabled(!t.sweetFadesEnabled)

            HStack {
                Text("Fade Window")
                    .font(SKTokens.captionFont(textSize))
                Spacer()
                Text(shownNumber("%.1fs – %.1fs", t.minSweetFadeSeconds, maxSweetFade))
                    .font(SKTokens.monoCaption(textSize))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk)
            }
            Slider(
                value: Binding(
                    get: { min(maxFadeBound, max(minFadeBound, maxSweetFade)) },
                    set: { v in
                        let snapped = max(t.minSweetFadeSeconds, (v * 2).rounded() / 2)
                        draftMaxSweetFade = snapped
                        applyLiveTransitionDraft()
                        if activeDragSliderID != "sweetFadeMax" {
                            commitTransitionDraft()
                        }
                    }
                ),
                in: minFadeBound...maxFadeBound,
                onEditingChanged: { editing in
                    if editing {
                        activeDragSliderID = "sweetFadeMax"
                    } else if activeDragSliderID == "sweetFadeMax" {
                        activeDragSliderID = nil
                        commitTransitionDraft()
                    }
                }
            )
            .controlSize(.small)
            .disabled(!t.sweetFadesEnabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        let silenceColumn = VStack(alignment: .leading, spacing: 8) {
            AccentToggle("Silence Trimmer", isOn: Binding(
                get: { t.skipSilenceEnabled },
                set: { v in
                    var updated = t
                    updated.skipSilenceEnabled = v
                    appState.updateTransitionIntelligence(updated)
                }
            ))
            HStack {
                Text("Silence Threshold")
                    .font(SKTokens.captionFont(textSize))
                Spacer()
                Text(String(format: "%.0f dBFS", silenceThresholdDb))
                    .font(SKTokens.monoCaption(textSize))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk)
            }
            Slider(
                value: Binding(
                    get: { silenceThresholdDb },
                    set: { v in
                        let snapped = v.rounded()
                        draftSilenceThresholdDb = snapped
                        applyLiveTransitionDraft()
                        if activeDragSliderID != "silenceThreshold" {
                            commitTransitionDraft()
                        }
                    }
                ),
                in: -60 ... -28,
                onEditingChanged: { editing in
                    if editing {
                        activeDragSliderID = "silenceThreshold"
                    } else if activeDragSliderID == "silenceThreshold" {
                        activeDragSliderID = nil
                        commitTransitionDraft()
                    }
                }
            )
            .controlSize(.small)
            .disabled(!t.skipSilenceEnabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Sweet Fades", systemImage: "waveform.badge.magnifyingglass")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: String(localized: "Sweet Fades"),
                    message: String(localized: "Analyzes track fade-out tails and silent lead-ins to smooth playlist transitions while keeping consecutive album tracks gapless.")
                )
                Spacer()
            }

            Group {
                if isCompactLayout {
                    VStack(alignment: .leading, spacing: 14) {
                        sweetFadeColumn
                        silenceColumn
                    }
                } else {
                    HStack(alignment: .top, spacing: 24) {
                        sweetFadeColumn
                        silenceColumn
                    }
                }
            }
            .font(SKTokens.captionFont(textSize))
        }
        .padding(14)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    // MARK: - Buffered Slider Helpers

    private func commitConvolutionDraft() {
        guard draftConvWetDry != nil || draftConvGainDb != nil else { return }
        var updated = appState.preferences.convolutionSettings
        if let v = draftConvWetDry { updated.wetDryMix = v }
        if let v = draftConvGainDb { updated.gainDb = v }
        draftConvWetDry = nil
        draftConvGainDb = nil
        appState.preferences.convolutionSettings = updated
        appState.playbackEngine.convolutionEngine.updateSettings(updated)
        appState.playbackEngine.refreshSignalPathForDSPLab()
        appState.scheduleSavePreferences()
    }

    private func applyLiveStereoMatrixDraft() {
        var live = appState.preferences.stereoMatrixSettings
        if let v = draftHeadroomDb { live.headroomDb = v }
        if let v = draftBalance { live.balance = v }
        if let v = draftStereoWidth { live.stereoWidth = v }
        live.isEnabled = true
        appState.playbackEngine.stereoMatrixDSP.configure(live)
    }

    private func commitStereoMatrixDraft() {
        guard draftHeadroomDb != nil || draftBalance != nil || draftStereoWidth != nil else { return }
        var updated = appState.preferences.stereoMatrixSettings
        if let v = draftHeadroomDb { updated.headroomDb = v }
        if let v = draftBalance { updated.balance = v }
        if let v = draftStereoWidth { updated.stereoWidth = v }
        updated.isEnabled = true
        draftHeadroomDb = nil
        draftBalance = nil
        draftStereoWidth = nil
        appState.preferences.stereoMatrixSettings = updated
        appState.playbackEngine.stereoMatrixDSP.configure(updated)
        appState.playbackEngine.refreshSignalPathForDSPLab()
        appState.scheduleSavePreferences()
    }

    private func applyLiveTransitionDraft() {
        var live = appState.preferences.transitionIntelligence
        if let v = draftMaxSweetFade { live.maxSweetFadeSeconds = max(live.minSweetFadeSeconds, v) }
        if let v = draftSilenceThresholdDb { live.silenceThresholdDb = v }
        appState.playbackEngine.transitionIntelligence = live
    }

    private func commitTransitionDraft() {
        guard draftMaxSweetFade != nil || draftSilenceThresholdDb != nil else { return }
        var updated = appState.preferences.transitionIntelligence
        if let v = draftMaxSweetFade { updated.maxSweetFadeSeconds = max(updated.minSweetFadeSeconds, v) }
        if let v = draftSilenceThresholdDb { updated.silenceThresholdDb = v }
        draftMaxSweetFade = nil
        draftSilenceThresholdDb = nil
        appState.preferences.transitionIntelligence = updated
        appState.playbackEngine.transitionIntelligence = updated
        appState.scheduleSavePreferences()
    }

    private func flushBufferedSliders() {
        activeDragSliderID = nil
        commitConvolutionDraft()
        commitStereoMatrixDraft()
        commitTransitionDraft()
    }

    private func balanceLabel(_ value: Double) -> String {
        if abs(value) < 0.02 { return String(localized: "Center") }
        let pct = Int(clamped: (abs(value) * 100).rounded())
        return value < 0 ? "L \(pct)%" : "R \(pct)%"
    }
}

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

    public init() {}

    private var hairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: SKTokens.hairlineWidth(increaseContrast: contrast == .increased))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            interactiveCurveSection
            hairline
            HStack(alignment: .top, spacing: 20) {
                convolutionCard
                    .frame(maxWidth: .infinity, alignment: .leading)
                stereoMatrixCard
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            hairline
            NightContourAndClippingPanel()
            hairline
            sweetFadesCard
        }
        .onDisappear {
            flushPendingPersist()
        }
    }

    // MARK: - 1. Interactive Parametric EQ Transfer Curve

    private var interactiveCurveSection: some View {
        let bands = appState.playbackEngine.equalizer.parametricBands
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Interactive Frequency Response")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Combined 64-bit magnitude response across Graphic EQ, Parametric bands, and AutoEQ profile. Drag nodes to tune frequency and gain live.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button("Add Peak Band") {
                    var updated = appState.playbackEngine.equalizer.parametricBands
                    let newBand = EQBand(frequencyHz: 1_000, gainDb: 0.0, q: 1.4, filterType: .peaking, isEnabled: true)
                    updated.append(newBand)
                    appState.playbackEngine.equalizer.parametricBands = updated
                    appState.persistLiveEqualizerSettings(enableEQ: true)
                    selectedBandID = newBand.id
                    curveTick &+= 1
                }
                .controlSize(.small)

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

                    ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
                        let pt = pointForBand(band, in: geo.size)
                        let isSelected = selectedBandID == band.id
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
                                        selectedBandID = band.id
                                        updateBandFromDrag(index: index, location: value.location, size: geo.size)
                                    }
                                    .onEnded { _ in
                                        flushPendingPersist()
                                    }
                            )
                            .help("\(Int(band.frequencyHz)) Hz · \(String(format: "%+.1f dB", band.gainDb)) · Q \(String(format: "%.2f", band.q))")
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Parametric band \(index + 1), \(band.filterType.rawValue)")
                            .accessibilityValue("\(Int(band.frequencyHz.rounded())) Hertz, \(String(format: "%+.1f decibels", band.gainDb)), Q \(String(format: "%.2f", band.q))")
                            .accessibilityHint("Select to edit frequency, gain, and Q below, or adjust gain with arrow keys")
                            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction {
                                selectedBandID = band.id
                            }
                            .accessibilityAdjustableAction { direction in
                                selectedBandID = band.id
                                let delta = direction == .increment ? 0.5 : -0.5
                                mutateBand(index: index, immediatePersist: true) { b in
                                    b.gainDb = max(-18.0, min(18.0, ((b.gainDb + delta) * 2.0).rounded() / 2.0))
                                }
                            }
                    }
                }
            }
            .frame(height: 175)

            if let selectedID = selectedBandID,
               let idx = bands.firstIndex(where: { $0.id == selectedID }) {
                selectedBandEditorBar(index: idx, band: bands[idx])
            }
        }
    }

    private func selectedBandEditorBar(index: Int, band: EQBand) -> some View {
        HStack(spacing: 10) {
            Text("Band \(index + 1)")
                .font(SKTokens.captionFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)

            Picker("Filter Type", selection: Binding(
                get: { band.filterType },
                set: { newType in
                    mutateBand(index: index, immediatePersist: true) { $0.filterType = newType }
                }
            )) {
                ForEach(EQFilterType.allCases, id: \.self) { t in
                    Text(t.rawValue.capitalized).tag(t)
                }
            }
            .labelsHidden()
            .frame(width: 104)
            .controlSize(.small)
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
                .frame(width: 82)
                .controlSize(.small)
                .accessibilityLabel("Band \(index + 1) frequency")
                .accessibilityValue("\(Int(band.frequencyHz.rounded())) Hertz")
                Text("\(Int(band.frequencyHz.rounded())) Hz")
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
                        get: { band.gainDb },
                        set: { g in
                            let snapped = (g * 2.0).rounded() / 2.0
                            mutateBand(index: index) { $0.gainDb = snapped }
                        }
                    ),
                    in: -18.0...18.0,
                    step: 0.5,
                    onEditingChanged: { editing in if !editing { flushPendingPersist() } }
                )
                .frame(width: 78)
                .controlSize(.small)
                .accessibilityLabel("Band \(index + 1) gain")
                .accessibilityValue(String(format: "%+.1f decibels", band.gainDb))
                Text(String(format: "%+.1f dB", band.gainDb))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 52, alignment: .trailing)
            }

            HStack(spacing: 4) {
                Text("Q")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Slider(
                    value: Binding(
                        get: { band.q },
                        set: { newQ in mutateBand(index: index) { $0.q = newQ } }
                    ),
                    in: 0.3...10.0,
                    onEditingChanged: { editing in if !editing { flushPendingPersist() } }
                )
                .frame(width: 72)
                .controlSize(.small)
                .accessibilityLabel("Band \(index + 1) Q factor")
                .accessibilityValue(String(format: "%.2f", band.q))
                Text(String(format: "%.2f", band.q))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 32, alignment: .trailing)
            }

            Spacer(minLength: 4)

            Button(role: .destructive) {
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
            .help("Remove selected parametric band")
            .accessibilityLabel("Remove band \(index + 1)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func mutateBand(index: Int, immediatePersist: Bool = false, _ transform: (inout EQBand) -> Void) {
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
            band.gainDb = (min(18.0, max(-18.0, gain)) * 2.0).rounded() / 2.0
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
        let ny = (18.0 - max(-18.0, min(18.0, band.gainDb))) / 36.0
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
        }

        for freq in [30.0, 60.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0] {
            let x = padX + CGFloat((log10(freq) - minLog) / (maxLog - minLog)) * plotW
            var p = Path()
            p.move(to: CGPoint(x: x, y: padY))
            p.addLine(to: CGPoint(x: x, y: padY + plotH))
            context.stroke(p, with: .color(palette.hairline), lineWidth: 0.75)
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
        for i in 0...samples {
            let t = Double(i) / Double(samples)
            let freq = pow(10.0, minLog + t * (maxLog - minLog))
            let db = max(-18.0, min(18.0, appState.playbackEngine.equalizer.combinedMagnitudeResponseDb(atFrequencyHz: freq)))
            let x = padX + CGFloat(t) * plotW
            let y = padY + CGFloat((18.0 - db) / 36.0) * plotH
            if i == 0 {
                curve.move(to: CGPoint(x: x, y: y))
            } else {
                curve.addLine(to: CGPoint(x: x, y: y))
            }
        }
        context.stroke(curve, with: .color(palette.accent), lineWidth: 2.0)
    }

    // MARK: - 2. Convolution Engine Card

    private var convolutionCard: some View {
        let conv = appState.preferences.convolutionSettings
        let loaded = appState.playbackEngine.convolutionEngine.currentLoadedInfo
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Convolution IR Engine", systemImage: "waveform.path.ecg")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Toggle("Enable Convolution IR Engine", isOn: Binding(
                    get: { conv.isEnabled },
                    set: { newValue in
                        var updated = conv
                        updated.isEnabled = newValue
                        appState.updateConvolutionSettings(updated)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(conv.impulseFilePath == nil)
                .accessibilityLabel("Enable Convolution IR Engine")
            }

            Text("Partitioned FFT FIR convolution for REW room correction, AutoEQ convolution WAVs, and headphone binaural impulse responses.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            HStack(spacing: 8) {
                Button("Load Impulse (.wav)…") {
                    appState.presentConvolutionImpulsePicker()
                }
                .controlSize(.small)

                if conv.impulseFilePath != nil {
                    Button("Clear") {
                        appState.clearConvolutionImpulse()
                    }
                    .controlSize(.small)
                }

                Spacer()
                Text(conv.impulseFilePath != nil ? conv.effectiveDisplayName : "No IR loaded")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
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

                Text("\(loaded.channelCount)ch · \(Int(loaded.originalSampleRate)) Hz · \(loaded.frameCount.formatted()) taps · \(String(format: "%.1f ms", appState.playbackEngine.convolutionEngine.latencyMilliseconds)) latency")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.secondaryInk)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Wet / Dry Mix")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text("\(Int((conv.wetDryMix * 100).rounded()))%")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { conv.wetDryMix },
                        set: { v in
                            var updated = conv
                            updated.wetDryMix = v
                            appState.updateConvolutionSettings(updated)
                        }
                    ),
                    in: 0...1
                )
                .controlSize(.small)

                HStack {
                    Text("Output Trim")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text(String(format: "%+.1f dB", conv.gainDb))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { conv.gainDb },
                        set: { v in
                            var updated = conv
                            updated.gainDb = (v * 2).rounded() / 2
                            appState.updateConvolutionSettings(updated)
                        }
                    ),
                    in: -18...12
                )
                .controlSize(.small)

                Toggle("Auto-normalize IR energy (prevent clipping)", isOn: Binding(
                    get: { conv.autoNormalizeGain },
                    set: { v in
                        var updated = conv
                        updated.autoNormalizeGain = v
                        appState.updateConvolutionSettings(updated)
                    }
                ))
                .font(SKTokens.captionFont(textSize))
            }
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Stereo Matrix & Headroom", systemImage: "slider.horizontal.below.square.and.square.filled")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Button("Reset") {
                    appState.resetStereoMatrix()
                }
                .controlSize(.mini)
                .disabled(!m.isEffectivelyActive)

                Toggle("Enable Stereo Matrix and Headroom", isOn: Binding(
                    get: { m.isEnabled },
                    set: { v in
                        var updated = m
                        updated.isEnabled = v
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel("Enable Stereo Matrix and Headroom")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Headroom Management")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text(String(format: "%.1f dB", m.headroomDb))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { m.headroomDb },
                        set: { v in
                            var updated = m
                            updated.headroomDb = (v * 2).rounded() / 2
                            updated.isEnabled = true
                            appState.updateStereoMatrixSettings(updated)
                        }
                    ),
                    in: -12...0
                )
                .controlSize(.small)

                HStack {
                    Text("Channel Balance")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text(balanceLabel(m.balance))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { m.balance },
                        set: { v in
                            var updated = m
                            updated.balance = abs(v) < 0.03 ? 0.0 : v
                            updated.isEnabled = true
                            appState.updateStereoMatrixSettings(updated)
                        }
                    ),
                    in: -1...1
                )
                .controlSize(.small)

                HStack {
                    Text("Mid / Side Stereo Width")
                        .font(SKTokens.captionFont(textSize))
                    Spacer()
                    Text("\(Int((m.stereoWidth * 100).rounded()))%")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Slider(
                    value: Binding(
                        get: { m.stereoWidth },
                        set: { v in
                            var updated = m
                            updated.stereoWidth = abs(v - 1.0) < 0.03 ? 1.0 : v
                            updated.isEnabled = true
                            appState.updateStereoMatrixSettings(updated)
                        }
                    ),
                    in: 0...1.5
                )
                .controlSize(.small)
                .disabled(m.monoDownmix)
            }

            HStack(spacing: 14) {
                Toggle("Mono Downmix", isOn: Binding(
                    get: { m.monoDownmix },
                    set: { v in
                        var updated = m
                        updated.monoDownmix = v
                        updated.isEnabled = true
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
                Toggle("Swap L/R", isOn: Binding(
                    get: { m.swapChannels },
                    set: { v in
                        var updated = m
                        updated.swapChannels = v
                        updated.isEnabled = true
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
            }
            .font(SKTokens.captionFont(textSize))

            HStack(spacing: 14) {
                Toggle("Invert Polarity L (180°)", isOn: Binding(
                    get: { m.invertPolarityLeft },
                    set: { v in
                        var updated = m
                        updated.invertPolarityLeft = v
                        updated.isEnabled = true
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
                Toggle("Invert Polarity R (180°)", isOn: Binding(
                    get: { m.invertPolarityRight },
                    set: { v in
                        var updated = m
                        updated.invertPolarityRight = v
                        updated.isEnabled = true
                        appState.updateStereoMatrixSettings(updated)
                    }
                ))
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

    // MARK: - 4. Sweet Fades & Silence Trimmer Card

    private var sweetFadesCard: some View {
        let t = appState.preferences.transitionIntelligence
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Sweet Fades & Silence Intelligence", systemImage: "waveform.badge.magnifyingglass")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
            }
            Text("Analyzes track fade-out tails and silent lead-ins to smooth playlist transitions while keeping consecutive album tracks 100% gapless.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enable Sweet Fades (Loudness-Aware Transitions)", isOn: Binding(
                        get: { t.sweetFadesEnabled },
                        set: { v in
                            var updated = t
                            updated.sweetFadesEnabled = v
                            appState.updateTransitionIntelligence(updated)
                        }
                    ))
                    Toggle("Strictly preserve gapless album track boundaries", isOn: Binding(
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
                        Text(String(format: "%.1fs – %.1fs", t.minSweetFadeSeconds, t.maxSweetFadeSeconds))
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(
                        value: Binding(
                            get: { t.maxSweetFadeSeconds },
                            set: { v in
                                var updated = t
                                updated.maxSweetFadeSeconds = (v * 2).rounded() / 2
                                appState.updateTransitionIntelligence(updated)
                            }
                        ),
                        in: 2.0...10.0
                    )
                    .controlSize(.small)
                    .disabled(!t.sweetFadesEnabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enable Silence Trimmer (Dead Air & Hidden Gaps)", isOn: Binding(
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
                        Text(String(format: "%.0f dBFS", t.silenceThresholdDb))
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(
                        value: Binding(
                            get: { t.silenceThresholdDb },
                            set: { v in
                                var updated = t
                                updated.silenceThresholdDb = v.rounded()
                                appState.updateTransitionIntelligence(updated)
                            }
                        ),
                        in: -60 ... -28
                    )
                    .controlSize(.small)
                    .disabled(!t.skipSilenceEnabled)

                    HStack {
                        Text("Min Silence Gap")
                            .font(SKTokens.captionFont(textSize))
                        Spacer()
                        Text(String(format: "%.1f s", t.minSilenceGapSeconds))
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Slider(
                        value: Binding(
                            get: { t.minSilenceGapSeconds },
                            set: { v in
                                var updated = t
                                updated.minSilenceGapSeconds = (v * 2).rounded() / 2
                                appState.updateTransitionIntelligence(updated)
                            }
                        ),
                        in: 0.5...6.0
                    )
                    .controlSize(.small)
                    .disabled(!t.skipSilenceEnabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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

    private func balanceLabel(_ value: Double) -> String {
        if abs(value) < 0.02 { return "Center" }
        let pct = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \(pct)%" : "R \(pct)%"
    }
}

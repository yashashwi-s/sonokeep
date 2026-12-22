import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepAudio
import SonoKeepCore

/// Wave N Musical Tone Console + EqualizerAPO Import/Export + Ear-Match Psychoacoustic Sweep Bench.
public struct EarMatchAndToneConsoleView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var activeSection: Section = .toneConsole
    @State private var showPasteAPOSheet: Bool = false
    @State private var pastedAPOText: String = ""
    @State private var pinNoteDraft: String = ""
    @State private var pinGainDraft: Double = -3.0
    @State private var pinQDraft: Double = 5.0
    @State private var containerWidth: CGFloat = 900
    @State private var draftToneSettings: ToneConsoleSettings? = nil
    @State private var activeToneSliderID: String? = nil

    public enum Section: String, CaseIterable, Identifiable {
        case toneConsole = "Tone Console"
        case earMatch = "Ear-Match Bench"
        public var id: String { rawValue }
    }

    public init() {}

    private var isProtectedOrBlind: Bool {
        appState.playbackEngine.protectedOutputDSPStatus.isBypassed || appState.isABXBlindSessionActive
    }

    private var hairlineHeight: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var hairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: hairlineHeight)
    }

    private var sectionPicker: some View {
        Picker("EQ Tool", selection: $activeSection) {
            ForEach(Section.allCases) { sec in
                Text(sec.rawValue).tag(sec)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .frame(width: 260)
    }

    private var apoToolbarButtons: some View {
        HStack(spacing: 8) {
            Button("Import APO .txt…") {
                appState.presentImportEqualizerAPOPanel()
            }
            .controlSize(.small)
            .disabled(isProtectedOrBlind)

            Button("Paste APO…") {
                pastedAPOText = NSPasteboard.general.string(forType: .string) ?? ""
                showPasteAPOSheet = true
            }
            .controlSize(.small)
            .disabled(isProtectedOrBlind)

            Button("Export APO .txt…") {
                exportAPOFile(
                    text: appState.exportCurrentEQAsEqualizerAPOCodecText(),
                    suggestedName: "\(appState.activeEQPreset.name) ParametricEQ.txt"
                )
            }
            .controlSize(.small)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if containerWidth < 680 {
                VStack(alignment: .leading, spacing: 8) {
                    sectionPicker
                    apoToolbarButtons
                }
            } else {
                HStack(spacing: 10) {
                    sectionPicker
                    Spacer()
                    apoToolbarButtons
                }
            }

            switch activeSection {
            case .toneConsole:
                toneConsoleView
            case .earMatch:
                EarMatchBenchView(
                    pinNoteDraft: $pinNoteDraft,
                    pinGainDraft: $pinGainDraft,
                    pinQDraft: $pinQDraft,
                    containerWidth: containerWidth,
                    onExportAPO: { text in
                        exportAPOFile(text: text, suggestedName: "SonoKeep-EarMatch-Notches.txt")
                    }
                )
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { containerWidth = width }
        }
        .onChange(of: activeSection) { oldSection, newSection in
            flushToneDraftIfNeeded()
            if oldSection == .earMatch && newSection != .earMatch {
                appState.stopEarMatchProbe()
            }
        }
        .onDisappear {
            flushToneDraftIfNeeded()
            appState.stopEarMatchProbe()
        }
        .sheet(isPresented: $showPasteAPOSheet) {
            PasteAPOSheetView(
                pastedAPOText: $pastedAPOText,
                isPresented: $showPasteAPOSheet,
                hairlineHeight: hairlineHeight
            )
            .environmentObject(appState)
            .skThemedPresentation(appState: appState)
        }
    }

    // MARK: - Tone Console (6 Human-Language Mastering Macro Sliders)

    private var toneConsoleView: some View {
        let isLocked = isProtectedOrBlind
        let activeTone = draftToneSettings ?? appState.toneConsoleSettings
        var previewSettings = activeTone
        previewSettings.isEnabled = true
        let previewBands = ToneConsoleMapper.parametricBands(for: previewSettings)
        let recPreamp = ToneConsoleMapper.recommendedPreampDb(for: previewSettings)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Tone Console")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: "Tone Console",
                    message: "Six perceptual mastering macros mapped transparently to 64-bit shelves and peaking biquads with automatic peak headroom protection."
                )
                Spacer()
                Button("Reset Flat") {
                    guard !isLocked else { return }
                    draftToneSettings = nil
                    activeToneSliderID = nil
                    appState.updateToneConsoleSettings(.flat)
                }
                .controlSize(.small)
                .disabled(isLocked)

                Button("Apply to EQ") {
                    guard !isLocked else { return }
                    flushToneDraftIfNeeded()
                    appState.applyToneConsoleToParametricEQ()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
                .disabled(isLocked)
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: 220), spacing: 16),
                    GridItem(.flexible(minimum: 220), spacing: 16)
                ],
                spacing: 10
            ) {
                toneMacroSlider(
                    id: "subBass",
                    title: "Sub-Bass",
                    frequencyBadge: "55 Hz Shelf",
                    value: Binding(
                        get: { activeTone.subBass },
                        set: { v in mutateToneMacro(id: "subBass") { $0.subBass = v } }
                    ),
                    gainMultiplier: 0.6,
                    isLocked: isLocked
                )
                toneMacroSlider(
                    id: "warmth",
                    title: "Warmth",
                    frequencyBadge: "180 Hz Peak",
                    value: Binding(
                        get: { activeTone.warmth },
                        set: { v in mutateToneMacro(id: "warmth") { $0.warmth = v } }
                    ),
                    gainMultiplier: 0.6,
                    isLocked: isLocked
                )
                toneMacroSlider(
                    id: "vocalPresence",
                    title: "Vocal Presence",
                    frequencyBadge: "2.4 kHz Peak",
                    value: Binding(
                        get: { activeTone.vocalPresence },
                        set: { v in mutateToneMacro(id: "vocalPresence") { $0.vocalPresence = v } }
                    ),
                    gainMultiplier: 0.6,
                    isLocked: isLocked
                )
                toneMacroSlider(
                    id: "sibilanceDeEss",
                    title: "Sibilance De-Ess",
                    frequencyBadge: "6.8 kHz Q2.8",
                    value: Binding(
                        get: { activeTone.sibilanceDeEss },
                        set: { v in mutateToneMacro(id: "sibilanceDeEss") { $0.sibilanceDeEss = v } }
                    ),
                    gainMultiplier: -0.6,
                    isLocked: isLocked
                )
                toneMacroSlider(
                    id: "trebleSparkle",
                    title: "Treble Sparkle",
                    frequencyBadge: "9.5 kHz Peak",
                    value: Binding(
                        get: { activeTone.trebleSparkle },
                        set: { v in mutateToneMacro(id: "trebleSparkle") { $0.trebleSparkle = v } }
                    ),
                    gainMultiplier: 0.6,
                    isLocked: isLocked
                )
                toneMacroSlider(
                    id: "air",
                    title: "Air",
                    frequencyBadge: "14.5 kHz Shelf",
                    value: Binding(
                        get: { activeTone.air },
                        set: { v in mutateToneMacro(id: "air") { $0.air = v } }
                    ),
                    gainMultiplier: 0.6,
                    isLocked: isLocked
                )
            }

            // Live transparent preview of resulting biquad stages & headroom preamp
            HStack(spacing: 10) {
                Text("PREVIEW:")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.tertiaryInk)
                if previewBands.isEmpty {
                    Text("Flat neutral (0 biquad stages · 0.0 dB preamp)")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    Text(
                        previewBands.map { b in
                            let hz = b.frequencyHz >= 1000
                                ? String(format: "%.1fk", b.frequencyHz / 1000.0)
                                : String(format: "%.0f", b.frequencyHz)
                            return "\(hz) \(String(format: "%+.1f", b.gainDb))"
                        }.joined(separator: " · ")
                    )
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    Spacer()
                    Text(String(format: "Rec. Preamp %.1f dB", recPreamp))
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(recPreamp < -0.05 ? palette.accentText : palette.secondaryInk)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
            )
        }
    }

    private func mutateToneMacro(id: String, _ transform: (inout ToneConsoleSettings) -> Void) {
        guard !isProtectedOrBlind else { return }
        var next = draftToneSettings ?? appState.toneConsoleSettings
        transform(&next)
        draftToneSettings = next
        if activeToneSliderID != id {
            flushToneDraftIfNeeded()
        }
    }

    private func flushToneDraftIfNeeded() {
        activeToneSliderID = nil
        guard let draft = draftToneSettings else { return }
        draftToneSettings = nil
        appState.updateToneConsoleSettings(draft)
    }

    private func toneMacroSlider(
        id: String,
        title: String,
        frequencyBadge: String,
        value: Binding<Double>,
        gainMultiplier: Double,
        isLocked: Bool
    ) -> some View {
        let resultingDb = value.wrappedValue * gainMultiplier
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .foregroundStyle(palette.ink)
                Text(frequencyBadge)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.tertiaryInk)
                Spacer()
                Button {
                    guard !isLocked else { return }
                    value.wrappedValue = 0.0
                } label: {
                    Text(String(format: "%+.1f dB", resultingDb))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(abs(value.wrappedValue) > 0.05 ? palette.accentText : palette.secondaryInk)
                }
                .buttonStyle(.plain)
                .disabled(isLocked)
                .help("Click to reset \(title) to 0.0 dB")
            }
            Slider(
                value: value,
                in: -10.0...10.0,
                step: 0.5,
                onEditingChanged: { editing in
                    if editing {
                        activeToneSliderID = id
                    } else if activeToneSliderID == id {
                        flushToneDraftIfNeeded()
                    }
                }
            )
            .controlSize(.small)
            .disabled(isLocked)
            .accessibilityLabel(title)
            .accessibilityValue(String(format: "%+.1f decibels", resultingDb))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
        )
    }

    private func exportAPOFile(text: String, suggestedName: String) {
        let panel = NSSavePanel()
        panel.title = "Export EqualizerAPO Profile (.txt)"
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            appState.showToast("Exported EqualizerAPO", detail: url.lastPathComponent)
        } catch {
            appState.showToast("Export Failed", detail: error.localizedDescription, isError: true)
        }
    }
}

private struct PasteAPOSheetView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @Binding var pastedAPOText: String
    @Binding var isPresented: Bool
    let hairlineHeight: CGFloat

    @State private var parsedPreview: EqualizerAPOParsedProfile? = nil

    var body: some View {
        let bandsCount = parsedPreview?.bands.count ?? 0
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste EqualizerAPO Profile")
                .font(.headline)
                .foregroundStyle(palette.ink)
            Text("Paste Preamp and Filter (or GraphicEQ) lines from AutoEQ, Squiglink, or Peace EQ.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
            TextEditor(text: $pastedAPOText)
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 180)
                .overlay(
                    RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
                )
            HStack {
                if let preview = parsedPreview, !preview.bands.isEmpty {
                    Text("Parsed: \(preview.name) · \(preview.bands.count) bands · Preamp \(String(format: "%.2f dB", preview.preampDb))")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.accentText)
                } else {
                    Text("No valid Filter lines detected yet.")
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }
                Spacer()
                Button("Cancel") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Import & Apply") {
                    let parsed = appState.importEqualizerAPOText(pastedAPOText)
                    if !parsed.bands.isEmpty {
                        isPresented = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .disabled(bandsCount == 0)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 520)
        .background(palette.background)
        .task(id: pastedAPOText) {
            let text = pastedAPOText
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parsedPreview = nil
                return
            }
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled else { return }
            let parsed = await Task.detached(priority: .userInitiated) {
                EqualizerAPOCodec.parse(text)
            }.value
            guard !Task.isCancelled else { return }
            parsedPreview = parsed
        }
    }
}

// MARK: - Ear-Match Psychoacoustic Sweep Bench

public struct EarMatchBenchView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @Binding var pinNoteDraft: String
    @Binding var pinGainDraft: Double
    @Binding var pinQDraft: Double
    var containerWidth: CGFloat = 900
    let onExportAPO: (String) -> Void

    @State private var auditionTask: Task<Void, Never>? = nil
    @State private var activeProbeSliderID: String? = nil
    @State private var draftFrequencyHz: Double? = nil
    @State private var draftLevelDBFS: Double? = nil
    @State private var draftBalance: Double? = nil

    private static let quickFrequenciesHz: [Double] = [60, 250, 1_000, 3_500, 6_500, 8_000, 12_000]

    private var hairlineHeight: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var isProtectedOrBlind: Bool {
        appState.playbackEngine.protectedOutputDSPStatus.isBypassed || appState.isABXBlindSessionActive
    }

    private func modeLabel(_ mode: EarMatchMode) -> String {
        switch mode {
        case .sweptSine: return "Swept Sine"
        case .narrowbandNoise: return "1/3-Oct Noise"
        case .phantomCenterBalance: return "Phantom Center"
        case .bassRollOff: return "Bass Roll-Off"
        }
    }

    public var body: some View {
        let cfg = appState.earMatchProbeConfig
        let freqHz = draftFrequencyHz ?? cfg.frequencyHz
        let levelDBFS = draftLevelDBFS ?? cfg.levelDBFS
        let balance = draftBalance ?? cfg.balance
        let isLocked = isProtectedOrBlind

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("Ear-Match Bench")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: "Ear-Match Bench",
                    message: "Locate ear-canal resonance peaks, channel imbalance, and sub-bass seal roll-off using raised-cosine click-free diagnostic tones."
                )
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.shield")
                        .font(.caption2.weight(.semibold))
                    Text("Hard-limited ≤ −24 dBFS")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                }
                .foregroundStyle(SKTokens.braunSignalOrange)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(SKTokens.braunSignalOrange.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(SKTokens.braunSignalOrange.opacity(0.45), lineWidth: hairlineHeight)
                )
            }

            HStack(spacing: 12) {
                Picker("Probe Mode", selection: Binding(
                    get: { cfg.mode },
                    set: { appState.earMatchProbeConfig.mode = $0 }
                )) {
                    ForEach(EarMatchMode.allCases, id: \.self) { m in
                        Text(modeLabel(m)).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Spacer(minLength: 8)

                if appState.isEarMatchPreviewActive {
                    Button("Stop Probe") {
                        auditionTask?.cancel()
                        auditionTask = nil
                        appState.stopEarMatchProbe()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        flushProbeDrafts()
                        auditionTask?.cancel()
                        auditionTask = Task {
                            await appState.previewEarMatchProbe()
                        }
                    } label: {
                        Label("Audition Probe", systemImage: "waveform")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(isLocked)
                }
            }

            // Frequency + Level + L/R Balance Sliders
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("Frequency")
                        .font(SKTokens.captionFont(textSize))
                        .frame(width: 72, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { log10(max(20.0, min(20_000.0, freqHz))) },
                            set: { logVal in
                                let hz = min(20_000.0, max(20.0, pow(10.0, logVal).rounded()))
                                draftFrequencyHz = hz
                                if activeProbeSliderID != "probeFreq" {
                                    flushProbeDrafts()
                                }
                            }
                        ),
                        in: log10(20.0)...log10(20_000.0),
                        onEditingChanged: { editing in
                            if editing {
                                activeProbeSliderID = "probeFreq"
                            } else if activeProbeSliderID == "probeFreq" {
                                flushProbeDrafts()
                            }
                        }
                    )
                    .controlSize(.small)
                    .accessibilityLabel("EarMatch probe frequency")
                    .accessibilityValue("\(Int(freqHz.rounded())) Hertz")

                    Text("\(Int(freqHz.rounded())) Hz")
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 72, alignment: .trailing)
                }

                HStack(spacing: 6) {
                    Text("Jump:")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.tertiaryInk)
                    ForEach(Self.quickFrequenciesHz, id: \.self) { hz in
                        Button(hz >= 1000 ? "\(String(format: "%g", hz / 1000.0))k" : "\(Int(hz))") {
                            draftFrequencyHz = nil
                            appState.earMatchProbeConfig.frequencyHz = hz
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    Spacer()
                }

                let levelControl = HStack(spacing: 8) {
                    Text("Level")
                        .font(SKTokens.captionFont(textSize))
                    Slider(
                        value: Binding(
                            get: { levelDBFS },
                            set: { v in
                                draftLevelDBFS = v
                                if activeProbeSliderID != "probeLevel" {
                                    flushProbeDrafts()
                                }
                            }
                        ),
                        in: EarMatchProbeConfig.minLevelDBFS...EarMatchProbeConfig.maxSafeLevelDBFS,
                        step: 1.0,
                        onEditingChanged: { editing in
                            if editing {
                                activeProbeSliderID = "probeLevel"
                            } else if activeProbeSliderID == "probeLevel" {
                                flushProbeDrafts()
                            }
                        }
                    )
                    .controlSize(.small)
                    .frame(width: 110)
                    Text(String(format: "%.0f dBFS", levelDBFS))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .frame(width: 62, alignment: .trailing)
                }

                let balanceControl = HStack(spacing: 8) {
                    Text("L/R Balance")
                        .font(SKTokens.captionFont(textSize))
                    Slider(
                        value: Binding(
                            get: { balance },
                            set: { v in
                                draftBalance = (v * 20.0).rounded() / 20.0
                                if activeProbeSliderID != "probeBalance" {
                                    flushProbeDrafts()
                                }
                            }
                        ),
                        in: -1.0...1.0,
                        step: 0.05,
                        onEditingChanged: { editing in
                            if editing {
                                activeProbeSliderID = "probeBalance"
                            } else if activeProbeSliderID == "probeBalance" {
                                flushProbeDrafts()
                            }
                        }
                    )
                    .controlSize(.small)
                    .frame(width: 110)
                    Text(balanceText(balance))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .frame(width: 56, alignment: .trailing)
                }

                if containerWidth < 560 {
                    VStack(alignment: .leading, spacing: 8) {
                        levelControl
                        balanceControl
                    }
                } else {
                    HStack(spacing: 16) {
                        levelControl
                        balanceControl
                        Spacer()
                    }
                }
            }
            .padding(10)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
            )

            // Drop Resonance Notch Pin Row (wraps cleanly on narrow widths)
            let pinControls = HStack(spacing: 8) {
                Stepper(String(format: "Gain %.1f dB", pinGainDraft), value: $pinGainDraft, in: -12.0...6.0, step: 0.5)
                    .font(SKTokens.monoCaption(textSize))
                    .controlSize(.small)

                Stepper(String(format: "Q %.1f", pinQDraft), value: $pinQDraft, in: 0.5...18.0, step: 0.5)
                    .font(SKTokens.monoCaption(textSize))
                    .controlSize(.small)

                Button("Drop Pin") {
                    flushProbeDrafts()
                    appState.dropEarMatchNotchPin(
                        frequencyHz: appState.earMatchProbeConfig.frequencyHz,
                        gainDb: pinGainDraft,
                        q: pinQDraft,
                        note: pinNoteDraft
                    )
                    pinNoteDraft = ""
                }
                .controlSize(.small)
            }

            if containerWidth < 680 {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Note (e.g. Right ear sibilance peak)", text: $pinNoteDraft)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    pinControls
                }
            } else {
                HStack(spacing: 8) {
                    TextField("Note (e.g. Right ear sibilance peak)", text: $pinNoteDraft)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    pinControls
                }
            }

            // Pinned Notches List + Apply / Export Actions
            if !appState.earMatchNotchPins.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(appState.earMatchNotchPins) { pin in
                        HStack(spacing: 10) {
                            Text("\(Int(pin.frequencyHz.rounded())) Hz")
                                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                .frame(width: 68, alignment: .leading)
                            Text(String(format: "%+.1f dB · Q %.1f", pin.gainDb, pin.q))
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(palette.secondaryInk)
                            if !pin.note.isEmpty {
                                Text(pin.note)
                                    .font(SKTokens.captionFont(textSize))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                appState.removeEarMatchNotchPin(id: pin.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove notch pin at \(Int(pin.frequencyHz.rounded())) Hertz")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }

                    HStack(spacing: 8) {
                        Button("Apply to EQ") {
                            appState.applyEarMatchNotchesToParametricEQ()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(isLocked)

                        Button("Export APO .txt…") {
                            onExportAPO(appState.exportEarMatchNotchesAsAPO())
                        }
                        .controlSize(.small)

                        Spacer()
                    }
                    .padding(.top, 4)
                }
            }
        }
        .onChange(of: appState.earMatchProbeConfig.mode) { _, _ in
            auditionTask?.cancel()
            auditionTask = nil
            if appState.isEarMatchPreviewActive {
                appState.stopEarMatchProbe()
            }
        }
        .onDisappear {
            flushProbeDrafts()
            auditionTask?.cancel()
            auditionTask = nil
            appState.stopEarMatchProbe()
        }
    }

    private func flushProbeDrafts() {
        activeProbeSliderID = nil
        if let f = draftFrequencyHz {
            appState.earMatchProbeConfig.frequencyHz = f
            draftFrequencyHz = nil
        }
        if let l = draftLevelDBFS {
            appState.earMatchProbeConfig.levelDBFS = l
            draftLevelDBFS = nil
        }
        if let b = draftBalance {
            appState.earMatchProbeConfig.balance = b
            draftBalance = nil
        }
    }

    private func balanceText(_ balance: Double) -> String {
        if abs(balance) < 0.025 { return "Center" }
        return balance < 0
            ? String(format: "L %.0f%%", abs(balance) * 100.0)
            : String(format: "R %.0f%%", balance * 100.0)
    }
}

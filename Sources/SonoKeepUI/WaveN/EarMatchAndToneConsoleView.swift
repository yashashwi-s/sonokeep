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

    public enum Section: String, CaseIterable, Identifiable {
        case toneConsole = "Tone Console"
        case earMatch = "Ear-Match Bench"
        public var id: String { rawValue }
    }

    public init() {}

    private var hairlineHeight: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
    }

    private var hairline: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(height: hairlineHeight)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Picker("EQ Tool", selection: $activeSection) {
                    ForEach(Section.allCases) { sec in
                        Text(sec.rawValue).tag(sec)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 260)

                Spacer()

                // EqualizerAPO .txt Import / Paste / Export Bar
                Button("Import APO .txt…") {
                    appState.presentImportEqualizerAPOPanel()
                }
                .controlSize(.small)

                Button("Paste APO…") {
                    pastedAPOText = NSPasteboard.general.string(forType: .string) ?? ""
                    showPasteAPOSheet = true
                }
                .controlSize(.small)

                Button("Export APO .txt…") {
                    exportAPOFile(
                        text: appState.exportCurrentEQAsEqualizerAPOCodecText(),
                        suggestedName: "\(appState.activeEQPreset.name) ParametricEQ.txt"
                    )
                }
                .controlSize(.small)
            }

            switch activeSection {
            case .toneConsole:
                toneConsoleView
            case .earMatch:
                EarMatchBenchView(
                    pinNoteDraft: $pinNoteDraft,
                    pinGainDraft: $pinGainDraft,
                    pinQDraft: $pinQDraft,
                    onExportAPO: { text in
                        exportAPOFile(text: text, suggestedName: "SonoKeep-EarMatch-Notches.txt")
                    }
                )
            }
        }
        .onChange(of: activeSection) { oldSection, newSection in
            if oldSection == .earMatch && newSection != .earMatch {
                appState.stopEarMatchProbe()
            }
        }
        .onDisappear {
            appState.stopEarMatchProbe()
        }
        .sheet(isPresented: $showPasteAPOSheet) {
            pasteAPOSheet
                .skThemedPresentation(appState: appState)
        }
    }

    // MARK: - Tone Console (6 Human-Language Mastering Macro Sliders)

    private var toneConsoleView: some View {
        var previewSettings = appState.toneConsoleSettings
        previewSettings.isEnabled = true
        let previewBands = ToneConsoleMapper.parametricBands(for: previewSettings)
        let recPreamp = ToneConsoleMapper.recommendedPreampDb(for: previewSettings)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Musical Tone Console")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Six perceptual mastering macros mapped transparently to 64-bit shelves and peaking biquads with automatic peak headroom protection.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()
                Button("Reset Flat") {
                    appState.updateToneConsoleSettings(.flat)
                }
                .controlSize(.small)

                Button("Apply to Parametric EQ") {
                    appState.applyToneConsoleToParametricEQ()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .controlSize(.small)
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: 220), spacing: 16),
                    GridItem(.flexible(minimum: 220), spacing: 16)
                ],
                spacing: 10
            ) {
                toneMacroSlider(
                    title: "Sub-Bass",
                    frequencyBadge: "55 Hz Shelf",
                    value: Binding(
                        get: { appState.toneConsoleSettings.subBass },
                        set: { v in
                            var s = appState.toneConsoleSettings
                            s.subBass = v
                            appState.updateToneConsoleSettings(s)
                        }
                    ),
                    gainMultiplier: 0.6
                )
                toneMacroSlider(
                    title: "Warmth",
                    frequencyBadge: "180 Hz Peak",
                    value: Binding(
                        get: { appState.toneConsoleSettings.warmth },
                        set: { v in
                            var s = appState.toneConsoleSettings
                            s.warmth = v
                            appState.updateToneConsoleSettings(s)
                        }
                    ),
                    gainMultiplier: 0.6
                )
                toneMacroSlider(
                    title: "Vocal Presence",
                    frequencyBadge: "2.4 kHz Peak",
                    value: Binding(
                        get: { appState.toneConsoleSettings.vocalPresence },
                        set: { v in
                            var s = appState.toneConsoleSettings
                            s.vocalPresence = v
                            appState.updateToneConsoleSettings(s)
                        }
                    ),
                    gainMultiplier: 0.6
                )
                toneMacroSlider(
                    title: "Sibilance De-Ess",
                    frequencyBadge: "6.8 kHz Q2.8",
                    value: Binding(
                        get: { appState.toneConsoleSettings.sibilanceDeEss },
                        set: { v in
                            var s = appState.toneConsoleSettings
                            s.sibilanceDeEss = v
                            appState.updateToneConsoleSettings(s)
                        }
                    ),
                    gainMultiplier: -0.6
                )
                toneMacroSlider(
                    title: "Treble Sparkle",
                    frequencyBadge: "9.5 kHz Peak",
                    value: Binding(
                        get: { appState.toneConsoleSettings.trebleSparkle },
                        set: { v in
                            var s = appState.toneConsoleSettings
                            s.trebleSparkle = v
                            appState.updateToneConsoleSettings(s)
                        }
                    ),
                    gainMultiplier: 0.6
                )
                toneMacroSlider(
                    title: "Air",
                    frequencyBadge: "14.5 kHz Shelf",
                    value: Binding(
                        get: { appState.toneConsoleSettings.air },
                        set: { v in
                            var s = appState.toneConsoleSettings
                            s.air = v
                            appState.updateToneConsoleSettings(s)
                        }
                    ),
                    gainMultiplier: 0.6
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

    private func toneMacroSlider(
        title: String,
        frequencyBadge: String,
        value: Binding<Double>,
        gainMultiplier: Double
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
                    value.wrappedValue = 0.0
                } label: {
                    Text(String(format: "%+.1f dB", resultingDb))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(abs(value.wrappedValue) > 0.05 ? palette.accentText : palette.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("Click to reset \(title) to 0.0 dB")
            }
            Slider(value: value, in: -10.0...10.0, step: 0.5)
                .controlSize(.small)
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

    // MARK: - Paste APO Sheet

    private var pasteAPOSheet: some View {
        let preview = EqualizerAPOCodec.parse(pastedAPOText)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Paste EqualizerAPO / AutoEQ / Squiglink Profile")
                .font(.headline)
                .foregroundStyle(palette.ink)
            Text("Paste `Preamp:` and `Filter:` (or `GraphicEQ:`) lines directly from AutoEQ, Squiglink, or Peace EQ.")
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
                Text(
                    preview.bands.isEmpty
                        ? "No valid Filter lines detected yet."
                        : "Parsed: \(preview.name) · \(preview.bands.count) bands · Preamp \(String(format: "%.2f dB", preview.preampDb))"
                )
                .font(SKTokens.monoCaption(textSize))
                .foregroundStyle(preview.bands.isEmpty ? palette.tertiaryInk : palette.accentText)
                Spacer()
                Button("Cancel") { showPasteAPOSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("Import & Apply") {
                    _ = appState.importEqualizerAPOText(pastedAPOText)
                    showPasteAPOSheet = false
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonTint)
                .disabled(preview.bands.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 520)
        .background(palette.background)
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

// MARK: - Ear-Match Psychoacoustic Sweep Bench

public struct EarMatchBenchView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @Binding var pinNoteDraft: String
    @Binding var pinGainDraft: Double
    @Binding var pinQDraft: Double
    let onExportAPO: (String) -> Void

    @State private var auditionTask: Task<Void, Never>? = nil

    private static let quickFrequenciesHz: [Double] = [60, 250, 1_000, 3_500, 6_500, 8_000, 12_000]

    private var hairlineHeight: CGFloat {
        SKTokens.hairlineWidth(increaseContrast: contrast == .increased)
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
        let isProtected = appState.playbackEngine.protectedOutputDSPStatus.isBypassed

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ear-Match Psychoacoustic Sweep Bench")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Locate ear-canal resonance peaks, channel imbalance, and sub-bass seal roll-off using raised-cosine click-free diagnostic tones.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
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
                    .disabled(isProtected)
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
                            get: { log10(max(20.0, min(20_000.0, cfg.frequencyHz))) },
                            set: { logVal in
                                appState.earMatchProbeConfig.frequencyHz = min(20_000.0, max(20.0, pow(10.0, logVal).rounded()))
                            }
                        ),
                        in: log10(20.0)...log10(20_000.0)
                    )
                    .controlSize(.small)
                    .accessibilityLabel("EarMatch probe frequency")
                    .accessibilityValue("\(Int(cfg.frequencyHz.rounded())) Hertz")

                    Text("\(Int(cfg.frequencyHz.rounded())) Hz")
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
                            appState.earMatchProbeConfig.frequencyHz = hz
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    Spacer()
                }

                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Text("Level")
                            .font(SKTokens.captionFont(textSize))
                        Slider(
                            value: Binding(
                                get: { cfg.levelDBFS },
                                set: { appState.earMatchProbeConfig.levelDBFS = $0 }
                            ),
                            in: EarMatchProbeConfig.minLevelDBFS...EarMatchProbeConfig.maxSafeLevelDBFS,
                            step: 1.0
                        )
                        .controlSize(.small)
                        .frame(width: 110)
                        Text(String(format: "%.0f dBFS", cfg.levelDBFS))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .frame(width: 62, alignment: .trailing)
                    }

                    HStack(spacing: 8) {
                        Text("L/R Balance")
                            .font(SKTokens.captionFont(textSize))
                        Slider(
                            value: Binding(
                                get: { cfg.balance },
                                set: { appState.earMatchProbeConfig.balance = ($0 * 20.0).rounded() / 20.0 }
                            ),
                            in: -1.0...1.0,
                            step: 0.05
                        )
                        .controlSize(.small)
                        .frame(width: 110)
                        Text(balanceText(cfg.balance))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .frame(width: 56, alignment: .trailing)
                    }
                    Spacer()
                }
            }
            .padding(10)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
            )

            // Drop Resonance Notch Pin Row
            HStack(spacing: 8) {
                TextField("Note (e.g. Right ear sibilance peak)", text: $pinNoteDraft)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                Stepper(String(format: "Gain %.1f dB", pinGainDraft), value: $pinGainDraft, in: -12.0...6.0, step: 0.5)
                    .font(SKTokens.monoCaption(textSize))
                    .controlSize(.small)

                Stepper(String(format: "Q %.1f", pinQDraft), value: $pinQDraft, in: 0.5...18.0, step: 0.5)
                    .font(SKTokens.monoCaption(textSize))
                    .controlSize(.small)

                Button("Drop Resonance Notch Pin") {
                    appState.dropEarMatchNotchPin(
                        frequencyHz: cfg.frequencyHz,
                        gainDb: pinGainDraft,
                        q: pinQDraft,
                        note: pinNoteDraft
                    )
                    pinNoteDraft = ""
                }
                .controlSize(.small)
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
                        Button("Apply Notches to Parametric EQ") {
                            appState.applyEarMatchNotchesToParametricEQ()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)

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
            auditionTask?.cancel()
            auditionTask = nil
            appState.stopEarMatchProbe()
        }
    }

    private func balanceText(_ balance: Double) -> String {
        if abs(balance) < 0.025 { return "Center" }
        return balance < 0
            ? String(format: "L %.0f%%", abs(balance) * 100.0)
            : String(format: "R %.0f%%", balance * 100.0)
    }
}

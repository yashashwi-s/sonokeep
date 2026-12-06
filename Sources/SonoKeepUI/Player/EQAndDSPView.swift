import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepAudio

/// Native macOS audio DSP console usable both as a full view and in a compact popover.
/// Persists all EQ preset selections, graphic/parametric edits, custom presets, and imported
/// AutoEQ headphone profiles across launches via `AppState`.
public struct EQAndDSPView: View {
    @EnvironmentObject private var appState: AppState

    public let isPopover: Bool
    public let onOpenFullStudio: (() -> Void)?

    @State private var graphicGains: [Double] = Array(repeating: 0.0, count: 10)
    @State private var preampDb: Double = 0.0
    @State private var parametricBands: [EQBand] = []
    @State private var curveRevision: Int = 0
    @State private var popoverTab: PopoverDSPTab = .equalizer
    @State private var showSavePresetSheet: Bool = false
    @State private var isInlineSavingPreset: Bool = false
    @State private var newPresetName: String = ""
    @FocusState private var isInlinePresetFieldFocused: Bool
    @State private var pendingPersistTask: Task<Void, Never>? = nil
    @State private var hasUnflushedEQEdits: Bool = false

    private enum PopoverDSPTab: String, CaseIterable, Identifiable {
        case equalizer = "Equalizer"
        case parametric = "Parametric & Phones"
        case dynamics = "Gain & Crossfeed"
        var id: String { rawValue }
    }

    private static let bandLabels: [String] = [
        "31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"
    ]

    public init(isPopover: Bool = false, onOpenFullStudio: (() -> Void)? = nil) {
        self.isPopover = isPopover
        self.onOpenFullStudio = onOpenFullStudio
    }

    public var body: some View {
        Group {
            if isPopover {
                popoverBody
            } else {
                fullConsoleBody
            }
        }
        .onAppear {
            syncLocalStateFromEngine()
        }
        .onDisappear {
            flushPendingEQPersist()
        }
        .onChange(of: appState.activeEQPreset.id) { _, _ in
            if !hasUnflushedEQEdits {
                syncLocalStateFromEngine()
            }
        }
        .sheet(isPresented: $showSavePresetSheet) {
            savePresetSheet
        }
    }

    // MARK: - Popover Layout

    private var popoverBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Equalizer & Effects")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Open Full Console…") {
                    if let onOpenFullStudio {
                        onOpenFullStudio()
                    } else {
                        appState.destination = .eqAndDSP
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            Picker("DSP Section", selection: $popoverTab) {
                ForEach(PopoverDSPTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch popoverTab {
                    case .equalizer:
                        graphicEQSection(compact: true)
                    case .parametric:
                        headphoneProfileSection(compact: true)
                        Divider()
                        parametricEQSection(compact: true)
                    case .dynamics:
                        replayGainSection
                        Divider()
                        crossfeedAndTransitionsSection
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 420)
        }
        .padding(12)
        .frame(width: 420)
    }

    // MARK: - Full Console Layout

    private var fullConsoleBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Equalizer & Effects")
                    .font(.headline)
                Spacer()
                let badgeStyle = SignalQualityStyle.forBadge(appState.currentTrack == nil ? nil : appState.signalPath.badge)
                HStack(spacing: 5) {
                    Circle()
                        .fill(badgeStyle.dotColor)
                        .frame(width: 6, height: 6)
                    Text(badgeStyle.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    graphicEQSection(compact: false)

                    Divider()

                    parametricEQSection(compact: false)

                    Divider()

                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: 16) {
                            headphoneProfileSection(compact: false)
                            Divider()
                            crossfeedAndTransitionsSection
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Divider()

                        replayGainSection
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(18)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - 10-Band Graphic Equalizer + Log-Scale Response Plot

    private func graphicEQSection(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Toggle("Equalizer", isOn: Binding(
                    get: { appState.preferences.eqEnabled },
                    set: { enabled in
                        appState.preferences.eqEnabled = enabled
                        appState.playbackEngine.equalizer.isEnabled = enabled
                        curveRevision &+= 1
                        appState.savePreferences()
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.subheadline.weight(.semibold))

                Picker("Preset", selection: Binding<String>(
                    get: { appState.activeEQPreset.id },
                    set: { presetID in
                        if let preset = appState.eqPresets.first(where: { $0.id == presetID }) {
                            applySelectedPreset(preset)
                        }
                    }
                )) {
                    ForEach(appState.eqPresets) { preset in
                        Text(preset.name).tag(preset.id)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(minWidth: 115, maxWidth: 170)
                .accessibilityLabel("Equalizer preset")

                if !appState.activeEQPreset.isBuiltIn {
                    Button(role: .destructive) {
                        deleteActiveCustomPreset()
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Delete custom preset \"\(appState.activeEQPreset.name)\"")
                    .accessibilityLabel("Delete custom equalizer preset")
                }

                Spacer(minLength: 4)

                Button("Reset Flat") {
                    resetEqualizerFlat()
                }
                .controlSize(.small)

                Button("Save Preset…") {
                    newPresetName = ""
                    if isPopover {
                        isInlineSavingPreset = true
                        isInlinePresetFieldFocused = true
                    } else {
                        showSavePresetSheet = true
                    }
                }
                .controlSize(.small)
            }

            if isPopover && isInlineSavingPreset {
                HStack(spacing: 6) {
                    TextField("Preset name", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .focused($isInlinePresetFieldFocused)
                        .onSubmit {
                            guard !newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                            saveCustomPreset()
                            isInlineSavingPreset = false
                        }

                    Button("Save") {
                        saveCustomPreset()
                        isInlineSavingPreset = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Cancel") {
                        isInlineSavingPreset = false
                    }
                    .controlSize(.small)
                }
                .onExitCommand {
                    isInlineSavingPreset = false
                }
            }

            FrequencyResponseCurveCanvas(
                equalizer: appState.playbackEngine.equalizer,
                isEffectivelyActive: appState.preferences.eqEnabled || appState.playbackEngine.equalizer.headphoneProfile != nil,
                parametricBands: appState.preferences.eqEnabled ? parametricBands : [],
                revision: curveRevision
            )
            .frame(height: compact ? 92 : 128)

            HStack(spacing: 8) {
                Text("Preamp")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .leading)

                Slider(
                    value: Binding(
                        get: { preampDb },
                        set: { newVal in
                            let snapped = (newVal * 2.0).rounded() / 2.0
                            preampDb = snapped
                            appState.playbackEngine.equalizer.preampDb = snapped
                            curveRevision &+= 1
                            scheduleLiveEQPersist()
                        }
                    ),
                    in: -12.0...12.0,
                    step: 0.5,
                    onEditingChanged: { editing in
                        if !editing {
                            flushPendingEQPersist()
                        }
                    }
                )
                .controlSize(.small)
                .accessibilityLabel("Equalizer preamp")
                .accessibilityValue(String(format: "%+.1f decibels", preampDb))
                .accessibilityAdjustableAction { direction in
                    let delta: Double = (direction == .increment) ? 0.5 : -0.5
                    let next = max(-12.0, min(12.0, preampDb + delta))
                    preampDb = next
                    appState.playbackEngine.equalizer.preampDb = next
                    curveRevision &+= 1
                    persistLiveEQPresetNow()
                }

                Text(String(format: "%+.1f dB", preampDb))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        preampDb = 0.0
                        appState.playbackEngine.equalizer.preampDb = 0.0
                        curveRevision &+= 1
                        persistLiveEQPresetNow()
                    }
                    .help("Double-click to reset preamp to 0.0 dB")
            }

            HStack(spacing: compact ? 4 : 8) {
                ForEach(0..<10, id: \.self) { index in
                    VerticalEQFader(
                        label: Self.bandLabels[index],
                        value: Binding(
                            get: { index < graphicGains.count ? graphicGains[index] : 0.0 },
                            set: { newGain in
                                guard index < graphicGains.count else { return }
                                graphicGains[index] = newGain
                                appState.playbackEngine.equalizer.setGraphicGain(bandIndex: index, gainDb: newGain)
                                curveRevision &+= 1
                                scheduleLiveEQPersist()
                            }
                        ),
                        range: -12.0...12.0,
                        isActive: appState.preferences.eqEnabled,
                        trackHeight: compact ? 96 : 128,
                        onCommit: {
                            flushPendingEQPersist()
                        }
                    )
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Parametric EQ Bands

    private func parametricEQSection(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Parametric EQ")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    addParametricBand()
                } label: {
                    Label("Add Band", systemImage: "plus")
                }
                .controlSize(.small)
            }

            if parametricBands.isEmpty {
                Text("No parametric filters configured.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(parametricBands.enumerated()), id: \.element.id) { index, band in
                        parametricBandRow(index: index, band: band, compact: compact)
                    }
                }
            }
        }
    }

    private func parametricBandRow(index: Int, band: EQBand, compact: Bool) -> some View {
        let usesGain = (band.filterType != .lowPass && band.filterType != .highPass)

        return HStack(spacing: 6) {
            Toggle("", isOn: Binding(
                get: { band.isEnabled },
                set: { enabled in
                    updateParametricBand(at: index, immediatePersist: true) { $0.isEnabled = enabled }
                }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .accessibilityLabel("Enable band \(index + 1)")

            Picker("Filter Type", selection: Binding(
                get: { band.filterType },
                set: { type in
                    updateParametricBand(at: index, immediatePersist: true) { $0.filterType = type }
                }
            )) {
                Text("Peaking").tag(EQFilterType.peaking)
                Text("Low Shelf").tag(EQFilterType.lowShelf)
                Text("High Shelf").tag(EQFilterType.highShelf)
                Text("Low Pass").tag(EQFilterType.lowPass)
                Text("High Pass").tag(EQFilterType.highPass)
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: compact ? 86 : 104)

            HStack(spacing: 3) {
                TextField(
                    "Hz",
                    value: Binding(
                        get: { band.frequencyHz },
                        set: { val in
                            updateParametricBand(at: index, immediatePersist: true) {
                                $0.frequencyHz = max(20.0, min(20_000.0, val))
                            }
                        }
                    ),
                    format: .number.precision(.fractionLength(0...1))
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.caption.monospacedDigit())
                .frame(width: compact ? 54 : 66)
                .accessibilityLabel("Band \(index + 1) frequency in Hertz")
                Text("Hz")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 3) {
                TextField(
                    "dB",
                    value: Binding(
                        get: { band.gainDb },
                        set: { val in
                            updateParametricBand(at: index, immediatePersist: true) {
                                $0.gainDb = max(-18.0, min(18.0, val))
                            }
                        }
                    ),
                    format: .number.precision(.fractionLength(1))
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.caption.monospacedDigit())
                .frame(width: compact ? 44 : 52)
                .disabled(!usesGain)
                .opacity(usesGain ? 1.0 : 0.45)
                .accessibilityLabel("Band \(index + 1) gain in decibels")
                Text("dB")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 3) {
                Text("Q")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TextField(
                    "Q",
                    value: Binding(
                        get: { band.q },
                        set: { val in
                            updateParametricBand(at: index, immediatePersist: true) {
                                $0.q = max(0.1, min(16.0, val))
                            }
                        }
                    ),
                    format: .number.precision(.fractionLength(2))
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.caption.monospacedDigit())
                .frame(width: compact ? 42 : 50)
                .accessibilityLabel("Band \(index + 1) Q factor")
            }

            if !compact {
                Slider(
                    value: Binding(
                        get: { band.gainDb },
                        set: { val in
                            updateParametricBand(at: index, immediatePersist: false) {
                                $0.gainDb = (val * 10).rounded() / 10
                            }
                        }
                    ),
                    in: -12.0...12.0,
                    onEditingChanged: { editing in
                        if !editing {
                            flushPendingEQPersist()
                        }
                    }
                )
                .controlSize(.small)
                .disabled(!usesGain)
                .frame(minWidth: 70)
                .accessibilityLabel("Band \(index + 1) gain slider")
            }

            Spacer(minLength: 0)

            Button(role: .destructive) {
                removeParametricBand(at: index)
            } label: {
                Image(systemName: "minus.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove band")
            .accessibilityLabel("Remove parametric band \(index + 1)")
        }
        .padding(.vertical, 2)
    }

    // MARK: - Headphone Correction Profiles (AutoEQ)

    private func headphoneProfileSection(compact: Bool) -> some View {
        let activeProfile = appState.preferences.activeHeadphoneProfileID.flatMap { id in
            appState.headphoneProfiles.first(where: { $0.id == id })
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Headphone Profile")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Import AutoEQ .txt…") {
                    importAutoEQFile()
                }
                .controlSize(.small)
            }

            Picker("Headphone Profile", selection: Binding<String>(
                get: { appState.preferences.activeHeadphoneProfileID ?? "" },
                set: { selectedID in
                    let newID: String? = selectedID.isEmpty ? nil : selectedID
                    appState.preferences.activeHeadphoneProfileID = newID
                    let profile = newID.flatMap { id in
                        appState.headphoneProfiles.first(where: { $0.id == id })
                    }
                    appState.playbackEngine.equalizer.headphoneProfile = profile
                    curveRevision &+= 1
                    appState.savePreferences()
                }
            )) {
                Text("None").tag("")
                ForEach(appState.headphoneProfiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel("Headphone correction profile")

            if let profile = activeProfile {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(format: "%@ · %@ · Preamp %+.1f dB · %d filters", profile.manufacturer, profile.source, profile.preampDb, profile.bands.count))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    if !compact {
                        let summary = profile.bands.prefix(6).map { band in
                            String(format: "%.0fHz %+.1fdB", band.frequencyHz, band.gainDb)
                        }.joined(separator: " · ")
                        Text(summary + (profile.bands.count > 6 ? " …" : ""))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                }
            }
        }
    }

    // MARK: - ReplayGain

    private var replayGainSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("ReplayGain")
                .font(.subheadline.weight(.semibold))

            HStack {
                Text("Mode")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("ReplayGain Mode", selection: Binding(
                    get: { appState.preferences.replayGain.mode },
                    set: { mode in
                        appState.preferences.replayGain.mode = mode
                        appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                        appState.savePreferences()
                    }
                )) {
                    Text("Off").tag(ReplayGainMode.off)
                    Text("Track").tag(ReplayGainMode.track)
                    Text("Album").tag(ReplayGainMode.album)
                    Text("Auto").tag(ReplayGainMode.auto)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 220)
            }

            labeledSliderRow(
                title: "RG Preamp",
                value: Binding(
                    get: { appState.preferences.replayGain.preampDb },
                    set: { val in
                        let snapped = (val * 2.0).rounded() / 2.0
                        appState.preferences.replayGain.preampDb = snapped
                        appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                        appState.savePreferences()
                    }
                ),
                range: -12.0...12.0,
                step: 0.5,
                formatted: String(format: "%+.1f dB", appState.preferences.replayGain.preampDb)
            )

            labeledSliderRow(
                title: "Non-RG Preamp",
                value: Binding(
                    get: { appState.preferences.replayGain.nonReplayGainPreampDb },
                    set: { val in
                        let snapped = (val * 2.0).rounded() / 2.0
                        appState.preferences.replayGain.nonReplayGainPreampDb = snapped
                        appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                        appState.savePreferences()
                    }
                ),
                range: -12.0...12.0,
                step: 0.5,
                formatted: String(format: "%+.1f dB", appState.preferences.replayGain.nonReplayGainPreampDb)
            )

            Toggle("Prevent Clipping (Peak Limiter)", isOn: Binding(
                get: { appState.preferences.replayGain.preventClipping },
                set: { prevent in
                    appState.preferences.replayGain.preventClipping = prevent
                    appState.playbackEngine.replayGainSettings = appState.preferences.replayGain
                    appState.savePreferences()
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.caption)

            if let track = appState.currentTrack {
                let trackGain = track.replayGainTrackDb.map { String(format: "%+.2f dB", $0) } ?? "Not set"
                let albumGain = track.replayGainAlbumDb.map { String(format: "%+.2f dB", $0) } ?? "Not set"
                Text("Current track · Track \(trackGain) · Album \(albumGain)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Crossfeed & Playback Transitions

    private var crossfeedAndTransitionsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Crossfeed & Transitions")
                .font(.subheadline.weight(.semibold))

            HStack {
                Text("BS2B Crossfeed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("Crossfeed Preset", selection: Binding(
                    get: { appState.preferences.crossfeedPreset },
                    set: { preset in
                        appState.preferences.crossfeedPreset = preset
                        appState.playbackEngine.crossfeedPreset = preset
                        appState.savePreferences()
                    }
                )) {
                    Text("Off").tag(CrossfeedPreset.off)
                    Text("Default").tag(CrossfeedPreset.default)
                    Text("Chu Moy").tag(CrossfeedPreset.cmoy)
                    Text("Jan Meier").tag(CrossfeedPreset.jmeier)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 240)
            }

            labeledSliderRow(
                title: "Pause Fade",
                value: Binding(
                    get: { appState.preferences.pauseFadeMilliseconds },
                    set: { ms in
                        let snapped = (ms / 5.0).rounded() * 5.0
                        appState.preferences.pauseFadeMilliseconds = snapped
                        appState.playbackEngine.pauseFadeMilliseconds = snapped
                        appState.savePreferences()
                    }
                ),
                range: 0.0...250.0,
                step: 5.0,
                formatted: String(format: "%.0f ms", appState.preferences.pauseFadeMilliseconds)
            )

            labeledSliderRow(
                title: "Crossfade",
                value: Binding(
                    get: { appState.preferences.crossfadeSeconds },
                    set: { sec in
                        let snapped = (sec * 2.0).rounded() / 2.0
                        appState.preferences.crossfadeSeconds = snapped
                        appState.playbackEngine.crossfadeSeconds = snapped
                        appState.savePreferences()
                    }
                ),
                range: 0.0...12.0,
                step: 0.5,
                formatted: appState.preferences.crossfadeSeconds <= 0.05
                    ? "Off"
                    : String(format: "%.1f s", appState.preferences.crossfadeSeconds)
            )
        }
    }

    // MARK: - Save Custom Preset Sheet

    private var savePresetSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Custom EQ Preset")
                .font(.headline)

            TextField("Preset Name", text: $newPresetName)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Cancel") {
                    showSavePresetSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Save") {
                    saveCustomPreset()
                    showSavePresetSheet = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    // MARK: - Shared Row Helper

    private func labeledSliderRow(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        formatted: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 88, alignment: .leading)

            Slider(value: value, in: range, step: step)
                .controlSize(.small)
                .accessibilityLabel(title)
                .accessibilityValue(formatted)
                .accessibilityAdjustableAction { direction in
                    let delta = (direction == .increment) ? step : -step
                    value.wrappedValue = max(range.lowerBound, min(range.upperBound, value.wrappedValue + delta))
                }

            Text(formatted)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .trailing)
        }
    }

    // MARK: - Engine Sync & Full Persistence

    private func syncLocalStateFromEngine() {
        let eq = appState.playbackEngine.equalizer
        let gains = eq.graphicGainsDb
        graphicGains = gains.count == 10 ? gains : Array(repeating: 0.0, count: 10)
        preampDb = eq.preampDb
        parametricBands = eq.parametricBands
        curveRevision &+= 1
    }

    private func applySelectedPreset(_ preset: EQPreset) {
        pendingPersistTask?.cancel()
        hasUnflushedEQEdits = false
        appState.saveEQPreset(preset)
        syncLocalStateFromEngine()
    }

    private func resetEqualizerFlat() {
        pendingPersistTask?.cancel()
        hasUnflushedEQEdits = false
        let flat = EQPreset.builtIn(id: "flat") ?? EQPreset(
            id: "flat",
            name: "Flat",
            preampDb: 0.0,
            graphicGainsDb: Array(repeating: 0.0, count: 10),
            parametricBands: [],
            isBuiltIn: true
        )
        appState.saveEQPreset(flat)
        syncLocalStateFromEngine()
    }

    private func scheduleLiveEQPersist() {
        hasUnflushedEQEdits = true
        pendingPersistTask?.cancel()
        pendingPersistTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            persistLiveEQPresetNow()
        }
    }

    private func flushPendingEQPersist() {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        if hasUnflushedEQEdits {
            persistLiveEQPresetNow()
        }
    }

    private func persistLiveEQPresetNow() {
        hasUnflushedEQEdits = false
        let liveID = appState.activeEQPreset.isBuiltIn ? "custom-live" : appState.activeEQPreset.id
        let liveName = appState.activeEQPreset.isBuiltIn ? "Custom" : appState.activeEQPreset.name
        let updated = EQPreset(
            id: liveID,
            name: liveName,
            preampDb: preampDb,
            graphicGainsDb: graphicGains,
            parametricBands: parametricBands,
            isBuiltIn: false
        )
        appState.saveEQPreset(updated)
    }

    private func saveCustomPreset() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pendingPersistTask?.cancel()
        hasUnflushedEQEdits = false
        let preset = EQPreset(
            id: "user-\(UUID().uuidString.lowercased())",
            name: trimmed,
            preampDb: preampDb,
            graphicGainsDb: graphicGains,
            parametricBands: parametricBands,
            isBuiltIn: false
        )
        appState.saveEQPreset(preset)
        syncLocalStateFromEngine()
        appState.showToast("Saved EQ Preset", detail: trimmed)
    }

    private func deleteActiveCustomPreset() {
        let target = appState.activeEQPreset
        guard !target.isBuiltIn else { return }
        pendingPersistTask?.cancel()
        hasUnflushedEQEdits = false
        appState.deleteEQPreset(id: target.id)
        syncLocalStateFromEngine()
        appState.showToast("Deleted EQ Preset", detail: target.name)
    }

    private func addParametricBand() {
        let defaultFreqs: [Double] = [80, 250, 1000, 3200, 8000, 12000]
        let freq = defaultFreqs[parametricBands.count % defaultFreqs.count]
        let newBand = EQBand(frequencyHz: freq, gainDb: 0.0, q: 1.41, filterType: .peaking, isEnabled: true)
        parametricBands.append(newBand)
        appState.playbackEngine.equalizer.parametricBands = parametricBands
        curveRevision &+= 1
        persistLiveEQPresetNow()
    }

    private func updateParametricBand(at index: Int, immediatePersist: Bool, mutate: (inout EQBand) -> Void) {
        guard parametricBands.indices.contains(index) else { return }
        mutate(&parametricBands[index])
        appState.playbackEngine.equalizer.parametricBands = parametricBands
        curveRevision &+= 1
        if immediatePersist {
            persistLiveEQPresetNow()
        } else {
            scheduleLiveEQPersist()
        }
    }

    private func removeParametricBand(at index: Int) {
        guard parametricBands.indices.contains(index) else { return }
        parametricBands.remove(at: index)
        appState.playbackEngine.equalizer.parametricBands = parametricBands
        curveRevision &+= 1
        persistLiveEQPresetNow()
    }

    private func importAutoEQFile() {
        let panel = NSOpenPanel()
        panel.title = "Import AutoEQ Headphone Profile (.txt)"
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let inferredName = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: " ParametricEQ", with: "")
                .replacingOccurrences(of: " GraphicEQ", with: "")
            guard let parsed = HeadphoneProfile.parseAutoEQText(text, name: inferredName) else {
                appState.showToast(
                    "Invalid AutoEQ File",
                    detail: "No ParametricEQ or GraphicEQ filter definitions found in \(url.lastPathComponent).",
                    isError: true
                )
                return
            }

            appState.saveCustomHeadphoneProfile(parsed)
            curveRevision &+= 1
            appState.showToast(
                "Imported AutoEQ Profile",
                detail: "\(parsed.name) (\(parsed.bands.count) filters, preamp \(String(format: "%+.1f", parsed.preampDb)) dB)"
            )
        } catch {
            appState.showToast("AutoEQ Import Failed", detail: error.localizedDescription, isError: true)
        }
    }
}

// MARK: - Hairline-Bordered Log-Scale Frequency Response Plot

private struct FrequencyResponseCurveCanvas: View {
    let equalizer: EqualizerDSP
    let isEffectivelyActive: Bool
    let parametricBands: [EQBand]
    let revision: Int

    private static let minFreq: Double = 20.0
    private static let maxFreq: Double = 20_000.0
    private static let minDb: Double = -15.0
    private static let maxDb: Double = 15.0
    private static let gridFrequencies: [(Double, String)] = [
        (31, "31"), (62, "62"), (125, "125"), (250, "250"), (500, "500"),
        (1000, "1k"), (2000, "2k"), (4000, "4k"), (8000, "8k"), (16000, "16k")
    ]
    private static let gridDbs: [Double] = [-12, -6, 0, 6, 12]

    var body: some View {
        let _ = revision
        Canvas { context, size in
            let insetLeft: CGFloat = 26
            let insetRight: CGFloat = 8
            let insetTop: CGFloat = 8
            let insetBottom: CGFloat = 16
            let plotRect = CGRect(
                x: insetLeft,
                y: insetTop,
                width: max(10, size.width - insetLeft - insetRight),
                height: max(10, size.height - insetTop - insetBottom)
            )

            let bgPath = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 4)
            context.fill(bgPath, with: .color(Color(nsColor: .controlBackgroundColor)))
            context.stroke(bgPath, with: .color(Color.primary.opacity(0.12)), lineWidth: 0.5)

            func xForFreq(_ f: Double) -> CGFloat {
                let norm = (log10(max(Self.minFreq, min(Self.maxFreq, f))) - log10(Self.minFreq))
                    / (log10(Self.maxFreq) - log10(Self.minFreq))
                return plotRect.minX + CGFloat(norm) * plotRect.width
            }

            func yForDb(_ db: Double) -> CGFloat {
                let clamped = max(Self.minDb, min(Self.maxDb, db))
                let norm = (clamped - Self.minDb) / (Self.maxDb - Self.minDb)
                return plotRect.maxY - CGFloat(norm) * plotRect.height
            }

            for db in Self.gridDbs {
                let y = yForDb(db)
                var line = Path()
                line.move(to: CGPoint(x: plotRect.minX, y: y))
                line.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                let isZero = abs(db) < 0.01
                context.stroke(
                    line,
                    with: .color(Color.primary.opacity(isZero ? 0.22 : 0.07)),
                    lineWidth: isZero ? 0.75 : 0.5
                )

                let label = Text(db == 0 ? "0" : String(format: "%+.0f", db))
                    .font(Font.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                context.draw(label, at: CGPoint(x: insetLeft - 4, y: y), anchor: .trailing)
            }

            for (freq, labelStr) in Self.gridFrequencies {
                let x = xForFreq(freq)
                var line = Path()
                line.move(to: CGPoint(x: x, y: plotRect.minY))
                line.addLine(to: CGPoint(x: x, y: plotRect.maxY))
                context.stroke(line, with: .color(Color.primary.opacity(0.06)), lineWidth: 0.5)

                let label = Text(labelStr)
                    .font(Font.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                context.draw(label, at: CGPoint(x: x, y: plotRect.maxY + 8), anchor: .center)
            }

            let sampleCount = max(120, Int(plotRect.width / 2.0))
            let logMin = log10(Self.minFreq)
            let logMax = log10(Self.maxFreq)
            let zeroY = yForDb(0.0)

            var curve = Path()
            var fillPath = Path()

            for i in 0...sampleCount {
                let t = Double(i) / Double(sampleCount)
                let freq = pow(10.0, logMin + t * (logMax - logMin))
                let db = equalizer.combinedMagnitudeResponseDb(atFrequencyHz: freq)
                let pt = CGPoint(x: plotRect.minX + CGFloat(t) * plotRect.width, y: yForDb(db))
                if i == 0 {
                    curve.move(to: pt)
                    fillPath.move(to: CGPoint(x: pt.x, y: zeroY))
                    fillPath.addLine(to: pt)
                } else {
                    curve.addLine(to: pt)
                    fillPath.addLine(to: pt)
                }
            }
            fillPath.addLine(to: CGPoint(x: plotRect.maxX, y: zeroY))
            fillPath.closeSubpath()

            let strokeColor: Color = isEffectivelyActive ? .accentColor : .secondary.opacity(0.55)
            context.fill(fillPath, with: .color(strokeColor.opacity(isEffectivelyActive ? 0.12 : 0.05)))
            context.stroke(
                curve,
                with: .color(strokeColor),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )

            for band in parametricBands where band.isEnabled {
                let x = xForFreq(band.frequencyHz)
                let db = equalizer.combinedMagnitudeResponseDb(atFrequencyHz: band.frequencyHz)
                let y = yForDb(db)
                let dotRect = CGRect(x: x - 3, y: y - 3, width: 6, height: 6)
                context.fill(Path(ellipseIn: dotRect), with: .color(Color.accentColor))
                context.stroke(Path(ellipseIn: dotRect), with: .color(Color(nsColor: .controlBackgroundColor)), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live Equalizer Frequency Response Curve")
        .accessibilityValue(isEffectivelyActive ? "Active" : "Bypassed")
    }
}

// MARK: - Vertical EQ Fader

private struct VerticalEQFader: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let isActive: Bool
    let trackHeight: CGFloat
    let onCommit: () -> Void

    @State private var isDragging: Bool = false

    var body: some View {
        VStack(spacing: 4) {
            Text(String(format: "%+.1f", value))
                .font(.system(size: 9, weight: .regular).monospacedDigit())
                .foregroundStyle(abs(value) > 0.05 && isActive ? Color.accentColor : .secondary)
                .frame(height: 12)

            GeometryReader { geo in
                let h = max(20, geo.size.height)
                let midX = geo.size.width * 0.5
                let midY = h * 0.5
                let norm = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                let thumbY = h - CGFloat(max(0, min(1, norm))) * h

                ZStack {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 3, height: h)
                        .position(x: midX, y: midY)

                    Rectangle()
                        .fill(Color.primary.opacity(0.28))
                        .frame(width: 10, height: 0.75)
                        .position(x: midX, y: midY)

                    let fillTop = min(midY, thumbY)
                    let fillHeight = abs(thumbY - midY)
                    if fillHeight > 0.5 {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(isActive ? Color.accentColor : Color.secondary.opacity(0.45))
                            .frame(width: 3, height: fillHeight)
                            .position(x: midX, y: fillTop + fillHeight * 0.5)
                    }

                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Color(nsColor: .controlColor))
                        .frame(width: 14, height: 9)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .strokeBorder(
                                    isDragging ? Color.accentColor : Color.primary.opacity(0.28),
                                    lineWidth: isDragging ? 1.25 : 0.75
                                )
                        )
                        .position(x: midX, y: min(max(thumbY, 4.5), h - 4.5))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if NSApp.currentEvent?.clickCount == 2 && abs(drag.translation.height) < 3 {
                                return
                            }
                            isDragging = true
                            let ratio = 1.0 - Double(drag.location.y / h)
                            let clamped = max(0.0, min(1.0, ratio))
                            let raw = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                            let snapped = (raw * 2.0).rounded() / 2.0
                            value = abs(snapped) < 0.25 ? 0.0 : snapped
                        }
                        .onEnded { drag in
                            if NSApp.currentEvent?.clickCount == 2 && abs(drag.translation.height) < 3 {
                                value = 0.0
                            }
                            isDragging = false
                            onCommit()
                        }
                )
            }
            .frame(height: trackHeight)

            Text(label)
                .font(Font.caption2.weight(.regular).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(height: 13)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) Hz equalizer band")
        .accessibilityValue(String(format: "%+.1f decibels", value))
        .accessibilityAdjustableAction { direction in
            let delta: Double = (direction == .increment) ? 1.0 : -1.0
            value = max(range.lowerBound, min(range.upperBound, value + delta))
            onCommit()
        }
    }
}

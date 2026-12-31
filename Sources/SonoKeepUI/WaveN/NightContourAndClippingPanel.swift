import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// Wave N Audiophile Reference Instrument:
/// 1. Night Contour (ISO 226:2023 Dynamic Equal-Loudness Compensation) + NIOSH/WHO Daily Hearing Dose Gauge.
/// 2. Real-Time Post-DSP Headroom Clipping Counter & Latching Vermilion LED with one-click headroom attenuation.
/// 3. Per-DAC Precision Fine Digital Volume Trim (-24.0...0.0 dB).
public struct NightContourAndClippingPanel: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var panelWidth: CGFloat = 900
    @State private var activeDragSliderID: String? = nil
    @State private var draftRefSPL: Double? = nil
    @State private var draftMaxBass: Double? = nil
    @State private var draftMaxTreble: Double? = nil
    @State private var draftFineTrimDb: Double? = nil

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

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if panelWidth < 760 {
                VStack(alignment: .leading, spacing: 16) {
                    nightContourCard
                    hairline
                    clippingAndTrimColumn
                }
            } else {
                HStack(alignment: .top, spacing: 20) {
                    nightContourCard
                        .frame(maxWidth: .infinity, alignment: .leading)
                    clippingAndTrimColumn
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            hairline
            hearingDoseCard
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { panelWidth = width }
        }
        .onDisappear {
            flushBufferedSliders()
        }
    }

    // MARK: - 1. Night Contour (ISO 226:2023)

    private var nightContourCard: some View {
        var nc = appState.liveNightContourSettings
        if let v = draftRefSPL { nc.referenceSPLdB = v }
        if let v = draftMaxBass { nc.maxBassBoostDb = v }
        if let v = draftMaxTreble { nc.maxTrebleBoostDb = v }
        let isLocked = isProtectedOrBlind
        let isFlat = isLocked || !nc.isEffectivelyActive
        let bassBoost = isLocked ? 0.0 : nc.computedBassBoostDb
        let trebleBoost = isLocked ? 0.0 : nc.computedTrebleBoostDb

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Night Contour", systemImage: "moon.stars")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: String(localized: "Night Contour"),
                    message: String(localized: "Ears hear less bass and treble when music is quiet. Night Contour adds some back as you turn the volume down, following the ISO 226:2023 hearing curves. At or above the Reference Level you set, it changes nothing.")
                )
                Spacer()
                Toggle("Enable Night Contour", isOn: Binding(
                    get: { nc.isEnabled },
                    set: { enabled in
                        guard !isLocked else { return }
                        var updated = nc
                        updated.isEnabled = enabled
                        clearNightContourDrafts()
                        appState.updateNightContourSettings(updated)
                    }
                ))
                .labelsHidden()
                .toggleStyle(SKSwitchToggleStyle(showsLabel: false))
                .controlSize(.small)
                .disabled(isLocked)
                .accessibilityLabel("Enable Night Contour equal-loudness compensation")
            }

            // Live real-time telemetry readout
            HStack(spacing: 12) {
                readoutTile(
                    label: String(localized: "EST. LEVEL"),
                    value: shownNumber("%.1f dB SPL", nc.estimatedSPLdB),
                    highlighted: nc.isEnabled
                )
                readoutTile(
                    label: String(localized: "BASS AT 80 Hz"),
                    value: isFlat ? String(localized: "0.00 dB Flat") : shownNumber("+%.2f dB", bassBoost),
                    highlighted: !isFlat && bassBoost > 0.01
                )
                readoutTile(
                    label: String(localized: "TREBLE AT 10 kHz"),
                    value: isFlat ? String(localized: "0.00 dB Flat") : shownNumber("+%.2f dB", trebleBoost),
                    highlighted: !isFlat && trebleBoost > 0.01
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                sliderRow(
                    title: String(localized: "Reference Level"),
                    valueText: String(format: "%.0f dB SPL", nc.referenceSPLdB),
                    value: Binding(
                        get: { nc.referenceSPLdB },
                        set: { val in
                            guard !isLocked else { return }
                            draftRefSPL = val.rounded()
                            pushLiveNightContourDraft()
                            if activeDragSliderID != "ncRefSPL" {
                                commitNightContourDraft()
                            }
                        }
                    ),
                    range: 65.0...90.0,
                    step: 1.0,
                    accessibilityLabel: String(localized: "Reference Level"),
                    onEditingChanged: { editing in
                        if editing {
                            activeDragSliderID = "ncRefSPL"
                        } else if activeDragSliderID == "ncRefSPL" {
                            activeDragSliderID = nil
                            commitNightContourDraft()
                        }
                    }
                )
                .disabled(isLocked)
                .help("How loud your system plays a typical track at full volume. SonoKeep can't measure this, so check with a sound level app or leave it at 78 dB.")

                sliderRow(
                    title: String(localized: "Max Bass (80 Hz)"),
                    valueText: shownNumber("+%.1f dB", nc.maxBassBoostDb),
                    value: Binding(
                        get: { nc.maxBassBoostDb },
                        set: { val in
                            guard !isLocked else { return }
                            draftMaxBass = (val * 2.0).rounded() / 2.0
                            pushLiveNightContourDraft()
                            if activeDragSliderID != "ncMaxBass" {
                                commitNightContourDraft()
                            }
                        }
                    ),
                    range: 0.0...15.0,
                    step: 0.5,
                    accessibilityLabel: String(localized: "Maximum Night Contour bass boost"),
                    onEditingChanged: { editing in
                        if editing {
                            activeDragSliderID = "ncMaxBass"
                        } else if activeDragSliderID == "ncMaxBass" {
                            activeDragSliderID = nil
                            commitNightContourDraft()
                        }
                    }
                )
                .disabled(isLocked)

                sliderRow(
                    title: String(localized: "Max Treble (10 kHz)"),
                    valueText: shownNumber("+%.1f dB", nc.maxTrebleBoostDb),
                    value: Binding(
                        get: { nc.maxTrebleBoostDb },
                        set: { val in
                            guard !isLocked else { return }
                            draftMaxTreble = (val * 2.0).rounded() / 2.0
                            pushLiveNightContourDraft()
                            if activeDragSliderID != "ncMaxTreble" {
                                commitNightContourDraft()
                            }
                        }
                    ),
                    range: 0.0...9.0,
                    step: 0.5,
                    accessibilityLabel: String(localized: "Maximum Night Contour treble boost"),
                    onEditingChanged: { editing in
                        if editing {
                            activeDragSliderID = "ncMaxTreble"
                        } else if activeDragSliderID == "ncMaxTreble" {
                            activeDragSliderID = nil
                            commitNightContourDraft()
                        }
                    }
                )
                .disabled(isLocked)
            }

            HStack {
                Text("Track \(shownNumber("%.1f", nc.targetTrackLUFS)) LUFS · \(shownNumber("%.1f", nc.attenuationBelowReferenceDb)) dB below reference")
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
                    .help("LUFS is how loud the track sounds overall. Closer to 0 is louder.")
                Spacer()
                Button("Reset") {
                    guard !isLocked else { return }
                    clearNightContourDrafts()
                    var neutral = NightContourSettings()
                    neutral.isEnabled = nc.isEnabled
                    appState.updateNightContourSettings(neutral)
                }
                .controlSize(.mini)
                .disabled(isLocked)
            }
        }
    }

    // MARK: - 2. Post-DSP Clipping Counter & Fine Digital Volume Trim

    private var clippingAndTrimColumn: some View {
        let deviceName = appState.activeOutputDevice?.name ?? String(localized: "Active DAC")
        let isLocked = isProtectedOrBlind
        let isTrimLocked = appState.playbackEngine.isDoPActive || appState.isABXBlindSessionActive
        let fineTrim = draftFineTrimDb ?? appState.fineDigitalTrimDb

        return VStack(alignment: .leading, spacing: 14) {
            ClipGuardObserverSection(
                playbackProgress: appState.playbackProgress,
                hairlineHeight: hairlineHeight,
                isLocked: isLocked
            )

            hairline

            // Per-DAC Fine Digital Volume Trim (-24.0...0.0 dB)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Label("Fine Volume Trim", systemImage: "dial.low")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    InfoPopoverButton(
                        title: String(localized: "Fine Volume Trim"),
                        message: String(localized: "Turns this output down by up to 24 dB, on top of the volume slider. Useful when earphones or an amplifier are too loud even at low volume. In Exclusive Mode it works too, but the output is then no longer bit-perfect. Not used for DSD over PCM.")
                    )
                    Spacer()
                    Text(deviceName)
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                }

                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: { fineTrim },
                            set: { val in
                                guard !isTrimLocked else { return }
                                let snapped = (val * 10.0).rounded() / 10.0
                                draftFineTrimDb = snapped
                                appState.playbackEngine.fineDigitalTrimDb = snapped
                                if activeDragSliderID != "fineTrim" {
                                    commitFineTrimDraft()
                                }
                            }
                        ),
                        in: -24.0...0.0,
                        step: 0.1,
                        onEditingChanged: { editing in
                            if editing {
                                activeDragSliderID = "fineTrim"
                            } else if activeDragSliderID == "fineTrim" {
                                activeDragSliderID = nil
                                commitFineTrimDraft()
                            }
                        }
                    )
                    .controlSize(.small)
                    .disabled(isTrimLocked)
                    .accessibilityLabel("Fine digital volume trim for \(deviceName)")
                    .accessibilityValue("\(shownNumber("%.1f", fineTrim)) decibels")

                    Text(shownNumber("%.1f dB", fineTrim))
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(fineTrim < -0.05 ? palette.accentText : palette.secondaryInk)
                        .frame(width: 58, alignment: .trailing)

                    Button(shownNumber("%.1f dB", 0.0)) {
                        guard !isTrimLocked else { return }
                        draftFineTrimDb = nil
                        appState.setFineDigitalTrimDb(0.0)
                    }
                    .controlSize(.mini)
                    .disabled(isTrimLocked || abs(fineTrim) < 0.05)
                }
            }
        }
    }

    // MARK: - 3. NIOSH / WHO Daily Hearing Dose Gauge

    private var hearingDoseCard: some View {
        HearingDoseObserverCard(
            playbackProgress: appState.playbackProgress,
            fallbackRecord: appState.todayHearingDose,
            panelWidth: panelWidth,
            hairlineHeight: hairlineHeight
        )
    }

    // MARK: - Buffered Slider Helpers

    private func pushLiveNightContourDraft() {
        var live = appState.nightContourSettings
        if let v = draftRefSPL { live.referenceSPLdB = v }
        if let v = draftMaxBass { live.maxBassBoostDb = v }
        if let v = draftMaxTreble { live.maxTrebleBoostDb = v }
        appState.playbackEngine.nightContourSettings = live
    }

    private func commitNightContourDraft() {
        guard draftRefSPL != nil || draftMaxBass != nil || draftMaxTreble != nil else { return }
        var updated = appState.nightContourSettings
        if let v = draftRefSPL { updated.referenceSPLdB = v }
        if let v = draftMaxBass { updated.maxBassBoostDb = v }
        if let v = draftMaxTreble { updated.maxTrebleBoostDb = v }
        clearNightContourDrafts()
        appState.updateNightContourSettings(updated)
    }

    private func clearNightContourDrafts() {
        draftRefSPL = nil
        draftMaxBass = nil
        draftMaxTreble = nil
    }

    private func commitFineTrimDraft() {
        guard let v = draftFineTrimDb else { return }
        draftFineTrimDb = nil
        appState.setFineDigitalTrimDb(v)
    }

    private func flushBufferedSliders() {
        activeDragSliderID = nil
        commitNightContourDraft()
        commitFineTrimDraft()
    }

    // MARK: - Braun Precision Helpers

    private func readoutTile(
        label: String,
        value: String,
        highlighted: Bool,
        isCritical: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isCritical ? SKTokens.braunSignalOrange : (highlighted ? palette.ink : palette.secondaryInk))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(isCritical ? SKTokens.braunSignalOrange.opacity(0.6) : palette.hairline, lineWidth: hairlineHeight)
        )
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        accessibilityLabel: String,
        onEditingChanged: ((Bool) -> Void)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.ink)
                Spacer()
                Text(valueText)
                    .font(SKTokens.monoCaption(textSize))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk)
            }
            Slider(
                value: value,
                in: range,
                step: step,
                onEditingChanged: { editing in
                    onEditingChanged?(editing)
                }
            )
            .controlSize(.small)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(valueText)
        }
    }
}

/// Isolated observer for `PlaybackProgressState.todayHearingDose` so live hearing dose updates
/// stay responsive without triggering parent `AppState` redraws.
private struct HearingDoseObserverCard: View {
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @ObservedObject var playbackProgress: PlaybackProgressState
    let fallbackRecord: HearingDoseDailyRecord?
    let panelWidth: CGFloat
    let hairlineHeight: CGFloat

    var body: some View {
        let record = HearingDoseMath.todaysRecord(playbackProgress.todayHearingDose ?? fallbackRecord)
        let nioshPct = record?.nioshDosePercent ?? 0.0
        let whoPct = record?.whoDosePercent ?? 0.0
        let minutes = Int(clamped: ((record?.listeningSeconds ?? 0.0) / 60.0).rounded())
        let eqSPL = record?.estimatedEquivalentSPLdB ?? 0.0

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("Hearing Dose", systemImage: "ear")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: String(localized: "Hearing Dose"),
                    message: String(localized: "An estimate of how much of a safe day's listening you have used. 100% is the limit. It is worked out from the Reference Level you set, the volume, and how loud the track is. ReplayGain counts too. Nothing is measured, so it is only as good as that level. Not medical advice.")
                )
                Spacer()
                Text(minutes == 0 ? "0 min today" : "\(minutes) min · average \(shownNumber("%.1f dB", eqSPL))")
                    .font(SKTokens.monoCaption(textSize))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk)
            }

            if panelWidth < 540 {
                VStack(alignment: .leading, spacing: 10) {
                    doseBar(title: String(localized: "NIOSH: 85 dB for 8 h a day"), percent: nioshPct)
                    doseBar(title: String(localized: "WHO: one day of 80 dB for 40 h a week"), percent: whoPct)
                }
            } else {
                HStack(spacing: 20) {
                    doseBar(title: String(localized: "NIOSH: 85 dB for 8 h a day"), percent: nioshPct)
                    doseBar(title: String(localized: "WHO: one day of 80 dB for 40 h a week"), percent: whoPct)
                }
            }
            HStack(spacing: 14) {
                ForEach(HearingDoseMath.sources) { source in
                    Link(destination: source.url) { Text(verbatim: "\(source.name) ↗") }
                }
            }
            .font(SKTokens.captionFont(textSize))
        }
    }

    private func doseBar(title: String, percent: Double) -> some View {
        let clamped = max(0.0, min(100.0, percent))
        let barColor: Color = percent >= 100.0
            ? SKTokens.braunSignalOrange
            : (percent >= 75.0 ? SKTokens.cautionColor : palette.accent)

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(shownNumber("%.1f%%", percent))
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(percent >= 100.0 ? SKTokens.braunSignalOrange : palette.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: hairlineHeight)
                        )
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(barColor)
                        .frame(width: geo.size.width * CGFloat(clamped / 100.0))
                }
            }
            .frame(height: 6)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Isolated 5 Hz observer for `PlaybackProgressState.clippingMetrics` so Clip Guard updates
/// smoothly without forcing full `AppState` re-renders across the workspace.
private struct ClipGuardObserverSection: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @ObservedObject var playbackProgress: PlaybackProgressState
    let hairlineHeight: CGFloat
    let isLocked: Bool

    var body: some View {
        let metrics = playbackProgress.clippingMetrics
        let peakDb: Double? = metrics.peakLinear > 1e-6 ? (20.0 * log10(Double(metrics.peakLinear))) : nil
        let overshootText: String = {
            guard let peakDb else { return "−∞ dBFS" }
            return shownNumber("%+.2f dBFS", peakDb)
        }()

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(metrics.isClipped ? SKTokens.braunSignalOrange : palette.hairline)
                    .frame(width: 9, height: 9)
                    .overlay(
                        Circle()
                            .strokeBorder(metrics.isClipped ? SKTokens.braunSignalOrange : palette.secondaryInk.opacity(0.45), lineWidth: 1)
                    )
                    .accessibilityHidden(true)

                Text("Clip Guard")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)

                InfoPopoverButton(
                    title: String(localized: "Clip Guard"),
                    message: String(localized: "Lights up when EQ and other effects push the music past the digital maximum (0 dBFS), which can sound harsh. It counts before the limiter steps in. Turning the headroom down stops it.")
                )

                Spacer()

                Text(metrics.isClipped ? "CLIP LATCHED" : "CLEAN")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(metrics.isClipped ? SKTokens.braunSignalOrange : palette.secondaryInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (metrics.isClipped ? SKTokens.braunSignalOrange.opacity(0.14) : palette.surface),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
            }

            HStack(spacing: 12) {
                tile(
                    label: String(localized: "CLIPPED SAMPLES"),
                    value: metrics.clippedSampleCount.formatted(),
                    highlighted: metrics.isClipped,
                    isCritical: metrics.isClipped
                )
                tile(
                    label: String(localized: "LATCHED PEAK"),
                    value: overshootText,
                    highlighted: metrics.isClipped,
                    isCritical: metrics.isClipped
                )
            }

            HStack(spacing: 8) {
                Button("Reset LED") {
                    appState.resetClippingCounter()
                }
                .controlSize(.small)
                .disabled(!metrics.isClipped && metrics.peakLinear <= 0)

                if metrics.suggestedAttenuationDb < -0.05 {
                    Button(String(localized: "Apply \(shownNumber("%.1f", metrics.suggestedAttenuationDb)) dB Trim")) {
                        _ = appState.applySuggestedHeadroomAttenuation()
                    }
                    .prominentButton()
                    .controlSize(.small)
                    .disabled(isLocked)
                }
                Spacer()
            }
        }
    }

    private func tile(label: String, value: String, highlighted: Bool, isCritical: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isCritical ? SKTokens.braunSignalOrange : (highlighted ? palette.ink : palette.secondaryInk))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                .strokeBorder(isCritical ? SKTokens.braunSignalOrange.opacity(0.6) : palette.hairline, lineWidth: hairlineHeight)
        )
    }
}

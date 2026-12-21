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
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 20) {
                nightContourCard
                    .frame(maxWidth: .infinity, alignment: .leading)
                clippingAndTrimColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            hairline
            hearingDoseCard
        }
    }

    // MARK: - 1. Night Contour (ISO 226:2023)

    private var nightContourCard: some View {
        let nc = appState.nightContourSettings
        let isFlat = !nc.isEffectivelyActive
        let bassBoost = nc.computedBassBoostDb
        let trebleBoost = nc.computedTrebleBoostDb
        let isProtected = appState.playbackEngine.protectedOutputDSPStatus.isBypassed

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Night Contour (ISO 226:2023)", systemImage: "moon.stars")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Toggle("Enable Night Contour", isOn: Binding(
                    get: { nc.isEnabled },
                    set: { enabled in
                        var updated = nc
                        updated.isEnabled = enabled
                        appState.updateNightContourSettings(updated)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isProtected)
                .accessibilityLabel("Enable Night Contour equal-loudness compensation")
            }

            Text("Psychophysically calibrated 80 Hz & 10 kHz shelving compensation for low-level listening. Exact 0.00 dB flat bypass at or above your calibrated Reference SPL.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            // Live real-time telemetry readout
            HStack(spacing: 12) {
                readoutTile(
                    label: "EST. LEVEL",
                    value: String(format: "%.1f dB SPL", nc.estimatedSPLdB),
                    highlighted: nc.isEnabled
                )
                readoutTile(
                    label: "80 HZ BASS",
                    value: isFlat ? "0.00 dB Flat" : String(format: "+%.2f dB", bassBoost),
                    highlighted: !isFlat && bassBoost > 0.01
                )
                readoutTile(
                    label: "10 KHZ TREBLE",
                    value: isFlat ? "0.00 dB Flat" : String(format: "+%.2f dB", trebleBoost),
                    highlighted: !isFlat && trebleBoost > 0.01
                )
            }

            VStack(alignment: .leading, spacing: 8) {
                sliderRow(
                    title: "Reference SPL Anchor",
                    valueText: String(format: "%.0f dB SPL", nc.referenceSPLdB),
                    value: Binding(
                        get: { nc.referenceSPLdB },
                        set: { val in
                            var updated = nc
                            updated.referenceSPLdB = val.rounded()
                            appState.updateNightContourSettings(updated)
                        }
                    ),
                    range: 65.0...90.0,
                    step: 1.0,
                    accessibilityLabel: "Reference SPL Anchor"
                )

                sliderRow(
                    title: "Max Bass Cap (80 Hz)",
                    valueText: String(format: "+%.1f dB", nc.maxBassBoostDb),
                    value: Binding(
                        get: { nc.maxBassBoostDb },
                        set: { val in
                            var updated = nc
                            updated.maxBassBoostDb = (val * 2.0).rounded() / 2.0
                            appState.updateNightContourSettings(updated)
                        }
                    ),
                    range: 0.0...15.0,
                    step: 0.5,
                    accessibilityLabel: "Maximum Night Contour bass boost"
                )

                sliderRow(
                    title: "Max Treble Cap (10 kHz)",
                    valueText: String(format: "+%.1f dB", nc.maxTrebleBoostDb),
                    value: Binding(
                        get: { nc.maxTrebleBoostDb },
                        set: { val in
                            var updated = nc
                            updated.maxTrebleBoostDb = (val * 2.0).rounded() / 2.0
                            appState.updateNightContourSettings(updated)
                        }
                    ),
                    range: 0.0...9.0,
                    step: 0.5,
                    accessibilityLabel: "Maximum Night Contour treble boost"
                )
            }

            HStack {
                Text(String(format: "Track loudness anchor: %.1f LUFS · Attenuation below ref: %.1f dB", nc.targetTrackLUFS, nc.attenuationBelowReferenceDb))
                    .font(SKTokens.monoCaption(textSize))
                    .foregroundStyle(palette.tertiaryInk)
                Spacer()
                Button("Reset") {
                    var neutral = NightContourSettings()
                    neutral.isEnabled = nc.isEnabled
                    appState.updateNightContourSettings(neutral)
                }
                .controlSize(.mini)
            }
        }
    }

    // MARK: - 2. Post-DSP Clipping Counter & Fine Digital Volume Trim

    private var clippingAndTrimColumn: some View {
        let metrics = appState.clippingMetrics
        let peakDb: Double? = metrics.peakLinear > 1e-6 ? (20.0 * log10(Double(metrics.peakLinear))) : nil
        let overshootText: String = {
            guard let peakDb else { return "−∞ dBFS" }
            return String(format: "%+.2f dBFS", peakDb)
        }()
        let deviceName = appState.activeOutputDevice?.name ?? "Active DAC"
        let isProtected = appState.playbackEngine.protectedOutputDSPStatus.isBypassed

        return VStack(alignment: .leading, spacing: 14) {
            // Headroom Clipping Counter & Latching LED
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(metrics.isClipped ? SKTokens.braunSignalOrange : palette.hairline)
                        .frame(width: 9, height: 9)
                        .overlay(
                            Circle()
                                .strokeBorder(metrics.isClipped ? SKTokens.braunSignalOrange : palette.secondaryInk.opacity(0.45), lineWidth: 1)
                        )
                        .accessibilityHidden(true)

                    Text("Headroom Clipping Counter")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)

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

                Text("Wait-free post-DSP peak observer measuring exact digital full-scale overshoots (≥ 0.0 dBFS) prior to the soft-knee limiter.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)

                HStack(spacing: 12) {
                    readoutTile(
                        label: "CLIPPED SAMPLES",
                        value: metrics.clippedSampleCount.formatted(),
                        highlighted: metrics.isClipped,
                        isCritical: metrics.isClipped
                    )
                    readoutTile(
                        label: "LATCHED PEAK",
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
                        Button(String(format: "Apply Suggested Headroom (%.1f dB)", metrics.suggestedAttenuationDb)) {
                            _ = appState.applySuggestedHeadroomAttenuation()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SKTokens.braunSignalOrange)
                        .controlSize(.small)
                    }
                    Spacer()
                }
            }

            hairline

            // Per-DAC Fine Digital Volume Trim (-24.0...0.0 dB)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label("Fine Digital Volume Trim", systemImage: "dial.low")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Text(deviceName)
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                }

                Text("Precision per-DAC digital attenuation (−24.0 to 0.0 dB) for sensitive IEMs or high-gain desktop headphone amps. Bypassed automatically on DoP / bit-perfect streams.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)

                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: { appState.fineDigitalTrimDb },
                            set: { appState.setFineDigitalTrimDb($0) }
                        ),
                        in: -24.0...0.0,
                        step: 0.1
                    )
                    .controlSize(.small)
                    .disabled(isProtected)
                    .accessibilityLabel("Fine digital volume trim for \(deviceName)")
                    .accessibilityValue(String(format: "%.1f decibels", appState.fineDigitalTrimDb))

                    Text(String(format: "%.1f dB", appState.fineDigitalTrimDb))
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(appState.fineDigitalTrimDb < -0.05 ? palette.accentText : palette.secondaryInk)
                        .frame(width: 58, alignment: .trailing)

                    Button("0.0 dB") {
                        appState.setFineDigitalTrimDb(0.0)
                    }
                    .controlSize(.mini)
                    .disabled(abs(appState.fineDigitalTrimDb) < 0.05)
                }
            }
        }
    }

    // MARK: - 3. NIOSH / WHO Daily Hearing Dose Gauge

    private var hearingDoseCard: some View {
        let record = appState.todayHearingDose
        let nioshPct = record?.nioshDosePercent ?? 0.0
        let whoPct = record?.whoDosePercent ?? 0.0
        let minutes = Int(((record?.listeningSeconds ?? 0.0) / 60.0).rounded())
        let eqSPL = record?.estimatedEquivalentSPLdB ?? 0.0

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Daily Hearing Dose Estimate (NIOSH / WHO-ITU)", systemImage: "ear")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Text(minutes == 0 ? "0 min today" : "\(minutes) min · L_eq \(String(format: "%.1f dB", eqSPL))")
                    .font(SKTokens.monoCaption(textSize))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk)
            }

            HStack(spacing: 20) {
                doseBar(
                    title: "NIOSH REL (85 dB / 8h)",
                    percent: nioshPct
                )
                doseBar(
                    title: "WHO-ITU Safe Listening (80 dB / 40h wk)",
                    percent: whoPct
                )
            }

            Text("Zero-microphone offline estimate computed strictly from your calibrated Reference SPL anchor, digital volume position, and track loudness. Not a medical dosimeter.")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.tertiaryInk)
        }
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
        accessibilityLabel: String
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
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(valueText)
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
                Text(String(format: "%.1f%%", percent))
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

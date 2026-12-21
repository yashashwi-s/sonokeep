import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// Wave N1 — ISO 226:2023 Night Contour, NIOSH/WHO Daily Hearing Dose Gauge,
/// Live Post-DSP Clipping Counter & Clip LED, and Per-DAC Fine Digital Volume Trim.
/// Bound directly to `MobilePlaybackController` as the single source of truth for
/// Night Contour settings, Per-DAC fine trim, upstream Stereo Matrix headroom, and daily hearing dose.
public struct MobileNightContourView: View {
    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var metersState: MobilePlaybackMetersState
    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    @State private var recentDoseHistory: [HearingDoseDailyRecord] = []
    @State private var headroomStatusMessage: String?
    @State private var statusMessage: String?

    public init(playback: MobilePlaybackController, store: MobileLibraryStore) {
        self.playback = playback
        self._metersState = ObservedObject(wrappedValue: playback.metersState)
        self.store = store
    }

    private var palette: WaveKReferencePalette {
        WaveKReferencePalette.resolved(isDark: colorScheme == .dark)
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var activeRouteKey: String {
        let name = playback.telemetry.outputRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? playback.telemetry.outputRouteKind.rawValue : name
    }

    /// Adaptive WCAG AA (>= 4.5:1) alert tone for latched overload / dose limit states.
    private var criticalAlertColor: Color {
        palette.oxblood.color
    }

    /// Adaptive WCAG AA (>= 4.5:1) caution tone for elevated exposure / warm shelf states.
    private var cautionAlertColor: Color {
        palette.terracottaLow.color
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                nightContourCard
                fineDigitalTrimCard
                clippingHeadroomCard
                hearingDoseCard
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(palette.instrumentPaper.color.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Night Contour")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            playback.refreshClippingMetrics()
        }
        .onChange(of: metersState.todayHearingDose?.dayKey) { _, _ in
            Task {
                recentDoseHistory = await playback.fetchRecentHearingDoseHistory(limit: 7)
            }
        }
        .task {
            await playback.refreshTodayHearingDose()
            recentDoseHistory = await playback.fetchRecentHearingDoseHistory(limit: 7)
            // 4 Hz post-DSP clip polling while visible; hearing dose is written solely by MobilePlaybackController.
            while !Task.isCancelled {
                playback.refreshClippingMetrics()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    // MARK: - N1 Night Contour (ISO 226:2023)

    private var nightContourCard: some View {
        let settings = playback.nightContourSettings
        return instrumentCard(
            title: "NIGHT CONTOUR",
            trailing: settings.isEffectivelyActive
                ? String(format: "+%.1f / +%.1f dB", settings.computedBassBoostDb, settings.computedTrebleBoostDb)
                : "0.00 dB BYPASS",
            infoTitle: "ISO 226:2023 Night Contour",
            infoMessage: "Restores low-level bass (80 Hz) and air (10 kHz) below your reference SPL using ISO 226:2023 equal-loudness contours. Exact 0.00 dB bypass at or above reference."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: Binding(
                    get: { playback.nightContourSettings.isEnabled },
                    set: { next in
                        if next {
                            var updated = playback.nightContourSettings
                            updated.listeningVolumeLinear = max(0.02, min(1.0, updated.listeningVolumeLinear))
                            updated.isEnabled = true
                            playback.nightContourSettings = updated
                        } else {
                            playback.nightContourSettings.isEnabled = false
                        }
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    }
                )) {
                    Text("Equal-Loudness Contour")
                        .font(.subheadline.weight(.semibold))
                }
                .tint(palette.celadonHigh.color)

                // Live Telemetry Strip
                HStack(spacing: 10) {
                    telemetryCell(
                        label: "EST. SPL",
                        value: String(format: "%.1f dB", settings.estimatedSPLdB),
                        accent: palette.primaryInk.color
                    )
                    telemetryCell(
                        label: "BELOW REF",
                        value: String(format: "−%.1f dB", settings.attenuationBelowReferenceDb),
                        accent: palette.secondaryInk.color
                    )
                    telemetryCell(
                        label: "80 Hz SHELF",
                        value: String(format: "+%.2f dB", settings.computedBassBoostDb),
                        accent: settings.computedBassBoostDb > 0.01 ? cautionAlertColor : palette.secondaryInk.color
                    )
                    telemetryCell(
                        label: "10 kHz SHELF",
                        value: String(format: "+%.2f dB", settings.computedTrebleBoostDb),
                        accent: settings.computedTrebleBoostDb > 0.01 ? palette.prussian.color : palette.secondaryInk.color
                    )
                }

                sliderRow(
                    title: "Reference SPL",
                    valueText: String(format: "%.0f dB SPL", settings.referenceSPLdB),
                    value: $playback.nightContourSettings.referenceSPLdB,
                    range: 65.0...90.0,
                    step: 1.0
                )

                sliderRow(
                    title: "Listening Level",
                    valueText: String(format: "%.0f%% (−%.1f dB)", settings.listeningVolumeLinear * 100.0, settings.volumeAttenuationDb),
                    value: Binding(
                        get: { max(0.02, min(1.0, playback.nightContourSettings.listeningVolumeLinear)) },
                        set: { playback.nightContourSettings.listeningVolumeLinear = max(0.02, min(1.0, $0)) }
                    ),
                    range: 0.02...1.0,
                    step: 0.01
                )

                sliderRow(
                    title: "Max Bass Boost (80 Hz)",
                    valueText: String(format: "+%.1f dB", settings.maxBassBoostDb),
                    value: $playback.nightContourSettings.maxBassBoostDb,
                    range: 0.0...15.0,
                    step: 0.5
                )

                sliderRow(
                    title: "Max Treble Boost (10 kHz)",
                    valueText: String(format: "+%.1f dB", settings.maxTrebleBoostDb),
                    value: $playback.nightContourSettings.maxTrebleBoostDb,
                    range: 0.0...9.0,
                    step: 0.5
                )
            }
        }
    }

    // MARK: - Per-DAC Fine Digital Volume Trim

    private var fineDigitalTrimCard: some View {
        let trimDb = playback.fineDigitalTrimDb
        return instrumentCard(
            title: "FINE VOLUME TRIM",
            trailing: abs(trimDb) < 0.05 ? "0.0 dB UNITY" : String(format: "%.1f dB", trimDb),
            infoTitle: "Fine Volume Trim",
            infoMessage: "Precision 0.5 dB attenuation between coarse 16-step iOS USB-C DAC volume detents. Saved independently per output device."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: playback.telemetry.outputRouteKind.systemImage)
                        .foregroundStyle(palette.steelReference.color)
                    Text(activeRouteKey)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Text(playback.telemetry.outputRouteKind.displayName)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(palette.secondaryInk.color)
                }

                Slider(
                    value: $playback.fineDigitalTrimDb,
                    in: -24.0...0.0,
                    step: 0.5
                )
                .tint(palette.primaryInk.color)
                .accessibilityLabel("Fine digital volume trim")
                .accessibilityValue(String(format: "%.1f decibels", trimDb))

                HStack(spacing: 10) {
                    Button {
                        playback.fineDigitalTrimDb = max(-24.0, playback.fineDigitalTrimDb - 0.5)
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("−0.5 dB")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    Button {
                        playback.fineDigitalTrimDb = 0.0
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("0.0 dB Unity")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    Button {
                        playback.fineDigitalTrimDb = min(0.0, playback.fineDigitalTrimDb + 0.5)
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("+0.5 dB")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Live Post-DSP Clipping Counter & Clip LED

    private var clippingHeadroomCard: some View {
        let metrics = metersState.clippingMetrics
        let peakDB: Double = metrics.peakLinear > 1e-6
            ? 20.0 * log10(Double(metrics.peakLinear))
            : -96.0
        let clipped = metrics.isClipped || metrics.clippedSampleCount > 0
        let matrixHeadroomDb = playback.stereoMatrixSettings.isEnabled
            ? playback.stereoMatrixSettings.headroomDb
            : 0.0

        return instrumentCard(
            title: "CLIP GUARD",
            trailing: clipped ? "OVERLOAD" : "CLEAN",
            infoTitle: "Post-DSP Clip Guard",
            infoMessage: "Counts post-DSP digital overs above 0 dBFS and trims upstream Stereo Matrix headroom before the detector while keeping your per-DAC fine volume trim intact."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(clipped ? criticalAlertColor : palette.celadonHigh.color.opacity(0.28))
                            .frame(width: 18, height: 18)
                        Circle()
                            .stroke(clipped ? criticalAlertColor : palette.steelReference.color, lineWidth: 1)
                            .frame(width: 24, height: 24)
                    }
                    .accessibilityLabel(clipped ? "Clipping detected" : "No clipping detected")

                    VStack(alignment: .leading, spacing: 2) {
                        Text(clipped
                             ? "\(metrics.clippedSampleCount.formatted()) clipped samples"
                             : "0 clipped samples")
                            .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                            .foregroundStyle(clipped ? criticalAlertColor : palette.primaryInk.color)
                        Text(String(format: "Peak %+.2f dBFS · Headroom %.1f dB",
                                    peakDB,
                                    matrixHeadroomDb))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    Button {
                        playback.resetClippingCounter()
                        headroomStatusMessage = nil
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Label("Reset Counter", systemImage: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    if metrics.suggestedAttenuationDb < -0.1 {
                        Button {
                            let applied = playback.applySuggestedHeadroomAttenuation()
                            headroomStatusMessage = String(format: "Upstream Stereo Matrix headroom set to %.1f dB.", applied)
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        } label: {
                            Label(
                                String(format: "Trim %.1f dB", metrics.suggestedAttenuationDb),
                                systemImage: "dial.low"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.instrumentPaper.color)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .background(criticalAlertColor, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let headroomStatusMessage {
                    Text(headroomStatusMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }
            }
        }
    }

    // MARK: - NIOSH / WHO Daily Hearing Dose Gauge

    private var hearingDoseCard: some View {
        let record = metersState.todayHearingDose ?? HearingDoseDailyRecord(dayKey: HearingDoseMath.dayKey(for: Date()))
        return instrumentCard(
            title: "HEARING DOSE",
            trailing: record.dayKey,
            infoTitle: "Daily Hearing Dose",
            infoMessage: "Estimates cumulative on-device exposure using NIOSH REL (85 dB · 8h/day, 3 dB exchange rate) and WHO-ITU safe listening (80 dB · 40h/wk)."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    telemetryCell(
                        label: "TODAY",
                        value: formattedHoursMinutes(record.listeningSeconds),
                        accent: palette.primaryInk.color
                    )
                    telemetryCell(
                        label: "EQ. LEVEL (L_eq)",
                        value: record.listeningSeconds > 0
                            ? String(format: "%.1f dB(A)", record.estimatedEquivalentSPLdB)
                            : "—",
                        accent: palette.primaryInk.color
                    )
                }

                doseGaugeBar(
                    title: "NIOSH (85 dB · 8h)",
                    percent: record.nioshDosePercent
                )

                doseGaugeBar(
                    title: "WHO-ITU (80 dB · 40h/wk)",
                    percent: record.whoDosePercent
                )

                HStack(spacing: 10) {
                    let currentSPL = playback.estimatedCurrentSPLdB()
                    Button {
                        Task { await logManualExposureSlice(seconds: 15 * 60) }
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Label("Log 15 min @ \(Int(currentSPL.rounded())) dB", systemImage: "plus.circle")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        Task { await resetTodayDose() }
                    } label: {
                        Text("Reset Today")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(criticalAlertColor)
                            .frame(minWidth: 104, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(criticalAlertColor.opacity(0.55), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(record.listeningSeconds <= 0)
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }

                if recentDoseHistory.count > 1 {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("RECENT 7-DAY LEDGER")
                            .font(.system(.caption2, design: .monospaced, weight: .semibold))
                            .foregroundStyle(palette.secondaryInk.color)
                        ForEach(recentDoseHistory.prefix(7)) { day in
                            HStack {
                                Text(day.dayKey)
                                Spacer()
                                Text(formattedHoursMinutes(day.listeningSeconds))
                                Text(String(format: "%.0f dB", day.estimatedEquivalentSPLdB))
                                    .frame(width: 48, alignment: .trailing)
                                Text(String(format: "NIOSH %.0f%%", day.nioshDosePercent))
                                    .frame(width: 82, alignment: .trailing)
                                    .foregroundStyle(day.nioshDosePercent >= 100 ? criticalAlertColor : palette.secondaryInk.color)
                            }
                            .font(.system(.caption2, design: .monospaced))
                            .monospacedDigit()
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    private func doseGaugeBar(title: String, percent: Double) -> some View {
        let clampedFraction = min(1.0, max(0.0, percent / 100.0))
        let barColor: Color = {
            if percent >= 100.0 { return criticalAlertColor }
            if percent >= 75.0 { return cautionAlertColor }
            return palette.celadonHigh.color
        }()
        let statusTag = percent >= 100.0 ? "LIMIT" : (percent >= 75.0 ? "CAUTION" : "SAFE")

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
                Spacer()
                Text(differentiateWithoutColor
                     ? String(format: "%.1f%% (%@)", percent, statusTag)
                     : String(format: "%.1f%%", percent))
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(barColor)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(palette.steelReference.color.opacity(0.18))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(barColor)
                        .frame(width: max(percent > 0 ? 3 : 0, geo.size.width * clampedFraction))
                }
            }
            .frame(height: 8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(String(format: "%.1f percent, %@", percent, statusTag))
    }

    // MARK: - Helpers

    private func instrumentCard<Content: View>(
        title: String,
        trailing: String,
        infoTitle: String? = nil,
        infoMessage: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let infoTitle, let infoMessage {
                    MobileInfoPopoverButton(
                        title: infoTitle,
                        message: infoMessage,
                        tint: palette.secondaryInk.color
                    )
                }
                Spacer(minLength: 8)
                Text(trailing)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryInk.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Rectangle()
                .fill(palette.steelReference.color.opacity(0.35))
                .frame(height: hairline)
            content()
        }
        .padding(14)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline)
        )
    }

    private func telemetryCell(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.secondaryInk.color)
            Text(value)
                .font(.system(.caption, design: .monospaced, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(palette.steelReference.color.opacity(0.28), lineWidth: hairline)
        )
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
                Spacer()
                Text(valueText)
                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
                .tint(palette.primaryInk.color)
                .accessibilityLabel(title)
                .accessibilityValue(valueText)
        }
    }

    private func logManualExposureSlice(seconds: Double) async {
        do {
            _ = try await playback.recordManualHearingDoseExposure(
                seconds: seconds,
                atSPLdB: playback.estimatedCurrentSPLdB()
            )
            recentDoseHistory = await playback.fetchRecentHearingDoseHistory(limit: 7)
            statusMessage = nil
        } catch {
            statusMessage = "Could not save hearing dose: \(error.localizedDescription)"
        }
    }

    private func resetTodayDose() async {
        do {
            try await playback.resetTodayHearingDose()
            recentDoseHistory = await playback.fetchRecentHearingDoseHistory(limit: 7)
            statusMessage = nil
        } catch {
            statusMessage = "Could not reset today's dose: \(error.localizedDescription)"
        }
    }

    private func formattedHoursMinutes(_ seconds: Double) -> String {
        let totalMinutes = max(0, Int((seconds / 60.0).rounded()))
        let h = totalMinutes / 60
        let m = totalMinutes % 60
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }
}

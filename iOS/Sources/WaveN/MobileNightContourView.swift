import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// Wave N1 — ISO 226:2023 Night Contour, NIOSH/WHO Daily Hearing Dose Gauge,
/// Live Post-DSP Clipping Counter & Vermilion Clip LED, and Per-DAC Fine Digital Volume Trim.
public struct MobileNightContourView: View {
    private enum DefaultsKey {
        static let contourSettings = "audio.sonokeep.mobile.waveN.nightContour.v1"
        static let fineTrimByRoutePrefix = "audio.sonokeep.mobile.waveN.fineTrimDb."
    }

    @ObservedObject private var playback: MobilePlaybackController
    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    @State private var settings: NightContourSettings = NightContourSettings()
    @State private var fineTrimDb: Double = 0.0
    @State private var clippingMetrics: ClippingMetrics = .zero
    @State private var todayDose: HearingDoseDailyRecord?
    @State private var recentDoseHistory: [HearingDoseDailyRecord] = []
    @State private var statusMessage: String?

    public init(playback: MobilePlaybackController, store: MobileLibraryStore) {
        self.playback = playback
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

    private var vermilionLED: Color {
        Color(red: 0.85, green: 0.22, blue: 0.12)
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
            loadInitialState()
        }
        .onChange(of: activeRouteKey) { _, _ in
            loadFineTrimForActiveRoute()
        }
        .task {
            await loadHearingDose()
            // 4 Hz post-DSP clip polling + 5-second hearing-dose accumulator while visible & playing.
            var tickCount = 0
            while !Task.isCancelled {
                playback.engine.refreshClippingMetrics()
                clippingMetrics = playback.engine.clippingMetrics
                tickCount += 1
                if tickCount % 20 == 0, playback.isPlaying {
                    await recordExposureSlice(seconds: 5.0)
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    // MARK: - N1 Night Contour (ISO 226:2023)

    private var nightContourCard: some View {
        instrumentCard(
            title: "ISO 226:2023 NIGHT CONTOUR",
            trailing: settings.isEffectivelyActive
                ? String(format: "+%.1f / +%.1f dB", settings.computedBassBoostDb, settings.computedTrebleBoostDb)
                : "0.00 dB BYPASS"
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: Binding(
                    get: { settings.isEnabled },
                    set: { next in
                        settings.isEnabled = next
                        commitContourSettings()
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Equal-Loudness Contour")
                            .font(.subheadline.weight(.semibold))
                        Text("Restores low-level bass (80 Hz) & air (10 kHz) below reference SPL; exact 0.00 dB bypass at reference.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    }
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
                        accent: settings.computedBassBoostDb > 0.01 ? palette.terracottaLow.color : palette.secondaryInk.color
                    )
                    telemetryCell(
                        label: "10 kHz SHELF",
                        value: String(format: "+%.2f dB", settings.computedTrebleBoostDb),
                        accent: settings.computedTrebleBoostDb > 0.01 ? palette.prussian.color : palette.secondaryInk.color
                    )
                }

                sliderRow(
                    title: "Reference SPL Anchor",
                    valueText: String(format: "%.0f dB SPL", settings.referenceSPLdB),
                    value: Binding(
                        get: { settings.referenceSPLdB },
                        set: { settings.referenceSPLdB = $0; commitContourSettings() }
                    ),
                    range: 65.0...90.0,
                    step: 1.0
                )

                sliderRow(
                    title: "Listening Level (below reference)",
                    valueText: String(format: "%.0f%% (−%.1f dB)", settings.listeningVolumeLinear * 100.0, settings.volumeAttenuationDb),
                    value: Binding(
                        get: { settings.listeningVolumeLinear },
                        set: { settings.listeningVolumeLinear = $0; commitContourSettings() }
                    ),
                    range: 0.02...1.0,
                    step: 0.01
                )

                sliderRow(
                    title: "Max Bass Boost Cap (80 Hz)",
                    valueText: String(format: "+%.1f dB", settings.maxBassBoostDb),
                    value: Binding(
                        get: { settings.maxBassBoostDb },
                        set: { settings.maxBassBoostDb = $0; commitContourSettings() }
                    ),
                    range: 0.0...15.0,
                    step: 0.5
                )

                sliderRow(
                    title: "Max Treble Boost Cap (10 kHz)",
                    valueText: String(format: "+%.1f dB", settings.maxTrebleBoostDb),
                    value: Binding(
                        get: { settings.maxTrebleBoostDb },
                        set: { settings.maxTrebleBoostDb = $0; commitContourSettings() }
                    ),
                    range: 0.0...9.0,
                    step: 0.5
                )
            }
        }
    }

    // MARK: - Per-DAC Fine Digital Volume Trim

    private var fineDigitalTrimCard: some View {
        instrumentCard(
            title: "PER-DAC FINE DIGITAL TRIM",
            trailing: abs(fineTrimDb) < 0.05 ? "0.0 dB UNITY" : String(format: "%.1f dB", fineTrimDb)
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

                Text("Precision 0.5 dB attenuation between coarse 16-step iOS USB-C DAC volume detents. Saved independently per output device.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)

                Slider(
                    value: Binding(
                        get: { fineTrimDb },
                        set: { applyFineTrim($0) }
                    ),
                    in: -24.0...0.0,
                    step: 0.5
                )
                .tint(palette.primaryInk.color)
                .accessibilityLabel("Fine digital volume trim")
                .accessibilityValue(String(format: "%.1f decibels", fineTrimDb))

                HStack(spacing: 10) {
                    Button {
                        applyFineTrim(max(-24.0, fineTrimDb - 0.5))
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("−0.5 dB")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    Button {
                        applyFineTrim(0.0)
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("0.0 dB Unity")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    Button {
                        applyFineTrim(min(0.0, fineTrimDb + 0.5))
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("+0.5 dB")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Live Post-DSP Clipping Counter & Vermilion Clip LED

    private var clippingHeadroomCard: some View {
        let peakDB: Double = clippingMetrics.peakLinear > 1e-6
            ? 20.0 * log10(Double(clippingMetrics.peakLinear))
            : -96.0
        let clipped = clippingMetrics.isClipped || clippingMetrics.clippedSampleCount > 0

        return instrumentCard(
            title: "POST-DSP HEADROOM & CLIP GUARD",
            trailing: clipped ? "OVERLOAD LATCHED" : "CLEAN HEADROOM"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(clipped ? vermilionLED : palette.celadonHigh.color.opacity(0.28))
                            .frame(width: 18, height: 18)
                        Circle()
                            .stroke(clipped ? vermilionLED : palette.steelReference.color, lineWidth: 1)
                            .frame(width: 24, height: 24)
                    }
                    .accessibilityLabel(clipped ? "Clipping detected" : "No clipping detected")

                    VStack(alignment: .leading, spacing: 2) {
                        Text(clipped
                             ? "\(clippingMetrics.clippedSampleCount.formatted()) clipped samples"
                             : "0 clipped samples")
                            .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                            .foregroundStyle(clipped ? vermilionLED : palette.primaryInk.color)
                        Text(String(format: "Peak %+.2f dBFS · Recommended headroom trim %.1f dB",
                                    peakDB,
                                    clippingMetrics.suggestedAttenuationDb))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk.color)
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    Button {
                        playback.engine.resetClippingCounter()
                        clippingMetrics = .zero
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Label("Reset Counter", systemImage: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    if clippingMetrics.suggestedAttenuationDb < -0.1 {
                        Button {
                            let target = max(-24.0, min(0.0, fineTrimDb + clippingMetrics.suggestedAttenuationDb))
                            applyFineTrim((target * 2.0).rounded() / 2.0)
                            playback.engine.resetClippingCounter()
                            clippingMetrics = .zero
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        } label: {
                            Label(
                                String(format: "Apply %.1f dB Trim", clippingMetrics.suggestedAttenuationDb),
                                systemImage: "dial.low"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.instrumentPaper.color)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(vermilionLED, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - NIOSH / WHO Daily Hearing Dose Gauge

    private var hearingDoseCard: some View {
        let record = todayDose ?? HearingDoseDailyRecord(dayKey: HearingDoseMath.dayKey(for: Date()))
        return instrumentCard(
            title: "DAILY HEARING DOSE (NIOSH / WHO)",
            trailing: record.dayKey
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
                    title: "NIOSH REL (85 dB · 8h/day · 3 dB exchange)",
                    percent: record.nioshDosePercent
                )

                doseGaugeBar(
                    title: "WHO-ITU Safe Listening (80 dB · 40h/wk)",
                    percent: record.whoDosePercent
                )

                HStack(spacing: 10) {
                    Button {
                        Task { await recordExposureSlice(seconds: 15 * 60) }
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Label("Log 15 min @ \(Int(settings.estimatedSPLdB.rounded())) dB", systemImage: "plus.circle")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        Task { await resetTodayDose() }
                    } label: {
                        Text("Reset Today")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.oxblood.color)
                            .frame(minWidth: 104, minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.oxblood.color.opacity(0.55), lineWidth: hairline))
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
                                    .foregroundStyle(day.nioshDosePercent >= 100 ? vermilionLED : palette.secondaryInk.color)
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
            if percent >= 100.0 { return vermilionLED }
            if percent >= 75.0 { return palette.terracottaLow.color }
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

    // MARK: - Helpers & Persistence

    private func instrumentCard<Content: View>(
        title: String,
        trailing: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)
                Spacer()
                Text(trailing)
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.primaryInk.color)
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
        }
    }

    private func loadInitialState() {
        if let data = UserDefaults.standard.data(forKey: DefaultsKey.contourSettings),
           let decoded = try? JSONDecoder().decode(NightContourSettings.self, from: data) {
            settings = decoded
            playback.engine.applyNightContourSettings(decoded)
        } else {
            settings = playback.engine.nightContourSettings
        }
        loadFineTrimForActiveRoute()
        playback.engine.refreshClippingMetrics()
        clippingMetrics = playback.engine.clippingMetrics
    }

    private func commitContourSettings() {
        playback.engine.applyNightContourSettings(settings)
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: DefaultsKey.contourSettings)
        }
    }

    private func loadFineTrimForActiveRoute() {
        let key = DefaultsKey.fineTrimByRoutePrefix + activeRouteKey
        if UserDefaults.standard.object(forKey: key) != nil {
            let stored = UserDefaults.standard.double(forKey: key)
            let clamped = max(-24.0, min(0.0, stored))
            fineTrimDb = clamped
            playback.engine.fineDigitalTrimDb = clamped
        } else {
            fineTrimDb = playback.engine.fineDigitalTrimDb
        }
    }

    private func applyFineTrim(_ db: Double) {
        let clamped = max(-24.0, min(0.0, db))
        fineTrimDb = clamped
        playback.engine.fineDigitalTrimDb = clamped
        UserDefaults.standard.set(clamped, forKey: DefaultsKey.fineTrimByRoutePrefix + activeRouteKey)
    }

    private func loadHearingDose() async {
        let key = HearingDoseMath.dayKey(for: Date())
        todayDose = try? await store.database.fetchHearingDoseDaily(dayKey: key)
        recentDoseHistory = (try? await store.database.fetchHearingDoseDailyHistory(limit: 7)) ?? []
    }

    private func recordExposureSlice(seconds: Double) async {
        do {
            let updated = try await store.database.recordHearingDoseExposure(
                addSeconds: seconds,
                atSPLdB: settings.estimatedSPLdB,
                now: Date()
            )
            todayDose = updated
            recentDoseHistory = (try? await store.database.fetchHearingDoseDailyHistory(limit: 7)) ?? [updated]
            statusMessage = nil
        } catch {
            statusMessage = "Could not save hearing dose: \(error.localizedDescription)"
        }
    }

    private func resetTodayDose() async {
        let key = HearingDoseMath.dayKey(for: Date())
        do {
            try await store.database.deleteHearingDoseDaily(dayKey: key)
            todayDose = nil
            recentDoseHistory = (try? await store.database.fetchHearingDoseDailyHistory(limit: 7)) ?? []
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

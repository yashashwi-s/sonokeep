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

    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    @State private var recentDoseHistory: [HearingDoseDailyRecord] = []
    @State private var headroomStatusMessage: String?
    @State private var statusMessage: String?
    @State private var draftReferenceSPLdB: Double = 78.0
    @State private var draftMaxBassBoostDb: Double = 12.0
    @State private var draftMaxTrebleBoostDb: Double = 6.0
    @State private var draftFineDigitalTrimDb: Double = 0.0
    @State private var isEditingContourSlider = false
    @State private var isEditingTrimSlider = false
    @State private var confirmingDoseReset = false

    public init(playback: MobilePlaybackController, store: MobileLibraryStore) {
        self.playback = playback
        self._metersState = ObservedObject(wrappedValue: playback.metersState)
        self.store = store
    }

    private var palette: WaveKReferencePalette { theme.instrument }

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

    private var isDSPLocked: Bool {
        playback.hasPrivateAudition
    }

    private var displayedNightContourSettings: NightContourSettings {
        var settings = playback.nightContourSettings
        if isEditingContourSlider {
            settings.referenceSPLdB = draftReferenceSPLdB
            settings.maxBassBoostDb = draftMaxBassBoostDb
            settings.maxTrebleBoostDb = draftMaxTrebleBoostDb
        }
        return settings
    }

    private var displayedFineTrimDb: Double {
        isEditingTrimSlider ? draftFineDigitalTrimDb : playback.fineDigitalTrimDb
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isDSPLocked {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(cautionAlertColor)
                        Text("DSP adjustments are paused while a blind ABX or private audition is active.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(cautionAlertColor.opacity(0.55), lineWidth: hairline)
                    )
                }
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
            syncDraftsFromPlayback()
            playback.refreshClippingMetrics()
        }
        .onDisappear {
            flushPendingDrafts()
        }
        .onChange(of: playback.nightContourSettings) { _, _ in
            if !isEditingContourSlider {
                syncContourDrafts()
            }
        }
        .onChange(of: playback.fineDigitalTrimDb) { _, next in
            if !isEditingTrimSlider {
                draftFineDigitalTrimDb = next
            }
        }
        .onChange(of: metersState.todayHearingDose?.dayKey) { _, _ in
            Task {
                recentDoseHistory = await playback.fetchRecentHearingDoseHistory(limit: 7)
            }
        }
        .task {
            await playback.refreshTodayHearingDose()
            recentDoseHistory = await playback.fetchRecentHearingDoseHistory(limit: 7)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // 4 Hz post-DSP clip polling while visible and foregrounded; hearing dose is written solely by MobilePlaybackController.
            while !Task.isCancelled {
                playback.refreshClippingMetrics()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    // MARK: - N1 Night Contour (ISO 226:2023)

    private var nightContourCard: some View {
        let settings = displayedNightContourSettings
        return instrumentCard(
            title: String(localized: "NIGHT CONTOUR"),
            trailing: settings.isEffectivelyActive
                ? Self.number("+%.1f / +%.1f dB", settings.computedBassBoostDb, settings.computedTrebleBoostDb)
                : String(localized: "0.00 dB BYPASS"),
            infoTitle: String(localized: "ISO 226:2023 Night Contour"),
            infoMessage: String(localized: "Raises bass (80 Hz) and treble (10 kHz) when you listen more quietly than your reference level, following the equal-loudness curves of ISO 226:2023. At or above that level nothing is changed. With loud songs the limiter can take back part of the bass.")
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: Binding(
                    get: { playback.nightContourSettings.isEnabled },
                    set: { next in
                        guard !isDSPLocked else { return }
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
                .disabled(isDSPLocked)

                Text("Adds bass and treble when you listen quietly, so that music doesn’t sound thin. At higher volume nothing changes.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
                    .fixedSize(horizontal: false, vertical: true)

                // Four values in a row, or two by two where the row would cut them.
                if horizontalSizeClass == .compact || dynamicTypeSize.isAccessibilitySize {
                    Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                        GridRow {
                            telemetryCell(
                                label: String(localized: "EST. SPL"),
                                value: Self.number("%.1f dB", settings.estimatedSPLdB),
                                accent: palette.primaryInk.color
                            )
                            telemetryCell(
                                label: String(localized: "BELOW REF"),
                                value: reductionText(settings.attenuationBelowReferenceDb),
                                accent: palette.secondaryInk.color
                            )
                        }
                        GridRow {
                            telemetryCell(
                                label: String(localized: "BASS AT 80 Hz"),
                                value: Self.number("+%.2f dB", settings.computedBassBoostDb),
                                accent: settings.computedBassBoostDb > 0.01 ? cautionAlertColor : palette.secondaryInk.color
                            )
                            telemetryCell(
                                label: String(localized: "TREBLE AT 10 kHz"),
                                value: Self.number("+%.2f dB", settings.computedTrebleBoostDb),
                                accent: settings.computedTrebleBoostDb > 0.01 ? palette.prussian.color : palette.secondaryInk.color
                            )
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        telemetryCell(
                            label: String(localized: "EST. SPL"),
                            value: Self.number("%.1f dB", settings.estimatedSPLdB),
                            accent: palette.primaryInk.color
                        )
                        telemetryCell(
                            label: String(localized: "BELOW REF"),
                            value: reductionText(settings.attenuationBelowReferenceDb),
                            accent: palette.secondaryInk.color
                        )
                        telemetryCell(
                            label: String(localized: "BASS AT 80 Hz"),
                            value: Self.number("+%.2f dB", settings.computedBassBoostDb),
                            accent: settings.computedBassBoostDb > 0.01 ? cautionAlertColor : palette.secondaryInk.color
                        )
                        telemetryCell(
                            label: String(localized: "TREBLE AT 10 kHz"),
                            value: Self.number("+%.2f dB", settings.computedTrebleBoostDb),
                            accent: settings.computedTrebleBoostDb > 0.01 ? palette.prussian.color : palette.secondaryInk.color
                        )
                    }
                }

                // Read-only Hardware Output Level (synced directly with AVAudioSession outputVolume & Hearing Dose)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Hardware Output Volume")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                        Spacer()
                        Text("\(Int((settings.listeningVolumeLinear * 100).rounded()))% (\(reductionText(settings.volumeAttenuationDb)))")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .monospacedDigit()
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(palette.steelReference.color.opacity(0.18))
                            RoundedRectangle(cornerRadius: 2)
                                .fill(palette.primaryInk.color.opacity(0.75))
                                .frame(width: max(3, geo.size.width * min(1.0, max(0.0, settings.listeningVolumeLinear))))
                        }
                    }
                    .frame(height: 6)
                    Text("Tracked automatically from device volume buttons to stay aligned with Hearing Dose.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk.color)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Hardware output volume")
                .accessibilityValue(String(localized: "\(Self.number("%.0f", settings.listeningVolumeLinear * 100.0)) percent, minus \(Self.number("%.1f", settings.volumeAttenuationDb)) decibels"))

                sliderRow(
                    title: "Reference SPL",
                    valueText: Self.number("%.0f dB SPL", draftReferenceSPLdB),
                    value: $draftReferenceSPLdB,
                    range: 65.0...90.0,
                    step: 1.0,
                    disabled: isDSPLocked,
                    onEditingChanged: handleContourSliderEditingChanged
                )

                sliderRow(
                    title: "Max Bass Boost (80 Hz)",
                    valueText: Self.number("+%.1f dB", draftMaxBassBoostDb),
                    value: $draftMaxBassBoostDb,
                    range: 0.0...15.0,
                    step: 0.5,
                    disabled: isDSPLocked,
                    onEditingChanged: handleContourSliderEditingChanged
                )

                sliderRow(
                    title: "Max Treble Boost (10 kHz)",
                    valueText: Self.number("+%.1f dB", draftMaxTrebleBoostDb),
                    value: $draftMaxTrebleBoostDb,
                    range: 0.0...9.0,
                    step: 0.5,
                    disabled: isDSPLocked,
                    onEditingChanged: handleContourSliderEditingChanged
                )
            }
        }
    }

    // MARK: - Per-DAC Fine Digital Volume Trim

    private var fineDigitalTrimCard: some View {
        let trimDb = displayedFineTrimDb
        return instrumentCard(
            title: String(localized: "FINE VOLUME TRIM"),
            trailing: abs(trimDb) < 0.05 ? String(localized: "0.0 dB UNITY") : Self.signed("%.1f dB", trimDb),
            infoTitle: String(localized: "Fine Volume Trim"),
            infoMessage: String(localized: "Turns this output down in steps of 0.5 dB, finer than the volume buttons. Saved for each output device.")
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
                    value: $draftFineDigitalTrimDb,
                    in: -24.0...0.0,
                    step: 0.5,
                    onEditingChanged: { editing in
                        isEditingTrimSlider = editing
                        if !editing {
                            commitFineTrimDraft()
                        }
                    }
                )
                .tint(palette.primaryInk.color)
                .disabled(isDSPLocked)
                .accessibilityLabel("Fine digital volume trim")
                .accessibilityValue("\(Self.number("%.1f", trimDb)) decibels")

                HStack(spacing: 10) {
                    Button {
                        guard !isDSPLocked else { return }
                        let next = max(-24.0, playback.fineDigitalTrimDb - 0.5)
                        draftFineDigitalTrimDb = next
                        playback.fineDigitalTrimDb = next
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("−0.5 dB")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(isDSPLocked)

                    Button {
                        guard !isDSPLocked else { return }
                        draftFineDigitalTrimDb = 0.0
                        playback.fineDigitalTrimDb = 0.0
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("0.0 dB Unity")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(isDSPLocked)

                    Button {
                        guard !isDSPLocked else { return }
                        let next = min(0.0, playback.fineDigitalTrimDb + 0.5)
                        draftFineDigitalTrimDb = next
                        playback.fineDigitalTrimDb = next
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Text("+0.5 dB")
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(isDSPLocked)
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
            title: String(localized: "CLIP GUARD"),
            trailing: clipped ? String(localized: "OVERLOAD") : String(localized: "CLEAN"),
            infoTitle: String(localized: "Post-DSP Clip Guard"),
            infoMessage: String(localized: "Shows when the equalizer or other effects make the music louder than digital sound can be (0 dBFS), which can sound harsh. The button turns the music down before the effects. Your Fine Volume Trim stays as it is.")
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
                             ? "\(metrics.clippedSampleCount) clipped samples"
                             : "0 clipped samples")
                            .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                            .foregroundStyle(clipped ? criticalAlertColor : palette.primaryInk.color)
                        Text(String(localized: "Peak \(Self.signed("%+.2f", peakDB)) dBFS · Headroom \(Self.signed("%.1f", matrixHeadroomDb)) dB"))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk.color)
                            .lineLimit(2)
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
                            guard !isDSPLocked else { return }
                            let applied = playback.applySuggestedHeadroomAttenuation()
                            headroomStatusMessage = String(localized: "Upstream Stereo Matrix headroom set to \(Self.number("%.1f", applied)) dB.")
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        } label: {
                            Label(
                                String(localized: "Trim \(Self.number("%.1f", metrics.suggestedAttenuationDb)) dB"),
                                systemImage: "dial.low"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.instrumentPaper.color)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .background(criticalAlertColor, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                        .disabled(isDSPLocked)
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
            title: String(localized: "HEARING DOSE"),
            trailing: Self.dayText(record.dayKey),
            infoTitle: String(localized: "Daily Hearing Dose"),
            infoMessage: String(localized: "An estimate of how much of a safe day’s listening you have used. 100% is the limit; for WHO that is one seventh of a week. It is worked out from the Reference SPL you set, the volume, and how loud the song is. Nothing is measured, so it is only as good as that level. Not medical advice.")
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    telemetryCell(
                        label: String(localized: "TODAY"),
                        value: formattedHoursMinutes(record.listeningSeconds),
                        accent: palette.primaryInk.color
                    )
                    telemetryCell(
                        label: String(localized: "EQ. LEVEL (Leq)"),
                        value: record.listeningSeconds > 0
                            ? Self.number("%.1f dB", record.estimatedEquivalentSPLdB)
                            : "—",
                        accent: palette.primaryInk.color
                    )
                }

                doseGaugeBar(
                    title: String(localized: "NIOSH (85 dB · 8h)"),
                    percent: record.nioshDosePercent
                )

                doseGaugeBar(
                    title: String(localized: "WHO-ITU (80 dB · 40h/wk)"),
                    percent: record.whoDosePercent
                )

                HStack(spacing: 16) {
                    ForEach(HearingDoseMath.sources) { source in
                        Link(destination: source.url) {
                            Text(verbatim: "\(source.name) ↗").frame(minHeight: 44).contentShape(Rectangle())
                        }
                    }
                }
                .font(.caption)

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
                        confirmingDoseReset = true
                    } label: {
                        Text("Reset Today")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(criticalAlertColor)
                            .padding(.horizontal, 10)
                            .frame(minWidth: 104, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(criticalAlertColor.opacity(0.55), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(record.listeningSeconds <= 0)
                    .confirmationDialog(
                        "Reset today's hearing dose?",
                        isPresented: $confirmingDoseReset,
                        titleVisibility: .visible
                    ) {
                        Button("Reset Today", role: .destructive) {
                            Task { await resetTodayDose() }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The listening time counted today is deleted. This cannot be undone.")
                    }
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
                        // All days change together, so that the columns stay in line.
                        ViewThatFits(in: .horizontal) {
                            doseLedger(onOneLine: true)
                            doseLedger(onOneLine: false)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    private func doseLedger(onOneLine: Bool) -> some View {
        VStack(alignment: .leading, spacing: onOneLine ? 6 : 10) {
            ForEach(recentDoseHistory.prefix(7)) { day in
                if onOneLine {
                    HStack {
                        doseDayAndTime(day)
                        doseLevels(day)
                    }
                } else {
                    VStack(spacing: 2) {
                        HStack { doseDayAndTime(day) }
                        HStack {
                            Spacer(minLength: 0)
                            doseLevels(day)
                        }
                    }
                }
            }
        }
        .lineLimit(onOneLine ? 1 : nil)
        .font(.system(.caption2, design: .monospaced))
        .monospacedDigit()
    }

    @ViewBuilder
    private func doseDayAndTime(_ day: HearingDoseDailyRecord) -> some View {
        Text(Self.dayText(day.dayKey))
        Spacer()
        Text(formattedHoursMinutes(day.listeningSeconds))
    }

    @ViewBuilder
    private func doseLevels(_ day: HearingDoseDailyRecord) -> some View {
        Text(Self.number("%.0f dB", day.estimatedEquivalentSPLdB))
            .frame(minWidth: 48, alignment: .trailing)
        Text(Self.number("NIOSH %.0f%%", day.nioshDosePercent))
            .frame(minWidth: 82, alignment: .trailing)
            .foregroundStyle(day.nioshDosePercent >= 100 ? criticalAlertColor : palette.secondaryInk.color)
    }

    private func doseGaugeBar(title: String, percent: Double) -> some View {
        let clampedFraction = min(1.0, max(0.0, percent / 100.0))
        let barColor: Color = {
            if percent >= 100.0 { return criticalAlertColor }
            if percent >= 75.0 { return cautionAlertColor }
            return palette.celadonHigh.color
        }()
        let statusTag = percent >= 100.0
            ? String(localized: "LIMIT")
            : (percent >= 75.0 ? String(localized: "CAUTION") : String(localized: "BELOW LIMIT"))

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
                Spacer()
                Text(differentiateWithoutColor
                     ? "\(Self.number("%.1f%%", percent)) (\(statusTag))"
                     : Self.number("%.1f%%", percent))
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
        .accessibilityValue("\(Self.number("%.1f", percent)) percent, \(statusTag)")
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
            MobileInstrumentCardHeader(title: title, trailing: trailing, infoTitle: infoTitle,
                                       infoMessage: infoMessage, secondaryInk: palette.secondaryInk.color)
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

    /// A number with a real minus sign, as wide as the plus.
    private static func signed(_ format: String, _ value: Double) -> String {
        number(format, value).replacingOccurrences(of: "-", with: "−")
    }

    /// "0,5 dB" where the reader writes a decimal comma, like the translated buttons beside it.
    private static func number(_ format: String, _ values: Double...) -> String {
        String(format: format, locale: .current, arguments: values)
    }

    /// "23 Dec 2026" the way the reader's language writes it, from the stored "2026-12-23".
    private static func dayText(_ dayKey: String) -> String {
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        else { return dayKey }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    /// "−6.0 dB", and "0.0 dB" when nothing is taken away.
    private func reductionText(_ decibels: Double) -> String {
        decibels < 0.05 ? Self.number("%.1f dB", 0) : Self.number("−%.1f dB", decibels)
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
        title: LocalizedStringKey,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        disabled: Bool = false,
        onEditingChanged: @escaping (Bool) -> Void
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
            Slider(value: value, in: range, step: step, onEditingChanged: onEditingChanged)
                .tint(palette.primaryInk.color)
                .disabled(disabled)
                .accessibilityLabel(title)
                .accessibilityValue(valueText)
        }
    }

    private func syncDraftsFromPlayback() {
        syncContourDrafts()
        draftFineDigitalTrimDb = playback.fineDigitalTrimDb
    }

    private func syncContourDrafts() {
        let current = playback.nightContourSettings
        draftReferenceSPLdB = current.referenceSPLdB
        draftMaxBassBoostDb = current.maxBassBoostDb
        draftMaxTrebleBoostDb = current.maxTrebleBoostDb
    }

    private func handleContourSliderEditingChanged(_ editing: Bool) {
        isEditingContourSlider = editing
        if !editing {
            commitContourDrafts()
        }
    }

    private func commitContourDrafts() {
        guard !isDSPLocked else {
            syncContourDrafts()
            return
        }
        var updated = playback.nightContourSettings
        updated.referenceSPLdB = draftReferenceSPLdB
        updated.maxBassBoostDb = draftMaxBassBoostDb
        updated.maxTrebleBoostDb = draftMaxTrebleBoostDb
        if updated != playback.nightContourSettings {
            playback.nightContourSettings = updated
        }
    }

    private func commitFineTrimDraft() {
        guard !isDSPLocked else {
            draftFineDigitalTrimDb = playback.fineDigitalTrimDb
            return
        }
        if abs(draftFineDigitalTrimDb - playback.fineDigitalTrimDb) > 0.001 {
            playback.fineDigitalTrimDb = draftFineDigitalTrimDb
        }
    }

    private func flushPendingDrafts() {
        if isEditingContourSlider {
            isEditingContourSlider = false
            commitContourDrafts()
        }
        if isEditingTrimSlider {
            isEditingTrimSlider = false
            commitFineTrimDraft()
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
            statusMessage = String(localized: "Could not save hearing dose: \(error.plainText)")
        }
    }

    private func resetTodayDose() async {
        do {
            try await playback.resetTodayHearingDose()
            recentDoseHistory = await playback.fetchRecentHearingDoseHistory(limit: 7)
            statusMessage = nil
        } catch {
            statusMessage = String(localized: "Could not reset today's dose: \(error.plainText)")
        }
    }

    private func formattedHoursMinutes(_ seconds: Double) -> String {
        let minutes = (seconds / 60).rounded()
        return shortTimeText(minutes * 60, in: minutes >= 60 ? [.hours, .minutes] : [.minutes])
    }
}

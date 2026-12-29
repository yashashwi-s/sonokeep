import SwiftUI
import UIKit
import SonoKeepAudio
import SonoKeepCore

/// Wave N4 — Hard-limited (≤ −24 dBFS) Ear-Match Psychoacoustic Sweep Bench.
/// Locates ear-canal resonances, stereo balance shifts, and bass roll-off without full-scale risk,
/// drops `EarMatchNotchPin`s, exports EqualizerAPO `.txt`, and applies directly to active Route EQ.
public struct MobileEarMatchView: View {
    @ObservedObject private var playback: MobilePlaybackController

    @Environment(\.mobileThemePalette) private var theme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var config = EarMatchProbeConfig(
        mode: .sweptSine,
        frequencyHz: 6_500.0,
        levelDBFS: -36.0,
        balance: 0.0,
        bandwidthOctaves: 1.0 / 3.0,
        durationSeconds: 3.0
    )
    @State private var ownedPreviewToken: UUID?
    @State private var auditionTask: Task<Void, Never>?
    @State private var statusMessage: String?
    /// What Apply and Copy did. It stands beside those buttons, far below the probe.
    @State private var routeMessage: String?
    @State private var showingExportPreview = false
    @State private var draftPins: [EarMatchNotchPin] = []
    @State private var isEditingPinSlider = false

    private var pins: [EarMatchNotchPin] {
        draftPins
    }

    private var isPrivateAuditionBlocking: Bool {
        playback.hasPrivateAudition || playback.privateListen.isActive
    }

    private var isAuditioning: Bool {
        guard let ownedPreviewToken else { return false }
        return playback.activeEarMatchPreviewToken == ownedPreviewToken
    }

    private static let logMinFreq = log2(20.0)
    private static let logMaxFreq = log2(20_000.0)
    private static let quickFrequencies: [Double] = [60, 250, 1_000, 3_500, 6_500, 8_000, 12_000]

    public init(playback: MobilePlaybackController) {
        self.playback = playback
    }

    private var palette: WaveKReferencePalette { theme.instrument }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var frequencySliderBinding: Binding<Double> {
        Binding(
            get: { log2(max(20.0, min(20_000.0, config.frequencyHz))) },
            set: { logVal in
                config.frequencyHz = min(20_000.0, max(20.0, pow(2.0, logVal)))
            }
        )
    }

    private var exportedAPOText: String {
        let bands = pins.map { $0.asEQBand() }
        return EqualizerAPOCodec.export(
            name: "SonoKeep Ear-Match (\(playback.telemetry.outputRouteName))",
            preampDb: EqualizerDSP.safePreampDb(forBands: bands),
            bands: bands
        )
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                safetyBanner
                if isPrivateAuditionBlocking {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(palette.terracottaLow.color)
                        Text("Ear-Match probes and Route EQ apply are paused while a blind ABX or private audition is active.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(palette.terracottaLow.color.opacity(0.55), lineWidth: hairline)
                    )
                }
                probeGeneratorCard
                notchPinsCard
                exportAndApplyCard
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(palette.instrumentPaper.color.ignoresSafeArea())
        .foregroundStyle(palette.primaryInk.color)
        .navigationTitle("Ear-Match Bench")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            draftPins = playback.earMatchPins
        }
        .onDisappear {
            flushDraftPins()
            stopPreview()
        }
        .onChange(of: playback.earMatchPins) { _, next in
            if !isEditingPinSlider {
                draftPins = next
            }
        }
        .onChange(of: playback.hasPrivateAudition) { _, active in
            if active && ownedPreviewToken != nil {
                stopPreview()
            }
        }
        .onChange(of: config.mode) { _, _ in
            if ownedPreviewToken != nil {
                stopPreview()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, ownedPreviewToken != nil {
                stopPreview()
            }
        }
        .onChange(of: playback.activeEarMatchPreviewToken) { _, activeToken in
            if let owned = ownedPreviewToken, activeToken != owned {
                ownedPreviewToken = nil
                auditionTask?.cancel()
                auditionTask = nil
            }
        }
    }

    // MARK: - Safety Header

    private var safetyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "shield.lefthalf.filled")
                .foregroundStyle(palette.celadonHigh.color)
            Text("Never above −24 dBFS")
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .foregroundStyle(palette.celadonHigh.color)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            MobileInfoPopoverButton(
                title: String(localized: "Never above −24 dBFS"),
                message: String(localized: "Test tones never go above −24 dBFS and fade in and out within 25 ms. How loud they are at your ear depends on the volume, so start low."),
                tint: palette.celadonHigh.color
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(palette.celadonHigh.color.opacity(0.6), lineWidth: hairline)
        )
    }

    // MARK: - Probe Generator Controls

    private var probeGeneratorCard: some View {
        instrumentCard(
            title: String(localized: "PROBE GENERATOR"),
            trailing: formatFrequency(config.frequencyHz),
            infoTitle: String(localized: "Probe Generator"),
            infoMessage: String(localized: "Plays quiet test tones: a single tone, a narrow band of noise, a sound that should seem to come from the middle, and deep bass. They help you find tones your earphones make too loud, and whether one side is louder.")
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Put on headphones, choose a frequency and play the tone. Try a little higher and lower, and drop a pin where it sounds clearly louder or sharper. The pins can become a correction in the equalizer.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
                    .fixedSize(horizontal: false, vertical: true)

                // 4 Probe Modes
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(EarMatchMode.allCases, id: \.self) { mode in
                        let selected = config.mode == mode
                        Button {
                            if config.mode != mode {
                                stopPreview()
                                config.mode = mode
                            }
                            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                        } label: {
                            Text(modeTitle(mode))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selected ? palette.instrumentPaper.color : palette.primaryInk.color)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(Rectangle())
                                .background(
                                    selected ? palette.primaryInk.color : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 4)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(selected ? palette.primaryInk.color : palette.steelReference.color.opacity(0.55), lineWidth: hairline)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }

                // Logarithmic Frequency Slider (20 Hz – 20 kHz)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Center Frequency")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                        Spacer()
                        Text(formatFrequency(config.frequencyHz))
                            .font(.system(.subheadline, design: .monospaced, weight: .bold))
                            .monospacedDigit()
                    }
                    Slider(value: frequencySliderBinding, in: Self.logMinFreq...Self.logMaxFreq)
                        .tint(palette.terracottaLow.color)
                        .accessibilityLabel("Probe frequency")
                        .accessibilityValue(formatFrequency(config.frequencyHz))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Self.quickFrequencies, id: \.self) { freq in
                                Button {
                                    config.frequencyHz = freq
                                    MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                } label: {
                                    Text(formatFrequency(freq))
                                        .font(.system(.caption2, design: .monospaced, weight: .medium))
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4)
                                                .stroke(abs(config.frequencyHz - freq) < 5 ? palette.primaryInk.color : palette.steelReference.color.opacity(0.45), lineWidth: hairline)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // Output Level (-60 ... -24 dBFS)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Probe Level")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                        Spacer()
                        Text(shownNumber("%.1f dBFS", config.levelDBFS).replacingOccurrences(of: "-", with: "−"))
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .monospacedDigit()
                    }
                    Slider(
                        value: $config.levelDBFS,
                        in: EarMatchProbeConfig.minLevelDBFS...EarMatchProbeConfig.maxSafeLevelDBFS,
                        step: 1.0
                    )
                    .tint(palette.primaryInk.color)
                    .accessibilityLabel("Test tone level")
                    .accessibilityValue(shownNumber("%.1f dBFS", config.levelDBFS))
                }

                // Balance (-1 ... +1)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Channel Balance")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk.color)
                        Spacer()
                        Text(balanceLabel(config.balance))
                            .font(.system(.caption, design: .monospaced, weight: .semibold))
                            .monospacedDigit()
                    }
                    Slider(value: $config.balance, in: -1.0...1.0, step: 0.05)
                        .tint(palette.prussian.color)
                        .accessibilityLabel("Channel balance")
                        .accessibilityValue(balanceLabel(config.balance))
                }

                // Audition / Stop / Drop Pin Buttons
                HStack(spacing: 10) {
                    Button {
                        if isAuditioning {
                            stopPreview()
                        } else {
                            startPreview()
                        }
                    } label: {
                        Label(isAuditioning ? "Stop Probe" : "Audition Probe",
                              systemImage: isAuditioning ? "stop.fill" : "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.instrumentPaper.color)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                            .background(
                                isAuditioning
                                    ? palette.oxblood.color
                                    : (isPrivateAuditionBlocking ? palette.steelReference.color.opacity(0.45) : palette.primaryInk.color),
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isAuditioning && isPrivateAuditionBlocking)

                    Button {
                        dropPinAtCurrentFrequency()
                    } label: {
                        Label("Drop Pin", systemImage: "pin")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minWidth: 118, minHeight: 48)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.primaryInk.color, lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }
            }
        }
    }

    // MARK: - Dropped Resonance Pins

    private var notchPinsCard: some View {
        instrumentCard(
            title: String(localized: "NOTCH PINS"),
            trailing: countText(pins.count, "PIN", plural: "PINS"),
            infoTitle: String(localized: "Notch Pins"),
            infoMessage: String(localized: "Tap Drop Pin while sweeping a piercing ear-canal peak (often 6–8 kHz on IEMs) to capture an exact parametric cut and fine-tune gain and Q.")
        ) {
            if pins.isEmpty {
                Text("No pins yet — tap Drop Pin while auditioning.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk.color)
            } else {
                VStack(spacing: 12) {
                    ForEach(draftPins) { pin in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(formatFrequency(pin.frequencyHz))
                                    .font(.system(.subheadline, design: .monospaced, weight: .bold))
                                Text(shownNumber("%+.1f dB · Q %.1f", pin.gainDb, pin.q))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(palette.terracottaLow.color)
                                Spacer()
                                Button {
                                    config.frequencyHz = pin.frequencyHz
                                    startPreview()
                                } label: {
                                    Image(systemName: "play.circle")
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(isPrivateAuditionBlocking)
                                .accessibilityLabel("Audition \(formatFrequency(pin.frequencyHz))")

                                Button(role: .destructive) {
                                    draftPins.removeAll { $0.id == pin.id }
                                    playback.earMatchPins = draftPins
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(palette.oxblood.color)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Delete pin")
                            }

                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(String(localized: "Gain \(shownNumber("%+.1f", pin.gainDb)) dB"))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(palette.secondaryInk.color)
                                    Slider(
                                        value: binding(for: pin, \.gainDb),
                                        in: -12.0...6.0,
                                        step: 0.5,
                                        onEditingChanged: { editing in
                                            isEditingPinSlider = editing
                                            if !editing { flushDraftPins() }
                                        }
                                    )
                                    .tint(palette.primaryInk.color)
                                    .accessibilityLabel("Gain for \(formatFrequency(pin.frequencyHz)) pin")
                                    .accessibilityValue("\(shownNumber("%+.1f", pin.gainDb)) decibels")
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(shownNumber("Q %.1f", pin.q))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(palette.secondaryInk.color)
                                    Slider(
                                        value: binding(for: pin, \.q),
                                        in: 0.5...18.0,
                                        step: 0.5,
                                        onEditingChanged: { editing in
                                            isEditingPinSlider = editing
                                            if !editing { flushDraftPins() }
                                        }
                                    )
                                    .tint(palette.steelReference.color)
                                    .accessibilityLabel("Q factor for \(formatFrequency(pin.frequencyHz)) pin")
                                    .accessibilityValue(shownNumber("Q %.1f", pin.q))
                                }
                            }
                        }
                        .padding(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(palette.steelReference.color.opacity(0.35), lineWidth: hairline)
                        )
                    }
                }
            }
        }
    }

    /// Finds the pin by its identity each time. A slider that is still on its way out after Delete
    /// would otherwise read a place in the list that no longer exists.
    private func binding(
        for pin: EarMatchNotchPin, _ field: WritableKeyPath<EarMatchNotchPin, Double>
    ) -> Binding<Double> {
        Binding(
            get: { (draftPins.first { $0.id == pin.id } ?? pin)[keyPath: field] },
            set: { value in
                guard let index = draftPins.firstIndex(where: { $0.id == pin.id }) else { return }
                draftPins[index][keyPath: field] = value
            }
        )
    }

    // MARK: - EqualizerAPO Export & Direct EQ Apply

    private var isApplyDisabled: Bool { pins.isEmpty || isPrivateAuditionBlocking }

    private var exportAndApplyCard: some View {
        instrumentCard(
            title: String(localized: "ROUTE EQ & APO"),
            trailing: playback.telemetry.outputRouteName,
            infoTitle: String(localized: "Apply & Export EqualizerAPO"),
            infoMessage: String(localized: "Turns your pins into filters: either in the equalizer of the output you are using now, or as a .txt file that other equalizer apps such as EqualizerAPO can read.")
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    applyPinsToCurrentEQ()
                } label: {
                    Label("Apply to Route EQ", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isApplyDisabled ? palette.primaryInk.color : palette.instrumentPaper.color)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .contentShape(Rectangle())
                        .background(
                            isApplyDisabled ? palette.steelReference.color.opacity(0.2) : palette.celadonHigh.color,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isApplyDisabled)

                if let routeMessage {
                    Text(routeMessage)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk.color)
                }

                HStack(spacing: 10) {
                    ShareLink(
                        item: exportedAPOText,
                        subject: Text("SonoKeep Ear-Match EqualizerAPO Profile")
                    ) {
                        Label("Export .txt", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.primaryInk.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(pins.isEmpty)

                    Button {
                        UIPasteboard.general.string = exportedAPOText
                        routeMessage = String(localized: "Copied EqualizerAPO profile to clipboard.")
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    } label: {
                        Label("Copy APO Text", systemImage: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
                    }
                    .buttonStyle(.plain)
                    .disabled(pins.isEmpty)
                }

                if !pins.isEmpty {
                    DisclosureGroup("Preview EqualizerAPO .txt", isExpanded: $showingExportPreview) {
                        Text(exportedAPOText)
                            .font(.system(.caption2, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.3), lineWidth: hairline))
                    }
                    .font(.caption.weight(.medium))
                }
            }
        }
    }

    // MARK: - Actions & Formatting

    private func startPreview() {
        guard !isPrivateAuditionBlocking else {
            statusMessage = String(localized: "Finish blind ABX or private audition before running Ear-Match probes.")
            return
        }
        let token = UUID()
        ownedPreviewToken = token
        auditionTask?.cancel()
        statusMessage = nil
        // Claim ownership synchronously before async buffer rendering begins so switching probes
        // transitions directly T1 -> T2 without passing through `nil` and self-cancelling.
        playback.claimEarMatchPreviewToken(token)
        let activeConfig = config
        auditionTask = Task { @MainActor in
            await playback.privateListen.waitForRestoration()
            guard !Task.isCancelled, ownedPreviewToken == token else { return }
            guard !playback.hasPrivateAudition, !playback.privateListen.isActive else {
                ownedPreviewToken = nil
                playback.stopEarMatchPreview(token: token)
                statusMessage = String(localized: "Finish blind ABX or private audition before running Ear-Match probes.")
                return
            }
            do {
                try await playback.startEarMatchPreview(activeConfig, token: token)
            } catch is CancellationError {
                if ownedPreviewToken == token {
                    ownedPreviewToken = nil
                }
            } catch {
                if ownedPreviewToken == token {
                    ownedPreviewToken = nil
                    statusMessage = String(localized: "The test tone could not start: \(error.plainText)")
                }
            }
        }
    }

    private func stopPreview() {
        let token = ownedPreviewToken
        ownedPreviewToken = nil
        auditionTask?.cancel()
        auditionTask = nil
        if let token {
            playback.stopEarMatchPreview(token: token)
        }
    }

    private func flushDraftPins() {
        isEditingPinSlider = false
        if draftPins != playback.earMatchPins {
            playback.earMatchPins = draftPins
        }
    }

    private func dropPinAtCurrentFrequency() {
        let pin = EarMatchNotchPin(
            frequencyHz: config.frequencyHz,
            gainDb: -3.0,
            q: 5.0,
            note: modeTitle(config.mode)
        )
        draftPins.append(pin)
        draftPins.sort { $0.frequencyHz < $1.frequencyHz }
        playback.earMatchPins = draftPins
        statusMessage = String(localized: "Pinned \(formatFrequency(pin.frequencyHz)) at −3.0 dB (Q 5.0).")
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
    }

    private func applyPinsToCurrentEQ() {
        guard !isPrivateAuditionBlocking else {
            routeMessage = String(localized: "Route EQ cannot be changed while a blind ABX or private audition is active.")
            return
        }
        flushDraftPins()
        guard !pins.isEmpty else { return }
        var updated = playback.activeEQSettings
        updated.isEnabled = true
        let newBands = pins.map { $0.asEQBand() }
        // Replace existing pins with matching IDs, append fresh ones
        let newIDs = Set(newBands.map(\.id))
        updated.parametricBands.removeAll { newIDs.contains($0.id) }
        updated.parametricBands.append(contentsOf: newBands)
        // Neighbouring boosts add up, so the whole curve decides how much room is needed.
        let safe = EqualizerDSP.peakBoostAndRecommendedPreamp(for: updated).recommendedPreampDb
        updated.preampDb = min(updated.preampDb, safe)
        playback.updateEQSettings(
            updated,
            for: playback.telemetry.outputRouteKind,
            deviceName: playback.telemetry.outputRouteName
        )
        routeMessage = String(localized: "Applied \(countText(newBands.count, "Ear-Match band")) to \(playback.telemetry.outputRouteName).")
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
    }

    private func modeTitle(_ mode: EarMatchMode) -> String {
        switch mode {
        case .sweptSine: return String(localized: "Swept Sine")
        case .narrowbandNoise: return String(localized: "1/3-Oct Noise")
        case .phantomCenterBalance: return String(localized: "Phantom Balance")
        case .bassRollOff: return String(localized: "Bass Roll-Off")
        }
    }

    private func formatFrequency(_ hz: Double) -> String {
        if hz >= 1_000.0 {
            return shownNumber("%.2f kHz", hz / 1_000.0)
        }
        return String(format: "%.0f Hz", hz.rounded())
    }

    private func balanceLabel(_ value: Double) -> String {
        if abs(value) < 0.03 { return String(localized: "Center (0)") }
        let pct = Int(clamped: (abs(value) * 100.0).rounded())
        return value < 0 ? "L \(pct)%" : "R \(pct)%"
    }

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
}

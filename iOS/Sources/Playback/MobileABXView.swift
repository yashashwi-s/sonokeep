import SonoKeepAudio
import SonoKeepCore
import SwiftUI

/// Native iPhone & iPadOS Double-Blind ABX Comparator powered by `ABXComparatorEngine` and
/// `MobileAudioEngine` private audition (`privateAudition: true`, `auditionGainTrimDb`).
public struct MobileABXView: View {
    @ObservedObject private var store: MobileLibraryStore
    private let explicitPlayback: MobilePlaybackController?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.mobileStudio) private var studio
    @Environment(\.dismiss) private var dismiss

    @State private var trackA: Track?
    @State private var trackB: Track?
    @State private var loudnessMatchOverrideDb: Double?
    @State private var alignmentOffsetSeconds: Double
    @State private var alignmentDriftPPM: Double

    @State private var trialCount: Int = 12
    @State private var loudnessMatchEnabled: Bool = true
    @State private var loopStartSeconds: Double = 0.0

    @State private var engine = ABXComparatorEngine()
    @State private var phase: ABXComparatorEngine.Phase = .idle
    @State private var currentTrialIndex: Int = 0
    @State private var activeSlot: ABXAuditionSlot? = nil
    @State private var isAuditioning: Bool = false
    @State private var auditionTask: Task<Void, Never>?
    @State private var auditionToken: UUID? = nil
    @State private var errorMessage: String?

    private enum TrackPickSlot: String, Identifiable {
        case a = "A"
        case b = "B"
        var id: String { rawValue }
    }

    @State private var pickingSlot: TrackPickSlot? = nil

    public init(
        trackA: Track? = nil,
        trackB: Track? = nil,
        loudnessMatchOverrideDb: Double? = nil,
        alignmentOffsetSeconds: Double = 0.0,
        alignmentDriftPPM: Double = 0.0,
        store: MobileLibraryStore,
        playback: MobilePlaybackController? = nil
    ) {
        self.store = store
        self.explicitPlayback = playback
        self._trackA = State(initialValue: trackA)
        self._trackB = State(initialValue: trackB)
        self._loudnessMatchOverrideDb = State(initialValue: loudnessMatchOverrideDb)
        self._alignmentOffsetSeconds = State(initialValue: alignmentOffsetSeconds)
        self._alignmentDriftPPM = State(initialValue: alignmentDriftPPM)
    }

    private var playback: MobilePlaybackController? {
        explicitPlayback ?? studio.playback
    }

    private var palette: WaveKReferencePalette {
        WaveKReferencePalette.resolved(isDark: colorScheme == .dark)
    }

    private var hairline: CGFloat {
        max(0.5, 1.0 / max(1.0, displayScale))
    }

    private var currentConfig: ABXSessionConfig? {
        guard let a = trackA, let b = trackB else { return nil }
        return ABXSessionConfig(
            trackA: a,
            trackB: b,
            trialCount: trialCount,
            loudnessMatchEnabled: loudnessMatchEnabled,
            loopStartSeconds: loopStartSeconds,
            loopEndSeconds: nil,
            loudnessMatchOverrideDb: loudnessMatchOverrideDb,
            alignmentOffsetSeconds: alignmentOffsetSeconds,
            alignmentDriftPPM: alignmentDriftPPM
        )
    }

    private var isDSDBlocked: Bool {
        (trackA?.format.isDSD ?? false) || (trackB?.format.isDSD ?? false)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch phase {
                    case .idle:
                        setupView
                    case .running:
                        runningView
                    case .completed:
                        completedView
                    }
                }
                .padding(16)
            }
            .background(palette.instrumentPaper.color.ignoresSafeArea())
            .foregroundStyle(palette.primaryInk.color)
            .navigationTitle("Blind ABX Test")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        teardownAuditionSession()
                        dismiss()
                    }
                    .frame(minHeight: 44)
                }
            }
            .sheet(item: $pickingSlot) { source in
                trackPickerSheet(for: source)
            }
            .onDisappear {
                teardownAuditionSession()
            }
        }
    }

    // MARK: - Setup Phase

    private var setupView: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Double-Blind ABX Comparator")
                .font(.system(.title2, design: .serif, weight: .semibold))
            Text("Audition A, B, and hidden X (plus complementary Y) with private playback. Trial identities remain strictly sealed until the session finishes.")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryInk.color)

            VStack(spacing: 10) {
                trackSelectorRow(slot: .a, track: trackA)
                trackSelectorRow(slot: .b, track: trackB)
            }

            if isDSDBlocked {
                warningCallout("DSD files cannot be decoded on iPhone and iPad yet. Pick PCM or lossless files to run a blind test here.")
            }

            if let warning = currentConfig?.missingLoudnessMatchWarning {
                warningCallout(warning)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Trials")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Picker("Trials", selection: $trialCount) {
                        Text("8").tag(8)
                        Text("12").tag(12)
                        Text("16").tag(16)
                        Text("20").tag(20)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                }

                Toggle("Loudness Matching", isOn: $loudnessMatchEnabled)
                    .frame(minHeight: 44)

                if let override = loudnessMatchOverrideDb {
                    Text(String(format: "Using measured master fingerprint trim for B: %+.2f dB", override))
                        .font(.system(.caption, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(palette.celadonHigh.color)
                }

                if abs(alignmentOffsetSeconds) > 1e-4 || abs(alignmentDriftPPM) > 1e-2 {
                    Text(String(format: "Time alignment active: offset %+.3f s · drift %+.0f ppm", alignmentOffsetSeconds, alignmentDriftPPM))
                        .font(.system(.caption, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk.color)
                }

                if let dur = trackA?.effectiveDurationSeconds, dur > 2 {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Audition Start Position")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk.color)
                            Spacer()
                            Text(HeardInFullIndexEntry.formatDuration(loopStartSeconds))
                                .font(.system(.caption, design: .monospaced))
                                .monospacedDigit()
                        }
                        Slider(value: $loopStartSeconds, in: 0...max(1, dur - 1))
                            .tint(palette.terracottaLow.color)
                    }
                }
            }
            .padding(12)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline))

            if let errorMessage {
                warningCallout(errorMessage)
            }

            Button {
                startSession()
            } label: {
                Text("Start Blind Session")
                    .font(.headline)
                    .foregroundStyle(palette.instrumentPaper.color)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(
                        (currentConfig == nil || isDSDBlocked) ? palette.steelReference.color.opacity(0.4) : palette.primaryInk.color,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
            }
            .buttonStyle(.plain)
            .disabled(currentConfig == nil || isDSDBlocked)
        }
    }

    private func trackSelectorRow(slot: TrackPickSlot, track: Track?) -> some View {
        Button {
            pickingSlot = slot
        } label: {
            HStack(spacing: 12) {
                Text(slot.rawValue)
                    .font(.system(.headline, design: .monospaced, weight: .bold))
                    .foregroundStyle(palette.instrumentPaper.color)
                    .frame(width: 32, height: 32)
                    .background(slot == .a ? palette.primaryInk.color : palette.oxblood.color, in: RoundedRectangle(cornerRadius: 4))

                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.displayTitle ?? "Choose Song \(slot.rawValue)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let track {
                        Text("\(track.album) · \(track.format.displayName) \(track.bitDepth)/\(Int((Double(track.sampleRate) / 1000.0).rounded()))")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(palette.secondaryInk.color)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryInk.color)
            }
            .padding(12)
            .frame(minHeight: 56)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.45), lineWidth: hairline))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Running Phase (Strictly Blind)

    private var runningView: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("TRIAL \(min(engine.totalTrials, currentTrialIndex + 1)) OF \(engine.totalTrials)")
                    .font(.system(.caption, design: .monospaced, weight: .bold))
                    .monospacedDigit()
                    .tracking(0.8)
                Spacer()
                Text(engine.config?.loudnessMatchEnabled == true
                     ? String(format: "B trim %+.2f dB", engine.loudnessMatchGainDbForB)
                     : "Loudness match OFF")
                    .font(.system(.caption2, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(palette.secondaryInk.color)
            }

            ProgressView(value: Double(currentTrialIndex), total: Double(max(1, engine.totalTrials)))
                .tint(palette.primaryInk.color)

            if let warning = engine.config?.missingLoudnessMatchWarning {
                warningCallout(warning)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("AUDITION")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(ABXAuditionSlot.allCases) { slot in
                        let selected = isAuditioning && activeSlot == slot
                        Button {
                            audition(slot: slot)
                        } label: {
                            VStack(spacing: 4) {
                                Text(slot.rawValue)
                                    .font(.system(.title2, design: .monospaced, weight: .bold))
                                Text(slotCaption(slot))
                                    .font(.caption2)
                                    .foregroundStyle(selected ? palette.instrumentPaper.color.opacity(0.85) : palette.secondaryInk.color)
                            }
                            .frame(maxWidth: .infinity, minHeight: 68)
                            .foregroundStyle(selected ? palette.instrumentPaper.color : palette.primaryInk.color)
                            .background(
                                selected ? palette.primaryInk.color : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(selected ? palette.primaryInk.color : palette.steelReference.color.opacity(0.6), lineWidth: selected ? 1.5 : hairline)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play \(slot.rawValue), \(slotCaption(slot))")
                    }
                }

                Button {
                    stopAudition()
                } label: {
                    Label("Stop Playback", systemImage: "stop.fill")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
                }
                .buttonStyle(.plain)
                .disabled(!isAuditioning)
            }

            Rectangle()
                .fill(palette.steelReference.color.opacity(0.35))
                .frame(height: hairline)

            VStack(alignment: .leading, spacing: 10) {
                Text("YOUR DECISION")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)

                HStack(spacing: 12) {
                    Button {
                        submitGuess(.a)
                    } label: {
                        Text("X is A")
                            .font(.headline)
                            .foregroundStyle(palette.instrumentPaper.color)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(palette.primaryInk.color, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)

                    Button {
                        submitGuess(.b)
                    } label: {
                        Text("X is B")
                            .font(.headline)
                            .foregroundStyle(palette.instrumentPaper.color)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(palette.oxblood.color, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }

            if engine.answeredTrialCount > 0 {
                Button("Finish Early & Reveal (\(engine.answeredTrialCount) answered)") {
                    stopAudition()
                    engine.finishEarly()
                    phase = engine.phase
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(palette.secondaryInk.color)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }

    // MARK: - Completed Reveal Phase

    private var completedView: some View {
        let stats = engine.revealedStatistics
        let trials = engine.revealedTrials ?? []
        let report = engine.generateVerificationReport()

        return VStack(alignment: .leading, spacing: 16) {
            if let stats {
                VStack(alignment: .leading, spacing: 8) {
                    Text("RESULTS REVEALED")
                        .font(.system(.caption2, design: .monospaced, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(palette.secondaryInk.color)

                    Text("\(stats.correctGuesses) / \(stats.completedTrials) correct (\(String(format: "%.1f%%", stats.accuracyPercent)))")
                        .font(.system(.title2, design: .serif, weight: .semibold))
                        .monospacedDigit()

                    Text(String(format: "One-tailed binomial p = %.4f", stats.pValue))
                        .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(stats.pValue < 0.05 ? palette.celadonHigh.color : palette.secondaryInk.color)

                    Text(stats.verdict)
                        .font(.subheadline)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.steelReference.color.opacity(0.5), lineWidth: hairline))
            }

            if let report {
                ShareLink(item: report, subject: Text("SonoKeep ABX Verification Report")) {
                    Label("Share Verification Report (SHA-256)", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.primaryInk.color, lineWidth: hairline))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("TRIAL LOG")
                    .font(.system(.caption2, design: .monospaced, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(palette.secondaryInk.color)

                ForEach(trials) { trial in
                    HStack {
                        Text(String(format: "#%02d", trial.index + 1))
                            .frame(width: 34, alignment: .leading)
                        Text("X = \(trial.hiddenX.rawValue)")
                            .frame(width: 56, alignment: .leading)
                        Text("Guess = \(trial.guess?.rawValue ?? "—")")
                        Spacer()
                        Text(trial.isCorrect == true ? "✓" : "✕")
                            .foregroundStyle(trial.isCorrect == true ? palette.celadonHigh.color : palette.oxblood.color)
                    }
                    .font(.system(.caption, design: .monospaced))
                    .monospacedDigit()
                    .padding(.vertical, 4)

                    Rectangle()
                        .fill(palette.steelReference.color.opacity(0.25))
                        .frame(height: hairline)
                }
            }

            Button {
                engine.reset()
                phase = .idle
                currentTrialIndex = 0
                activeSlot = nil
            } label: {
                Text("New Blind Test")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(palette.steelReference.color.opacity(0.6), lineWidth: hairline))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Helpers

    private func warningCallout(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(palette.terracottaLow.color)
            Text(message)
                .font(.caption)
                .foregroundStyle(palette.primaryInk.color)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(palette.terracottaLow.color.opacity(0.65), lineWidth: hairline))
    }

    private func slotCaption(_ slot: ABXAuditionSlot) -> String {
        switch slot {
        case .a: return "Reference A"
        case .b: return "Reference B"
        case .x: return "Hidden Sample"
        case .y: return "Opposite of X"
        }
    }

    private func trackPickerSheet(for source: TrackPickSlot) -> some View {
        NavigationStack {
            List(store.tracks.prefix(250), id: \.id) { track in
                Button {
                    if source == .a {
                        trackA = track
                    } else {
                        trackB = track
                    }
                    loudnessMatchOverrideDb = nil
                    alignmentOffsetSeconds = 0
                    alignmentDriftPPM = 0
                    pickingSlot = nil
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(.body)
                        Text("\(track.artistDisplay) · \(track.album)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44, alignment: .leading)
                }
            }
            .navigationTitle("Choose Song \(source.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { pickingSlot = nil }
                }
            }
        }
    }

    private func startSession() {
        guard let config = currentConfig else { return }
        errorMessage = nil
        engine.startSession(config: config)
        phase = engine.phase
        currentTrialIndex = engine.currentTrialIndex
        activeSlot = nil
        MobileHaptics.selectionConfirmed()
    }

    private func audition(slot: ABXAuditionSlot) {
        guard let playback,
              let config = engine.config,
              let targetTrack = engine.trackForAuditionSlot(slot) else {
            errorMessage = "Audio playback engine is unavailable."
            return
        }

        if auditionToken == nil {
            auditionToken = playback.beginPrivateAudition()
        }

        let audioEngine = playback.engine
        auditionTask?.cancel()
        activeSlot = slot
        isAuditioning = true
        MobileHaptics.selectionConfirmed()

        let startSeconds = engine.alignedStartPosition(for: slot, fromPositionA: config.loopStartSeconds)
        let isTrackB = (targetTrack.id == config.trackB.id) && (config.trackA.id != config.trackB.id)
        let gainTrimDb = isTrackB ? engine.loudnessMatchGainDbForB : 0.0

        auditionTask = Task { @MainActor in
            do {
                try await audioEngine.play(
                    track: targetTrack,
                    nextTrack: nil,
                    startAtSeconds: startSeconds,
                    startPaused: false,
                    privateAudition: true,
                    auditionGainTrimDb: gainTrimDb
                )
            } catch {
                self.isAuditioning = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func submitGuess(_ guess: ABXSource) {
        stopAudition()
        engine.submitGuess(guess)
        currentTrialIndex = engine.currentTrialIndex
        phase = engine.phase
        activeSlot = nil
        MobileHaptics.selectionConfirmed()
    }

    private func stopAudition() {
        auditionTask?.cancel()
        auditionTask = nil
        if isAuditioning {
            playback?.stopPrivateAuditionAudio()
        }
        isAuditioning = false
        activeSlot = nil
    }

    private func teardownAuditionSession() {
        stopAudition()
        if let token = auditionToken {
            auditionToken = nil
            playback?.scheduleEndPrivateAudition(token: token)
        }
    }
}

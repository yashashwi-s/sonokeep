import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepAudio
import SonoKeepCore

/// foobar2000-grade Double-Blind ABX Comparator UI embedded in the Audio Console.
/// Supports synchronized A/B/X/Y auditioning, ReplayGain loudness matching, blind trial lock,
/// exact one-tailed binomial p-value reporting, and verifiable SHA-256 report export.
public struct ABXComparatorView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var trackAID: UUID? = nil
    @State private var trackBID: UUID? = nil
    @State private var showPickerA: Bool = false
    @State private var showPickerB: Bool = false
    @State private var searchQueryA: String = ""
    @State private var searchQueryB: String = ""
    @State private var trialCount: Int = 16
    @State private var loudnessMatchEnabled: Bool = true
    @State private var loudnessMatchOverrideDb: Double? = nil
    @State private var alignmentOffsetSeconds: Double = 0.0
    @State private var alignmentDriftPPM: Double = 0.0
    @State private var engine = ABXComparatorEngine()
    @State private var tick: Int = 0
    @State private var auditionTask: Task<Void, Never>? = nil
    @State private var activeAuditionSlot: ABXAuditionSlot? = nil
    @State private var lastAuditionedTrackID: UUID? = nil
    @State private var hasHeardUnknown: Bool = false
    @State private var isExportingReport: Bool = false

    private var draftSessionConfig: ABXSessionConfig? {
        guard let a = trackA, let b = trackB else { return nil }
        return ABXSessionConfig(
            trackA: a,
            trackB: b,
            trialCount: trialCount,
            loudnessMatchEnabled: loudnessMatchEnabled,
            loudnessMatchOverrideDb: loudnessMatchOverrideDb,
            alignmentOffsetSeconds: alignmentOffsetSeconds,
            alignmentDriftPPM: alignmentDriftPPM
        )
    }

    private var hasNonZeroAlignment: Bool {
        abs(alignmentOffsetSeconds) > 1e-5 || abs(alignmentDriftPPM) > 1e-2
    }

    public init() {}

    private var trackA: Track? {
        guard let id = trackAID else { return nil }
        return appState.tracksByID[id]
    }

    private var trackB: Track? {
        guard let id = trackBID else { return nil }
        return appState.tracksByID[id]
    }

    public var body: some View {
        let _ = tick
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 6) {
                Label("ABX Comparator", systemImage: "ear.and.waveform")
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                InfoPopoverButton(
                    title: String(localized: "ABX Comparator"),
                    message: String(localized: "Find out whether you can really hear a difference between two versions. X is secretly A or B, and you guess which. At the end you see your score and how likely it was to be luck.")
                )
            }

            switch engine.phase {
            case .idle:
                setupCard
            case .running:
                activeTrialCard
            case .completed:
                completedReportCard
            }
        }
        .onAppear {
            if !applyPendingEditionCompareConfigIfPresent() {
                if trackAID == nil {
                    trackAID = appState.selectedTracks.first?.id ?? appState.currentTrack?.id ?? appState.allTracks.first?.id
                }
                if trackBID == nil {
                    let selected = appState.selectedTracks
                    if selected.count >= 2 {
                        trackBID = selected[1].id
                    } else {
                        trackBID = appState.allTracks.first(where: { $0.id != trackAID })?.id
                    }
                }
            }
        }
        .onChange(of: appState.pendingABXSessionConfig) { _, _ in
            _ = applyPendingEditionCompareConfigIfPresent()
        }
        .onChange(of: appState.activeLibraryGeneration) { _, _ in
            auditionTask?.cancel()
            auditionTask = nil
            activeAuditionSlot = nil
            lastAuditionedTrackID = nil
            if appState.isABXBlindSessionActive {
                appState.endABXBlindSession()
            }
            engine.reset()
            trackAID = nil
            trackBID = nil
            resetComparisonOverrides()
            tick &+= 1
        }
        .onDisappear {
            auditionTask?.cancel()
            auditionTask = nil
            activeAuditionSlot = nil
            lastAuditionedTrackID = nil
            if appState.isABXBlindSessionActive {
                appState.endABXBlindSession()
            }
        }
    }

    // MARK: - Setup Phase

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reference A")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                    Button {
                        showPickerA = true
                    } label: {
                        HStack {
                            Text(trackA.map(trackOptionLabel) ?? String(localized: "Select Track A…"))
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(trackA == nil ? palette.tertiaryInk : palette.ink)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose Reference Track A")
                    .accessibilityValue(trackA.map(trackOptionLabel) ?? String(localized: "None selected"))
                    .popover(isPresented: $showPickerA, arrowEdge: .bottom) {
                        ABXSearchableTrackPickerPopover(
                            title: String(localized: "Choose Reference A"),
                            query: $searchQueryA,
                            selectedID: $trackAID,
                            isPresented: $showPickerA,
                            onTrackChanged: resetComparisonOverrides
                        )
                        .environmentObject(appState)
                        .environment(\.skPalette, palette)
                        .environment(\.skTextSize, textSize)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Reference B")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                    Button {
                        showPickerB = true
                    } label: {
                        HStack {
                            Text(trackB.map(trackOptionLabel) ?? String(localized: "Select Track B…"))
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(trackB == nil ? palette.tertiaryInk : palette.ink)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose Reference Track B")
                    .accessibilityValue(trackB.map(trackOptionLabel) ?? String(localized: "None selected"))
                    .popover(isPresented: $showPickerB, arrowEdge: .bottom) {
                        ABXSearchableTrackPickerPopover(
                            title: String(localized: "Choose Reference B"),
                            query: $searchQueryB,
                            selectedID: $trackBID,
                            isPresented: $showPickerB,
                            onTrackChanged: resetComparisonOverrides
                        )
                        .environmentObject(appState)
                        .environment(\.skPalette, palette)
                        .environment(\.skTextSize, textSize)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            RowOrStack(spacing: 18, lineSpacing: 12) {
                HStack(spacing: 18) {
                    HStack(spacing: 8) {
                        Text("Trials")
                            .font(SKTokens.captionFont(textSize))
                        Picker("Trials", selection: $trialCount) {
                            Text("8").tag(8)
                            Text("12").tag(12)
                            Text("16 (Standard)").tag(16)
                            Text("20").tag(20)
                        }
                        .labelsHidden()
                        .frame(width: 120, alignment: .leading)
                        .controlSize(.small)
                    }

                    Toggle("Loudness match (Fingerprint / ReplayGain)", isOn: $loudnessMatchEnabled)
                        .font(SKTokens.captionFont(textSize))
                }

                Button("Start Blind ABX Session") {
                    guard let a = trackA, let b = trackB else { return }
                    appState.startABXBlindSession()
                    hasHeardUnknown = false
                    engine.startSession(config: ABXSessionConfig(
                        trackA: a,
                        trackB: b,
                        trialCount: trialCount,
                        loudnessMatchEnabled: loudnessMatchEnabled,
                        loudnessMatchOverrideDb: loudnessMatchOverrideDb,
                        alignmentOffsetSeconds: alignmentOffsetSeconds,
                        alignmentDriftPPM: alignmentDriftPPM
                    ))
                    tick &+= 1
                }
                .prominentButton()
                .disabled(trackA == nil || trackB == nil || trackA?.id == trackB?.id)
            }

            if loudnessMatchOverrideDb != nil || hasNonZeroAlignment {
                HStack(spacing: 12) {
                    if let overrideDb = loudnessMatchOverrideDb {
                        Label(
                            "Measured loudness match: \(LevelMatch(gainForB: overrideDb).label)",
                            systemImage: "checkmark.seal"
                        )
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.accentText)
                    }
                    if hasNonZeroAlignment {
                        Text(String(localized: "Time Alignment: \(shownNumber("%+.3f", alignmentOffsetSeconds)) s · drift \(String(format: "%+.0f", alignmentDriftPPM)) ppm"))
                            .font(SKTokens.monoCaption(textSize))
                            .monospacedDigit()
                            .foregroundStyle(palette.secondaryInk)
                    }
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.75)
                )
            }

            if let warning = draftSessionConfig?.missingLoudnessMatchWarning {
                loudnessWarningBanner(warning)
            }
            if let config = draftSessionConfig, let warning = Self.formatSwitchWarning(config) {
                loudnessWarningBanner(warning)
            }
        }
        .padding(14)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    // MARK: - Running Blind Session

    private var activeTrialCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Trial \(engine.currentTrialIndex + 1) of \(engine.totalTrials)")
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                Spacer()
                if loudnessMatchEnabled {
                    let sourceTag = engine.config?.loudnessMatchOverrideDb != nil ? String(localized: "measured") : "ReplayGain"
                    Text("Loudness match (\(sourceTag)): \(engine.levelMatch.label)")
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
                if let cfg = engine.config, (abs(cfg.alignmentOffsetSeconds) > 1e-5 || abs(cfg.alignmentDriftPPM) > 1e-2) {
                    Text(String(localized: "Align \(shownNumber("%+.3f", cfg.alignmentOffsetSeconds)) s · \(String(format: "%+.0f", cfg.alignmentDriftPPM)) ppm"))
                        .font(SKTokens.monoCaption(textSize))
                        .monospacedDigit()
                        .foregroundStyle(palette.tertiaryInk)
                }
                Button("Finish Early") {
                    auditionTask?.cancel()
                    auditionTask = nil
                    activeAuditionSlot = nil
                    lastAuditionedTrackID = nil
                    appState.playbackEngine.stop()
                    engine.finishEarly()
                    appState.endABXBlindSession()
                    tick &+= 1
                }
                .controlSize(.small)
                .disabled(engine.answeredTrialCount == 0)
            }

            ProgressView(value: Double(engine.currentTrialIndex), total: Double(max(1, engine.totalTrials)))
                .tint(palette.accent)

            if let warning = engine.config?.missingLoudnessMatchWarning {
                loudnessWarningBanner(warning)
            }

            Text("Audition A, B, X (hidden), and Y (opposite of X) at the same timestamp, then identify X:")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            HStack(spacing: 10) {
                ForEach(ABXAuditionSlot.allCases) { slot in
                    let isSelected = activeAuditionSlot == slot
                    Button {
                        audition(slot)
                    } label: {
                        VStack(spacing: 2) {
                            Text("Play \(slot.rawValue)")
                                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                            Text(slotSubtitle(slot))
                                .font(SKTokens.captionFont(textSize))
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : palette.secondaryInk)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isSelected ? (palette.buttonTint ?? palette.accent) : palette.surface)
                    .foregroundStyle(isSelected ? Color.white : palette.ink)
                }
            }

            Divider()

            HStack(spacing: 10) {
                Text("Decision:")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)

                Button("X is A") {
                    submitABXGuess(.a)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(!hasHeardUnknown)
                .help(hasHeardUnknown ? "" : "Play X or Y first.")
                .accessibilityLabel("Submit guess: X is Reference A")

                Button("X is B") {
                    submitABXGuess(.b)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(!hasHeardUnknown)
                .help(hasHeardUnknown ? "" : "Play X or Y first.")
                .accessibilityLabel("Submit guess: X is Reference B")

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                        .accessibilityHidden(true)
                    Text("Identities locked")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                }
                .help("Trial identities stay strictly locked until session completion.")
            }
        }
        .padding(16)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    // MARK: - Completed Report

    private var completedReportCard: some View {
        let stats = engine.revealedStatistics
        let revealed = engine.revealedTrials ?? []
        return VStack(alignment: .leading, spacing: 14) {
            RowOrStack(spacing: 12, lineSpacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if let stats {
                        Text("Score: \(stats.correctGuesses) / \(stats.completedTrials) (\(shownNumber("%.1f%%", stats.accuracyPercent)))")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(palette.ink)
                        Text("One-tailed binomial p = \(shownNumber("%.5f", stats.pValue)) · \(stats.verdict)")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(stats.pValue < 0.05 ? palette.accent : palette.secondaryInk)
                            .help("p is the chance of scoring this well by guessing. Below 0.05 usually means you heard a real difference.")
                    }
                }
                HStack(spacing: 8) {
                    Button(isExportingReport ? "Exporting…" : "Export Verifiable Log…") {
                        exportReport()
                    }
                    .controlSize(.small)
                    .disabled(isExportingReport)
                    Button("New ABX Session") {
                        auditionTask?.cancel()
                        auditionTask = nil
                        activeAuditionSlot = nil
                        lastAuditionedTrackID = nil
                        appState.endABXBlindSession()
                        engine.reset()
                        tick &+= 1
                    }
                    .prominentButton()
                    .controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(revealed) { trial in
                    HStack(spacing: 12) {
                        Text(String(localized: "Trial \(String(format: "%02d", trial.index + 1))"))
                            .font(SKTokens.monoCaption(textSize))
                            .fixedSize()
                            .frame(minWidth: 68, alignment: .leading)
                        Text("Hidden X = \(trial.hiddenX.rawValue)")
                            .font(SKTokens.monoCaption(textSize))
                            .fixedSize()
                            .frame(minWidth: 96, alignment: .leading)
                        Text("Guess = \(trial.guess?.rawValue ?? "-")")
                            .font(SKTokens.monoCaption(textSize))
                            .fixedSize()
                            .frame(minWidth: 84, alignment: .leading)
                        Spacer()
                        Image(systemName: trial.isCorrect == true ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(trial.isCorrect == true ? Color.green : Color.red)
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(10)
            .background(palette.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(16)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private func resetComparisonOverrides() {
        loudnessMatchOverrideDb = nil
        alignmentOffsetSeconds = 0.0
        alignmentDriftPPM = 0.0
    }

    private func submitABXGuess(_ guess: ABXSource) {
        auditionTask?.cancel()
        auditionTask = nil
        activeAuditionSlot = nil
        lastAuditionedTrackID = nil
        appState.playbackEngine.stop()
        engine.submitGuess(guess)
        hasHeardUnknown = false
        if engine.phase == .completed {
            appState.endABXBlindSession()
        }
        tick &+= 1
    }

    private func audition(_ slot: ABXAuditionSlot) {
        guard let config = engine.config else { return }
        // Only inherit live position when an audition track from THIS session was actually playing,
        // and use `lastAuditionedTrackID` so Trial N+1 never evaluates the previous slot against the new trial's hidden X.
        let prevPosA: Double
        if let prevTrackID = lastAuditionedTrackID {
            // `playbackProgress` is frozen during a blind test.
            let rawCurrent = max(0.0, appState.playbackEngine.currentTimeSeconds)
            if prevTrackID == config.trackB.id {
                let scale = 1.0 + config.alignmentDriftPPM * 1e-6
                prevPosA = scale > 0 ? max(0.0, (rawCurrent - config.alignmentOffsetSeconds) / scale) : max(0.0, rawCurrent - config.alignmentOffsetSeconds)
            } else {
                prevPosA = rawCurrent
            }
        } else {
            prevPosA = 0.0
        }

        guard let target = engine.trackForAuditionSlot(slot) else { return }
        activeAuditionSlot = slot
        lastAuditionedTrackID = target.id
        if slot == .x || slot == .y { hasHeardUnknown = true }
        let basePosA = Self.sharedStartInA(requested: prevPosA, config: config)
        let alignedStart = engine.alignedStartPosition(for: slot, fromPositionA: basePosA)
        let clampedStart = target.effectiveDurationSeconds > 1.0
            ? min(max(0.0, alignedStart), max(0.0, target.effectiveDurationSeconds - 0.5))
            : max(0.0, alignedStart)
        let gainTrimDb = target.id == config.trackB.id ? engine.levelMatch.trimBDb : engine.levelMatch.trimADb
        tick &+= 1
        auditionTask?.cancel()
        auditionTask = Task {
            guard !Task.isCancelled else { return }
            await appState.auditionABXTrack(target, startAt: clampedStart, gainTrimDb: gainTrimDb)
        }
    }

    /// Where A starts so that A and B both have audio there. A, B, X and Y all use this point,
    /// so a late or misaligned start can't give X away.
    nonisolated static func sharedStartInA(requested: Double, config: ABXSessionConfig) -> Double {
        let offset = config.alignmentOffsetSeconds
        let scale = max(0.5, 1.0 + config.alignmentDriftPPM * 1e-6)
        let first = max(0.0, -offset / scale)
        let endA = config.trackA.effectiveDurationSeconds
        let endB = config.trackB.effectiveDurationSeconds
        let last = min(
            endA > 0 ? endA : .infinity,
            endB > 0 ? (endB - offset) / scale : .infinity
        ) - 2.0
        guard requested > 0.25, requested < last else { return first }
        return max(first, requested)
    }

    /// Nothing in software can hide a DAC changing sample rate, so say so before the test.
    nonisolated static func formatSwitchWarning(_ config: ABXSessionConfig) -> String? {
        let a = config.trackA
        let b = config.trackB
        guard a.sampleRate != b.sampleRate || a.format.isDSD != b.format.isDSD else { return nil }
        return String(localized: "These files use different sample rates. Some DACs click or pause when the rate changes, which can give the answer away.")
    }

    private func applyPendingEditionCompareConfigIfPresent() -> Bool {
        guard let pending = appState.pendingABXSessionConfig else { return false }
        appState.pendingABXSessionConfig = nil
        auditionTask?.cancel()
        auditionTask = nil
        if engine.phase != .idle {
            appState.endABXBlindSession()
            engine.reset()
        }
        trackAID = pending.trackA.id
        trackBID = pending.trackB.id
        trialCount = pending.trialCount
        loudnessMatchEnabled = pending.loudnessMatchEnabled
        loudnessMatchOverrideDb = pending.loudnessMatchOverrideDb
        alignmentOffsetSeconds = pending.alignmentOffsetSeconds
        alignmentDriftPPM = pending.alignmentDriftPPM
        tick &+= 1
        return true
    }

    private func loudnessWarningBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(palette.cautionTextColor)
                .accessibilityHidden(true)
            Text(message)
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.cautionTextColor)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SKTokens.cautionColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(SKTokens.cautionColor.opacity(0.45), lineWidth: 0.75)
        )
    }

    private func slotSubtitle(_ slot: ABXAuditionSlot) -> String {
        switch slot {
        case .a: return String(localized: "Reference A")
        case .b: return String(localized: "Reference B")
        case .x: return String(localized: "Unknown X")
        case .y: return String(localized: "Opposite of X")
        }
    }

    private func trackOptionLabel(_ track: Track) -> String {
        "\(track.displayTitle) — \(track.formatBadge)"
    }

    private func exportReport() {
        guard !isExportingReport else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Verifiable ABX Comparator Log")
        panel.nameFieldStringValue = "SonoKeep-ABX-Report.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isExportingReport = true
        let engineRef = engine
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                engineRef.generateVerificationReport()
            }.value
            await MainActor.run {
                isExportingReport = false
                guard let report else { return }
                do {
                    try Data(report.utf8).write(to: url, options: .atomic)
                    appState.showToast(String(localized: "ABX Report Exported"), detail: url.lastPathComponent)
                } catch {
                    appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
                }
            }
        }
    }
}

private struct ABXSearchableTrackPickerPopover: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    let title: String
    @Binding var query: String
    @Binding var selectedID: UUID?
    @Binding var isPresented: Bool
    let onTrackChanged: () -> Void

    @State private var matches: [Track] = []
    @State private var hasLoaded: Bool = false

    var body: some View {
        let taskKey = "\(query)|\(appState.libraryDataRevision)"
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(SKTokens.bodyFont(textSize, weight: .semibold))
                .foregroundStyle(palette.ink)
            TextField("Search all \(appState.allTracks.count) tracks by title, artist, album, or format…", text: $query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .accessibilityLabel("\(title) search")
            if !hasLoaded {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if matches.isEmpty {
                Text("No matching tracks.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(matches) { track in
                            let isChosen = selectedID == track.id
                            Button {
                                if selectedID != track.id {
                                    onTrackChanged()
                                }
                                selectedID = track.id
                                isPresented = false
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(track.displayTitle)
                                            .font(SKTokens.captionFont(textSize, weight: isChosen ? .semibold : .medium))
                                            .foregroundStyle(isChosen ? palette.accent : palette.ink)
                                            .lineLimit(1)
                                        Text("\(track.artistDisplay) · \(track.album)")
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(track.formatBadge)
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.tertiaryInk)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(isChosen ? palette.selectionBackground : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 240)
            }
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && appState.allTracks.count > matches.count {
                Text("Showing first \(matches.count) of \(appState.allTracks.count.formatted()) tracks — type to search your entire library.")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryInk)
            }
        }
        .padding(12)
        .frame(width: 400)
        .task(id: taskKey) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if hasLoaded && !trimmed.isEmpty {
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard !Task.isCancelled else { return }
            }
            let pool = appState.allTracks
            let lowered = trimmed.lowercased()
            let filtered = await Task.detached(priority: .userInitiated) { () -> [Track] in
                if lowered.isEmpty {
                    return Array(pool.prefix(120))
                }
                var out: [Track] = []
                out.reserveCapacity(120)
                for track in pool {
                    if Task.isCancelled { return [] }
                    if track.displayTitle.lowercased().contains(lowered)
                        || track.artistDisplay.lowercased().contains(lowered)
                        || track.album.lowercased().contains(lowered)
                        || track.format.displayName.lowercased().contains(lowered) {
                        out.append(track)
                        if out.count >= 120 { break }
                    }
                }
                return out
            }.value
            guard !Task.isCancelled else { return }
            matches = filtered
            hasLoaded = true
        }
    }
}

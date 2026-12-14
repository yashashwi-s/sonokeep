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
    @State private var trialCount: Int = 16
    @State private var loudnessMatchEnabled: Bool = true
    @State private var engine = ABXComparatorEngine()
    @State private var tick: Int = 0

    public init() {}

    private var candidateTracks: [Track] {
        Array(appState.allTracks.prefix(400))
    }

    private var trackA: Track? {
        guard let id = trackAID else { return nil }
        return appState.allTracks.first(where: { $0.id == id })
    }

    private var trackB: Track? {
        guard let id = trackBID else { return nil }
        return appState.allTracks.first(where: { $0.id == id })
    }

    public var body: some View {
        let _ = tick
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Double-Blind ABX Audio Comparator", systemImage: "ear.and.waveform")
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                Text("Statistically test whether you can audibly distinguish two encodings, masters, or lossless files with cryptographically randomized blind trials and exact binomial p-values.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.secondaryInk)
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
            if trackAID == nil {
                trackAID = appState.selectedTracks.first?.id ?? appState.currentTrack?.id ?? candidateTracks.first?.id
            }
            if trackBID == nil {
                let selected = appState.selectedTracks
                if selected.count >= 2 {
                    trackBID = selected[1].id
                } else {
                    trackBID = candidateTracks.first(where: { $0.id != trackAID })?.id
                }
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
                    Picker("Track A", selection: $trackAID) {
                        Text("Select Track A…").tag(UUID?.none)
                        ForEach(candidateTracks) { track in
                            Text(trackOptionLabel(track)).tag(UUID?.some(track.id))
                        }
                    }
                    .labelsHidden()
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Reference B")
                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                    Picker("Track B", selection: $trackBID) {
                        Text("Select Track B…").tag(UUID?.none)
                        ForEach(candidateTracks) { track in
                            Text(trackOptionLabel(track)).tag(UUID?.some(track.id))
                        }
                    }
                    .labelsHidden()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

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
                    .frame(width: 120)
                    .controlSize(.small)
                }

                Toggle("Loudness match via ReplayGain", isOn: $loudnessMatchEnabled)
                    .font(SKTokens.captionFont(textSize))

                Spacer()

                Button("Start Blind ABX Session") {
                    guard let a = trackA, let b = trackB else { return }
                    engine.startSession(config: ABXSessionConfig(
                        trackA: a,
                        trackB: b,
                        trialCount: trialCount,
                        loudnessMatchEnabled: loudnessMatchEnabled
                    ))
                    tick &+= 1
                }
                .buttonStyle(.borderedProminent)
                .disabled(trackA == nil || trackB == nil || trackA?.id == trackB?.id)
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
                    Text(String(format: "Loudness match B: %+.2f dB", engine.loudnessMatchGainDbForB))
                        .font(SKTokens.monoCaption(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Button("Finish Early") {
                    engine.finishEarly()
                    tick &+= 1
                }
                .controlSize(.small)
                .disabled(engine.answeredTrialCount == 0)
            }

            ProgressView(value: Double(engine.currentTrialIndex), total: Double(max(1, engine.totalTrials)))
                .tint(palette.accent)

            Text("Audition A, B, X (hidden), and Y (opposite of X) at the same timestamp, then identify X:")
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)

            HStack(spacing: 10) {
                ForEach(ABXAuditionSlot.allCases) { slot in
                    let isSelected = engine.activeSlot == slot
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
                    .tint(isSelected ? palette.accent : palette.surface)
                    .foregroundStyle(isSelected ? Color.white : palette.ink)
                }
            }

            Divider()

            HStack(spacing: 12) {
                Text("Your Decision:")
                    .font(SKTokens.bodyFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)

                Button("X is A") {
                    engine.submitGuess(.a)
                    tick &+= 1
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button("X is B") {
                    engine.submitGuess(.b)
                    tick &+= 1
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Spacer()

                Text("Trial identities stay strictly locked until completion.")
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(palette.tertiaryInk)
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
            HStack(alignment: .firstTextBaseline) {
                if let stats {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Score: \(stats.correctGuesses) / \(stats.completedTrials) (\(String(format: "%.1f%%", stats.accuracyPercent)))")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(palette.ink)
                        Text("One-tailed binomial p = \(String(format: "%.5f", stats.pValue)) · \(stats.verdict)")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(stats.pValue < 0.05 ? palette.accent : palette.secondaryInk)
                    }
                }
                Spacer()
                Button("Export Verifiable Log…") {
                    exportReport()
                }
                .controlSize(.small)
                Button("New ABX Session") {
                    engine.reset()
                    tick &+= 1
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(revealed) { trial in
                    HStack(spacing: 12) {
                        Text(String(format: "Trial %02d", trial.index + 1))
                            .font(SKTokens.monoCaption(textSize))
                            .frame(width: 68, alignment: .leading)
                        Text("Hidden X = \(trial.hiddenX.rawValue)")
                            .font(SKTokens.monoCaption(textSize))
                            .frame(width: 96, alignment: .leading)
                        Text("Guess = \(trial.guess?.rawValue ?? "-")")
                            .font(SKTokens.monoCaption(textSize))
                            .frame(width: 84, alignment: .leading)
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

    private func audition(_ slot: ABXAuditionSlot) {
        guard let target = engine.trackForAuditionSlot(slot) else { return }
        let currentPos = appState.playbackProgress.currentTimeSeconds
        let preserveOffset = currentPos > 0.25 && currentPos + 2.0 < target.durationSeconds ? currentPos : 0.0
        tick &+= 1
        Task {
            await appState.playTrack(target)
            if preserveOffset > 0.25 {
                appState.seek(to: preserveOffset)
            }
        }
    }

    private func slotSubtitle(_ slot: ABXAuditionSlot) -> String {
        switch slot {
        case .a: return "Reference A"
        case .b: return "Reference B"
        case .x: return "Unknown X"
        case .y: return "Opposite of X"
        }
    }

    private func trackOptionLabel(_ track: Track) -> String {
        let rateKHz = String(format: "%.1fk", Double(track.sampleRate) / 1000.0)
        return "\(track.displayTitle) — \(track.format.displayName) \(rateKHz)/\(track.bitDepth)b"
    }

    private func exportReport() {
        guard let report = engine.generateVerificationReport() else { return }
        let panel = NSSavePanel()
        panel.title = "Export Verifiable ABX Comparator Log"
        panel.nameFieldStringValue = "SonoKeep-ABX-Report.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(report.utf8).write(to: url, options: .atomic)
            appState.showToast("ABX Report Exported", detail: url.lastPathComponent)
        } catch {
            appState.showToast("Export Failed", detail: error.localizedDescription, isError: true)
        }
    }
}

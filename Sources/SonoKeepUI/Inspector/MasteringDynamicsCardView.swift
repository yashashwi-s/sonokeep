import SwiftUI
import SonoKeepAudio
import SonoKeepCore

/// Studio-grade Mastering & Dynamics telemetry strip embedded in the Spectrogram & Inspector workflow:
/// 4× Oversampled True Peak (dBTP), K-weighted Integrated LUFS, Loudness Range (LRA), Crest Factor,
/// DC Offset check, Clipped Sample Count, Stereo Phase Correlation meter, and 3s LUFS sparkline.
public struct MasteringDynamicsCardView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    public let track: Track

    @State private var report: MasteringDynamicsReport? = nil
    @State private var isAnalyzing: Bool = false
    @State private var errorMessage: String? = nil
    @State private var analysisTask: Task<Void, Never>? = nil
    @State private var editionCandidates: [EditionCandidate] = []

    public init(track: Track) {
        self.track = track
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Label("Mastering & Dynamics", systemImage: "waveform.path.ecg.rectangle")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                    .foregroundStyle(palette.ink)

                Text("BS.1770-4")
                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(palette.background, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 0.5)
                    )
                    .help("The broadcast standard used to measure loudness.")

                if let report {
                    metricPill("LUFS", shownNumber("%.1f", report.integratedLUFS))
                        .help("How loud the whole track sounds. Closer to 0 is louder. Streaming services aim for about −14.")
                    metricPill(String(localized: "True Peak"), shownNumber("%+.2f dBTP", report.truePeakDbTP), highlight: report.hasInterSampleOvers)
                        .help("The highest point the sound really reaches once your DAC plays it. Above 0 it can distort.")
                    metricPill(String(localized: "LRA"), shownNumber("%.1f LU", report.loudnessRangeLU))
                        .help("Loudness range: the gap between the quiet and loud parts. Bigger means more contrast.")
                    metricPill(String(localized: "Crest"), shownNumber("%.1f dB", report.crestFactorDb))
                        .help("How far peaks rise above the average level. Low numbers mean heavy compression.")
                    metricPill(String(localized: "Phase"), shownNumber("%+.2f", report.stereoPhaseCorrelation), highlight: report.stereoPhaseCorrelation < 0)
                        .help(String(localized: "How alike left and right are. +1 is mono, 0 is very wide, below 0 can sound hollow or vanish in mono.")
                            + (report.channelCount > 2 ? String(localized: " For surround files this covers the front left and right channels only.") : ""))
                    if report.clippedSampleCount > 0 {
                        metricPill(String(localized: "Clipped"), "\(report.clippedSampleCount)×", highlight: true)
                            .help("How many times the sound is flattened against the digital maximum.")
                    }
                    if report.hasDCOffsetWarning {
                        metricPill(String(localized: "DC Offset"), shownNumber("%.3f", max(abs(report.dcOffsetLeft), abs(report.dcOffsetRight))), highlight: true)
                            .help("The waveform sits slightly above or below zero, often from an analog transfer. Usually harmless.")
                    }
                }

                Spacer()

                compareWithMenu

                if isAnalyzing {
                    ProgressView().controlSize(.small)
                } else {
                    Button(report == nil ? "Analyze True Peak & Dynamics" : "Re-Analyze") {
                        runAnalysis()
                    }
                    .controlSize(.mini)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(SKTokens.captionFont(textSize))
                    .foregroundStyle(Color.red)
            } else if let report, !report.shortTermLUFSHistogram.isEmpty {
                Canvas { context, size in
                    let vals = report.shortTermLUFSHistogram
                    let w = size.width / CGFloat(max(1, vals.count))
                    for (i, lufs) in vals.enumerated() {
                        // Map -40...0 LUFS -> 0...1 height
                        let norm = max(0.05, min(1.0, (lufs + 40.0) / 40.0))
                        let h = CGFloat(norm) * (size.height - 4)
                        let rect = CGRect(x: CGFloat(i) * w + 0.5, y: size.height - h - 2, width: max(1, w - 1), height: h)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(palette.accent.opacity(0.75)))
                    }
                }
                .frame(height: 28)
                .background(palette.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
        .onChange(of: track.id) { _, _ in
            analysisTask?.cancel()
            analysisTask = nil
            report = nil
            isAnalyzing = false
            errorMessage = nil
        }
        .onDisappear {
            analysisTask?.cancel()
            analysisTask = nil
            isAnalyzing = false
        }
        .task(id: "\(track.id.uuidString)|\(appState.libraryDataRevision)") {
            let found = await appState.editionCandidates(for: track)
            if !Task.isCancelled { editionCandidates = found }
        }
    }

    private var compareWithMenu: some View {
        let candidates = editionCandidates
        return Menu("Compare with…") {
            if !candidates.isEmpty {
                Section("Detected Editions") {
                    ForEach(candidates.prefix(8)) { candidate in
                        Button("\(candidate.track.displayTitle) · \(candidate.track.format.displayName) (\(candidate.confidence.displayName))") {
                            appState.openEditionCompare(trackA: track, trackB: candidate.track)
                        }
                    }
                }
                Divider()
            }
            Button("Open Edition Compare…") {
                appState.openEditionCompare(trackA: track, trackB: candidates.first?.track)
            }
        }
        .controlSize(.mini)
        .fixedSize()
        .accessibilityLabel("Compare this track with another edition")
    }

    private func metricPill(_ label: String, _ value: String, highlight: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .fontWeight(.semibold)
                .foregroundStyle(highlight ? Color.orange : palette.ink)
        }
        .font(SKTokens.monoCaption(textSize))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private func runAnalysis() {
        analysisTask?.cancel()
        isAnalyzing = true
        errorMessage = nil
        let targetTrack = track
        let targetTrackID = track.id
        analysisTask = Task { @MainActor in
            do {
                // Reads only this track's part of a CUE album file, and stops decoding when cancelled.
                let fingerprint = try await MasterFingerprintAnalyzer().analyze(track: targetTrack)
                guard !Task.isCancelled, track.id == targetTrackID else { return }
                self.report = MasteringDynamicsAnalyzer.report(from: fingerprint)
                self.isAnalyzing = false
            } catch {
                guard !Task.isCancelled, track.id == targetTrackID else { return }
                self.errorMessage = error.plainText
                self.isAnalyzing = false
            }
        }
    }
}

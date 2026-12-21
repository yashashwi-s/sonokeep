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
                    .help("ITU-R BS.1770-4 gated loudness, EBU Tech 3342 LRA & 4× polyphase True Peak")

                if let report {
                    metricPill("LUFS", String(format: "%.1f", report.integratedLUFS))
                    metricPill("True Peak", String(format: "%+.2f dBTP", report.truePeakDbTP), highlight: report.hasInterSampleOvers)
                    metricPill("LRA", String(format: "%.1f LU", report.loudnessRangeLU))
                    metricPill("Crest", String(format: "%.1f dB", report.crestFactorDb))
                    metricPill("Phase", String(format: "%+.2f", report.stereoPhaseCorrelation), highlight: report.stereoPhaseCorrelation < 0)
                    if report.clippedSampleCount > 0 {
                        metricPill("Clipped", "\(report.clippedSampleCount)", highlight: true)
                    }
                    if report.hasDCOffsetWarning {
                        metricPill("DC Offset", String(format: "%.3f", max(abs(report.dcOffsetLeft), abs(report.dcOffsetRight))), highlight: true)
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
    }

    private var compareWithMenu: some View {
        let candidates = appState.findEditionCandidates(for: track)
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
        isAnalyzing = true
        errorMessage = nil
        let url = URL(fileURLWithPath: track.filePath)
        Task.detached(priority: .utility) {
            do {
                let res = try MasteringDynamicsAnalyzer.analyze(url: url)
                await MainActor.run {
                    self.report = res
                    self.isAnalyzing = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isAnalyzing = false
                }
            }
        }
    }
}

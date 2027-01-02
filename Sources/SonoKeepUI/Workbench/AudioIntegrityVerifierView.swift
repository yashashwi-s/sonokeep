import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore
import SonoKeepMetadata

/// Wave 8B Read-Only Batch Audio Integrity Verifier view mounted inside Library Health.
/// Decodes audio streams end-to-end (like foobar2000 `foo_verifier`) to detect truncated or corrupt files
/// without modifying a single byte on disk.
public struct AudioIntegrityVerifierView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @ObservedObject private var run = AudioIntegrityRun.shared
    @State private var filterProblemsOnly: Bool = false

    private var report: AudioIntegrityBatchReport? { run.report(for: appState) }
    private var isRunning: Bool { run.isRunning }

    public init() {}

    private var visibleResults: [AudioIntegrityResult] {
        guard let report else { return [] }
        if filterProblemsOnly {
            return report.results.filter { $0.status != .verified }
        }
        return report.results
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Batch Audio Integrity Verifier")
                        .font(.headline)
                        .foregroundStyle(palette.ink)
                    Text("Stream-decodes files read-only to detect truncated, damaged, or header-corrupt tracks across your collection.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()

                if isRunning {
                    Button("Stop") { run.stop() }
                        .controlSize(.small)
                } else {
                    if !appState.selectedTracks.isEmpty {
                        Button("Verify Selected (\(appState.selectedTracks.count))") {
                            run.start(appState.selectedTracks, in: appState)
                        }
                        .controlSize(.small)
                    }
                    Button("Verify Library (\(appState.allTracks.count.formatted()))") {
                        run.start(appState.allTracks, in: appState)
                    }
                    .prominentButton()
                    .controlSize(.small)
                    .disabled(appState.allTracks.isEmpty)
                }
            }

            if isRunning {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let done = run.work?.count.done ?? 0
                    let total = run.work?.count.total ?? 0
                    HStack(spacing: 10) {
                        ProgressView(value: Double(min(done, max(1, total))), total: Double(max(1, total)))
                            .tint(palette.accent)
                        Text("\(done) / \(total)")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
            }

            if let report {
                HStack(spacing: 12) {
                    summaryBadge(String(localized: "Verified"), count: report.verifiedCount, color: .green)
                    summaryBadge(String(localized: "Warnings"), count: report.warningCount, color: .orange)
                    summaryBadge(String(localized: "Corrupt"), count: report.corruptCount, color: .red)
                    summaryBadge(String(localized: "Missing"), count: report.missingCount, color: .secondary)
                    Spacer()
                    Toggle("Problems only", isOn: $filterProblemsOnly)
                        .accentCheckbox()
                        .controlSize(.small)
                    Button("Export CSV Log…") {
                        exportCSV(report)
                    }
                    .controlSize(.small)
                }

                List(visibleResults) { row in
                    HStack(spacing: 10) {
                        statusIcon(row.status)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                                .font(SKTokens.captionFont(textSize, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Text(row.detail)
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(row.formatLabel)
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(palette.tertiaryInk)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .background(palette.surface)
            } else if !isRunning {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.shield")
                        .font(.largeTitle)
                        .foregroundStyle(palette.tertiaryInk)
                    Text("No integrity verification run yet.")
                        .font(SKTokens.bodyFont(textSize, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                    Text("Runs 100% read-only; audio bytes and tags are never modified.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.tertiaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(14)
    }

    private func summaryBadge(_ label: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text("\(label): \(count)")
                .font(SKTokens.monoCaption(textSize))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(count) tracks")
    }

    @ViewBuilder
    private func statusIcon(_ status: IntegrityCheckStatus) -> some View {
        switch status {
        case .verified:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("Verified")
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel("Warning")
        case .corrupt:
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .accessibilityLabel("Corrupt")
        case .missing:
            Image(systemName: "questionmark.circle.fill")
                .foregroundStyle(.secondary)
                .accessibilityLabel("Missing file")
        }
    }

    private func exportCSV(_ report: AudioIntegrityBatchReport) {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Audio Integrity Audit CSV")
        panel.nameFieldStringValue = "SonoKeep-Integrity-Audit.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(report.exportCSV().utf8).write(to: url, options: .atomic)
            appState.showToast(String(localized: "Exported Integrity Audit"), detail: url.lastPathComponent, file: url)
        } catch {
            appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
        }
    }
}

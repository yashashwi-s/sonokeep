import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

/// Wave 8C Local Listening Journal with calendar day timeline, listening streaks, search, and CSV/JSON archive export.
public struct ListeningJournalView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    @State private var searchQuery: String = ""

    public init() {}

    private var filteredEntries: [PlayHistoryEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return appState.playHistory }
        return appState.playHistory.filter { e in
            e.trackTitle.lowercased().contains(q)
                || e.artistDisplay.lowercased().contains(q)
                || e.album.lowercased().contains(q)
        }
    }

    public var body: some View {
        let summary = ListeningJournalService.summarize(appState.playHistory)
        let sections = ListeningJournalService.groupByDay(filteredEntries)

        VStack(alignment: .leading, spacing: 8) {
            if !appState.playHistory.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        streakChip("Streak", "\(summary.currentStreakDays)d")
                        streakChip("Best", "\(summary.longestStreakDays)d")
                        streakChip("Plays", "\(summary.totalPlays)")
                        if let peak = summary.peakHourOfDay {
                            streakChip("Peak", String(format: "%02d:00", peak))
                        }
                        Spacer()
                        Menu("Export…") {
                            Button("Export Last.fm-Compatible CSV…") { exportCSV() }
                            Button("Export JSON Archive…") { exportJSON() }
                        }
                        .controlSize(.mini)
                    }

                    TextField("Search listening journal…", text: $searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
            }

            if sections.isEmpty {
                VStack(spacing: 6) {
                    Text(appState.playHistory.isEmpty ? "No Listening History" : "No Matching History")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Played tracks appear here grouped by calendar day with streaks and CSV/JSON archive export.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(12)
            } else {
                List {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.entries) { entry in
                                let track = appState.tracksByID[entry.trackID]
                                HStack(spacing: 8) {
                                    CachedArtworkView(
                                        hash: track?.artworkHash,
                                        fallbackPath: track?.filePath,
                                        size: 28,
                                        cornerRadius: 3
                                    )

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.trackTitle)
                                            .font(SKTokens.captionFont(textSize, weight: .medium))
                                            .foregroundStyle(palette.ink)
                                            .lineLimit(1)
                                        Text(entry.album.isEmpty ? entry.artistDisplay : "\(entry.artistDisplay) — \(entry.album)")
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Text(entry.playedAt, style: .time)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(palette.tertiaryInk)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    if let track {
                                        Task { await appState.playTrack(track) }
                                    }
                                }
                            }
                        } header: {
                            HStack {
                                Text(section.displayTitle)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text("\(section.entries.count) plays")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func streakChip(_ title: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(title)
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .fontWeight(.semibold)
                .foregroundStyle(palette.ink)
        }
        .font(.system(size: 10, design: .monospaced))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.title = "Export Listening Journal CSV"
        panel.nameFieldStringValue = "SonoKeep-Listening-Journal.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let csv = ListeningJournalService.exportCSV(appState.playHistory)
        do {
            try Data(csv.utf8).write(to: url, options: .atomic)
            appState.showToast("Listening Journal Exported", detail: url.lastPathComponent)
        } catch {
            appState.showToast("Export Failed", detail: error.localizedDescription, isError: true)
        }
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.title = "Export Listening Journal JSON"
        panel.nameFieldStringValue = "SonoKeep-Listening-Journal.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try ListeningJournalService.exportJSON(appState.playHistory)
            try data.write(to: url, options: .atomic)
            appState.showToast("Listening Journal Exported", detail: url.lastPathComponent)
        } catch {
            appState.showToast("Export Failed", detail: error.localizedDescription, isError: true)
        }
    }
}

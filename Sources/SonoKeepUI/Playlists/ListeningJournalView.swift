import AppKit
import SwiftUI
import UniformTypeIdentifiers
import SonoKeepCore

/// Wave 8C Local Listening Journal with calendar day timeline, listening streaks, search, and CSV/JSON archive export.
public struct ListeningJournalView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private struct HistoryLoadKey: Equatable {
        let count: Int
        let latestID: UUID?
    }

    private struct JournalFilterKey: Equatable {
        let historyRevision: Int
        let searchQuery: String
    }

    @State private var searchQuery: String = ""
    @State private var fullHistory: [PlayHistoryEntry] = []
    @State private var hasLoadedFullHistory: Bool = false
    @State private var historyRevision: Int = 0
    @State private var cachedSummary: ListeningJournalSummary = ListeningJournalSummary(
        totalPlays: 0,
        completedPlays: 0,
        skippedPlays: 0,
        totalListeningSeconds: 0,
        currentStreakDays: 0,
        longestStreakDays: 0,
        peakHourOfDay: nil,
        topArtist: nil,
        topAlbum: nil,
        activeDaysCount: 0
    )
    @State private var cachedSections: [ListeningJournalDaySection] = []
    @State private var lastComputedSectionsRevision: Int = -1
    @State private var lastComputedSectionsQuery: String = ""
    @State private var playTask: Task<Void, Never>?
    private struct JournalTrackArtwork: Equatable {
        let artworkHash: String?
        let filePath: String
    }

    /// Lightweight artwork lookup for visible rows in virtualized libraries, bounded to 512 entries.
    @State private var loadedTrackArtworks: [UUID: JournalTrackArtwork] = [:]
    @State private var loadedTrackArtworkOrder: [UUID] = []

    public init() {}

    private var activeHistory: [PlayHistoryEntry] {
        hasLoadedFullHistory ? fullHistory : appState.playHistory
    }

    private var historyLoadKey: HistoryLoadKey {
        HistoryLoadKey(count: appState.playHistory.count, latestID: appState.playHistory.first?.id)
    }

    private var journalFilterKey: JournalFilterKey {
        JournalFilterKey(historyRevision: historyRevision, searchQuery: searchQuery)
    }

    private nonisolated static func filterAndGroupSections(
        history: [PlayHistoryEntry],
        normalizedQuery: String
    ) -> [ListeningJournalDaySection] {
        let filtered: [PlayHistoryEntry]
        if normalizedQuery.isEmpty {
            filtered = history
        } else {
            filtered = history.filter { e in
                e.trackTitle.lowercased().contains(normalizedQuery)
                    || e.artistDisplay.lowercased().contains(normalizedQuery)
                    || e.album.lowercased().contains(normalizedQuery)
            }
        }
        return ListeningJournalService.groupByDay(filtered)
    }

    public var body: some View {
        let summary = cachedSummary
        let sections = cachedSections

        VStack(alignment: .leading, spacing: 8) {
            if !activeHistory.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        streakChip(String(localized: "Streak"), shortTimeText(Double(summary.currentStreakDays) * 86_400, in: [.days]))
                        streakChip(String(localized: "Best"), shortTimeText(Double(summary.longestStreakDays) * 86_400, in: [.days]))
                        streakChip(String(localized: "Plays"), "\(summary.completedPlays)")
                        if summary.skippedPlays > 0 {
                            streakChip(String(localized: "Skips"), "\(summary.skippedPlays)")
                        }
                        if let peak = summary.peakHourOfDay {
                            streakChip(String(localized: "journal.peakHour", defaultValue: "Peak"), String(format: "%02d:00", peak))
                        }
                        Spacer()
                        Menu("Export…") {
                            Button("Export Last.fm-Compatible CSV…") { exportCSV() }
                            Button("Export JSON Archive…") { exportJSON() }
                        }
                        .controlSize(.mini)
                        .accessibilityLabel("Export listening journal")
                    }

                    TextField("Search listening journal…", text: $searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .accessibilityLabel("Search listening journal")
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
            }

            if !hasLoadedFullHistory && sections.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sections.isEmpty {
                VStack(spacing: 6) {
                    Text(activeHistory.isEmpty ? "No Listening History" : "No Matching History")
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
                                let inMemoryTrack = appState.tracksByID[entry.trackID]
                                let cachedArtwork = inMemoryTrack == nil ? loadedTrackArtworks[entry.trackID] : nil
                                HStack(spacing: 8) {
                                    CachedArtworkView(
                                        hash: inMemoryTrack?.artworkHash ?? cachedArtwork?.artworkHash,
                                        fallbackPath: inMemoryTrack?.filePath ?? cachedArtwork?.filePath,
                                        size: 28,
                                        cornerRadius: 3
                                    )

                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 4) {
                                            Text(entry.trackTitle)
                                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                                .foregroundStyle(palette.ink)
                                                .lineLimit(1)
                                            if !entry.completed {
                                                Text(String(localized: "journal.skipped", defaultValue: "Skipped"))
                                                    .font(.system(size: 9, weight: .medium))
                                                    .foregroundStyle(palette.secondaryInk)
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 1)
                                                    .background(palette.surface, in: Capsule())
                                            }
                                        }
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
                                .task(id: entry.trackID) {
                                    guard inMemoryTrack == nil, cachedArtwork == nil,
                                          let found = await appState.resolveFullTracks(ids: [entry.trackID]).first
                                    else { return }
                                    if loadedTrackArtworks[entry.trackID] == nil {
                                        if loadedTrackArtworks.count >= 512, !loadedTrackArtworkOrder.isEmpty {
                                            let evicted = loadedTrackArtworkOrder.removeFirst()
                                            loadedTrackArtworks.removeValue(forKey: evicted)
                                        }
                                        loadedTrackArtworkOrder.append(entry.trackID)
                                    }
                                    loadedTrackArtworks[entry.trackID] = JournalTrackArtwork(
                                        artworkHash: found.artworkHash,
                                        filePath: found.filePath
                                    )
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel("\(entry.trackTitle) by \(entry.artistDisplay)\(entry.completed ? "" : ", " + String(localized: "skipped"))")
                                .onTapGesture(count: 2) {
                                    playTask?.cancel()
                                    let trackID = entry.trackID
                                    playTask = Task {
                                        if let resolved = appState.tracksByID[trackID] {
                                            await appState.playTrack(resolved)
                                        } else if let resolved = await appState.resolveFullTracks(ids: [trackID]).first {
                                            guard !Task.isCancelled else { return }
                                            await appState.playTrack(resolved)
                                        }
                                    }
                                }
                            }
                        } header: {
                            HStack {
                                Text(section.displayTitle)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text(countText(section.entries.count, "entry", plural: "entries"))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .background(palette.surface)
            }
        }
        .task(id: historyLoadKey) {
            let fallback = appState.playHistory
            let dbHistory = (try? await appState.database.fetchAllPlayHistory()) ?? fallback
            guard !Task.isCancelled else { return }
            let normalizedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let computed = await Task.detached(priority: .userInitiated) { () -> (ListeningJournalSummary, [ListeningJournalDaySection]) in
                let summary = ListeningJournalService.summarize(dbHistory)
                let sections = Self.filterAndGroupSections(history: dbHistory, normalizedQuery: normalizedQuery)
                return (summary, sections)
            }.value
            guard !Task.isCancelled else { return }
            fullHistory = dbHistory
            cachedSummary = computed.0
            cachedSections = computed.1
            hasLoadedFullHistory = true
            historyRevision &+= 1
            lastComputedSectionsRevision = historyRevision
            lastComputedSectionsQuery = normalizedQuery
        }
        .task(id: journalFilterKey) {
            guard hasLoadedFullHistory else { return }
            let normalizedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lastComputedSectionsRevision == historyRevision && lastComputedSectionsQuery == normalizedQuery {
                return
            }
            let snapshot = fullHistory
            let targetRevision = historyRevision
            let sections = await Task.detached(priority: .userInitiated) { () -> [ListeningJournalDaySection] in
                Self.filterAndGroupSections(history: snapshot, normalizedQuery: normalizedQuery)
            }.value
            guard !Task.isCancelled else { return }
            cachedSections = sections
            lastComputedSectionsRevision = targetRevision
            lastComputedSectionsQuery = normalizedQuery
        }
        .onChange(of: appState.activeLibraryGeneration) { _, _ in
            loadedTrackArtworks.removeAll()
            loadedTrackArtworkOrder.removeAll()
        }
        .onDisappear {
            playTask?.cancel()
            playTask = nil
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
        panel.title = String(localized: "Export Listening Journal CSV")
        panel.nameFieldStringValue = "SonoKeep-Listening-Journal.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let all = (try? await appState.database.fetchAllPlayHistory()) ?? activeHistory
            let csv = ListeningJournalService.exportCSV(all)
            do {
                try Data(csv.utf8).write(to: url, options: .atomic)
                appState.showToast(String(localized: "Listening Journal Exported"), detail: String(localized: "\(countText(all.count, "entry", plural: "entries")) saved to \(url.lastPathComponent)"))
            } catch {
                appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
            }
        }
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Listening Journal JSON")
        panel.nameFieldStringValue = "SonoKeep-Listening-Journal.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let all = (try? await appState.database.fetchAllPlayHistory()) ?? activeHistory
            do {
                let data = try ListeningJournalService.exportJSON(all)
                try data.write(to: url, options: .atomic)
                appState.showToast(String(localized: "Listening Journal Exported"), detail: String(localized: "\(countText(all.count, "entry", plural: "entries")) saved to \(url.lastPathComponent)"))
            } catch {
                appState.showToast(String(localized: "Export Failed"), detail: error.plainText, isError: true)
            }
        }
    }
}

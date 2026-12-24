import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata

public struct GenreCleanupView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    // Cached analysis state
    @State private var genreStats: [GenreStat] = []
    @State private var suggestions: [GenreSuggestion] = []

    // Selection & filter state
    @State private var genreSearchText: String = ""
    @State private var selectedGenreNames: Set<String> = []
    @State private var mergeTargetGenre: String = ""
    @State private var mergeCaseInsensitive: Bool = true
    @State private var ignoredSuggestionIDs: Set<String> = []

    // Custom delimiter splitter state
    @State private var splitSlash: Bool = true
    @State private var splitSemicolon: Bool = true
    @State private var splitComma: Bool = true
    @State private var splitPipe: Bool = false
    @State private var customDelimiter: String = ""

    // Live diff preview state
    @State private var activePreview: TagDiffPreview?
    @State private var pendingUpdatedTracks: [Track] = []
    /// The same songs as they were when the preview was made.
    @State private var previewedTracks: [Track] = []
    @State private var isApplying: Bool = false
    @State private var hasAnalyzed = false
    @State private var previewTask: Task<Void, Never>?

    public init() {}

    private var filteredGenreStats: [GenreStat] {
        let q = genreSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return genreStats }
        return genreStats.filter { $0.name.lowercased().contains(q) }
    }

    private var enabledSuggestions: [GenreSuggestion] {
        suggestions.filter { !ignoredSuggestionIDs.contains($0.id) }
    }

    private var maxGenreCount: Int {
        max(1, genreStats.map(\.count).max() ?? 1)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            HSplitView {
                // Left Pane: Suggestions + Delimiter Splitter
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        suggestionsSection
                        delimiterSplitterSection
                    }
                    .padding(12)
                }
                .frame(minWidth: 300, idealWidth: 400)

                // Right Pane: All Library Genres Table + Merge Controls
                allGenresPane
                    .frame(minWidth: 340, idealWidth: 460)
            }

            if let preview = activePreview {
                Divider()
                TagDiffPreviewPanel(
                    preview: preview,
                    isApplying: isApplying,
                    onApply: { Task { await commitPreview() } },
                    onClear: {
                        activePreview = nil
                        pendingUpdatedTracks = []
                    }
                )
                .padding(12)
            }
        }
        .background(palette.background)
        .task(id: appState.libraryDataRevision) { await recomputeAnalysis() }
        .onDisappear { previewTask?.cancel() }
    }

    private func recomputeAnalysis() async {
        let tracks = appState.allTracks
        let found = await Task.detached(priority: .userInitiated) {
            (GenreCleanupEngine.analyzeGenres(tracks: tracks), GenreCleanupEngine.suggestCleanups(tracks: tracks))
        }.value
        guard !Task.isCancelled else { return }
        (genreStats, suggestions) = found
        hasAnalyzed = true
    }

    /// Builds the preview away from the main thread. Only the newest one asked for is shown.
    private func showPreview(_ build: @escaping @Sendable ([Track]) -> (updatedTracks: [Track], preview: TagDiffPreview)) {
        let library = appState.allTracks
        previewTask?.cancel()
        previewTask = Task {
            let (result, before) = await Task.detached(priority: .userInitiated) {
                let result = build(library)
                let changedIDs = Set(result.preview.entries.map(\.trackID))
                return (result, library.filter { changedIDs.contains($0.id) })
            }.value
            guard !Task.isCancelled else { return }
            previewedTracks = before
            pendingUpdatedTracks = result.updatedTracks
            activePreview = result.preview
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            Text("Genre Cleanup")
                .font(.subheadline.weight(.semibold))
            Text("\(countText(genreStats.count, "genre")) · \(countText(suggestions.count, "suggestion"))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            TagWritePolicyBadge()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Left Pane

    private var suggestionsSection: some View {
        WorkbenchCard(title: String(localized: "Cleanup Suggestions (\(enabledSuggestions.count))")) {
            if !hasAnalyzed {
                ProgressView().controlSize(.small).padding(.vertical, 6)
            } else if suggestions.isEmpty {
                Text("No automatic cleanup suggestions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button("Preview All (\(enabledSuggestions.count))") {
                            previewSuggestions(enabledSuggestions, name: String(localized: "Apply Genre Cleanup Suggestions"))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .disabled(enabledSuggestions.isEmpty)

                        Spacer()

                        if !ignoredSuggestionIDs.isEmpty {
                            Button("Reset Skipped") {
                                ignoredSuggestionIDs.removeAll()
                            }
                            .buttonStyle(.textLink)
                            .font(.caption2)
                        }
                    }

                    LazyVStack(spacing: 0) {
                        ForEach(suggestions) { sug in
                            let isEnabled = !ignoredSuggestionIDs.contains(sug.id)
                            HStack(alignment: .top, spacing: 8) {
                                Toggle("Include cleanup suggestion for \(sug.sourceGenre)", isOn: Binding(
                                    get: { isEnabled },
                                    set: { on in
                                        if on { ignoredSuggestionIDs.remove(sug.id) }
                                        else { ignoredSuggestionIDs.insert(sug.id) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(sug.sourceGenre)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(palette.secondaryInk)
                                            .strikethrough(isEnabled)
                                        Text("→")
                                            .font(.caption2)
                                            .foregroundStyle(palette.tertiaryInk)
                                        Text(sug.suggestedTargets.joined(separator: "; "))
                                            .font(.system(.caption, design: .monospaced).weight(.medium))
                                            .foregroundStyle(palette.ink)
                                    }
                                    Text("\(sug.reason) · \(countText(sug.affectedCount, "track"))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(palette.tertiaryInk)
                                }

                                Spacer()

                                Button("Preview") {
                                    previewSuggestions([sug], name: String(localized: "Clean Genre '\(sug.sourceGenre)'"))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                            .opacity(isEnabled ? 1.0 : 0.45)
                            Divider()
                        }
                    }
                    .background(palette.background)
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                    )
                }
            }
        }
    }

    private var delimiterSplitterSection: some View {
        WorkbenchCard(title: String(localized: "Split Compound Genres")) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Toggle("Slash (/)", isOn: $splitSlash)
                    Toggle("Semicolon (;)", isOn: $splitSemicolon)
                    Toggle("Comma (,)", isOn: $splitComma)
                    Toggle("Pipe (|)", isOn: $splitPipe)
                }
                .toggleStyle(.checkbox)
                .font(.caption)

                HStack(spacing: 8) {
                    Text("Custom:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("e.g. ' + '", text: $customDelimiter)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 120)
                    Spacer()
                    Button("Preview Split") {
                        runDelimiterSplitPreview()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(activeDelimiters.isEmpty || appState.allTracks.isEmpty)
                }
            }
        }
    }

    private var activeDelimiters: [String] {
        var list: [String] = []
        if splitSlash { list.append("/") }
        if splitSemicolon { list.append(";") }
        if splitComma { list.append(",") }
        if splitPipe { list.append("|") }
        if !customDelimiter.isEmpty { list.append(customDelimiter) }
        return list
    }

    // MARK: - Right Pane

    private var allGenresPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Filter genres…", text: $genreSearchText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)

                if !selectedGenreNames.isEmpty {
                    Text("\(selectedGenreNames.count) selected")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button("Clear") {
                        selectedGenreNames.removeAll()
                    }
                    .buttonStyle(.textLink)
                    .font(.caption)
                }
            }
            .padding(10)

            Divider()

            if !hasAnalyzed {
                Color.clear
            } else if filteredGenreStats.isEmpty {
                Text("No matching genres.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let highestCount = maxGenreCount
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredGenreStats) { stat in
                            let isSelected = selectedGenreNames.contains(stat.name)
                            HStack(spacing: 8) {
                                Toggle("Select genre \(stat.name)", isOn: Binding(
                                    get: { isSelected },
                                    set: { on in
                                        if on {
                                            selectedGenreNames.insert(stat.name)
                                            if mergeTargetGenre.isEmpty { mergeTargetGenre = stat.name }
                                        } else {
                                            selectedGenreNames.remove(stat.name)
                                        }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()

                                Text(stat.name)
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)

                                Spacer()

                                GeometryReader { geo in
                                    let ratio = Double(stat.count) / Double(highestCount)
                                    ZStack(alignment: .leading) {
                                        Rectangle().fill(palette.ink.opacity(0.06))
                                        Rectangle().fill(palette.secondaryInk.opacity(0.45))
                                            .frame(width: max(2, geo.size.width * CGFloat(ratio)))
                                    }
                                }
                                .frame(width: 64, height: 4)
                                .accessibilityHidden(true)

                                Text("\(stat.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(palette.secondaryInk)
                                    .frame(width: 42, alignment: .trailing)

                                Button {
                                    mergeTargetGenre = stat.name
                                } label: {
                                    Image(systemName: "arrow.right")
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryInk)
                                        .frame(width: 22, height: 22)
                                }
                                .buttonStyle(.plain)
                                .help("Use '\(stat.name)' as merge target")
                                .accessibilityLabel("Use \(stat.name) as merge target")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(isSelected ? palette.accentSoftFill : Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if isSelected {
                                    selectedGenreNames.remove(stat.name)
                                } else {
                                    selectedGenreNames.insert(stat.name)
                                    if mergeTargetGenre.isEmpty { mergeTargetGenre = stat.name }
                                }
                            }
                            Divider()
                        }
                    }
                    .background(palette.background)
                }
            }

            Divider()

            // Merge Selected Into...
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Merge (\(selectedGenreNames.count)) into:")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)

                    TextField("Canonical genre", text: $mergeTargetGenre)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                    Menu {
                        ForEach(genreStats.prefix(25)) { stat in
                            Button("\(stat.name) (\(stat.count))") {
                                mergeTargetGenre = stat.name
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                            .frame(width: 22, height: 22)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .frame(width: 22)
                    .accessibilityLabel("Choose canonical genre")

                    Button("Preview Merge") {
                        runMergePreview()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .disabled(selectedGenreNames.isEmpty || mergeTargetGenre.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Toggle("Case-insensitive match", isOn: $mergeCaseInsensitive)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            .padding(10)
            .background(palette.surface)
        }
    }

    // MARK: - Preview & Commit Helpers

    private func previewSuggestions(_ list: [GenreSuggestion], name: String) {
        guard !list.isEmpty else { return }
        // Safe against case-colliding genre strings
        let lookup = Dictionary(
            list.map { ($0.sourceGenre.lowercased(), $0.suggestedTargets) },
            uniquingKeysWith: { first, _ in first }
        )
        showPreview { original in
            var updated = original
            for i in updated.indices where !updated[i].genres.isEmpty {
                var rebuilt: [String] = []
                for genre in updated[i].genres {
                    let key = genre.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if let targets = lookup[key] {
                        for target in targets {
                            let clean = target.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty && !rebuilt.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
                                rebuilt.append(clean)
                            }
                        }
                    } else {
                        if !rebuilt.contains(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) {
                            rebuilt.append(genre)
                        }
                    }
                }
                updated[i].genres = rebuilt
            }
            return (updated, TagWorkbench.buildDiffPreview(before: original, after: updated, operationName: name))
        }
    }

    private func runMergePreview() {
        let target = mergeTargetGenre.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedGenreNames.isEmpty, !target.isEmpty else { return }
        var mapping: [String: String] = [:]
        for src in selectedGenreNames {
            mapping[src] = target
        }
        showPreview { [mapping, mergeCaseInsensitive] library in
            GenreCleanupEngine.previewMerge(tracks: library, mapping: mapping, caseInsensitive: mergeCaseInsensitive)
        }
    }

    private func runDelimiterSplitPreview() {
        showPreview { [activeDelimiters] library in
            GenreCleanupEngine.previewSplitDelimiters(tracks: library, delimiters: activeDelimiters)
        }
    }

    private func commitPreview() async {
        guard let preview = activePreview else { return }
        let changedIDs = Set(preview.entries.map(\.trackID))
        let edited = pendingUpdatedTracks.filter { changedIDs.contains($0.id) }
        guard !edited.isEmpty else { return }

        isApplying = true
        defer { isApplying = false }
        let generation = appState.activeLibraryGeneration
        let toSave = await appState.ontoRowsNow(edited, madeFrom: previewedTracks)
        guard appState.activeLibraryGeneration == generation else { return }

        _ = await appState.requestTagEditCommit(
            updatedTracks: toSave,
            operationName: preview.operationName
        ) { ok in
            if ok {
                activePreview = nil
                pendingUpdatedTracks = []
                previewedTracks = []
                selectedGenreNames.removeAll()
            }
        }
    }
}

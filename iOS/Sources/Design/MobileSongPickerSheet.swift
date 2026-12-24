import SonoKeepCore
import SwiftUI

/// Pick one song from the whole library. Used wherever a tool asks for "song A" or "song B".
/// The search runs off the main thread, so typing stays smooth in very large libraries.
struct MobileSongPickerSheet: View {
    /// A song the tool proposes, with a word on why.
    struct Suggestion: Identifiable, Sendable {
        let track: Track
        var note: String?
        var id: UUID { track.id }
    }

    let title: LocalizedStringKey
    let tracks: [Track]
    var suggestions: [Suggestion] = []
    var excludedTrackID: UUID?
    let onSelect: (Track) -> Void
    let onCancel: () -> Void

    @State private var searchText = ""
    @State private var results: Results?

    private struct Results: Sendable {
        var suggestions: [Suggestion]
        var tracks: [Track]
    }

    var body: some View {
        NavigationStack {
            Group {
                if let results {
                    if results.tracks.isEmpty && results.suggestions.isEmpty && !query.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    } else if results.tracks.isEmpty && results.suggestions.isEmpty {
                        ContentUnavailableView("No Songs", systemImage: "music.note",
                                               description: Text("Songs you sync or import will appear here."))
                    } else {
                        list(results)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .searchable(text: $searchText, prompt: "Search songs, artists, or albums")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            .task(id: query) { await search() }
        }
        .mobileSheetTheme()
        .mobilePresentationSizingPage()
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func list(_ results: Results) -> some View {
        MobileList {
            if !results.suggestions.isEmpty {
                Section("Matched Editions") {
                    ForEach(results.suggestions) { item in
                        row(item.track, note: item.note)
                    }
                }
            }
            Section("All Library Songs") {
                ForEach(results.tracks) { track in
                    row(track, note: nil)
                }
            }
        }
        .mobileGroupedListSurface()
    }

    private func row(_ track: Track, note: String?) -> some View {
        let details = [track.artistDisplay, track.album, note ?? track.format.displayName]
        return Button {
            onSelect(track)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(details.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondaryInk)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func search() async {
        let query = query
        if !query.isEmpty, results != nil {
            // Wait for a short pause in typing.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
        let tracks = tracks
        let suggestions = suggestions
        let excluded = excludedTrackID
        let search = Task.detached(priority: .userInitiated) {
            Results(
                suggestions: suggestions.filter { Self.matches($0.track, query) },
                tracks: tracks.filter { $0.id != excluded && !Task.isCancelled && Self.matches($0, query) }
            )
        }
        let found = await withTaskCancellationHandler {
            await search.value
        } onCancel: {
            search.cancel()
        }
        guard !Task.isCancelled else { return }
        results = found
    }

    private nonisolated static func matches(_ track: Track, _ query: String) -> Bool {
        query.isEmpty
            || track.displayTitle.localizedCaseInsensitiveContains(query)
            || track.artistDisplay.localizedCaseInsensitiveContains(query)
            || track.album.localizedCaseInsensitiveContains(query)
            || track.format.displayName.localizedCaseInsensitiveContains(query)
    }
}

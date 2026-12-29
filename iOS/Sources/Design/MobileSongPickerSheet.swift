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
    var tracksVersion: Int = 0
    var suggestions: [Suggestion] = []
    var excludedTrackID: UUID? = nil
    var excludedTrackIDs: Set<UUID> = []
    var includeTrack: (@Sendable (Track) -> Bool)? = nil
    let onSelect: (Track) -> Void
    let onCancel: () -> Void

    @State private var searchText = ""
    @State private var results: Results?

    struct Results: Sendable {
        var suggestions: [Suggestion]
        var tracks: [Track]
    }

    struct SearchTaskID: Equatable {
        let query: String
        let tracksVersion: Int
        let trackCount: Int
        let suggestionIDs: [UUID]
        let excludedTrackID: UUID?
        let excludedTrackIDs: Set<UUID>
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
            .task(id: searchTaskID) { await search() }
        }
        .mobileSheetTheme()
        .mobilePresentationSizingPage()
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchTaskID: SearchTaskID {
        Self.searchTaskID(
            query: query,
            tracksVersion: tracksVersion,
            tracks: tracks,
            suggestions: suggestions,
            excludedTrackID: excludedTrackID,
            excludedTrackIDs: excludedTrackIDs
        )
    }

    nonisolated static func searchTaskID(
        query: String,
        tracksVersion: Int,
        tracks: [Track],
        suggestions: [Suggestion] = [],
        excludedTrackID: UUID? = nil,
        excludedTrackIDs: Set<UUID> = []
    ) -> SearchTaskID {
        SearchTaskID(
            query: query,
            tracksVersion: tracksVersion,
            trackCount: tracks.count,
            suggestionIDs: suggestions.map(\.id),
            excludedTrackID: excludedTrackID,
            excludedTrackIDs: excludedTrackIDs
        )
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
        let excludedIDs = excludedTrackIDs
        let include = includeTrack
        let search = Task.detached(priority: .userInitiated) {
            Self.filterResults(
                tracks: tracks,
                suggestions: suggestions,
                excludedTrackID: excluded,
                excludedTrackIDs: excludedIDs,
                includeTrack: include,
                query: query
            )
        }
        let found = await withTaskCancellationHandler {
            await search.value
        } onCancel: {
            search.cancel()
        }
        guard !Task.isCancelled, let found else { return }
        results = found
    }

    nonisolated static func filterResults(
        tracks: [Track],
        suggestions: [Suggestion],
        excludedTrackID: UUID? = nil,
        excludedTrackIDs: Set<UUID> = [],
        includeTrack: (@Sendable (Track) -> Bool)? = nil,
        query: String,
        isCancelled: @Sendable () -> Bool = { Task.isCancelled }
    ) -> Results? {
        if isCancelled() { return nil }
        let matchedSuggestions: [Suggestion]
        if query.isEmpty {
            matchedSuggestions = suggestions
        } else {
            var filtered: [Suggestion] = []
            filtered.reserveCapacity(suggestions.count)
            for item in suggestions {
                if isCancelled() { return nil }
                if matches(item.track, query) {
                    filtered.append(item)
                }
            }
            matchedSuggestions = filtered
        }

        if query.isEmpty && excludedTrackID == nil && excludedTrackIDs.isEmpty && includeTrack == nil {
            return Results(suggestions: matchedSuggestions, tracks: tracks)
        }

        var matchedTracks: [Track] = []
        if query.isEmpty {
            matchedTracks.reserveCapacity(tracks.count)
        }
        for index in tracks.indices {
            if (index & 0xFF) == 0 && isCancelled() { return nil }
            let track = tracks[index]
            if let excludedTrackID, track.id == excludedTrackID { continue }
            if !excludedTrackIDs.isEmpty, excludedTrackIDs.contains(track.id) { continue }
            if let includeTrack, !includeTrack(track) { continue }
            if query.isEmpty || matches(track, query) {
                matchedTracks.append(track)
            }
        }
        if isCancelled() { return nil }
        return Results(suggestions: matchedSuggestions, tracks: matchedTracks)
    }

    private nonisolated static func matches(_ track: Track, _ query: String) -> Bool {
        query.isEmpty
            || track.displayTitle.localizedStandardContains(query)
            || track.artistDisplay.localizedStandardContains(query)
            || track.album.localizedStandardContains(query)
            || track.format.displayName.localizedStandardContains(query)
    }
}

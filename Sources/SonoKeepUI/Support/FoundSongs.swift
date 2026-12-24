import SonoKeepCore
import SwiftUI

/// The songs a picker offers for the typed words. The whole library is searched away from the main thread.
struct FoundSongs<Content: View>: View {
    @EnvironmentObject private var appState: AppState
    let query: String
    let limit: Int
    /// Gets nil until the first search is done.
    @ViewBuilder let content: ([Track]?) -> Content
    @State private var songs: [Track]? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content(songs) }
            .task(id: "\(query)|\(appState.libraryDataRevision)") {
                let words = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if songs != nil && !words.isEmpty {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                }
                let library = appState.allTracks
                let most = limit
                let search = Task.detached(priority: .userInitiated) { songsFound(for: words, in: library, limit: most) }
                let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
                guard !Task.isCancelled else { return }
                songs = found
            }
    }
}

/// Expects lowercase words.
func songsFound(for words: String, in library: [Track], limit: Int) -> [Track] {
    if words.isEmpty { return Array(library.prefix(limit)) }
    var found: [Track] = []
    for index in library.indices {
        if Task.isCancelled || found.count >= limit { break }
        if library[index].displayTitle.lowercased().contains(words)
            || library[index].artistDisplay.lowercased().contains(words)
            || library[index].album.lowercased().contains(words)
            || library[index].format.displayName.lowercased().contains(words) {
            found.append(library[index])
        }
    }
    return found
}

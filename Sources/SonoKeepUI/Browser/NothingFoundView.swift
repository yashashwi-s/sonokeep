import SwiftUI
import SonoKeepCore

extension AppState {
    /// The page has no songs only because of the search or the filters above it. "No Artists" would be wrong then.
    var searchHidesAllSongs: Bool {
        isListReady && displayedTracks.isEmpty && libraryStats.totalTracks > 0 && hasActiveTrackFilters
    }
}

/// What a page says when the search or the filters let no song through, the same as beside the song list.
struct NothingFoundView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Group {
            if !appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                SonoKeepUnavailableView.search(text: appState.searchQuery)
            } else {
                SonoKeepUnavailableView(
                    String(localized: "No Matching Tracks"),
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("No tracks match the active filters.")
                ) {
                    Button("Clear Filters") {
                        if appState.focusFilter.isActive { appState.clearFocusFilter() }
                        if !appState.columnBrowserSelections.isEmpty || !appState.extraFacetSelections.isEmpty {
                            appState.clearColumnBrowserSelections()
                        }
                        if !appState.metadataPivotFilters.isEmpty { appState.clearAllMetadataPivotFilters() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

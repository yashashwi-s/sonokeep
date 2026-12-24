import Foundation
import SonoKeepCore

/// How the songs of a playlist can be put in order for good. The best rated, most played and newest come first.
enum PlaylistOrder: String, CaseIterable, Identifiable {
    case title, artist, album, year, duration, rating, playCount, dateAdded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return String(localized: "Title")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .year: return String(localized: "Year")
        case .duration: return String(localized: "Length")
        case .rating: return String(localized: "Rating")
        case .playCount: return String(localized: "Play Count")
        case .dateAdded: return String(localized: "Date Added")
        }
    }

    var sort: TrackSortSpec {
        switch self {
        case .title, .artist, .album, .year, .duration: return TrackSortSpec(field: rawValue, ascending: true)
        case .rating, .playCount, .dateAdded: return TrackSortSpec(field: rawValue, ascending: false)
        }
    }

    /// The copies of a song stay together. Songs that are not in `sorted` stay at the end in their old order.
    static func ids(_ ids: [UUID], like sorted: [UUID]) -> [UUID] {
        let ranks = Dictionary(sorted.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return ids.enumerated()
            .map { (id: $0.element, place: $0.offset, rank: ranks[$0.element] ?? Int.max) }
            .sorted { ($0.rank, $0.place) < ($1.rank, $1.place) }
            .map { $0.id }
    }

    /// Only the first copy of every song.
    static func withoutCopies(_ ids: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        return ids.filter { seen.insert($0).inserted }
    }
}

@MainActor
extension AppState {
    /// Changes the order of the playlist itself, not only of the list on the screen.
    func sortManualPlaylist(id: UUID, by order: PlaylistOrder) async {
        let undoManager = self.undoManager, root = primaryState ?? self
        guard let before = root.manualPlaylists.first(where: { $0.id == id })?.trackIDs else { return }
        let tracks = await root.resolveFullTracks(ids: PlaylistOrder.withoutCopies(before))
        let spec = order.sort
        let after = await Task.detached(priority: .userInitiated) {
            PlaylistOrder.ids(before, like: AppState.staticSortTracks(tracks, by: spec, virtualTags: []).map(\.id))
        }.value
        // Somebody may have changed the playlist while the songs were read.
        guard let playlist = root.manualPlaylists.first(where: { $0.id == id }), playlist.trackIDs == before else { return }
        await root.setManualPlaylistTrackIDs(
            playlistID: id, trackIDs: after, actionName: String(localized: "Reorder Playlist"),
            toastTitle: String(localized: "Playlist Sorted"), toastDetail: playlist.name, undoManager: undoManager
        )
    }

    /// Keeps the first copy of every song.
    func removeDuplicates(fromManualPlaylist id: UUID) async {
        let undoManager = self.undoManager, root = primaryState ?? self
        guard let playlist = root.manualPlaylists.first(where: { $0.id == id }) else { return }
        let kept = PlaylistOrder.withoutCopies(playlist.trackIDs)
        await root.setManualPlaylistTrackIDs(
            playlistID: id, trackIDs: kept, actionName: String(localized: "Remove Duplicates"),
            toastTitle: String(localized: "Removed from \(playlist.name)"),
            toastDetail: countText(playlist.trackIDs.count - kept.count, "track"), undoManager: undoManager
        )
    }
}


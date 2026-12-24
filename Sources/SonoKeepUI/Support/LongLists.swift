import Foundation
import SonoKeepCore

/// Freeing 50,000 songs takes as long as copying them. Whoever lets go of a list last pays for it, and after a click that
/// was the main thread. A list handed over here is kept until the window has stopped drawing it, then freed in the background.
enum LongLists {
    /// Shorter lists are not worth the detour.
    static let isLong = 2_000

    /// Whether both are the same list in memory, without comparing songs.
    static func isSame(_ a: [Track], _ b: [Track]) -> Bool {
        a.count == b.count && a.withUnsafeBufferPointer { first in b.withUnsafeBufferPointer { first.baseAddress == $0.baseAddress } }
    }

    static func letGo<Kept: Sendable>(_ kept: Kept) {
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            withExtendedLifetime(kept) {}
        }
    }

    static func letGo(_ songs: [Track]) {
        guard songs.count > isLong else { return }
        letGo([songs])
    }

    static func letGo(_ songs: [UUID: Track]) {
        guard songs.count > isLong else { return }
        letGo([songs])
    }

    static func letGo(_ groups: [String: [Track]]) {
        guard groups.values.reduce(0, { $0 + $1.count }) > isLong else { return }
        letGo([groups])
    }
}

/// A long list of songs in the order of a column, worked out away from the main thread. The songs show at once in the order
/// they came in, which is nearly always the right one already; after a click on a column the old order stays until the new one is there.
@MainActor
final class OrderedSongs: ObservableObject {
    struct Request: Equatable {
        let revision: Int
        let count: Int
        let sort: TrackSortSpec
        let virtualTags: [VirtualTagDefinition]
    }

    @Published private(set) var songs: [Track] = []
    /// Which list `songs` belongs to, and a number that changes with every new order.
    private(set) var revision: Int?
    private(set) var turn = 0
    private var lastSort: TrackSortSpec?

    nonisolated static func isNeeded(for songs: [Track]) -> Bool { songs.count > LongLists.isLong }

    /// What the table shows now for `list`.
    func shown(_ list: [Track], revision listRevision: Int) -> [Track] {
        revision == listRevision && songs.count == list.count ? songs : list
    }

    func order(_ list: [Track], for request: Request) async {
        let sorted = await Task.detached(priority: .userInitiated) {
            AppState.staticSortTracks(list, by: request.sort, virtualTags: request.virtualTags)
        }.value
        guard !Task.isCancelled else { return }
        let clicked = lastSort != nil && lastSort != request.sort
        lastSort = request.sort
        if !clicked, LongLists.isSame(sorted, list) {
            // The list is shown as it came, and that is right.
            close()
            return
        }
        let old = songs
        turn &+= 1
        revision = request.revision
        songs = sorted
        LongLists.letGo(old)
    }

    func close() {
        guard revision != nil else { return }
        LongLists.letGo(songs)
        songs = []
        revision = nil
    }
}

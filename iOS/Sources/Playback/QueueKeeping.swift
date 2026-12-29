import Foundation
import SonoKeepCore

/// What of the queue can be saved for later. A saved queue and a playlist only hold the IDs of songs in the library,
/// and songs that play from a music server are not there: they were counted as saved, and gone when the queue was opened
/// again.
struct QueueKeeping {
    var keptIDs: [UUID] = []
    var leavesSongsOut = false

    /// Not a single song of the queue could be brought back.
    var isImpossible: Bool { leavesSongsOut && keptIDs.isEmpty }

    /// Said before saving, and nil when every song is kept.
    var note: String? {
        guard leavesSongsOut else { return nil }
        return isImpossible ? Self.onlyServerSongs
            : String(localized: "Songs from a server are left out. Only songs in your library can be saved.")
    }

    static var onlyServerSongs: String {
        String(localized: "These songs come from a server. Only songs in your library can be saved.")
    }

    init() {}

    init(queue: [Track], isInLibrary: (UUID) -> Bool) {
        keptIDs = queue.map(\.id).filter(isInLibrary)
        leavesSongsOut = keptIDs.count < queue.count
    }

    /// While the library is still being read, or could not be read, nobody knows which songs are missing in it.
    @MainActor
    init(queue: [Track], library: MobileLibraryStore?) {
        let couldNotRead = library.map { $0.isEmpty && $0.lastErrorMessage != nil } ?? false
        guard let library, library.hasCompletedInitialLoad, !couldNotRead else {
            self.init(queue: queue, isInLibrary: { _ in true })
            return
        }
        self.init(queue: queue, isInLibrary: { library.track(by: $0) != nil })
    }
}

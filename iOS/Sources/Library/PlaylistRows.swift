import Foundation
import SonoKeepCore

/// One row on the page of a playlist.
struct PlaylistRow: Identifiable {
    /// Not a text: a playlist of 50,000 songs would write 50,000 of them whenever its page is drawn.
    struct ID: Hashable {
        let song: UUID
        let occurrence: Int
    }

    let slot: Int
    /// The place among the songs on this device, in the order of the playlist itself.
    let position: Int
    let id: ID
    let shared: SharedSong
    var track: Track { shared.song }
}

/// The songs of a playlist that are on this device. "Save Queue as Playlist" makes one of the whole library with a tap.
struct PlaylistRows {
    let rows: [PlaylistRow]
    let songs: [SharedSong]
    let songIDs: [UUID]
    let slots: [Int]
    let seconds: Double

    init(of trackIDs: [UUID], song: (UUID) -> SharedSong?) {
        var counts: [UUID: Int] = [:]
        var rows: [PlaylistRow] = []
        rows.reserveCapacity(trackIDs.count)
        var seconds = 0.0
        for (slot, id) in trackIDs.enumerated() {
            guard let shared = song(id) else { continue }
            let occurrence = counts[id, default: 0]
            counts[id] = occurrence + 1
            seconds += shared.song.effectiveDurationSeconds
            rows.append(PlaylistRow(
                slot: slot, position: rows.count, id: PlaylistRow.ID(song: id, occurrence: occurrence), shared: shared
            ))
        }
        self.rows = rows
        self.songs = rows.map(\.shared)
        self.songIDs = rows.map(\.id.song)
        self.slots = rows.map(\.slot)
        self.seconds = seconds
    }
}

/// What the page of a playlist shows, kept while the playlist and the songs of the library stay the same. The page is
/// drawn again at every play and pause, every change of song and every letter of a new name.
final class PlaylistPageRows {
    private var known: (trackIDs: [UUID], version: Int, content: PlaylistRows)?
    private var arranged: (sortedIDs: [UUID], rows: [PlaylistRow])?

    /// `version` counts the changes of the library's songs.
    func content(of trackIDs: [UUID], version: Int, song: (UUID) -> SharedSong?) -> PlaylistRows {
        if let known, known.version == version, known.trackIDs == trackIDs { return known.content }
        let content = PlaylistRows(of: trackIDs, song: song)
        known = (trackIDs, version, content)
        arranged = nil
        return content
    }

    /// The rows given out last, in the order of `sortedIDs`.
    func rows(as sortedIDs: [UUID]) -> [PlaylistRow] {
        guard let known else { return [] }
        if let arranged, arranged.sortedIDs == sortedIDs { return arranged.rows }
        let rows = PlaylistSongOrder.arrange(known.content.rows, as: sortedIDs, id: \.id.song)
        arranged = (sortedIDs, rows)
        return rows
    }
}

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

private func sameUUIDs(_ lhs: [UUID], _ rhs: [UUID]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    let sameBuffer = lhs.withUnsafeBufferPointer { a in
        rhs.withUnsafeBufferPointer { b in
            a.baseAddress == b.baseAddress
        }
    }
    return sameBuffer || lhs == rhs
}

/// The songs of a playlist that are on this device. "Save Queue as Playlist" makes one of the whole library with a tap.
struct PlaylistRows {
    let rows: [PlaylistRow]
    let songs: [SharedSong]
    let songIDs: [UUID]
    let slots: [Int]
    let seconds: Double
    fileprivate let positionsByTrackID: [UUID: [Int]]

    init(of trackIDs: [UUID], song: (UUID) -> SharedSong?) {
        let cap = trackIDs.count
        var positions: [UUID: [Int]] = Dictionary(minimumCapacity: cap)
        var rows: [PlaylistRow] = []
        rows.reserveCapacity(cap)
        var songs: [SharedSong] = []
        songs.reserveCapacity(cap)
        var songIDs: [UUID] = []
        songIDs.reserveCapacity(cap)
        var slots: [Int] = []
        slots.reserveCapacity(cap)
        var seconds = 0.0
        for (slot, id) in trackIDs.enumerated() {
            guard let shared = song(id) else { continue }
            let rowIndex = rows.count
            let occurrence: Int
            if var existing = positions[id] {
                occurrence = existing.count
                existing.append(rowIndex)
                positions[id] = existing
            } else {
                occurrence = 0
                positions[id] = [rowIndex]
            }
            seconds += shared.song.effectiveDurationSeconds
            rows.append(PlaylistRow(
                slot: slot, position: rowIndex, id: PlaylistRow.ID(song: id, occurrence: occurrence), shared: shared
            ))
            songs.append(shared)
            songIDs.append(id)
            slots.append(slot)
        }
        self.rows = rows
        self.songs = songs
        self.songIDs = songIDs
        self.slots = slots
        self.seconds = seconds
        self.positionsByTrackID = positions
    }

    private init(
        rows: [PlaylistRow],
        songs: [SharedSong],
        songIDs: [UUID],
        slots: [Int],
        seconds: Double,
        positionsByTrackID: [UUID: [Int]]
    ) {
        self.rows = rows
        self.songs = songs
        self.songIDs = songIDs
        self.slots = slots
        self.seconds = seconds
        self.positionsByTrackID = positionsByTrackID
    }

    /// Updates only the rows whose track ID is in `changedIDs` in O(k) instead of rebuilding all N rows.
    /// Returns `nil` if a track disappeared and a full rebuild is required.
    fileprivate func patching(
        _ changedIDs: Set<UUID>,
        song: (UUID) -> SharedSong?
    ) -> (content: PlaylistRows, updatedByID: [UUID: SharedSong])? {
        var matchedIDs: [UUID] = []
        for id in changedIDs where positionsByTrackID[id] != nil {
            matchedIDs.append(id)
        }
        guard !matchedIDs.isEmpty else { return (self, [:]) }

        var nextRows = rows
        var nextSongs = songs
        var nextSeconds = seconds
        var updatedByID: [UUID: SharedSong] = Dictionary(minimumCapacity: matchedIDs.count)
        for id in matchedIDs {
            guard let live = song(id), let positions = positionsByTrackID[id] else { return nil }
            updatedByID[id] = live
            for pos in positions {
                let old = nextRows[pos]
                nextSeconds += live.song.effectiveDurationSeconds - old.shared.song.effectiveDurationSeconds
                nextRows[pos] = PlaylistRow(slot: old.slot, position: old.position, id: old.id, shared: live)
                nextSongs[pos] = live
            }
        }
        let rebuilt = PlaylistRows(
            rows: nextRows,
            songs: nextSongs,
            songIDs: songIDs,
            slots: slots,
            seconds: max(0.0, nextSeconds),
            positionsByTrackID: positionsByTrackID
        )
        return (rebuilt, updatedByID)
    }
}

/// What the page of a playlist shows, kept while the playlist and the songs of the library stay the same. The page is
/// drawn again at every play and pause, every change of song and every letter of a new name.
final class PlaylistPageRows {
    private var known: (trackIDs: [UUID], version: Int, content: PlaylistRows)?
    private var arranged: (sortedIDs: [UUID], rows: [PlaylistRow], positionsByTrackID: [UUID: [Int]])?

    /// `version` counts the changes of the library's songs.
    func content(
        of trackIDs: [UUID],
        version: Int,
        changedIDs: ((Int) -> Set<UUID>?)? = nil,
        song: (UUID) -> SharedSong?
    ) -> PlaylistRows {
        if let known, sameUUIDs(known.trackIDs, trackIDs) {
            if known.version == version { return known.content }
            if let delta = changedIDs?(known.version),
               let patched = known.content.patching(delta, song: song) {
                self.known = (trackIDs, version, patched.content)
                if !patched.updatedByID.isEmpty, var existingArranged = arranged {
                    var nextArrangedRows = existingArranged.rows
                    for (id, live) in patched.updatedByID {
                        guard let positions = existingArranged.positionsByTrackID[id] else { continue }
                        for pos in positions {
                            let old = nextArrangedRows[pos]
                            nextArrangedRows[pos] = PlaylistRow(slot: old.slot, position: old.position, id: old.id, shared: live)
                        }
                    }
                    existingArranged.rows = nextArrangedRows
                    arranged = existingArranged
                }
                return patched.content
            }
        }
        let content = PlaylistRows(of: trackIDs, song: song)
        known = (trackIDs, version, content)
        arranged = nil
        return content
    }

    /// The rows given out last, in the order of `sortedIDs`.
    func rows(as sortedIDs: [UUID]) -> [PlaylistRow] {
        guard let known else { return [] }
        if let arranged, sameUUIDs(arranged.sortedIDs, sortedIDs) { return arranged.rows }
        let rows = PlaylistSongOrder.arrange(known.content.rows, as: sortedIDs, id: \.id.song)
        var positions: [UUID: [Int]] = Dictionary(minimumCapacity: rows.count)
        for (idx, row) in rows.enumerated() {
            positions[row.id.song, default: []].append(idx)
        }
        arranged = (sortedIDs, rows, positions)
        return rows
    }
}

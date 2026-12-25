import Foundation
import SonoKeepCore

/// One copy of a song that the artist, the genres, the folders and the smart playlists it belongs to have in common.
///
/// A `Track` takes 1.3 kilobytes without its texts, so a list that holds 50,000 of them takes 65 MB. The library kept
/// eight such lists, and twice as many while it was read again. iOS ends an app at about 2 GB on a phone with 4 GB of
/// memory, and the largest one first when another app needs room. A place in a list of these takes 8 bytes.
final class SharedSong: Identifiable, Hashable, Sendable {
    let song: Track
    var id: UUID { song.id }

    init(_ song: Track) { self.song = song }

    static func == (lhs: SharedSong, rhs: SharedSong) -> Bool {
        lhs === rhs || lhs.song == rhs.song
    }

    func hash(into hasher: inout Hasher) { hasher.combine(song.id) }
}

/// Every song of the library by its ID.
struct SongTable: Sendable {
    private var songs: [UUID: SharedSong] = [:]

    init(_ library: [Track] = []) {
        songs.reserveCapacity(library.count)
        for song in library { songs[song.id] = SharedSong(song) }
    }

    var count: Int { songs.count }

    var ids: Dictionary<UUID, SharedSong>.Keys { songs.keys }

    /// The songs in no particular order.
    var all: [Track] { songs.values.map(\.song) }

    subscript(id: UUID) -> Track? {
        get { songs[id]?.song }
        set { songs[id] = newValue.map { SharedSong($0) } }
    }

    func contains(_ id: UUID) -> Bool { songs[id] != nil }

    func shared(_ id: UUID) -> SharedSong? { songs[id] }

    /// The library's own copy, so that a list does not add another one.
    func shared(_ song: Track) -> SharedSong { songs[song.id] ?? SharedSong(song) }
}

extension Array where Element == Track {
    /// Mixes numbers and collects the songs once. The system's way moves whole songs of 1.3 KB around: with 50,000 of
    /// them "Shuffle" took twice as long to answer.
    func shuffled() -> [Track] {
        indices.shuffled().map { self[$0] }
    }
}

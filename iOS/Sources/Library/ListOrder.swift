import Foundation
import SonoKeepCore

/// The order somebody chose for the page of all songs, so that it is still there the next time.
/// The filter is not remembered: a list that hides songs days later looks like lost music.
struct RememberedSongOrder: Equatable {
    var sort: MobileSongSortOption = .title
    var ascending = true

    private static let sortKey = "audio.sonokeep.songs.sortOption.v1"
    private static let ascendingKey = "audio.sonokeep.songs.sortAscending.v1"

    static func load(from defaults: UserDefaults = .standard) -> RememberedSongOrder {
        guard let raw = defaults.string(forKey: sortKey), let sort = MobileSongSortOption(rawValue: raw) else {
            return RememberedSongOrder()
        }
        return RememberedSongOrder(sort: sort, ascending: defaults.bool(forKey: ascendingKey))
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(sort.rawValue, forKey: Self.sortKey)
        defaults.set(ascending, forKey: Self.ascendingKey)
    }
}

/// The order somebody chose for the page of all albums.
enum RememberedAlbumOrder {
    private static let key = "audio.sonokeep.albumsGrid.sortOption.v1"

    static func load(from defaults: UserDefaults = .standard) -> MobileAlbumSortOption {
        defaults.string(forKey: key).flatMap(MobileAlbumSortOption.init(rawValue:)) ?? .artist
    }

    static func save(_ sort: MobileAlbumSortOption, to defaults: UserDefaults = .standard) {
        defaults.set(sort.rawValue, forKey: key)
    }
}

/// How the page of a playlist shows its songs. Only the page changes: the playlist itself, its order on the Mac and
/// everything else that plays it stay as they are.
enum PlaylistSongOrder {
    /// Nothing chosen means the order of the playlist itself.
    static let choices: [MobileSongSortOption] = [.title, .artist, .album]
    private static let key = "audio.sonokeep.playlist.songOrder.v1"

    static func load(for playlistID: UUID, from defaults: UserDefaults = .standard) -> MobileSongSortOption? {
        let raw = (defaults.dictionary(forKey: key) as? [String: String])?[playlistID.uuidString]
        return raw.flatMap(MobileSongSortOption.init(rawValue:)).flatMap { choices.contains($0) ? $0 : nil }
    }

    static func save(_ sort: MobileSongSortOption?, for playlistID: UUID, to defaults: UserDefaults = .standard) {
        var all = (defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
        all[playlistID.uuidString] = sort?.rawValue
        defaults.set(all, forKey: key)
    }

    /// The songs in the chosen order, the same as on the page of all songs.
    static func sortedIDs(of tracks: [Track], by sort: MobileSongSortOption, names: SongNameOrder) -> [UUID] {
        SongListQuery(filter: .all, sort: sort, ascending: true, version: 0).rows(in: tracks, order: names).map(\.id)
    }

    /// Puts the rows in the order of `sortedIDs`. A song that is in the playlist twice stays twice, and one that came
    /// after the sorting stands at the end until it is sorted too.
    static func arrange<Row>(_ rows: [Row], as sortedIDs: [UUID], id: (Row) -> UUID) -> [Row] {
        var firstByID: [UUID: Row] = Dictionary(minimumCapacity: rows.count)
        var extraByID: [UUID: [Row]] = [:]
        for row in rows {
            let key = id(row)
            if firstByID[key] == nil {
                firstByID[key] = row
            } else {
                extraByID[key, default: []].append(row)
            }
        }
        var result: [Row] = []
        result.reserveCapacity(rows.count)
        for songID in sortedIDs {
            if let first = firstByID.removeValue(forKey: songID) {
                result.append(first)
                if let extras = extraByID.removeValue(forKey: songID) {
                    result.append(contentsOf: extras)
                }
            }
        }
        if !firstByID.isEmpty {
            for row in rows where firstByID[id(row)] != nil {
                result.append(row)
            }
        }
        return result
    }
}

/// The playlists songs were added to last. Somebody who fills one playlist song by song finds it at the top.
enum RecentPlaylists {
    /// With fewer playlists all of them are in sight anyway.
    static let shortList = 8
    static let limit = 3
    private static let key = "audio.sonokeep.playlist.recentlyUsed.v1"

    static func used(_ playlistID: UUID, defaults: UserDefaults = .standard) {
        let id = playlistID.uuidString
        let others = (defaults.stringArray(forKey: key) ?? []).filter { $0 != id }
        defaults.set(Array(([id] + others).prefix(limit)), forKey: key)
    }

    /// Newest first, without those that are gone.
    static func offered(from playlists: [ManualPlaylist], defaults: UserDefaults = .standard) -> [ManualPlaylist] {
        guard playlists.count > shortList else { return [] }
        return (defaults.stringArray(forKey: key) ?? []).compactMap { id in
            playlists.first { $0.id.uuidString == id }
        }
    }
}

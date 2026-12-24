import Foundation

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

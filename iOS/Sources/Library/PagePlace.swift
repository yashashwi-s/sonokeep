import Foundation
import SonoKeepCore

/// What the page of an album showed last. The page was opened with an ID made from the names of the album and its artist.
/// After either was edited the newer ID leads on, and after the next edit one of the songs does. A song alone was not
/// enough: removing exactly that one closed the page of an album that was still there.
struct AlbumPagePlace: Equatable {
    let albumID: String
    let songID: UUID?

    init(_ album: GroupedAlbum) {
        albumID = album.id
        songID = album.tracks.first?.id
    }

    @MainActor
    func album(in store: MobileLibraryStore) -> GroupedAlbum? {
        store.album(by: albumID) ?? songID.flatMap { store.album(containing: $0) }
    }
}

/// The same for the page of an artist, whose key is the name itself.
struct ArtistPagePlace: Equatable {
    let artistKey: String
    let songID: UUID?

    init(_ artist: MobileArtistGroup) {
        artistKey = artist.id
        songID = artist.songs.first?.id
    }

    @MainActor
    func artist(in store: MobileLibraryStore) -> MobileArtistGroup? {
        if let known = store.artist(byNormalizedKey: artistKey) { return known }
        guard let songID, let track = store.track(by: songID) else { return nil }
        if let listed = store.listedArtist(of: songID) { return listed }
        return store.resolvedArtistKey(for: track.artistDisplay).flatMap { store.artist(byNormalizedKey: $0) }
    }
}

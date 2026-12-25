import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

/// What every right-click menu of one song has in common: its playlists, its album and artist, and its file.
/// The same words in the same order in the player, the queue and the album page.
/// With several selected songs, playlists and Finder take all of them, as in the song list.
struct SongPlacesMenu: View {
    let track: Track
    let appState: AppState
    /// The album page is the album already, and has more to do with the file.
    var isOnAlbumPage = false
    var selection: [Track] = []

    /// The artist the song list goes to as well.
    static func artist(of track: Track) -> String {
        track.albumArtistDisplay.isEmpty ? track.primaryArtist : track.albumArtistDisplay
    }

    var body: some View {
        let playlists = appState.manualPlaylists
        let holding = playlists.filter { $0.trackIDs.contains(track.id) }
        let artist = Self.artist(of: track)
        let songs = selection.isEmpty ? [track] : selection
        AddToPlaylistMenu(newName: songs.count > 1 && !track.album.isEmpty ? track.album : track.displayTitle, appState: appState) { songs }
        if !holding.isEmpty {
            Menu("Show in Playlists") {
                ForEach(holding) { playlist in
                    Button(playlist.name) { appState.navigate(to: .manualPlaylist(playlist.id)) }
                }
            }
        }
        Divider()
        if !isOnAlbumPage, !track.album.isEmpty {
            Button("Go to Album") { appState.goToAlbum(for: track) }
        }
        if !artist.isEmpty {
            Button("Go to Artist") { appState.goToArtist(named: artist, otherwise: track.primaryArtist) }
        }
        if !isOnAlbumPage {
            Divider()
            Button("Reveal in Finder") { FinderIntegration.revealInFinder(tracks: songs.filter { !$0.isOffline }) }
                .disabled(songs.allSatisfy { $0.isOffline || $0.filePath.isEmpty })
        }
    }
}

/// "Add to Playlist" of songs that may have to be read first, such as those of an album cover.
struct AddToPlaylistMenu: View {
    /// What a new playlist is called.
    let newName: String
    let appState: AppState
    let songs: @MainActor () async -> [Track]

    var body: some View {
        let playlists = appState.manualPlaylists
        Menu("Add to Playlist") {
            ForEach(playlists) { playlist in
                Button(playlist.name) {
                    Task { await appState.addTracks(await songs().map(\.id), toManualPlaylist: playlist.id) }
                }
            }
            if !playlists.isEmpty { Divider() }
            Button("New Playlist from Selection") {
                Task {
                    let ids = await songs().map(\.id)
                    if !ids.isEmpty { await appState.createManualPlaylist(name: newName, trackIDs: ids) }
                }
            }
        }
    }
}

/// The part of an album cover's right-click menu that it shares with the menu of a song.
struct AlbumPlacesMenu: View {
    let album: String
    let artist: String
    let appState: AppState
    let songs: @MainActor () async -> [Track]

    var body: some View {
        AddToPlaylistMenu(newName: album, appState: appState, songs: songs)
        if !artist.isEmpty {
            Divider()
            Button("Go to Artist") { goToArtist() }
        }
    }

    private func goToArtist() {
        guard artist == "Various Artists" else { return appState.goToArtist(named: artist) }
        // Only a name of ours when no song has it as a tag. Then nobody of that name is on the Artists page.
        Task {
            if await songs().contains(where: { $0.albumArtists.contains(artist) }) {
                appState.goToArtist(named: artist)
            } else {
                appState.showToast(String(localized: "No Artist Page for “\(GroupedNames.shown(artist))”"))
            }
        }
    }
}

/// Shows the files of an album. Whether its drive is there is only known once the songs are read.
struct RevealAlbumButton: View {
    let appState: AppState
    let songs: @MainActor () async -> [Track]

    var body: some View {
        Button("Reveal in Finder") {
            Task {
                let online = await songs().filter { !$0.isOffline && !$0.filePath.isEmpty }
                guard !online.isEmpty else {
                    appState.showToast(String(localized: "Offline"), detail: String(localized: "Reconnect the music folder and try again."))
                    return
                }
                FinderIntegration.revealInFinder(tracks: online)
            }
        }
    }
}

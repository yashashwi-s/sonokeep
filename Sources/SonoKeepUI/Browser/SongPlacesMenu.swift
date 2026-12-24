import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

/// What every right-click menu of one song has in common: its playlists, its album and artist, and its file.
/// The same words in the same order in the player, the queue and the album page.
struct SongPlacesMenu: View {
    let track: Track
    let appState: AppState
    var showsAlbum = true

    /// The artist the song list goes to as well.
    static func artist(of track: Track) -> String {
        track.albumArtistDisplay.isEmpty ? track.primaryArtist : track.albumArtistDisplay
    }

    var body: some View {
        let playlists = appState.manualPlaylists
        let holding = playlists.filter { $0.trackIDs.contains(track.id) }
        let artist = Self.artist(of: track)
        Menu("Add to Playlist") {
            ForEach(playlists) { playlist in
                Button(playlist.name) { Task { await appState.addTracks([track.id], toManualPlaylist: playlist.id) } }
            }
            if !playlists.isEmpty { Divider() }
            Button("New Playlist from Selection") {
                Task { await appState.createManualPlaylist(name: track.displayTitle, trackIDs: [track.id]) }
            }
        }
        if !holding.isEmpty {
            Menu("Show in Playlists") {
                ForEach(holding) { playlist in
                    Button(playlist.name) { appState.navigate(to: .manualPlaylist(playlist.id)) }
                }
            }
        }
        Divider()
        if showsAlbum, !track.album.isEmpty {
            Button("Go to Album") { appState.goToAlbum(for: track) }
        }
        if !artist.isEmpty {
            Button("Go to Artist") { appState.goToArtist(named: artist) }
        }
        Button("Reveal in Finder") { FinderIntegration.revealInFinder(tracks: [track]) }
            .disabled(track.isOffline || track.filePath.isEmpty)
    }
}

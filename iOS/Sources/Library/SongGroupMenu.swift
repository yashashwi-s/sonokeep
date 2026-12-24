import SonoKeepCore
import SwiftUI

/// The menu behind a long press or a right-click on something that holds songs: an artist, a genre, a playlist.
/// The songs are only collected when one of its rows is chosen.
struct SongGroupMenuContent: View {
    let store: MobileLibraryStore
    /// Greys the rows out: there would be nothing to play.
    var isEmpty = false
    let songs: @MainActor () -> [Track]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Not set on every page. Without it nothing could show the list of playlists.
    @Environment(\.songPageOpener) private var opener

    var body: some View {
        Group { rows }.disabled(isEmpty)
    }

    @ViewBuilder
    private var rows: some View {
        Button {
            store.play(tracks: songs(), startingAt: 0)
        } label: {
            Label("Play", systemImage: "play")
        }
        Button {
            store.play(tracks: songs().shuffled(), startingAt: 0)
        } label: {
            Label("Shuffle", systemImage: "shuffle")
        }
        Button {
            enqueue { store.playNext($0) }
        } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button {
            enqueue { store.addToQueue($0) }
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
        if let opener {
            Divider()
            Button {
                let ids = songs().map(\.id)
                if !ids.isEmpty { opener.songsForPlaylist = SongPick(trackIDs: ids) }
            } label: {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
        }
    }

    private func enqueue(_ add: ([Track]) -> Void) {
        let chosen = songs()
        guard !chosen.isEmpty else { return }
        add(chosen)
        MobileHaptics.queueAdded(reduceMotion: reduceMotion)
    }
}

extension View {
    /// Play, Shuffle, Play Next, Add to Queue and Add to Playlist for everything a row stands for.
    func songGroupMenu(store: MobileLibraryStore, isEmpty: Bool = false, songs: @escaping @MainActor () -> [Track]) -> some View {
        contextMenu {
            SongGroupMenuContent(store: store, isEmpty: isEmpty, songs: songs)
        }
    }
}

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

/// Play, Play Next and Add to Queue for the songs somebody marked in a list, or for all songs of an open page.
struct MarkedSongsMenuContent: View {
    let store: MobileLibraryStore
    /// Not on pages that have a Play button.
    var showsPlay = true
    /// The songs in the order of the list.
    let songs: @MainActor () -> [Track]
    var onDone: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The marked songs in the order they are shown in, not in the order they were tapped.
    static func songs(marked: Set<UUID>, in list: [Track]) -> [Track] {
        list.filter { marked.contains($0.id) }
    }

    var body: some View {
        if showsPlay {
            Button {
                use { store.play(tracks: $0, startingAt: 0) }
            } label: {
                Label("Play", systemImage: "play")
            }
        }
        Button {
            use {
                store.playNext($0)
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
            }
        } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button {
            use {
                store.addToQueue($0)
                MobileHaptics.queueAdded(reduceMotion: reduceMotion)
            }
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
    }

    private func use(_ action: ([Track]) -> Void) {
        let chosen = songs()
        guard !chosen.isEmpty else { return }
        action(chosen)
        onDone()
    }
}

extension View {
    /// Play, Shuffle, Play Next, Add to Queue and Add to Playlist for everything a row stands for.
    /// `onDelete` is for playlists: it also works while they are empty, and asks before anything is deleted.
    func songGroupMenu(
        store: MobileLibraryStore, isEmpty: Bool = false, onDelete: (() -> Void)? = nil,
        songs: @escaping @MainActor () -> [Track]
    ) -> some View {
        contextMenu {
            SongGroupMenuContent(store: store, isEmpty: isEmpty, songs: songs)
            if let onDelete {
                Divider()
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }
}

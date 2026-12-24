import Foundation
import SonoKeepCore
import SwiftUI

extension MobileSongSwipeAction {
    func label(loved: Bool) -> String {
        self == .toggleLove ? (loved ? String(localized: "Remove from Loved") : String(localized: "Love Song")) : title
    }

    /// Does what was chosen in Settings. The two last closures open the sheets of the page the song is on.
    @MainActor
    func perform(
        on track: Track,
        store: MobileLibraryStore,
        reduceMotion: Bool,
        addToPlaylist: ([UUID]) -> Void,
        editTags: ([Track]) -> Void
    ) {
        switch self {
        case .playNext:
            store.playNext([track])
            MobileHaptics.queueAdded(reduceMotion: reduceMotion)
        case .addToQueue:
            store.addToQueue([track])
            MobileHaptics.queueAdded(reduceMotion: reduceMotion)
        case .addToPlaylist:
            addToPlaylist([track.id])
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        case .editTags:
            editTags([track])
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        case .toggleLove:
            Task {
                await store.toggleLoved(for: track)
                if store.track(by: track.id)?.isLoved == !track.isLoved {
                    MobileHaptics.loveToggled(isLoved: !track.isLoved, reduceMotion: reduceMotion)
                }
            }
        case .none:
            break
        }
    }
}

/// One edge of a song's row in a `List`.
struct SongSwipeEdge: ViewModifier {
    let edge: HorizontalEdge
    let action: MobileSongSwipeAction
    let loved: Bool
    let perform: () -> Void

    func body(content: Content) -> some View {
        if action == .none {
            content
        } else {
            content.swipeActions(edge: edge) {
                Button(action: perform) {
                    Label(action.label(loved: loved),
                          systemImage: action == .toggleLove && loved ? "heart.slash" : action.symbol)
                }
                .tint(action == .toggleLove ? Color.pink : (edge == .leading ? Color.indigo : StudioSRGB(r: 18, g: 127, b: 146).color))
                .accessibilityLabel(action.label(loved: loved))
            }
        }
    }
}

/// The swipes chosen in Settings, for the songs of albums, artists, genres, folders and playlists.
/// Rows outside a `List` have no swipes; there the same things are in the menu of the song.
struct MobileSongSwipes: ViewModifier {
    let track: Track
    let store: MobileLibraryStore
    let addToPlaylist: ([UUID]) -> Void
    let editTags: ([Track]) -> Void
    /// Set in a playlist, where the trailing swipe takes the song out of it. A row with swipes of its own gets no
    /// Delete button from `onDelete` any more.
    let removeFromPlaylist: (() -> Void)?

    @AppStorage(MobileSongSwipeAction.leadingKey) private var leading = MobileSongSwipeAction.defaultLeading
    @AppStorage(MobileSongSwipeAction.trailingKey) private var trailing = MobileSongSwipeAction.defaultTrailing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        track: Track,
        store: MobileLibraryStore,
        addToPlaylist: @escaping ([UUID]) -> Void,
        editTags: @escaping ([Track]) -> Void,
        removeFromPlaylist: (() -> Void)? = nil
    ) {
        self.track = track
        self.store = store
        self.addToPlaylist = addToPlaylist
        self.editTags = editTags
        self.removeFromPlaylist = removeFromPlaylist
    }

    func body(content: Content) -> some View {
        trailingEdge(of: content.modifier(
            SongSwipeEdge(edge: .leading, action: leading, loved: track.isLoved) { perform(leading) }
        ))
    }

    @ViewBuilder
    private func trailingEdge(of row: some View) -> some View {
        if let removeFromPlaylist {
            // Without the destructive role: the list would take the row away before the playlist has changed.
            // No full swipe: nothing puts the song back to its place, so removing it takes a tap.
            row.swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Remove", action: removeFromPlaylist)
                    .tint(.red)
            }
        } else {
            row.modifier(
                SongSwipeEdge(edge: .trailing, action: trailing, loved: track.isLoved) { perform(trailing) }
            )
        }
    }

    private func perform(_ action: MobileSongSwipeAction) {
        action.perform(on: track, store: store, reduceMotion: reduceMotion,
                       addToPlaylist: addToPlaylist, editTags: editTags)
    }
}

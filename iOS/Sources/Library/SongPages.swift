import SonoKeepCore
import SwiftUI

/// A page a song leads to from its menu.
enum SongPage: Hashable, Identifiable {
    case album(String)
    case artist(String)

    var id: Self { self }

    @MainActor
    static func albumPage(of track: Track, in store: MobileLibraryStore) -> SongPage? {
        store.album(containing: track.id).map { .album($0.id) }
    }

    /// The page of the song's own artist, or of the album's artist when the song's has none.
    @MainActor
    static func artistPage(of track: Track, in store: MobileLibraryStore) -> SongPage? {
        if let key = store.resolvedArtistKey(for: track.artistDisplay) { return .artist(key) }
        guard let album = store.album(containing: track.id) else { return nil }
        return store.resolvedArtistKey(for: album.albumArtist).map { .artist($0) }
    }
}

/// Opens the album or the artist of a song from its menu. One object for a whole page, so that
/// opening something does not draw every row of a long list again.
@MainActor
final class SongPageOpener: ObservableObject {
    @Published var page: SongPage?
    /// The song whose details are shown.
    @Published var info: Track?
    /// The songs of an artist, a genre or a folder that go into a playlist.
    @Published var songsForPlaylist: SongPick?
    /// The page the song is on. Its menu does not offer to open that one again.
    let current: SongPage?

    init(current: SongPage? = nil) {
        self.current = current
    }
}

struct SongPick: Identifiable {
    let id = UUID()
    let trackIDs: [UUID]
}

private struct SongPageOpenerKey: EnvironmentKey {
    static let defaultValue: SongPageOpener? = nil
}

extension EnvironmentValues {
    /// Set on pages that can open the album and the artist of a song. Menus elsewhere leave these out.
    var songPageOpener: SongPageOpener? {
        get { self[SongPageOpenerKey.self] }
        set { self[SongPageOpenerKey.self] = newValue }
    }
}

private struct SongPagesModifier: ViewModifier {
    let store: MobileLibraryStore
    let onOpen: () -> Void
    @StateObject private var opener: SongPageOpener

    init(store: MobileLibraryStore, current: SongPage?, onOpen: @escaping () -> Void) {
        self.store = store
        self.onOpen = onOpen
        _opener = StateObject(wrappedValue: SongPageOpener(current: current))
    }

    func body(content: Content) -> some View {
        content
            .environment(\.songPageOpener, opener)
            .navigationDestination(item: $opener.page) { page in
                destination(page)
            }
            .sheet(item: $opener.info) { track in
                SongInfoSheet(track: track, store: store)
                    .mobileSheetTheme()
            }
            .sheet(item: $opener.songsForPlaylist) { pick in
                AddToPlaylistSheet(trackIDs: pick.trackIDs, store: store)
                    .mobileSheetTheme()
            }
            .onChange(of: opener.page) { _, page in
                if page != nil { onOpen() }
            }
    }

    @ViewBuilder
    private func destination(_ page: SongPage) -> some View {
        switch page {
        case .album(let id): AlbumDetailView(albumID: id, store: store)
        case .artist(let key): ArtistDetailView(artistKey: key, store: store)
        }
    }
}

extension View {
    /// Song menus on this page get "Go to Album" and "Go to Artist". The page has to be inside a navigation stack.
    func opensSongPages(
        store: MobileLibraryStore, from current: SongPage? = nil, onOpen: @escaping () -> Void = {}
    ) -> some View {
        modifier(SongPagesModifier(store: store, current: current, onOpen: onOpen))
    }
}

/// "Go to Album" and "Go to Artist" for the menu of a song.
struct SongPageButtons: View {
    let track: Track
    let store: MobileLibraryStore
    @Environment(\.songPageOpener) private var opener

    var body: some View {
        if let opener {
            if let album = SongPage.albumPage(of: track, in: store), album != opener.current {
                Button {
                    opener.page = album
                } label: {
                    Label("Go to Album", systemImage: "square.stack")
                }
            }
            if !track.artistDisplay.isEmpty, let artist = SongPage.artistPage(of: track, in: store), artist != opener.current {
                Button {
                    opener.page = artist
                } label: {
                    Label("Go to Artist", systemImage: "music.mic")
                }
            }
        }
    }
}

/// Hands a copy of the song's file to another app, AirDrop or Files. The file itself stays as it is.
struct ShareSongFileButton: View {
    let track: Track

    /// Nothing for a song that is only a part of a longer file: the whole album would be shared.
    static func file(of track: Track) -> URL? {
        guard track.filePath.hasPrefix("/"), track.cueStartSeconds == nil else { return nil }
        return URL(fileURLWithPath: track.filePath)
    }

    var body: some View {
        if let file = Self.file(of: track) {
            ShareLink(item: file, preview: SharePreview(track.displayTitle)) {
                Label("Share Song File", systemImage: "square.and.arrow.up")
            }
        }
    }
}

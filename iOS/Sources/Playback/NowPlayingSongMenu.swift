import SwiftUI
import SonoKeepCore

private struct NowPlayingLibraryKey: EnvironmentKey {
    static let defaultValue: MobileLibraryStore? = nil
}

extension EnvironmentValues {
    var nowPlayingLibrary: MobileLibraryStore? {
        get { self[NowPlayingLibraryKey.self] }
        set { self[NowPlayingLibraryKey.self] = newValue }
    }
}

/// The same actions are available in the compact player, the split player and its own window.
/// Destinations capture the song the listener chose even if playback advances during an edit.
struct NowPlayingSongMenu: View {
    let track: Track
    @ObservedObject var store: MobileLibraryStore
    /// The colour of the icons beside it. Without one it takes the quieter text colour of the look.
    var ink: Color? = nil
    /// Tells the player that a page from this menu lies over it, so that reel, cassette and disc stop drawing.
    var coversPlayer: Binding<Bool>? = nil
    @Environment(\.mobilePlaybackController) private var playback
    @Environment(\.mobileStudio) private var studio
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var customizing = false
    @State private var destination: Destination?

    private enum Destination: Identifiable {
        case album(String), artist(String), playlist(UUID), tags(Track), info(Track)
        case harmonicDial(Track), editionCompare(Track), blindABX(Track)

        var id: String {
            switch self {
            case .album(let key): return "album-\(key)"
            case .artist(let key): return "artist-\(key)"
            case .playlist(let id): return "playlist-\(id)"
            case .tags(let song): return "tags-\(song.id)"
            case .info(let song): return "info-\(song.id)"
            case .harmonicDial(let song): return "harmonic-\(song.id)"
            case .editionCompare(let song): return "compare-\(song.id)"
            case .blindABX(let song): return "abx-\(song.id)"
            }
        }
    }

    /// Playlists, hearts, stars and tags belong to songs in the library. For one from a music server they looked as if
    /// they worked, and were gone at the next start.
    private var keepsChanges: Bool {
        !QueueKeeping(queue: [track], library: store).isImpossible
    }

    private var showsPage: Bool { customizing || destination != nil }

    var body: some View {
        Menu {
            // What people do every day comes first. The list is longer than the screen of a small iPhone.
            if keepsChanges {
                dailyActions
            } else {
                Text("This song plays from a server and is not in your library.")
            }
            Divider()
            pages
            stopAfterCurrent
            fileActions
            Divider()
            tools
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.headline)
                .foregroundStyle(ink ?? palette.secondaryInk)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .mobilePointerHover(.highlight)
        .accessibilityLabel("More song actions")
        .accessibilityValue(track.displayTitle)
        .onChange(of: showsPage) { _, shown in coversPlayer?.wrappedValue = shown }
        .onDisappear { coversPlayer?.wrappedValue = false }
        .sheet(isPresented: $customizing) {
            MobilePlayerStudio()
                .mobilePresentationSizingPage()
        }
        .sheet(item: $destination) { selection in
            Group {
                switch selection {
                case .album(let id):
                    detail { AlbumDetailView(albumID: id, store: store) }
                case .artist(let key):
                    detail { ArtistDetailView(artistKey: key, store: store) }
                case .playlist(let id):
                    AddToPlaylistSheet(trackIDs: [id], store: store)
                case .tags(let song):
                    MobileTagEditorSheet(tracks: [song], store: store)
                case .info(let song):
                    SongInfoSheet(track: song, store: store)
                case .harmonicDial(let song):
                    MobileHarmonicDial(track: song, store: store, playback: playback ?? studio.playback)
                case .editionCompare(let song):
                    MobileEditionCompareView(trackA: song, store: store, playback: playback ?? studio.playback)
                case .blindABX(let song):
                    MobileABXView(trackA: song, store: store, playback: playback ?? studio.playback)
                }
            }
            .mobileSheetTheme()
            .mobilePresentationSizingPage()
        }
    }

    @ViewBuilder
    private var dailyActions: some View {
        Button {
            destination = .playlist(track.id)
        } label: {
            Label("Add to Playlist", systemImage: "text.badge.plus")
        }
        Button {
            MobileHaptics.loveToggled(isLoved: !track.isLoved, reduceMotion: reduceMotion)
            Task { await store.toggleLoved(for: track) }
        } label: {
            Label(track.isLoved ? "Remove from Loved" : "Love Song",
                  systemImage: track.isLoved ? "heart.slash" : "heart")
        }
        MobileStarRatingMenu(currentRating: track.rating) { stars in
            Task { await store.setStarRating(stars, for: [track.id]) }
        }
    }

    @ViewBuilder
    private var pages: some View {
        if let album = store.album(containing: track.id) {
            Button {
                destination = .album(album.id)
            } label: {
                Label("Go to Album", systemImage: "square.stack")
            }
            // Artists listed by song have no "Various Artists": the page would only say "Artist Not Found".
            if let key = store.resolvedArtistKey(for: album.albumArtist) {
                Button {
                    destination = .artist(key)
                } label: {
                    Label(album.albumArtist == track.artistDisplay ? "Go to Artist" : "Go to Album Artist",
                          systemImage: "music.mic")
                }
            } else if case .artist(let key)? = SongPage.artistPage(of: track, in: store) {
                Button {
                    destination = .artist(key)
                } label: {
                    Label("Go to Artist", systemImage: "music.mic")
                }
            }
            Divider()
        }
    }

    @ViewBuilder
    private var stopAfterCurrent: some View {
        if let playback {
            StopRows(playback: playback, session: playback.albumSessionController)
            Divider()
        }
    }

    @ViewBuilder
    private var fileActions: some View {
        if keepsChanges {
            Button {
                destination = .tags(track)
            } label: {
                Label("Edit Tags", systemImage: "tag")
            }
        }
        ShareSongFileButton(track: track)
        Button {
            destination = .info(track)
        } label: {
            Label("Song Info", systemImage: "info.circle")
        }
    }

    @ViewBuilder
    private var tools: some View {
        ForEach(MusicSurface.allCases, id: \.self) { MusicEntry(surface: $0, track: track) }
        Button("Harmonic Dial", systemImage: "dial.medium") { destination = .harmonicDial(track) }
        Button("Compare Editions", systemImage: "slider.horizontal.2.rectangle.and.arrow.triangle.2.circlepath") {
            destination = .editionCompare(track)
        }
        Button("Blind ABX Test", systemImage: "ear.badge.checkmark") { destination = .blindABX(track) }
        Divider()
        Button("Customize Player", systemImage: "slider.horizontal.3") { customizing = true }
    }

    private func detail<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { destination = nil }
                    }
                }
        }
        .mobilePresentationSizingPage()
    }
}

/// What ends the music, or the fixed order of an Album Session. On the iPhone nothing else led out of a session, and
/// shuffle stayed locked until another album was started. It watches the player, so that the words are never old ones.
private struct StopRows: View {
    @ObservedObject var playback: MobilePlaybackController
    @ObservedObject var session: MobileAlbumSessionController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            playback.stopAfterCurrentTrack.toggle()
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        } label: {
            Label(
                playback.stopAfterCurrentTrack ? "Cancel Stop After Current" : "Stop After Current",
                systemImage: playback.stopAfterCurrentTrack ? "stop.circle.fill" : "stop.circle"
            )
        }
        if session.isSessionActive {
            Button("End Album Session", systemImage: "record.circle", role: .destructive) {
                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                Task { _ = await session.endSession(playback: playback) }
            }
        }
    }
}

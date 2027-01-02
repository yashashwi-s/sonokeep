import SonoKeepCore
import SwiftUI

struct MusicCleanupError: LocalizedError {
    let count: Int
    var errorDescription: String? {
        let files = count == 1 ? String(localized: "one audio file remains") : String(localized: "\(count) audio files remain")
        return String(localized: "The songs were removed from your library, but \(files) in SonoKeep storage.")
    }
}

/// One submission per form. Dismissal lives inside the success path of the caller.
@MainActor
final class LibraryChange: ObservableObject {
    struct Failure: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
    }

    @Published private(set) var isWorking = false
    @Published var failure: Failure?
    private let presence = PagePresence()
    private let router: MobileIntentRouter

    init(router: MobileIntentRouter? = nil) {
        self.router = router ?? .shared
    }

    func pageAppeared() { presence.appeared() }

    /// Back and another tab can be tapped while a change is being saved, and the page of an album closes by itself with
    /// its last song. A problem the page did not get to show is then said by the window.
    func pageDisappeared() {
        presence.disappeared()
        guard presence.isLeft, let unseen = failure else { return }
        failure = nil
        router.say(unseen.detail, title: unseen.title)
    }

    private func say(_ problem: Failure) {
        if presence.isLeft {
            router.say(problem.detail, title: problem.title)
        } else {
            failure = problem
        }
    }

    func perform(_ failureTitle: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        failure = nil
        // Leaving the app right after the tap must not stop the change half-way.
        let time = MobileBackgroundTime("Library change")
        Task {
            defer {
                isWorking = false
                time.end()
            }
            do { try await work() }
            catch let error as MusicCleanupError {
                MobileHaptics.error()
                say(Failure(title: String(localized: "Some storage is still in use"), detail: error.plainText))
            }
            catch {
                MobileHaptics.error()
                say(Failure(
                    title: failureTitle,
                    detail: UserFacingErrorFormatter.format(error, fallback: String(localized: "Please try again."))
                ))
            }
        }
    }
}

/// A button of words only that answers a touch on 44 by 44 points. A frame around such a button makes it look as tall,
/// but only the words themselves take the touch.
struct MobileTextButtonStyle: ButtonStyle {
    var tinted = true
    @Environment(\.isEnabled) private var isEnabled

    init(tinted: Bool = true) {
        self.tinted = tinted
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.foreground))
            .opacity(isEnabled ? (configuration.isPressed ? 0.4 : 1) : 0.35)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Shows its content only when the work behind it is still going on after 0.3 seconds. What is ready sooner shows nothing.
struct MobileLateView<Content: View>: View {
    private let content: Content
    @State private var isDue = false

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ZStack {
            if isDue {
                content
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { isDue = true }
        }
    }
}

extension View {
    @MainActor
    func libraryChangeFeedback(_ change: LibraryChange) -> some View {
        disabled(change.isWorking)
            .overlay {
                if change.isWorking {
                    MobileLateView {
                        ProgressView()
                            .padding(16)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                            .accessibilityLabel("Updating library")
                    }
                }
            }
            .alert(item: Binding(get: { change.failure }, set: { change.failure = $0 })) { failure in
                Alert(title: Text(failure.title), message: Text(failure.detail), dismissButton: .default(Text("OK")))
            }
            .onAppear { change.pageAppeared() }
            .onDisappear { change.pageDisappeared() }
    }
}

/// Freeze the exact songs at the moment a removal is requested, including during a sync.
struct SongRemoval {
    let ids: [UUID]
    let title: String

    init(_ tracks: [Track], album: String? = nil) {
        ids = tracks.map(\.id)
        let name = album ?? (tracks.count == 1 ? tracks.first?.displayTitle : nil)
        title = name.map { String(localized: "Remove “\($0)” from This Device?") } ?? String(localized: "Remove Songs from This Device?")
    }
}

private struct SongRemovalConfirmation: ViewModifier {
    let store: MobileLibraryStore
    @Binding var request: SongRemoval?
    let onSuccess: @MainActor () -> Void
    @StateObject private var removal = LibraryChange()

    func body(content: Content) -> some View {
        content
            .libraryChangeFeedback(removal)
            .confirmationDialog(
                request?.title ?? String(localized: "Remove from This Device?"),
                isPresented: Binding(
                    get: { request != nil },
                    set: { if !$0 { request = nil } }
                ),
                titleVisibility: .visible,
                presenting: request
            ) { removalRequest in
                Button("Remove \(MobileLibraryFormatting.songCountLabel(removalRequest.ids.count))", role: .destructive) {
                    removal.perform(String(localized: "Couldn't remove these songs")) {
                        do {
                            try await store.deleteTracks(ids: removalRequest.ids, removeManagedLocalFiles: true)
                        } catch let leftover as MusicCleanupError {
                            onSuccess() // The songs are gone, only a file stayed behind.
                            throw leftover
                        }
                        onSuccess()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("SonoKeep will remove these songs from this library and delete local copies that no other song uses. Files on your Mac and in other folders will stay unchanged.")
            }
    }
}

extension View {
    func confirmSongRemoval(_ request: Binding<SongRemoval?>, store: MobileLibraryStore, onSuccess: @escaping @MainActor () -> Void = {}) -> some View {
        modifier(SongRemovalConfirmation(store: store, request: request, onSuccess: onSuccess))
    }
}

// MARK: - Shared Library UI Components (Play/Shuffle, Error Banner, Rich Track Row & Actions)

struct MobileLibraryErrorBanner: View {
    let message: String
    let onRetry: (() -> Void)?
    let onDismiss: () -> Void

    @Environment(\.mobileThemePalette) private var palette

    var body: some View {
        // Beside "Erneut versuchen" a sentence kept two words a line on an iPhone, and none with the largest text.
        ViewThatFits(in: .horizontal) {
            banner(retryIsBelow: false)
            banner(retryIsBelow: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.separator.opacity(0.6), lineWidth: palette.hairlineWidth)
        )
    }

    @ViewBuilder private func banner(retryIsBelow: Bool) -> some View {
        if retryIsBelow {
            VStack(alignment: .leading, spacing: 4) {
                messageRow(showsRetry: false)
                retryButton
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            messageRow(showsRetry: true)
        }
    }

    private func messageRow(showsRetry: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(palette.cautionColor)
                .accessibilityHidden(true)

            Text(message)
                .font(.footnote)
                .foregroundStyle(palette.primaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)

            if showsRetry { retryButton }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss error")
        }
    }

    @ViewBuilder private var retryButton: some View {
        if let onRetry {
            Button("Try Again", action: onRetry)
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }
}

struct MobilePlayShuffleBar: View {
    let playTitle: LocalizedStringKey
    let isDisabled: Bool
    let regularMaxWidth: CGFloat?
    let onPlay: () -> Void
    let onShuffle: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(
        playTitle: LocalizedStringKey = "Play",
        isDisabled: Bool = false,
        regularMaxWidth: CGFloat? = 380,
        onPlay: @escaping () -> Void,
        onShuffle: @escaping () -> Void
    ) {
        self.playTitle = playTitle
        self.isDisabled = isDisabled
        self.regularMaxWidth = regularMaxWidth
        self.onPlay = onPlay
        self.onShuffle = onShuffle
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    playButton(oneLine: false)
                    shuffleButton(oneLine: false)
                }
            } else {
                // "Ordner abspielen" does not fit beside "Zufällig" on a small iPhone. Two rows read better than one
                // button of two lines next to one of a single line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        playButton(oneLine: true)
                        shuffleButton(oneLine: true)
                    }
                    VStack(spacing: 10) {
                        playButton(oneLine: false)
                        shuffleButton(oneLine: false)
                    }
                }
            }
        }
        .frame(maxWidth: (horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize) ? regularMaxWidth : .infinity, alignment: .leading)
    }
}

extension MobilePlayShuffleBar {
    private func playButton(oneLine: Bool) -> some View {
        Button(action: onPlay) {
            Label(playTitle, systemImage: "play.fill")
                .mobileButtonLabel()
                .lineLimit(oneLine ? 1 : nil)
                .fixedSize(horizontal: oneLine, vertical: false)
                .frame(maxWidth: .infinity, minHeight: 30) // 44 points with the button's own edge
        }
        .buttonStyle(.borderedProminent)
        .mobileProminentButtonTint()
        .mobilePointerHover(.highlight)
        .disabled(isDisabled)
    }

    private func shuffleButton(oneLine: Bool) -> some View {
        Button(action: onShuffle) {
            Label("Shuffle", systemImage: "shuffle")
                .mobileButtonLabel()
                .lineLimit(oneLine ? 1 : nil)
                .fixedSize(horizontal: oneLine, vertical: false)
                .frame(maxWidth: .infinity, minHeight: 30) // 44 points with the button's own edge
        }
        .buttonStyle(.bordered)
        .mobilePointerHover(.highlight)
        .disabled(isDisabled)
    }
}

extension View {
    /// Puts the Play and Shuffle buttons on the page itself, as wide as the cards below, instead of in a card.
    func mobilePlayBarRow() -> some View {
        listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

struct MobileTrackActionsMenuContent: View {
    let track: Track
    let store: MobileLibraryStore
    let onPlay: (() -> Void)?
    let onAddToPlaylist: ([UUID]) -> Void
    let onEditTags: ([Track]) -> Void
    let onRequestRemoval: (SongRemoval) -> Void
    /// Set on the page of a playlist.
    var onRemoveFromPlaylist: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let liveTrack = store.track(by: track.id) ?? track
        if let onPlay {
            Button(action: onPlay) {
                Label("Play", systemImage: "play")
            }
        }
        Button {
            store.playNext([liveTrack])
            MobileHaptics.queueAdded(reduceMotion: reduceMotion)
        } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button {
            store.addToQueue([liveTrack])
            MobileHaptics.queueAdded(reduceMotion: reduceMotion)
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
        Button {
            onAddToPlaylist([liveTrack.id])
        } label: {
            Label("Add to Playlist", systemImage: "text.badge.plus")
        }
        Divider()
        SongPageButtons(track: liveTrack, store: store)
        Button {
            let targetLoved = !liveTrack.isLoved
            Task {
                await store.setLoved(targetLoved, for: [liveTrack.id])
                if store.track(by: liveTrack.id)?.isLoved == targetLoved {
                    MobileHaptics.loveToggled(isLoved: targetLoved, reduceMotion: reduceMotion)
                }
            }
        } label: {
            Label(
                liveTrack.isLoved ? "Remove from Loved" : "Love Song",
                systemImage: liveTrack.isLoved ? "heart.slash" : "heart"
            )
        }
        MobileStarRatingMenu(currentRating: liveTrack.rating) { stars in
            Task { await store.setStarRating(stars, for: [liveTrack.id]) }
        }
        Button {
            onEditTags([liveTrack])
        } label: {
            Label("Edit Tags", systemImage: "tag")
        }
        ShareSongFileButton(track: liveTrack)
        SongInfoButton(track: liveTrack)
        Divider()
        if let onRemoveFromPlaylist {
            Button(action: onRemoveFromPlaylist) {
                Label("Remove from Playlist", systemImage: "minus.circle")
            }
        }
        Button(role: .destructive) {
            onRequestRemoval(SongRemoval([liveTrack]))
        } label: {
            Label("Remove from Device", systemImage: "trash")
        }
    }
}

/// What a long touch on an album offers, the same wherever one is shown.
struct MobileAlbumActionsMenuContent: View {
    let album: GroupedAlbum
    let store: MobileLibraryStore
    let onAddToPlaylist: (GroupedAlbum) -> Void
    let onEditTags: (GroupedAlbum) -> Void
    let onRequestRemoval: (SongRemoval) -> Void
    /// Called before the album starts, for a page that has something else on its way to the player.
    var onWillPlay: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.songPageOpener) private var opener

    var body: some View {
        Button {
            onWillPlay()
            store.playAlbum(album, shuffled: false)
        } label: {
            Label("Play", systemImage: "play")
        }
        Button {
            onWillPlay()
            store.playAlbum(album, shuffled: true)
        } label: {
            Label("Shuffle", systemImage: "shuffle")
        }
        Button {
            store.playNext(album.tracks)
            MobileHaptics.queueAdded(reduceMotion: reduceMotion)
        } label: {
            Label("Play Next", systemImage: "text.insert")
        }
        Button {
            store.addToQueue(album.tracks)
            MobileHaptics.queueAdded(reduceMotion: reduceMotion)
        } label: {
            Label("Add to Queue", systemImage: "text.append")
        }
        Button {
            onAddToPlaylist(album)
        } label: {
            Label("Add to Playlist", systemImage: "text.badge.plus")
        }
        Divider()
        if let opener, let key = store.resolvedArtistKey(for: album.albumArtist), SongPage.artist(key) != opener.current {
            Button {
                opener.page = SongPage.artist(key)
            } label: {
                Label("Go to Artist", systemImage: "music.mic")
            }
        }
        Button {
            onEditTags(album)
        } label: {
            Label("Edit Album Tags", systemImage: "tag")
        }
        Divider()
        Button(role: .destructive) {
            onRequestRemoval(SongRemoval(album.tracks, album: album.title.shownName))
        } label: {
            Label("Remove from Device", systemImage: "trash")
        }
    }
}

struct MobileRichTrackRow: View {
    let track: Track
    let subtitle: String
    let showArtwork: Bool
    let isPlayingThis: Bool
    let isPlaybackPlaying: Bool
    let store: MobileLibraryStore
    let onPlay: () -> Void
    let onAddToPlaylist: ([UUID]) -> Void
    let onEditTags: ([Track]) -> Void
    let onRequestRemoval: (SongRemoval) -> Void
    let onRemoveFromPlaylist: (() -> Void)?

    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        track: Track,
        subtitle: String? = nil,
        showArtwork: Bool = true,
        isPlayingThis: Bool? = nil,
        isPlaybackPlaying: Bool? = nil,
        store: MobileLibraryStore,
        onPlay: @escaping () -> Void,
        onAddToPlaylist: @escaping ([UUID]) -> Void,
        onEditTags: @escaping ([Track]) -> Void,
        onRequestRemoval: @escaping (SongRemoval) -> Void,
        onRemoveFromPlaylist: (() -> Void)? = nil
    ) {
        self.track = track
        self.subtitle = subtitle ?? track.artistDisplay
        self.showArtwork = showArtwork
        self.isPlayingThis = isPlayingThis ?? (store.nowPlayingTrackID == track.id)
        self.isPlaybackPlaying = isPlaybackPlaying ?? store.isPlaybackPlaying
        self.store = store
        self.onPlay = onPlay
        self.onAddToPlaylist = onAddToPlaylist
        self.onEditTags = onEditTags
        self.onRequestRemoval = onRequestRemoval
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
    }

    var body: some View {
        let track = store.track(by: self.track.id) ?? self.track
        HStack(spacing: 8) {
            Button(action: onPlay) {
                HStack(spacing: 12) {
                    if showArtwork && !dynamicTypeSize.isAccessibilitySize {
                        ZStack {
                            MobileArtworkImage(
                                artworkHash: track.artworkHash,
                                trackFilePath: track.artworkFallbackFilePath,
                                size: 44,
                                cornerRadius: 6,
                                cache: store.artworkCache
                            )
                            .frame(width: 44, height: 44)

                            if isPlayingThis {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.black.opacity(0.45))
                                    .frame(width: 44, height: 44)
                                Image(systemName: isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .accessibilityHidden(true)
                    } else if isPlayingThis {
                        Image(systemName: isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                            .font(.caption)
                            .foregroundStyle(palette.accentColor)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(.body.weight(isPlayingThis ? .semibold : .regular))
                            .foregroundStyle(isPlayingThis ? palette.accentColor : palette.primaryInk)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        }
                    }

                    Spacer(minLength: 8)

                    if track.isLoved {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(palette.accentColor)
                            .accessibilityLabel(Track.lovedWord)
                    }

                    if !dynamicTypeSize.isAccessibilitySize {
                        Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .monospacedDigit()
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isPlayingThis ? (isPlaybackPlaying ? "Playing" : "Paused") : "")
            .accessibilityHint("Plays this song")

            Menu {
                MobileTrackActionsMenuContent(
                    track: track,
                    store: store,
                    onPlay: onPlay,
                    onAddToPlaylist: onAddToPlaylist,
                    onEditTags: onEditTags,
                    onRequestRemoval: onRequestRemoval,
                    onRemoveFromPlaylist: onRemoveFromPlaylist
                )
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(palette.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .mobilePointerHover(.highlight)
            .accessibilityLabel("More actions for \(track.displayTitle)")
        }
        .mobilePointerHover(.highlight)
        .mobileDraggableTrack(track)
        .contextMenu {
            MobileTrackActionsMenuContent(
                track: track,
                store: store,
                onPlay: onPlay,
                onAddToPlaylist: onAddToPlaylist,
                onEditTags: onEditTags,
                onRequestRemoval: onRequestRemoval,
                onRemoveFromPlaylist: onRemoveFromPlaylist
            )
        }
        .modifier(MobileSongSwipes(
            track: track,
            store: store,
            addToPlaylist: onAddToPlaylist,
            editTags: onEditTags,
            removeFromPlaylist: onRemoveFromPlaylist
        ))
    }
}

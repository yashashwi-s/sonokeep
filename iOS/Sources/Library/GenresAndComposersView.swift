import SonoKeepCore
import SwiftUI

public struct GenresListView: View {
    @ObservedObject private var store: MobileLibraryStore

    public init(store: MobileLibraryStore) { self.store = store }

    public var body: some View {
        CategoryBrowser(store: store, groups: store.genres, title: "Genres", symbol: "guitars",
                        emptyHint: "Genres appear once songs have genre tags.", allowsPinning: true)
    }
}

public struct ComposersListView: View {
    @ObservedObject private var store: MobileLibraryStore
    @State private var composers: [ClassicalComposerNode]?

    public init(store: MobileLibraryStore) { self.store = store }

    public var body: some View {
        Group {
            if let composers {
                if composers.isEmpty {
                    ContentUnavailableView("No Composers", systemImage: "music.quarternote.3",
                                           description: Text("Add composer or work tags to browse recordings."))
                } else {
                    List(composers) { composer in
                        NavigationLink {
                            ComposerWorks(composer: composer, store: store)
                        } label: {
                            HStack(spacing: 12) {
                                MobileArtworkImage(artworkHash: composer.artworkHash, trackFilePath: nil,
                                                   size: 48, cornerRadius: 8, cache: store.artworkCache)
                                    .frame(width: 48, height: 48).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(composer.composer).font(.headline)
                                    let works = composer.works.count
                                    Text("\(works) \(works == 1 ? "work" : "works") · \(recordingSummary(composer.recordingCount, composer.totalDurationSeconds))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.mobileGroupedListSurface()
                }
            } else {
                ProgressView("Organizing works…")
            }
        }
        .navigationTitle("Composers")
        .iPadNowPlayingToolbarItem()
        .task(id: store.searchIndexVersion) {
            let tracks = store.tracks
            let index = await Task.detached(priority: .userInitiated) {
                ClassicalRepertoireIndex.build(from: tracks)
            }.value
            if !Task.isCancelled { composers = index }
        }
    }
}

private func recordingSummary(_ count: Int, _ duration: Double) -> String {
    "\(count) \(count == 1 ? "recording" : "recordings") · \(MobileLibraryFormatting.totalDurationSummary(duration))"
}

private struct ComposerWorks: View {
    let composer: ClassicalComposerNode
    @ObservedObject var store: MobileLibraryStore

    var body: some View {
        let tracks = composer.trackIDs.compactMap { store.track(by: $0) }
        let untagged = tracks.filter {
            ($0.work ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            ($0.grouping ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        List {
            MobilePlayShuffleBar(playTitle: "Play All", isDisabled: tracks.isEmpty,
                                 onPlay: { store.play(tracks: tracks) },
                                 onShuffle: { store.play(tracks: tracks.shuffled()) })
            Section("Works") {
                ForEach(composer.works) { work in
                    NavigationLink {
                        WorkRecordings(work: work, store: store)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(work.workTitle).font(.headline)
                            Text(recordingSummary(work.recordings.count, work.totalDurationSeconds))
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(minHeight: 44)
                    }
                }
            }
            if !untagged.isEmpty {
                Section {
                    ForEach(untagged.indices, id: \.self) { index in
                        Button { store.play(tracks: untagged, startingAt: index) } label: {
                            Label(untagged[index].displayTitle, systemImage: "play.fill").frame(minHeight: 44)
                        }
                    }
                } header: {
                    Text("Tracks without work tags")
                } footer: {
                    Text("These tracks also appear under their album or song title in Works.")
                }
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle(composer.composer)
        .iPadNowPlayingToolbarItem()
    }
}

private struct WorkRecordings: View {
    let work: ClassicalWorkNode
    @ObservedObject var store: MobileLibraryStore

    var body: some View {
        List {
            Section("Recordings") {
                ForEach(work.recordings) { recording in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(recording.album.isEmpty ? work.workTitle : recording.album).font(.headline)
                        if !recording.conductor.isEmpty { Text(recording.conductor) }
                        if !recording.orchestra.isEmpty { Text(recording.orchestra).foregroundStyle(.secondary) }
                        HStack {
                            if let year = recording.year { Text(String(year)) }
                            if recording.isHiRes { badge("Hi-Res") }
                            if recording.isLossless { badge("Lossless") }
                        }.font(.caption)
                        NavigationLink {
                            RecordingMovements(recording: recording, store: store)
                        } label: {
                            let count = recording.movements.count
                            Text("\(count) \(count == 1 ? "movement" : "movements") · \(MobileLibraryFormatting.totalDurationSummary(recording.totalDurationSeconds))")
                                .font(.subheadline).frame(minHeight: 44)
                        }
                        RecordingActions(recording: recording, store: store)
                    }.padding(.vertical, 5)
                }
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle(work.workTitle)
        .iPadNowPlayingToolbarItem()
    }

    private func badge(_ title: String) -> some View {
        Text(title).padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
    }
}

private struct RecordingActions: View {
    let recording: ClassicalRecordingNode
    let store: MobileLibraryStore
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Button {
                store.play(tracks: recording.trackIDs.compactMap { store.track(by: $0) })
            } label: {
                Label("Play Recording", systemImage: "play.fill").frame(minHeight: 44)
            }
            Button {
                store.addToQueue(recording.trackIDs.compactMap { store.track(by: $0) })
                MobileHaptics.queueAdded()
            } label: {
                Label("Queue Recording", systemImage: "text.append").frame(minHeight: 44)
            }
        }.font(.subheadline).buttonStyle(.borderless)
    }
}

private struct RecordingMovements: View {
    let recording: ClassicalRecordingNode
    @ObservedObject var store: MobileLibraryStore

    var body: some View {
        List {
            Section {
                RecordingActions(recording: recording, store: store)
            } header: {
                Text(recording.subtitle).textCase(nil)
            }
            Section("Movements") {
                ForEach(recording.movements) { item in
                    Button {
                        let tracks = recording.trackIDs.compactMap { store.track(by: $0) }
                        if let index = tracks.firstIndex(where: { $0.id == item.trackID }) {
                            store.play(tracks: tracks, startingAt: index)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            if let number = item.movementNumber ?? item.trackNumber {
                                Text(String(number)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.title)
                                HStack {
                                    if let disc = item.discNumber { Text("Disc \(disc)") }
                                    Text(item.formatBadge).padding(.horizontal, 6).padding(.vertical, 3)
                                        .background(Color.secondary.opacity(0.1), in: Capsule())
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(MobileLibraryFormatting.trackDuration(item.durationSeconds))
                                .font(.caption.monospacedDigit())
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle(recording.album.isEmpty ? recording.workTitle : recording.album)
        .iPadNowPlayingToolbarItem()
    }
}

private struct CategoryBrowser: View {
    let store: MobileLibraryStore
    let groups: [MobileCategoryGroup]
    let title: String
    let symbol: String
    let emptyHint: String
    let allowsPinning: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @ScaledMetric(relativeTo: .headline) private var tileWidth: CGFloat = 260

    var body: some View {
        Group {
            if groups.isEmpty {
                ContentUnavailableView("No \(title)", systemImage: symbol, description: Text(emptyHint))
            } else if sizeClass == .regular && !typeSize.isAccessibilitySize {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: max(260, tileWidth)), spacing: 16, alignment: .top)],
                              spacing: 16) {
                        ForEach(groups) { group in
                            NavigationLink {
                                detail(for: group)
                            } label: {
                                row(for: group, artSize: 56)
                                    .padding(12)
                                    .background(palette.surfaceBackground,
                                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .mobilePointerHover(.highlight)
                        }
                    }
                    .padding(metrics.horizontalMargin)
                }
                .background(palette.canvasBackground)
            } else {
                List(groups) { group in
                    NavigationLink {
                        detail(for: group)
                    } label: {
                        row(for: group, artSize: 44)
                    }
                    .mobilePointerHover(.highlight)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvasBackground)
            }
        }
        .navigationTitle(title)
    }

    private func detail(for group: MobileCategoryGroup) -> some View {
        MobileCategoryDetailView(group: group, store: store, allowPinGenreToHome: allowsPinning)
    }

    private func row(for group: MobileCategoryGroup, artSize: CGFloat) -> some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                MobileArtworkImage(artworkHash: group.artworkHash, trackFilePath: group.tracks.first?.filePath,
                                   size: artSize, cornerRadius: 8, cache: store.artworkCache)
                    .frame(width: artSize, height: artSize)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(group.name)
                    .font(artSize == 56 ? .headline : .body)
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                Text("\(MobileLibraryFormatting.albumCountLabel(group.albums.count)) · \(MobileLibraryFormatting.songCountLabel(group.tracks.count))")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

/// Shared detail screen for a single Genre or Composer showing matching albums and songs.
public struct MobileCategoryDetailView: View {
    public let group: MobileCategoryGroup
    @ObservedObject private var store: MobileLibraryStore
    public let allowPinGenreToHome: Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mobileThemePalette) private var palette
    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?

    public init(
        group: MobileCategoryGroup,
        store: MobileLibraryStore,
        allowPinGenreToHome: Bool = false
    ) {
        self.group = group
        self.store = store
        self.allowPinGenreToHome = allowPinGenreToHome
    }

    private var liveGroup: MobileCategoryGroup? {
        if allowPinGenreToHome {
            return store.genre(byNormalizedKey: group.id)
        }
        return store.composer(byNormalizedKey: group.id)
    }

    private func isGenrePinned(_ genreName: String) -> Bool {
        let targetID = HomeSectionKind.genre(genreName).id
        return store.homeConfig.sections.contains { $0.kind.id == targetID && $0.isVisible }
    }

    public var body: some View {
        Group {
            if let current = liveGroup {
                List {
                    Section {
                        MobilePlayShuffleBar(
                            playTitle: "Play All",
                            isDisabled: current.tracks.isEmpty,
                            regularMaxWidth: 380,
                            onPlay: { store.play(tracks: current.tracks, startingAt: 0) },
                            onShuffle: { store.play(tracks: current.tracks.shuffled(), startingAt: 0) }
                        )
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                    }

                    if !current.albums.isEmpty {
                        Section("Albums") {
                            if horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 156, maximum: 210), spacing: 16, alignment: .top)],
                                    spacing: 18
                                ) {
                                    ForEach(current.albums) { album in
                                        NavigationLink {
                                            AlbumDetailView(albumID: album.id, store: store)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                MobileArtworkImage(
                                                    artworkHash: album.artworkHash,
                                                    trackFilePath: album.tracks.first?.filePath,
                                                    size: 200,
                                                    cornerRadius: 8,
                                                    cache: store.artworkCache
                                                )
                                                Text(album.title)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(palette.primaryInk)
                                                    .lineLimit(1)
                                                Text(album.albumArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(palette.secondaryInk)
                                                    .lineLimit(1)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .mobilePointerHover(.lift)
                                    }
                                }
                                .padding(.vertical, 6)
                            } else {
                                ForEach(current.albums) { album in
                                    NavigationLink {
                                        AlbumDetailView(albumID: album.id, store: store)
                                    } label: {
                                        HStack(spacing: 12) {
                                            MobileArtworkImage(
                                                artworkHash: album.artworkHash,
                                                trackFilePath: album.tracks.first?.filePath,
                                                size: 48,
                                                cornerRadius: 6,
                                                cache: store.artworkCache
                                            )
                                            .frame(width: 48, height: 48)

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(album.title)
                                                    .font(.body)
                                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                                Text(album.albumArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                            }
                                        }
                                    }
                                    .mobilePointerHover(.highlight)
                                }
                            }
                        }
                    }

                    Section("Songs") {
                        ForEach(Array(current.tracks.enumerated()), id: \.element.id) { index, track in
                            MobileRichTrackRow(
                                track: track,
                                subtitle: track.artistDisplay,
                                showArtwork: false,
                                isPlayingThis: store.nowPlayingTrackID == track.id,
                                isPlaybackPlaying: store.isPlaybackPlaying,
                                store: store,
                                onPlay: { store.play(tracks: current.tracks, startingAt: index) },
                                onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                onEditTags: { tracksToEditTags = $0 },
                                onRequestRemoval: { removal = $0 }
                            )
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .mobileGroupedListSurface()
                .navigationTitle(current.name)
                .toolbar {
                    if allowPinGenreToHome {
                        let pinned = isGenrePinned(current.name)
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                var next = store.homeConfig
                                if pinned {
                                    next.remove(kind: .genre(current.name))
                                } else {
                                    next.addGenre(current.name)
                                }
                                store.updateHomeConfig(next)
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            } label: {
                                Label(
                                    pinned ? "Pinned" : "Pin to Home",
                                    systemImage: pinned ? "checkmark.circle.fill" : "house"
                                )
                            }
                            .mobilePointerHover(.highlight)
                            .accessibilityLabel(pinned ? "Remove \(current.name) from Home" : "Pin \(current.name) to Home")
                            .accessibilityAddTraits(pinned ? .isSelected : [])
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    allowPinGenreToHome ? "Genre Not Found" : "Composer Not Found",
                    systemImage: allowPinGenreToHome ? "guitars" : "music.quarternote.3",
                    description: Text("No songs in your library match this entry anymore.")
                )
                .navigationTitle(group.name)
            }
        }
        .iPadNowPlayingToolbarItem()
        .sheet(isPresented: Binding(
            get: { tracksToEditTags != nil },
            set: { if !$0 { tracksToEditTags = nil } }
        )) {
            if let chosen = tracksToEditTags {
                MobileTagEditorSheet(tracks: chosen, store: store)
                    .mobileSheetTheme()
            }
        }
        .sheet(isPresented: Binding(
            get: { trackIDsToAddToPlaylist != nil },
            set: { if !$0 { trackIDsToAddToPlaylist = nil } }
        )) {
            if let ids = trackIDsToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store)
                    .mobileSheetTheme()
            }
        }
        .confirmSongRemoval($removal, store: store)
    }
}

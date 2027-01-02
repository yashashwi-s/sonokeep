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
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var composers: [ClassicalComposerNode]?
    @State private var loadedVersion: Int = -1

    public init(store: MobileLibraryStore) { self.store = store }

    private func fallbackFilePath(for composer: ClassicalComposerNode) -> String? {
        for id in composer.trackIDs {
            if let path = store.track(by: id)?.artworkFallbackFilePath {
                return path
            }
        }
        return nil
    }

    public var body: some View {
        Group {
            if let composers {
                if composers.isEmpty {
                    ContentUnavailableView("No Composers", systemImage: "music.quarternote.3",
                                           description: Text("Add composer or work tags to browse recordings."))
                } else {
                    List(composers) { composer in
                        NavigationLink {
                            ComposerWorks(
                                composerID: composer.id,
                                initialComposer: composer,
                                initialVersion: loadedVersion,
                                store: store
                            )
                        } label: {
                            composerRow(composer)
                        }
                        .listRowBackground(MobileRowSurface(palette.canvasBackground))
                        .mobilePointerHover(.highlight)
                        .songGroupMenu(store: store) { composer.trackIDs.compactMap { store.track(by: $0) } }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(palette.canvasBackground)
                }
            } else {
                ProgressView("Organizing works…")
            }
        }
        .navigationTitle("Composers")
        .opensSongPages(store: store)
        .iPadNowPlayingToolbarItem()
        .task(id: store.searchIndexVersion) {
            let version = store.searchIndexVersion
            let tracks = store.tracks
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return [ClassicalComposerNode]() }
                return ClassicalRepertoireIndex.build(from: tracks)
            }
            let index = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled {
                composers = index
                loadedVersion = version
            }
        }
    }

    /// The same row as in Genres.
    private func composerRow(_ composer: ClassicalComposerNode) -> some View {
        let works = countText(composer.works.count, "work")
        let recordings = recordingSummary(composer.recordingCount, composer.totalDurationSeconds)
        return HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                MobileArtworkImage(
                    artworkHash: composer.artworkHash,
                    trackFilePath: fallbackFilePath(for: composer),
                    size: 44,
                    cornerRadius: 8,
                    cache: store.artworkCache
                )
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(composer.composer.shownName)
                    .font(.body)
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                Text("\(works) · \(recordings)")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
            }
        }
    }
}

private func recordingSummary(_ count: Int, _ duration: Double) -> String {
    "\(countText(count, "recording")) · \(MobileLibraryFormatting.totalDurationSummary(duration))"
}

extension MobileLibraryStore {
    /// A song can leave the library after a list was made, and the ones after it move up. So the tapped one is looked for.
    func play(_ track: Track, among ids: [UUID]) {
        let songs = ids.compactMap { self.track(by: $0) }
        guard let place = songs.firstIndex(where: { $0.id == track.id }) else { return }
        play(tracks: songs, startingAt: place)
    }
}

private struct ComposerWorks: View {
    private struct TrackSlotID: Identifiable, Sendable {
        let id: UUID
    }

    let composerID: String
    let fallbackTitle: String
    @ObservedObject var store: MobileLibraryStore
    @State private var composer: ClassicalComposerNode?
    @State private var untaggedTrackIDs: [TrackSlotID]
    @State private var resolvedVersion: Int
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var tracksToEditTags: [Track]?
    @State private var removal: SongRemoval?

    private nonisolated static func computeUntaggedTrackIDs(
        for composer: ClassicalComposerNode,
        lookup: (UUID) -> Track?
    ) -> [TrackSlotID] {
        var result: [TrackSlotID] = []
        for id in composer.trackIDs {
            guard let track = lookup(id) else { continue }
            if (track.work ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (track.grouping ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(TrackSlotID(id: id))
            }
        }
        return result
    }

    init(
        composerID: String,
        initialComposer: ClassicalComposerNode,
        initialVersion: Int,
        store: MobileLibraryStore
    ) {
        self.composerID = composerID
        self.fallbackTitle = initialComposer.composer
        self.store = store
        self._composer = State(initialValue: initialComposer)
        self._untaggedTrackIDs = State(initialValue: Self.computeUntaggedTrackIDs(for: initialComposer) { store.track(by: $0) })
        self._resolvedVersion = State(initialValue: initialVersion)
    }

    var body: some View {
        Group {
            if let composer {
                let allTracks: () -> [Track] = { composer.trackIDs.compactMap { store.track(by: $0) } }
                MobileList {
                    MobilePlayShuffleBar(playTitle: "Play All", isDisabled: composer.trackIDs.isEmpty,
                                         onPlay: { store.play(tracks: allTracks()) },
                                         onShuffle: { store.playShuffled(tracks: allTracks()) })
                        .mobilePlayBarRow()
                    Section("Works") {
                        ForEach(composer.works) { work in
                            NavigationLink {
                                WorkRecordings(
                                    composerID: composerID,
                                    workID: work.id,
                                    initialWork: work,
                                    initialVersion: resolvedVersion,
                                    store: store
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(work.workTitle).font(.headline)
                                    Text(recordingSummary(work.recordings.count, work.totalDurationSeconds))
                                        .font(.caption).foregroundStyle(.secondary)
                                }.frame(minHeight: 44)
                            }
                            .mobilePointerHover(.highlight)
                            .songGroupMenu(store: store) {
                                work.recordings.flatMap(\.trackIDs).compactMap { store.track(by: $0) }
                            }
                        }
                    }
                    if !untaggedTrackIDs.isEmpty {
                        Section {
                            ForEach(NumberedRows(untaggedTrackIDs)) { row in
                                if let track = store.track(by: row.item.id) {
                                    MobileRichTrackRow(
                                        track: track,
                                        subtitle: track.album,
                                        showArtwork: false,
                                        store: store,
                                        onPlay: { store.play(track, among: untaggedTrackIDs.map(\.id)) },
                                        onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                        onEditTags: { tracksToEditTags = $0 },
                                        onRequestRemoval: { removal = $0 }
                                    )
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
                .navigationTitle(composer.composer.shownName)
            } else {
                ContentUnavailableView(
                    "Composer Not Found",
                    systemImage: "music.quarternote.3",
                    description: Text("No recordings by this composer remain in your library.")
                )
                .navigationTitle(fallbackTitle)
            }
        }
        .iPadNowPlayingToolbarItem()
        .modifier(ChosenSongSheets(trackIDs: $trackIDsToAddToPlaylist, tracks: $tracksToEditTags, store: store))
        .opensSongPages(store: store)
        .confirmSongRemoval($removal, store: store)
        .task(id: store.searchIndexVersion) {
            let version = store.searchIndexVersion
            guard resolvedVersion != version else { return }
            let tracks = store.tracks
            let targetID = composerID
            let worker = Task.detached(priority: .userInitiated) { () -> (ClassicalComposerNode?, [TrackSlotID]) in
                guard !Task.isCancelled else { return (nil, []) }
                guard let node = ClassicalRepertoireIndex.build(from: tracks).first(where: { $0.id == targetID }) else {
                    return (nil, [])
                }
                var byID: [UUID: Track] = Dictionary(minimumCapacity: tracks.count)
                for track in tracks { byID[track.id] = track }
                return (node, Self.computeUntaggedTrackIDs(for: node) { byID[$0] })
            }
            let (updated, untagged) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled {
                composer = updated
                untaggedTrackIDs = untagged
                resolvedVersion = version
            }
        }
    }
}

private struct WorkRecordings: View {
    let composerID: String
    let workID: String
    let fallbackTitle: String
    @ObservedObject var store: MobileLibraryStore
    @State private var work: ClassicalWorkNode?
    @State private var resolvedVersion: Int

    init(
        composerID: String,
        workID: String,
        initialWork: ClassicalWorkNode,
        initialVersion: Int,
        store: MobileLibraryStore
    ) {
        self.composerID = composerID
        self.workID = workID
        self.fallbackTitle = initialWork.workTitle
        self.store = store
        self._work = State(initialValue: initialWork)
        self._resolvedVersion = State(initialValue: initialVersion)
    }

    var body: some View {
        Group {
            if let work {
                MobileList {
                    ForEach(work.recordings) { recording in
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(recording.album.isEmpty ? work.workTitle : recording.album).font(.headline)
                                if !recording.conductor.isEmpty { Text(recording.conductor) }
                                if !recording.orchestra.isEmpty { Text(recording.orchestra).foregroundStyle(.secondary) }
                                HStack {
                                    if let year = recording.year { Text(String(year)) }
                                    if recording.isHiRes {
                                        badge("Hi-Res")
                                    } else if recording.isLossless {
                                        badge("Lossless")
                                    }
                                }.font(.caption)
                            }
                            .padding(.vertical, 4)

                            NavigationLink {
                                RecordingMovements(
                                    composerID: composerID,
                                    workID: workID,
                                    recordingID: recording.id,
                                    initialRecording: recording,
                                    initialVersion: resolvedVersion,
                                    store: store
                                )
                            } label: {
                                let count = recording.movements.count
                                Text("\(countText(count, "movement")) · \(MobileLibraryFormatting.totalDurationSummary(recording.totalDurationSeconds))")
                                    .font(.subheadline)
                                    .frame(minHeight: 44)
                            }

                            RecordingActions(recording: recording, store: store)
                        }
                    }
                }
                .mobileGroupedListSurface()
                .navigationTitle(work.workTitle)
            } else {
                ContentUnavailableView(
                    "Work Not Found",
                    systemImage: "music.quarternote.3",
                    description: Text("No recordings of this work remain in your library.")
                )
                .navigationTitle(fallbackTitle)
            }
        }
        .iPadNowPlayingToolbarItem()
        .task(id: store.searchIndexVersion) {
            let version = store.searchIndexVersion
            guard resolvedVersion != version else { return }
            let tracks = store.tracks
            let targetComposerID = composerID
            let targetWorkID = workID
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return Optional<ClassicalWorkNode>.none }
                return ClassicalRepertoireIndex.build(from: tracks)
                    .first { $0.id == targetComposerID }?
                    .works.first { $0.id == targetWorkID }
            }
            let updated = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled {
                work = updated
                resolvedVersion = version
            }
        }
    }

    private func badge(_ title: LocalizedStringKey) -> some View {
        Text(title).padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
    }
}

private struct RecordingActions: View {
    let recording: ClassicalRecordingNode
    let store: MobileLibraryStore
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 16))
        layout {
            Button {
                store.play(tracks: recording.trackIDs.compactMap { store.track(by: $0) })
            } label: {
                Label("Play Recording", systemImage: "play.fill").mobileButtonLabel().frame(minHeight: 44)
            }
            Button {
                store.addToQueue(recording.trackIDs.compactMap { store.track(by: $0) })
                MobileHaptics.queueAdded()
            } label: {
                Label("Queue Recording", systemImage: "text.append").mobileButtonLabel().frame(minHeight: 44)
            }
        }.font(.subheadline).buttonStyle(.borderless)
    }
}

private struct RecordingMovements: View {
    let composerID: String
    let workID: String
    let recordingID: String
    let fallbackTitle: String
    @ObservedObject var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @State private var recording: ClassicalRecordingNode?
    @State private var resolvedVersion: Int
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var tracksToEditTags: [Track]?
    @State private var removal: SongRemoval?

    init(
        composerID: String,
        workID: String,
        recordingID: String,
        initialRecording: ClassicalRecordingNode,
        initialVersion: Int,
        store: MobileLibraryStore
    ) {
        self.composerID = composerID
        self.workID = workID
        self.recordingID = recordingID
        self.fallbackTitle = initialRecording.album.isEmpty ? initialRecording.workTitle : initialRecording.album
        self.store = store
        self._recording = State(initialValue: initialRecording)
        self._resolvedVersion = State(initialValue: initialVersion)
    }

    var body: some View {
        Group {
            if let recording {
                MobileList {
                    Section {
                        RecordingActions(recording: recording, store: store)
                    } header: {
                        Text(recording.subtitle).textCase(nil)
                    }
                    Section("Movements") {
                        ForEach(recording.movements) { item in
                            movementRow(item, of: recording)
                        }
                    }
                }
                .mobileGroupedListSurface()
                .navigationTitle(recording.album.isEmpty ? recording.workTitle : recording.album)
            } else {
                ContentUnavailableView(
                    "Recording Not Found",
                    systemImage: "music.quarternote.3",
                    description: Text("This recording is no longer in your library.")
                )
                .navigationTitle(fallbackTitle)
            }
        }
        .iPadNowPlayingToolbarItem()
        .modifier(ChosenSongSheets(trackIDs: $trackIDsToAddToPlaylist, tracks: $tracksToEditTags, store: store))
        .opensSongPages(store: store)
        .confirmSongRemoval($removal, store: store)
        .task(id: store.searchIndexVersion) {
            let version = store.searchIndexVersion
            guard resolvedVersion != version else { return }
            let tracks = store.tracks
            let targetComposerID = composerID
            let targetWorkID = workID
            let targetRecordingID = recordingID
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return Optional<ClassicalRecordingNode>.none }
                return ClassicalRepertoireIndex.build(from: tracks)
                    .first { $0.id == targetComposerID }?
                    .works.first { $0.id == targetWorkID }?
                    .recordings.first { $0.id == targetRecordingID }
            }
            let updated = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled {
                recording = updated
                resolvedVersion = version
            }
        }
    }

    private func play(_ trackID: UUID, of recording: ClassicalRecordingNode) {
        let tracks = recording.trackIDs.compactMap { store.track(by: $0) }
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        store.play(tracks: tracks, startingAt: index)
    }

    @ViewBuilder
    private func movementRow(_ item: ClassicalMovementItem, of recording: ClassicalRecordingNode) -> some View {
        let row = Button { play(item.trackID, of: recording) } label: {
            movementLabel(item)
        }
        .buttonStyle(.plain)
        if let track = store.track(by: item.trackID) {
            HStack(spacing: 8) {
                row
                Menu {
                    movementMenu(track, of: recording)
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
            .contextMenu { movementMenu(track, of: recording) }
            .modifier(MobileSongSwipes(
                track: track,
                store: store,
                addToPlaylist: { trackIDsToAddToPlaylist = $0 },
                editTags: { tracksToEditTags = $0 }
            ))
        } else {
            row
        }
    }

    private func movementMenu(_ track: Track, of recording: ClassicalRecordingNode) -> some View {
        MobileTrackActionsMenuContent(
            track: track,
            store: store,
            onPlay: { play(track.id, of: recording) },
            onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
            onEditTags: { tracksToEditTags = $0 },
            onRequestRemoval: { removal = $0 }
        )
    }

    private func movementLabel(_ item: ClassicalMovementItem) -> some View {
        let number = item.movementNumber ?? item.trackNumber
        let isPlayingThis = store.nowPlayingTrackID == item.trackID
        return HStack(spacing: 12) {
            if let number {
                Text(String(number)).monospacedDigit().foregroundStyle(Color.secondary)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(movementName(item.title, besideNumber: number))
                    .font(.body.weight(isPlayingThis ? .semibold : .regular))
                    .foregroundStyle(isPlayingThis ? palette.accentColor : palette.primaryInk)
                HStack {
                    if let disc = item.discNumber { Text("Disc \(disc)") }
                    Text(item.formatBadge).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.1), in: Capsule())
                }
                .font(.caption)
                .foregroundStyle(Color.secondary)
            }
            Spacer()
            Text(MobileLibraryFormatting.trackDuration(item.durationSeconds))
                .font(.caption.monospacedDigit())
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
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
    @State private var opened: OpenedCategory?

    private struct OpenedCategory: Hashable {
        let group: MobileCategoryGroup
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.group.id == rhs.group.id }
        func hash(into hasher: inout Hasher) { hasher.combine(group.id) }
    }

    var body: some View {
        Group {
            if groups.isEmpty {
                ContentUnavailableView("No \(NSLocalizedString(title, comment: ""))", systemImage: symbol, description: Text(LocalizedStringKey(emptyHint)))
            } else if sizeClass == .regular && !typeSize.isAccessibilitySize {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: max(260, tileWidth)), spacing: 16, alignment: .top)],
                              spacing: 16) {
                        ForEach(groups) { group in
                            OpeningRow(open: { opened = OpenedCategory(group: group) }) {
                                row(for: group, artSize: 56)
                                    .padding(12)
                                    .background(palette.surfaceBackground,
                                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .mobilePointerHover(.highlight)
                            .songGroupMenu(store: store) { group.tracks }
                        }
                    }
                    .padding(metrics.horizontalMargin)
                }
                .background(palette.canvasBackground)
            } else {
                List(groups) { group in
                    OpeningRow(showsArrow: true, open: { opened = OpenedCategory(group: group) }) {
                        row(for: group, artSize: 44)
                    }
                    .listRowBackground(MobileRowSurface(palette.canvasBackground))
                    .mobilePointerHover(.highlight)
                    .songGroupMenu(store: store) { group.tracks }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(palette.canvasBackground)
            }
        }
        .navigationTitle(LocalizedStringKey(title))
        .opensSongPages(store: store)
        .navigationDestination(item: $opened) { detail(for: $0.group) }
    }

    private func detail(for group: MobileCategoryGroup) -> some View {
        MobileCategoryDetailView(group: group, store: store, allowPinGenreToHome: allowsPinning)
    }

    private func row(for group: MobileCategoryGroup, artSize: CGFloat) -> some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                MobileArtworkImage(
                    artworkHash: group.artworkHash,
                    trackFilePath: group.albums.first?.artworkFallbackFilePath ?? group.songs.first?.song.artworkFallbackFilePath,
                    size: artSize,
                    cornerRadius: 8,
                    cache: store.artworkCache
                )
                    .frame(width: artSize, height: artSize)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(group.name.shownName)
                    .font(artSize == 56 ? .headline : .body)
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                Text("\(MobileLibraryFormatting.albumCountLabel(group.albums.count)) · \(MobileLibraryFormatting.songCountLabel(group.songs.count))")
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
    @Environment(\.mobileLayoutMetrics) private var metrics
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
                Group {
                    if horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize {
                        iPadCategoryDetailBody(current)
                    } else {
                        compactCategoryDetailBody(current)
                    }
                }
                .navigationTitle(current.name.shownName)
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
                .navigationTitle(group.name.shownName)
            }
        }
        .iPadNowPlayingToolbarItem()
        .modifier(KeepsOpenPage(route: allowPinGenreToHome ? .genre(group.id) : .composer(group.id)))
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
        .opensSongPages(store: store)
        .confirmSongRemoval($removal, store: store)
    }


    private func iPadCategoryDetailBody(_ current: MobileCategoryGroup) -> some View {
        let tracks = current.songs
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 12) {
                    MobilePlayShuffleBar(
                        playTitle: "Play All",
                        isDisabled: tracks.isEmpty,
                        regularMaxWidth: 380,
                        onPlay: { store.play(songs: tracks, startingAt: 0) },
                        onShuffle: { store.play(songs: tracks, shuffled: true) }
                    )
                    Spacer()
                    Text("\(MobileLibraryFormatting.albumCountLabel(current.albums.count)) · \(MobileLibraryFormatting.songCountLabel(tracks.count))")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                }

                if !current.albums.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Albums")
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 156, maximum: 210), spacing: 16, alignment: .top)],
                            spacing: 18
                        ) {
                            ForEach(current.albums) { album in
                                SongPageLink(.album(album.id)) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        MobileArtworkImage(
                                            artworkHash: album.artworkHash,
                                            trackFilePath: album.artworkFallbackFilePath,
                                            size: 200,
                                            cornerRadius: 8,
                                            cache: store.artworkCache
                                        )
                                        Text(album.title.shownName)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(palette.primaryInk)
                                            .lineLimit(1)
                                        Text(album.albumArtist.shownName)
                                            .font(.caption)
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .mobilePointerHover(.lift)
                                .contextMenu { albumMenu(album) }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Songs")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)

                    LazyVStack(spacing: 0) {
                        ForEach(NumberedRows(tracks)) { row in
                            let index = row.index
                            let track = row.item.song
                            MobileRichTrackRow(
                                track: track,
                                subtitle: track.artistDisplay,
                                showArtwork: false,
                                isPlayingThis: store.nowPlayingTrackID == track.id,
                                isPlaybackPlaying: store.isPlaybackPlaying,
                                store: store,
                                onPlay: { store.play(songs: tracks, startingAt: index) },
                                onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                onEditTags: { tracksToEditTags = $0 },
                                onRequestRemoval: { removal = $0 }
                            )
                            .padding(.vertical, 6)
                            .padding(.horizontal, 14)

                            if index < tracks.count - 1 {
                                Divider()
                                    .padding(.leading, 14)
                            }
                        }
                    }
                    .background(palette.surfaceBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(metrics.horizontalMargin)
        }
        .background(palette.canvasBackground)
    }

    @ViewBuilder
    private func albumMenu(_ album: GroupedAlbum) -> some View {
        MobileAlbumActionsMenuContent(
            album: album,
            store: store,
            onAddToPlaylist: { trackIDsToAddToPlaylist = $0.trackIDs },
            onEditTags: { tracksToEditTags = $0.tracks },
            onRequestRemoval: { removal = $0 }
        )
    }

    private func compactCategoryDetailBody(_ current: MobileCategoryGroup) -> some View {
        let tracks = current.songs
        return MobileList {
            Section {
                MobilePlayShuffleBar(
                    playTitle: "Play All",
                    isDisabled: tracks.isEmpty,
                    regularMaxWidth: 380,
                    onPlay: { store.play(songs: tracks, startingAt: 0) },
                    onShuffle: { store.play(songs: tracks, shuffled: true) }
                )
                .mobilePlayBarRow()
            }

            if !current.albums.isEmpty {
                Section("Albums") {
                    ForEach(current.albums) { album in
                        SongPageLink(.album(album.id), showsArrow: true) {
                            AlbumListRow(album: album, store: store)
                        }
                        .mobilePointerHover(.highlight)
                        .contextMenu { albumMenu(album) }
                    }
                }
            }

            Section("Songs") {
                ForEach(NumberedRows(tracks)) { row in
                    let index = row.index
                    let track = row.item.song
                    MobileRichTrackRow(
                        track: track,
                        subtitle: track.artistDisplay,
                        showArtwork: false,
                        isPlayingThis: store.nowPlayingTrackID == track.id,
                        isPlaybackPlaying: store.isPlaybackPlaying,
                        store: store,
                        onPlay: { store.play(songs: tracks, startingAt: index) },
                        onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                        onEditTags: { tracksToEditTags = $0 },
                        onRequestRemoval: { removal = $0 }
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
        .mobileGroupedListSurface()
    }
}

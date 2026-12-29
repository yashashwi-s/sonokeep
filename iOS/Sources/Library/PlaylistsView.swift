import SonoKeepCore
import SwiftUI
import UniformTypeIdentifiers

private struct M3U8PlaylistExportDocument: Transferable {
    let playlistName: String
    let songs: [SharedSong]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .m3uPlaylist) { doc in
            var lines: [String] = ["#EXTM3U", "#PLAYLIST:\(doc.playlistName)"]
            lines.reserveCapacity(doc.songs.count * 2 + 2)
            for shared in doc.songs {
                let track = shared.song
                let duration = Int(clamped: track.effectiveDurationSeconds.rounded())
                let artist = track.artistDisplay
                let label = artist.isEmpty ? track.displayTitle : "\(artist) - \(track.displayTitle)"
                lines.append("#EXTINF:\(duration),\(label)")
                if let rel = track.relativePath, !rel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append(rel)
                } else {
                    lines.append(URL(fileURLWithPath: track.filePath).lastPathComponent)
                }
            }
            return Data((lines.joined(separator: "\n") + "\n").utf8)
        }
        .suggestedFileName("SonoKeep-Playlist.m3u8")
    }
}

/// Songs on their way into a playlist that holds some or all of them already.
struct RepeatedSongs {
    let playlist: ManualPlaylist
    let trackIDs: [UUID]
    /// How many of them the playlist holds.
    let count: Int

    /// Nothing when the playlist holds none of the songs: then there is nothing to ask.
    @MainActor
    init?(_ trackIDs: [UUID], in playlistID: UUID, store: MobileLibraryStore) {
        let count = store.songsAlready(inManualPlaylist: playlistID, of: trackIDs)
        guard count > 0, let playlist = store.manualPlaylist(by: playlistID) else { return nil }
        self.playlist = playlist
        self.trackIDs = trackIDs
        self.count = count
    }
}

/// The question before songs are added to a playlist again, from the menu and after a drop.
private struct RepeatedSongsQuestion: ViewModifier {
    @Binding var repeated: RepeatedSongs?
    /// The songs, the playlist, and whether to leave out those it holds already.
    let add: @MainActor ([UUID], UUID, Bool) -> Void

    func body(content: Content) -> some View {
        content.alert(
            "Add Songs Again?",
            isPresented: Binding(get: { repeated != nil }, set: { if !$0 { repeated = nil } }),
            presenting: repeated
        ) { found in
            Button("Add Anyway") { add(found.trackIDs, found.playlist.id, false) }
            if found.count < found.trackIDs.count {
                Button("Add Only New Songs") { add(found.trackIDs, found.playlist.id, true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { found in
            Text("Already in “\(found.playlist.name)”: \(MobileLibraryFormatting.songCountLabel(found.count))")
        }
    }
}

extension View {
    /// Asks before songs are added to a playlist again.
    func asksAboutRepeatedSongs(
        _ repeated: Binding<RepeatedSongs?>,
        add: @escaping @MainActor ([UUID], UUID, Bool) -> Void
    ) -> some View {
        modifier(RepeatedSongsQuestion(repeated: repeated, add: add))
    }
}

/// Displays both Smart Playlists and Manual Playlists with create, edit, and confirmed delete actions.
public struct PlaylistsView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var change = LibraryChange()

    @StateObject private var creation = LibraryChange()
    @State private var showingNewManualSheet = false
    @State private var showingNewSmartSheet = false
    @State private var newManualName = ""
    @State private var newManualDescription = ""
    @State private var confirmingDiscardNewManual = false
    /// The new playlist, until its sheet is gone and its page opens.
    @State private var createdPlaylistID: UUID?
    @State private var openedPlaylistID: UUID?
    @FocusState private var isNamingPlaylist: Bool
    @State private var manualPendingDeletion: ManualPlaylist?
    @State private var smartPendingDeletion: SmartPlaylist?
    @State private var importingM3U = false
    @State private var isProcessingM3UImport = false
    @State private var m3uImportAlertMessage: String?
    @State private var presence = PagePresence()
    @State private var repeatedDrop: RepeatedSongs?

    private static let m3uContentTypes: [UTType] = {
        var types: [UTType] = [.m3uPlaylist, .plainText]
        if let m3u8 = UTType(filenameExtension: "m3u8") { types.append(m3u8) }
        if let m3u = UTType(filenameExtension: "m3u") { types.append(m3u) }
        return types
    }()

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    private var hasNewManualEdits: Bool {
        !newManualName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !newManualDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func drop(_ trackIDs: [UUID], on playlistID: UUID) {
        if let found = RepeatedSongs(trackIDs, in: playlistID, store: store) {
            repeatedDrop = found
        } else {
            addDropped(trackIDs, to: playlistID, leavingOutExisting: false)
        }
    }

    private func addDropped(_ trackIDs: [UUID], to playlistID: UUID, leavingOutExisting: Bool) {
        change.perform(String(localized: "Couldn't add these songs")) {
            try await store.addTracks(
                trackIDs, toManualPlaylist: playlistID, at: .bottom, leavingOutExisting: leavingOutExisting
            )
        }
    }

    public var body: some View {
        Group {
            if store.manualPlaylists.isEmpty && store.smartPlaylists.isEmpty {
                ContentUnavailableView {
                    Label("No Playlists", systemImage: "list.bullet")
                } description: {
                    Text("Choose the songs yourself, or let a smart playlist collect them by your rules.")
                } actions: {
                    let buttonLayout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: 10))
                        : AnyLayout(HStackLayout(spacing: 10))
                    buttonLayout {
                        Button("New Playlist") {
                            newManualName = ""
                            newManualDescription = ""
                            showingNewManualSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .mobileProminentButtonTint()
                        .mobilePointerHover(.highlight)

                        Button("New Smart Playlist") {
                            showingNewSmartSheet = true
                        }
                        .buttonStyle(.bordered)
                        .mobilePointerHover(.highlight)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.canvasBackground)
            } else {
                MobileList {
                    if !store.smartPlaylists.isEmpty {
                        Section("Smart Playlists") {
                            ForEach(store.smartPlaylists) { playlist in
                                let count = store.songCount(in: playlist)
                                NavigationLink {
                                    SmartPlaylistDetailView(playlistID: playlist.id, store: store)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "gearshape.2")
                                            .font(.title3)
                                            .foregroundStyle(palette.accentColor)
                                            .frame(width: 34, height: 34)
                                            .accessibilityHidden(true)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.name)
                                                .font(.body)
                                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                            Text(MobileLibraryFormatting.songCountLabel(count))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .mobilePointerHover(.highlight)
                                .songGroupMenu(store: store, isEmpty: count == 0, onDelete: { smartPendingDeletion = playlist }) {
                                    store.tracks(for: playlist)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        smartPendingDeletion = playlist
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }

                    if !store.manualPlaylists.isEmpty {
                        Section("Playlists") {
                            ForEach(store.manualPlaylists) { playlist in
                                let summary = store.manualPlaylistSummary(for: playlist)
                                NavigationLink {
                                    ManualPlaylistDetailView(playlistID: playlist.id, store: store)
                                } label: {
                                    HStack(spacing: 12) {
                                        let coverTrack = summary.coverTrack
                                        MobileArtworkImage(
                                            artworkHash: coverTrack?.artworkHash,
                                            trackFilePath: coverTrack?.artworkFallbackFilePath,
                                            size: 46,
                                            cornerRadius: 6,
                                            cache: store.artworkCache
                                        )
                                        .frame(width: 46, height: 46)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.name)
                                                .font(.body)
                                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                            Text(MobileLibraryFormatting.playlistCountSummary(
                                                localCount: summary.localCount,
                                                totalCount: playlist.trackIDs.count
                                            ))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .mobilePointerHover(.highlight)
                                .songGroupMenu(
                                    store: store, isEmpty: summary.localCount == 0,
                                    onDelete: { manualPendingDeletion = playlist }
                                ) {
                                    store.tracks(for: playlist)
                                }
                                .mobilePlaylistTrackDropTarget(
                                    playlistID: playlist.id,
                                    playlistName: playlist.name
                                ) { droppedIDs, targetPlaylistID in
                                    drop(droppedIDs, on: targetPlaylistID)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        manualPendingDeletion = playlist
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .mobileGroupedListSurface()
            }
        }
        .navigationTitle("Playlists")
        .opensSongPages(store: store)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        newManualName = ""
                        newManualDescription = ""
                        showingNewManualSheet = true
                    } label: {
                        Label("New Playlist", systemImage: "text.badge.plus")
                    }
                    Button {
                        showingNewSmartSheet = true
                    } label: {
                        Label("New Smart Playlist", systemImage: "gearshape.2")
                    }
                    Divider()
                    Button {
                        importingM3U = true
                    } label: {
                        Label("Import M3U / M3U8…", systemImage: "square.and.arrow.down")
                    }
                    .disabled(isProcessingM3UImport)
                } label: {
                    Image(systemName: "plus")
                }
                .mobilePointerHover(.highlight)
                .accessibilityLabel("Create playlist")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isProcessingM3UImport {
                MobileLateView {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Importing playlist…")
                            .font(.subheadline)
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                    }
                    .padding(.horizontal, MobileDesignTokens.libraryMargin)
                    .padding(.vertical, 10)
                    .background(.bar)
                }
            }
        }
        .libraryChangeFeedback(change)
        .asksAboutRepeatedSongs($repeatedDrop, add: addDropped)
        .navigationDestination(item: $openedPlaylistID) { ManualPlaylistDetailView(playlistID: $0, store: store) }
        .sheet(isPresented: $showingNewManualSheet, onDismiss: {
            openedPlaylistID = createdPlaylistID
            createdPlaylistID = nil
        }) {
            NavigationStack {
                MobileForm {
                    Section("Playlist Details") {
                        TextField("Name", text: $newManualName)
                            .focused($isNamingPlaylist)
                        TextField("Description (optional)", text: $newManualDescription)
                    }
                }
                .mobileGroupedListSurface()
                .navigationTitle("New Playlist")
                .onAppear { isNamingPlaylist = true }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            if hasNewManualEdits {
                                confirmingDiscardNewManual = true
                            } else {
                                showingNewManualSheet = false
                            }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Create") {
                            let name = newManualName
                            let desc = newManualDescription
                            creation.perform(String(localized: "Couldn't create this playlist")) {
                                createdPlaylistID = try await store.createManualPlaylist(name: name, description: desc).id
                                showingNewManualSheet = false
                            }
                        }
                        .fontWeight(.semibold)
                        .disabled(newManualName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .confirmationDialog(
                    "Discard your playlist changes?",
                    isPresented: $confirmingDiscardNewManual,
                    titleVisibility: .visible
                ) {
                    Button("Discard Changes", role: .destructive) {
                        showingNewManualSheet = false
                    }
                    Button("Keep Editing", role: .cancel) {}
                }
            }
            .mobilePresentationSizingForm()
            .mobileSheetTheme()
            .libraryChangeFeedback(creation)
            .interactiveDismissDisabled(hasNewManualEdits || creation.isWorking)
        }
        .sheet(isPresented: $showingNewSmartSheet) {
            SmartPlaylistEditorView(store: store, existing: nil)
                .mobileSheetTheme()
        }
        .fileImporter(isPresented: $importingM3U, allowedContentTypes: Self.m3uContentTypes) { result in
            let presence = presence
            Task { @MainActor in
                isProcessingM3UImport = true
                defer { isProcessingM3UImport = false }
                let message: String
                do {
                    let url = try result.get()
                    let outcome = try await store.importM3UPlaylist(from: url)
                    if outcome.matchedTrackIDs.isEmpty {
                        message = String(localized: "No songs in \"\(outcome.playlistName)\" matched your local library.")
                    } else if outcome.unmatchedCount > 0 {
                        message = String(localized: "Imported \"\(outcome.playlistName)\" with \(outcome.matchedTrackIDs.count) songs (\(outcome.unmatchedCount) not found locally).")
                    } else {
                        message = String(localized: "Imported \"\(outcome.playlistName)\" with \(outcome.matchedTrackIDs.count) songs.")
                    }
                } catch {
                    message = error.plainText
                }
                // A file that is still in iCloud takes a while, and another page may be open by now.
                if presence.isLeft {
                    MobileIntentRouter.shared.say(message, title: String(localized: "Import Playlist"))
                } else {
                    m3uImportAlertMessage = message
                }
            }
        }
        .keepsTrack(in: presence)
        .alert("Import Playlist", isPresented: Binding(
            get: { m3uImportAlertMessage != nil },
            set: { if !$0 { m3uImportAlertMessage = nil } }
        )) {
            Button("OK") { m3uImportAlertMessage = nil }
        } message: {
            Text(m3uImportAlertMessage ?? "")
        }
        .confirmationDialog(
            manualPendingDeletion.map { "Delete \"\($0.name)\"?" } ?? "Delete Playlist?",
            isPresented: Binding(
                get: { manualPendingDeletion != nil },
                set: { if !$0 { manualPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = manualPendingDeletion {
                Button("Delete \"\(target.name)\"", role: .destructive) {
                    change.perform(String(localized: "Couldn't delete this playlist")) { try await store.deleteManualPlaylist(id: target.id) }
                    manualPendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) { manualPendingDeletion = nil }
        } message: {
            Text("Deleting a playlist does not remove any songs from your library.")
        }
        .confirmationDialog(
            smartPendingDeletion.map { "Delete \"\($0.name)\"?" } ?? "Delete Smart Playlist?",
            isPresented: Binding(
                get: { smartPendingDeletion != nil },
                set: { if !$0 { smartPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = smartPendingDeletion {
                Button("Delete \"\(target.name)\"", role: .destructive) {
                    change.perform(String(localized: "Couldn't delete this smart playlist")) { try await store.deleteSmartPlaylist(id: target.id) }
                    smartPendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) { smartPendingDeletion = nil }
        } message: {
            Text("Deleting a smart playlist does not remove any songs from your library.")
        }
    }
}

// MARK: - Manual Playlist Detail

public struct ManualPlaylistDetailView: View {
    public let playlistID: UUID
    public let showsNowPlayingToolbarItem: Bool
    @ObservedObject private var store: MobileLibraryStore
    @StateObject private var change = LibraryChange()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct SortRequest: Equatable {
        let order: MobileSongSortOption?
        let trackIDs: [UUID]
        let version: Int
    }

    /// Nothing means the order of the playlist itself.
    @State private var songOrder: MobileSongSortOption?
    /// The songs in `songOrder`, once they are sorted.
    @State private var sortedIDs: [UUID]?
    @State private var isReordering = false
    @StateObject private var edits = PlaylistEditQueue()
    @State private var pageRows = PlaylistPageRows()
    @State private var showingAddSongs = false
    @StateObject private var rename = LibraryChange()
    @State private var showingRenameSheet = false
    @State private var draftName = ""
    @State private var draftDescription = ""
    @State private var confirmingDiscardRename = false
    @State private var confirmingDelete = false
    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?

    public init(
        playlistID: UUID,
        store: MobileLibraryStore,
        showsNowPlayingToolbarItem: Bool = true
    ) {
        self.playlistID = playlistID
        self.store = store
        self.showsNowPlayingToolbarItem = showsNowPlayingToolbarItem
        _songOrder = State(initialValue: PlaylistSongOrder.load(for: playlistID))
    }

    /// While the playlist is edited it always shows its own order, the only one that can be changed.
    private func shown(_ content: PlaylistRows) -> [PlaylistRow] {
        guard songOrder != nil, !isReordering else { return content.rows }
        // Sorting takes a moment. Rows that change their places right after the page opened would look like a fault.
        guard let sortedIDs else { return [] }
        return pageRows.rows(as: sortedIDs)
    }

    private func sort(_ songs: [SharedSong]) async {
        guard let order = songOrder else {
            sortedIDs = nil
            return
        }
        let names = store.songNameOrder
        let worker = Task.detached(priority: .userInitiated) {
            PlaylistSongOrder.sortedIDs(of: songs.map(\.song), by: order, names: names)
        }
        let ids = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        if !Task.isCancelled { sortedIDs = ids }
    }

    /// Rows can be moved without the edit mode too, but not in a sorted list: they would jump back.
    private func move(visibleSlots: [Int], base: [UUID]) -> ((IndexSet, Int) -> Void)? {
        guard songOrder == nil || isReordering else { return nil }
        return { source, destination in
            edit(.move(source, to: destination), visibleSlots: visibleSlots, base: base)
        }
    }

    private var orderPicker: some View {
        Picker("Sort By", selection: Binding(
            get: { songOrder },
            set: { next in
                songOrder = next
                PlaylistSongOrder.save(next, for: playlistID)
            }
        )) {
            Text("Manual Order").tag(MobileSongSortOption?.none)
            ForEach(PlaylistSongOrder.choices) { option in
                Text(option.title).tag(MobileSongSortOption?.some(option))
            }
        }
        .pickerStyle(.menu)
    }

    private var playlist: ManualPlaylist? {
        store.manualPlaylist(by: playlistID)
    }

    private func hasRenameEdits(for playlist: ManualPlaylist) -> Bool {
        draftName.trimmingCharacters(in: .whitespacesAndNewlines) != playlist.name
            || draftDescription.trimmingCharacters(in: .whitespacesAndNewlines) != playlist.description
    }

    private func edit(_ edit: PlaylistEditQueue.Edit, visibleSlots: [Int], base: [UUID]) {
        edits.add(edit, visibleSlots: visibleSlots, base: base, playlistID: playlistID, store: store)
    }

    public var body: some View {
        Group {
            if let playlist {
                let activeTrackIDs = edits.trackIDs ?? playlist.trackIDs
                let content = pageRows.content(of: activeTrackIDs, version: store.songsVersion) { id in
                    store.sharedSong(by: id)
                }
                let playlistSongs = content.songs
                let visibleSlots = content.slots
                let shownEntries = shown(content)
                // Whole songs only after a tap: each is more than a kilobyte.
                let shownTracks: () -> [Track] = { shownEntries.map(\.track) }
                let sortRequest = SortRequest(
                    order: songOrder, trackIDs: content.songIDs, version: store.searchIndexVersion
                )

                MobileList {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            if !playlist.description.isEmpty {
                                Text(playlist.description)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            let missing = activeTrackIDs.count - playlistSongs.count
                            if missing > 0 {
                                Text("\(MobileLibraryFormatting.songCountLabel(missing)) unavailable on this device")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(MobileLibraryFormatting.playlistCountSummary(localCount: playlistSongs.count, totalCount: activeTrackIDs.count)) · \(MobileLibraryFormatting.totalDurationSummary(content.seconds))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            MobilePlayShuffleBar(
                                playTitle: "Play",
                                isDisabled: playlistSongs.isEmpty,
                                regularMaxWidth: 380,
                                onPlay: { store.play(tracks: shownTracks(), startingAt: 0) },
                                onShuffle: { store.play(tracks: playlistSongs.map(\.song).shuffled(), startingAt: 0) }
                            )
                        }
                        .padding(.vertical, 4)
                    }

                    if playlistSongs.isEmpty {
                        Section {
                            if !activeTrackIDs.isEmpty {
                                ContentUnavailableView {
                                    MobileEmptyTitle("No Songs on This Device", systemImage: "music.note.list")
                                } description: {
                                    Text("This playlist includes \(MobileLibraryFormatting.songCountLabel(activeTrackIDs.count)) from your Mac that are not downloaded on this device. Adjust your sync scope in Settings to download them, or add local songs.")
                                } actions: {
                                    Button("Add Songs") {
                                        showingAddSongs = true
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .mobileProminentButtonTint()
                                    .mobilePointerHover(.highlight)
                                }
                            } else {
                                ContentUnavailableView {
                                    Label("Empty Playlist", systemImage: "music.note.list")
                                } description: {
                                    Text("Add songs from your library to build this playlist.")
                                } actions: {
                                    Button("Add Songs") {
                                        showingAddSongs = true
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .mobileProminentButtonTint()
                                    .mobilePointerHover(.highlight)
                                }
                            }
                        }
                    } else {
                        Section("Songs") {
                            ForEach(NumberedRows(shownEntries)) { row in
                                let index = row.index
                                let entry = row.item
                                let track = entry.track
                                if isReordering {
                                    HStack(spacing: 12) {
                                        if !dynamicTypeSize.isAccessibilitySize {
                                            MobileArtworkImage(
                                                artworkHash: track.artworkHash,
                                                trackFilePath: track.artworkFallbackFilePath,
                                                size: 44,
                                                cornerRadius: 6,
                                                cache: store.artworkCache
                                            )
                                            .frame(width: 44, height: 44)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.displayTitle)
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                            Text(track.artistDisplay)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                        }
                                        Spacer()
                                        Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                } else {
                                    MobileRichTrackRow(
                                        track: track,
                                        subtitle: track.artistDisplay,
                                        showArtwork: true,
                                        isPlayingThis: store.nowPlayingTrackID == track.id,
                                        isPlaybackPlaying: store.isPlaybackPlaying,
                                        store: store,
                                        onPlay: { store.play(tracks: shownTracks(), startingAt: index) },
                                        onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                        onEditTags: { tracksToEditTags = $0 },
                                        onRequestRemoval: { removal = $0 },
                                        onRemoveFromPlaylist: {
                                            withAnimation {
                                                edit(.remove(IndexSet(integer: entry.position)), visibleSlots: visibleSlots, base: activeTrackIDs)
                                            }
                                        }
                                    )
                                }
                            }
                            .onDelete { offsets in
                                let positions = IndexSet(offsets.map { shownEntries[$0].position })
                                edit(.remove(positions), visibleSlots: visibleSlots, base: activeTrackIDs)
                            }
                            .onMove(perform: move(visibleSlots: visibleSlots, base: activeTrackIDs))
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .mobileGroupedListSurface()
                .environment(\.editMode, .constant(isReordering ? .active : .inactive))
                .task(id: sortRequest) { await sort(playlistSongs) }
                .navigationTitle(playlist.name)
                .alert(
                    edits.failure?.title ?? "",
                    isPresented: Binding(
                        get: { edits.failure != nil },
                        set: { if !$0 { edits.failure = nil } }
                    )
                ) {
                    Button("OK", role: .cancel) { edits.failure = nil }
                } message: {
                    Text(edits.failure?.detail ?? "")
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button(isReordering ? "Done" : "Edit") {
                            isReordering.toggle()
                        }
                        .mobilePointerHover(.highlight)
                        .disabled(playlistSongs.isEmpty && !isReordering)

                        Menu {
                            if !shownEntries.isEmpty {
                                MarkedSongsMenuContent(store: store, showsPlay: false, songs: { shownTracks() })
                                Divider()
                            }
                            Button {
                                showingAddSongs = true
                            } label: {
                                Label("Add Songs", systemImage: "plus")
                            }
                            Button {
                                draftName = playlist.name
                                draftDescription = playlist.description
                                showingRenameSheet = true
                            } label: {
                                Label("Rename Playlist", systemImage: "pencil")
                            }
                            orderPicker
                            if !playlistSongs.isEmpty {
                                ShareLink(
                                    item: M3U8PlaylistExportDocument(playlistName: playlist.name, songs: playlistSongs),
                                    preview: SharePreview("\(playlist.name).m3u8")
                                ) {
                                    Label("Export M3U8…", systemImage: "square.and.arrow.up")
                                }
                            }
                            Divider()
                            Button(role: .destructive) {
                                confirmingDelete = true
                            } label: {
                                Label("Delete Playlist", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Playlist actions")
                    }
                }
                .sheet(isPresented: $showingAddSongs) {
                    PlaylistTrackPickerSheet(
                        store: store,
                        existingTrackIDs: Set(playlist.trackIDs)
                    ) { selectedIDs in
                        try await store.addTracks(selectedIDs, toManualPlaylist: playlist.id)
                    }
                    .mobileSheetTheme()
                }
                .sheet(isPresented: $showingRenameSheet) {
                    let dirty = hasRenameEdits(for: playlist)
                    NavigationStack {
                        MobileForm {
                            TextField("Name", text: $draftName)
                            TextField("Description (optional)", text: $draftDescription)
                        }
                        .mobileGroupedListSurface()
                        .navigationTitle("Edit Playlist")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") {
                                    if dirty {
                                        confirmingDiscardRename = true
                                    } else {
                                        showingRenameSheet = false
                                    }
                                }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") {
                                    var updated = playlist
                                    updated.name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                                    updated.description = draftDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                                    rename.perform(String(localized: "Couldn't save playlist details")) {
                                        try await store.updateManualPlaylistDetails(updated)
                                        showingRenameSheet = false
                                    }
                                }
                                .fontWeight(.semibold)
                                .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .confirmationDialog(
                            "Discard your playlist changes?",
                            isPresented: $confirmingDiscardRename,
                            titleVisibility: .visible
                        ) {
                            Button("Discard Changes", role: .destructive) {
                                showingRenameSheet = false
                            }
                            Button("Keep Editing", role: .cancel) {}
                        }
                    }
                    .mobilePresentationSizingForm()
                    .mobileSheetTheme()
                    .libraryChangeFeedback(rename)
                    .interactiveDismissDisabled(dirty || rename.isWorking)
                }
                .confirmationDialog("Delete \"\(playlist.name)\"?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete \"\(playlist.name)\"", role: .destructive) {
                        change.perform(String(localized: "Couldn't delete this playlist")) {
                            try await store.deleteManualPlaylist(id: playlist.id)
                            dismiss()
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Deleting this playlist does not remove any songs from your library.")
                }
            } else {
                ContentUnavailableView("Playlist Not Found", systemImage: "list.bullet")
            }
        }
        .modifier(ConditionalIPadNowPlayingToolbarModifier(enabled: showsNowPlayingToolbarItem))
        .modifier(KeepsOpenPage(route: .playlist(playlistID)))
        .libraryChangeFeedback(change)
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
}

private struct ConditionalIPadNowPlayingToolbarModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.iPadNowPlayingToolbarItem()
        } else {
            content
        }
    }
}

// MARK: - Smart Playlist Detail

public struct SmartPlaylistDetailView: View {
    public let playlistID: UUID
    @ObservedObject private var store: MobileLibraryStore
    @StateObject private var change = LibraryChange()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showingEditor = false
    @State private var confirmingDelete = false
    @State private var tracksToEditTags: [Track]?
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?

    public init(playlistID: UUID, store: MobileLibraryStore) {
        self.playlistID = playlistID
        self.store = store
    }

    private var playlist: SmartPlaylist? {
        store.smartPlaylist(by: playlistID)
    }

    private func isSmartPlaylistPinned(_ id: UUID) -> Bool {
        let targetID = HomeSectionKind.smartPlaylist(id).id
        return store.homeConfig.sections.contains { $0.kind.id == targetID && $0.isVisible }
    }

    public var body: some View {
        Group {
            if let playlist {
                let matching = store.sharedSongsAndSeconds(in: playlist)
                let matchedSongs = matching.songs
                let matchedTracks: () -> [Track] = { matchedSongs.map(\.song) }
                let pinned = isSmartPlaylistPinned(playlist.id)
                MobileList {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(MobileLibraryFormatting.songCountLabel(matchedSongs.count)) · \(MobileLibraryFormatting.totalDurationSummary(matching.seconds))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            MobilePlayShuffleBar(
                                playTitle: "Play",
                                isDisabled: matchedSongs.isEmpty,
                                regularMaxWidth: 380,
                                onPlay: { store.play(tracks: matchedTracks(), startingAt: 0) },
                                onShuffle: { store.play(tracks: matchedTracks().shuffled(), startingAt: 0) }
                            )
                        }
                        .padding(.vertical, 4)
                    }

                    if matchedSongs.isEmpty {
                        Section {
                            ContentUnavailableView {
                                MobileEmptyTitle("No Matching Songs", systemImage: "gearshape.2")
                            } description: {
                                Text("Adjust the smart playlist rules to match songs in your library.")
                            } actions: {
                                Button("Edit Rules") {
                                    showingEditor = true
                                }
                                .buttonStyle(.borderedProminent)
                                .mobileProminentButtonTint()
                                .mobilePointerHover(.highlight)
                            }
                        }
                    } else {
                        Section("Matching Songs") {
                            ForEach(NumberedRows(matchedSongs)) { row in
                                let index = row.index
                                let track = row.item.song
                                MobileRichTrackRow(
                                    track: track,
                                    subtitle: track.artistDisplay,
                                    showArtwork: true,
                                    isPlayingThis: store.nowPlayingTrackID == track.id,
                                    isPlaybackPlaying: store.isPlaybackPlaying,
                                    store: store,
                                    onPlay: { store.play(tracks: matchedTracks(), startingAt: index) },
                                    onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                    onEditTags: { tracksToEditTags = $0 },
                                    onRequestRemoval: { removal = $0 }
                                )
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .mobileGroupedListSurface()
                .navigationTitle(playlist.name)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("Edit Rules") {
                            showingEditor = true
                        }
                        .mobilePointerHover(.highlight)

                        Menu {
                            if !matchedSongs.isEmpty {
                                MarkedSongsMenuContent(store: store, showsPlay: false, songs: matchedTracks)
                                Divider()
                            }
                            Button {
                                var next = store.homeConfig
                                if pinned {
                                    next.remove(kind: .smartPlaylist(playlist.id))
                                } else {
                                    next.addSmartPlaylist(id: playlist.id, title: playlist.name)
                                }
                                store.updateHomeConfig(next)
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                            } label: {
                                Label(
                                    pinned ? "Remove from Home" : "Pin to Home",
                                    systemImage: pinned ? "checkmark.circle.fill" : "house"
                                )
                            }
                            Divider()
                            Button(role: .destructive) {
                                confirmingDelete = true
                            } label: {
                                Label("Delete Smart Playlist", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .mobilePointerHover(.highlight)
                        .accessibilityLabel("Playlist actions")
                    }
                }
                .sheet(isPresented: $showingEditor) {
                    SmartPlaylistEditorView(store: store, existing: playlist)
                        .mobileSheetTheme()
                }
                .confirmationDialog("Delete \"\(playlist.name)\"?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete \"\(playlist.name)\"", role: .destructive) {
                        change.perform(String(localized: "Couldn't delete this smart playlist")) {
                            try await store.deleteSmartPlaylist(id: playlist.id)
                            dismiss()
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Deleting this smart playlist does not remove any songs from your library.")
                }
            } else {
                ContentUnavailableView("Smart Playlist Not Found", systemImage: "gearshape.2")
            }
        }
        .iPadNowPlayingToolbarItem()
        .modifier(KeepsOpenPage(route: .smartPlaylist(playlistID)))
        .libraryChangeFeedback(change)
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
}

// MARK: - Add To Playlist Sheet

public struct AddToPlaylistSheet: View {
    public let trackIDs: [UUID]
    @ObservedObject private var store: MobileLibraryStore
    private let onCompleted: (() -> Void)?
    @StateObject private var change = LibraryChange()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var insertPosition: PlaylistInsertPosition = .bottom
    @State private var newPlaylistName = ""
    @State private var repeated: RepeatedSongs?
    /// Kept from the start, so that no row moves under the finger.
    @State private var recentIDs: [UUID]

    public init(
        trackIDs: [UUID],
        store: MobileLibraryStore,
        onCompleted: (() -> Void)? = nil
    ) {
        self.trackIDs = trackIDs
        self.store = store
        self.onCompleted = onCompleted
        _recentIDs = State(initialValue: RecentPlaylists.offered(from: store.manualPlaylists).map(\.id))
    }

    public var body: some View {
        NavigationStack {
            MobileList {
                Section {
                    Picker("Insertion position", selection: $insertPosition) {
                        Text("Add to Bottom").tag(PlaylistInsertPosition.bottom)
                        Text("Add to Top").tag(PlaylistInsertPosition.top)
                    }
                    .pickerStyle(.segmented)
                    .frame(minHeight: 44)
                    .onChange(of: insertPosition) { _, _ in
                        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                    }
                }
                Section("New Playlist") {
                    let createLayout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                        : AnyLayout(HStackLayout(spacing: 12))
                    createLayout {
                        TextField("Playlist name", text: $newPlaylistName)
                            .submitLabel(.done)
                            .onSubmit { createPlaylist() }
                        Button("Create") { createPlaylist() }
                        .buttonStyle(MobileTextButtonStyle())
                        .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                let recent = recentIDs.compactMap { store.manualPlaylist(by: $0) }
                if !recent.isEmpty {
                    Section("Recently Used") {
                        ForEach(recent) { row($0) }
                    }
                }

                if !store.manualPlaylists.isEmpty {
                    Section("Existing Playlists") {
                        ForEach(store.manualPlaylists) { row($0) }
                    }
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Add \(MobileLibraryFormatting.songCountLabel(trackIDs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .asksAboutRepeatedSongs($repeated, add: add)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .mobilePresentationSizingForm()
        .libraryChangeFeedback(change)
        .interactiveDismissDisabled(change.isWorking)
    }

    private func row(_ playlist: ManualPlaylist) -> some View {
        let localCount = store.manualPlaylistSummary(for: playlist).localCount
        return Button {
            choose(playlist)
        } label: {
            HStack {
                Text(playlist.name)
                    .foregroundStyle(Color.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                Spacer()
                Text(MobileLibraryFormatting.playlistCountSummary(
                    localCount: localCount,
                    totalCount: playlist.trackIDs.count
                ))
                .font(.caption)
                .foregroundStyle(Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .mobilePointerHover(.highlight)
    }

    private func createPlaylist() {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        change.perform(String(localized: "Couldn't create this playlist")) {
            let created = try await store.createManualPlaylist(name: name, trackIDs: trackIDs)
            RecentPlaylists.used(created.id)
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            onCompleted?()
            dismiss()
        }
    }

    private func choose(_ playlist: ManualPlaylist) {
        if let found = RepeatedSongs(trackIDs, in: playlist.id, store: store) {
            repeated = found
        } else {
            add(trackIDs, to: playlist.id, leavingOutExisting: false)
        }
    }

    private func add(_ trackIDs: [UUID], to playlistID: UUID, leavingOutExisting: Bool) {
        change.perform(String(localized: "Couldn't add these songs")) {
            try await store.addTracks(
                trackIDs, toManualPlaylist: playlistID, at: insertPosition, leavingOutExisting: leavingOutExisting
            )
            RecentPlaylists.used(playlistID)
            MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
            onCompleted?()
            dismiss()
        }
    }
}

// MARK: - Song Picker for Manual Playlist

private struct PlaylistTrackPickerSheet: View {
    @ObservedObject var store: MobileLibraryStore
    let existingTrackIDs: Set<UUID>
    @StateObject private var change = LibraryChange()
    let onAdd: ([UUID]) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var filterText = ""
    @State private var displayedTracks: [Track] = []
    @State private var hasFilteredOnce = false
    /// The words the shown songs were searched with.
    @State private var shownQuery = ""
    @State private var selectedIDs: Set<UUID> = []
    @State private var confirmingDiscard = false

    init(
        store: MobileLibraryStore,
        existingTrackIDs: Set<UUID> = [],
        onAdd: @escaping ([UUID]) async throws -> Void
    ) {
        self.store = store
        self.existingTrackIDs = existingTrackIDs
        self.onAdd = onAdd
        self._displayedTracks = State(initialValue: store.tracks)
    }

    /// Only once the list shows what was searched for. Before that, the button would choose the whole library.
    private var showsSelectAll: Bool {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !query.isEmpty && shownQuery == query && !displayedTracks.isEmpty
    }

    /// After searching for an album, all of its songs are one tap away. Stays above the keyboard.
    private var selectAllBar: some View {
        let allSelected = displayedTracks.allSatisfy { selectedIDs.contains($0.id) }
        return Button(allSelected ? "Deselect All" : "Select All") {
            let shown = displayedTracks.map(\.id)
            if allSelected { selectedIDs.subtract(shown) } else { selectedIDs.formUnion(shown) }
        }
        .buttonStyle(MobileTextButtonStyle())
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(.bar)
    }

    var body: some View {
        NavigationStack {
            List(displayedTracks, id: \.id, selection: $selectedIDs) { track in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        Text(track.artistDisplay)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                    Spacer(minLength: 6)
                    if existingTrackIDs.contains(track.id) {
                        Label("In Playlist", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .overlay {
                if displayedTracks.isEmpty {
                    if filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView(
                            "No Songs",
                            systemImage: "music.note",
                            description: Text("Songs you sync or import will appear here.")
                        )
                    } else {
                        ContentUnavailableView.search(text: filterText)
                    }
                }
            }
            .searchable(text: $filterText, prompt: "Filter songs")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsSelectAll { selectAllBar }
            }
            .navigationTitle("Add Songs")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: "\(filterText)|\(store.searchIndexVersion)") {
                let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
                if hasFilteredOnce && !query.isEmpty {
                    try? await Task.sleep(for: .milliseconds(140))
                    guard !Task.isCancelled else { return }
                }
                let library = store.tracks
                if query.isEmpty {
                    displayedTracks = library
                    shownQuery = ""
                    hasFilteredOnce = true
                    return
                }
                let worker = Task.detached(priority: .userInitiated) { () -> [Track] in
                    var matches: [Track] = []
                    for track in library {
                        if Task.isCancelled { return [] }
                        if track.displayTitle.localizedStandardContains(query)
                            || track.artistDisplay.localizedStandardContains(query)
                            || track.album.localizedStandardContains(query) {
                            matches.append(track)
                        }
                    }
                    return matches
                }
                let computed = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                if !Task.isCancelled {
                    displayedTracks = computed
                    shownQuery = query
                    hasFilteredOnce = true
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if selectedIDs.isEmpty { dismiss() } else { confirmingDiscard = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add (\(selectedIDs.count))") {
                        let tracksSnapshot = store.tracks
                        let chosenIDs = selectedIDs
                        change.perform(String(localized: "Couldn't add these songs")) {
                            let ordered = await Task.detached(priority: .userInitiated) {
                                var result: [UUID] = []
                                result.reserveCapacity(chosenIDs.count)
                                for track in tracksSnapshot where chosenIDs.contains(track.id) {
                                    result.append(track.id)
                                    if result.count == chosenIDs.count { break }
                                }
                                return result
                            }.value
                            try await onAdd(ordered)
                            MobileHaptics.selectionConfirmed()
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedIDs.isEmpty)
                }
            }
            .confirmationDialog(
                "Discard your playlist changes?",
                isPresented: $confirmingDiscard,
                titleVisibility: .visible
            ) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .mobilePresentationSizingPage()
        .libraryChangeFeedback(change)
        .interactiveDismissDisabled(change.isWorking || !selectedIDs.isEmpty)
    }
}

import SonoKeepCore
import SwiftUI
import UniformTypeIdentifiers

private struct M3U8PlaylistExportDocument: Transferable {
    let playlistName: String
    let tracks: [Track]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .m3uPlaylist) { doc in
            var lines: [String] = ["#EXTM3U", "#PLAYLIST:\(doc.playlistName)"]
            lines.reserveCapacity(doc.tracks.count * 2 + 2)
            for track in doc.tracks {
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
    @State private var manualPendingDeletion: ManualPlaylist?
    @State private var smartPendingDeletion: SmartPlaylist?
    @State private var importingM3U = false
    @State private var isProcessingM3UImport = false
    @State private var m3uImportAlertMessage: String?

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

    public var body: some View {
        Group {
            if store.manualPlaylists.isEmpty && store.smartPlaylists.isEmpty {
                ContentUnavailableView {
                    Label("No Playlists", systemImage: "list.bullet")
                } description: {
                    Text("Create a manual playlist or a rule-based smart playlist.")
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
                                let count = store.tracks(for: playlist).count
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
                                .songGroupMenu(store: store) { store.tracks(for: playlist) }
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
                                .songGroupMenu(store: store) { store.tracks(for: playlist) }
                                .mobilePlaylistTrackDropTarget(
                                    playlistID: playlist.id,
                                    playlistName: playlist.name
                                ) { droppedIDs, targetPlaylistID in
                                    change.perform(String(localized: "Couldn't add these songs")) {
                                        try await store.addTracks(droppedIDs, toManualPlaylist: targetPlaylistID)
                                    }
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
        .sheet(isPresented: $showingNewManualSheet) {
            NavigationStack {
                MobileForm {
                    Section("Playlist Details") {
                        TextField("Name", text: $newManualName)
                        TextField("Description (optional)", text: $newManualDescription)
                    }
                }
                .mobileGroupedListSurface()
                .navigationTitle("New Playlist")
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
                                try await store.createManualPlaylist(name: name, description: desc)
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
            Task { @MainActor in
                isProcessingM3UImport = true
                defer { isProcessingM3UImport = false }
                do {
                    let url = try result.get()
                    let outcome = try await store.importM3UPlaylist(from: url)
                    if outcome.matchedTrackIDs.isEmpty {
                        m3uImportAlertMessage = String(localized: "No songs in \"\(outcome.playlistName)\" matched your local library.")
                    } else if outcome.unmatchedCount > 0 {
                        m3uImportAlertMessage = String(localized: "Imported \"\(outcome.playlistName)\" with \(outcome.matchedTrackIDs.count) songs (\(outcome.unmatchedCount) not found locally).")
                    } else {
                        m3uImportAlertMessage = String(localized: "Imported \"\(outcome.playlistName)\" with \(outcome.matchedTrackIDs.count) songs.")
                    }
                } catch {
                    m3uImportAlertMessage = error.plainText
                }
            }
        }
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
    private struct VisiblePlaylistEntry: Identifiable {
        let slot: Int
        let occurrence: Int
        let track: Track
        var id: String { "\(track.id.uuidString)#\(occurrence)" }
    }

    private struct PendingReorderOperation {
        let source: IndexSet
        let destination: Int
        let visibleSlots: [Int]
        let expectedTrackIDs: [UUID]
    }

    public let playlistID: UUID
    public let showsNowPlayingToolbarItem: Bool
    @ObservedObject private var store: MobileLibraryStore
    @StateObject private var change = LibraryChange()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var isReordering = false
    @State private var optimisticTrackIDs: [UUID]?
    @State private var reorderQueue: [PendingReorderOperation] = []
    @State private var isDrainingReorders = false
    @State private var reorderErrorMessage: String?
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
    }

    private var playlist: ManualPlaylist? {
        store.manualPlaylist(by: playlistID)
    }

    private func hasRenameEdits(for playlist: ManualPlaylist) -> Bool {
        draftName.trimmingCharacters(in: .whitespacesAndNewlines) != playlist.name
            || draftDescription.trimmingCharacters(in: .whitespacesAndNewlines) != playlist.description
    }

    private static func reorderedTrackIDs(
        _ trackIDs: [UUID],
        visibleSlots: [Int],
        from source: IndexSet,
        to destination: Int
    ) -> [UUID] {
        guard visibleSlots.allSatisfy(trackIDs.indices.contains),
              source.allSatisfy(visibleSlots.indices.contains),
              (0...visibleSlots.count).contains(destination) else {
            return trackIDs
        }
        var updated = trackIDs
        var visible = visibleSlots.map { trackIDs[$0] }
        visible.move(fromOffsets: source, toOffset: destination)
        for (index, slot) in visibleSlots.enumerated() {
            updated[slot] = visible[index]
        }
        return updated
    }

    private func enqueueReorder(
        source: IndexSet,
        destination: Int,
        visibleSlots: [Int],
        baseTrackIDs: [UUID]
    ) {
        let nextTrackIDs = Self.reorderedTrackIDs(baseTrackIDs, visibleSlots: visibleSlots, from: source, to: destination)
        guard nextTrackIDs != baseTrackIDs else { return }
        optimisticTrackIDs = nextTrackIDs
        reorderQueue.append(PendingReorderOperation(
            source: source,
            destination: destination,
            visibleSlots: visibleSlots,
            expectedTrackIDs: baseTrackIDs
        ))
        guard !isDrainingReorders else { return }
        isDrainingReorders = true
        Task { @MainActor in
            defer { isDrainingReorders = false }
            while !reorderQueue.isEmpty {
                let op = reorderQueue.removeFirst()
                do {
                    try await store.moveTracks(
                        from: op.source,
                        to: op.destination,
                        inManualPlaylist: playlistID,
                        expectedTrackIDs: op.expectedTrackIDs,
                        visibleSlots: op.visibleSlots
                    )
                } catch {
                    reorderQueue.removeAll()
                    optimisticTrackIDs = nil
                    reorderErrorMessage = error.plainText
                    return
                }
            }
            optimisticTrackIDs = nil
        }
    }

    public var body: some View {
        Group {
            if let playlist {
                let activeTrackIDs = optimisticTrackIDs ?? playlist.trackIDs
                let visibleEntries: [VisiblePlaylistEntry] = {
                    var counts: [UUID: Int] = [:]
                    var entries: [VisiblePlaylistEntry] = []
                    entries.reserveCapacity(activeTrackIDs.count)
                    for (slot, id) in activeTrackIDs.enumerated() {
                        guard let track = store.track(by: id) else { continue }
                        let occurrence = counts[id, default: 0]
                        counts[id] = occurrence + 1
                        entries.append(VisiblePlaylistEntry(slot: slot, occurrence: occurrence, track: track))
                    }
                    return entries
                }()
                let playlistTracks = visibleEntries.map(\.track)
                let visibleSlots = visibleEntries.map(\.slot)

                MobileList {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            if !playlist.description.isEmpty {
                                Text(playlist.description)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            let missing = activeTrackIDs.count - playlistTracks.count
                            if missing > 0 {
                                Text("\(MobileLibraryFormatting.songCountLabel(missing)) unavailable on this device")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            let totalSecs = playlistTracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                            Text("\(MobileLibraryFormatting.playlistCountSummary(localCount: playlistTracks.count, totalCount: activeTrackIDs.count)) · \(MobileLibraryFormatting.totalDurationSummary(totalSecs))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            MobilePlayShuffleBar(
                                playTitle: "Play",
                                isDisabled: playlistTracks.isEmpty,
                                regularMaxWidth: 380,
                                onPlay: { store.play(tracks: playlistTracks, startingAt: 0) },
                                onShuffle: { store.play(tracks: playlistTracks.shuffled(), startingAt: 0) }
                            )
                        }
                        .padding(.vertical, 4)
                    }

                    if playlistTracks.isEmpty {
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
                            ForEach(Array(visibleEntries.enumerated()), id: \.element.id) { index, entry in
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
                                        onPlay: { store.play(tracks: playlistTracks, startingAt: index) },
                                        onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
                                        onEditTags: { tracksToEditTags = $0 },
                                        onRequestRemoval: { removal = $0 }
                                    )
                                }
                            }
                            .onDelete { offsets in
                                guard !isDrainingReorders else { return }
                                optimisticTrackIDs = nil
                                change.perform(String(localized: "Couldn't remove these songs")) {
                                    try await store.removeTracks(
                                        at: offsets,
                                        fromManualPlaylist: playlist.id,
                                        expectedTrackIDs: playlist.trackIDs,
                                        visibleSlots: visibleSlots
                                    )
                                }
                            }
                            .onMove { source, destination in
                                enqueueReorder(
                                    source: source,
                                    destination: destination,
                                    visibleSlots: visibleSlots,
                                    baseTrackIDs: activeTrackIDs
                                )
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .mobileGroupedListSurface()
                .environment(\.editMode, .constant(isReordering ? .active : .inactive))
                .navigationTitle(playlist.name)
                .alert(
                    "Couldn't Reorder Songs",
                    isPresented: Binding(
                        get: { reorderErrorMessage != nil },
                        set: { if !$0 { reorderErrorMessage = nil } }
                    )
                ) {
                    Button("OK", role: .cancel) { reorderErrorMessage = nil }
                } message: {
                    Text(reorderErrorMessage ?? "")
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button(isReordering ? "Done" : "Edit") {
                            isReordering.toggle()
                        }
                        .mobilePointerHover(.highlight)
                        .disabled(playlistTracks.isEmpty && !isReordering)

                        Menu {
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
                            if !playlistTracks.isEmpty {
                                ShareLink(
                                    item: M3U8PlaylistExportDocument(playlistName: playlist.name, tracks: playlistTracks),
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
                let matchedTracks = store.tracks(for: playlist)
                let pinned = isSmartPlaylistPinned(playlist.id)
                MobileList {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            let totalSecs = matchedTracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                            Text("\(MobileLibraryFormatting.songCountLabel(matchedTracks.count)) · \(MobileLibraryFormatting.totalDurationSummary(totalSecs))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            MobilePlayShuffleBar(
                                playTitle: "Play",
                                isDisabled: matchedTracks.isEmpty,
                                regularMaxWidth: 380,
                                onPlay: { store.play(tracks: matchedTracks, startingAt: 0) },
                                onShuffle: { store.play(tracks: matchedTracks.shuffled(), startingAt: 0) }
                            )
                        }
                        .padding(.vertical, 4)
                    }

                    if matchedTracks.isEmpty {
                        Section {
                            ContentUnavailableView(
                                "No Matching Songs",
                                systemImage: "gearshape.2",
                                description: Text("Adjust the smart playlist rules to match songs in your library.")
                            )
                        }
                    } else {
                        Section("Matching Songs") {
                            ForEach(NumberedRows(matchedTracks)) { row in
                                let index = row.index
                                let track = row.item
                                MobileRichTrackRow(
                                    track: track,
                                    subtitle: track.artistDisplay,
                                    showArtwork: true,
                                    isPlayingThis: store.nowPlayingTrackID == track.id,
                                    isPlaybackPlaying: store.isPlaybackPlaying,
                                    store: store,
                                    onPlay: { store.play(tracks: matchedTracks, startingAt: index) },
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

    /// A playlist that holds some or all of the chosen songs already.
    private struct RepeatedSongs {
        let playlist: ManualPlaylist
        let count: Int
    }

    public init(
        trackIDs: [UUID],
        store: MobileLibraryStore,
        onCompleted: (() -> Void)? = nil
    ) {
        self.trackIDs = trackIDs
        self.store = store
        self.onCompleted = onCompleted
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
                        Button("Create") {
                            let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return }
                            change.perform(String(localized: "Couldn't create this playlist")) {
                                try await store.createManualPlaylist(name: name, trackIDs: trackIDs)
                                MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
                                onCompleted?()
                                dismiss()
                            }
                        }
                        .buttonStyle(MobileTextButtonStyle())
                        .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if !store.manualPlaylists.isEmpty {
                    Section("Existing Playlists") {
                        ForEach(store.manualPlaylists) { playlist in
                            let localCount = store.manualPlaylistSummary(for: playlist).localCount
                            Button {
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
                    }
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Add \(MobileLibraryFormatting.songCountLabel(trackIDs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                "Add Songs Again?",
                isPresented: Binding(get: { repeated != nil }, set: { if !$0 { repeated = nil } }),
                presenting: repeated
            ) { found in
                repeatedSongsButtons(found)
            } message: { found in
                Text("Already in “\(found.playlist.name)”: \(MobileLibraryFormatting.songCountLabel(found.count))")
            }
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

    @ViewBuilder
    private func repeatedSongsButtons(_ found: RepeatedSongs) -> some View {
        Button("Add Anyway") { add(to: found.playlist) }
        if found.count < trackIDs.count {
            Button("Add Only New Songs") { add(to: found.playlist, leavingOutExisting: true) }
        }
        Button("Cancel", role: .cancel) {}
    }

    private func choose(_ playlist: ManualPlaylist) {
        let count = store.songsAlready(inManualPlaylist: playlist.id, of: trackIDs)
        if count > 0 {
            repeated = RepeatedSongs(playlist: playlist, count: count)
        } else {
            add(to: playlist)
        }
    }

    private func add(to playlist: ManualPlaylist, leavingOutExisting: Bool = false) {
        change.perform(String(localized: "Couldn't add these songs")) {
            try await store.addTracks(
                trackIDs, toManualPlaylist: playlist.id, at: insertPosition, leavingOutExisting: leavingOutExisting
            )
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
                    hasFilteredOnce = true
                    return
                }
                let worker = Task.detached(priority: .userInitiated) { () -> [Track] in
                    var matches: [Track] = []
                    for track in library {
                        if Task.isCancelled { return [] }
                        if track.displayTitle.localizedCaseInsensitiveContains(query)
                            || track.artistDisplay.localizedCaseInsensitiveContains(query)
                            || track.album.localizedCaseInsensitiveContains(query) {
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
                        let ordered = store.tracks.map(\.id).filter { selectedIDs.contains($0) }
                        change.perform(String(localized: "Couldn't add these songs")) {
                            try await onAdd(ordered)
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

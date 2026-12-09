import SonoKeepCore
import SwiftUI

/// Displays both Smart Playlists and Manual Playlists with create, edit, and confirmed delete actions.
public struct PlaylistsView: View {
    @ObservedObject private var store: MobileLibraryStore

    @State private var showingNewManualSheet = false
    @State private var showingNewSmartSheet = false
    @State private var newManualName = ""
    @State private var newManualDescription = ""
    @State private var manualPendingDeletion: ManualPlaylist?
    @State private var smartPendingDeletion: SmartPlaylist?

    public init(store: MobileLibraryStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            if store.manualPlaylists.isEmpty && store.smartPlaylists.isEmpty {
                ContentUnavailableView {
                    Label("No Playlists", systemImage: "list.bullet")
                } description: {
                    Text("Create a manual playlist or a rule-based smart playlist.")
                } actions: {
                    HStack(spacing: 10) {
                        Button("New Playlist") {
                            showingNewManualSheet = true
                        }
                        .buttonStyle(.borderedProminent)

                        Button("New Smart Playlist") {
                            showingNewSmartSheet = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                List {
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
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 34, height: 34)
                                            .accessibilityHidden(true)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.name)
                                                .font(.body)
                                                .lineLimit(1)
                                            Text(MobileLibraryFormatting.songCountLabel(count))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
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
                                let count = store.tracks(for: playlist).count
                                NavigationLink {
                                    ManualPlaylistDetailView(playlistID: playlist.id, store: store)
                                } label: {
                                    HStack(spacing: 12) {
                                        let coverTrack = store.tracks(for: playlist).first
                                        MobileArtworkImage(
                                            artworkHash: coverTrack?.artworkHash,
                                            trackFilePath: coverTrack?.filePath,
                                            size: 46,
                                            cornerRadius: 6,
                                            cache: store.artworkCache
                                        )
                                        .frame(width: 46, height: 46)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.name)
                                                .font(.body)
                                                .lineLimit(1)
                                            Text(MobileLibraryFormatting.songCountLabel(count))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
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
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Create playlist")
            }
        }
        .sheet(isPresented: $showingNewManualSheet) {
            NavigationStack {
                Form {
                    Section("Playlist Details") {
                        TextField("Name", text: $newManualName)
                        TextField("Description (optional)", text: $newManualDescription)
                    }
                }
                .navigationTitle("New Playlist")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingNewManualSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Create") {
                            let name = newManualName
                            let desc = newManualDescription
                            Task {
                                _ = try? await store.createManualPlaylist(name: name, description: desc)
                                showingNewManualSheet = false
                            }
                        }
                        .fontWeight(.semibold)
                        .disabled(newManualName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .sheet(isPresented: $showingNewSmartSheet) {
            SmartPlaylistEditorView(store: store, existing: nil)
        }
        .confirmationDialog(
            "Delete Playlist",
            isPresented: Binding(
                get: { manualPendingDeletion != nil },
                set: { if !$0 { manualPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = manualPendingDeletion {
                Button("Delete \"\(target.name)\"", role: .destructive) {
                    Task { try? await store.deleteManualPlaylist(id: target.id) }
                    manualPendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) { manualPendingDeletion = nil }
        } message: {
            Text("Deleting a playlist does not delete any songs from your library.")
        }
        .confirmationDialog(
            "Delete Smart Playlist",
            isPresented: Binding(
                get: { smartPendingDeletion != nil },
                set: { if !$0 { smartPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = smartPendingDeletion {
                Button("Delete \"\(target.name)\"", role: .destructive) {
                    Task { try? await store.deleteSmartPlaylist(id: target.id) }
                    smartPendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) { smartPendingDeletion = nil }
        } message: {
            Text("Deleting a smart playlist does not delete any songs from your library.")
        }
    }
}

// MARK: - Manual Playlist Detail

public struct ManualPlaylistDetailView: View {
    public let playlistID: UUID
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var isReordering = false
    @State private var showingAddSongs = false
    @State private var showingRenameSheet = false
    @State private var draftName = ""
    @State private var draftDescription = ""
    @State private var confirmingDelete = false

    public init(playlistID: UUID, store: MobileLibraryStore) {
        self.playlistID = playlistID
        self.store = store
    }

    private var playlist: ManualPlaylist? {
        store.manualPlaylist(by: playlistID)
    }

    public var body: some View {
        Group {
            if let playlist {
                let playlistTracks = store.tracks(for: playlist)
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            if !playlist.description.isEmpty {
                                Text(playlist.description)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            let totalSecs = playlistTracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                            Text("\(MobileLibraryFormatting.songCountLabel(playlistTracks.count)) · \(MobileLibraryFormatting.totalDurationSummary(totalSecs))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack(spacing: 12) {
                                Button {
                                    store.play(tracks: playlistTracks, startingAt: 0)
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(playlistTracks.isEmpty)

                                Button {
                                    store.play(tracks: playlistTracks.shuffled(), startingAt: 0)
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(playlistTracks.isEmpty)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if playlistTracks.isEmpty {
                        Section {
                            ContentUnavailableView {
                                Label("Empty Playlist", systemImage: "music.note.list")
                            } description: {
                                Text("Add songs from your library to build this playlist.")
                            } actions: {
                                Button("Add Songs") {
                                    showingAddSongs = true
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    } else {
                        Section("Songs") {
                            ForEach(Array(playlistTracks.enumerated()), id: \.offset) { index, track in
                                Button {
                                    store.play(tracks: playlistTracks, startingAt: index)
                                } label: {
                                    HStack(spacing: 12) {
                                        MobileArtworkImage(
                                            artworkHash: track.artworkHash,
                                            trackFilePath: track.filePath,
                                            size: 44,
                                            cornerRadius: 6,
                                            cache: store.artworkCache
                                        )
                                        .frame(width: 44, height: 44)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.displayTitle)
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(track.artistDisplay)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            .onDelete { offsets in
                                Task { try? await store.removeTracks(at: offsets, fromManualPlaylist: playlist.id) }
                            }
                            .onMove { source, destination in
                                Task { try? await store.moveTracks(from: source, to: destination, inManualPlaylist: playlist.id) }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .environment(\.editMode, .constant(isReordering ? .active : .inactive))
                .navigationTitle(playlist.name)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button(isReordering ? "Done" : "Edit") {
                            isReordering.toggle()
                        }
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
                            Divider()
                            Button(role: .destructive) {
                                confirmingDelete = true
                            } label: {
                                Label("Delete Playlist", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .sheet(isPresented: $showingAddSongs) {
                    PlaylistTrackPickerSheet(store: store) { selectedIDs in
                        Task { try? await store.addTracks(selectedIDs, toManualPlaylist: playlist.id) }
                    }
                }
                .sheet(isPresented: $showingRenameSheet) {
                    NavigationStack {
                        Form {
                            TextField("Name", text: $draftName)
                            TextField("Description", text: $draftDescription)
                        }
                        .navigationTitle("Edit Playlist")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { showingRenameSheet = false }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") {
                                    var updated = playlist
                                    updated.name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
                                    updated.description = draftDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                                    Task {
                                        try? await store.updateManualPlaylist(updated)
                                        showingRenameSheet = false
                                    }
                                }
                                .fontWeight(.semibold)
                                .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                }
                .confirmationDialog("Delete Playlist", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete \"\(playlist.name)\"", role: .destructive) {
                        Task {
                            try? await store.deleteManualPlaylist(id: playlist.id)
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
    }
}

// MARK: - Smart Playlist Detail

public struct SmartPlaylistDetailView: View {
    public let playlistID: UUID
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var showingEditor = false
    @State private var confirmingDelete = false

    public init(playlistID: UUID, store: MobileLibraryStore) {
        self.playlistID = playlistID
        self.store = store
    }

    private var playlist: SmartPlaylist? {
        store.smartPlaylist(by: playlistID)
    }

    public var body: some View {
        Group {
            if let playlist {
                let matchedTracks = store.tracks(for: playlist)
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            let totalSecs = matchedTracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }
                            Text("\(MobileLibraryFormatting.songCountLabel(matchedTracks.count)) · \(MobileLibraryFormatting.totalDurationSummary(totalSecs))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack(spacing: 12) {
                                Button {
                                    store.play(tracks: matchedTracks, startingAt: 0)
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(matchedTracks.isEmpty)

                                Button {
                                    store.play(tracks: matchedTracks.shuffled(), startingAt: 0)
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .disabled(matchedTracks.isEmpty)
                            }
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
                            ForEach(Array(matchedTracks.enumerated()), id: \.element.id) { index, track in
                                Button {
                                    store.play(tracks: matchedTracks, startingAt: index)
                                } label: {
                                    HStack(spacing: 12) {
                                        MobileArtworkImage(
                                            artworkHash: track.artworkHash,
                                            trackFilePath: track.filePath,
                                            size: 44,
                                            cornerRadius: 6,
                                            cache: store.artworkCache
                                        )
                                        .frame(width: 44, height: 44)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(track.displayTitle)
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(track.artistDisplay)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle(playlist.name)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("Edit Rules") {
                            showingEditor = true
                        }
                        Menu {
                            Button {
                                var next = store.homeConfig
                                next.addSmartPlaylist(id: playlist.id, title: playlist.name)
                                store.updateHomeConfig(next)
                            } label: {
                                Label("Pin to Home", systemImage: "house")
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
                    }
                }
                .sheet(isPresented: $showingEditor) {
                    SmartPlaylistEditorView(store: store, existing: playlist)
                }
                .confirmationDialog("Delete Smart Playlist", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete \"\(playlist.name)\"", role: .destructive) {
                        Task {
                            try? await store.deleteSmartPlaylist(id: playlist.id)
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
    }
}

// MARK: - Add To Playlist Sheet

public struct AddToPlaylistSheet: View {
    public let trackIDs: [UUID]
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var newPlaylistName = ""

    public init(trackIDs: [UUID], store: MobileLibraryStore) {
        self.trackIDs = trackIDs
        self.store = store
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("New Playlist") {
                    HStack {
                        TextField("Playlist name", text: $newPlaylistName)
                        Button("Create") {
                            let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return }
                            Task {
                                _ = try? await store.createManualPlaylist(name: name, trackIDs: trackIDs)
                                dismiss()
                            }
                        }
                        .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if !store.manualPlaylists.isEmpty {
                    Section("Existing Playlists") {
                        ForEach(store.manualPlaylists) { playlist in
                            Button {
                                Task {
                                    try? await store.addTracks(trackIDs, toManualPlaylist: playlist.id)
                                    dismiss()
                                }
                            } label: {
                                HStack {
                                    Text(playlist.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text(MobileLibraryFormatting.songCountLabel(playlist.trackIDs.count))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Add \(MobileLibraryFormatting.songCountLabel(trackIDs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Song Picker for Manual Playlist

private struct PlaylistTrackPickerSheet: View {
    @ObservedObject var store: MobileLibraryStore
    let onAdd: ([UUID]) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var filterText = ""
    @State private var selectedIDs: Set<UUID> = []

    private var filteredTracks: [Track] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.tracks }
        return store.tracks.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(q)
                || $0.artistDisplay.localizedCaseInsensitiveContains(q)
                || $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List(filteredTracks, id: \.id, selection: $selectedIDs) { track in
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.displayTitle)
                        .lineLimit(1)
                    Text(track.artistDisplay)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .environment(\.editMode, .constant(.active))
            .searchable(text: $filterText, prompt: "Filter songs")
            .navigationTitle("Add Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add (\(selectedIDs.count))") {
                        let ordered = store.tracks.map(\.id).filter { selectedIDs.contains($0) }
                        onAdd(ordered)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedIDs.isEmpty)
                }
            }
        }
    }
}

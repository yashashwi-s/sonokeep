import SonoKeepCore
import SwiftUI
import UIKit

/// Album detail view displaying unified multi-disc tracklists (`Disc 1`, `Disc 2`, ...),
/// lossless/format summary, Play & Shuffle controls, subtle dominant hero tinting, and tag editing.
public struct AlbumDetailView: View {
    public let albumID: String
    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var heroTint: Color?
    @State private var tracksToEditTags: [Track]?
    @State private var tracksToAddToPlaylist: [UUID]?
    @State private var tracksPendingDeletion: [Track]?
    @State private var albumNote: AlbumNoteRecord?
    @State private var isEditingAlbumNote: Bool = false

    public init(albumID: String, store: MobileLibraryStore) {
        self.albumID = albumID
        self.store = store
    }

    private var album: GroupedAlbum? {
        store.album(by: albumID)
    }

    private struct DiscSection: Identifiable {
        let discNumber: Int
        let tracks: [Track]
        var id: Int { discNumber }
    }

    private func discSections(for album: GroupedAlbum) -> [DiscSection] {
        var grouped: [Int: [Track]] = [:]
        for track in album.tracks {
            let disc = track.discNumber ?? AlbumGrouper.stripDiscSuffix(from: track.album).inferredDisc ?? 1
            grouped[max(1, disc), default: []].append(track)
        }
        return grouped.keys.sorted().map { discNum in
            DiscSection(discNumber: discNum, tracks: grouped[discNum] ?? [])
        }
    }

    public var body: some View {
        Group {
            if let album {
                albumListContent(album)
            } else {
                ContentUnavailableView(
                    "Album Not Found",
                    systemImage: "square.stack",
                    description: Text("This album is no longer in your library.")
                )
            }
        }
        .navigationTitle(album?.title ?? "Album")
        .navigationBarTitleDisplayMode(.inline)
        .iPadNowPlayingToolbarItem()
        .toolbar {
            ToolbarItem(placement: .principal) {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        }
        .sheet(isPresented: Binding(
            get: { tracksToEditTags != nil },
            set: { if !$0 { tracksToEditTags = nil } }
        )) {
            if let tracks = tracksToEditTags {
                MobileTagEditorSheet(tracks: tracks, store: store)
            }
        }
        .sheet(isPresented: Binding(
            get: { tracksToAddToPlaylist != nil },
            set: { if !$0 { tracksToAddToPlaylist = nil } }
        )) {
            if let ids = tracksToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store)
            }
        }
        .sheet(isPresented: $isEditingAlbumNote) {
            if let album {
                MobileAlbumNoteEditorSheet(
                    album: album,
                    existingRecord: albumNote
                ) { updated in
                    albumNote = updated
                }
            }
        }
        .confirmationDialog(
            "Delete from Library",
            isPresented: Binding(
                get: { tracksPendingDeletion != nil },
                set: { if !$0 { tracksPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let targets = tracksPendingDeletion {
                Button("Delete \(MobileLibraryFormatting.songCountLabel(targets.count))", role: .destructive) {
                    Task {
                        try? await store.deleteTracks(ids: targets.map(\.id), removeManagedLocalFiles: true)
                    }
                    tracksPendingDeletion = nil
                }
            }
            Button("Cancel", role: .cancel) {
                tracksPendingDeletion = nil
            }
        } message: {
            if let targets = tracksPendingDeletion {
                Text("Remove \(MobileLibraryFormatting.songCountLabel(targets.count)) from this device. This does not delete files on your Mac.")
            }
        }
    }

    private func albumListContent(_ album: GroupedAlbum) -> some View {
        let sections = discSections(for: album)
        let showDiscHeaders = sections.count > 1 || album.discCount > 1

        return List {
            Section {
                albumHeroHeader(album)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                    .listRowBackground(heroTintBackground)
                    .listRowSeparator(.hidden)
            }

            ForEach(sections) { section in
                Section {
                    ForEach(section.tracks) { track in
                        albumTrackRow(track: track, album: album)
                    }
                } header: {
                    if showDiscHeaders {
                        Text("Disc \(section.discNumber)")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }

            Section {
                albumNotesFooterRow(album)

                VStack(alignment: .leading, spacing: 4) {
                    Text(MobileLibraryFormatting.formatSummary(for: album))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !album.genres.isEmpty {
                        Text(album.genres.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .listStyle(.plain)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        store.playNext(album.tracks)
                    } label: {
                        Label("Play Next", systemImage: "text.insert")
                    }
                    Button {
                        store.addToQueue(album.tracks)
                    } label: {
                        Label("Add to Queue", systemImage: "text.append")
                    }
                    Button {
                        tracksToAddToPlaylist = album.trackIDs
                    } label: {
                        Label("Add Album to Playlist", systemImage: "text.badge.plus")
                    }
                    Divider()
                    Button {
                        tracksToEditTags = album.tracks
                    } label: {
                        Label("Edit Album Tags", systemImage: "tag")
                    }
                    let allLoved = album.tracks.allSatisfy(\.isLoved)
                    Button {
                        Task {
                            await store.setLoved(!allLoved, for: album.trackIDs)
                        }
                    } label: {
                        Label(
                            allLoved ? "Remove Love from Album" : "Love All Songs",
                            systemImage: allLoved ? "heart.slash" : "heart"
                        )
                    }
                    Divider()
                    Button(role: .destructive) {
                        tracksPendingDeletion = album.tracks
                    } label: {
                        Label("Delete Album", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Album actions")
            }
        }
        .task(id: album.artworkHash) {
            if let tint = await store.artworkCache.dominantTint(
                artworkHash: album.artworkHash,
                trackFilePath: album.tracks.first?.filePath
            ) {
                heroTint = Color(uiColor: tint)
            } else {
                heroTint = nil
            }
        }
        .task(id: album.id) {
            albumNote = await LocalAlbumNotesStore.shared.note(for: album)
        }
    }

    private func albumNotesFooterRow(_ album: GroupedAlbum) -> some View {
        Button {
            isEditingAlbumNote = true
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "note.text")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Album Notes")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(albumNote == nil ? "Add" : "Edit")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let note = albumNote, !note.isEmpty {
                    if !note.acquiredNote.isEmpty {
                        Text(note.acquiredNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if !note.note.isEmpty {
                        Text(note.note)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(5)
                    }
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(albumNote == nil ? "Add album note for \(album.title)" : "Edit album note for \(album.title)")
    }

    private var heroTintBackground: Color {
        guard colorSchemeContrast != .increased, let heroTint else {
            return Color(uiColor: .systemBackground)
        }
        return heroTint.opacity(0.08)
    }

    @ViewBuilder
    private func albumHeroHeader(_ album: GroupedAlbum) -> some View {
        if horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize {
            HStack(alignment: .center, spacing: 24) {
                MobileArtworkImage(
                    artworkHash: album.artworkHash,
                    trackFilePath: album.tracks.first?.filePath,
                    size: 240,
                    cornerRadius: 12,
                    cache: store.artworkCache,
                    accessibilityLabelText: "Album artwork for \(album.title)"
                )
                .frame(width: 240, height: 240)

                VStack(alignment: .leading, spacing: 10) {
                    Text(album.title)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.leading)

                    Text(album.albumArtist)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)

                    let metaLine = albumHeaderMetadataLine(album)
                    if !metaLine.isEmpty {
                        Text(metaLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }

                    HStack(spacing: 12) {
                        Button {
                            store.playAlbum(album, shuffled: false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .frame(minWidth: 112)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)

                        Button {
                            store.playAlbum(album, shuffled: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(minWidth: 112)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
        } else {
            VStack(spacing: 14) {
                MobileArtworkImage(
                    artworkHash: album.artworkHash,
                    trackFilePath: album.tracks.first?.filePath,
                    size: dynamicTypeSize.isAccessibilitySize ? 200 : 220,
                    cornerRadius: 10,
                    cache: store.artworkCache,
                    accessibilityLabelText: "Album artwork for \(album.title)"
                )
                .frame(width: dynamicTypeSize.isAccessibilitySize ? 200 : 220, height: dynamicTypeSize.isAccessibilitySize ? 200 : 220)

                VStack(spacing: 4) {
                    Text(album.title)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)

                    Text(album.albumArtist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    let metaLine = albumHeaderMetadataLine(album)
                    if !metaLine.isEmpty {
                        Text(metaLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        store.playAlbum(album, shuffled: false)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)

                    Button {
                        store.playAlbum(album, shuffled: true)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func albumHeaderMetadataLine(_ album: GroupedAlbum) -> String {
        var parts: [String] = []
        parts.append(album.releaseType.displayName)
        if let year = album.year {
            parts.append(String(year))
        }
        if album.isHiRes {
            parts.append("Hi-Res Lossless")
        } else if album.isLossless {
            parts.append("Lossless")
        }
        return parts.joined(separator: " · ")
    }

    private func albumTrackRow(track: Track, album: GroupedAlbum) -> some View {
        let indexInAlbum = album.tracks.firstIndex(where: { $0.id == track.id }) ?? 0
        let isPlayingThis = store.nowPlayingTrackID == track.id
        let showArtistSubtitle = album.isCompilation
            || (!track.artistDisplay.isEmpty
                && AlbumGrouper.normalizeGroupingToken(track.artistDisplay) != AlbumGrouper.normalizeGroupingToken(album.albumArtist))

        return HStack(spacing: 12) {
            Button {
                store.play(tracks: album.tracks, startingAt: indexInAlbum)
            } label: {
                HStack(spacing: 12) {
                    if isPlayingThis {
                        Image(systemName: store.isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color.accentColor)
                            .frame(minWidth: 24, alignment: .trailing)
                            .accessibilityHidden(true)
                    } else {
                        Text(track.trackNumber.map(String.init) ?? "-")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(minWidth: 24, alignment: .trailing)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(.body.weight(isPlayingThis ? .semibold : .regular))
                            .foregroundStyle(isPlayingThis ? Color.accentColor : Color.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)

                        if showArtistSubtitle {
                            Text(track.artistDisplay)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    if track.isLoved {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("Loved")
                    }

                    let stars = MobileLibraryFormatting.stars(fromRating: track.rating)
                    if stars > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                            Text("\(stars)")
                                .monospacedDigit()
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(stars) out of 5 stars")
                    }

                    Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    store.playNext([track])
                } label: {
                    Label("Play Next", systemImage: "text.insert")
                }
                Button {
                    store.addToQueue([track])
                } label: {
                    Label("Add to Queue", systemImage: "text.append")
                }
                Button {
                    tracksToAddToPlaylist = [track.id]
                } label: {
                    Label("Add to Playlist", systemImage: "text.badge.plus")
                }
                Divider()
                Button {
                    Task { await store.toggleLoved(for: track) }
                } label: {
                    Label(track.isLoved ? "Remove Love" : "Love", systemImage: track.isLoved ? "heart.slash" : "heart")
                }
                MobileStarRatingMenu(currentRating: track.rating) { stars in
                    Task { await store.setStarRating(stars, for: [track.id]) }
                }
                Button {
                    tracksToEditTags = [track]
                } label: {
                    Label("Edit Tags", systemImage: "tag")
                }
                Divider()
                Button(role: .destructive) {
                    tracksPendingDeletion = [track]
                } label: {
                    Label("Delete from Library", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel("More actions for \(track.displayTitle)")
        }
    }
}

// MARK: - Local Album Notes Editor Sheet (iOS 17.0+)

private struct MobileAlbumNoteEditorSheet: View {
    let album: GroupedAlbum
    let existingRecord: AlbumNoteRecord?
    let onSaved: (AlbumNoteRecord?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var acquiredNote: String
    @State private var noteText: String
    @State private var isSaving: Bool = false

    init(
        album: GroupedAlbum,
        existingRecord: AlbumNoteRecord?,
        onSaved: @escaping (AlbumNoteRecord?) -> Void
    ) {
        self.album = album
        self.existingRecord = existingRecord
        self.onSaved = onSaved
        self._acquiredNote = State(initialValue: existingRecord?.acquiredNote ?? "")
        self._noteText = State(initialValue: existingRecord?.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title)
                            .font(.headline)
                        Text(album.albumArtist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Section("Where Acquired") {
                    TextField("Record shop, Bandcamp, gift...", text: $acquiredNote)
                }

                Section("Personal Notes") {
                    TextEditor(text: $noteText)
                        .frame(minHeight: 160)
                }

                if existingRecord != nil {
                    Section {
                        Button("Delete Note", role: .destructive) {
                            saveNote(note: "", acquired: "")
                        }
                        .disabled(isSaving)
                    }
                }
            }
            .navigationTitle("Album Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveNote(note: noteText, acquired: acquiredNote)
                    }
                    .disabled(isSaving)
                }
            }
        }
    }

    private func saveNote(note: String, acquired: String) {
        isSaving = true
        Task {
            let updated = try? await LocalAlbumNotesStore.shared.save(
                albumKey: LocalAlbumNotesStore.albumKey(for: album),
                albumTitle: album.title,
                albumArtist: album.albumArtist,
                note: note,
                acquiredNote: acquired
            )
            await MainActor.run {
                isSaving = false
                onSaved(updated)
                dismiss()
            }
        }
    }
}

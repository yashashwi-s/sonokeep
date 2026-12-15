import SonoKeepCore
import SwiftUI
import UIKit

/// Album detail view displaying unified multi-disc tracklists (`Disc 1`, `Disc 2`, ...),
/// lossless/format summary, Play & Shuffle controls, subtle dominant hero tinting, and tag editing.
public struct AlbumDetailView: View {
    public let albumID: String
    @ObservedObject private var store: MobileLibraryStore

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.mobileThemePalette) private var palette
    @Environment(\.mobileLayoutMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var heroTint: Color?
    @State private var tracksToEditTags: [Track]?
    @State private var tracksToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?
    @State private var credits: CreditsConnectionReport?
    @State private var albumNote: AlbumNoteRecord?
    @State private var isEditingAlbumNote: Bool = false
    @State private var navigatedArtistKey: String?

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
            let explicit = (track.discNumber ?? 0) > 0 ? track.discNumber : nil
            let inferred = AlbumGrouper.stripDiscSuffix(from: track.album).inferredDisc
            let validInferred = (inferred ?? 0) > 0 ? inferred : nil
            let disc = explicit ?? validInferred ?? 1
            grouped[disc, default: []].append(track)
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
                    .mobileSheetTheme()
            }
        }
        .sheet(isPresented: Binding(
            get: { tracksToAddToPlaylist != nil },
            set: { if !$0 { tracksToAddToPlaylist = nil } }
        )) {
            if let ids = tracksToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store)
                    .mobileSheetTheme()
            }
        }
        .sheet(isPresented: $isEditingAlbumNote) {
            if let album {
                MobileAlbumNoteEditorSheet(
                    album: album,
                    notesStore: store.albumNotesStore,
                    existingRecord: albumNote
                ) { updated in
                    albumNote = updated
                }
                .mobileSheetTheme()
            }
        }
        .confirmSongRemoval($removal, store: store) {
            if store.album(by: albumID) == nil { dismiss() }
        }
        .navigationDestination(item: $navigatedArtistKey) { key in
            ArtistDetailView(artistKey: key, store: store)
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
            if let credits, credits.focalTrack.id == album.tracks.first?.id {
                creditsSection(credits)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(palette.canvasBackground)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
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
                        MobileHaptics.loveToggled(isLoved: !allLoved, reduceMotion: reduceMotion)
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
                        removal = SongRemoval(album.tracks, album: album.title)
                    } label: {
                        Label("Remove Album from Device", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .mobilePointerHover(.highlight)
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
            albumNote = await store.albumNotesStore.note(for: album)
            guard !Task.isCancelled, let firstTrack = album.tracks.first else { return }
            credits = store.creditsReport(for: firstTrack)
        }
    }

    @ViewBuilder
    private func creditsSection(_ report: CreditsConnectionReport) -> some View {
        if report.albumEditions.count > 1 || report.totalConnectionCount > report.albumEditions.count {
            Section {
                if report.albumEditions.count > 1 {
                    Text("Other Editions / Pressings").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(report.albumEditions) { edition in
                        Button {
                            let tracks = edition.trackIDs.compactMap { store.track(by: $0) }
                            if !tracks.isEmpty { store.play(tracks: tracks) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "play.circle").font(.title2).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(edition.rawAlbumTitle).font(.body.weight(.medium))
                                    let details = [edition.year.map { String($0) }, edition.recordLabel]
                                        .compactMap { $0 }.filter { !$0.isEmpty }
                                    if !details.isEmpty {
                                        Text(details.joined(separator: " · ")).font(.subheadline)
                                    }
                                    Text(edition.qualitySummary).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Plays this edition")
                    }
                }
                connectionRows("Same Record Label", items: report.sameLabel)
                connectionRows("Same Composer", items: report.sameComposer)
                connectionRows("Appears On", items: report.appearsOn)
                connectionRows("Same Year Cohort", items: report.sameYearCohort)
            } header: {
                Text("Editions & Credits").font(.title3.weight(.semibold)).textCase(nil)
            }
        }
    }

    @ViewBuilder
    private func connectionRows(_ title: String, items: [CreditConnectionItem]) -> some View {
        if !items.isEmpty {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                if let related = store.album(containing: item.track.id), related.id != albumID {
                    NavigationLink {
                        AlbumDetailView(albumID: related.id, store: store)
                    } label: {
                        creditLabel(related.title, item: item)
                    }
                } else if let track = store.track(by: item.track.id) {
                    Button { store.play(tracks: [track]) } label: {
                        creditLabel(track.displayTitle, item: item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Plays this song")
                }
            }
        }
    }

    private func creditLabel(_ title: String, item: CreditConnectionItem) -> some View {
        HStack(spacing: 12) {
            MobileArtworkImage(artworkHash: item.track.artworkHash, trackFilePath: item.track.filePath,
                               size: 48, cornerRadius: 6, cache: store.artworkCache)
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text([item.track.artistDisplay, item.sharedEntity].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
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
                        .accessibilityHidden(true)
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
        .mobilePointerHover(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityHint(albumNote == nil ? "Double tap to add an album note for \(album.title)" : "Double tap to edit the album note for \(album.title)")
    }

    private var heroTintBackground: Color {
        guard colorSchemeContrast != .increased, let heroTint else {
            return palette.canvasBackground
        }
        return heroTint.opacity(0.08)
    }

    @ViewBuilder
    private func artistHeaderLink(for album: GroupedAlbum, font: Font, alignment: TextAlignment) -> some View {
        let artistKey = AlbumGrouper.normalizeGroupingToken(album.albumArtist)
        if !album.isCompilation, store.artist(byNormalizedKey: artistKey) != nil {
            Button {
                navigatedArtistKey = artistKey
            } label: {
                HStack(spacing: 4) {
                    Text(album.albumArtist)
                        .font(font)
                        .foregroundStyle(palette.accentColor)
                        .multilineTextAlignment(alignment)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accentColor.opacity(0.8))
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .accessibilityHint("Opens artist page")
        } else {
            Text(album.albumArtist)
                .font(font)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(alignment)
        }
    }

    @ViewBuilder
    private func albumHeroHeader(_ album: GroupedAlbum) -> some View {
        let useSideBySide = metrics.containerWidth >= 560 && !dynamicTypeSize.isAccessibilitySize
        if useSideBySide {
            let artEdge: CGFloat = metrics.containerWidth < 680 ? 180 : 240
            HStack(alignment: .center, spacing: 24) {
                MobileArtworkImage(
                    artworkHash: album.artworkHash,
                    trackFilePath: album.tracks.first?.filePath,
                    size: artEdge,
                    cornerRadius: 12,
                    cache: store.artworkCache,
                    accessibilityLabelText: "Album artwork for \(album.title)"
                )
                .frame(width: artEdge, height: artEdge)

                VStack(alignment: .leading, spacing: 10) {
                    Text(album.title)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.leading)

                    artistHeaderLink(for: album, font: .title3, alignment: .leading)

                    let metaLine = albumHeaderMetadataLine(album)
                    if !metaLine.isEmpty {
                        Text(metaLine)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }

                    ViewThatFits(in: .horizontal) {
                        playbackButtons(album, stacked: false)
                        playbackButtons(album, stacked: true)
                    }
                    .frame(maxWidth: 380, alignment: .leading)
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

                    artistHeaderLink(for: album, font: .subheadline, alignment: .center)

                    let metaLine = albumHeaderMetadataLine(album)
                    if !metaLine.isEmpty {
                        Text(metaLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }

                playbackButtons(album, stacked: dynamicTypeSize.isAccessibilitySize)
                    .frame(maxWidth: horizontalSizeClass == .regular ? 380 : .infinity)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func playbackButtons(_ album: GroupedAlbum, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button {
                store.playAlbum(album, shuffled: false)
            } label: {
                Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .mobileProminentButtonTint()
            .mobilePointerHover(.highlight)

            Button {
                store.playAlbum(album, shuffled: true)
            } label: {
                Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .mobilePointerHover(.highlight)
        }
        .controlSize(.large)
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
        let isPlayingThis = store.nowPlayingTrackID == track.id
        let showArtistSubtitle = album.isCompilation
            || (!track.artistDisplay.isEmpty
                && AlbumGrouper.normalizeGroupingToken(track.artistDisplay) != AlbumGrouper.normalizeGroupingToken(album.albumArtist))

        return HStack(spacing: 12) {
            Button {
                guard let index = album.tracks.firstIndex(where: { $0.id == track.id }) else { return }
                store.play(tracks: album.tracks, startingAt: index)
            } label: {
                HStack(spacing: 12) {
                    if isPlayingThis {
                        Image(systemName: store.isPlaybackPlaying ? "waveform" : "speaker.wave.2.fill")
                            .font(.subheadline)
                            .foregroundStyle(palette.accentColor)
                            .frame(minWidth: 24, alignment: .trailing)
                            .accessibilityHidden(true)
                    } else {
                        Text(track.trackNumber.map(String.init) ?? "-")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(minWidth: 24, alignment: .trailing)
                            .accessibilityHidden(track.trackNumber == nil)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.displayTitle)
                            .font(.body.weight(isPlayingThis ? .semibold : .regular))
                            .foregroundStyle(isPlayingThis ? palette.accentColor : Color.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                        if showArtistSubtitle {
                            Text(track.artistDisplay)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        }
                    }

                    Spacer(minLength: 8)

                    if track.isLoved {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(palette.accentColor)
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
            .accessibilityElement(children: .combine)
            .accessibilityValue(isPlayingThis ? (store.isPlaybackPlaying ? "Playing" : "Paused") : "")

            Menu {
                MobileTrackActionsMenuContent(
                    track: track,
                    store: store,
                    onPlay: nil,
                    onAddToPlaylist: { tracksToAddToPlaylist = $0 },
                    onEditTags: { tracksToEditTags = $0 },
                    onRequestRemoval: { removal = $0 }
                )
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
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
                onPlay: {
                    guard let index = album.tracks.firstIndex(where: { $0.id == track.id }) else { return }
                    store.play(tracks: album.tracks, startingAt: index)
                },
                onAddToPlaylist: { tracksToAddToPlaylist = $0 },
                onEditTags: { tracksToEditTags = $0 },
                onRequestRemoval: { removal = $0 }
            )
        }
    }
}

// MARK: - Local Album Notes Editor Sheet (iOS 17.0+)

private struct MobileAlbumNoteEditorSheet: View {
    let album: GroupedAlbum
    let notesStore: LocalAlbumNotesStore
    let existingRecord: AlbumNoteRecord?
    let onSaved: (AlbumNoteRecord?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var acquiredNote: String
    @State private var noteText: String
    @StateObject private var change = LibraryChange()
    @State private var confirmDiscard = false
    @State private var confirmDelete = false

    private var hasEdits: Bool {
        noteText.trimmingCharacters(in: .whitespacesAndNewlines) != (existingRecord?.note ?? "")
            || acquiredNote.trimmingCharacters(in: .whitespacesAndNewlines) != (existingRecord?.acquiredNote ?? "")
    }

    private var isBlank: Bool {
        noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && acquiredNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(
        album: GroupedAlbum,
        notesStore: LocalAlbumNotesStore,
        existingRecord: AlbumNoteRecord?,
        onSaved: @escaping (AlbumNoteRecord?) -> Void
    ) {
        self.album = album
        self.notesStore = notesStore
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
                    TextField("Record shop, Bandcamp, gift...", text: $acquiredNote, axis: .vertical)
                        .accessibilityLabel("Where acquired")
                }

                Section("Personal Notes") {
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $noteText)
                            .accessibilityLabel("Personal notes")
                            .frame(minHeight: 160)

                        if noteText.isEmpty {
                            Text("Liner notes, pressing details, memories...")
                                .font(.body)
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                }

                if existingRecord != nil {
                    Section {
                        Button("Delete Note", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .mobileGroupedListSurface()
            .navigationTitle("Album Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasEdits { confirmDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if isBlank { confirmDelete = true }
                        else { saveNote(note: noteText, acquired: acquiredNote, failureTitle: "Couldn't save this note") }
                    }
                    .fontWeight(.semibold)
                    .disabled(!hasEdits)
                }
            }
            .confirmationDialog("Discard your note changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .confirmationDialog("Delete the note for \"\(album.title)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Note", role: .destructive) {
                    saveNote(note: "", acquired: "", failureTitle: "Couldn't delete this note")
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This also removes the acquisition details from this device.")
            }
        }
        .mobilePresentationSizingForm()
        .interactiveDismissDisabled(hasEdits || change.isWorking)
        .libraryChangeFeedback(change)
    }

    private func saveNote(note: String, acquired: String, failureTitle: String) {
        change.perform(failureTitle) {
            let updated = try await notesStore.save(
                albumKey: LocalAlbumNotesStore.albumKey(for: album),
                albumTitle: album.title,
                albumArtist: album.albumArtist,
                note: note,
                acquiredNote: acquired
            )
            onSaved(updated)
            dismiss()
        }
    }
}

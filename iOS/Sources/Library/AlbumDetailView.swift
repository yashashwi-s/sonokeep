import PDFKit
import SonoKeepMetadata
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.mobileStudio) private var studio
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var albumSeed: ArtworkColorSeed?
    @State private var tracksToEditTags: [Track]?
    @State private var tracksToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?
    @State private var credits: CreditsConnectionReport?
    @State private var albumNote: AlbumNoteRecord?
    @State private var isEditingAlbumNote: Bool = false
    @State private var navigatedArtistKey: String?
    @State private var physicalEditions: [PhysicalEdition] = []
    @State private var editingPhysicalEdition: PhysicalEdition? = nil
    @State private var showingNewPhysicalCopy: Bool = false
    @State private var editionCompareTrack: Track? = nil
    @State private var hasAlternateEditions: Bool = false
    @State private var showingSessionDialog: Bool = false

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
        .musicHost()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let track = album?.tracks.first {
                    Menu {
                        MusicEntry(surface: .rehearsal, track: track, title: wm("deck.open"))
                        MusicEntry(surface: .lines, track: track)
                    } label: { Image(systemName: "book.pages").accessibilityLabel(wm("deck.open")) }
                }
            }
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
                    .mobilePresentationSizingPage()
            }
        }
        .sheet(isPresented: Binding(
            get: { tracksToAddToPlaylist != nil },
            set: { if !$0 { tracksToAddToPlaylist = nil } }
        )) {
            if let ids = tracksToAddToPlaylist {
                AddToPlaylistSheet(trackIDs: ids, store: store)
                    .mobileSheetTheme()
                    .mobilePresentationSizingPage()
            }
        }
        .sheet(isPresented: $isEditingAlbumNote) {
            if let album {
                MobileAlbumNoteEditorSheet(
                    album: album,
                    notesStore: store.albumNotesStore,
                    database: store.database,
                    existingRecord: albumNote
                ) { updated in
                    albumNote = updated
                }
                .mobileSheetTheme()
                .mobilePresentationSizingPage()
            }
        }
        .confirmSongRemoval($removal, store: store) {
            if store.album(by: albumID) == nil { dismiss() }
        }
        .navigationDestination(item: $navigatedArtistKey) { key in
            ArtistDetailView(artistKey: key, store: store)
        }
        .sheet(item: $editionCompareTrack) { track in
            MobileEditionCompareView(trackA: track, store: store, playback: studio.playback)
                .mobileSheetTheme()
                .mobilePresentationSizingPage()
        }
        .sheet(isPresented: $showingNewPhysicalCopy) {
            if let album {
                PhysicalEditionEditorSheet(existing: nil, initialAlbum: album, store: store) { _, _ in
                    await reloadPhysicalEditions(for: album)
                }
                .mobileSheetTheme()
                .mobilePresentationSizingPage()
            }
        }
        .sheet(item: $editingPhysicalEdition) { edition in
            if let album {
                PhysicalEditionEditorSheet(existing: edition, initialAlbum: album, store: store) { _, _ in
                    await reloadPhysicalEditions(for: album)
                }
                .mobileSheetTheme()
                .mobilePresentationSizingPage()
            }
        }
        .confirmationDialog("Start Album Session", isPresented: $showingSessionDialog, titleVisibility: .visible) {
            if let album {
                ForEach(AlbumSideMedium.allCases) { medium in
                    Button(medium.displayName) {
                        startAlbumSession(album, medium: medium)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Locks shuffle, crossfade, skip-silence, and repeat off while tracking sides and Heard in Full.")
        }
    }

    private func albumListContent(_ album: GroupedAlbum) -> some View {
        let sections = discSections(for: album)
        let showDiscHeaders = sections.count > 1 || album.discCount > 1

        return List {
            Section {
                albumHeroHeader(album)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                    .listRowBackground(
                        heroTintBackground
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: heroTintBackground)
                    )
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

            physicalCopiesSection(album)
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
                    if hasAlternateEditions, let firstTrack = album.tracks.first {
                        Button {
                            editionCompareTrack = firstTrack
                        } label: {
                            Label("Compare Editions", systemImage: "slider.horizontal.2.rectangle.and.arrow.triangle.2.circlepath")
                        }
                    }
                    Button {
                        showingNewPhysicalCopy = true
                    } label: {
                        Label("Add Physical Copy", systemImage: "books.vertical")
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
            guard let thumb = await store.artworkCache.loadImage(
                artworkHash: album.artworkHash,
                trackFilePath: album.tracks.first?.filePath,
                maxPixelSize: 64
            ), let cgImage = thumb.cgImage else {
                albumSeed = nil
                return
            }
            let extracted = await ArtworkPaletteExtractor.shared.extractPalette(
                artworkHash: album.artworkHash ?? album.id,
                cgImage: cgImage,
                trackTitleHint: album.title
            )
            if !Task.isCancelled {
                albumSeed = extracted
            }
        }
        .task(id: album.id) {
            albumNote = await store.albumNotesStore.note(for: album)
            await reloadPhysicalEditions(for: album)
            guard !Task.isCancelled, let firstTrack = album.tracks.first else { return }
            let libraryTracks = store.tracks
            let worker = Task.detached(priority: .utility) { () -> (CreditsConnectionReport?, Bool) in
                guard !Task.isCancelled else { return (nil, false) }
                let report = CreditsGraphEngine.explore(for: firstTrack, in: libraryTracks, maxPerSection: 12)
                guard !Task.isCancelled else { return (nil, false) }
                let hasAlternates = !EditionMatcher.findCandidates(for: firstTrack, in: libraryTracks).isEmpty
                return (report, hasAlternates)
            }
            let (computedCredits, computedAlternates) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let computedCredits else { return }
            credits = computedCredits
            hasAlternateEditions = computedAlternates
        }
    }

    @ViewBuilder
    private func creditsSection(_ report: CreditsConnectionReport) -> some View {
        if report.albumEditions.count > 1 || report.totalConnectionCount > report.albumEditions.count {
            Section {
                if report.albumEditions.count > 1 {
                    Text("Alternate Editions").font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(report.albumEditions, id: \.representativeTrackID) { edition in
                        EditionComparison(edition: edition, store: store)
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
        let resolved = MobileAtmosphereWash.resolvedBackground(
            base: palette.studio.surfaces.canvas,
            text: palette.studio.surfaces.text,
            detail: palette.studio.surfaces.detail,
            accentForeground: palette.studio.accent.foreground,
            seedPrimary: albumSeed?.primary,
            mode: studio.value.look.artworkMatching,
            isDark: palette.studio.isDark,
            scaleFactor: 0.80,
            increaseContrast: colorSchemeContrast == .increased,
            reduceTransparency: reduceTransparency,
            oledPureBlack: studio.value.oledPureBlackAccessibility || studio.value.playerSkin == .oledPureBlack
        )
        return resolved.color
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
                MobileFramedArtwork(
                    style: studio.value.artworkFrame,
                    slotSize: artEdge,
                    cleanCornerRadius: palette.radius,
                    artworkPrimary: albumSeed?.primary
                ) {
                    MobileArtworkImage(
                        artworkHash: album.artworkHash,
                        trackFilePath: album.tracks.first?.filePath,
                        size: artEdge,
                        cornerRadius: 0,
                        cache: store.artworkCache,
                        accessibilityLabelText: "Album artwork for \(album.title)",
                        showsBorder: false,
                        isRawFrameContent: true
                    )
                }
                .frame(width: artEdge, height: artEdge)
                .mobileSleeveCorner(album: album, store: store)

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
                    AlbumBookletButton(album: album)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
        } else {
            let stackedEdge: CGFloat = dynamicTypeSize.isAccessibilitySize ? 200 : 220
            VStack(spacing: 14) {
                MobileFramedArtwork(
                    style: studio.value.artworkFrame,
                    slotSize: stackedEdge,
                    cleanCornerRadius: palette.radius,
                    artworkPrimary: albumSeed?.primary
                ) {
                    MobileArtworkImage(
                        artworkHash: album.artworkHash,
                        trackFilePath: album.tracks.first?.filePath,
                        size: stackedEdge,
                        cornerRadius: 0,
                        cache: store.artworkCache,
                        accessibilityLabelText: "Album artwork for \(album.title)",
                        showsBorder: false,
                        isRawFrameContent: true
                    )
                }
                .frame(width: stackedEdge, height: stackedEdge)
                .mobileSleeveCorner(album: album, store: store)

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
                AlbumBookletButton(album: album)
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

            Button {
                showingSessionDialog = true
            } label: {
                Label("Session", systemImage: "record.circle")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .mobilePointerHover(.highlight)
            .accessibilityHint("Plays the album straight through in album order with side tracking.")
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private func physicalCopiesSection(_ album: GroupedAlbum) -> some View {
        let ref = WaveKReferencePalette.resolved(isDark: palette.studio.isDark)
        Section {
            HStack {
                Text("Physical Copies")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    showingNewPhysicalCopy = true
                } label: {
                    Label("Add Copy", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }

            if physicalEditions.isEmpty {
                Text("No physical LP, CD, cassette, or reel copy linked to this album yet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(physicalEditions) { edition in
                    PhysicalAccessionCardView(
                        edition: edition,
                        linkedAlbum: nil,
                        store: store,
                        palette: ref,
                        cardStockColor: ref.instrumentPaper.color,
                        hairline: 0.5,
                        onEdit: { editingPhysicalEdition = edition },
                        onDelete: {
                            Task {
                                try? await store.database.deletePhysicalEdition(id: edition.id)
                                await reloadPhysicalEditions(for: album)
                            }
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                }
            }
        }
    }

    private func reloadPhysicalEditions(for album: GroupedAlbum) async {
        let canonical = album.tracks.first.map { AlbumGrouper.canonicalAlbumKey(for: $0) } ?? album.id
        let matched = (try? await store.database.fetchPhysicalEditions(albumKey: canonical)) ?? []
        if !Task.isCancelled {
            physicalEditions = matched
        }
    }

    private func startAlbumSession(_ album: GroupedAlbum, medium: AlbumSideMedium) {
        guard let playback = studio.playback else {
            store.playAlbum(album, shuffled: false)
            return
        }
        let key = album.tracks.first.map { AlbumGrouper.canonicalAlbumKey(for: $0) } ?? album.id
        MobileHaptics.selectionConfirmed(reduceMotion: reduceMotion)
        Task {
            await playback.albumSessionController.startSession(
                albumKey: key,
                albumTitle: album.title,
                albumArtist: album.albumArtist,
                tracks: album.tracks,
                medium: medium,
                playback: playback
            )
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
    let database: LibraryDatabase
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
        database: LibraryDatabase,
        existingRecord: AlbumNoteRecord?,
        onSaved: @escaping (AlbumNoteRecord?) -> Void
    ) {
        self.album = album
        self.notesStore = notesStore
        self.database = database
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
            let albumKey = LocalAlbumNotesStore.albumKey(for: album)
            let updated = try await notesStore.save(
                albumKey: albumKey,
                albumTitle: album.title,
                albumArtist: album.albumArtist,
                note: note,
                acquiredNote: acquired
            )
            if updated == nil {
                try? await database.upsertSidecarTombstone(SidecarTombstone(
                    entityKind: SidecarMergeEngine.EntityKind.albumNote,
                    entityID: albumKey,
                    deletedAt: Date(),
                    albumKey: albumKey
                ))
            } else {
                try? await database.deleteSidecarTombstone(
                    entityKind: SidecarMergeEngine.EntityKind.albumNote,
                    entityID: albumKey
                )
            }
            onSaved(updated)
            dismiss()
        }
    }
}

private struct EditionComparison: View {
    let edition: AlbumEditionSummary
    @ObservedObject var store: MobileLibraryStore

    var body: some View {
        DisclosureGroup {
            let tracks = edition.trackIDs.compactMap { store.track(by: $0) }
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Average DR14", value: edition.averageDR.map { String(format: "%.1f", $0) } ?? "Unavailable")
                ForEach(tracks) { track in
                    HStack {
                        Text("\(track.discNumber ?? 1).\(track.trackNumber ?? 0)")
                            .monospacedDigit().foregroundStyle(.secondary)
                        Text(track.displayTitle)
                        Spacer()
                        if let dr = track.dynamicRangeDR { Text("DR\(dr)").foregroundStyle(.secondary) }
                        Text(MobileLibraryFormatting.trackDuration(track.effectiveDurationSeconds)).monospacedDigit()
                    }
                }
                Button {
                    store.play(tracks: tracks)
                } label: {
                    Label("Play This Edition", systemImage: "play.fill").frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .disabled(tracks.isEmpty)
            }.font(.subheadline).padding(.vertical, 6)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(edition.rawAlbumTitle).font(.body.weight(.medium))
                let details = [edition.year.map(String.init), edition.recordLabel].compactMap { $0 }.filter { !$0.isEmpty }
                if !details.isEmpty { Text(details.joined(separator: " · ")).font(.subheadline) }
                Text(edition.qualitySummary).font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight: 44)
        }
    }
}

enum MobileAlbumBooklets {
    static func discover(for tracks: [Track]) async -> [DigitalBookletAsset] {
        await Task.detached(priority: .utility) {
            var roots = Set<URL>(), paths = Set<String>()
            var assets: [DigitalBookletAsset] = []
            for track in tracks {
                guard let file = MobileTrackPathResolver.resolveFileURL(for: track)?.url else { continue }
                let directory = file.deletingLastPathComponent().standardizedFileURL
                guard roots.insert(directory).inserted else { continue }
                let result = DigitalBookletDiscovery.discover(in: directory, inspectPDFPageCount: false)
                assets += result.assets.filter { paths.insert($0.id).inserted }
            }
            return assets.sorted {
                if $0.isPDF != $1.isPDF { return $0.isPDF }
                return $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
            }
        }.value
    }
}

private struct AlbumBookletButton: View {
    let album: GroupedAlbum
    @State private var assets: [DigitalBookletAsset] = []
    @State private var presented = false

    var body: some View {
        VStack(spacing: 0) {
            if !assets.isEmpty {
                Button { presented = true } label: {
                    Label("Booklet", systemImage: "book").frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
            }
        }
        .task(id: album.tracks.map(\.filePath)) {
            assets = []
            let found = await MobileAlbumBooklets.discover(for: album.tracks)
            if !Task.isCancelled { assets = found }
        }
        .sheet(isPresented: $presented) {
            NavigationStack {
                MobileAlbumBookletViewer(assets: assets)
                    .navigationTitle(album.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { presented = false }
                        }
                    }
            }.mobileSheetTheme()
                .mobilePresentationSizingPage()
        }
    }
}

struct MobileAlbumBookletViewer: View {
    let assets: [DigitalBookletAsset]
    let initialPageIndex: Int
    @State private var index: Int

    init(assets: [DigitalBookletAsset], initialPageIndex: Int = 0) {
        self.assets = assets
        let clampedPage = max(0, initialPageIndex)
        self.initialPageIndex = clampedPage
        if let first = assets.first, !first.isPDF, !assets.isEmpty {
            self._index = State(initialValue: min(clampedPage, assets.count - 1))
        } else {
            self._index = State(initialValue: 0)
        }
    }

    var body: some View {
        if assets.indices.contains(index) {
            VStack(spacing: 8) {
                TabView(selection: $index) {
                    ForEach(assets.indices, id: \.self) { page in
                        if abs(page - index) <= 1 {
                            BookletPage(
                                asset: assets[page],
                                initialPDFPageIndex: (page == 0 && assets[page].isPDF) ? initialPageIndex : 0
                            )
                            .id(assets[page].id)
                            .tag(page)
                        } else {
                            Color.clear.tag(page)
                        }
                    }
                }.tabViewStyle(.page(indexDisplayMode: .never))
                Text(assets[index].displayName).font(.subheadline).lineLimit(2)
                HStack {
                    Button { index -= 1 } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.disabled(index == 0).accessibilityLabel("Previous file")
                    Text("\(index + 1) of \(assets.count)").font(.caption.monospacedDigit())
                    Button { index += 1 } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44)
                    }.disabled(index + 1 >= assets.count).accessibilityLabel("Next file")
                    ShareLink(item: assets[index].url) {
                        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                    }.accessibilityLabel("Share file")
                }
            }
        } else {
            ContentUnavailableView("No Booklet", systemImage: "book.closed")
        }
    }
}

private struct BookletPage: View {
    let asset: DigitalBookletAsset
    let initialPDFPageIndex: Int
    @State private var document: PDFDocument?
    @State private var page: Int
    @State private var failed = false

    init(asset: DigitalBookletAsset, initialPDFPageIndex: Int = 0) {
        self.asset = asset
        let clamped = max(0, initialPDFPageIndex)
        self.initialPDFPageIndex = clamped
        self._page = State(initialValue: clamped + 1)
    }

    var body: some View {
        VStack {
            if let document {
                ZoomableBookletDocument(
                    document: document,
                    initialPageIndex: initialPDFPageIndex,
                    page: $page
                )
                if asset.isPDF {
                    Text("Page \(page) of \(document.pageCount)").font(.caption.monospacedDigit())
                }
            } else if failed {
                ContentUnavailableView("Unable to Read File", systemImage: "doc.badge.ellipsis")
            } else {
                ProgressView()
            }
        }
        .task(id: asset.id) {
            guard document == nil else { return }
            let file = asset
            // Use PDFKit's native pinch, pan and double-tap controls for both PDFs and scans.
            let loaded = await Task.detached(priority: .userInitiated) { () -> PDFDocument? in
                if file.isPDF { return PDFDocument(url: file.url) }
                guard let image = MobileArtworkCache.downscaleImage(at: file.url, maxPixelSize: 3200),
                      let scan = PDFPage(image: image) else { return nil }
                let result = PDFDocument()
                result.insert(scan, at: 0)
                return result
            }.value
            guard !Task.isCancelled else { return }
            if let loaded, !loaded.isLocked, loaded.pageCount > 0 {
                let targetZeroBased = min(loaded.pageCount - 1, initialPDFPageIndex)
                page = targetZeroBased + 1
                document = loaded
            } else {
                failed = true
            }
        }
    }
}

private struct ZoomableBookletDocument: UIViewRepresentable {
    let document: PDFDocument
    let initialPageIndex: Int
    @Binding var page: Int

    func makeCoordinator() -> Coordinator { Coordinator(page: $page) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        view.autoScales = true
        if initialPageIndex > 0, document.pageCount > 0 {
            let targetIndex = min(document.pageCount - 1, initialPageIndex)
            if let targetPage = document.page(at: targetIndex) {
                view.go(to: targetPage)
            }
        }
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.changed(_:)),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}

    final class Coordinator: NSObject {
        let page: Binding<Int>
        init(page: Binding<Int>) { self.page = page }

        @objc func changed(_ notification: Notification) {
            guard let view = notification.object as? PDFView,
                  let document = view.document, let current = view.currentPage else { return }
            let index = document.index(for: current)
            if index != NSNotFound { page.wrappedValue = index + 1 }
        }
    }
}

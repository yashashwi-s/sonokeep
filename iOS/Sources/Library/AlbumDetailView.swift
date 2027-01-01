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

    @State private var headerMounted = true
    @State private var titleBelowBar = true
    /// Where the list begins on the screen: the lower edge of the navigation bar.
    @State private var barBottom: CGFloat = 0
    @State private var albumSeed: ArtworkColorSeed?
    @State private var tracksToEditTags: [Track]?
    @State private var tracksToAddToPlaylist: [UUID]?
    @State private var removal: SongRemoval?
    @State private var credits: CreditsConnectionReport?
    @State private var albumNote: AlbumNoteRecord?
    @State private var isEditingAlbumNote: Bool = false
    @State private var navigatedArtistKey: String?
    @State private var physicalEditions: [PhysicalEdition] = []
    @State private var couldNotReadPhysicalEditions = false
    @State private var editingPhysicalEdition: PhysicalEdition? = nil
    @State private var physicalEditionToDelete: PhysicalEdition? = nil
    @State private var physicalActionError: String? = nil
    @State private var showingNewPhysicalCopy: Bool = false
    @State private var editionCompareTrack: Track? = nil
    @State private var alternateEditionAnchorTrack: Track? = nil
    @State private var showingSessionDialog: Bool = false
    @State private var cachedDiscSections: [DiscSection] = []
    @State private var cachedDiscSectionsKey: String = ""
    @State private var place: AlbumPagePlace?
    @State private var booklet: AlbumBooklet?
    @State private var reverseSleeve: GroupedAlbum?

    public init(albumID: String, store: MobileLibraryStore) {
        self.albumID = albumID
        self.store = store
    }

    private var album: GroupedAlbum? {
        store.album(by: albumID) ?? place?.album(in: store)
    }

    private struct DiscSection: Identifiable, Sendable {
        let discNumber: Int
        let tracks: [Track]
        var id: Int { discNumber }
    }

    private nonisolated static func buildDiscSections(for tracks: [Track]) -> [DiscSection] {
        var grouped: [Int: [Track]] = [:]
        for track in tracks {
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
        .navigationTitle(album?.title.shownName ?? String(localized: "Album"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The page opens with the title in large letters under the cover. The bar repeats it only once that is gone.
            ToolbarItem(placement: .principal) {
                Text(album?.title.shownName ?? "")
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(largeTitleShows ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: largeTitleShows)
            }
        }
        .onChange(of: album.map { AlbumPagePlace($0) }, initial: true) { _, shown in
            if let shown { place = shown }
        }
        .opensSongPages(store: store, from: .album(albumID))
        .iPadNowPlayingToolbarItem()
        .modifier(KeepsOpenPage(route: .album(album?.id ?? albumID)))
        .environment(\.songPageOpener, nil) // the page below must not answer for this one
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
        .modifier(AlbumHeaderSheets(booklet: $booklet, reverseSleeve: $reverseSleeve, store: store))
        .confirmSongRemoval($removal, store: store) {
            if album == nil { dismiss() }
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
        .confirmationDialog(
            "Remove Physical Copy?",
            isPresented: Binding(
                get: { physicalEditionToDelete != nil },
                set: { if !$0 { physicalEditionToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove Copy", role: .destructive) {
                guard let edition = physicalEditionToDelete else { return }
                physicalEditionToDelete = nil
                Task {
                    do {
                        try await store.database.deletePhysicalEditionForGood(edition)
                        if let currentAlbum = album {
                            await reloadPhysicalEditions(for: currentAlbum)
                        }
                    } catch {
                        physicalActionError = error.plainText
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                physicalEditionToDelete = nil
            }
        } message: {
            if let edition = physicalEditionToDelete {
                Text("Removes \"\(edition.title)\" (\(edition.format.displayName)) from your Physical Shelf. Local audio files are not affected.")
            }
        }
        .alert(
            "Couldn't Remove Physical Copy",
            isPresented: Binding(
                get: { physicalActionError != nil },
                set: { if !$0 { physicalActionError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { physicalActionError = nil }
        } message: {
            Text(physicalActionError ?? "")
        }
    }

    private func albumListContent(_ album: GroupedAlbum) -> some View {
        let sectionsCacheKey = "\(album.id)-\(store.searchIndexVersion)"
        let sections = cachedDiscSectionsKey == sectionsCacheKey
            ? cachedDiscSections
            : Self.buildDiscSections(for: album.tracks)
        let showDiscHeaders = sections.count > 1 || album.discCount > 1

        return List {
            Section {
                albumHeroHeader(album)
                    .onAppear { headerMounted = true }
                    .onDisappear { headerMounted = false }
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 16, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            Group {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.tracks) { track in
                            albumTrackRow(track: track, album: album)
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 36 } // under every title alike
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
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                if let credits, credits.focalTrack.id == album.tracks.first?.id {
                    creditsSection(credits)
                }

                physicalCopiesSection(album)
            }
            // The system row colour is pure black in dark mode; the page behind it is not.
            .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background {
            // The colour of the cover fades into the page instead of ending in a hard line above the songs.
            palette.canvasBackground
                .overlay(alignment: .top) {
                    LinearGradient(
                        stops: [.init(color: heroTintBackground, location: 0.55), .init(color: heroTintBackground.opacity(0), location: 1)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 620)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: heroTintBackground)
                }
                .ignoresSafeArea()
        }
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
                    let allLoved = album.tracks.allSatisfy { (store.track(by: $0.id) ?? $0).isLoved }
                    Button {
                        let targetLove = !allLoved
                        let ids = album.trackIDs
                        Task {
                            await store.setLoved(targetLove, for: ids)
                            if ids.allSatisfy({ store.track(by: $0)?.isLoved == targetLove }) {
                                MobileHaptics.loveToggled(isLoved: targetLove, reduceMotion: reduceMotion)
                            }
                        }
                    } label: {
                        Label(
                            allLoved ? "Remove Love from Album" : "Love All Songs",
                            systemImage: allLoved ? "heart.slash" : "heart"
                        )
                    }
                    Button {
                        tracksToEditTags = album.tracks
                    } label: {
                        Label("Edit Album Tags", systemImage: "tag")
                    }
                    Divider()
                    if let compareTrack = alternateEditionAnchorTrack {
                        Button {
                            editionCompareTrack = compareTrack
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
                    Button(role: .destructive) {
                        removal = SongRemoval(album.tracks, album: album.title.shownName)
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
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).minY
        } action: { top in
            barBottom = top
        }
        .task(id: "\(album.artworkHash ?? "")|\(album.artworkFallbackFilePath ?? "")") {
            guard let thumb = await store.artworkCache.loadImage(
                artworkHash: album.artworkHash,
                trackFilePath: album.artworkFallbackFilePath,
                maxPixelSize: 64
            ), let cgImage = thumb.cgImage else {
                if !Task.isCancelled {
                    albumSeed = nil
                }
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
        .task(id: "\(album.id)-\(store.searchIndexVersion)") {
            let key = "\(album.id)-\(store.searchIndexVersion)"
            let albumTracks = album.tracks
            if cachedDiscSectionsKey != key {
                cachedDiscSections = Self.buildDiscSections(for: albumTracks)
                cachedDiscSectionsKey = key
            }
            albumNote = await store.albumNotesStore.note(for: album)
            await reloadPhysicalEditions(for: album)
            guard !Task.isCancelled, let firstTrack = albumTracks.first else {
                if !Task.isCancelled {
                    credits = nil
                    alternateEditionAnchorTrack = nil
                }
                return
            }
            let libraryTracks = store.tracks
            let worker = Task.detached(priority: .utility) { () -> (CreditsConnectionReport?, Track?) in
                guard !Task.isCancelled else { return (nil, nil) }
                let report = CreditsGraphEngine.explore(for: firstTrack, in: libraryTracks, maxPerSection: 12)
                guard !Task.isCancelled else { return (nil, nil) }
                var anchor: Track? = nil
                for candidate in albumTracks {
                    if Task.isCancelled { return (nil, nil) }
                    if !EditionMatcher.findCandidates(for: candidate, in: libraryTracks).isEmpty {
                        anchor = candidate
                        break
                    }
                }
                return (report, anchor)
            }
            let (computedCredits, computedAnchor) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let computedCredits else { return }
            credits = computedCredits
            alternateEditionAnchorTrack = computedAnchor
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
    private func connectionRows(_ title: LocalizedStringKey, items: [CreditConnectionItem]) -> some View {
        if !items.isEmpty {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                if let related = store.album(containing: item.track.id), related.id != album?.id {
                    SongPageLink(.album(related.id), showsArrow: true) {
                        creditLabel(related.title.shownName, item: item)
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
            MobileArtworkImage(artworkHash: item.track.artworkHash, trackFilePath: item.track.artworkFallbackFilePath,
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
        .accessibilityHint(albumNote == nil ? "Double tap to add an album note for \(album.title.shownName)" : "Double tap to edit the album note for \(album.title.shownName)")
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
        if !album.isCompilation, let artistKey = store.resolvedArtistKey(for: album.albumArtist) {
            Button {
                navigatedArtistKey = artistKey
            } label: {
                HStack(spacing: 4) {
                    Text(album.albumArtist.shownName)
                        .font(font)
                        .foregroundStyle(palette.accentColor)
                        .multilineTextAlignment(alignment)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accentColor.opacity(0.8))
                        .accessibilityHidden(true)
                }
                // The line itself is too low for a finger. The touch area reaches into the space around it.
                .contentShape(Rectangle().inset(by: -12))
            }
            .buttonStyle(.plain)
            .mobilePointerHover(.highlight)
            .accessibilityHint("Opens artist page")
        } else {
            Text(album.albumArtist.shownName)
                .font(font)
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(alignment)
        }
    }

    /// True while the title under the cover can be read, so that the bar does not repeat it.
    private var largeTitleShows: Bool { headerMounted && titleBelowBar }

    private func heroTitle(_ album: GroupedAlbum) -> some View {
        let edge = barBottom
        return Text(album.title.shownName)
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.frame(in: .global).maxY > edge
            } action: { visible in
                titleBelowBar = visible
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
                        trackFilePath: album.artworkFallbackFilePath,
                        size: artEdge,
                        cornerRadius: 0,
                        cache: store.artworkCache,
                        accessibilityLabelText: String(localized: "Album artwork for \(album.title.shownName)"),
                        showsBorder: false,
                        isRawFrameContent: true
                    )
                }
                .frame(width: artEdge, height: artEdge)
                .mobileSleeveCorner(album: album, store: store) { reverseSleeve = $0 }

                VStack(alignment: .leading, spacing: 10) {
                    heroTitle(album)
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

                    adaptivePlaybackButtons(album)
                        .frame(maxWidth: 380, alignment: .leading)
                        .padding(.top, 6)
                    AlbumBookletButton(album: album) { booklet = $0 }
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
                        trackFilePath: album.artworkFallbackFilePath,
                        size: stackedEdge,
                        cornerRadius: 0,
                        cache: store.artworkCache,
                        accessibilityLabelText: String(localized: "Album artwork for \(album.title.shownName)"),
                        showsBorder: false,
                        isRawFrameContent: true
                    )
                }
                .frame(width: stackedEdge, height: stackedEdge)
                .mobileSleeveCorner(album: album, store: store) { reverseSleeve = $0 }

                VStack(spacing: 4) {
                    heroTitle(album)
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

                adaptivePlaybackButtons(album)
                    .frame(maxWidth: horizontalSizeClass == .regular ? 380 : .infinity)
                    .padding(.top, 2)
                AlbumBookletButton(album: album) { booklet = $0 }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private enum PlaybackButtonLayout {
        case row
        case compact
        case stacked
    }

    /// Sessions are the least used of the three buttons, so on a narrow screen that one goes without words.
    private var sessionIconButton: some View {
        Button {
            showingSessionDialog = true
        } label: {
            Label("Session", systemImage: "record.circle")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .mobilePointerHover(.highlight)
        .accessibilityHint("Plays the album straight through in album order with side tracking.")
    }

    @ViewBuilder
    private func adaptivePlaybackButtons(_ album: GroupedAlbum) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            playbackButtons(album, layout: .stacked)
        } else {
            ViewThatFits(in: .horizontal) {
                playbackButtons(album, layout: .row)
                playbackButtons(album, layout: .compact)
                playbackButtons(album, layout: .stacked)
            }
        }
    }

    @ViewBuilder
    private func playbackButtons(_ album: GroupedAlbum, layout: PlaybackButtonLayout) -> some View {
        let playButton = Button {
            store.playAlbum(album, shuffled: false)
        } label: {
            Label("Play", systemImage: "play.fill")
                .mobileButtonLabel()
                .lineLimit(1)
                .fixedSize(horizontal: layout != .stacked, vertical: false)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .mobileProminentButtonTint()
        .mobilePointerHover(.highlight)

        let shuffleButton = Button {
            store.playAlbum(album, shuffled: true)
        } label: {
            Label("Shuffle", systemImage: "shuffle")
                .mobileButtonLabel()
                .lineLimit(1)
                .fixedSize(horizontal: layout != .stacked, vertical: false)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .mobilePointerHover(.highlight)

        let sessionButton = Button {
            showingSessionDialog = true
        } label: {
            Label("Session", systemImage: "record.circle")
                .mobileButtonLabel()
                .lineLimit(1)
                .fixedSize(horizontal: layout != .stacked, vertical: false)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .mobilePointerHover(.highlight)
        .accessibilityHint("Plays the album straight through in album order with side tracking.")

        Group {
            switch layout {
            case .row:
                HStack(spacing: 10) {
                    playButton
                    shuffleButton
                    sessionButton
                }
            case .compact:
                HStack(spacing: 10) {
                    playButton
                    shuffleButton
                    sessionIconButton
                }
            case .stacked:
                VStack(spacing: 10) {
                    playButton
                    shuffleButton
                    sessionButton
                }
            }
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
                        .mobileButtonLabel()
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.accentColor)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if couldNotReadPhysicalEditions {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Couldn’t read the physical copies of this album.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Try Again") {
                        Task { await reloadPhysicalEditions(for: album) }
                    }
                    .buttonStyle(MobileTextButtonStyle())
                }
            } else if physicalEditions.isEmpty {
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
                        onDelete: { physicalEditionToDelete = edition }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                }
            }
        }
    }

    private func reloadPhysicalEditions(for album: GroupedAlbum) async {
        let canonical = album.tracks.first.map { AlbumGrouper.canonicalAlbumKey(for: $0) } ?? album.id
        let keys = canonical == album.id ? [canonical] : [canonical, album.id]
        var seen = Set<UUID>()
        var combined: [PhysicalEdition] = []
        do {
            for key in keys {
                guard !Task.isCancelled else { return }
                let matched = try await store.database.fetchPhysicalEditions(albumKey: key)
                for edition in matched where seen.insert(edition.id).inserted {
                    combined.append(edition)
                }
            }
            // The album may have had another name when the copy was entered. Its songs still lead to it.
            let links = try await store.database.fetchAllPhysicalEditionLinks()
            let songs = Set(album.tracks.map(\.id))
            let linked = Set(links.filter { $0.value.contains { songs.contains($0.trackID) } }.keys)
            if !linked.isSubset(of: seen) {
                for edition in try await store.database.fetchAllPhysicalEditions()
                where linked.contains(edition.id) && seen.insert(edition.id).inserted {
                    combined.append(edition)
                }
            }
        } catch {
            // Not the same as an album without copies.
            if !Task.isCancelled { couldNotReadPhysicalEditions = true }
            return
        }
        if !Task.isCancelled {
            couldNotReadPhysicalEditions = false
            physicalEditions = combined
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
            parts.append(String(localized: "Hi-Res Lossless"))
        } else if album.isLossless {
            parts.append(String(localized: "Lossless"))
        }
        return parts.joined(separator: " · ")
    }

    private func albumTrackRow(track snapshot: Track, album: GroupedAlbum) -> some View {
        let track = store.track(by: snapshot.id) ?? snapshot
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
                    .foregroundStyle(Color.secondary)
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
        .modifier(MobileSongSwipes(
            track: track,
            store: store,
            addToPlaylist: { tracksToAddToPlaylist = $0 },
            editTags: { tracksToEditTags = $0 }
        ))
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

    /// The store keeps no more than this and cuts off the rest without a word.
    private var isTooLong: Bool {
        Self.length(noteText) > LocalAlbumNotesStore.maxNoteLength
            || Self.length(acquiredNote) > LocalAlbumNotesStore.maxAcquiredNoteLength
    }

    private static func length(_ text: String) -> Int {
        text.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    /// "4,213 / 4,000", only when a text is too long to be saved.
    @ViewBuilder
    private func excess(of text: String, limit: Int) -> some View {
        let length = Self.length(text)
        if length > limit {
            Text(verbatim: "\(length.formatted()) / \(limit.formatted())")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.red)
        }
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
            MobileForm {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title.shownName)
                            .font(.headline)
                        Text(album.albumArtist.shownName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Section("Where Acquired") {
                    TextField("Record shop, Bandcamp, gift...", text: $acquiredNote, axis: .vertical)
                        .accessibilityLabel("Where acquired")
                    excess(of: acquiredNote, limit: LocalAlbumNotesStore.maxAcquiredNoteLength)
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
                    excess(of: noteText, limit: LocalAlbumNotesStore.maxNoteLength)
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
                        else { saveNote(note: noteText, acquired: acquiredNote, failureTitle: String(localized: "Couldn't save this note")) }
                    }
                    .fontWeight(.semibold)
                    .disabled(!hasEdits || isTooLong)
                }
            }
            .confirmationDialog("Discard your note changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .confirmationDialog("Delete the note for \"\(album.title.shownName)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Note", role: .destructive) {
                    saveNote(note: "", acquired: "", failureTitle: String(localized: "Couldn't delete this note"))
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
            let previousDate = await notesStore.note(forKey: albumKey)?.updatedAt
            let updated = try await notesStore.save(
                albumKey: albumKey,
                albumTitle: album.title,
                albumArtist: album.albumArtist,
                note: note,
                acquiredNote: acquired,
                updatedAt: (try? await database.editTime(
                    afterDeletionOf: albumKey, entityKind: SidecarMergeEngine.EntityKind.albumNote
                )) ?? Date()
            )
            if updated == nil {
                try? await database.upsertSidecarTombstone(SidecarTombstone(
                    entityKind: SidecarMergeEngine.EntityKind.albumNote,
                    entityID: albumKey,
                    deletedAt: SyncMergeEngine.nextMonotonicTimestamp(after: previousDate),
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
                LabeledContent("Average DR14", value: edition.averageDR.map { shownNumber("%.1f", $0) } ?? String(localized: "Unavailable"))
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
                    Label("Play This Edition", systemImage: "play.fill").mobileButtonLabel().frame(minHeight: 44)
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

private struct AlbumBooklet: Identifiable {
    let id = UUID()
    let title: String
    let assets: [DigitalBookletAsset]
}

private struct AlbumBookletButton: View {
    let album: GroupedAlbum
    let open: (AlbumBooklet) -> Void
    @State private var assets: [DigitalBookletAsset] = []

    var body: some View {
        VStack(spacing: 0) {
            if !assets.isEmpty {
                Button { open(AlbumBooklet(title: album.title.shownName, assets: assets)) } label: {
                    Label("Booklet", systemImage: "book").mobileButtonLabel().frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
            }
        }
        .task(id: album.tracks.map(\.filePath)) {
            assets = []
            let found = await MobileAlbumBooklets.discover(for: album.tracks)
            if !Task.isCancelled { assets = found }
        }
    }
}

/// What the buttons at the top of an album open. The page holds these sheets: the top is built anew when the iPhone is
/// turned, and a booklet that was open closed just when somebody turned the iPhone to read it.
private struct AlbumHeaderSheets: ViewModifier {
    @Binding var booklet: AlbumBooklet?
    @Binding var reverseSleeve: GroupedAlbum?
    let store: MobileLibraryStore

    func body(content: Content) -> some View {
        content
            .sheet(item: $booklet) { opened in
                NavigationStack {
                    MobileAlbumBookletViewer(assets: opened.assets)
                        .navigationTitle(opened.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { booklet = nil }
                            }
                        }
                }
                .mobileSheetTheme()
                .mobilePresentationSizingPage()
            }
            .reverseSleeveSheet($reverseSleeve, store: store)
    }
}

struct MobileAlbumBookletViewer: View {
    let assets: [DigitalBookletAsset]
    let initialPageIndex: Int
    @State private var index: Int
    @State private var isCurrentPageZoomed = false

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
                if assets.count == 1 {
                    BookletPage(
                        asset: assets[0],
                        initialPDFPageIndex: assets[0].isPDF ? initialPageIndex : 0,
                        isZoomed: $isCurrentPageZoomed
                    )
                    .id(assets[0].id)
                } else {
                    TabView(selection: $index) {
                        ForEach(Array(assets.enumerated()), id: \.element.id) { page, asset in
                            if abs(page - index) <= 1 {
                                BookletPage(
                                    asset: asset,
                                    initialPDFPageIndex: (page == 0 && asset.isPDF) ? initialPageIndex : 0,
                                    isZoomed: page == index ? $isCurrentPageZoomed : .constant(false)
                                )
                                .id(asset.id)
                                .tag(page)
                            } else {
                                Color.clear.tag(page)
                            }
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .scrollDisabled(isCurrentPageZoomed)
                    .onChange(of: index) { _, _ in
                        isCurrentPageZoomed = false
                    }
                }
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
    @Binding var isZoomed: Bool
    @State private var document: PDFDocument?
    @State private var page: Int
    @State private var failed = false

    init(asset: DigitalBookletAsset, initialPDFPageIndex: Int = 0, isZoomed: Binding<Bool>) {
        self.asset = asset
        let clamped = max(0, initialPDFPageIndex)
        self.initialPDFPageIndex = clamped
        self._isZoomed = isZoomed
        self._page = State(initialValue: clamped + 1)
    }

    var body: some View {
        VStack {
            if let document {
                ZoomableBookletDocument(
                    document: document,
                    initialPageIndex: initialPDFPageIndex,
                    page: $page,
                    isZoomed: $isZoomed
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
            let worker = Task.detached(priority: .userInitiated) { () -> PDFDocument? in
                guard !Task.isCancelled else { return nil }
                if file.isPDF { return PDFDocument(url: file.url) }
                guard let image = MobileArtworkCache.downscaleImage(at: file.url, maxPixelSize: 2048),
                      !Task.isCancelled,
                      let scan = PDFPage(image: image) else { return nil }
                let result = PDFDocument()
                result.insert(scan, at: 0)
                return result
            }
            let loaded = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            if let loaded, !loaded.isLocked, loaded.pageCount > 0 {
                let targetZeroBased = min(loaded.pageCount - 1, initialPDFPageIndex)
                page = targetZeroBased + 1
                document = loaded
            } else {
                failed = true
            }
        }
        .onDisappear {
            document = nil
            isZoomed = false
        }
    }
}

private final class BookletPDFView: PDFView {
    var onNonZeroLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 0 && bounds.height > 0 {
            onNonZeroLayout?()
        }
    }
}

private struct ZoomableBookletDocument: UIViewRepresentable {
    let document: PDFDocument
    let initialPageIndex: Int
    @Binding var page: Int
    @Binding var isZoomed: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(page: $page, isZoomed: $isZoomed, initialPageIndex: initialPageIndex)
    }

    func makeUIView(context: Context) -> BookletPDFView {
        let view = BookletPDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.document = document
        let coordinator = context.coordinator
        view.onNonZeroLayout = { [weak view, weak coordinator] in
            guard let view, let coordinator else { return }
            coordinator.applyInitialPageIfNeeded(on: view)
        }
        NotificationCenter.default.addObserver(
            coordinator,
            selector: #selector(Coordinator.changed(_:)),
            name: .PDFViewPageChanged,
            object: view
        )
        NotificationCenter.default.addObserver(
            coordinator,
            selector: #selector(Coordinator.scaleChanged(_:)),
            name: .PDFViewScaleChanged,
            object: view
        )
        return view
    }

    func updateUIView(_ view: BookletPDFView, context: Context) {
        let coordinator = context.coordinator
        coordinator.page = $page
        coordinator.isZoomed = $isZoomed
        coordinator.initialPageIndex = initialPageIndex
        if view.document !== document {
            coordinator.appliedDocumentID = nil
            view.document = document
            view.autoScales = true
            coordinator.applyInitialPageIfNeeded(on: view)
        }
    }

    static func dismantleUIView(_ uiView: BookletPDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        uiView.onNonZeroLayout = nil
        uiView.document = nil
    }

    @MainActor
    final class Coordinator: NSObject {
        var page: Binding<Int>
        var isZoomed: Binding<Bool>
        var initialPageIndex: Int
        var appliedDocumentID: ObjectIdentifier?

        init(page: Binding<Int>, isZoomed: Binding<Bool>, initialPageIndex: Int) {
            self.page = page
            self.isZoomed = isZoomed
            self.initialPageIndex = initialPageIndex
        }

        func applyInitialPageIfNeeded(on view: PDFView) {
            guard view.bounds.width > 0, view.bounds.height > 0,
                  let doc = view.document, doc.pageCount > 0 else { return }
            let docID = ObjectIdentifier(doc)
            guard appliedDocumentID != docID else { return }
            appliedDocumentID = docID
            if initialPageIndex > 0 {
                let targetIndex = min(doc.pageCount - 1, initialPageIndex)
                if let targetPage = doc.page(at: targetIndex) {
                    view.go(to: targetPage)
                }
            }
        }

        @objc func changed(_ notification: Notification) {
            guard let view = notification.object as? PDFView,
                  let document = view.document, let current = view.currentPage else { return }
            let index = document.index(for: current)
            guard index != NSNotFound else { return }
            let oneBased = index + 1
            Task { @MainActor [weak self] in
                guard let self, self.page.wrappedValue != oneBased else { return }
                self.page.wrappedValue = oneBased
            }
        }

        @objc func scaleChanged(_ notification: Notification) {
            guard let view = notification.object as? PDFView else { return }
            let fitScale = view.scaleFactorForSizeToFit
            let zoomed = fitScale > 0 && view.scaleFactor > fitScale * 1.05
            Task { @MainActor [weak self] in
                guard let self, self.isZoomed.wrappedValue != zoomed else { return }
                self.isZoomed.wrappedValue = zoomed
            }
        }
    }
}

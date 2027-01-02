import AppKit
import SwiftUI
import SonoKeepCore

// MARK: - ArtistsView

public struct ArtistsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var pageWidth: CGFloat = 0

    private struct ArtistEntry: Identifiable, Hashable, Sendable {
        let name: String
        let trackCount: Int
        let albumCount: Int
        let totalDuration: Double
        let hiResCount: Int
        let artworkHash: String?
        let sampleFilePath: String?
        var id: String { name }
    }

    private struct IndexedArtistEntry: Identifiable, Hashable {
        let index: Int
        let entry: ArtistEntry
        var id: String { entry.id }
    }

    internal struct ArtistDetailPayload: Sendable {
        let topSongs: [Track]
        let collaborators: [String]
        let albums: [AlbumSummary]
        let hasMultipleReleaseTypes: Bool
    }

    private struct IndexKey: Equatable {
        let token: TrackCollectionToken
        let useAlbumArtistsOnly: Bool
    }

    private enum ReleaseFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case albums = "Albums"
        case epsAndSingles = "EPs & Singles"
        case compilations = "Compilations"
        var id: String { rawValue }
    }

    @State private var useAlbumArtistsOnly: Bool = true
    @State private var artistSearch: String = ""
    @State private var selectedArtist: String?
    @State private var selectedAlbumFilterID: String?
    @State private var selectedReleaseFilter: ReleaseFilter = .all
    @State private var activeArtistTopSongs: [Track] = []
    @State private var activeArtistCollaborators: [String] = []
    @State private var activeArtistHasMultipleReleaseTypes: Bool = false
    @State private var artistAnchorsTask: Task<Void, Never>?
    @State private var alphabetState = ArtistAlphabetRailState()
    @State private var visibilityTracker = ArtistScrollVisibilityTracker()

    @State private var hasLoadedOnce: Bool = false
    @State private var allEntries: [ArtistEntry] = []
    @State private var filteredEntries: [ArtistEntry] = []
    @State private var indexedFilteredEntries: [IndexedArtistEntry] = []
    @State private var tracksByArtist: [String: [Track]] = [:]
    @State private var activeEntry: ArtistEntry?
    @State private var activeArtistTracks: [Track] = []
    @State private var activeArtistAlbums: [AlbumSummary] = []
    @State private var activeTableTracks: [Track] = []
    @State private var activeTableTracksRevision: Int = 0
    @State private var indexTask: Task<Void, Never>?
    @State private var lastBuiltIndexKey: IndexKey?
    @State private var inFlightIndexKey: IndexKey?
    @State private var albumsTask: Task<Void, Never>?
    @State private var actionTask: Task<Void, Never>?
    @State private var pendingFallbackArtistLookup: String?
    @State private var pendingOtherwise = ""
    @State private var artistToScrollTo: String?

    public init() {}

    private var indexKey: IndexKey {
        IndexKey(
            token: TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count),
            useAlbumArtistsOnly: useAlbumArtistsOnly
        )
    }

    private nonisolated static func computeArtistAlphabetAnchors(names: [String]) -> [AlphabetIndexAnchor] {
        var seen = Set<String>()
        var result: [AlphabetIndexAnchor] = []
        for (idx, name) in names.enumerated() {
            let letter = LibraryDatabase.alphabetBucket(for: name)
            if seen.insert(letter).inserted {
                result.append(AlphabetIndexAnchor(letter: letter, firstRowIndex: idx))
            }
        }
        return result
    }

    private func rebuildArtistAlphabetAnchors() {
        artistAnchorsTask?.cancel()
        artistAnchorsTask = nil
        visibilityTracker.reset()
        guard appState.studioWorkspace.showAlphabetIndex, !filteredEntries.isEmpty else {
            alphabetState.setAnchors([])
            return
        }
        let names = filteredEntries.map(\.name)
        if names.count <= 400 {
            let result = Self.computeArtistAlphabetAnchors(names: names)
            alphabetState.setAnchors(result)
            return
        }
        artistAnchorsTask = Task.detached(priority: .userInitiated) { [names] in
            let result = Self.computeArtistAlphabetAnchors(names: names)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                alphabetState.setAnchors(result)
            }
        }
    }

    public var body: some View {
        ListAndSongs {
            // Left Master Pane
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Picker("Grouping", selection: $useAlbumArtistsOnly) {
                        Text("Album Artists").tag(true)
                        Text("All Artists").tag(false)
                    }
                    .segmentsOrMenu()
                    .controlSize(.small)

                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.secondaryInk)
                            .accessibilityHidden(true)
                        TextField("Filter artists…", text: $artistSearch)
                            .textFieldStyle(.plain)
                            .font(SKTokens.bodyFont(textSize))
                            .foregroundStyle(palette.ink)
                        if !artistSearch.isEmpty {
                            Button { artistSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear artist filter")
                        }
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth()))
                }
                .padding(8)
                .background(palette.background)

                Divider()

                if filteredEntries.isEmpty && !artistSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(palette.tertiaryInk)
                        Text("No Matching Artists")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                        Button("Clear Filter") {
                            artistSearch = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.surface)
                } else {
                    ScrollViewReader { artistProxy in
                        HStack(spacing: 0) {
                            List(indexedFilteredEntries, selection: Binding(
                                get: { activeEntry?.name },
                                set: { newVal in
                                    selectedArtist = newVal
                                    selectedAlbumFilterID = nil
                                    refreshSelection()
                                }
                            )) { item in
                                let rowIdx = item.index
                                let entry = item.entry
                                let isSelected = activeEntry?.name == entry.name
                                let useCustomSelection = !(palette.resolved == nil && palette.preset == .studio && palette.accentColor == .system)
                                HStack(spacing: 8) {
                                    CachedArtworkView(
                                        hash: entry.artworkHash,
                                        fallbackPath: entry.sampleFilePath,
                                        size: 26,
                                        cornerRadius: 13
                                    )

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(ActiveFilterRules.shownValue(entry.name))
                                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                                            .foregroundStyle(palette.ink)
                                            .lineLimit(1)
                                        Text("\(countText(entry.albumCount, "album")) · \(countText(entry.trackCount, "track"))")
                                            .font(SKTokens.captionFont(textSize).monospacedDigit())
                                            .foregroundStyle(palette.secondaryInk)
                                    }
                                    Spacer(minLength: 2)
                                }
                                .padding(.vertical, 2)
                                .listRowBackground(
                                    isSelected && useCustomSelection
                                        ? RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).fill(palette.selectionBackground)
                                        : nil
                                )
                                .contextMenu {
                                    Button("Play Artist") {
                                        let tracks = tracksByArtist[entry.name] ?? []
                                        Task { await appState.playTracks(tracks) }
                                    }
                                    Button("Play Next") {
                                        appState.playNext(tracksByArtist[entry.name] ?? [])
                                    }
                                    Button("Add to Queue") {
                                        appState.appendToQueue(tracksByArtist[entry.name] ?? [])
                                    }
                                }
                                .id(entry.name)
                                .tag(entry.name)
                                .onAppear {
                                    visibilityTracker.noteAppear(
                                        index: rowIdx,
                                        namesCount: filteredEntries.count,
                                        nameAt: { filteredEntries[$0].name },
                                        alphabetState: alphabetState
                                    )
                                }
                                .onDisappear {
                                    visibilityTracker.noteDisappear(
                                        index: rowIdx,
                                        namesCount: filteredEntries.count,
                                        nameAt: { filteredEntries[$0].name },
                                        alphabetState: alphabetState
                                    )
                                }
                            }
                            .listStyle(.inset)
                            .scrollContentBackground(.hidden)
                            .background(palette.surface)

                            ArtistAlphabetRailHost(state: alphabetState) { anchor in
                                guard filteredEntries.indices.contains(anchor.firstRowIndex) else { return }
                                artistProxy.scrollTo(filteredEntries[anchor.firstRowIndex].name, anchor: .top)
                            }
                        }
                        .task(id: artistToScrollTo) {
                            guard let name = artistToScrollTo else { return }
                            // The list needs a moment to have the row.
                            try? await Task.sleep(for: .milliseconds(60))
                            guard !Task.isCancelled else { return }
                            artistProxy.scrollTo(name, anchor: .center)
                            artistToScrollTo = nil
                        }
                    }
                }
            }
            .modifier(ListPaneWidth(page: pageWidth, ideal: 248, most: 330))
        } songs: {
            // Right Detail Pane
            if let entry = activeEntry {
                VStack(spacing: 0) {
                    artistDetailHeader(entry: entry, tracks: activeArtistTracks)

                    if !activeArtistTopSongs.isEmpty && selectedAlbumFilterID == nil {
                        Divider()
                        artistTopSongsStrip
                    }

                    if !activeArtistCollaborators.isEmpty && selectedAlbumFilterID == nil {
                        Divider()
                        artistCollaboratorsStrip
                    }

                    if !activeArtistAlbums.isEmpty {
                        Divider()
                        discographySection
                    }

                    Divider()
                    TrackTableView(tracks: activeTableTracks, customTracksRevision: activeTableTracksRevision)
                }
                // With a width of its own, the headers cannot push the page out of a small window. With the right panel open,
                // the system asks for about 200 points more than the panes need, so list and songs together may ask for 350.
                .frame(minWidth: 180, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if !hasLoadedOnce || appState.isHydratingLargeLibrary {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Loading artists…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .shownAfterAMoment()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            } else if appState.searchHidesAllSongs {
                NothingFoundView().background(palette.background)
            } else if !artistSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(palette.tertiaryInk)
                    Text("No Matching Artists")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Button("Clear Filter") {
                        artistSearch = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "music.mic")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(palette.tertiaryInk)
                    Text("No Artists")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .onAppear {
            if let pending = appState.pendingArtistName {
                selectedArtist = pending
                pendingFallbackArtistLookup = pending
                pendingOtherwise = appState.pendingArtistOtherwise
                selectedAlbumFilterID = nil
                appState.pendingArtistName = nil
            }
            rebuildArtistIndex()
        }
        .onChange(of: appState.pendingArtistName) { _, newArtist in
            if let newArtist {
                selectedArtist = newArtist
                pendingFallbackArtistLookup = newArtist
                pendingOtherwise = appState.pendingArtistOtherwise
                selectedAlbumFilterID = nil
                appState.pendingArtistName = nil
                refreshSelection()
            }
        }
        .onChange(of: indexKey) { _, _ in
            rebuildArtistIndex()
        }
        .onChange(of: appState.isListReady) { _, _ in
            rebuildArtistIndex()
        }
        .onChange(of: artistSearch) { _, _ in
            applyArtistSearch()
        }
        .onChange(of: appState.studioWorkspace.showAlphabetIndex) { _, _ in
            rebuildArtistAlphabetAnchors()
        }
        .onChange(of: selectedAlbumFilterID) { _, _ in
            refreshActiveTableTracks()
        }
        .onChange(of: selectedReleaseFilter) { _, _ in
            refreshActiveTableTracks()
        }
        .onDisappear {
            LongLists.letGo(tracksByArtist)
            if activeArtistAlbums.count > 200 { LongLists.letGo(activeArtistAlbums) }
            indexTask?.cancel()
            indexTask = nil
            inFlightIndexKey = nil
            albumsTask?.cancel()
            albumsTask = nil
            artistAnchorsTask?.cancel()
            artistAnchorsTask = nil
            actionTask?.cancel()
            actionTask = nil
        }
    }

    private func playMiniStripAlbum(_ album: AlbumSummary) {
        actionTask?.cancel()
        actionTask = Task {
            let cached = album.trackIDs.compactMap { appState.tracksByID[$0] }
            let tracks = cached.isEmpty
                ? await appState.songsUnlessStopped { await appState.resolveFullTracks(ids: album.trackIDs) } : cached
            guard !Task.isCancelled, !tracks.isEmpty else { return }
            await appState.playTracks(tracks)
        }
    }

    private func queueMiniStripAlbum(_ album: AlbumSummary, playNext: Bool) {
        actionTask?.cancel()
        actionTask = Task {
            let cached = album.trackIDs.compactMap { appState.tracksByID[$0] }
            let tracks = cached.isEmpty ? await appState.resolveFullTracks(ids: album.trackIDs) : cached
            guard !Task.isCancelled, !tracks.isEmpty else { return }
            if playNext {
                appState.playNext(tracks)
            } else {
                appState.appendToQueue(tracks)
            }
        }
    }

    private func artistDetailHeader(entry: ArtistEntry, tracks: [Track]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                artistIdentityHeader(entry: entry)
                Spacer(minLength: 8)
                artistActionButtons(entry: entry, tracks: tracks)
            }
            VStack(alignment: .leading, spacing: 8) {
                artistIdentityHeader(entry: entry)
                artistActionButtons(entry: entry, tracks: tracks)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                artistIdentityHeader(entry: entry)
                artistActionButtons(entry: entry, tracks: tracks).labelStyle(.iconOnly)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.background)
        .measuredOnce()
    }

    private func artistIdentityHeader(entry: ArtistEntry) -> some View {
        HStack(spacing: 12) {
            CachedArtworkView(
                hash: entry.artworkHash,
                fallbackPath: entry.sampleFilePath,
                size: 46,
                cornerRadius: 23
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(ActiveFilterRules.shownValue(entry.name))
                    .font(.system(size: max(14, textSize.bodyFontSize + 2), weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(countText(entry.albumCount, "Album")).monospacedDigit()
                    Text("·")
                    Text(countText(entry.trackCount, "Track")).monospacedDigit()
                    Text("·")
                    Text(SonoKeepFormatters.longDuration(entry.totalDuration)).monospacedDigit()
                    if entry.hiResCount > 0 {
                        Text("·")
                        Text("\(entry.hiResCount) Hi-Res").monospacedDigit()
                    }
                }
                .font(SKTokens.captionFont(textSize))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
            }
        }
    }

    private func artistActionButtons(entry: ArtistEntry, tracks: [Track]) -> some View {
        HStack(spacing: 6) {
            Button {
                actionTask?.cancel()
                actionTask = Task { await appState.playTracks(tracks) }
            } label: {
                Label("Play All", systemImage: "play.fill")
            }
            .help("Play All")
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)

            Button {
                actionTask?.cancel()
                actionTask = Task { await appState.playTracks(tracks.shuffled()) }
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            .help("Shuffle")
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                if let seed = tracks.first {
                    appState.startRadio(from: seed)
                } else {
                    actionTask?.cancel()
                    actionTask = Task { await appState.startAutoDJ(seed: .artist(entry.name)) }
                }
            } label: {
                Label("Radio", systemImage: "dot.radiowaves.left.and.right")
            }
            .help("Radio")
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                appState.appendToQueue(tracks)
            } label: {
                Label("Queue", systemImage: "text.badge.plus")
            }
            .help("Add to Queue")
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var filteredArtistAlbums: [AlbumSummary] {
        guard selectedReleaseFilter != .all else { return activeArtistAlbums }
        let tracksByIDLocal = Dictionary(activeArtistTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return activeArtistAlbums.filter { album in
            let releaseTypes = album.trackIDs.compactMap { tracksByIDLocal[$0]?.albumReleaseType }
            let primary = releaseTypes.first ?? .album
            switch selectedReleaseFilter {
            case .all:
                return true
            case .albums:
                return primary == .album
            case .epsAndSingles:
                return primary == .ep || primary == .single
            case .compilations:
                return primary == .compilation
            }
        }
    }

    private var artistTopSongsStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("TOP SONGS")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.tertiaryInk)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(activeArtistTopSongs.enumerated()), id: \.element.id) { idx, track in
                        Button {
                            Task { await appState.playTrack(track, inContext: activeArtistTopSongs) }
                        } label: {
                            HStack(spacing: 8) {
                                Text("\(idx + 1)")
                                    .font(SKTokens.monoCaption(textSize, weight: .semibold))
                                    .foregroundStyle(palette.accent)
                                    .frame(width: 14)
                                CachedArtworkView(
                                    hash: track.artworkHash,
                                    fallbackPath: track.filePath,
                                    size: 28,
                                    cornerRadius: 4
                                )
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(track.displayTitle)
                                        .font(SKTokens.captionFont(textSize, weight: .semibold))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text(track.playCount > 0 ? "\(countText(track.playCount, "play")) · \(track.album)" : track.album)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .frame(width: 210, alignment: .leading)
                            .background(palette.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play top song \(idx + 1): \(track.displayTitle)")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.background)
    }

    private var artistCollaboratorsStrip: some View {
        HStack(spacing: 8) {
            Text("CREDITS & COLLABORATORS")
                .font(SKTokens.monoCaption(textSize, weight: .semibold))
                .foregroundStyle(palette.tertiaryInk)
                .fixedSize()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(activeArtistCollaborators, id: \.self) { person in
                        Button {
                            jumpToCollaborator(person)
                        } label: {
                            Text(person)
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .foregroundStyle(palette.ink)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(palette.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Jump to collaborator \(person)")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.background)
    }

    private func artistExistsInAllArtistsMode(_ name: String) -> Bool {
        appState.displayedTracks.contains { t in
            t.artists.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame }
                || t.albumArtists.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame }
        }
    }

    private func jumpToCollaborator(_ person: String) {
        if let match = allEntries.first(where: { $0.name.caseInsensitiveCompare(person) == .orderedSame }) {
            selectedArtist = match.name
            selectedAlbumFilterID = nil
            pendingFallbackArtistLookup = nil
            bringIntoView(match)
            refreshSelection()
            return
        }
        if useAlbumArtistsOnly && artistExistsInAllArtistsMode(person) {
            selectedArtist = person
            pendingFallbackArtistLookup = person
            pendingOtherwise = ""
            selectedAlbumFilterID = nil
            useAlbumArtistsOnly = false
            return
        }
        appState.showToast(String(localized: "No Artist Page for “\(person)”"), detail: String(localized: "Only listed in composer, conductor, or performer credits."))
    }

    private var discographySection: some View {
        let albums = filteredArtistAlbums
        let hasMultipleReleaseTypes = activeArtistHasMultipleReleaseTypes
        return VStack(alignment: .leading, spacing: 0) {
            if hasMultipleReleaseTypes {
                HStack(spacing: 6) {
                    Text("DISCOGRAPHY")
                        .font(SKTokens.monoCaption(textSize, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                    ForEach(ReleaseFilter.allCases) { mode in
                        let isOn = selectedReleaseFilter == mode
                        Button {
                            selectedReleaseFilter = mode
                            selectedAlbumFilterID = nil
                        } label: {
                            Text(LocalizedStringKey(mode.rawValue))
                                .font(SKTokens.captionFont(textSize, weight: isOn ? .semibold : .regular))
                                .foregroundStyle(isOn ? palette.accentText : palette.secondaryInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(isOn ? palette.accentSoftFill : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .background(palette.background)
            }

            if albums.isEmpty && selectedReleaseFilter != .all {
                HStack(spacing: 8) {
                    Text("No \(NSLocalizedString(selectedReleaseFilter.rawValue, comment: "")) for this artist.")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                    Button("Show All") {
                        selectedReleaseFilter = .all
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(palette.background)
            } else {
                MiniAlbumStripView(
                    albums: albums,
                    selectedAlbumID: $selectedAlbumFilterID,
                    onPlayAlbum: { album in
                        playMiniStripAlbum(album)
                    },
                    onPlayNextAlbum: { album in
                        queueMiniStripAlbum(album, playNext: true)
                    },
                    onQueueAlbum: { album in
                        queueMiniStripAlbum(album, playNext: false)
                    }
                )
            }
        }
    }

    // MARK: - Cached Single-Pass Grouping

    private func rebuildArtistIndex() {
        // Until the list belongs to this page, it can still be that of a playlist, or empty.
        guard appState.isListReady else { return }

        let key = indexKey
        if hasLoadedOnce, lastBuiltIndexKey == key { return }
        if indexTask != nil, inFlightIndexKey == key { return }

        indexTask?.cancel()
        indexTask = nil

        let tracks = appState.displayedTracks
        let albumArtistsOnly = useAlbumArtistsOnly

        // Only the first build may hold up the window. Later ones follow every rating, play and skip.
        if tracks.count <= 4_000, !hasLoadedOnce {
            let (entries, map) = Self.buildArtistIndex(tracks: tracks, useAlbumArtistsOnly: albumArtistsOnly)
            self.allEntries = entries
            self.tracksByArtist = map
            self.hasLoadedOnce = true
            self.lastBuiltIndexKey = key
            self.inFlightIndexKey = nil
            applyArtistSearch()
            return
        }

        inFlightIndexKey = key
        indexTask = Task.detached(priority: .userInitiated) {
            let (entries, map) = Self.buildArtistIndex(tracks: tracks, useAlbumArtistsOnly: albumArtistsOnly)
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self.allEntries = entries
                LongLists.letGo(self.tracksByArtist)
                self.tracksByArtist = map
                self.hasLoadedOnce = true
                self.lastBuiltIndexKey = key
                self.inFlightIndexKey = nil
                self.indexTask = nil
                self.applyArtistSearch()
            }
        }
    }

    private nonisolated static func buildArtistIndex(
        tracks: [Track],
        useAlbumArtistsOnly: Bool
    ) -> ([ArtistEntry], [String: [Track]]) {
        var bucket: [String: [Track]] = [:]
        var canonicalName: [String: String] = [:]

        for track in tracks {
            let rawNames: [String]
            if useAlbumArtistsOnly {
                let aa = track.albumArtists.isEmpty ? track.artists : track.albumArtists
                rawNames = aa.isEmpty ? ["(Unknown Artist)"] : aa
            } else {
                var seen = Set<String>()
                var combined: [String] = []
                for n in track.artists {
                    if seen.insert(n.lowercased()).inserted { combined.append(n) }
                }
                for n in track.albumArtists {
                    if seen.insert(n.lowercased()).inserted { combined.append(n) }
                }
                rawNames = combined.isEmpty ? ["(Unknown Artist)"] : combined
            }

            var seenForTrack = Set<String>()
            for raw in rawNames {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let display = clean.isEmpty ? "(Unknown Artist)" : clean
                let key = display.lowercased()
                guard seenForTrack.insert(key).inserted else { continue }
                if canonicalName[key] == nil {
                    canonicalName[key] = display
                }
                let groupKey = canonicalName[key]!
                bucket[groupKey, default: []].append(track)
            }
        }

        var entries: [ArtistEntry] = []
        entries.reserveCapacity(bucket.count)
        for (name, artistTracks) in bucket {
            var duration: Double = 0
            var hiRes = 0
            var artHash: String?
            var samplePath: String?
            for t in artistTracks {
                duration += t.effectiveDurationSeconds
                if t.computedIsHiRes { hiRes += 1 }
                if artHash == nil, let h = t.artworkHash, !h.isEmpty {
                    artHash = h
                    samplePath = t.filePath
                } else if samplePath == nil {
                    samplePath = t.filePath
                }
            }
            entries.append(ArtistEntry(
                name: name,
                trackCount: artistTracks.count,
                albumCount: LibraryDatabase.albumCount(in: artistTracks),
                totalDuration: duration,
                hiResCount: hiRes,
                artworkHash: artHash,
                sampleFilePath: samplePath
            ))
        }

        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (entries, bucket)
    }

    private func applyArtistSearch() {
        let needle = artistSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty {
            filteredEntries = allEntries
        } else {
            filteredEntries = allEntries.filter {
                $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        indexedFilteredEntries = filteredEntries.enumerated().map { IndexedArtistEntry(index: $0.offset, entry: $0.element) }
        rebuildArtistAlphabetAnchors()
        refreshSelection()
    }

    /// The names to look for when a song or an album goes to its artist. "A; B" are two artists here, and an album without
    /// a name for its artist is filed under a word of ours.
    nonisolated static func artistNames(for asked: String, otherwise: String) -> [String] {
        var names: [String] = []
        for name in [asked, otherwise] where !name.isEmpty {
            names.append(name == "Unknown Artist" ? "(Unknown Artist)" : name)
            if name.contains(";") {
                names += name.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
        }
        return names
    }

    /// The first of `candidates` that is in the list. "A" also finds "A feat. B", when there is no "A".
    nonisolated static func entryName(for candidates: [String], among entries: [String]) -> String? {
        for name in candidates {
            if let entry = entries.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return entry }
        }
        for name in candidates {
            if let entry = entries.first(where: { AlbumGrouper.withoutGuests($0).caseInsensitiveCompare(name) == .orderedSame }) { return entry }
        }
        return nil
    }

    /// For an artist that was asked for by name, not clicked in the list: it can be hidden by the filter or far down.
    private func bringIntoView(_ entry: ArtistEntry) {
        if !filteredEntries.contains(where: { $0.name == entry.name }) {
            artistSearch = ""
            filteredEntries = allEntries
            indexedFilteredEntries = filteredEntries.enumerated().map { IndexedArtistEntry(index: $0.offset, entry: $0.element) }
            rebuildArtistAlphabetAnchors()
        }
        artistToScrollTo = entry.name
    }

    internal nonisolated static func computeArtistDetail(tracks: [Track], artistName: String) -> ArtistDetailPayload {
        // Stable O(N) top-5 selection matching `tracks.sorted { (playCount, rating, loved) > ... }.prefix(5)`.
        var top: [(score: (Int, Int, Int), track: Track)] = []
        top.reserveCapacity(6)

        let normalizedSelf = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var collabCounts: [String: Int] = [:]
        var collabDisplay: [String: String] = [:]
        var firstReleaseType: AlbumReleaseType?
        var hasMultipleReleaseTypes = false

        func notePeople(_ list: [String]) {
            for raw in list {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = clean.lowercased()
                guard !clean.isEmpty, key != normalizedSelf else { continue }
                if collabDisplay[key] == nil { collabDisplay[key] = clean }
                collabCounts[key, default: 0] += 1
            }
        }

        for t in tracks {
            let score = (t.playCount, t.rating, t.isLoved ? 1 : 0)
            if top.count < 5 || score > top[4].score {
                var insertAt = top.count
                while insertAt > 0 && score > top[insertAt - 1].score {
                    insertAt -= 1
                }
                top.insert((score, t), at: insertAt)
                if top.count > 5 {
                    top.removeLast()
                }
            }

            notePeople(t.artists)
            notePeople(t.performers)
            notePeople(t.composers)
            notePeople(t.conductors)

            if !hasMultipleReleaseTypes {
                let rt = t.albumReleaseType
                if let first = firstReleaseType {
                    if rt != first { hasMultipleReleaseTypes = true }
                } else {
                    firstReleaseType = rt
                }
            }
        }

        let collaborators = collabCounts
            // By name when they are equal, or they would change places with every rating and play.
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(12)
            .compactMap { collabDisplay[$0.key] }

        let albums = LibraryDatabase.buildAlbums(from: tracks)
        return ArtistDetailPayload(
            topSongs: top.map(\.track),
            collaborators: collaborators,
            albums: albums,
            hasMultipleReleaseTypes: hasMultipleReleaseTypes
        )
    }

    private func refreshSelection() {
        albumsTask?.cancel()
        albumsTask = nil

        if let pending = pendingFallbackArtistLookup {
            let candidates = Self.artistNames(for: pending, otherwise: pendingOtherwise)
            if let name = Self.entryName(for: candidates, among: allEntries.map(\.name)),
               let match = allEntries.first(where: { $0.name == name }) {
                selectedArtist = match.name
                pendingFallbackArtistLookup = nil
                bringIntoView(match)
            } else if useAlbumArtistsOnly, !allEntries.isEmpty, let name = candidates.first(where: { artistExistsInAllArtistsMode($0) }) {
                pendingFallbackArtistLookup = name
                useAlbumArtistsOnly = false
                return
            } else if !allEntries.isEmpty {
                pendingFallbackArtistLookup = nil
            }
        }

        let resolved: ArtistEntry?
        if let sel = selectedArtist, let match = listed(sel, in: filteredEntries, by: \.name) {
            resolved = match
        } else {
            resolved = filteredEntries.first
        }
        let previousArtistName = activeEntry?.name
        activeEntry = resolved
        if resolved?.name != previousArtistName {
            selectedReleaseFilter = .all
        }
        if let resolved {
            let tracks = tracksByArtist[resolved.name] ?? []
            activeArtistTracks = tracks

            if tracks.count <= 200 {
                let detail = Self.computeArtistDetail(tracks: tracks, artistName: resolved.name)
                activeArtistTopSongs = detail.topSongs
                activeArtistCollaborators = detail.collaborators
                activeArtistHasMultipleReleaseTypes = detail.hasMultipleReleaseTypes
                let oldAlbums = activeArtistAlbums
                activeArtistAlbums = detail.albums
                if oldAlbums.count > 200 { LongLists.letGo(oldAlbums) }
                leaveAlbumThatIsGone()
                refreshActiveTableTracks()
            } else {
                if resolved.name != previousArtistName {
                    if activeArtistAlbums.count > 200 { LongLists.letGo(activeArtistAlbums) }
                    activeArtistAlbums = []
                    activeArtistTopSongs = []
                    activeArtistCollaborators = []
                    activeArtistHasMultipleReleaseTypes = false
                }
                refreshActiveTableTracks()
                let resolvedName = resolved.name
                albumsTask = Task.detached(priority: .userInitiated) {
                    let detail = Self.computeArtistDetail(tracks: tracks, artistName: resolvedName)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard self.activeEntry?.name == resolvedName else { return }
                        let oldAlbums = self.activeArtistAlbums
                        self.activeArtistTopSongs = detail.topSongs
                        self.activeArtistCollaborators = detail.collaborators
                        self.activeArtistHasMultipleReleaseTypes = detail.hasMultipleReleaseTypes
                        self.activeArtistAlbums = detail.albums
                        if oldAlbums.count > 200 { LongLists.letGo(oldAlbums) }
                        let hadFilter = self.selectedAlbumFilterID != nil || self.selectedReleaseFilter != .all
                        self.leaveAlbumThatIsGone()
                        if hadFilter {
                            self.refreshActiveTableTracks()
                        }
                    }
                }
            }
        } else {
            if activeArtistAlbums.count > 200 { LongLists.letGo(activeArtistAlbums) }
            activeArtistTracks = []
            activeArtistAlbums = []
            activeArtistTopSongs = []
            activeArtistCollaborators = []
            activeArtistHasMultipleReleaseTypes = false
            leaveAlbumThatIsGone()
            refreshActiveTableTracks()
        }
    }

    /// Another artist is shown, or the album got another name: "All Albums" is the choice again, and not no album at all.
    private func leaveAlbumThatIsGone() {
        guard let id = selectedAlbumFilterID, !activeArtistAlbums.contains(where: { $0.id == id }) else { return }
        selectedAlbumFilterID = nil
    }

    private func refreshActiveTableTracks() {
        if let albID = selectedAlbumFilterID,
           let alb = activeArtistAlbums.first(where: { $0.id == albID }) {
            let idSet = Set(alb.trackIDs)
            activeTableTracks = activeArtistTracks.filter { idSet.contains($0.id) }
        } else if selectedReleaseFilter != .all {
            let allowedIDs = Set(filteredArtistAlbums.flatMap(\.trackIDs))
            activeTableTracks = activeArtistTracks.filter { allowedIDs.contains($0.id) }
        } else {
            activeTableTracks = activeArtistTracks
        }
        activeTableTracksRevision &+= 1
    }
}

@MainActor
private final class ArtistAlphabetRailState: ObservableObject {
    @Published var anchors: [AlphabetIndexAnchor] = []
    @Published var activeLetter: String?

    func setAnchors(_ newAnchors: [AlphabetIndexAnchor]) {
        anchors = newAnchors
        if newAnchors.isEmpty {
            activeLetter = nil
        } else if let cur = activeLetter, !newAnchors.contains(where: { $0.letter == cur }) {
            activeLetter = newAnchors.first?.letter
        } else if activeLetter == nil {
            activeLetter = newAnchors.first?.letter
        }
    }

    func updateActiveLetter(_ letter: String) {
        if activeLetter != letter {
            activeLetter = letter
        }
    }
}

private struct ArtistAlphabetRailHost: View {
    @ObservedObject var state: ArtistAlphabetRailState
    let onSelect: (AlphabetIndexAnchor) -> Void

    var body: some View {
        if !state.anchors.isEmpty {
            AlphabetIndexRail(
                anchors: state.anchors,
                activeLetter: state.activeLetter
            ) { anchor in
                state.updateActiveLetter(anchor.letter)
                onSelect(anchor)
            }
        }
    }
}

@MainActor
private final class ArtistScrollVisibilityTracker {
    private var visibleIndices: Set<Int> = []

    func reset() {
        visibleIndices.removeAll(keepingCapacity: true)
    }

    func noteAppear(index: Int, namesCount: Int, nameAt: (Int) -> String, alphabetState: ArtistAlphabetRailState) {
        visibleIndices.insert(index)
        updateLetter(namesCount: namesCount, nameAt: nameAt, alphabetState: alphabetState)
    }

    func noteDisappear(index: Int, namesCount: Int, nameAt: (Int) -> String, alphabetState: ArtistAlphabetRailState) {
        visibleIndices.remove(index)
        updateLetter(namesCount: namesCount, nameAt: nameAt, alphabetState: alphabetState)
    }

    private func updateLetter(namesCount: Int, nameAt: (Int) -> String, alphabetState: ArtistAlphabetRailState) {
        guard !alphabetState.anchors.isEmpty,
              let minIdx = visibleIndices.min(),
              minIdx >= 0, minIdx < namesCount else { return }
        let letter = LibraryDatabase.alphabetBucket(for: nameAt(minIdx))
        alphabetState.updateActiveLetter(letter)
    }
}

// MARK: - GenresView

public struct GenresView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    @State private var pageWidth: CGFloat = 0

    private struct GenreEntry: Identifiable, Hashable, Sendable {
        let name: String
        let trackCount: Int
        let albumCount: Int
        let artistCount: Int
        let totalDuration: Double
        var id: String { name }
    }

    @State private var genreSearch: String = ""
    @State private var selectedGenre: String?
    @State private var selectedAlbumFilterID: String?

    @State private var hasLoadedOnce: Bool = false
    @State private var allEntries: [GenreEntry] = []
    @State private var filteredEntries: [GenreEntry] = []
    @State private var tracksByGenre: [String: [Track]] = [:]
    @State private var activeEntry: GenreEntry?
    @State private var activeGenreTracks: [Track] = []
    @State private var activeGenreAlbums: [AlbumSummary] = []
    @State private var activeTableTracks: [Track] = []
    @State private var activeTableTracksRevision: Int = 0
    @State private var indexTask: Task<Void, Never>?
    @State private var lastBuiltToken: TrackCollectionToken?
    @State private var inFlightToken: TrackCollectionToken?
    @State private var albumsTask: Task<Void, Never>?
    @State private var actionTask: Task<Void, Never>?

    public init() {}

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    public var body: some View {
        ListAndSongs {
            // Left Master Pane
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.secondaryInk)
                        .accessibilityHidden(true)
                    TextField("Filter genres…", text: $genreSearch)
                        .textFieldStyle(.plain)
                        .font(SKTokens.bodyFont(textSize))
                        .foregroundStyle(palette.ink)
                    if !genreSearch.isEmpty {
                        Button { genreSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear genre filter")
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth()))
                .padding(8)
                .background(palette.background)

                Divider()

                if filteredEntries.isEmpty && !genreSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 22, weight: .light))
                            .foregroundStyle(palette.tertiaryInk)
                        Text("No Matching Genres")
                            .font(SKTokens.bodyFont(textSize, weight: .medium))
                            .foregroundStyle(palette.ink)
                        Button("Clear Filter") {
                            genreSearch = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.surface)
                } else {
                    List(filteredEntries, selection: Binding(
                        get: { activeEntry?.name },
                        set: { newVal in
                            selectedGenre = newVal
                            selectedAlbumFilterID = nil
                            refreshSelection()
                        }
                    )) { entry in
                        let isSelected = activeEntry?.name == entry.name
                        let useCustomSelection = !(palette.resolved == nil && palette.preset == .studio && palette.accentColor == .system)
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ActiveFilterRules.shownValue(entry.name))
                                    .font(SKTokens.bodyFont(textSize, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Text("\(countText(entry.albumCount, "album")) · \(countText(entry.artistCount, "artist"))")
                                    .font(SKTokens.captionFont(textSize).monospacedDigit())
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            Spacer(minLength: 4)
                            Text("\(entry.trackCount)")
                                .font(SKTokens.captionFont(textSize).monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                        }
                        .padding(.vertical, 2)
                        .listRowBackground(
                            isSelected && useCustomSelection
                                ? RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous).fill(palette.selectionBackground)
                                : nil
                        )
                        .contextMenu {
                            Button("Play Genre") {
                                let tracks = tracksByGenre[entry.name] ?? []
                                Task { await appState.playTracks(tracks) }
                            }
                            Button("Play Next") {
                                appState.playNext(tracksByGenre[entry.name] ?? [])
                            }
                            Button("Add to Queue") {
                                appState.appendToQueue(tracksByGenre[entry.name] ?? [])
                            }
                        }
                        .tag(entry.name)
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .background(palette.surface)
                }
            }
            .modifier(ListPaneWidth(page: pageWidth, ideal: 244, most: 320))
        } songs: {
            // Right Detail Pane
            if let entry = activeEntry {
                VStack(spacing: 0) {
                    genreDetailHeader(entry: entry, tracks: activeGenreTracks)

                    if !activeGenreAlbums.isEmpty {
                        Divider()
                        MiniAlbumStripView(
                            albums: activeGenreAlbums,
                            selectedAlbumID: $selectedAlbumFilterID,
                            onPlayAlbum: { album in
                                playMiniStripAlbum(album)
                            },
                            onPlayNextAlbum: { album in
                                queueMiniStripAlbum(album, playNext: true)
                            },
                            onQueueAlbum: { album in
                                queueMiniStripAlbum(album, playNext: false)
                            }
                        )
                    }

                    Divider()
                    TrackTableView(tracks: activeTableTracks, customTracksRevision: activeTableTracksRevision)
                }
                // With a width of its own, the headers cannot push the page out of a small window. With the right panel open,
                // the system asks for about 200 points more than the panes need, so list and songs together may ask for 350.
                .frame(minWidth: 180, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if !hasLoadedOnce || appState.isHydratingLargeLibrary {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Loading genres…")
                        .font(SKTokens.captionFont(textSize))
                        .foregroundStyle(palette.secondaryInk)
                }
                .shownAfterAMoment()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            } else if appState.searchHidesAllSongs {
                NothingFoundView().background(palette.background)
            } else if !genreSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(palette.tertiaryInk)
                    Text("No Matching Genres")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Button("Clear Filter") {
                        genreSearch = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "guitars")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(palette.tertiaryInk)
                    Text("No Genres")
                        .font(SKTokens.bodyFont(textSize, weight: .semibold))
                        .foregroundStyle(palette.ink)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .onAppear {
            rebuildGenreIndex()
        }
        .onChange(of: tracksToken) { _, _ in
            rebuildGenreIndex()
        }
        .onChange(of: appState.isListReady) { _, _ in
            rebuildGenreIndex()
        }
        .onChange(of: genreSearch) { _, _ in
            applyGenreSearch()
        }
        .onChange(of: selectedAlbumFilterID) { _, _ in
            refreshActiveTableTracks()
        }
        .onDisappear {
            LongLists.letGo(tracksByGenre)
            if activeGenreAlbums.count > 200 { LongLists.letGo(activeGenreAlbums) }
            indexTask?.cancel()
            indexTask = nil
            inFlightToken = nil
            albumsTask?.cancel()
            albumsTask = nil
            actionTask?.cancel()
            actionTask = nil
        }
    }

    private func playMiniStripAlbum(_ album: AlbumSummary) {
        actionTask?.cancel()
        actionTask = Task {
            let cached = album.trackIDs.compactMap { appState.tracksByID[$0] }
            let tracks = cached.isEmpty
                ? await appState.songsUnlessStopped { await appState.resolveFullTracks(ids: album.trackIDs) } : cached
            guard !Task.isCancelled, !tracks.isEmpty else { return }
            await appState.playTracks(tracks)
        }
    }

    private func queueMiniStripAlbum(_ album: AlbumSummary, playNext: Bool) {
        actionTask?.cancel()
        actionTask = Task {
            let cached = album.trackIDs.compactMap { appState.tracksByID[$0] }
            let tracks = cached.isEmpty ? await appState.resolveFullTracks(ids: album.trackIDs) : cached
            guard !Task.isCancelled, !tracks.isEmpty else { return }
            if playNext {
                appState.playNext(tracks)
            } else {
                appState.appendToQueue(tracks)
            }
        }
    }

    private func genreDetailHeader(entry: GenreEntry, tracks: [Track]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                genreIdentityHeader(entry: entry)
                Spacer(minLength: 8)
                genreActionButtons(tracks: tracks)
            }
            VStack(alignment: .leading, spacing: 8) {
                genreIdentityHeader(entry: entry)
                genreActionButtons(tracks: tracks)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                genreIdentityHeader(entry: entry)
                genreActionButtons(tracks: tracks).labelStyle(.iconOnly)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.background)
        .measuredOnce()
    }

    private func genreIdentityHeader(entry: GenreEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ActiveFilterRules.shownValue(entry.name))
                .font(.system(size: max(14, textSize.bodyFontSize + 2), weight: .semibold))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(countText(entry.trackCount, "Track")).monospacedDigit()
                Text("·")
                Text(countText(entry.albumCount, "Album")).monospacedDigit()
                Text("·")
                Text(countText(entry.artistCount, "Artist")).monospacedDigit()
                Text("·")
                Text(SonoKeepFormatters.longDuration(entry.totalDuration)).monospacedDigit()
            }
            .font(SKTokens.captionFont(textSize))
            .foregroundStyle(palette.secondaryInk)
            .lineLimit(1)
        }
    }

    private func genreActionButtons(tracks: [Track]) -> some View {
        HStack(spacing: 6) {
            Button {
                actionTask?.cancel()
                actionTask = Task { await appState.playTracks(tracks) }
            } label: {
                Label("Play All", systemImage: "play.fill")
            }
            .help("Play All")
            .buttonStyle(.borderedProminent)
            .tint(palette.buttonTint)
            .controlSize(.small)

            Button {
                if let seed = tracks.lazy.filter({ !$0.isOffline }).max(by: { $0.rating < $1.rating }) {
                    actionTask?.cancel()
                    actionTask = Task { await appState.startAutoDJ(seed: .track(seed.id)) }
                }
            } label: {
                Label("Auto-DJ", systemImage: "waveform.path")
            }
            .help(Text(verbatim: "Auto-DJ"))
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                appState.destination = .genreCleanup
            } label: {
                Label("Clean Up", systemImage: "text.badge.checkmark")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Open Genre Cleanup Tool")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // MARK: - Cached Single-Pass Grouping

    private func rebuildGenreIndex() {
        // Until the list belongs to this page, it can still be that of a playlist, or empty.
        guard appState.isListReady else { return }

        let token = tracksToken
        if hasLoadedOnce, lastBuiltToken == token { return }
        if indexTask != nil, inFlightToken == token { return }

        indexTask?.cancel()
        indexTask = nil

        let tracks = appState.displayedTracks
        if tracks.count <= 4_000, !hasLoadedOnce {
            let (entries, map) = Self.buildGenreIndex(tracks: tracks)
            self.allEntries = entries
            self.tracksByGenre = map
            self.hasLoadedOnce = true
            self.lastBuiltToken = token
            self.inFlightToken = nil
            applyGenreSearch()
            return
        }

        inFlightToken = token
        indexTask = Task.detached(priority: .userInitiated) {
            let (entries, map) = Self.buildGenreIndex(tracks: tracks)
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self.allEntries = entries
                LongLists.letGo(self.tracksByGenre)
                self.tracksByGenre = map
                self.hasLoadedOnce = true
                self.lastBuiltToken = token
                self.inFlightToken = nil
                self.indexTask = nil
                self.applyGenreSearch()
            }
        }
    }

    private nonisolated static func buildGenreIndex(tracks: [Track]) -> ([GenreEntry], [String: [Track]]) {
        var bucket: [String: [Track]] = [:]
        var canonicalName: [String: String] = [:]

        for track in tracks {
            let rawGenres = track.genres.isEmpty ? ["(No Genre)"] : track.genres
            var seenForTrack = Set<String>()
            for raw in rawGenres {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let display = clean.isEmpty ? "(No Genre)" : clean
                let key = display.lowercased()
                guard seenForTrack.insert(key).inserted else { continue }
                if canonicalName[key] == nil {
                    canonicalName[key] = display
                }
                let groupKey = canonicalName[key]!
                bucket[groupKey, default: []].append(track)
            }
        }

        var entries: [GenreEntry] = []
        entries.reserveCapacity(bucket.count)
        for (name, genreTracks) in bucket {
            var artists = Set<String>()
            var duration: Double = 0
            for t in genreTracks {
                for a in t.artists where !a.isEmpty { artists.insert(a.lowercased()) }
                duration += t.effectiveDurationSeconds
            }
            entries.append(GenreEntry(
                name: name,
                trackCount: genreTracks.count,
                albumCount: LibraryDatabase.albumCount(in: genreTracks),
                artistCount: artists.count,
                totalDuration: duration
            ))
        }

        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (entries, bucket)
    }

    private func applyGenreSearch() {
        let needle = genreSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty {
            filteredEntries = allEntries
        } else {
            filteredEntries = allEntries.filter {
                $0.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        refreshSelection()
    }

    private func refreshSelection() {
        albumsTask?.cancel()
        albumsTask = nil

        let resolved: GenreEntry?
        // "Rock" and "rock" are one genre, named after its first song. Another order of the songs can change the name.
        if let sel = selectedGenre, let match = listed(sel, in: filteredEntries, by: \.name) {
            resolved = match
        } else {
            resolved = filteredEntries.first
        }
        let previousGenreName = activeEntry?.name
        activeEntry = resolved
        if let resolved {
            let tracks = tracksByGenre[resolved.name] ?? []
            activeGenreTracks = tracks
            if tracks.count <= 200 {
                let oldAlbums = activeGenreAlbums
                activeGenreAlbums = LibraryDatabase.buildAlbums(from: tracks)
                if oldAlbums.count > 200 { LongLists.letGo(oldAlbums) }
                leaveAlbumThatIsGone()
                refreshActiveTableTracks()
            } else {
                if resolved.name != previousGenreName {
                    if activeGenreAlbums.count > 200 { LongLists.letGo(activeGenreAlbums) }
                    activeGenreAlbums = []
                }
                refreshActiveTableTracks()
                let resolvedName = resolved.name
                albumsTask = Task.detached(priority: .userInitiated) {
                    let albums = LibraryDatabase.buildAlbums(from: tracks)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard self.activeEntry?.name == resolvedName else { return }
                        let oldAlbums = self.activeGenreAlbums
                        self.activeGenreAlbums = albums
                        if oldAlbums.count > 200 { LongLists.letGo(oldAlbums) }
                        let hadFilter = self.selectedAlbumFilterID != nil
                        self.leaveAlbumThatIsGone()
                        if hadFilter {
                            self.refreshActiveTableTracks()
                        }
                    }
                }
            }
        } else {
            if activeGenreAlbums.count > 200 { LongLists.letGo(activeGenreAlbums) }
            activeGenreTracks = []
            activeGenreAlbums = []
            leaveAlbumThatIsGone()
            refreshActiveTableTracks()
        }
    }

    /// Another genre is shown, or the album got another name: "All Albums" is the choice again, and not no album at all.
    private func leaveAlbumThatIsGone() {
        guard let id = selectedAlbumFilterID, !activeGenreAlbums.contains(where: { $0.id == id }) else { return }
        selectedAlbumFilterID = nil
    }

    private func refreshActiveTableTracks() {
        if let albID = selectedAlbumFilterID,
           let alb = activeGenreAlbums.first(where: { $0.id == albID }) {
            let idSet = Set(alb.trackIDs)
            activeTableTracks = activeGenreTracks.filter { idSet.contains($0.id) }
        } else {
            activeTableTracks = activeGenreTracks
        }
        activeTableTracksRevision &+= 1
    }
}

/// The row of a chosen name. "Weiß" and "Weiss" are two rows, but equal without regard to capital letters, so the name
/// itself comes first. Otherwise a click on one of them would open the other.
func listed<Entry>(_ name: String, in entries: [Entry], by path: KeyPath<Entry, String>) -> Entry? {
    entries.first { $0[keyPath: path] == name }
        ?? entries.first { $0[keyPath: path].caseInsensitiveCompare(name) == .orderedSame }
}

// MARK: - Shared Horizontal Album Strip

internal struct MiniAlbumStripView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize
    let albums: [AlbumSummary]
    @Binding var selectedAlbumID: String?
    let onPlayAlbum: (AlbumSummary) -> Void
    let onPlayNextAlbum: (AlbumSummary) -> Void
    let onQueueAlbum: (AlbumSummary) -> Void
    /// For tests: called with the ID of every album tile that is built.
    var tileBuilt: ((String) -> Void)? = nil
    @State private var pendingFilterTapTask: Task<Void, Never>?

    internal init(
        albums: [AlbumSummary],
        selectedAlbumID: Binding<String?>,
        onPlayAlbum: @escaping (AlbumSummary) -> Void,
        onPlayNextAlbum: @escaping (AlbumSummary) -> Void,
        onQueueAlbum: @escaping (AlbumSummary) -> Void,
        tileBuilt: ((String) -> Void)? = nil
    ) {
        self.albums = albums
        self._selectedAlbumID = selectedAlbumID
        self.onPlayAlbum = onPlayAlbum
        self.onPlayNextAlbum = onPlayNextAlbum
        self.onQueueAlbum = onQueueAlbum
        self.tileBuilt = tileBuilt
    }

    private var tileWidth: CGFloat {
        switch textSize {
        case .compact: return 76
        case .standard: return 84
        case .large: return 98
        case .extraLarge: return 112
        }
    }

    private func heightProbe(artSize: CGFloat) -> some View {
        ZStack {
            VStack(spacing: 5) {
                Color.clear.frame(width: artSize, height: artSize)
                Text("All Albums")
                    .font(SKTokens.captionFont(textSize, weight: .semibold))
                Text("\(albums.count) total")
                    .font(SKTokens.monoCaption(textSize))
            }
            .frame(width: tileWidth)

            VStack(alignment: .leading, spacing: 3) {
                Color.clear.frame(width: artSize, height: artSize)
                Text(verbatim: "M")
                    .font(SKTokens.captionFont(textSize, weight: .medium))
                    .lineLimit(1)
                Text(verbatim: "2024")
                    .font(SKTokens.monoCaption(textSize))
                    .lineLimit(1)
            }
            .frame(width: tileWidth)
        }
        .padding(.vertical, 8)
        .hidden()
        .accessibilityHidden(true)
    }

    var body: some View {
        let artSize = tileWidth - 4
        let tileCount = 1 + albums.count
        let contentWidth = CGFloat(tileCount) * tileWidth + CGFloat(max(0, tileCount - 1)) * 10
        // Height comes from a single hidden prototype tile so ScrollView receives a finite height and
        // LazyHStack receives an explicit width, building only the tiles in sight instead of all albums.
        heightProbe(artSize: artSize)
            .heightOfItsOwn()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        let allSelected = (selectedAlbumID == nil)
                        Button {
                            selectedAlbumID = nil
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: "square.grid.2x2")
                                    .font(.system(size: 18, weight: .regular))
                                    .foregroundStyle(allSelected ? palette.ink : palette.secondaryInk)
                                    .frame(width: artSize, height: artSize)
                                    .background(palette.surface, in: RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                            .strokeBorder(allSelected ? palette.ink : palette.hairline, lineWidth: allSelected ? 2 : 0.75)
                                    )
                                Text("All Albums")
                                    .font(SKTokens.captionFont(textSize, weight: allSelected ? .semibold : .medium))
                                    .foregroundStyle(palette.ink)
                                Text("\(albums.count) total")
                                    .font(SKTokens.monoCaption(textSize))
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .frame(width: tileWidth)
                        }
                        .buttonStyle(.plain)

                        ForEach(albums) { album in
                            let isSelected = selectedAlbumID == album.id
                            let fallbackPath = album.trackIDs.first.flatMap { appState.tracksByID[$0]?.filePath }
                            Button {
                                if NSApp.currentEvent?.clickCount == 2 {
                                    pendingFilterTapTask?.cancel()
                                    pendingFilterTapTask = nil
                                    onPlayAlbum(album)
                                } else {
                                    pendingFilterTapTask?.cancel()
                                    pendingFilterTapTask = nil
                                    guard isSelected else {
                                        selectedAlbumID = album.id
                                        return
                                    }
                                    // Clearing the filter waits, so double-clicking the selected album plays it and keeps it selected.
                                    let delayNs = UInt64(min(0.20, max(0.14, NSEvent.doubleClickInterval * 0.42)) * 1_000_000_000)
                                    pendingFilterTapTask = Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: delayNs)
                                        guard !Task.isCancelled else { return }
                                        pendingFilterTapTask = nil
                                        selectedAlbumID = nil
                                    }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    CachedArtworkView(
                                        hash: album.artworkHash,
                                        fallbackPath: fallbackPath,
                                        size: artSize,
                                        cornerRadius: SKTokens.artworkRadius
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: SKTokens.artworkRadius, style: .continuous)
                                            .strokeBorder(isSelected ? palette.accent : Color.clear, lineWidth: 2)
                                    )
                                    Text(GroupedNames.shown(album.album))
                                        .font(SKTokens.captionFont(textSize, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                        .lineLimit(1)
                                    Text(album.year.map(String.init) ?? countText(album.trackCount, "track"))
                                        .font(SKTokens.monoCaption(textSize))
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }
                                .frame(width: tileWidth)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onAppear { tileBuilt?(album.id) }
                            .contextMenu {
                                Button("Play Album") { onPlayAlbum(album) }
                                Button("Play Next") { onPlayNextAlbum(album) }
                                Button("Add to Queue") { onQueueAlbum(album) }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Album \(album.album)")
                            .accessibilityHint("Press to filter tracks, or use Play Album action")
                            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                            .accessibilityAction(named: "Play Album") {
                                onPlayAlbum(album)
                            }
                        }
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            .background(palette.background)
            .onDisappear {
                pendingFilterTapTask?.cancel()
                pendingFilterTapTask = nil
            }
    }
}

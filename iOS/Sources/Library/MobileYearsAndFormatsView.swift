import SwiftUI
import SonoKeepCore

/// Counts within each facet ignore its own selection, so an additional format, year,
/// or quality toggle remains discoverable even when another value is selected.
private struct FocusResults: Sendable {
    let filter: CollectionFocusFilter
    var tracks: [Track] = []
    var albums: [GroupedAlbum] = []
    var decades: [Int: Int] = [:]
    var years: [Int: Int] = [:]
    var formats: [AudioFormat: Int] = [:]
    var rates: [Int: Int] = [:]
    var depths: [Int: Int] = [:]
    var lossless = 0, hiRes = 0, dsd = 0, loved = 0, lyrics = 0

    /// Aligns Lossless/Hi-Res classification with `SmartPlaylistEvaluator`.
    static func effectiveLossless(_ track: Track) -> Bool {
        track.isLossless || track.format.isLossless
    }

    static func effectiveHiRes(_ track: Track) -> Bool {
        track.computedIsHiRes || (effectiveLossless(track) && (track.sampleRate > 48_000 || track.bitDepth > 16))
    }

    static func matches(_ filter: CollectionFocusFilter, track: Track) -> Bool {
        if !filter.decades.isEmpty || !filter.years.isEmpty {
            guard let y = track.year, y > 0 else { return false }
            let decade = (y / 10) * 10
            if !filter.years.contains(y) && !filter.decades.contains(decade) { return false }
        }
        if !filter.formats.isEmpty && !filter.formats.contains(track.format) { return false }
        if !filter.sampleRatesHz.isEmpty && !filter.sampleRatesHz.contains(track.sampleRate) { return false }
        if !filter.bitDepths.isEmpty && !filter.bitDepths.contains(track.storedBitDepth ?? 0) { return false }
        if filter.onlyLossless && !effectiveLossless(track) { return false }
        if filter.onlyHiRes && !effectiveHiRes(track) { return false }
        if filter.onlyDSD && !track.format.isDSD { return false }
        if filter.onlyLoved && !track.isLoved { return false }
        if filter.onlyWithLyrics && !track.hasLyrics { return false }
        return true
    }

    init(tracks library: [Track], albums: [GroupedAlbum], filter: CollectionFocusFilter) {
        self.filter = filter
        let wholeLibrary = filter.isEmpty
        if wholeLibrary {
            tracks = library
            self.albums = albums
        }
        var dates = filter, formats = filter, rates = filter, depths = filter
        dates.decades = []
        dates.years = []
        formats.formats = []
        rates.sampleRatesHz = []
        depths.bitDepths = []

        var withoutLossless = filter; withoutLossless.onlyLossless = false
        var withoutHiRes = filter; withoutHiRes.onlyHiRes = false
        var withoutDSD = filter; withoutDSD.onlyDSD = false
        var withoutLoved = filter; withoutLoved.onlyLoved = false
        var withoutLyrics = filter; withoutLyrics.onlyWithLyrics = false

        var ids = Set<UUID>()
        for track in library {
            if Task.isCancelled { return }
            let matches = Self.matches(filter, track: track)
            if matches && !wholeLibrary {
                tracks.append(track)
                ids.insert(track.id)
            }
            if Self.effectiveLossless(track) && (matches || Self.matches(withoutLossless, track: track)) {
                lossless += 1
            }
            if Self.effectiveHiRes(track) && (matches || Self.matches(withoutHiRes, track: track)) {
                hiRes += 1
            }
            if track.format.isDSD && (matches || Self.matches(withoutDSD, track: track)) {
                dsd += 1
            }
            if track.isLoved && (matches || Self.matches(withoutLoved, track: track)) {
                loved += 1
            }
            if track.hasLyrics && (matches || Self.matches(withoutLyrics, track: track)) {
                lyrics += 1
            }
            if let year = track.year, year > 0, matches || Self.matches(dates, track: track) {
                years[year, default: 0] += 1
                decades[year / 10 * 10, default: 0] += 1
            }
            if matches || Self.matches(formats, track: track) { self.formats[track.format, default: 0] += 1 }
            if matches || Self.matches(rates, track: track) { self.rates[track.sampleRate, default: 0] += 1 }
            if let bitDepth = track.storedBitDepth, matches || Self.matches(depths, track: track) { self.depths[bitDepth, default: 0] += 1 }
        }
        if !wholeLibrary {
            self.albums = albums.filter { album in album.tracks.contains { ids.contains($0.id) } }
        }
    }
}

public struct MobileYearsAndFormatsView: View {
    @ObservedObject private var store: MobileLibraryStore
    @State private var filter = CollectionFocusFilter()
    @State private var summary: CollectionFormatSummary?
    @State private var effectiveLosslessTotal: Int = 0
    @State private var effectiveHiResTotal: Int = 0
    @State private var results: FocusResults?
    @State private var showingAlbums = false
    @State private var namingPlaylist = false
    @State private var name = ""
    @State private var message: String?
    @State private var saving = false
    @State private var trackIDsToAddToPlaylist: [UUID]?
    @State private var tracksToEditTags: [Track]?
    @State private var removal: SongRemoval?
    @State private var presence = PagePresence()
    @Environment(\.mobileThemePalette) private var palette

    public init(store: MobileLibraryStore) { self.store = store }

    private struct Query: Equatable {
        let version: Int
        let loved: Int
        let filter: CollectionFocusFilter
    }

    public var body: some View {
        let query = Query(version: store.searchIndexVersion, loved: store.lovedVersion, filter: filter)
        MobileList {
            if let summary, let results {
                overview(summary)
                if summary.totalTracks > 0 {
                    focusControls(summary, results)
                    // The songs found before stay in view, so the page does not jump, but they can't be played as the new ones.
                    matches(results)
                        .allowsHitTesting(results.filter == filter)
                } else {
                    ContentUnavailableView("No Music Yet", systemImage: "music.note.list",
                                           description: Text("Songs you sync or import will appear here."))
                }
            } else {
                ProgressView("Reading collection…")
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle("Years & Formats")
        .iPadNowPlayingToolbarItem()
        .modifier(ChosenSongSheets(trackIDs: $trackIDsToAddToPlaylist, tracks: $tracksToEditTags, store: store))
        .opensSongPages(store: store)
        .confirmSongRemoval($removal, store: store)
        .task(id: store.searchIndexVersion) {
            let library = store.tracks
            let work = Task.detached(priority: .userInitiated) { () -> (CollectionFormatSummary, Int, Int) in
                let built = CollectionFormatSummary.build(from: library)
                var losslessCount = 0
                var hiResCount = 0
                for track in library {
                    if Task.isCancelled { break }
                    if FocusResults.effectiveLossless(track) { losslessCount += 1 }
                    if FocusResults.effectiveHiRes(track) { hiResCount += 1 }
                }
                return (built, losslessCount, hiResCount)
            }
            let (value, losslessCount, hiResCount) = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            if !Task.isCancelled {
                summary = value
                effectiveLosslessTotal = losslessCount
                effectiveHiResTotal = hiResCount
            }
        }
        .task(id: query) {
            let library = store.tracks, albums = store.groupedAlbums
            let work = Task.detached(priority: .userInitiated) {
                FocusResults(tracks: library, albums: albums, filter: query.filter)
            }
            let next = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if !Task.isCancelled { results = next }
        }
        .onChange(of: filter) { _, _ in message = nil }
        .keepsTrack(in: presence)
        .alert("Save Filter as Smart Playlist", isPresented: $namingPlaylist) {
            TextField("Playlist name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let playlist = filter.toSmartPlaylist(name: name)
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        try await store.upsertSmartPlaylist(playlist)
                        message = String(localized: "Saved “\(playlist.name)” in Playlists.")
                    } catch {
                        let problem = String(localized: "Couldn’t save the playlist. \(error.plainText)")
                        presence.say(problem, title: String(localized: "Save Filter as Smart Playlist")) { message = $0 }
                    }
                }
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func overview(_ summary: CollectionFormatSummary) -> some View {
        Section("Collection") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 14)], alignment: .leading, spacing: 12) {
                metric("Lossless", effectiveLosslessTotal.formatted())
                metric("Hi-Res", effectiveHiResTotal.formatted())
                metric("DSD", summary.dsdTrackCount.formatted())
                metric("Total size", fileSizeText(summary.totalBytes))
            }
            .padding(.vertical, 4)
        }
    }

    private func metric(_ label: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(value).font(.headline.monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func focusControls(_ summary: CollectionFormatSummary, _ counts: FocusResults) -> some View {
        Section {
            strip(String(localized: "Quality")) {
                chip(String(localized: "Lossless"), counts.lossless, filter.onlyLossless) { filter.onlyLossless.toggle() }
                chip(String(localized: "Hi-Res"), counts.hiRes, filter.onlyHiRes) { filter.onlyHiRes.toggle() }
                chip("DSD", counts.dsd, filter.onlyDSD) { filter.onlyDSD.toggle() }
                chip(String(localized: "Loved"), counts.loved, filter.onlyLoved) { filter.onlyLoved.toggle() }
                chip(String(localized: "Has Lyrics"), counts.lyrics, filter.onlyWithLyrics) { filter.onlyWithLyrics.toggle() }
            }
            facet(String(localized: "Decades"), summary.decades, counts.decades, $filter.decades)
            facet(String(localized: "Years"), summary.years, counts.years, $filter.years)
            facet(String(localized: "Formats"), summary.formats, counts.formats, $filter.formats)
            facet(String(localized: "Sample Rates"), summary.sampleRates, counts.rates, $filter.sampleRatesHz)
            facet(String(localized: "Bit Depths"), summary.bitDepths, counts.depths, $filter.bitDepths)
            if !filter.isEmpty {
                Button("Clear Filter") { filter = CollectionFocusFilter() }
                Button {
                    name = filter.suggestedPlaylistName()
                    namingPlaylist = true
                } label: {
                    Label("Save Filter as Smart Playlist", systemImage: "text.badge.plus")
                }
                .disabled(saving)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Focus · \(counts.tracks.count) of \(summary.totalTracks) songs")
        }
    }

    @ViewBuilder
    private func facet<T: Hashable & Sendable>(
        _ title: String, _ items: [CollectionFacetCount<T>], _ counts: [T: Int], _ selection: Binding<Set<T>>
    ) -> some View {
        if !items.isEmpty {
            strip(title) {
                ForEach(items) { item in
                    let selected = selection.wrappedValue.contains(item.value)
                    chip(item.label, counts[item.value, default: 0], selected) {
                        if selected { selection.wrappedValue.remove(item.value) }
                        else { selection.wrappedValue.insert(item.value) }
                    }
                }
            }
        }
    }

    private func strip<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.medium))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) { content() }
            }
        }
    }

    private func chip(_ title: String, _ count: Int, _ selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if selected { Image(systemName: "checkmark") }
                Text(title)
                Text(count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(selected ? palette.accentSoftFill : Color.secondary.opacity(0.1), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func matches(_ results: FocusResults) -> some View {
        let tracks = results.tracks
        return Section {
            if tracks.isEmpty {
                ContentUnavailableView("No Matching Songs", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("Remove a filter to widen your search."))
            } else {
                MobilePlayShuffleBar(playTitle: "Play All", isDisabled: false, regularMaxWidth: 380,
                                     onPlay: { store.play(tracks: tracks) },
                                     onShuffle: { store.play(tracks: tracks.shuffled()) })
                Button {
                    store.addToQueue(tracks)
                    MobileHaptics.queueAdded()
                } label: {
                    Label("Add to Queue", systemImage: "text.append")
                }
                Picker("Show matches", selection: $showingAlbums) {
                    Text("Songs (\(tracks.count))").tag(false)
                    Text("Albums (\(results.albums.count))").tag(true)
                }.pickerStyle(.segmented)
                if showingAlbums {
                    ForEach(results.albums) { album in
                        albumRow(album)
                    }
                } else {
                    ForEach(NumberedRows(tracks)) { row in
                        songRow(row.item, index: row.index, in: tracks)
                    }
                }
            }
        } header: {
            HStack {
                Text("Matches")
                Spacer()
                if results.filter != filter {
                    MobileLateView {
                        ProgressView().controlSize(.small).accessibilityLabel("Filtering…")
                    }
                }
            }
        }
    }

    private func albumRow(_ album: GroupedAlbum) -> some View {
        SongPageLink(.album(album.id), showsArrow: true) {
            AlbumListRow(album: album, store: store)
        }
        .mobilePointerHover(.highlight)
        .contextMenu {
            MobileAlbumActionsMenuContent(
                album: album,
                store: store,
                onAddToPlaylist: { trackIDsToAddToPlaylist = $0.trackIDs },
                onEditTags: { tracksToEditTags = $0.tracks },
                onRequestRemoval: { removal = $0 }
            )
        }
    }

    private func songRow(_ track: Track, index: Int, in tracks: [Track]) -> some View {
        let details = [track.artistDisplay, track.album, track.format.displayName].filter { !$0.isEmpty }
        return MobileRichTrackRow(
            track: track,
            subtitle: details.joined(separator: " · "),
            store: store,
            onPlay: { store.play(tracks: tracks, startingAt: index) },
            onAddToPlaylist: { trackIDsToAddToPlaylist = $0 },
            onEditTags: { tracksToEditTags = $0 },
            onRequestRemoval: { removal = $0 }
        )
    }
}

public struct MobileBookmarksHubView: View {
    @ObservedObject private var store: MobileLibraryStore
    @Environment(\.mobilePlaybackController) private var playback
    @State private var groups: [BookmarkGroup]?
    @State private var errorMessage: String?

    private struct BookmarkGroup: Identifiable {
        let id: UUID
        let track: Track?
        let items: [TrackBookmark]
    }

    public init(store: MobileLibraryStore) { self.store = store }

    public var body: some View {
        MobileList {
            if let errorMessage { Text(errorMessage).foregroundStyle(.secondary) }
            if let groups {
                if groups.isEmpty {
                    ContentUnavailableView("No Bookmarks", systemImage: "bookmark",
                                           description: Text("Save a position in Now Playing to return to it here."))
                }
                ForEach(groups) { group in
                    Section {
                        ForEach(group.items) { item in
                            bookmarkRow(item, of: group.track)
                        }
                    } header: {
                        VStack(alignment: .leading) {
                            Text(group.track?.displayTitle ?? String(localized: "Unavailable Track")).font(.headline)
                            if let track = group.track {
                                let names = [track.artistDisplay, track.album].filter { !$0.isEmpty }
                                if !names.isEmpty { Text(names.joined(separator: " · ")) }
                            }
                            else if let path = group.items.first?.trackPath { Text(URL(fileURLWithPath: path).lastPathComponent) }
                        }.textCase(nil)
                    }
                }
            } else if errorMessage == nil {
                ProgressView("Loading bookmarks…")
            }
        }
        .mobileGroupedListSurface()
        .navigationTitle("Bookmarks")
        .iPadNowPlayingToolbarItem()
        .opensSongPages(store: store)
        .task(id: store.searchIndexVersion) { await load() }
        .refreshable { await load() }
    }

    private func bookmarkRow(_ item: TrackBookmark, of track: Track?) -> some View {
        Button { play(item, of: track) } label: {
            HStack {
                Image(systemName: "play.fill").foregroundStyle(.tint)
                Text(item.formattedTimestamp).monospacedDigit()
                Text(item.name).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(track == nil || playback == nil)
        .mobilePointerHover(.highlight)
        // Outside of `disabled`: a bookmark whose song is gone can still be deleted.
        .contextMenu {
            if let track {
                Button { play(item, of: track) } label: {
                    Label("Play", systemImage: "play")
                }
                .disabled(playback == nil)
                Divider()
                SongPageButtons(track: track, store: store)
                Divider()
            }
            Button(role: .destructive) { delete(item) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { delete(item) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func play(_ item: TrackBookmark, of track: Track?) {
        guard let track, let playback else { return }
        Task {
            await playback.play(tracks: [track], startingAt: 0, sourceLabel: String(localized: "Bookmarks"),
                                elapsedSeconds: item.positionSeconds)
        }
    }

    private func delete(_ item: TrackBookmark) {
        Task {
            do {
                try await store.database.deleteBookmarkForGood(item)
                await playback?.refreshBookmarksForCurrentTrack()
                await load()
            } catch { errorMessage = error.plainText }
        }
    }

    private func load() async {
        do {
            let bookmarks = try await store.database.fetchAllBookmarks()
            guard !Task.isCancelled else { return }
            let library = store.tracks
            let result = await Task.detached(priority: .userInitiated) {
                let ids = Set(bookmarks.map(\.trackID))
                let paths = Set(bookmarks.map(\.trackPath))
                let candidates = library.filter { ids.contains($0.id) || paths.contains($0.filePath) }
                let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let byPath = Dictionary(grouping: candidates, by: \.filePath)
                let resolved = Dictionary(grouping: bookmarks) { item -> UUID in
                    if byID[item.trackID] != nil { return item.trackID }
                    let match = byPath[item.trackPath]?.first {
                        $0.cueSheetPath == item.cueSheetPath && $0.cueTrackNumber == item.cueTrackNumber
                    }
                    return match?.id ?? item.trackID
                }
                return resolved.map { id, items in
                    BookmarkGroup(id: id, track: byID[id], items: items.sorted { $0.positionSeconds < $1.positionSeconds })
                }.sorted { ($0.track?.displayTitle ?? "").localizedStandardCompare($1.track?.displayTitle ?? "") == .orderedAscending }
            }.value
            if !Task.isCancelled { groups = result; errorMessage = nil }
        } catch { errorMessage = error.plainText }
    }
}

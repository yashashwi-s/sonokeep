import AppKit
import SwiftUI
import SonoKeepCore

// MARK: - ArtistsView

public struct ArtistsView: View {
    @EnvironmentObject private var appState: AppState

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

    private struct IndexKey: Equatable {
        let token: TrackCollectionToken
        let useAlbumArtistsOnly: Bool
    }

    @State private var useAlbumArtistsOnly: Bool = true
    @State private var artistSearch: String = ""
    @State private var selectedArtist: String?
    @State private var selectedAlbumFilterID: String?

    @State private var allEntries: [ArtistEntry] = []
    @State private var filteredEntries: [ArtistEntry] = []
    @State private var tracksByArtist: [String: [Track]] = [:]
    @State private var activeEntry: ArtistEntry?
    @State private var activeArtistTracks: [Track] = []
    @State private var activeArtistAlbums: [AlbumSummary] = []
    @State private var activeTableTracks: [Track] = []
    @State private var indexTask: Task<Void, Never>?

    public init() {}

    private var indexKey: IndexKey {
        IndexKey(
            token: TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count),
            useAlbumArtistsOnly: useAlbumArtistsOnly
        )
    }

    public var body: some View {
        HSplitView {
            // Left Master Pane
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    Picker("Grouping", selection: $useAlbumArtistsOnly) {
                        Text("Album Artists").tag(true)
                        Text("All Artists").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)

                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        TextField("Filter artists…", text: $artistSearch)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                        if !artistSearch.isEmpty {
                            Button { artistSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                }
                .padding(8)
                .background(Color(nsColor: .windowBackgroundColor))

                Divider()

                List(filteredEntries, selection: Binding(
                    get: { activeEntry?.name },
                    set: { newVal in
                        selectedArtist = newVal
                        selectedAlbumFilterID = nil
                        refreshSelection()
                    }
                )) { entry in
                    HStack(spacing: 8) {
                        CachedArtworkView(
                            hash: entry.artworkHash,
                            fallbackPath: entry.sampleFilePath,
                            size: 26,
                            cornerRadius: 13
                        )

                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text("\(entry.albumCount) album\(entry.albumCount == 1 ? "" : "s") · \(entry.trackCount) track\(entry.trackCount == 1 ? "" : "s")")
                                .font(Font.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 2)
                    }
                    .padding(.vertical, 2)
                    .tag(entry.name)
                }
                .listStyle(.inset)
            }
            .frame(minWidth: 210, idealWidth: 248, maxWidth: 330)

            // Right Detail Pane
            if let entry = activeEntry {
                VStack(spacing: 0) {
                    artistDetailHeader(entry: entry, tracks: activeArtistTracks)

                    if !activeArtistAlbums.isEmpty {
                        Divider()
                        MiniAlbumStripView(
                            albums: activeArtistAlbums,
                            selectedAlbumID: $selectedAlbumFilterID,
                            onPlayAlbum: { album in
                                let tracks = album.trackIDs.compactMap { appState.tracksByID[$0] }
                                Task { await appState.playTracks(tracks) }
                            }
                        )
                    }

                    Divider()
                    TrackTableView(tracks: activeTableTracks)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "music.mic")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No Artists")
                        .font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if let pending = appState.pendingArtistName {
                selectedArtist = pending
                selectedAlbumFilterID = nil
                appState.pendingArtistName = nil
            }
            rebuildArtistIndex()
        }
        .onChange(of: appState.pendingArtistName) { newArtist in
            if let newArtist {
                selectedArtist = newArtist
                selectedAlbumFilterID = nil
                appState.pendingArtistName = nil
                refreshSelection()
            }
        }
        .onChange(of: indexKey) { _ in
            rebuildArtistIndex()
        }
        .onChange(of: artistSearch) { _ in
            applyArtistSearch()
        }
        .onChange(of: selectedAlbumFilterID) { _ in
            refreshActiveTableTracks()
        }
        .onDisappear {
            indexTask?.cancel()
            indexTask = nil
        }
    }

    private func artistDetailHeader(entry: ArtistEntry, tracks: [Track]) -> some View {
        HStack(spacing: 12) {
            CachedArtworkView(
                hash: entry.artworkHash,
                fallbackPath: entry.sampleFilePath,
                size: 46,
                cornerRadius: 23
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(entry.albumCount) \(entry.albumCount == 1 ? "Album" : "Albums")").monospacedDigit()
                    Text("·")
                    Text("\(entry.trackCount) \(entry.trackCount == 1 ? "Track" : "Tracks")").monospacedDigit()
                    Text("·")
                    Text(SonoKeepFormatters.longDuration(entry.totalDuration)).monospacedDigit()
                    if entry.hiResCount > 0 {
                        Text("·")
                        Text("\(entry.hiResCount) Hi-Res").monospacedDigit()
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    Task { await appState.playTracks(tracks) }
                } label: {
                    Label("Play All", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    Task { await appState.startAutoDJ(seed: .artist(entry.name)) }
                } label: {
                    Label("Auto-DJ", systemImage: "waveform.path")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    appState.appendToQueue(tracks)
                } label: {
                    Label("Queue", systemImage: "text.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Cached Single-Pass Grouping

    private func rebuildArtistIndex() {
        indexTask?.cancel()
        indexTask = nil

        let tracks = appState.displayedTracks
        let albumArtistsOnly = useAlbumArtistsOnly

        if tracks.count <= 4_000 {
            let (entries, map) = Self.buildArtistIndex(tracks: tracks, useAlbumArtistsOnly: albumArtistsOnly)
            self.allEntries = entries
            self.tracksByArtist = map
            applyArtistSearch()
            return
        }

        indexTask = Task.detached(priority: .userInitiated) {
            let (entries, map) = Self.buildArtistIndex(tracks: tracks, useAlbumArtistsOnly: albumArtistsOnly)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.allEntries = entries
                self.tracksByArtist = map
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

            for raw in rawNames {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let display = clean.isEmpty ? "(Unknown Artist)" : clean
                let key = display.lowercased()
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
            var uniqueAlbums = Set<String>()
            var duration: Double = 0
            var hiRes = 0
            var artHash: String?
            var samplePath: String?
            for t in artistTracks {
                if !t.album.isEmpty { uniqueAlbums.insert(t.album.lowercased()) }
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
                albumCount: uniqueAlbums.count,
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
        refreshSelection()
    }

    private func refreshSelection() {
        let resolved: ArtistEntry?
        if let sel = selectedArtist, let match = filteredEntries.first(where: { $0.name == sel }) {
            resolved = match
        } else {
            resolved = filteredEntries.first
        }
        activeEntry = resolved
        if let resolved {
            let tracks = tracksByArtist[resolved.name] ?? []
            activeArtistTracks = tracks
            activeArtistAlbums = LibraryDatabase.buildAlbums(from: tracks)
        } else {
            activeArtistTracks = []
            activeArtistAlbums = []
        }
        refreshActiveTableTracks()
    }

    private func refreshActiveTableTracks() {
        if let albID = selectedAlbumFilterID,
           let alb = activeArtistAlbums.first(where: { $0.id == albID }) {
            let idSet = Set(alb.trackIDs)
            activeTableTracks = activeArtistTracks.filter { idSet.contains($0.id) }
        } else {
            activeTableTracks = activeArtistTracks
        }
    }
}

// MARK: - GenresView

public struct GenresView: View {
    @EnvironmentObject private var appState: AppState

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

    @State private var allEntries: [GenreEntry] = []
    @State private var filteredEntries: [GenreEntry] = []
    @State private var tracksByGenre: [String: [Track]] = [:]
    @State private var activeEntry: GenreEntry?
    @State private var activeGenreTracks: [Track] = []
    @State private var activeGenreAlbums: [AlbumSummary] = []
    @State private var activeTableTracks: [Track] = []
    @State private var indexTask: Task<Void, Never>?

    public init() {}

    private var tracksToken: TrackCollectionToken {
        TrackCollectionToken(tracks: appState.displayedTracks, revisionHint: appState.tagTransactions.count)
    }

    public var body: some View {
        HSplitView {
            // Left Master Pane
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Filter genres…", text: $genreSearch)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !genreSearch.isEmpty {
                        Button { genreSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .padding(8)
                .background(Color(nsColor: .windowBackgroundColor))

                Divider()

                List(filteredEntries, selection: Binding(
                    get: { activeEntry?.name },
                    set: { newVal in
                        selectedGenre = newVal
                        selectedAlbumFilterID = nil
                        refreshSelection()
                    }
                )) { entry in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text("\(entry.albumCount) albums · \(entry.artistCount) artists")
                                .font(Font.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Text("\(entry.trackCount)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(entry.name)
                }
                .listStyle(.inset)
            }
            .frame(minWidth: 210, idealWidth: 244, maxWidth: 320)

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
                                let tracks = album.trackIDs.compactMap { appState.tracksByID[$0] }
                                Task { await appState.playTracks(tracks) }
                            }
                        )
                    }

                    Divider()
                    TrackTableView(tracks: activeTableTracks)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "guitars")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("No Genres")
                        .font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            rebuildGenreIndex()
        }
        .onChange(of: tracksToken) { _ in
            rebuildGenreIndex()
        }
        .onChange(of: genreSearch) { _ in
            applyGenreSearch()
        }
        .onChange(of: selectedAlbumFilterID) { _ in
            refreshActiveTableTracks()
        }
        .onDisappear {
            indexTask?.cancel()
            indexTask = nil
        }
    }

    private func genreDetailHeader(entry: GenreEntry, tracks: [Track]) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(entry.trackCount) Tracks").monospacedDigit()
                    Text("·")
                    Text("\(entry.albumCount) Albums").monospacedDigit()
                    Text("·")
                    Text("\(entry.artistCount) Artists").monospacedDigit()
                    Text("·")
                    Text(SonoKeepFormatters.longDuration(entry.totalDuration)).monospacedDigit()
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    Task { await appState.playTracks(tracks) }
                } label: {
                    Label("Play All", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    if let seed = tracks.filter({ !$0.isOffline }).sorted(by: { $0.rating > $1.rating }).first {
                        Task { await appState.startAutoDJ(seed: .track(seed.id)) }
                    }
                } label: {
                    Label("Auto-DJ", systemImage: "waveform.path")
                }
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
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Cached Single-Pass Grouping

    private func rebuildGenreIndex() {
        indexTask?.cancel()
        indexTask = nil

        let tracks = appState.displayedTracks
        if tracks.count <= 4_000 {
            let (entries, map) = Self.buildGenreIndex(tracks: tracks)
            self.allEntries = entries
            self.tracksByGenre = map
            applyGenreSearch()
            return
        }

        indexTask = Task.detached(priority: .userInitiated) {
            let (entries, map) = Self.buildGenreIndex(tracks: tracks)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.allEntries = entries
                self.tracksByGenre = map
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
            var albums = Set<String>()
            var artists = Set<String>()
            var duration: Double = 0
            for t in genreTracks {
                if !t.album.isEmpty { albums.insert(t.album.lowercased()) }
                for a in t.artists where !a.isEmpty { artists.insert(a.lowercased()) }
                duration += t.effectiveDurationSeconds
            }
            entries.append(GenreEntry(
                name: name,
                trackCount: genreTracks.count,
                albumCount: albums.count,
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
        let resolved: GenreEntry?
        if let sel = selectedGenre, let match = filteredEntries.first(where: { $0.name == sel }) {
            resolved = match
        } else {
            resolved = filteredEntries.first
        }
        activeEntry = resolved
        if let resolved {
            let tracks = tracksByGenre[resolved.name] ?? []
            activeGenreTracks = tracks
            activeGenreAlbums = LibraryDatabase.buildAlbums(from: tracks)
        } else {
            activeGenreTracks = []
            activeGenreAlbums = []
        }
        refreshActiveTableTracks()
    }

    private func refreshActiveTableTracks() {
        if let albID = selectedAlbumFilterID,
           let alb = activeGenreAlbums.first(where: { $0.id == albID }) {
            let idSet = Set(alb.trackIDs)
            activeTableTracks = activeGenreTracks.filter { idSet.contains($0.id) }
        } else {
            activeTableTracks = activeGenreTracks
        }
    }
}

// MARK: - Shared Horizontal Album Strip

private struct MiniAlbumStripView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.skTextSize) private var textSize
    let albums: [AlbumSummary]
    @Binding var selectedAlbumID: String?
    let onPlayAlbum: (AlbumSummary) -> Void

    private var tileWidth: CGFloat {
        switch textSize {
        case .compact: return 76
        case .standard: return 84
        case .large: return 98
        case .extraLarge: return 112
        }
    }

    var body: some View {
        let artSize = tileWidth - 4
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                let allSelected = (selectedAlbumID == nil)
                Button {
                    selectedAlbumID = nil
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle(allSelected ? Color.accentColor : Color.secondary)
                            .frame(width: artSize, height: artSize)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(allSelected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: allSelected ? 2 : 0.75)
                            )
                        Text("All Albums")
                            .font(SKTokens.captionFont(textSize, weight: allSelected ? .semibold : .medium))
                            .foregroundStyle(allSelected ? Color.accentColor : Color.primary)
                        Text("\(albums.count) total")
                            .font(SKTokens.monoCaption(textSize))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: tileWidth)
                }
                .buttonStyle(.plain)

                ForEach(albums) { album in
                    let isSelected = selectedAlbumID == album.id
                    let fallbackPath = album.trackIDs.first.flatMap { appState.tracksByID[$0]?.filePath }
                    Button {
                        if NSApp.currentEvent?.clickCount == 2 {
                            onPlayAlbum(album)
                        } else {
                            selectedAlbumID = isSelected ? nil : album.id
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            CachedArtworkView(
                                hash: album.artworkHash,
                                fallbackPath: fallbackPath,
                                size: artSize,
                                cornerRadius: 4
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
                            )
                            Text(album.album)
                                .font(SKTokens.captionFont(textSize, weight: .medium))
                                .lineLimit(1)
                            Text(album.year.map(String.init) ?? "\(album.trackCount) \(album.trackCount == 1 ? "track" : "tracks")")
                                .font(SKTokens.monoCaption(textSize))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: tileWidth)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Album \(album.album)")
                    .accessibilityHint("Press to filter tracks, or use Play Album action")
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                    .accessibilityAction(named: "Play Album") {
                        onPlayAlbum(album)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }
}

import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepIntegrations

// MARK: - AutoDJView

public struct AutoDJView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private enum SeedCategory: String, CaseIterable, Identifiable, Hashable {
        case neverPlayed = "Never Played"
        case forgottenFavorites = "Forgotten Favorites"
        case hiResDiscovery = "Hi-Res"
        case track = "Track Radio"
        case artist = "Artist Radio"
        case album = "Album Radio"

        var id: String { rawValue }
    }

    private enum AutoDJWorkspaceMode: String, CaseIterable, Identifiable {
        case seed = "Seed"
        case mixer = "Mixer"
        var id: String { rawValue }
    }

    @State private var workspaceMode: AutoDJWorkspaceMode = .seed
    @State private var selectedCategory: SeedCategory = .neverPlayed
    @State private var selectedSeedTrackID: UUID?
    @State private var selectedArtist: String = ""
    @State private var selectedAlbumID: String = ""
    @State private var seedFilterQuery: String = ""
    @State private var mixLength: Int = 30
    @State private var previewTracks: [Track] = []
    @State private var previewTask: Task<Void, Never>?
    /// Songs matching the seed search, or nil while the search field is empty.
    @State private var matchingTracks: [Track]?

    // Cached library aggregates (recomputed only when library count changes, never per render)
    @State private var neverPlayedCount: Int = 0
    @State private var forgottenFavoritesCount: Int = 0
    @State private var hiResDiscoveryCount: Int = 0
    @State private var cachedArtists: [String] = []
    @State private var cachedAlbums: [AlbumSummary] = []
    @State private var cacheTask: Task<Void, Never>?

    public init() {}

    private var activeSeed: AutoDJSeed? {
        switch selectedCategory {
        case .neverPlayed:
            return .neverPlayed
        case .forgottenFavorites:
            return .forgottenFavorites
        case .hiResDiscovery:
            return .hiResDiscovery
        case .track:
            guard let tid = selectedSeedTrackID ?? appState.selectedTracks.first?.id ?? appState.currentTrack?.id else {
                return nil
            }
            return .track(tid)
        case .artist:
            guard !selectedArtist.isEmpty else { return nil }
            return .artist(selectedArtist)
        case .album:
            guard let alb = cachedAlbums.first(where: { $0.id == selectedAlbumID }) else { return nil }
            return .album(album: alb.album, albumArtist: alb.albumArtist)
        }
    }

    private var activeSeedSummary: String {
        switch selectedCategory {
        case .neverPlayed: return String(localized: "Never Played")
        case .forgottenFavorites: return String(localized: "Forgotten Favorites")
        case .hiResDiscovery: return String(localized: "Hi-Res")
        case .track:
            if let tid = selectedSeedTrackID ?? appState.selectedTracks.first?.id ?? appState.currentTrack?.id,
               let t = appState.tracksByID[tid] {
                return String(localized: "Track Radio: \(t.displayTitle)")
            }
            return String(localized: "Track Radio")
        case .artist:
            return selectedArtist.isEmpty ? String(localized: "Artist Radio") : String(localized: "Artist Radio: \(selectedArtist)")
        case .album:
            if let alb = cachedAlbums.first(where: { $0.id == selectedAlbumID }) {
                return String(localized: "Album Radio: \(GroupedNames.shown(alb.album))")
            }
            return String(localized: "Album Radio")
        }
    }

    private var filteredArtistSuggestions: [String] {
        let q = seedFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return Array(cachedArtists.prefix(50))
        }
        var results: [String] = []
        results.reserveCapacity(50)
        for artist in cachedArtists {
            if artist.lowercased().contains(q) {
                results.append(artist)
                if results.count >= 50 { break }
            }
        }
        return results
    }

    private var filteredAlbumSuggestions: [AlbumSummary] {
        let q = seedFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return Array(cachedAlbums.prefix(50))
        }
        var results: [AlbumSummary] = []
        results.reserveCapacity(50)
        for alb in cachedAlbums {
            if alb.album.lowercased().contains(q) || alb.albumArtist.lowercased().contains(q) {
                results.append(alb)
                if results.count >= 50 { break }
            }
        }
        return results
    }

    private struct TrackSearch: Hashable {
        let query: String
        let libraryRevision: Int
    }

    private var trackSearch: TrackSearch {
        TrackSearch(
            query: selectedCategory == .track
                ? seedFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                : "",
            libraryRevision: appState.libraryDataRevision
        )
    }

    private var filteredTrackSuggestions: [Track] {
        matchingTracks ?? Array(appState.allTracks.prefix(50))
    }

    private func refreshMatchingTracks() async {
        let query = trackSearch.query
        guard !query.isEmpty else {
            matchingTracks = nil
            return
        }
        let library = appState.allTracks
        let search = Task.detached(priority: .userInitiated) { () -> [Track] in
            var results: [Track] = []
            for track in library {
                if Task.isCancelled { break }
                if track.displayTitle.lowercased().contains(query)
                    || track.artistDisplay.lowercased().contains(query)
                    || track.album.lowercased().contains(query) {
                    results.append(track)
                    if results.count >= 50 { break }
                }
            }
            return results
        }
        let found = await withTaskCancellationHandler {
            await search.value
        } onCancel: {
            search.cancel()
        }
        guard !Task.isCancelled else { return }
        matchingTracks = found
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Auto-DJ Mode", selection: $workspaceMode) {
                    ForEach(AutoDJWorkspaceMode.allCases) { mode in
                        Text(LocalizedStringKey(mode.rawValue)).tag(mode)
                    }
                }
                .segmentsOrMenu()
                .controlSize(.small)

                Spacer()

                AutoDJHeaderControl()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(palette.surface)

            Divider()

            switch workspaceMode {
            case .seed:
                HSplitView {
                    leftSidebarPane
                        .frame(minWidth: 230, idealWidth: 245, maxWidth: 290)

                    rightPreviewPane
                        .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
                }
            case .mixer:
                WeightedPlaylistMixerView()
            }
        }
        .background(palette.background)
        .onAppear {
            refreshCachedAggregates()
            if selectedSeedTrackID == nil {
                selectedSeedTrackID = appState.selectedTracks.first?.id ?? appState.currentTrack?.id ?? appState.allTracks.first?.id
            }
        }
        .onChange(of: appState.allTracks.count) { _ in
            refreshCachedAggregates()
        }
        .onChange(of: selectedCategory) { _ in
            seedFilterQuery = ""
        }
        .onChange(of: activeSeed) { _ in
            if !previewTracks.isEmpty || previewTask != nil {
                regeneratePreview()
            }
        }
        .task(id: trackSearch) {
            await refreshMatchingTracks()
        }
        .onDisappear {
            cacheTask?.cancel()
            previewTask?.cancel()
            previewTask = nil
        }
    }

    // MARK: - Left Sidebar

    private var leftSidebarPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Seed Mode List
            List(selection: $selectedCategory) {
                Section("Auto-DJ Seeds") {
                    seedModeRow(.neverPlayed, count: neverPlayedCount)
                    seedModeRow(.forgottenFavorites, count: forgottenFavoritesCount)
                    seedModeRow(.hiResDiscovery, count: hiResDiscoveryCount)
                    seedModeRow(.track, count: nil)
                    seedModeRow(.artist, count: cachedArtists.isEmpty ? nil : cachedArtists.count)
                    seedModeRow(.album, count: cachedAlbums.isEmpty ? nil : cachedAlbums.count)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(palette.surface)
            .frame(height: 196)

            Divider()

            // Conditional Seed Selector (capped to top 50 filtered matches)
            if selectedCategory == .track || selectedCategory == .artist || selectedCategory == .album {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField(seedFilterPlaceholder, text: $seedFilterQuery)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)

                        if selectedCategory == .track,
                           let current = appState.selectedTracks.first ?? appState.currentTrack {
                            Button("Current") {
                                selectedSeedTrackID = current.id
                                regeneratePreview()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            switch selectedCategory {
                            case .track:
                                ForEach(filteredTrackSuggestions) { track in
                                    let isSel = (selectedSeedTrackID == track.id)
                                    Button {
                                        selectedSeedTrackID = track.id
                                    } label: {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(track.displayTitle)
                                                .font(.caption.weight(isSel ? .semibold : .regular))
                                                .foregroundStyle(isSel ? palette.accent : palette.ink)
                                                .lineLimit(1)
                                            Text(track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)
                                                .font(.caption2)
                                                .foregroundStyle(palette.secondaryInk)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(isSel ? palette.selectionBackground : Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(isSel ? .isSelected : [])
                                    Divider()
                                }

                            case .artist:
                                ForEach(filteredArtistSuggestions, id: \.self) { artist in
                                    let isSel = (selectedArtist == artist)
                                    Button {
                                        selectedArtist = artist
                                    } label: {
                                        Text(artist)
                                            .font(.caption.weight(isSel ? .semibold : .regular))
                                            .foregroundStyle(isSel ? palette.accent : palette.ink)
                                            .lineLimit(1)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(isSel ? palette.selectionBackground : Color.clear)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(isSel ? .isSelected : [])
                                    Divider()
                                }

                            case .album:
                                ForEach(filteredAlbumSuggestions) { alb in
                                    let isSel = (selectedAlbumID == alb.id)
                                    Button {
                                        selectedAlbumID = alb.id
                                    } label: {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(GroupedNames.shown(alb.album))
                                                .font(.caption.weight(isSel ? .semibold : .regular))
                                                .foregroundStyle(isSel ? palette.accent : palette.ink)
                                                .lineLimit(1)
                                            Text(GroupedNames.shown(alb.albumArtist))
                                                .font(.caption2)
                                                .foregroundStyle(palette.secondaryInk)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(isSel ? palette.selectionBackground : Color.clear)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(isSel ? .isSelected : [])
                                    Divider()
                                }

                            default:
                                EmptyView()
                            }
                        }
                    }
                    .background(palette.background)
                    .overlay(
                        RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: SKTokens.hairlineWidth())
                    )
                    .clipShape(RoundedRectangle(cornerRadius: SKTokens.controlRadius, style: .continuous))
                }
                .padding(10)
                .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }

            Divider()

            // Mix Length & Actions
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Length")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                    Text("\(mixLength) tracks")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.ink)
                }

                Slider(
                    value: Binding(
                        get: { Double(mixLength) },
                        set: { mixLength = Int(clamped: $0.rounded()) }
                    ),
                    in: 10...100,
                    step: 5
                )
                .controlSize(.small)
                .accessibilityLabel("Mix length")
                .accessibilityValue("\(mixLength) tracks")

                HStack(spacing: 6) {
                    Button("Preview") {
                        regeneratePreview()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(activeSeed == nil)

                    Button("Play Mix") {
                        guard let seed = activeSeed else { return }
                        Task { await appState.startAutoDJ(seed: seed, count: mixLength) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .disabled(activeSeed == nil)
                }
            }
            .padding(10)
        }
        .background(palette.surface)
    }

    private var seedFilterPlaceholder: String {
        switch selectedCategory {
        case .track: return String(localized: "Filter tracks (top 50)…")
        case .artist: return String(localized: "Filter artists (top 50)…")
        case .album: return String(localized: "Filter albums (top 50)…")
        default: return String(localized: "Filter…")
        }
    }

    private func seedModeRow(_ category: SeedCategory, count: Int?) -> some View {
        HStack {
            Text(LocalizedStringKey(category.rawValue))
                .font(.caption)
                .lineLimit(1)
            Spacer()
            if let count {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .tag(category)
    }

    // MARK: - Right Preview Pane

    private var rightPreviewPane: some View {
        let totalDuration = previewTracks.reduce(0.0) { $0 + $1.effectiveDurationSeconds }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(activeSeedSummary)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if !previewTracks.isEmpty {
                    Text("\(countText(previewTracks.count, "track")) · \(WorkbenchFormatters.duration(totalDuration))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }
                Spacer()

                if !previewTracks.isEmpty {
                    Button("Refresh") {
                        regeneratePreview()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Play") {
                        Task {
                            // A mix for a newly picked seed may still be on its way.
                            await previewTask?.value
                            guard !previewTracks.isEmpty else { return }
                            await appState.playTracks(previewTracks, startAt: 0)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.buttonTint)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if previewTracks.isEmpty {
                VStack(spacing: 6) {
                    Text("No Mix Preview")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Select a seed on the left and click Preview or Play Mix.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(previewTracks.enumerated()), id: \.element.id) { idx, track in
                        HStack(spacing: 8) {
                            Text("\(idx + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 24, alignment: .trailing)

                            CachedArtworkView(
                                hash: track.artworkHash,
                                fallbackPath: track.filePath,
                                size: 28,
                                cornerRadius: 3
                            )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.displayTitle)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text("\(track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay)\(track.album.isEmpty ? "" : " · \(track.album)")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            if !track.genreDisplay.isEmpty {
                                Text(track.genreDisplay)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }

                            AudioFormatPill(track: track)

                            Text(WorkbenchFormatters.duration(track.effectiveDurationSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            Task { await appState.playTracks(previewTracks, startAt: idx) }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAction(named: "Play") {
                            Task { await appState.playTracks(previewTracks, startAt: idx) }
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .background(palette.surface)
            }
        }
    }

    // MARK: - Cached Aggregates & Mix Generation

    private func refreshCachedAggregates() {
        cacheTask?.cancel()
        let snapshot = appState.allTracks
        let preferredArtist = appState.selectedTracks.first?.primaryArtist ?? ""

        cacheTask = Task.detached(priority: .userInitiated) {
            var neverPlayed = 0
            var forgottenFavs = 0
            var hiRes = 0
            var artistSet = Set<String>()

            for t in snapshot {
                if !t.isOffline && !t.isCorrupt {
                    if t.playCount == 0 { neverPlayed += 1 }
                    if t.rating >= 60 || t.playCount >= 5 || t.isLoved { forgottenFavs += 1 }
                    if t.computedIsHiRes || t.isLossless || t.format.isLossless { hiRes += 1 }
                }
                for a in t.artists {
                    let trimmed = a.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { artistSet.insert(trimmed) }
                }
                for aa in t.albumArtists {
                    let trimmed = aa.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { artistSet.insert(trimmed) }
                }
            }

            let finalNeverPlayed = neverPlayed
            let finalForgottenFavs = forgottenFavs
            let finalHiRes = hiRes
            let sortedArtists = artistSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let builtAlbums = LibraryDatabase.buildAlbums(from: snapshot)
            guard !Task.isCancelled else { return }

            await MainActor.run {
                neverPlayedCount = finalNeverPlayed
                forgottenFavoritesCount = finalForgottenFavs
                hiResDiscoveryCount = finalHiRes
                cachedArtists = sortedArtists
                cachedAlbums = builtAlbums
                if selectedArtist.isEmpty {
                    selectedArtist = preferredArtist.isEmpty ? (sortedArtists.first ?? "") : preferredArtist
                }
                if selectedAlbumID.isEmpty {
                    selectedAlbumID = builtAlbums.first?.id ?? ""
                }
            }
        }
    }

    private func regeneratePreview() {
        previewTask?.cancel()
        previewTask = nil
        guard let seed = activeSeed else {
            previewTracks = []
            return
        }
        let recent = Set(appState.playHistory.prefix(20).map(\.trackID))
        let engine = appState.autoDJEngine
        let librarySnapshot = appState.allTracks
        let targetCount = mixLength
        previewTask = Task {
            let generated = await Task.detached(priority: .userInitiated) {
                engine.generateMix(
                    seed: seed,
                    library: librarySnapshot,
                    count: targetCount,
                    recentHistoryTrackIDs: recent
                )
            }.value
            guard !Task.isCancelled else { return }
            previewTracks = generated
            previewTask = nil
        }
    }
}

// MARK: - PlayQueueView

public struct PlayQueueView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.skPalette) private var palette
    @Environment(\.skTextSize) private var textSize

    private enum QueueTab: String, CaseIterable, Identifiable {
        case upNext = "Up Next"
        case history = "History"

        var id: String { rawValue }
    }

    @State private var activeTab: QueueTab = .upNext
    @StateObject private var queueLength = QueueLength()
    @State private var showSavePlaylistPopover: Bool = false
    @State private var showSaveSessionPopover: Bool = false
    @State private var showClearQueueConfirmation: Bool = false
    @State private var newPlaylistName: String = ""
    @State private var newSessionName: String = ""
    @State private var jumpTask: Task<Void, Never>?

    public init() {}

    private var upcomingQueueCount: Int {
        let total = appState.queueTrackIDs.count
        guard total > 0 else { return 0 }
        if let cur = appState.queueCurrentIndex {
            return max(0, total - cur - 1)
        }
        return total
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            switch activeTab {
            case .upNext:
                upNextTab
            case .history:
                historyTab
            }
        }
        .background(palette.background)
        .onAppear {
            countQueueLength(of: appState.queueTrackIDs)
            if appState.takeListeningJournalRequest() { activeTab = .history }
            Task { await appState.refreshSavedListeningSessions() }
        }
        .onDisappear {
            jumpTask?.cancel()
            jumpTask = nil
            queueLength.stop()
        }
        .onChange(of: appState.openListeningJournalNonce) { _, _ in
            if appState.takeListeningJournalRequest() { activeTab = .history }
        }
        .onChange(of: appState.queueMutationRevision) { _, _ in
            countQueueLength(of: appState.queueTrackIDs)
        }
        .onChange(of: appState.queueTracksHydrationRevision) { _, _ in
            countQueueLength(of: appState.queueTrackIDs)
        }
        .onChange(of: appState.libraryDataRevision) { _, _ in
            countQueueLength(of: appState.queueTrackIDs, songsChanged: true)
        }
        .alert("Clear Play Queue?", isPresented: $showClearQueueConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Queue", role: .destructive) {
                appState.clearQueue()
            }
        } message: {
            Text("Remove \(countText(appState.queueTrackIDs.count, "track")) from Up Next?")
        }
    }

    private func countQueueLength(of trackIDs: [UUID], songsChanged: Bool = false) {
        queueLength.count(
            trackIDs,
            loaded: [appState.tracksByID, appState.queueTracksByID, appState.scratchTracksByID, appState.resolvedTrackCache],
            database: appState.database,
            songsChanged: songsChanged
        )
    }

    private func jumpToQueueIndexGuarded(_ index: Int) {
        jumpTask?.cancel()
        jumpTask = Task {
            guard !Task.isCancelled else { return }
            await appState.jumpToQueueIndex(index)
        }
    }

    private func commitSaveSession() {
        let trimmed = newSessionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        showSaveSessionPopover = false
        Task { _ = await appState.saveCurrentQueueAsSession(name: trimmed) }
    }

    private func commitSavePlaylist() {
        let trimmed = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        showSavePlaylistPopover = false
        Task { await appState.saveQueueAsPlaylist(name: trimmed) }
    }

    private var headerBar: some View {
        RowOrStack(spacing: 12) {
            queueTitle
            queueModes.measuredOnce()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .measuredOnce()
    }

    /// A long queue is still being added up for a moment.
    private var queueLengthText: String {
        guard let seconds = queueLength.seconds else { return "…" }
        return WorkbenchFormatters.duration(seconds)
    }

    private var queueTitle: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(activeTab == .upNext ? "Play Queue" : "Listening History")
                .font(.subheadline.weight(.semibold))
            Text(activeTab == .upNext
                 ? String(localized: "\(upcomingQueueCount) upcoming · \(countText(appState.queueTrackIDs.count, "total track")) · \(queueLengthText)")
                 : countText(appState.playHistory.count, "event"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }

    private var queueModes: some View {
        HStack(spacing: 12) {
            if activeTab == .upNext {
                AutoDJHeaderControl()
            }

            Picker("View", selection: $activeTab) {
                ForEach(QueueTab.allCases) { tab in
                    Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                }
            }
            .segmentsOrMenu()
            .controlSize(.small)
        }
    }

    // MARK: - Up Next Queue Tab

    private var queueStops: some View {
        HStack(spacing: 10) {
            Toggle("Stop After Current", isOn: $appState.stopAfterCurrent)
                .accentCheckbox()
                .font(.caption)
                .disabled(appState.currentTrack == nil)

            Toggle("Stop After Album", isOn: $appState.stopAfterCurrentAlbum)
                .accentCheckbox()
                .font(.caption)
                .disabled(appState.currentTrack == nil)
        }
    }

    private var queueActions: some View {
        HStack(spacing: 10) {
            if appState.canUndoQueueMutation || appState.canRedoQueueMutation {
                HStack(spacing: 4) {
                    Button {
                        Task { _ = await appState.undoQueueMutation() }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!appState.canUndoQueueMutation)
                    .help(appState.lastQueueUndoActionName.map { String(localized: "Undo \($0)") } ?? String(localized: "Undo Queue Edit"))
                    .accessibilityLabel("Undo queue edit")

                    Button {
                        Task { _ = await appState.redoQueueMutation() }
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!appState.canRedoQueueMutation)
                    .help("Redo Queue Edit")
                    .accessibilityLabel("Redo queue edit")
                }
            }

            Menu {
                Button("Save Current Session…") {
                    newSessionName = String(localized: "Session \(WorkbenchFormatters.shortDateTime(Date()))")
                    showSaveSessionPopover = true
                }
                .disabled(appState.queueTrackIDs.isEmpty)

                if !appState.savedListeningSessions.isEmpty {
                    Divider()
                    ForEach(appState.savedListeningSessions) { session in
                        Menu("\(session.name) (\(session.trackIDs.count))") {
                            Button("Restore & Play") {
                                Task { _ = await appState.restoreListeningSession(id: session.id, autoPlay: true) }
                            }
                            Button("Restore Paused") {
                                Task { _ = await appState.restoreListeningSession(id: session.id, autoPlay: false) }
                            }
                            Divider()
                            Button("Delete Session", role: .destructive) {
                                Task { await appState.deleteListeningSession(id: session.id) }
                            }
                        }
                    }
                }
            } label: {
                Label(
                    appState.savedListeningSessions.isEmpty
                        ? "Sessions"
                        : "Sessions (\(appState.savedListeningSessions.count))",
                    systemImage: "rectangle.stack"
                )
            }
            .controlSize(.small)
            .popover(isPresented: $showSaveSessionPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Save Listening Session")
                        .font(.subheadline.weight(.semibold))
                    Text("Preserves your exact queue order, active track, and playhead position.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Session Name", text: $newSessionName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 230)
                        .onSubmit { commitSaveSession() }
                    HStack {
                        Spacer()
                        Button("Cancel") { showSaveSessionPopover = false }
                            .controlSize(.small)
                            .keyboardShortcut(.cancelAction)
                        Button("Save Session") {
                            commitSaveSession()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .keyboardShortcut(.defaultAction)
                        .disabled(newSessionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(12)
                .skThemedPresentation(appState: appState)
            }

            Button("Save as Playlist…") {
                newPlaylistName = String(localized: "Queue \(WorkbenchFormatters.shortDateTime(Date()))")
                showSavePlaylistPopover = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(appState.queueTrackIDs.isEmpty)
            .popover(isPresented: $showSavePlaylistPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Save Queue as Playlist")
                        .font(.subheadline.weight(.semibold))
                    TextField("Playlist Name", text: $newPlaylistName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                        .onSubmit { commitSavePlaylist() }
                    HStack {
                        Spacer()
                        Button("Cancel") { showSavePlaylistPopover = false }
                            .controlSize(.small)
                            .keyboardShortcut(.cancelAction)
                        Button("Save") {
                            commitSavePlaylist()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonTint)
                        .controlSize(.small)
                        .keyboardShortcut(.defaultAction)
                        .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(12)
                .skThemedPresentation(appState: appState)
            }

            Button("Clear", role: .destructive) {
                if appState.queueTrackIDs.count > 1 {
                    showClearQueueConfirmation = true
                } else {
                    appState.clearQueue()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(appState.queueTrackIDs.isEmpty)
        }
    }

    private var upNextTab: some View {
        VStack(spacing: 0) {
            RowOrStack(spacing: 10) {
                queueStops.measuredOnce()
                queueActions.measuredOnce()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .measuredOnce()
            .background(palette.surface)

            Divider()

            if appState.queueTrackIDs.count >= 2 {
                FlowStripView()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                Divider()
            }

            if appState.queueTrackIDs.isEmpty {
                VStack(spacing: 6) {
                    Text("Queue Is Empty")
                        .font(SKTokens.bodyFont(appState.preferences.textSize).weight(.semibold))
                        .foregroundStyle(palette.ink)
                    Text("Play any track, album, playlist, or Auto-DJ mix to populate the queue.")
                        .font(SKTokens.bodyFont(appState.preferences.textSize))
                        .foregroundStyle(palette.secondaryInk)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PlayQueueTableRepresentable(
                    appState: appState,
                    queueMutationRevision: appState.queueMutationRevision,
                    queueCount: appState.queueTrackIDs.count,
                    queuePlayingIndex: appState.queuePlayingIndex,
                    playbackStatus: appState.playbackStatus,
                    stopAfterTrackID: appState.stopAfterTrackID,
                    hydratedTracksRevision: appState.queueTracksHydrationRevision,
                    libraryDataRevision: appState.libraryDataRevision,
                    artworkRevision: appState.artworkCacheRevision,
                    palette: palette,
                    textSize: textSize,
                    onPlayRow: { idx in jumpToQueueIndexGuarded(idx) }
                )
            }
        }
        .onDrop(of: DroppedSongs.songAndFileTypes, isTargeted: nil) { appState.queueDropped($0) }
    }

    // MARK: - Listening History Tab (Wave 8C Listening Journal)

    private var historyTab: some View {
        ListeningJournalView()
    }
}

// MARK: - Native Virtualized Play Queue Table (O(1) mount/teardown for 50k+ queues)

private extension NSPasteboard.PasteboardType {
    static let sonoKeepQueueRowIndex = NSPasteboard.PasteboardType("audio.sonokeep.queue-row-index")
}

private struct PlayQueueTableRepresentable: NSViewRepresentable {
    let appState: AppState
    let queueMutationRevision: UInt64
    let queueCount: Int
    let queuePlayingIndex: Int?
    let playbackStatus: PlaybackStatus
    let stopAfterTrackID: UUID?
    let hydratedTracksRevision: UInt64
    let libraryDataRevision: Int
    let artworkRevision: Int
    let palette: SKTokens.Palette
    let textSize: SKTextSize
    let onPlayRow: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState, onPlayRow: onPlayRow)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = palette.surfaceNSColor

        let tableView = QueueNSTableView()
        tableView.style = .inset
        tableView.headerView = nil
        tableView.rowHeight = 38
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.focusRingType = .none

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("queue-row"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let coordinator = context.coordinator
        coordinator.tableView = tableView
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.target = coordinator
        tableView.doubleAction = #selector(Coordinator.handleDoubleClick(_:))
        tableView.registerForDraggedTypes([.sonoKeepQueueRowIndex, .sonoKeepTrackID, .fileURL, .string])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)

        tableView.onReturnKey = { [weak coordinator] in
            coordinator?.playSelectedRow()
        }
        tableView.onDeleteKey = { [weak coordinator] in
            coordinator?.removeSelectedRow()
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = coordinator
        tableView.menu = menu

        scrollView.documentView = tableView
        coordinator.applyUpdate(
            appState: appState,
            queueMutationRevision: queueMutationRevision,
            queueCount: queueCount,
            queuePlayingIndex: queuePlayingIndex,
            playbackStatus: playbackStatus,
            stopAfterTrackID: stopAfterTrackID,
            hydratedTracksRevision: hydratedTracksRevision,
            libraryDataRevision: libraryDataRevision,
            artworkRevision: artworkRevision,
            palette: palette,
            textSize: textSize,
            scrollView: scrollView,
            onPlayRow: onPlayRow
        )
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.applyUpdate(
            appState: appState,
            queueMutationRevision: queueMutationRevision,
            queueCount: queueCount,
            queuePlayingIndex: queuePlayingIndex,
            playbackStatus: playbackStatus,
            stopAfterTrackID: stopAfterTrackID,
            hydratedTracksRevision: hydratedTracksRevision,
            libraryDataRevision: libraryDataRevision,
            artworkRevision: artworkRevision,
            palette: palette,
            textSize: textSize,
            scrollView: nsView,
            onPlayRow: onPlayRow
        )
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.cleanup()
    }

    private final class QueueNSTableView: NSTableView {
        var onReturnKey: (() -> Void)?
        var onDeleteKey: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 36, 76: // Return / Enter
                if selectedRow >= 0 {
                    onReturnKey?()
                    return
                }
            case 51, 117: // Delete / Forward Delete
                if selectedRow >= 0 {
                    onDeleteKey?()
                    return
                }
            default:
                break
            }
            super.keyDown(with: event)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private static let cellIdentifier = NSUserInterfaceItemIdentifier("PlayQueueRowCell")

        var appState: AppState
        var onPlayRow: (Int) -> Void
        weak var tableView: NSTableView?

        private var hasLoadedOnce = false
        private var lastQueueRevision: UInt64 = 0
        private var lastQueueCount: Int = 0
        private var lastPlayingIndex: Int? = nil
        private var lastPlaybackStatus: PlaybackStatus = .stopped
        private var lastStopAfterTrackID: UUID? = nil
        private var lastHydratedTracksRevision: UInt64 = 0
        private var lastLibraryRevision: Int = 0
        private var lastArtworkRevision: Int = 0
        private var palette: SKTokens.Palette = SKTokens.palette(for: .studio)
        private var textSize: SKTextSize = .standard

        private var selectedPlace: (index: Int, trackID: UUID)? = nil
        private var isSyncingSelection = false
        private var requestedHydrationBlocks: Set<Int> = []
        private var menuTargetRow: Int? = nil
        private var menuTargetTrack: Track? = nil
        private var menuPlaylists: [ManualPlaylist] = []

        init(appState: AppState, onPlayRow: @escaping (Int) -> Void) {
            self.appState = appState
            self.onPlayRow = onPlayRow
        }

        func cleanup() {
            tableView?.enumerateAvailableRowViews { rowView, _ in
                if let cell = rowView.view(atColumn: 0) as? QueueRowCellView {
                    cell.cancelArtworkLoad()
                }
            }
            requestedHydrationBlocks.removeAll()
        }

        func applyUpdate(
            appState: AppState,
            queueMutationRevision: UInt64,
            queueCount: Int,
            queuePlayingIndex: Int?,
            playbackStatus: PlaybackStatus,
            stopAfterTrackID: UUID?,
            hydratedTracksRevision: UInt64,
            libraryDataRevision: Int,
            artworkRevision: Int,
            palette: SKTokens.Palette,
            textSize: SKTextSize,
            scrollView: NSScrollView,
            onPlayRow: @escaping (Int) -> Void
        ) {
            self.appState = appState
            self.onPlayRow = onPlayRow

            let paletteChanged = !hasLoadedOnce
                || self.palette.resolved != palette.resolved
                || self.palette.preset != palette.preset
                || self.palette.accentColor != palette.accentColor
            let textSizeChanged = !hasLoadedOnce || self.textSize != textSize
            let queueChanged = !hasLoadedOnce || lastQueueRevision != queueMutationRevision || lastQueueCount != queueCount
            let playingChanged = lastPlayingIndex != queuePlayingIndex || lastPlaybackStatus != playbackStatus
            let stopAfterChanged = lastStopAfterTrackID != stopAfterTrackID
            let hydrationChanged = lastHydratedTracksRevision != hydratedTracksRevision
            let dataChanged = hydrationChanged
                || lastLibraryRevision != libraryDataRevision
                || lastArtworkRevision != artworkRevision

            let oldPlayingIndex = lastPlayingIndex
            self.palette = palette
            self.textSize = textSize
            self.lastQueueRevision = queueMutationRevision
            self.lastQueueCount = queueCount
            self.lastPlayingIndex = queuePlayingIndex
            self.lastPlaybackStatus = playbackStatus
            self.lastStopAfterTrackID = stopAfterTrackID
            self.lastHydratedTracksRevision = hydratedTracksRevision
            self.lastLibraryRevision = libraryDataRevision
            self.lastArtworkRevision = artworkRevision
            self.hasLoadedOnce = true

            if paletteChanged {
                let bg = palette.surfaceNSColor
                if scrollView.backgroundColor != bg {
                    scrollView.backgroundColor = bg
                }
            }

            guard let tableView else { return }

            if queueChanged {
                requestedHydrationBlocks.removeAll()
                tableView.reloadData()
                restoreSelection(in: tableView)
            } else if paletteChanged || textSizeChanged || dataChanged || stopAfterChanged {
                if hydrationChanged {
                    requestedHydrationBlocks.removeAll()
                }
                reloadVisibleRows(in: tableView)
            } else if playingChanged {
                var rowsToReload = IndexSet()
                if let oldPlayingIndex, oldPlayingIndex >= 0, oldPlayingIndex < queueCount {
                    rowsToReload.insert(oldPlayingIndex)
                }
                if let queuePlayingIndex, queuePlayingIndex >= 0, queuePlayingIndex < queueCount {
                    rowsToReload.insert(queuePlayingIndex)
                }
                if !rowsToReload.isEmpty {
                    tableView.reloadData(forRowIndexes: rowsToReload, columnIndexes: IndexSet(integer: 0))
                }
            }
        }

        private func reloadVisibleRows(in tableView: NSTableView) {
            let visible = tableView.rows(in: tableView.visibleRect)
            guard visible.length > 0 else { return }
            let lower = max(0, visible.location)
            let upper = min(tableView.numberOfRows, visible.location + visible.length)
            guard lower < upper else { return }
            tableView.reloadData(forRowIndexes: IndexSet(integersIn: lower..<upper), columnIndexes: IndexSet(integer: 0))
        }

        private func restoreSelection(in tableView: NSTableView) {
            guard let (oldIndex, trackID) = selectedPlace else { return }
            let queue = appState.queueTrackIDs
            let resolvedIndex: Int?
            if queue.indices.contains(oldIndex), queue[oldIndex] == trackID {
                resolvedIndex = oldIndex
            } else {
                // Search nearby first to avoid scanning 50,000 items on small moves/removals.
                var best: Int? = nil
                let radius = min(queue.count, 512)
                let lo = max(0, oldIndex - radius)
                let hi = min(queue.count, oldIndex + radius)
                for idx in lo..<hi where queue[idx] == trackID {
                    if let curBest = best {
                        if abs(idx - oldIndex) < abs(curBest - oldIndex) { best = idx }
                    } else {
                        best = idx
                    }
                }
                if best == nil, queue.count <= 4_000 {
                    for idx in queue.indices where queue[idx] == trackID {
                        if let curBest = best {
                            if abs(idx - oldIndex) < abs(curBest - oldIndex) { best = idx }
                        } else {
                            best = idx
                        }
                    }
                }
                resolvedIndex = best
            }
            isSyncingSelection = true
            defer { isSyncingSelection = false }
            if let resolvedIndex {
                selectedPlace = (resolvedIndex, trackID)
                if tableView.selectedRow != resolvedIndex {
                    tableView.selectRowIndexes(IndexSet(integer: resolvedIndex), byExtendingSelection: false)
                }
            } else {
                selectedPlace = nil
                if tableView.selectedRow >= 0 {
                    tableView.deselectAll(nil)
                }
            }
        }

        // MARK: - Actions & Keyboard

        @objc func handleDoubleClick(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0, row < appState.queueTrackIDs.count else { return }
            onPlayRow(row)
        }

        func playSelectedRow() {
            guard let row = tableView?.selectedRow, row >= 0, row < appState.queueTrackIDs.count else { return }
            onPlayRow(row)
        }

        func removeSelectedRow() {
            guard let tableView else { return }
            let row = tableView.selectedRow
            let queue = appState.queueTrackIDs
            guard row >= 0, row < queue.count else { return }
            let nextIndex = (row + 1 < queue.count) ? row + 1 : row - 1
            if queue.indices.contains(nextIndex) {
                let targetAfterRemoval = nextIndex > row ? nextIndex - 1 : nextIndex
                selectedPlace = (targetAfterRemoval, queue[nextIndex])
            } else {
                selectedPlace = nil
            }
            appState.removeQueueItem(at: row)
        }

        private func scheduleHydrationIfNeeded(for row: Int) {
            let block = row / 100
            guard requestedHydrationBlocks.insert(block).inserted else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.appState.scheduleQueueTracksHydration(around: row)
            }
        }

        // MARK: - NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            appState.queueTrackIDs.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let queue = appState.queueTrackIDs
            guard queue.indices.contains(row) else { return nil }
            let trackID = queue[row]
            let track = appState.queuedTrack(for: trackID)
            if track == nil {
                scheduleHydrationIfNeeded(for: row)
            }

            let cell: QueueRowCellView
            if let reused = tableView.makeView(withIdentifier: Self.cellIdentifier, owner: self) as? QueueRowCellView {
                cell = reused
            } else {
                cell = QueueRowCellView(identifier: Self.cellIdentifier)
            }

            let isCurrent = appState.queuePlayingIndex == row
            let indexWidth = max(24, CGFloat(String(queue.count).count) * 8)
            let displayScale = tableView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

            cell.configure(
                rowIndex: row,
                indexColumnWidth: indexWidth,
                track: track,
                isCurrent: isCurrent,
                isPlaying: appState.playbackStatus == .playing,
                isStopAfter: track != nil && appState.stopAfterTrackID == trackID,
                palette: palette,
                artworkCache: appState.artworkCache,
                database: appState.database,
                artworkRevision: appState.artworkCacheRevision,
                displayScale: displayScale,
                onRemove: { [weak self] idx in
                    guard let self, self.appState.queueTrackIDs.indices.contains(idx) else { return }
                    self.appState.removeQueueItem(at: idx)
                }
            )
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let tableView else { return }
            let row = tableView.selectedRow
            let queue = appState.queueTrackIDs
            if queue.indices.contains(row) {
                selectedPlace = (row, queue[row])
            } else {
                selectedPlace = nil
            }
        }

        // MARK: - Drag & Drop Reorder + External Drop

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            let item = NSPasteboardItem()
            item.setString(String(row), forType: .sonoKeepQueueRowIndex)
            return item
        }

        func tableView(
            _ tableView: NSTableView,
            validateDrop info: NSDraggingInfo,
            proposedRow row: Int,
            proposedDropOperation dropOperation: NSTableView.DropOperation
        ) -> NSDragOperation {
            tableView.setDropRow(row, dropOperation: .above)
            let types = info.draggingPasteboard.types ?? []
            if types.contains(.sonoKeepQueueRowIndex) {
                return .move
            }
            if types.contains(.sonoKeepTrackID) || types.contains(.fileURL) || types.contains(.string) {
                return .copy
            }
            return []
        }

        func tableView(
            _ tableView: NSTableView,
            acceptDrop info: NSDraggingInfo,
            row: Int,
            dropOperation: NSTableView.DropOperation
        ) -> Bool {
            let pasteboard = info.draggingPasteboard
            if let items = pasteboard.pasteboardItems {
                var sourceIndices = IndexSet()
                for item in items {
                    if let raw = item.string(forType: .sonoKeepQueueRowIndex), let idx = Int(raw) {
                        sourceIndices.insert(idx)
                    }
                }
                if !sourceIndices.isEmpty {
                    let count = appState.queueTrackIDs.count
                    guard QueueRow.canMove(sourceIndices, to: row, in: count) else { return false }
                    appState.moveQueueItems(from: sourceIndices, to: row)
                    return true
                }
            }

            var songIDs: [UUID] = []
            var fileURLs: [URL] = []
            var albumSpecs: [(title: String, artist: String)] = []
            for item in pasteboard.pasteboardItems ?? [] {
                if let text = item.string(forType: .sonoKeepTrackID),
                   let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    songIDs.append(id)
                } else if let urlStr = item.string(forType: .fileURL),
                          let url = URL(string: urlStr) {
                    fileURLs.append(url)
                } else if let text = item.string(forType: .string) {
                    if let album = AlbumDragPayload.album(in: text) {
                        albumSpecs.append(album)
                    } else {
                        songIDs += text.components(separatedBy: .newlines)
                            .compactMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespaces)) }
                    }
                }
            }
            guard !songIDs.isEmpty || !fileURLs.isEmpty || !albumSpecs.isEmpty else { return false }
            let state = appState
            Task { @MainActor in
                var resolvedIDs = songIDs
                for spec in albumSpecs {
                    resolvedIDs += await state.fetchTracksForAlbum(album: spec.title, albumArtist: spec.artist).map(\.id)
                }
                let tracks = await state.resolveFullTracks(ids: resolvedIDs)
                if !tracks.isEmpty { state.appendToQueue(tracks) }
                if !fileURLs.isEmpty { await state.importDroppedURLsToQueue(fileURLs) }
            }
            return true
        }

        // MARK: - Context Menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }
            let clicked = tableView.clickedRow
            let idx = clicked >= 0 ? clicked : tableView.selectedRow
            let queue = appState.queueTrackIDs
            guard queue.indices.contains(idx) else { return }

            let trackID = queue[idx]
            let track = appState.queuedTrack(for: trackID)
            menuTargetRow = idx
            menuTargetTrack = track
            menuPlaylists = appState.manualPlaylists

            let playItem = NSMenuItem(title: String(localized: "Play Now"), action: #selector(menuPlayNow), keyEquivalent: "")
            playItem.target = self
            menu.addItem(playItem)

            menu.addItem(.separator())

            let moveUpItem = NSMenuItem(title: String(localized: "Move Up"), action: #selector(menuMoveUp), keyEquivalent: "")
            moveUpItem.target = self
            moveUpItem.isEnabled = idx > 0
            menu.addItem(moveUpItem)

            let moveDownItem = NSMenuItem(title: String(localized: "Move Down"), action: #selector(menuMoveDown), keyEquivalent: "")
            moveDownItem.target = self
            moveDownItem.isEnabled = idx + 1 < queue.count
            menu.addItem(moveDownItem)

            menu.addItem(.separator())

            let stopTitle = appState.stopAfterTrackID == trackID
                ? String(localized: "Clear Stop After This Track")
                : String(localized: "Stop After This Track")
            let stopItem = NSMenuItem(title: stopTitle, action: #selector(menuToggleStopAfter), keyEquivalent: "")
            stopItem.target = self
            menu.addItem(stopItem)

            menu.addItem(.separator())

            if let track {
                let addSubmenu = NSMenu()
                for (pIdx, playlist) in menuPlaylists.enumerated() {
                    let item = NSMenuItem(title: playlist.name, action: #selector(menuAddToPlaylist(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = pIdx
                    addSubmenu.addItem(item)
                }
                if !menuPlaylists.isEmpty {
                    addSubmenu.addItem(.separator())
                }
                let newPlaylistItem = NSMenuItem(
                    title: String(localized: "New Playlist from Selection"),
                    action: #selector(menuNewPlaylistFromTrack),
                    keyEquivalent: ""
                )
                newPlaylistItem.target = self
                addSubmenu.addItem(newPlaylistItem)

                let addParent = NSMenuItem(title: String(localized: "Add to Playlist"), action: nil, keyEquivalent: "")
                addParent.submenu = addSubmenu
                menu.addItem(addParent)

                let holding = menuPlaylists.enumerated().filter { $0.element.trackIDs.contains(track.id) }
                if !holding.isEmpty {
                    let showSubmenu = NSMenu()
                    for (pIdx, playlist) in holding {
                        let item = NSMenuItem(title: playlist.name, action: #selector(menuShowInPlaylist(_:)), keyEquivalent: "")
                        item.target = self
                        item.tag = pIdx
                        showSubmenu.addItem(item)
                    }
                    let showParent = NSMenuItem(title: String(localized: "Show in Playlists"), action: nil, keyEquivalent: "")
                    showParent.submenu = showSubmenu
                    menu.addItem(showParent)
                }

                menu.addItem(.separator())

                if !track.album.isEmpty {
                    let goAlbum = NSMenuItem(title: String(localized: "Go to Album"), action: #selector(menuGoToAlbum), keyEquivalent: "")
                    goAlbum.target = self
                    menu.addItem(goAlbum)
                }
                let artist = SongPlacesMenu.artist(of: track)
                if !artist.isEmpty {
                    let goArtist = NSMenuItem(title: String(localized: "Go to Artist"), action: #selector(menuGoToArtist), keyEquivalent: "")
                    goArtist.target = self
                    menu.addItem(goArtist)
                }

                menu.addItem(.separator())

                let revealItem = NSMenuItem(title: String(localized: "Reveal in Finder"), action: #selector(menuRevealInFinder), keyEquivalent: "")
                revealItem.target = self
                revealItem.isEnabled = !track.isOffline && !track.filePath.isEmpty
                menu.addItem(revealItem)

                menu.addItem(.separator())
            }

            let removeItem = NSMenuItem(title: String(localized: "Remove from Queue"), action: #selector(menuRemoveFromQueue), keyEquivalent: "")
            removeItem.target = self
            menu.addItem(removeItem)
        }

        @objc private func menuPlayNow() {
            guard let idx = menuTargetRow, appState.queueTrackIDs.indices.contains(idx) else { return }
            onPlayRow(idx)
        }

        @objc private func menuMoveUp() {
            guard let idx = menuTargetRow,
                  QueueRow.canMove(IndexSet(integer: idx), to: idx - 1, in: appState.queueTrackIDs.count) else { return }
            appState.moveQueueItems(from: IndexSet(integer: idx), to: idx - 1)
        }

        @objc private func menuMoveDown() {
            guard let idx = menuTargetRow,
                  QueueRow.canMove(IndexSet(integer: idx), to: idx + 2, in: appState.queueTrackIDs.count) else { return }
            appState.moveQueueItems(from: IndexSet(integer: idx), to: idx + 2)
        }

        @objc private func menuToggleStopAfter() {
            guard let idx = menuTargetRow, appState.queueTrackIDs.indices.contains(idx) else { return }
            appState.toggleStopAfterTrack(appState.queueTrackIDs[idx])
        }

        @objc private func menuAddToPlaylist(_ sender: NSMenuItem) {
            guard let track = menuTargetTrack, menuPlaylists.indices.contains(sender.tag) else { return }
            let playlistID = menuPlaylists[sender.tag].id
            Task { await appState.addTracks([track.id], toManualPlaylist: playlistID) }
        }

        @objc private func menuNewPlaylistFromTrack() {
            guard let track = menuTargetTrack else { return }
            Task { await appState.createManualPlaylist(name: track.displayTitle, trackIDs: [track.id]) }
        }

        @objc private func menuShowInPlaylist(_ sender: NSMenuItem) {
            guard menuPlaylists.indices.contains(sender.tag) else { return }
            appState.navigate(to: .manualPlaylist(menuPlaylists[sender.tag].id))
        }

        @objc private func menuGoToAlbum() {
            guard let track = menuTargetTrack else { return }
            appState.goToAlbum(for: track)
        }

        @objc private func menuGoToArtist() {
            guard let track = menuTargetTrack else { return }
            appState.goToArtist(named: SongPlacesMenu.artist(of: track), otherwise: track.primaryArtist)
        }

        @objc private func menuRevealInFinder() {
            guard let track = menuTargetTrack, !track.isOffline, !track.filePath.isEmpty else { return }
            FinderIntegration.revealInFinder(tracks: [track])
        }

        @objc private func menuRemoveFromQueue() {
            guard let idx = menuTargetRow, appState.queueTrackIDs.indices.contains(idx) else { return }
            appState.removeQueueItem(at: idx)
        }
    }

    private final class QueueRowCellView: NSTableCellView {
        private static let gripImage = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        private static let playingImage = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: nil)
        private static let pausedImage = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: nil)
        private static let fallbackArtImage = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        private static let removeImage = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)

        private static let captionFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        private static let captionSemiboldFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        private static let captionMonoDigitFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        private static let caption2Font = NSFont.systemFont(ofSize: 10, weight: .regular)
        private static let caption2MonoFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        private static let stopBadgeFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .bold)

        private let gripView = NSImageView()
        private let indexContainer = NSView()
        private let indexLabel = NSTextField(labelWithString: "")
        private let playingIconView = NSImageView()
        private var indexWidthConstraint: NSLayoutConstraint!

        private let artworkBox = NSView()
        private let artworkImageView = NSImageView()
        private let artworkFallbackIcon = NSImageView()

        private let titleLabel = NSTextField(labelWithString: "")
        private let subtitleLabel = NSTextField(labelWithString: "")
        private let textStack = NSStackView()

        private let stopAfterContainer = NSView()
        private let stopAfterLabel = NSTextField(labelWithString: "STOP AFTER")
        private let formatLabel = NSTextField(labelWithString: "")
        private let durationLabel = NSTextField(labelWithString: "")
        private let removeButton = NSButton()

        private var rowIndex: Int = 0
        private var onRemove: ((Int) -> Void)?
        private var currentArtworkKey: String? = nil
        private var artworkTask: Task<Void, Never>? = nil

        init(identifier: NSUserInterfaceItemIdentifier) {
            super.init(frame: .zero)
            self.identifier = identifier
            setupViews()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        deinit {
            artworkTask?.cancel()
        }

        func cancelArtworkLoad() {
            let hadInFlightTask = artworkTask != nil
            artworkTask?.cancel()
            artworkTask = nil
            if hadInFlightTask || artworkImageView.image == nil {
                currentArtworkKey = nil
            }
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            cancelArtworkLoad()
        }

        private func setupViews() {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)

            gripView.image = Self.gripImage?.withSymbolConfiguration(symbolConfig)
            gripView.imageScaling = .scaleProportionallyDown
            gripView.translatesAutoresizingMaskIntoConstraints = false
            gripView.setAccessibilityElement(false)

            indexContainer.translatesAutoresizingMaskIntoConstraints = false
            indexLabel.font = Self.captionMonoDigitFont
            indexLabel.alignment = .right
            indexLabel.lineBreakMode = .byClipping
            indexLabel.translatesAutoresizingMaskIntoConstraints = false

            playingIconView.imageScaling = .scaleProportionallyDown
            playingIconView.translatesAutoresizingMaskIntoConstraints = false
            playingIconView.isHidden = true

            indexContainer.addSubview(indexLabel)
            indexContainer.addSubview(playingIconView)
            indexWidthConstraint = indexContainer.widthAnchor.constraint(equalToConstant: 24)
            NSLayoutConstraint.activate([
                indexWidthConstraint,
                indexLabel.trailingAnchor.constraint(equalTo: indexContainer.trailingAnchor),
                indexLabel.leadingAnchor.constraint(equalTo: indexContainer.leadingAnchor),
                indexLabel.centerYAnchor.constraint(equalTo: indexContainer.centerYAnchor),
                playingIconView.trailingAnchor.constraint(equalTo: indexContainer.trailingAnchor),
                playingIconView.centerYAnchor.constraint(equalTo: indexContainer.centerYAnchor),
                playingIconView.widthAnchor.constraint(equalToConstant: 12),
                playingIconView.heightAnchor.constraint(equalToConstant: 12)
            ])

            artworkBox.wantsLayer = true
            artworkBox.layer?.cornerRadius = SKTokens.artworkRadius
            artworkBox.layer?.masksToBounds = true
            artworkBox.layer?.borderWidth = 0.5
            artworkBox.translatesAutoresizingMaskIntoConstraints = false

            artworkImageView.imageScaling = .scaleProportionallyUpOrDown
            artworkImageView.translatesAutoresizingMaskIntoConstraints = false
            artworkImageView.isHidden = true

            artworkFallbackIcon.image = Self.fallbackArtImage?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))
            artworkFallbackIcon.imageScaling = .scaleProportionallyDown
            artworkFallbackIcon.translatesAutoresizingMaskIntoConstraints = false

            artworkBox.addSubview(artworkFallbackIcon)
            artworkBox.addSubview(artworkImageView)
            NSLayoutConstraint.activate([
                artworkBox.widthAnchor.constraint(equalToConstant: 28),
                artworkBox.heightAnchor.constraint(equalToConstant: 28),
                artworkImageView.leadingAnchor.constraint(equalTo: artworkBox.leadingAnchor),
                artworkImageView.trailingAnchor.constraint(equalTo: artworkBox.trailingAnchor),
                artworkImageView.topAnchor.constraint(equalTo: artworkBox.topAnchor),
                artworkImageView.bottomAnchor.constraint(equalTo: artworkBox.bottomAnchor),
                artworkFallbackIcon.centerXAnchor.constraint(equalTo: artworkBox.centerXAnchor),
                artworkFallbackIcon.centerYAnchor.constraint(equalTo: artworkBox.centerYAnchor)
            ])

            titleLabel.font = Self.captionFont
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.maximumNumberOfLines = 1
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            subtitleLabel.font = Self.caption2Font
            subtitleLabel.lineBreakMode = .byTruncatingTail
            subtitleLabel.maximumNumberOfLines = 1
            subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            textStack.orientation = .vertical
            textStack.alignment = .leading
            textStack.spacing = 1
            textStack.addArrangedSubview(titleLabel)
            textStack.addArrangedSubview(subtitleLabel)
            textStack.translatesAutoresizingMaskIntoConstraints = false
            textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
            textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            stopAfterContainer.wantsLayer = true
            stopAfterContainer.layer?.cornerRadius = 3
            stopAfterContainer.layer?.backgroundColor = NSColor(SKTokens.braunSignalOrange).withAlphaComponent(0.12).cgColor
            stopAfterContainer.translatesAutoresizingMaskIntoConstraints = false
            stopAfterLabel.font = Self.stopBadgeFont
            stopAfterLabel.textColor = NSColor(SKTokens.braunSignalOrange)
            stopAfterLabel.translatesAutoresizingMaskIntoConstraints = false
            stopAfterContainer.addSubview(stopAfterLabel)
            NSLayoutConstraint.activate([
                stopAfterLabel.leadingAnchor.constraint(equalTo: stopAfterContainer.leadingAnchor, constant: 5),
                stopAfterLabel.trailingAnchor.constraint(equalTo: stopAfterContainer.trailingAnchor, constant: -5),
                stopAfterLabel.topAnchor.constraint(equalTo: stopAfterContainer.topAnchor, constant: 1.5),
                stopAfterLabel.bottomAnchor.constraint(equalTo: stopAfterContainer.bottomAnchor, constant: -1.5)
            ])
            stopAfterContainer.setContentHuggingPriority(.required, for: .horizontal)
            stopAfterContainer.setContentCompressionResistancePriority(.required, for: .horizontal)
            stopAfterContainer.isHidden = true

            formatLabel.font = Self.caption2MonoFont
            formatLabel.lineBreakMode = .byClipping
            formatLabel.setContentHuggingPriority(.required, for: .horizontal)
            formatLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
            formatLabel.translatesAutoresizingMaskIntoConstraints = false

            durationLabel.font = Self.captionMonoDigitFont
            durationLabel.alignment = .right
            durationLabel.lineBreakMode = .byClipping
            durationLabel.translatesAutoresizingMaskIntoConstraints = false
            durationLabel.setContentHuggingPriority(.required, for: .horizontal)
            durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            removeButton.bezelStyle = .inline
            removeButton.isBordered = false
            removeButton.image = Self.removeImage?.withSymbolConfiguration(symbolConfig)
            removeButton.imagePosition = .imageOnly
            removeButton.toolTip = String(localized: "Remove from Queue")
            removeButton.target = self
            removeButton.action = #selector(handleRemove)
            removeButton.translatesAutoresizingMaskIntoConstraints = false

            let rowStack = NSStackView(views: [
                gripView,
                indexContainer,
                artworkBox,
                textStack,
                stopAfterContainer,
                formatLabel,
                durationLabel,
                removeButton
            ])
            rowStack.orientation = .horizontal
            rowStack.alignment = .centerY
            rowStack.spacing = 8
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(rowStack)

            NSLayoutConstraint.activate([
                gripView.widthAnchor.constraint(equalToConstant: 10),
                gripView.heightAnchor.constraint(equalToConstant: 10),
                durationLabel.widthAnchor.constraint(equalToConstant: 44),
                removeButton.widthAnchor.constraint(equalToConstant: 22),
                removeButton.heightAnchor.constraint(equalToConstant: 22),
                rowStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
                rowStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
                rowStack.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }

        @objc private func handleRemove() {
            onRemove?(rowIndex)
        }

        func configure(
            rowIndex: Int,
            indexColumnWidth: CGFloat,
            track: Track?,
            isCurrent: Bool,
            isPlaying: Bool,
            isStopAfter: Bool,
            palette: SKTokens.Palette,
            artworkCache: ArtworkImageCache,
            database: LibraryDatabase,
            artworkRevision: Int,
            displayScale: CGFloat,
            onRemove: @escaping (Int) -> Void
        ) {
            self.rowIndex = rowIndex
            self.onRemove = onRemove

            let inkColor = palette.inkNSColor
            let secondaryInk = palette.secondaryInkNSColor
            let tertiaryInk = NSColor(palette.tertiaryInk)
            let accentColor = NSColor(palette.accent)

            gripView.contentTintColor = tertiaryInk
            indexWidthConstraint.constant = indexColumnWidth

            if isCurrent {
                indexLabel.isHidden = true
                playingIconView.isHidden = false
                let symbolConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
                playingIconView.image = (isPlaying ? Self.playingImage : Self.pausedImage)?.withSymbolConfiguration(symbolConfig)
                playingIconView.contentTintColor = accentColor
            } else {
                playingIconView.isHidden = true
                indexLabel.isHidden = false
                indexLabel.stringValue = "\(rowIndex + 1)"
                indexLabel.textColor = tertiaryInk
            }

            let displayTitle = track?.displayTitle ?? String(localized: "Unknown Track")
            titleLabel.stringValue = displayTitle
            titleLabel.font = isCurrent ? Self.captionSemiboldFont : Self.captionFont
            titleLabel.textColor = isCurrent ? accentColor : inkColor

            let subtitle = [track?.artistDisplay, track?.album]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            subtitleLabel.stringValue = subtitle
            subtitleLabel.textColor = secondaryInk
            subtitleLabel.isHidden = subtitle.isEmpty

            stopAfterContainer.isHidden = !isStopAfter
            if let track {
                formatLabel.isHidden = false
                formatLabel.stringValue = track.formatBadge
                formatLabel.textColor = secondaryInk
                durationLabel.isHidden = false
                durationLabel.stringValue = WorkbenchFormatters.duration(track.effectiveDurationSeconds)
                durationLabel.textColor = secondaryInk
            } else {
                formatLabel.isHidden = true
                durationLabel.isHidden = true
            }

            removeButton.contentTintColor = secondaryInk
            removeButton.setAccessibilityLabel(String(localized: "Remove \(displayTitle) from queue"))

            let artworkPlaceholderColor = palette.secondaryInkNSColor.withAlphaComponent(0.14)
            let artworkBorderColor = palette.hairlineNSColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                artworkBox.layer?.backgroundColor = artworkPlaceholderColor.cgColor
                artworkBox.layer?.borderColor = artworkBorderColor.cgColor
            }
            artworkFallbackIcon.contentTintColor = tertiaryInk

            let bucketPx = ArtworkImageCache.bucketPixelSize(Int((28 * max(1.0, displayScale)).rounded()))
            let hash = track?.artworkHash
            let newKey = "\(hash ?? "")|\(bucketPx)|\(artworkRevision)"
            if currentArtworkKey != newKey {
                artworkTask?.cancel()
                artworkTask = nil
                currentArtworkKey = newKey

                if let hash, !hash.isEmpty {
                    if let cached = artworkCache.cachedThumbnail(hash: hash, maxPixelSize: bucketPx) {
                        artworkImageView.image = cached
                        artworkImageView.isHidden = false
                        artworkFallbackIcon.isHidden = true
                    } else {
                        artworkImageView.image = nil
                        artworkImageView.isHidden = true
                        artworkFallbackIcon.isHidden = false
                        let fallbackPath = track?.filePath
                        let expectedKey = newKey
                        artworkTask = Task { @MainActor [weak self] in
                            let loaded = await artworkCache.loadThumbnail(
                                hash: hash,
                                maxPixelSize: bucketPx,
                                database: database,
                                fallbackFilePath: fallbackPath,
                                cacheRawData: false
                            )
                            guard !Task.isCancelled, let self, self.currentArtworkKey == expectedKey else { return }
                            if let loaded {
                                self.artworkImageView.image = loaded
                                self.artworkImageView.isHidden = false
                                self.artworkFallbackIcon.isHidden = true
                            }
                        }
                    }
                } else {
                    artworkImageView.image = nil
                    artworkImageView.isHidden = true
                    artworkFallbackIcon.isHidden = false
                }
            }
        }
    }
}

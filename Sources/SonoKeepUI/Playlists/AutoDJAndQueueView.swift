import AppKit
import Foundation
import SwiftUI
import SonoKeepCore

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
                return String(localized: "Album Radio: \(alb.album)")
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
                                            Text(alb.album)
                                                .font(.caption.weight(isSel ? .semibold : .regular))
                                                .foregroundStyle(isSel ? palette.accent : palette.ink)
                                                .lineLimit(1)
                                            Text(alb.albumArtist)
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

                    Button("Queue Preview") {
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

    private struct QueueEntry: Identifiable, Equatable {
        let id: UUID
        let trackID: UUID
        var index: Int
    }

    @State private var activeTab: QueueTab = .upNext
    @State private var handledJournalNonce: UInt64 = 0
    @State private var queueEntries: [QueueEntry] = []
    @State private var cachedQueueTotalDuration: Double = 0
    @State private var selectedEntryID: UUID?
    @FocusState private var isListFocused: Bool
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
            syncQueueEntries(from: appState.queueTrackIDs)
            if appState.openListeningJournalNonce != handledJournalNonce {
                handledJournalNonce = appState.openListeningJournalNonce
                activeTab = .history
            }
            Task { await appState.refreshSavedListeningSessions() }
        }
        .onDisappear {
            jumpTask?.cancel()
            jumpTask = nil
        }
        .onChange(of: appState.openListeningJournalNonce) { _, newValue in
            handledJournalNonce = newValue
            activeTab = .history
        }
        .onChange(of: appState.queueTrackIDs) { _, newIDs in
            syncQueueEntries(from: newIDs)
        }
        .onChange(of: appState.queueTracksByID.count) { _, _ in
            recomputeQueueTotalDuration(for: appState.queueTrackIDs)
        }
        .onChange(of: appState.libraryDataRevision) { _, _ in
            recomputeQueueTotalDuration(for: appState.queueTrackIDs)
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

    private func reindexQueueEntries() {
        for idx in queueEntries.indices where queueEntries[idx].index != idx {
            queueEntries[idx].index = idx
        }
    }

    private func recomputeQueueTotalDuration(for trackIDs: [UUID]) {
        var total: Double = 0
        for tid in trackIDs {
            if let track = appState.queuedTrack(for: tid) {
                total += track.effectiveDurationSeconds
            }
        }
        cachedQueueTotalDuration = total
    }

    private func syncQueueEntries(from newTrackIDs: [UUID]) {
        recomputeQueueTotalDuration(for: newTrackIDs)
        // If local .onMove already reordered queueEntries in lockstep, preserve exact identities
        if queueEntries.count == newTrackIDs.count && zip(queueEntries, newTrackIDs).allSatisfy({ $0.trackID == $1 }) {
            reindexQueueEntries()
            return
        }
        // Reconcile while preserving stable wrapper IDs for unchanged occurrences
        var buckets: [UUID: [UUID]] = [:]
        for entry in queueEntries {
            buckets[entry.trackID, default: []].append(entry.id)
        }
        var rebuilt: [QueueEntry] = []
        rebuilt.reserveCapacity(newTrackIDs.count)
        for (idx, tid) in newTrackIDs.enumerated() {
            if var existingIDs = buckets[tid], !existingIDs.isEmpty {
                let reusedID = existingIDs.removeFirst()
                buckets[tid] = existingIDs
                rebuilt.append(QueueEntry(id: reusedID, trackID: tid, index: idx))
            } else {
                rebuilt.append(QueueEntry(id: UUID(), trackID: tid, index: idx))
            }
        }
        queueEntries = rebuilt
    }

    private func jumpToQueueIndexGuarded(_ index: Int) {
        jumpTask?.cancel()
        jumpTask = Task {
            guard !Task.isCancelled else { return }
            await appState.jumpToQueueIndex(index)
        }
    }

    /// Selects the song that moves up, so Delete can be pressed again.
    private func removeSelectedEntry() {
        guard let place = queueEntries.firstIndex(where: { $0.id == selectedEntryID }) else { return }
        let next = queueEntries.indices.contains(place + 1) ? place + 1 : place - 1
        selectedEntryID = queueEntries.indices.contains(next) ? queueEntries[next].id : nil
        appState.removeQueueItem(at: queueEntries[place].index)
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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                queueTitle.fixedSize()
                Spacer(minLength: 0)
                queueModes.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                queueTitle
                queueModes
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var queueTitle: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(activeTab == .upNext ? "Play Queue" : "Listening History")
                .font(.subheadline.weight(.semibold))
            Text(activeTab == .upNext
                 ? String(localized: "\(upcomingQueueCount) upcoming · \(countText(appState.queueTrackIDs.count, "total track")) · \(WorkbenchFormatters.duration(cachedQueueTotalDuration))")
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
                .toggleStyle(.checkbox)
                .font(.caption)
                .disabled(appState.currentTrack == nil)

            Toggle("Stop After Album", isOn: $appState.stopAfterCurrentAlbum)
                .toggleStyle(.checkbox)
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    queueStops.fixedSize()
                    Spacer(minLength: 0)
                    queueActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    queueStops
                    queueActions
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.surface)

            Divider()

            if queueEntries.count >= 2 {
                FlowStripView()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                Divider()
            }

            if queueEntries.isEmpty {
                VStack(spacing: 6) {
                    Text("Queue Is Empty")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryInk)
                    Text("Play any track, album, playlist, or Auto-DJ mix to populate the queue.")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selectedEntryID) {
                    ForEach(queueEntries) { entry in
                        let idx = entry.index
                        let track = appState.queuedTrack(for: entry.trackID)
                        let isCurrent = appState.queuePlayingIndex == idx
                        let subtitle = [track?.artistDisplay, track?.album]
                            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                            .joined(separator: " · ")

                        HStack(spacing: 8) {
                            Image(systemName: "line.3.horizontal")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryInk)
                                .accessibilityHidden(true)

                            Group {
                                if isCurrent {
                                    Image(systemName: appState.playbackStatus == .playing ? "speaker.wave.2.fill" : "pause.fill")
                                        .font(.caption2)
                                        .foregroundStyle(palette.accent)
                                } else {
                                    Text("\(idx + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(palette.tertiaryInk)
                                }
                            }
                            .frame(width: max(24, CGFloat(String(queueEntries.count).count) * 8), alignment: .trailing)

                            CachedArtworkView(
                                hash: track?.artworkHash,
                                fallbackPath: track?.filePath,
                                size: 28,
                                cornerRadius: SKTokens.artworkRadius
                            )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(track?.displayTitle ?? String(localized: "Unknown Track"))
                                    .font(.caption.weight(isCurrent ? .semibold : .regular))
                                    .foregroundStyle(isCurrent ? palette.accent : palette.ink)
                                    .lineLimit(1)
                                if !subtitle.isEmpty {
                                    Text(subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryInk)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()

                            if let track {
                                if appState.stopAfterTrackID == track.id {
                                    Text("STOP AFTER")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(SKTokens.braunSignalOrange)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            SKTokens.braunSignalOrange.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        )
                                }
                                AudioFormatPill(track: track)
                                Text(WorkbenchFormatters.duration(track.effectiveDurationSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(palette.secondaryInk)
                                    .frame(width: 44, alignment: .trailing)
                            }

                            Button {
                                appState.removeQueueItem(at: idx)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryInk)
                                    .frame(width: 22, height: 22)
                            }
                            .buttonStyle(.plain)
                            .help("Remove from Queue")
                            .accessibilityLabel("Remove \(track?.displayTitle ?? "track") from queue")
                        }
                        .padding(.vertical, 2)
                        .tag(entry.id)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedEntryID = entry.id
                            isListFocused = true
                            if NSApp.currentEvent?.clickCount == 2 {
                                jumpToQueueIndexGuarded(idx)
                            }
                        }
                        .contextMenu {
                            Button("Play Now") {
                                jumpToQueueIndexGuarded(idx)
                            }
                            Divider()
                            Button("Move Up") {
                                guard idx > 0 else { return }
                                let src = IndexSet(integer: idx)
                                queueEntries.move(fromOffsets: src, toOffset: idx - 1)
                                reindexQueueEntries()
                                appState.moveQueueItems(from: src, to: idx - 1)
                            }
                            .disabled(idx <= 0)
                            Button("Move Down") {
                                guard idx + 1 < queueEntries.count else { return }
                                let src = IndexSet(integer: idx)
                                queueEntries.move(fromOffsets: src, toOffset: idx + 2)
                                reindexQueueEntries()
                                appState.moveQueueItems(from: src, to: idx + 2)
                            }
                            .disabled(idx + 1 >= queueEntries.count)
                            Divider()
                            Button(appState.stopAfterTrackID == entry.trackID ? "Clear Stop After This Track" : "Stop After This Track") {
                                appState.toggleStopAfterTrack(entry.trackID)
                            }
                            Divider()
                            if let track {
                                SongPlacesMenu(track: track, appState: appState)
                                Divider()
                            }
                            Button("Remove from Queue", role: .destructive) {
                                appState.removeQueueItem(at: idx)
                            }
                        }
                    }
                    .onMove { source, destination in
                        queueEntries.move(fromOffsets: source, toOffset: destination)
                        reindexQueueEntries()
                        appState.moveQueueItems(from: source, to: destination)
                    }
                }
                .listStyle(.inset)
                .onKeyPressIfAvailable(.return) {
                    if let selID = selectedEntryID,
                       let idx = queueEntries.first(where: { $0.id == selID })?.index {
                        jumpToQueueIndexGuarded(idx)
                        return .handled
                    }
                    return .ignored
                }
                .onDeleteCommand(perform: removeSelectedEntry)
                .focused($isListFocused)
            }
        }
        .onDrop(of: DroppedSongs.songTypes, isTargeted: nil) { appState.queueDropped($0) }
    }

    // MARK: - Listening History Tab (Wave 8C Listening Journal)

    private var historyTab: some View {
        ListeningJournalView()
    }
}

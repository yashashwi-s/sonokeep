import AppKit
import Foundation
import SwiftUI
import SonoKeepCore
import SonoKeepMetadata
import SonoKeepIntegrations

// MARK: - Album Grid Filter & Sort Models

public enum AlbumGridSortOption: String, CaseIterable, Identifiable, Sendable, Hashable {
    case artist = "Album Artist"
    case title = "Album Title"
    case yearNewest = "Year (Newest)"
    case yearOldest = "Year (Oldest)"
    case trackCount = "Track Count"

    public var id: String { rawValue }

    public var albumSortOrder: AlbumSortOrder {
        switch self {
        case .artist: return .albumArtist
        case .title: return .albumTitle
        case .yearNewest: return .yearNewest
        case .yearOldest: return .yearOldest
        case .trackCount: return .trackCount
        }
    }
}

public enum AlbumGridQualityFilter: String, CaseIterable, Identifiable, Sendable, Hashable {
    case all = "All"
    case hiRes = "Hi-Res"
    case lossless = "Lossless"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return String(localized: "All")
        case .hiRes: return String(localized: "Hi-Res")
        case .lossless: return String(localized: "Lossless")
        }
    }

    public var albumQualityTier: AlbumQualityTier {
        switch self {
        case .all: return .all
        case .hiRes: return .hiRes
        case .lossless: return .lossless
        }
    }
}

public struct AlbumGridQueryState: Equatable, Sendable, Hashable {
    public var qualityFilter: AlbumGridQualityFilter
    public var sortOption: AlbumGridSortOption
    public var selectedTypes: Set<AlbumType>
    public var searchQuery: String
    public var sourceID: UUID?
    public var includeOffline: Bool

    public init(
        qualityFilter: AlbumGridQualityFilter = .all,
        sortOption: AlbumGridSortOption = .artist,
        selectedTypes: Set<AlbumType> = [],
        searchQuery: String = "",
        sourceID: UUID? = nil,
        includeOffline: Bool = false
    ) {
        self.qualityFilter = qualityFilter
        self.sortOption = sortOption
        self.selectedTypes = selectedTypes
        self.searchQuery = searchQuery
        self.sourceID = sourceID
        self.includeOffline = includeOffline
    }

    public var trimmedSearch: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func makeAlbumQueryFilter(includeReleaseTypes: Bool = true) -> AlbumQueryFilter {
        AlbumQueryFilter(
            quality: qualityFilter.albumQualityTier,
            releaseTypes: includeReleaseTypes ? Set(selectedTypes.map(\.rawValue)) : [],
            sourceID: sourceID,
            includeOffline: includeOffline
        )
    }
}

// MARK: - Lightweight Album Card Model

/// Lightweight value model for `LazyVGrid` album cards that scales smoothly to 5,000–20,000+ albums
/// without retaining full `Track` structs or per-album `[UUID]` arrays in virtualized libraries.
/// Albums, artists and works without such a tag have English names, because these are part of the keys they are found by.
/// They are translated only where they are shown.
public enum GroupedNames {
    public static func shown(_ name: String) -> String {
        switch name {
        case "Unknown Artist": return String(localized: "Unknown Artist")
        case "Unknown Album": return String(localized: "Unknown Album")
        case "Unknown Composer": return String(localized: "Unknown Composer")
        case "Various Artists": return String(localized: "Various Artists")
        default: return name
        }
    }
}

public struct AlbumSummaryCardModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let album: String
    public let albumArtist: String
    public let year: Int?
    public let trackCount: Int
    public let totalDurationSeconds: Double
    public let artworkHash: String?
    public let isLossless: Bool
    public let isHiRes: Bool
    public let isCompilation: Bool
    public let discCount: Int
    public let releaseType: AlbumType
    public let dateAdded: Date
    public let maxSampleRate: Int
    public let maxBitDepth: Int
    public let representativeTrackID: UUID?
    public let genres: [String]
    /// Populated only in small-library in-memory mode; empty in SQLite-backed large-library mode.
    public let trackIDs: [UUID]

    public init(
        id: String? = nil,
        album: String,
        albumArtist: String,
        year: Int? = nil,
        trackCount: Int = 0,
        totalDurationSeconds: Double = 0,
        artworkHash: String? = nil,
        isLossless: Bool = false,
        isHiRes: Bool = false,
        isCompilation: Bool = false,
        discCount: Int = 1,
        releaseType: AlbumType = .studio,
        dateAdded: Date = Date(timeIntervalSince1970: 0),
        maxSampleRate: Int = 44_100,
        maxBitDepth: Int = 16,
        representativeTrackID: UUID? = nil,
        genres: [String] = [],
        trackIDs: [UUID] = []
    ) {
        self.id = id ?? Self.canonicalID(album: album, albumArtist: albumArtist)
        self.album = album
        self.albumArtist = albumArtist
        self.year = year
        self.trackCount = trackCount
        self.totalDurationSeconds = totalDurationSeconds
        self.artworkHash = artworkHash
        self.isLossless = isLossless
        self.isHiRes = isHiRes
        self.isCompilation = isCompilation
        self.discCount = max(1, discCount)
        self.releaseType = releaseType
        self.dateAdded = dateAdded
        self.maxSampleRate = maxSampleRate
        self.maxBitDepth = maxBitDepth
        self.representativeTrackID = representativeTrackID
        self.genres = genres
        self.trackIDs = trackIDs
    }

    public init(row: AlbumSummaryRow) {
        let normalizedType = row.releaseType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isVarious = row.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("Various Artists") == .orderedSame
        let parsedType = AlbumType(rawValue: normalizedType) ?? (isVarious ? .compilation : .studio)
        let compilation = (parsedType == .compilation) || isVarious

        self.id = row.id
        self.album = row.album
        self.albumArtist = row.albumArtist
        self.year = row.year
        self.trackCount = row.trackCount
        self.totalDurationSeconds = row.totalDuration
        self.artworkHash = row.artworkHash
        self.isLossless = row.isLossless
        self.isHiRes = row.isHiRes
        self.isCompilation = compilation
        self.discCount = 1
        self.releaseType = parsedType
        self.dateAdded = row.dateAdded
        self.maxSampleRate = row.maxSampleRate
        self.maxBitDepth = row.maxBitDepth
        self.representativeTrackID = row.representativeTrackID
        self.genres = []
        self.trackIDs = []
    }

    public init(summary: AlbumSummary, releaseType: AlbumType) {
        self.id = Self.canonicalID(album: summary.album, albumArtist: summary.albumArtist)
        self.album = summary.album
        self.albumArtist = summary.albumArtist
        self.year = summary.year
        self.trackCount = summary.trackCount
        self.totalDurationSeconds = summary.totalDurationSeconds
        self.artworkHash = summary.artworkHash
        self.isLossless = summary.isLossless
        self.isHiRes = summary.isHiRes
        self.isCompilation = summary.isCompilation
        self.discCount = max(1, summary.discCount)
        self.releaseType = releaseType
        self.dateAdded = Date(timeIntervalSince1970: 0)
        self.maxSampleRate = 44_100
        self.maxBitDepth = 16
        self.representativeTrackID = summary.trackIDs.first
        self.genres = summary.genres
        self.trackIDs = summary.trackIDs
    }

    public static func canonicalID(album: String, albumArtist: String) -> String {
        "\(albumArtist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    public var displayArtist: String {
        GroupedNames.shown(albumArtist.isEmpty ? "Unknown Artist" : albumArtist)
    }

    public var displayAlbum: String { GroupedNames.shown(album) }

    public var subtleFormatLabel: String? {
        if isHiRes { return String(localized: "Hi-Res") }
        if isLossless { return String(localized: "Lossless") }
        return nil
    }

    public var asAlbumSummary: AlbumSummary {
        AlbumSummary(
            album: album,
            albumArtist: albumArtist,
            year: year,
            trackCount: trackCount,
            totalDurationSeconds: totalDurationSeconds,
            artworkHash: artworkHash,
            isHiRes: isHiRes,
            isLossless: isLossless,
            isCompilation: isCompilation,
            discCount: discCount,
            genres: genres,
            trackIDs: trackIDs
        )
    }

    public func accessibilityLabel(isExpanded: Bool = false) -> String {
        var parts: [String] = [
            "\(album) by \(displayArtist)",
            countText(trackCount, "track")
        ]
        if let year, year > 0 {
            parts.append(String(year))
        }
        if let format = subtleFormatLabel {
            parts.append(format)
        }
        if isExpanded {
            parts.append("expanded")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Collapsed Album Edition Model

/// Pre-collapsed album grid entry computed in `AlbumGridViewModel` whenever `albums` or `collapseEditions` changes
/// (never inside SwiftUI `body`), avoiding per-frame regex compilation and O(N) edition scans.
public struct CollapsedAlbumEntry: Identifiable, Equatable, Sendable {
    public let groupKey: String
    public let primary: AlbumSummaryCardModel
    public let editions: [AlbumSummaryCardModel]
    public var id: String { primary.id }

    public init(groupKey: String, primary: AlbumSummaryCardModel, editions: [AlbumSummaryCardModel]) {
        self.groupKey = groupKey
        self.primary = primary
        self.editions = editions
    }
}

// MARK: - SQLite-Backed Album Grid ViewModel (50k–200k+ Scale)

@MainActor
public final class AlbumGridViewModel: ObservableObject {
    public static let defaultRenderBatchSize: Int = 240
    public static let maxCachedExpandedAlbums: Int = 24

    private nonisolated static let editionSuffixRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s*[\(\[](?:deluxe|expanded|remaster(?:ed)?|anniversary|special|collector'?s?|super deluxe|bonus|mono|stereo|sacd|mfsl|mofi|uhqcd|shm-cd|japan(?:ese)?|24[- ]?bit|hi[- ]?res|edition|version|\d{4}\s+remaster)[^\)\]]*[\)\]]"#,
        options: [.caseInsensitive]
    )

    @Published public private(set) var albums: [AlbumSummaryCardModel] = []
    @Published public private(set) var hasLoadedOnce: Bool = false
    @Published public private(set) var collapseEditions: Bool = false
    @Published public private(set) var displayedAlbumEntries: [CollapsedAlbumEntry] = []
    @Published public private(set) var displayedAlbums: [AlbumSummaryCardModel] = []
    @Published public private(set) var displayedEditionsByID: [String: [AlbumSummaryCardModel]] = [:]
    public private(set) var displayedGroupKeyByID: [String: String] = [:]
    @Published public private(set) var presentTypeCounts: [AlbumTypeCount] = []
    @Published public private(set) var anniversaries: [OnThisDayAnniversary] = []
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var isUsingSQLiteBacking: Bool = false
    @Published public private(set) var renderedCount: Int = AlbumGridViewModel.defaultRenderBatchSize
    @Published public private(set) var expandedAlbumID: String? = nil
    @Published public private(set) var expandedAlbumTracks: [Track] = []
    @Published public private(set) var isLoadingExpandedTracks: Bool = false
    @Published public private(set) var lastQueryDurationMs: Double = 0
    @Published public private(set) var lastDetailLoadDurationMs: Double = 0
    /// Changes together with the albums, never before them, so whoever waits for it finds the new ones.
    @Published public private(set) var loadGeneration: UInt64 = 0
    /// What `albums` were read for.
    private(set) var loadedQuery: AlbumGridQueryState?
    private var refreshGeneration: UInt64 = 0

    /// Debounce delay applied to typing in search queries before querying SQLite.
    public var searchDebounceNanoseconds: UInt64 = 75_000_000

    private var refreshTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var detailGeneration: UInt64 = 0
    private var selectedEditionByGroupKey: [String: String] = [:]

    private var expandedTracksCache: [String: [Track]] = [:]
    private var expandedTracksOrder: [String] = []
    private var cachedRevisions: (library: Int, artwork: Int) = (-1, -1)
    /// The library changed since the songs of the open album were read. Kept here, because the refresh that noticed it can
    /// be cancelled by the next one.
    private var openAlbumIsOutdated = false

    private struct TypeCountsCacheKey: Equatable {
        let quality: AlbumGridQualityFilter
        let search: String
        let sourceID: UUID?
        let includeOffline: Bool
        let libraryRevision: Int
    }
    private var cachedTypeCountsKey: TypeCountsCacheKey?
    private var cachedUnfilteredTypeCounts: [AlbumTypeCount] = []

    private struct AnniversariesKey: Equatable {
        let day: Date
        let libraryRevision: Int
        let trackCount: Int
    }
    private var anniversariesKey: AnniversariesKey?
    private var anniversariesTask: Task<[OnThisDayAnniversary], Never>?

    public init() {}

    deinit {
        refreshTask?.cancel()
        detailTask?.cancel()
    }

    /// Toggles edition collapsing and recomputes `displayedAlbumEntries` / `displayedAlbums` / `displayedEditionsByID` once.
    public func setCollapseEditions(_ enabled: Bool) {
        guard collapseEditions != enabled else { return }
        collapseEditions = enabled
        recomputeDisplayedAlbumEntries()
    }

    /// Selects a specific edition as the primary card for `groupKey` when `collapseEditions` is active.
    public func selectEdition(id albumID: String, forGroupKey groupKey: String) {
        guard selectedEditionByGroupKey[groupKey] != albumID else { return }
        selectedEditionByGroupKey[groupKey] = albumID
        if collapseEditions {
            recomputeDisplayedAlbumEntries()
        }
    }

    /// O(1) lookup of collapsed edition metadata for a primary album card.
    public func editionsInfo(for album: AlbumSummaryCardModel) -> (groupKey: String, editions: [AlbumSummaryCardModel]) {
        let groupKey = displayedGroupKeyByID[album.id] ?? album.id
        let editions = displayedEditionsByID[album.id] ?? [album]
        return (groupKey, editions)
    }

    private nonisolated static func normalizedEditionBaseTitle(_ rawTitle: String) -> String {
        let strippedDisc = AlbumGrouper.stripDiscSuffix(from: rawTitle).baseTitle
        var s = strippedDisc
        if let regex = editionSuffixRegex {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "")
        }
        return AlbumGrouper.normalizeGroupingToken(s.isEmpty ? strippedDisc : s)
    }

    private struct DisplayedAlbumEntries: Sendable {
        let entries: [CollapsedAlbumEntry]
        let displayedAlbums: [AlbumSummaryCardModel]
        let editionsByID: [String: [AlbumSummaryCardModel]]
        let groupKeyByID: [String: String]
    }

    private nonisolated static func computeDisplayedAlbumEntries(
        for albums: [AlbumSummaryCardModel],
        collapseEditions: Bool,
        selectedEditionByGroupKey: [String: String]
    ) -> DisplayedAlbumEntries {
        if !collapseEditions {
            return DisplayedAlbumEntries(entries: [], displayedAlbums: albums, editionsByID: [:], groupKeyByID: [:])
        }

        var buckets: [String: [AlbumSummaryCardModel]] = [:]
        buckets.reserveCapacity(albums.count)
        var order: [String] = []
        order.reserveCapacity(albums.count)
        for album in albums {
            let artistKey = AlbumGrouper.normalizeGroupingToken(album.albumArtist)
            let baseTitle = normalizedEditionBaseTitle(album.album)
            let key = "\(artistKey)|\(baseTitle)"
            if buckets[key] == nil {
                order.append(key)
            }
            buckets[key, default: []].append(album)
        }

        var entries: [CollapsedAlbumEntry] = []
        entries.reserveCapacity(order.count)
        var primaries: [AlbumSummaryCardModel] = []
        primaries.reserveCapacity(order.count)
        var editionsMap: [String: [AlbumSummaryCardModel]] = [:]
        var groupKeyMap: [String: String] = [:]

        for key in order {
            guard let group = buckets[key], !group.isEmpty else { continue }
            let chosen: AlbumSummaryCardModel
            if group.count == 1 {
                chosen = group[0]
            } else if let preferredID = selectedEditionByGroupKey[key],
                      let match = group.first(where: { $0.id == preferredID }) {
                chosen = match
            } else {
                chosen = group.max(by: { lhs, rhs in
                    if lhs.isHiRes != rhs.isHiRes { return !lhs.isHiRes && rhs.isHiRes }
                    if lhs.isLossless != rhs.isLossless { return !lhs.isLossless && rhs.isLossless }
                    return lhs.trackCount < rhs.trackCount
                }) ?? group[0]
            }
            entries.append(CollapsedAlbumEntry(groupKey: key, primary: chosen, editions: group))
            primaries.append(chosen)
            if group.count > 1 {
                editionsMap[chosen.id] = group
                groupKeyMap[chosen.id] = key
            }
        }

        return DisplayedAlbumEntries(
            entries: entries,
            displayedAlbums: primaries,
            editionsByID: editionsMap,
            groupKeyByID: groupKeyMap
        )
    }

    private func applyDisplayedAlbumEntries(_ computed: DisplayedAlbumEntries) {
        if !computed.entries.isEmpty || !displayedAlbumEntries.isEmpty {
            displayedAlbumEntries = computed.entries
        }
        displayedAlbums = computed.displayedAlbums
        if !computed.editionsByID.isEmpty || !displayedEditionsByID.isEmpty {
            displayedEditionsByID = computed.editionsByID
        }
        if !computed.groupKeyByID.isEmpty || !displayedGroupKeyByID.isEmpty {
            displayedGroupKeyByID = computed.groupKeyByID
        }
    }

    private func recomputeDisplayedAlbumEntries() {
        applyDisplayedAlbumEntries(
            Self.computeDisplayedAlbumEntries(
                for: albums,
                collapseEditions: collapseEditions,
                selectedEditionByGroupKey: selectedEditionByGroupKey
            )
        )
    }

    /// Cancels any in-flight refresh or album-detail task.
    public func cancelPendingTasks() {
        refreshTask?.cancel()
        refreshTask = nil
        detailTask?.cancel()
        detailTask = nil
    }

    /// Returns the currently rendered prefix of albums for smooth progressive `LazyVGrid` painting.
    public var renderedAlbums: ArraySlice<AlbumSummaryCardModel> {
        let count = min(albums.count, max(renderedCount, Self.defaultRenderBatchSize))
        return albums.prefix(count)
    }

    /// Returns an O(1) slice of loaded albums for viewport / scroll window inspection.
    public func visibleSlice(offset: Int, limit: Int) -> ArraySlice<AlbumSummaryCardModel> {
        guard !albums.isEmpty, limit > 0 else { return [] }
        let start = max(0, min(offset, albums.count))
        let end = max(start, min(start + limit, albums.count))
        return albums[start..<end]
    }

    /// Ensures the progressive `LazyVGrid` render window covers `index` (e.g. for arrow keys, `End`, or Go-to-Album).
    public func ensureRendered(through index: Int) {
        guard !albums.isEmpty else { return }
        let needed = min(albums.count, max(Self.defaultRenderBatchSize, index + Self.defaultRenderBatchSize / 2))
        if needed > renderedCount {
            renderedCount = needed
        }
    }

    /// Expands the render window smoothly as the user scrolls near the tail of currently rendered cards.
    public func loadMoreRenderedIfNeeded(nearIndex index: Int) {
        guard renderedCount < albums.count else { return }
        if index >= max(0, renderedCount - 48) {
            renderedCount = min(albums.count, renderedCount + Self.defaultRenderBatchSize)
        }
    }

    /// Schedules an asynchronous refresh with cancellation and optional search debouncing.
    public func refresh(appState: AppState, query: AlbumGridQueryState, debounce: Bool = false) {
        refreshTask?.cancel()
        let delayNs = debounce ? searchDebounceNanoseconds : 0
        refreshTask = Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            await self.performRefresh(appState: appState, query: query)
        }
    }

    /// Executes a refresh immediately and awaits completion (ideal for initial open, filters, and benchmarks).
    public func loadNow(appState: AppState, query: AlbumGridQueryState) async {
        refreshTask?.cancel()
        refreshTask = nil
        await performRefresh(appState: appState, query: query)
    }

    /// Directly queries a paginated SQLite slice (or in-memory slice for small libraries) without loading full tracks.
    public func fetchPage(
        appState: AppState,
        query: AlbumGridQueryState,
        offset: Int,
        limit: Int
    ) async -> [AlbumSummaryCardModel] {
        guard limit > 0 else { return [] }
        if appState.shouldUseSQLiteAlbumSummaries {
            if !query.trimmedSearch.isEmpty {
                let found = (try? await albumsFound(by: query, includeReleaseTypes: true, appState: appState)) ?? []
                let start = min(max(0, offset), found.count)
                return found[start..<min(start + limit, found.count)].map(AlbumSummaryCardModel.init(row:))
            }
            let rows = (try? await appState.database.fetchAlbumSummaries(
                filter: query.makeAlbumQueryFilter(includeReleaseTypes: true),
                sort: query.sortOption.albumSortOrder,
                limit: limit,
                offset: max(0, offset)
            )) ?? []
            return rows.map(AlbumSummaryCardModel.init(row:))
        }
        let tracksSnapshot = appState.displayedTracks
        let appSearch = appState.searchQuery
        let all: [AlbumSummaryCardModel]
        if tracksSnapshot.count > 250 {
            all = await Task.detached(priority: .userInitiated) {
                Self.buildSmallLibraryAlbums(tracks: tracksSnapshot, appSearchQuery: appSearch, query: query).albums
            }.value
        } else {
            all = Self.buildSmallLibraryAlbums(tracks: tracksSnapshot, appSearchQuery: appSearch, query: query).albums
        }
        let start = max(0, min(offset, all.count))
        let end = max(start, min(start + limit, all.count))
        return Array(all[start..<end])
    }

    private struct SearchKey: Equatable {
        let query: AlbumGridQueryState
        let includeReleaseTypes: Bool
        let libraryRevision: Int
    }
    private var lastSearch: (key: SearchKey, rows: [AlbumSummaryRow])?

    /// The albums with a song the search finds, as in a library that is held in memory: accents, song titles, several words
    /// and fields such as `year:` count here too.
    private func albumsFound(by query: AlbumGridQueryState, includeReleaseTypes: Bool, appState: AppState) async throws -> [AlbumSummaryRow] {
        let key = SearchKey(query: query, includeReleaseTypes: includeReleaseTypes, libraryRevision: appState.libraryDataRevision)
        if let lastSearch, lastSearch.key == key { return lastSearch.rows }
        let db = appState.database
        let songs = try await db.searchTrackIDs(
            query: SearchQueryParser.parse(query.trimmedSearch), sourceID: query.sourceID, virtualTags: appState.virtualTags
        )
        try Task.checkCancellation()
        let ids = try await db.albumIDs(ofTracks: songs)
        try Task.checkCancellation()
        var rows: [AlbumSummaryRow] = []
        if !ids.isEmpty {
            rows = try await db.fetchAlbumSummaries(
                filter: query.makeAlbumQueryFilter(includeReleaseTypes: includeReleaseTypes), sort: query.sortOption.albumSortOrder
            ).filter { ids.contains($0.id) }
        }
        lastSearch = (key, rows)
        return rows
    }

    /// The songs read before, unless a search has changed which of them the album shows since.
    private func cachedSongs(of album: AlbumSummaryCardModel) -> [Track]? {
        guard let cached = expandedTracksCache[album.id], Self.areSongs(cached, of: album) else { return nil }
        return cached
    }

    /// In a small library an album knows its songs. A search leaves only the found ones in it.
    private static func areSongs(_ tracks: [Track], of album: AlbumSummaryCardModel) -> Bool {
        // In any order: the album can list its songs in another one than the database.
        album.trackIDs.isEmpty || tracks.count == album.trackIDs.count && Set(tracks.lazy.map(\.id)) == Set(album.trackIDs)
    }

    /// Loads the tracks for a specific album on demand via indexed SQLite lookup (`fetchTracksForAlbum`)
    /// or `tracksByID` in small-library mode, with a bounded LRU cache.
    public func loadTracks(for album: AlbumSummaryCardModel, appState: AppState) async -> [Track] {
        invalidateTrackCacheIfRevisionsChanged(appState: appState)
        if let cached = cachedSongs(of: album) {
            return cached
        }

        let revisions = cachedRevisions
        let t0 = CFAbsoluteTimeGetCurrent()
        let tracks: [Track]
        if !appState.shouldUseSQLiteAlbumSummaries, !album.trackIDs.isEmpty {
            let resolved = album.trackIDs.compactMap { appState.tracksByID[$0] }
            if resolved.count == album.trackIDs.count {
                tracks = resolved
            } else {
                tracks = await appState.fetchTracksForAlbum(
                    album: album.album,
                    albumArtist: album.albumArtist,
                    includeOffline: true
                )
            }
        } else {
            tracks = await appState.fetchTracksForAlbum(
                album: album.album,
                albumArtist: album.albumArtist,
                includeOffline: true
            )
        }
        lastDetailLoadDurationMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        // Changed while it was read: not kept, or the old values would stay.
        if revisions == cachedRevisions, revisions == (appState.libraryDataRevision, appState.artworkCacheRevision) {
            cacheExpandedTracks(tracks, forAlbumID: album.id)
        }
        return tracks
    }

    /// Expands or collapses the inline album detail panel, fetching tracks on demand without blocking the main thread.
    public func expandAlbum(_ album: AlbumSummaryCardModel?, appState: AppState) async {
        detailTask?.cancel()
        detailTask = nil
        detailGeneration &+= 1
        let gen = detailGeneration
        await performExpandAlbum(album, appState: appState, generation: gen)
    }

    /// Schedules expansion from synchronous SwiftUI event handlers without self-cancelling the scheduled task.
    public func scheduleExpandAlbum(_ album: AlbumSummaryCardModel?, appState: AppState) {
        detailTask?.cancel()
        detailGeneration &+= 1
        let gen = detailGeneration
        if appState.isScanning { appState.musicRoot.scanPace.clicked() }
        guard let album else {
            detailTask = nil
            expandedAlbumID = nil
            expandedAlbumTracks = []
            isLoadingExpandedTracks = false
            return
        }

        expandedAlbumID = album.id
        invalidateTrackCacheIfRevisionsChanged(appState: appState)
        if let cached = cachedSongs(of: album) {
            detailTask = nil
            showOpenAlbum(cached)
            lastDetailLoadDurationMs = 0
            return
        }

        // Fast synchronous path for small in-memory libraries (eliminates 1-frame spinner & height snap).
        if !appState.shouldUseSQLiteAlbumSummaries, !album.trackIDs.isEmpty {
            let inMemory = album.trackIDs.compactMap { appState.tracksByID[$0] }
            if inMemory.count == album.trackIDs.count {
                detailTask = nil
                cacheExpandedTracks(inMemory, forAlbumID: album.id)
                showOpenAlbum(inMemory)
                lastDetailLoadDurationMs = 0
                return
            }
        }

        isLoadingExpandedTracks = true
        expandedAlbumTracks = []
        detailTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performExpandAlbum(album, appState: appState, generation: gen)
            if self.detailGeneration == gen {
                self.detailTask = nil
            }
        }
    }

    /// Awaits any scheduled album expansion task (used by deterministic integration tests).
    func waitForDetailExpansionForTesting() async {
        await detailTask?.value
    }

    private func performExpandAlbum(_ album: AlbumSummaryCardModel?, appState: AppState, generation gen: UInt64) async {
        guard !Task.isCancelled, detailGeneration == gen else { return }

        guard let album else {
            expandedAlbumID = nil
            expandedAlbumTracks = []
            isLoadingExpandedTracks = false
            return
        }

        // The open album is read again after a rating or an edit. Its songs stay until the new ones are there.
        if expandedAlbumID != album.id { expandedAlbumTracks = [] }
        expandedAlbumID = album.id
        invalidateTrackCacheIfRevisionsChanged(appState: appState)
        if let cached = cachedSongs(of: album) {
            showOpenAlbum(cached)
            lastDetailLoadDurationMs = 0
            return
        }

        // Fast synchronous path for small in-memory libraries
        if !appState.shouldUseSQLiteAlbumSummaries, !album.trackIDs.isEmpty {
            let inMemory = album.trackIDs.compactMap { appState.tracksByID[$0] }
            if inMemory.count == album.trackIDs.count {
                cacheExpandedTracks(inMemory, forAlbumID: album.id)
                showOpenAlbum(inMemory)
                lastDetailLoadDurationMs = 0
                return
            }
        }

        isLoadingExpandedTracks = true
        let revisions = cachedRevisions
        let tracks = await loadTracks(for: album, appState: appState)
        guard detailGeneration == gen else { return }
        if Task.isCancelled || expandedAlbumID != album.id {
            isLoadingExpandedTracks = false
            return
        }
        showOpenAlbum(tracks)
        // Changed while it was read: the refresh for that change reads it once more.
        openAlbumIsOutdated = revisions != (appState.libraryDataRevision, appState.artworkCacheRevision)
    }

    /// Plays an album cleanly by loading its tracks on demand (or using cached tracks).
    @discardableResult
    public func playAlbum(_ album: AlbumSummaryCardModel, appState: AppState) async -> [Track] {
        let tracks = await appState.songsUnlessStopped { await loadTracks(for: album, appState: appState) }
        guard !tracks.isEmpty else { return [] }
        await appState.playTracks(tracks)
        return tracks
    }

    /// Queues an album cleanly ("Play Next" or "Add to Queue") via on-demand track lookup.
    @discardableResult
    public func queueAlbum(_ album: AlbumSummaryCardModel, appState: AppState, playNext: Bool = false) async -> [Track] {
        let tracks = await loadTracks(for: album, appState: appState)
        guard !tracks.isEmpty else { return [] }
        if playNext {
            appState.playNext(tracks)
        } else {
            appState.appendToQueue(tracks)
        }
        return tracks
    }

    /// Selects an album's tracks (loaded on demand) and opens Tag Workbench.
    public func openAlbumInTagWorkbench(_ album: AlbumSummaryCardModel, appState: AppState) async {
        let tracks = await loadTracks(for: album, appState: appState)
        guard !tracks.isEmpty else { return }
        appState.selectedTrackIDs = Set(tracks.map(\.id))
        appState.destination = .tagWorkbench
    }

    /// Invalidates cached album tracks (e.g. after cover update or metadata edit).
    public func invalidateTrackCache() {
        expandedTracksCache.removeAll()
        expandedTracksOrder.removeAll()
    }

    // MARK: - Internal Refresh Implementation

    private func performRefresh(appState: AppState, query: AlbumGridQueryState) async {
        let t0 = CFAbsoluteTimeGetCurrent()
        refreshGeneration &+= 1
        let gen = refreshGeneration
        invalidateTrackCacheIfRevisionsChanged(appState: appState)

        let useSQLite = appState.shouldUseSQLiteAlbumSummaries
        isUsingSQLiteBacking = useSQLite

        if useSQLite {
            let hadAlbums = !albums.isEmpty
            if !hadAlbums {
                isLoading = true
            }

            let db = appState.database
            let pendingAnniversaries = anniversariesTask(for: appState)
            let filter = query.makeAlbumQueryFilter(includeReleaseTypes: true)
            let sortOrder = query.sortOption.albumSortOrder
            let typeCacheKey = TypeCountsCacheKey(
                quality: query.qualityFilter,
                search: query.trimmedSearch,
                sourceID: query.sourceID,
                includeOffline: query.includeOffline,
                libraryRevision: appState.libraryDataRevision
            )

            let fetchedRows: [AlbumSummaryRow]
            do {
                if query.trimmedSearch.isEmpty {
                    fetchedRows = try await db.fetchAlbumSummaries(filter: filter, sort: sortOrder)
                } else {
                    fetchedRows = try await albumsFound(by: query, includeReleaseTypes: true, appState: appState)
                }
            } catch {
                if !Task.isCancelled, refreshGeneration == gen {
                    isLoading = false
                    hasLoadedOnce = true
                }
                return
            }

            guard !Task.isCancelled, refreshGeneration == gen else { return }

            let capturedCollapse = collapseEditions
            let capturedSelected = selectedEditionByGroupKey
            let needsUnfilteredCounts = !query.selectedTypes.isEmpty && cachedTypeCountsKey != typeCacheKey
            let unfilteredRows: [AlbumSummaryRow]?
            if needsUnfilteredCounts {
                // Compute unfiltered type counts once so the Type filter menu still lists sibling types.
                if query.trimmedSearch.isEmpty {
                    unfilteredRows = (try? await db.fetchAlbumSummaries(
                        filter: query.makeAlbumQueryFilter(includeReleaseTypes: false), sort: sortOrder
                    )) ?? fetchedRows
                } else {
                    unfilteredRows = (try? await albumsFound(by: query, includeReleaseTypes: false, appState: appState)) ?? fetchedRows
                }
                guard !Task.isCancelled, refreshGeneration == gen else { return }
            } else {
                unfilteredRows = nil
            }

            let mapped: (cards: [AlbumSummaryCardModel], typeCounts: [AlbumTypeCount]?, collapsed: DisplayedAlbumEntries)
            if fetchedRows.count > 100 || capturedCollapse {
                let computeCountsFromCards = query.selectedTypes.isEmpty
                mapped = await Task.detached(priority: .userInitiated) {
                    let cards = fetchedRows.map(AlbumSummaryCardModel.init(row:))
                    let counts: [AlbumTypeCount]?
                    if computeCountsFromCards {
                        counts = Self.computeTypeCounts(from: cards)
                    } else if let unfilteredRows {
                        counts = Self.computeTypeCounts(from: unfilteredRows.map(AlbumSummaryCardModel.init(row:)))
                    } else {
                        counts = nil
                    }
                    let collapsed = Self.computeDisplayedAlbumEntries(
                        for: cards,
                        collapseEditions: capturedCollapse,
                        selectedEditionByGroupKey: capturedSelected
                    )
                    return (cards, counts, collapsed)
                }.value
                guard !Task.isCancelled, refreshGeneration == gen else { return }
            } else {
                let cards = fetchedRows.map(AlbumSummaryCardModel.init(row:))
                let counts: [AlbumTypeCount]?
                if query.selectedTypes.isEmpty {
                    counts = Self.computeTypeCounts(from: cards)
                } else if let unfilteredRows {
                    counts = Self.computeTypeCounts(from: unfilteredRows.map(AlbumSummaryCardModel.init(row:)))
                } else {
                    counts = nil
                }
                let collapsed = Self.computeDisplayedAlbumEntries(
                    for: cards,
                    collapseEditions: capturedCollapse,
                    selectedEditionByGroupKey: capturedSelected
                )
                mapped = (cards, counts, collapsed)
            }

            let cards = mapped.cards
            let typeCounts: [AlbumTypeCount]
            if let computed = mapped.typeCounts {
                typeCounts = computed
                cachedTypeCountsKey = typeCacheKey
                cachedUnfilteredTypeCounts = computed
            } else {
                typeCounts = cachedUnfilteredTypeCounts
            }

            // Published together with the albums so the shelf never pushes the grid down later.
            let foundAnniversaries = await pendingAnniversaries?.value ?? []
            guard !Task.isCancelled, refreshGeneration == gen else { return }

            albums = cards
            loadedQuery = query
            loadGeneration &+= 1
            if collapseEditions == capturedCollapse && selectedEditionByGroupKey == capturedSelected {
                applyDisplayedAlbumEntries(mapped.collapsed)
            } else {
                recomputeDisplayedAlbumEntries()
            }
            presentTypeCounts = typeCounts
            anniversaries = foundAnniversaries
            renderedCount = min(cards.count, max(Self.defaultRenderBatchSize, min(renderedCount, cards.count)))
            isLoading = false
            hasLoadedOnce = true
            lastQueryDurationMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

            if let expandedID = expandedAlbumID {
                if let matchingCard = cards.first(where: { $0.id == expandedID }) {
                    if openAlbumIsOutdated || expandedAlbumTracks.isEmpty {
                        await expandAlbum(matchingCard, appState: appState)
                    }
                } else {
                    expandedAlbumID = nil
                    expandedAlbumTracks = []
                    isLoadingExpandedTracks = false
                }
            }
            return
        }

        // Small-library in-memory path: keep tiny libraries instant and move larger grouping/classification/sorting off main.
        let pendingAnniversaries = anniversariesTask(for: appState)
        let tracksSnapshot = appState.displayedTracks
        let appSearch = appState.searchQuery
        let capturedCollapse = collapseEditions
        let capturedSelected = selectedEditionByGroupKey

        let built: (albums: [AlbumSummaryCardModel], typeCounts: [AlbumTypeCount], collapsed: DisplayedAlbumEntries)
        if tracksSnapshot.count > 250 {
            built = await Task.detached(priority: .userInitiated) {
                let result = Self.buildSmallLibraryAlbums(
                    tracks: tracksSnapshot,
                    appSearchQuery: appSearch,
                    query: query
                )
                let collapsed = Self.computeDisplayedAlbumEntries(
                    for: result.albums,
                    collapseEditions: capturedCollapse,
                    selectedEditionByGroupKey: capturedSelected
                )
                return (result.albums, result.typeCounts, collapsed)
            }.value
            guard !Task.isCancelled, refreshGeneration == gen else { return }
        } else {
            let result = Self.buildSmallLibraryAlbums(
                tracks: tracksSnapshot,
                appSearchQuery: appSearch,
                query: query
            )
            let collapsed = Self.computeDisplayedAlbumEntries(
                for: result.albums,
                collapseEditions: capturedCollapse,
                selectedEditionByGroupKey: capturedSelected
            )
            built = (result.albums, result.typeCounts, collapsed)
        }

        let foundAnniversaries = await pendingAnniversaries?.value ?? []
        guard !Task.isCancelled, refreshGeneration == gen else { return }

        albums = built.albums
        loadedQuery = query
        loadGeneration &+= 1
        if collapseEditions == capturedCollapse && selectedEditionByGroupKey == capturedSelected {
            applyDisplayedAlbumEntries(built.collapsed)
        } else {
            recomputeDisplayedAlbumEntries()
        }
        presentTypeCounts = built.typeCounts
        anniversaries = foundAnniversaries
        renderedCount = built.albums.count
        isLoading = false
        hasLoadedOnce = true
        lastQueryDurationMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        if let expandedID = expandedAlbumID {
            if let matchingCard = built.albums.first(where: { $0.id == expandedID }) {
                if openAlbumIsOutdated || !Self.areSongs(expandedAlbumTracks, of: matchingCard) {
                    await expandAlbum(matchingCard, appState: appState)
                }
            } else {
                expandedAlbumID = nil
                expandedAlbumTracks = []
                isLoadingExpandedTracks = false
            }
        }
    }

    /// On This Day depends on the date and the library, not on search or sort, so one result serves them all.
    private func anniversariesTask(for appState: AppState) -> Task<[OnThisDayAnniversary], Never>? {
        let tracks = appState.allTracks
        // Never scan 50k-200k full Track rows for On This Day in virtualized mode
        guard !appState.isVirtualizedLibraryMode, !tracks.isEmpty else { return nil }
        let key = AnniversariesKey(
            day: Calendar.current.startOfDay(for: Date()),
            libraryRevision: appState.libraryDataRevision,
            trackCount: tracks.count
        )
        if key == anniversariesKey, let anniversariesTask { return anniversariesTask }
        let task = Task.detached(priority: .userInitiated) {
            OnThisDayCalculator.anniversaries(from: tracks, limit: 8)
        }
        anniversariesKey = key
        anniversariesTask = task
        return task
    }

    private nonisolated static func buildSmallLibraryAlbums(
        tracks: [Track],
        appSearchQuery: String,
        query: AlbumGridQueryState
    ) -> (albums: [AlbumSummaryCardModel], typeCounts: [AlbumTypeCount]) {
        let summaries = LibraryDatabase.buildAlbums(from: tracks)
        var tracksByID: [UUID: Track] = [:]
        tracksByID.reserveCapacity(tracks.count)
        for track in tracks {
            tracksByID[track.id] = track
        }
        let trimmedSearch = query.trimmedSearch.lowercased()
        let appTrimmedSearch = appSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let needsExplicitSearchFilter = !trimmedSearch.isEmpty && trimmedSearch != appTrimmedSearch

        var cards: [AlbumSummaryCardModel] = []
        cards.reserveCapacity(summaries.count)
        var typeCounts: [AlbumType: Int] = [:]

        for summary in summaries {
            if needsExplicitSearchFilter {
                let matchesAlbum = summary.album.lowercased().contains(trimmedSearch)
                let matchesArtist = summary.albumArtist.lowercased().contains(trimmedSearch)
                if !matchesAlbum && !matchesArtist { continue }
            }

            let albumTracks = summary.trackIDs.compactMap { tracksByID[$0] }
            let kind = albumTracks.isEmpty
                ? AlbumTypeClassifier.classify(summary: summary)
                : AlbumTypeClassifier.classify(tracks: albumTracks)
            typeCounts[kind, default: 0] += 1

            switch query.qualityFilter {
            case .all: break
            case .hiRes: if !summary.isHiRes { continue }
            case .lossless: if !summary.isLossless { continue }
            }

            if !query.selectedTypes.isEmpty && !query.selectedTypes.contains(kind) {
                continue
            }

            cards.append(AlbumSummaryCardModel(summary: summary, releaseType: kind))
        }

        let presentCounts = AlbumType.allCases.compactMap { type -> AlbumTypeCount? in
            guard let count = typeCounts[type], count > 0 else { return nil }
            return AlbumTypeCount(type: type, count: count)
        }

        switch query.sortOption {
        case .artist:
            cards.sort { lhs, rhs in
                let c = lhs.albumArtist.localizedStandardCompare(rhs.albumArtist)
                if c != .orderedSame { return c == .orderedAscending }
                let y1 = lhs.year ?? Int.max, y2 = rhs.year ?? Int.max
                if y1 != y2 { return y1 < y2 }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
        case .title:
            cards.sort { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        case .yearNewest:
            cards.sort { lhs, rhs in
                let y1 = lhs.year ?? Int.min
                let y2 = rhs.year ?? Int.min
                if y1 != y2 { return y1 > y2 }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
        case .yearOldest:
            cards.sort { lhs, rhs in
                let y1 = lhs.year ?? Int.max
                let y2 = rhs.year ?? Int.max
                if y1 != y2 { return y1 < y2 }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
        case .trackCount:
            cards.sort { lhs, rhs in
                if lhs.trackCount != rhs.trackCount { return lhs.trackCount > rhs.trackCount }
                return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
            }
        }

        return (cards, presentCounts)
    }

    private nonisolated static func computeTypeCounts(from cards: [AlbumSummaryCardModel]) -> [AlbumTypeCount] {
        var counts: [AlbumType: Int] = [:]
        for card in cards {
            counts[card.releaseType, default: 0] += 1
        }
        return AlbumType.allCases.compactMap { type in
            guard let count = counts[type], count > 0 else { return nil }
            return AlbumTypeCount(type: type, count: count)
        }
    }

    private func invalidateTrackCacheIfRevisionsChanged(appState: AppState) {
        let current = (library: appState.libraryDataRevision, artwork: appState.artworkCacheRevision)
        guard current != cachedRevisions else { return }
        cachedRevisions = current
        openAlbumIsOutdated = true
        invalidateTrackCache()
    }

    private func showOpenAlbum(_ tracks: [Track]) {
        expandedAlbumTracks = tracks
        openAlbumIsOutdated = false
        isLoadingExpandedTracks = false
    }

    private func cacheExpandedTracks(_ tracks: [Track], forAlbumID albumID: String) {
        if expandedTracksCache[albumID] == nil {
            expandedTracksOrder.append(albumID)
            if expandedTracksOrder.count > Self.maxCachedExpandedAlbums {
                let evicted = expandedTracksOrder.removeFirst()
                expandedTracksCache.removeValue(forKey: evicted)
            }
        }
        expandedTracksCache[albumID] = tracks
    }
}

// MARK: - AppState SQLite Album Helpers

@MainActor
public extension AppState {
    /// True when the Albums Grid / Gallery should query indexed SQLite album summaries directly
    /// rather than grouping full `Track` structs in memory.
    var shouldUseSQLiteAlbumSummaries: Bool {
        isVirtualizedLibraryMode
            || libraryStats.totalTracks > 5_000
            || (allTracks.isEmpty && libraryStats.totalTracks > 0)
    }

    /// Queries SQLite album summaries directly without hydrating `allTracks`.
    func fetchAlbumSummaries(
        filter: AlbumQueryFilter = .all,
        sort: AlbumSortOrder = .albumArtist,
        search: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil
    ) async -> [AlbumSummaryCardModel] {
        let rows = (try? await database.fetchAlbumSummaries(
            filter: filter,
            sort: sort,
            search: search,
            limit: limit,
            offset: offset
        )) ?? []
        return rows.map(AlbumSummaryCardModel.init(row:))
    }

    /// The songs of all albums with this name, whoever they are by, and of their other discs. For libraries that are not in memory.
    func songsOfAlbums(named title: String) async -> [Track] {
        let token = AlbumGrouper.normalizeGroupingToken(title)
        var songs: [Track] = []
        for album in await fetchAlbumSummaries(filter: AlbumQueryFilter(includeOffline: true), search: title) {
            guard !Task.isCancelled else { return [] }
            guard AlbumGrouper.normalizeGroupingToken(AlbumGrouper.stripDiscSuffix(from: album.album).baseTitle) == token else { continue }
            songs += await fetchTracksForAlbum(album: album.album, albumArtist: album.albumArtist)
        }
        return songs
    }

    /// Loads all tracks belonging to `(album, albumArtist)` on demand via the indexed SQLite album query.
    func fetchTracksForAlbum(
        album: String,
        albumArtist: String,
        includeOffline: Bool = true
    ) async -> [Track] {
        (try? await database.fetchTracksForAlbum(
            album: album,
            albumArtist: albumArtist,
            includeOffline: includeOffline
        )) ?? []
    }

    /// The songs that `find` looks up to be played, or none when Stop was pressed or something else was started meanwhile:
    /// during a scan the database can take seconds.
    func songsUnlessStopped(_ find: @MainActor () async -> [Track]) async -> [Track] {
        let wish = newPlayWish()
        let tracks = await find()
        return (primaryState ?? self).playWishCount == wish ? tracks : []
    }

    /// Plays an album by resolving its tracks on demand from SQLite when not preloaded.
    @discardableResult
    func playAlbum(
        _ album: String,
        albumArtist: String,
        preloadedTracks: [Track]? = nil
    ) async -> [Track] {
        let tracks: [Track]
        if let preloadedTracks, !preloadedTracks.isEmpty {
            tracks = preloadedTracks
        } else {
            tracks = await songsUnlessStopped {
                await fetchTracksForAlbum(album: album, albumArtist: albumArtist, includeOffline: false)
            }
        }
        guard !tracks.isEmpty else { return [] }
        await playTracks(tracks)
        return tracks
    }

    /// Queues an album ("Play Next" or "Add to Queue") via on-demand SQLite track lookup.
    @discardableResult
    func queueAlbum(
        _ album: String,
        albumArtist: String,
        playNext: Bool = false,
        preloadedTracks: [Track]? = nil
    ) async -> [Track] {
        let tracks: [Track]
        if let preloadedTracks, !preloadedTracks.isEmpty {
            tracks = preloadedTracks
        } else {
            tracks = await fetchTracksForAlbum(album: album, albumArtist: albumArtist, includeOffline: false)
        }
        guard !tracks.isEmpty else { return [] }
        if playNext {
            self.playNext(tracks)
        } else {
            appendToQueue(tracks)
        }
        return tracks
    }

    /// Checks whether `currentTrack` belongs to the specified album card (used for Spacebar play/pause toggle).
    func isAlbumCurrentlyLoaded(album: String, albumArtist: String) -> Bool {
        guard let current = currentTrack else { return false }
        guard current.album.caseInsensitiveCompare(album) == .orderedSame else { return false }
        return current.albumArtistDisplay.caseInsensitiveCompare(albumArtist) == .orderedSame
    }

    /// Applies a read-only (library-only) cover update to all tracks of `(album, albumArtist)` directly via SQLite
    /// without touching audio files on disk or hydrating 50k–200k tracks into memory.
    @discardableResult
    func applyReadOnlyAlbumCover(
        imageData: Data,
        album: String,
        albumArtist: String
    ) async -> String? {
        guard let info = ArtworkManager.inspectImage(imageData) else { return nil }
        let existingTracks = await fetchTracksForAlbum(
            album: album,
            albumArtist: albumArtist,
            includeOffline: true
        )
        guard !existingTracks.isEmpty else { return nil }

        do {
            try await database.saveArtwork(
                hash: info.sha256,
                mimeType: info.mimeType,
                width: info.width,
                height: info.height,
                data: imageData
            )

            var affectedHashes: Set<String> = [info.sha256]
            let updatedTracks: [Track] = existingTracks.map { track in
                var copy = track
                if let oldHash = copy.artworkHash, !oldHash.isEmpty {
                    affectedHashes.insert(oldHash)
                }
                copy.artworkHash = info.sha256
                copy.artworkWidth = info.width
                copy.artworkHeight = info.height
                copy.hasFrontCover = true
                copy.userEditedFields.insert(TrackMetadataField.artwork.rawValue)
                return copy
            }

            try await database.upsertTracks(updatedTracks)
            artworkCache.invalidate(hashes: affectedHashes)
            artworkCache.store(hash: info.sha256, data: imageData)
            artworkCacheRevision &+= 1
            applyUpsertedTracks(updatedTracks)
            return info.sha256
        } catch {
            return nil
        }
    }
}

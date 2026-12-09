import CarPlay
import Foundation
import ImageIO
import SonoKeepCore
import UIKit

/// Typed payload stored in `CPListItem.userInfo` for CarPlay search results.
public enum CarPlaySearchSelection: Sendable, Hashable {
    case song(UUID)
    case album(String)
    case artist(String)
    case playlist(UUID, isSmart: Bool)
}

/// Off-main-thread thumbnail loader that downscales album artwork to CarPlay icon dimensions
/// inside a strictly bounded in-memory cache.
private final class CarPlayArtworkCache: @unchecked Sendable {
    private let cache = NSCache<NSString, UIImage>()

    init() {
        cache.countLimit = 120
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    func cachedImage(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func loadThumbnail(
        artworkHash: String,
        maxPixelSize: Int,
        database: LibraryDatabase
    ) async -> UIImage? {
        let cacheKey = "\(artworkHash)@\(maxPixelSize)"
        if let existing = cache.object(forKey: cacheKey as NSString) {
            return existing
        }

        let image: UIImage? = await Task.detached(priority: .utility) { () -> UIImage? in
            if let diskImage = Self.loadFromDiskCache(artworkHash: artworkHash, maxPixelSize: maxPixelSize) {
                return diskImage
            }
            if let cached = try? await database.fetchArtwork(hash: artworkHash) {
                return Self.downscaleImage(data: cached.data, maxPixelSize: maxPixelSize)
            }
            return nil
        }.value

        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: cacheKey as NSString, cost: max(1, cost))
        }
        return image
    }

    private static func loadFromDiskCache(artworkHash: String, maxPixelSize: Int) -> UIImage? {
        let dir = MobileAppGroup.artworkCacheDirectoryURL
        let candidates = [
            dir.appendingPathComponent("\(artworkHash).jpg"),
            dir.appendingPathComponent("\(artworkHash).jpeg"),
            dir.appendingPathComponent("\(artworkHash).png"),
            dir.appendingPathComponent(artworkHash)
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let image = makeThumbnail(from: source, maxPixelSize: maxPixelSize) {
                return image
            }
        }
        return nil
    }

    private static func downscaleImage(data: Data, maxPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return makeThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func makeThumbnail(from source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(48, maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

/// Builds offline CarPlay templates backed by `LibraryDatabase`, `AlbumGrouper`,
/// `SmartPlaylistEvaluator`, and `FuzzySearchMatcher` while respecting CarPlay list limits.
@MainActor
public final class CarPlayTemplateBuilder {
    public struct SectionInput {
        public let header: String?
        public let items: [CPListItem]

        public init(header: String? = nil, items: [CPListItem]) {
            self.header = header
            self.items = items
        }
    }

    private let router: MobileIntentRouter
    private let artworkCache = CarPlayArtworkCache()

    public init(router: MobileIntentRouter? = nil) {
        self.router = router ?? .shared
    }

    // MARK: - Limit Clamping

    public static var effectiveItemLimit: Int {
        let raw = Int(CPListTemplate.maximumItemCount)
        return raw > 0 ? raw : 12
    }

    public static var effectiveSectionLimit: Int {
        let raw = Int(CPListTemplate.maximumSectionCount)
        return raw > 0 ? raw : 4
    }

    public static var effectiveArtworkPixelSize: Int {
        let maxSize = CPListItem.maximumImageSize
        let edge = max(maxSize.width, maxSize.height)
        let points = edge > 0 ? edge : 44
        return Int((points * 2.0).rounded(.up))
    }

    /// Enforces `CPListTemplate.maximumSectionCount` and `CPListTemplate.maximumItemCount`
    /// across all sections so CarPlay never trims unexpectedly or drops required headers.
    public func cappedSections(
        _ inputs: [SectionInput],
        maxItems: Int? = nil,
        maxSections: Int? = nil
    ) -> [CPListSection] {
        let sectionBudget = max(1, maxSections ?? Self.effectiveSectionLimit)
        var remainingItems = max(1, maxItems ?? Self.effectiveItemLimit)
        var result: [CPListSection] = []

        for input in inputs {
            guard result.count < sectionBudget, remainingItems > 0 else { break }
            guard !input.items.isEmpty else { continue }
            let slice = Array(input.items.prefix(remainingItems))
            remainingItems -= slice.count
            result.append(CPListSection(items: slice, header: input.header, sectionIndexTitle: nil))
        }
        return result
    }

    // MARK: - Root Tabs

    public func makeLibraryTab(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) -> CPListTemplate {
        let albumsItem = makeCategoryItem(
            title: "Albums",
            symbol: "square.stack"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildAlbumsTemplate(
                    onPushTemplate: onPushTemplate,
                    onPresentNowPlaying: onPresentNowPlaying
                )
                onPushTemplate(template)
            }
        }

        let artistsItem = makeCategoryItem(
            title: "Artists",
            symbol: "music.mic"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildArtistsTemplate(
                    onPushTemplate: onPushTemplate,
                    onPresentNowPlaying: onPresentNowPlaying
                )
                onPushTemplate(template)
            }
        }

        let songsItem = makeCategoryItem(
            title: "Songs",
            symbol: "music.note"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildSongsTemplate(onPresentNowPlaying: onPresentNowPlaying)
                onPushTemplate(template)
            }
        }

        let recentlyAddedItem = makeCategoryItem(
            title: "Recently Added",
            symbol: "clock"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildRecentlyAddedTemplate(onPresentNowPlaying: onPresentNowPlaying)
                onPushTemplate(template)
            }
        }

        let lovedItem = makeCategoryItem(
            title: "Loved",
            symbol: "heart.fill"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildLovedTemplate(onPresentNowPlaying: onPresentNowPlaying)
                onPushTemplate(template)
            }
        }

        let sections = cappedSections([
            SectionInput(items: [albumsItem, artistsItem, songsItem, recentlyAddedItem, lovedItem])
        ])
        let template = CPListTemplate(title: "Library", sections: sections)
        template.tabTitle = "Library"
        template.tabImage = UIImage(systemName: "square.stack")
        template.emptyViewTitleVariants = ["No Music Yet"]
        template.emptyViewSubtitleVariants = ["Sync with your Mac or add files in SonoKeep."]
        return template
    }

    public func makePlaylistsTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Playlists", sections: [])
        template.tabTitle = "Playlists"
        template.tabImage = UIImage(systemName: "music.note.list")
        template.emptyViewTitleVariants = ["No Playlists"]
        template.emptyViewSubtitleVariants = ["Create playlists in SonoKeep on iPhone or Mac."]
        return template
    }

    public func makeQueueTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Queue", sections: [])
        template.tabTitle = "Queue"
        template.tabImage = UIImage(systemName: "list.bullet")
        template.emptyViewTitleVariants = ["Queue is Empty"]
        template.emptyViewSubtitleVariants = ["Pick a song, album, or playlist to start playing."]
        return template
    }

    public func makeSearchTab(delegate: CPSearchTemplateDelegate) -> CPSearchTemplate {
        let template = CPSearchTemplate()
        template.delegate = delegate
        template.tabTitle = "Search"
        template.tabImage = UIImage(systemName: "magnifyingglass")
        return template
    }

    // MARK: - Library Sub-Templates

    public func buildAlbumsTemplate(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) async -> CPListTemplate {
        let albums = await loadGroupedAlbums()
        let limit = Self.effectiveItemLimit
        let db = try? router.resolveDatabase()

        let items: [CPListItem] = albums.prefix(limit).map { album in
            let songNoun = album.trackCount == 1 ? "song" : "songs"
            let detail: String
            if let year = album.year {
                detail = "\(album.albumArtist) · \(year)"
            } else {
                detail = "\(album.albumArtist) · \(album.trackCount) \(songNoun)"
            }
            let item = CPListItem(
                text: album.title,
                detailText: detail,
                image: UIImage(systemName: "square.stack"),
                accessoryImage: nil,
                accessoryType: .disclosureIndicator
            )
            if let hash = album.artworkHash, let db {
                attachArtwork(hash: hash, to: item, database: db)
            }
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    let detailTemplate = self.buildAlbumDetailTemplate(
                        album: album,
                        onPresentNowPlaying: onPresentNowPlaying
                    )
                    onPushTemplate(detailTemplate)
                }
            }
            return item
        }

        let template = CPListTemplate(title: "Albums", sections: cappedSections([SectionInput(items: items)]))
        template.emptyViewTitleVariants = ["No Albums"]
        template.emptyViewSubtitleVariants = ["Sync with your Mac or import files in SonoKeep."]
        return template
    }

    public func buildAlbumDetailTemplate(
        album: GroupedAlbum,
        onPresentNowPlaying: @escaping () -> Void
    ) -> CPListTemplate {
        let tracks = album.tracks.filter { !$0.isOffline }
        let limit = Self.effectiveItemLimit
        let activeTrackID = router.currentQueueSnapshot().currentTrack?.id
        let isPlaying = router.currentQueueSnapshot().isPlaying

        let playAllItem = CPListItem(
            text: "Play Album",
            detailText: "\(tracks.count) \(tracks.count == 1 ? "song" : "songs")",
            image: UIImage(systemName: "play.fill")
        )
        playAllItem.handler = { [weak self] _, completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                if await self.router.play(tracks: tracks, startingAt: 0) {
                    onPresentNowPlaying()
                }
            }
        }

        var sectionInputs: [SectionInput] = [SectionInput(items: [playAllItem])]

        if album.discCount > 1 && Self.effectiveSectionLimit > 1 {
            let groupedByDisc = Dictionary(grouping: tracks.enumerated().map { ($0.offset, $0.element) }) {
                $0.1.discNumber ?? 1
            }
            for disc in groupedByDisc.keys.sorted() {
                let discTracks = groupedByDisc[disc] ?? []
                let items = discTracks.map { index, track in
                    makeTrackListItem(
                        track: track,
                        isCurrent: track.id == activeTrackID,
                        isPlaying: isPlaying,
                        showTrackNumber: true
                    ) { [weak self] completion in
                        Task { @MainActor in
                            defer { completion() }
                            guard let self else { return }
                            if await self.router.play(tracks: tracks, startingAt: index) {
                                onPresentNowPlaying()
                            }
                        }
                    }
                }
                sectionInputs.append(SectionInput(header: "Disc \(disc)", items: items))
            }
        } else {
            let trackItems = tracks.enumerated().map { index, track in
                makeTrackListItem(
                    track: track,
                    isCurrent: track.id == activeTrackID,
                    isPlaying: isPlaying,
                    showTrackNumber: true
                ) { [weak self] completion in
                    Task { @MainActor in
                        defer { completion() }
                        guard let self else { return }
                        if await self.router.play(tracks: tracks, startingAt: index) {
                            onPresentNowPlaying()
                        }
                    }
                }
            }
            sectionInputs.append(SectionInput(header: "Tracks", items: trackItems))
        }

        let template = CPListTemplate(
            title: album.title,
            sections: cappedSections(sectionInputs, maxItems: limit)
        )
        template.emptyViewTitleVariants = ["No Tracks"]
        return template
    }

    public func buildArtistsTemplate(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) async -> CPListTemplate {
        let albums = await loadGroupedAlbums()
        var grouped: [String: (name: String, albums: [GroupedAlbum], trackCount: Int)] = [:]
        for album in albums {
            let key = AlbumGrouper.normalizeGroupingToken(album.albumArtist)
            guard !key.isEmpty else { continue }
            if var existing = grouped[key] {
                existing.albums.append(album)
                existing.trackCount += album.trackCount
                grouped[key] = existing
            } else {
                grouped[key] = (album.albumArtist, [album], album.trackCount)
            }
        }

        let sortedArtists = grouped.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        let items: [CPListItem] = sortedArtists.prefix(Self.effectiveItemLimit).map { artist in
            let albumNoun = artist.albums.count == 1 ? "album" : "albums"
            let songNoun = artist.trackCount == 1 ? "song" : "songs"
            let item = CPListItem(
                text: artist.name,
                detailText: "\(artist.albums.count) \(albumNoun) · \(artist.trackCount) \(songNoun)",
                image: UIImage(systemName: "music.mic"),
                accessoryImage: nil,
                accessoryType: .disclosureIndicator
            )
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    let detail = self.buildArtistDetailTemplate(
                        artistName: artist.name,
                        albums: artist.albums,
                        onPushTemplate: onPushTemplate,
                        onPresentNowPlaying: onPresentNowPlaying
                    )
                    onPushTemplate(detail)
                }
            }
            return item
        }

        let template = CPListTemplate(title: "Artists", sections: cappedSections([SectionInput(items: items)]))
        template.emptyViewTitleVariants = ["No Artists"]
        return template
    }

    public func buildArtistDetailTemplate(
        artistName: String,
        albums: [GroupedAlbum],
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) -> CPListTemplate {
        let allArtistTracks = albums.flatMap(\.tracks).filter { !$0.isOffline }
        let db = try? router.resolveDatabase()

        let playAll = CPListItem(
            text: "Play All",
            detailText: "\(allArtistTracks.count) \(allArtistTracks.count == 1 ? "song" : "songs")",
            image: UIImage(systemName: "play.fill")
        )
        playAll.handler = { [weak self] _, completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                if await self.router.play(tracks: allArtistTracks, startingAt: 0) {
                    onPresentNowPlaying()
                }
            }
        }

        let albumItems: [CPListItem] = albums.map { album in
            let detail = album.year.map { "\($0) · \(album.trackCount) songs" } ?? "\(album.trackCount) songs"
            let item = CPListItem(
                text: album.title,
                detailText: detail,
                image: UIImage(systemName: "square.stack"),
                accessoryImage: nil,
                accessoryType: .disclosureIndicator
            )
            if let hash = album.artworkHash, let db {
                attachArtwork(hash: hash, to: item, database: db)
            }
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    let albumTemplate = self.buildAlbumDetailTemplate(
                        album: album,
                        onPresentNowPlaying: onPresentNowPlaying
                    )
                    onPushTemplate(albumTemplate)
                }
            }
            return item
        }

        let sections = cappedSections([
            SectionInput(items: [playAll]),
            SectionInput(header: "Albums", items: albumItems)
        ])
        let template = CPListTemplate(title: artistName, sections: sections)
        template.emptyViewTitleVariants = ["No Albums"]
        return template
    }

    public func buildSongsTemplate(onPresentNowPlaying: @escaping () -> Void) async -> CPListTemplate {
        let limit = Self.effectiveItemLimit
        let tracks = await loadTracks(
            sort: TrackSortSpec(field: "title", ascending: true),
            limit: limit * 2
        )
        let visible = Array(tracks.prefix(limit))
        return makeTrackListTemplate(
            title: "Songs",
            tracks: visible,
            emptyTitle: "No Songs",
            emptySubtitle: "Sync with your Mac or add files in SonoKeep.",
            onPresentNowPlaying: onPresentNowPlaying
        )
    }

    public func buildRecentlyAddedTemplate(onPresentNowPlaying: @escaping () -> Void) async -> CPListTemplate {
        let limit = Self.effectiveItemLimit
        let tracks = await loadTracks(
            sort: TrackSortSpec(field: "dateAdded", ascending: false),
            limit: limit * 2
        )
        let visible = Array(tracks.prefix(limit))
        return makeTrackListTemplate(
            title: "Recently Added",
            tracks: visible,
            emptyTitle: "No Recent Songs",
            emptySubtitle: "Newly added music will appear here.",
            onPresentNowPlaying: onPresentNowPlaying
        )
    }

    public func buildLovedTemplate(onPresentNowPlaying: @escaping () -> Void) async -> CPListTemplate {
        let limit = Self.effectiveItemLimit
        let lovedTracks = await loadLovedTracks(limit: limit)
        return makeTrackListTemplate(
            title: "Loved",
            tracks: lovedTracks,
            emptyTitle: "No Loved Songs",
            emptySubtitle: "Love songs in SonoKeep to access them here.",
            onPresentNowPlaying: onPresentNowPlaying
        )
    }

    // MARK: - Playlists Tab & Detail

    public func refreshPlaylistsTab(
        _ template: CPListTemplate,
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) async {
        let (manual, smart) = await loadPlaylists()
        let itemLimit = Self.effectiveItemLimit

        let manualBudget = smart.isEmpty ? itemLimit : max(1, itemLimit / 2)
        let manualItems = manual.prefix(manualBudget).map { playlist -> CPListItem in
            let noun = playlist.trackIDs.count == 1 ? "song" : "songs"
            let item = CPListItem(
                text: playlist.name,
                detailText: "\(playlist.trackIDs.count) \(noun)",
                image: UIImage(systemName: "music.note.list"),
                accessoryImage: nil,
                accessoryType: .disclosureIndicator
            )
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    let detail = await self.buildPlaylistDetailTemplate(
                        title: playlist.name,
                        playlistID: playlist.id,
                        isSmart: false,
                        onPresentNowPlaying: onPresentNowPlaying
                    )
                    onPushTemplate(detail)
                }
            }
            return item
        }

        let remainingBudget = max(0, itemLimit - manualItems.count)
        let smartItems = smart.prefix(remainingBudget).map { playlist -> CPListItem in
            let item = CPListItem(
                text: playlist.name,
                detailText: "Smart Playlist",
                image: UIImage(systemName: "gearshape.2"),
                accessoryImage: nil,
                accessoryType: .disclosureIndicator
            )
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    let detail = await self.buildPlaylistDetailTemplate(
                        title: playlist.name,
                        playlistID: playlist.id,
                        isSmart: true,
                        onPresentNowPlaying: onPresentNowPlaying
                    )
                    onPushTemplate(detail)
                }
            }
            return item
        }

        let sections = cappedSections([
            SectionInput(header: "Playlists", items: Array(manualItems)),
            SectionInput(header: "Smart Playlists", items: Array(smartItems))
        ])
        template.updateSections(sections)
    }

    public func buildPlaylistDetailTemplate(
        title: String,
        playlistID: UUID,
        isSmart: Bool,
        onPresentNowPlaying: @escaping () -> Void
    ) async -> CPListTemplate {
        let tracks = (try? await router.resolvePlaylistTracks(id: playlistID, isSmart: isSmart)) ?? []
        let activeTrackID = router.currentQueueSnapshot().currentTrack?.id
        let isPlaying = router.currentQueueSnapshot().isPlaying
        let db = try? router.resolveDatabase()

        guard !tracks.isEmpty else {
            let empty = CPListTemplate(title: title, sections: [])
            empty.emptyViewTitleVariants = ["Empty Playlist"]
            empty.emptyViewSubtitleVariants = ["No matching local tracks."]
            return empty
        }

        let playAll = CPListItem(
            text: "Play Playlist",
            detailText: "\(tracks.count) \(tracks.count == 1 ? "song" : "songs")",
            image: UIImage(systemName: "play.fill")
        )
        playAll.handler = { [weak self] _, completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                if await self.router.play(tracks: tracks, startingAt: 0) {
                    onPresentNowPlaying()
                }
            }
        }

        let maxTrackItems = max(1, Self.effectiveItemLimit - 1)
        let trackItems = tracks.prefix(maxTrackItems).enumerated().map { index, track in
            let item = makeTrackListItem(
                track: track,
                isCurrent: track.id == activeTrackID,
                isPlaying: isPlaying,
                showTrackNumber: false
            ) { [weak self] completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    if await self.router.play(tracks: tracks, startingAt: index) {
                        onPresentNowPlaying()
                    }
                }
            }
            if let hash = track.artworkHash, let db {
                attachArtwork(hash: hash, to: item, database: db)
            }
            return item
        }

        let sections = cappedSections([
            SectionInput(items: [playAll]),
            SectionInput(header: "Songs", items: trackItems)
        ])
        return CPListTemplate(title: title, sections: sections)
    }

    // MARK: - Queue & Saved Queues

    public func refreshQueueTab(
        _ template: CPListTemplate,
        onPresentNowPlaying: @escaping () -> Void
    ) async {
        let sections = await buildQueueSections(onPresentNowPlaying: onPresentNowPlaying) { [weak self, weak template] in
            guard let self, let template else { return }
            await self.refreshQueueTab(template, onPresentNowPlaying: onPresentNowPlaying)
        }
        template.updateSections(sections)
    }

    public func buildUpNextTemplate(onPresentNowPlaying: @escaping () -> Void) async -> CPListTemplate {
        let template = CPListTemplate(title: "Up Next", sections: [])
        template.emptyViewTitleVariants = ["Queue is Empty"]
        template.emptyViewSubtitleVariants = ["Start playing music to view your queue."]
        let sections = await buildQueueSections(onPresentNowPlaying: onPresentNowPlaying) { [weak self, weak template] in
            guard let self, let template else { return }
            let refreshed = await self.buildQueueSections(onPresentNowPlaying: onPresentNowPlaying, onQueueChanged: {})
            template.updateSections(refreshed)
        }
        template.updateSections(sections)
        return template
    }

    public func buildCurrentAlbumTemplate(onPresentNowPlaying: @escaping () -> Void) async -> CPListTemplate? {
        guard let currentTrack = router.currentQueueSnapshot().currentTrack else {
            return nil
        }
        let targetKey = AlbumGrouper.canonicalAlbumKey(for: currentTrack)
        let albums = await loadGroupedAlbums()
        guard let album = albums.first(where: { $0.id == targetKey }) else {
            return nil
        }
        return buildAlbumDetailTemplate(album: album, onPresentNowPlaying: onPresentNowPlaying)
    }

    private func buildQueueSections(
        onPresentNowPlaying: @escaping () -> Void,
        onQueueChanged: @escaping () async -> Void
    ) async -> [CPListSection] {
        let snapshot = router.currentQueueSnapshot()
        let savedQueues = await loadSavedQueues(liveFallback: snapshot.savedQueues)
        let totalLimit = Self.effectiveItemLimit
        let db = try? router.resolveDatabase()

        let savedBudget = savedQueues.isEmpty ? 0 : min(savedQueues.count, max(2, totalLimit / 3))
        let upNextBudget = max(1, totalLimit - savedBudget)

        var upNextItems: [CPListItem] = []
        if !snapshot.queue.isEmpty {
            let startIdx = max(0, min(snapshot.currentIndex, snapshot.queue.count - 1))
            let endIdx = min(snapshot.queue.count, startIdx + upNextBudget)
            for idx in startIdx..<endIdx {
                let track = snapshot.queue[idx]
                let isCurrent = idx == snapshot.currentIndex
                let item = makeTrackListItem(
                    track: track,
                    isCurrent: isCurrent,
                    isPlaying: snapshot.isPlaying,
                    showTrackNumber: false
                ) { [weak self] completion in
                    Task { @MainActor in
                        defer { completion() }
                        guard let self else { return }
                        if await self.router.play(tracks: snapshot.queue, startingAt: idx) {
                            await onQueueChanged()
                            onPresentNowPlaying()
                        }
                    }
                }
                if let hash = track.artworkHash, let db {
                    attachArtwork(hash: hash, to: item, database: db)
                }
                upNextItems.append(item)
            }
        }

        let savedItems: [CPListItem] = savedQueues.prefix(savedBudget).map { saved in
            let noun = saved.trackIDs.count == 1 ? "song" : "songs"
            let isActive = saved.id == snapshot.activeSavedQueueID
            let detail = isActive ? "Active · \(saved.trackIDs.count) \(noun)" : "\(saved.trackIDs.count) \(noun)"
            let item = CPListItem(
                text: saved.name,
                detailText: detail,
                image: UIImage(systemName: isActive ? "checkmark.circle.fill" : "list.bullet.rectangle.stack")
            )
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    if await self.router.switchSavedQueue(id: saved.id) {
                        await onQueueChanged()
                        onPresentNowPlaying()
                    }
                }
            }
            return item
        }

        return cappedSections([
            SectionInput(header: "Up Next", items: upNextItems),
            SectionInput(header: "Saved Queues", items: savedItems)
        ])
    }

    // MARK: - Search Result Builders

    public func buildFlatSearchItems(from results: FuzzyLibrarySearchResults) -> [CPListItem] {
        let limit = Self.effectiveItemLimit
        var items: [CPListItem] = []
        items.reserveCapacity(limit)

        for song in results.songs where items.count < limit {
            let detail = song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)"
            let item = CPListItem(
                text: song.title,
                detailText: detail,
                image: UIImage(systemName: "music.note")
            )
            item.userInfo = CarPlaySearchSelection.song(song.trackID)
            items.append(item)
        }

        for album in results.albums where items.count < limit {
            let item = CPListItem(
                text: album.album,
                detailText: "Album · \(album.albumArtist)",
                image: UIImage(systemName: "square.stack")
            )
            item.userInfo = CarPlaySearchSelection.album(album.albumKey)
            items.append(item)
        }

        for artist in results.artists where items.count < limit {
            let noun = artist.trackCount == 1 ? "song" : "songs"
            let item = CPListItem(
                text: artist.name,
                detailText: "Artist · \(artist.trackCount) \(noun)",
                image: UIImage(systemName: "music.mic")
            )
            item.userInfo = CarPlaySearchSelection.artist(artist.name)
            items.append(item)
        }

        for playlist in results.playlists where items.count < limit {
            let kindLabel = playlist.isSmart ? "Smart Playlist" : "Playlist"
            let item = CPListItem(
                text: playlist.name,
                detailText: kindLabel,
                image: UIImage(systemName: playlist.isSmart ? "gearshape.2" : "music.note.list")
            )
            item.userInfo = CarPlaySearchSelection.playlist(playlist.playlistID, isSmart: playlist.isSmart)
            items.append(item)
        }

        return items
    }

    public func buildSearchResultsTemplate(
        query: String,
        results: FuzzyLibrarySearchResults,
        onSelect: @escaping (CarPlaySearchSelection) async -> Void
    ) -> CPListTemplate {
        let perCategoryCap = max(2, Self.effectiveItemLimit / 4)

        let songItems = results.songs.prefix(perCategoryCap).map { song -> CPListItem in
            let item = CPListItem(
                text: song.title,
                detailText: song.artist,
                image: UIImage(systemName: "music.note")
            )
            item.handler = { _, completion in
                Task { @MainActor in
                    defer { completion() }
                    await onSelect(.song(song.trackID))
                }
            }
            return item
        }

        let albumItems = results.albums.prefix(perCategoryCap).map { album -> CPListItem in
            let item = CPListItem(
                text: album.album,
                detailText: album.albumArtist,
                image: UIImage(systemName: "square.stack")
            )
            item.handler = { _, completion in
                Task { @MainActor in
                    defer { completion() }
                    await onSelect(.album(album.albumKey))
                }
            }
            return item
        }

        let artistItems = results.artists.prefix(perCategoryCap).map { artist -> CPListItem in
            let item = CPListItem(
                text: artist.name,
                detailText: "\(artist.trackCount) \(artist.trackCount == 1 ? "song" : "songs")",
                image: UIImage(systemName: "music.mic")
            )
            item.handler = { _, completion in
                Task { @MainActor in
                    defer { completion() }
                    await onSelect(.artist(artist.name))
                }
            }
            return item
        }

        let playlistItems = results.playlists.prefix(perCategoryCap).map { playlist -> CPListItem in
            let item = CPListItem(
                text: playlist.name,
                detailText: playlist.isSmart ? "Smart Playlist" : "Playlist",
                image: UIImage(systemName: playlist.isSmart ? "gearshape.2" : "music.note.list")
            )
            item.handler = { _, completion in
                Task { @MainActor in
                    defer { completion() }
                    await onSelect(.playlist(playlist.playlistID, isSmart: playlist.isSmart))
                }
            }
            return item
        }

        let sections = cappedSections([
            SectionInput(header: "Songs", items: Array(songItems)),
            SectionInput(header: "Albums", items: Array(albumItems)),
            SectionInput(header: "Artists", items: Array(artistItems)),
            SectionInput(header: "Playlists", items: Array(playlistItems))
        ])

        let template = CPListTemplate(title: query.isEmpty ? "Search" : query, sections: sections)
        template.emptyViewTitleVariants = ["No Results"]
        template.emptyViewSubtitleVariants = ["Try a different song, album, artist, or playlist."]
        return template
    }

    // MARK: - Helpers

    private func makeCategoryItem(
        title: String,
        symbol: String,
        action: @escaping (@escaping () -> Void) -> Void
    ) -> CPListItem {
        let item = CPListItem(
            text: title,
            detailText: nil,
            image: UIImage(systemName: symbol),
            accessoryImage: nil,
            accessoryType: .disclosureIndicator
        )
        item.handler = { _, completion in
            action(completion)
        }
        return item
    }

    private func makeTrackListTemplate(
        title: String,
        tracks: [Track],
        emptyTitle: String,
        emptySubtitle: String,
        onPresentNowPlaying: @escaping () -> Void
    ) -> CPListTemplate {
        let activeTrackID = router.currentQueueSnapshot().currentTrack?.id
        let isPlaying = router.currentQueueSnapshot().isPlaying
        let db = try? router.resolveDatabase()

        let items = tracks.enumerated().map { index, track in
            let item = makeTrackListItem(
                track: track,
                isCurrent: track.id == activeTrackID,
                isPlaying: isPlaying,
                showTrackNumber: false
            ) { [weak self] completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    if await self.router.play(tracks: tracks, startingAt: index) {
                        onPresentNowPlaying()
                    }
                }
            }
            if let hash = track.artworkHash, let db {
                attachArtwork(hash: hash, to: item, database: db)
            }
            return item
        }

        let template = CPListTemplate(title: title, sections: cappedSections([SectionInput(items: items)]))
        template.emptyViewTitleVariants = [emptyTitle]
        template.emptyViewSubtitleVariants = [emptySubtitle]
        return template
    }

    private func makeTrackListItem(
        track: Track,
        isCurrent: Bool,
        isPlaying: Bool,
        showTrackNumber: Bool,
        action: @escaping (@escaping () -> Void) -> Void
    ) -> CPListItem {
        let primaryText: String
        if showTrackNumber, let num = track.trackNumber {
            primaryText = "\(num). \(track.displayTitle)"
        } else {
            primaryText = track.displayTitle
        }

        let detailText: String
        if !track.album.isEmpty && !showTrackNumber {
            detailText = "\(track.artistDisplay) · \(track.album)"
        } else {
            detailText = track.artistDisplay
        }

        let item = CPListItem(
            text: primaryText,
            detailText: detailText,
            image: UIImage(systemName: "music.note")
        )
        item.isPlaying = isCurrent && isPlaying
        item.playingIndicatorLocation = .leading
        item.handler = { _, completion in
            action(completion)
        }
        return item
    }

    private func attachArtwork(hash: String, to item: CPListItem, database: LibraryDatabase) {
        let pixelSize = Self.effectiveArtworkPixelSize
        let cacheKey = "\(hash)@\(pixelSize)"
        if let cached = artworkCache.cachedImage(for: cacheKey) {
            item.setImage(cached)
            return
        }
        Task { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            if let image = await self.artworkCache.loadThumbnail(
                artworkHash: hash,
                maxPixelSize: pixelSize,
                database: database
            ) {
                item.setImage(image)
            }
        }
    }

    // MARK: - Offline SQLite Loaders

    private func loadGroupedAlbums() async -> [GroupedAlbum] {
        guard let db = try? router.resolveDatabase() else { return [] }
        return (try? await db.fetchGroupedAlbums(includeOffline: false)) ?? []
    }

    private func loadTracks(sort: TrackSortSpec, limit: Int) async -> [Track] {
        guard let db = try? router.resolveDatabase() else { return [] }
        let fetched = (try? await db.fetchAllTracks(sort: sort, limit: limit, offset: 0)) ?? []
        return fetched.filter { !$0.isOffline }
    }

    private func loadLovedTracks(limit: Int) async -> [Track] {
        guard let db = try? router.resolveDatabase() else { return [] }
        let all = (try? await db.fetchAllTracks(sort: TrackSortSpec(field: "title", ascending: true))) ?? []
        return Array(all.filter { $0.isLoved && !$0.isOffline }.prefix(limit))
    }

    private func loadPlaylists() async -> ([ManualPlaylist], [SmartPlaylist]) {
        guard let db = try? router.resolveDatabase() else { return ([], []) }
        let manual = (try? await db.fetchManualPlaylists()) ?? []
        let smart = (try? await db.fetchSmartPlaylists()) ?? []
        return (manual, smart)
    }

    private func loadSavedQueues(liveFallback: [SavedQueue]) async -> [SavedQueue] {
        if !liveFallback.isEmpty {
            return liveFallback
        }
        guard let db = try? router.resolveDatabase() else { return [] }
        return (try? await db.fetchSavedQueues()) ?? []
    }
}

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

        // Reuse the unified MobileArtworkCache (.img + thumb_<hash>_<px>.jpg) so CarPlay gets
        // disk cache hits instead of re-reading SQLite BLOBs on every browse tap.
        MobileArtworkCache.shared.configure(database: database)
        let image = await MobileArtworkCache.shared.loadImage(
            artworkHash: artworkHash,
            trackFilePath: nil,
            maxPixelSize: max(48, maxPixelSize)
        )

        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: cacheKey as NSString, cost: max(1, cost))
        }
        return image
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

    /// Dynamically allocates CarPlay list slots between manual and smart playlists so neither
    /// section wastes unused capacity when the other section has fewer items than half the limit.
    public static func allocatePlaylistBudgets(
        manualCount: Int,
        smartCount: Int,
        limit: Int
    ) -> (manual: Int, smart: Int) {
        let safeLimit = max(0, limit)
        let safeManual = max(0, manualCount)
        let safeSmart = max(0, smartCount)
        guard safeLimit > 0 else { return (0, 0) }
        if safeManual + safeSmart <= safeLimit {
            return (safeManual, safeSmart)
        }
        let targetManual = max(1, safeLimit / 2)
        let targetSmart = max(0, safeLimit - targetManual)
        var manual = min(safeManual, targetManual)
        var smart = min(safeSmart, targetSmart)
        var remaining = safeLimit - (manual + smart)
        if remaining > 0 && manual < safeManual {
            let add = min(remaining, safeManual - manual)
            manual += add
            remaining -= add
        }
        if remaining > 0 && smart < safeSmart {
            let add = min(remaining, safeSmart - smart)
            smart += add
        }
        return (manual, smart)
    }

    // MARK: - Root Tabs

    public func makeLibraryTab(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) -> CPListTemplate {
        let sections = cappedSections([
            SectionInput(header: "Library", items: makeLibraryCategoryItems(
                onPushTemplate: onPushTemplate,
                onPresentNowPlaying: onPresentNowPlaying
            ))
        ])
        let template = CPListTemplate(title: "Library", sections: sections)
        template.tabTitle = "Library"
        template.tabImage = UIImage(systemName: "square.stack")
        template.emptyViewTitleVariants = ["No Music Yet"]
        template.emptyViewSubtitleVariants = ["Sync with your Mac or add files in SonoKeep."]
        return template
    }

    /// Updates the Library root tab with a one-tap "Continue Listening" section (active song or
    /// most recent saved queues) above standard Library categories while respecting CarPlay caps.
    public func refreshLibraryTab(
        _ template: CPListTemplate,
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) async {
        let snapshot = router.currentQueueSnapshot()
        let savedQueues = await loadSavedQueues(liveFallback: snapshot.savedQueues)
        let db = try? router.resolveDatabase()

        var continueItems: [CPListItem] = []
        if let currentTrack = snapshot.currentTrack {
            let item = CPListItem(
                text: snapshot.isPlaying ? "Now Playing: \(currentTrack.displayTitle)" : "Resume: \(currentTrack.displayTitle)",
                detailText: currentTrack.artistDisplay.isEmpty ? "Tap to listen" : currentTrack.artistDisplay,
                image: UIImage(systemName: snapshot.isPlaying ? "waveform" : "play.circle.fill")
            )
            item.isPlaying = snapshot.isPlaying
            if let hash = currentTrack.artworkHash, let db {
                attachArtwork(hash: hash, to: item, database: db)
            }
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    if !self.router.currentQueueSnapshot().isPlaying {
                        await self.router.setPlaying(true)
                    }
                    onPresentNowPlaying()
                }
            }
            continueItems.append(item)
        }

        let recentQueues = savedQueues
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(continueItems.isEmpty ? 2 : 1)
        for saved in recentQueues {
            let noun = saved.trackIDs.count == 1 ? "song" : "songs"
            let item = CPListItem(
                text: saved.name,
                detailText: "Saved Queue · \(saved.trackIDs.count) \(noun)",
                image: UIImage(systemName: "list.bullet.rectangle")
            )
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    if await self.router.resumeLastOrFirstSavedQueue(targetSavedQueueID: saved.id) {
                        onPresentNowPlaying()
                    }
                }
            }
            continueItems.append(item)
        }

        let categoryItems = makeLibraryCategoryItems(
            onPushTemplate: onPushTemplate,
            onPresentNowPlaying: onPresentNowPlaying
        )
        var inputs: [SectionInput] = []
        if !continueItems.isEmpty && Self.effectiveSectionLimit > 1 {
            inputs.append(SectionInput(header: "Continue Listening", items: continueItems))
        }
        inputs.append(SectionInput(header: continueItems.isEmpty ? nil : "Browse Library", items: categoryItems))
        template.updateSections(cappedSections(inputs))
    }

    private func makeLibraryCategoryItems(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) -> [CPListItem] {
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

        return [albumsItem, artistsItem, songsItem, recentlyAddedItem, lovedItem]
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
        template.emptyViewTitleVariants = ["Queue Is Empty"]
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
        guard !tracks.isEmpty else {
            let empty = CPListTemplate(title: album.title, sections: [])
            empty.emptyViewTitleVariants = ["No Songs"]
            empty.emptyViewSubtitleVariants = ["No local songs available for this album."]
            return empty
        }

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
                if await self.router.play(tracks: tracks, startingAt: 0, sourceLabel: album.title) {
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
                            if await self.router.play(tracks: tracks, startingAt: index, sourceLabel: album.title) {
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
                        if await self.router.play(tracks: tracks, startingAt: index, sourceLabel: album.title) {
                            onPresentNowPlaying()
                        }
                    }
                }
            }
            sectionInputs.append(SectionInput(header: "Songs", items: trackItems))
        }

        let template = CPListTemplate(
            title: album.title,
            sections: cappedSections(sectionInputs, maxItems: limit)
        )
        template.emptyViewTitleVariants = ["No Songs"]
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

        var sectionInputs: [SectionInput] = []
        if !allArtistTracks.isEmpty {
            let playAll = CPListItem(
                text: "Play All",
                detailText: "\(allArtistTracks.count) \(allArtistTracks.count == 1 ? "song" : "songs")",
                image: UIImage(systemName: "play.fill")
            )
            playAll.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    if await self.router.play(tracks: allArtistTracks, startingAt: 0, sourceLabel: artistName) {
                        onPresentNowPlaying()
                    }
                }
            }
            sectionInputs.append(SectionInput(items: [playAll]))
        }

        let maxAlbumItems = max(1, Self.effectiveItemLimit - (allArtistTracks.isEmpty ? 0 : 1))
        let albumItems: [CPListItem] = albums.prefix(maxAlbumItems).map { album in
            let songNoun = album.trackCount == 1 ? "song" : "songs"
            let detail = album.year.map { "\($0) · \(album.trackCount) \(songNoun)" } ?? "\(album.trackCount) \(songNoun)"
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

        if !albumItems.isEmpty {
            sectionInputs.append(SectionInput(header: "Albums", items: albumItems))
        }

        let sections = cappedSections(sectionInputs)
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
        let budgets = Self.allocatePlaylistBudgets(
            manualCount: manual.count,
            smartCount: smart.count,
            limit: itemLimit
        )
        let manualItems = manual.prefix(budgets.manual).map { playlist -> CPListItem in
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

        let smartItems = smart.prefix(budgets.smart).map { playlist -> CPListItem in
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
            empty.emptyViewSubtitleVariants = ["No matching local songs."]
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
                if await self.router.play(tracks: tracks, startingAt: 0, sourceLabel: title) {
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
                    if await self.router.play(tracks: tracks, startingAt: index, sourceLabel: title) {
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
        template.emptyViewTitleVariants = ["Queue Is Empty"]
        template.emptyViewSubtitleVariants = ["Start playing music to view your queue."]
        await refreshUpNextTemplate(template, onPresentNowPlaying: onPresentNowPlaying)
        return template
    }

    public func refreshUpNextTemplate(
        _ template: CPListTemplate,
        onPresentNowPlaying: @escaping () -> Void
    ) async {
        let sections = await buildQueueSections(onPresentNowPlaying: onPresentNowPlaying) { [weak self, weak template] in
            guard let self, let template else { return }
            await self.refreshUpNextTemplate(template, onPresentNowPlaying: onPresentNowPlaying)
        }
        template.updateSections(sections)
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
        let hasCurrentItem = snapshot.queue.indices.contains(snapshot.currentIndex)
        let nowPlayingReserve = hasCurrentItem ? 1 : 0
        let upNextBudget = max(0, totalLimit - savedBudget - nowPlayingReserve)

        var nowPlayingItems: [CPListItem] = []
        var upNextItems: [CPListItem] = []

        if hasCurrentItem {
            let currentIdx = snapshot.currentIndex
            let currentTrack = snapshot.queue[currentIdx]
            let currentItem = makeTrackListItem(
                track: currentTrack,
                isCurrent: true,
                isPlaying: snapshot.isPlaying,
                showTrackNumber: false
            ) { completion in
                // Tapping the already-current song should present Now Playing cleanly without
                // restarting playback at 0:00 or unpausing unexpectedly (H1).
                Task { @MainActor in
                    defer { completion() }
                    onPresentNowPlaying()
                }
            }
            if let hash = currentTrack.artworkHash, let db {
                attachArtwork(hash: hash, to: currentItem, database: db)
            }
            nowPlayingItems.append(currentItem)

            let upcomingStart = currentIdx + 1
            if upcomingStart < snapshot.queue.count && upNextBudget > 0 {
                let endIdx = min(snapshot.queue.count, upcomingStart + upNextBudget)
                for idx in upcomingStart..<endIdx {
                    let track = snapshot.queue[idx]
                    let item = makeTrackListItem(
                        track: track,
                        isCurrent: false,
                        isPlaying: snapshot.isPlaying,
                        showTrackNumber: false
                    ) { [weak self] completion in
                        Task { @MainActor in
                            defer { completion() }
                            guard let self else { return }
                            if await self.router.playQueueTrack(id: track.id, fallbackOccurrenceIndex: idx) {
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
        }

        let savedItems: [CPListItem] = savedQueues.prefix(savedBudget).map { saved in
            let noun = saved.trackIDs.count == 1 ? "song" : "songs"
            let isActive = saved.id == snapshot.activeSavedQueueID
            let detail = isActive ? "Active · \(saved.trackIDs.count) \(noun)" : "\(saved.trackIDs.count) \(noun)"
            let item = CPListItem(
                text: saved.name,
                detailText: detail,
                image: UIImage(systemName: isActive ? "checkmark.circle.fill" : "list.bullet.rectangle")
            )
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    if await self.router.resumeLastOrFirstSavedQueue(targetSavedQueueID: saved.id) {
                        await onQueueChanged()
                        onPresentNowPlaying()
                    }
                }
            }
            return item
        }

        return cappedSections([
            SectionInput(header: "Now Playing", items: nowPlayingItems),
            SectionInput(header: "Up Next", items: upNextItems),
            SectionInput(header: "Saved Queues", items: savedItems)
        ])
    }

    // MARK: - Search Result Builders

    public func buildFlatSearchItems(from results: FuzzyLibrarySearchResults) -> [CPListItem] {
        let limit = Self.effectiveItemLimit
        guard limit > 0 else { return [] }

        let songCount = min(results.songs.count, limit)
        let albumCount = min(results.albums.count, limit)
        let artistCount = min(results.artists.count, limit)
        let playlistCount = min(results.playlists.count, limit)
        let availableCounts = [songCount, albumCount, artistCount, playlistCount]
        let activeBucketCount = availableCounts.filter { $0 > 0 }.count
        guard activeBucketCount > 0 else { return [] }

        // Allocate balanced per-category caps first so abundant songs never starve albums, artists, or playlists,
        // then backfill any leftover slots across categories that still have remaining matches.
        var allocations = [0, 0, 0, 0]
        var remaining = limit
        let baseCap = max(1, limit / activeBucketCount)
        for idx in 0..<4 where availableCounts[idx] > 0 && remaining > 0 {
            let take = min(availableCounts[idx], baseCap, remaining)
            allocations[idx] = take
            remaining -= take
        }
        while remaining > 0 {
            var allocatedInPass = false
            for idx in 0..<4 where remaining > 0 && allocations[idx] < availableCounts[idx] {
                allocations[idx] += 1
                remaining -= 1
                allocatedInPass = true
            }
            if !allocatedInPass {
                break
            }
        }

        var items: [CPListItem] = []
        items.reserveCapacity(limit)

        for song in results.songs.prefix(allocations[0]) {
            let detail = song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)"
            let item = CPListItem(
                text: song.title,
                detailText: detail,
                image: UIImage(systemName: "music.note")
            )
            item.userInfo = CarPlaySearchSelection.song(song.trackID)
            items.append(item)
        }

        for album in results.albums.prefix(allocations[1]) {
            let item = CPListItem(
                text: album.album,
                detailText: "Album · \(album.albumArtist)",
                image: UIImage(systemName: "square.stack")
            )
            item.userInfo = CarPlaySearchSelection.album(album.albumKey)
            items.append(item)
        }

        for artist in results.artists.prefix(allocations[2]) {
            let noun = artist.trackCount == 1 ? "song" : "songs"
            let item = CPListItem(
                text: artist.name,
                detailText: "Artist · \(artist.trackCount) \(noun)",
                image: UIImage(systemName: "music.mic")
            )
            item.userInfo = CarPlaySearchSelection.artist(artist.name)
            items.append(item)
        }

        for playlist in results.playlists.prefix(allocations[3]) {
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
                    if await self.router.play(tracks: tracks, startingAt: index, sourceLabel: title) {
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
        let ids = (try? await db.fetchOrderedTrackIDs(
            query: "loved:true",
            sort: TrackSortSpec(field: "title", ascending: true),
            onlineOnly: true,
            limit: limit
        )) ?? []
        guard !ids.isEmpty else { return [] }
        return (try? await db.fetchTracks(ids: ids)) ?? []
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

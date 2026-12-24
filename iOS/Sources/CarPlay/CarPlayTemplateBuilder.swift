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
            SectionInput(header: String(localized: "Library"), items: makeLibraryCategoryItems(
                onPushTemplate: onPushTemplate,
                onPresentNowPlaying: onPresentNowPlaying
            ))
        ])
        let template = CPListTemplate(title: String(localized: "Library"), sections: sections)
        template.tabTitle = String(localized: "Library")
        template.tabImage = UIImage(systemName: "square.stack")
        template.emptyViewTitleVariants = [String(localized: "No Music Yet")]
        template.emptyViewSubtitleVariants = [String(localized: "Sync with your Mac or add files in SonoKeep.")]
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
                text: snapshot.isPlaying
                    ? String(localized: "Now Playing: \(currentTrack.displayTitle)")
                    : String(localized: "Resume: \(currentTrack.displayTitle)"),
                detailText: currentTrack.artistDisplay.isEmpty ? String(localized: "Tap to listen") : currentTrack.artistDisplay,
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
                        await self.router.resumeSong()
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
            let noun = saved.trackIDs.count == 1 ? String(localized: "song") : String(localized: "songs")
            let item = CPListItem(
                text: saved.name,
                detailText: String(localized: "Saved Queue · \(saved.trackIDs.count) \(noun)"),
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
            inputs.append(SectionInput(header: String(localized: "Continue Listening"), items: continueItems))
        }
        inputs.append(SectionInput(header: continueItems.isEmpty ? nil : String(localized: "Browse Library"), items: categoryItems))
        template.updateSections(cappedSections(inputs))
    }

    private func makeLibraryCategoryItems(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) -> [CPListItem] {
        let shuffleAllItem = CPListItem(
            text: String(localized: "Shuffle All"),
            detailText: String(localized: "Play your entire local library shuffled"),
            image: UIImage(systemName: "shuffle")
        )
        shuffleAllItem.handler = { [weak self] _, completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let allTracks = await self.loadAllLocalTracks()
                guard !allTracks.isEmpty else { return }
                if await self.router.play(tracks: allTracks.shuffled(), startingAt: 0, sourceLabel: String(localized: "Shuffle All")) {
                    onPresentNowPlaying()
                }
            }
        }

        let albumsItem = makeCategoryItem(
            title: String(localized: "Albums"),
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
            title: String(localized: "Artists"),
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
            title: String(localized: "Songs"),
            symbol: "music.note"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildSongsTemplate(onPresentNowPlaying: onPresentNowPlaying)
                onPushTemplate(template)
            }
        }

        let foldersItem = makeCategoryItem(
            title: String(localized: "Folders"),
            symbol: "folder"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildFoldersTemplate(
                    onPushTemplate: onPushTemplate,
                    onPresentNowPlaying: onPresentNowPlaying
                )
                onPushTemplate(template)
            }
        }

        let genresItem = makeCategoryItem(
            title: String(localized: "Genres"),
            symbol: "guitars"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildGenresTemplate(
                    onPushTemplate: onPushTemplate,
                    onPresentNowPlaying: onPresentNowPlaying
                )
                onPushTemplate(template)
            }
        }

        let composersItem = makeCategoryItem(
            title: String(localized: "Composers"),
            symbol: "music.quarternote.3"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildComposersTemplate(
                    onPushTemplate: onPushTemplate,
                    onPresentNowPlaying: onPresentNowPlaying
                )
                onPushTemplate(template)
            }
        }

        let recentlyAddedItem = makeCategoryItem(
            title: String(localized: "Recently Added"),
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
            title: String(localized: "Loved"),
            symbol: "heart.fill"
        ) { [weak self] completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                let template = await self.buildLovedTemplate(onPresentNowPlaying: onPresentNowPlaying)
                onPushTemplate(template)
            }
        }

        return [
            shuffleAllItem,
            albumsItem,
            artistsItem,
            songsItem,
            foldersItem,
            genresItem,
            composersItem,
            recentlyAddedItem,
            lovedItem
        ]
    }

    public func makePlaylistsTab() -> CPListTemplate {
        let template = CPListTemplate(title: String(localized: "Playlists"), sections: [])
        template.tabTitle = String(localized: "Playlists")
        template.tabImage = UIImage(systemName: "music.note.list")
        template.emptyViewTitleVariants = [String(localized: "No Playlists")]
        template.emptyViewSubtitleVariants = [String(localized: "Create playlists in SonoKeep on iPhone or Mac.")]
        return template
    }

    public func makeQueueTab() -> CPListTemplate {
        let template = CPListTemplate(title: String(localized: "Queue"), sections: [])
        template.tabTitle = String(localized: "Queue")
        template.tabImage = UIImage(systemName: "list.bullet")
        template.emptyViewTitleVariants = [String(localized: "Queue Is Empty")]
        template.emptyViewSubtitleVariants = [String(localized: "Pick a song, album, or playlist to start playing.")]
        return template
    }

    public func makeSearchTab(delegate: CPSearchTemplateDelegate) -> CPSearchTemplate {
        let template = CPSearchTemplate()
        template.delegate = delegate
        template.tabTitle = String(localized: "Search")
        template.tabImage = UIImage(systemName: "magnifyingglass")
        return template
    }

    // MARK: - A–Z Letter Bucket Helpers (100% Large Library Reachability)

    public static func alphabeticalBucketKey(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "#" }
        let folded = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let stripped: String
        if folded.hasPrefix("the ") && folded.count > 4 {
            stripped = String(folded.dropFirst(4))
        } else {
            stripped = folded
        }
        guard let firstScalar = stripped.unicodeScalars.first(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return "#"
        }
        let upper = String(firstScalar).uppercased()
        if let ascii = upper.unicodeScalars.first?.value, (65...90).contains(ascii) {
            return upper
        }
        return "#"
    }

    public static func sortedBucketKeys(_ keys: some Sequence<String>) -> [String] {
        Array(Set(keys)).sorted { lhs, rhs in
            if lhs == "#" { return false }
            if rhs == "#" { return true }
            return lhs < rhs
        }
    }

    // MARK: - Bounded In-Place A–Z & Paginated Browser (Respects CarPlay 5-Template Stack Budget)

    /// Manages in-place `CPListTemplate.updateSections(...)` navigation for large A–Z libraries
    /// (ranges -> letters -> pages) so browsing arbitrarily large libraries uses 0 extra `pushTemplate`
    /// levels and stays strictly inside CarPlay's 5-template stack budget.
    @MainActor
    private final class InPlaceAlphabeticalBrowser<Item> {
        private enum Mode {
            case topIndex
            case letterGroup(rangeTitle: String, letters: [String])
            case itemsPage(headerTitle: String, entries: [Item], pageIndex: Int, backTitle: String, returnToGroup: (rangeTitle: String, letters: [String])?)
        }

        private weak var template: CPListTemplate?
        private let title: String
        private let buckets: [String: [Item]]
        private let orderedLetters: [String]
        private let nounSingular: String
        private let nounPlural: String
        private let symbol: String
        private let limit: Int
        private let sectionLimit: Int
        private let makeLeafItems: ([Item]) -> [CPListItem]
        private let cappedSections: ([SectionInput]) -> [CPListSection]

        init(
            template: CPListTemplate,
            title: String,
            buckets: [String: [Item]],
            orderedLetters: [String],
            nounSingular: String,
            nounPlural: String,
            symbol: String,
            limit: Int,
            sectionLimit: Int,
            makeLeafItems: @escaping ([Item]) -> [CPListItem],
            cappedSections: @escaping ([SectionInput]) -> [CPListSection]
        ) {
            self.template = template
            self.title = title
            self.buckets = buckets
            self.orderedLetters = orderedLetters
            self.nounSingular = nounSingular
            self.nounPlural = nounPlural
            self.symbol = symbol
            self.limit = max(2, limit)
            self.sectionLimit = max(1, sectionLimit)
            self.makeLeafItems = makeLeafItems
            self.cappedSections = cappedSections
        }

        func renderTopIndex() {
            render(.topIndex)
        }

        private func render(_ mode: Mode) {
            guard let template else { return }

            switch mode {
            case .topIndex:
                if orderedLetters.count > limit {
                    let groupSize = Int(ceil(Double(orderedLetters.count) / Double(limit)))
                    var rangeItems: [CPListItem] = []
                    var cursor = 0
                    while cursor < orderedLetters.count {
                        let end = min(orderedLetters.count, cursor + groupSize)
                        let sliceLetters = Array(orderedLetters[cursor..<end])
                        let rangeTitle = sliceLetters.count == 1
                            ? sliceLetters[0]
                            : "\(sliceLetters.first ?? "") – \(sliceLetters.last ?? "")"
                        let rangeEntries = sliceLetters.flatMap { buckets[$0] ?? [] }
                        let noun = rangeEntries.count == 1 ? nounSingular : nounPlural
                        let row = CPListItem(
                            text: rangeTitle,
                            detailText: "\(rangeEntries.count) \(noun)",
                            image: UIImage(systemName: symbol),
                            accessoryImage: nil,
                            accessoryType: .disclosureIndicator
                        )
                        row.handler = { _, completion in
                            Task { @MainActor in
                                defer { completion() }
                                if rangeEntries.count <= max(1, self.limit - 1) || sliceLetters.count == 1 {
                                    self.render(.itemsPage(
                                        headerTitle: "\(self.title) · \(rangeTitle)",
                                        entries: rangeEntries,
                                        pageIndex: 0,
                                        backTitle: String(localized: "All \(self.title)"),
                                        returnToGroup: nil
                                    ))
                                } else {
                                    self.render(.letterGroup(rangeTitle: rangeTitle, letters: sliceLetters))
                                }
                            }
                        }
                        rangeItems.append(row)
                        cursor = end
                    }
                    template.updateSections(cappedSections([SectionInput(items: rangeItems)]))
                } else {
                    let letterItems = makeLetterRows(
                        letters: orderedLetters,
                        backTitle: String(localized: "All \(title)"),
                        returnToGroup: nil
                    )
                    template.updateSections(cappedSections([SectionInput(items: letterItems)]))
                }

            case .letterGroup(let rangeTitle, let letters):
                let backRow = CPListItem(
                    text: String(localized: "All \(title)"),
                    detailText: "\(title) · \(rangeTitle)",
                    image: UIImage(systemName: "chevron.left")
                )
                backRow.handler = { _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        self.render(.topIndex)
                    }
                }
                let letterRows = makeLetterRows(
                    letters: letters,
                    backTitle: String(localized: "Back to \(rangeTitle)"),
                    returnToGroup: (rangeTitle, letters)
                )
                if sectionLimit > 1 {
                    template.updateSections(cappedSections([
                        SectionInput(items: [backRow]),
                        SectionInput(header: rangeTitle, items: letterRows)
                    ]))
                } else {
                    template.updateSections(cappedSections([
                        SectionInput(header: rangeTitle, items: [backRow] + letterRows)
                    ]))
                }

            case .itemsPage(let headerTitle, let entries, let pageIndex, let backTitle, let returnToGroup):
                let singlePageCapacity = max(1, limit - 1)
                let needsPagination = entries.count > singlePageCapacity
                // Reserve up to 3 control rows (Back + Previous + Next) when paginated so page sizes stay consistent.
                let pageSize = needsPagination ? max(1, limit - 3) : singlePageCapacity
                let totalPages = max(1, Int(ceil(Double(entries.count) / Double(pageSize))))
                let safePage = max(0, min(totalPages - 1, pageIndex))
                let start = safePage * pageSize
                let end = min(entries.count, start + pageSize)
                let slice = Array(entries[start..<end])

                var navItems: [CPListItem] = []
                let backRow = CPListItem(
                    text: backTitle,
                    detailText: totalPages > 1
                        ? String(localized: "\(headerTitle) · Page \(safePage + 1) of \(totalPages)")
                        : headerTitle,
                    image: UIImage(systemName: "chevron.left")
                )
                backRow.handler = { _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        if let group = returnToGroup {
                            self.render(.letterGroup(rangeTitle: group.rangeTitle, letters: group.letters))
                        } else {
                            self.render(.topIndex)
                        }
                    }
                }
                navItems.append(backRow)

                if safePage > 0 {
                    let prevRow = CPListItem(
                        text: String(localized: "Previous Page"),
                        detailText: String(localized: "Page \(safePage) of \(totalPages)"),
                        image: UIImage(systemName: "chevron.up")
                    )
                    prevRow.handler = { _, completion in
                        Task { @MainActor in
                            defer { completion() }
                            self.render(.itemsPage(
                                headerTitle: headerTitle,
                                entries: entries,
                                pageIndex: safePage - 1,
                                backTitle: backTitle,
                                returnToGroup: returnToGroup
                            ))
                        }
                    }
                    navItems.append(prevRow)
                }

                if safePage + 1 < totalPages {
                    let nextRow = CPListItem(
                        text: String(localized: "Next Page"),
                        detailText: String(localized: "Page \(safePage + 2) of \(totalPages)"),
                        image: UIImage(systemName: "chevron.down")
                    )
                    nextRow.handler = { _, completion in
                        Task { @MainActor in
                            defer { completion() }
                            self.render(.itemsPage(
                                headerTitle: headerTitle,
                                entries: entries,
                                pageIndex: safePage + 1,
                                backTitle: backTitle,
                                returnToGroup: returnToGroup
                            ))
                        }
                    }
                    navItems.append(nextRow)
                }

                let leafItems = makeLeafItems(slice)
                let sectionHeader = totalPages > 1
                    ? String(localized: "\(headerTitle) (\(start + 1)–\(end) of \(entries.count))")
                    : headerTitle
                if sectionLimit > 1 {
                    template.updateSections(cappedSections([
                        SectionInput(items: navItems),
                        SectionInput(header: sectionHeader, items: leafItems)
                    ]))
                } else {
                    template.updateSections(cappedSections([
                        SectionInput(header: sectionHeader, items: navItems + leafItems)
                    ]))
                }
            }
        }

        private func makeLetterRows(
            letters: [String],
            backTitle: String,
            returnToGroup: (rangeTitle: String, letters: [String])?
        ) -> [CPListItem] {
            letters.compactMap { letter in
                guard let letterEntries = buckets[letter], !letterEntries.isEmpty else { return nil }
                let noun = letterEntries.count == 1 ? nounSingular : nounPlural
                let row = CPListItem(
                    text: letter,
                    detailText: "\(letterEntries.count) \(noun)",
                    image: UIImage(systemName: symbol),
                    accessoryImage: nil,
                    accessoryType: .disclosureIndicator
                )
                row.handler = { _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        self.render(.itemsPage(
                            headerTitle: "\(self.title) · \(letter)",
                            entries: letterEntries,
                            pageIndex: 0,
                            backTitle: backTitle,
                            returnToGroup: returnToGroup
                        ))
                    }
                }
                return row
            }
        }
    }

    /// Manages in-place `CPListTemplate.updateSections(...)` folder drill-down and pagination so
    /// arbitrarily nested folder trees never consume extra CarPlay template stack depth.
    @MainActor
    internal final class InPlaceFolderBrowser {
        private weak var template: CPListTemplate?
        private weak var builder: CarPlayTemplateBuilder?
        private let rootTitle: String
        private let rootSubfolders: [MobileFolderNode]
        private let onPresentNowPlaying: () -> Void
        private let itemLimitOverride: Int?
        private let sectionLimitOverride: Int?
        private var pathStack: [MobileFolderNode]

        init(
            template: CPListTemplate,
            builder: CarPlayTemplateBuilder,
            rootTitle: String,
            rootSubfolders: [MobileFolderNode],
            onPresentNowPlaying: @escaping () -> Void,
            itemLimit: Int? = nil,
            sectionLimit: Int? = nil,
            initialPath: [MobileFolderNode] = []
        ) {
            self.template = template
            self.builder = builder
            self.rootTitle = rootTitle
            self.rootSubfolders = rootSubfolders
            self.onPresentNowPlaying = onPresentNowPlaying
            self.itemLimitOverride = itemLimit
            self.sectionLimitOverride = sectionLimit
            self.pathStack = initialPath
        }

        func renderCurrent(pageIndex: Int = 0) {
            guard let template, let builder else { return }
            let currentNode = pathStack.last
            let currentTitle = currentNode?.name ?? rootTitle
            let subfolders = currentNode?.subfolders ?? rootSubfolders
            let directTracks = currentNode?.tracks ?? []
            let allTracks = directTracks + subfolders.flatMap(\.allTracksRecursive)

            enum Entry {
                case folder(MobileFolderNode)
                case track(index: Int, track: Track)
            }

            var entries: [Entry] = subfolders.map { .folder($0) }
            entries.append(contentsOf: directTracks.enumerated().map { .track(index: $0.offset, track: $0.element) })

            let limit = max(2, itemLimitOverride ?? CarPlayTemplateBuilder.effectiveItemLimit)
            let maxSections = max(1, sectionLimitOverride ?? CarPlayTemplateBuilder.effectiveSectionLimit)
            let hasBack = !pathStack.isEmpty
            let hasPlayFolder = !allTracks.isEmpty && (!directTracks.isEmpty || subfolders.isEmpty)
            let baseFixed = (hasBack ? 1 : 0) + (hasPlayFolder ? 1 : 0)
            let needsPagination = entries.count > max(1, limit - baseFixed)
            let pageSize = needsPagination ? max(1, limit - baseFixed - 2) : max(1, limit - baseFixed)
            let totalPages = max(1, Int(ceil(Double(entries.count) / Double(pageSize))))
            let safePage = max(0, min(totalPages - 1, pageIndex))
            let start = safePage * pageSize
            let end = min(entries.count, start + pageSize)
            let slice = entries.isEmpty ? [] : Array(entries[start..<end])

            var headerControls: [CPListItem] = []
            if hasBack {
                let parentName = pathStack.dropLast().last?.name ?? rootTitle
                let backItem = CPListItem(
                    text: String(localized: "Back to \(parentName)"),
                    detailText: currentTitle,
                    image: UIImage(systemName: "chevron.left")
                )
                backItem.handler = { _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        if !self.pathStack.isEmpty {
                            self.pathStack.removeLast()
                        }
                        self.renderCurrent(pageIndex: 0)
                    }
                }
                headerControls.append(backItem)
            }

            if hasPlayFolder {
                let folderSongNoun = allTracks.count == 1 ? String(localized: "song") : String(localized: "songs")
                let playFolder = CPListItem(
                    text: String(localized: "Play Folder"),
                    detailText: "\(allTracks.count) \(folderSongNoun)",
                    image: UIImage(systemName: "play.fill")
                )
                playFolder.handler = { [weak builder] _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        guard let builder else { return }
                        if await builder.router.play(tracks: allTracks, startingAt: 0, sourceLabel: currentTitle) {
                            self.onPresentNowPlaying()
                        }
                    }
                }
                headerControls.append(playFolder)
            }

            if safePage > 0 {
                let prevItem = CPListItem(
                    text: String(localized: "Previous Page"),
                    detailText: String(localized: "Page \(safePage) of \(totalPages)"),
                    image: UIImage(systemName: "chevron.up")
                )
                prevItem.handler = { _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        self.renderCurrent(pageIndex: safePage - 1)
                    }
                }
                headerControls.append(prevItem)
            }

            if safePage + 1 < totalPages {
                let nextItem = CPListItem(
                    text: String(localized: "Next Page"),
                    detailText: String(localized: "Page \(safePage + 2) of \(totalPages)"),
                    image: UIImage(systemName: "chevron.down")
                )
                nextItem.handler = { _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        self.renderCurrent(pageIndex: safePage + 1)
                    }
                }
                headerControls.append(nextItem)
            }

            let activeTrackID = builder.router.currentQueueSnapshot().currentTrack?.id
            let isPlaying = builder.router.currentQueueSnapshot().isPlaying

            var folderItems: [CPListItem] = []
            var trackItems: [CPListItem] = []
            for entry in slice {
                switch entry {
                case .folder(let node):
                    let noun = node.totalTrackCount == 1 ? String(localized: "song") : String(localized: "songs")
                    let item = CPListItem(
                        text: node.name,
                        detailText: "\(node.totalTrackCount) \(noun)",
                        image: UIImage(systemName: "folder"),
                        accessoryImage: nil,
                        accessoryType: .disclosureIndicator
                    )
                    item.handler = { _, completion in
                        Task { @MainActor in
                            defer { completion() }
                            self.pathStack.append(node)
                            self.renderCurrent(pageIndex: 0)
                        }
                    }
                    folderItems.append(item)

                case .track(let index, let track):
                    let item = builder.makeTrackListItem(
                        track: track,
                        isCurrent: track.id == activeTrackID,
                        isPlaying: isPlaying,
                        showTrackNumber: false
                    ) { [weak builder] completion in
                        Task { @MainActor in
                            defer { completion() }
                            guard let builder else { return }
                            if await builder.router.play(tracks: directTracks, startingAt: index, sourceLabel: currentTitle) {
                                self.onPresentNowPlaying()
                            }
                        }
                    }
                    trackItems.append(item)
                }
            }

            let sections = Self.mergedSections(
                headerControls: headerControls,
                folderItems: folderItems,
                trackItems: trackItems,
                sectionLimit: maxSections
            )
            template.updateSections(builder.cappedSections(sections, maxItems: limit, maxSections: maxSections))
        }

        static func mergedSections(
            headerControls: [CPListItem],
            folderItems: [CPListItem],
            trackItems: [CPListItem],
            sectionLimit: Int
        ) -> [SectionInput] {
            let maxSections = max(1, sectionLimit)
            if maxSections <= 1 {
                let combined = headerControls + folderItems + trackItems
                return combined.isEmpty ? [] : [SectionInput(items: combined)]
            }

            if maxSections == 2, !headerControls.isEmpty, !folderItems.isEmpty, !trackItems.isEmpty {
                return [
                    SectionInput(items: headerControls),
                    SectionInput(header: String(localized: "Folders & Songs"), items: folderItems + trackItems)
                ]
            }

            var sections: [SectionInput] = []
            if !headerControls.isEmpty {
                sections.append(SectionInput(items: headerControls))
            }
            if !folderItems.isEmpty {
                sections.append(SectionInput(header: trackItems.isEmpty && headerControls.isEmpty ? nil : String(localized: "Subfolders"), items: folderItems))
            }
            if !trackItems.isEmpty {
                sections.append(SectionInput(header: folderItems.isEmpty && headerControls.isEmpty ? nil : String(localized: "Songs"), items: trackItems))
            }
            return sections
        }
    }

    /// Manages in-place `CPListTemplate.updateSections(...)` pagination for flat or disc-grouped
    /// track lists (Songs, Recently Added, Loved, Album Detail, Playlist Detail, Genre/Composer Detail)
    /// so lists longer than `CPListTemplate.maximumItemCount` remain 100% reachable while driving
    /// without consuming extra CarPlay template stack depth.
    @MainActor
    private final class InPlacePaginatedTrackBrowser {
        private weak var template: CPListTemplate?
        private weak var builder: CarPlayTemplateBuilder?
        private let title: String
        private let tracks: [Track]
        private let headerItems: [CPListItem]
        private let showTrackNumbers: Bool
        private let groupByDisc: Bool
        private let attachArtworkToRows: Bool
        private let onPresentNowPlaying: () -> Void

        init(
            template: CPListTemplate,
            builder: CarPlayTemplateBuilder,
            title: String,
            tracks: [Track],
            headerItems: [CPListItem],
            showTrackNumbers: Bool,
            groupByDisc: Bool,
            attachArtworkToRows: Bool,
            onPresentNowPlaying: @escaping () -> Void
        ) {
            self.template = template
            self.builder = builder
            self.title = title
            self.tracks = tracks
            self.headerItems = headerItems
            self.showTrackNumbers = showTrackNumbers
            self.groupByDisc = groupByDisc
            self.attachArtworkToRows = attachArtworkToRows
            self.onPresentNowPlaying = onPresentNowPlaying
        }

        func render(pageIndex: Int = 0) {
            guard let template, let builder else { return }
            let limit = max(2, CarPlayTemplateBuilder.effectiveItemLimit)
            let sectionLimit = max(1, CarPlayTemplateBuilder.effectiveSectionLimit)
            let activeTrackID = builder.router.currentQueueSnapshot().currentTrack?.id
            let isPlaying = builder.router.currentQueueSnapshot().isPlaying
            let db = attachArtworkToRows ? (try? builder.router.resolveDatabase()) : nil

            let fixedCount = headerItems.count
            let singlePageTrackCapacity = max(1, limit - fixedCount)
            let needsPagination = tracks.count > singlePageTrackCapacity

            // Reserve up to 2 rows for Previous/Next page controls when paginating so every page
            // shares an invariant `pageSize` with zero skipped or repeated tracks.
            let activeHeaders: [CPListItem] = (!needsPagination || (limit - fixedCount - 2) >= 1) ? headerItems : []
            let reservedControls = activeHeaders.count + (needsPagination ? 2 : 0)
            let pageSize = max(1, limit - reservedControls)
            let totalPages = max(1, Int(ceil(Double(tracks.count) / Double(pageSize))))
            let safePage = max(0, min(totalPages - 1, pageIndex))
            let start = safePage * pageSize
            let end = min(tracks.count, start + pageSize)
            let slice: [(index: Int, track: Track)] = start < end
                ? (start..<end).map { ($0, tracks[$0]) }
                : []

            var controlItems = activeHeaders
            if safePage > 0 {
                let prevItem = CPListItem(
                    text: String(localized: "Previous Page"),
                    detailText: String(localized: "Page \(safePage) of \(totalPages)"),
                    image: UIImage(systemName: "chevron.up")
                )
                prevItem.handler = { _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        self.render(pageIndex: safePage - 1)
                    }
                }
                controlItems.append(prevItem)
            }
            if safePage + 1 < totalPages {
                let nextItem = CPListItem(
                    text: String(localized: "Next Page"),
                    detailText: String(localized: "Page \(safePage + 2) of \(totalPages)"),
                    image: UIImage(systemName: "chevron.down")
                )
                nextItem.handler = { _, completion in
                    Task { @MainActor in
                        defer { completion() }
                        self.render(pageIndex: safePage + 1)
                    }
                }
                controlItems.append(nextItem)
            }

            func makeRow(index: Int, track: Track) -> CPListItem {
                let item = builder.makeTrackListItem(
                    track: track,
                    isCurrent: track.id == activeTrackID,
                    isPlaying: isPlaying,
                    showTrackNumber: showTrackNumbers
                ) { [weak builder] completion in
                    Task { @MainActor in
                        defer { completion() }
                        guard let builder else { return }
                        if await builder.router.play(tracks: self.tracks, startingAt: index, sourceLabel: self.title) {
                            self.onPresentNowPlaying()
                        }
                    }
                }
                if attachArtworkToRows, let hash = track.artworkHash, let db {
                    builder.attachArtwork(hash: hash, to: item, database: db)
                }
                return item
            }

            let pageRangeLabel = totalPages > 1
                ? String(localized: "Songs (\(start + 1)–\(end) of \(tracks.count))")
                : String(localized: "Songs")

            var sectionInputs: [SectionInput] = []
            if sectionLimit <= 1 {
                let rows = slice.map { makeRow(index: $0.index, track: $0.track) }
                sectionInputs.append(SectionInput(
                    header: totalPages > 1 ? pageRangeLabel : nil,
                    items: controlItems + rows
                ))
            } else {
                if !controlItems.isEmpty {
                    sectionInputs.append(SectionInput(items: controlItems))
                }
                let availableTrackSections = max(1, sectionLimit - sectionInputs.count)
                if groupByDisc {
                    let groupedByDisc = Dictionary(grouping: slice) { $0.track.discNumber ?? 1 }
                    let sortedDiscs = groupedByDisc.keys.sorted()
                    if sortedDiscs.count <= availableTrackSections {
                        for disc in sortedDiscs {
                            let discSlice = groupedByDisc[disc] ?? []
                            let rows = discSlice.map { makeRow(index: $0.index, track: $0.track) }
                            let header = totalPages > 1
                                ? String(localized: "Disc \(disc) · Page \(safePage + 1) of \(totalPages)")
                                : String(localized: "Disc \(disc)")
                            sectionInputs.append(SectionInput(header: header, items: rows))
                        }
                    } else {
                        let rows = slice.map { makeRow(index: $0.index, track: $0.track) }
                        sectionInputs.append(SectionInput(header: pageRangeLabel, items: rows))
                    }
                } else {
                    let rows = slice.map { makeRow(index: $0.index, track: $0.track) }
                    let header: String? = (!controlItems.isEmpty || totalPages > 1) ? pageRangeLabel : nil
                    sectionInputs.append(SectionInput(header: header, items: rows))
                }
            }

            template.updateSections(builder.cappedSections(sectionInputs, maxItems: limit, maxSections: sectionLimit))
        }
    }

    private func buildAlphabeticalDrillDownTemplate<Item>(
        title: String,
        items: [Item],
        sortKey: @escaping (Item) -> String,
        nounSingular: String,
        nounPlural: String,
        symbol: String,
        emptyTitle: String,
        emptySubtitle: String,
        makeLeafItems: @escaping ([Item]) -> [CPListItem]
    ) -> CPListTemplate {
        let limit = max(2, Self.effectiveItemLimit)
        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = [emptyTitle]
        template.emptyViewSubtitleVariants = [emptySubtitle]

        guard items.count > limit else {
            template.updateSections(cappedSections([SectionInput(items: makeLeafItems(items))]))
            return template
        }

        var buckets: [String: [Item]] = [:]
        for item in items {
            let letter = Self.alphabeticalBucketKey(for: sortKey(item))
            buckets[letter, default: []].append(item)
        }
        let orderedLetters = Self.sortedBucketKeys(buckets.keys)

        let browser = InPlaceAlphabeticalBrowser<Item>(
            template: template,
            title: title,
            buckets: buckets,
            orderedLetters: orderedLetters,
            nounSingular: nounSingular,
            nounPlural: nounPlural,
            symbol: symbol,
            limit: limit,
            sectionLimit: Self.effectiveSectionLimit,
            makeLeafItems: makeLeafItems,
            cappedSections: { [weak self] inputs in
                self?.cappedSections(inputs) ?? []
            }
        )
        browser.renderTopIndex()
        return template
    }

    // MARK: - Library Sub-Templates

    public func buildAlbumsTemplate(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) async -> CPListTemplate {
        let albums = await loadGroupedAlbums().sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        return buildAlphabeticalDrillDownTemplate(
            title: String(localized: "Albums"),
            items: albums,
            sortKey: { $0.title },
            nounSingular: String(localized: "album"),
            nounPlural: String(localized: "albums"),
            symbol: "square.stack",
            emptyTitle: String(localized: "No Albums"),
            emptySubtitle: String(localized: "Sync with your Mac or import files in SonoKeep."),
            makeLeafItems: { [weak self] leafAlbums in
                guard let self else { return [] }
                return self.makeAlbumListItems(
                    albums: leafAlbums,
                    onPushTemplate: onPushTemplate,
                    onPresentNowPlaying: onPresentNowPlaying
                )
            }
        )
    }

    private func makeAlbumListItems(
        albums: [GroupedAlbum],
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) -> [CPListItem] {
        let db = try? router.resolveDatabase()
        return albums.map { album in
            let songNoun = album.trackCount == 1 ? String(localized: "song") : String(localized: "songs")
            let detail: String
            if let year = album.year {
                detail = "\(album.albumArtist.shownName) · \(year)"
            } else {
                detail = "\(album.albumArtist.shownName) · \(album.trackCount) \(songNoun)"
            }
            let item = CPListItem(
                text: album.title.shownName,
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
    }

    public func buildAlbumDetailTemplate(
        album: GroupedAlbum,
        onPresentNowPlaying: @escaping () -> Void
    ) -> CPListTemplate {
        let tracks = album.tracks.filter { !$0.isOffline }
        guard !tracks.isEmpty else {
            let empty = CPListTemplate(title: album.title.shownName, sections: [])
            empty.emptyViewTitleVariants = [String(localized: "No Songs")]
            empty.emptyViewSubtitleVariants = [String(localized: "No local songs available for this album.")]
            return empty
        }

        let songNoun = tracks.count == 1 ? String(localized: "song") : String(localized: "songs")
        let playAllItem = CPListItem(
            text: String(localized: "Play Album"),
            detailText: "\(tracks.count) \(songNoun)",
            image: UIImage(systemName: "play.fill")
        )
        playAllItem.handler = { [weak self] _, completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                if await self.router.play(tracks: tracks, startingAt: 0, sourceLabel: album.title.shownName) {
                    onPresentNowPlaying()
                }
            }
        }

        let shuffleAlbumItem = CPListItem(
            text: String(localized: "Shuffle Album"),
            detailText: String(localized: "Shuffle \(tracks.count) \(songNoun)"),
            image: UIImage(systemName: "shuffle")
        )
        shuffleAlbumItem.handler = { [weak self] _, completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                if await self.router.play(tracks: tracks.shuffled(), startingAt: 0, sourceLabel: album.title.shownName) {
                    onPresentNowPlaying()
                }
            }
        }

        let playNextItem = CPListItem(
            text: String(localized: "Play Next"),
            detailText: String(localized: "Insert after current song"),
            image: UIImage(systemName: "text.insert")
        )
        playNextItem.handler = { [weak self] _, completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                _ = self.router.enqueueNext(tracks)
            }
        }

        let template = CPListTemplate(title: album.title.shownName, sections: [])
        template.emptyViewTitleVariants = [String(localized: "No Songs")]
        let browser = InPlacePaginatedTrackBrowser(
            template: template,
            builder: self,
            title: album.title.shownName,
            tracks: tracks,
            headerItems: [playAllItem, shuffleAlbumItem, playNextItem],
            showTrackNumbers: true,
            groupByDisc: album.discCount > 1,
            attachArtworkToRows: false,
            onPresentNowPlaying: onPresentNowPlaying
        )
        browser.render(pageIndex: 0)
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

        return buildAlphabeticalDrillDownTemplate(
            title: String(localized: "Artists"),
            items: sortedArtists,
            sortKey: { $0.name },
            nounSingular: String(localized: "artist"),
            nounPlural: String(localized: "artists"),
            symbol: "music.mic",
            emptyTitle: String(localized: "No Artists"),
            emptySubtitle: String(localized: "Sync with your Mac or import files in SonoKeep."),
            makeLeafItems: { [weak self] leafArtists in
                guard let self else { return [] }
                return leafArtists.map { artist in
                    let albumNoun = artist.albums.count == 1 ? String(localized: "album") : String(localized: "albums")
                    let songNoun = artist.trackCount == 1 ? String(localized: "song") : String(localized: "songs")
                    let item = CPListItem(
                        text: artist.name.shownName,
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
            }
        )
    }

    public func buildFoldersTemplate(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) async -> CPListTemplate {
        _ = onPushTemplate
        let allTracks = await loadAllLocalTracks()
        let sources = await loadSources()
        let rootNodes = MobileLibraryStore.buildFolderTree(
            tracks: allTracks,
            sources: sources,
            musicRootPath: MobileAppGroup.musicDirectoryURL.path
        )
        let template = CPListTemplate(title: String(localized: "Folders"), sections: [])
        template.emptyViewTitleVariants = [String(localized: "No Folders")]
        template.emptyViewSubtitleVariants = [String(localized: "Import local folders in SonoKeep to browse them here.")]
        let browser = InPlaceFolderBrowser(
            template: template,
            builder: self,
            rootTitle: String(localized: "Folders"),
            rootSubfolders: rootNodes,
            onPresentNowPlaying: onPresentNowPlaying
        )
        browser.renderCurrent(pageIndex: 0)
        return template
    }

    public func buildGenresTemplate(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) async -> CPListTemplate {
        let allTracks = await loadAllLocalTracks()
        return buildTagCategoryTemplate(
            title: String(localized: "Genres"),
            tracks: allTracks,
            symbol: "guitars",
            emptyTitle: String(localized: "No Genres"),
            emptySubtitle: String(localized: "Songs with genre tags will appear here."),
            extractTags: { $0.genres },
            onPushTemplate: onPushTemplate,
            onPresentNowPlaying: onPresentNowPlaying
        )
    }

    public func buildComposersTemplate(
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) async -> CPListTemplate {
        let allTracks = await loadAllLocalTracks()
        return buildTagCategoryTemplate(
            title: String(localized: "Composers"),
            tracks: allTracks,
            symbol: "music.quarternote.3",
            emptyTitle: String(localized: "No Composers"),
            emptySubtitle: String(localized: "Songs with composer tags will appear here."),
            extractTags: { $0.composers },
            onPushTemplate: onPushTemplate,
            onPresentNowPlaying: onPresentNowPlaying
        )
    }

    private func buildTagCategoryTemplate(
        title: String,
        tracks: [Track],
        symbol: String,
        emptyTitle: String,
        emptySubtitle: String,
        extractTags: (Track) -> [String],
        onPushTemplate: @escaping (CPTemplate) -> Void,
        onPresentNowPlaying: @escaping () -> Void
    ) -> CPListTemplate {
        var bucket: [String: (name: String, tracks: [Track])] = [:]
        for track in tracks {
            for raw in extractTags(track) {
                let cleaned = AlbumGrouper.cleanDisplayString(raw)
                guard !cleaned.isEmpty else { continue }
                let key = AlbumGrouper.normalizeGroupingToken(cleaned)
                if var entry = bucket[key] {
                    entry.tracks.append(track)
                    bucket[key] = entry
                } else {
                    bucket[key] = (cleaned, [track])
                }
            }
        }
        let sorted = bucket.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return buildAlphabeticalDrillDownTemplate(
            title: title,
            items: sorted,
            sortKey: { $0.name },
            nounSingular: String(localized: "group"),
            nounPlural: String(localized: "groups"),
            symbol: symbol,
            emptyTitle: emptyTitle,
            emptySubtitle: emptySubtitle,
            makeLeafItems: { [weak self] entries in
                guard let self else { return [] }
                return entries.map { entry -> CPListItem in
                    let noun = entry.tracks.count == 1 ? String(localized: "song") : String(localized: "songs")
                    let row = CPListItem(
                        text: entry.name,
                        detailText: "\(entry.tracks.count) \(noun)",
                        image: UIImage(systemName: symbol),
                        accessoryImage: nil,
                        accessoryType: .disclosureIndicator
                    )
                    row.handler = { [weak self] _, completion in
                        Task { @MainActor in
                            defer { completion() }
                            guard let self else { return }
                            let detail = self.buildTrackCategoryDetailTemplate(
                                title: entry.name,
                                tracks: entry.tracks,
                                emptyTitle: String(localized: "No Songs"),
                                emptySubtitle: String(localized: "No local songs available."),
                                onPresentNowPlaying: onPresentNowPlaying
                            )
                            onPushTemplate(detail)
                        }
                    }
                    return row
                }
            }
        )
    }

    private func buildTrackCategoryDetailTemplate(
        title: String,
        tracks: [Track],
        emptyTitle: String,
        emptySubtitle: String,
        onPresentNowPlaying: @escaping () -> Void
    ) -> CPListTemplate {
        guard !tracks.isEmpty else {
            let empty = CPListTemplate(title: title, sections: [])
            empty.emptyViewTitleVariants = [emptyTitle]
            empty.emptyViewSubtitleVariants = [emptySubtitle]
            return empty
        }
        let noun = tracks.count == 1 ? String(localized: "song") : String(localized: "songs")
        let playAll = CPListItem(
            text: String(localized: "Play All"),
            detailText: "\(tracks.count) \(noun)",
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
        let shuffleItem = CPListItem(
            text: String(localized: "Shuffle"),
            detailText: String(localized: "Shuffle \(tracks.count) \(noun)"),
            image: UIImage(systemName: "shuffle")
        )
        shuffleItem.handler = { [weak self] _, completion in
            Task { @MainActor in
                defer { completion() }
                guard let self else { return }
                if await self.router.play(tracks: tracks.shuffled(), startingAt: 0, sourceLabel: title) {
                    onPresentNowPlaying()
                }
            }
        }
        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = [emptyTitle]
        template.emptyViewSubtitleVariants = [emptySubtitle]
        let browser = InPlacePaginatedTrackBrowser(
            template: template,
            builder: self,
            title: title,
            tracks: tracks,
            headerItems: [playAll, shuffleItem],
            showTrackNumbers: false,
            groupByDisc: false,
            attachArtworkToRows: false,
            onPresentNowPlaying: onPresentNowPlaying
        )
        browser.render(pageIndex: 0)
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
            let artistSongNoun = allArtistTracks.count == 1 ? String(localized: "song") : String(localized: "songs")
            let playAll = CPListItem(
                text: String(localized: "Play All"),
                detailText: "\(allArtistTracks.count) \(artistSongNoun)",
                image: UIImage(systemName: "play.fill")
            )
            playAll.handler = { [weak self] _, completion in
                Task { @MainActor in
                    defer { completion() }
                    guard let self else { return }
                    if await self.router.play(tracks: allArtistTracks, startingAt: 0, sourceLabel: artistName.shownName) {
                        onPresentNowPlaying()
                    }
                }
            }
            sectionInputs.append(SectionInput(items: [playAll]))
        }

        let maxAlbumItems = max(1, Self.effectiveItemLimit - (allArtistTracks.isEmpty ? 0 : 1))
        let albumItems: [CPListItem] = albums.prefix(maxAlbumItems).map { album in
            let songNoun = album.trackCount == 1 ? String(localized: "song") : String(localized: "songs")
            let detail = album.year.map { "\($0) · \(album.trackCount) \(songNoun)" } ?? "\(album.trackCount) \(songNoun)"
            let item = CPListItem(
                text: album.title.shownName,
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
            sectionInputs.append(SectionInput(header: String(localized: "Albums"), items: albumItems))
        }

        let sections = cappedSections(sectionInputs)
        let template = CPListTemplate(title: artistName.shownName, sections: sections)
        template.emptyViewTitleVariants = [String(localized: "No Albums")]
        return template
    }

    public func buildSongsTemplate(onPresentNowPlaying: @escaping () -> Void) async -> CPListTemplate {
        let tracks = await loadTracks(
            sort: TrackSortSpec(field: "title", ascending: true),
            limit: 2_000
        )
        return makeTrackListTemplate(
            title: String(localized: "Songs"),
            tracks: tracks,
            emptyTitle: String(localized: "No Songs"),
            emptySubtitle: String(localized: "Sync with your Mac or add files in SonoKeep."),
            onPresentNowPlaying: onPresentNowPlaying
        )
    }

    public func buildRecentlyAddedTemplate(onPresentNowPlaying: @escaping () -> Void) async -> CPListTemplate {
        let tracks = await loadTracks(
            sort: TrackSortSpec(field: "dateAdded", ascending: false),
            limit: 500
        )
        return makeTrackListTemplate(
            title: String(localized: "Recently Added"),
            tracks: tracks,
            emptyTitle: String(localized: "No Recent Songs"),
            emptySubtitle: String(localized: "Newly added music will appear here."),
            onPresentNowPlaying: onPresentNowPlaying
        )
    }

    public func buildLovedTemplate(onPresentNowPlaying: @escaping () -> Void) async -> CPListTemplate {
        let lovedTracks = await loadLovedTracks(limit: 2_000)
        return makeTrackListTemplate(
            title: String(localized: "Loved"),
            tracks: lovedTracks,
            emptyTitle: String(localized: "No Loved Songs"),
            emptySubtitle: String(localized: "Love songs in SonoKeep to access them here."),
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
            let noun = playlist.trackIDs.count == 1 ? String(localized: "song") : String(localized: "songs")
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
                detailText: String(localized: "Smart Playlist"),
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
            SectionInput(header: String(localized: "Playlists"), items: Array(manualItems)),
            SectionInput(header: String(localized: "Smart Playlists"), items: Array(smartItems))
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

        guard !tracks.isEmpty else {
            let empty = CPListTemplate(title: title, sections: [])
            empty.emptyViewTitleVariants = [String(localized: "Empty Playlist")]
            empty.emptyViewSubtitleVariants = [String(localized: "No matching local songs.")]
            return empty
        }

        let playlistSongNoun = tracks.count == 1 ? String(localized: "song") : String(localized: "songs")
        let playAll = CPListItem(
            text: String(localized: "Play Playlist"),
            detailText: "\(tracks.count) \(playlistSongNoun)",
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

        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = [String(localized: "Empty Playlist")]
        template.emptyViewSubtitleVariants = [String(localized: "No matching local songs.")]
        let browser = InPlacePaginatedTrackBrowser(
            template: template,
            builder: self,
            title: title,
            tracks: tracks,
            headerItems: [playAll],
            showTrackNumbers: false,
            groupByDisc: false,
            attachArtworkToRows: true,
            onPresentNowPlaying: onPresentNowPlaying
        )
        browser.render(pageIndex: 0)
        return template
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
        let template = CPListTemplate(title: String(localized: "Up Next"), sections: [])
        template.emptyViewTitleVariants = [String(localized: "Queue Is Empty")]
        template.emptyViewSubtitleVariants = [String(localized: "Start playing music to view your queue.")]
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
            let noun = saved.trackIDs.count == 1 ? String(localized: "song") : String(localized: "songs")
            let isActive = saved.id == snapshot.activeSavedQueueID
            let detail = isActive
                ? String(localized: "Active · \(saved.trackIDs.count) \(noun)")
                : "\(saved.trackIDs.count) \(noun)"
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
            SectionInput(header: String(localized: "Now Playing"), items: nowPlayingItems),
            SectionInput(header: String(localized: "Up Next"), items: upNextItems),
            SectionInput(header: String(localized: "Saved Queues"), items: savedItems)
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
                text: album.album.shownName,
                detailText: String(localized: "Album · \(album.albumArtist.shownName)"),
                image: UIImage(systemName: "square.stack")
            )
            item.userInfo = CarPlaySearchSelection.album(album.albumKey)
            items.append(item)
        }

        for artist in results.artists.prefix(allocations[2]) {
            let noun = artist.trackCount == 1 ? String(localized: "song") : String(localized: "songs")
            let item = CPListItem(
                text: artist.name.shownName,
                detailText: String(localized: "Artist · \(artist.trackCount) \(noun)"),
                image: UIImage(systemName: "music.mic")
            )
            item.userInfo = CarPlaySearchSelection.artist(artist.name)
            items.append(item)
        }

        for playlist in results.playlists.prefix(allocations[3]) {
            let kindLabel = playlist.isSmart ? String(localized: "Smart Playlist") : String(localized: "Playlist")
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
                text: album.album.shownName,
                detailText: album.albumArtist.shownName,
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
            let noun = artist.trackCount == 1 ? String(localized: "song") : String(localized: "songs")
            let item = CPListItem(
                text: artist.name.shownName,
                detailText: "\(artist.trackCount) \(noun)",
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
                detailText: playlist.isSmart ? String(localized: "Smart Playlist") : String(localized: "Playlist"),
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
            SectionInput(header: String(localized: "Songs"), items: Array(songItems)),
            SectionInput(header: String(localized: "Albums"), items: Array(albumItems)),
            SectionInput(header: String(localized: "Artists"), items: Array(artistItems)),
            SectionInput(header: String(localized: "Playlists"), items: Array(playlistItems))
        ])

        let template = CPListTemplate(title: query.isEmpty ? String(localized: "Search") : query, sections: sections)
        template.emptyViewTitleVariants = [String(localized: "No Results")]
        template.emptyViewSubtitleVariants = [String(localized: "Try a different song, album, artist, or playlist.")]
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
        let template = CPListTemplate(title: title, sections: [])
        template.emptyViewTitleVariants = [emptyTitle]
        template.emptyViewSubtitleVariants = [emptySubtitle]
        guard !tracks.isEmpty else {
            return template
        }
        let browser = InPlacePaginatedTrackBrowser(
            template: template,
            builder: self,
            title: title,
            tracks: tracks,
            headerItems: [],
            showTrackNumbers: false,
            groupByDisc: false,
            attachArtworkToRows: true,
            onPresentNowPlaying: onPresentNowPlaying
        )
        browser.render(pageIndex: 0)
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

    private func loadAllLocalTracks() async -> [Track] {
        guard let db = try? router.resolveDatabase() else { return [] }
        let fetched = (try? await db.fetchAllTracks(sort: TrackSortSpec(field: "albumArtist", ascending: true))) ?? []
        return fetched.filter { !$0.isOffline }
    }

    private func loadSources() async -> [LibrarySource] {
        guard let db = try? router.resolveDatabase() else { return [] }
        return (try? await db.fetchSources()) ?? []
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

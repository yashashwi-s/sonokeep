import CarPlay
import Foundation
import os
import SonoKeepCore
import UIKit

/// CarPlay scene delegate wired via `CPTemplateApplicationScene` in `Info.plist`.
/// Hosts a 4-tab `CPTabBarTemplate` (Library with Continue Listening, Playlists, Queue, Search) working
/// completely offline from `MobileAppGroup.databaseURL` and routing playback through `MobileIntentRouter`.
///
/// Distribution note (H2): Shipping CarPlay on the App Store requires Apple's approved
/// `com.apple.developer.carplay-audio` entitlement enabled on the App Store provisioning profile.
@MainActor
public final class CarPlaySceneDelegate: UIResponder,
    CPTemplateApplicationSceneDelegate,
    CPTabBarTemplateDelegate,
    CPSearchTemplateDelegate,
    CPNowPlayingTemplateObserver {

    /// CarPlay strictly limits the pushed template hierarchy to 5 templates (root + 4 pushes).
    public static let maximumTemplateStackDepth: Int = 5

    private let router: MobileIntentRouter
    private let templateBuilder: CarPlayTemplateBuilder
    private let logger = Logger(subsystem: "audio.sonokeep.mac", category: "CarPlay")

    private var interfaceController: CPInterfaceController?
    private var tabBarTemplate: CPTabBarTemplate?
    private var libraryTab: CPListTemplate?
    private var playlistsTab: CPListTemplate?
    private var queueTab: CPListTemplate?
    private var searchTab: CPSearchTemplate?
    private weak var activeUpNextTemplate: CPListTemplate?

    private var cachedSearchIndex: FuzzyLibrarySearchIndex?
    private var lastSearchQuery: String = ""
    private var lastSearchResults: FuzzyLibrarySearchResults?
    private var searchGeneration: UInt64 = 0
    private var pendingSearchCompletion: (([CPListItem]) -> Void)?
    private var searchTask: Task<Void, Never>?
    private var indexBuildTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var playbackRefreshTask: Task<Void, Never>?
    private var pendingLibraryPlaybackRefresh = false
    private var isTransitioningTemplate = false
    private var notificationTokens: [NSObjectProtocol] = []

    public override init() {
        self.router = .shared
        self.templateBuilder = CarPlayTemplateBuilder(router: .shared)
        super.init()
    }

    public init(router: MobileIntentRouter) {
        self.router = router
        self.templateBuilder = CarPlayTemplateBuilder(router: router)
        super.init()
    }

    // MARK: - CPTemplateApplicationSceneDelegate

    public func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        if router === MobileIntentRouter.shared {
            _ = MobileAppContainer.shared
        }
        self.interfaceController = interfaceController

        configureNowPlayingTemplate()
        installNotifications()

        let library = templateBuilder.makeLibraryTab(
            onPushTemplate: { [weak self] template in
                self?.pushTemplate(template)
            },
            onPresentNowPlaying: { [weak self] in
                self?.presentNowPlaying()
            }
        )
        let playlists = templateBuilder.makePlaylistsTab()
        let queue = templateBuilder.makeQueueTab()
        let search = templateBuilder.makeSearchTab(delegate: self)

        self.libraryTab = library
        self.playlistsTab = playlists
        self.queueTab = queue
        self.searchTab = search

        let maxTabs = max(1, Int(CPTabBarTemplate.maximumTabCount))
        let allTabs: [CPTemplate] = [library, playlists, queue, search]
        let tabBar = CPTabBarTemplate(templates: Array(allTabs.prefix(maxTabs)))
        tabBar.delegate = self
        self.tabBarTemplate = tabBar

        interfaceController.setRootTemplate(tabBar, animated: false, completion: nil)

        refreshDynamicTabs()
        rebuildSearchIndexInBackground()
    }

    public func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        searchTask?.cancel()
        indexBuildTask?.cancel()
        refreshTask?.cancel()
        playbackRefreshTask?.cancel()
        playbackRefreshTask = nil
        pendingLibraryPlaybackRefresh = false
        isTransitioningTemplate = false

        CPNowPlayingTemplate.shared.remove(self)
        removeNotifications()

        self.interfaceController = nil
        self.tabBarTemplate = nil
        self.libraryTab = nil
        self.playlistsTab = nil
        self.queueTab = nil
        self.searchTab = nil
        self.activeUpNextTemplate = nil
        self.cachedSearchIndex = nil
        self.lastSearchResults = nil
    }

    // MARK: - CPTabBarTemplateDelegate

    public func tabBarTemplate(
        _ tabBarTemplate: CPTabBarTemplate,
        didSelect selectedTemplate: CPTemplate
    ) {
        if selectedTemplate === libraryTab, let libraryTab {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.templateBuilder.refreshLibraryTab(
                    libraryTab,
                    onPushTemplate: { [weak self] template in
                        self?.pushTemplate(template)
                    },
                    onPresentNowPlaying: { [weak self] in
                        self?.presentNowPlaying()
                    }
                )
            }
        } else if selectedTemplate === playlistsTab, let playlistsTab {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.templateBuilder.refreshPlaylistsTab(
                    playlistsTab,
                    onPushTemplate: { [weak self] template in
                        self?.pushTemplate(template)
                    },
                    onPresentNowPlaying: { [weak self] in
                        self?.presentNowPlaying()
                    }
                )
            }
        } else if selectedTemplate === queueTab, let queueTab {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.templateBuilder.refreshQueueTab(
                    queueTab,
                    onPresentNowPlaying: { [weak self] in
                        self?.presentNowPlaying()
                    }
                )
            }
        }
    }

    // MARK: - CPSearchTemplateDelegate

    public func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        updatedSearchText searchText: String,
        completionHandler: @escaping ([CPListItem]) -> Void
    ) {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        lastSearchQuery = trimmed
        searchGeneration &+= 1
        let generation = searchGeneration
        searchTask?.cancel()

        // Complete any superseded search request immediately so an older async task
        // can never overwrite a newer query's results.
        if let previousCompletion = pendingSearchCompletion {
            pendingSearchCompletion = nil
            previousCompletion([])
        }

        guard !trimmed.isEmpty else {
            lastSearchResults = nil
            completionHandler([])
            return
        }

        pendingSearchCompletion = completionHandler
        let existingIndex = cachedSearchIndex
        let limit = max(4, CarPlayTemplateBuilder.effectiveItemLimit)

        searchTask = Task { [weak self] in
            guard let self else { return }

            let results: FuzzyLibrarySearchResults
            if let existingIndex {
                results = await Task.detached(priority: .userInitiated) {
                    existingIndex.search(query: trimmed, limitPerCategory: limit)
                }.value
            } else if let db = try? self.router.resolveDatabase() {
                if let built = try? await db.buildFuzzySearchIndex() {
                    self.cachedSearchIndex = built
                    results = built.search(query: trimmed, limitPerCategory: limit)
                } else {
                    results = (try? await db.fuzzySearch(query: trimmed, limitPerCategory: limit))
                        ?? FuzzyLibrarySearchResults(query: trimmed)
                }
            } else {
                results = FuzzyLibrarySearchResults(query: trimmed)
            }

            guard !Task.isCancelled, self.searchGeneration == generation else {
                return
            }

            self.lastSearchResults = results
            let items = self.templateBuilder.buildFlatSearchItems(from: results)
            if let completion = self.pendingSearchCompletion {
                self.pendingSearchCompletion = nil
                completion(items)
            }
        }
    }

    public func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        selectedResult item: CPListItem,
        completionHandler: @escaping () -> Void
    ) {
        guard let selection = item.userInfo as? CarPlaySearchSelection else {
            completionHandler()
            return
        }
        Task { @MainActor in
            defer { completionHandler() }
            await handleSearchSelection(selection)
        }
    }

    public func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        guard let results = lastSearchResults, !results.isEmpty else {
            return
        }
        let template = templateBuilder.buildSearchResultsTemplate(
            query: lastSearchQuery,
            results: results
        ) { [weak self] selection in
            await self?.handleSearchSelection(selection)
        }
        pushTemplate(template)
    }

    // MARK: - CPNowPlayingTemplateObserver

    nonisolated public func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let template = await self.templateBuilder.buildUpNextTemplate { [weak self] in
                self?.presentNowPlaying()
            }
            self.activeUpNextTemplate = template
            self.pushTemplate(template)
        }
    }

    nonisolated public func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let albumTemplate = await self.templateBuilder.buildCurrentAlbumTemplate(
                onPresentNowPlaying: { [weak self] in
                    self?.presentNowPlaying()
                }
            ) else {
                return
            }
            self.pushTemplate(albumTemplate)
        }
    }

    // MARK: - Navigation & Playback Helpers

    private func handleSearchSelection(_ selection: CarPlaySearchSelection) async {
        let didPlay: Bool
        switch selection {
        case .song(let trackID):
            didPlay = await router.playTrack(id: trackID)
        case .album(let albumKey):
            didPlay = await router.playAlbum(albumKey: albumKey, startingAt: 0)
        case .artist(let artistName):
            didPlay = await router.playArtist(name: artistName)
        case .playlist(let playlistID, let isSmart):
            didPlay = await router.playPlaylist(id: playlistID, isSmart: isSmart)
        }
        if didPlay {
            presentNowPlaying()
        }
    }

    private func pushTemplate(_ template: CPTemplate) {
        guard let interfaceController, !isTransitioningTemplate else { return }
        if interfaceController.topTemplate === template {
            return
        }
        if interfaceController.templates.contains(where: { $0 === template }) {
            isTransitioningTemplate = true
            interfaceController.pop(to: template, animated: true) { [weak self] success, error in
                Task { @MainActor [weak self] in
                    self?.isTransitioningTemplate = false
                    if let error {
                        self?.logger.error("CarPlay pop(to:) failed: \(error.localizedDescription, privacy: .public)")
                    } else if !success {
                        self?.logger.warning("CarPlay pop(to:) did not complete")
                    }
                }
            }
            return
        }

        let currentDepth = interfaceController.templates.count
        if currentDepth >= Self.maximumTemplateStackDepth {
            logger.warning("CarPlay stack reached maximum depth (\(currentDepth)); popping top template before pushing next screen.")
            isTransitioningTemplate = true
            interfaceController.popTemplate(animated: false) { [weak self, weak interfaceController] success, popError in
                Task { @MainActor [weak self, weak interfaceController] in
                    guard let self else { return }
                    if let popError {
                        self.logger.error("CarPlay pre-push pop failed: \(popError.localizedDescription, privacy: .public)")
                    }
                    guard success,
                          popError == nil,
                          let interfaceController,
                          self.interfaceController === interfaceController,
                          interfaceController.templates.count < Self.maximumTemplateStackDepth else {
                        self.isTransitioningTemplate = false
                        return
                    }
                    interfaceController.pushTemplate(template, animated: true) { [weak self, weak interfaceController] pushSuccess, pushError in
                        Task { @MainActor [weak self, weak interfaceController] in
                            self?.isTransitioningTemplate = false
                            let depth = interfaceController?.templates.count ?? -1
                            if let pushError {
                                self?.logger.error("CarPlay pushTemplate failed after stack trim (depth=\(depth)): \(pushError.localizedDescription, privacy: .public)")
                            } else if !pushSuccess {
                                self?.logger.warning("CarPlay pushTemplate returned false after stack trim (depth=\(depth))")
                            }
                        }
                    }
                }
            }
            return
        }

        isTransitioningTemplate = true
        interfaceController.pushTemplate(template, animated: true) { [weak self, weak interfaceController] success, error in
            Task { @MainActor [weak self, weak interfaceController] in
                self?.isTransitioningTemplate = false
                let depth = interfaceController?.templates.count ?? -1
                if let error {
                    self?.logger.error("CarPlay pushTemplate failed (depth=\(depth)): \(error.localizedDescription, privacy: .public)")
                } else if !success {
                    self?.logger.warning("CarPlay pushTemplate returned false (depth=\(depth))")
                }
            }
        }
    }

    private func presentNowPlaying() {
        guard let interfaceController, !isTransitioningTemplate else { return }
        let nowPlaying = CPNowPlayingTemplate.shared
        if interfaceController.topTemplate === nowPlaying {
            return
        }
        if interfaceController.templates.contains(nowPlaying) {
            isTransitioningTemplate = true
            interfaceController.pop(to: nowPlaying, animated: true) { [weak self] success, error in
                Task { @MainActor [weak self] in
                    self?.isTransitioningTemplate = false
                    if let error {
                        self?.logger.error("CarPlay pop to Now Playing failed: \(error.localizedDescription, privacy: .public)")
                    } else if !success {
                        self?.logger.warning("CarPlay pop to Now Playing returned false")
                    }
                }
            }
            return
        }

        if interfaceController.templates.count >= Self.maximumTemplateStackDepth {
            isTransitioningTemplate = true
            interfaceController.popTemplate(animated: false) { [weak self, weak interfaceController] success, popError in
                Task { @MainActor [weak self, weak interfaceController] in
                    guard let self else { return }
                    if let popError {
                        self.logger.error("CarPlay pop before Now Playing failed: \(popError.localizedDescription, privacy: .public)")
                    }
                    guard success,
                          popError == nil,
                          let interfaceController,
                          self.interfaceController === interfaceController,
                          interfaceController.templates.count < Self.maximumTemplateStackDepth else {
                        self.isTransitioningTemplate = false
                        return
                    }
                    interfaceController.pushTemplate(nowPlaying, animated: true) { [weak self] pushSuccess, pushError in
                        Task { @MainActor [weak self] in
                            self?.isTransitioningTemplate = false
                            if let pushError {
                                self?.logger.error("CarPlay push Now Playing failed after trim: \(pushError.localizedDescription, privacy: .public)")
                            } else if !pushSuccess {
                                self?.logger.warning("CarPlay push Now Playing returned false after trim")
                            }
                        }
                    }
                }
            }
        } else {
            isTransitioningTemplate = true
            interfaceController.pushTemplate(nowPlaying, animated: true) { [weak self] success, error in
                Task { @MainActor [weak self] in
                    self?.isTransitioningTemplate = false
                    if let error {
                        self?.logger.error("CarPlay push Now Playing failed: \(error.localizedDescription, privacy: .public)")
                    } else if !success {
                        self?.logger.warning("CarPlay push Now Playing returned false")
                    }
                }
            }
        }
    }

    private func configureNowPlayingTemplate() {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = true
        nowPlaying.upNextTitle = String(localized: "Up Next")
        nowPlaying.isAlbumArtistButtonEnabled = true
        updateNowPlayingButtons()
        nowPlaying.add(self)
    }

    private func updateNowPlayingButtons() {
        let snapshot = router.currentQueueSnapshot()
        let nowPlaying = CPNowPlayingTemplate.shared

        var buttons: [CPNowPlayingButton] = []
        // While the radio is on, the bookmark puts its song on the Heard List. A heart is for songs of the library.
        let stationSongSaved = router.isStationSongSaved
        if stationSongSaved == nil, let heartImage = UIImage(systemName: snapshot.isLoved ? "heart.fill" : "heart") {
            let loveButton = CPNowPlayingImageButton(image: heartImage) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.router.toggleLoveCurrentTrack()
                    self.updateNowPlayingButtons()
                }
            }
            loveButton.isSelected = snapshot.isLoved
            buttons.append(loveButton)
        }

        let shuffleButton = CPNowPlayingShuffleButton { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.router.toggleShuffle()
                self.updateNowPlayingButtons()
            }
        }
        shuffleButton.isSelected = snapshot.isShuffleEnabled
        buttons.append(shuffleButton)

        let repeatButton = CPNowPlayingRepeatButton { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.router.cycleRepeatMode()
                self.updateNowPlayingButtons()
            }
        }
        repeatButton.isSelected = snapshot.repeatMode != .off
        buttons.append(repeatButton)

        let rateButton = CPNowPlayingPlaybackRateButton { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = self.router.cyclePlaybackRate()
                self.updateNowPlayingButtons()
            }
        }
        rateButton.isSelected = abs(snapshot.playbackRate - 1.0) > 0.01
        buttons.append(rateButton)

        let hasBookmark = stationSongSaved ?? snapshot.hasBookmarkOnCurrentTrack
        if let bookmarkImage = UIImage(systemName: hasBookmark ? "bookmark.fill" : "bookmark") {
            let bookmarkButton = CPNowPlayingImageButton(image: bookmarkImage) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.router.bookmarkCurrentTrack()
                    self.updateNowPlayingButtons()
                }
            }
            bookmarkButton.isSelected = hasBookmark
            buttons.append(bookmarkButton)
        }

        nowPlaying.updateNowPlayingButtons(buttons)
    }

    private func refreshDynamicTabs() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            guard let self, self.interfaceController != nil, !Task.isCancelled else { return }
            if let libraryTab = self.libraryTab {
                await self.templateBuilder.refreshLibraryTab(
                    libraryTab,
                    onPushTemplate: { [weak self] template in
                        self?.pushTemplate(template)
                    },
                    onPresentNowPlaying: { [weak self] in
                        self?.presentNowPlaying()
                    }
                )
            }
            guard self.interfaceController != nil, !Task.isCancelled else { return }
            if let playlistsTab = self.playlistsTab {
                await self.templateBuilder.refreshPlaylistsTab(
                    playlistsTab,
                    onPushTemplate: { [weak self] template in
                        self?.pushTemplate(template)
                    },
                    onPresentNowPlaying: { [weak self] in
                        self?.presentNowPlaying()
                    }
                )
            }
            guard self.interfaceController != nil, !Task.isCancelled else { return }
            if let queueTab = self.queueTab {
                await self.templateBuilder.refreshQueueTab(
                    queueTab,
                    onPresentNowPlaying: { [weak self] in
                        self?.presentNowPlaying()
                    }
                )
            }
            guard self.interfaceController != nil, !Task.isCancelled else { return }
            if let upNext = self.activeUpNextTemplate {
                await self.templateBuilder.refreshUpNextTemplate(upNext) { [weak self] in
                    self?.presentNowPlaying()
                }
            }
            guard self.interfaceController != nil, !Task.isCancelled else { return }
            self.updateNowPlayingButtons()
        }
    }

    private func schedulePlaybackRefresh(includeLibrary: Bool) {
        if includeLibrary {
            pendingLibraryPlaybackRefresh = true
        }
        playbackRefreshTask?.cancel()
        let shouldRefreshLibrary = pendingLibraryPlaybackRefresh
        playbackRefreshTask = Task { @MainActor [weak self] in
            guard let self, self.interfaceController != nil, !Task.isCancelled else { return }
            self.updateNowPlayingButtons()
            if shouldRefreshLibrary, let libraryTab = self.libraryTab {
                await self.templateBuilder.refreshLibraryTab(
                    libraryTab,
                    onPushTemplate: { [weak self] template in
                        self?.pushTemplate(template)
                    },
                    onPresentNowPlaying: { [weak self] in
                        self?.presentNowPlaying()
                    }
                )
                guard self.interfaceController != nil, !Task.isCancelled else { return }
                self.pendingLibraryPlaybackRefresh = false
            }
            guard self.interfaceController != nil, !Task.isCancelled else { return }
            if let queueTab = self.queueTab {
                await self.templateBuilder.refreshQueueTab(
                    queueTab,
                    onPresentNowPlaying: { [weak self] in
                        self?.presentNowPlaying()
                    }
                )
            }
            guard self.interfaceController != nil, !Task.isCancelled else { return }
            if let upNext = self.activeUpNextTemplate {
                await self.templateBuilder.refreshUpNextTemplate(upNext) { [weak self] in
                    self?.presentNowPlaying()
                }
            }
        }
    }

    private func rebuildSearchIndexInBackground() {
        indexBuildTask?.cancel()
        indexBuildTask = Task { @MainActor [weak self] in
            guard let self, let db = try? self.router.resolveDatabase() else { return }
            if let index = try? await db.buildFuzzySearchIndex(), !Task.isCancelled {
                self.cachedSearchIndex = index
            }
        }
    }

    private func installNotifications() {
        removeNotifications()
        let libraryToken = NotificationCenter.default.addObserver(
            forName: .sonoKeepMobileLibraryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDynamicTabs()
                self?.rebuildSearchIndexInBackground()
            }
        }
        let playbackToken = NotificationCenter.default.addObserver(
            forName: .sonoKeepMobilePlaybackCommand,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.schedulePlaybackRefresh(includeLibrary: false)
            }
        }
        let playbackStateToken = NotificationCenter.default.addObserver(
            forName: .sonoKeepMobilePlaybackStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.schedulePlaybackRefresh(includeLibrary: true)
            }
        }
        notificationTokens = [libraryToken, playbackToken, playbackStateToken]
    }

    private func removeNotifications() {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        notificationTokens.removeAll()
    }
}

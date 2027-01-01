import Combine
import Foundation
import ImageIO
import SonoKeepCore
import SonoKeepIntegrations
import UIKit

/// Deep-link navigation targets routed from Widgets, Control Center, or external triggers.
public enum MobileDeepLinkDestination: String, Codable, Sendable, Hashable {
    case home
    case library
    case loved
    case recentlyAdded
    case search
    case nowPlaying
}

/// Wire command written by WidgetKit and Control Center intents to `MobileAppGroup.pendingWidgetCommandURL`.
public enum MobileWidgetCommandKind: String, Codable, Sendable, Hashable {
    case togglePlayPause
    case play
    case pause
    case nextTrack
    case previousTrack
    case loveCurrentTrack
    case resumeSavedQueue
    case bookmarkCurrentTrack
    case toggleEQBypass
    case playConfiguredTarget
    case openApp
    case openLibrary
    case openLoved
    case openRecentlyAdded
}

/// JSON payload written atomically to `MobileAppGroup.pendingWidgetCommandURL`.
public struct PendingWidgetCommand: Codable, Sendable, Equatable {
    public var id: UUID
    public var targetSavedQueueID: UUID?
    public var targetKind: String?
    public var targetIdentifier: String?
    public var kind: MobileWidgetCommandKind
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        kind: MobileWidgetCommandKind,
        targetSavedQueueID: UUID? = nil,
        targetKind: String? = nil,
        targetIdentifier: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.targetSavedQueueID = targetSavedQueueID
        self.targetKind = targetKind
        self.targetIdentifier = targetIdentifier
        self.createdAt = createdAt
    }
}

/// Playback or navigation command buffered if triggered before `MobilePlaybackController` attaches.
public enum MobileIntentCommand: Sendable, Equatable {
    case playTracks(trackIDs: [UUID], startingAt: Int)
    case playAlbum(albumKey: String, startingAt: Int)
    case playPlaylist(playlistID: UUID, isSmart: Bool)
    case playArtist(artistName: String)
    case switchSavedQueue(queueID: UUID)
    case togglePlayPause
    case play
    case pause
    case nextTrack
    case previousTrack
    case loveCurrentTrack
    case bookmarkCurrentTrack(note: String?)
    case toggleEQBypass
    case setEQBypass(Bool)
    case startSleepTimer(minutes: Int)
    case playConfiguredTarget(kind: String, id: UUID)
    case resumeSavedQueue(targetSavedQueueID: UUID?)
    case openDestination(MobileDeepLinkDestination)
}

/// Read-only snapshot of live playback queue state exposed to CarPlay without coupling to a concrete controller.
public struct MobileQueueStateSnapshot: Sendable {
    public let queue: [Track]
    public let currentIndex: Int
    public let currentTrack: Track?
    public let isPlaying: Bool
    public let isLoved: Bool
    public let isShuffleEnabled: Bool
    public let repeatMode: RepeatMode
    public let playbackRate: Double
    public let hasBookmarkOnCurrentTrack: Bool
    public let savedQueues: [SavedQueue]
    public let activeSavedQueueID: UUID?

    public init(
        queue: [Track],
        currentIndex: Int,
        currentTrack: Track?,
        isPlaying: Bool,
        isLoved: Bool = false,
        isShuffleEnabled: Bool = false,
        repeatMode: RepeatMode = .off,
        playbackRate: Double = 1.0,
        hasBookmarkOnCurrentTrack: Bool = false,
        savedQueues: [SavedQueue],
        activeSavedQueueID: UUID?
    ) {
        self.queue = queue
        self.currentIndex = currentIndex
        self.currentTrack = currentTrack
        self.isPlaying = isPlaying
        self.isLoved = isLoved
        self.isShuffleEnabled = isShuffleEnabled
        self.repeatMode = repeatMode
        self.playbackRate = playbackRate
        self.hasBookmarkOnCurrentTrack = hasBookmarkOnCurrentTrack
        self.savedQueues = savedQueues
        self.activeSavedQueueID = activeSavedQueueID
    }

    public static let empty = MobileQueueStateSnapshot(
        queue: [],
        currentIndex: 0,
        currentTrack: nil,
        isPlaying: false,
        isLoved: false,
        isShuffleEnabled: false,
        repeatMode: .off,
        playbackRate: 1.0,
        hasBookmarkOnCurrentTrack: false,
        savedQueues: [],
        activeSavedQueueID: nil
    )
}

/// Shared `@MainActor` bridge connecting App Intents, Siri Shortcuts, CarPlay, Widgets, and Control Center
/// to the live `MobilePlaybackControlling` controller and offline `LibraryDatabase`.
@MainActor
public final class MobileIntentRouter: ObservableObject {
    public static let shared = MobileIntentRouter(registerSystemObservers: true)

    public nonisolated static let darwinWidgetCommandNotification = "audio.sonokeep.mobile.widgetCommandPosted"

    @Published public private(set) var pendingDestination: MobileDeepLinkDestination?
    @Published public private(set) var lastCommandError: String?
    @Published public var queueResumeError: String?
    /// Why the playlist of a button in Control Center did not play.
    @Published var playlistError: String?
    /// Why a file opened from another app could not be added.
    @Published var openedFileError: String?

    /// How things ended whose page was left meanwhile.
    @Published private(set) var pageMessages: [MobileWindowMessage] = []

    var hasWindowMessage: Bool {
        queueResumeError != nil || playlistError != nil || openedFileError != nil || !pageMessages.isEmpty
    }

    /// For the end of something whose page can't say it any more.
    func say(_ text: String, title: String) {
        pageMessages.append(MobileWindowMessage(kind: .page(title), text: text))
    }

    /// The next message for the user. It is gone afterwards, so of several open windows only one can show it.
    func takeWindowMessage() -> MobileWindowMessage? {
        if let text = queueResumeError {
            queueResumeError = nil
            return MobileWindowMessage(kind: .queue, text: text)
        }
        if let text = playlistError {
            playlistError = nil
            return MobileWindowMessage(kind: .playlist, text: text)
        }
        guard let text = openedFileError else {
            return pageMessages.isEmpty ? nil : pageMessages.removeFirst()
        }
        openedFileError = nil
        return MobileWindowMessage(kind: .openedFile, text: text)
    }

    public var onOpenDestination: ((MobileDeepLinkDestination) -> Void)?

    private var destinationHandlers: [String: (MobileDeepLinkDestination) -> Void] = [:]
    private var destinationHandlerOrder: [String] = []
    private weak var playbackController: (any MobilePlaybackControlling)?
    private var database: LibraryDatabase?
    private var pendingCommands: [MobileIntentCommand] = []
    private var processedWidgetCommandIDs: [UUID] = []
    private var widgetCommandDrainTail: Task<Void, Never>?
    private var notificationTokens: [NSObjectProtocol] = []
    private var hasDarwinObserver = false

    public init(
        database: LibraryDatabase? = nil,
        registerSystemObservers: Bool = false
    ) {
        self.database = database
        if registerSystemObservers {
            installObservers()
        }
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
        if hasDarwinObserver {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            CFNotificationCenterRemoveObserver(
                center,
                Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(Self.darwinWidgetCommandNotification as CFString),
                nil
            )
        }
    }

    // MARK: - Controller & Database Attachment

    /// Attaches the live playback controller and drains any commands queued during cold launch.
    public func attach(
        playbackController: any MobilePlaybackControlling,
        database: LibraryDatabase? = nil
    ) {
        self.playbackController = playbackController
        if let database {
            self.database = database
        }
        consumePendingWidgetCommandIfNeeded()
        drainPendingCommands()
        if !notificationTokens.isEmpty { SiriNames.shared.keepUpToDate() }
    }

    public func detachPlaybackController() {
        playbackController = nil
    }

    public func configure(database: LibraryDatabase) {
        self.database = database
    }

    /// Returns the injected database or lazily opens the shared App Group SQLite database.
    public func resolveDatabase() throws -> LibraryDatabase {
        if let database {
            return database
        }
        let opened = try LibraryDatabase(url: MobileAppGroup.databaseURL)
        self.database = opened
        return opened
    }

    public var hasAttachedPlaybackController: Bool {
        playbackController != nil
    }

    public var queuedCommandCount: Int {
        pendingCommands.count
    }

    /// Snapshot of current queue and saved queues for CarPlay and intent queries.
    public func currentQueueSnapshot() -> MobileQueueStateSnapshot {
        guard let controller = playbackController else {
            return .empty
        }
        let concrete = controller as? MobilePlaybackController
        return MobileQueueStateSnapshot(
            queue: controller.queue,
            currentIndex: controller.currentQueueIndex,
            currentTrack: controller.currentTrack,
            isPlaying: controller.isPlaying,
            isLoved: concrete?.isCurrentTrackLoved ?? controller.currentTrack?.isLoved ?? false,
            isShuffleEnabled: concrete?.isShuffleEnabled ?? false,
            repeatMode: concrete?.repeatMode ?? .off,
            playbackRate: concrete?.playbackRate ?? 1.0,
            hasBookmarkOnCurrentTrack: !(concrete?.currentTrackBookmarks.isEmpty ?? true),
            savedQueues: controller.savedQueues,
            activeSavedQueueID: controller.activeSavedQueueID
        )
    }

    // MARK: - Playback Routing

    /// A list on the screen of the car keeps its songs while hearts and plays change. With an old copy a loved song had an
    /// empty heart in the player when it was started again, and the next tap loved it once more.
    private func asTheyAreNow(_ songs: [Track]) -> [Track] {
        guard let player = playbackController as? MobilePlaybackController,
              let known = player.songsInLibrary?(songs.map(\.id)) else { return songs }
        let now = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return songs.map { now[$0.id] ?? $0 }
    }

    @discardableResult
    public func play(tracks: [Track], startingAt index: Int = 0, sourceLabel: String? = nil) async -> Bool {
        let tracks = asTheyAreNow(tracks)
        let playable = tracks.filter { !$0.isOffline }
        guard !playable.isEmpty else {
            lastCommandError = String(localized: "No local songs available to play.")
            return false
        }

        let preceding = tracks.prefix(max(0, index)).filter { !$0.isOffline }.count
        let clampedIndex = min(preceding, playable.count - 1)
        lastCommandError = nil

        if let controller = playbackController {
            if let concrete = controller as? MobilePlaybackController {
                await concrete.play(tracks: playable, startingAt: clampedIndex, sourceLabel: sourceLabel)
            } else {
                await controller.play(tracks: playable, startingAt: clampedIndex)
            }
            postPlaybackCommandNotification(
                action: "playTracks",
                extra: [
                    "trackIDs": playable.map(\.id.uuidString),
                    "startingAt": clampedIndex
                ]
            )
            if !controller.isPlaying, let error = (controller as? MobilePlaybackController)?.lastPlaybackError {
                lastCommandError = error
                return false
            }
            return true
        }

        enqueueColdCommand(.playTracks(trackIDs: playable.map(\.id), startingAt: clampedIndex))
        postPlaybackCommandNotification(
            action: "playTracks",
            extra: [
                "trackIDs": playable.map(\.id.uuidString),
                "startingAt": clampedIndex
            ]
        )
        return true
    }

    /// Jumps to a song inside the live playback queue by track ID and occurrence index without
    /// overwriting queue edits made on iPhone or iPad.
    @discardableResult
    public func playQueueTrack(id: UUID, fallbackOccurrenceIndex: Int) async -> Bool {
        guard let concrete = playbackController as? MobilePlaybackController else {
            return await playTrack(id: id)
        }
        let liveQueue = concrete.queue
        guard !liveQueue.isEmpty else {
            return await playTrack(id: id)
        }

        let targetIndex: Int?
        if liveQueue.indices.contains(fallbackOccurrenceIndex), liveQueue[fallbackOccurrenceIndex].id == id {
            targetIndex = fallbackOccurrenceIndex
        } else if let upcoming = liveQueue.indices.first(where: { $0 >= concrete.currentQueueIndex && liveQueue[$0].id == id }) {
            targetIndex = upcoming
        } else {
            targetIndex = liveQueue.firstIndex(where: { $0.id == id })
        }

        if let targetIndex {
            await concrete.playQueueIndex(targetIndex)
            postPlaybackStateNotification(action: "playQueueIndex", extra: ["index": targetIndex])
            return true
        }
        return await playTrack(id: id)
    }

    @discardableResult
    public func playTrack(id: UUID) async -> Bool {
        do {
            let db = try resolveDatabase()
            guard let track = try await db.fetchTrack(id: id) else {
                lastCommandError = String(localized: "Song not found in library.")
                return false
            }
            return await play(tracks: [track], startingAt: 0)
        } catch {
            lastCommandError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not play this song."))
            return false
        }
    }

    @discardableResult
    public func playAlbum(albumKey: String, startingAt index: Int = 0) async -> Bool {
        do {
            let tracks = try await resolveAlbumTracks(albumKey: albumKey)
            guard !tracks.isEmpty else {
                lastCommandError = String(localized: "Album not found in library.")
                return false
            }
            if playbackController != nil {
                return await play(tracks: tracks, startingAt: index)
            }
            enqueueColdCommand(.playAlbum(albumKey: albumKey, startingAt: index))
            postPlaybackCommandNotification(action: "playAlbum", extra: ["albumKey": albumKey])
            return true
        } catch {
            lastCommandError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not play this album."))
            return false
        }
    }

    @discardableResult
    public func playPlaylist(id: UUID, isSmart: Bool) async -> Bool {
        do {
            let tracks = try await resolvePlaylistTracks(id: id, isSmart: isSmart)
            guard !tracks.isEmpty else {
                let db = try resolveDatabase()
                let isThere: Bool
                if isSmart {
                    isThere = try await db.fetchSmartPlaylist(id: id) != nil
                } else {
                    isThere = try await db.fetchManualPlaylist(id: id) != nil
                }
                lastCommandError = isThere
                    ? String(localized: "Playlist has no playable songs.")
                    : String(localized: "This playlist no longer exists. Choose another playlist.")
                return false
            }
            if playbackController != nil {
                return await play(tracks: tracks, startingAt: 0)
            }
            enqueueColdCommand(.playPlaylist(playlistID: id, isSmart: isSmart))
            postPlaybackCommandNotification(
                action: "playPlaylist",
                extra: ["playlistID": id.uuidString, "isSmart": isSmart]
            )
            return true
        } catch {
            lastCommandError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not play this playlist."))
            return false
        }
    }

    @discardableResult
    public func playArtist(name: String) async -> Bool {
        do {
            let tracks = try await resolveArtistTracks(artistName: name)
            guard !tracks.isEmpty else {
                lastCommandError = String(localized: "No songs found for \(name).")
                return false
            }
            if playbackController != nil {
                return await play(tracks: tracks, startingAt: 0)
            }
            enqueueColdCommand(.playArtist(artistName: name))
            postPlaybackCommandNotification(action: "playArtist", extra: ["artistName": name])
            return true
        } catch {
            lastCommandError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not play songs by \(name)."))
            return false
        }
    }

    @discardableResult
    public func switchSavedQueue(id: UUID) async -> Bool {
        if let controller = playbackController {
            let concrete = controller as? MobilePlaybackController
            if controller.savedQueues.isEmpty {
                await concrete?.refreshSavedQueues()
            }
            await controller.switchToSavedQueue(id)
            guard controller.activeSavedQueueID == id else {
                lastCommandError = concrete?.queueError ?? String(localized: "Saved queue unavailable.")
                return false
            }
            lastCommandError = nil
            postPlaybackStateNotification(action: "switchSavedQueue", extra: ["queueID": id.uuidString])
            return true
        }

        do {
            let db = try resolveDatabase()
            guard try await db.fetchSavedQueue(id: id) != nil else {
                lastCommandError = String(localized: "Saved queue not found.")
                return false
            }
            enqueueColdCommand(.switchSavedQueue(queueID: id))
            postPlaybackStateNotification(action: "switchSavedQueue", extra: ["queueID": id.uuidString])
            return true
        } catch {
            lastCommandError = UserFacingErrorFormatter.format(error, fallback: String(localized: "Could not open this saved queue."))
            return false
        }
    }

    public func togglePlayPause() async {
        if let controller = playbackController {
            // A station that is on or paused is what the listener means, not the song before it.
            if (controller as? MobilePlaybackController)?.liveRadio?.answer(.toggle) == true {
                postPlaybackStateNotification(action: "togglePlayPause")
                return
            }
            await (controller as? MobilePlaybackController)?.restoreLastSessionIfNeeded()
            controller.togglePlayPause()
            postPlaybackStateNotification(action: "togglePlayPause")
            return
        }
        enqueueColdCommand(.togglePlayPause)
        postPlaybackStateNotification(action: "togglePlayPause")
    }

    /// Play or pause for Siri, which says what happened: whether music plays now, or `nil` when it could not start.
    func togglePlayPauseAndWait() async -> Bool? {
        lastCommandError = nil
        guard let controller = playbackController else { return nil }
        let concrete = controller as? MobilePlaybackController
        // A station that is on or paused is what the listener means, not the song before it.
        if let radio = concrete?.liveRadio {
            let wasOn = radio.isOn
            if radio.answer(.toggle) {
                guard wasOn || radio.isOn else {
                    lastCommandError = radio.lastError
                    return nil
                }
                return radio.isOn
            }
        }
        await concrete?.restoreLastSessionIfNeeded()
        guard controller.currentTrack != nil || !controller.queue.isEmpty else {
            lastCommandError = String(localized: "There is nothing to resume yet. Choose a song in SonoKeep first.")
            return nil
        }
        let shouldPlay = !controller.isPlaying
        // A song that could not be opened before may work now. Its old message must not end the wait below.
        concrete?.clearPlaybackError()
        await togglePlayPause()
        // Opening the song can take a moment, for example from a file in iCloud.
        for _ in 0..<60 where controller.isPlaying != shouldPlay && concrete?.lastPlaybackError == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard controller.isPlaying == shouldPlay else {
            lastCommandError = concrete?.lastPlaybackError
            return nil
        }
        return shouldPlay
    }

    /// For a button that names the song. A station that was on last is over then.
    func resumeSong() async {
        (playbackController as? MobilePlaybackController)?.liveRadio?.answer(.stop)
        await setPlaying(true)
    }

    public func setPlaying(_ shouldPlay: Bool) async {
        if let controller = playbackController {
            if shouldPlay, (controller as? MobilePlaybackController)?.liveRadio?.answer(.play) == true {
                postPlaybackStateNotification(action: "play")
                return
            }
            if shouldPlay {
                await (controller as? MobilePlaybackController)?.restoreLastSessionIfNeeded()
                if !controller.isPlaying && (controller.currentTrack != nil || !controller.queue.isEmpty) {
                    controller.togglePlayPause()
                }
            } else if controller.isPlaying {
                controller.togglePlayPause()
            } else {
                (controller as? MobilePlaybackController)?.liveRadio?.answer(.pause)
            }
            postPlaybackStateNotification(action: shouldPlay ? "play" : "pause")
            return
        }
        enqueueColdCommand(shouldPlay ? .play : .pause)
        postPlaybackStateNotification(action: shouldPlay ? "play" : "pause")
    }

    public func nextTrack() async {
        if let controller = playbackController {
            await (controller as? MobilePlaybackController)?.restoreLastSessionIfNeeded()
            await controller.nextTrack()
            postPlaybackStateNotification(action: "nextTrack")
            return
        }
        enqueueColdCommand(.nextTrack)
        postPlaybackStateNotification(action: "nextTrack")
    }

    public func previousTrack() async {
        if let controller = playbackController {
            // The widget shows the station. The song paused before it would silently go back to its beginning.
            if (controller as? MobilePlaybackController)?.liveRadio?.player.systemStation != nil { return }
            await (controller as? MobilePlaybackController)?.restoreLastSessionIfNeeded()
            await controller.previousTrack()
            postPlaybackStateNotification(action: "previousTrack")
            return
        }
        enqueueColdCommand(.previousTrack)
        postPlaybackStateNotification(action: "previousTrack")
    }

    /// Toggles the Loved flag on the currently playing track from Widgets, Control Center, Live Activities, or CarPlay.
    @discardableResult
    public func toggleLoveCurrentTrack() async -> Bool {
        lastCommandError = nil
        if let concrete = playbackController as? MobilePlaybackController {
            if let radio = concrete.liveRadio, radio.player.systemStation != nil {
                return saveAnnouncedSong(of: radio, in: concrete)
            }
            await concrete.restoreLastSessionIfNeeded()
            guard let song = concrete.currentTrack?.id else { return false }
            let wasLoved = concrete.isCurrentTrackLoved
            await concrete.toggleLoveCurrentTrack()
            // A heart that could not be saved jumps back. Siri must not call that "removed from Loved".
            if concrete.currentTrack?.id == song, concrete.isCurrentTrackLoved == wasLoved {
                lastCommandError = concrete.lastPlaybackError
                return false
            }
            postPlaybackStateNotification(action: "loveCurrentTrack")
            return true
        }
        if playbackController == nil {
            enqueueColdCommand(.loveCurrentTrack)
            postPlaybackStateNotification(action: "loveCurrentTrack")
            return true
        }
        return false
    }

    /// Resumes playback of the current queue, or loads and starts the most recently updated saved queue.
    @discardableResult
    public func resumeLastOrFirstSavedQueue(targetSavedQueueID: UUID? = nil) async -> Bool {
        guard let controller = playbackController else {
            enqueueColdCommand(.resumeSavedQueue(targetSavedQueueID: targetSavedQueueID))
            return true
        }
        lastCommandError = nil
        queueResumeError = nil
        let concrete = controller as? MobilePlaybackController
        await concrete?.restoreLastSessionIfNeeded()
        if targetSavedQueueID == nil, controller.currentTrack != nil || !controller.queue.isEmpty {
            if !controller.isPlaying { controller.togglePlayPause() }
            postPlaybackStateNotification(action: "resumeSavedQueue")
            return true
        }
        if controller.savedQueues.isEmpty { await concrete?.refreshSavedQueues() }
        guard let id = targetSavedQueueID ?? controller.activeSavedQueueID
                ?? controller.savedQueues.max(by: { $0.updatedAt < $1.updatedAt })?.id else {
            lastCommandError = String(localized: "No saved queues are available.")
            return false
        }
        if let concrete {
            await concrete.resumeSavedQueue(id)
            if let error = concrete.queueError ?? concrete.lastPlaybackError {
                if targetSavedQueueID != nil { queueResumeError = error }
                lastCommandError = error
                return false
            }
        } else {
            await controller.switchToSavedQueue(id)
            if controller.activeSavedQueueID == id, !controller.isPlaying { controller.togglePlayPause() }
        }
        guard controller.activeSavedQueueID == id else {
            lastCommandError = String(localized: "This saved queue no longer exists.")
            queueResumeError = lastCommandError
            return false
        }
        postPlaybackStateNotification(action: "resumeSavedQueue", extra: ["queueID": id.uuidString])
        return true
    }

    public func toggleShuffle() {
        guard let concrete = playbackController as? MobilePlaybackController else { return }
        concrete.toggleShuffle()
        postPlaybackStateNotification(action: "toggleShuffle")
    }

    public func cycleRepeatMode() {
        guard let concrete = playbackController as? MobilePlaybackController else { return }
        concrete.cycleRepeatMode()
        postPlaybackStateNotification(action: "cycleRepeatMode")
    }

    /// Inserts tracks immediately after the currently playing song without replacing the active queue.
    @discardableResult
    public func enqueueNext(_ tracks: [Track]) -> Bool {
        let playable = asTheyAreNow(tracks).filter { !$0.isOffline }
        guard !playable.isEmpty, let controller = playbackController else { return false }
        controller.enqueueNext(playable)
        postPlaybackStateNotification(action: "enqueueNext")
        return true
    }

    /// Cycles playback speed across CarPlay's discrete rate steps (`0.75× → 1.0× → 1.25× → 1.5× → 0.75×`).
    @discardableResult
    public func cyclePlaybackRate() -> Double {
        guard let concrete = playbackController as? MobilePlaybackController else { return 1.0 }
        let steps: [Double] = [0.75, 1.0, 1.25, 1.5]
        let current = concrete.playbackRate
        let next: Double
        if let idx = steps.firstIndex(where: { abs($0 - current) < 0.05 }) {
            next = steps[(idx + 1) % steps.count]
        } else {
            next = 1.0
        }
        concrete.playbackRate = next
        postPlaybackStateNotification(action: "cyclePlaybackRate", extra: ["rate": next])
        return next
    }

    /// Drops a timestamped bookmark on the currently playing track (Action Button, Shortcuts, CarPlay, Control Center).
    @discardableResult
    public func bookmarkCurrentTrack(note: String? = nil) async -> Bool {
        lastCommandError = nil
        if let concrete = playbackController as? MobilePlaybackController {
            if let radio = concrete.liveRadio, radio.player.systemStation != nil {
                return saveAnnouncedSong(of: radio, in: concrete)
            }
            await concrete.restoreLastSessionIfNeeded()
            guard concrete.currentTrack != nil else { return false }
            let created = await concrete.addBookmark(name: note)
            if created == nil { lastCommandError = concrete.markProblem }
            postPlaybackStateNotification(action: "bookmarkCurrentTrack")
            return created != nil
        }
        if playbackController == nil {
            enqueueColdCommand(.bookmarkCurrentTrack(note: note))
            return true
        }
        return false
    }

    /// Toggles EQ bypass on/off and returns the resulting bypassed state (`true` = bypassed, `false` = EQ active).
    @discardableResult
    public func toggleEQBypass() -> Bool? {
        if let concrete = playbackController as? MobilePlaybackController {
            concrete.isEQBypassedForCompare.toggle()
            let bypassed = concrete.isEQBypassedForCompare
            postPlaybackStateNotification(action: "toggleEQBypass", extra: ["bypassed": bypassed])
            return bypassed
        }
        if playbackController == nil {
            enqueueColdCommand(.toggleEQBypass)
            return nil
        }
        return nil
    }

    /// Explicitly sets EQ bypass on/off, preserving the target boolean even if buffered during cold launch.
    @discardableResult
    public func setEQBypass(_ bypassed: Bool) -> Bool {
        if let concrete = playbackController as? MobilePlaybackController {
            if concrete.isEQBypassedForCompare != bypassed {
                concrete.isEQBypassedForCompare = bypassed
            }
            postPlaybackStateNotification(action: "toggleEQBypass", extra: ["bypassed": concrete.isEQBypassedForCompare])
            return concrete.isEQBypassedForCompare
        }
        if playbackController == nil {
            enqueueColdCommand(.setEQBypass(bypassed))
            return bypassed
        }
        return bypassed
    }

    /// Starts a timed sleep timer for `minutes` minutes (or cancels if `minutes <= 0`).
    @discardableResult
    public func startSleepTimer(minutes: Int) -> Bool {
        if let concrete = playbackController as? MobilePlaybackController {
            if minutes > 0 {
                concrete.setSleepTimer(minutes: minutes)
            } else {
                concrete.cancelSleepTimer()
            }
            postPlaybackStateNotification(action: "startSleepTimer", extra: ["minutes": minutes])
            return true
        }
        if playbackController == nil {
            enqueueColdCommand(.startSleepTimer(minutes: minutes))
            return true
        }
        return false
    }

    /// Plays a configured Control Center target (`manualPlaylist`, `smartPlaylist`, or `savedQueue`).
    @discardableResult
    public func playConfiguredTarget(kind: String, id: UUID) async -> Bool {
        switch kind {
        case "manualPlaylist", "smartPlaylist":
            let played = await playPlaylist(id: id, isSmart: kind == "smartPlaylist")
            // A button in Control Center can't say why nothing happened. SonoKeep says it when it is opened next.
            playlistError = played ? nil : lastCommandError
            return played
        case "savedQueue":
            return await resumeLastOrFirstSavedQueue(targetSavedQueueID: id)
        default:
            return false
        }
    }

    /// The station that can be heard now. "The current song" is then not the song paused before it.
    var stationOnAir: InternetRadioStation? {
        guard let radio = (playbackController as? MobilePlaybackController)?.liveRadio, radio.isOn else { return nil }
        return radio.player.systemStation
    }

    var isRadioOnAir: Bool { stationOnAir != nil }

    /// A station that was paused last. Play, heart and bookmark outside the app still mean it, not the song before it.
    var isRadioPaused: Bool {
        guard let radio = (playbackController as? MobilePlaybackController)?.liveRadio else { return false }
        return !radio.isOn && radio.player.systemStation != nil
    }

    /// Heart and bookmark in CarPlay: `nil` while no station is on or paused, else whether its song is on the Heard List.
    var isStationSongSaved: Bool? {
        guard let radio = (playbackController as? MobilePlaybackController)?.liveRadio,
              radio.player.systemStation != nil else { return nil }
        return radio.isAnnouncedSongSaved
    }

    /// Heart and bookmark mean the song the station announced, never the one paused before the radio.
    /// It goes to the Heard List, as with the button on the radio page. Returns false when there is nothing to save.
    private func saveAnnouncedSong(of radio: MobileRadioStore, in controller: MobilePlaybackController) -> Bool {
        // Until the first announcement the station's own name stands in for the title.
        let isSaved = radio.player.announcedSong != nil
            && (radio.isAnnouncedSongSaved || radio.bookmarkCurrentTrack() != nil)
        // The widget may already show another heart. It gets the real one back.
        controller.refreshSystemOutputsForSessionChange()
        return isSaved
    }

    private func stationSummary(_ station: InternetRadioStation, from controller: MobilePlaybackController) -> String {
        if controller.hideTrackTitleOnLockScreen {
            let listening = String(localized: "Private Listening")
            return "SonoKeep · \(listening)"
        }
        var parts: [String] = [station.name]
        if let song = controller.liveRadio?.player.announcedSong {
            if !song.artist.isEmpty { parts.append(song.artist) }
            parts.append(song.title)
        }
        return parts.joined(separator: " · ")
    }

    /// Returns a concise formatted metadata summary of the currently playing song for Shortcuts / Action Button.
    /// Respects Lock Screen Privacy Mode (`hideTrackTitleOnLockScreen`) so titles/artists are never leaked.
    public func currentTrackInfoSummary() -> String? {
        guard let concrete = playbackController as? MobilePlaybackController else { return nil }
        if let station = stationOnAir { return stationSummary(station, from: concrete) }
        guard let track = concrete.currentTrack else { return nil }
        let elapsed = MobileLibraryFormatting.trackDuration(concrete.currentTime)
        let total = MobileLibraryFormatting.trackDuration(concrete.duration > 0 ? concrete.duration : track.effectiveDurationSeconds)
        if concrete.hideTrackTitleOnLockScreen {
            let stateText = concrete.isPlaying ? String(localized: "Private Listening") : String(localized: "Paused")
            return String(localized: "SonoKeep · \(stateText) · \(elapsed) / \(total)")
        }
        var parts: [String] = []
        let artist = track.artistDisplay.isEmpty ? String(localized: "Unknown Artist") : track.artistDisplay
        parts.append("\(track.displayTitle) — \(artist)")
        if !track.album.isEmpty {
            parts.append(track.album)
        }
        let badge = concrete.telemetry.formattedBadge
        if !badge.isEmpty {
            parts.append(badge)
        }
        parts.append("\(elapsed) / \(total)")
        return parts.joined(separator: " · ")
    }

    // MARK: - Deep Link & Widget Command Bridge

    /// Registers a per-scene/window destination handler so closing one iPadOS window never strands
    /// deep links on a dead scene and opening a new window never replays an already-delivered link.
    public func registerDestinationHandler(
        id: UUID,
        handler: @escaping (MobileDeepLinkDestination) -> Void
    ) {
        registerDestinationHandler(id: id.uuidString, handler: handler)
    }

    public func unregisterDestinationHandler(id: UUID) {
        unregisterDestinationHandler(id: id.uuidString)
    }

    public func registerDestinationHandler(
        id: String,
        handler: @escaping (MobileDeepLinkDestination) -> Void
    ) {
        destinationHandlers[id] = handler
        destinationHandlerOrder.removeAll { $0 == id }
        destinationHandlerOrder.append(id)
        if let pending = consumePendingDestination() {
            handler(pending)
        }
    }

    public func unregisterDestinationHandler(id: String) {
        destinationHandlers.removeValue(forKey: id)
        destinationHandlerOrder.removeAll { $0 == id }
    }

    public func openDestination(_ destination: MobileDeepLinkDestination) {
        if let activeID = destinationHandlerOrder.last,
           let handler = destinationHandlers[activeID] {
            pendingDestination = nil
            handler(destination)
            return
        }
        if let legacyHandler = onOpenDestination {
            pendingDestination = nil
            legacyHandler(destination)
            return
        }
        pendingDestination = destination
    }

    public func consumePendingDestination() -> MobileDeepLinkDestination? {
        let current = pendingDestination
        pendingDestination = nil
        return current
    }

    /// The page a `sonokeep://` link opens, or nil for a link that does something else.
    nonisolated static func page(of url: URL) -> MobileDeepLinkDestination? {
        guard url.scheme?.lowercased() == "sonokeep" else { return nil }
        switch (url.host ?? "").lowercased() {
        case "now-playing", "nowplaying": return .nowPlaying
        case "home": return .home
        case "library": return .library
        case "loved": return .loved
        case "recently-added", "recentlyadded": return .recentlyAdded
        case "search": return .search
        default: return nil
        }
    }

    /// Routes `sonokeep://` links from Widgets, Control Center, or Shortcuts.
    @discardableResult
    public func handleURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "sonokeep" else {
            return false
        }
        if let page = Self.page(of: url) {
            openDestination(page)
            return true
        }
        let host = (url.host ?? "").lowercased()
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()

        switch host {
        case "playback":
            switch path {
            case "toggle":
                Task { await self.togglePlayPause() }
                return true
            case "play":
                Task { await self.setPlaying(true) }
                return true
            case "pause":
                Task { await self.setPlaying(false) }
                return true
            case "next":
                Task { await self.nextTrack() }
                return true
            case "previous":
                Task { await self.previousTrack() }
                return true
            default:
                return false
            }
        default:
            return false
        }
    }

    /// Reads and drains any queued command file written by WidgetKit or Control Center using
    /// `NSFileCoordinator` so rapid taps never race or overwrite each other.
    public func consumePendingWidgetCommandIfNeeded() {
        let url = MobileAppGroup.pendingWidgetCommandURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return
        }

        var coordinatorError: NSError?
        var drainedCommands: [PendingWidgetCommand] = []
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forDeleting, error: &coordinatorError) { coordinatedURL in
            guard let data = try? Data(contentsOf: coordinatedURL) else {
                try? FileManager.default.removeItem(at: coordinatedURL)
                return
            }
            if let batch = try? JSONDecoder().decode([PendingWidgetCommand].self, from: data) {
                drainedCommands = batch
            } else if let single = try? JSONDecoder().decode(PendingWidgetCommand.self, from: data) {
                drainedCommands = [single]
            }
            try? FileManager.default.removeItem(at: coordinatedURL)
        }

        if coordinatorError != nil && drainedCommands.isEmpty && FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url) {
                if let batch = try? JSONDecoder().decode([PendingWidgetCommand].self, from: data) {
                    drainedCommands = batch
                } else if let single = try? JSONDecoder().decode(PendingWidgetCommand.self, from: data) {
                    drainedCommands = [single]
                }
            }
            try? FileManager.default.removeItem(at: url)
        }

        let now = Date()
        var freshCommands: [PendingWidgetCommand] = []
        for command in drainedCommands {
            guard !processedWidgetCommandIDs.contains(command.id) else { continue }
            // Ignore stale commands left on disk for more than 10 minutes.
            guard now.timeIntervalSince(command.createdAt) < 600 else { continue }
            processedWidgetCommandIDs.append(command.id)
            if processedWidgetCommandIDs.count > 64 {
                processedWidgetCommandIDs.removeFirst(processedWidgetCommandIDs.count - 64)
            }
            freshCommands.append(command)
        }

        guard !freshCommands.isEmpty else { return }

        let previousTask = widgetCommandDrainTail
        widgetCommandDrainTail = Task { @MainActor in
            await previousTask?.value
            for command in freshCommands {
                await self.executeWidgetCommand(command)
            }
        }
    }

    func executeWidgetCommand(_ command: PendingWidgetCommand) async {
        switch command.kind {
        case .togglePlayPause:
            await togglePlayPause()
        case .play:
            await setPlaying(true)
        case .pause:
            await setPlaying(false)
        case .nextTrack:
            await nextTrack()
        case .previousTrack:
            await previousTrack()
        case .loveCurrentTrack:
            _ = await toggleLoveCurrentTrack()
        case .resumeSavedQueue:
            _ = await resumeLastOrFirstSavedQueue(targetSavedQueueID: command.targetSavedQueueID)
        case .bookmarkCurrentTrack:
            _ = await bookmarkCurrentTrack()
        case .toggleEQBypass:
            if let explicit = command.targetIdentifier {
                let desired = (explicit == "true")
                _ = setEQBypass(desired)
            } else {
                _ = toggleEQBypass()
            }
        case .playConfiguredTarget:
            if let kind = command.targetKind,
               let rawID = command.targetIdentifier,
               let uuid = UUID(uuidString: rawID) {
                _ = await playConfiguredTarget(kind: kind, id: uuid)
            }
        case .openApp:
            openDestination(.nowPlaying)
        case .openLibrary:
            openDestination(.library)
        case .openLoved:
            openDestination(.loved)
        case .openRecentlyAdded:
            openDestination(.recentlyAdded)
        }
    }

    // MARK: - Shared Library Resolution Helpers

    public func resolveAlbumTracks(albumKey: String) async throws -> [Track] {
        let db = try resolveDatabase()
        let albums = try await db.fetchGroupedAlbums(includeOffline: false)
        if let exact = albums.first(where: { $0.id == albumKey }) {
            return exact.tracks
        }
        let normalized = AlbumGrouper.normalizeGroupingToken(albumKey)
        if let fallback = albums.first(where: { AlbumGrouper.normalizeGroupingToken($0.title) == normalized }) {
            return fallback.tracks
        }
        return []
    }

    public func resolvePlaylistTracks(id: UUID, isSmart: Bool) async throws -> [Track] {
        let db = try resolveDatabase()
        if isSmart {
            guard let smart = try await db.fetchSmartPlaylist(id: id) else {
                return []
            }
            let allTracks = try await db.fetchAllTracks()
            let virtualTags = (try? await db.fetchVirtualTags()) ?? VirtualTagDefinition.builtIns
            let manualPlaylists = (try? await db.fetchManualPlaylists()) ?? []
            let smartPlaylists = (try? await db.fetchSmartPlaylists()) ?? []
            let sources = (try? await db.fetchSources()) ?? []
            // Without these names a playlist of the songs from one folder was empty here, and full in the library.
            let sourceNames = Dictionary(sources.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            // Checks every song, so it runs away from the main thread.
            return await Task.detached(priority: .userInitiated) {
                SmartPlaylistEvaluator().evaluate(
                    smart,
                    tracks: allTracks,
                    virtualTagDefinitions: virtualTags,
                    sourceNames: sourceNames,
                    randomSeed: MobileLibraryStore.randomOrderSeed,
                    manualPlaylists: manualPlaylists,
                    smartPlaylists: smartPlaylists
                ).filter { !$0.isOffline }
            }.value
        } else {
            guard let manual = try await db.fetchManualPlaylist(id: id), !manual.trackIDs.isEmpty else {
                return []
            }
            return try await db.fetchTracks(ids: manual.trackIDs).filter { !$0.isOffline }
        }
    }

    public func resolveArtistTracks(artistName: String) async throws -> [Track] {
        let targetKey = AlbumGrouper.normalizeGroupingToken(artistName)
        guard !targetKey.isEmpty else { return [] }
        let db = try resolveDatabase()
        let allTracks = try await db.fetchAllTracks()
        return await Task.detached(priority: .userInitiated) {
            Self.songs(byArtistKey: targetKey, in: allTracks)
        }.value
    }

    /// Looks at every song, so it runs away from the main thread.
    nonisolated private static func songs(byArtistKey targetKey: String, in allTracks: [Track]) -> [Track] {
        let matched = allTracks.filter { track in
            guard !track.isOffline else { return false }
            let albumArtistKey = AlbumGrouper.normalizeGroupingToken(AlbumGrouper.resolvedAlbumArtist(for: track))
            if albumArtistKey == targetKey {
                return true
            }
            return track.artists.contains { AlbumGrouper.normalizeGroupingToken($0) == targetKey }
        }
        return matched.sorted { lhs, rhs in
            let aCmp = lhs.album.localizedStandardCompare(rhs.album)
            if aCmp != .orderedSame { return aCmp == .orderedAscending }
            let d1 = lhs.discNumber ?? 1
            let d2 = rhs.discNumber ?? 1
            if d1 != d2 { return d1 < d2 }
            let t1 = lhs.trackNumber ?? Int.max
            let t2 = rhs.trackNumber ?? Int.max
            if t1 != t2 { return t1 < t2 }
            return lhs.displayTitle.localizedStandardCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    // MARK: - Private Cold-Queue & Observer Helpers

    private func enqueueColdCommand(_ command: MobileIntentCommand) {
        // Keep only the most recent playback start command plus trailing transport toggles.
        switch command {
        case .playTracks, .playAlbum, .playPlaylist, .playArtist, .switchSavedQueue, .playConfiguredTarget:
            pendingCommands.removeAll {
                switch $0 {
                case .playTracks, .playAlbum, .playPlaylist, .playArtist, .switchSavedQueue, .playConfiguredTarget:
                    return true
                default:
                    return false
                }
            }
            pendingCommands.append(command)
        case .togglePlayPause, .play, .pause, .nextTrack, .previousTrack, .loveCurrentTrack,
             .bookmarkCurrentTrack, .toggleEQBypass, .setEQBypass, .startSleepTimer, .resumeSavedQueue, .openDestination:
            pendingCommands.append(command)
            if pendingCommands.count > 8 {
                pendingCommands.removeFirst(pendingCommands.count - 8)
            }
        }
    }

    private func drainPendingCommands() {
        guard playbackController != nil, !pendingCommands.isEmpty else {
            return
        }
        let queued = pendingCommands
        pendingCommands.removeAll()

        Task { @MainActor in
            for command in queued {
                await self.executeQueuedCommand(command)
            }
        }
    }

    private func executeQueuedCommand(_ command: MobileIntentCommand) async {
        switch command {
        case .playTracks(let trackIDs, let startingAt):
            guard let db = try? resolveDatabase(),
                  let tracks = try? await db.fetchTracks(ids: trackIDs),
                  !tracks.isEmpty else { return }
            _ = await play(tracks: tracks, startingAt: startingAt)
        case .playAlbum(let albumKey, let startingAt):
            _ = await playAlbum(albumKey: albumKey, startingAt: startingAt)
        case .playPlaylist(let playlistID, let isSmart):
            _ = await playPlaylist(id: playlistID, isSmart: isSmart)
        case .playArtist(let artistName):
            _ = await playArtist(name: artistName)
        case .switchSavedQueue(let queueID):
            _ = await switchSavedQueue(id: queueID)
        case .togglePlayPause:
            await togglePlayPause()
        case .play:
            await setPlaying(true)
        case .pause:
            await setPlaying(false)
        case .nextTrack:
            await nextTrack()
        case .previousTrack:
            await previousTrack()
        case .loveCurrentTrack:
            _ = await toggleLoveCurrentTrack()
        case .bookmarkCurrentTrack(let note):
            _ = await bookmarkCurrentTrack(note: note)
        case .toggleEQBypass:
            _ = toggleEQBypass()
        case .setEQBypass(let bypassed):
            _ = setEQBypass(bypassed)
        case .startSleepTimer(let minutes):
            _ = startSleepTimer(minutes: minutes)
        case .playConfiguredTarget(let kind, let id):
            _ = await playConfiguredTarget(kind: kind, id: id)
        case .resumeSavedQueue(let id):
            _ = await resumeLastOrFirstSavedQueue(targetSavedQueueID: id)
        case .openDestination(let dest):
            openDestination(dest)
        }
    }

    private func postPlaybackCommandNotification(action: String, extra: [String: Any] = [:]) {
        var info = extra
        info["action"] = action
        info["alreadyExecuted"] = true
        NotificationCenter.default.post(
            name: .sonoKeepMobilePlaybackStateDidChange,
            object: self,
            userInfo: info
        )
    }

    private func postPlaybackStateNotification(action: String, extra: [String: Any] = [:]) {
        var info = extra
        info["action"] = action
        NotificationCenter.default.post(
            name: .sonoKeepMobilePlaybackStateDidChange,
            object: self,
            userInfo: info
        )
    }

    private func installObservers() {
        let activeToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.consumePendingWidgetCommandIfNeeded()
            }
        }
        let foregroundToken = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.consumePendingWidgetCommandIfNeeded()
            }
        }
        notificationTokens = [activeToken, foregroundToken]

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let router = Unmanaged<MobileIntentRouter>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    router.consumePendingWidgetCommandIfNeeded()
                }
            },
            Self.darwinWidgetCommandNotification as CFString,
            nil,
            .deliverImmediately
        )
        hasDarwinObserver = true
    }
}
